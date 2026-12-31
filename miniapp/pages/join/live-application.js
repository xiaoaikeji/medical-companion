import { computed, ref, shallowRef, watch } from 'vue'
import { onHide, onShow, onUnload } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'
import {
  asBuyer,
  currentBuyerRole,
  demoMode,
  isSessionAppCurrent,
  profile,
  readProfile,
  readSessionRole,
  signedIn,
  unverifiedRenewals,
} from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { chinaOffset, day, localTime } from '@/utils/format.js'
import {
  readAcceptedStaffAgreement,
  readStaffOnboardingAgreement,
  readStaffOnboardingOptions,
  submitStaffApplication,
} from '@/request/staff-onboarding.js'
import {
  readStaffApplication,
  resubmitStaffApplication,
  submitStaffApplicationSkill,
} from '@/request/staff-application.js'

const CONTROL_CHAR_RE = /[\x00-\x1f\x7f]/
const PHONE_RE = /^\+?\d[\d ()-]*\d$/
const DATE_KEY_RE = /^(\d{4})-(\d{2})-(\d{2})$/
const POSITIVE_INT_RE = /^[1-9]\d*$/

const ENTRY_META = Object.freeze({
  closed: Object.freeze({
    badge: '暂未开放',
    tone: 'muted',
    title: '暂未开放服务人员入驻',
    summary: '当前平台暂未开放新的服务人员入驻申请。',
    next: '请留意平台后续开放通知，可稍后重新查看。',
  }),
  agreement_unavailable: Object.freeze({
    badge: '协议待就绪',
    tone: 'warning',
    title: '入驻协议暂不可用',
    summary: '当前服务人员入驻协议尚未发布或暂停使用，暂不可提交新申请。',
    next: '请稍后点击重新查看，或联系平台核实。',
  }),
  catalog_unavailable: Object.freeze({
    badge: '目录待就绪',
    tone: 'warning',
    title: '入驻配置暂不可用',
    summary: '当前可申请的服务地区或技能目录尚未就绪，暂不可提交新申请。',
    next: '请稍后点击重新查看，或联系平台核实。',
  }),
  archived: Object.freeze({
    badge: '档案已归档',
    tone: 'stopped',
    title: '人员档案已归档',
    summary: '当前账号关联的服务人员档案已归档，暂不可进入工作台或重新发起入驻申请。',
    next: '如有疑问，请联系平台核实处理。',
  }),
})

const nonEmptyText = value => typeof value === 'string' && value.trim().length > 0 && !CONTROL_CHAR_RE.test(value)
const isRoleOrAccessError = error =>
  ['role_changed', 'role_unavailable', 'staff_unavailable'].includes(error?.code) || error?.statusCode === 403

export function isSafeLocalPhotoPath(value) {
  return typeof value === 'string' &&
    value.trim().length > 0 &&
    value === value.trim() &&
    /^(?:wxfile:\/\/|https?:\/\/tmp\/|\/(?!\/))/.test(value) &&
    !/[\x00-\x1f\x7f\\?#]|%(?:2e|2f|5c)/i.test(value) &&
    !value.split('/').includes('..')
}

function formatIsoTime(value) {
  if (typeof value !== 'string') return ''
  const ms = Date.parse(value)
  return Number.isFinite(ms) && ms > 0 ? localTime(ms) : ''
}

export function beijingTodayKey(nowMs = Date.now()) {
  if (!Number.isFinite(nowMs)) return ''
  return new Date(nowMs + chinaOffset).toISOString().slice(0, 10)
}

export function beijingDateToExpiresAt(dateStr, nowMs = Date.now()) {
  if (typeof dateStr !== 'string') return { ok: false, reason: 'format' }
  const match = DATE_KEY_RE.exec(dateStr.trim())
  if (!match) return { ok: false, reason: 'format' }
  const year = Number(match[1])
  const month = Number(match[2])
  const date = Number(match[3])
  if (year < 2000 || year > 2099 || month < 1 || month > 12 || date < 1 || date > 31) {
    return { ok: false, reason: 'invalid' }
  }
  const utcMidnight = Date.UTC(year, month - 1, date)
  const check = new Date(utcMidnight)
  if (check.getUTCFullYear() !== year || check.getUTCMonth() !== month - 1 || check.getUTCDate() !== date) {
    return { ok: false, reason: 'invalid' }
  }
  const expiresMs = utcMidnight - chinaOffset + day
  if (!Number.isFinite(expiresMs) || !Number.isFinite(nowMs) || !(expiresMs > nowMs)) {
    return { ok: false, reason: 'past' }
  }
  const iso = new Date(expiresMs).toISOString()
  if (!iso.endsWith(':00.000Z')) return { ok: false, reason: 'invalid' }
  return { ok: true, iso, expiresMs, displayText: localTime(expiresMs) }
}

function parsePositiveId(raw) {
  if (typeof raw !== 'string') return null
  const trimmed = raw.trim()
  if (!POSITIVE_INT_RE.test(trimmed)) return null
  const value = Number(trimmed)
  return Number.isSafeInteger(value) && value > 0 ? value : null
}

function parseAreaIdsText(raw, mainAreaId) {
  if (typeof raw !== 'string' || CONTROL_CHAR_RE.test(raw)) {
    return { ok: false, reason: '下级范围编号格式无效' }
  }
  const trimmed = raw.trim()
  if (!trimmed) return { ok: true, ids: [] }
  const parts = trimmed.split(/[\s,，、]+/).filter(Boolean)
  const ids = []
  const seen = new Set()
  for (let i = 0; i < parts.length; i += 1) {
    const id = parsePositiveId(parts[i])
    if (!id) return { ok: false, reason: '下级范围请填写正整数编号，多个编号用逗号或空格分隔' }
    if (id === mainAreaId) return { ok: false, reason: '下级范围不能包含主服务地区编号' }
    if (seen.has(id)) return { ok: false, reason: '下级范围编号不能重复' }
    seen.add(id)
    ids.push(id)
  }
  return { ok: true, ids }
}

function validateNameInput(raw) {
  if (typeof raw !== 'string' || CONTROL_CHAR_RE.test(raw)) return { ok: false, message: '姓名格式无效，请勿包含控制字符' }
  const trimmed = raw.trim()
  if (!trimmed) return { ok: false, message: '请填写申请人姓名' }
  if (Array.from(trimmed).length > 100) return { ok: false, message: '申请人姓名不能超过 100 字' }
  return { ok: true, value: trimmed }
}

function validatePhoneInput(raw) {
  if (typeof raw !== 'string' || CONTROL_CHAR_RE.test(raw)) return { ok: false, message: '联系电话格式无效，请勿包含控制字符' }
  const trimmed = raw.trim()
  if (!trimmed) return { ok: false, message: '请填写联系电话' }
  if (trimmed.length > 30 || !PHONE_RE.test(trimmed)) return { ok: false, message: '请填写有效的联系电话' }
  return { ok: true, value: trimmed }
}

function projectRequirements(req) {
  return Object.freeze({
    reviewRequired: Boolean(req.review_required),
    proofRequired: Boolean(req.proof_required),
    expiryRequired: Boolean(req.expiry_required),
    reviewLabel: req.review_required ? '需平台审核' : '免审直接生效',
    proofLabel: req.proof_required ? '需上传证明照片' : '证明照片选填',
    expiryLabel: req.expiry_required ? '需填写有效期' : '有效期选填',
  })
}

function projectOptionsView(optionsPage) {
  const nameById = new Map(optionsPage.areas.map(area => [area.id, area.name]))
  const areas = optionsPage.areas.map(area => {
    const chain = area.ancestors.map(id => nameById.get(id)).filter(Boolean)
    chain.push(area.name)
    return Object.freeze({
      id: area.id,
      name: area.name,
      pathLabel: chain.join(' / '),
      ancestors: area.ancestors,
      hasChildren: optionsPage.areas.some(other => other.ancestors.includes(area.id)),
    })
  })
  const skills = optionsPage.skills.map(skill => Object.freeze({
    id: skill.id,
    name: skill.name,
    kind: skill.kind,
    kindLabel: skill.kind === 2 ? '资质' : '技能',
    requirements: projectRequirements(skill.requirements),
  }))
  return Object.freeze({
    maxPhotos: optionsPage.max_photos,
    areas: Object.freeze(areas),
    skills: Object.freeze(skills),
  })
}

function projectAgreementView(agreement) {
  return Object.freeze({
    publishedAtText: formatIsoTime(agreement.published_at),
    body: agreement.body,
  })
}

function projectAcceptedAgreementView(agreement) {
  return Object.freeze({
    publishedAtText: formatIsoTime(agreement.published_at),
    agreedAtText: formatIsoTime(agreement.agreed_at),
    body: agreement.body,
  })
}

function projectApplicationSkill(skill) {
  let statusLabel = '未提交'
  let statusTone = 'muted'
  let statusNote = '当前尚未提交该项技能材料，可按要求补充提交。'
  if (skill.status === 0) {
    statusLabel = '待审核'
    statusTone = 'warn'
    statusNote = '材料已提交，正在等待平台审核。'
  } else if (skill.status === 1) {
    statusLabel = '已通过'
    statusTone = skill.effective ? 'ok' : 'warn'
    if (!skill.enabled) {
      statusNote = '该项能力当前未启用，暂不可提交或用于接单。'
    } else if (skill.effective) {
      statusNote = skill.expires_at ? '当前有效，按所列有效期生效。' : '当前有效。'
    } else {
      statusNote = '主状态为已通过，但当前未生效，可能已到期或待补齐材料。'
    }
  } else if (skill.status === 2) {
    statusLabel = '已驳回'
    statusTone = 'danger'
    statusNote = '该项审核未通过，请按原因修改后重新提交。'
  } else if (skill.status === 3) {
    statusLabel = '已停用'
    statusTone = 'muted'
    statusNote = '该项已停用，当前不可提交或使用。'
  }

  let renewal = null
  if (skill.renewal === 'pending') {
    renewal = Object.freeze({
      status: 'pending',
      label: '续审待审核',
      tone: 'warn',
      reason: '',
      note: skill.effective ? '新材料审核通过前保留原有效状态。' : '等待续审通过并生效。',
    })
  } else if (skill.renewal === 'rejected') {
    renewal = Object.freeze({
      status: 'rejected',
      label: '续审已驳回',
      tone: 'danger',
      reason: skill.reason || '',
      note: '请按原因补充材料后重新提交。',
    })
  } else if (skill.renewal === 'approved') {
    renewal = Object.freeze({
      status: 'approved',
      label: skill.status === 3 ? '历史续审已通过' : '最近续审已通过',
      tone: skill.effective ? 'ok' : 'muted',
      reason: '',
      note: skill.effective ? '当前有效状态以上方主状态为准。' : '当前未生效，以上方主状态为准。',
    })
  }

  let requirements = null
  let actionLabel = ''
  if (skill.can_submit && skill.requirements) {
    requirements = projectRequirements(skill.requirements)
    if (skill.status === 2 || skill.renewal === 'rejected') {
      actionLabel = '重新提交'
    } else if (skill.status === null) {
      actionLabel = '补充提交'
    } else if (!skill.requirements.review_required && !skill.effective) {
      actionLabel = '提交生效'
    } else if (skill.requirements.proof_required) {
      actionLabel = skill.effective ? '更新证明' : '补充证明'
    } else {
      actionLabel = '更新提交'
    }
  }

  return Object.freeze({
    id: skill.id,
    name: skill.name,
    kind: skill.kind,
    kindLabel: skill.kind === 2 ? '资质' : '技能',
    status: skill.status,
    statusLabel,
    statusTone,
    enabled: skill.enabled,
    effective: skill.effective,
    effectiveLabel: skill.effective ? '当前有效' : '当前未生效',
    effectiveTone: skill.effective ? 'ok' : (skill.status === 3 || !skill.enabled ? 'muted' : 'warn'),
    expiresAtText: skill.expires_at ? '有效期至 ' + formatIsoTime(skill.expires_at) : '未设到期时间',
    statusNote,
    statusReason: skill.status === 2 ? (skill.reason || '') : '',
    canSubmit: Boolean(skill.can_submit),
    requirements,
    actionLabel,
    renewal,
  })
}

function projectApplicationView(appPage) {
  const hasDetail = typeof appPage.area_id === 'number' && Array.isArray(appPage.skills)
  const skills = hasDetail ? appPage.skills.map(projectApplicationSkill) : []
  const hasSubmittableSkill = skills.some(item => item.canSubmit)

  let badge = '状态待核实'
  let tone = 'muted'
  let title = '入驻申请状态'
  let summary = '当前申请状态请以平台核实为准。'
  let next = '可点击刷新进度查看最新状态。'
  if (appPage.status === 0) {
    badge = '审核中'
    tone = 'pending'
    title = '入驻审核中'
    summary = '已提交入驻申请，平台正在核实资料，结果将在此页更新。'
    next = hasSubmittableSkill
      ? '如下方技能支持补充或提交，可按要求办理；其余内容请等待平台审核。'
      : '请耐心等待平台审核，期间无需重复提交。'
  } else if (appPage.status === 2) {
    badge = '已驳回'
    tone = 'reject'
    title = '入驻申请已驳回'
    summary = '本次申请未通过审核，请按驳回原因核对并修改资料。'
    next = appPage.can_resubmit
      ? '可先补充需调整的技能材料，再点击「修改并补交」沿原申请重新提交。'
      : '当前记录暂不支持在线补交，请联系平台核实。'
  } else if (appPage.status === 1) {
    badge = '已通过'
    tone = 'ready'
    title = '入驻审核已通过'
    summary = '您已具备服务人员资格，当前状态正常。'
    next = '本页不会自动切换至服务人员端，如需进入工作台，请返回「我的」页面手动切换身份。'
  } else if (appPage.status === 4) {
    badge = '休息中'
    tone = 'rest'
    title = '入驻审核已通过 · 休息中'
    summary = '您已具备服务人员资格，当前处于休息状态，不会自动接新单。'
    next = '本页不会自动切换至服务人员端，如需查看排班或调整状态，请返回「我的」页面手动切换身份。'
  } else if (appPage.status === 3) {
    badge = '已停用'
    tone = 'stopped'
    title = '服务人员已停用'
    summary = '当前服务人员资格已停用，暂不可进入工作台，也无需重复申请。'
    next = '如需恢复资格或了解详情，请联系平台核实。'
  }

  const hasOnlineRecord = appPage.applied_at !== null
  return Object.freeze({
    status: appPage.status,
    badge,
    tone,
    title,
    summary,
    next,
    hasOnlineRecord,
    appliedAtText: hasOnlineRecord ? formatIsoTime(appPage.applied_at) : '',
    hasDetail,
    areaId: hasDetail ? appPage.area_id : null,
    areaIds: hasDetail ? Object.freeze([...appPage.area_ids]) : Object.freeze([]),
    skills: Object.freeze(skills),
    reason: appPage.can_resubmit ? (appPage.reason || '请按平台核实要求修改资料后重新提交。') : '',
    canResubmit: Boolean(appPage.can_resubmit),
    canEnter: Boolean(appPage.can_enter),
    canViewAcceptedAgreement: hasOnlineRecord,
  })
}

function cloneSkillDrafts(map) {
  const copy = {}
  const keys = Object.keys(map || {})
  for (let i = 0; i < keys.length; i += 1) {
    const key = keys[i]
    const item = map[key]
    copy[key] = {
      expiryDate: item?.expiryDate || '',
      filePaths: Array.isArray(item?.filePaths) ? [...item.filePaths] : [],
      brokenPhotos: {},
    }
  }
  return copy
}

function mutationFailureKind(error) {
  if (error?.statusCode === 409) return 'conflict'
  if (error?.code === 'confirmation_required') return 'session_refreshed'
  if (error?.stage === 'photo') return 'photo'
  if (error?.statusCode === 400 || error?.statusCode === 422) return 'validation'
  if (['role_changed', 'role_unavailable', 'staff_unavailable'].includes(error?.code)) return 'role_changed'
  return 'ambiguous'
}

export function useLiveApplication(options = {}) {
  const now = typeof options?.now === 'function' ? options.now : () => Date.now()

  // Lifecycle & gate refs
  const visible = ref(false)
  const unloaded = ref(false)
  const phase = ref('idle')
  const loading = ref(false)
  const blockedReason = ref('')
  const statusTitle = ref('')
  const statusDescription = ref('')
  const notice = ref('')
  const noticeTone = ref('')

  // Server view refs (strictly frozen projections — no opaque proofs or internal secrets)
  const entry = ref('')
  const entryView = shallowRef(null)
  const optionsView = shallowRef(null)
  const hasOptionsProof = ref(false)
  const agreementView = shallowRef(null)
  const hasAgreementProof = ref(false)
  const loadingAgreement = ref(false)
  const agreementError = ref('')
  const applicationView = shallowRef(null)
  const hasApplicationProof = ref(false)
  const acceptedAgreementView = shallowRef(null)
  const acceptedAgreementOpen = ref(false)
  const loadingAcceptedAgreement = ref(false)
  const acceptedAgreementMessage = ref('')

  // Fresh application draft refs
  const step = ref('intro')
  const applyName = ref('')
  const applyPhone = ref('')
  const applyAreaId = ref(null)
  const applyAreaIds = ref([])
  const applySkillIds = ref([])
  const applySkillDrafts = shallowRef({})
  const applyAgree = ref(false)
  const applyFormError = ref('')
  const applyErrorField = ref('')
  const applyConfirmOpen = ref(false)
  const submittingApply = ref(false)

  // Rejected correction/resubmission draft refs
  const resubmitOpen = ref(false)
  const resubmitName = ref('')
  const resubmitPhone = ref('')
  const resubmitChangeArea = ref(false)
  const resubmitAreaId = ref('')
  const resubmitAreaIdsText = ref('')
  const resubmitConfirmed = ref(false)
  const resubmitFormError = ref('')
  const resubmitConfirmOpen = ref(false)
  const submittingResubmit = ref(false)

  // Application skill follow-up draft refs
  const followupSkill = shallowRef(null)
  const followupPhoto = ref('')
  const followupPhotoBroken = ref(false)
  const followupExpiryDate = ref('')
  const followupError = ref('')
  const followupErrorField = ref('')
  const submittingSkill = ref(false)

  // Shared native picker ref
  const pickingPhoto = ref(false)

  // Opaque objects & authority handles live strictly outside Vue reactivity.
  let pinnedOwner = nonEmptyText(profile.value?.user_no) ? profile.value.user_no.trim() : ''
  let verifiedRenewal = null
  let hadSession = false
  let activeRole = null
  let rawOptionsPage = null
  let rawAgreement = null
  let rawApplicationPage = null
  let epoch = 0
  let opSeq = 0
  let photoSeq = 0
  let hideSeq = 0
  let inFlightRole = null
  let refreshingRole = false
  let pickerResume = null

  function clearApplyDraft() {
    step.value = 'intro'
    applyName.value = ''
    applyPhone.value = ''
    applyAreaId.value = null
    applyAreaIds.value = []
    applySkillIds.value = []
    applySkillDrafts.value = {}
    applyAgree.value = false
    applyFormError.value = ''
    applyErrorField.value = ''
    applyConfirmOpen.value = false
  }

  function clearResubmitDraft() {
    resubmitOpen.value = false
    resubmitName.value = ''
    resubmitPhone.value = ''
    resubmitChangeArea.value = false
    resubmitAreaId.value = ''
    resubmitAreaIdsText.value = ''
    resubmitConfirmed.value = false
    resubmitFormError.value = ''
    resubmitConfirmOpen.value = false
  }

  function clearFollowupDraft() {
    followupSkill.value = null
    followupPhoto.value = ''
    followupPhotoBroken.value = false
    followupExpiryDate.value = ''
    followupError.value = ''
    followupErrorField.value = ''
  }

  function clearAcceptedAgreement() {
    acceptedAgreementView.value = null
    acceptedAgreementOpen.value = false
    loadingAcceptedAgreement.value = false
    acceptedAgreementMessage.value = ''
  }

  function clearPrivateData({ keepNotice = false, keepPickerResume = false } = {}) {
    epoch += 1
    opSeq += 1
    if (!keepPickerResume) {
      photoSeq += 1
      pickerResume = null
      pickingPhoto.value = false
    }
    activeRole = null
    rawOptionsPage = null
    rawAgreement = null
    rawApplicationPage = null
    entry.value = ''
    entryView.value = null
    optionsView.value = null
    hasOptionsProof.value = false
    agreementView.value = null
    hasAgreementProof.value = false
    loadingAgreement.value = false
    agreementError.value = ''
    applicationView.value = null
    hasApplicationProof.value = false
    clearAcceptedAgreement()
    clearApplyDraft()
    clearResubmitDraft()
    clearFollowupDraft()
    loading.value = false
    submittingApply.value = false
    submittingResubmit.value = false
    submittingSkill.value = false
    if (!keepNotice) {
      notice.value = ''
      noticeTone.value = ''
    }
  }

  function blockPage(reason) {
    blockedReason.value = reason
    pinnedOwner = ''
    clearPrivateData()
    phase.value = 'blocked'
    statusTitle.value = '当前页面暂不可访问'
    statusDescription.value = reason
  }

  function checkSession({ requireRoleMatch = true } = {}) {
    if (unloaded.value || blockedReason.value) return false
    if (demoMode) {
      blockPage('当前模式不支持在线服务人员入驻')
      return false
    }
    if (!isSessionAppCurrent()) {
      blockPage('应用已切换，请重新打开小程序')
      return false
    }
    if (configurationStatus.value === 'disabled') {
      blockPage('当前小程序已暂停服务')
      return false
    }
    if (!signedIn.value) {
      if (hadSession || pinnedOwner || pickerResume) {
        blockPage('登录状态已失效，请返回我的页面重新登录')
      }
      return false
    }
    if (verifiedRenewal !== null && unverifiedRenewals.value !== verifiedRenewal) {
      blockPage('登录状态已变化，请返回后重新进入')
      return false
    }
    if (pinnedOwner && profile.value?.user_no !== pinnedOwner) {
      blockPage('账号已变化，请返回后重新进入')
      return false
    }
    if (requireRoleMatch && activeRole && !refreshingRole && configurationStatus.value === 'ready' && currentBuyerRole() !== activeRole) {
      blockPage('当前身份已变化，请返回后重新进入')
      return false
    }
    return true
  }

  function isCurrent(ticket) {
    return visible.value && !unloaded.value && ticket === epoch && checkSession() && configurationStatus.value === 'ready'
  }

  watch(
    [signedIn, () => profile.value?.user_no, configurationStatus, unverifiedRenewals],
    () => {
      if (!checkSession()) return
      if (phase.value === 'ready' && configurationStatus.value !== 'ready') {
        clearPrivateData()
        phase.value = 'error'
        statusTitle.value = '应用状态暂未确认'
        statusDescription.value = '请稍后点击重新加载'
      }
    },
    { flush: 'sync' },
  )

  const canView = computed(() =>
    visible.value &&
    !unloaded.value &&
    phase.value === 'ready' &&
    !blockedReason.value &&
    !demoMode &&
    isSessionAppCurrent() &&
    configurationStatus.value === 'ready' &&
    signedIn.value &&
    !!entry.value,
  )
  const busy = computed(() =>
    loading.value ||
    loadingAgreement.value ||
    loadingAcceptedAgreement.value ||
    submittingApply.value ||
    submittingResubmit.value ||
    submittingSkill.value ||
    pickingPhoto.value,
  )
  const canRetry = computed(() =>
    visible.value && !unloaded.value && phase.value === 'error' && !blockedReason.value && !loading.value,
  )
  const modalOpen = computed(() =>
    Boolean(applyConfirmOpen.value || resubmitConfirmOpen.value || acceptedAgreementOpen.value || followupSkill.value),
  )
  const pageTitle = computed(() => {
    if (!canView.value) return '服务人员入驻'
    if (entry.value === 'open' && step.value === 'apply') return '入驻申请'
    if (entry.value === 'existing') return '申请进度'
    return '服务人员入驻'
  })
  const todayKey = computed(() => {
    // Depend on visible so the date key refreshes reactively on re-show.
    void visible.value
    return beijingTodayKey(now())
  })
  const applySubAreas = computed(() => {
    if (!optionsView.value || !applyAreaId.value) return []
    return optionsView.value.areas.filter(area => area.ancestors.includes(applyAreaId.value))
  })
  const selectedApplySkills = computed(() => {
    if (!optionsView.value || !applySkillIds.value.length) return []
    const maxPhotos = optionsView.value.maxPhotos
    const drafts = applySkillDrafts.value
    const result = []
    for (let i = 0; i < applySkillIds.value.length; i += 1) {
      const id = applySkillIds.value[i]
      const option = optionsView.value.skills.find(skill => skill.id === id)
      if (!option) continue
      const draft = drafts[id] || { expiryDate: '', filePaths: [], brokenPhotos: {} }
      const parsed = draft.expiryDate ? beijingDateToExpiresAt(draft.expiryDate, now()) : null
      result.push(Object.freeze({
        ...option,
        expiryDate: draft.expiryDate,
        expiryPast: Boolean(parsed && !parsed.ok),
        expiryPreview: parsed?.ok ? '提交为北京时间 ' + parsed.displayText : '',
        filePaths: Object.freeze([...draft.filePaths]),
        brokenPhotos: Object.freeze({ ...draft.brokenPhotos }),
        remainingPhotos: Math.max(0, maxPhotos - draft.filePaths.length),
        canAddPhoto: draft.filePaths.length < maxPhotos,
      }))
    }
    return result
  })
  const applyConfirmSummary = computed(() => {
    if (!applyConfirmOpen.value || !optionsView.value) return null
    const mainArea = optionsView.value.areas.find(area => area.id === applyAreaId.value)
    const subAreaNames = applyAreaIds.value
      .map(id => optionsView.value.areas.find(area => area.id === id)?.name)
      .filter(Boolean)
    return Object.freeze({
      name: applyName.value.trim(),
      phone: applyPhone.value.trim(),
      mainAreaText: mainArea ? mainArea.pathLabel : '',
      subAreasText: subAreaNames.length ? subAreaNames.join('、') : '未另选下级范围',
      skills: Object.freeze(selectedApplySkills.value.map(skill => Object.freeze({
        id: skill.id,
        name: skill.name,
        photoCount: skill.filePaths.length,
        expiryText: skill.expiryDate || '未填写',
      }))),
    })
  })
  const followupExpiryParsed = computed(() =>
    followupExpiryDate.value ? beijingDateToExpiresAt(followupExpiryDate.value, now()) : null,
  )
  const followupExpiryPast = computed(() => Boolean(followupExpiryParsed.value && !followupExpiryParsed.value.ok))
  const followupExpiryPreview = computed(() =>
    followupExpiryParsed.value?.ok ? '提交为北京时间 ' + followupExpiryParsed.value.displayText : '',
  )
  const resubmitSummary = computed(() => {
    if (!resubmitConfirmOpen.value) return null
    const name = resubmitName.value.trim()
    const phone = resubmitPhone.value.trim()
    const mainId = resubmitChangeArea.value ? resubmitAreaId.value.trim() : ''
    const subIds = resubmitChangeArea.value ? parseAreaIdsText(resubmitAreaIdsText.value, parsePositiveId(mainId)) : null
    return Object.freeze({
      nameText: name || '保持不变',
      phoneText: phone || '保持不变',
      areaText: resubmitChangeArea.value
        ? '主地区 #' + mainId + (subIds?.ok && subIds.ids.length ? ' · 下级 #' + subIds.ids.join('、#') : ' · 无下级范围')
        : '保持不变',
    })
  })

  async function acquireFreshRole(ticket) {
    if (inFlightRole) {
      await inFlightRole.catch(() => {})
      if (!isCurrent(ticket)) return { ok: false }
    }
    refreshingRole = true
    const rolePromise = readSessionRole()
    inFlightRole = rolePromise
    let freshRole
    try {
      freshRole = await rolePromise
    } finally {
      refreshingRole = false
      if (inFlightRole === rolePromise) inFlightRole = null
    }
    if (!visible.value || !unloaded.value === false || ticket !== epoch) return { ok: false }
    if (!checkSession({ requireRoleMatch: false }) || configurationStatus.value !== 'ready') return { ok: false }
    if (profile.value?.user_no !== pinnedOwner) {
      blockPage('账号已变化，请返回后重新进入')
      return { ok: false }
    }
    if (freshRole?.role === 'staff') {
      clearPrivateData()
      phase.value = 'role_denied'
      statusTitle.value = '当前为服务人员身份'
      statusDescription.value = '请返回我的页面切换为用户身份后再查看或申请服务人员入驻。'
      return { ok: false }
    }
    if (freshRole?.role !== 'user' || currentBuyerRole() !== freshRole) {
      blockPage('当前身份已变化，请返回后重新进入')
      return { ok: false }
    }
    return { ok: true, role: freshRole }
  }

  function applyExistingState(appPage) {
    rawOptionsPage = null
    rawAgreement = null
    hasOptionsProof.value = false
    hasAgreementProof.value = false
    optionsView.value = null
    agreementView.value = null
    entryView.value = null
    rawApplicationPage = appPage.revision ? appPage : null
    hasApplicationProof.value = Boolean(rawApplicationPage)
    applicationView.value = projectApplicationView(appPage)
    entry.value = 'existing'
  }

  function applyClosedState(entryCode) {
    rawOptionsPage = null
    rawAgreement = null
    rawApplicationPage = null
    hasOptionsProof.value = false
    hasAgreementProof.value = false
    hasApplicationProof.value = false
    optionsView.value = null
    agreementView.value = null
    applicationView.value = null
    entry.value = entryCode
    entryView.value = ENTRY_META[entryCode] || ENTRY_META.closed
  }

  async function ensureUserIdentity(ticket) {
    await checkAppAccess()
    if (!visible.value || unloaded.value || ticket !== epoch) return false
    if (!checkSession({ requireRoleMatch: false })) return false
    if (configurationStatus.value !== 'ready') {
      clearPrivateData()
      phase.value = 'error'
      statusTitle.value = '应用状态暂未确认'
      statusDescription.value = '请稍后点击重新加载'
      return false
    }
    const needsProfile = !pinnedOwner || !nonEmptyText(profile.value?.user_no) ||
      (verifiedRenewal === null && unverifiedRenewals.value > 0)
    if (needsProfile) {
      const renewalsBefore = unverifiedRenewals.value
      await readProfile()
      if (!visible.value || unloaded.value || ticket !== epoch) return false
      if (!checkSession({ requireRoleMatch: false })) return false
      if (configurationStatus.value !== 'ready') {
        clearPrivateData()
        phase.value = 'error'
        statusTitle.value = '应用状态暂未确认'
        statusDescription.value = '请稍后点击重新加载'
        return false
      }
      if (unverifiedRenewals.value !== renewalsBefore) {
        blockPage('登录状态已变化，请返回后重新进入')
        return false
      }
    }
    const currentOwner = typeof profile.value?.user_no === 'string' ? profile.value.user_no.trim() : ''
    if (!nonEmptyText(currentOwner)) throw new Error('missing_owner')
    if (pinnedOwner && currentOwner !== pinnedOwner) {
      blockPage('账号已变化，请返回后重新进入')
      return false
    }
    pinnedOwner = currentOwner
    if (verifiedRenewal === null) verifiedRenewal = unverifiedRenewals.value
    return true
  }

  async function load({ noticeMessage = '', noticeKind = '' } = {}) {
    if (!visible.value || unloaded.value || blockedReason.value) return false
    if (demoMode) {
      blockPage('当前模式不支持在线服务人员入驻')
      return false
    }
    if (!isSessionAppCurrent()) {
      blockPage('应用已切换，请重新打开小程序')
      return false
    }
    if (configurationStatus.value === 'disabled') {
      blockPage('当前小程序已暂停服务')
      return false
    }
    if (!signedIn.value) {
      if (hadSession || pinnedOwner || pickerResume) {
        blockPage('登录状态已失效，请返回我的页面重新登录')
      } else {
        phase.value = 'guest'
        statusTitle.value = '请先登录'
        statusDescription.value = '请返回我的页面登录后查看入驻申请或申请加入。'
      }
      return false
    }
    hadSession = true
    clearPrivateData({ keepNotice: Boolean(noticeMessage) })
    phase.value = 'loading'
    loading.value = true
    statusTitle.value = '正在核对入驻状态…'
    statusDescription.value = ''
    const ticket = epoch
    try {
      if (!(await ensureUserIdentity(ticket))) return false
      const roleResult = await acquireFreshRole(ticket)
      if (!roleResult.ok) return false
      const freshRole = roleResult.role
      activeRole = freshRole

      const appPage = await asBuyer(freshRole, readStaffApplication)
      if (!isCurrent(ticket) || activeRole !== freshRole) return false

      if (appPage.entry === 'open') {
        const optionsPage = await asBuyer(freshRole, readStaffOnboardingOptions)
        if (!isCurrent(ticket) || activeRole !== freshRole) return false
        if (optionsPage.can_apply) {
          rawOptionsPage = optionsPage
          hasOptionsProof.value = true
          optionsView.value = projectOptionsView(optionsPage)
          entry.value = 'open'
          step.value = 'intro'
        } else if (optionsPage.entry === 'existing') {
          const freshApp = await asBuyer(freshRole, readStaffApplication)
          if (!isCurrent(ticket) || activeRole !== freshRole) return false
          if (freshApp.entry === 'existing') applyExistingState(freshApp)
          else applyClosedState(freshApp.entry)
        } else {
          applyClosedState(optionsPage.entry)
        }
      } else if (appPage.entry === 'existing') {
        applyExistingState(appPage)
      } else {
        applyClosedState(appPage.entry)
      }

      phase.value = 'ready'
      if (noticeMessage) {
        notice.value = noticeMessage
        noticeTone.value = noticeKind || 'info'
      }
      return true
    } catch (error) {
      if (ticket !== epoch || !visible.value || unloaded.value) return false
      if (!checkSession({ requireRoleMatch: false })) return false
      if (error?.statusCode === 403) {
        blockPage('当前账号暂不可访问服务人员入驻，请返回核实')
        return false
      }
      clearPrivateData()
      phase.value = 'error'
      statusTitle.value = '暂时无法读取入驻状态'
      statusDescription.value = '请检查网络与登录状态后点击重新加载。'
      return false
    } finally {
      if (ticket === epoch) loading.value = false
    }
  }

  async function reloadAfterMutation(outcome) {
    const ok = await load()
    if (!visible.value || unloaded.value || blockedReason.value || phase.value === 'role_denied') return ok
    if (!ok) {
      const saved = outcome.kind === 'apply_saved' || outcome.kind === 'resubmit_saved' || outcome.kind === 'skill_saved'
      if (phase.value === 'error') {
        statusTitle.value = saved ? '操作已返回，进度暂未核实' : '提交结果未获确认'
        statusDescription.value = saved
          ? '请勿重复提交，点击重新加载查看最新进度。'
          : '未自动重试，请勿重复提交；稍后点击重新加载核对本人申请状态。'
      }
      return false
    }

    let message = ''
    let tone = 'warning'
    if (outcome.kind === 'apply_saved') {
      if (entry.value === 'existing' && applicationView.value?.status === 0) {
        message = '入驻申请已提交，当前正在等待平台审核。'
        tone = 'success'
      } else {
        message = '入驻申请已提交，已刷新最新进度，请以当前显示为准。'
        tone = 'info'
      }
    } else if (outcome.kind === 'apply_failed') {
      if (outcome.reasonKind === 'conflict') {
        message = '入驻开放状态、协议或配置已变化，本次申请未生效，已刷新最新状态，请重新核对。'
      } else if (outcome.reasonKind === 'session_refreshed') {
        message = '登录状态已刷新，本次申请未自动重发，已重新读取最新状态，请核对后再操作。'
      } else if (outcome.reasonKind === 'photo') {
        message = '证明图片无法读取或超出要求（仅支持 JPG/PNG/WebP，总计不超过 10 MB），已刷新最新配置，请重新选择图片并确认协议后提交。'
      } else if (outcome.reasonKind === 'validation') {
        message = '申请资料未通过校验，已刷新最新配置，请核对后重新确认协议并提交。'
      } else if (outcome.reasonKind === 'role_changed') {
        message = '身份状态已更新，本次提交未生效，已重新读取最新状态。'
      } else if (entry.value === 'existing') {
        message = '上次提交结果未获确认，已核对到您已有入驻申请记录，请勿重复提交。'
      } else {
        message = '提交结果未获确认，未自动重试。已重新读取最新状态，请核对后再决定是否重新提交。'
      }
    } else if (outcome.kind === 'resubmit_saved') {
      if (entry.value === 'existing' && applicationView.value?.status === 0) {
        message = '已重新提交入驻申请，当前正在等待平台审核。'
        tone = 'success'
      } else {
        message = '重新提交已返回，已刷新最新申请进度，请以当前显示为准。'
        tone = 'info'
      }
    } else if (outcome.kind === 'resubmit_failed') {
      if (outcome.reasonKind === 'conflict') {
        message = '申请状态或版本已变化，本次补交未生效，已刷新最新申请进度。'
      } else if (outcome.reasonKind === 'session_refreshed') {
        message = '登录状态已刷新，本次补交未自动重发，已刷新最新申请进度，请核对后再操作。'
      } else if (outcome.reasonKind === 'validation') {
        message = '补交资料未通过校验，已刷新最新申请进度，请核对后重试。'
      } else if (outcome.reasonKind === 'role_changed') {
        message = '身份状态已更新，本次补交未生效，已重新读取最新状态。'
      } else {
        message = '重新提交结果未获确认，未自动重试。已刷新最新申请进度，请核对后再操作。'
      }
    } else if (outcome.kind === 'skill_saved') {
      if (!outcome.reviewRequired) {
        message = '已提交「' + outcome.skillName + '」，该项已生效，已刷新最新申请进度。'
        tone = 'success'
      } else if (outcome.prevStatus === 1) {
        message = '已提交「' + outcome.skillName + '」续审材料，当前待平台审核，已刷新最新申请进度。'
        tone = 'info'
      } else {
        message = '已提交「' + outcome.skillName + '」审核材料，当前待平台审核，已刷新最新申请进度。'
        tone = 'info'
      }
    } else if (outcome.kind === 'skill_failed') {
      if (outcome.reasonKind === 'conflict') {
        message = '申请状态或技能版本已变化，本次提交未生效，已刷新最新申请进度。'
      } else if (outcome.reasonKind === 'session_refreshed') {
        message = '登录状态已刷新，本次提交未自动重发，已刷新最新申请进度，请核对后再操作。'
      } else if (outcome.reasonKind === 'photo') {
        message = '证明图片无法读取或格式不符，已刷新最新申请进度，请重新选择图片后提交。'
      } else if (outcome.reasonKind === 'validation') {
        message = '技能材料未通过校验，已刷新最新申请进度，请核对要求后重试。'
      } else if (outcome.reasonKind === 'role_changed') {
        message = '身份状态已更新，本次提交未生效，已重新读取最新状态。'
      } else {
        message = '提交结果未获确认，未自动重试。已刷新最新申请进度，请核对后再操作。'
      }
    }

    if (message) {
      notice.value = message
      noticeTone.value = tone
    }
    return true
  }

  function refresh() {
    if (busy.value || (activeRole && !checkSession())) return false
    return load()
  }

  async function loadOnboardingAgreement() {
    if (!canView.value || entry.value !== 'open' || !rawOptionsPage || !activeRole ||
        loadingAgreement.value || submittingApply.value || pickingPhoto.value || !checkSession()) {
      return false
    }
    const ticket = epoch
    const op = ++opSeq
    const roleRef = activeRole
    const pageRef = rawOptionsPage
    loadingAgreement.value = true
    agreementError.value = ''
    applyAgree.value = false
    rawAgreement = null
    agreementView.value = null
    hasAgreementProof.value = false
    try {
      const doc = await asBuyer(roleRef, readStaffOnboardingAgreement, pageRef)
      if (op !== opSeq || !isCurrent(ticket) || activeRole !== roleRef || rawOptionsPage !== pageRef) return false
      rawAgreement = doc
      hasAgreementProof.value = true
      agreementView.value = projectAgreementView(doc)
      return true
    } catch (error) {
      if (op !== opSeq || !visible.value || unloaded.value) return false
      if (!checkSession()) return false
      if (error?.statusCode === 409) {
        await load({ noticeMessage: '入驻协议或配置已更新，已重新读取最新状态，请重新核对。', noticeKind: 'warning' })
        return false
      }
      if (error?.statusCode === 403) {
        blockPage('当前账号暂不可访问入驻协议，请返回核实')
        return false
      }
      if (isRoleOrAccessError(error)) {
        await load({ noticeMessage: '身份状态已更新，已重新读取最新入驻状态。', noticeKind: 'warning' })
        return false
      }
      agreementError.value = '入驻协议暂时无法读取，请点击重试或刷新页面。'
      return false
    } finally {
      if (op === opSeq) loadingAgreement.value = false
    }
  }

  function startApplication() {
    if (!canView.value || entry.value !== 'open' || !rawOptionsPage || busy.value || !checkSession()) return false
    step.value = 'apply'
    applyFormError.value = ''
    applyErrorField.value = ''
    if (!rawAgreement && !loadingAgreement.value) {
      loadOnboardingAgreement()
    }
    return true
  }

  function backToIntro() {
    if (submittingApply.value || pickingPhoto.value) return false
    step.value = 'intro'
    applyConfirmOpen.value = false
    return true
  }

  function canEditApply() {
    return canView.value && entry.value === 'open' && step.value === 'apply' &&
      !submittingApply.value && !pickingPhoto.value && !applyConfirmOpen.value
  }

  function clearApplyError(field) {
    if (!field || applyErrorField.value === field) {
      applyFormError.value = ''
      applyErrorField.value = ''
    }
  }

  function setApplyName(value) {
    if (!canEditApply()) return false
    applyName.value = typeof value === 'string' ? value : ''
    clearApplyError('name')
    return true
  }

  function setApplyPhone(value) {
    if (!canEditApply()) return false
    applyPhone.value = typeof value === 'string' ? value : ''
    clearApplyError('phone')
    return true
  }

  function selectApplyArea(areaId) {
    if (!canEditApply() || !optionsView.value?.areas.some(area => area.id === areaId)) return false
    if (applyAreaId.value !== areaId) {
      applyAreaId.value = areaId
      applyAreaIds.value = []
    }
    clearApplyError('area')
    return true
  }

  function toggleApplySubArea(areaId) {
    if (!canEditApply() || !applySubAreas.value.some(area => area.id === areaId)) return false
    const nextSet = new Set(applyAreaIds.value)
    if (nextSet.has(areaId)) nextSet.delete(areaId)
    else nextSet.add(areaId)
    applyAreaIds.value = applySubAreas.value.filter(area => nextSet.has(area.id)).map(area => area.id)
    clearApplyError('area')
    return true
  }

  function toggleApplySkill(skillId) {
    if (!canEditApply() || !optionsView.value?.skills.some(skill => skill.id === skillId)) return false
    const nextDrafts = { ...applySkillDrafts.value }
    if (applySkillIds.value.includes(skillId)) {
      applySkillIds.value = applySkillIds.value.filter(id => id !== skillId)
      delete nextDrafts[skillId]
    } else {
      const nextSet = new Set(applySkillIds.value)
      nextSet.add(skillId)
      applySkillIds.value = optionsView.value.skills.filter(skill => nextSet.has(skill.id)).map(skill => skill.id)
      nextDrafts[skillId] = { expiryDate: '', filePaths: [], brokenPhotos: {} }
    }
    applySkillDrafts.value = nextDrafts
    clearApplyError('skills')
    return true
  }

  function setApplySkillExpiry(skillId, dateStr) {
    if (!canEditApply() || !applySkillIds.value.includes(skillId)) return false
    const current = applySkillDrafts.value[skillId] || { expiryDate: '', filePaths: [], brokenPhotos: {} }
    applySkillDrafts.value = {
      ...applySkillDrafts.value,
      [skillId]: { ...current, expiryDate: typeof dateStr === 'string' ? dateStr.trim() : '' },
    }
    clearApplyError('skill-' + skillId)
    return true
  }

  function clearApplySkillExpiry(skillId) {
    return setApplySkillExpiry(skillId, '')
  }

  function removeApplySkillPhoto(skillId, index) {
    if (!canEditApply() || !applySkillIds.value.includes(skillId)) return false
    const current = applySkillDrafts.value[skillId]
    if (!current || !Number.isInteger(index) || index < 0 || index >= current.filePaths.length) return false
    const nextPaths = current.filePaths.filter((_, i) => i !== index)
    applySkillDrafts.value = {
      ...applySkillDrafts.value,
      [skillId]: { ...current, filePaths: nextPaths, brokenPhotos: {} },
    }
    clearApplyError('skill-' + skillId)
    return true
  }

  function markApplyPhotoBroken(skillId, index) {
    const current = applySkillDrafts.value[skillId]
    if (!current || !Number.isInteger(index) || index < 0 || index >= current.filePaths.length) return
    applySkillDrafts.value = {
      ...applySkillDrafts.value,
      [skillId]: { ...current, brokenPhotos: { ...current.brokenPhotos, [index]: true } },
    }
  }

  function toggleApplyAgree() {
    if (!canEditApply()) return false
    if (!rawAgreement || !agreementView.value) {
      applyErrorField.value = 'agree'
      applyFormError.value = '请先加载并阅读实际入驻协议后再勾选同意'
      return false
    }
    applyAgree.value = !applyAgree.value
    clearApplyError('agree')
    return true
  }

  function applyPickedPaths(saved, paths, errMsg) {
    if (saved.kind === 'apply') {
      if (!applySkillIds.value.includes(saved.skillId) || !optionsView.value) return false
      if (errMsg) {
        applyErrorField.value = 'skill-' + saved.skillId
        applyFormError.value = errMsg
        return false
      }
      if (!Array.isArray(paths) || !paths.length) return false
      const current = applySkillDrafts.value[saved.skillId] || { expiryDate: '', filePaths: [], brokenPhotos: {} }
      const room = Math.max(0, optionsView.value.maxPhotos - current.filePaths.length)
      const merged = [...current.filePaths, ...paths.slice(0, room)]
      applySkillDrafts.value = {
        ...applySkillDrafts.value,
        [saved.skillId]: { ...current, filePaths: merged, brokenPhotos: {} },
      }
      clearApplyError('skill-' + saved.skillId)
      return true
    }
    if (!followupSkill.value || followupSkill.value.id !== saved.skillId) return false
    if (errMsg) {
      followupErrorField.value = 'photo'
      followupError.value = errMsg
      return false
    }
    if (!Array.isArray(paths) || !paths.length) return false
    followupPhoto.value = paths[0]
    followupPhotoBroken.value = false
    if (followupErrorField.value === 'photo') {
      followupErrorField.value = ''
      followupError.value = ''
    }
    return true
  }

  async function startPicker(saved, count) {
    pickingPhoto.value = true
    pickerResume = saved
    const seq = saved.seq
    const startHideSeq = saved.hideSeq
    let validPaths = null
    let errMsg = ''
    try {
      const result = await uni.chooseMedia({
        count,
        mediaType: ['image'],
        sourceType: ['album', 'camera'],
      })
      const files = Array.isArray(result?.tempFiles) ? result.tempFiles : []
      const paths = files.map(item => item?.tempFilePath).filter(Boolean)
      if (!paths.length || !paths.every(isSafeLocalPhotoPath)) {
        errMsg = '所选图片路径不可用，请重新选择'
      } else {
        validPaths = paths.slice(0, count)
      }
    } catch (error) {
      if (!/cancel/i.test(error?.errMsg || '')) {
        errMsg = '未能读取照片，请重试'
      }
    }

    if (pickerResume !== saved || seq !== photoSeq || unloaded.value || blockedReason.value) {
      return false
    }
    if (saved.sawHide && !saved.resumed) {
      // Resolved while hidden or before resumeFromPicker completed verification.
      saved.settled = true
      saved.pickedPaths = validPaths
      saved.pickError = errMsg
      return true
    }
    if (saved.sawHide && saved.resumed) {
      const ok = visible.value && checkSession() &&
        (saved.kind === 'apply' ? Boolean(rawOptionsPage) : Boolean(rawApplicationPage))
      pickerResume = null
      pickingPhoto.value = false
      if (!ok) return false
      return applyPickedPaths(saved, validPaths, errMsg)
    }
    const stillDirect = visible.value &&
      hideSeq === startHideSeq &&
      opSeq === saved.startOp &&
      checkSession() &&
      activeRole === saved.startRole &&
      currentBuyerRole() === saved.startRole &&
      (saved.kind === 'apply' ? Boolean(rawOptionsPage) : Boolean(rawApplicationPage))
    pickerResume = null
    pickingPhoto.value = false
    if (!stillDirect) return false
    return applyPickedPaths(saved, validPaths, errMsg)
  }

  async function chooseApplySkillPhotos(skillId) {
    if (!canEditApply() || !rawOptionsPage || !activeRole || !checkSession()) return false
    if (!applySkillIds.value.includes(skillId)) return false
    const option = rawOptionsPage.skills.find(skill => skill.id === skillId)
    if (!option) return false
    const current = applySkillDrafts.value[skillId] || { expiryDate: '', filePaths: [], brokenPhotos: {} }
    const room = rawOptionsPage.max_photos - current.filePaths.length
    if (room <= 0) {
      applyErrorField.value = 'skill-' + skillId
      applyFormError.value = '「' + option.name + '」最多可上传 ' + rawOptionsPage.max_photos + ' 张照片'
      return false
    }
    if (typeof uni === 'undefined' || typeof uni.chooseMedia !== 'function') {
      applyErrorField.value = 'skill-' + skillId
      applyFormError.value = '当前环境不支持选择图片'
      return false
    }
    const saved = {
      kind: 'apply',
      seq: ++photoSeq,
      startOp: opSeq,
      startRole: activeRole,
      skillId,
      owner: pinnedOwner,
      renewal: verifiedRenewal,
      roleVersion: activeRole.role_version,
      roleStatus: activeRole.status,
      roleCanEnter: activeRole.can_enter,
      sawHide: false,
      hideSeq,
      resumed: false,
      settled: false,
      pickedPaths: null,
      pickError: '',
      optionsRevision: rawOptionsPage.revision,
      agreementVersion: rawOptionsPage.agreement_version,
      hadAgreement: Boolean(rawAgreement),
      agreementPublishedAt: rawAgreement?.published_at || '',
      agreementBody: rawAgreement?.body || '',
      draft: {
        name: applyName.value,
        phone: applyPhone.value,
        areaId: applyAreaId.value,
        areaIds: [...applyAreaIds.value],
        skillIds: [...applySkillIds.value],
        skillDrafts: cloneSkillDrafts(applySkillDrafts.value),
        agree: applyAgree.value,
      },
    }
    return startPicker(saved, room)
  }

  function validateApplyForm() {
    if (!rawOptionsPage) return { ok: false, field: 'options', message: '入驻配置已失效，请刷新后重试' }
    if (!rawAgreement || !agreementView.value) {
      return { ok: false, field: 'agree', message: '请先加载并阅读实际入驻协议' }
    }
    const nameCheck = validateNameInput(applyName.value)
    if (!nameCheck.ok) return { ok: false, field: 'name', message: nameCheck.message }
    const phoneCheck = validatePhoneInput(applyPhone.value)
    if (!phoneCheck.ok) return { ok: false, field: 'phone', message: phoneCheck.message }
    if (!rawOptionsPage.areas.some(area => area.id === applyAreaId.value)) {
      return { ok: false, field: 'area', message: '请选择主服务地区' }
    }
    const validSubIds = applyAreaIds.value.every(id =>
      rawOptionsPage.areas.some(area => area.id === id && area.ancestors.includes(applyAreaId.value)),
    )
    if (!validSubIds || new Set(applyAreaIds.value).size !== applyAreaIds.value.length) {
      return { ok: false, field: 'area', message: '下级服务范围与所选主地区不匹配，请重新选择' }
    }
    if (!applySkillIds.value.length) {
      return { ok: false, field: 'skills', message: '请至少选择一项申请技能或资质' }
    }
    const skills = []
    for (let i = 0; i < applySkillIds.value.length; i += 1) {
      const id = applySkillIds.value[i]
      const option = rawOptionsPage.skills.find(skill => skill.id === id)
      if (!option) return { ok: false, field: 'skills', message: '所选技能已变化，请重新选择' }
      const draft = applySkillDrafts.value[id] || { expiryDate: '', filePaths: [] }
      const photos = Array.isArray(draft.filePaths) ? draft.filePaths : []
      if (photos.length > rawOptionsPage.max_photos || !photos.every(isSafeLocalPhotoPath)) {
        return { ok: false, field: 'skill-' + id, message: '「' + option.name + '」证明图片数量或格式无效，请重新核对' }
      }
      if (option.requirements.proof_required && !photos.length) {
        return { ok: false, field: 'skill-' + id, message: '请上传「' + option.name + '」的证明照片' }
      }
      const choice = { skill_id: option.id }
      if (draft.expiryDate || option.requirements.expiry_required) {
        if (!draft.expiryDate) {
          return { ok: false, field: 'skill-' + id, message: '请选择「' + option.name + '」的证明有效期' }
        }
        const parsed = beijingDateToExpiresAt(draft.expiryDate, now())
        if (!parsed.ok) {
          return {
            ok: false,
            field: 'skill-' + id,
            message: '「' + option.name + '」有效期需不早于今日（北京时间），请重新选择',
          }
        }
        choice.expires_at = parsed.iso
      }
      if (photos.length) choice.filePaths = [...photos]
      skills.push(choice)
    }
    if (applyAgree.value !== true) {
      return { ok: false, field: 'agree', message: '请先阅读并勾选同意入驻协议' }
    }
    return {
      ok: true,
      payload: {
        agree: true,
        name: nameCheck.value,
        phone: phoneCheck.value,
        area_id: applyAreaId.value,
        area_ids: [...applyAreaIds.value],
        skills,
      },
    }
  }

  function openApplyConfirm() {
    if (!canView.value || entry.value !== 'open' || step.value !== 'apply' || busy.value || !checkSession()) {
      return false
    }
    const check = validateApplyForm()
    if (!check.ok) {
      applyErrorField.value = check.field
      applyFormError.value = check.message
      return false
    }
    applyErrorField.value = ''
    applyFormError.value = ''
    applyConfirmOpen.value = true
    return true
  }

  function cancelApplyConfirm() {
    if (submittingApply.value) return false
    applyConfirmOpen.value = false
    return true
  }

  async function confirmSubmitApplication() {
    if (!canView.value || entry.value !== 'open' || !applyConfirmOpen.value || busy.value ||
        !rawOptionsPage || !rawAgreement || !activeRole || !checkSession()) {
      return false
    }
    const check = validateApplyForm()
    if (!check.ok) {
      applyConfirmOpen.value = false
      applyErrorField.value = check.field
      applyFormError.value = check.message
      return false
    }

    // Consume opaque option & agreement handles synchronously so no retry or duplicate tap can reuse them.
    applyConfirmOpen.value = false
    const roleRef = activeRole
    const pageRef = rawOptionsPage
    const agreementRef = rawAgreement
    rawOptionsPage = null
    rawAgreement = null
    hasOptionsProof.value = false
    hasAgreementProof.value = false
    const op = ++opSeq
    submittingApply.value = true
    notice.value = ''
    noticeTone.value = ''
    try {
      const receipt = await asBuyer(roleRef, submitStaffApplication, pageRef, agreementRef, check.payload)
      if (op !== opSeq || !visible.value || unloaded.value) return false
      if (!checkSession({ requireRoleMatch: false })) return false
      submittingApply.value = false
      await reloadAfterMutation({ kind: 'apply_saved', receipt })
      return true
    } catch (error) {
      if (op !== opSeq || !visible.value || unloaded.value) return false
      submittingApply.value = false
      if (!checkSession({ requireRoleMatch: false })) return false
      if (error?.statusCode === 403) {
        blockPage('当前账号暂不可提交入驻申请，请返回核实')
        return false
      }
      await reloadAfterMutation({ kind: 'apply_failed', reasonKind: mutationFailureKind(error) })
      return false
    }
  }

  async function openAcceptedAgreement() {
    if (!canView.value || entry.value !== 'existing' || !applicationView.value?.canViewAcceptedAgreement ||
        !activeRole || busy.value || !checkSession()) {
      return false
    }
    if (acceptedAgreementView.value) {
      acceptedAgreementOpen.value = true
      return true
    }
    const ticket = epoch
    const op = ++opSeq
    const roleRef = activeRole
    loadingAcceptedAgreement.value = true
    acceptedAgreementMessage.value = ''
    try {
      const doc = await asBuyer(roleRef, readAcceptedStaffAgreement)
      if (op !== opSeq || !isCurrent(ticket) || activeRole !== roleRef) return false
      acceptedAgreementView.value = projectAcceptedAgreementView(doc)
      acceptedAgreementOpen.value = true
      return true
    } catch (error) {
      if (op !== opSeq || !visible.value || unloaded.value) return false
      if (!checkSession()) return false
      if (error?.statusCode === 404) {
        acceptedAgreementMessage.value = '当前记录暂无可查看的原已签署入驻协议。'
        return false
      }
      if (error?.statusCode === 403) {
        blockPage('当前账号暂不可查看入驻协议，请返回核实')
        return false
      }
      if (isRoleOrAccessError(error)) {
        await load({ noticeMessage: '身份状态已更新，已重新读取最新状态。', noticeKind: 'warning' })
        return false
      }
      acceptedAgreementMessage.value = '已签署协议暂时无法读取，请稍后重试。'
      return false
    } finally {
      if (op === opSeq) loadingAcceptedAgreement.value = false
    }
  }

  function closeAcceptedAgreement() {
    acceptedAgreementOpen.value = false
    return true
  }

  function openResubmitForm() {
    if (!canView.value || entry.value !== 'existing' || !applicationView.value?.canResubmit ||
        !rawApplicationPage || busy.value || followupSkill.value || !checkSession()) {
      return false
    }
    clearResubmitDraft()
    resubmitAreaId.value = String(rawApplicationPage.area_id)
    resubmitAreaIdsText.value = rawApplicationPage.area_ids.join(', ')
    resubmitOpen.value = true
    return true
  }

  function closeResubmitForm() {
    if (submittingResubmit.value) return false
    clearResubmitDraft()
    return true
  }

  function canEditResubmit() {
    return canView.value && entry.value === 'existing' && resubmitOpen.value &&
      !submittingResubmit.value && !resubmitConfirmOpen.value
  }

  function setResubmitName(value) {
    if (!canEditResubmit()) return false
    resubmitName.value = typeof value === 'string' ? value : ''
    resubmitFormError.value = ''
    return true
  }

  function setResubmitPhone(value) {
    if (!canEditResubmit()) return false
    resubmitPhone.value = typeof value === 'string' ? value : ''
    resubmitFormError.value = ''
    return true
  }

  function toggleResubmitChangeArea() {
    if (!canEditResubmit()) return false
    resubmitChangeArea.value = !resubmitChangeArea.value
    resubmitFormError.value = ''
    return true
  }

  function setResubmitAreaId(value) {
    if (!canEditResubmit()) return false
    resubmitAreaId.value = typeof value === 'string' ? value : ''
    resubmitFormError.value = ''
    return true
  }

  function setResubmitAreaIdsText(value) {
    if (!canEditResubmit()) return false
    resubmitAreaIdsText.value = typeof value === 'string' ? value : ''
    resubmitFormError.value = ''
    return true
  }

  function toggleResubmitConfirmed() {
    if (!canEditResubmit()) return false
    resubmitConfirmed.value = !resubmitConfirmed.value
    resubmitFormError.value = ''
    return true
  }

  function validateResubmitForm() {
    const payload = { confirm: true }
    if (CONTROL_CHAR_RE.test(resubmitName.value)) {
      return { ok: false, message: '姓名格式无效，请勿包含控制字符' }
    }
    if (resubmitName.value.trim()) {
      const nameCheck = validateNameInput(resubmitName.value)
      if (!nameCheck.ok) return { ok: false, message: nameCheck.message }
      payload.name = nameCheck.value
    }
    if (CONTROL_CHAR_RE.test(resubmitPhone.value)) {
      return { ok: false, message: '联系电话格式无效，请勿包含控制字符' }
    }
    if (resubmitPhone.value.trim()) {
      const phoneCheck = validatePhoneInput(resubmitPhone.value)
      if (!phoneCheck.ok) return { ok: false, message: phoneCheck.message }
      payload.phone = phoneCheck.value
    }
    if (resubmitChangeArea.value) {
      const mainAreaId = parsePositiveId(resubmitAreaId.value)
      if (!mainAreaId) return { ok: false, message: '请填写有效的主服务地区编号（正整数）' }
      const subResult = parseAreaIdsText(resubmitAreaIdsText.value, mainAreaId)
      if (!subResult.ok) return { ok: false, message: subResult.reason }
      payload.area_id = mainAreaId
      payload.area_ids = subResult.ids
    }
    if (resubmitConfirmed.value !== true) {
      return { ok: false, message: '请先勾选确认按修改内容重新提交' }
    }
    return { ok: true, payload }
  }

  function openResubmitConfirm() {
    if (!canEditResubmit() || !rawApplicationPage?.can_resubmit || !checkSession()) return false
    const check = validateResubmitForm()
    if (!check.ok) {
      resubmitFormError.value = check.message
      return false
    }
    resubmitFormError.value = ''
    resubmitConfirmOpen.value = true
    return true
  }

  function cancelResubmitConfirm() {
    if (submittingResubmit.value) return false
    resubmitConfirmOpen.value = false
    return true
  }

  async function confirmResubmit() {
    if (!canView.value || entry.value !== 'existing' || !resubmitConfirmOpen.value || busy.value ||
        !rawApplicationPage || !rawApplicationPage.can_resubmit || !activeRole || !checkSession()) {
      return false
    }
    const check = validateResubmitForm()
    if (!check.ok) {
      resubmitConfirmOpen.value = false
      resubmitFormError.value = check.message
      return false
    }

    resubmitConfirmOpen.value = false
    const roleRef = activeRole
    const pageRef = rawApplicationPage
    rawApplicationPage = null
    hasApplicationProof.value = false
    const op = ++opSeq
    submittingResubmit.value = true
    notice.value = ''
    noticeTone.value = ''
    try {
      const updated = await asBuyer(roleRef, resubmitStaffApplication, pageRef, check.payload)
      if (op !== opSeq || !visible.value || unloaded.value) return false
      if (!checkSession({ requireRoleMatch: false })) return false
      submittingResubmit.value = false
      await reloadAfterMutation({ kind: 'resubmit_saved', updated })
      return true
    } catch (error) {
      if (op !== opSeq || !visible.value || unloaded.value) return false
      submittingResubmit.value = false
      if (!checkSession({ requireRoleMatch: false })) return false
      if (error?.statusCode === 403) {
        blockPage('当前账号暂不可重新提交申请，请返回核实')
        return false
      }
      await reloadAfterMutation({ kind: 'resubmit_failed', reasonKind: mutationFailureKind(error) })
      return false
    }
  }

  function openFollowupSkill(skillId) {
    if (!canView.value || entry.value !== 'existing' || !rawApplicationPage || busy.value ||
        resubmitOpen.value || !checkSession()) {
      return false
    }
    const rawSkill = rawApplicationPage.skills?.find(item => item.id === skillId)
    const viewSkill = applicationView.value?.skills?.find(item => item.id === skillId)
    if (!rawSkill?.can_submit || !viewSkill) return false
    clearFollowupDraft()
    followupSkill.value = viewSkill
    return true
  }

  function closeFollowupSkill() {
    if (submittingSkill.value || pickingPhoto.value) return false
    clearFollowupDraft()
    return true
  }

  function setFollowupExpiry(dateStr) {
    if (!followupSkill.value || submittingSkill.value || pickingPhoto.value) return false
    followupExpiryDate.value = typeof dateStr === 'string' ? dateStr.trim() : ''
    if (followupErrorField.value === 'expiry') {
      followupErrorField.value = ''
      followupError.value = ''
    }
    return true
  }

  function clearFollowupExpiry() {
    return setFollowupExpiry('')
  }

  function clearFollowupPhoto() {
    if (!followupSkill.value || submittingSkill.value || pickingPhoto.value) return false
    followupPhoto.value = ''
    followupPhotoBroken.value = false
    if (followupErrorField.value === 'photo') {
      followupErrorField.value = ''
      followupError.value = ''
    }
    return true
  }

  function markFollowupPhotoBroken() {
    if (followupPhoto.value) followupPhotoBroken.value = true
  }

  async function chooseFollowupSkillPhoto() {
    if (!canView.value || entry.value !== 'existing' || !followupSkill.value || !rawApplicationPage ||
        !activeRole || busy.value || !checkSession()) {
      return false
    }
    const rawSkill = rawApplicationPage.skills?.find(item => item.id === followupSkill.value.id)
    if (!rawSkill?.can_submit) return false
    if (typeof uni === 'undefined' || typeof uni.chooseMedia !== 'function') {
      followupErrorField.value = 'photo'
      followupError.value = '当前环境不支持选择图片'
      return false
    }
    const saved = {
      kind: 'skill',
      seq: ++photoSeq,
      startOp: opSeq,
      startRole: activeRole,
      skillId: rawSkill.id,
      owner: pinnedOwner,
      renewal: verifiedRenewal,
      roleVersion: activeRole.role_version,
      roleStatus: activeRole.status,
      roleCanEnter: activeRole.can_enter,
      sawHide: false,
      hideSeq,
      resumed: false,
      settled: false,
      pickedPaths: null,
      pickError: '',
      appRevision: rawApplicationPage.revision,
      appliedAt: rawApplicationPage.applied_at,
      appStatus: rawApplicationPage.status,
      skillSnapshot: {
        status: rawSkill.status,
        renewal: rawSkill.renewal,
        requirements: { ...rawSkill.requirements },
      },
      draft: {
        photo: followupPhoto.value,
        expiryDate: followupExpiryDate.value,
      },
    }
    return startPicker(saved, 1)
  }

  async function submitFollowupSkill() {
    if (!canView.value || entry.value !== 'existing' || !followupSkill.value || !rawApplicationPage ||
        !activeRole || busy.value || !checkSession()) {
      return false
    }
    const rawSkill = rawApplicationPage.skills?.find(item => item.id === followupSkill.value.id)
    if (!rawSkill?.can_submit) {
      clearFollowupDraft()
      await load({ noticeMessage: '技能状态已更新，请重新核对。', noticeKind: 'warning' })
      return false
    }
    const photo = followupPhoto.value
    if (rawSkill.requirements.proof_required && !photo) {
      followupErrorField.value = 'photo'
      followupError.value = '请先选择证明照片'
      return false
    }
    if (photo && !isSafeLocalPhotoPath(photo)) {
      followupErrorField.value = 'photo'
      followupError.value = '所选图片路径不可用，请重新选择'
      return false
    }
    const form = { skill_id: rawSkill.id }
    const expiryRaw = followupExpiryDate.value.trim()
    if (rawSkill.requirements.expiry_required && !expiryRaw) {
      followupErrorField.value = 'expiry'
      followupError.value = '请选择证明有效期'
      return false
    }
    if (expiryRaw) {
      const parsed = beijingDateToExpiresAt(expiryRaw, now())
      if (!parsed.ok) {
        followupErrorField.value = 'expiry'
        followupError.value = '有效期需不早于今日（北京时间），请重新选择'
        return false
      }
      form.expires_at = parsed.iso
    }
    if (photo) form.filePath = photo

    const skillName = rawSkill.name
    const reviewRequired = rawSkill.requirements.review_required
    const prevStatus = rawSkill.status
    const roleRef = activeRole
    const pageRef = rawApplicationPage
    rawApplicationPage = null
    hasApplicationProof.value = false
    clearFollowupDraft()
    const op = ++opSeq
    submittingSkill.value = true
    notice.value = ''
    noticeTone.value = ''
    try {
      const updated = await asBuyer(roleRef, submitStaffApplicationSkill, pageRef, form)
      if (op !== opSeq || !visible.value || unloaded.value) return false
      if (!checkSession({ requireRoleMatch: false })) return false
      submittingSkill.value = false
      await reloadAfterMutation({ kind: 'skill_saved', skillName, reviewRequired, prevStatus, updated })
      return true
    } catch (error) {
      if (op !== opSeq || !visible.value || unloaded.value) return false
      submittingSkill.value = false
      if (!checkSession({ requireRoleMatch: false })) return false
      if (error?.statusCode === 403) {
        blockPage('当前账号暂不可提交技能材料，请返回核实')
        return false
      }
      await reloadAfterMutation({ kind: 'skill_failed', skillName, reasonKind: mutationFailureKind(error) })
      return false
    }
  }

  async function renderFreshFallbackAfterPickerMismatch(ticket, freshRole, freshApp, preloadedOptions, message) {
    if (freshApp.entry === 'open') {
      const optionsPage = preloadedOptions || await asBuyer(freshRole, readStaffOnboardingOptions)
      if (!isCurrent(ticket) || activeRole !== freshRole) return false
      if (optionsPage.can_apply) {
        rawOptionsPage = optionsPage
        hasOptionsProof.value = true
        optionsView.value = projectOptionsView(optionsPage)
        entry.value = 'open'
        step.value = 'intro'
      } else if (optionsPage.entry === 'existing') {
        const latestApp = await asBuyer(freshRole, readStaffApplication)
        if (!isCurrent(ticket) || activeRole !== freshRole) return false
        if (latestApp.entry === 'existing') applyExistingState(latestApp)
        else applyClosedState(latestApp.entry)
      } else {
        applyClosedState(optionsPage.entry)
      }
    } else if (freshApp.entry === 'existing') {
      applyExistingState(freshApp)
    } else {
      applyClosedState(freshApp.entry)
    }
    phase.value = 'ready'
    notice.value = message
    noticeTone.value = 'warning'
    return false
  }

  async function resumeFromPicker(saved) {
    if (!checkSession({ requireRoleMatch: false })) return false
    phase.value = 'loading'
    loading.value = true
    statusTitle.value = '正在核对申请状态…'
    statusDescription.value = ''
    const ticket = ++epoch
    try {
      await checkAppAccess()
      if (!visible.value || unloaded.value || ticket !== epoch || pickerResume !== saved) return false
      if (!checkSession({ requireRoleMatch: false })) return false
      if (configurationStatus.value !== 'ready') {
        pickerResume = null
        pickingPhoto.value = false
        photoSeq += 1
        clearPrivateData()
        phase.value = 'error'
        statusTitle.value = '应用状态暂未确认'
        statusDescription.value = '请稍后点击重新加载'
        return false
      }
      if (profile.value?.user_no !== saved.owner || unverifiedRenewals.value !== saved.renewal) {
        blockPage('账号或登录状态已变化，请返回后重新进入')
        return false
      }
      const roleResult = await acquireFreshRole(ticket)
      if (pickerResume !== saved) return false
      if (!roleResult.ok) {
        pickerResume = null
        pickingPhoto.value = false
        photoSeq += 1
        return false
      }
      const freshRole = roleResult.role
      activeRole = freshRole
      const authorityMatches =
        freshRole.role_version === saved.roleVersion &&
        freshRole.status === saved.roleStatus &&
        freshRole.can_enter === saved.roleCanEnter

      const freshApp = await asBuyer(freshRole, readStaffApplication)
      if (!isCurrent(ticket) || pickerResume !== saved || activeRole !== freshRole) return false

      if (saved.kind === 'apply') {
        let freshOptions = null
        let optionsMatch = false
        let freshAgreement = null
        let agreementMatch = false
        if (authorityMatches && freshApp.entry === 'open' && freshApp.can_apply === true) {
          freshOptions = await asBuyer(freshRole, readStaffOnboardingOptions)
          if (!isCurrent(ticket) || pickerResume !== saved || activeRole !== freshRole) return false
          optionsMatch =
            freshOptions.can_apply === true &&
            freshOptions.revision === saved.optionsRevision &&
            freshOptions.agreement_version === saved.agreementVersion
          if (optionsMatch && saved.hadAgreement) {
            freshAgreement = await asBuyer(freshRole, readStaffOnboardingAgreement, freshOptions)
            if (!isCurrent(ticket) || pickerResume !== saved || activeRole !== freshRole) return false
            agreementMatch =
              freshAgreement.version === saved.agreementVersion &&
              freshAgreement.published_at === saved.agreementPublishedAt &&
              freshAgreement.body === saved.agreementBody
          } else {
            agreementMatch = !saved.hadAgreement
          }
        }
        if (authorityMatches && optionsMatch && agreementMatch) {
          rawOptionsPage = freshOptions
          hasOptionsProof.value = true
          optionsView.value = projectOptionsView(freshOptions)
          entry.value = 'open'
          step.value = 'apply'
          if (saved.hadAgreement) {
            rawAgreement = freshAgreement
            hasAgreementProof.value = true
            agreementView.value = projectAgreementView(freshAgreement)
          }
          applyName.value = saved.draft.name
          applyPhone.value = saved.draft.phone
          applyAreaId.value = saved.draft.areaId
          applyAreaIds.value = [...saved.draft.areaIds]
          applySkillIds.value = [...saved.draft.skillIds]
          applySkillDrafts.value = cloneSkillDrafts(saved.draft.skillDrafts)
          applyAgree.value = saved.hadAgreement ? saved.draft.agree : false
          phase.value = 'ready'
          loading.value = false
          if (saved.settled) {
            const paths = saved.pickedPaths
            const errMsg = saved.pickError
            pickerResume = null
            pickingPhoto.value = false
            applyPickedPaths(saved, paths, errMsg)
          } else {
            saved.resumed = true
          }
          return true
        }
        pickerResume = null
        pickingPhoto.value = false
        photoSeq += 1
        return renderFreshFallbackAfterPickerMismatch(
          ticket,
          freshRole,
          freshApp,
          freshOptions,
          '返回后检测到入驻状态、协议或版本已变化，已清空原草稿与所选图片，请重新核对。',
        )
      }

      const appMatch =
        authorityMatches &&
        freshApp.entry === 'existing' &&
        freshApp.revision === saved.appRevision &&
        freshApp.applied_at === saved.appliedAt &&
        freshApp.status === saved.appStatus
      const freshSkill = appMatch ? freshApp.skills?.find(item => item.id === saved.skillId) : null
      const skillMatch = Boolean(
        freshSkill &&
        freshSkill.can_submit &&
        freshSkill.status === saved.skillSnapshot.status &&
        freshSkill.renewal === saved.skillSnapshot.renewal &&
        freshSkill.requirements.review_required === saved.skillSnapshot.requirements.review_required &&
        freshSkill.requirements.proof_required === saved.skillSnapshot.requirements.proof_required &&
        freshSkill.requirements.expiry_required === saved.skillSnapshot.requirements.expiry_required,
      )
      if (skillMatch) {
        applyExistingState(freshApp)
        followupSkill.value = applicationView.value.skills.find(item => item.id === saved.skillId) || null
        followupPhoto.value = saved.draft.photo
        followupExpiryDate.value = saved.draft.expiryDate
        phase.value = 'ready'
        loading.value = false
        if (saved.settled) {
          const paths = saved.pickedPaths
          const errMsg = saved.pickError
          pickerResume = null
          pickingPhoto.value = false
          applyPickedPaths(saved, paths, errMsg)
        } else {
          saved.resumed = true
        }
        return true
      }
      pickerResume = null
      pickingPhoto.value = false
      photoSeq += 1
      return renderFreshFallbackAfterPickerMismatch(
        ticket,
        freshRole,
        freshApp,
        null,
        '返回后检测到申请状态、版本或技能要求已变化，已清空原草稿与所选图片，请重新核对。',
      )
    } catch (error) {
      if (ticket !== epoch || !visible.value || unloaded.value) return false
      pickerResume = null
      pickingPhoto.value = false
      photoSeq += 1
      if (!checkSession({ requireRoleMatch: false })) return false
      if (error?.statusCode === 403) {
        blockPage('当前账号暂不可访问服务人员入驻，请返回核实')
        return false
      }
      clearPrivateData()
      phase.value = 'error'
      statusTitle.value = '暂时无法核对申请状态'
      statusDescription.value = '请检查网络与登录状态后点击重新加载。'
      return false
    } finally {
      if (ticket === epoch) loading.value = false
    }
  }

  onShow(() => {
    if (unloaded.value) return false
    visible.value = true
    if (blockedReason.value) return false
    if (pickerResume && pickerResume.sawHide) {
      return resumeFromPicker(pickerResume)
    }
    return load()
  })

  onHide(() => {
    visible.value = false
    hideSeq += 1
    if (pickerResume && pickingPhoto.value && !pickerResume.sawHide && !unloaded.value && !blockedReason.value) {
      pickerResume.sawHide = true
      pickerResume.hideSeq = hideSeq
      clearPrivateData({ keepPickerResume: true })
    } else {
      clearPrivateData()
    }
    if (phase.value === 'ready' || phase.value === 'loading') phase.value = 'idle'
  })

  onUnload(() => {
    visible.value = false
    unloaded.value = true
    blockPage('页面已关闭')
  })

  return {
    phase,
    loading,
    blockedReason,
    statusTitle,
    statusDescription,
    notice,
    noticeTone,
    canView,
    busy,
    canRetry,
    modalOpen,
    pageTitle,
    entry,
    entryView,
    optionsView,
    hasOptionsProof,
    agreementView,
    hasAgreementProof,
    loadingAgreement,
    agreementError,
    applicationView,
    hasApplicationProof,
    acceptedAgreementView,
    acceptedAgreementOpen,
    loadingAcceptedAgreement,
    acceptedAgreementMessage,
    step,
    todayKey,
    applyName,
    applyPhone,
    applyAreaId,
    applyAreaIds,
    applySubAreas,
    applySkillIds,
    selectedApplySkills,
    applyAgree,
    applyFormError,
    applyErrorField,
    applyConfirmOpen,
    applyConfirmSummary,
    submittingApply,
    resubmitOpen,
    resubmitName,
    resubmitPhone,
    resubmitChangeArea,
    resubmitAreaId,
    resubmitAreaIdsText,
    resubmitConfirmed,
    resubmitFormError,
    resubmitConfirmOpen,
    resubmitSummary,
    submittingResubmit,
    followupSkill,
    followupPhoto,
    followupPhotoBroken,
    followupExpiryDate,
    followupExpiryPast,
    followupExpiryPreview,
    followupError,
    followupErrorField,
    submittingSkill,
    pickingPhoto,
    refresh,
    startApplication,
    backToIntro,
    loadOnboardingAgreement,
    setApplyName,
    setApplyPhone,
    selectApplyArea,
    toggleApplySubArea,
    toggleApplySkill,
    setApplySkillExpiry,
    clearApplySkillExpiry,
    chooseApplySkillPhotos,
    removeApplySkillPhoto,
    markApplyPhotoBroken,
    toggleApplyAgree,
    openApplyConfirm,
    cancelApplyConfirm,
    confirmSubmitApplication,
    openAcceptedAgreement,
    closeAcceptedAgreement,
    openResubmitForm,
    closeResubmitForm,
    setResubmitName,
    setResubmitPhone,
    toggleResubmitChangeArea,
    setResubmitAreaId,
    setResubmitAreaIdsText,
    toggleResubmitConfirmed,
    openResubmitConfirm,
    cancelResubmitConfirm,
    confirmResubmit,
    openFollowupSkill,
    closeFollowupSkill,
    setFollowupExpiry,
    clearFollowupExpiry,
    clearFollowupPhoto,
    markFollowupPhotoBroken,
    chooseFollowupSkillPhoto,
    submitFollowupSkill,
  }
}
