<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
const privacyNote = '仅自己可见，已提交的订单保留原资料'
// #ifdef PEIZHEN_PREVIEW
import FamilyThird from './components/family_third.vue'
import { computed, ref } from 'vue'
import { onLoad, onShow } from '@dcloudio/uni-app'
import { privatePage, user, go, selection, back, toast } from '@/store/local.js'
import { familyHint } from '@/utils/family.js'

const valid = privatePage()
const limit = 10
const canAdd = true
const pick = ref('')
const people = computed(() => user.value?.family || [])
const familyRows = computed(() => thirdAppearance.value && valid.value ? people.value.map(person => ({
  id: person.id, name: person.name, hint: familyHint(person, people.value), docs: docSummary(person),
})) : [])
const listTitle = computed(() => pick.value ? '选择服务对象' : '家庭档案')
const listNote = computed(() => pick.value ? '本次请选择一位服务对象' : privacyNote)
let choosing = false

onLoad((q) => {
  pick.value = q?.pick || ''
})
onShow(() => {
  choosing = false
})

function choose(id) {
  if (!valid.value || choosing) return
  if (!user.value?.family?.some((p) => p.id === id)) return toast('档案已失效')
  if (!pick.value) return go('family/edit', { id })
  if (selection.key !== pick.value) return toast('预约已失效')
  choosing = true
  selection.patientId = id
  back()
}

function openDocs(id) {
  if (!valid.value) return
  if (!user.value?.family?.some((p) => p.id === id)) return toast('档案已失效')
  go('family/documents', { id })
}

function openAdd() {
  if (!valid.value) return
  if (pick.value && selection.key !== pick.value) return toast('预约已失效')
  if (secondAppearance.value && user.value.family.length >= 10) {
    return toast('最多保存10份档案，请先管理已有档案')
  }
  go('family/edit', { pick: pick.value })
}

function personSub(p) {
  const hint = familyHint(p, user.value.family)
  if (p.relation !== '本人') return hint
  if (hint === '本人') return ''
  return hint.startsWith('本人 · ') ? hint.slice(5) : hint
}

function docSummary(p) {
  const count = Number(Boolean(p.documents?.identity)) + Number(Boolean(p.documents?.medical))
  return count ? `已保存 ${count} 项` : '查看或补充'
}
const openEdit = choose
// #endif
// #ifndef PEIZHEN_PREVIEW
import { useFamilyDirectory } from './directory.js'
import { familyHint } from '@/utils/family-hint.js'

const { valid, people, limit, canAdd, restriction, openAdd, openEdit, openDocs, status, failed, reload } = useFamilyDirectory()
const listTitle = '家庭档案'
const listNote = privacyNote
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <view v-if="valid && thirdAppearance" class="care-page care-third bc">
    <view class="care-header"><custom-page-header back :title="listTitle" /></view>
    <view class="bc-between directory-title">
      <text class="bc-grow">{{ listNote }}</text><text>{{ people.length }}/{{ limit }}</text>
    </view>
    <family-third v-if="familyRows.length" :rows="familyRows" :pick="!!pick" @visit="choose" @docs="openDocs" />
    <custom-page-status v-else compact theme-class="care-state" kind="empty" art="family" title="暂无家庭档案"
      description="只填写姓名即可创建档案" />
    <view v-if="people.length >= limit" class="bc-alert bc-spaced">已达 {{ limit }} 份上限，请先管理已有档案</view>
    <view v-else class="bc-bar"><view class="bc-primary bc-grow add" @tap="openAdd">＋ 新建档案</view></view>
  </view>
  <view v-else-if="valid && secondAppearance" class="care-page care-second bc b-family">
    <view class="care-header">
      <custom-page-header back :title="pick ? '选择服务对象' : '家庭档案'" />
    </view>

    <view class="bc-between b-status">
      <text class="b-status-text">{{ pick ? '请选择本次服务对象' : '仅本人账号可见 · 旧订单保留原资料' }}</text>
      <text class="b-quota" :class="{ 'b-quota-full': user.family.length >= 10 }">{{ user.family.length }}/10</text>
    </view>
    <view v-if="user.family.length >= 10" class="b-limit-note">已达 10 份上限，请先管理已有档案</view>

    <view v-if="user.family.length" class="b-sheet">
      <view
        v-for="(p, idx) in user.family"
        :key="p.id"
        class="b-item"
        :class="{ 'b-sep': idx < user.family.length - 1 }"
      >
        <view
          class="b-main choose"
          hover-class="b-row-press"
          :hover-start-time="0"
          :hover-stay-time="120"
          aria-role="button"
          @tap="choose(p.id)"
        >
          <view class="bc-default-avatar b-avatar" aria-hidden="true" />
          <view class="bc-grow b-info">
            <view class="b-name-line">
              <text class="b-name">{{ p.name }}</text>
              <text v-if="p.relation === '本人'" class="b-self-tag bc-nowrap">本人</text>
            </view>
            <view v-if="personSub(p)" class="b-sub">{{ personSub(p) }}</view>
          </view>
          <view class="b-action">
            <text v-if="pick" class="b-pick-btn bc-nowrap">选择</text>
            <view v-else class="bc-link bc-nowrap b-edit-link b-arrow">编辑</view>
          </view>
        </view>
        <view
          class="bc-between b-docs b-docs-sep docs"
          hover-class="b-row-press"
          :hover-start-time="0"
          :hover-stay-time="120"
          aria-role="button"
          @tap.stop="openDocs(p.id)"
        >
          <text class="b-docs-label bc-nowrap">证件管理</text>
          <view class="b-docs-val b-arrow bc-nowrap" :class="{ 'b-docs-saved': docSummary(p) !== '查看或补充' }">
            {{ docSummary(p) }}
          </view>
        </view>
      </view>
    </view>

    <view v-else class="b-empty">
      <view class="bc-default-avatar b-avatar b-empty-icon" aria-hidden="true" />
      <view class="b-empty-title">暂无家庭档案</view>
      <view class="bc-note b-empty-desc">只填写姓名即可创建档案，方便预约时快速选用</view>
      <view
        class="bc-primary add b-cta b-empty-cta"
        hover-class="b-cta-press"
        :hover-start-time="0"
        :hover-stay-time="120"
        aria-role="button"
        @tap="openAdd"
      >＋ 新增服务对象</view>
    </view>

    <view v-if="user.family.length" class="bc-bar b-footer">
      <view
        class="bc-primary bc-grow add b-cta"
        :class="{ 'b-cta-idle': user.family.length >= 10 }"
        :hover-class="user.family.length >= 10 ? 'none' : 'b-cta-press'"
        :hover-start-time="0"
        :hover-stay-time="120"
        aria-role="button"
        @tap="openAdd"
      >{{ user.family.length >= 10 ? '已达 10 份上限' : '＋ 新增服务对象' }}</view>
    </view>
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <view v-if="!valid" class="care-page bc care-empty-screen care-safe-end" :class="{ 'care-second': secondAppearance, 'care-third': thirdAppearance }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="家庭档案" /></view>
    <custom-page-status fill class="care-empty-panel" theme-class="care-state" :title="status"
      :kind="failed ? 'error' : 'page'"
      :primary="failed ? '重新加载' : ''" @primary="reload" />
  </view>
  <!-- #endif -->
  <view class="care-page bc" :class="{ 'care-second': secondAppearance, 'care-third': thirdAppearance, 'care-empty-screen': !people.length, 'care-safe-end': !people.length && !canAdd, 'with-add': !people.length && canAdd }" v-else-if="valid">
    <view class="care-header"
      ><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back :title="listTitle"
    /></view>
    <view class="bc-note bc-spaced"
      >{{ listNote }} ·
      {{ people.length }}{{ limit ? '/' + limit : ' 份' }}</view
    >
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <view v-if="!canAdd" class="bc-alert bc-spaced">{{ restriction }}</view>
    <!-- #endif -->
    <view class="bc-card person" v-for="p in people" :key="p.id">
      <view class="choose" :hover-class="limit ? 'bc-press' : 'none'" @tap="openEdit(p.id)">
      <view class="bc-between">
        <view class="bc-icon bc-default-avatar" aria-hidden="true" />
        <view class="bc-grow"
          ><view class="bc-head">{{ p.name }}</view
          ><view class="bc-note"
            >{{ familyHint(p, people) }}</view
          ></view
        >
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <text class="bc-link">{{ pick ? '选择' : '编辑' }} ›</text>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <text v-if="limit" class="bc-link">编辑 ›</text>
        <!-- #endif -->
      </view>
      </view>
      <view v-if="limit" class="bc-row docs" @tap="openDocs(p.id)"
        >证件管理<text class="bc-link">查看或补充 ›</text></view
      >
    </view>
    <custom-page-status
      v-if="!people.length"
      fill class="care-empty-panel" kind="empty" art="family"
      theme-class="care-state"
      title="暂无家庭档案"
      :description="canAdd ? '只填写姓名即可创建档案' : ''"
    />
    <view v-if="canAdd" class="bc-bar"
      ><view class="bc-primary bc-grow add" @tap="openAdd">＋ 新建档案</view></view
    >
  </view>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <custom-page-status v-else-if="thirdAppearance" theme-class="entry-third" kind="empty" title="当前页面已失效"
    description="登录账号或身份已变化，请从首页重新进入。" primary="返回首页" @primary="go('index/index', {}, true)" />
  <!-- #endif -->
</template>
<style scoped>
/* #ifdef PEIZHEN_PREVIEW */
.directory-title { color:var(--care-muted); margin:28rpx var(--care-gutter) 20rpx; font-size:13px; }
.directory-title text:last-child { font-weight:600; color:var(--care-link); }
.b-family {
  --b-px: 28rpx;
  padding-bottom: calc(152rpx + env(safe-area-inset-bottom, 0px));
}
.b-status {
  gap: 16rpx;
  padding: 20rpx calc(var(--care-gutter) + 8rpx) 14rpx;
  font-size: max(12px, 24rpx);
  color: var(--care-muted);
}
.b-status-text,
.b-name,
.b-sub {
  overflow-wrap: anywhere;
}
.b-status-text {
  min-width: 0;
}
.b-quota {
  flex: none;
  font-variant-numeric: tabular-nums;
  font-weight: 500;
}
.b-quota-full {
  color: var(--care-link);
  font-weight: 600;
}
.b-limit-note {
  padding: 0 calc(var(--care-gutter) + 8rpx) 14rpx;
  font-size: max(12px, 24rpx);
  color: var(--care-link);
}
.b-sheet,
.b-empty {
  margin: 0 var(--care-gutter);
  background: var(--care-card);
  border-radius: var(--care-radius);
}
.b-sheet {
  overflow: hidden;
}
.b-item,
.b-docs {
  position: relative;
}
.b-sep::after,
.b-docs-sep::before {
  content: '';
  position: absolute;
  height: 1px;
  transform: scaleY(0.5);
  pointer-events: none;
}
.b-sep::after {
  inset: auto var(--b-px) 0;
  background: #eae7e2;
  transform-origin: 0 100%;
}
.b-docs-sep::before {
  inset: 0 var(--b-px) auto calc(var(--b-px) + 96rpx);
  background: #f0eeeb;
  transform-origin: 0 0;
}
.b-main {
  display: flex;
  align-items: flex-start;
  gap: 20rpx;
  padding: 26rpx var(--b-px);
  transition: background-color 140ms ease-out;
}
.b-family .b-avatar {
  gap: 5rpx;
  width: 76rpx;
  height: 76rpx;
  margin-top: 2rpx;
  border-radius: 18rpx;
  background: #fdf6f0;
  color: #b56c35;
}
.b-family .b-avatar::before {
  width: 22rpx;
  height: 22rpx;
}
.b-family .b-avatar::after {
  width: 40rpx;
  height: 18rpx;
  border-radius: 20rpx 20rpx 7rpx 7rpx / 14rpx 14rpx 5rpx 5rpx;
}
.b-info {
  min-height: 76rpx;
  display: flex;
  flex-direction: column;
  justify-content: center;
}
.b-name-line {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 8rpx 12rpx;
}
.b-name {
  font-size: max(16px, 32rpx);
  font-weight: 600;
  color: #1f1e1c;
}
.b-self-tag {
  flex: none;
  padding: 2rpx 12rpx;
  border-radius: 6rpx;
  background: var(--care-tint);
  color: var(--care-link);
  font-size: max(11px, 22rpx);
  font-weight: 500;
}
.b-sub {
  margin-top: 6rpx;
  font-size: max(12px, 25rpx);
  color: var(--care-muted);
}
.b-action {
  flex: none;
  align-self: center;
  display: flex;
  align-items: center;
  min-height: 36px;
}
.b-pick-btn,
.b-edit-link,
.b-docs-val {
  display: inline-flex;
  align-items: center;
}
.b-pick-btn {
  justify-content: center;
  min-height: 32px;
  padding: 0 22rpx;
  border-radius: 8rpx;
  border: 1px solid #efac7c;
  background: var(--care-tint);
  color: var(--care-link);
  font-size: max(13px, 26rpx);
  font-weight: 500;
  user-select: none;
}
.b-edit-link {
  font-size: max(14px, 28rpx);
  user-select: none;
}
.b-docs {
  gap: 16rpx;
  min-height: 44px;
  padding: 12rpx var(--b-px) 16rpx calc(var(--b-px) + 96rpx);
  transition: background-color 140ms ease-out;
}
.b-docs-label {
  flex: none;
  font-size: max(13px, 27rpx);
  color: #544b44;
}
.b-docs-val {
  font-size: max(13px, 26rpx);
  color: var(--care-muted);
}
.b-docs-saved {
  color: #8f5327;
  font-weight: 500;
}
.b-arrow::after {
  content: '';
  flex: none;
  width: 11rpx;
  height: 11rpx;
  margin: 0 3rpx 0 10rpx;
  border-top: 3rpx solid #c2bdb6;
  border-right: 3rpx solid #c2bdb6;
  transform: rotate(45deg);
}
.b-edit-link.b-arrow::after {
  border-color: #d98253;
}
.b-row-press {
  background: #f7f6f4;
}
.b-empty {
  padding: 72rpx var(--b-px) 64rpx;
  text-align: center;
}
.b-family .b-empty-icon {
  width: 112rpx;
  height: 112rpx;
  margin: 0 auto 24rpx;
  border-radius: 28rpx;
  gap: 8rpx;
}
.b-family .b-empty-icon::before {
  width: 30rpx;
  height: 30rpx;
}
.b-family .b-empty-icon::after {
  width: 56rpx;
  height: 25rpx;
}
.b-empty-title {
  font-size: max(16px, 32rpx);
  font-weight: 600;
  color: #1f1e1c;
}
.b-empty-desc {
  max-width: 560rpx;
  margin: 12rpx auto 36rpx;
  font-size: max(13px, 26rpx);
}
.b-empty-cta {
  max-width: 420rpx;
  margin: 0 auto;
}
.b-footer {
  box-shadow: none;
  border-top-color: #eceae6;
  padding: 20rpx 32rpx calc(20rpx + constant(safe-area-inset-bottom));
  padding: 20rpx 32rpx calc(20rpx + env(safe-area-inset-bottom, 0px));
}
.b-family .b-cta {
  min-height: 46px;
  border-radius: 12rpx;
  font-size: max(15px, 30rpx);
  user-select: none;
  box-shadow: 0 6rpx 16rpx rgba(233, 99, 34, 0.22);
  transition: transform 140ms cubic-bezier(0.23, 1, 0.32, 1), background-color 160ms ease-out, color 160ms ease-out, opacity 140ms ease-out;
}
.b-family .b-cta:active {
  opacity: 1;
}
.b-family .b-cta-idle {
  background: #f2f1ef;
  color: #6e6a64;
  font-weight: 500;
  box-shadow: inset 0 0 0 1px #e8e6e2;
}
.b-family .b-cta-press {
  transform: scale(0.985);
  opacity: 0.9;
}
@media (prefers-reduced-motion: reduce) {
  .b-main,
  .b-docs,
  .b-family .b-cta {
    transition: none;
  }
  .b-family .b-cta-press {
    transform: none;
  }
}
@media (max-width: 340px) {
  .b-family {
    --b-px: 22rpx;
  }
  .b-main {
    gap: 16rpx;
  }
  .b-family .b-avatar {
    width: 68rpx;
    height: 68rpx;
  }
  .b-info {
    min-height: 68rpx;
  }
  .b-docs {
    padding-left: var(--b-px);
  }
  .b-docs-sep::before {
    left: var(--b-px);
  }
  .b-footer {
    padding-left: 24rpx;
    padding-right: 24rpx;
  }
}
/* #endif */
.care-empty-screen .bc-bar { position:static; }
.care-empty-screen.with-add { padding-bottom:0; }
</style>
