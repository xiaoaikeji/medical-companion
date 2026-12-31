import { computed, ref, shallowRef, watch } from 'vue'
import { onHide, onShow, onUnload } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'
import {
  bindPhone,
  isSessionAppCurrent,
  profile,
  readProfile,
  sessionEndReason,
  signedIn,
  signOut,
  unverifiedRenewals,
  updateProfile,
} from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'

const CONTROL_CHAR = /[\u0000-\u001F\u007F-\u009F]/
const MAX_NICKNAME_LENGTH = 100
const MAX_PATH_LENGTH = 1024
const MAX_CODE_LENGTH = 512
const DEFAULT_REVIEW_TIMEOUT_MS = 5000
const CLOSURE_URL = '/pages/ucenter/closure'
const HOME_URL = '/pages/index/index'
const REVIEW_TIMEOUT_TEXT = '昵称核验超时，请修改后重试'
const REVIEW_FAILED_TEXT = '昵称未通过核验，请修改后重试'
const REVIEW_UNVERIFIED_TEXT = '昵称核验结果无法确认，请修改后重试'

export const EMPTY_ACCOUNT = Object.freeze({
  avatarUrl: '',
  nickname: '',
  displayName: '',
  hasMobile: false,
  phoneTail: '',
})

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const charCount = text => Array.from(text).length

function optionalText(value) {
  if (value == null) return ''
  if (typeof value !== 'string' || CONTROL_CHAR.test(value)) return null
  return value.trim()
}

function extractPhoneTail(raw) {
  if (typeof raw !== 'string' || CONTROL_CHAR.test(raw)) return ''
  const digits = raw.replace(/\D/g, '')
  return digits.length >= 4 ? digits.slice(-4) : ''
}

function projectProfile(raw) {
  if (!isRecord(raw) || typeof raw.user_no !== 'string' || CONTROL_CHAR.test(raw.user_no)) return null
  const owner = raw.user_no.trim()
  if (!owner) return null
  const nickname = optionalText(raw.nickname)
  const displayName = optionalText(raw.display_name)
  const avatarUrl = optionalText(raw.avatar_url)
  const rawMobile = optionalText(raw.mobile)
  if (nickname === null || displayName === null || avatarUrl === null || rawMobile === null) return null
  return Object.freeze({
    nickname,
    displayName: displayName || nickname,
    avatarUrl,
    hasMobile: rawMobile.length > 0,
    phoneTail: extractPhoneTail(rawMobile),
  })
}

function validateNickname(raw, savedNickname) {
  if (typeof raw !== 'string' || CONTROL_CHAR.test(raw)) {
    return { error: '昵称不能包含换行或控制字符' }
  }
  const trimmed = raw.trim()
  if (!trimmed) return { error: '请填写昵称' }
  if (charCount(trimmed) > MAX_NICKNAME_LENGTH) return { error: '昵称不能超过 100 字' }
  if (trimmed === savedNickname) return { error: '请先修改昵称' }
  return { value: trimmed }
}

function validateAvatarPath(path) {
  if (typeof path !== 'string' || CONTROL_CHAR.test(path)) return ''
  const trimmed = path.trim()
  if (!trimmed || trimmed.length > MAX_PATH_LENGTH) return ''
  return trimmed
}

function validatePhoneCode(detail) {
  if (!isRecord(detail) || typeof detail.code !== 'string' || CONTROL_CHAR.test(detail.code)) return ''
  const trimmed = detail.code.trim()
  if (!trimmed || trimmed.length > MAX_CODE_LENGTH) return ''
  return trimmed
}

function supportsNicknameReview() {
  return typeof uni !== 'undefined' && typeof uni.canIUse === 'function' && !!uni.canIUse('input.bindnicknamereview')
}

function ownerOf(raw) {
  if (typeof raw !== 'string' || CONTROL_CHAR.test(raw)) return ''
  return raw.trim()
}

function sessionBlockedReason() {
  if (sessionEndReason.value === 'account_disabled') return '账号已停用'
  if (sessionEndReason.value === 'app_disabled') return '当前服务暂不可用'
  return '登录状态已失效，请返回重新登录'
}

function uncertainRereadMessage(kind) {
  if (kind === 'avatar') return '头像更新结果待核实，暂时无法读取最新资料'
  if (kind === 'phone') return '手机号绑定结果待核实，暂时无法读取最新资料'
  return '昵称保存结果待核实，暂时无法读取最新资料'
}

function uncertainOutcomeMessage(kind, outcome) {
  if (outcome.sessionRefreshed) return '登录状态已刷新，本次操作未自动重发，请核对最新资料'
  if (outcome.rejected) {
    if (kind === 'avatar') return '头像未更新，请核对最新资料后重试'
    if (kind === 'phone') return '手机号未绑定，请核对最新资料后重试'
    return '昵称未保存，请核对最新资料后重试'
  }
  if (kind === 'avatar') return '头像更新结果待确认，请核对最新资料'
  if (kind === 'phone') return '手机号绑定结果待确认，请核对最新资料'
  return '昵称保存结果待确认，请核对最新资料'
}

function driftedOutcomeMessage(kind) {
  if (kind === 'avatar') return '已重新读取最新资料，头像与回执不一致，请核对'
  if (kind === 'phone') return '已重新读取最新资料，手机号与回执不一致，请核对'
  return '已重新读取最新资料，昵称与回执不一致，请核对'
}

export function useLiveAccount({ reviewTimeoutMs = DEFAULT_REVIEW_TIMEOUT_MS } = {}) {
  const timeoutDuration = Number.isFinite(reviewTimeoutMs) && reviewTimeoutMs > 0
    ? reviewTimeoutMs
    : DEFAULT_REVIEW_TIMEOUT_MS

  const viewProfile = shallowRef(null)
  const hasLoadedOnce = ref(false)
  const pageVisible = ref(false)
  const unloaded = ref(false)
  const blocked = ref('')
  const failed = ref(false)
  const rereadStatus = ref('')
  const loading = ref(false)
  const writingKind = ref('')
  const rereading = ref(false)
  const signingOut = ref(false)
  const logoutConfirmOpen = ref(false)
  const logoutStatus = ref('')
  const nicknameDraft = ref('')
  const draftRevision = ref(0)
  const reviewedRevision = ref(-1)
  const reviewing = ref(false)
  const queuedSave = ref(false)
  const reviewedNickname = ref('')
  const nicknameError = ref('')
  const notice = ref('')
  const noticeTone = ref('')
  const renderKey = ref(0)
  const inputKey = ref(0)

  const renewalBaseline = unverifiedRenewals.value
  let boundOwner = ownerOf(profile.value?.user_no)
  let generation = 0
  let operationId = 0
  let logoutOpId = 0
  let hideSeq = 0
  let timedOutRevision = -1
  let reviewTimer = 0
  let pendingAvatar = null
  let pendingPostWriteVerify = false
  let navigating = false
  // Review events carry no nickname, so they can only be matched by the native input that sends them.
  // inputKey names one native input; `attempt` is the single draft that input is being asked about.
  let attempt = null
  let unanswered = false
  let inputUsed = false
  let inputFocused = false

  function clearReview() {
    attempt = null
    if (reviewTimer) {
      clearTimeout(reviewTimer)
      reviewTimer = 0
    }
    reviewing.value = false
    queuedSave.value = false
  }

  // A new key creates a new native input; events of the old one no longer match.
  function renewInput() {
    inputKey.value += 1
    unanswered = false
    inputUsed = false
    inputFocused = false
  }

  // Never replace the input the user is typing in.
  function releaseInput() {
    if (!inputFocused) renewInput()
  }

  function abandonReview() {
    clearReview()
    releaseInput()
  }

  function isThisInput(event) {
    const key = event?.currentTarget?.dataset?.key
    return key != null && Number(key) === inputKey.value
  }

  function rejectDraft(message) {
    reviewedNickname.value = ''
    reviewedRevision.value = -1
    nicknameError.value = message
    notice.value = ''
    noticeTone.value = ''
  }

  function clearTransientView() {
    clearReview()
    renewInput()
    viewProfile.value = null
    nicknameDraft.value = ''
    draftRevision.value += 1
    reviewedRevision.value = -1
    reviewedNickname.value = ''
    timedOutRevision = -1
    nicknameError.value = ''
    notice.value = ''
    noticeTone.value = ''
    logoutConfirmOpen.value = false
  }

  function block(reason) {
    generation += 1
    operationId += 1
    pendingAvatar = null
    pendingPostWriteVerify = false
    loading.value = false
    writingKind.value = ''
    rereading.value = false
    failed.value = false
    rereadStatus.value = ''
    hasLoadedOnce.value = false
    blocked.value = reason
    renderKey.value += 1
    clearTransientView()
  }

  function checkSessionState() {
    if (unloaded.value) return false
    if (!isSessionAppCurrent()) {
      logoutOpId += 1
      signingOut.value = false
      logoutStatus.value = ''
      block('应用已切换，请重新打开小程序')
      return false
    }
    if (configurationStatus.value === 'disabled') {
      logoutOpId += 1
      signingOut.value = false
      logoutStatus.value = ''
      block('当前服务暂不可用')
      return false
    }
    if (signingOut.value || logoutStatus.value) {
      if (logoutStatus.value && signedIn.value) {
        logoutOpId += 1
        signingOut.value = false
        logoutStatus.value = ''
        block('登录状态已变化，请返回后重新进入')
      }
      return false
    }
    if (blocked.value) return false
    if (unverifiedRenewals.value !== renewalBaseline) {
      block('登录状态已变化，请返回后重新进入')
      return false
    }
    if (!signedIn.value) {
      block(sessionBlockedReason())
      return false
    }
    const currentUserNo = ownerOf(profile.value?.user_no)
    if (boundOwner && currentUserNo && currentUserNo !== boundOwner) {
      block('账号已变化，请返回后重新进入')
      return false
    }
    if (boundOwner && profile.value === null && hasLoadedOnce.value) {
      block('账号状态已变化，请返回后重新进入')
      return false
    }
    return true
  }

  function isLoadCurrent(ticket) {
    return pageVisible.value && !unloaded.value && ticket === generation && checkSessionState()
  }

  function isOpCurrent(op) {
    return pageVisible.value && !unloaded.value && op === operationId && checkSessionState()
  }

  watch(
    [signedIn, () => profile.value?.user_no, configurationStatus, unverifiedRenewals, sessionEndReason],
    () => {
      if (!checkSessionState()) return
      if (viewProfile.value && configurationStatus.value !== 'ready') {
        generation += 1
        operationId += 1
        loading.value = false
        writingKind.value = ''
        rereading.value = false
        pendingAvatar = null
        clearTransientView()
        failed.value = configurationStatus.value === 'error'
      }
    },
    { flush: 'sync' }
  )

  const ready = computed(() =>
    pageVisible.value &&
    !unloaded.value &&
    !blocked.value &&
    !signingOut.value &&
    !logoutStatus.value &&
    configurationStatus.value === 'ready' &&
    signedIn.value &&
    !!viewProfile.value
  )

  const viewAccount = computed(() => (ready.value && viewProfile.value ? viewProfile.value : EMPTY_ACCOUNT))
  const savedNickname = computed(() => (viewProfile.value ? viewProfile.value.nickname : ''))
  const nicknameLength = computed(() => charCount(nicknameDraft.value))
  const trimmedNickname = computed(() => (CONTROL_CHAR.test(nicknameDraft.value) ? '' : nicknameDraft.value.trim()))
  const nicknameDirty = computed(() => !!trimmedNickname.value && trimmedNickname.value !== savedNickname.value)
  const nicknameReviewed = computed(() =>
    !!trimmedNickname.value &&
    reviewedNickname.value === trimmedNickname.value &&
    reviewedRevision.value === draftRevision.value
  )
  const busy = computed(() =>
    loading.value || !!writingKind.value || rereading.value || signingOut.value
  )
  const savingNickname = computed(() => writingKind.value === 'nickname')
  const avatarBusy = computed(() => writingKind.value === 'avatar')
  const phoneBusy = computed(() => writingKind.value === 'phone')
  const canSaveNickname = computed(() =>
    ready.value &&
    !busy.value &&
    !logoutConfirmOpen.value &&
    nicknameDirty.value &&
    !nicknameError.value &&
    !queuedSave.value
  )
  const avatarDisabled = computed(() =>
    !ready.value || busy.value || queuedSave.value || logoutConfirmOpen.value
  )
  const nicknameInputDisabled = computed(() =>
    !ready.value || busy.value || queuedSave.value || logoutConfirmOpen.value
  )
  const phoneDisabled = computed(() =>
    !ready.value || busy.value || queuedSave.value || logoutConfirmOpen.value
  )
  const logoutDisabled = computed(() =>
    !ready.value || busy.value || queuedSave.value || logoutConfirmOpen.value
  )
  const closureDisabled = computed(() =>
    !ready.value || busy.value || queuedSave.value || logoutConfirmOpen.value
  )
  const keepLiveMounted = computed(() =>
    !unloaded.value &&
    !blocked.value &&
    !signingOut.value &&
    !logoutStatus.value &&
    hasLoadedOnce.value &&
    !failed.value
  )

  const statusView = computed(() => {
    if (signingOut.value) {
      return { kind: 'loading', title: '正在退出登录…', description: '', primary: '', action: '' }
    }
    if (logoutStatus.value === 'storage_failed') {
      return {
        kind: 'error',
        title: '退出尚未完成',
        description: '本机登录凭据尚未清除，请重试退出。',
        primary: '重试退出',
        action: 'retry_logout',
      }
    }
    if (logoutStatus.value === 'local_only') {
      return {
        kind: 'empty',
        title: '本机已退出登录',
        description: '服务器注销待重试，请返回首页。',
        primary: '返回首页',
        action: 'go_home',
      }
    }
    if (logoutStatus.value === 'done') {
      return {
        kind: 'empty',
        title: '已退出登录',
        description: '如需继续使用，请重新登录。',
        primary: '返回首页',
        action: 'go_home',
      }
    }
    if (blocked.value) {
      return {
        kind: 'empty',
        title: blocked.value,
        description: '请返回首页后重新进入。',
        primary: '返回首页',
        action: 'go_home',
      }
    }
    if (failed.value) {
      return {
        kind: 'error',
        title: rereadStatus.value || '暂时无法读取账号资料',
        description: '请检查网络后重试。',
        primary: '重新加载',
        action: 'reload',
      }
    }
    return {
      kind: 'loading',
      title: rereading.value ? '正在核对最新资料…' : '正在读取账号资料…',
      description: '',
      primary: '',
      action: '',
    }
  })

  function markUncertainReread(kind) {
    generation += 1
    pendingPostWriteVerify = true
    pendingAvatar = null
    clearTransientView()
    failed.value = true
    rereadStatus.value = uncertainRereadMessage(kind)
  }

  async function runPostWriteRead(op, kind, outcome, { prevSavedNickname, prevDraft, draftWasDirty }) {
    if (!isOpCurrent(op)) return false
    rereading.value = true
    let fresh = null
    try {
      fresh = await readProfile()
    } catch {
      if (!isOpCurrent(op)) return false
      markUncertainReread(kind)
      return false
    } finally {
      if (op === operationId) rereading.value = false
    }
    if (!isOpCurrent(op)) return false
    const projected = projectProfile(fresh)
    const freshOwner = projected ? ownerOf(fresh.user_no) : ''
    if (!projected || !freshOwner || freshOwner !== boundOwner || ownerOf(profile.value?.user_no) !== boundOwner) {
      markUncertainReread(kind)
      return false
    }

    pendingPostWriteVerify = false
    viewProfile.value = projected
    hasLoadedOnce.value = true
    failed.value = false
    rereadStatus.value = ''

    const serverNicknameUnchanged = projected.nickname === prevSavedNickname
    if (kind === 'nickname') {
      if (outcome.ok && projected.nickname === outcome.expectedNickname) {
        nicknameDraft.value = projected.nickname
        draftRevision.value += 1
        reviewedNickname.value = ''
        reviewedRevision.value = -1
        timedOutRevision = -1
        nicknameError.value = ''
        notice.value = '昵称已保存'
        noticeTone.value = 'success'
        return true
      }
      if (serverNicknameUnchanged) {
        nicknameDraft.value = prevDraft
      } else {
        nicknameDraft.value = projected.nickname
      }
      draftRevision.value += 1
      reviewedNickname.value = ''
      reviewedRevision.value = -1
      timedOutRevision = -1
      notice.value = outcome.ok ? driftedOutcomeMessage(kind) : uncertainOutcomeMessage(kind, outcome)
      noticeTone.value = 'warning'
      return false
    }

    if (draftWasDirty && serverNicknameUnchanged) {
      nicknameDraft.value = prevDraft
    } else {
      nicknameDraft.value = projected.nickname
      draftRevision.value += 1
      reviewedNickname.value = ''
      reviewedRevision.value = -1
      timedOutRevision = -1
      nicknameError.value = ''
    }

    if (kind === 'avatar') {
      const confirmed = outcome.ok &&
        typeof outcome.expectedAvatar === 'string' &&
        outcome.expectedAvatar.length > 0 &&
        projected.avatarUrl === outcome.expectedAvatar
      notice.value = confirmed
        ? '头像已更新'
        : outcome.ok ? driftedOutcomeMessage(kind) : uncertainOutcomeMessage(kind, outcome)
      noticeTone.value = confirmed ? 'success' : 'warning'
      return confirmed
    }

    const freshMobile = optionalText(fresh.mobile) || ''
    const confirmed = outcome.ok &&
      typeof outcome.expectedMobile === 'string' &&
      outcome.expectedMobile.length > 0 &&
      freshMobile === outcome.expectedMobile &&
      projected.phoneTail.length === 4 &&
      projected.phoneTail === outcome.expectedTail
    notice.value = confirmed
      ? '账号手机已更新（尾号 ' + projected.phoneTail + '）'
      : outcome.ok ? driftedOutcomeMessage(kind) : uncertainOutcomeMessage(kind, outcome)
    noticeTone.value = confirmed ? 'success' : 'warning'
    return confirmed
  }

  async function submitNickname(target) {
    if (!ready.value || busy.value || logoutConfirmOpen.value) return false
    abandonReview()
    const prevSavedNickname = savedNickname.value
    const op = ++operationId
    writingKind.value = 'nickname'
    nicknameError.value = ''
    notice.value = ''
    noticeTone.value = ''

    const outcome = { ok: false, rejected: false, sessionRefreshed: false, expectedNickname: target }
    try {
      await updateProfile({ nickname: target })
      if (!isOpCurrent(op)) return false
      outcome.ok = ownerOf(profile.value?.user_no) === boundOwner && profile.value?.nickname === target
    } catch (error) {
      if (!isOpCurrent(op)) return false
      outcome.sessionRefreshed = error?.code === 'confirmation_required'
      outcome.rejected = error?.statusCode === 400 || error?.statusCode === 422
    } finally {
      if (op === operationId) writingKind.value = ''
    }
    if (!isOpCurrent(op)) return false
    return runPostWriteRead(op, 'nickname', outcome, {
      prevSavedNickname,
      prevDraft: target,
      draftWasDirty: true,
    })
  }

  async function submitAvatar(path) {
    if (!ready.value || busy.value || queuedSave.value || logoutConfirmOpen.value) return false
    abandonReview()
    const prevSavedNickname = savedNickname.value
    const prevDraft = nicknameDraft.value
    const draftWasDirty = nicknameDraft.value.trim() !== prevSavedNickname
    const op = ++operationId
    writingKind.value = 'avatar'
    notice.value = ''
    noticeTone.value = ''

    const outcome = { ok: false, rejected: false, sessionRefreshed: false, expectedAvatar: '' }
    try {
      await updateProfile({ avatarPath: path })
      if (!isOpCurrent(op)) return false
      if (ownerOf(profile.value?.user_no) === boundOwner) {
        const nextAvatar = optionalText(profile.value?.avatar_url)
        if (nextAvatar) {
          outcome.expectedAvatar = nextAvatar
          outcome.ok = true
        }
      }
    } catch (error) {
      if (!isOpCurrent(op)) return false
      outcome.sessionRefreshed = error?.code === 'confirmation_required'
      outcome.rejected = error?.statusCode === 400 || error?.statusCode === 422
    } finally {
      if (op === operationId) writingKind.value = ''
    }
    if (!isOpCurrent(op)) return false
    return runPostWriteRead(op, 'avatar', outcome, {
      prevSavedNickname,
      prevDraft,
      draftWasDirty,
    })
  }

  async function reload() {
    if (!pageVisible.value || unloaded.value || writingKind.value || rereading.value || signingOut.value || logoutStatus.value) {
      return false
    }
    if (!checkSessionState()) return false
    const ticket = ++generation
    clearTransientView()
    loading.value = true
    failed.value = false
    rereadStatus.value = ''

    try {
      await checkAppAccess()
      if (!isLoadCurrent(ticket)) return false
      if (configurationStatus.value !== 'ready') {
        failed.value = configurationStatus.value === 'error'
        return false
      }
      const fresh = await readProfile()
      if (!isLoadCurrent(ticket)) return false
      const projected = projectProfile(fresh)
      const freshOwner = projected ? ownerOf(fresh.user_no) : ''
      if (!projected || !freshOwner) {
        pendingAvatar = null
        failed.value = true
        return false
      }
      if (boundOwner && freshOwner !== boundOwner) {
        block('账号已变化，请返回后重新进入')
        return false
      }
      const storeOwner = ownerOf(profile.value?.user_no)
      if (storeOwner && storeOwner !== freshOwner) {
        block('账号已变化，请返回后重新进入')
        return false
      }
      boundOwner = freshOwner
      viewProfile.value = projected
      nicknameDraft.value = projected.nickname
      draftRevision.value += 1
      reviewedNickname.value = ''
      reviewedRevision.value = -1
      timedOutRevision = -1
      nicknameError.value = ''
      hasLoadedOnce.value = true
      loading.value = false

      if (pendingPostWriteVerify) {
        pendingPostWriteVerify = false
        notice.value = '已重新读取最新资料，请核对当前信息'
        noticeTone.value = 'warning'
      }

      if (pendingAvatar) {
        const staged = pendingAvatar
        pendingAvatar = null
        if (staged.owner === boundOwner && staged.renewal === renewalBaseline && staged.hideSeq === hideSeq && isLoadCurrent(ticket)) {
          await submitAvatar(staged.path)
        }
      }
      return true
    } catch {
      if (isLoadCurrent(ticket)) {
        pendingAvatar = null
        failed.value = true
      }
      return false
    } finally {
      if (ticket === generation) loading.value = false
    }
  }

  function isAttemptCurrent(candidate) {
    return !!candidate && candidate.generation === generation && candidate.revision === draftRevision.value
  }

  function beginReview(target, queue) {
    if (isAttemptCurrent(attempt) && attempt.value === target) {
      if (queue) queuedSave.value = true
      return true
    }
    clearReview()
    if (unanswered) {
      // An earlier draft's result may still arrive here, in either order. Neither can be trusted.
      rejectDraft(REVIEW_UNVERIFIED_TEXT)
      releaseInput()
      return false
    }
    const mine = Object.freeze({ value: target, revision: draftRevision.value, generation })
    attempt = mine
    unanswered = true
    inputUsed = true
    reviewing.value = true
    queuedSave.value = queue
    reviewTimer = setTimeout(() => {
      if (attempt !== mine) return
      const current = isAttemptCurrent(mine)
      clearReview()
      if (current) {
        timedOutRevision = mine.revision
        rejectDraft(REVIEW_TIMEOUT_TEXT)
      }
      releaseInput()
    }, timeoutDuration)
    return true
  }

  function onNicknameInput(raw) {
    if (!ready.value || busy.value || queuedSave.value || logoutConfirmOpen.value) return false
    const next = typeof raw === 'string' ? raw : ''
    inputFocused = true
    // An echo of the same text is not an edit and must not invalidate its review.
    if (next === nicknameDraft.value) return true
    inputUsed = true
    nicknameDraft.value = next
    clearReview()
    draftRevision.value += 1
    reviewedNickname.value = ''
    reviewedRevision.value = -1
    timedOutRevision = -1
    nicknameError.value = ''
    if (noticeTone.value === 'success') {
      notice.value = ''
      noticeTone.value = ''
    }
    return true
  }

  function onNicknameFocus(event) {
    if (!isThisInput(event)) return false
    inputFocused = true
    return true
  }

  function onNicknameBlur(event) {
    if (event?.currentTarget?.dataset?.key != null && !isThisInput(event)) return false
    inputFocused = false
    const settled = settleNicknameBlur(event)
    // An edited input with no tracked attempt may still emit a review; retire it.
    if (!attempt && inputUsed) renewInput()
    return settled
  }

  function settleNicknameBlur(event) {
    if (!ready.value || busy.value || logoutConfirmOpen.value) return false
    const detailValue = event?.detail?.value
    if (typeof detailValue === 'string' && detailValue !== nicknameDraft.value) {
      inputUsed = true
      nicknameDraft.value = detailValue
      clearReview()
      draftRevision.value += 1
      reviewedNickname.value = ''
      reviewedRevision.value = -1
      timedOutRevision = -1
      nicknameError.value = ''
    }
    if (CONTROL_CHAR.test(nicknameDraft.value)) {
      clearReview()
      nicknameError.value = '昵称不能包含换行或控制字符'
      return false
    }
    const trimmed = nicknameDraft.value.trim()
    if (!trimmed || trimmed === savedNickname.value) {
      clearReview()
      return true
    }
    const check = validateNickname(nicknameDraft.value, savedNickname.value)
    if (check.error) {
      clearReview()
      nicknameError.value = check.error
      return false
    }
    if (reviewedNickname.value === trimmed && reviewedRevision.value === draftRevision.value) return true
    if (timedOutRevision === draftRevision.value || nicknameError.value) return false
    if (supportsNicknameReview()) return beginReview(trimmed, queuedSave.value)
    return true
  }

  function onNicknameReview(event) {
    if (!isThisInput(event)) return false
    unanswered = false
    const mine = attempt
    const shouldSave = queuedSave.value
    // With no attempt the result belongs to an abandoned draft, or to none we know.
    if (!mine) {
      releaseInput()
      return false
    }
    abandonReview()
    if (!ready.value || busy.value || logoutConfirmOpen.value || !checkSessionState()) return false
    const check = validateNickname(nicknameDraft.value, savedNickname.value)
    if (!isAttemptCurrent(mine) || check.value !== mine.value) return false

    const detail = event?.detail
    if (detail?.pass === true && detail?.timeout !== true) {
      nicknameError.value = ''
      reviewedNickname.value = mine.value
      reviewedRevision.value = mine.revision
      if (shouldSave) return submitNickname(mine.value)
      return true
    }
    if (detail?.timeout === true) {
      timedOutRevision = mine.revision
      rejectDraft(REVIEW_TIMEOUT_TEXT)
    } else {
      rejectDraft(detail?.pass === false ? REVIEW_FAILED_TEXT : REVIEW_UNVERIFIED_TEXT)
    }
    return false
  }

  function saveNickname() {
    if (!ready.value || busy.value || logoutConfirmOpen.value) return false
    if (nicknameError.value) return false
    const check = validateNickname(nicknameDraft.value, savedNickname.value)
    if (check.error) {
      nicknameError.value = check.error
      return false
    }
    const target = check.value
    if (supportsNicknameReview() &&
        !(reviewedNickname.value === target && reviewedRevision.value === draftRevision.value)) {
      if (queuedSave.value && isAttemptCurrent(attempt) && attempt.value === target) return false
      if (!beginReview(target, true)) return false
      notice.value = '正在核验昵称，通过后将自动保存'
      noticeTone.value = 'info'
      return true
    }
    return submitNickname(target)
  }

  function chooseAvatar(rawPath) {
    const path = validateAvatarPath(rawPath)
    if (!path) {
      if (ready.value && !busy.value && !logoutConfirmOpen.value) {
        notice.value = '未能读取所选头像，请重新选择'
        noticeTone.value = 'warning'
      }
      return false
    }
    if (
      unloaded.value ||
      blocked.value ||
      logoutStatus.value ||
      signingOut.value ||
      writingKind.value ||
      rereading.value ||
      queuedSave.value ||
      logoutConfirmOpen.value ||
      !hasLoadedOnce.value ||
      !boundOwner ||
      !checkSessionState()
    ) {
      return false
    }
    if (!pageVisible.value || loading.value) {
      if (pendingAvatar) return false
      pendingAvatar = { path, owner: boundOwner, renewal: renewalBaseline, hideSeq }
      return true
    }
    if (ready.value) return submitAvatar(path)
    return false
  }

  async function authorizePhone(detail) {
    const code = validatePhoneCode(detail)
    if (!code) {
      if (ready.value && !busy.value && !logoutConfirmOpen.value) {
        notice.value = '未能获取手机号，请重试'
        noticeTone.value = 'warning'
      }
      return false
    }
    if (!ready.value || busy.value || queuedSave.value || logoutConfirmOpen.value) return false
    abandonReview()
    const prevSavedNickname = savedNickname.value
    const prevDraft = nicknameDraft.value
    const draftWasDirty = nicknameDraft.value.trim() !== prevSavedNickname
    const op = ++operationId
    writingKind.value = 'phone'
    notice.value = ''
    noticeTone.value = ''

    const outcome = { ok: false, rejected: false, sessionRefreshed: false, expectedMobile: '', expectedTail: '' }
    try {
      const bound = await bindPhone({ code })
      if (!isOpCurrent(op)) return false
      const boundMobile = optionalText(bound?.mobile)
      const tail = boundMobile ? extractPhoneTail(boundMobile) : ''
      if (ownerOf(bound?.user_no) === boundOwner && boundMobile && tail.length === 4) {
        outcome.expectedMobile = boundMobile
        outcome.expectedTail = tail
        outcome.ok = true
      }
    } catch (error) {
      if (!isOpCurrent(op)) return false
      outcome.sessionRefreshed = error?.code === 'confirmation_required'
      outcome.rejected = error?.statusCode === 400 || error?.statusCode === 422
    } finally {
      if (op === operationId) writingKind.value = ''
    }
    if (!isOpCurrent(op)) return false
    return runPostWriteRead(op, 'phone', outcome, {
      prevSavedNickname,
      prevDraft,
      draftWasDirty,
    })
  }

  function onPhoneDenied() {
    if (!ready.value || busy.value || logoutConfirmOpen.value) return false
    notice.value = '未授权，原手机号已保留'
    noticeTone.value = 'info'
    return true
  }

  function onPhoneFailed() {
    if (!ready.value || busy.value || logoutConfirmOpen.value) return false
    notice.value = '未能获取手机号，请重试'
    noticeTone.value = 'warning'
    return true
  }

  function requestLogout() {
    if (!ready.value || busy.value || queuedSave.value || logoutConfirmOpen.value) return false
    abandonReview()
    logoutConfirmOpen.value = true
    return true
  }

  function cancelLogout() {
    if (!logoutConfirmOpen.value || signingOut.value) return false
    logoutConfirmOpen.value = false
    return true
  }

  function goHome() {
    if (unloaded.value || navigating) return false
    navigating = true
    uni.switchTab({
      url: HOME_URL,
      fail: () => {
        if (!unloaded.value) {
          uni.reLaunch({
            url: HOME_URL,
            fail: () => {
              navigating = false
            },
          })
        } else {
          navigating = false
        }
      },
    })
    return true
  }

  async function executeSignOut() {
    if (unloaded.value || signingOut.value || !isSessionAppCurrent() || configurationStatus.value === 'disabled') {
      return false
    }
    const myLogoutOp = ++logoutOpId
    generation += 1
    operationId += 1
    pendingAvatar = null
    pendingPostWriteVerify = false
    loading.value = false
    writingKind.value = ''
    rereading.value = false
    failed.value = false
    rereadStatus.value = ''
    hasLoadedOnce.value = false
    clearTransientView()
    signingOut.value = true

    let outcome = 'done'
    try {
      await signOut()
    } catch (error) {
      outcome = error?.code === 'logout_storage_failed' ? 'storage_failed' : 'local_only'
    } finally {
      if (myLogoutOp === logoutOpId) signingOut.value = false
    }

    if (myLogoutOp !== logoutOpId || unloaded.value || !isSessionAppCurrent() || configurationStatus.value === 'disabled') {
      return false
    }
    logoutStatus.value = outcome
    if (outcome === 'storage_failed') return false

    if (pageVisible.value) {
      uni.showToast({
        title: outcome === 'local_only' ? '本机已退出，服务器注销待重试' : '已退出登录',
        icon: 'none',
      })
      goHome()
    }
    return true
  }

  function confirmLogout() {
    if (!ready.value || !logoutConfirmOpen.value || busy.value || queuedSave.value) return false
    logoutConfirmOpen.value = false
    return executeSignOut()
  }

  function retryLogout() {
    if (unloaded.value || signingOut.value || logoutStatus.value !== 'storage_failed') return false
    return executeSignOut()
  }

  function openClosure() {
    if (!ready.value || busy.value || queuedSave.value || logoutConfirmOpen.value || navigating) return false
    abandonReview()
    navigating = true
    uni.navigateTo({
      url: CLOSURE_URL,
      fail: () => {
        navigating = false
        if (ready.value) {
          notice.value = '暂时无法打开注销条件，请重试'
          noticeTone.value = 'warning'
        }
      },
    })
    return true
  }

  function onStatusAction() {
    const action = statusView.value.action
    if (action === 'retry_logout') return retryLogout()
    if (action === 'go_home') return goHome()
    if (action === 'reload') return reload()
    return false
  }

  onShow(() => {
    if (unloaded.value) return
    pageVisible.value = true
    navigating = false
    if (signingOut.value || logoutStatus.value) {
      checkSessionState()
      return
    }
    return reload()
  })

  onHide(() => {
    pageVisible.value = false
    navigating = false
    hideSeq += 1
    pendingAvatar = null
    clearTransientView()
    generation += 1
    operationId += 1
    loading.value = false
    writingKind.value = ''
    rereading.value = false
  })

  onUnload(() => {
    pageVisible.value = false
    unloaded.value = true
    navigating = false
    logoutOpId += 1
    signingOut.value = false
    logoutStatus.value = ''
    block('页面已关闭')
  })

  return {
    ready,
    keepLiveMounted,
    viewAccount,
    statusView,
    renderKey,
    inputKey,
    nicknameDraft,
    nicknameLength,
    nicknameError,
    reviewing,
    queuedSave,
    nicknameReviewed,
    canSaveNickname,
    savingNickname,
    avatarBusy,
    phoneBusy,
    signingOut,
    avatarDisabled,
    nicknameInputDisabled,
    phoneDisabled,
    logoutDisabled,
    closureDisabled,
    notice,
    noticeTone,
    logoutConfirmOpen,
    logoutStatus,
    reload,
    onNicknameInput,
    onNicknameFocus,
    onNicknameBlur,
    onNicknameReview,
    saveNickname,
    chooseAvatar,
    authorizePhone,
    onPhoneDenied,
    onPhoneFailed,
    requestLogout,
    cancelLogout,
    confirmLogout,
    retryLogout,
    openClosure,
    goHome,
    onStatusAction,
  }
}
