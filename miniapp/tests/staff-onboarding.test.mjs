import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { accountRuntime, delayed, ok, plain } from './account-runtime.mjs'

const methods = 'readStaffOnboardingOptions,readStaffOnboardingAgreement,readAcceptedStaffAgreement,submitStaffApplication'
const path = 'staff/application'
const version = '00000000-0000-4000-8000-000000000000'
const revision = 'a'.repeat(64), confirmation = 'b'.repeat(64)
const cert = { id: 4, name: '测试资质', kind: 2, requirements: { proof_required: true, expiry_required: true, review_required: true } }
const ordinary = { id: 3, name: '测试技能', kind: 1, requirements: { proof_required: false, expiry_required: false, review_required: false } }
const catalog = { entry: 'open', can_apply: true, revision, agreement_version: version, max_photos: 5,
  skills: [ordinary, cert], areas: [{ id: 1, name: '甲', ancestors: [] }, { id: 2, name: '乙', ancestors: [1] }] }
const document = { version, published_at: '2026-01-01T00:00:00.123456Z', body: '测试样本\n甲' }
const proof = { ...document, revision, confirmation }
const receipt = { entry: 'existing', status: 0, can_enter: false, agreement_version: version, applied_at: '2026-02-01T00:00:00.007Z' }
const form = { agree: true, name: '测试', phone: '00000000000', area_id: 1, area_ids: [2], skills: [{ skill_id: 3 }] }
const expires_at = '2099-03-01T00:00:00.000Z'
const photos = ['wxfile://tmp/first.jpg', 'http://tmp/second.png', '/tmp/third.webp']
const certified = { skill_id: 4, expires_at, filePaths: photos.slice(0, 2) }
const user = { role: 'user', role_version: 'f'.repeat(64), status: null, can_enter: false }
const created = data => ({ statusCode: 201, data })
const submitted = { revision, confirmation, agreement_version: version, ...form, skills: [{ skill_id: 3, photo_count: 0 }] }

function session(...replies) {
  const rt = accountRuntime('staff-onboarding', methods, replies)
  rt.profile.value = { user_no: 'a' }
  return rt
}

// Capture the order of applicant files and the single payload at the session
// boundary. The shared photo adapter owns file IO and the multipart format.
function uploads(...replies) {
  const src = readFileSync(new URL('../request/staff-onboarding.js', import.meta.url), 'utf8')
    .replace(/^import .*/gm, '').replace(/^export /gm, '')
  const calls = []
  const mod = runInNewContext(src + '\n;({' + methods + '})', {
    profile: { value: { user_no: 'a' } }, signedIn: { value: true }, configurationStatus: { value: 'ready' },
    unverifiedRenewals: { value: 0 }, demoMode: false, isSessionAppCurrent: () => true, currentBuyerRole: () => user,
    requestForUser: async (path, options, owner) => {
      calls.push({ path, options: plain(options), owner })
      return replies.shift()
    },
  })
  return { ...mod, calls }
}

async function open(rt, run = (fn, ...args) => fn(...args)) {
  const page = await run(rt.readStaffOnboardingOptions)
  const agreement = await run(rt.readStaffOnboardingAgreement, page)
  return [page, agreement]
}

test('the current buyer reads the exact release then explicitly applies once without creating staff rights', async () => {
  const rt = session(ok(user), ok({ ...catalog, phone: 'hidden' }), ok({ ...proof, attachment_id: 1 }),
    created({ ...receipt, user_id: 3 }), ok({ ...user, status: 0, role_version: 'e'.repeat(64) }),
    ok({ ...document, agreed_at: receipt.applied_at, url: 'private' }))
  const role = await rt.readSessionRole()
  const run = (fn, ...args) => rt.asBuyer(role, fn, ...args)
  const [page, agreement] = await open(rt, run)
  assert.deepEqual(plain(page), catalog)
  assert.deepEqual(plain(agreement), document)
  assert.ok(Object.isFrozen(page.skills[0].requirements) && Object.isFrozen(page.areas[1].ancestors) && Object.isFrozen(agreement))
  assert.deepEqual(plain(await run(rt.submitStaffApplication, page, agreement, form)), receipt)
  assert.equal(rt.calls[1].url.endsWith(path + '/options'), true)
  assert.equal(rt.calls[2].url.endsWith(path + '/agreement?revision=' + revision), true)
  assert.equal(rt.calls[3].url.endsWith(path), true)
  assert.equal(rt.calls[3].method, 'POST')
  assert.deepEqual(plain(rt.calls[3].data), submitted)
  for (const call of rt.calls.slice(1)) assert.equal(call.header['X-Role-Version'], user.role_version)
  await assert.rejects(run(rt.submitStaffApplication, page, agreement, form))
  const refreshed = await rt.readSessionRole()
  const saved = await rt.asBuyer(refreshed, rt.readAcceptedStaffAgreement)
  assert.deepEqual(plain(saved), { ...document, agreed_at: receipt.applied_at })
  assert.ok(rt.calls.at(-1).url.endsWith(path + '/agreement'))
  assert.equal(rt.writes.length, 0)
})

test('a closed, unavailable, archived or previously applied entry supplies no program choices', async () => {
  for (const entry of ['closed', 'agreement_unavailable', 'catalog_unavailable', 'existing', 'archived']) {
    const rt = session(ok({ ...catalog, entry, can_apply: false }))
    const result = await rt.readStaffOnboardingOptions()
    assert.deepEqual(plain(result), { entry, can_apply: false })
    await assert.rejects(rt.readStaffOnboardingAgreement(result))
    await assert.rejects(rt.submitStaffApplication(result, document, form))
    assert.equal(rt.calls.length, 1)
  }
  for (const entry of ['open', 'catalog_unavailable']) {
    const row = { status: null, entry, can_apply: entry === 'open', can_enter: false, can_resubmit: false }
    const rt = accountRuntime('staff-application', 'readStaffApplication', [ok(row)])
    rt.profile.value = { user_no: 'a' }
    assert.deepEqual(plain(await rt.readStaffApplication()), row)
  }
})

test('the options and agreement are validated and cannot be cloned, substituted or mixed', async () => {
  for (const patch of [{ entry: 'closed' }, { revision: '' }, { max_photos: 6 }, { areas: [] }, { skills: [] },
    { areas: [catalog.areas[1]] }, { areas: [...catalog.areas, catalog.areas[0]] },
    { skills: [cert, cert] }, { skills: [{ ...cert, requirements: { proof_required: false } }] }, { agreement_version: '1' }]) {
    await assert.rejects(session(ok({ ...catalog, ...patch })).readStaffOnboardingOptions())
  }
  for (const patch of [{ revision: 'c'.repeat(64) }, { confirmation: false }, { version: '1' + version.slice(1) },
    { body: '\0' }, { body: ' ' }, { body: null }, { published_at: '2026-02-29T00:00:00.000Z' }]) {
    await assert.rejects(open(session(ok(catalog), ok({ ...proof, ...patch }))))
  }
  const rt = session(ok(catalog), ok(proof), ok(catalog), ok(proof))
  const [page, agreement] = await open(rt)
  const [second, other] = await open(rt)
  await assert.rejects(rt.readStaffOnboardingAgreement(plain(page)))
  for (const pair of [[page, plain(agreement)], [plain(page), agreement], [page, other], [second, agreement]]) {
    await assert.rejects(rt.submitStaffApplication(...pair, form))
  }
  assert.equal(rt.calls.length, 4)
})

test('only the stated fields, qualified areas and complete unexpired materials are allowed', async () => {
  const rt = session(ok(catalog), ok(proof), created(receipt))
  const [page, agreement] = await open(rt)
  const invalid = [{ agree: 'true' }, { agree: false }, { name: ' ' }, { phone: 'a' }, { status: 0 }, { user_id: 1 },
    { nickname: '自选' }, { area_id: 2, area_ids: [1] }, { area_ids: [1] }, { area_ids: [2, 2] },
    { skills: [null] }, { skills: [] }, { skills: [{ skill_id: 3 }, { skill_id: 3 }] }, { skills: [{ skill_id: 7 }] }]
  for (const patch of [{ expires_at: '2000-01-01T00:00:00.000Z' }, { expires_at: '' }, { attachment_id: 1 },
    { filePaths: null }, { filePaths: [] }, { filePaths: ['https://elsewhere.invalid/photo.png'] },
    { filePaths: ['wxfile://tmp/a/../b'] }, { filePaths: Array(6).fill(photos[0]) }, { reviewed: true }]) {
    invalid.push({ skills: [{ ...certified, ...patch }] })
  }
  for (const patch of invalid) await assert.rejects(rt.submitStaffApplication(page, agreement, { ...form, ...patch }))
  assert.equal(rt.calls.length, 2)
  assert.deepEqual(plain(await rt.submitStaffApplication(page, agreement, form)), receipt)
})

test('one or multiple local images stay in skill order and never enter the JSON, page or storage', async () => {
  for (const files of [photos.slice(0, 1), photos]) {
    const rt = uploads(catalog, proof, receipt)
    const pair = await open(rt)
    const details = { ...form, skills: [{ ...certified, filePaths: files.slice(0, 2) },
      { skill_id: 3, filePaths: files.slice(2) }] }
    assert.deepEqual(plain(await rt.submitStaffApplication(...pair, details)), receipt)
    const call = rt.calls[2]
    assert.equal(call.path, path)
    assert.equal(call.owner, 'a')
    assert.equal(call.options.expectedStatus, 201)
    assert.equal(call.options.method, 'POST')
    assert.deepEqual(call.options.upload, { name: 'photos[]', filePaths: files })
    assert.deepEqual(Object.keys(call.options.data), ['payload'])
    assert.deepEqual(JSON.parse(call.options.data.payload), { ...submitted, skills: [
      { skill_id: 4, expires_at, photo_count: Math.min(files.length, 2) }, { skill_id: 3, photo_count: files.length - Math.min(files.length, 2) }] })
  }
})

test('a competing press, late reply, changed owner, role, application or renewal cannot reuse the draft', async () => {
  for (const change of [rt => { rt.app.value = 'other' }, rt => { rt.profile.value.user_no = 'b' },
    rt => { rt.unverifiedRenewals.value++ }, rt => { rt.configurationStatus.value = 'disabled' },
    rt => { rt.signedIn.value = false }]) {
    const rt = session(ok(catalog), ok(proof))
    const pair = await open(rt)
    change(rt)
    await assert.rejects(rt.submitStaffApplication(...pair, form))
    assert.equal(rt.calls.length, 2)
  }
  const slow = delayed(created(receipt))
  const rt = session(ok(catalog), ok(proof), slow.handler)
  const pair = await open(rt)
  const write = rt.submitStaffApplication(...pair, form)
  await slow.started
  await assert.rejects(rt.submitStaffApplication(...pair, form))
  rt.profile.value.user_no = 'b'
  slow.release()
  await assert.rejects(write)
  assert.equal(rt.calls.length, 3)
  const scoped = session(ok(user), ok(catalog), ok(proof), ok(user))
  const first = await scoped.readSessionRole()
  const previous = await open(scoped, (fn, ...args) => scoped.asBuyer(first, fn, ...args))
  const refreshed = await scoped.readSessionRole()
  await assert.rejects(scoped.asBuyer(refreshed, scoped.submitStaffApplication, ...previous, form))
  assert.equal(scoped.calls.length, 4)
})

test('no uncertain, mismatched or rejected submission is silently retried or represented as approved', async () => {
  for (const reply of [new Error('lost'), ok(receipt), created({ ...receipt, status: 1 }),
    created({ ...receipt, can_enter: true }), created({ ...receipt, agreement_version: 'wrong' }),
    { statusCode: 409, data: { code: 'application_changed' } }]) {
    const rt = session(ok(catalog), ok(proof), reply)
    const pair = await open(rt)
    await assert.rejects(rt.submitStaffApplication(...pair, form))
    await assert.rejects(rt.submitStaffApplication(...pair, form))
    assert.equal(rt.calls.length, 3)
    assert.equal(rt.writes.length, 0)
  }
})
