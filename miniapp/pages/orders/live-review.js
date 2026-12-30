import { computed, ref, shallowRef } from 'vue'
import { localTime } from '@/utils/format.js'
import { parseTimestamp } from '@/request/account-page.js'
import { readAppointmentReview } from '@/request/appointment-feedback.js'
import { submitAppointmentReview } from '@/request/appointment-reviews.js'
import { useBuyerOrder } from './buyer-order.js'

let keySeq = 0

function createIntentKey() {
  let rand = ''
  if (typeof globalThis !== 'undefined' && typeof globalThis.crypto?.getRandomValues === 'function') {
    const bytes = new Uint8Array(8)
    globalThis.crypto.getRandomValues(bytes)
    for (let i = 0; i < bytes.length; i += 1) {
      rand += bytes[i].toString(16).padStart(2, '0')
    }
  } else {
    rand = (Math.random().toString(36).slice(2) + Math.random().toString(36).slice(2) + '00000000').slice(0, 12)
  }
  return ('r' + (++keySeq).toString(36) + '_' + rand).slice(0, 24)
}

function projectReviewState(data) {
  const dueAtMs = parseTimestamp(data.due_at)
  if (dueAtMs === null) throw new Error('评价信息未获确认')
  if (data.review === null) {
    if (data.version !== 0) throw new Error('评价信息未获确认')
    return {
      number: data.number,
      reviewVersion: 0,
      dueAtMs,
      dueAt: localTime(dueAtMs),
      review: null,
    }
  }
  if (!Number.isSafeInteger(data.version) || data.version < 1) throw new Error('评价信息未获确认')
  const row = data.review
  const editUntilMs = row.edit_until === null ? null : parseTimestamp(row.edit_until)
  if (row.edit_until !== null && editUntilMs === null) throw new Error('评价信息未获确认')
  return {
    number: data.number,
    reviewVersion: data.version, // Never confuse with ctx.target.version (order version).
    dueAtMs,
    dueAt: localTime(dueAtMs),
    review: {
      rating: row.rating,
      content: row.content || '',
      status: row.status,
      edits: row.edits,
      editUntilMs,
      editUntil: editUntilMs === null ? '' : localTime(editUntilMs),
      photoCount: row.photo_count,
      issues: [...row.issues],
      message: row.message || '',
    },
  }
}

function assessReview(state, nowMs) {
  if (!state) return { mode: 'none', canSubmit: false, reason: '' }
  if (!state.review) {
    if (state.reviewVersion !== 0 || state.dueAtMs === null) {
      return { mode: 'none', canSubmit: false, reason: '评价状态待核实，请重新加载' }
    }
    return nowMs < state.dueAtMs
      ? { mode: 'create', canSubmit: true, reason: '' }
      : { mode: 'expired', canSubmit: false, reason: '已过首次评价期限' }
  }
  const r = state.review
  if (r.status === '已隐藏') return { mode: 'readonly', canSubmit: false, reason: '评价已隐藏，暂不支持修改' }
  const hasIssues = r.issues.length > 0
  const withinEditWindow = r.status === '已公开' && r.edits === 0 && r.editUntilMs !== null && nowMs < r.editUntilMs
  if (r.photoCount > 0) {
    if (hasIssues) return { mode: 'photo-blocked', canSubmit: false, reason: '当前评价含图片，暂不支持仅文字更正' }
    if (withinEditWindow) return { mode: 'photo-blocked', canSubmit: false, reason: '当前评价含图片，暂不支持仅文字修改' }
    if (r.status === '待检测') return { mode: 'readonly', canSubmit: false, reason: '内容检测中，暂不支持修改' }
    if (r.status === '检测异常') return { mode: 'readonly', canSubmit: false, reason: '检测结果异常，请稍后刷新查看' }
    return { mode: 'readonly', canSubmit: false, reason: r.edits >= 1 ? '已使用修改机会' : '修改期限已过' }
  }
  if (hasIssues) return { mode: 'correct', canSubmit: true, reason: '' }
  if (r.status === '待检测') return { mode: 'readonly', canSubmit: false, reason: '内容检测中，暂不支持修改' }
  if (r.status === '检测异常') return { mode: 'readonly', canSubmit: false, reason: '检测结果异常，请稍后刷新查看' }
  if (withinEditWindow) return { mode: 'edit', canSubmit: true, reason: '' }
  return { mode: 'readonly', canSubmit: false, reason: r.edits >= 1 ? '已使用修改机会' : '修改期限已过' }
}

function confirmedNotice(status, mode) {
  const action = mode === 'create' ? '评价已提交' : mode === 'correct' ? '更正已提交' : '修改已提交'
  if (status === '已公开') return action + '，当前已公开'
  if (status === '待检测') return action + '，当前待检测'
  if (status === '检测异常') return '已读取最新结果，请按提示更正'
  if (status === '已隐藏') return '已读取最新结果，当前评价已隐藏'
  return '已读取最新评价状态'
}

export function useLiveReview(options = {}) {
  const now = typeof options.now === 'function' ? options.now : () => Date.now()
  const makeKey = typeof options.createKey === 'function' ? options.createKey : createIntentKey

  const order = shallowRef(null)
  const record = shallowRef(null)
  const checkedAt = ref(null)
  const editing = ref(false)
  const confirming = ref(false)
  const submitting = ref(false)
  const needsRefresh = ref(false)
  const draftRating = ref(0)
  const draftContent = ref('')
  const error = ref('')
  const notice = ref('')

  let writeToken = 0
  let activeWrite = 0
  let pendingConfirm = null
  let pendingVerify = null
  let preserveVerifyOnReset = false

  function markUncertain(msg) {
    confirming.value = false
    pendingConfirm = null
    editing.value = false
    needsRefresh.value = true
    error.value = msg
    notice.value = ''
  }

  function reset() {
    activeWrite = 0
    pendingConfirm = null
    if (!preserveVerifyOnReset) pendingVerify = null
    order.value = null
    record.value = null
    checkedAt.value = null
    editing.value = false
    confirming.value = false
    submitting.value = false
    needsRefresh.value = false
    draftRating.value = 0
    draftContent.value = ''
    error.value = ''
    notice.value = ''
  }

  async function load(ctx) {
    if (!ctx?.row || !ctx?.target || ctx.row.number !== ctx.target.number) {
      throw new Error('订单信息未获确认')
    }
    const completedMs = ctx.row.status === 'completed' ? parseTimestamp(ctx.row.completed_at) : null
    if (completedMs === null) {
      pendingVerify = null
      order.value = { no: ctx.row.number, name: ctx.row.service_name, completed: '', eligible: false }
      record.value = null
      checkedAt.value = now()
      return
    }
    let data
    try {
      data = await ctx.request(readAppointmentReview, ctx.target.number)
    } catch (err) {
      if (!ctx.current()) return
      throw err
    }
    if (!ctx.current()) return
    if (!data || data.number !== ctx.target.number) throw new Error('评价信息未获确认')
    const projected = projectReviewState(data)
    const check = pendingVerify
    pendingVerify = null
    order.value = { no: ctx.row.number, name: ctx.row.service_name, completed: localTime(completedMs), eligible: true }
    record.value = projected
    checkedAt.value = now()
    draftRating.value = 0
    draftContent.value = ''
    editing.value = false
    confirming.value = false
    pendingConfirm = null
    needsRefresh.value = false
    error.value = ''
    notice.value = ''
    if (check && check.owner === ctx.target.owner && check.number === ctx.target.number) {
      if (!projected.review || projected.reviewVersion < check.expectedReviewVersion) {
        markUncertain('最新评价状态尚未确认，请重新加载核对')
      } else if (projected.reviewVersion > check.expectedReviewVersion) {
        notice.value = '已读取最新评价状态，请核对当前内容'
      } else if (projected.review.rating !== check.rating || projected.review.content !== check.content ||
                 projected.review.photoCount !== 0) {
        markUncertain('最新评价与提交不一致，请重新加载核对')
      } else {
        notice.value = confirmedNotice(projected.review.status, check.mode)
      }
    }
  }

  const scope = useBuyerOrder(reset, load)

  const review = computed(() => record.value?.review || null)
  const dueAt = computed(() => record.value?.dueAt || '')
  const version = computed(() => record.value?.reviewVersion ?? 0)
  const assessment = computed(() => assessReview(record.value, checkedAt.value ?? now()))
  const mode = computed(() => assessment.value.mode)
  const canSubmit = computed(() => !needsRefresh.value && assessment.value.canSubmit)
  const reason = computed(() => assessment.value.reason)
  const formVisible = computed(() => canSubmit.value && (mode.value === 'create' || editing.value))
  const formTitle = computed(() => (mode.value === 'correct' ? '更正评价' : mode.value === 'edit' ? '修改评价' : '本次服务体验'))
  const submitLabel = computed(() => (mode.value === 'correct' ? '提交更正' : mode.value === 'edit' ? '提交修改' : '提交评价'))
  const confirmText = computed(() => (
    mode.value === 'correct'
      ? '确认重新提交更正（' + draftRating.value + ' 星）？'
      : mode.value === 'edit'
        ? '确认提交修改（' + draftRating.value + ' 星）？常规修改仅限一次。'
        : '确认提交 ' + draftRating.value + ' 星评价？'
  ))
  const statusText = scope.message
  const failed = scope.failed

  function reload() {
    if (submitting.value || activeWrite !== 0) return
    return scope.reload()
  }

  function beginEdit() {
    const ctx = scope.context.value
    if (!ctx || !ctx.current() || submitting.value || needsRefresh.value || !record.value?.review) return
    checkedAt.value = now()
    const state = assessReview(record.value, checkedAt.value)
    if (!state.canSubmit || (state.mode !== 'edit' && state.mode !== 'correct')) {
      error.value = state.reason || '当前暂不可修改评价'
      return
    }
    draftRating.value = record.value.review.rating
    draftContent.value = record.value.review.content
    editing.value = true
    confirming.value = false
    pendingConfirm = null
    error.value = ''
    notice.value = ''
  }

  function cancelEdit() {
    if (submitting.value) return
    editing.value = false
    confirming.value = false
    pendingConfirm = null
    draftRating.value = 0
    draftContent.value = ''
    error.value = ''
  }

  function setRating(stars) {
    if (submitting.value || needsRefresh.value) return
    if (!Number.isSafeInteger(stars) || stars < 1 || stars > 5) return
    if (draftRating.value === stars) return
    draftRating.value = stars
    confirming.value = false
    pendingConfirm = null
    error.value = ''
  }

  function setContent(value) {
    if (submitting.value || needsRefresh.value) return
    const next = typeof value === 'string' ? value : ''
    if (draftContent.value === next) return
    draftContent.value = next
    confirming.value = false
    pendingConfirm = null
    error.value = ''
  }

  function cancelConfirm() {
    if (submitting.value) return
    confirming.value = false
    pendingConfirm = null
  }

  function requestConfirm() {
    const ctx = scope.context.value
    if (!ctx || !ctx.current() || submitting.value || activeWrite !== 0 || needsRefresh.value) return
    const nowMs = now()
    checkedAt.value = nowMs
    const state = assessReview(record.value, nowMs)
    if (!state.canSubmit || (state.mode !== 'create' && !editing.value)) {
      error.value = state.reason || '当前暂不可提交评价'
      return
    }
    if (!Number.isSafeInteger(draftRating.value) || draftRating.value < 1 || draftRating.value > 5) {
      error.value = '请选择 1 至 5 星'
      return
    }
    pendingConfirm = {
      ctx,
      orderVersion: ctx.target.version,
      reviewVersion: record.value.reviewVersion,
      mode: state.mode,
      rating: draftRating.value,
      content: draftContent.value.trim(),
    }
    error.value = ''
    notice.value = ''
    confirming.value = true
  }

  async function confirmSubmit() {
    const ctx = scope.context.value
    if (!ctx || !ctx.current()) return
    if (submitting.value || activeWrite !== 0 || needsRefresh.value) return
    if (!confirming.value || !pendingConfirm) return
    if (
      pendingConfirm.ctx !== ctx ||
      pendingConfirm.orderVersion !== ctx.target.version ||
      !record.value ||
      pendingConfirm.reviewVersion !== record.value.reviewVersion ||
      pendingConfirm.rating !== draftRating.value ||
      pendingConfirm.content !== draftContent.value.trim()
    ) {
      confirming.value = false
      pendingConfirm = null
      error.value = '评价内容已变化，请重新确认'
      return
    }
    const nowMs = now()
    checkedAt.value = nowMs
    const state = assessReview(record.value, nowMs)
    if (!state.canSubmit || state.mode !== pendingConfirm.mode) {
      confirming.value = false
      pendingConfirm = null
      error.value = state.reason || '当前暂不可提交评价'
      return
    }

    const token = ++writeToken
    activeWrite = token
    submitting.value = true
    error.value = ''
    notice.value = ''
    const snap = pendingConfirm
    const expectedReviewVersion = snap.reviewVersion + 1
    const details = {
      review_version: snap.reviewVersion,
      key: makeKey(),
      rating: snap.rating,
      ...(snap.content ? { content: snap.content } : {}),
    }

    let verify = null
    try {
      const receipt = await ctx.request(submitAppointmentReview, ctx.target, details)
      if (!ctx.current() || activeWrite !== token) return
      const validReceipt =
        receipt &&
        typeof receipt === 'object' &&
        receipt.number === ctx.target.number &&
        receipt.review_version === expectedReviewVersion &&
        receipt.rating === snap.rating &&
        Number.isSafeInteger(receipt.version) &&
        receipt.version >= snap.orderVersion
      if (!validReceipt) {
        markUncertain('提交结果未确认，请先重新加载核对最新评价状态')
        return
      }
      verify = {
        owner: ctx.target.owner,
        number: ctx.target.number,
        expectedReviewVersion,
        rating: snap.rating,
        content: snap.content,
        mode: snap.mode,
      }
    } catch (err) {
      if (!ctx.current() || activeWrite !== token) return
      confirming.value = false
      pendingConfirm = null
      if (
        err?.statusCode === 403 ||
        err?.statusCode === 404 ||
        ['role_changed', 'role_unavailable', 'staff_unavailable'].includes(err?.code)
      ) {
        ctx.deny()
        return
      }
      if (err?.statusCode === 409) {
        markUncertain('订单或评价状态已变化，请重新加载后再操作')
        return
      }
      if (err?.statusCode === 400 || err?.statusCode === 422) {
        error.value = '评价未能提交，请检查内容或重新加载后重试'
        return
      }
      markUncertain('提交结果未确认，请先重新加载核对最新评价状态，切勿重复提交')
      return
    } finally {
      if (ctx.current() && activeWrite === token) {
        activeWrite = 0
        submitting.value = false
      }
    }

    if (verify && ctx.current()) {
      confirming.value = false
      pendingConfirm = null
      pendingVerify = verify
      preserveVerifyOnReset = true
      let reloading
      try {
        reloading = scope.reload()
      } finally {
        preserveVerifyOnReset = false
      }
      try {
        await reloading
      } catch {
        // Reload failures are handled by useBuyerOrder; never show success.
      } finally {
        if (pendingVerify === verify) pendingVerify = null
      }
    }
  }

  return {
    order,
    record,
    review,
    dueAt,
    version,
    mode,
    canSubmit,
    reason,
    editing,
    confirming,
    submitting,
    needsRefresh,
    formVisible,
    formTitle,
    submitLabel,
    confirmText,
    draftRating,
    draftContent,
    error,
    notice,
    statusText,
    failed,
    reload,
    beginEdit,
    cancelEdit,
    setRating,
    setContent,
    requestConfirm,
    cancelConfirm,
    confirmSubmit,
  }
}
