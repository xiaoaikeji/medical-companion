<script setup>
defineOptions({ options: { virtualHost: true, styleIsolation: 'apply-shared' } })

const props = defineProps({
  secondAppearance: Boolean,
  thirdAppearance: Boolean,
  canView: Boolean,
  phase: { type: String, default: 'idle' },
  loading: Boolean,
  blockedReason: { type: String, default: '' },
  statusTitle: { type: String, default: '' },
  statusDescription: { type: String, default: '' },
  canRetry: Boolean,
  busy: Boolean,
  notice: { type: String, default: '' },
  noticeTone: { type: String, default: '' },
  entry: { type: String, default: '' },
  entryView: { type: Object, default: null },
  optionsView: { type: Object, default: null },
  agreementView: { type: Object, default: null },
  loadingAgreement: Boolean,
  agreementError: { type: String, default: '' },
  applicationView: { type: Object, default: null },
  acceptedAgreementView: { type: Object, default: null },
  acceptedAgreementOpen: Boolean,
  loadingAcceptedAgreement: Boolean,
  acceptedAgreementMessage: { type: String, default: '' },
  step: { type: String, default: 'intro' },
  todayKey: { type: String, default: '' },
  applyName: { type: String, default: '' },
  applyPhone: { type: String, default: '' },
  applyAreaId: { type: Number, default: null },
  applyAreaIds: { type: Array, default: () => [] },
  applySubAreas: { type: Array, default: () => [] },
  applySkillIds: { type: Array, default: () => [] },
  selectedApplySkills: { type: Array, default: () => [] },
  applyAgree: Boolean,
  applyFormError: { type: String, default: '' },
  applyErrorField: { type: String, default: '' },
  applyConfirmOpen: Boolean,
  applyConfirmSummary: { type: Object, default: null },
  submittingApply: Boolean,
  resubmitOpen: Boolean,
  resubmitName: { type: String, default: '' },
  resubmitPhone: { type: String, default: '' },
  resubmitChangeArea: Boolean,
  resubmitAreaId: { type: String, default: '' },
  resubmitAreaIdsText: { type: String, default: '' },
  resubmitConfirmed: Boolean,
  resubmitFormError: { type: String, default: '' },
  resubmitConfirmOpen: Boolean,
  resubmitSummary: { type: Object, default: null },
  submittingResubmit: Boolean,
  followupSkill: { type: Object, default: null },
  followupPhoto: { type: String, default: '' },
  followupPhotoBroken: Boolean,
  followupExpiryDate: { type: String, default: '' },
  followupExpiryPast: Boolean,
  followupExpiryPreview: { type: String, default: '' },
  followupError: { type: String, default: '' },
  followupErrorField: { type: String, default: '' },
  submittingSkill: Boolean,
  pickingPhoto: Boolean,
})

const emit = defineEmits([
  'refresh',
  'start-application',
  'back-to-intro',
  'load-agreement',
  'apply-name',
  'apply-phone',
  'select-area',
  'toggle-sub-area',
  'toggle-skill',
  'skill-expiry',
  'clear-skill-expiry',
  'choose-skill-photos',
  'remove-skill-photo',
  'mark-apply-photo-broken',
  'toggle-agree',
  'open-apply-confirm',
  'cancel-apply-confirm',
  'confirm-submit-application',
  'open-accepted-agreement',
  'close-accepted-agreement',
  'open-resubmit',
  'close-resubmit',
  'resubmit-name',
  'resubmit-phone',
  'toggle-resubmit-area',
  'resubmit-area-id',
  'resubmit-area-ids',
  'toggle-resubmit-confirm',
  'open-resubmit-confirm',
  'cancel-resubmit-confirm',
  'confirm-resubmit',
  'open-followup-skill',
  'close-followup-skill',
  'followup-expiry',
  'clear-followup-expiry',
  'clear-followup-photo',
  'mark-followup-photo-broken',
  'choose-followup-photo',
  'submit-followup-skill',
])

const STEPS = [
  { title: '填报资料', desc: '填写本人姓名、联系电话与真实服务范围。' },
  { title: '技能与材料', desc: '按平台开放目录选择技能或资质，并按要求上传证明。' },
  { title: '阅读协议', desc: '查看并显式勾选同意实际服务人员入驻协议。' },
  { title: '等待审核', desc: '如需补充材料，请按审核提示提交。' },
]

function statusKind() {
  if (props.loading || props.phase === 'loading' || props.phase === 'idle') return 'loading'
  if (props.phase === 'guest' || props.phase === 'role_denied' || props.phase === 'blocked') return 'lock'
  return 'error'
}
</script>

<template>
  <view
    class="lj-wrap"
    :class="{
      'care-empty-slot': !canView,
      'lj-first': !secondAppearance && !thirdAppearance,
      'lj-second': secondAppearance,
      'lj-third': thirdAppearance,
    }"
  >
    <custom-page-status
      v-if="!canView"
      fill class="care-empty-panel"
      theme-class="care-state"
      :kind="statusKind()"
      :title="statusTitle || '正在核对入驻状态…'"
      :description="statusDescription"
      :primary="canRetry ? '重新加载' : ''"
      @primary="emit('refresh')"
    />

    <template v-else-if="entryView">
      <view class="lj-hero" :class="'lj-tone-' + entryView.tone">
        <text class="lj-pill" :class="'lj-pill-' + entryView.tone">{{ entryView.badge }}</text>
        <view class="bc-head lj-headline">{{ entryView.title }}</view>
        <view class="lj-hero-summary">{{ entryView.summary }}</view>
      </view>
      <view
        v-if="notice"
        class="bc-alert bc-spaced"
        :class="'lj-notice-' + (noticeTone || 'info')"
        :role="noticeTone === 'warning' ? 'alert' : 'status'"
      >{{ notice }}</view>
      <view class="bc-card">
        <view class="bc-title lj-title">处理说明</view>
        <view class="bc-note lj-body-copy">{{ entryView.next }}</view>
      </view>
      <view class="bc-bar lj-bar">
        <view class="bc-primary bc-grow lj-btn" :class="{ 'bc-muted': busy }" aria-role="button" @tap="emit('refresh')">
          重新查看
        </view>
      </view>
    </template>

    <template v-else-if="entry === 'open' && optionsView && step === 'intro'">
      <view class="lj-hero lj-tone-ready">
        <text class="lj-pill lj-pill-ready">开放申请中</text>
        <view class="bc-head lj-headline">服务人员申请入驻</view>
        <view class="lj-hero-summary">
          当前开放 {{ optionsView.areas.length }} 个服务地区节点、{{ optionsView.skills.length }} 项技能与资质。
        </view>
      </view>
      <view
        v-if="notice"
        class="bc-alert bc-spaced"
        :class="'lj-notice-' + (noticeTone || 'info')"
        :role="noticeTone === 'warning' ? 'alert' : 'status'"
      >{{ notice }}</view>
      <view class="bc-card">
        <view class="bc-title lj-title">入驻流程</view>
        <view v-for="(item, idx) in STEPS" :key="item.title" class="lj-step">
          <text class="lj-step-num lj-num">{{ idx + 1 }}</text>
          <view class="bc-grow">
            <view class="lj-step-title">{{ item.title }}</view>
            <view class="bc-note lj-tight">{{ item.desc }}</view>
          </view>
        </view>
      </view>
      <view class="bc-card">
        <view class="bc-between lj-card-head">
          <view class="bc-title lj-title">当前开放技能与资质</view>
          <text class="lj-meta-tag lj-num">{{ optionsView.skills.length }} 项</text>
        </view>
        <view v-for="skill in optionsView.skills" :key="skill.id" class="lj-option-row">
          <view class="lj-option-head">
            <text class="lj-item-name">{{ skill.name }}</text>
            <text class="lj-kind">{{ skill.kindLabel }}</text>
          </view>
          <view class="lj-chips-sm">
            <text class="lj-rule-chip">{{ skill.requirements.reviewLabel }}</text>
            <text class="lj-rule-chip">{{ skill.requirements.proofLabel }}</text>
            <text class="lj-rule-chip">{{ skill.requirements.expiryLabel }}</text>
          </view>
        </view>
        <view class="bc-note lj-tight">每项技能最多上传 {{ optionsView.maxPhotos }} 张证明照片。</view>
      </view>
      <view class="bc-bar lj-bar">
        <view class="bc-line lj-btn-side" :class="{ 'bc-muted': busy }" aria-role="button" @tap="emit('refresh')">
          刷新状态
        </view>
        <view class="bc-primary bc-grow lj-btn" :class="{ 'bc-muted': busy }" aria-role="button" @tap="emit('start-application')">
          立即申请
        </view>
      </view>
    </template>

    <template v-else-if="entry === 'open' && optionsView && step === 'apply'">
      <view
        v-if="notice"
        class="bc-alert bc-spaced"
        :class="'lj-notice-' + (noticeTone || 'info')"
        :role="noticeTone === 'warning' ? 'alert' : 'status'"
      >{{ notice }}</view>
      <view v-if="applyFormError" class="bc-alert bc-spaced lj-notice-warning" role="alert">
        {{ applyFormError }}
      </view>

      <view class="bc-card">
        <view class="bc-title lj-title">个人资料</view>
        <view class="bc-row lj-field-row" :class="{ 'lj-row-err': applyErrorField === 'name' }">
          <text class="lj-label">姓名 <text class="lj-req">*</text></text>
          <input
            class="lj-input"
            :value="applyName"
            :disabled="submittingApply || pickingPhoto"
            maxlength="100"
            confirm-type="next"
            :cursor-spacing="100"
            placeholder="填写本人真实姓名"
            @input="emit('apply-name', $event.detail.value)"
          />
        </view>
        <view class="bc-row lj-field-row" :class="{ 'lj-row-err': applyErrorField === 'phone' }">
          <text class="lj-label">联系电话 <text class="lj-req">*</text></text>
          <input
            class="lj-input lj-num"
            :value="applyPhone"
            :disabled="submittingApply || pickingPhoto"
            maxlength="30"
            confirm-type="done"
            :cursor-spacing="100"
            placeholder="填写本人联系电话"
            @input="emit('apply-phone', $event.detail.value)"
          />
        </view>
      </view>

      <view class="bc-card" :class="{ 'lj-card-err': applyErrorField === 'area' }">
        <view class="bc-title lj-title">服务范围</view>
        <view class="bc-note lj-tight">请选择主服务地区 <text class="lj-req">*</text>（切换主地区将清空已选下级范围）</view>
        <view class="bc-options">
          <view
            v-for="area in optionsView.areas"
            :key="area.id"
            class="bc-chip lj-chip"
            :class="{ 'bc-on': applyAreaId === area.id, 'bc-muted': busy }"
            aria-role="button"
            :aria-pressed="applyAreaId === area.id"
            @tap="emit('select-area', area.id)"
          >{{ area.pathLabel }}</view>
        </view>
        <template v-if="applyAreaId && applySubAreas.length">
          <view class="bc-rule" />
          <view class="bc-note lj-tight">可兼顾的下级服务范围（选填，可多选）</view>
          <view class="bc-options">
            <view
              v-for="sub in applySubAreas"
              :key="sub.id"
              class="bc-chip lj-chip"
              :class="{ 'bc-on': applyAreaIds.includes(sub.id), 'bc-muted': busy }"
              aria-role="checkbox"
              :aria-checked="applyAreaIds.includes(sub.id)"
              @tap="emit('toggle-sub-area', sub.id)"
            >{{ sub.pathLabel }}</view>
          </view>
        </template>
      </view>

      <view class="bc-card" :class="{ 'lj-card-err': applyErrorField === 'skills' }">
        <view class="bc-between lj-card-head">
          <view class="bc-title lj-title">申请技能与材料 <text class="lj-req">*</text></view>
          <text class="lj-meta-tag lj-num">已选 {{ applySkillIds.length }} 项</text>
        </view>
        <view class="bc-note lj-tight">请选择至少一项技能或资质，并按要求上传证明照片与有效期。</view>
        <view class="bc-options">
          <view
            v-for="skill in optionsView.skills"
            :key="skill.id"
            class="bc-chip lj-chip"
            :class="{ 'bc-on': applySkillIds.includes(skill.id), 'bc-muted': busy }"
            aria-role="checkbox"
            :aria-checked="applySkillIds.includes(skill.id)"
            @tap="emit('toggle-skill', skill.id)"
          >{{ skill.name }}（{{ skill.kindLabel }}）</view>
        </view>

        <view
          v-for="skill in selectedApplySkills"
          :key="'draft-' + skill.id"
          class="lj-skill-box"
          :class="{ 'lj-row-err': applyErrorField === 'skill-' + skill.id }"
        >
          <view class="lj-option-head">
            <text class="lj-item-name">{{ skill.name }}</text>
            <text class="lj-kind">{{ skill.kindLabel }}</text>
          </view>
          <view class="lj-chips-sm">
            <text class="lj-rule-chip">{{ skill.requirements.reviewLabel }}</text>
            <text class="lj-rule-chip">{{ skill.requirements.proofLabel }}</text>
            <text class="lj-rule-chip">{{ skill.requirements.expiryLabel }}</text>
          </view>

          <view class="lj-sub-head">
            <text class="lj-sub-label">证明照片 <text v-if="skill.requirements.proofRequired" class="lj-req">*</text><text v-else class="lj-opt">（选填）</text></text>
            <text class="lj-meta-tag lj-num">{{ skill.filePaths.length }}/{{ optionsView.maxPhotos }} 张</text>
          </view>
          <view v-if="skill.filePaths.length" class="lj-photo-grid">
            <view v-for="(path, pIdx) in skill.filePaths" :key="pIdx + '-' + path" class="lj-photo-item">
              <image
                v-if="!skill.brokenPhotos[pIdx]"
                class="lj-photo-thumb"
                :src="path"
                mode="aspectFill"
                @error="emit('mark-apply-photo-broken', skill.id, pIdx)"
              />
              <view v-else class="lj-photo-thumb lj-photo-fallback">已选</view>
              <view
                class="lj-photo-del"
                :class="{ 'bc-muted': busy }"
                aria-role="button"
                @tap="emit('remove-skill-photo', skill.id, pIdx)"
              >删除</view>
            </view>
          </view>
          <view
            v-if="skill.canAddPhoto"
            class="bc-line lj-inline-btn"
            :class="{ 'bc-muted': busy }"
            aria-role="button"
            @tap="emit('choose-skill-photos', skill.id)"
          >{{ pickingPhoto ? '正在打开相册…' : '添加证明照片（剩余 ' + skill.remainingPhotos + ' 张）' }}</view>

          <view class="lj-sub-head">
            <text class="lj-sub-label">有效期至 <text v-if="skill.requirements.expiryRequired" class="lj-req">*</text><text v-else class="lj-opt">（选填）</text></text>
            <text
              v-if="skill.expiryDate"
              class="lj-clear-link"
              :class="{ 'bc-muted': busy }"
              aria-role="button"
              @tap="emit('clear-skill-expiry', skill.id)"
            >清除</text>
          </view>
          <picker
            mode="date"
            :start="todayKey"
            :value="skill.expiryDate || todayKey"
            :disabled="busy"
            @change="emit('skill-expiry', skill.id, $event.detail.value)"
          >
            <view class="lj-date-row" :class="{ 'lj-date-bad': skill.expiryPast }" aria-role="button">
              <text :class="{ 'lj-placeholder': !skill.expiryDate }">{{ skill.expiryDate || '选择日期（北京时间）' }}</text>
              <text>›</text>
            </view>
          </picker>
          <view v-if="skill.expiryPast" class="lj-err-text">有效期需不早于今日（北京时间），请重新选择。</view>
          <view v-else-if="skill.expiryPreview" class="bc-note lj-tight lj-num">{{ skill.expiryPreview }}</view>
        </view>
      </view>

      <view class="bc-card" :class="{ 'lj-card-err': applyErrorField === 'agree' }">
        <view class="bc-between lj-card-head">
          <view class="bc-title lj-title">服务人员入驻协议 <text class="lj-req">*</text></view>
          <text v-if="agreementView && agreementView.publishedAtText" class="lj-meta-tag lj-num">发布 {{ agreementView.publishedAtText }}</text>
        </view>
        <view v-if="loadingAgreement" class="bc-note">正在读取最新入驻协议…</view>
        <view v-else-if="agreementError" class="lj-agree-err">
          <view class="bc-alert lj-notice-warning" role="alert">{{ agreementError }}</view>
          <view class="bc-line lj-inline-btn" :class="{ 'bc-muted': busy }" aria-role="button" @tap="emit('load-agreement')">
            重新读取协议
          </view>
        </view>
        <template v-else-if="agreementView">
          <scroll-view class="lj-agreement-box" scroll-y :show-scrollbar="true">
            <text class="lj-agreement-body">{{ agreementView.body }}</text>
          </scroll-view>
          <view
            class="lj-agree-check"
            :class="{ 'lj-agree-on': applyAgree, 'bc-muted': busy }"
            aria-role="checkbox"
            :aria-checked="applyAgree"
            @tap="emit('toggle-agree')"
          >
            <view class="lj-box" :class="{ 'lj-box-on': applyAgree }">
              <text v-if="applyAgree" class="lj-tick">✓</text>
            </view>
            <text class="bc-grow lj-agree-label">我已完整阅读并同意上述服务人员入驻协议</text>
          </view>
        </template>
      </view>

      <view class="bc-bar lj-bar">
        <view class="bc-line lj-btn-side" :class="{ 'bc-muted': busy }" aria-role="button" @tap="emit('back-to-intro')">
          返回说明
        </view>
        <view class="bc-primary bc-grow lj-btn" :class="{ 'bc-muted': busy }" aria-role="button" @tap="emit('open-apply-confirm')">
          {{ submittingApply ? '正在提交…' : '确认并提交申请' }}
        </view>
      </view>

      <custom-panel
        v-if="applyConfirmOpen && applyConfirmSummary"
        sensitive
        :second="secondAppearance"
        title="确认提交入驻申请"
        @close="emit('cancel-apply-confirm')"
      >
        <view class="lj-sheet">
          <view class="bc-row lj-sum-row"><text class="lj-label">申请人姓名</text><text class="bc-val">{{ applyConfirmSummary.name }}</text></view>
          <view class="bc-row lj-sum-row"><text class="lj-label">联系电话</text><text class="bc-val lj-num">{{ applyConfirmSummary.phone }}</text></view>
          <view class="bc-row lj-sum-row"><text class="lj-label">主服务地区</text><text class="bc-val">{{ applyConfirmSummary.mainAreaText }}</text></view>
          <view class="bc-row lj-sum-row"><text class="lj-label">下级服务范围</text><text class="bc-val">{{ applyConfirmSummary.subAreasText }}</text></view>
          <view class="bc-row lj-sum-row"><text class="lj-label">入驻协议</text><text class="bc-val">已阅读并同意</text></view>
          <view class="lj-sum-skills">
            <view class="lj-sub-label">申请技能清单</view>
            <view v-for="s in applyConfirmSummary.skills" :key="s.id" class="lj-sum-skill-row">
              <text class="bc-grow">{{ s.name }}</text>
              <text class="lj-num lj-meta-tag">{{ s.photoCount }} 张图 · {{ s.expiryText }}</text>
            </view>
          </view>
          <view class="bc-note lj-tight">提交后如遇网络异常，请先查看申请进度。</view>
          <view class="lj-sheet-actions">
            <view class="bc-line lj-btn-side" aria-role="button" @tap="emit('cancel-apply-confirm')">返回修改</view>
            <view class="bc-primary bc-grow lj-btn" :class="{ 'bc-muted': submittingApply }" aria-role="button" @tap="emit('confirm-submit-application')">
              {{ submittingApply ? '正在提交…' : '确认提交' }}
            </view>
          </view>
        </view>
      </custom-panel>
    </template>

    <template v-else-if="entry === 'existing' && applicationView">
      <view class="lj-hero" :class="'lj-tone-' + applicationView.tone">
        <text class="lj-pill" :class="'lj-pill-' + applicationView.tone">{{ applicationView.badge }}</text>
        <view class="bc-head lj-headline">{{ applicationView.title }}</view>
        <view class="lj-hero-summary">{{ applicationView.summary }}</view>
        <view v-if="applicationView.reason" class="lj-reject-box" role="alert">
          <view class="lj-reject-label">驳回原因</view>
          <view class="lj-reject-text">{{ applicationView.reason }}</view>
        </view>
      </view>

      <view
        v-if="notice"
        class="bc-alert bc-spaced"
        :class="'lj-notice-' + (noticeTone || 'info')"
        :role="noticeTone === 'warning' ? 'alert' : 'status'"
      >{{ notice }}</view>

      <view class="bc-card">
        <view class="bc-title lj-title">申请信息</view>
        <view class="bc-row lj-sum-row">
          <text class="lj-label">当前状态</text>
          <text class="bc-val">{{ applicationView.badge }}</text>
        </view>
        <view class="bc-row lj-sum-row">
          <text class="lj-label">申请时间</text>
          <text class="bc-val lj-num">{{ applicationView.hasOnlineRecord ? applicationView.appliedAtText : '线下建档记录' }}</text>
        </view>
        <template v-if="applicationView.hasDetail">
          <view class="bc-row lj-sum-row">
            <text class="lj-label">主服务地区编号</text>
            <text class="bc-val lj-num">#{{ applicationView.areaId }}</text>
          </view>
          <view v-if="applicationView.areaIds.length" class="bc-row lj-sum-row">
            <text class="lj-label">下级服务范围编号</text>
            <text class="bc-val lj-num">{{ applicationView.areaIds.map(id => '#' + id).join('、') }}</text>
          </view>
        </template>
        <view class="bc-note lj-tight">{{ applicationView.next }}</view>
        <view
          v-if="applicationView.canViewAcceptedAgreement"
          class="bc-line lj-inline-btn"
          :class="{ 'bc-muted': busy }"
          aria-role="button"
          @tap="emit('open-accepted-agreement')"
        >{{ loadingAcceptedAgreement ? '正在读取协议…' : '查看原已签署入驻协议' }}</view>
        <view v-if="acceptedAgreementMessage" class="bc-alert lj-notice-warning lj-spaced-top" role="alert">
          {{ acceptedAgreementMessage }}
        </view>
      </view>

      <view v-if="applicationView.skills.length" class="bc-card">
        <view class="bc-between lj-card-head">
          <view class="bc-title lj-title">技能与资质进度</view>
          <text class="lj-meta-tag lj-num">{{ applicationView.skills.length }} 项</text>
        </view>
        <view v-for="skill in applicationView.skills" :key="skill.id" class="lj-skill-box">
          <view class="lj-option-head">
            <view class="lj-skill-title-wrap">
              <text class="lj-item-name">{{ skill.name }}</text>
              <text class="lj-kind">{{ skill.kindLabel }}</text>
            </view>
            <view
              v-if="skill.canSubmit"
              class="lj-skill-btn"
              :class="{ 'bc-muted': busy || resubmitOpen }"
              aria-role="button"
              @tap="emit('open-followup-skill', skill.id)"
            >{{ skill.actionLabel }}</view>
          </view>
          <view class="lj-chips-sm">
            <text class="lj-badge" :class="'lj-badge-' + skill.statusTone">{{ skill.statusLabel }}</text>
            <text class="lj-badge" :class="'lj-badge-' + skill.effectiveTone">{{ skill.effectiveLabel }}</text>
            <text v-if="!skill.enabled" class="lj-badge lj-badge-muted">能力未启用</text>
          </view>
          <view class="bc-note lj-tight lj-num">{{ skill.expiresAtText }}</view>
          <view class="bc-note lj-tight">{{ skill.statusNote }}</view>
          <view v-if="skill.statusReason" class="lj-err-text" role="alert">驳回原因：{{ skill.statusReason }}</view>
          <view v-if="skill.renewal" class="lj-renewal" :class="'lj-renewal-' + skill.renewal.tone">
            <view class="lj-renewal-title">{{ skill.renewal.label }}</view>
            <view v-if="skill.renewal.reason" class="lj-err-text" role="alert">退回原因：{{ skill.renewal.reason }}</view>
            <view class="bc-note lj-tight">{{ skill.renewal.note }}</view>
          </view>
          <view v-if="skill.requirements" class="lj-chips-sm lj-spaced-top">
            <text class="lj-rule-chip">{{ skill.requirements.reviewLabel }}</text>
            <text class="lj-rule-chip">{{ skill.requirements.proofLabel }}</text>
            <text class="lj-rule-chip">{{ skill.requirements.expiryLabel }}</text>
          </view>
        </view>
      </view>

      <view v-if="applicationView.canResubmit && resubmitOpen" class="bc-card">
        <view class="bc-title lj-title">修改并补交</view>
        <view class="bc-note lj-tight">仅填写需要更正的字段，留空项将沿用原申请内容。</view>
        <view v-if="resubmitFormError" class="bc-alert lj-notice-warning lj-spaced-top" role="alert">
          {{ resubmitFormError }}
        </view>
        <view class="bc-row lj-field-row">
          <text class="lj-label">更正姓名（选填）</text>
          <input
            class="lj-input"
            :value="resubmitName"
            :disabled="submittingResubmit"
            maxlength="100"
            placeholder="留空保持不变"
            @input="emit('resubmit-name', $event.detail.value)"
          />
        </view>
        <view class="bc-row lj-field-row">
          <text class="lj-label">更正电话（选填）</text>
          <input
            class="lj-input lj-num"
            :value="resubmitPhone"
            :disabled="submittingResubmit"
            maxlength="30"
            placeholder="留空保持不变"
            @input="emit('resubmit-phone', $event.detail.value)"
          />
        </view>
        <view
          class="lj-agree-check lj-spaced-top"
          :class="{ 'lj-agree-on': resubmitChangeArea }"
          aria-role="checkbox"
          :aria-checked="resubmitChangeArea"
          @tap="emit('toggle-resubmit-area')"
        >
          <view class="lj-box" :class="{ 'lj-box-on': resubmitChangeArea }">
            <text v-if="resubmitChangeArea" class="lj-tick">✓</text>
          </view>
          <text class="bc-grow lj-agree-label">同时调整服务地区编号（需输入开放地区编号）</text>
        </view>
        <template v-if="resubmitChangeArea">
          <view class="bc-row lj-field-row">
            <text class="lj-label">主地区编号</text>
            <input
              class="lj-input lj-num"
              :value="resubmitAreaId"
              :disabled="submittingResubmit"
              type="number"
              placeholder="正整数编号"
              @input="emit('resubmit-area-id', $event.detail.value)"
            />
          </view>
          <view class="bc-row lj-field-row">
            <text class="lj-label">下级范围编号</text>
            <input
              class="lj-input lj-num"
              :value="resubmitAreaIdsText"
              :disabled="submittingResubmit"
              placeholder="可选，逗号分隔"
              @input="emit('resubmit-area-ids', $event.detail.value)"
            />
          </view>
          <view class="bc-note lj-tight">不清楚地区编号时，请联系平台确认。</view>
        </template>
        <view
          class="lj-agree-check lj-spaced-top"
          :class="{ 'lj-agree-on': resubmitConfirmed }"
          aria-role="checkbox"
          :aria-checked="resubmitConfirmed"
          @tap="emit('toggle-resubmit-confirm')"
        >
          <view class="lj-box" :class="{ 'lj-box-on': resubmitConfirmed }">
            <text v-if="resubmitConfirmed" class="lj-tick">✓</text>
          </view>
          <text class="bc-grow lj-agree-label">我已核对并确认沿原申请重新提交</text>
        </view>
        <view class="lj-sheet-actions">
          <view class="bc-line lj-btn-side" :class="{ 'bc-muted': submittingResubmit }" aria-role="button" @tap="emit('close-resubmit')">
            取消
          </view>
          <view class="bc-primary bc-grow lj-btn" :class="{ 'bc-muted': submittingResubmit }" aria-role="button" @tap="emit('open-resubmit-confirm')">
            预览并重新提交
          </view>
        </view>
      </view>

      <view class="bc-bar lj-bar">
        <view class="bc-line lj-btn-side" :class="{ 'bc-muted': busy }" aria-role="button" @tap="emit('refresh')">
          刷新进度
        </view>
        <view
          v-if="applicationView.canResubmit && !resubmitOpen"
          class="bc-primary bc-grow lj-btn"
          :class="{ 'bc-muted': busy || !!followupSkill }"
          aria-role="button"
          @tap="emit('open-resubmit')"
        >修改并补交</view>
      </view>

      <custom-panel
        v-if="acceptedAgreementOpen && acceptedAgreementView"
        sensitive
        :second="secondAppearance"
        title="原已签署入驻协议"
        @close="emit('close-accepted-agreement')"
      >
        <view class="lj-sheet">
          <view class="bc-row lj-sum-row">
            <text class="lj-label">签署时间</text>
            <text class="bc-val lj-num">{{ acceptedAgreementView.agreedAtText }}</text>
          </view>
          <view class="bc-row lj-sum-row">
            <text class="lj-label">协议发布时间</text>
            <text class="bc-val lj-num">{{ acceptedAgreementView.publishedAtText }}</text>
          </view>
          <scroll-view class="lj-agreement-box lj-spaced-top" scroll-y :show-scrollbar="true">
            <text class="lj-agreement-body">{{ acceptedAgreementView.body }}</text>
          </scroll-view>
          <view class="bc-line lj-inline-btn" aria-role="button" @tap="emit('close-accepted-agreement')">关闭</view>
        </view>
      </custom-panel>

      <custom-panel
        v-if="resubmitConfirmOpen && resubmitSummary"
        sensitive
        :second="secondAppearance"
        title="确认重新提交申请"
        @close="emit('cancel-resubmit-confirm')"
      >
        <view class="lj-sheet">
          <view class="bc-row lj-sum-row"><text class="lj-label">姓名</text><text class="bc-val">{{ resubmitSummary.nameText }}</text></view>
          <view class="bc-row lj-sum-row"><text class="lj-label">联系电话</text><text class="bc-val lj-num">{{ resubmitSummary.phoneText }}</text></view>
          <view class="bc-row lj-sum-row"><text class="lj-label">服务地区</text><text class="bc-val lj-num">{{ resubmitSummary.areaText }}</text></view>
          <view class="bc-note lj-tight">确认后将沿原申请重新进入平台审核，不会自动重试。</view>
          <view class="lj-sheet-actions">
            <view class="bc-line lj-btn-side" aria-role="button" @tap="emit('cancel-resubmit-confirm')">返回修改</view>
            <view class="bc-primary bc-grow lj-btn" :class="{ 'bc-muted': submittingResubmit }" aria-role="button" @tap="emit('confirm-resubmit')">
              {{ submittingResubmit ? '正在提交…' : '确认重新提交' }}
            </view>
          </view>
        </view>
      </custom-panel>

      <custom-panel
        v-if="followupSkill"
        sensitive
        :second="secondAppearance"
        :title="followupSkill.actionLabel || '补充技能材料'"
        @close="emit('close-followup-skill')"
      >
        <view class="lj-sheet">
          <view class="lj-option-head">
            <text class="lj-item-name">{{ followupSkill.name }}</text>
            <text class="lj-badge" :class="'lj-badge-' + followupSkill.statusTone">{{ followupSkill.statusLabel }}</text>
          </view>
          <view v-if="followupSkill.statusReason" class="lj-err-text lj-spaced-top" role="alert">
            驳回原因：{{ followupSkill.statusReason }}
          </view>
          <view v-if="followupSkill.renewal && followupSkill.renewal.reason" class="lj-err-text lj-spaced-top" role="alert">
            退回原因：{{ followupSkill.renewal.reason }}
          </view>
          <view v-if="followupSkill.requirements" class="lj-chips-sm lj-spaced-top">
            <text class="lj-rule-chip">{{ followupSkill.requirements.reviewLabel }}</text>
            <text class="lj-rule-chip">{{ followupSkill.requirements.proofLabel }}</text>
            <text class="lj-rule-chip">{{ followupSkill.requirements.expiryLabel }}</text>
          </view>
          <view v-if="followupError" class="bc-alert lj-notice-warning lj-spaced-top" role="alert">{{ followupError }}</view>

          <template v-if="followupSkill.requirements">
            <view class="lj-sub-head">
              <text class="lj-sub-label">证明照片 <text v-if="followupSkill.requirements.proofRequired" class="lj-req">*</text><text v-else class="lj-opt">（选填）</text></text>
              <text
                v-if="followupPhoto"
                class="lj-clear-link"
                :class="{ 'bc-muted': busy }"
                aria-role="button"
                @tap="emit('clear-followup-photo')"
              >清除</text>
            </view>
            <view
              class="lj-photo-single"
              :class="{ 'lj-row-err': followupErrorField === 'photo' }"
              aria-role="button"
              @tap="emit('choose-followup-photo')"
            >
              <template v-if="followupPhoto">
                <image
                  v-if="!followupPhotoBroken"
                  class="lj-photo-thumb"
                  :src="followupPhoto"
                  mode="aspectFill"
                  @error="emit('mark-followup-photo-broken')"
                />
                <view v-else class="lj-photo-thumb lj-photo-fallback">已选</view>
                <text class="bc-grow lj-agree-label">{{ followupPhotoBroken ? '预览失败，可重选' : '已选择本次证明照片' }}</text>
                <text class="lj-clear-link">重选</text>
              </template>
              <template v-else>
                <text class="bc-grow lj-placeholder">{{ pickingPhoto ? '正在打开相册…' : '点击选择证明照片' }}</text>
                <text class="lj-clear-link">选择 ›</text>
              </template>
            </view>

            <view class="lj-sub-head">
              <text class="lj-sub-label">有效期至 <text v-if="followupSkill.requirements.expiryRequired" class="lj-req">*</text><text v-else class="lj-opt">（选填）</text></text>
              <text
                v-if="followupExpiryDate"
                class="lj-clear-link"
                :class="{ 'bc-muted': busy }"
                aria-role="button"
                @tap="emit('clear-followup-expiry')"
              >清除</text>
            </view>
            <picker
              mode="date"
              :start="todayKey"
              :value="followupExpiryDate || todayKey"
              :disabled="busy"
              @change="emit('followup-expiry', $event.detail.value)"
            >
              <view class="lj-date-row" :class="{ 'lj-date-bad': followupExpiryPast || followupErrorField === 'expiry' }" aria-role="button">
                <text :class="{ 'lj-placeholder': !followupExpiryDate }">{{ followupExpiryDate || '选择日期（北京时间）' }}</text>
                <text>›</text>
              </view>
            </picker>
            <view v-if="followupExpiryPast" class="lj-err-text">有效期需不早于今日（北京时间），请重新选择。</view>
            <view v-else-if="followupExpiryPreview" class="bc-note lj-tight lj-num">{{ followupExpiryPreview }}</view>
          </template>

          <view class="lj-sheet-actions">
            <view class="bc-line lj-btn-side" :class="{ 'bc-muted': submittingSkill || pickingPhoto }" aria-role="button" @tap="emit('close-followup-skill')">
              取消
            </view>
            <view class="bc-primary bc-grow lj-btn" :class="{ 'bc-muted': busy }" aria-role="button" @tap="emit('submit-followup-skill')">
              {{ submittingSkill ? '正在提交…' : '确认提交' }}
            </view>
          </view>
        </view>
      </custom-panel>
    </template>
  </view>
</template>

<style scoped>
.lj-wrap.care-empty-slot { padding-bottom:0; }
.lj-wrap {
  padding-bottom: calc(96px + env(safe-area-inset-bottom));
  overflow-wrap: anywhere;
}
.lj-num {
  font-variant-numeric: tabular-nums;
}
.lj-hero {
  padding: 18px var(--care-gutter);
  background: var(--care-hero);
  color: #fff;
}
.lj-second .lj-hero {
  background: linear-gradient(115deg, #ffeed7, #fff8ee);
  color: var(--care-text);
}
.lj-third .lj-hero {
  margin: var(--care-gutter) var(--care-gutter) 0;
  border-radius: var(--care-radius);
  background: linear-gradient(125deg, #d9f5f2, #f0fcfa);
  color: var(--care-text);
}
.lj-pill {
  display: inline-block;
  padding: 3px 10px;
  border-radius: 999px;
  font-size: 12px;
  font-weight: 600;
  background: rgba(255, 255, 255, 0.22);
  color: #fff;
}
.lj-second .lj-pill,
.lj-third .lj-pill {
  background: var(--care-tint);
  color: var(--care-link);
}
.lj-second .lj-pill-reject,
.lj-third .lj-pill-reject {
  background: #fcebe8;
  color: #b23b2a;
}
.lj-second .lj-pill-warning,
.lj-third .lj-pill-warning,
.lj-second .lj-pill-pending,
.lj-third .lj-pill-pending {
  background: #fff3df;
  color: #8a5216;
}
.lj-second .lj-pill-stopped,
.lj-third .lj-pill-stopped,
.lj-second .lj-pill-muted,
.lj-third .lj-pill-muted {
  background: #eceef0;
  color: #4f5860;
}
.lj-headline {
  margin-top: 8px;
  font-size: 19px;
  line-height: 1.4;
}
.lj-hero-summary {
  margin-top: 6px;
  font-size: 13px;
  line-height: 1.55;
  color: rgba(255, 255, 255, 0.92);
}
.lj-second .lj-hero-summary,
.lj-third .lj-hero-summary {
  color: var(--care-muted);
}
.lj-reject-box {
  margin-top: 12px;
  padding: 10px 12px;
  border-radius: 10px;
  background: #fff5f2;
  color: #8f2a19;
}
.lj-reject-label {
  font-size: 12px;
  font-weight: 650;
}
.lj-reject-text {
  margin-top: 4px;
  font-size: 13px;
  line-height: 1.55;
}
.lj-card-head {
  align-items: center;
  margin-bottom: 8px;
  flex-wrap: wrap;
}
.lj-title {
  margin-bottom: 0;
}
.lj-tight {
  margin: 4px 0 0;
  line-height: 1.5;
}
.lj-body-copy {
  margin: 10px 0 0;
  font-size: 13px;
  color: var(--care-text);
}
.lj-spaced-top {
  margin-top: 10px;
}
.lj-notice-success {
  background: #e7f6ed;
  color: #19684d;
}
.lj-notice-info {
  background: #eaf4fb;
  color: #1f5578;
}
.lj-notice-warning {
  background: #fff4e6;
  color: #85400d;
}
.lj-step {
  display: flex;
  align-items: flex-start;
  gap: 10px;
  margin-top: 12px;
}
.lj-step-num {
  flex: none;
  width: 22px;
  height: 22px;
  border-radius: 50%;
  background: var(--care-tint, #e5f4ec);
  color: var(--care-link);
  font-size: 12px;
  font-weight: 700;
  display: flex;
  align-items: center;
  justify-content: center;
  margin-top: 1px;
}
.lj-step-title {
  font-size: 14px;
  font-weight: 600;
  color: var(--care-text);
}
.lj-option-row {
  padding: 10px 0;
  border-top: 1px solid var(--care-border);
}
.lj-option-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  flex-wrap: wrap;
}
.lj-skill-title-wrap {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 6px;
  min-width: 0;
}
.lj-item-name {
  font-size: 14px;
  font-weight: 650;
  color: var(--care-text);
}
.lj-kind,
.lj-meta-tag {
  font-size: 11px;
  color: var(--care-muted);
  white-space: nowrap;
}
.lj-kind {
  padding: 1px 6px;
  border-radius: 4px;
  background: #f2f4f3;
}
.lj-chips-sm {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
  margin-top: 6px;
}
.lj-rule-chip {
  font-size: 11px;
  padding: 2px 7px;
  border-radius: 5px;
  background: #f4f6f5;
  color: var(--care-muted);
}
.lj-badge {
  display: inline-block;
  padding: 2px 8px;
  border-radius: 6px;
  font-size: 11px;
  font-weight: 600;
}
.lj-badge-ok {
  background: #e7f6ed;
  color: #19684d;
}
.lj-badge-warn {
  background: #fff3df;
  color: #8a5216;
}
.lj-badge-danger {
  background: #fcebe8;
  color: #b23b2a;
}
.lj-badge-muted {
  background: #f1f3f2;
  color: #5a6360;
}
.lj-field-row {
  gap: 10px;
}
.lj-sum-row {
  align-items: flex-start;
  gap: 10px;
}
.lj-label {
  flex: none;
  font-size: 13px;
  color: var(--care-muted);
  white-space: nowrap;
}
.lj-req {
  color: #b93822;
}
.lj-opt {
  color: var(--care-muted);
  font-weight: 400;
}
.lj-input {
  flex: 1;
  min-width: 0;
  min-height: 44px;
  text-align: right;
  font-size: 15px;
  color: var(--care-text);
}
.lj-chip {
  min-height: 44px;
  padding: 8px 12px;
}
.lj-card-err {
  border: 1px solid #e6a895;
}
.lj-row-err {
  background: #fff6f3;
}
.lj-skill-box {
  margin-top: 12px;
  padding: 12px;
  border-radius: 10px;
  border: 1px solid var(--care-border);
  background: #fafcfb;
}
.lj-second .lj-skill-box {
  background: #fffaf4;
}
.lj-third .lj-skill-box {
  background: #f7fafb;
}
.lj-skill-btn {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 44px;
  padding: 0 12px;
  border-radius: var(--care-button-radius, 999px);
  border: 1px solid var(--care-link);
  color: var(--care-link);
  background: #fff;
  font-size: 13px;
  font-weight: 600;
  white-space: nowrap;
}
.lj-sub-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  margin-top: 10px;
  margin-bottom: 6px;
}
.lj-sub-label {
  font-size: 13px;
  font-weight: 600;
  color: var(--care-text);
}
.lj-clear-link {
  display: inline-flex;
  align-items: center;
  min-height: 44px;
  padding: 0 4px;
  font-size: 13px;
  color: var(--care-link);
  white-space: nowrap;
}
.lj-photo-grid {
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
  margin-bottom: 8px;
}
.lj-photo-item {
  width: 76px;
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 4px;
}
.lj-photo-thumb {
  width: 76px;
  height: 76px;
  border-radius: 8px;
  background: #eef1f0;
  flex: none;
}
.lj-photo-fallback {
  display: flex;
  align-items: center;
  justify-content: center;
  font-size: 12px;
  color: var(--care-muted);
}
.lj-photo-del {
  min-height: 32px;
  line-height: 32px;
  padding: 0 8px;
  font-size: 12px;
  color: #b23b2a;
}
.lj-photo-single {
  display: flex;
  align-items: center;
  gap: 10px;
  min-height: 56px;
  padding: 8px 12px;
  border-radius: 10px;
  border: 1px dashed var(--care-border);
  background: #fff;
}
.lj-date-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  min-height: 44px;
  padding: 0 12px;
  border-radius: 10px;
  border: 1px solid var(--care-border);
  background: #fff;
  font-size: 14px;
  color: var(--care-text);
}
.lj-date-bad {
  border-color: #d97762;
  color: #a93212;
}
.lj-placeholder {
  color: var(--care-muted);
}
.lj-err-text {
  margin-top: 6px;
  font-size: 12px;
  line-height: 1.5;
  color: #a93212;
}
.lj-renewal {
  margin-top: 8px;
  padding: 8px 10px;
  border-radius: 8px;
  background: #f3f6f5;
}
.lj-renewal-warn {
  background: #fff6e8;
}
.lj-renewal-danger {
  background: #fff2ef;
}
.lj-renewal-title {
  font-size: 12px;
  font-weight: 600;
  color: var(--care-text);
}
.lj-agreement-box {
  max-height: 240px;
  padding: 10px 12px;
  border-radius: 10px;
  border: 1px solid var(--care-border);
  background: #f8faf9;
  box-sizing: border-box;
}
.lj-agreement-body {
  font-size: 13px;
  line-height: 1.65;
  color: var(--care-text);
  white-space: pre-wrap;
  overflow-wrap: anywhere;
}
.lj-agree-check {
  display: flex;
  align-items: flex-start;
  gap: 10px;
  min-height: 44px;
  margin-top: 10px;
  padding: 10px;
  border-radius: 10px;
  border: 1px solid var(--care-border);
  background: #fff;
}
.lj-agree-on {
  border-color: var(--care-link);
}
.lj-box {
  flex: none;
  width: 20px;
  height: 20px;
  margin-top: 1px;
  border-radius: 5px;
  border: 1px solid #8fa19a;
  display: flex;
  align-items: center;
  justify-content: center;
  background: #fff;
}
.lj-box-on {
  border-color: var(--care-link);
  background: var(--care-link);
  color: #fff;
}
.lj-tick {
  font-size: 13px;
  font-weight: 700;
  line-height: 1;
}
.lj-agree-label {
  font-size: 13px;
  line-height: 1.5;
  color: var(--care-text);
}
.lj-inline-btn {
  width: 100%;
  margin-top: 10px;
  min-height: 44px;
}
.lj-bar {
  gap: 10px;
}
.lj-btn,
.lj-btn-side {
  min-height: 44px;
  white-space: nowrap;
}
.lj-btn-side {
  min-width: 92px;
  padding: 0 14px;
}
.lj-sheet {
  padding-bottom: 6px;
}
.lj-sum-skills {
  padding: 10px 0;
  border-bottom: 1px solid var(--care-border);
}
.lj-sum-skill-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  margin-top: 6px;
  font-size: 13px;
}
.lj-sheet-actions {
  display: flex;
  gap: 10px;
  margin-top: 14px;
}
@media (max-width: 340px) {
  .lj-hero {
    padding: 14px 12px;
  }
  .lj-headline {
    font-size: 17px;
  }
  .lj-bar {
    gap: 8px;
  }
  .lj-btn-side {
    min-width: 78px;
    padding: 0 10px;
    font-size: 13px;
  }
  .lj-btn {
    padding: 0 12px;
    font-size: 13px;
  }
  .lj-field-row {
    flex-wrap: wrap;
  }
  .lj-input {
    text-align: left;
  }
}
@media (prefers-reduced-motion: reduce) {
  .lj-btn,
  .lj-btn-side,
  .lj-input {
    transition: none;
    animation: none;
  }
}
</style>
