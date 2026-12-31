<script setup>
defineProps({
  profile: { type: Object, required: true },
  summary: { type: Object, required: true },
  skills: { type: Array, default: () => [] },
  projects: { type: Array, default: () => [] },
  projectsHasMore: Boolean,
  loadingMoreProjects: Boolean,
  projectsMoreError: { type: String, default: '' },
  notice: { type: String, default: '' },
  noticeTone: { type: String, default: '' },
  needsReload: Boolean,
  busy: Boolean,
  second: Boolean,
  activeSkill: { type: Object, default: null },
  draftPhoto: { type: String, default: '' },
  draftPhotoBroken: Boolean,
  draftExpiryDate: { type: String, default: '' },
  draftExpiryPreview: { type: String, default: '' },
  draftExpiryPast: Boolean,
  todayKey: { type: String, default: '' },
  skillFormError: { type: String, default: '' },
  skillErrorField: { type: String, default: '' },
  pickingPhoto: Boolean,
  submittingSkill: Boolean,
  pendingProjectConfirm: { type: Object, default: null },
  submittingProject: Boolean,
  busyProjectId: { type: Number, default: null },
})

const emit = defineEmits([
  'reload',
  'load-more-projects',
  'open-skill',
  'close-skill',
  'choose-photo',
  'clear-photo',
  'photo-error',
  'change-expiry',
  'clear-expiry',
  'submit-skill',
  'request-project',
  'cancel-project',
  'confirm-project',
])
</script>

<template>
  <view class="live-skills">
    <view class="ls-hero">
      <view class="ls-hero-top">
        <view class="ls-who">
          <view class="ls-name">{{ profile.nickname }}</view>
          <view v-if="profile.title || profile.yearsText" class="ls-meta">
            <text v-if="profile.title">{{ profile.title }}</text>
            <text v-if="profile.title && profile.yearsText"> · </text>
            <text v-if="profile.yearsText">{{ profile.yearsText }}</text>
          </view>
        </view>
        <view class="ls-hero-side">
          <view class="ls-role-pill" :class="profile.statusTone">
            <text class="ls-role-dot" aria-hidden="true" />
            <text>{{ profile.statusLabel }}</text>
          </view>
          <view
            class="ls-refresh"
            :class="{ disabled: busy }"
            hover-class="ls-press"
            aria-role="button"
            @tap="emit('reload')"
          >刷新</view>
        </view>
      </view>
      <view v-if="profile.tags.length" class="ls-tags">
        <text v-for="(tag, idx) in profile.tags" :key="idx + '-' + tag" class="ls-hero-tag">{{ tag }}</text>
      </view>
      <view v-if="profile.intro" class="ls-intro">{{ profile.intro }}</view>
    </view>

    <view class="bc-card ls-stats">
      <view class="ls-stat">
        <text class="ls-stat-num">{{ summary.effectiveSkills }}<text class="ls-stat-den">/{{ summary.totalSkills }}</text></text>
        <text class="ls-stat-label">已生效</text>
      </view>
      <view class="ls-stat-sep" aria-hidden="true" />
      <view class="ls-stat">
        <text class="ls-stat-num" :class="{ warn: summary.attentionSkills > 0 }">{{ summary.attentionSkills }}</text>
        <text class="ls-stat-label">需关注</text>
      </view>
      <view class="ls-stat-sep" aria-hidden="true" />
      <view class="ls-stat">
        <text class="ls-stat-num">{{ summary.acceptingProjects }}<text class="ls-stat-den">/{{ summary.loadedProjects }}{{ summary.projectsHasMore ? '+' : '' }}</text></text>
        <text class="ls-stat-label">愿接项目</text>
      </view>
    </view>

    <view
      v-if="notice"
      class="bc-alert ls-notice"
      :class="noticeTone"
      :role="noticeTone === 'warning' ? 'alert' : 'status'"
    >
      <view class="ls-notice-text">{{ notice }}</view>
      <view
        v-if="needsReload"
        class="ls-notice-action"
        :class="{ disabled: busy }"
        aria-role="button"
        @tap="emit('reload')"
      >重新加载</view>
    </view>

    <view class="bc-card ls-card">
      <view class="ls-section-head">
        <text class="bc-title ls-title">服务地区</text>
      </view>
      <view class="bc-row ls-info-row">
        <text class="ls-key">主地区</text>
        <text class="bc-val ls-val">{{ profile.mainAreaName }}</text>
      </view>
      <view class="bc-row ls-info-row">
        <text class="ls-key">已核准地区</text>
        <text class="bc-val ls-val">{{ profile.allAreasText }}</text>
      </view>
      <view class="bc-note ls-foot">如需变更服务地区，请联系平台。</view>
    </view>

    <view class="bc-card ls-card">
      <view class="ls-section-head">
        <text class="bc-title ls-title">技能与资质</text>
        <text class="ls-section-sub">{{ skills.length ? skills.length + ' 项记录' : '暂无记录' }}</text>
      </view>

      <view v-if="!skills.length" class="ls-empty">
        <view class="ls-empty-title">暂无技能或资质记录</view>
        <view class="ls-empty-desc">能力登记、核验结果与有效期以平台核实为准。</view>
      </view>

      <view v-else class="ls-list">
        <view v-for="(item, idx) in skills" :key="item.id" class="ls-skill-item" :class="{ first: idx === 0 }">
          <view class="ls-skill-head">
            <view class="ls-skill-title-wrap">
              <text class="ls-item-name">{{ item.name }}</text>
              <text class="ls-kind-tag">{{ item.kindLabel }}</text>
            </view>
            <view
              v-if="item.canSubmit"
              class="ls-action-btn"
              :class="{ primary: !item.effective || item.status === 2 || (item.renewal && item.renewal.status === 'rejected'), disabled: busy || needsReload }"
              hover-class="ls-press"
              aria-role="button"
              @tap="emit('open-skill', item.id)"
            >{{ item.actionLabel }}</view>
          </view>

          <view class="ls-block ls-status-block">
            <view class="ls-block-label">当前状态</view>
            <view class="ls-badges">
              <text class="ls-badge" :class="item.statusTone">{{ item.statusLabel }}</text>
              <text class="ls-badge" :class="item.effectiveTone">{{ item.effectiveLabel }}</text>
              <text v-if="!item.enabled" class="ls-badge muted">能力未启用</text>
            </view>
            <view class="ls-expiry">{{ item.expiresAtText }}</view>
            <view class="ls-note">{{ item.statusNote }}</view>
            <view v-if="item.statusReason" class="ls-reason" role="alert">驳回原因：{{ item.statusReason }}</view>
          </view>

          <view v-if="item.canSubmit && item.requirements" class="ls-block ls-rules-block">
            <view class="ls-block-label">本次提交规则</view>
            <view class="ls-rule-chips">
              <text class="ls-rule-chip">{{ item.requirements.reviewLabel }}</text>
              <text class="ls-rule-chip">{{ item.requirements.proofLabel }}</text>
              <text class="ls-rule-chip">{{ item.requirements.expiryLabel }}</text>
            </view>
          </view>

          <view v-if="item.renewal" class="ls-block ls-renewal-block" :class="item.renewal.tone">
            <view class="ls-block-label">续审进度</view>
            <view class="ls-renewal-title">{{ item.renewal.label }}</view>
            <view v-if="item.renewal.reason" class="ls-reason" role="alert">退回原因：{{ item.renewal.reason }}</view>
            <view class="ls-note">{{ item.renewal.note }}</view>
          </view>
        </view>
      </view>

      <view class="bc-note ls-foot">续证通过并生效后，才会更新原资质。</view>
    </view>

    <view class="bc-card ls-card">
      <view class="ls-section-head">
        <text class="bc-title ls-title">接单项目偏好</text>
        <text class="ls-section-sub">{{ projects.length ? projects.length + ' 项' + (projectsHasMore ? '（有更多）' : '') : '暂无项目' }}</text>
      </view>

      <view v-if="!projects.length" class="ls-empty">
        <view class="ls-empty-title">暂无可查看的项目</view>
        <view class="ls-empty-desc">仅展示平台返回的服务项目与个人接单意愿。</view>
      </view>

      <view v-else class="ls-list">
        <view v-for="(item, idx) in projects" :key="item.id" class="ls-proj-item" :class="{ first: idx === 0 }">
          <view class="ls-proj-main">
            <view class="ls-proj-head">
              <text class="ls-item-name">{{ item.name }}</text>
              <text class="ls-badge" :class="item.stateTone">{{ item.stateLabel }}</text>
              <text v-if="item.blocked" class="ls-badge danger">平台已限制</text>
            </view>
            <view class="ls-proj-pref">
              <text class="ls-pref-key">本人意愿：</text>
              <text class="ls-pref-val" :class="{ on: item.accepting }">{{ item.preferenceLabel }}</text>
            </view>
            <view class="ls-note" :class="{ danger: item.blocked }">{{ item.note }}</view>
          </view>
          <view
            v-if="item.canChange"
            class="ls-proj-btn"
            :class="{ disabled: busy || needsReload }"
            hover-class="ls-press"
            aria-role="button"
            @tap="emit('request-project', item.id)"
          >{{ submittingProject && busyProjectId === item.id ? '保存中…' : item.actionLabel }}</view>
        </view>
      </view>

      <view v-if="projectsMoreError" class="bc-alert warning ls-more-error" role="alert">{{ projectsMoreError }}</view>
      <view v-if="needsReload" class="ls-more-wrap">
        <view
          class="bc-line ls-more-btn"
          :class="{ disabled: busy }"
          aria-role="button"
          @tap="emit('reload')"
        >重新加载项目列表</view>
      </view>
      <view v-else-if="projectsHasMore" class="ls-more-wrap">
        <view
          class="bc-line ls-more-btn"
          :class="{ disabled: busy }"
          aria-role="button"
          @tap="emit('load-more-projects')"
        >{{ loadingMoreProjects ? '正在加载…' : '加载更多项目' }}</view>
      </view>

      <view class="bc-note ls-foot">接单意愿仅表示个人对新单的偏好，不代表项目可售状态，也不会解除平台限制或改变已接订单。</view>
    </view>

    <custom-panel
      v-if="activeSkill"
      sensitive
      :second="second"
      :title="activeSkill.requirements && !activeSkill.requirements.reviewRequired ? '提交技能生效' : activeSkill.actionLabel"
      @close="emit('close-skill')"
    >
      <view class="ls-sheet">
        <view class="ls-sheet-target">
          <view class="ls-sheet-head">
            <text class="ls-item-name">{{ activeSkill.name }}</text>
            <text class="ls-badge" :class="activeSkill.statusTone">{{ activeSkill.statusLabel }}</text>
          </view>
          <view class="ls-expiry">{{ activeSkill.expiresAtText }}</view>
          <view v-if="activeSkill.statusReason" class="ls-reason" role="alert">驳回原因：{{ activeSkill.statusReason }}</view>
          <view v-if="activeSkill.renewal && activeSkill.renewal.reason" class="ls-reason" role="alert">退回原因：{{ activeSkill.renewal.reason }}</view>
          <view v-if="activeSkill.requirements" class="ls-rule-chips ls-sheet-rules">
            <text class="ls-rule-chip">{{ activeSkill.requirements.reviewLabel }}</text>
            <text class="ls-rule-chip">{{ activeSkill.requirements.proofLabel }}</text>
            <text class="ls-rule-chip">{{ activeSkill.requirements.expiryLabel }}</text>
          </view>
        </view>

        <view v-if="skillFormError" class="bc-alert warning ls-sheet-error" role="alert">{{ skillFormError }}</view>

        <view v-if="activeSkill.requirements" class="ls-field">
          <view class="ls-field-head">
            <view class="ls-field-label">
              <text>证明图片</text>
              <text v-if="activeSkill.requirements.proofRequired" class="ls-req">*</text>
              <text v-else class="ls-opt">（选填）</text>
            </view>
            <view class="ls-field-side">
              <text class="ls-field-state" :class="{ done: Boolean(draftPhoto) }">{{ draftPhoto ? '已选择' : '未选择' }}</text>
              <text
                v-if="draftPhoto"
                class="ls-inline-clear"
                :class="{ disabled: submittingSkill || pickingPhoto }"
                aria-role="button"
                @tap="emit('clear-photo')"
              >清除</text>
            </view>
          </view>

          <view
            class="ls-photo-slot"
            :class="{ filled: Boolean(draftPhoto), err: skillErrorField === 'photo' }"
            hover-class="ls-press"
            aria-role="button"
            @tap="emit('choose-photo')"
          >
            <template v-if="draftPhoto">
              <image
                v-if="!draftPhotoBroken"
                class="ls-photo-thumb"
                :src="draftPhoto"
                mode="aspectFill"
                @error="emit('photo-error')"
              />
              <view v-else class="ls-photo-thumb ls-photo-fallback" aria-hidden="true">已选</view>
              <view class="ls-photo-copy">
                <view class="ls-photo-title">{{ draftPhotoBroken ? '预览暂不可用，可重新选择' : '已选择本次待上传图片' }}</view>
                <view class="ls-photo-sub">{{ pickingPhoto ? '正在打开相册…' : '仅在提交时上传，不保存在本地' }}</view>
              </view>
              <text class="ls-photo-act">重选</text>
            </template>
            <template v-else>
              <view class="ls-photo-plus" aria-hidden="true">+</view>
              <view class="ls-photo-copy">
                <view class="ls-photo-title">{{ pickingPhoto ? '正在打开相册…' : '点击选择证明图片' }}</view>
                <view class="ls-photo-sub">仅限本人点击选择，不查看历史证明</view>
              </view>
              <text class="ls-photo-act">选择 ›</text>
            </template>
          </view>
        </view>

        <view v-if="activeSkill.requirements" class="ls-field">
          <view class="ls-field-head">
            <view class="ls-field-label">
              <text>有效期至</text>
              <text v-if="activeSkill.requirements.expiryRequired" class="ls-req">*</text>
              <text v-else class="ls-opt">（选填）</text>
            </view>
            <text
              v-if="draftExpiryDate"
              class="ls-inline-clear"
              :class="{ disabled: submittingSkill }"
              aria-role="button"
              @tap="emit('clear-expiry')"
            >清除日期</text>
          </view>
          <picker
            mode="date"
            :start="todayKey"
            :value="draftExpiryDate || todayKey"
            :disabled="submittingSkill"
            @change="emit('change-expiry', $event.detail.value)"
          >
            <view
              class="ls-date-row"
              :class="{ err: skillErrorField === 'expiry' || draftExpiryPast }"
              aria-role="button"
            >
              <text class="ls-date-val" :class="{ placeholder: !draftExpiryDate, bad: draftExpiryPast }">
                {{ draftExpiryDate || '选择日期（北京时间）' }}
              </text>
              <text class="ls-date-chev">›</text>
            </view>
          </picker>
          <view v-if="draftExpiryPast" class="ls-reason">有效期需不早于今日（北京时间），请重新选择。</view>
          <view v-else-if="draftExpiryPreview" class="ls-expiry-preview">{{ draftExpiryPreview }}</view>
        </view>

        <view class="bc-note ls-sheet-tip">
          <template v-if="activeSkill.requirements && !activeSkill.requirements.reviewRequired">
            该项当前支持免审生效，提交确认后以平台返回状态为准。{{ activeSkill.effective ? '未填新可选材料不会移除原已生效记录。' : '' }}
          </template>
          <template v-else>
            提交后进入平台审核，审核通过并生效前不会替换原有效状态或有效期。不会自动重试提交。
          </template>
        </view>

        <view class="ls-sheet-actions">
          <view
            class="bc-line ls-sheet-cancel"
            :class="{ disabled: submittingSkill }"
            aria-role="button"
            @tap="emit('close-skill')"
          >取消</view>
          <view
            class="bc-primary ls-sheet-submit"
            :class="{ disabled: submittingSkill || pickingPhoto }"
            aria-role="button"
            @tap="emit('submit-skill')"
          >{{ submittingSkill ? '提交中…' : activeSkill.requirements && !activeSkill.requirements.reviewRequired ? '确认提交并生效' : '确认提交审核' }}</view>
        </view>
      </view>
    </custom-panel>

    <custom-panel
      v-if="pendingProjectConfirm"
      sensitive
      :second="second"
      title="确认修改接单意愿"
      @close="emit('cancel-project')"
    >
      <view class="ls-sheet">
        <view class="bc-row ls-confirm-row">
          <text class="ls-key">服务项目</text>
          <text class="bc-val ls-val">{{ pendingProjectConfirm.name }}</text>
        </view>
        <view class="bc-row ls-confirm-row">
          <text class="ls-key">项目状态</text>
          <text class="bc-val ls-val">{{ pendingProjectConfirm.stateLabel }}</text>
        </view>
        <view class="bc-row ls-confirm-row">
          <text class="ls-key">当前意愿</text>
          <text class="bc-val ls-val">{{ pendingProjectConfirm.fromLabel }}</text>
        </view>
        <view class="bc-row ls-confirm-row">
          <text class="ls-key">修改为</text>
          <text class="bc-val ls-val ls-highlight">{{ pendingProjectConfirm.targetLabel }}</text>
        </view>
        <view class="bc-alert warning ls-sheet-tip">
          只影响接新单的意愿，已接订单和平台限制不变。
        </view>
        <view class="ls-sheet-actions">
          <view
            class="bc-line ls-sheet-cancel"
            :class="{ disabled: submittingProject }"
            aria-role="button"
            @tap="emit('cancel-project')"
          >取消</view>
          <view
            class="bc-primary ls-sheet-submit"
            :class="{ disabled: submittingProject }"
            aria-role="button"
            @tap="emit('confirm-project')"
          >{{ submittingProject ? '提交中…' : '确认修改' }}</view>
        </view>
      </view>
    </custom-panel>
  </view>
</template>

<style scoped lang="scss">
.live-skills {
  --ls-ok: #1b6f4a;
  --ls-ok-bg: #edf8f2;
  --ls-warn: #9a4b0b;
  --ls-warn-bg: #fff6e8;
  --ls-danger: #b0301b;
  --ls-danger-bg: #fff2ef;
  --ls-info: #1f5578;
  --ls-info-bg: #eaf4fb;
  --ls-surface: #f7f8f7;
  --ls-muted-bg: #eff1f0;
  color: var(--care-text);
  overflow-wrap: anywhere;
  font-variant-numeric: tabular-nums;
  padding-bottom: calc(32px + env(safe-area-inset-bottom, 0px));
}

.live-skills view {
  box-sizing: border-box;
}

.ls-hero {
  background: var(--care-hero);
  color: #fff;
  padding: 16px var(--care-gutter) 32px;
}

.ls-hero-top {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 12px;
}

.ls-who {
  flex: 1;
  min-width: 0;
}

.ls-name {
  font-size: 19px;
  font-weight: 650;
  line-height: 1.35;
  overflow-wrap: anywhere;
}

.ls-meta {
  margin-top: 4px;
  font-size: 13px;
  line-height: 1.4;
  color: rgba(255, 255, 255, 0.9);
}

.ls-hero-side {
  display: flex;
  flex-direction: column;
  align-items: flex-end;
  gap: 8px;
  flex: none;
}

.ls-role-pill {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  padding: 4px 10px;
  border-radius: 999px;
  font-size: 12px;
  font-weight: 600;
  background: rgba(255, 255, 255, 0.92);
  color: var(--care-text);
}

.ls-role-pill.ok {
  color: var(--ls-ok);
}

.ls-role-pill.muted {
  color: #5c636a;
}

.ls-role-dot {
  width: 6px;
  height: 6px;
  border-radius: 50%;
  background: currentColor;
}

.ls-refresh {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 44px;
  min-width: 56px;
  padding: 0 12px;
  border-radius: var(--care-button-radius, 999px);
  border: 1px solid rgba(255, 255, 255, 0.55);
  background: rgba(0, 0, 0, 0.14);
  color: #fff;
  font-size: 13px;
  font-weight: 500;
}

.ls-tags {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
  margin-top: 10px;
}

.ls-hero-tag {
  padding: 2px 8px;
  border-radius: 6px;
  background: rgba(255, 255, 255, 0.2);
  color: #fff;
  font-size: 12px;
  line-height: 1.4;
}

.ls-intro {
  margin-top: 10px;
  font-size: 13px;
  line-height: 1.55;
  color: rgba(255, 255, 255, 0.92);
}

.ls-stats {
  position: relative;
  display: flex;
  align-items: center;
  margin-top: -18px;
  padding: 14px 8px;
}

.ls-stat {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 4px;
}

.ls-stat-sep {
  width: 1px;
  height: 24px;
  background: var(--care-border);
  flex: none;
}

.ls-stat-num {
  font-size: 19px;
  font-weight: 700;
  line-height: 1.25;
  color: var(--care-text);
}

.ls-stat-num.warn {
  color: var(--care-price);
}

.ls-stat-den {
  font-size: 12px;
  font-weight: 500;
  color: var(--care-muted);
}

.ls-stat-label {
  font-size: 12px;
  color: var(--care-muted);
  text-align: center;
}

.ls-notice {
  margin: var(--care-gutter) var(--care-gutter) 0;
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  justify-content: space-between;
  gap: 8px 12px;
}

.ls-notice.success,
.bc-alert.success {
  background: var(--ls-ok-bg);
  color: var(--ls-ok);
}

.ls-notice.info,
.bc-alert.info {
  background: var(--ls-info-bg);
  color: var(--ls-info);
}

.ls-notice.warning,
.bc-alert.warning {
  background: var(--ls-warn-bg);
  color: var(--ls-warn);
}

.ls-notice-text {
  flex: 1 1 180px;
  min-width: 0;
  line-height: 1.5;
}

.ls-notice-action {
  flex: none;
  display: flex;
  align-items: center;
  min-height: 44px;
  padding: 0 10px;
  font-weight: 600;
  color: inherit;
  text-decoration: underline;
}

.ls-card {
  padding: 15px 14px;
}

.ls-section-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  padding-bottom: 10px;
  border-bottom: 1px solid var(--care-border);
}

.ls-title {
  margin-bottom: 0;
}

.ls-section-sub {
  flex: none;
  font-size: 12px;
  color: var(--care-muted);
}

.ls-info-row {
  align-items: flex-start;
  padding: 10px 0;
}

.ls-key {
  flex: none;
  font-size: 13px;
  color: var(--care-muted);
}

.ls-val {
  color: var(--care-text);
  font-weight: 500;
}

.ls-empty {
  padding: 24px 8px 16px;
  text-align: center;
}

.ls-empty-title {
  font-size: 14px;
  font-weight: 600;
  color: var(--care-text);
}

.ls-empty-desc {
  margin-top: 6px;
  font-size: 12px;
  line-height: 1.55;
  color: var(--care-muted);
}

.ls-skill-item,
.ls-proj-item {
  padding: 14px 0;
  border-top: 1px solid var(--care-border);
}

.ls-skill-item.first,
.ls-proj-item.first {
  border-top: 0;
}

.ls-skill-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  flex-wrap: wrap;
}

.ls-skill-title-wrap {
  flex: 1 1 160px;
  min-width: 0;
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 6px 8px;
}

.ls-item-name {
  font-size: 15px;
  font-weight: 650;
  line-height: 1.4;
  color: var(--care-text);
  overflow-wrap: anywhere;
}

.ls-kind-tag {
  flex: none;
  padding: 2px 7px;
  border-radius: 5px;
  background: var(--ls-muted-bg);
  color: #4f5855;
  font-size: 11px;
  font-weight: 500;
}

.ls-action-btn,
.ls-proj-btn {
  display: flex;
  align-items: center;
  justify-content: center;
  flex: none;
  min-height: 44px;
  padding: 0 14px;
  border-radius: var(--care-button-radius, 999px);
  border: 1px solid var(--care-link);
  background: #fff;
  color: var(--care-link);
  font-size: 13px;
  font-weight: 600;
  white-space: nowrap;
}

.ls-action-btn.primary {
  border-color: transparent;
  background: var(--care-action);
  color: #fff;
}

.ls-block {
  margin-top: 10px;
  padding: 10px 12px;
  border-radius: 10px;
  background: var(--ls-surface);
}

.ls-block-label {
  font-size: 11px;
  font-weight: 600;
  color: var(--care-muted);
  margin-bottom: 6px;
}

.ls-badges,
.ls-rule-chips {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
}

.ls-badge {
  display: inline-block;
  padding: 2px 8px;
  border-radius: 6px;
  font-size: 11px;
  font-weight: 600;
  line-height: 1.4;
  background: var(--ls-muted-bg);
  color: #4f5855;
}

.ls-badge.ok {
  background: var(--ls-ok-bg);
  color: var(--ls-ok);
}

.ls-badge.warn {
  background: var(--ls-warn-bg);
  color: var(--ls-warn);
}

.ls-badge.danger {
  background: var(--ls-danger-bg);
  color: var(--ls-danger);
}

.ls-badge.muted {
  background: var(--ls-muted-bg);
  color: #5b6260;
}

.ls-expiry {
  margin-top: 6px;
  font-size: 12px;
  color: var(--care-text);
  line-height: 1.45;
}

.ls-note {
  margin-top: 4px;
  font-size: 12px;
  line-height: 1.5;
  color: var(--care-muted);
  overflow-wrap: anywhere;
}

.ls-note.danger {
  color: var(--ls-danger);
}

.ls-reason {
  margin-top: 6px;
  padding: 6px 8px;
  border-radius: 6px;
  background: var(--ls-danger-bg);
  color: var(--ls-danger);
  font-size: 12px;
  line-height: 1.5;
  overflow-wrap: anywhere;
}

.ls-rules-block {
  background: var(--ls-info-bg);
}

.ls-rule-chip {
  padding: 2px 8px;
  border-radius: 6px;
  background: rgba(255, 255, 255, 0.85);
  color: var(--ls-info);
  font-size: 11px;
  font-weight: 500;
  line-height: 1.4;
}

.ls-renewal-block.warn {
  background: var(--ls-warn-bg);
}

.ls-renewal-block.danger {
  background: var(--ls-danger-bg);
}

.ls-renewal-block.ok {
  background: var(--ls-ok-bg);
}

.ls-renewal-block.muted {
  background: var(--ls-muted-bg);
}

.ls-renewal-title {
  font-size: 13px;
  font-weight: 600;
  color: var(--care-text);
}

.ls-renewal-block.warn .ls-renewal-title {
  color: var(--ls-warn);
}

.ls-renewal-block.danger .ls-renewal-title {
  color: var(--ls-danger);
}

.ls-renewal-block.ok .ls-renewal-title {
  color: var(--ls-ok);
}

.ls-proj-item {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  flex-wrap: wrap;
}

.ls-proj-main {
  flex: 1 1 160px;
  min-width: 0;
}

.ls-proj-head {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 6px;
}

.ls-proj-pref {
  margin-top: 6px;
  font-size: 13px;
  line-height: 1.4;
}

.ls-pref-key {
  color: var(--care-muted);
}

.ls-pref-val {
  font-weight: 600;
  color: #5b6260;
}

.ls-pref-val.on {
  color: var(--ls-ok);
}

.ls-more-error {
  margin-top: 10px;
}

.ls-more-wrap {
  margin-top: 12px;
}

.ls-more-btn {
  width: 100%;
  min-height: 44px;
}

.ls-foot {
  margin: 12px 0 0;
  padding-top: 10px;
  border-top: 1px solid var(--care-border);
  color: var(--care-muted);
}

.ls-sheet {
  padding: 4px 2px 10px;
}

.ls-sheet-target {
  padding: 12px;
  border-radius: 10px;
  background: var(--ls-surface);
  margin-bottom: 12px;
}

.ls-sheet-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  flex-wrap: wrap;
  gap: 6px 10px;
}

.ls-sheet-rules {
  margin-top: 8px;
}

.ls-sheet-error {
  margin: 0 0 12px;
}

.ls-field {
  margin-bottom: 14px;
}

.ls-field-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  margin-bottom: 6px;
}

.ls-field-label {
  font-size: 14px;
  font-weight: 600;
  color: var(--care-text);
}

.ls-req {
  margin-left: 3px;
  color: var(--ls-danger);
}

.ls-opt {
  margin-left: 4px;
  font-size: 12px;
  font-weight: 400;
  color: var(--care-muted);
}

.ls-field-side {
  display: flex;
  align-items: center;
  gap: 10px;
}

.ls-field-state {
  font-size: 12px;
  color: var(--care-muted);
}

.ls-field-state.done {
  color: var(--ls-ok);
  font-weight: 600;
}

.ls-inline-clear {
  display: inline-flex;
  align-items: center;
  min-height: 44px;
  padding: 0 4px;
  font-size: 12px;
  color: var(--care-link);
  font-weight: 500;
}

.ls-photo-slot {
  display: flex;
  align-items: center;
  gap: 10px;
  min-height: 68px;
  padding: 10px 12px;
  border: 1px dashed var(--care-link);
  border-radius: 10px;
  background: var(--ls-surface);
}

.ls-photo-slot.filled {
  border-style: solid;
}

.ls-photo-slot.err {
  border-color: var(--ls-danger);
  background: var(--ls-danger-bg);
}

.ls-photo-thumb {
  width: 44px;
  height: 44px;
  border-radius: 8px;
  flex: none;
  background: var(--ls-muted-bg);
}

.ls-photo-fallback {
  display: flex;
  align-items: center;
  justify-content: center;
  font-size: 12px;
  color: var(--care-link);
}

.ls-photo-plus {
  width: 40px;
  height: 40px;
  border-radius: 8px;
  flex: none;
  display: flex;
  align-items: center;
  justify-content: center;
  background: rgba(0, 0, 0, 0.05);
  color: var(--care-link);
  font-size: 22px;
  line-height: 1;
}

.ls-photo-copy {
  flex: 1;
  min-width: 0;
}

.ls-photo-title {
  font-size: 14px;
  font-weight: 600;
  color: var(--care-text);
  overflow-wrap: anywhere;
}

.ls-photo-sub {
  margin-top: 2px;
  font-size: 12px;
  color: var(--care-muted);
}

.ls-photo-act {
  flex: none;
  font-size: 13px;
  font-weight: 600;
  color: var(--care-link);
  white-space: nowrap;
}

.ls-date-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  min-height: 48px;
  padding: 0 12px;
  border: 1px solid var(--care-border);
  border-radius: 10px;
  background: var(--ls-surface);
}

.ls-date-row.err {
  border-color: var(--ls-danger);
  background: var(--ls-danger-bg);
}

.ls-date-val {
  font-size: 14px;
  font-weight: 500;
  color: var(--care-text);
}

.ls-date-val.placeholder {
  color: var(--care-muted);
  font-weight: 400;
}

.ls-date-val.bad {
  color: var(--ls-danger);
}

.ls-date-chev {
  color: var(--care-muted);
  font-size: 16px;
}

.ls-expiry-preview {
  margin-top: 6px;
  font-size: 12px;
  color: var(--ls-ok);
}

.ls-confirm-row {
  align-items: flex-start;
  padding: 10px 0;
}

.ls-highlight {
  color: var(--care-price);
  font-weight: 700;
}

.ls-sheet-tip {
  margin: 12px 0;
}

.ls-sheet-actions {
  display: flex;
  align-items: center;
  gap: 10px;
  margin-top: 14px;
}

.ls-sheet-cancel {
  flex: 0 0 96px;
  min-height: 44px;
}

.ls-sheet-submit {
  flex: 1;
  min-width: 0;
  min-height: 44px;
}

.disabled {
  opacity: 0.5;
  pointer-events: none;
}

.ls-press {
  opacity: 0.85;
}

@media (max-width: 340px) {
  .ls-hero {
    padding: 14px 10px 28px;
  }
  .ls-hero-top {
    flex-direction: column;
    align-items: stretch;
  }
  .ls-hero-side {
    flex-direction: row;
    align-items: center;
    justify-content: space-between;
  }
  .ls-stats {
    padding: 12px 4px;
  }
  .ls-proj-item {
    flex-direction: column;
    align-items: stretch;
  }
  .ls-proj-btn,
  .ls-action-btn {
    width: 100%;
  }
  .ls-sheet-actions {
    flex-direction: column-reverse;
    align-items: stretch;
  }
  .ls-sheet-cancel,
  .ls-sheet-submit {
    flex: none;
    width: 100%;
  }
}

@media (prefers-reduced-motion: reduce) {
  .ls-action-btn,
  .ls-proj-btn,
  .ls-refresh {
    transition: none;
  }
}
</style>
