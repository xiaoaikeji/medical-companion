import test from 'node:test'
import assert from 'node:assert/strict'
import { staffMoney, fundChange, invitationTime, taskLabel } from '../utils/staff-display.js'

test('D01 / D02 / D09 · 邀请剩余时间向上取秒，5 分钟内强调，不在整小时归零', () => {
  const now = 1000
  assert.deepEqual(invitationTime(now + 300001, now), { label: '剩余 05:01', urgent: false })
  assert.deepEqual(invitationTime(now + 300000, now), { label: '剩余 05:00', urgent: true })
  assert.equal(invitationTime(now + 3600000, now).label, '剩余 60:00')
  assert.equal(invitationTime(now + 1, now).label, '剩余 00:01')
  assert.equal(taskLabel({ restricted: true, extra: {} }), '资格复核')
  assert.equal(taskLabel({ warning: '取消待核实，暂不能开始' }), '取消待核实')
})

test('E19–E22 · 分只转换一次，零、未知与带符号金额分开', () => {
  assert.equal(staffMoney(0), '¥0.00')
  assert.equal(staffMoney(-1), '−¥0.01')
  assert.equal(staffMoney(-10000), '−¥100.00')
  assert.equal(staffMoney(1027240), '¥10,272.40')
  assert.equal(staffMoney(123456789, ''), '1,234,567.89')
  for (const value of [undefined, null, NaN, '0', 0.1]) assert.equal(staffMoney(value), '—')
})

test('E20 · 冻结、打款、解冻分清可用和冻结，不改变原账', () => {
  const frozen = Object.freeze({ free: -10000, frozen: 10000 })
  const paid = Object.freeze({ free: 0, frozen: -10000 })
  assert.deepEqual(fundChange(frozen), { amount: '−¥100.00', note: '可用转冻结，尚未打款' })
  assert.deepEqual(fundChange(paid), { amount: '−¥100.00', note: '从冻结款打款，可用余额不变' })
  assert.equal(frozen.free + paid.free, -10000)
  assert.equal(frozen.frozen + paid.frozen, 0)
  assert.equal(fundChange({ free: 10000, frozen: -10000 }).amount, '+¥100.00')
  assert.equal(fundChange({ free: -10000, frozen: 0 }).amount, '−¥100.00')
})
