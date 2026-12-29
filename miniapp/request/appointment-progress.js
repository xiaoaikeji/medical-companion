import { nonNegativeInt, parseTimestamp, readAccountItem } from './account-page.js'

const ORDER_NUMBER = /^\d{12}$/
const COMPLETION_LABELS = {
  pending_completion: new Set(['待用户确认完成']),
  completed: new Set(['已完成', '提前结束，已处理']),
}

const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)
const validNullableTime = value => value === null || parseTimestamp(value) !== null

function assertOrderNumber(number) {
  if (typeof number !== 'string' || !ORDER_NUMBER.test(number)) {
    throw new Error('预约编号无效，请重新进入')
  }
}

function projectStepList(value) {
  if (!Array.isArray(value)) return null
  const seen = new Set()
  const list = []
  for (let i = 0; i < value.length; i += 1) {
    if (!(i in value)) return null
    const step = value[i]
    if ((step !== 1 && step !== 2) || seen.has(step)) return null
    seen.add(step)
    list.push(step)
  }
  return { list, set: seen }
}

function matchesChecklist(progress, required, missing, pending) {
  if (!required.length) return progress === 'none'
  if (missing.length) return progress === 'missing'
  if (pending.length) return progress === 'waiting' || progress === 'consent'
  return progress === 'ready'
}

function projectMaterials(data, expectedNumber) {
  const keys = ['number', 'version', 'progress', 'required', 'missing', 'pending', 'due_at']
  for (let i = 0; i < keys.length; i += 1) {
    if (!hasOwn(data, keys[i])) return null
  }
  if (data.number !== expectedNumber || !nonNegativeInt(data.version)) return null
  if (!validNullableTime(data.due_at)) return null

  const required = projectStepList(data.required)
  const missing = projectStepList(data.missing)
  const pending = projectStepList(data.pending)
  if (!required || !missing || !pending) return null
  if (!matchesChecklist(data.progress, required.list, missing.list, pending.list)) return null
  for (let i = 0; i < missing.list.length; i += 1) {
    if (!required.set.has(missing.list[i])) return null
  }
  for (let i = 0; i < pending.list.length; i += 1) {
    if (!required.set.has(pending.list[i])) return null
  }

  return {
    number: data.number,
    version: data.version,
    progress: data.progress,
    required: required.list,
    missing: missing.list,
    pending: pending.list,
    due_at: data.due_at,
  }
}

function projectCompletion(data, expectedNumber) {
  const keys = [
    'number', 'version', 'state', 'label',
    'ended_at', 'due_at', 'completed_at', 'review_due_at',
    'after_sales', 'paused',
  ]
  for (let i = 0; i < keys.length; i += 1) {
    if (!hasOwn(data, keys[i])) return null
  }
  if (data.number !== expectedNumber || !nonNegativeInt(data.version)) return null
  if (typeof data.state !== 'string' || !hasOwn(COMPLETION_LABELS, data.state)) return null
  if (typeof data.label !== 'string' || !COMPLETION_LABELS[data.state].has(data.label)) return null
  const ended = parseTimestamp(data.ended_at)
  if (ended === null || !validNullableTime(data.due_at)) return null
  if (!validNullableTime(data.completed_at) || !validNullableTime(data.review_due_at)) return null
  const completed = data.state === 'completed'
  if (data.after_sales !== completed || typeof data.paused !== 'boolean') return null
  if (completed) {
    if (data.completed_at === null || parseTimestamp(data.completed_at) < ended || data.paused || data.due_at !== null) return null
  } else if (data.completed_at !== null || data.review_due_at !== null || data.paused !== (data.due_at === null)) {
    return null
  }

  return {
    number: data.number,
    version: data.version,
    state: data.state,
    label: data.label,
    ended_at: data.ended_at,
    due_at: data.due_at,
    completed_at: data.completed_at,
    review_due_at: data.review_due_at,
    after_sales: data.after_sales,
    paused: data.paused,
  }
}

export async function readAppointmentMaterials(number) {
  assertOrderNumber(number)
  return readAccountItem('appointments/' + number + '/materials', '预约材料进度', data => projectMaterials(data, number))
}

export async function readAppointmentCompletion(number) {
  assertOrderNumber(number)
  return readAccountItem('appointments/' + number + '/completion', '服务完成进度', data => projectCompletion(data, number))
}
