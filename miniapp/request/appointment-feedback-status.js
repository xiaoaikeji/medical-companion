import { profile } from '../store/session.js'
import { nonEmptyText, nonNegativeInt, readAccountItem } from './account-page.js'

const exact = (row, names) => row !== null && typeof row === 'object' && !Array.isArray(row) &&
  Object.keys(row).length === names.length && names.every(name => Object.prototype.hasOwnProperty.call(row, name))

// The status is valid only beside the matching completion revision. Neither
// submission nor profile ownership permits reading any protected content.
export async function readAppointmentFeedbackStatus(target) {
  if (arguments.length !== 1 || !exact(target, ['owner', 'number', 'version'])) throw new Error('请重新核对原预约')
  const { owner, number, version } = target
  if (!nonEmptyText(owner) || owner !== profile.value?.user_no || typeof number !== 'string' ||
      !/^\d{12}$/.test(number) || !nonNegativeInt(version)) throw new Error('请重新核对账号和原预约')
  return readAccountItem('appointments/' + number + '/feedback/status', '服务反馈进度', row => {
    if (!exact(row, ['number', 'version', 'required', 'status', 'access']) || row.number !== number ||
        !nonNegativeInt(row.version) || row.version !== version || typeof row.required !== 'boolean') return null
    const { required, status, access } = row
    if (!(status === 'submitted' && access === 'unverified') &&
        !(status === 'skipped' && !required && access === 'not_applicable')) return null
    return Object.freeze({ number, version, required, status, access })
  })
}
