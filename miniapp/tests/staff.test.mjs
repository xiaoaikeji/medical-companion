import test from 'node:test'
import assert from 'node:assert/strict'
import { localAccount, saveFamily, setDocument, switchable } from '../utils/family.js'
import { services } from '../mock/services.js'
import { now } from '../mock/booking.js'
import { minute, day } from '../utils/format.js'
import { available, submit, quote, finish, checkSlot } from '../utils/booking.js'
import { accept, settle, dispatch, withdraw, updateStatus } from '../utils/settlement.js'
import { grant, changeRequest, reviewChange } from '../utils/arrangements.js'
import {
  startService,
  requestExtra,
  approveExtra,
  payExtra,
  confirmCompletion,
  block,
  resolve,
  cancel,
} from '../utils/fulfillment.js'
import {
  decideLeave,
  staffView,
  fieldsFor,
  staffAction,
  synchronize,
  reportAfter,
  reviewCheckIn,
  reviewExit,
} from '../utils/staff.js'
import {
  qualified,
  covers,
  createTeam,
  applyLeave,
  scheduleChange,
  dateKey,
  midnight,
  ranges,
  renew,
  reviewProof,
} from '../utils/schedule.js'
import { homeAddress, requestReminder } from '../utils/native.js'
function build(direct = true) {
  const a = localAccount('demo')
  a.team = createTeam()
  const p = a.team.find((w) => w.id === 'chen')
  const item = { ...services.find((s) => s.id === 'halfday'), extra: 50, feedbackRequired: true }
  const d = {
    item,
    price: item.price * 100,
    days: 7,
    region: '上海',
    district: '浦东新区',
    patientId: 'p1',
    key: 'test',
    start: now + 120 * minute,
    contact: '家属',
    phone: '10000000000',
    campus: '东',
    location: '东院区',
    requested: direct ? p.id : '',
  }
  const o = submit(a, d, quote(a, d)).order
  assert.ok(o)
  assert.equal(staffView(a, o, p), undefined)
  settle(a, o)
  const view = () => staffView(a, o, p)
  const act = (action, data = {}, at = o.start) => staffAction(a, o, p, view(), action, data, at)
  const sign = (at = o.start) =>
    act('签到', { note: '门诊大厅', point: { latitude: 31, longitude: 121 }, photo: 'test' }, at)
  return { a, p, o, view, act, sign }
}
function assigned() {
  const f = build()
  assert.equal(f.act('接受'), undefined)
  assert.equal(f.o.status, '待服务')
  return f
}
function started() {
  const f = assigned()
  assert.equal(f.sign(), undefined)
  assert.equal(f.act('验证', { code: f.o.code }), undefined)
  assert.equal(f.o.status, '服务中')
  return f
}
test('D02 · 只允许已派发轮次的目标人员接单，不允许匿名、跨账号及自己接自己', () => {
  const { a, o, p, view, act } = build(false)
  assert.equal(view(), undefined)
  assert.ok(accept(a, o))
  assert.equal(dispatch(a, o, p.id), undefined)
  assert.equal(view().stage, 'invite')
  assert.equal(staffView(a, o, { ...p }), undefined)
  assert.ok(accept(a, o, 'lin', 1))
  assert.ok(accept(a, o, p.id, 0))
  const id = p.user
  p.user = a.id
  assert.equal(view(), undefined)
  assert.ok(accept(a, o, p.id, 1))
  p.user = id
  assert.equal(act('接受'), undefined)
  assert.ok(accept(a, o, p.id, 1))
})
test('D02 · 指定直邀默认15分钟，失效、撤回、拒绝和重派不复用旧轮次', () => {
  const { a, o, p, view, act } = build()
  const old = view()
  assert.equal(o.invitation.until - o.invitation.at, 15 * minute)
  synchronize(a, o, o.invitation.until)
  assert.equal(view(), undefined)
  assert.equal(o.hold, '')
  assert.equal(dispatch(a, o, p.id), undefined)
  assert.ok(staffAction(a, o, p, old, '接受'))
  assert.equal(withdraw(o, 2), undefined)
  assert.ok(dispatch(a, o, 'lin'))
  assert.equal(dispatch(a, o, p.id), undefined)
  assert.ok(act('拒接'))
  assert.equal(act('拒接', { reason: '时间冲突' }), undefined)
  assert.deepEqual(
    o.rounds.map((r) => r.result),
    ['已超时', '已撤回', '已拒接'],
  )
  assert.equal(view(), undefined)
})
test('D04 · 休息与关闭项目只禁止新单，权限停用立即收回', () => {
  const { p, act, sign, view, o } = build()
  p.rest = true
  assert.ok(act('接受'))
  p.rest = false
  act('接受')
  p.rest = true
  p.excluded = ['halfday']
  assert.equal(sign(), undefined)
  assert.equal(act('验证', { code: o.code }), undefined)
  p.disabled = true
  assert.equal(view(), undefined)
  assert.equal(switchable(p), false)
})
test('D05 · 每组至少一项，指定技能、专项、期限和人员资质逐项检查', () => {
  const { p, o } = build()
  o.item.skillGroups = [['halfday', 'other'], ['英语']]
  assert.ok(qualified(p, o, finish(o)))
  o.selectedSkills = ['other']
  assert.equal(qualified(p, o, finish(o)), false)
  o.selectedSkills = []
  o.item.specialApproval = true
  assert.equal(qualified(p, o, finish(o)), false)
  p.approvals = ['halfday']
  const c = p.certificates.find((c) => c.id === '英语')
  c.expires = finish(o) - 1
  assert.equal(renew(p, c.id, 'file', finish(o), now), undefined)
  assert.equal(qualified(p, o, finish(o)), false)
  reviewProof(c, false)
  assert.equal(qualified(p, o, finish(o)), false)
  renew(p, c.id, 'file2', finish(o), now)
  reviewProof(c, true)
  assert.equal(qualified(p, o, finish(o)), true)
})
test('D06 · 跨日逐段覆盖，单日整替、休息、恢复、重叠和版本检查', () => {
  const { p, o } = build()
  const start = midnight(now) + 1320 * minute,
    end = start + 240 * minute
  const save = (date, slots, restore = false) =>
    scheduleChange(p, [], { date, slots, restore, revision: p.revision }, true)
  assert.ok(save(start, [[1320, 120]]).error)
  assert.ok(
    save(start, [
      [0, 60],
      [40, 180],
    ]).error,
  )
  assert.ok(save(start, [[0, 60, []]]).error)
  save(start, [[1320, 1440]])
  save(end, [
    [0, 60, ['halfday']],
    [60, 120],
  ])
  assert.ok(covers(p, o, start, end))
  assert.ok(scheduleChange(p, [], { date: start, revision: 1 }).error)
  save(end, [])
  assert.equal(covers(p, o, start, end), false)
  save(end, [], true)
  assert.deepEqual(ranges(p, end), p.daily)
})
test('D07 · 调班预览不改数据，确认后保留承接人和原单', () => {
  const { p, o } = assigned()
  const params = { date: o.start, slots: [], revision: p.revision, weekly: true }
  assert.equal(scheduleChange(p, [o], params).affected.length, 1)
  assert.equal(o.scheduleReview, undefined)
  scheduleChange(p, [o], params, true)
  assert.ok(o.scheduleReview)
  assert.equal(o.assigned, p.id)
  assert.equal(o.status, '待服务')
})
test('D06 · 跨账号前后赶路，同院区10分钟，其他地点30分钟', () => {
  const { a, o, p } = assigned()
  a.agenda = () => [o]
  const at = (diff, campus = '东') =>
    available(a, { ...o, no: 'other', campus, start: finish(o) + diff * minute }, p)
  assert.equal(at(9), false)
  assert.equal(at(10), true)
  assert.equal(at(29, '西'), false)
  assert.equal(at(30, ''), true)
  assert.equal(
    available(a, { ...o, no: 'prev', item: { ...o.item, minutes: 120 }, start: o.start - 125 * minute }, p),
    false,
  )
})
test('D08 · 请假逐单核实，撤销不改变已生效的结果', () => {
  const { o, p, view } = assigned()
  assert.equal(applyLeave(p, [o], o.start, finish(o), '临时有事'), undefined)
  const l = p.leaves[0]
  assert.equal(l.cases.length, 1)
  assert.ok(view())
  assert.equal(decideLeave(p, l, l.cases[0], o, true), undefined)
  assert.equal(view(), undefined)
  l.status = '已撤销'
  assert.equal(o.assigned, '')
  assert.equal(o.needsConsent, true)
})
test('D09/10 · 接前与完成后只有脱敏摘要，敏感数据每次查原授权', () => {
  const { a, o, p, act, view } = build()
  o.campus = ''
  o.location = '仅本单地址'
  assert.doesNotMatch(JSON.stringify(view()), /仅本单地址|10000000000|小艾/)
  assert.deepEqual(fieldsFor(a, o, p), [])
  act('接受')
  setDocument(a, 'p1', 'identity', 'DEMO-1')
  setDocument(a, 'p1', 'medical', 'DEMO-2')
  o.requirements = ['identity']
  updateStatus(a, o)
  const read = () => JSON.stringify(fieldsFor(a, o, p))
  assert.doesNotMatch(read(), /DEMO/)
  grant(a, o, 'identity', o.version)
  assert.match(read(), /DEMO-1/)
  assert.doesNotMatch(read(), /DEMO-2/)
  act('查看资料')
  assert.doesNotMatch(JSON.stringify(o.access), /DEMO|10000000000/)
  setDocument(a, 'p1', 'identity', 'DEMO-3')
  assert.doesNotMatch(read(), /DEMO/)
  assert.equal(o.status, '待确认')
})
test('D10 · 改派生效时旧人员、验证码、签到和材料授权失效', () => {
  const { a, o, p, view, sign } = assigned()
  sign()
  const old = { version: o.version, code: o.code }
  const other = a.team.find((w) => w !== p && available(a, o, w))
  assert.ok(other)
  assert.equal(changeRequest(a, o, '换人', { requested: other.id }, '调整'), undefined)
  reviewChange(a, o)
  assert.ok(view())
  assert.equal(reviewChange(a, o, false, true), undefined)
  assert.equal(view(), undefined)
  assert.deepEqual(fieldsFor(a, o, p), [])
  assert.ok(!o.arrived && !o.code)
  assert.equal(staffView(a, o, other).stage, 'invite')
  assert.ok(startService(a, o, old.version, old.code))
})

test('D11 · 异常未核实前不能验证，退回再提交，迟到按实际到场', () => {
  const { a, o, act } = assigned()
  const time = o.start + 10 * minute
  assert.ok(act('签到', { note: '缺定位' }))
  const note = { note: '门诊大厅', reason: '现场禁拍且定位失败' }
  assert.equal(act('签到', note, time), undefined)
  assert.ok(act('验证', { code: '123456' }, time))
  assert.equal(reviewCheckIn(a, o, false, 0, time), undefined)
  act('签到', note, time + minute)
  assert.equal(reviewCheckIn(a, o, true, time, time + 15 * minute), undefined)
  assert.equal(o.late, 10)
  assert.equal(reportAfter(o), time + 30 * minute)
  assert.ok(!o.started)
})
test('D12 · 失联等待从预约和到场中较晚者计算，须记录联系，等待期间不消耗', () => {
  const { act, o, sign } = assigned()
  sign(o.start - 10 * minute)
  const report = () => act('求助', { reason: '联系不上用户' }, reportAfter(o))
  assert.equal(reportAfter(o), o.start + 30 * minute)
  assert.ok(report())
  act('联系', { reason: '已联系上' })
  assert.ok(report())
  act('联系', { reason: '未接听' })
  assert.ok(act('求助', { reason: '联系不上用户' }, reportAfter(o) - 1))
  assert.equal(report(), undefined)
  assert.ok(act('验证', { code: o.code }))
  assert.equal(o.status, '待服务')
})
test('D12 · 验证码不复用，实际服务到期日超过证书时拒绝验证', () => {
  const { a, o, p, sign, act } = assigned()
  sign()
  const code = o.code
  assert.ok(act('验证', { code: '000000' }))
  p.until = finish(o)
  assert.ok(act('验证', { code }, o.start + minute))
  p.until = 0
  assert.equal(act('验证', { code }, o.start + minute), undefined)
  assert.equal(finish(o), o.start + 241 * minute)
  assert.ok(startService(a, o, o.version, code))
  assert.equal(o.code, '')
})
test('D13 · 一段一单，未付、查款和晚到冲突均不改变原时长', () => {
  const { a, o, act } = started()
  const end = finish(o)
  assert.equal(act('申请加时', { units: 1 }), undefined)
  assert.ok(approveExtra(a, o, '人员'))
  assert.equal(approveExtra(a, o, '下单人'), undefined)
  const n = o.extra.no
  payExtra(a, o, '核实中')
  assert.equal(o.reserved, 60)
  assert.ok(act('申请加时', { units: 1 }))
  assert.equal(finish(o), end)
  payExtra(a, o, '关单', true)
  assert.equal(o.reserved, 0)
  assert.equal(finish(o), end)
  requestExtra(a, o, 1, '下单人')
  act('同意加时')
  assert.notEqual(o.extra.no, n)
  o.scenario = '下一单占用'
  payExtra(a, o, '成功')
  assert.equal(finish(o), end)
  assert.match(o.segments[1].status, /核实/)
})
test('D13 · 实际开始、每段生效、结束收权、用户确认只记一次', () => {
  const { a, o, p, view, act } = started()
  const end = finish(o)
  for (let i = 0; i < 2; i++) {
    act('申请加时', { units: 1 })
    approveExtra(a, o, '下单人')
    payExtra(a, o, '成功')
    assert.ok(payExtra(a, o, '成功'))
  }
  assert.equal(finish(o), end + 120 * minute)
  synchronize(a, o, Date.now(), end + 10 * minute)
  assert.deepEqual(
    o.segments.map((x) => x.status),
    ['履行中', '已付待履行'],
  )
  assert.ok(act('完成', {}, finish(o)))
  assert.equal(act('完成', { text: '完成' }, finish(o)), undefined)
  const deadline = o.completeAt
  assert.equal(view().stage, 'history')
  assert.deepEqual(fieldsFor(a, o, p), [])
  assert.ok(act('完成', { text: '再次' }, finish(o)))
  assert.equal(o.completeAt, deadline)
  assert.equal(o.feedback, '')
  assert.equal(confirmCompletion(o), undefined)
  assert.deepEqual(
    o.segments.map((x) => x.status),
    ['已完成', '已完成'],
  )
  assert.ok(confirmCompletion(o))
})
test('D13 · 异议叠加仅首次暂停，最后一项解除才续计，满时自动完成', () => {
  const { a, o, act } = started()
  act('完成', { text: '已交接' }, finish(o))
  const deadline = o.completeAt
  block(o, '投诉', deadline - 1000)
  block(o, '退款', deadline - 100)
  resolve(o, '投诉', deadline)
  synchronize(a, o, deadline + 1000)
  assert.equal(o.status, '待用户确认完成')
  resolve(o, '退款', deadline + 1000)
  assert.equal(o.completeAt, deadline + 2000)
  synchronize(a, o, deadline + 2000)
  assert.equal(o.status, '已完成')
})
test('D14 · 原人员退出申请待审保留，驳回可重提，通过后撤权', () => {
  const { o, act, view } = assigned()
  act('申请退出', { reason: '临时有事' })
  assert.equal(view().exit, '待审核')
  reviewExit(o, false)
  assert.equal(view().exit, '已驳回')
  act('申请退出', { reason: '急事' })
  reviewExit(o, true)
  assert.equal(view(), undefined)
})
test('D14 · 服务中仅能申请交接，中断后停止计时并阻止自动完成', () => {
  const { a, o, p, act } = started()
  assert.ok(act('申请退出', { reason: '急事' }))
  assert.equal(act('申请交接', { reason: '急事' }), undefined)
  assert.equal(act('中断', { reason: '中止' }, o.started + minute), undefined)
  assert.equal(o.completeAt, 0)
  assert.deepEqual(fieldsFor(a, o, p), [])
  synchronize(a, o, Date.now() + day * 2)
  assert.equal(o.status, '待用户确认完成')
})
test('取消 · 到场未开始需复核，补偿去重，原退款和访问权限不变', () => {
  const { a, o, p, act, view, sign } = assigned()
  a.time = () => o.start + minute
  sign()
  cancel(a, o, '时间变化')
  assert.ok(act('验证', { code: o.code }))
  cancel(a, o, '时间变化', true)
  assert.equal(view().stage, 'compensation')
  const proof = { departure: o.start - minute, journey: '前往医院', reason: '已到场', photo: 'only-fixture' }
  assert.equal(act('申请补偿', proof), undefined)
  assert.ok(act('申请补偿', proof))
  assert.deepEqual(fieldsFor(a, o, p), [])
  assert.equal(o.refund, '退款处理中')
})
test('原生地址仅回填地点，账号与家属电话不受影响', () => {
  assert.deepEqual(
    homeAddress(
      {
        cityName: '上海市',
        countyName: '浦东新区',
        detailInfo: '测试路',
        telNumber: '10000000000',
        userName: '家人',
      },
      ['上海'],
    ),
    { region: '上海', detail: '浦东新区 测试路' },
  )
  assert.throws(() => homeAddress({ cityName: '广州市' }, ['上海']))
})
test('订阅模板缺失时不调用，拒绝与失败不伪造授权', async () => {
  const denied = { requestSubscribeMessage: async ({ tmplIds }) => ({ [tmplIds[0]]: 'reject' }) }
  assert.match(await requestReminder(null, ''), /模板/)
  assert.match(await requestReminder(denied, 'fixture'), /未订阅/)
  assert.match(await requestReminder({}, 'fixture'), /未能/)
})
test('服务中交接 · 先核实，留原时段和独立计佣待办，收回旧人权限', async () => {
  const { handoverCandidates, coordinateHandover } = await import('../utils/staff.js')
  const { a, p, o, act, view } = started()
  const end = finish(o)
  const at = o.started + minute * 10
  o.grants = { identity: p.id }
  act('申请交接', { reason: '临时有事' }, at)
  const next = handoverCandidates(a, o, at)[0]
  assert.ok(next && next !== p)
  assert.ok(coordinateHandover(a, o, next.id, o.version, at, false))
  assert.ok(view())
  assert.ok(act('完成', { text: '未核实' }, end))
  assert.equal(coordinateHandover(a, o, next.id, o.version, at, true), undefined)
  assert.equal(finish(o), end)
  assert.equal(o.serviceHistory[0].to, at)
  assert.ok(o.commissionReview)
  assert.equal(view(), undefined)
  assert.deepEqual(fieldsFor(a, o, p), [])
  assert.deepEqual(o.grants, {})
  assert.equal(staffView(a, o, next).stage, 'active')
})
test('加时计费读取成交快照，按分钟或半小时，不自动进位', () => {
  for (const [unit, price, n, amount] of [
    [1, 1, 20, 2000],
    [30, 30, 1, 3000],
  ]) {
    const { a, o, act } = started()
    o.item.extraUnitMinutes = unit
    o.item.extra = price
    const from = finish(o)
    assert.ok(act('申请加时', { units: 0.5 }))
    assert.equal(act('申请加时', { units: n }), undefined)
    assert.equal(o.extra.minutes, unit * n)
    assert.equal(o.extra.amount, amount)
    approveExtra(a, o, '下单人')
    payExtra(a, o, '成功')
    assert.equal(finish(o), from + n * unit * minute)
  }
})
test('资料 · 审核到期、停用、读取失败和关单不能泄漏原资料', () => {
  const { a, p, o, act } = assigned()
  assert.ok(act('查看资料', { failed: true }))
  assert.ok(!o.access)
  p.until = o.start
  synchronize(a, o, Date.now(), o.start)
  assert.deepEqual(fieldsFor(a, o, p), [])
  p.until = 0
  synchronize(a, o, Date.now(), o.start)
  assert.ok(fieldsFor(a, o, p).length)
  p.disabled = true
  assert.deepEqual(fieldsFor(a, o, p), [])
  p.disabled = false
  cancel(a, o, '时间变化')
  assert.deepEqual(fieldsFor(a, o, p), [])
})
test('D03 · 缩小个人偏好不影响已接履约，收回平台权限则阻断', () => {
  const { p, o, sign, act } = assigned()
  p.region = '北京'
  p.preference = '仅主地区'
  assert.equal(qualified(p, o, finish(o)), false)
  assert.equal(sign(), undefined)
  p.blocked = ['halfday']
  assert.ok(act('验证', { code: o.code }))
  assert.equal(o.status, '待服务')
})
test('D13 · 实际开始后才进入加时段，未履行及部分履行逐段核实', () => {
  const { a, o, act } = started()
  const end = finish(o)
  for (let i = 0; i < 2; i++) {
    act('申请加时', { units: 1 })
    approveExtra(a, o, '下单人')
    payExtra(a, o, '成功')
  }
  act('中断', { reason: '中断' }, end + 10 * minute)
  assert.equal(o.segments[0].status, '部分履约待核实')
  assert.equal(o.segments[1].status, '未履行待核退')
  assert.ok(!o.segments[1].started)
  assert.ok(!o.completeAt)
})

test('A06 / B13 · 按本人绑定、审核与实时资格判断，休息不影响切端', () => {
  const { p } = build()
  const a = localAccount(p.user)
  a.application = p
  p.rest = true
  assert.equal(switchable(p, a), true)
  for (const patch of [
    { bound: false }, { status: '审核中' }, { status: '已驳回' }, { deleted: true },
    { user: null }, { user: 'other' }, { disabled: true }, { accountDisabled: true },
  ]) assert.equal(switchable({ ...p, ...patch }, a), false)
  for (const flag of ['accountDisabled', 'closed', 'disabled'])
    assert.equal(switchable(p, { ...a, [flag]: true }), false)
  assert.equal(p.rest, true)
})

test('双身份给家人预约后，即使恢复接单也不能指定、派发或承接本人订单', () => {
  const team = createTeam()
  const p = team.find(w => w.id === 'chen')
  const a = localAccount(p.user)
  a.team = team
  p.rest = true
  const patientId = saveFamily(a, { name: '测试家人', relation: '母亲' }).id
  const item = services.find(s => s.id === 'halfday')
  const draft = {
    key: 'family', item, price: item.price * 100, region: '上海', district: '浦东新区',
    days: 7, patientId, contact: '模拟家属', phone: '10000000000', start: now + day, location: '测试院区',
  }
  const { order } = submit(a, draft, quote(a, draft))
  assert.equal(order.patientId, patientId)
  assert.equal(order.owner, a.id)
  assert.equal(p.rest, true)
  p.rest = false
  assert.equal(available(a, draft, p), false)
  Object.assign(order, { payment: '已付款', status: '待确认' })
  assert.ok(dispatch(a, order, p.id))
  order.hold = p.id
  order.invitation = { id: 1, staff: p.id, until: Date.now() + minute }
  assert.equal(staffView(a, order, p), undefined)
  assert.ok(accept(a, order, p.id, 1))
  assert.equal(order.assigned, undefined)
})

test('D12 · 错码不开始，改正后只开始一次', () => {
  const { sign, act, o } = assigned()
  sign()
  const code = o.code
  assert.ok(act('验证', { code: '000000' }))
  assert.equal(o.status, '待服务')
  assert.equal(o.code, code)
  assert.equal(act('验证', { code }), undefined)
  assert.equal(o.status, '服务中')
  assert.ok(act('验证', { code }))
})
