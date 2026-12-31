import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { localTime } from '../utils/format.js'

const code = readFileSync(new URL('../pages/staff/live-leave.js', import.meta.url), 'utf8')
  .replace(/^import [\s\S]*? from '[^']+'\s*$/gm, '')
  .replace(/^export /gm, '')
const { projectExitOrder } = runInNewContext(code + '\n;({ projectExitOrder })', { localTime })

const target = { number: '270201999999', attempt_no: '270201123789' }
const order = overrides => ({
  ...target, version: 3, status: 'scheduled', service: '门诊陪同', area: '示例区',
  hospital: '示例医院', start_at: '2027-02-01T01:00:00.000Z', started_at: null, ...overrides,
})

test('the exit page accepts a multiline booking hospital and keeps other fields strict', () => {
  const view = projectExitOrder(order({ hospital: '示例医院\r\n门诊楼' }), target).view
  assert.equal(view.hospital, '示例医院\n门诊楼')
  assert.equal(view.locationText, '示例区 · 示例医院\n门诊楼')
  assert.equal(projectExitOrder(order({ hospital: null }), target).view.hospital, null)
  for (const hospital of ['甲\t乙', '甲\r乙', '甲\u0000', '\n', 1]) {
    assert.equal(projectExitOrder(order({ hospital }), target), null)
  }
  assert.equal(projectExitOrder(order({ area: '示例\n区' }), target), null)
  assert.equal(projectExitOrder(order({ service: '门诊\r\n陪同' }), target), null)
})
