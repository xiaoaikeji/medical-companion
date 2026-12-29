import { positiveInt, parseTimestamp } from './account-page.js'

export const quantity = value => positiveInt(value) && value <= 2147483647
export const validTime = value => parseTimestamp(value) !== null
export const planKeys = Object.freeze(['minutes', 'unit_minutes', 'unit_cents', 'units', 'payable', 'start_at', 'end_at'])

function check(value) {
  if (!value) throw new Error('请重新查看原预约和加时安排')
}

export function readPlan(raw) {
  check(raw && typeof raw === 'object' && !Array.isArray(raw))
  const plan = {}
  for (const key of planKeys) {
    check(Object.prototype.hasOwnProperty.call(raw, key))
    plan[key] = raw[key]
  }
  const { minutes, unit_minutes, unit_cents, units, payable, start_at, end_at } = plan
  check([minutes, unit_minutes, unit_cents, units, payable].every(quantity) &&
    minutes === unit_minutes * units && payable === unit_cents * units &&
    validTime(start_at) && validTime(end_at) && parseTimestamp(end_at) - parseTimestamp(start_at) === minutes * 60000)
  return Object.freeze(plan)
}
