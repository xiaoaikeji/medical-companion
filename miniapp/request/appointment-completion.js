import { parseTimestamp, postAppointmentAction } from './account-page.js'

function completionReceipt(row, version, state, from, until, allowEqual) {
  if (row.version <= version || row.state !== state) return null
  if (!['state', from, until].every(key => Object.prototype.hasOwnProperty.call(row, key))) return null
  const first = parseTimestamp(row[from])
  const last = parseTimestamp(row[until])
  if (first === null || last === null || (allowEqual ? first > last : first >= last)) return null
  return { number: row.number, version: row.version, state, [from]: row[from], [until]: row[until] }
}

// Agreement can fall within the last millisecond of service. It never confirms completion.
export async function agreeAppointmentEarlyEnd(target) {
  if (arguments.length > 1) throw new Error('请核对提前结束申请')
  return postAppointmentAction(target, 'completion/early_agreement', {}, (row, version) =>
    completionReceipt(row, version, 'in_service', 'early_agreed_at', 'expected_end_at', true))
}

export async function confirmAppointmentCompletion(target) {
  if (arguments.length > 1) throw new Error('请核对完单申请')
  return postAppointmentAction(target, 'completion/confirm', {}, (row, version) =>
    completionReceipt(row, version, 'completed', 'completed_at', 'review_due_at', false))
}
