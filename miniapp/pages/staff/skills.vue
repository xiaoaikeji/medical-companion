<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { computed, ref, watch } from 'vue'
import { onUnload } from '@dcloudio/uni-app'
import { demoMode } from '@/store/session.js'
import { useStaff, nameFor } from '@/store/staff.js'
import { renew, reviewProof, dateKey, toMs } from '@/utils/schedule.js'
import { selectPhoto } from '@/utils/native.js'
import { services } from '@/mock/services.js'
import { back, toast } from '@/store/local.js'
import { day } from '@/utils/format.js'
import SkillsSecond from './components/skills_second.vue'

const { member: p, time, shown, tick } = useStaff()

// 原外观 A/C 状态与逻辑保持独立
const cert = ref(null),
  photo = ref(''),
  expiry = ref('')
function validUntil(c) {
  const until = p.value.until
  return until && (!c.expires || until < c.expires) ? until : c.expires
}
function expired(c) {
  return validUntil(c) && validUntil(c) <= time.value
}
function edit(c) {
  cert.value = c
  photo.value = expiry.value = ''
}
async function choose() {
  const current = cert.value
  const path = await selectPhoto()
  if (path && current === cert.value && p.value) photo.value = path
}
function submit() {
  if (!p.value || !cert.value) return
  const error = renew(p.value, cert.value.id, photo.value, toMs(expiry.value, '00:00') + day, time.value)
  if (error) return toast(error)
  cert.value = null
  toast('续审申请已提交')
}
function toggle(id) {
  const w = p.value
  if (!w) return
  if (w.blocked.includes(id)) return toast('平台限制不可自行解除')
  w.excluded = w.excluded.includes(id) ? w.excluded.filter((x) => x !== id) : [...w.excluded, id]
}
function preference(e) {
  const value = ['按审核范围', '仅主地区'][e.detail.value]
  if (p.value) p.value.preference = value
}

// 外观 B 状态与隔离守卫（合法选图切前后台不清草稿；切身份/换号/停用/状态变化立即清空）
const bCertId = ref(''),
  bPhoto = ref(''),
  bPhotoBroken = ref(false),
  bExpiry = ref(''),
  bFormError = ref(''),
  bErrorField = ref(''),
  picking = ref(false),
  submitting = ref(false)
let photoSeq = 0,
  openedStaffKey = '',
  openedCertGuard = ''

const staffKey = computed(() => {
  const w = p.value
  if (!w) return ''
  return [
    w.id,
    w.user,
    w.status || '',
    Boolean(w.bound),
    Boolean(w.disabled),
    Boolean(w.deleted),
    Boolean(w.accountDisabled),
  ].join('|')
})

const liveCert = computed(() => {
  const w = p.value
  if (!w || !bCertId.value || !Array.isArray(w.certificates)) return null
  return w.certificates.find((c) => c.id === bCertId.value) || null
})

function certGuardOf(key, c) {
  if (!key || !c) return ''
  return [
    key,
    c.id,
    c.status || '',
    c.expires || 0,
    Boolean(c.proof),
    c.renewal?.status || '',
    c.renewal?.expires || 0,
    c.renewal?.reason || '',
  ].join('|')
}

const certGuard = computed(() => certGuardOf(staffKey.value, liveCert.value))

function resetBForm() {
  photoSeq++
  bCertId.value = ''
  bPhoto.value = ''
  bPhotoBroken.value = false
  bExpiry.value = ''
  bFormError.value = ''
  bErrorField.value = ''
  picking.value = false
  submitting.value = false
  openedStaffKey = ''
  openedCertGuard = ''
}

watch(
  staffKey,
  (next, prev) => {
    if (prev !== undefined && next !== prev) resetBForm()
  },
  { flush: 'sync' },
)

watch(
  certGuard,
  () => {
    if (
      p.value &&
      !submitting.value &&
      bCertId.value &&
      (!certGuard.value || certGuard.value !== openedCertGuard)
    ) {
      resetBForm()
      toast('证件状态已更新，请重新核对')
    }
  },
  { flush: 'sync' },
)

watch(
  secondAppearance,
  () => {
    resetBForm()
  },
  { flush: 'sync' },
)

onUnload(() => {
  resetBForm()
})

function certCategory(c, w) {
  if (c.exempt || c.reviewRequired === false) return '免审技能'
  if (c.kind === 2 || c.kind === '资质') return '资质项'
  if (c.kind === 1 || c.kind === '技能') return '技能项'
  if (Array.isArray(w.languages) && w.languages.includes(c.id)) return '语言能力'
  return ''
}

// 仅基于单证自身数据构造白名单展示模型，不把 p.until 混入单证有效期，不泄漏 proof/renewal.path。
const certItems = computed(() => {
  const w = p.value
  if (!w || !Array.isArray(w.certificates)) return []
  return w.certificates.map((c) => {
    const certExpired = Boolean(c.expires) && c.expires <= time.value
    const hasProof = Boolean(c.proof)
    const isDisabled = c.status === '停用'
    const isRejected = c.status === '已驳回'
    const isPending = c.status === '待审核' || c.status === '审核中'
    const isPassed = c.status === '已通过'
    const effective = isPassed && hasProof && !certExpired

    let statusLabel = c.status || '待核实'
    let statusTone = 'muted'
    let validityText = '有效期以平台核实为准'

    if (isDisabled) {
      statusLabel = '已停用'
      statusTone = 'muted'
      validityText = '该项已停用，当前不可用于接单匹配'
    } else if (isRejected) {
      statusLabel = '已驳回'
      statusTone = 'danger'
      validityText = '当前审核未通过，补充证明后可重新提交'
    } else if (isPending) {
      statusLabel = '待审核'
      statusTone = 'warn'
      validityText = '当前资料待审核，通过前暂不生效'
    } else if (isPassed && !hasProof) {
      statusLabel = '待补证明'
      statusTone = 'warn'
      validityText = '当前缺少有效证明材料，暂不可用于新单'
    } else if (isPassed && hasProof && certExpired) {
      statusLabel = '已过期'
      statusTone = 'danger'
      validityText = dateKey(c.expires - 1) + ' 到期，暂不可接新单'
    } else if (effective) {
      statusLabel = '当前有效'
      statusTone = 'ok'
      validityText = c.expires ? '有效至 ' + dateKey(c.expires - 1) : '长期有效'
    }

    let renewal = null
    if (c.renewal?.status) {
      const rStatus = c.renewal.status
      const rExpiresText = c.renewal.expires ? '申请有效期至 ' + dateKey(c.renewal.expires - 1) : ''
      if (rStatus === '待审核') {
        renewal = {
          status: rStatus,
          tone: 'warn',
          statusLabel: '续审中',
          expiresText: rExpiresText,
          reason: '',
          note: effective
            ? '旧证未过期仍有效，新证通过并生效后才会替换。'
            : '原证已失效，待新证审核通过并生效后恢复该项匹配。',
        }
      } else if (rStatus === '已驳回') {
        renewal = {
          status: rStatus,
          tone: 'danger',
          statusLabel: '续审已驳回',
          expiresText: rExpiresText,
          reason: c.renewal.reason || '材料需补充，请重新提交',
          note: effective
            ? '原证未过期仍有效，可按原因重新补交证明。'
            : '原证已失效，重新通过前不可用于新单，请补交证明。',
        }
      } else if (rStatus === '已通过') {
        renewal = {
          status: rStatus,
          tone: effective ? 'ok' : 'muted',
          statusLabel: effective ? '最近续审已通过' : '历史续审已通过 · 以当前状态为准',
          expiresText: '',
          reason: '',
          note: '',
        }
      }
    }

    const canRenew = !isDisabled && !isPending && c.renewal?.status !== '待审核'
    const actionLabel = isRejected || c.renewal?.status === '已驳回' ? '补交证明' : !effective ? '补充证明' : '更新证明'

    return {
      id: c.id,
      name: nameFor(c.id),
      categoryLabel: certCategory(c, w),
      effective,
      statusLabel,
      statusTone,
      validityText,
      renewal,
      canRenew,
      actionLabel,
    }
  })
})

const overall = computed(() => {
  const w = p.value
  if (!w) return { name: '', title: '', overallExpired: false, overallUntil: '', rest: false, badge: '', tone: 'muted', note: '' }
  const overallExpired = Boolean(w.until) && w.until <= time.value
  const overallUntil = w.until ? dateKey(w.until - 1) : ''
  const rest = Boolean(w.rest)
  let badge = rest ? '休息中' : '接单中'
  let tone = rest ? 'muted' : 'ok'
  let note = rest
    ? '当前暂停接新单，可提前核对证书与接单偏好。'
    : '整体资格正常，派单按有效资质、范围与专项要求核对。'

  if (overallExpired) {
    badge = '整体资格已到期'
    tone = 'danger'
    note = '人员整体资格已于 ' + overallUntil + ' 到期，暂不能接新单，需平台核实恢复（与单证有效期分开）。'
  } else if (overallUntil) {
    note = '人员整体资格有效至 ' + overallUntil + '，单项能力以各自有效期为准。'
  }

  return {
    name: w.name || '服务人员',
    title: w.title && w.title !== '服务人员' ? w.title : '',
    overallExpired,
    overallUntil,
    rest,
    badge,
    tone,
    note,
  }
})

const regionInfo = computed(() => {
  const w = p.value
  if (!w) {
    return {
      mainRegion: '待平台核实',
      auditScope: '待平台核实',
      auditScopeUnverified: true,
      auditScopeNote: '未同步城市清单，以平台核准为准',
      onlyMainDesc: '仅限主地区已核准范围',
      preference: '按审核范围',
    }
  }
  const hasDistrictMap = Boolean(w.districts && typeof w.districts === 'object')
  const hasCities = Array.isArray(w.cities) && w.cities.length > 0
  const citiesExplicitEmpty = Array.isArray(w.cities) && w.cities.length === 0

  let mainRegion = '待平台核实'
  let onlyMainDesc = '仅限主地区已核准范围'
  if (w.region) {
    if (hasDistrictMap) {
      const mainDist = String(w.districts[w.region] || '').trim()
      mainRegion = mainDist ? w.region + ' · ' + mainDist : w.region + '（区县待核实）'
      onlyMainDesc = mainDist ? '限' + w.region + ' · ' + mainDist + '新单' : '仅限主地区已核准范围'
    } else {
      const mainDist = String(w.district || w.scope || '').trim()
      mainRegion = mainDist ? w.region + ' · ' + mainDist : w.region
      onlyMainDesc = mainDist ? '限' + w.region + ' · ' + mainDist + '新单' : '仅限' + w.region + '已核准范围'
    }
  }

  let auditScope = '待平台核实'
  let auditScopeUnverified = true
  let auditScopeNote = '未同步城市清单，以平台核准为准'

  if (citiesExplicitEmpty) {
    auditScopeNote = '未同步有效城市，以平台核准为准'
  } else if (hasDistrictMap) {
    const candidates = hasCities ? w.cities : Object.keys(w.districts)
    const explicit = candidates.filter((city) => Boolean(String(w.districts[city] || '').trim()))
    const missing = candidates.filter((city) => !String(w.districts[city] || '').trim())
    if (explicit.length > 0) {
      auditScope = explicit.map((city) => city + '（' + String(w.districts[city]).trim() + '）').join('、')
      auditScopeUnverified = false
      auditScopeNote = missing.length ? missing.join('、') + '区县待核实，以平台核准为准' : ''
    } else {
      auditScopeNote = '逐城区县待核实，以平台核准为准'
    }
  } else if (hasCities) {
    if (w.cities.length === 1) {
      const dist = String(w.district || w.scope || '').trim()
      auditScope = dist ? w.cities[0] + ' · ' + dist : w.cities[0]
      auditScopeUnverified = false
      auditScopeNote = ''
    } else if (!w.district) {
      auditScope = w.cities.join('、') + (w.scope ? ' · ' + w.scope : '')
      auditScopeUnverified = false
      auditScopeNote = ''
    } else {
      auditScope = w.cities.join('、')
      auditScopeUnverified = false
      auditScopeNote = '跨城下级区县待核实，以平台核准为准'
    }
  }

  return {
    mainRegion,
    auditScope,
    auditScopeUnverified,
    auditScopeNote,
    onlyMainDesc,
    preference: w.preference === '仅主地区' ? '仅主地区' : '按审核范围',
  }
})

const projectItems = computed(() => {
  const w = p.value
  if (!w || !Array.isArray(w.projects)) return []
  const certs = certItems.value
  const blockedList = Array.isArray(w.blocked) ? w.blocked : []
  const excludedList = Array.isArray(w.excluded) ? w.excluded : []
  const approvals = Array.isArray(w.approvals) ? w.approvals : []

  return w.projects.map((id) => {
    const blocked = blockedList.includes(id)
    const excluded = excludedList.includes(id)
    const checked = !blocked && !excluded
    const qualifiers = []
    const matchedCert = certs.find((item) => item.id === id)
    if (matchedCert && !matchedCert.effective) qualifiers.push('对应能力未生效')
    if (['home-nursing', 'post-op'].includes(id) && (!w.medical || !w.institutionVerified)) {
      qualifiers.push('需核实执业与机构')
    }
    const svc = services.find((s) => s.id === id)
    if (svc?.specialApproval && !approvals.includes(id)) {
      qualifiers.push('需专项授权')
    }

    let statusText = '愿接新单'
    if (blocked && excluded) statusText = '本人原已关闭，个人不可自行解除'
    else if (blocked) statusText = '个人不可自行解除'
    else if (excluded) statusText = '已关闭新单 · 不影响已接订单'

    return { id, name: nameFor(id), blocked, excluded, checked, qualifiers, statusText }
  })
})

const summary = computed(() => ({
  validCerts: certItems.value.filter((c) => c.effective).length,
  totalCerts: certItems.value.length,
  attentionCerts: certItems.value.filter(
    (c) => !c.effective || c.renewal?.status === '待审核' || c.renewal?.status === '已驳回',
  ).length,
  willingProjects: projectItems.value.filter((x) => x.checked).length,
  totalProjects: projectItems.value.length,
}))

const activeRenewalCert = computed(() =>
  liveCert.value ? certItems.value.find((item) => item.id === liveCert.value.id) || null : null,
)
const isResubmitCert = computed(
  () => liveCert.value?.status === '已驳回' || activeRenewalCert.value?.renewal?.status === '已驳回',
)
const bPanelTitle = computed(() => (isResubmitCert.value ? '补交证明材料' : '更新证明材料'))
const todayKey = computed(() => dateKey(time.value))
const bExpiryPast = computed(() => Boolean(bExpiry.value) && !(toMs(bExpiry.value, '00:00') + day > time.value))
const blockedCount = computed(() => (Array.isArray(p.value?.blocked) ? p.value.blocked.length : 0))

const pendingReviewActions = computed(() => {
  if (!demoMode || !p.value || !Array.isArray(p.value.certificates)) return []
  return p.value.certificates
    .filter((c) => c.renewal?.status === '待审核')
    .flatMap((c) => [
      { id: c.id, pass: true, label: '「' + nameFor(c.id) + '」平台审核通过' },
      { id: c.id, pass: false, label: '「' + nameFor(c.id) + '」平台退回补充' },
    ])
})
const pendingReviewLabels = computed(() => pendingReviewActions.value.map((a) => a.label))

function openRenew(id) {
  tick()
  if (!p.value || !shown.value || !secondAppearance.value) return
  const target = Array.isArray(p.value.certificates) ? p.value.certificates.find((c) => c.id === id) : null
  if (!target) return toast('未找到该能力记录')
  if (target.status === '停用') return toast('该项已停用，暂不能提交续审')
  if (target.status === '待审核' || target.status === '审核中') return toast('当前正在审核中，请勿重复提交')
  if (target.renewal?.status === '待审核') return toast('正在等待审核结果，请勿重复提交')
  resetBForm()
  openedStaffKey = staffKey.value
  openedCertGuard = certGuardOf(openedStaffKey, target)
  bCertId.value = target.id
}

function closeRenew() {
  resetBForm()
}

async function chooseProof() {
  if (picking.value || submitting.value || !p.value || !liveCert.value) return
  tick()
  if (staffKey.value !== openedStaffKey || certGuard.value !== openedCertGuard) {
    resetBForm()
    return toast('证件状态已更新，请重新核对')
  }
  const token = ++photoSeq
  const snapStaff = openedStaffKey
  const snapGuard = openedCertGuard
  const snapCert = bCertId.value
  picking.value = true
  try {
    const path = await selectPhoto()
    if (
      path &&
      token === photoSeq &&
      p.value &&
      staffKey.value === snapStaff &&
      certGuard.value === snapGuard &&
      bCertId.value === snapCert
    ) {
      bPhoto.value = path
      bPhotoBroken.value = false
      if (bErrorField.value === 'photo') {
        bErrorField.value = ''
        bFormError.value = ''
      }
    }
  } finally {
    if (token === photoSeq) picking.value = false
  }
}

function changeExpiry(value) {
  if (!p.value || !liveCert.value || submitting.value) return
  bExpiry.value = typeof value === 'string' ? value : ''
  if (bErrorField.value === 'expiry') {
    bErrorField.value = ''
    bFormError.value = ''
  }
}

function submitRenew() {
  if (submitting.value || picking.value || !p.value || !liveCert.value) return
  tick()
  if (
    staffKey.value !== openedStaffKey ||
    certGuard.value !== openedCertGuard ||
    liveCert.value.status === '停用' ||
    liveCert.value.status === '待审核' ||
    liveCert.value.status === '审核中' ||
    liveCert.value.renewal?.status === '待审核'
  ) {
    resetBForm()
    return toast('证件状态已更新，请重新核对')
  }
  if (!bPhoto.value) {
    bErrorField.value = 'photo'
    bFormError.value = '请选择证明照片（仅限虚构测试图片）'
    return
  }
  if (!bExpiry.value) {
    bErrorField.value = 'expiry'
    bFormError.value = '请选择证明有效期'
    return
  }
  const expiresMs = toMs(bExpiry.value, '00:00') + day
  if (!(Number.isFinite(expiresMs) && expiresMs > time.value)) {
    bErrorField.value = 'expiry'
    bFormError.value = '有效期需不早于今日，请重新选择日期'
    return
  }
  submitting.value = true
  try {
    const error = renew(p.value, liveCert.value.id, bPhoto.value, expiresMs, time.value)
    if (error) {
      bFormError.value = error
      return toast(error)
    }
    resetBForm()
    toast('续审申请已提交')
  } finally {
    submitting.value = false
  }
}

function setPreference(value) {
  if (!p.value || !shown.value || !['按审核范围', '仅主地区'].includes(value)) return
  if (p.value.preference === value || (!p.value.preference && value === '按审核范围')) return
  p.value.preference = value
  toast(value === '仅主地区' ? '已设为仅主地区接新单' : '已设为按审核范围接新单')
}

function toggleProject(id) {
  const w = p.value
  if (!w || !shown.value || !Array.isArray(w.projects) || !w.projects.includes(id)) return
  if (Array.isArray(w.blocked) && w.blocked.includes(id)) {
    return toast('平台限制不可自行解除')
  }
  const current = Array.isArray(w.excluded) ? w.excluded : []
  w.excluded = current.includes(id) ? current.filter((x) => x !== id) : [...current, id]
}

function blockedTap() {
  if (!p.value || !shown.value) return
  toast('平台限制不可自行解除')
}

function previewReview(index) {
  if (!demoMode || !p.value || !shown.value) return
  const action = pendingReviewActions.value[Number(index)]
  if (!action) return
  const target = p.value.certificates?.find((c) => c.id === action.id)
  if (!target || target.renewal?.status !== '待审核') return
  reviewProof(target, action.pass)
  toast(action.pass ? '开发预览：已模拟审核通过' : '开发预览：已模拟退回补充')
}

function previewBlock(index) {
  if (!demoMode || !p.value || !shown.value || !p.value.projects?.length) return
  const i = Number(index)
  p.value.blocked = i ? [] : [p.value.projects[0]]
  toast(i ? '开发预览：已恢复平台权限' : '开发预览：已模拟平台限制第一项')
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import { useLiveSkills } from './live-skills.js'
import LiveSkills from './components/live_skills.vue'
const {
  loading,
  error,
  canView,
  statusTitle,
  needsReload,
  busy,
  modalOpen,
  profile,
  summary,
  skills,
  projects,
  projectsHasMore,
  loadingMoreProjects,
  projectsMoreError,
  notice,
  noticeTone,
  activeSkill,
  draftPhoto,
  draftPhotoBroken,
  draftExpiryDate,
  draftExpiryPreview,
  draftExpiryPast,
  todayKey,
  skillFormError,
  skillErrorField,
  pickingPhoto,
  submittingSkill,
  pendingProjectConfirm,
  submittingProject,
  busyProjectId,
  reloadPage,
  loadMoreProjects,
  openSkillSubmit,
  closeSkillModal,
  chooseSkillPhoto,
  clearSkillPhoto,
  markDraftPhotoBroken,
  setSkillExpiry,
  clearSkillExpiry,
  submitSkill,
  requestProjectPreference,
  cancelProjectConfirm,
  confirmProjectPreference,
} = useLiveSkills()
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="(secondAppearance ? bCertId : cert) ? 'overflow:hidden' : ''" />
  <view v-if="secondAppearance" class="care-page care-second bc care-work b-skills-page">
    <view class="care-header"><custom-page-header back title="技能与接单偏好" /></view>
    <SkillsSecond
      v-if="p"
      :overall="overall"
      :summary="summary"
      :certs="certItems"
      :region-info="regionInfo"
      :projects="projectItems"
      :demo-mode="demoMode"
      :pending-review-labels="pendingReviewLabels"
      :blocked-count="blockedCount"
      @open-renew="openRenew"
      @set-preference="setPreference"
      @toggle-project="toggleProject"
      @blocked-tap="blockedTap"
      @preview-review="previewReview"
      @preview-block="previewBlock"
    />
    <view v-else class="b-unavailable">
      <image src="/static/care/order-blank.svg" aria-hidden="true" />
      <view class="b-unavailable-title">当前身份暂不可查看</view>
      <view class="b-unavailable-desc">请确认服务人员身份有效后重新进入。</view>
      <view class="b-unavailable-back" aria-role="button" hover-class="bc-press" @tap="back">返回 ›</view>
    </view>

    <custom-panel v-if="p && activeRenewalCert" second :title="bPanelTitle" @close="closeRenew">
      <view class="b-form-target">
        <view class="b-form-target-head">
          <text class="b-form-name">{{ activeRenewalCert.name }}</text>
          <text class="b-form-badge" :class="activeRenewalCert.statusTone">{{ activeRenewalCert.statusLabel }}</text>
        </view>
        <view class="b-form-validity">{{ activeRenewalCert.validityText }}</view>
        <view v-if="activeRenewalCert.renewal && activeRenewalCert.renewal.status === '已驳回'" class="b-form-reject" role="alert">
          退回原因：{{ activeRenewalCert.renewal.reason }}
        </view>
      </view>

      <view v-if="bFormError && !(bErrorField === 'expiry' && bExpiryPast)" class="b-form-error" role="alert">{{ bFormError }}</view>

      <view class="b-form-field">
        <view class="b-form-label-row">
          <view class="b-form-label"><text>证明照片</text><text class="b-req">*</text></view>
          <text class="b-form-state" :class="{ done: Boolean(bPhoto) }">{{ bPhoto ? '已选择' : '待选择' }}</text>
        </view>
        <view
          class="b-proof-slot"
          :class="{ filled: Boolean(bPhoto), err: bErrorField === 'photo' }"
          hover-class="b-slot-press"
          :hover-start-time="0"
          :hover-stay-time="90"
          aria-role="button"
          @tap="chooseProof"
        >
          <template v-if="bPhoto">
            <image
              v-if="!bPhotoBroken"
              class="b-proof-thumb"
              :src="bPhoto"
              mode="aspectFill"
              @error="bPhotoBroken = true"
            />
            <view v-else class="b-proof-thumb b-proof-fallback" aria-hidden="true">已选</view>
            <view class="b-proof-copy">
              <view class="b-proof-title">{{ bPhotoBroken ? '图片预览失败，可重新选择' : '已选择虚构证明图片' }}</view>
              <view class="b-proof-sub">{{ picking ? '正在打开相册…' : '仅本地演示，不上传原图' }}</view>
            </view>
            <text class="b-proof-act">重选</text>
          </template>
          <template v-else>
            <view class="b-proof-plus" aria-hidden="true" />
            <view class="b-proof-copy">
              <view class="b-proof-title">{{ picking ? '正在打开相册…' : '选择证明照片' }}</view>
              <view class="b-proof-sub">请选择不含个人资料的测试图片</view>
            </view>
            <text class="b-proof-act">去选择 ›</text>
          </template>
        </view>
      </view>

      <picker mode="date" :value="bExpiry || todayKey" @change="changeExpiry($event.detail.value)">
        <view
          class="b-date-row"
          :class="{ err: bErrorField === 'expiry' || bExpiryPast }"
          hover-class="b-slot-press"
          :hover-start-time="0"
          :hover-stay-time="90"
          aria-role="button"
        >
          <view class="b-form-label"><text>有效期至</text><text class="b-req">*</text></view>
          <view class="b-date-val" :class="{ placeholder: !bExpiry, bad: bExpiryPast }">
            {{ bExpiry || '选择日期' }}<text class="b-date-chev"> ›</text>
          </view>
        </view>
      </picker>
      <view v-if="bExpiryPast" class="b-date-warn">有效期需不早于今日，请重新选择日期。</view>

      <view class="b-form-tip">提交后仅记录本地续审进度；新证通过并生效前，按原证状态和有效期判断。</view>

      <view class="b-panel-actions">
        <view
          class="b-panel-cancel"
          hover-class="b-slot-press"
          :hover-start-time="0"
          :hover-stay-time="90"
          aria-role="button"
          @tap="closeRenew"
        >取消</view>
        <view
          class="b-panel-submit"
          :class="{ busy: submitting || picking }"
          :hover-class="submitting || picking ? 'none' : 'b-cta-press'"
          :hover-start-time="0"
          :hover-stay-time="90"
          aria-role="button"
          @tap="submitRenew"
        >{{ submitting ? '提交中…' : isResubmitCert ? '重新提交' : '提交续审' }}</view>
      </view>
    </custom-panel>
  </view>

  <view class="care-page bc care-work" :class="{ 'care-third': thirdAppearance }" v-else-if="p">
    <view class="care-header"><custom-page-header :inverse="!thirdAppearance" back title="技能与接单偏好" /></view>
    <view class="bc-card">
      <view class="bc-title">技能资质</view>
      <view v-for="c in p.certificates" :key="c.id" class="bc-row">
        <view class="bc-grow">
          <view class="field-title">{{ nameFor(c.id) }}</view>
          <view class="bc-note validity">
            <text class="bc-tag" :class="{ expired: expired(c) || c.status !== '已通过' }">{{ expired(c) ? '已过期' : c.status }}</text>
            {{ validUntil(c) ? '有效至 ' + dateKey(validUntil(c) - 1) : '长期有效' }}
          </view>
          <view v-if="c.renewal" class="status">续审{{ c.renewal.status }} {{ c.renewal.reason || '' }}</view>
        </view>
        <picker
          v-if="c.renewal && c.renewal.status === '待审核'"
          :range="['本地审核通过', '退回补充']"
          @change="reviewProof(c, +$event.detail.value === 0)"
          ><view class="bc-chip">模拟审核</view></picker
        >
        <view v-else class="proof" hover-class="bc-press" aria-role="button" @tap="edit(c)">更新证明</view>
      </view>
      <view class="bc-note">新材料审核通过并生效前，按原证有效期接单。</view>
    </view>
    <view class="bc-card">
      <view class="bc-title">服务范围</view>
      <view class="bc-row"
        >主地区<text>{{ p.region }} · {{ p.scope }}</text></view
      >
      <view class="bc-row"
        >审核范围<text class="bc-val"
          >{{ (p.cities || []).join('、') || '已开通地区' }} · {{ p.scope }}</text
        ></view
      >
      <picker :range="['按审核范围', '仅主地区']" @change="preference"
        ><view class="bc-row"
          >地区偏好<text class="status">{{ p.preference || '按审核范围' }} ›</text></view
        ></picker
      >
    </view>
    <view class="bc-card">
      <view class="bc-title">接单项目</view>
      <view v-for="id in p.projects" :key="id" class="bc-row">
        <text class="bc-grow">{{ nameFor(id) }}</text>
        <text v-if="p.blocked.includes(id)" class="bc-bad">平台已限制</text>
        <switch
          :color="thirdAppearance ? '#107c78' : '#23765c'"
          :aria-label="nameFor(id)"
          :disabled="p.blocked.includes(id)"
          :checked="!p.excluded.includes(id) && !p.blocked.includes(id)"
          @change="toggle(id)"
        />
      </view>
      <view class="bc-note">关闭只影响新单。接单仍需符合有效资质、专项授权和机构要求。</view>
    </view>
    <picker
      :range="['平台限制第一项', '恢复平台权限']"
      @change="p.blocked = +$event.detail.value ? [] : [p.projects[0]]"
      ><view class="footnote">开发预览 · 项目权限 ›</view></picker
    >
    <custom-panel v-if="cert" title="更新证明材料" @close="cert = null">
      <view class="field-title">{{ nameFor(cert.id) }}</view>
      <view class="bc-note">仅用于本机演示，请选择不含个人资料的测试图片。</view>
      <view class="bc-row" @tap="choose"
        ><text><text class="bc-bad">*</text> 证明照片</text><text class="status">{{ photo ? '已选择 · 重选' : '选择照片' }} ›</text></view
      >
      <picker mode="date" @change="expiry = $event.detail.value"
        ><view class="bc-row"
          >有效期至<text>{{ expiry || '选择日期' }} ›</text></view
        ></picker
      >
      <view class="bc-primary" @tap="submit">提交续审</view>
    </custom-panel>
  </view>
  <view v-else-if="thirdAppearance" class="care-page care-third">
    <view class="care-header"><custom-page-header back title="技能与接单偏好" /></view>
    <custom-page-status compact theme-class="care-state" kind="empty" title="当前无法查看，请返回核对服务人员身份。" />
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <page-meta :page-style="modalOpen ? 'overflow:hidden' : ''" />
  <view
    class="care-page bc live-skills-page"
    :class="[{ 'care-second': secondAppearance, 'care-third': thirdAppearance },
      (!canView) ? 'care-empty-screen care-safe-end' : '']"
  >
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="技能与接单偏好" />
    </view>
    <LiveSkills class="live-skills-content"
      v-if="canView"
      :profile="profile"
      :summary="summary"
      :skills="skills"
      :projects="projects"
      :projects-has-more="projectsHasMore"
      :loading-more-projects="loadingMoreProjects"
      :projects-more-error="projectsMoreError"
      :notice="notice"
      :notice-tone="noticeTone"
      :needs-reload="needsReload"
      :busy="busy"
      :second="secondAppearance"
      :active-skill="activeSkill"
      :draft-photo="draftPhoto"
      :draft-photo-broken="draftPhotoBroken"
      :draft-expiry-date="draftExpiryDate"
      :draft-expiry-preview="draftExpiryPreview"
      :draft-expiry-past="draftExpiryPast"
      :today-key="todayKey"
      :skill-form-error="skillFormError"
      :skill-error-field="skillErrorField"
      :picking-photo="pickingPhoto"
      :submitting-skill="submittingSkill"
      :pending-project-confirm="pendingProjectConfirm"
      :submitting-project="submittingProject"
      :busy-project-id="busyProjectId"
      @reload="reloadPage"
      @load-more-projects="loadMoreProjects"
      @open-skill="openSkillSubmit"
      @close-skill="closeSkillModal"
      @choose-photo="chooseSkillPhoto"
      @clear-photo="clearSkillPhoto"
      @photo-error="markDraftPhotoBroken"
      @change-expiry="setSkillExpiry"
      @clear-expiry="clearSkillExpiry"
      @submit-skill="submitSkill"
      @request-project="requestProjectPreference"
      @cancel-project="cancelProjectConfirm"
      @confirm-project="confirmProjectPreference"
    />
    <custom-page-status
      v-else
      fill
      class="care-empty-panel"
      theme-class="care-state"
      :kind="loading ? 'loading' : error ? 'error' : 'page'"
      :title="statusTitle"
      :primary="!loading && error ? '重新加载' : ''"
      @primary="reloadPage"
    />
  </view>
  <!-- #endif -->
</template>
<style scoped>
/* #ifdef PEIZHEN_PREVIEW */
.care-work .footnote { text-align:center; margin-top:22px; color:#516f60; font-size:13px; }
.validity { display:flex; align-items:center; flex-wrap:wrap; gap:6px; margin:5px 0 0; }
.validity .expired { color:#a24328; background:#fff0e7; }
.proof { display:flex; align-items:center; min-height:44px; flex:none; color:#176b51; font-size:13px; font-weight:500; }

.b-skills-page {
  padding-bottom: 0;
}
.b-unavailable {
  text-align: center;
  padding: 64rpx 32rpx;
  color: var(--care-muted);
}
.b-unavailable image {
  width: 176rpx;
  height: 184rpx;
  display: block;
  margin: 0 auto 20rpx;
}
.b-unavailable-title {
  font-size: max(16px, 32rpx);
  font-weight: 600;
  color: var(--care-text);
}
.b-unavailable-desc {
  margin-top: 10rpx;
  font-size: max(13px, 26rpx);
  line-height: 1.5;
}
.b-unavailable-back {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  min-height: 44px;
  padding: 0 32rpx;
  margin-top: 20rpx;
  color: var(--care-link);
  font-size: max(15px, 30rpx);
  font-weight: 500;
}

.b-form-target {
  padding: 20rpx 22rpx;
  border-radius: 12rpx;
  background: #faf8f5;
  margin-bottom: 20rpx;
}
.b-form-target-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  flex-wrap: wrap;
  gap: 8rpx 12rpx;
}
.b-form-name {
  font-size: max(15px, 30rpx);
  font-weight: 650;
  color: var(--care-text);
  overflow-wrap: anywhere;
}
.b-form-badge {
  flex: none;
  padding: 3rpx 12rpx;
  border-radius: 6rpx;
  font-size: max(11px, 22rpx);
  font-weight: 600;
}
.b-form-badge.ok {
  background: #edf8f2;
  color: #1b6f4a;
}
.b-form-badge.warn {
  background: #fff6e8;
  color: #9a4b0b;
}
.b-form-badge.danger {
  background: #fff2ef;
  color: #b0301b;
}
.b-form-badge.muted {
  background: #f0eeeb;
  color: #5e554d;
}
.b-form-validity {
  margin-top: 8rpx;
  font-size: max(12px, 24rpx);
  color: var(--care-muted);
  font-variant-numeric: tabular-nums;
}
.b-form-reject {
  margin-top: 10rpx;
  padding: 10rpx 14rpx;
  border-radius: 8rpx;
  background: #fff2ef;
  color: #b0301b;
  font-size: max(12px, 24rpx);
  line-height: 1.5;
  overflow-wrap: anywhere;
}
.b-form-error {
  margin-bottom: 18rpx;
  padding: 14rpx 18rpx;
  border: 1px solid #f3c4b9;
  border-radius: 10rpx;
  background: #fff2ef;
  color: #b0301b;
  font-size: max(13px, 25rpx);
  line-height: 1.45;
}
.b-form-field {
  margin-bottom: 18rpx;
}
.b-form-label-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  margin-bottom: 12rpx;
}
.b-form-label {
  font-size: max(14px, 28rpx);
  font-weight: 600;
  color: var(--care-text);
}
.b-req {
  margin-left: 6rpx;
  color: #c33219;
}
.b-form-state {
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
}
.b-form-state.done {
  color: #1b6f4a;
  font-weight: 600;
}
.b-proof-slot {
  display: flex;
  align-items: center;
  gap: 18rpx;
  min-height: 124rpx;
  padding: 18rpx 20rpx;
  border: 1px dashed #e6b28d;
  border-radius: 12rpx;
  background: #fffaf4;
  user-select: none;
}
.b-proof-slot.filled {
  border-style: solid;
  border-color: #f0cba4;
  background: #fffcf7;
}
.b-proof-slot.err {
  border-color: #d95d46;
  background: #fff6f3;
}
.b-proof-thumb {
  width: 88rpx;
  height: 88rpx;
  border-radius: 10rpx;
  flex: none;
  background: #f0e8df;
}
.b-proof-fallback {
  display: flex;
  align-items: center;
  justify-content: center;
  font-size: max(12px, 23rpx);
  color: var(--care-link);
}
.b-proof-plus {
  position: relative;
  width: 72rpx;
  height: 72rpx;
  flex: none;
  border-radius: 12rpx;
  background: #fff0e2;
  color: var(--care-link);
}
.b-proof-plus::before,
.b-proof-plus::after {
  content: '';
  position: absolute;
  left: 50%;
  top: 50%;
  background: currentColor;
  border-radius: 2rpx;
  transform: translate(-50%, -50%);
}
.b-proof-plus::before {
  width: 28rpx;
  height: 4rpx;
}
.b-proof-plus::after {
  width: 4rpx;
  height: 28rpx;
}
.b-proof-copy {
  flex: 1;
  min-width: 0;
}
.b-proof-title {
  font-size: max(14px, 27rpx);
  font-weight: 600;
  color: var(--care-text);
  overflow-wrap: anywhere;
}
.b-proof-sub {
  margin-top: 4rpx;
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
}
.b-proof-act {
  flex: none;
  font-size: max(13px, 25rpx);
  font-weight: 600;
  color: var(--care-link);
  white-space: nowrap;
}
.b-date-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  min-height: max(50px, 102rpx);
  padding: 0 20rpx;
  border: 1px solid #eae4dc;
  border-radius: 12rpx;
  background: #faf8f5;
  user-select: none;
}
.b-date-row.err {
  border-color: #d95d46;
  background: #fff6f3;
}
.b-date-val {
  font-size: max(15px, 29rpx);
  font-weight: 500;
  color: var(--care-text);
  font-variant-numeric: tabular-nums;
}
.b-date-val.placeholder {
  color: var(--care-muted);
  font-weight: 400;
}
.b-date-val.bad {
  color: #b0301b;
}
.b-date-chev {
  color: #b0a89f;
}
.b-date-warn {
  margin-top: 8rpx;
  font-size: max(12px, 23rpx);
  color: #b0301b;
}
.b-form-tip {
  margin-top: 18rpx;
  font-size: max(12px, 23rpx);
  color: var(--care-muted);
  line-height: 1.5;
}
.b-panel-actions {
  display: flex;
  align-items: center;
  gap: 16rpx;
  margin-top: 26rpx;
}
.b-panel-cancel,
.b-panel-submit {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 46px;
  border-radius: 10rpx;
  font-size: max(15px, 30rpx);
  user-select: none;
  transition: transform 120ms ease-out, opacity 120ms ease-out;
}
.b-panel-cancel {
  width: 196rpx;
  flex: none;
  border: 1px solid #e4ddd4;
  background: #ffffff;
  color: #5a524a;
  font-weight: 500;
}
.b-panel-submit {
  flex: 1;
  min-width: 0;
  background: var(--care-action);
  color: #ffffff;
  font-weight: 600;
}
.b-panel-submit.busy {
  opacity: 0.6;
}
.b-slot-press {
  background: #f5eee6;
}
.b-cta-press {
  opacity: 0.9;
  transform: scale(0.985);
}
@media (prefers-reduced-motion: reduce) {
  .b-panel-cancel,
  .b-panel-submit {
    transition: none;
  }
  .b-cta-press {
    transform: none;
  }
}
.care-third .validity { display:flex; flex-wrap:wrap; align-items:center; gap:8rpx; }
.care-third .validity .expired { color:#a13d1c; background:#fff0df; }
.care-third .proof { color:var(--care-link); padding:0 16rpx; border-radius:44rpx; background:#edf9f8; }
.care-third .bc-row .field-title { font-size:15px; }
/* #endif */
/* #ifndef PEIZHEN_PREVIEW */
.live-skills-page {
  padding-bottom: 0;
}
/* #endif */
</style>
