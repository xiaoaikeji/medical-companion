import assert from 'node:assert/strict'
import { test } from 'node:test'
import { accountRuntime, ok } from './account-runtime.mjs'

const paths = ['wxfile://tmp/patient-A.jpg', 'https://tmp/other.png']
const jpeg = Uint8Array.from([255, 216, 255, 224, 12, 13, 0, 225, 255, 217])
const png = Uint8Array.from([137, 80, 78, 71, 13, 10, 26, 10, 2, 15])
const user = { role: 'user', role_version: 'a'.repeat(64), can_enter: true, status: 1 }
const staff = { ...user, role: 'staff', role_version: 'b'.repeat(64) }
const action = 'appointments/261224444443/complaints'
function options(list = paths) {
  return { method: 'POST', expectedStatus: 200, data: { payload: JSON.stringify({ version: 4, text: '请核实「时间」☂️ 😀' }) },
    upload: { name: 'photos[]', filePaths: list.slice() } }
}

function make(...replies) {
  const rt = accountRuntime('staff-orders', 'readStaffInvitations', replies)
  rt.profile.value = { user_no: 'a' }
  const files = new Map([[paths[0], jpeg], [paths[1], png]])
  const fs = {
    stat: ({ path, success, fail }) => files.has(path) ? success({ stats: { size: files.get(path).length } }) : fail(),
    readFile: ({ filePath, success }) => success({ data: files.get(filePath).buffer }),
  }
  rt.uni.getFileSystemManager = () => fs
  rt.uni.uploadFile = async opts => {
    const r = await rt.uni.request(opts)
    return { ...r, data: JSON.stringify(r.data) }
  }
  return { rt, fs }
}

test('one image uses authenticated uploadFile and preserves the original JSON field', async () => {
  const { rt } = make(ok({ count: 1 }))
  const single = options(paths.slice(0, 1))
  assert.equal((await rt.requestForUser(action, single, 'a')).count, 1)
  const [req] = rt.calls
  assert.equal(req.filePath, paths[0])
  assert.equal(req.formData.payload, single.data.payload)
  assert.equal(req.name, 'photos[]')
  assert.equal(req.header.Authorization, 'Bearer test-a')
  assert.equal(rt.writes.length, 0)
})

test('one multipart request encodes exact bytes, Unicode and file order for each allowed endpoint', async () => {
  for (const path of [action, 'appointments/261224444443/review/photos',
    'staff/completed_orders/261224444443/review/photos', 'staff/reviews/261224444443/appeal/photos']) {
    const worker = path.startsWith('staff/')
    const { rt } = make(ok(user), ...(worker ? [ok(staff)] : []), ok({ count: 2 }))
    const role = await rt.readSessionRole()
    const identity = worker ? await rt.switchSessionRole(role, 'staff') : role
    const request = options()
    const payload = request.data.payload
    const result = worker ? rt.requestForStaff(identity, path, request) :
      rt.asBuyer(identity, rt.requestForUser, path, request, 'a')
    request.upload.filePaths.reverse()
    request.data.payload = 'other'
    assert.equal((await result).count, 2)
    assert.equal(rt.calls.length, worker ? 3 : 2)
    const req = rt.calls.at(-1)
    assert.equal(req.method, 'POST')
    assert.ok(req.url.endsWith('/' + path))
    assert.equal(req.header.Authorization, 'Bearer test-a')
    assert.equal(req.header['X-Role-Version'], identity.role_version)
    const boundary = req.header['content-type'].split('boundary=')[1]
    const body = Buffer.from(req.data)
    const parsed = await new Response(body, { headers: { 'Content-Type': req.header['content-type'] } }).formData()
    assert.deepEqual(JSON.parse(parsed.get('payload')), JSON.parse(payload))
    assert.ok(body.toString('latin1').endsWith('--' + boundary + '--\r\n'))
    const photos = parsed.getAll('photos[]')
    assert.deepEqual(photos.map(file => file.type), ['image/jpeg', 'image/png'])
    for (const [i, bytes] of [jpeg, png].entries()) {
      assert.deepEqual(new Uint8Array(await photos[i].arrayBuffer()), bytes)
      assert.ok(!body.includes(paths[i].split('/').at(-1)))
    }
    assert.equal(rt.writes.length, 0)
  }
})

test('invalid destinations, empty, unreadable, short, oversized or remote files never make a partial request', async () => {
  for (const invalid of [[], new Array(2), ['wxfile://tmp/../hidden'], ['https://outside.invalid/photo.png'],
    [paths[0], 'wxfile://tmp/missing']]) {
    const { rt } = make()
    await assert.rejects(rt.requestForUser(action, options(invalid)))
    assert.equal(rt.calls.length, 0)
  }
  for (const method of ['stat', 'readFile']) {
    const { rt, fs } = make()
    fs[method] = ({ success }) => success({ stats: { size: 6 * 1024 * 1024 }, data: new ArrayBuffer(1) })
    await assert.rejects(rt.requestForUser(action, options()), { stage: 'photo' })
    assert.equal(rt.calls.length, 0)
  }
  const { rt } = make()
  await assert.rejects(rt.requestForUser('me', options()))
  await assert.rejects(rt.requestForUser(action, { ...options(), method: 'GET' }))
  assert.equal(rt.calls.length, 0)
})

test('changes while processing local photos suppress the actual upload', async () => {
  for (const change of ['role', 'app', 'account', 'logout']) {
    const { rt, fs } = make(ok(user), ok(staff))
    const role = await rt.readSessionRole()
    let release
    const started = new Promise(resolve => {
      fs.readFile = ({ success }) => {
        release = () => success({ data: jpeg.buffer })
        resolve()
      }
    })
    const pending = rt.asBuyer(role, rt.requestForUser, action, options(), 'a')
    await started
    if (change === 'role') await rt.switchSessionRole(role, 'staff')
    if (change === 'app') rt.app.value = 'testB'
    if (change === 'account') rt.profile.value = { user_no: 'b' }
    if (change === 'logout') await rt.signOut()
    release()
    await assert.rejects(pending)
    assert.equal(rt.calls.filter(call => call.url.endsWith('/' + action)).length, 0)
  }
})
