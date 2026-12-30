import { computed, reactive, ref, shallowRef, watch } from 'vue'
import { readAppointmentContact, updateAppointmentContact } from '@/request/appointment-contact.js'
import { localTime } from '@/utils/format.js'
import { useBuyerOrder } from './buyer-order.js'
import { states, payments, refunds } from './display.js'

const ORDER_NUMBER = /^[0-9]{12}$/
const PHONE_TAIL = /^[0-9]{4}$/
const PHONE_PATTERN = /^\+?\d[\d ()-]*\d$/
const CONTROL_CHAR = /[\u0000-\u001F\u007F-\u009F]/
const LONG_DIGITS = /\d(?:[\s-]*\d){6}/
const ID_NUMBER = /(?:^|[^A-Za-z0-9])[A-Za-z]{1,2}\d{6}(?:\([0-9Aa]\)|[0-9Aa])(?=$|[^A-Za-z0-9])/

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)
const nonNegativeInt = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)
const isRoleError = error => ['role_changed', 'role_unavailable', 'staff_unavailable'].includes(error?.code)
const isDeniedWriteError = error => isRoleError(error) || error?.statusCode === 403 || error?.statusCode === 404

function isEligible(row) {
  return isRecord(row) &&
    (row.status === 'pending_confirmation' || row.status === 'scheduled') &&
    (row.payment_status === 'paid' || row.payment_status === 'covered') &&
    row.refund_status === 'none' &&
    row.refunded === 0 &&
    row.completed_at === null
}

function formatOrder(row) {
  const ms = typeof row.scheduled_at === 'string' ? Date.parse(row.scheduled_at) : NaN
  return {
    no: row.number,
    name: row.service_name,
    status: states[row.status] || '当前状态',
    payment: payments[row.payment_status] || '',
    refund: refunds[row.refund_status] || '',
    time: Number.isFinite(ms) ? localTime(ms) : '',
  }
}

function validContactFields(data) {
  if (!isRecord(data)) return false
  if (typeof data.name !== 'string' || CONTROL_CHAR.test(data.name)) return false
  const trimmedName = data.name.trim()
  if (trimmedName.length === 0 || Array.from(trimmedName).length > 100) return false
  if (typeof data.phone_tail !== 'string' || !PHONE_TAIL.test(data.phone_tail)) return false
  if (typeof data.remark !== 'string' || CONTROL_CHAR.test(data.remark)) return false
  if (Array.from(data.remark).length > 300) return false
  return true
}

function projectVerifiedContact(data, target) {
  if (!validContactFields(data)) return null
  if (data.number !== target.number) return null
  if (!nonNegativeInt(data.version) || data.version !== target.version) return null
  return {
    number: data.number,
    version: data.version,
    name: data.name,
    phoneTail: data.phone_tail,
    remark: data.remark,
  }
}

function projectReceipt(receipt, expectedTarget, submittedChanges) {
  if (!validContactFields(receipt)) return null
  if (receipt.number !== expectedTarget.number) return null
  if (!nonNegativeInt(receipt.version) || receipt.version !== expectedTarget.version + 1) return null
  if (submittedChanges.contact?.name !== undefined && receipt.name !== submittedChanges.contact.name) return null
  if (submittedChanges.contact?.phone !== undefined &&
      receipt.phone_tail !== submittedChanges.contact.phone.replace(/\D/g, '').slice(-4)) return null
  if (hasOwn(submittedChanges, 'remark') && receipt.remark !== submittedChanges.remark) return null
  return {
    number: receipt.number,
    version: receipt.version,
    name: receipt.name,
    phoneTail: receipt.phone_tail,
    remark: receipt.remark,
  }
}

function matchesReceipt(fresh, receipt) {
  return !!fresh && !!receipt &&
    fresh.number === receipt.number &&
    fresh.version === receipt.version &&
    fresh.name === receipt.name &&
    fresh.phoneTail === receipt.phoneTail &&
    fresh.remark === receipt.remark
}

function cloneChanges(changes) {
  const out = {}
  if (hasOwn(changes, 'contact')) {
    out.contact = {}
    if (hasOwn(changes.contact, 'name')) out.contact.name = changes.contact.name
    if (hasOwn(changes.contact, 'phone')) out.contact.phone = changes.contact.phone
  }
  if (hasOwn(changes, 'remark')) out.remark = changes.remark
  return out
}

function sameChanges(a, b) {
  if (!a || !b) return false
  const keysA = Object.keys(a)
  const keysB = Object.keys(b)
  if (keysA.length !== keysB.length) return false
  for (let i = 0; i < keysA.length; i += 1) {
    const key = keysA[i]
    if (!hasOwn(b, key)) return false
  }
  if (hasOwn(a, 'contact')) {
    const ca = a.contact
    const cb = b.contact
    if (!isRecord(ca) || !isRecord(cb)) return false
    const cKeysA = Object.keys(ca)
    const cKeysB = Object.keys(cb)
    if (cKeysA.length !== cKeysB.length) return false
    for (let i = 0; i < cKeysA.length; i += 1) {
      const key = cKeysA[i]
      if (!hasOwn(cb, key) || ca[key] !== cb[key]) return false
    }
  }
  if (hasOwn(a, 'remark') && a.remark !== b.remark) return false
  return true
}

function verificationText(kind) {
  if (kind === 'saved') return '保存后订单又有变化，请核对最新信息。'
  if (kind === 'conflict') return '订单已变化，本次修改未生效。'
  if (kind === 'session_refreshed') return '登录状态已刷新，本次修改未自动重发。'
  if (kind === 'rejected') return '本次修改未生效，请核对后再修改。'
  return '保存结果待确认，请先核对最新信息。'
}

export function useLiveContact() {
  const order = shallowRef(null)
  const contact = shallowRef(null)
  const ineligible = ref(false)
  const form = reactive({ name: '', phone: '', remark: '' })
  const clearingRemark = ref(false)
  const pendingConfirm = shallowRef(null)
  const formError = ref('')
  const notice = ref('')
  const noticeTone = ref('')
  const needsVerification = ref(false)
  const verificationMessage = ref('')
  const rereadStatus = ref('')
  const submitting = ref(false)
  const reloading = ref(false)

  let loadedCtx = null
  let operationId = 0
  let loadId = 0
  let reloadSeq = 0
  let inPostWriteReload = false
  let pendingPostWriteVerify = null

  function reset() {
    operationId += 1
    loadedCtx = null
    order.value = null
    contact.value = null
    ineligible.value = false
    form.name = ''
    form.phone = ''
    form.remark = ''
    clearingRemark.value = false
    pendingConfirm.value = null
    formError.value = ''
    notice.value = ''
    noticeTone.value = ''
    needsVerification.value = false
    verificationMessage.value = ''
    rereadStatus.value = ''
    submitting.value = false
    if (!inPostWriteReload) {
      reloadSeq += 1
      reloading.value = false
      pendingPostWriteVerify = null
    }
  }

  async function load(ctx) {
    if (!ctx || !ctx.current()) return
    const { row, target } = ctx
    if (!isRecord(row) || !isRecord(target) ||
        typeof target.owner !== 'string' || !target.owner.trim() ||
        typeof target.number !== 'string' || !ORDER_NUMBER.test(target.number) ||
        row.number !== target.number ||
        !nonNegativeInt(row.version) || !nonNegativeInt(target.version) ||
        row.version !== target.version) {
      throw new Error('invalid_order_context')
    }
    if (!isEligible(row)) {
      if (!ctx.current()) return
      loadedCtx = ctx
      loadId += 1
      order.value = formatOrder(row)
      contact.value = null
      ineligible.value = true
      return
    }
    let raw
    try {
      raw = await ctx.request(readAppointmentContact, target.number)
    } catch (error) {
      if (!ctx.current()) return
      if (isRoleError(error)) {
        ctx.deny()
        return
      }
      if (error?.statusCode === 403 || error?.statusCode === 404) throw error
      throw new Error('contact_read_failed')
    }
    if (!ctx.current()) return
    const verified = projectVerifiedContact(raw, target)
    if (!verified) throw new Error('contact_unverified')
    loadedCtx = ctx
    loadId += 1
    order.value = formatOrder(row)
    contact.value = verified
    ineligible.value = false
    form.name = verified.name
    form.phone = ''
    form.remark = verified.remark
    clearingRemark.value = false
    pendingConfirm.value = null
    formError.value = ''
  }

  const scope = useBuyerOrder(reset, load)

  const canEdit = computed(() => !!contact.value && !ineligible.value && !!scope.context.value)
  const maskedPhone = computed(() => contact.value ? '****' + contact.value.phoneTail : '')
  const hasSavedRemark = computed(() => !!contact.value && contact.value.remark.trim().length > 0)
  const willClearRemark = computed(() => hasSavedRemark.value && (clearingRemark.value || form.remark.trim().length === 0))
  const remarkLength = computed(() => clearingRemark.value ? 0 : Array.from(String(form.remark || '').trim()).length)
  const canSave = computed(() => canEdit.value && !needsVerification.value && !submitting.value && !reloading.value)
  const statusText = computed(() => ineligible.value ? '当前订单不可修改' : reloading.value ? '正在核对最新联系信息…' : rereadStatus.value || scope.message.value)
  const failed = computed(() => !contact.value && !ineligible.value && !reloading.value && !!scope.failed.value)

  watch([() => form.name, () => form.phone, () => form.remark, clearingRemark], () => {
    if (pendingConfirm.value) pendingConfirm.value = null
    if (formError.value) formError.value = ''
    if (notice.value && !needsVerification.value && noticeTone.value === 'success') {
      notice.value = ''
      noticeTone.value = ''
    }
  }, { flush: 'sync' })

  function buildChanges() {
    const currentContact = contact.value
    if (!currentContact) return { error: '请先重新读取本单联系信息' }

    if (typeof form.name !== 'string' || CONTROL_CHAR.test(form.name)) {
      return { error: '联系人姓名不能包含换行或控制字符' }
    }
    const name = form.name.trim()
    if (!name) return { error: '请填写联系人姓名' }
    if (Array.from(name).length > 100) return { error: '联系人姓名不能超过 100 字' }
    const nameChanged = name !== currentContact.name.trim()

    if (typeof form.phone !== 'string' || CONTROL_CHAR.test(form.phone)) {
      return { error: '新联系电话格式无效，请检查后重试' }
    }
    const phone = form.phone.trim()
    let phoneChanged = false
    if (phone.length > 0) {
      if (phone.includes('*')) return { error: '请填写完整的新联系电话，不要填写掩码尾号' }
      const digits = phone.replace(/\D/g, '').length
      if (phone.length > 30 || !PHONE_PATTERN.test(phone) || digits < 5 || digits > 15) {
        return { error: '请填写有效的新联系电话（5 至 15 位数字，可含 +、空格、括号或短横线）' }
      }
      phoneChanged = true
    }

    let remarkChanged = false
    let remark = ''
    if (clearingRemark.value && form.remark.trim().length === 0) {
      if (currentContact.remark.trim().length > 0) {
        remarkChanged = true
        remark = ''
      }
    } else {
      if (typeof form.remark !== 'string' || CONTROL_CHAR.test(form.remark)) {
        return { error: '预约备注不能包含换行或控制字符' }
      }
      remark = form.remark.trim()
      if (remark !== currentContact.remark.trim()) {
        if (Array.from(remark).length > 300) return { error: '预约备注不能超过 300 字' }
        if (LONG_DIGITS.test(remark)) return { error: '预约备注不能包含 7 位及以上数字（如手机号）' }
        if (ID_NUMBER.test(remark)) return { error: '预约备注不能包含证件号码' }
        remarkChanged = true
      }
    }

    const changes = {}
    if (nameChanged || phoneChanged) {
      changes.contact = {}
      if (nameChanged) changes.contact.name = name
      if (phoneChanged) changes.contact.phone = phone
    }
    if (remarkChanged) changes.remark = remark
    if (Object.keys(changes).length === 0) return { changes: null }
    return { changes }
  }

  function createConfirmation(currentContact, changes) {
    const items = []
    if (changes.contact?.name !== undefined) {
      items.push({ label: '联系人姓名', value: changes.contact.name })
    }
    if (changes.contact?.phone !== undefined) {
      items.push({
        label: '新联系电话',
        value: '更新为尾号 ****' + changes.contact.phone.replace(/\D/g, '').slice(-4),
      })
    } else {
      items.push({
        label: '联系电话',
        value: '保持原号码不变（****' + currentContact.phoneTail + '）',
      })
    }
    if (hasOwn(changes, 'remark')) {
      if (changes.remark === '') {
        items.push({ label: '预约备注', value: '清空原有备注', warn: true })
      } else {
        items.push({ label: '预约备注', value: changes.remark })
      }
    }
    return {
      number: currentContact.number,
      version: currentContact.version,
      changes: cloneChanges(changes),
      items,
      clearingRemark: hasOwn(changes, 'remark') && changes.remark === '',
    }
  }

  function toggleClearRemark() {
    if (!canSave.value || !hasSavedRemark.value) return
    pendingConfirm.value = null
    formError.value = ''
    if (clearingRemark.value || form.remark.trim().length === 0) {
      clearingRemark.value = false
      form.remark = contact.value.remark
    } else {
      clearingRemark.value = true
      form.remark = ''
    }
  }

  function requestSave() {
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !ctx.current() || !canSave.value) return false
    const check = buildChanges()
    if (check.error) {
      pendingConfirm.value = null
      formError.value = check.error
      return false
    }
    if (!check.changes) {
      pendingConfirm.value = null
      formError.value = '未检测到修改，请修改后再保存'
      return false
    }
    formError.value = ''
    pendingConfirm.value = createConfirmation(contact.value, check.changes)
    return true
  }

  function cancelConfirm() {
    pendingConfirm.value = null
  }

  function acknowledgeVerification() {
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !ctx.current()) return
    if (!contact.value || ineligible.value || submitting.value || reloading.value || !needsVerification.value) return
    needsVerification.value = false
    verificationMessage.value = ''
    notice.value = ''
    noticeTone.value = ''
    formError.value = ''
    pendingConfirm.value = null
    form.name = contact.value.name
    form.phone = ''
    form.remark = contact.value.remark
    clearingRemark.value = false
  }

  async function runPostWriteReload(outcome) {
    const myReload = ++reloadSeq
    const prevLoadId = loadId
    reloading.value = true
    let reloadPromise
    let syncError = false
    inPostWriteReload = true
    try {
      reloadPromise = scope.reload()
    } catch {
      syncError = true
    } finally {
      inPostWriteReload = false
    }
    if (!syncError) {
      try {
        await reloadPromise
      } catch {
        // Scope handles load failure state via scope.failed.
      }
    }
    if (myReload !== reloadSeq) return
    reloading.value = false

    const freshOk = loadId !== prevLoadId && loadedCtx && loadedCtx === scope.context.value && loadedCtx.current()
    if (freshOk) {
      pendingPostWriteVerify = null
      if (ineligible.value) {
        notice.value = outcome.kind === 'saved'
          ? '已重新读取最新订单状态，当前订单已不可继续修改。'
          : outcome.kind === 'conflict'
            ? '订单状态已变化，本次修改未生效，当前订单已不可修改。'
            : '本次修改结果未获确认，已读取最新订单状态，当前订单已不可修改。'
        noticeTone.value = 'warning'
      } else if (contact.value) {
        if (outcome.kind === 'saved' && matchesReceipt(contact.value, outcome.receipt)) {
          notice.value = '本单信息已更新。'
          noticeTone.value = 'success'
          needsVerification.value = false
          verificationMessage.value = ''
        } else {
          const message = verificationText(outcome.kind)
          needsVerification.value = true
          verificationMessage.value = message
          notice.value = message
          noticeTone.value = 'warning'
        }
      }
    } else if (scope.failed.value) {
      pendingPostWriteVerify = outcome.kind === 'conflict'
        ? 'conflict'
        : outcome.kind === 'session_refreshed'
          ? 'session_refreshed'
          : outcome.kind === 'rejected'
            ? 'rejected'
            : 'ambiguous'
      rereadStatus.value = outcome.kind === 'saved'
        ? '保存回执已返回，但暂时无法核对最新联系信息，请重新加载确认'
        : outcome.kind === 'conflict'
          ? '订单版本或状态已变化，暂时无法核对最新联系信息，请重新加载确认'
          : '本次保存结果未获确认，暂时无法核对最新联系信息，请重新加载确认'
    } else {
      pendingPostWriteVerify = null
    }
  }

  function reload() {
    if (submitting.value || reloading.value) return
    if (pendingPostWriteVerify) return runPostWriteReload({ kind: pendingPostWriteVerify })
    return scope.reload()
  }

  async function confirmSave() {
    const ctx = scope.context.value
    if (!ctx || ctx !== loadedCtx || !ctx.current()) return
    if (!contact.value || ineligible.value || needsVerification.value || submitting.value || reloading.value) return
    const pending = pendingConfirm.value
    if (!pending || pending.number !== contact.value.number || pending.version !== contact.value.version) return

    const recheck = buildChanges()
    if (recheck.error || !recheck.changes || !sameChanges(recheck.changes, pending.changes)) {
      pendingConfirm.value = null
      formError.value = recheck.error || '内容已修改，请重新点击保存并确认'
      return
    }
    if (!nonNegativeInt(ctx.target.version) || ctx.target.version >= Number.MAX_SAFE_INTEGER) {
      pendingConfirm.value = null
      formError.value = '当前订单版本暂不可修改，请重新加载'
      return
    }

    pendingConfirm.value = null
    formError.value = ''
    notice.value = ''
    noticeTone.value = ''
    submitting.value = true
    const op = ++operationId
    const expectedTarget = { owner: ctx.target.owner, number: ctx.target.number, version: ctx.target.version }
    const changes = cloneChanges(pending.changes)

    let outcome = null
    try {
      const rawReceipt = await ctx.request(updateAppointmentContact, ctx.target, changes)
      if (op !== operationId || !ctx.current()) return
      const receipt = projectReceipt(rawReceipt, expectedTarget, changes)
      outcome = receipt ? { kind: 'saved', receipt } : { kind: 'ambiguous' }
    } catch (error) {
      if (op !== operationId || !ctx.current()) return
      if (isDeniedWriteError(error)) {
        ctx.deny()
        return
      }
      if (error?.statusCode === 409) outcome = { kind: 'conflict' }
      else if (error?.code === 'confirmation_required') outcome = { kind: 'session_refreshed' }
      else if (error?.statusCode === 400 || error?.statusCode === 422) outcome = { kind: 'rejected' }
      else outcome = { kind: 'ambiguous' }
    } finally {
      if (op === operationId && ctx.current()) submitting.value = false
    }
    if (outcome && op === operationId && ctx.current()) {
      await runPostWriteReload(outcome)
    }
  }

  return {
    order,
    contact,
    ineligible,
    canEdit,
    maskedPhone,
    hasSavedRemark,
    willClearRemark,
    remarkLength,
    form,
    clearingRemark,
    pendingConfirm,
    formError,
    notice,
    noticeTone,
    needsVerification,
    verificationMessage,
    submitting,
    reloading,
    statusText,
    failed,
    canSave,
    toggleClearRemark,
    requestSave,
    cancelConfirm,
    confirmSave,
    acknowledgeVerification,
    reload,
  }
}
