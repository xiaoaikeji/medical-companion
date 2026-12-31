<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { ref } from 'vue'
const edit = ref('')
const value = ref('')
const message = ref('')
const labels = { identity: '身份证', medical: '医保卡' }

// #ifdef PEIZHEN_PREVIEW
import { computed, watch } from 'vue'
import { onLoad, onHide, onUnload } from '@dcloudio/uni-app'
import { privatePage, user, back, consume, toast } from '@/store/local.js'
import { familyHint, setDocument } from '@/utils/family.js'

const valid = privatePage()
const id = ref('')
const panelMode = ref('')
const visible = ref('')
const revealedDoc = ref('')
const panelError = ref('')
const panelSnapshot = ref('')
const panelAccountId = ref('')
const panelProfileId = ref('')
const panelStale = ref(false)
let busy = false

const STALE_PANEL_ERROR = '该项证件已变化，请关闭后重新打开'
const SAMPLE_TAILS = {
  identity: ['A000', 'B000', 'C000'],
  medical: ['M000', 'N000', 'P000'],
}

const person = computed(() =>
  valid.value ? user.value?.family?.find((p) => p.id === id.value) : null,
)
const savedCount = computed(
  () =>
    Number(Boolean(person.value?.documents?.identity)) +
    Number(Boolean(person.value?.documents?.medical)),
)
const profileHint = computed(() => {
  if (!person.value || !user.value?.family) return ''
  const hint = familyHint(person.value, user.value.family)
  if (person.value.relation !== '本人') return hint
  if (hint === '本人') return ''
  return hint.startsWith('本人 · ') ? hint.slice(5) : hint
})
const panelTargetHint = computed(() =>
  person.value && user.value?.family ? familyHint(person.value, user.value.family) : '',
)
const panelTitle = computed(() => {
  if (!edit.value || !labels[edit.value]) return ''
  if (panelMode.value === 'add') return '补充' + labels[edit.value]
  if (panelMode.value === 'update') return '更正' + labels[edit.value]
  if (panelMode.value === 'clear') return '清空' + labels[edit.value]
  return (person.value?.name || '') + ' · ' + labels[edit.value]
})

function docValue(key) {
  return person.value?.documents?.[key] || ''
}
function maskDocument(raw) {
  const text = String(raw ?? '').trim()
  if (!text) return { saved: false, hasTail: false, value: '', text: '' }
  if (text.length > 4) {
    const tail = text.slice(-4)
    return { saved: true, hasTail: true, value: tail, text: '尾号 ' + tail }
  }
  return { saved: true, hasTail: false, value: '****', text: '已隐藏 ****' }
}
function docMask(key) {
  return maskDocument(docValue(key))
}
const panelMask = computed(() => maskDocument(panelSnapshot.value))
function isDemoDoc(key) {
  return docValue(key).startsWith('DEMO-')
}
function normalizeCode(raw) {
  return String(raw ?? '').trim().replace(/x$/, 'X')
}
function isPanelStale(key = edit.value) {
  if (!edit.value || !key) return false
  return (
    panelStale.value ||
    panelAccountId.value !== (user.value?.id || '') ||
    panelProfileId.value !== id.value ||
    docValue(key) !== panelSnapshot.value
  )
}
function markPanelStale() {
  if (!edit.value) return
  panelStale.value = true
  value.value = ''
  panelError.value = STALE_PANEL_ERROR
}

function clear() {
  edit.value =
    panelMode.value =
    visible.value =
    revealedDoc.value =
    value.value =
    message.value =
    panelError.value =
    panelSnapshot.value =
    panelAccountId.value =
    panelProfileId.value =
      ''
  panelStale.value = false
  busy = false
  uni.hideKeyboard?.()
}

onLoad((q) => {
  id.value = String(q?.id || '')
})
onHide(clear)
onUnload(clear)

watch([valid, () => user.value?.id, id, () => person.value?.id, secondAppearance], clear, {
  flush: 'sync',
})
watch(
  () => (visible.value ? docValue(visible.value) : ''),
  (next) => {
    if (visible.value && next !== revealedDoc.value) clear()
  },
  { flush: 'sync' },
)
watch(
  () => (edit.value ? docValue(edit.value) : ''),
  (next) => {
    if (busy || !edit.value) return
    if (next !== panelSnapshot.value) markPanelStale()
  },
  { flush: 'sync' },
)
watch(
  value,
  () => {
    if (!panelStale.value && panelError.value) panelError.value = ''
  },
  { flush: 'sync' },
)

function view(key) {
  if (!valid.value || !person.value || !labels[key]) return clear()
  const doc = docValue(key)
  if (!doc) return clear()
  const hide = visible.value === key
  clear()
  if (hide) return
  if (consume('核验失败')) {
    message.value = '本次核验失败，请重新核验'
    return
  }
  if (!doc.startsWith('DEMO-')) {
    message.value = '证件身份核验服务尚未接入，当前仅展示尾号'
    return
  }
  revealedDoc.value = doc
  visible.value = key
}

function openPanel(key, mode) {
  if (!valid.value || !person.value || !labels[key]) return
  const current = docValue(key)
  const hasDoc = Boolean(current)
  if (mode === 'add' && hasDoc) return
  if ((mode === 'update' || mode === 'clear') && !hasDoc) return
  if (!['add', 'update', 'clear'].includes(mode)) return
  clear()
  panelSnapshot.value = current
  panelAccountId.value = user.value?.id || ''
  panelProfileId.value = id.value
  panelStale.value = false
  panelMode.value = mode
  edit.value = key
}

function fillSample() {
  if (!edit.value || !['add', 'update'].includes(panelMode.value)) return
  if (panelStale.value || isPanelStale()) {
    markPanelStale()
    return
  }
  const list = (SAMPLE_TAILS[edit.value] || []).map((tail) => `DEMO-${id.value}-${tail}`)
  if (!list.length) return
  if (panelMode.value === 'add') {
    value.value = list[0]
    return
  }
  const current = normalizeCode(docValue(edit.value))
  value.value = list.find((candidate) => candidate !== current) || list[0]
}

function submitPanel(confirmed = false) {
  if (busy || !valid.value || !person.value || !edit.value || !labels[edit.value]) return
  const key = edit.value
  const mode = panelMode.value
  if (!['add', 'update', 'clear'].includes(mode)) return
  if (isPanelStale(key)) {
    markPanelStale()
    return
  }
  const current = docValue(key)

  if (mode === 'clear') {
    if (confirmed !== true) return
    if (!current) return clear()
    busy = true
    try {
      const error = setDocument(user.value, id.value, key, '')
      if (error === '档案已失效') {
        clear()
        return toast(error)
      }
      if (error) {
        panelError.value = error
        return
      }
      clear()
      toast('已清空，相关未完成订单该项授权已失效')
    } finally {
      busy = false
    }
    return
  }

  const code = normalizeCode(value.value)
  if (!code) {
    panelError.value =
      mode === 'update' ? '请输入新的虚构样例，如需移除请使用清空' : '请输入虚构样例'
    return
  }
  if (mode === 'add' && current) {
    panelError.value = '该项已保存，请改用更正'
    return
  }
  if (mode === 'update' && !current) {
    panelError.value = '该项暂未保存，请重新补充'
    return
  }
  if (mode === 'update' && current === code) {
    panelError.value = '新内容与当前已保存一致，未做变更'
    return
  }

  busy = true
  try {
    const error = setDocument(user.value, id.value, key, value.value)
    if (error === '档案已失效') {
      clear()
      return toast(error)
    }
    if (error) {
      panelError.value = error
      return
    }
    clear()
    toast(
      mode === 'update'
        ? '已更正，相关未完成订单该项授权已失效'
        : '已保存，授权需在订单中另行确认',
    )
  } finally {
    busy = false
  }
}

function openLegacyEdit(key) {
  if (!valid.value || !person.value || !labels[key]) return
  const current = docValue(key)
  clear()
  panelSnapshot.value = current
  panelAccountId.value = user.value?.id || ''
  panelProfileId.value = id.value
  panelStale.value = false
  panelMode.value = 'legacy'
  edit.value = key
}

function updateLegacy() {
  if (busy || !valid.value || !person.value || !edit.value) return
  if (isPanelStale(edit.value)) {
    markPanelStale()
    return toast(STALE_PANEL_ERROR)
  }
  busy = true
  try {
    const error = setDocument(user.value, id.value, edit.value, value.value)
    if (error) return toast(error)
    clear()
    toast('已保存，授权需在订单中另行确认')
  } finally {
    busy = false
  }
}

function useDocumentActions() {
  return { openItem: openLegacyEdit, closeItem: clear, submitItem: updateLegacy }
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import { useDocumentActions } from './document-form.js'
// #endif
const { openItem, closeItem, submitItem, selected, hint, states, status, failed, reload, clearing, toggleClear, invalid } =
  useDocumentActions({ edit, value, message })
</script>
<template>
  <page-meta :page-style="edit ? 'overflow:hidden' : ''" />
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <view v-if="valid && secondAppearance" class="care-page care-second bc b-docs-page">
    <view class="care-header">
      <custom-page-header back title="证件管理" />
    </view>

    <view v-if="!person" class="b-sheet b-invalid">
      <view class="b-invalid-title">当前档案不可用</view>
      <view class="bc-note b-invalid-desc">该档案可能已删除或不属于当前账号，请返回核实。</view>
      <view
        class="bc-primary b-cta b-invalid-cta"
        hover-class="b-cta-press"
        :hover-start-time="0"
        :hover-stay-time="120"
        aria-role="button"
        @tap="back"
      >返回上一页</view>
    </view>

    <template v-else>
      <view class="bc-between b-status">
        <text class="b-status-text">仅本人账号可见 · 默认只显示尾号</text>
        <text class="b-quota" :class="{ 'b-quota-active': savedCount > 0 }">已保存 {{ savedCount }}/2</text>
      </view>

      <view class="b-sheet b-profile">
        <view class="bc-default-avatar b-avatar" aria-hidden="true" />
        <view class="bc-grow b-profile-info">
          <view class="b-name-line">
            <text class="b-name">{{ person.name }}</text>
            <text v-if="person.relation === '本人'" class="b-self-tag bc-nowrap">本人</text>
          </view>
          <view v-if="profileHint" class="b-profile-sub">{{ profileHint }}</view>
        </view>
      </view>

      <view class="b-sheet b-gap">
        <view
          v-for="(label, key, idx) in labels"
          :key="key"
          class="b-doc-item"
          :class="{ 'b-sep': idx === 0 }"
        >
          <view class="bc-between b-doc-head">
            <text class="b-doc-label">{{ label }}</text>
            <text
              class="b-state-tag bc-nowrap"
              :class="docValue(key) ? 'b-state-saved' : 'b-state-empty'"
            >{{ docValue(key) ? '已保存' : '未填写' }}</text>
          </view>

          <view v-if="docValue(key) && visible === key" class="b-reveal-box">
            <view class="b-reveal-code">{{ docValue(key) }}</view>
            <view class="b-reveal-tip">虚构样例 · 离页自动隐藏</view>
          </view>
          <view v-else-if="docValue(key)" class="b-doc-tail">
            {{ docMask(key).hasTail ? '尾号' : '已隐藏' }} <text class="b-tail-num">{{ docMask(key).value }}</text>
          </view>
          <view v-else class="b-doc-empty">暂未填写，需要时可按项补充</view>

          <view class="b-doc-actions">
            <view
              v-if="!docValue(key)"
              class="bc-primary b-act-add change"
              hover-class="b-cta-press"
              :hover-start-time="0"
              :hover-stay-time="120"
              aria-role="button"
              @tap="openPanel(key, 'add')"
            >补充{{ label }}</view>
            <template v-else>
              <view
                class="b-act-btn reveal"
                hover-class="b-row-press"
                :hover-start-time="0"
                :hover-stay-time="100"
                aria-role="button"
                @tap="view(key)"
              >{{ visible === key ? '隐藏' : isDemoDoc(key) ? '查看虚构样例' : '核验后查看' }}</view>
              <view
                class="b-act-btn b-act-edit update"
                hover-class="b-tint-press"
                :hover-start-time="0"
                :hover-stay-time="100"
                aria-role="button"
                @tap="openPanel(key, 'update')"
              >更正</view>
              <view
                class="b-act-btn b-act-clear clear-doc"
                hover-class="b-danger-press"
                :hover-start-time="0"
                :hover-stay-time="100"
                aria-role="button"
                @tap="openPanel(key, 'clear')"
              >清空</view>
            </template>
          </view>
        </view>
      </view>

      <view v-if="message" class="bc-alert b-alert" role="alert">{{ message }}</view>

      <view class="bc-note b-footnote">
        保存不等于授权；查看须在订单中逐项确认。更正或清空仅撤销未完成订单的对应项。
      </view>
    </template>

    <custom-panel
      v-if="person && edit && ['add', 'update', 'clear'].includes(panelMode)"
      second
      sensitive
      :title="panelTitle"
      @close="clear"
    >
      <view class="b-panel-target">
        <view class="b-target-row">
          <text class="b-target-key bc-nowrap">所属档案</text>
          <text class="b-target-val">{{ person.name }}（{{ panelTargetHint }}）</text>
        </view>
        <view v-if="panelMode !== 'add'" class="b-target-row b-target-gap">
          <text class="b-target-key bc-nowrap">{{ panelMask.hasTail ? '当前尾号' : '当前号码' }}</text>
          <text class="b-target-val b-tail-num">{{ panelMask.hasTail ? panelMask.value : panelMask.text }}</text>
        </view>
      </view>

      <template v-if="panelMode === 'clear'">
        <view class="bc-note b-panel-note">
          清空后将移除此项保存记录，关联未完成订单的该项授权将失效；另一项证件、其他档案和已完成订单不受影响。
        </view>
        <view v-if="panelError" class="bc-alert b-panel-alert" role="alert">{{ panelError }}</view>
        <view class="b-panel-actions">
          <view
            class="b-panel-cancel"
            hover-class="b-row-press"
            :hover-start-time="0"
            :hover-stay-time="100"
            aria-role="button"
            @tap="clear"
          >取消</view>
          <view
            class="bc-primary bc-grow save b-cta b-panel-confirm"
            :class="panelStale ? 'b-cta-idle' : 'b-panel-danger'"
            :hover-class="panelStale ? 'none' : 'b-cta-press'"
            :hover-start-time="0"
            :hover-stay-time="100"
            aria-role="button"
            @tap="submitPanel(true)"
          >确认清空</view>
        </view>
      </template>

      <template v-else>
        <view v-if="panelMode === 'update'" class="bc-note b-panel-note">
          更正将撤销未完成订单中此项的已有授权。
        </view>
        <input
          class="bc-input number b-panel-input"
          v-model="value"
          password
          :disabled="panelStale"
          maxlength="32"
          confirm-type="done"
          :cursor-spacing="120"
          :placeholder="panelMode === 'update' ? '请输入新的虚构样例' : '请输入虚构样例，仅用于预览保存'"
          placeholder-style="color:#726f6b"
          @confirm="submitPanel(false)"
        />
        <view class="bc-options b-panel-chips">
          <view
            class="bc-chip b-chip"
            :class="panelMode === 'update' ? 'correction' : 'example'"
            hover-class="b-tint-press"
            :hover-start-time="0"
            :hover-stay-time="100"
            aria-role="button"
            @tap="fillSample"
          >{{ panelMode === 'update' ? '填入更正样例' : '填入虚构样例' }}</view>
        </view>
        <view v-if="panelError" class="bc-alert b-panel-alert" role="alert">{{ panelError }}</view>
        <view class="b-panel-actions">
          <view
            class="b-panel-cancel"
            hover-class="b-row-press"
            :hover-start-time="0"
            :hover-stay-time="100"
            aria-role="button"
            @tap="clear"
          >取消</view>
          <view
            class="bc-primary bc-grow save b-cta b-panel-confirm"
            :class="{ 'b-cta-idle': panelStale || !normalizeCode(value) }"
            :hover-class="!panelStale && normalizeCode(value) ? 'b-cta-press' : 'none'"
            :hover-start-time="0"
            :hover-stay-time="100"
            aria-role="button"
            @tap="submitPanel(false)"
          >{{ panelMode === 'update' ? '确认更正' : '确认保存' }}</view>
        </view>
      </template>
    </custom-panel>
  </view>
  <view class="care-page bc" :class="{ 'care-third': thirdAppearance }" v-else-if="person">
    <view class="care-header"><custom-page-header :inverse="!thirdAppearance" back title="证件管理" /></view>
    <view class="bc-hero"
      ><view class="bc-head">{{ person.name }}</view
      ><view class="bc-sub">证件按项保存 · 仅限虚构样例</view></view
    >
    <view class="bc-card" v-for="(label, key) in labels" :key="key">
      <view class="bc-title">{{ label }}</view>
      <view class="bc-row"
        >{{
          person.documents[key]
            ? visible === key
              ? person.documents[key]
              : '已保存 · ' + docMask(key).text
            : '未填写'
        }}
        <view v-if="person.documents[key]" class="bc-link reveal" @tap="view(key)">{{
          visible === key ? '隐藏' : person.documents[key].startsWith('DEMO-') ? '查看虚构样例' : '核验后查看'
        }}</view>
      </view>
      <view
        class="bc-row change"
        @tap="openItem(key)"
        >{{ person.documents[key] ? '更正或清空' : '补充' }}{{ label }}<text>›</text></view
      >
    </view>
    <view class="bc-note bc-spaced">保存不等于授权。更正或清空后，相关未完成订单的该项授权将失效。</view>
    <view class="bc-alert bc-spaced" v-if="message">{{ message }}</view>
    <custom-panel :second="false" sensitive v-if="edit && panelMode === 'legacy'" :title="person.name + ' · ' + labels[edit]" @close="closeItem">
      <input
        class="bc-input number"
        v-model="value"
        password
        :cursor-spacing="100"
        placeholder="只填虚构样例，留空清除"
      />
      <view class="bc-options"
        ><view class="bc-chip example" @tap="value = 'DEMO-' + id + '-A000'">使用模拟资料</view
        ><view class="bc-chip correction" @tap="value = 'DEMO-' + id + '-B000'">模拟更正</view></view
      >
      <view class="bc-primary save" @tap="submitItem(true)">{{ value ? '确认保存' : '确认清空' }}</view>
    </custom-panel>
  </view>
  <view v-else class="care-page bc" :class="{ 'care-third': thirdAppearance }">
    <view class="care-header"><custom-page-header :inverse="!thirdAppearance" back title="证件管理" /></view>
    <view class="bc-card">当前档案不可用，请返回原单核实。</view>
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <view class="care-page bc" :class="{ 'care-second': secondAppearance, 'care-third': thirdAppearance, 'care-empty-screen': !selected, 'care-safe-end': !selected }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="证件管理" /></view>
    <custom-page-status v-if="!selected" fill class="care-empty-panel" theme-class="care-state" :title="status"
      :kind="failed ? 'error' : (secondAppearance || thirdAppearance) ? 'lock' : 'page'"
      :primary="failed ? '重新加载' : ''" @primary="reload" />
    <template v-else>
      <view class="bc-hero">
        <view class="bc-head">{{ selected.name }}</view>
        <view class="bc-sub">{{ hint }} · 仅显示保存状态</view>
      </view>
      <view class="bc-card" v-for="(label, key) in labels" :key="key">
        <view class="bc-title">{{ label }}</view>
        <view class="bc-row">{{ states[key] ? '已保存' : '未填写' }}</view>
        <view class="bc-row change" @tap="openItem(key)">
          {{ states[key] ? '更正或清空' : '补充' }}{{ label }}<text>›</text>
        </view>
      </view>
      <view class="bc-note bc-spaced">保存不等于授权。更正或清空后，相关未完成订单的该项授权将失效。</view>
      <view class="bc-alert bc-spaced" v-if="message">{{ message }}</view>
      <custom-panel v-if="edit" :second="false" sensitive :title="selected.name + ' · ' + labels[edit]" @close="closeItem">
        <view class="bc-note">{{ hint }}</view>
        <view v-if="states[edit]" class="bc-options">
          <view class="bc-chip" :class="{ 'bc-on': !clearing }" @tap="clearing && toggleClear()">更正</view>
          <view class="bc-chip" :class="{ 'bc-on': clearing }" @tap="!clearing && toggleClear()">清空</view>
        </view>
        <input v-if="!clearing" class="bc-input number" v-model="value" password :maxlength="-1"
          :cursor-spacing="100" :placeholder="'请输入' + labels[edit] + '号'" @input="invalid = ''" />
        <view class="bc-note" v-if="states[edit]">
          {{ clearing ? '清空' : '更正' }}此项将使相关未完成订单的该项授权失效，另一项不受影响。
        </view>
        <view class="bc-note" v-else>仅保存到此档案，订单授权需另行确认。</view>
        <view class="bc-alert" v-if="invalid">{{ invalid }}</view>
        <view class="bc-primary save" @tap="submitItem(true)">
          {{ clearing ? '确认清空' : states[edit] ? '确认更正' : '确认保存' }}
        </view>
      </custom-panel>
    </template>
  </view>
  <!-- #endif -->
</template>
<style scoped>
/* #ifdef PEIZHEN_PREVIEW */
.b-docs-page {
  --b-px: 30rpx;
  padding-bottom: calc(56rpx + constant(safe-area-inset-bottom));
  padding-bottom: calc(56rpx + env(safe-area-inset-bottom, 0px));
}
.b-status {
  gap: 16rpx;
  padding: 20rpx calc(var(--care-gutter) + 8rpx) 0;
  font-size: max(12px, 24rpx);
  color: var(--care-muted);
}
.b-status-text {
  min-width: 0;
  overflow-wrap: anywhere;
}
.b-quota {
  flex: none;
  font-variant-numeric: tabular-nums;
  font-weight: 500;
}
.b-quota-active {
  color: var(--care-link);
}
.b-sheet {
  margin: var(--care-gutter) var(--care-gutter) 0;
  background: var(--care-card);
  border-radius: var(--care-radius);
  overflow: hidden;
}
.b-gap {
  margin-top: 20rpx;
}
.b-sep {
  position: relative;
}
.b-sep::after {
  content: '';
  position: absolute;
  inset: auto var(--b-px) 0;
  height: 1px;
  background: #eae7e2;
  transform: scaleY(0.5);
  transform-origin: 0 100%;
  pointer-events: none;
}
.b-profile {
  display: flex;
  align-items: flex-start;
  gap: 20rpx;
  padding: 26rpx var(--b-px);
}
.b-docs-page .b-avatar {
  gap: 5rpx;
  width: 72rpx;
  height: 72rpx;
  margin-top: 2rpx;
  border-radius: 18rpx;
  background: #fdf6f0;
  color: #b56c35;
}
.b-docs-page .b-avatar::before {
  width: 20rpx;
  height: 20rpx;
}
.b-docs-page .b-avatar::after {
  width: 38rpx;
  height: 17rpx;
  border-radius: 19rpx 19rpx 7rpx 7rpx / 13rpx 13rpx 5rpx 5rpx;
}
.b-profile-info {
  min-width: 0;
  min-height: 72rpx;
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
  overflow-wrap: anywhere;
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
.b-profile-sub {
  margin-top: 6rpx;
  font-size: max(12px, 25rpx);
  color: var(--care-muted);
  overflow-wrap: anywhere;
}
.b-doc-item {
  padding: 28rpx var(--b-px) 30rpx;
}
.b-doc-head {
  gap: 16rpx;
}
.b-doc-label {
  min-width: 0;
  font-size: max(15px, 31rpx);
  font-weight: 600;
  color: #1f1e1c;
}
.b-state-tag {
  flex: none;
  padding: 4rpx 14rpx;
  border-radius: 6rpx;
  font-size: max(12px, 23rpx);
  font-weight: 500;
  line-height: 1.35;
}
.b-state-saved {
  background: var(--care-tint);
  color: var(--care-link);
}
.b-state-empty {
  background: #f2f1ef;
  color: #5e5a55;
}
.b-doc-tail {
  margin-top: 16rpx;
  font-size: max(15px, 30rpx);
  font-weight: 500;
  color: var(--care-text);
}
.b-tail-num {
  font-variant-numeric: tabular-nums;
  letter-spacing: 0.04em;
  color: #1f1e1c;
  font-weight: 600;
}
.b-doc-empty {
  margin-top: 14rpx;
  font-size: max(13px, 27rpx);
  color: var(--care-muted);
}
.b-reveal-box {
  margin-top: 16rpx;
  padding: 18rpx 22rpx;
  border-radius: 10rpx;
  background: #faf6f1;
}
.b-reveal-code {
  font-size: max(16px, 31rpx);
  font-weight: 600;
  color: #1f1e1c;
  font-variant-numeric: tabular-nums;
  overflow-wrap: anywhere;
}
.b-reveal-tip {
  margin-top: 6rpx;
  font-size: max(12px, 23rpx);
  color: var(--care-link);
}
.b-doc-actions {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 14rpx;
  margin-top: 24rpx;
}
.b-docs-page .b-act-add {
  width: 100%;
  min-height: 44px;
  border-radius: 10rpx;
  font-size: max(15px, 29rpx);
  font-weight: 600;
  user-select: none;
  box-shadow: 0 6rpx 16rpx rgba(233, 99, 34, 0.22);
  transition: transform 140ms cubic-bezier(0.23, 1, 0.32, 1), opacity 140ms ease-out;
}
.b-docs-page .b-act-add:active,
.b-docs-page .b-cta:active {
  opacity: 1;
}
.b-act-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  box-sizing: border-box;
  min-height: 40px;
  padding: 0 24rpx;
  border-radius: 8rpx;
  border: 1px solid #e0dcd6;
  background: var(--care-card);
  color: var(--care-text);
  font-size: max(13px, 26rpx);
  font-weight: 500;
  white-space: nowrap;
  user-select: none;
  transition: background-color 140ms ease-out, border-color 140ms ease-out;
}
.b-act-edit {
  min-width: 48px;
  border-color: #efac7c;
  background: var(--care-tint);
  color: var(--care-link);
}
.b-act-clear {
  min-width: 48px;
  margin-left: auto;
  border-color: #e8cbc3;
  color: #b24e34;
}
.b-row-press {
  background: #f5f4f1;
}
.b-tint-press {
  background: #fdebd8;
}
.b-danger-press {
  background: #fdf2ef;
}
.b-alert {
  margin: var(--care-gutter) var(--care-gutter) 0;
  padding: 20rpx 24rpx;
  background: #fff5ed;
  color: #a93f1f;
  border-radius: var(--care-radius);
  font-size: max(13px, 26rpx);
  line-height: 1.5;
}
.b-footnote {
  margin: 0;
  padding: 18rpx calc(var(--care-gutter) + 10rpx) 0;
  font-size: max(12px, 24rpx);
  line-height: 1.65;
}
.b-invalid {
  margin-top: 24rpx;
  padding: 56rpx var(--b-px) 48rpx;
  text-align: center;
}
.b-invalid-title {
  font-size: max(16px, 32rpx);
  font-weight: 600;
  color: #1f1e1c;
}
.b-invalid-desc {
  max-width: 580rpx;
  margin: 12rpx auto 36rpx;
  font-size: max(13px, 26rpx);
}
.b-invalid-cta {
  max-width: 360rpx;
  margin: 0 auto;
}
.b-docs-page .b-cta {
  min-height: 46px;
  border-radius: 10rpx;
  font-size: max(15px, 30rpx);
  user-select: none;
  box-shadow: 0 6rpx 16rpx rgba(233, 99, 34, 0.22);
  transition: transform 140ms cubic-bezier(0.23, 1, 0.32, 1), background-color 160ms ease-out, color 160ms ease-out, opacity 140ms ease-out;
}
.b-docs-page .b-cta-press {
  transform: scale(0.985);
  opacity: 0.9;
}
.b-docs-page .b-cta-idle {
  background: #f2f1ef;
  color: #5e5a55;
  font-weight: 500;
  box-shadow: inset 0 0 0 1px #e2dfda;
}
.b-panel-target {
  padding: 20rpx 22rpx;
  border-radius: 12rpx;
  background: #faf9f7;
  margin-bottom: 20rpx;
}
.b-target-row {
  display: flex;
  align-items: flex-start;
  gap: 16rpx;
  font-size: max(13px, 27rpx);
  line-height: 1.5;
}
.b-target-gap {
  margin-top: 8rpx;
}
.b-target-key {
  flex: none;
  color: var(--care-muted);
}
.b-target-val {
  min-width: 0;
  flex: 1;
  color: #1f1e1c;
  font-weight: 500;
  overflow-wrap: anywhere;
}
.b-panel-note {
  margin: 0 0 20rpx;
  font-size: max(13px, 26rpx);
  line-height: 1.6;
}
.b-docs-page .b-panel-input {
  height: max(46px, 92rpx);
  min-height: max(46px, 92rpx);
  margin: 0;
  padding: 0 24rpx;
  border-radius: 10rpx;
  background: #f7f6f4;
  color: #1f1e1c;
  font-size: max(16px, 30rpx);
  caret-color: var(--care-action);
  box-sizing: border-box;
}
.b-docs-page .b-panel-chips {
  margin: 18rpx 0 0;
  gap: 12rpx;
}
.b-docs-page .b-chip {
  min-height: 36px;
  padding: 0 22rpx;
  border: 1px solid #efac7c;
  border-radius: 8rpx;
  background: var(--care-tint);
  color: var(--care-link);
  font-size: max(13px, 26rpx);
  font-weight: 500;
  user-select: none;
}
.b-panel-alert {
  margin: 18rpx 0 0;
  padding: 16rpx 20rpx;
  border-radius: 10rpx;
  background: #fff5ed;
  color: #a93f1f;
  font-size: max(13px, 26rpx);
  line-height: 1.5;
}
.b-panel-actions {
  display: flex;
  gap: 18rpx;
  margin-top: 28rpx;
}
.b-panel-cancel {
  display: flex;
  align-items: center;
  justify-content: center;
  flex: none;
  min-width: 168rpx;
  min-height: 46px;
  padding: 0 24rpx;
  border-radius: 10rpx;
  background: #f2f1ef;
  color: #544b44;
  font-size: max(15px, 30rpx);
  font-weight: 500;
  user-select: none;
}
.b-docs-page .b-panel-confirm {
  box-shadow: none;
  font-size: max(15px, 30rpx);
}
.b-docs-page .b-panel-danger {
  background: #c9472e;
}
@media (prefers-reduced-motion: reduce) {
  .b-docs-page .b-act-add,
  .b-act-btn,
  .b-docs-page .b-cta {
    transition: none;
  }
  .b-docs-page .b-cta-press {
    transform: none;
  }
}
@media (max-width: 340px) {
  .b-docs-page {
    --b-px: 22rpx;
  }
  .b-profile {
    gap: 16rpx;
  }
  .b-docs-page .b-avatar {
    width: 64rpx;
    height: 64rpx;
  }
  .b-profile-info {
    min-height: 64rpx;
  }
  .b-act-btn {
    padding: 0 18rpx;
    font-size: 13px;
  }
  .b-panel-cancel {
    min-width: 132rpx;
  }
}
.care-third .reveal { display:flex; align-items:center; min-height:44px; flex:none; }
.care-third .change { color:var(--care-link); font-weight:500; }
.care-third .number { width:100%; min-height:48px; box-sizing:border-box; }
.care-third .example, .care-third .correction { flex:1; min-height:44px; padding-inline:6px; }
/* #endif */
</style>
