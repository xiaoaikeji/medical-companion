<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { selectPhoto } from '@/utils/native.js'
import { careIcons } from '@/config/care-icons.js'
import JoinThird from './components/join_third.vue'
import { ref, computed, reactive, watch } from 'vue'
import { go, privatePage, user, lab, consume, changeRole, allowed, toast, businessTime } from '@/store/local.js'
import { canApply, submitApplication } from '@/utils/family.js'
import { localTime } from '@/utils/format.js'

const REGIONS = ['上海', '北京']
const SKILLS = ['就医陪诊', '代取报告', '长者陪伴']
const scopes = { 上海: ['全市', '徐汇区', '浦东新区'], 北京: ['全市', '海淀区', '朝阳区'] }
const REVIEW_OPTIONS = ['退回补交', '通过待绑定', '通过已绑定', '休息中', '人员停用']
const SECOND_REVIEW_OPTIONS = [...REVIEW_OPTIONS, '审核中']

const requirements = [
  { title: '个人信息', desc: '请填写本人资料，完成身份核验。' },
  { title: '服务范围', desc: '选择一个主服务地区，确认可接单的下级范围。' },
  {
    title: '技能与证明',
    desc: '按实际服务选择能力，提交相应证明和有效期，审核通过后才能承接对应项目。',
    tipTitle: '申请前请准备好相应材料',
    tipDesc: '陪诊培训、相关从业或资格证明。请确保材料清晰且在有效期内。',
  },
  { title: '平台审核', desc: '提交后查看进度。若被退回，请按原因在原申请补交。' },
]

const valid = privatePage()
const application = computed(() => user.value?.application)
const step = ref(application.value ? '进度' : '说明')
const secondIntro = computed(() => secondAppearance.value && step.value === '说明' && lab.open)
const secondApply = computed(() => secondAppearance.value && step.value === '申请')
const secondProgress = computed(
  () =>
    secondAppearance.value &&
    Boolean(application.value) &&
    !(step.value === '说明' && lab.open) &&
    step.value !== '申请',
)
const isResubmit = computed(() => application.value?.status === '已驳回')
const closedForNew = computed(() => !application.value && !lab.open)
const pageTitle = computed(() =>
  step.value === '说明'
    ? '服务人员入驻'
    : step.value === '申请'
      ? (secondApply.value || thirdAppearance.value) && isResubmit.value
        ? '修改并补交'
        : '入驻申请'
      : '申请进度',
)

const emptyForm = () => ({
  name: '',
  region: '上海',
  scope: '全市',
  skill: '就医陪诊',
  expiry: '',
  material: false,
  agreed: false,
})
const form = reactive(emptyForm())
let source = null
const message = ref('')
const errorField = ref('')
const focused = ref('')
const submitting = ref(false)
const switching = ref(false)
const proofFailed = ref(false)
const panel = ref(false)
let proofSeq = 0

const regionSummary = computed(() => {
  const a = application.value
  if (!a) return ''
  return [a.region, a.scope].filter(Boolean).join(' · ') || '未填写'
})

const progressState = computed(() => {
  const a = application.value
  if (!a) return null
  if (a.deleted) {
    return {
      key: 'deleted',
      tone: 'stopped',
      title: '人员档案不可用',
      reason: '当前人员档案已不可用，暂不能切换至服务人员身份。',
      rejectNote: '',
      next: '暂不可进入工作台或重新提交；如有疑问请联系平台核实。',
      canRevise: false,
      canEnter: false,
      hasAction: false,
    }
  }
  if (a.disabled) {
    return {
      key: 'disabled',
      tone: 'stopped',
      title: '人员已停用',
      reason: '服务人员资格已停用，暂不能进入工作台。',
      rejectNote: '',
      next: '不可切换身份，也无需重复申请；恢复资格需由平台核实。',
      canRevise: false,
      canEnter: false,
      hasAction: false,
    }
  }
  if (a.status === '已驳回' && canApply(user.value, lab.open)) {
    return {
      key: 'rejected',
      tone: 'reject',
      title: '入驻申请已驳回',
      reason: '本次申请未通过审核，请按下方原因修改资料。',
      rejectNote: a.note || '请按审核意见修改资料后重新提交。',
      next: lab.open
        ? '点击「修改并补交」，沿原申请重提。'
        : '已关闭新入驻，仍可沿原申请修改并补交。',
      canRevise: true,
      canEnter: false,
      hasAction: true,
    }
  }
  if (a.status === '审核中') {
    return {
      key: 'pending',
      tone: 'pending',
      title: '入驻审核中',
      reason: '已提交资料，平台正在核实，结果将在此页更新。',
      rejectNote: '',
      next: lab.open
        ? '请等待平台审核，期间无需重复提交。'
        : '已关闭新入驻，原申请照常审核，无需重提。',
      canRevise: false,
      canEnter: false,
      hasAction: false,
    }
  }
  if (a.status === '已通过' && !a.bound) {
    return {
      key: 'unbound',
      tone: 'binding',
      title: '已通过 · 待绑定账号',
      reason: '审核已通过，尚未完成本人账号核实绑定。',
      rejectNote: '',
      next: '等待平台核实绑定本人账号后，即可进入工作台。',
      canRevise: false,
      canEnter: false,
      hasAction: false,
    }
  }
  if (a.status === '已通过' && allowed.value && a.rest) {
    return {
      key: 'rest',
      tone: 'rest',
      title: '已通过 · 休息中',
      reason: '已完成审核与绑定，当前休息中，不会自动接单。',
      rejectNote: '',
      next: '可进工作台看排班或旧单，需手动开启接单。',
      canRevise: false,
      canEnter: true,
      hasAction: true,
    }
  }
  if (a.status === '已通过' && allowed.value) {
    return {
      key: 'ready',
      tone: 'ready',
      title: '入驻审核已通过',
      reason: '已完成审核与账号绑定，可切换至服务人员端。',
      rejectNote: '',
      next: '点击「进入工作台」即可切换至服务人员端。',
      canRevise: false,
      canEnter: true,
      hasAction: true,
    }
  }
  return {
    key: 'ineligible',
    tone: 'stopped',
    title: '暂不可进入工作台',
    reason: '当前账号暂不符合服务人员身份切换条件，无法进入工作台。',
    rejectNote: '',
    next: '请核实当前账号状态后再查看，或联系平台核实。',
    canRevise: false,
    canEnter: false,
    hasAction: false,
  }
})

const reviewIndex = computed(() => {
  const a = application.value
  if (!a) return 5
  if (a.disabled) return 4
  if (a.status === '已驳回') return 0
  if (a.status === '审核中') return 5
  if (!a.bound) return 1
  if (a.rest) return 3
  return 2
})

const currentPreviewLabel = computed(() => {
  const a = application.value
  if (!a) return ''
  if (a.deleted) return '档案不可用'
  if (!a.disabled && a.status === '已通过' && a.bound && !allowed.value) return '切换状态'
  return SECOND_REVIEW_OPTIONS[reviewIndex.value] || '审核中'
})

const today = () => localTime(businessTime()).slice(0, 10)
const expiryExpired = computed(() => Boolean(form.expiry) && !(Date.parse(form.expiry) >= Date.parse(today())))
const hasProofImage = computed(() => typeof form.material === 'string' && form.material.length > 0 && !proofFailed.value)

function clearDraft() {
  source = null
  proofSeq++
  panel.value = false
  Object.assign(form, emptyForm())
  focused.value = ''
  proofFailed.value = false
  message.value = errorField.value = ''
}

function currentDraft() {
  if (!valid.value || !source || step.value !== '申请') return false
  // 招募开关单独校验。关停时保留本人输入，原申请仍可补交。
  if (canApply(user.value, true, source)) return true
  clearDraft()
  step.value = application.value ? '进度' : '说明'
  toast('申请已变化，请核对最新进度')
  return false
}

watch(
  () => [user.value, user.value?.id, application.value, application.value?.id, canApply(user.value, true)],
  () => { if (source && !submitting.value) currentDraft() },
  { flush: 'sync' },
)

watch(
  valid,
  (ok) => {
    if (!ok) {
      clearDraft()
      submitting.value = false
      switching.value = false
    }
  },
  { flush: 'sync' },
)

watch(
  form,
  () => {
    if (message.value) message.value = ''
    if (errorField.value) errorField.value = ''
  },
  { flush: 'sync' },
)

function selectRegion(r) {
  if (!valid.value || submitting.value || !scopes[r] || r === form.region) return
  form.region = r
  form.scope = ''
}

function selectScope(s) {
  if (!valid.value || submitting.value || !scopes[form.region]?.includes(s)) return
  form.scope = s
}

function selectSkill(s) {
  if (!valid.value || submitting.value || !SKILLS.includes(s) || s === form.skill) return
  proofSeq++
  form.skill = s
  form.material = false
  form.expiry = ''
  proofFailed.value = false
}

async function proof() {
  if (!valid.value || submitting.value || step.value !== '申请') return
  if (!currentDraft() || panel.value || closedForNew.value) return
  const token = ++proofSeq
  const skill = form.skill
  const path = await selectPhoto()
  if (
    token === proofSeq &&
    valid.value &&
    path &&
    skill === form.skill &&
    currentDraft() && !panel.value && !closedForNew.value
  ) {
    proofFailed.value = false
    form.material = path
  }
}

function onProofError() {
  proofFailed.value = true
}

function onExpiryChange(e) {
  if (!valid.value || submitting.value) return
  form.expiry = e?.detail?.value || ''
}

function toggleAgreed() {
  if (!valid.value || submitting.value) return
  form.agreed = !form.agreed
}

function openProgress() {
  if (!valid.value) return
  if (application.value || thirdAppearance.value) {
    step.value = '进度'
    uni.pageScrollTo({ scrollTop: 0, duration: 0 })
    return
  }
  toast('尚未提交申请')
}

function edit() {
  if (!valid.value || step.value === '申请') return
  if (!application.value && !lab.open) return toast('暂未开放入驻')
  if (!canApply(user.value, lab.open)) {
    step.value = application.value ? '进度' : '说明'
    toast('请核对最新进度')
    uni.pageScrollTo({ scrollTop: 0, duration: 0 })
    return
  }
  clearDraft()
  source = { account: user.value, owner: user.value.id, record: application.value, id: application.value?.id }
  if (application.value) {
    const a = application.value
    form.name = a.name || ''
    form.region = scopes[a.region] ? a.region : '上海'
    form.scope = scopes[form.region].includes(a.scope) ? a.scope : ''
    form.skill = SKILLS.includes(a.skill) ? a.skill : '就医陪诊'
    form.expiry = a.expiry || ''
    form.material = false
    form.agreed = false
  }
  step.value = '申请'
  uni.pageScrollTo({ scrollTop: 0, duration: 0 })
}

function validateForm() {
  if (!canApply(user.value, lab.open)) return { field: 'closed', text: '暂不接受新的申请' }
  if (!form.name.trim()) return { field: 'name', text: '请填写申请人姓名' }
  if (!form.region || !scopes[form.region]) return { field: 'region', text: '请选择主服务地区' }
  if (!form.scope || !scopes[form.region].includes(form.scope)) {
    return { field: 'scope', text: '请选择当前主地区下的服务范围' }
  }
  if (!SKILLS.includes(form.skill)) return { field: 'skill', text: '请选择申请技能' }
  if (!form.material) return { field: 'material', text: '请选择技能证明照片' }
  if (!form.expiry) return { field: 'expiry', text: '请选择证明有效期' }
  if (!(Date.parse(form.expiry) >= Date.parse(today()))) {
    return { field: 'expiry', text: '请核对证明有效期，需不早于今日' }
  }
  if (!form.agreed) return { field: 'agreed', text: '请勾选确认申请说明' }
  return null
}

function openPreview() {
  if (!valid.value || submitting.value || step.value !== '申请') return
  if (!currentDraft()) return
  uni.hideKeyboard?.()
  const issue = validateForm()
  if (issue) {
    errorField.value = issue.field
    message.value = issue.text
    uni.pageScrollTo({ scrollTop: 0, duration: 0 })
    return
  }
  message.value = ''
  errorField.value = ''
  proofSeq++
  panel.value = true
}

function closePanel() {
  panel.value = false
}

function submit() {
  if (!panel.value || submitting.value || !currentDraft()) return
  submitting.value = true
  try {
    panel.value = false
    if (consume('提交失败')) {
      message.value = '提交失败，已保留资料，请重试'
      errorField.value = ''
      uni.pageScrollTo({ scrollTop: 0, duration: 0 })
      return
    }
    const issue = validateForm()
    if (issue) {
      message.value = issue.text
      errorField.value = issue.field
      uni.pageScrollTo({ scrollTop: 0, duration: 0 })
      return
    }
    const payload = {
      name: form.name.trim(),
      region: form.region,
      scope: form.scope,
      skill: form.skill,
      expiry: form.expiry,
      material: form.material,
      agreed: form.agreed,
    }
    const error = submitApplication(user.value, payload, lab.open, businessTime(), source)
    message.value = error
    if (!error) {
      clearDraft()
      step.value = '进度'
    } else if (error === '暂不接受新的申请') {
      errorField.value = 'closed'
    }
    uni.pageScrollTo({ scrollTop: 0, duration: 0 })
  } finally {
    submitting.value = false
  }
}

function enterWorkbench() {
  if (!valid.value || switching.value) return
  if (!allowed.value) return toast('当前不具备服务人员资格')
  switching.value = true
  try {
    changeRole(true)
  } catch (err) {
    switching.value = false
    throw err
  }
}

function review(e) {
  const i = Number(e?.detail?.value)
  const a = application.value
  if (!valid.value || !a || Number.isNaN(i)) return
  if (i === 0) {
    a.status = '已驳回'
    a.note = '材料不清晰，请重新提交技能证明'
    a.bound = true
    a.disabled = false
    a.rest = false
  } else if (i === 5) {
    a.status = '审核中'
    a.bound = true
    a.disabled = false
    a.rest = false
    delete a.note
  } else if (i >= 1 && i <= 4) {
    a.status = '已通过'
    a.bound = i !== 1
    a.disabled = i === 4
    a.rest = i === 3
    delete a.note
  }
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import LiveApplication from './components/live_application.vue'
import { useLiveApplication } from './live-application.js'

const {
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
} = useLiveApplication()
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <view
    class="care-page"
    :class="{
      'care-second': secondIntro || secondApply || secondProgress,
      'b-join-page': secondIntro,
      'bc': !thirdAppearance || step === '申请',
      'c-join': thirdAppearance,
      'b-apply-page': secondApply || (thirdAppearance && step === '申请'),
      'b-progress-page': secondProgress,
      'b-progress-has-dock': secondProgress && progressState.hasAction,
    }"
    v-if="valid"
  >
    <view class="care-header"
      ><custom-page-header
        :inverse="!(thirdAppearance || secondIntro || secondApply || secondProgress)"
        back
        :title="pageTitle"
    /></view>
    <join-third v-if="thirdAppearance && step !== '申请'"
      :intro="step === '说明' && !application" :open="lab.open" :requirements="requirements" :skills="SKILLS"
      :state="progressState" :number="application?.id" :applicant="application?.name" :area="regionSummary"
      :skill="application?.skill" :expiry="application?.expiry" :options="SECOND_REVIEW_OPTIONS"
      :selected="reviewIndex" :switching="switching" @apply="edit" @progress="openProgress"
      @workbench="enterWorkbench" @review="review({ detail: { value: $event } })" @contact="go('ucenter/organization')" />
    <template v-else-if="step === '说明' && lab.open">
      <template v-if="secondIntro">
        <view class="b-hero">
          <image class="b-hero-art" src="/static/care/recruit-second.jpg" mode="aspectFill" />
          <view class="b-hero-fade" aria-hidden="true" />
          <view class="b-hero-copy">
            <view class="b-slogan">
              <view class="b-slogan-top">灵活接单</view>
              <view class="b-slogan-bottom">用心陪伴</view>
            </view>
            <view class="b-perks">
              <text>身份核验</text>
              <text class="b-perk-sep" aria-hidden="true">|</text>
              <text>技能审核</text>
              <text class="b-perk-sep" aria-hidden="true">|</text>
              <text>平台派单</text>
            </view>
          </view>
        </view>
        <view class="b-sheet">
          <view class="b-sheet-title">
            <view class="b-bars b-bars-left" aria-hidden="true"><view class="b-bar-s" /><view class="b-bar-l" /></view>
            <text>加入要求</text>
            <view class="b-bars b-bars-right" aria-hidden="true"><view class="b-bar-l" /><view class="b-bar-s" /></view>
          </view>
          <view class="b-req-list">
            <view
              class="b-req-item"
              :class="{ 'b-req-item-last': i === requirements.length - 1 }"
              v-for="(item, i) in requirements"
              :key="item.title"
            >
              <text class="b-num">{{ i + 1 }}</text>
              <view class="b-req-body">
                <view class="b-req-title">{{ item.title }}</view>
                <view class="b-req-desc">{{ item.desc }}</view>
                <view v-if="item.tipTitle" class="b-req-tip">
                  <view class="b-req-tip-title">{{ item.tipTitle }}</view>
                  <view class="b-req-tip-desc">{{ item.tipDesc }}</view>
                </view>
              </view>
            </view>
          </view>
        </view>
        <view class="b-dock">
          <view class="b-progress-btn" hover-class="b-press" hover-start-time="0" hover-stay-time="70" aria-role="button" @tap="openProgress">
            <image class="b-progress-icon" src="/static/care/join-progress.svg" mode="aspectFit" aria-hidden="true" />
            <text class="b-progress-label">查看入驻进度</text>
          </view>
          <view class="b-join-btn" hover-class="b-cta-press" hover-start-time="0" hover-stay-time="70" aria-role="button" @tap="edit">立即加入</view>
        </view>
      </template>
      <template v-else>
        <view class="hero"
          ><image src="/static/care/recruit.jpg" mode="aspectFill" class="bg" /><view class="overlay"
            ><text class="brand">小艾陪诊</text><view class="slogan">灵活接单<view>用心陪伴</view></view
            ><view class="perks">身份核验　技能审核　平台派单</view></view
          ></view
        >
        <view class="bc-card"
          ><view class="title">加入要求</view>
          <view class="point" v-for="(item, i) in requirements" :key="item.title"
            ><text class="num">{{ i + 1 }}</text
            ><view class="bc-grow"
              ><view class="bold">{{ item.title }}</view>
              <view class="bc-note">{{ item.desc }}</view>
              <view v-if="item.tipTitle" class="bc-alert"
                >{{ item.tipTitle }}<view class="bc-small">{{ item.tipDesc }}</view></view
              >
            </view></view
          >
        </view>
        <view class="bc-bar"
          ><view class="progress-link" hover-class="bc-press" @tap="openProgress" ><image :src="careIcons.document" mode="aspectFit"/>查看入驻进度</view
          ><view class="bc-primary bc-grow orange join" hover-class="bc-press" @tap="edit">立即加入</view></view
        >
      </template>
    </template>
    <template v-else-if="step === '申请'">
      <template v-if="secondApply || thirdAppearance">
        <view class="b-apply-body">
          <view v-if="closedForNew" class="b-apply-notice b-apply-notice-closed" role="alert">
            <view class="b-apply-notice-title">已暂停接受新申请</view>
            <view class="b-apply-notice-desc">当前入驻入口已关闭，本页暂不可提交新申请。</view>
          </view>
          <view v-else-if="isResubmit" class="b-apply-notice b-apply-notice-reject">
            <view class="b-apply-notice-head">
              <text class="b-apply-notice-title">退回补交</text>
              <text class="b-apply-id-tag">原申请 · {{ application.id }}</text>
            </view>
            <view class="b-apply-notice-reason">{{ application.note || '请按审核意见修改资料并重新提交。' }}</view>
            <view class="b-apply-notice-desc">修改后沿原申请重新提交，请重新选择技能证明并确认说明。</view>
          </view>

          <view v-if="message" class="b-apply-error" role="alert">{{ message }}</view>

          <view class="b-apply-card">
            <view class="b-apply-card-head b-apply-sep">个人资料与服务范围</view>

            <view
              class="b-apply-row b-apply-sep"
              :class="{
                'b-apply-row-focus': focused === 'name',
                'b-apply-row-err': errorField === 'name',
              }"
            >
              <view class="b-apply-label bc-nowrap">
                <text>姓名</text>
                <text class="b-apply-req">*</text>
              </view>
              <input
                class="name b-apply-input"
                v-model="form.name"
                maxlength="40"
                confirm-type="done"
                :cursor-spacing="120"
                placeholder="填写模拟姓名"
                placeholder-style="color:#726f6b"
                @focus="focused = 'name'"
                @blur="focused = ''"
              />
            </view>

            <view class="b-apply-row b-apply-row-region b-apply-sep">
              <view class="b-apply-label bc-nowrap">
                <text>主地区</text>
                <text class="b-apply-req">*</text>
              </view>
              <view class="b-apply-chips-inline">
                <view
                  class="bc-chip region b-apply-chip"
                  v-for="r in REGIONS"
                  :key="r"
                  :class="{ 'bc-on': r === form.region }"
                  hover-class="b-apply-chip-press"
                  :hover-start-time="0"
                  :hover-stay-time="90"
                  aria-role="button"
                  @tap="selectRegion(r)"
                >{{ r }}</view>
              </view>
            </view>

            <view class="b-apply-block" :class="{ 'b-apply-row-err': errorField === 'scope' }">
              <view class="b-apply-block-head">
                <view class="b-apply-label bc-nowrap">
                  <text>服务范围</text>
                  <text class="b-apply-req">*</text>
                </view>
                <text class="b-apply-sub-hint" :class="{ 'b-apply-sub-hint-warn': !form.scope }">{{
                  form.scope ? '换主地区会清空范围' : '请重新选择范围'
                }}</text>
              </view>
              <view class="b-apply-chips">
                <view
                  class="bc-chip scope b-apply-chip"
                  v-for="s in scopes[form.region]"
                  :key="s"
                  :class="{ 'bc-on': s === form.scope }"
                  hover-class="b-apply-chip-press"
                  :hover-start-time="0"
                  :hover-stay-time="90"
                  aria-role="button"
                  @tap="selectScope(s)"
                >{{ s }}</view>
              </view>
              <view v-if="errorField === 'scope'" class="b-apply-inline-err">请选择当前主地区下的服务范围</view>
            </view>
          </view>

          <view class="b-apply-card b-apply-gap">
            <view class="b-apply-card-head b-apply-sep">技能与证明材料</view>

            <view class="b-apply-block b-apply-sep">
              <view class="b-apply-block-head">
                <view class="b-apply-label bc-nowrap">
                  <text>申请技能</text>
                  <text class="b-apply-req">*</text>
                </view>
                <text class="b-apply-sub-hint">切换技能会清空证明与期限</text>
              </view>
              <view class="b-apply-chips">
                <view
                  class="bc-chip skill b-apply-chip"
                  v-for="s in SKILLS"
                  :key="s"
                  :class="{ 'bc-on': s === form.skill }"
                  hover-class="b-apply-chip-press"
                  :hover-start-time="0"
                  :hover-stay-time="90"
                  aria-role="button"
                  @tap="selectSkill(s)"
                >{{ s }}</view>
              </view>
            </view>

            <view class="b-apply-block b-apply-sep" :class="{ 'b-apply-row-err': errorField === 'material' }">
              <view class="b-apply-block-head">
                <view class="b-apply-label bc-nowrap">
                  <text>技能证明</text>
                  <text class="b-apply-req">*</text>
                </view>
                <text class="b-apply-status-tag" :class="{ 'b-apply-status-done': Boolean(form.material) }">{{
                  form.material ? '已选择' : thirdAppearance ? '待选择' : '待上传'
                }}</text>
              </view>
              <view
                class="proof b-proof-box"
                :class="{
                  'b-proof-box-filled': Boolean(form.material),
                  'b-proof-box-err': errorField === 'material',
                }"
                hover-class="b-apply-row-press"
                :hover-start-time="0"
                :hover-stay-time="100"
                aria-role="button"
                @tap="proof"
              >
                <template v-if="form.material">
                  <image
                    v-if="hasProofImage"
                    class="proof-thumb b-proof-thumb"
                    :src="form.material"
                    mode="aspectFill"
                    @error="onProofError"
                  />
                  <view v-else class="b-proof-thumb b-proof-fallback" aria-hidden="true">
                    <text class="b-proof-fallback-text">已选</text>
                  </view>
                  <view class="b-proof-info">
                    <view class="b-proof-title">{{ proofFailed ? '图片预览失败，可重新选择' : '已选择技能证明' }}</view>
                    <view class="b-proof-meta">对应技能：{{ form.skill }}</view>
                  </view>
                  <view class="b-proof-reselect">重新选择</view>
                </template>
                <template v-else>
                  <view class="b-proof-plus" aria-hidden="true" />
                  <view class="b-proof-info">
                    <view class="b-proof-title">选择技能证明照片</view>
                    <view class="b-proof-meta">仅静态预览，不会真实上传</view>
                  </view>
                  <view class="b-proof-go b-apply-arrow">去选择</view>
                </template>
              </view>
              <view v-if="errorField === 'material'" class="b-apply-inline-err">请选择技能证明照片</view>
            </view>

            <picker mode="date" :value="form.expiry" @change="onExpiryChange">
              <view
                class="b-apply-row"
                :class="{ 'b-apply-row-err': errorField === 'expiry' || expiryExpired }"
                hover-class="b-apply-row-press"
                :hover-start-time="0"
                :hover-stay-time="100"
              >
                <view class="b-apply-label bc-nowrap">
                  <text>有效期至</text>
                  <text class="b-apply-req">*</text>
                </view>
                <view
                  class="b-apply-date b-apply-arrow"
                  :class="{
                    'b-apply-placeholder': !form.expiry,
                    'b-apply-date-err': expiryExpired,
                  }"
                >{{ form.expiry || '选择日期' }}</view>
              </view>
            </picker>
            <view v-if="expiryExpired" class="b-apply-date-warn">有效期需不早于今日，请重新选择日期</view>
          </view>

          <view
            class="b-agree-card b-apply-gap"
            :class="{
              'b-agree-card-on': form.agreed,
              'b-agree-card-err': errorField === 'agreed',
            }"
            aria-role="checkbox"
            :aria-checked="form.agreed"
            hover-class="b-apply-row-press"
            :hover-start-time="0"
            :hover-stay-time="90"
            @tap="toggleAgreed"
          >
            <view class="b-apply-check" :class="{ 'b-apply-check-on': form.agreed }" aria-hidden="true" />
            <view v-if="thirdAppearance" class="b-agree-text">已核对资料，同意平台核实<text class="verify-items">身份、服务范围及技能</text></view>
            <text v-else class="b-agree-text">已核对资料，同意平台核实身份、服务范围及技能</text>
          </view>

          <view class="b-apply-footnote">仅填写虚构资料用于静态预览，不会上传真实证件或发起真实申请。</view>
        </view>

        <view class="b-apply-dock">
          <view
            class="b-apply-cta preview"
            :class="{ 'b-apply-cta-disabled': closedForNew || submitting }"
            :hover-class="closedForNew || submitting ? 'none' : 'b-cta-press'"
            :hover-start-time="0"
            :hover-stay-time="90"
            aria-role="button"
            @tap="openPreview"
          >{{ closedForNew ? '暂未开放新申请' : isResubmit ? '预览并补交' : '预览申请' }}</view>
        </view>

        <custom-panel
          v-if="panel"
          second
          :title="isResubmit ? '确认补交申请' : '确认申请'"
          @close="closePanel"
        >
          <view class="b-confirm-card">
            <view v-if="isResubmit" class="b-confirm-row b-apply-sep">
              <text class="b-confirm-key">原申请编号</text>
              <text class="b-confirm-val b-confirm-num">{{ application.id }}</text>
            </view>
            <view class="b-confirm-row b-apply-sep">
              <text class="b-confirm-key">申请人姓名</text>
              <text class="b-confirm-val">{{ form.name.trim() || '未填写' }}</text>
            </view>
            <view class="b-confirm-row b-apply-sep">
              <text class="b-confirm-key">服务地区</text>
              <text class="b-confirm-val">{{ form.region }} · {{ form.scope || '未选择' }}</text>
            </view>
            <view class="b-confirm-row b-apply-sep">
              <text class="b-confirm-key">申请技能</text>
              <text class="b-confirm-val">{{ form.skill }}</text>
            </view>
            <view class="b-confirm-row b-apply-sep">
              <text class="b-confirm-key">技能证明</text>
              <view class="b-confirm-proof">
                <image
                  v-if="hasProofImage"
                  class="b-confirm-thumb"
                  :src="form.material"
                  mode="aspectFill"
                  @error="onProofError"
                />
                <text class="b-confirm-val">{{ form.material ? (proofFailed ? '已选（预览失败）' : '已选择') : '未选择' }}</text>
              </view>
            </view>
            <view class="b-confirm-row">
              <text class="b-confirm-key">有效期至</text>
              <text class="b-confirm-val b-confirm-num" :class="{ 'b-apply-date-err': expiryExpired }">{{
                form.expiry || '未填写'
              }}</text>
            </view>
          </view>

          <view v-if="closedForNew" class="b-apply-notice b-apply-notice-closed b-confirm-closed" role="alert">
            <view class="b-apply-notice-desc">当前已关闭新申请，暂不可提交新的申请记录。</view>
          </view>
          <view v-else class="b-confirm-note">请核对信息，提交后进入审核（仅静态预览，模拟提交）。</view>

          <view class="b-panel-actions">
            <view
              class="b-panel-cancel"
              hover-class="b-apply-row-press"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
              @tap="closePanel"
            >返回修改</view>
            <view
              class="b-panel-confirm submit"
              :class="{ 'b-apply-cta-disabled': closedForNew || submitting }"
              :hover-class="closedForNew || submitting ? 'none' : 'b-cta-press'"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
              @tap="submit"
            >{{ isResubmit ? '确认补交' : '确认提交' }}</view>
          </view>
        </custom-panel>
      </template>
      <template v-else>
        <view v-if="message" class="bc-alert bc-spaced">{{ message }}</view>
        <view class="bc-card"
          ><view class="bc-title">申请资料</view
          ><view class="bc-row">姓名<input class="name" v-model="form.name" placeholder="填写模拟姓名" /></view>
          <view class="bc-row"
            >主地区<view class="bc-options"
              ><view
                class="bc-chip region"
                v-for="r in REGIONS"
                :key="r"
                :class="{ 'bc-on': r === form.region }"
                @tap="selectRegion(r)"
                >{{ r }}</view
              ></view
            ></view
          >
          <view class="bc-note">服务范围 · 更换主地区后请重新选择</view>
          <view class="bc-options"
            ><view
              class="bc-chip scope"
              v-for="s in scopes[form.region]"
              :key="s"
              :class="{ 'bc-on': s === form.scope }"
              @tap="selectScope(s)"
              >{{ s }}</view
            ></view
          >
        </view>
        <view class="bc-card"
          ><view class="bc-title">申请技能</view>
          <view class="bc-options"
            ><view
              class="bc-chip skill"
              v-for="s in SKILLS"
              :key="s"
              :class="{ 'bc-on': s === form.skill }"
              @tap="selectSkill(s)"
              >{{ s }}</view
            ></view
          >
          <view
            class="bc-row proof proof-slot" hover-class="bc-press" aria-role="button"
            @tap="proof"
            ><image v-if="form.material" class="proof-thumb" :src="form.material" mode="aspectFill" />
            <view class="bc-grow"><text class="bc-bad">*</text> 技能证明</view>
            <text class="bc-link">{{ form.material ? '已选 · 重新选择' : '选择照片' }} ›</text></view
          >
          <picker mode="date" @change="onExpiryChange"
            ><view class="bc-row"
              >有效期至<text>{{ form.expiry || '选择日期 ›' }}</text></view
            ></picker
          >
          <view class="bc-note agree" aria-role="checkbox" :aria-checked="form.agreed" @tap="toggleAgreed">
            <view class="checkmark" :class="{ checked: form.agreed }" />
            <text>已核对资料，同意平台核实身份、服务范围及技能</text>
          </view>
        </view>
        <view class="bc-bar"><view class="bc-primary bc-grow preview" @tap="panel = true">预览申请</view></view>
        <custom-panel v-if="panel" title="确认申请" @close="closePanel"
          ><view class="bc-note">{{ form.name }} · {{ form.region }} {{ form.scope }} · {{ form.skill }}</view
          ><view class="bc-note">证明有效期至 {{ form.expiry || '未填写' }} · 仅模拟提交</view
          ><view class="bc-primary submit" @tap="submit">确认提交</view></custom-panel
        >
      </template>
    </template>
    <template v-else-if="application">
      <template v-if="secondProgress">
        <view class="b-prog-stage" :class="'b-prog-tone-' + progressState.tone">
          <view class="b-prog-head">
            <view class="b-prog-mark" :class="'b-prog-mark-' + progressState.tone" aria-hidden="true" />
            <view class="b-prog-title-wrap">
              <view class="b-prog-title">{{ progressState.title }}</view>
              <view class="b-prog-why">{{ progressState.reason }}</view>
            </view>
          </view>

          <view v-if="progressState.rejectNote" class="b-prog-reason" role="alert">
            <view class="b-prog-reason-label">驳回原因</view>
            <view class="b-prog-reason-text">{{ progressState.rejectNote }}</view>
          </view>

          <view class="b-prog-next">
            <text class="b-prog-next-tag" :class="'b-prog-tag-' + progressState.tone">下一步</text>
            <text class="b-prog-next-text">{{ progressState.next }}</text>
          </view>
        </view>

        <view class="b-prog-body">
          <view class="b-prog-card">
            <view class="b-prog-card-head">申请信息</view>
            <view class="b-prog-list">
              <view class="b-prog-row">
                <text class="b-prog-key">申请编号</text>
                <text class="b-prog-val b-prog-num">{{ application.id }}</text>
              </view>
              <view class="b-prog-row">
                <text class="b-prog-key">申请人</text>
                <text class="b-prog-val">{{ application.name || '未填写' }}</text>
              </view>
              <view class="b-prog-row">
                <text class="b-prog-key">服务地区</text>
                <text class="b-prog-val">{{ regionSummary }}</text>
              </view>
              <view v-if="application.skill" class="b-prog-row">
                <text class="b-prog-key">申请技能</text>
                <text class="b-prog-val">{{ application.skill }}</text>
              </view>
              <view v-if="application.expiry" class="b-prog-row">
                <text class="b-prog-key">证明有效期至</text>
                <text class="b-prog-val b-prog-num">{{ application.expiry }}</text>
              </view>
            </view>
          </view>

          <picker
            class="b-prog-picker"
            :range="SECOND_REVIEW_OPTIONS"
            :value="reviewIndex"
            @change="review"
          >
            <view
              class="b-prog-preview"
              hover-class="b-apply-row-press"
              :hover-start-time="0"
              :hover-stay-time="90"
              aria-role="button"
            >
              <view class="b-prog-preview-copy">
                <view class="b-prog-preview-title">开发预览 · 模拟审核结果</view>
                <view class="b-prog-preview-desc">仅用于静态预览切换状态，非正式操作</view>
              </view>
              <view class="b-prog-preview-val b-apply-arrow">{{ currentPreviewLabel }}</view>
            </view>
          </picker>
        </view>

        <view v-if="progressState.hasAction" class="b-prog-dock">
          <view
            v-if="progressState.canRevise"
            class="b-prog-cta revise"
            hover-class="b-cta-press"
            :hover-start-time="0"
            :hover-stay-time="90"
            aria-role="button"
            @tap="edit"
          >修改并补交</view>
          <view
            v-else-if="progressState.canEnter && allowed"
            class="b-prog-cta switch"
            :class="{ 'b-apply-cta-disabled': switching }"
            :hover-class="switching ? 'none' : 'b-cta-press'"
            :hover-start-time="0"
            :hover-stay-time="90"
            aria-role="button"
            @tap="enterWorkbench"
          >进入工作台</view>
        </view>
      </template>
      <template v-else>
        <view class="bc-hero"
          ><view class="bc-head">{{ application.disabled ? '人员已停用' : application.status }}</view
          ><view class="bc-sub">入驻申请 · {{ application.id }}</view></view
        >
        <view class="bc-card"
          ><view class="bc-title">申请进度</view
          ><view class="bc-row"
            >{{ application.name }}<text>{{ application.region }} · {{ application.scope }}</text></view
          ><view class="bc-row"
            >{{ application.skill }}<text>{{ application.status }}</text></view
          >
          <view class="bc-alert" v-if="application.status === '已驳回'">{{ application.note }}</view>
          <view class="bc-note" v-else>{{
            !application.bound
              ? '等待平台核实账号绑定，暂不能切换身份。'
              : allowed
                ? '已完成账号绑定，可切换身份。'
                : '请等待平台核实。'
          }}</view>
          <view class="bc-primary revise" v-if="application.status === '已驳回'" @tap="edit">修改并补交</view>
          <view class="bc-primary switch" v-if="allowed" @tap="valid && changeRole(true)">进入工作台</view>
        </view>
        <picker :range="REVIEW_OPTIONS" @change="review"
          ><view class="bc-note bc-spaced">开发预览 · 模拟审核结果 ›</view></picker
        >
      </template>
    </template>
    <custom-page-status v-else theme-class="care-state" kind="empty" title="暂未开放入驻" />
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <page-meta :page-style="modalOpen ? 'overflow:hidden' : ''" />
  <view
    class="care-page bc live-join-page"
    :class="{ 'care-empty-screen': !canView, 'care-safe-end': !canView, 'care-second': secondAppearance, 'care-third': thirdAppearance }"
  >
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back :title="pageTitle" />
    </view>
    <live-application
      class="live-application-content" :class="{ 'care-empty-slot': !canView }"
      :second-appearance="secondAppearance"
      :third-appearance="thirdAppearance"
      :can-view="canView"
      :phase="phase"
      :loading="loading"
      :blocked-reason="blockedReason"
      :status-title="statusTitle"
      :status-description="statusDescription"
      :can-retry="canRetry"
      :busy="busy"
      :notice="notice"
      :notice-tone="noticeTone"
      :entry="entry"
      :entry-view="entryView"
      :options-view="optionsView"
      :agreement-view="agreementView"
      :loading-agreement="loadingAgreement"
      :agreement-error="agreementError"
      :application-view="applicationView"
      :accepted-agreement-view="acceptedAgreementView"
      :accepted-agreement-open="acceptedAgreementOpen"
      :loading-accepted-agreement="loadingAcceptedAgreement"
      :accepted-agreement-message="acceptedAgreementMessage"
      :step="step"
      :today-key="todayKey"
      :apply-name="applyName"
      :apply-phone="applyPhone"
      :apply-area-id="applyAreaId"
      :apply-area-ids="applyAreaIds"
      :apply-sub-areas="applySubAreas"
      :apply-skill-ids="applySkillIds"
      :selected-apply-skills="selectedApplySkills"
      :apply-agree="applyAgree"
      :apply-form-error="applyFormError"
      :apply-error-field="applyErrorField"
      :apply-confirm-open="applyConfirmOpen"
      :apply-confirm-summary="applyConfirmSummary"
      :submitting-apply="submittingApply"
      :resubmit-open="resubmitOpen"
      :resubmit-name="resubmitName"
      :resubmit-phone="resubmitPhone"
      :resubmit-change-area="resubmitChangeArea"
      :resubmit-area-id="resubmitAreaId"
      :resubmit-area-ids-text="resubmitAreaIdsText"
      :resubmit-confirmed="resubmitConfirmed"
      :resubmit-form-error="resubmitFormError"
      :resubmit-confirm-open="resubmitConfirmOpen"
      :resubmit-summary="resubmitSummary"
      :submitting-resubmit="submittingResubmit"
      :followup-skill="followupSkill"
      :followup-photo="followupPhoto"
      :followup-photo-broken="followupPhotoBroken"
      :followup-expiry-date="followupExpiryDate"
      :followup-expiry-past="followupExpiryPast"
      :followup-expiry-preview="followupExpiryPreview"
      :followup-error="followupError"
      :followup-error-field="followupErrorField"
      :submitting-skill="submittingSkill"
      :picking-photo="pickingPhoto"
      @refresh="refresh"
      @start-application="startApplication"
      @back-to-intro="backToIntro"
      @load-agreement="loadOnboardingAgreement"
      @apply-name="setApplyName"
      @apply-phone="setApplyPhone"
      @select-area="selectApplyArea"
      @toggle-sub-area="toggleApplySubArea"
      @toggle-skill="toggleApplySkill"
      @skill-expiry="setApplySkillExpiry"
      @clear-skill-expiry="clearApplySkillExpiry"
      @choose-skill-photos="chooseApplySkillPhotos"
      @remove-skill-photo="removeApplySkillPhoto"
      @mark-apply-photo-broken="markApplyPhotoBroken"
      @toggle-agree="toggleApplyAgree"
      @open-apply-confirm="openApplyConfirm"
      @cancel-apply-confirm="cancelApplyConfirm"
      @confirm-submit-application="confirmSubmitApplication"
      @open-accepted-agreement="openAcceptedAgreement"
      @close-accepted-agreement="closeAcceptedAgreement"
      @open-resubmit="openResubmitForm"
      @close-resubmit="closeResubmitForm"
      @resubmit-name="setResubmitName"
      @resubmit-phone="setResubmitPhone"
      @toggle-resubmit-area="toggleResubmitChangeArea"
      @resubmit-area-id="setResubmitAreaId"
      @resubmit-area-ids="setResubmitAreaIdsText"
      @toggle-resubmit-confirm="toggleResubmitConfirmed"
      @open-resubmit-confirm="openResubmitConfirm"
      @cancel-resubmit-confirm="cancelResubmitConfirm"
      @confirm-resubmit="confirmResubmit"
      @open-followup-skill="openFollowupSkill"
      @close-followup-skill="closeFollowupSkill"
      @followup-expiry="setFollowupExpiry"
      @clear-followup-expiry="clearFollowupExpiry"
      @clear-followup-photo="clearFollowupPhoto"
      @mark-followup-photo-broken="markFollowupPhotoBroken"
      @choose-followup-photo="chooseFollowupSkillPhoto"
      @submit-followup-skill="submitFollowupSkill"
    />
  </view>
  <!-- #endif -->
</template>
<style scoped>
/* #ifdef PEIZHEN_PREVIEW */
.agree { min-height:44px; display:flex; gap:9px; align-items:center; color:#465f53; }
.checkmark { flex:none; width:20px; height:20px; border:1px solid #7d9f90; border-radius:6px; }
.checked { background:#176b51; border-color:#176b51; }
.checked::after { content:''; display:block; width:5px; height:10px; border:solid white; border-width:0 2px 2px 0; margin:2px auto; transform:rotate(45deg); }
.title{display:flex;align-items:center;justify-content:center;gap:10px}
.title::before,.title::after{content:'';width:33px;height:1px;background:var(--care-gold)}
.progress-link{display:flex;flex-direction:column;align-items:center;min-width:72px;font-size:12px;color:var(--care-muted);gap:4px}
.progress-link image{width:20px;height:20px}

.hero,
.bg {
  height: 170px;
  width: 100%;
  position: relative;
}
.overlay {
  position: absolute;
  inset: 0;
  background: linear-gradient(90deg, #164e40f5, #164e40bc 41%, #164e4012 85%);
  padding: 22px 16px;
  color: white;
}
.brand,
.perks {
  font-size: 11px;
}
.brand {
  border-radius: 16px;
  padding: 4px 9px;
  background: #ffffff3d;
}
.slogan {
  font-size: 27px;
  font-weight: 700;
  line-height: 1.25;
  margin: 10px 0;
}
.title {
  text-align: center;
  font-weight: 700;
  margin-bottom: 15px;
}
.point {
  display: flex;
  gap: 10px;
  margin: 12px 0;
}
.num {
  border-radius: 50%;
  background: #f39a25;
  color: #482704;
  font-weight: 600;
  flex: none;
  width: 18px;
  height: 18px;
  line-height: 18px;
  text-align: center;
  font-size: 11px;
}
.bold {
  font-weight: 650;
  font-size: 13px;
}
.orange {
  color: #482704;
  background: linear-gradient(120deg, #f7aa22, #f08a18);
}

/* 外观 B · B10 入驻说明（阶段二：沿参考图 18 / 19 构图精修） */
.b-join-page {
  --join-canvas: #f8f3ed;
  --join-ink: #211a16;
  --join-copy: #575049;
  --join-accent-deep: #d95212;
  --join-pill-bg: rgba(176, 76, 16, 0.86);
  --join-tip-border: #f1d3b6;
  --join-tip-ink: #8c3f14;
  --join-tip-copy: #5a4536;
  background: var(--join-canvas);
  padding-bottom: calc(136rpx + constant(safe-area-inset-bottom));
  padding-bottom: calc(136rpx + env(safe-area-inset-bottom, 0px));
}
.b-hero {
  position: relative;
  width: 100%;
  height: 572rpx;
  overflow: hidden;
  background: #f5b47c;
}
.b-hero-art {
  display: block;
  width: 100%;
  height: 100%;
}
.b-hero-fade {
  position: absolute;
  left: 0;
  right: 0;
  bottom: 0;
  height: 136rpx;
  background: linear-gradient(180deg, rgba(248, 243, 237, 0) 0%, var(--join-canvas) 100%);
  pointer-events: none;
}
.b-hero-copy {
  position: absolute;
  left: 34rpx;
  top: 138rpx;
  max-width: 392rpx;
  z-index: 2;
}
.b-slogan {
  font-size: 62rpx;
  font-weight: 800;
  line-height: 1.18;
  letter-spacing: 0.5rpx;
}
.b-slogan-top {
  color: var(--join-accent-deep);
  text-shadow:
    -3rpx 0 0 #fff,
    3rpx 0 0 #fff,
    0 -3rpx 0 #fff,
    0 3rpx 0 #fff,
    -2.5rpx -2.5rpx 0 #fff,
    2.5rpx -2.5rpx 0 #fff,
    -2.5rpx 2.5rpx 0 #fff,
    2.5rpx 2.5rpx 0 #fff,
    0 6rpx 14rpx rgba(154, 62, 16, 0.22);
}
.b-slogan-bottom {
  color: var(--join-ink);
  margin-top: 4rpx;
  text-shadow:
    -3rpx 0 0 #fff,
    3rpx 0 0 #fff,
    0 -3rpx 0 #fff,
    0 3rpx 0 #fff,
    -2.5rpx -2.5rpx 0 #fff,
    2.5rpx -2.5rpx 0 #fff,
    -2.5rpx 2.5rpx 0 #fff,
    2.5rpx 2.5rpx 0 #fff,
    0 6rpx 14rpx rgba(120, 56, 18, 0.16);
}
.b-perks {
  display: inline-flex;
  align-items: center;
  flex-wrap: nowrap;
  gap: 8rpx;
  margin-top: 20rpx;
  padding: 7rpx 18rpx;
  border-radius: 999rpx;
  border: 2rpx solid rgba(255, 255, 255, 0.92);
  background: var(--join-pill-bg);
  box-shadow: 0 4rpx 12rpx rgba(145, 62, 14, 0.18);
  color: #fff;
  font-size: 21rpx;
  line-height: 1.3;
  font-weight: 500;
  white-space: nowrap;
}
.b-perk-sep {
  opacity: 0.72;
}
.b-sheet {
  position: relative;
  z-index: 3;
  margin: -54rpx 24rpx 20rpx;
  padding: 52rpx 30rpx 44rpx;
  border-radius: 32rpx;
  background: var(--care-card);
  box-shadow: 0 10rpx 30rpx rgba(130, 72, 26, 0.07);
}
.b-sheet-title {
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 20rpx;
  font-size: 36rpx;
  font-weight: 700;
  line-height: 1.25;
  color: var(--join-ink);
  margin-bottom: 44rpx;
}
.b-bars {
  display: flex;
  align-items: flex-end;
  gap: 7rpx;
  height: 30rpx;
}
.b-bar-s,
.b-bar-l {
  width: 7rpx;
  border-radius: 999rpx;
}
.b-bar-s {
  height: 18rpx;
  background: #f2c49e;
}
.b-bar-l {
  height: 28rpx;
  background: #ea9154;
}
.b-req-list {
  display: flex;
  flex-direction: column;
  gap: 42rpx;
}
.b-req-item {
  display: flex;
  align-items: flex-start;
  gap: 16rpx;
}
.b-num {
  flex: none;
  flex-shrink: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  width: 40rpx;
  height: 40rpx;
  line-height: 1;
  border-radius: 50%;
  background: linear-gradient(180deg, #f3863b 0%, #e15c1b 100%);
  box-shadow: 0 4rpx 10rpx rgba(225, 92, 27, 0.22);
  color: #fff;
  font-size: 24rpx;
  font-weight: 650;
  margin-top: 2rpx;
  font-variant-numeric: tabular-nums;
}
.b-req-body {
  flex: 1;
  min-width: 0;
  overflow-wrap: anywhere;
}
.b-req-title {
  font-size: 31rpx;
  font-weight: 650;
  line-height: 1.38;
  color: var(--join-ink);
}
.b-req-desc {
  margin-top: 8rpx;
  font-size: 24rpx;
  line-height: 1.62;
  color: var(--join-copy);
}
.b-req-tip {
  margin-top: 18rpx;
  padding: 20rpx 22rpx;
  border-radius: 16rpx;
  background: var(--care-tint);
  border: 1rpx solid var(--join-tip-border);
}
.b-req-tip-title {
  font-size: 25rpx;
  font-weight: 650;
  line-height: 1.4;
  color: var(--join-tip-ink);
}
.b-req-tip-desc {
  margin-top: 6rpx;
  font-size: 23rpx;
  line-height: 1.58;
  color: var(--join-tip-copy);
}
.b-dock {
  position: fixed;
  left: 0;
  right: 0;
  bottom: 0;
  z-index: 8;
  display: flex;
  align-items: center;
  gap: 24rpx;
  padding: 18rpx 30rpx calc(18rpx + constant(safe-area-inset-bottom));
  padding: 18rpx 30rpx calc(18rpx + env(safe-area-inset-bottom, 0px));
  background: var(--care-card);
  border-radius: 28rpx 28rpx 0 0;
  box-shadow: 0 -8rpx 26rpx rgba(78, 44, 18, 0.07);
}
.b-progress-btn {
  flex: none;
  flex-shrink: 0;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 6rpx;
  min-width: 148rpx;
  min-height: 44px;
  color: var(--care-text);
  user-select: none;
  -webkit-user-select: none;
  transition: opacity 120ms ease-out;
}
.b-progress-icon {
  width: 44rpx;
  height: 44rpx;
  flex: none;
  flex-shrink: 0;
}
.b-progress-label {
  font-size: 21rpx;
  line-height: 1.25;
  white-space: nowrap;
}
.b-join-btn {
  flex: 1;
  min-width: 0;
  min-height: 44px;
  height: 92rpx;
  border-radius: 999rpx;
  background: linear-gradient(100deg, #f07930 0%, #de5616 100%);
  box-shadow: 0 10rpx 22rpx rgba(222, 86, 22, 0.26);
  color: #fff;
  display: flex;
  align-items: center;
  justify-content: center;
  font-size: 32rpx;
  font-weight: 650;
  letter-spacing: 2rpx;
  user-select: none;
  -webkit-user-select: none;
  transition: transform 120ms ease-out, opacity 120ms ease-out;
}
.b-press {
  opacity: 0.7;
}
.b-cta-press {
  opacity: 0.9;
  transform: scale(0.985);
}
@media (max-width: 340px) {
  .b-hero-copy {
    left: 24rpx;
    top: 126rpx;
    max-width: 360rpx;
  }
  .b-slogan {
    font-size: 54rpx;
  }
  .b-perks {
    margin-top: 16rpx;
    padding: 6rpx 14rpx;
    font-size: 19rpx;
    gap: 6rpx;
  }
  .b-sheet {
    margin: -48rpx 18rpx 22rpx;
    padding: 36rpx 24rpx 34rpx;
  }
  .b-sheet-title {
    margin-bottom: 34rpx;
  }
  .b-req-list {
    gap: 28rpx;
  }
  .b-dock {
    padding-left: 20rpx;
    padding-right: 20rpx;
    gap: 16rpx;
  }
  .b-progress-btn {
    min-width: 138rpx;
  }
  .b-progress-label {
    font-size: 20rpx;
  }
  .b-join-btn {
    font-size: 30rpx;
  }
}
@media (prefers-reduced-motion: reduce) {
  .b-progress-btn,
  .b-join-btn {
    transition: none;
  }
  .b-cta-press {
    transform: none;
  }
}

/* 外观 B · B11 入驻申请与补交（延续 family/edit.vue、ucenter/account.vue 表单质感与 B10 操作区） */
.b-apply-page {
  --apply-px: 30rpx;
  --apply-ink: #1f1e1c;
  --apply-copy: #544b44;
  --apply-sep: #eae7e2;
  --apply-err-bg: #fff2ec;
  --apply-err-border: #efc0a8;
  --apply-err-ink: #a93212;
  --apply-warn-bg: #fff6ec;
  --apply-warn-border: #efd3b4;
  --apply-warn-ink: #8f4314;
  background: var(--care-background);
  padding-bottom: calc(172rpx + constant(safe-area-inset-bottom));
  padding-bottom: calc(172rpx + env(safe-area-inset-bottom, 0px));
}
.b-apply-body {
  padding: 18rpx var(--care-gutter) 20rpx;
}
.b-apply-gap {
  margin-top: 18rpx;
}
.b-apply-notice {
  margin-bottom: 20rpx;
  padding: 22rpx 26rpx;
  border-radius: 16rpx;
  overflow-wrap: anywhere;
}
.b-apply-notice-reject {
  background: var(--apply-warn-bg);
  border: 1rpx solid var(--apply-warn-border);
}
.b-apply-notice-closed {
  background: #f2f1ef;
  border: 1rpx solid #dedad3;
}
.b-apply-notice-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  flex-wrap: wrap;
}
.b-apply-notice-title {
  font-size: max(14px, 28rpx);
  font-weight: 650;
  line-height: 1.4;
  color: var(--apply-warn-ink);
}
.b-apply-notice-closed .b-apply-notice-title {
  color: var(--care-text);
}
.b-apply-id-tag {
  flex: none;
  flex-shrink: 0;
  padding: 4rpx 12rpx;
  border-radius: 8rpx;
  background: var(--care-card);
  border: 1rpx solid var(--apply-warn-border);
  color: var(--apply-warn-ink);
  font-size: max(11px, 22rpx);
  font-weight: 600;
  line-height: 1.3;
  font-variant-numeric: tabular-nums;
  white-space: nowrap;
}
.b-apply-notice-reason {
  margin-top: 10rpx;
  font-size: max(13px, 26rpx);
  font-weight: 500;
  line-height: 1.55;
  color: #5c3114;
}
.b-apply-notice-desc {
  margin-top: 6rpx;
  font-size: max(12px, 24rpx);
  line-height: 1.55;
  color: #6b5849;
}
.b-apply-notice-closed .b-apply-notice-desc {
  margin-top: 4rpx;
  color: var(--apply-copy);
}
.b-apply-error {
  margin-bottom: 20rpx;
  padding: 18rpx 24rpx;
  border-radius: 14rpx;
  background: var(--apply-err-bg);
  border: 1rpx solid var(--apply-err-border);
  color: var(--apply-err-ink);
  font-size: max(13px, 26rpx);
  font-weight: 500;
  line-height: 1.5;
  overflow-wrap: anywhere;
}
.b-apply-card {
  background: var(--care-card);
  border-radius: 16rpx;
  overflow: hidden;
}
.b-apply-card-head {
  padding: 22rpx var(--apply-px) 16rpx;
  font-size: max(15px, 30rpx);
  font-weight: 650;
  line-height: 1.35;
  color: var(--apply-ink);
}
.b-apply-sep {
  position: relative;
}
.b-apply-sep::after {
  content: '';
  position: absolute;
  inset: auto var(--apply-px) 0;
  height: 1px;
  background: var(--apply-sep);
  transform: scaleY(0.5);
  transform-origin: 0 100%;
  pointer-events: none;
}
.b-apply-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 20rpx;
  min-height: max(48px, 96rpx);
  padding: 0 var(--apply-px);
  transition: background-color 140ms ease-out;
}
.b-apply-row-region {
  padding-top: 8rpx;
  padding-bottom: 8rpx;
}
.b-apply-row-focus {
  background: #fffaf4;
}
.b-apply-row-err {
  background: #fff8f5;
}
.b-apply-label {
  display: inline-flex;
  align-items: center;
  flex: none;
  flex-shrink: 0;
  font-size: max(15px, 30rpx);
  font-weight: 500;
  line-height: 1.4;
  color: var(--care-text);
}
.b-apply-req {
  margin-left: 6rpx;
  color: #c33219;
  font-weight: 600;
}
.b-apply-page .b-apply-input {
  flex: 1;
  min-width: 0;
  height: max(44px, 88rpx);
  text-align: right;
  font-size: max(16px, 30rpx);
  font-weight: 500;
  color: var(--apply-ink);
  caret-color: var(--care-action);
}
.b-apply-block {
  padding: 20rpx var(--apply-px) 22rpx;
  transition: background-color 140ms ease-out;
}
.b-apply-block-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12rpx;
  margin-bottom: 14rpx;
}
.b-apply-sub-hint {
  min-width: 0;
  text-align: right;
  font-size: max(12px, 23rpx);
  line-height: 1.35;
  color: var(--care-muted);
}
.b-apply-sub-hint-warn {
  color: var(--apply-warn-ink);
  font-weight: 500;
}
.b-apply-chips-inline {
  display: flex;
  align-items: center;
  justify-content: flex-end;
  flex-wrap: wrap;
  gap: 12rpx;
  min-width: 0;
}
.b-apply-chips {
  display: flex;
  flex-wrap: wrap;
  gap: 14rpx;
}
.b-apply-page .b-apply-chip {
  min-height: 38px;
  padding: 0 26rpx;
  border: 1px solid #e4e0da;
  border-radius: 10rpx;
  background: var(--care-card);
  color: var(--apply-copy);
  font-size: max(13px, 26rpx);
  font-weight: 450;
  line-height: 1.2;
  white-space: nowrap;
  user-select: none;
  -webkit-user-select: none;
  transition: background-color 140ms ease-out, border-color 140ms ease-out, color 140ms ease-out;
}
.b-apply-page .b-apply-chip:active {
  opacity: 1;
}
.b-apply-page .b-apply-chip.bc-on {
  background: var(--care-tint);
  border-color: #ef9c66;
  color: var(--care-link);
  font-weight: 600;
  box-shadow: none;
}
.b-apply-chip-press {
  background: #f5f2ee;
}
.b-apply-inline-err {
  margin-top: 12rpx;
  font-size: max(12px, 24rpx);
  line-height: 1.45;
  color: var(--apply-err-ink);
}
.b-apply-status-tag {
  flex: none;
  flex-shrink: 0;
  padding: 4rpx 12rpx;
  border-radius: 8rpx;
  background: #f2f1ef;
  color: var(--care-muted);
  font-size: max(11px, 22rpx);
  font-weight: 500;
  line-height: 1.3;
  white-space: nowrap;
}
.b-apply-status-done {
  background: var(--care-tint);
  color: var(--care-link);
}
.b-proof-box {
  display: flex;
  align-items: center;
  gap: 20rpx;
  min-height: 132rpx;
  padding: 20rpx 22rpx;
  border-radius: 14rpx;
  border: 1px dashed #d5cdc4;
  background: #faf9f7;
  user-select: none;
  -webkit-user-select: none;
  transition: background-color 140ms ease-out, border-color 140ms ease-out;
}
.b-proof-box-filled {
  border-style: solid;
  border-color: #efcfb4;
  background: #fffaf5;
}
.b-proof-box-err {
  border-color: #e28d6b;
  background: #fff5f0;
}
.b-proof-plus {
  position: relative;
  flex: none;
  flex-shrink: 0;
  width: 84rpx;
  height: 84rpx;
  border-radius: 12rpx;
  background: var(--care-tint);
  border: 1rpx solid #f1d3b6;
}
.b-proof-plus::before,
.b-proof-plus::after {
  content: '';
  position: absolute;
  left: 50%;
  top: 50%;
  border-radius: 999rpx;
  background: var(--care-action);
  transform: translate(-50%, -50%);
}
.b-proof-plus::before {
  width: 32rpx;
  height: 4rpx;
}
.b-proof-plus::after {
  width: 4rpx;
  height: 32rpx;
}
.b-proof-thumb {
  flex: none;
  flex-shrink: 0;
  width: 96rpx;
  height: 96rpx;
  border-radius: 12rpx;
  background: #f0ece7;
}
.b-proof-fallback {
  display: flex;
  align-items: center;
  justify-content: center;
  border: 1rpx solid #e4c4a8;
  background: var(--care-tint);
}
.b-proof-fallback-text {
  font-size: max(11px, 22rpx);
  color: var(--care-link);
  font-weight: 600;
}
.b-proof-info {
  flex: 1;
  min-width: 0;
  overflow-wrap: anywhere;
}
.b-proof-title {
  font-size: max(14px, 28rpx);
  font-weight: 600;
  line-height: 1.4;
  color: var(--apply-ink);
}
.b-proof-meta {
  margin-top: 4rpx;
  font-size: max(12px, 23rpx);
  line-height: 1.4;
  color: var(--care-muted);
}
.b-proof-go {
  flex: none;
  flex-shrink: 0;
  display: inline-flex;
  align-items: center;
  font-size: max(13px, 26rpx);
  font-weight: 500;
  color: var(--care-link);
  white-space: nowrap;
}
.b-proof-reselect {
  flex: none;
  flex-shrink: 0;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  min-height: 34px;
  padding: 0 20rpx;
  border-radius: 999rpx;
  border: 1px solid #efac7c;
  background: var(--care-card);
  color: var(--care-link);
  font-size: max(12px, 24rpx);
  font-weight: 500;
  white-space: nowrap;
}
.b-apply-date {
  display: inline-flex;
  align-items: center;
  justify-content: flex-end;
  min-height: 44px;
  font-size: max(15px, 30rpx);
  font-weight: 500;
  color: var(--apply-ink);
  font-variant-numeric: tabular-nums;
}
.b-apply-placeholder {
  color: var(--care-muted);
  font-weight: 400;
}
.b-apply-date-err {
  color: var(--apply-err-ink);
  font-weight: 600;
}
.b-apply-date-warn {
  padding: 0 var(--apply-px) 22rpx;
  text-align: right;
  font-size: max(12px, 23rpx);
  line-height: 1.4;
  color: var(--apply-err-ink);
}
.b-apply-arrow::after {
  content: '';
  flex: none;
  flex-shrink: 0;
  width: 11rpx;
  height: 11rpx;
  margin: 0 3rpx 0 12rpx;
  border-top: 3rpx solid #c2bdb6;
  border-right: 3rpx solid #c2bdb6;
  transform: rotate(45deg);
}
.b-proof-go.b-apply-arrow::after {
  border-color: #d98253;
}
.b-agree-card {
  display: flex;
  align-items: flex-start;
  gap: 18rpx;
  min-height: 46px;
  padding: 20rpx var(--apply-px);
  border-radius: 16rpx;
  background: var(--care-card);
  border: 1px solid transparent;
  user-select: none;
  -webkit-user-select: none;
  transition: background-color 140ms ease-out, border-color 140ms ease-out;
}
.b-agree-card-on {
  border-color: #f1d3b6;
}
.b-agree-card-err {
  background: #fff8f5;
  border-color: #e8a286;
}
.b-apply-check {
  display: flex;
  align-items: center;
  justify-content: center;
  flex: none;
  flex-shrink: 0;
  width: 38rpx;
  height: 38rpx;
  margin-top: 2rpx;
  border-radius: 10rpx;
  border: 1.5px solid #c9c2b8;
  background: var(--care-card);
  transition: background-color 140ms ease-out, border-color 140ms ease-out;
}
.b-apply-check-on {
  background: var(--care-action);
  border-color: var(--care-action);
}
.b-apply-check-on::after {
  content: '';
  display: block;
  width: 10rpx;
  height: 18rpx;
  margin-top: -4rpx;
  border: solid #fff;
  border-width: 0 4rpx 4rpx 0;
  transform: rotate(45deg);
}
.b-agree-text {
  flex: 1;
  min-width: 0;
  font-size: max(13px, 27rpx);
  line-height: 1.55;
  color: var(--care-text);
  overflow-wrap: anywhere;
}
.b-apply-footnote {
  padding: 14rpx 12rpx 0;
  font-size: max(12px, 23rpx);
  line-height: 1.5;
  color: var(--care-muted);
}
.b-apply-row-press {
  background: #f5f2ee;
}
.b-apply-dock {
  position: fixed;
  left: 0;
  right: 0;
  bottom: 0;
  z-index: 8;
  padding: 18rpx 30rpx calc(18rpx + constant(safe-area-inset-bottom));
  padding: 18rpx 30rpx calc(18rpx + env(safe-area-inset-bottom, 0px));
  background: var(--care-card);
  border-radius: 28rpx 28rpx 0 0;
  box-shadow: 0 -8rpx 26rpx rgba(78, 44, 18, 0.07);
}
.b-apply-cta {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 44px;
  height: 92rpx;
  border-radius: 999rpx;
  background: linear-gradient(100deg, #f07930 0%, #de5616 100%);
  box-shadow: 0 10rpx 22rpx rgba(222, 86, 22, 0.24);
  color: #fff;
  font-size: max(15px, 32rpx);
  font-weight: 650;
  letter-spacing: 1rpx;
  user-select: none;
  -webkit-user-select: none;
  transition: transform 120ms ease-out, opacity 120ms ease-out;
}
.b-apply-cta-disabled {
  background: #e9e6e1;
  color: #706a62;
  box-shadow: none;
  font-weight: 550;
}
.b-confirm-card {
  border-radius: 16rpx;
  background: #faf9f7;
  overflow: hidden;
}
.b-confirm-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 20rpx;
  min-height: max(46px, 90rpx);
  padding: 14rpx 24rpx;
}
.b-confirm-card .b-apply-sep::after {
  inset: auto 24rpx 0;
}
.b-confirm-key {
  flex: none;
  flex-shrink: 0;
  font-size: max(13px, 27rpx);
  color: var(--care-muted);
}
.b-confirm-val {
  flex: 1;
  min-width: 0;
  text-align: right;
  font-size: max(14px, 28rpx);
  font-weight: 550;
  line-height: 1.45;
  color: var(--apply-ink);
  overflow-wrap: anywhere;
}
.b-confirm-num {
  font-variant-numeric: tabular-nums;
}
.b-confirm-proof {
  display: inline-flex;
  align-items: center;
  justify-content: flex-end;
  gap: 12rpx;
  min-width: 0;
}
.b-confirm-thumb {
  flex: none;
  flex-shrink: 0;
  width: 56rpx;
  height: 56rpx;
  border-radius: 10rpx;
  background: #efeae4;
}
.b-confirm-closed {
  margin-top: 20rpx;
  margin-bottom: 0;
  padding: 16rpx 22rpx;
}
.b-confirm-note {
  padding: 20rpx 6rpx 26rpx;
  font-size: max(12px, 25rpx);
  line-height: 1.55;
  color: var(--care-muted);
}
.b-panel-actions {
  display: flex;
  gap: 18rpx;
  margin-top: 8rpx;
}
.b-panel-cancel {
  flex: none;
  flex-shrink: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  min-width: 188rpx;
  min-height: 44px;
  height: 88rpx;
  padding: 0 28rpx;
  border-radius: 999rpx;
  background: #f2f1ef;
  color: var(--apply-copy);
  font-size: max(15px, 29rpx);
  font-weight: 550;
  white-space: nowrap;
  user-select: none;
  -webkit-user-select: none;
}
.b-panel-confirm {
  flex: 1;
  min-width: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 44px;
  height: 88rpx;
  padding: 0 24rpx;
  border-radius: 999rpx;
  background: linear-gradient(100deg, #f07930 0%, #de5616 100%);
  box-shadow: 0 8rpx 18rpx rgba(222, 86, 22, 0.22);
  color: #fff;
  font-size: max(15px, 30rpx);
  font-weight: 650;
  white-space: nowrap;
  user-select: none;
  -webkit-user-select: none;
  transition: transform 120ms ease-out, opacity 120ms ease-out;
}
.b-panel-confirm.b-apply-cta-disabled {
  background: #e9e6e1;
  color: #706a62;
  box-shadow: none;
  font-weight: 550;
}
@media (max-width: 340px) {
  .b-apply-page {
    --apply-px: 22rpx;
  }
  .b-apply-row {
    gap: 12rpx;
  }
  .b-apply-label {
    font-size: 14px;
  }
  .b-apply-block-head {
    gap: 8rpx;
  }
  .b-apply-sub-hint {
    font-size: 11px;
  }
  .b-apply-page .b-apply-chip {
    padding: 0 20rpx;
    font-size: 13px;
  }
  .b-proof-box {
    gap: 14rpx;
    padding: 16rpx 16rpx;
  }
  .b-proof-plus {
    width: 72rpx;
    height: 72rpx;
  }
  .b-proof-thumb {
    width: 80rpx;
    height: 80rpx;
  }
  .b-proof-reselect {
    padding: 0 14rpx;
    font-size: 12px;
  }
  .b-apply-dock {
    padding-left: 20rpx;
    padding-right: 20rpx;
  }
  .b-panel-actions {
    gap: 12rpx;
  }
  .b-panel-cancel {
    min-width: 148rpx;
    padding: 0 18rpx;
    font-size: 14px;
  }
  .b-panel-confirm {
    font-size: 14px;
  }
}
@media (prefers-reduced-motion: reduce) {
  .b-apply-row,
  .b-apply-block,
  .b-apply-page .b-apply-chip,
  .b-proof-box,
  .b-agree-card,
  .b-apply-check,
  .b-apply-cta,
  .b-panel-confirm {
    transition: none;
  }
  .b-cta-press {
    transform: none;
  }
}

/* 外观 B · B12 申请进度（延续 B10 / B11 温暖商业质感与 orders/detail.vue 状态头部语言） */
.b-progress-page {
  --prog-px: 30rpx;
  --prog-ink: #1f1e1c;
  --prog-copy: #4c453e;
  --prog-sep: #eae7e2;
  --prog-err-border: #efc0a8;
  --prog-err-ink: #a93212;
  background: var(--care-background);
  padding-bottom: calc(56rpx + constant(safe-area-inset-bottom));
  padding-bottom: calc(56rpx + env(safe-area-inset-bottom, 0px));
}
.b-progress-has-dock {
  padding-bottom: calc(172rpx + constant(safe-area-inset-bottom));
  padding-bottom: calc(172rpx + env(safe-area-inset-bottom, 0px));
}
.b-prog-stage {
  padding: 28rpx 32rpx 62rpx;
  background: linear-gradient(180deg, #fff5e6 0%, #fffbf4 76%, var(--care-background) 100%);
}
.b-prog-tone-reject {
  background: linear-gradient(180deg, #fff0ea 0%, #fff7f3 76%, var(--care-background) 100%);
}
.b-prog-tone-binding {
  background: linear-gradient(180deg, #fff6e6 0%, #fffbf3 76%, var(--care-background) 100%);
}
.b-prog-tone-ready {
  background: linear-gradient(180deg, #eef7f2 0%, #f6faf7 76%, var(--care-background) 100%);
}
.b-prog-tone-rest {
  background: linear-gradient(180deg, #ffffff 0%, #faf5ee 76%, var(--care-background) 100%);
}
.b-prog-tone-stopped {
  background: linear-gradient(180deg, #f1f0ee 0%, #f5f4f2 76%, var(--care-background) 100%);
}
.b-prog-head {
  display: flex;
  align-items: flex-start;
  gap: 20rpx;
}
.b-prog-mark {
  position: relative;
  flex: none;
  flex-shrink: 0;
  width: 52rpx;
  height: 52rpx;
  margin-top: 2rpx;
  border-radius: 50%;
  background: #e9832d;
}
.b-prog-mark-pending {
  background: #e8842c;
}
.b-prog-mark-pending::before,
.b-prog-mark-pending::after {
  content: '';
  position: absolute;
  left: 50%;
  top: 50%;
  border-radius: 999rpx;
  background: #fff;
}
.b-prog-mark-pending::before {
  width: 4rpx;
  height: 15rpx;
  transform: translate(-50%, -88%);
}
.b-prog-mark-pending::after {
  width: 12rpx;
  height: 4rpx;
  transform: translate(-18%, -20%);
}
.b-prog-mark-reject {
  background: #c9401a;
}
.b-prog-mark-reject::before,
.b-prog-mark-reject::after {
  content: '';
  position: absolute;
  left: 50%;
  transform: translateX(-50%);
  background: #fff;
  border-radius: 999rpx;
}
.b-prog-mark-reject::before {
  top: 12rpx;
  width: 5rpx;
  height: 17rpx;
}
.b-prog-mark-reject::after {
  bottom: 11rpx;
  width: 6rpx;
  height: 6rpx;
}
.b-prog-mark-binding {
  background: #cf7222;
}
.b-prog-mark-binding::before,
.b-prog-mark-binding::after {
  content: '';
  position: absolute;
  top: 50%;
  width: 16rpx;
  height: 16rpx;
  border: 3.5rpx solid #fff;
  border-radius: 50%;
  box-sizing: border-box;
  transform: translateY(-50%);
}
.b-prog-mark-binding::before {
  left: 11rpx;
}
.b-prog-mark-binding::after {
  right: 11rpx;
}
.b-prog-mark-ready {
  background: #1d7d59;
}
.b-prog-mark-ready::after {
  content: '';
  position: absolute;
  left: 50%;
  top: 50%;
  width: 13rpx;
  height: 22rpx;
  border: solid #fff;
  border-width: 0 4.5rpx 4.5rpx 0;
  transform: translate(-50%, -60%) rotate(45deg);
}
.b-prog-mark-rest {
  background: #a46831;
}
.b-prog-mark-rest::before,
.b-prog-mark-rest::after {
  content: '';
  position: absolute;
  top: 50%;
  width: 5rpx;
  height: 19rpx;
  border-radius: 999rpx;
  background: #fff;
  transform: translateY(-50%);
}
.b-prog-mark-rest::before {
  left: 18rpx;
}
.b-prog-mark-rest::after {
  right: 18rpx;
}
.b-prog-mark-stopped {
  background: #6a655e;
}
.b-prog-mark-stopped::before {
  content: '';
  position: absolute;
  left: 50%;
  top: 50%;
  width: 20rpx;
  height: 4.5rpx;
  border-radius: 999rpx;
  background: #fff;
  transform: translate(-50%, -50%);
}
.b-prog-title-wrap {
  flex: 1;
  min-width: 0;
}
.b-prog-title {
  font-size: max(20px, 40rpx);
  font-weight: 700;
  line-height: 1.28;
  letter-spacing: -0.01em;
  color: var(--prog-ink);
  overflow-wrap: anywhere;
}
.b-prog-why {
  margin-top: 8rpx;
  font-size: max(13px, 26rpx);
  line-height: 1.56;
  color: var(--prog-copy);
  overflow-wrap: anywhere;
}
.b-prog-reason {
  margin-top: 22rpx;
  padding: 20rpx 22rpx;
  border-radius: 14rpx;
  background: var(--care-card);
  border: 1rpx solid var(--prog-err-border);
}
.b-prog-reason-label {
  font-size: max(12px, 24rpx);
  font-weight: 650;
  line-height: 1.35;
  color: var(--prog-err-ink);
}
.b-prog-reason-text {
  margin-top: 8rpx;
  font-size: max(14px, 27rpx);
  font-weight: 500;
  line-height: 1.55;
  color: #4a2515;
  overflow-wrap: anywhere;
}
.b-prog-next {
  display: flex;
  align-items: flex-start;
  gap: 14rpx;
  margin-top: 20rpx;
  padding: 18rpx 20rpx;
  border-radius: 14rpx;
  background: rgba(255, 255, 255, 0.88);
  border: 1rpx solid rgba(112, 86, 62, 0.14);
}
.b-prog-next-tag {
  flex: none;
  flex-shrink: 0;
  margin-top: 2rpx;
  padding: 3rpx 12rpx;
  border-radius: 8rpx;
  font-size: max(11px, 22rpx);
  font-weight: 650;
  line-height: 1.35;
  white-space: nowrap;
}
.b-prog-tag-pending,
.b-prog-tag-binding {
  background: #fdecd8;
  color: #8f4314;
}
.b-prog-tag-reject {
  background: #fde6dc;
  color: #a93212;
}
.b-prog-tag-ready {
  background: #e2f2ea;
  color: #15684b;
}
.b-prog-tag-rest {
  background: #f5ebe0;
  color: #7c491d;
}
.b-prog-tag-stopped {
  background: #e8e5e0;
  color: #4c4741;
}
.b-prog-next-text {
  flex: 1;
  min-width: 0;
  font-size: max(13px, 26rpx);
  line-height: 1.52;
  color: var(--prog-ink);
  overflow-wrap: anywhere;
}
.b-prog-body {
  position: relative;
  z-index: 2;
  margin-top: -30rpx;
  padding: 0 var(--care-gutter) 12rpx;
}
.b-prog-card {
  border-radius: 16rpx;
  background: var(--care-card);
  box-shadow: 0 8rpx 24rpx rgba(78, 44, 18, 0.055);
  overflow: hidden;
}
.b-prog-card-head {
  position: relative;
  padding: 24rpx var(--prog-px) 18rpx;
  font-size: max(15px, 30rpx);
  font-weight: 650;
  line-height: 1.35;
  color: var(--prog-ink);
}
.b-prog-card-head::after {
  content: '';
  position: absolute;
  inset: auto var(--prog-px) 0;
  height: 1px;
  background: var(--prog-sep);
  transform: scaleY(0.5);
  transform-origin: 0 100%;
  pointer-events: none;
}
.b-prog-row {
  position: relative;
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 24rpx;
  min-height: max(48px, 92rpx);
  padding: 24rpx var(--prog-px);
}
.b-prog-row:not(:last-child)::after {
  content: '';
  position: absolute;
  inset: auto var(--prog-px) 0;
  height: 1px;
  background: var(--prog-sep);
  transform: scaleY(0.5);
  transform-origin: 0 100%;
  pointer-events: none;
}
.b-prog-key {
  flex: none;
  flex-shrink: 0;
  font-size: max(14px, 28rpx);
  line-height: 1.48;
  color: var(--care-muted);
  white-space: nowrap;
}
.b-prog-val {
  flex: 1;
  min-width: 0;
  text-align: right;
  font-size: max(14px, 28rpx);
  font-weight: 550;
  line-height: 1.48;
  color: var(--prog-ink);
  overflow-wrap: anywhere;
}
.b-prog-num {
  font-variant-numeric: tabular-nums;
}
.b-prog-picker {
  display: block;
  margin-top: 24rpx;
}
.b-prog-preview {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16rpx;
  min-height: 52px;
  padding: 20rpx 24rpx;
  border-radius: 14rpx;
  border: 1px dashed #d5cdc4;
  background: #faf9f7;
  user-select: none;
  -webkit-user-select: none;
  transition: background-color 140ms ease-out;
}
.b-prog-preview-copy {
  flex: 1;
  min-width: 0;
}
.b-prog-preview-title {
  font-size: max(13px, 25rpx);
  font-weight: 600;
  line-height: 1.4;
  color: var(--prog-copy);
  overflow-wrap: anywhere;
}
.b-prog-preview-desc {
  margin-top: 4rpx;
  font-size: max(11px, 22rpx);
  line-height: 1.45;
  color: #635d56;
  overflow-wrap: anywhere;
}
.b-prog-preview-val {
  flex: none;
  flex-shrink: 0;
  display: inline-flex;
  align-items: center;
  font-size: max(12px, 24rpx);
  font-weight: 600;
  color: var(--care-link);
  white-space: nowrap;
}
.b-prog-dock {
  position: fixed;
  left: 0;
  right: 0;
  bottom: 0;
  z-index: 8;
  padding: 18rpx 30rpx calc(18rpx + constant(safe-area-inset-bottom));
  padding: 18rpx 30rpx calc(18rpx + env(safe-area-inset-bottom, 0px));
  background: var(--care-card);
  border-radius: 28rpx 28rpx 0 0;
  box-shadow: 0 -8rpx 26rpx rgba(78, 44, 18, 0.07);
}
.b-prog-cta {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 44px;
  height: 92rpx;
  border-radius: 999rpx;
  background: linear-gradient(100deg, #f07930 0%, #de5616 100%);
  box-shadow: 0 10rpx 22rpx rgba(222, 86, 22, 0.24);
  color: #fff;
  font-size: max(15px, 32rpx);
  font-weight: 650;
  letter-spacing: 1rpx;
  user-select: none;
  -webkit-user-select: none;
  transition: transform 120ms ease-out, opacity 120ms ease-out;
}
@media (max-width: 340px) {
  .b-progress-page {
    --prog-px: 22rpx;
  }
  .b-prog-stage {
    padding: 22rpx 22rpx 56rpx;
  }
  .b-prog-head {
    gap: 14rpx;
  }
  .b-prog-title {
    font-size: 19px;
  }
  .b-prog-row {
    gap: 14rpx;
    padding: 20rpx var(--prog-px);
  }
  .b-prog-key,
  .b-prog-val {
    font-size: 13.5px;
  }
  .b-prog-preview {
    padding: 18rpx 18rpx;
    gap: 12rpx;
  }
  .b-prog-dock {
    padding-left: 20rpx;
    padding-right: 20rpx;
  }
}
@media (prefers-reduced-motion: reduce) {
  .b-prog-preview,
  .b-prog-cta {
    transition: none;
  }
  .b-cta-press {
    transform: none;
  }
}
.c-join {
  --care-background:#f4f5f9; --care-card:#fff; --care-text:#24262c; --care-copy:#4b525e;
  --care-muted:#69707c; --care-action:#ee752c; --care-tint:#ecfaf8; --care-link:#167774;
  --apply-ink:#212329; --apply-copy:#49505d; --apply-sep:#eaedf0; --care-gutter:32rpx;
  background:#f4f5f9; color:#232429;
}
.c-join .care-header { background:#fff; }
.c-join .verify-items { display:inline-block; }
.c-join .b-apply-body { padding-top:32rpx; }
.c-join .b-apply-card,.c-join .b-agree-card { border-radius:24rpx; }
.c-join .b-apply-card-head { padding-top:30rpx; padding-bottom:23rpx; }
.c-join .b-apply-card-head::before {
  display:inline-block; content:''; width:7rpx; height:27rpx; border-radius:8rpx;
  margin-right:12rpx; background:#ef762e; vertical-align:-2rpx;
}
.c-join .b-apply-chip { min-height:40px; padding:0 20rpx; border-radius:44rpx; border-color:transparent; background:#f4f5f9; }
.c-join .b-apply-chips .b-apply-chip { flex:1; padding:0 4rpx; }
.c-join .b-apply-chip.bc-on { border-color:#51b9ae; }
.c-join .b-apply-input { color:#232429; }
.c-join .b-apply-input,.c-join .b-apply-date { font-size:max(14px,29rpx); }
.c-join .b-proof-box:not(.b-proof-box-err) { border-color:#b9dbd8; background:#f3fbfa; }
.c-join .b-apply-dock { padding-left:50rpx; padding-right:50rpx; box-shadow:none; }
.c-join .b-apply-cta:not(.b-apply-cta-disabled),.c-join .b-panel-confirm:not(.b-apply-cta-disabled) {
  background:#ef752d; box-shadow:none; font-weight:500;
}
/* #endif */
/* #ifndef PEIZHEN_PREVIEW */
.live-join-page {
  overflow-wrap: anywhere;
}
/* #endif */
</style>
