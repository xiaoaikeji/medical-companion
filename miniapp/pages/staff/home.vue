<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifndef PEIZHEN_PREVIEW
import { staffTabBar } from '@/store/appearance.js'
import { ref, watch } from 'vue'
import { onPullDownRefresh } from '@dcloudio/uni-app'
import { careIcons } from '@/config/care-icons.js'
import { useLiveStaffHome } from './live-home.js'

const {
  tabs,
  mineLinks,
  staffLinks,
  phase,
  activeTab,
  canView,
  isResting,
  statusLabel,
  statusSubtext,
  statusTitle,
  statusHint,
  statusAction,
  displayName,
  avatarUrl,
  headerTitle,
  notice,
  noticeTone,
  switchConfirmOpen,
  switchingRole,
  summary,
  invitationBadge,
  invitationState,
  invitations,
  invitationPreview,
  invitationError,
  invitationMoreError,
  invitationLoadingMore,
  hasMoreInvitations,
  appointmentState,
  appointments,
  todayAppointments,
  upcomingAppointments,
  appointmentError,
  appointmentMoreError,
  appointmentLoadingMore,
  hasMoreAppointments,
  selectTab,
  openInvitation,
  openAppointment,
  openMineLink,
  loadMoreInvitations,
  retryMoreInvitations,
  retryInvitations,
  loadMoreAppointments,
  retryMoreAppointments,
  retryAppointments,
  requestSwitchBack,
  cancelSwitchBack,
  confirmSwitchBack,
  handleStatusPrimary,
  handleStatusSecondary,
  refresh,
} = useLiveStaffHome()

const avatarBroken = ref(false)
watch(avatarUrl, () => {
  avatarBroken.value = false
})

const mineIcons = {
  schedule: careIcons.calendar,
  leave: careIcons.clock,
  skills: careIcons.shield,
  income: '/static/care/profile/receipt.svg',
}

onPullDownRefresh(async () => {
  try {
    await refresh()
  } finally {
    if (typeof uni !== 'undefined' && typeof uni.stopPullDownRefresh === 'function') {
      uni.stopPullDownRefresh()
    }
  }
})
// #endif
</script>

<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <view class="care-page" :class="{ 'care-second': secondAppearance, 'care-third': thirdAppearance }">
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="工作台" />
    </view>
    <view class="bc-card">预览模式请从演示入口进入工作台。</view>
  </view>
  <!-- #endif -->

  <!-- #ifndef PEIZHEN_PREVIEW -->
  <page-meta :page-style="switchConfirmOpen ? 'overflow:hidden' : ''" />
  <view
    class="care-page bc care-work live-staff-home"
    :class="{
      'care-second': secondAppearance,
      'care-third': thirdAppearance,
      'care-empty-screen': !canView ||
        (activeTab === 'invitations' && (invitationState !== 'ready' || !invitations.length)) ||
        (activeTab === 'appointments' && (appointmentState !== 'ready' || !appointments.length)),
      'care-safe-end': !canView,
      'mine-deep': activeTab === 'mine' && !secondAppearance && !thirdAppearance,
    }"
  >
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" :title="headerTitle" />
    </view>

    <template v-if="canView">
      <view
        v-if="notice"
        class="notice-banner"
        :class="noticeTone === 'warning' ? 'notice-warning' : 'notice-info'"
        :role="noticeTone === 'warning' ? 'alert' : 'status'"
      >{{ notice }}</view>

      <!-- 工作台 -->
      <template v-if="activeTab === 'work'">
        <view class="staff-hero">
          <view class="hero-top">
            <view class="hero-identity">
              <view class="hero-name-row">
                <text class="hero-name">{{ displayName }}</text>
                <text class="role-pill" :class="{ resting: isResting }">{{ statusLabel }}</text>
              </view>
              <view v-if="statusSubtext" class="hero-sub">{{ statusSubtext }}</view>
            </view>
          </view>
          <view class="summary-grid">
            <view class="summary-cell" aria-role="button" @tap="selectTab('invitations')">
              <text class="summary-num">{{ summary.invCountText }}</text>
              <text class="summary-label">待处理邀请</text>
            </view>
            <view class="summary-cell" aria-role="button" @tap="selectTab('appointments')">
              <text class="summary-num">{{ summary.todayCountText }}</text>
              <text class="summary-label">今日服务</text>
            </view>
            <view class="summary-cell" aria-role="button" @tap="selectTab('appointments')">
              <text class="summary-num">{{ summary.appCountText }}</text>
              <text class="summary-label">当前服务单</text>
            </view>
          </view>
          <view v-if="summary.inServiceText" class="summary-meta">
            <text>服务中 {{ summary.inServiceText }} 笔</text>
            <text v-if="summary.todayDateLabel">{{ summary.todayDateLabel }}</text>
          </view>
        </view>

        <view v-if="summary.footnote" class="summary-footnote">{{ summary.footnote }}</view>

        <view class="bc-card">
          <view class="section-head">
            <view class="bc-title">
              今日安排<text v-if="summary.todayDateLabel" class="section-date">{{ summary.todayDateLabel }}</text>
            </view>
            <view class="section-action" aria-role="button" @tap="selectTab('appointments')">服务订单 ›</view>
          </view>
          <view v-if="appointmentState === 'loading' || appointmentState === 'idle'" class="inline-state" role="status">
            正在读取今日服务…
          </view>
          <view v-else-if="appointmentState === 'error'" class="inline-state">
            <view>{{ appointmentError }}</view>
            <view class="bc-line inline-retry" aria-role="button" @tap="retryAppointments">重新加载</view>
          </view>
          <view v-else-if="!todayAppointments.length" class="inline-state">
            {{ isResting ? '今日暂无已加载的服务安排，休息期间仍可查看原有服务单。' : '当前已加载的服务单中，今日暂无安排。' }}
          </view>
          <template v-else>
            <view
              v-for="row in todayAppointments"
              :key="row.key"
              class="today-row"
              aria-role="button"
              @tap="openAppointment(row)"
            >
              <text class="today-clock">{{ row.startClock }}</text>
              <view class="today-body">
                <view class="today-title-line">
                  <text class="row-title">{{ row.service }}</text>
                  <text class="status-pill" :class="row.statusTone">{{ row.statusLabel }}</text>
                </view>
                <view class="row-sub">{{ row.locationText }}</view>
              </view>
            </view>
          </template>
        </view>

        <view class="bc-card">
          <view class="section-head">
            <view class="bc-title">待处理邀请</view>
            <view class="section-action" aria-role="button" @tap="selectTab('invitations')">查看接单 ›</view>
          </view>
          <view v-if="invitationState === 'loading' || invitationState === 'idle'" class="inline-state" role="status">
            正在读取邀请…
          </view>
          <view v-else-if="invitationState === 'error'" class="inline-state">
            <view>{{ invitationError }}</view>
            <view class="bc-line inline-retry" aria-role="button" @tap="retryInvitations">重新加载</view>
          </view>
          <view v-else-if="!invitationPreview.length" class="inline-state">
            当前暂无待处理邀请
          </view>
          <template v-else>
            <view
              v-for="row in invitationPreview"
              :key="row.key"
              class="today-row"
              aria-role="button"
              @tap="openInvitation(row)"
            >
              <view class="today-body">
                <view class="today-title-line">
                  <text class="row-title">{{ row.service }}</text>
                  <text class="deadline" :class="{ expired: row.expired }">{{ row.deadlineShort }}</text>
                </view>
                <view class="row-sub">{{ row.startText }} · {{ row.locationText }}</view>
              </view>
            </view>
          </template>
        </view>

        <view
          v-if="appointmentState === 'ready' && !todayAppointments.length && upcomingAppointments.length"
          class="bc-card"
        >
          <view class="section-head">
            <view class="bc-title">当前服务单</view>
            <view class="section-action" aria-role="button" @tap="selectTab('appointments')">查看全部 ›</view>
          </view>
          <view
            v-for="row in upcomingAppointments"
            :key="row.key"
            class="today-row"
            aria-role="button"
            @tap="openAppointment(row)"
          >
            <view class="today-body">
              <view class="today-title-line">
                <text class="row-title">{{ row.service }}</text>
                <text class="status-pill" :class="row.statusTone">{{ row.statusLabel }}</text>
              </view>
              <view class="row-sub">{{ row.startText }} · {{ row.locationText }}</view>
            </view>
          </view>
        </view>
      </template>

      <!-- 接单 -->
      <template v-else-if="activeTab === 'invitations'">
        <view v-if="isResting" class="notice-banner notice-warning" role="status">
          休息中 · 暂不接新单，仍可查看当前邀请详情
        </view>

        <custom-page-status
          v-if="invitationState === 'loading' || invitationState === 'idle'"
          fill class="care-empty-panel" theme-class="care-state"
          kind="loading" title="正在加载邀请…"
        />
        <custom-page-status
          v-else-if="invitationState === 'error'"
          fill class="care-empty-panel" theme-class="care-state"
          kind="error" :title="invitationError" primary="重新加载" @primary="retryInvitations"
        />
        <custom-page-status
          v-else-if="!invitations.length"
          fill class="care-empty-panel"
          theme-class="care-state"
          kind="empty" art="invitation"
          title="暂无待处理邀请"
        />
        <template v-else>
          <view
            v-for="row in invitations"
            :key="row.key"
            class="bc-card work-card"
            aria-role="button"
            @tap="openInvitation(row)"
          >
            <view class="work-head">
              <view class="field-title">{{ row.service }}</view>
              <text class="deadline" :class="{ expired: row.expired }">{{ row.deadlineShort }}</text>
            </view>
            <view class="meta">
              <image :src="careIcons.calendar" mode="aspectFit" aria-hidden="true" />
              <text>{{ row.startText }}</text>
            </view>
            <view class="meta">
              <image :src="careIcons.pin" mode="aspectFit" aria-hidden="true" />
              <text>{{ row.locationText }}</text>
            </view>
            <view class="meta">
              <image :src="careIcons.person" mode="aspectFit" aria-hidden="true" />
              <text>{{ row.patient }}</text>
            </view>
            <view class="meta">
              <image :src="careIcons.clock" mode="aspectFit" aria-hidden="true" />
              <text>响应截止 {{ row.deadlineText }}</text>
            </view>
            <view class="work-foot">
              <view class="commission-box">
                <view class="commission-amount">{{ row.commissionAmountText }}</view>
                <view class="commission-note">{{ row.commissionNote }}</view>
              </view>
              <view class="detail-cta">
                <text>查看详情</text>
                <image class="detail-chevron" :src="careIcons.arrow" mode="aspectFit" aria-hidden="true" />
              </view>
            </view>
            <view class="bc-note">订单号 {{ row.number }}</view>
          </view>

          <view class="list-footer">
            <view
              v-if="invitationMoreError"
              class="bc-line load-more-btn"
              aria-role="button"
              @tap="retryMoreInvitations"
            >{{ invitationMoreError }}</view>
            <view v-else-if="invitationLoadingMore" class="inline-state" role="status">正在加载更多邀请…</view>
            <view
              v-else-if="hasMoreInvitations"
              class="bc-line load-more-btn"
              aria-role="button"
              @tap="loadMoreInvitations"
            >加载更多邀请</view>
            <text v-else>已显示全部 {{ invitations.length }} 条邀请</text>
          </view>
        </template>
      </template>

      <!-- 服务订单 -->
      <template v-else-if="activeTab === 'appointments'">
        <view v-if="isResting" class="notice-banner notice-warning" role="status">
          休息中 · 仍可查看与处理已接服务单
        </view>

        <custom-page-status
          v-if="appointmentState === 'loading' || appointmentState === 'idle'"
          fill class="care-empty-panel" theme-class="care-state"
          kind="loading" title="正在加载服务订单…"
        />
        <custom-page-status
          v-else-if="appointmentState === 'error'"
          fill class="care-empty-panel" theme-class="care-state"
          kind="error" :title="appointmentError" primary="重新加载" @primary="retryAppointments"
        />
        <custom-page-status
          v-else-if="!appointments.length"
          fill class="care-empty-panel"
          theme-class="care-state"
          kind="empty" art="calendar"
          title="暂无服务订单"
        />
        <template v-else>
          <view
            v-for="row in appointments"
            :key="row.key"
            class="bc-card work-card"
            aria-role="button"
            @tap="openAppointment(row)"
          >
            <view class="work-head">
              <view class="field-title">{{ row.service }}</view>
              <text class="status-pill" :class="row.statusTone">{{ row.statusLabel }}</text>
            </view>
            <view class="meta">
              <image :src="careIcons.calendar" mode="aspectFit" aria-hidden="true" />
              <text>{{ row.startText }}</text>
            </view>
            <view class="meta">
              <image :src="careIcons.pin" mode="aspectFit" aria-hidden="true" />
              <text>{{ row.locationText }}</text>
            </view>
            <view class="work-foot">
              <text class="order-no">订单号 {{ row.number }}</text>
              <view class="detail-cta">
                <text>查看详情</text>
                <image class="detail-chevron" :src="careIcons.arrow" mode="aspectFit" aria-hidden="true" />
              </view>
            </view>
          </view>

          <view class="list-footer">
            <view
              v-if="appointmentMoreError"
              class="bc-line load-more-btn"
              aria-role="button"
              @tap="retryMoreAppointments"
            >{{ appointmentMoreError }}</view>
            <view v-else-if="appointmentLoadingMore" class="inline-state" role="status">正在加载更多服务订单…</view>
            <view
              v-else-if="hasMoreAppointments"
              class="bc-line load-more-btn"
              aria-role="button"
              @tap="loadMoreAppointments"
            >加载更多服务订单</view>
            <text v-else>已显示全部 {{ appointments.length }} 笔服务单</text>
          </view>
        </template>
      </template>

      <!-- 我的 -->
      <template v-else>
        <view class="staff-hero mine-header">
          <view class="mine-hero">
            <image v-if="thirdAppearance" class="mine-scene" src="/static/care/profile/clinic.svg" mode="aspectFit" aria-hidden="true" />
            <image v-else-if="secondAppearance" class="mine-scene" src="/static/care/profile/dawn.svg" mode="aspectFit" aria-hidden="true" />
            <image v-else class="mine-scene mine-lake" src="/static/care/profile/lake.svg" aria-hidden="true" />
            <view class="mine-avatar">
              <image
                v-if="avatarUrl && !avatarBroken"
                class="mine-avatar-img"
                :src="avatarUrl"
                mode="aspectFill"
                aria-hidden="true"
                @error="avatarBroken = true"
              />
              <view v-else class="bc-default-avatar mine-avatar-img" aria-hidden="true" />
            </view>
            <view class="hero-identity">
              <text class="hero-name">{{ displayName }}</text>
            </view>
          </view>
        </view>

        <view class="bc-card mine-access">
          <view class="mine-state">
            <view class="mine-state-icon" :class="{ resting: isResting }">
              <image
                class="mine-state-image"
                :src="isResting ? '/static/care/profile/time.svg' : '/static/care/profile/done.svg'"
                mode="aspectFit"
                aria-hidden="true"
              />
            </view>
            <view class="mine-state-copy">
              <view class="mine-status">
                <text class="role-pill" :class="{ resting: isResting }">{{ statusLabel }}</text>
              </view>
              <view v-if="statusSubtext" class="hero-sub">{{ statusSubtext }}</view>
            </view>
          </view>
          <view
            class="switch-btn"
            :class="{ 'bc-muted': switchingRole }"
            aria-role="button"
            @tap="requestSwitchBack"
          >
            <view class="switch-face">
              <image class="switch-icon" src="/static/care/profile/swap.svg" mode="aspectFit" aria-hidden="true" />
              <text>{{ switchingRole ? '正在切回用户端…' : '切回用户端' }}</text>
            </view>
          </view>
        </view>

        <view class="bc-card mine-menu">
          <view
            v-for="link in mineLinks"
            :key="link.key"
            class="mine-link"
            aria-role="button"
            @tap="openMineLink(link.url)"
          >
            <image class="mine-icon" :src="mineIcons[link.key]" mode="aspectFit" aria-hidden="true" />
            <text class="mine-label">{{ link.label }}</text>
            <image class="mine-arrow" :src="careIcons.arrow" mode="aspectFit" aria-hidden="true" />
          </view>
        </view>

        <view v-if="staffLinks.length" class="bc-card mine-menu custom-menu">
          <!-- 确认或正在切换身份时遮住点击，不改变布局。 -->
          <view v-if="switchConfirmOpen || switchingRole" class="menu-lock" aria-hidden="true" @tap.stop />
          <view v-for="link in staffLinks" :key="link.id" class="custom-link">
            <custom-page-link :link="link">
              <view class="mine-link">
                <image
                  class="mine-icon"
                  :class="{ original: link.image_url }"
                  :src="link.image_url || (link.link_type === 'contact' ? careIcons.support : link.link_type === 'location' ? careIcons.pin : careIcons.document)"
                  mode="aspectFit"
                  aria-hidden="true"
                />
                <text class="mine-label">{{ link.name }}</text>
                <image v-if="link.link_type !== 'none'" class="mine-arrow" :src="careIcons.arrow" mode="aspectFit" aria-hidden="true" />
              </view>
            </custom-page-link>
          </view>
        </view>
      </template>

      <view class="staff-tabbar" role="tablist">
        <view
          v-for="tab in (staffTabBar || tabs)"
          :key="tab.key"
          class="staff-tabbar-item"
          :class="{ active: activeTab === tab.key }"
          role="tab"
          :aria-selected="activeTab === tab.key"
          :aria-label="tab.label"
          @tap="selectTab(tab.key)"
        >
          <view class="tab-icon-wrap" aria-hidden="true">
            <view class="tab-glyph" :class="'glyph-' + tab.key">
              <template v-if="tab.key === 'work'">
                <view v-for="n in 4" :key="n" class="work-tile" />
              </template>
            </view>
            <text v-if="tab.key === 'invitations' && invitationBadge" class="tab-badge">{{ invitationBadge }}</text>
          </view>
          <text class="tab-text">{{ tab.label }}</text>
        </view>
      </view>

      <custom-panel
        v-if="switchConfirmOpen"
        sensitive
        :second="!!secondAppearance"
        title="确认切回用户端"
        @close="cancelSwitchBack"
      >
        <view class="confirm-body">
          <view class="confirm-copy">切换后返回「我的」，已接订单不受影响。</view>
          <view class="confirm-actions">
            <view class="bc-line confirm-btn" aria-role="button" @tap="cancelSwitchBack">取消</view>
            <view
              class="bc-primary confirm-btn"
              :class="{ 'bc-muted': switchingRole }"
              aria-role="button"
              @tap="confirmSwitchBack"
            >{{ switchingRole ? '正在处理…' : '确认切回用户端' }}</view>
          </view>
        </view>
      </custom-panel>
    </template>

    <custom-page-status
      v-else
      fill class="care-empty-panel" theme-class="care-state"
      :kind="statusAction.kind"
      :title="statusTitle || (phase === 'loading' || phase === 'idle' ? '正在核对身份…' : '暂时无法进入工作台')"
      :description="statusHint"
      :primary="statusAction.primary"
      :secondary="statusAction.secondary"
      @primary="handleStatusPrimary"
      @secondary="handleStatusSecondary"
    />
  </view>
  <!-- #endif -->
</template>

<style scoped lang="scss">
/* #ifndef PEIZHEN_PREVIEW */
@import "./work.scss";
@import "./live-home.scss";
/* #endif */
</style>
