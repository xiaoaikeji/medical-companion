import test from 'node:test'
import assert from 'node:assert/strict'
import { projectInvitation, projectAssignment, projectStaffPage } from '../request/staff-projection.js'

const T1 = '2026-12-29T02:00:00.000Z'
const T2 = '2026-12-29T03:00:00.000Z'
const bizNo = seq => '261229' + String(seq).padStart(6, '0')

const baseRow = (seq = 1, overrides = {}) => ({
  number: bizNo(seq),
  attempt_no: bizNo(seq + 100),
  version: 0,
  service: '门诊陪同',
  start_at: T1,
  area: '示例区',
  hospital: '示例医院',
  ...overrides,
})

const invitation = (seq = 1, overrides = {}) => baseRow(seq, {
  deadline: T2,
  patient: '张＊＊',
  commission: { cents: 12000, mode: 'fixed', rate_bps: null, settle_days: 7 },
  ...overrides,
})

const assignment = (seq = 1, overrides = {}) => baseRow(seq, {
  status: 'scheduled',
  ...overrides,
})

const assignmentDetail = (seq = 1, overrides = {}) => assignment(seq, {
  patient: '张某',
  contact: { name: '李某', phone: '13800000000', secret: 'drop' },
  address: '示例路 1 号',
  arrival: { state: 'confirmed', arrived_at: T1, late_minutes: 0, report_at: T2, blocked: false, internal: 1 },
  started_at: T2,
  feedback_required: true,
  ...overrides,
})

test('projects invitations with strict masking commission rules and strips sensitive fields', () => {
  assert.deepEqual(projectInvitation(invitation(1, {
    id: 99, contact: { name: '李某', phone: '13800000000' }, address: 'secret',
    commission: { cents: 12000, mode: 'fixed', rate_bps: null, settle_days: 7, extra: true },
  })), invitation(1))
  assert.deepEqual(projectInvitation(invitation(2, {
    patient: 'A＊＊', hospital: null, commission: null,
  })), invitation(2, { patient: 'A＊＊', hospital: null, commission: null }))
  assert.deepEqual(projectInvitation(invitation(3, {
    patient: '＊＊', commission: { cents: 0, mode: 'rate', rate_bps: 10000, settle_days: null },
  })), invitation(3, { patient: '＊＊', commission: { cents: 0, mode: 'rate', rate_bps: 10000, settle_days: null } }))

  assert.equal(projectInvitation(null), null)
  assert.equal(projectInvitation(invitation(1, { patient: '张三' })), null)
  assert.equal(projectInvitation(invitation(1, { patient: '张**' })), null)
  assert.equal(projectInvitation(invitation(1, { patient: '张三＊＊' })), null)
  assert.equal(projectInvitation(invitation(1, { version: -0 })), null)
  assert.equal(projectInvitation(invitation(1, { area: '示例\n区' })), null)
  assert.equal(projectInvitation(invitation(1, { start_at: '2026-12-29T02:00:00Z' })), null)
  assert.equal(projectInvitation(invitation(1, { deadline: '2026-02-30T02:00:00.000Z' })), null)
  assert.equal(projectInvitation(invitation(1, { commission: { cents: 100, mode: 'fixed', rate_bps: 0, settle_days: 1 } })), null)
  assert.equal(projectInvitation(invitation(1, { commission: { cents: 100, mode: 'rate', rate_bps: 10001, settle_days: 1 } })), null)
  assert.equal(projectInvitation(invitation(1, { commission: { cents: -0, mode: 'fixed', rate_bps: null, settle_days: 1 } })), null)
  const { deadline: _d, ...noDeadline } = invitation(1)
  assert.equal(projectInvitation(noDeadline), null)
})

test('projects assignment lists and details with nested whitelist validation', () => {
  for (const status of ['pending_confirmation', 'scheduled', 'in_service']) {
    assert.deepEqual(projectAssignment(assignmentDetail(1, { id: 5, status })), assignment(1, { status }))
  }
  assert.deepEqual(projectAssignment(assignmentDetail(2), true), {
    ...assignment(2),
    patient: '张某',
    contact: { name: '李某', phone: '13800000000' },
    address: '示例路 1 号',
    arrival: { state: 'confirmed', arrived_at: T1, late_minutes: 0, report_at: T2, blocked: false },
    started_at: T2,
    feedback_required: true,
  })
  for (const state of ['pending', 'rejected', 'confirmed', 'started']) {
    const projected = projectAssignment(assignmentDetail(3, {
      address: null,
      started_at: null,
      arrival: { state, arrived_at: null, late_minutes: null, report_at: null, blocked: true },
    }), true)
    assert.equal(projected.arrival.state, state)
  }
  assert.equal(projectAssignment(assignmentDetail(4, { arrival: null }), true).arrival, null)

  assert.equal(projectAssignment(assignment(1), 'yes'), null)
  assert.equal(projectAssignment(assignment(1, { status: 'completed' })), null)
  assert.equal(projectAssignment(assignment(1), true), null)
  assert.equal(projectAssignment(assignmentDetail(1, { contact: { name: '李\t某', phone: '13800000000' } }), true), null)
  assert.equal(projectAssignment(assignmentDetail(1, { arrival: { state: 'pending', arrived_at: null, late_minutes: -0, report_at: null, blocked: false } }), true), null)
  assert.equal(projectAssignment(assignmentDetail(1, { arrival: { state: 'other', arrived_at: null, late_minutes: null, report_at: null, blocked: false } }), true), null)
  assert.equal(projectAssignment(assignmentDetail(1, { started_at: 'bad' }), true), null)
})

test('projects staff pages preserving order without ids and rejects bad pagination', () => {
  const invitedItems = Array.from({ length: 20 }, (_, i) => invitation(i % 2 === 0 ? 50 - i : 10 + i, { id: 900 - i, contact: 'drop' }))
  const page = projectStaffPage({ items: invitedItems, next_before_id: 20, debug: true }, true, 30)
  assert.equal(page.items.length, 20)
  assert.equal(page.next_before_id, 20)
  assert.equal(page.items[0].number, bizNo(50))
  assert.equal(page.items[1].number, bizNo(11))
  assert.equal('id' in page.items[0], false)
  assert.equal('contact' in page.items[0], false)

  const assignPage = projectStaffPage({ items: [assignmentDetail(7, { id: 9 })], next_before_id: null }, false)
  assert.deepEqual(assignPage, { items: [assignment(7)], next_before_id: null })
  assert.deepEqual(projectStaffPage({ items: [], next_before_id: null }, true), { items: [], next_before_id: null })

  assert.equal(projectStaffPage({ items: [], next_before_id: null }, 'true'), null)
  assert.equal(projectStaffPage({ items: [], next_before_id: null }, true, 0), null)
  assert.equal(projectStaffPage({ items: Array.from({ length: 21 }, (_, i) => invitation(i + 1)), next_before_id: null }, true), null)
  assert.equal(projectStaffPage({ items: new Array(1), next_before_id: null }, true), null)
  assert.equal(projectStaffPage({ items: [invitation(1), invitation(1)], next_before_id: null }, true), null)
  assert.equal(projectStaffPage({ items: [invitation(1)], next_before_id: 1 }, true), null)
  assert.equal(projectStaffPage({ items: invitedItems, next_before_id: 30 }, true, 30), null)
  assert.equal(projectStaffPage({ items: [invitation(1, { patient: '张三' })], next_before_id: null }, true), null)
})

test('booking place fields accept multiline text as LF in lists and details, and nothing else loosens', () => {
  const row = assignmentDetail(1, { hospital: '示例医院\r\n示例路 1 号\n门诊楼', address: '示例小区\r\n2 栋' })
  const hospital = '示例医院\n示例路 1 号\n门诊楼'
  const detail = projectAssignment(row, true)
  assert.equal(detail.hospital, hospital)
  assert.equal(detail.address, '示例小区\n2 栋')
  assert.equal(projectStaffPage({ items: [row], next_before_id: null }, false).items[0].hospital, hospital)
  assert.equal(projectInvitation(invitation(1, { hospital: '甲\r\n乙' })).hospital, '甲\n乙')

  for (const value of ['甲\u0000乙', '甲\t乙', '甲\r乙', '甲\r\r\n乙', '甲\u007F乙', '甲\u0085乙', '\r\n', ' \n ', 1]) {
    assert.equal(projectInvitation(invitation(1, { hospital: value })), null)
    assert.equal(projectAssignment(assignment(1, { hospital: value })), null)
    assert.equal(projectAssignment(assignmentDetail(1, { address: value }), true), null)
  }
  for (const overrides of [
    { service: '甲\n乙' }, { area: '甲\r\n乙' }, { patient: '甲\n乙' }, { remark: '甲\n乙' },
    { contact: { name: '甲\n乙', phone: '13800000000' } }, { contact: { name: '甲', phone: '138\r\n' } },
  ]) {
    assert.equal(projectAssignment(assignmentDetail(1, overrides), true), null)
  }
})

test('a booking note belongs only to the current assignment detail', () => {
  const row = assignmentDetail(2, { remark: '到院后联系' })
  assert.equal(projectAssignment(row, true).remark, row.remark)
  assert.equal('remark' in projectAssignment(row), false)
  for (const remark of [null, '', '长'.repeat(301), {}]) {
    assert.equal(projectAssignment({ ...row, remark }, true), null)
  }
})
