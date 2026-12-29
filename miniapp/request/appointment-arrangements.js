import { nonEmptyText, nonNegativeInt, parseTimestamp, positiveInt, postAppointmentAction } from './account-page.js'

const ORDER_NUMBER = /^\d{12}$/
const REQUEST_STATES = new Set(['requested'])
const CHANGE_STATES = {
  agree: new Set(['applied']),
  decline: new Set(['kept', 'review']),
  decline_all: new Set(['kept', 'review', 'refund']),
}
const COORDINATION_STATES = {
  agree: new Set(['agreed']),
  decline: new Set(['declined']),
  reselect: new Set(['reselect']),
}
const RECEIPT_KEYS = ['taker_id', 'nickname', 'start_at', 'reply_due_at', 'difference', 'duplicates']

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)
const isZero = value => value === 0 && !Object.is(value, -0)

function ownOrderNumber(target) {
  return isRecord(target) && typeof target.number === 'string' && ORDER_NUMBER.test(target.number) ? target.number : null
}

function projectDuplicates(list, ownNumber) {
  if (!Array.isArray(list)) return null
  const seenIds = new Set()
  const seenNumbers = new Set()
  const items = []
  for (let i = 0; i < list.length; i += 1) {
    if (!hasOwn(list, i)) return null
    const item = list[i]
    if (!isRecord(item)) return null
    if (!hasOwn(item, 'order_id') || !hasOwn(item, 'number') || !hasOwn(item, 'version')) return null
    if (!positiveInt(item.order_id)) return null
    if (typeof item.number !== 'string' || !ORDER_NUMBER.test(item.number)) return null
    if (ownNumber !== null && item.number === ownNumber) return null
    if (!nonNegativeInt(item.version)) return null
    if (seenIds.has(item.order_id) || seenNumbers.has(item.number)) return null
    seenIds.add(item.order_id)
    seenNumbers.add(item.number)
    items.push({ order_id: item.order_id, number: item.number, version: item.version })
  }
  return items
}

function projectState(row, version, allowedStates) {
  if (row.version <= version || !hasOwn(row, 'state') || !allowedStates.has(row.state)) return null
  return { number: row.number, version: row.version, state: row.state }
}

function projectReceiptBase(row) {
  if (!RECEIPT_KEYS.every(key => hasOwn(row, key))) return null
  if (!positiveInt(row.taker_id) || !nonEmptyText(row.nickname)) return null
  const startMs = parseTimestamp(row.start_at)
  const dueMs = parseTimestamp(row.reply_due_at)
  if (startMs === null || dueMs === null || dueMs > startMs) return null
  if (!isZero(row.difference)) return null
  const duplicates = projectDuplicates(row.duplicates, row.number)
  if (!duplicates) return null
  return {
    number: row.number,
    version: row.version,
    taker_id: row.taker_id,
    nickname: row.nickname,
    start_at: row.start_at,
    reply_due_at: row.reply_due_at,
    difference: 0,
    duplicates,
  }
}

function buildResponsePayload(target, decision, statesByDecision, hasThirdArg, confirmedDuplicates) {
  if (typeof decision !== 'string' || !hasOwn(statesByDecision, decision)) {
    throw new Error('预约处理决定无效')
  }
  if (decision === 'agree') {
    if (!hasThirdArg) throw new Error('请先确认重复预约清单')
    const confirmed = projectDuplicates(confirmedDuplicates, ownOrderNumber(target))
    if (!confirmed) throw new Error('重复预约清单无效')
    return { decision: 'agree', confirmed_duplicates: confirmed }
  }
  if (hasThirdArg) throw new Error('当前决定不接受重复预约清单')
  return { decision }
}

export async function requestAppointmentChange(target, details) {
  if (!isRecord(details) || Object.keys(details).length !== 2 || !hasOwn(details, 'kind')) {
    throw new Error('预约变更参数无效')
  }
  let payload
  if (details.kind === 'replace') {
    if (!hasOwn(details, 'reason') || typeof details.reason !== 'string') {
      throw new Error('换人原因无效')
    }
    const reason = details.reason.trim()
    if (!reason || Array.from(reason).length > 300 || /(?:\d[\s-]*){7}/.test(reason)) throw new Error('请简述换人原因，勿填写证件号或联系方式')
    payload = { kind: 'replace', reason }
  } else if (details.kind === 'reschedule') {
    if (!hasOwn(details, 'start_at')) throw new Error('改期时间无效')
    const ms = parseTimestamp(details.start_at)
    if (ms === null || ms % 60000 !== 0) throw new Error('改期时间无效')
    payload = { kind: 'reschedule', start_at: details.start_at }
  } else {
    throw new Error('预约变更参数无效')
  }
  return postAppointmentAction(target, 'change/request', payload, (row, version) => projectState(row, version, REQUEST_STATES))
}

export async function receiveAppointmentChange(target) {
  return postAppointmentAction(target, 'change/receipt', {}, row => {
    const base = projectReceiptBase(row)
    if (!base || !hasOwn(row, 'previous_start') || !hasOwn(row, 'previous_person')) return null
    if (parseTimestamp(row.previous_start) === null) return null
    if (row.previous_person !== null && !positiveInt(row.previous_person)) return null
    return { ...base, previous_start: row.previous_start, previous_person: row.previous_person }
  })
}

export async function receiveAppointmentCoordination(target) {
  return postAppointmentAction(target, 'coordination/receipt', {}, row => {
    const base = projectReceiptBase(row)
    if (!base || !hasOwn(row, 'price') || !hasOwn(row, 'amount_due')) return null
    if (!positiveInt(row.price) || row.amount_due !== null) return null
    return { ...base, price: row.price, amount_due: null }
  })
}

export async function respondAppointmentChange(target, decision, confirmedDuplicates) {
  const payload = buildResponsePayload(target, decision, CHANGE_STATES, arguments.length > 2, confirmedDuplicates)
  return postAppointmentAction(target, 'change/response', payload, (row, version) => projectState(row, version, CHANGE_STATES[decision]))
}

export async function respondAppointmentCoordination(target, decision, confirmedDuplicates) {
  const payload = buildResponsePayload(target, decision, COORDINATION_STATES, arguments.length > 2, confirmedDuplicates)
  return postAppointmentAction(target, 'coordination/response', payload, (row, version) => projectState(row, version, COORDINATION_STATES[decision]))
}
