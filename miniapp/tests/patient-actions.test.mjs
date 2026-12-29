import { test } from 'node:test'
import assert from 'node:assert/strict'
import { accountRuntime, ok, plain, delayed, expired, credential } from './account-runtime.mjs'

const names = ['readArchivedPatients', 'archivePatient', 'restorePatient', 'readPatientDocuments', 'savePatientDocument']
const archived = { id: 5, version: 3, name: '旧档', relationship: '本人', archived_at: '2026-12-29T01:00:00.000Z' }
const page = { items: [archived], next_before_id: null }
const directory = () => ({ owner: 'a', items: [{ id: 6, version: 2, relation: '本人' }], limit: 3 })
const docs = { id: 6, version: 2, saved: [1] }
const after = { id: 6, version: 3, saved: [1, 2] }
const changed = { statusCode: 409, data: { code: 'patient_confirmation_required' } }

function start(replies, options = {}) {
  const rt = accountRuntime('patient-actions', names, replies, credential('a'), 'testA', options)
  rt.profile.value = { user_no: 'a' }
  return rt
}

test('archived records are a separate owner page, restoring a prior self takes a fresh explicit confirmation', async () => {
  const extra = { ...page, items: [{ ...archived, phone: 'private', documents: 'private' }] }
  const result = { id: 5, version: 4 }
  const rt = start([ok(extra), changed, ok(page), ok(result)])
  const active = directory()
  const first = await rt.readArchivedPatients()
  assert.deepEqual(plain(first), page)
  assert.equal(rt.calls[0].data, undefined)
  assert.match(rt.calls[0].url, /\/patients\/archived$/)
  await assert.rejects(rt.restorePatient(active, first.items[0], 'needed'), { code: 'patient_confirmation_required' })
  await assert.rejects(rt.restorePatient(active, first.items[0], 'needed', [6, 2]))
  const record = (await rt.readArchivedPatients(7)).items[0]
  assert.deepEqual(plain(rt.calls[2].data), { before_id: 7 })
  for (const bad of [[6, 1], [6, 2, 3], ['6', 2], null]) {
    await assert.rejects(rt.restorePatient(active, record, 'needed', bad))
  }
  await assert.rejects(rt.restorePatient(active, plain(record), 'needed', [6, 2]))
  await assert.rejects(rt.restorePatient({ ...active, limit: 1 }, record, 'needed'), /上限/)
  await assert.rejects(rt.restorePatient({ ...active, owner: 'b' }, record, 'needed'))
  assert.deepEqual(plain(await rt.restorePatient(active, record, 'needed', [6, 2])), result)
  assert.equal(rt.calls.length, 4)
  assert.match(rt.calls[3].url, /\/patients\/5\/restore$/)
  assert.deepEqual(plain(rt.calls[3].data), { version: 3, reason: 'needed', replace_self: [6, 2] })
  assert.equal(rt.writes.length, 0)
})

test('archive posts the current version once, unverified bindings never appear as success', async () => {
  const blocked = delayed({ statusCode: 409, data: { code: 'patient_dependencies_unverified' } })
  const rt = start([blocked.handler])
  const active = directory()
  for (const [id, reason] of [[5, 'unused'], [6, ''], [6, 'needed'], ['6', 'duplicate']]) {
    await assert.rejects(rt.archivePatient(active, id, reason))
  }
  const pending = rt.archivePatient(active, 6, 'duplicate')
  await blocked.started
  await assert.rejects(rt.archivePatient(directory(), 6, 'unused'))
  blocked.release()
  await assert.rejects(pending, { code: 'patient_dependencies_unverified' })
  await assert.rejects(rt.archivePatient(active, 6, 'unused'))
  assert.equal(rt.calls.length, 1)
  assert.equal(rt.calls[0].method, 'POST')
  assert.match(rt.calls[0].url, /\/patients\/6\/archive$/)
  assert.deepEqual(plain(rt.calls[0].data), { version: 2, reason: 'duplicate' })
})

test('only the chosen field is transmitted and explicit null is distinct from an omitted or blank value', async () => {
  const rt = start([ok({ ...docs, phone: 'private', id_number: 'private' }), ok({ ...after, extra: 'hidden' }),
    ok(after), ok({ ...after, version: 4, saved: [2] })])
  const first = await rt.readPatientDocuments(directory(), 6)
  assert.deepEqual(plain(first), docs)
  assert.ok(Object.isFrozen(first) && Object.isFrozen(first.saved))
  for (const [type, value] of [[2, null], [1, undefined], ['1', 'x'], [3, 'x'], [1, ''], [1, 'x\n'], [2, 'x'.repeat(33)]]) {
    await assert.rejects(rt.savePatientDocument(first, type, value))
  }
  await assert.rejects(rt.savePatientDocument(plain(first), 1, 'TEST-CHANGE'))
  assert.deepEqual(plain(await rt.savePatientDocument(first, 2, 'TEST-ADD')), after)
  await assert.rejects(rt.savePatientDocument(first, 2, 'TEST-RETRY'))
  const second = await rt.readPatientDocuments({ ...directory(), items: [after] }, 6)
  assert.deepEqual(plain(await rt.savePatientDocument(second, 1, null)), { id: 6, version: 4, saved: [2] })
  assert.deepEqual(plain(rt.calls.map(c => c.data)), [null, { version: 2, insurance_number: 'TEST-ADD' }, null,
    { version: 3, id_number: null }])
  assert.ok(rt.calls.every(c => c.url.endsWith('/patients/6/documents')))
  assert.equal(rt.writes.length, 0)
})

test('out-of-scope, stale and malformed responses are never presented as valid patient records', async () => {
  for (const bad of [{ version: -1 }, { name: '' }, { relationship: 1 }, { archived_at: 'invalid' }, { id: 0 }]) {
    const rt = start([ok({ ...page, items: [{ ...archived, ...bad }] })])
    await assert.rejects(rt.readArchivedPatients())
  }
  for (const bad of [{ id: 5 }, { saved: [0] }, { saved: [1, 1] }, { saved: ['1'] }, { version: 1 }, { saved: null }]) {
    await assert.rejects(start([ok({ ...docs, ...bad })]).readPatientDocuments(directory(), 6))
  }
  for (const bad of [{ id: 7 }, { version: 2 }, { version: 1 }, { saved: [2] }, { saved: [1] }]) {
    const rt = start([ok(docs), ok({ ...after, ...bad })])
    const row = await rt.readPatientDocuments(directory(), 6)
    await assert.rejects(rt.savePatientDocument(row, 2, 'TEST-ADD'))
  }
  const rt = start([])
  await assert.rejects(rt.readArchivedPatients('6'))
  await assert.rejects(rt.readPatientDocuments(directory(), 5))
  await assert.rejects(rt.readPatientDocuments({ ...directory(), owner: 'b' }, 6))
  assert.equal(rt.calls.length, 0)
})

test('account change, app change, preview, renewal, ambiguous writes and delayed replies invalidate a review', async () => {
  const preview = start([ok(page)], { demo: true })
  await assert.rejects(preview.readArchivedPatients())
  await assert.rejects(preview.archivePatient(directory(), 6, 'unused'))
  assert.equal(preview.calls.length, 0)
  for (const replies of [[expired, ok(credential('a'))], [new Error('offline')], [{ statusCode: 500 }]]) {
    const rt = start([ok(docs), ...replies, ok(after)])
    const row = await rt.readPatientDocuments(directory(), 6)
    await assert.rejects(rt.savePatientDocument(row, 2, 'TEST-ADD'))
    await assert.rejects(rt.savePatientDocument(row, 2, 'TEST-ADD'))
    assert.equal(rt.calls.filter(c => c.method === 'POST' && c.url.endsWith('documents')).length, 1)
    assert.doesNotMatch(JSON.stringify(rt.writes), /TEST-ADD/)
  }
  for (const change of [rt => { rt.app.value = 'testB' }, rt => { rt.profile.value = { user_no: 'b' } },
    rt => { rt.unverifiedRenewals.value++ }, rt => { rt.configurationStatus.value = 'disabled' }, rt => rt.signOut()]) {
    const reply = delayed(ok(after))
    const rt = start([ok(docs), reply.handler])
    const row = await rt.readPatientDocuments(directory(), 6)
    const pending = rt.savePatientDocument(row, 2, 'TEST-ADD')
    await reply.started
    await change(rt)
    reply.release()
    await assert.rejects(pending)
  }
})
