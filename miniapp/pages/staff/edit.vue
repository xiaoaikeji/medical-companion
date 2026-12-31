<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { ref, computed, watch } from 'vue'
import { onLoad, onHide } from '@dcloudio/uni-app'
import { useStaff, nameFor, shortTime } from '@/store/staff.js'
import { records, back, toast } from '@/store/local.js'
import { scheduleChange, copy, dateKey, ranges, weekday, hm, parseTime, midnight, heldBy, workEnd } from '@/utils/schedule.js'
import { day, localTime } from '@/utils/format.js'
import { finish } from '@/utils/booking.js'
import EditSecond from './components/edit_second.vue'

const { member: p, shown, tick, list } = useStaff()
const date = ref(0), weekly = ref(false), rows = ref([])
const preview = ref(null), error = ref(''), available = ref(false), stale = ref(false)
let original, revision, snapshot, sequence = 0, saved = false
const title = computed(() =>
  weekly.value ? '每周' + '日一二三四五六'[weekday(date.value)] : dateKey(date.value),
)
const weekTitle = computed(() => '每周' + '日一二三四五六'[weekday(date.value)])
function close() {
  preview.value = null
  snapshot = null
}
function load() {
  if (!p.value || original !== p.value || saved) return
  close()
  revision = p.value.revision
  rows.value = copy(weekly.value ? p.value.week[weekday(date.value)] : ranges(p.value, date.value))
  error.value = ''
  stale.value = false
  available.value = true
}
onLoad((q) => {
  const t = q.date ? Number(q.date) : NaN
  if (!p.value || !Number.isSafeInteger(t) || midnight(t) !== t || !Number.isFinite(weekday(t)) || (q.weekly != null && !['0', '1'].includes(q.weekly))) return
  original = p.value
  date.value = t
  weekly.value = q.weekly === '1'
  load()
})
onHide(close)
watch(p, () => {
  close()
  original = null
  available.value = false
  rows.value = []
  error.value = ''
}, { flush: 'sync' })
function limit(s, id) {
  if (s[2].includes(id)) s[2] = s[2].filter((x) => x !== id)
  else s[2].push(id)
}
function add() {
  const from = rows.value[rows.value.length - 1]?.[1] || 480
  if (from >= 1440) return toast('已到当天结束，请调整上一时段')
  rows.value.push([from, Math.min(1440, from + 240)])
}
function change({ kind, index, value }) {
  if (!available.value || !shown.value || preview.value || saved || stale.value) return
  error.value = ''
  if (kind === 'add') return add()
  if (kind === 'rest') {
    rows.value = []
    return
  }
  const s = rows.value[index]
  if (!s) return
  if (kind === 'remove') rows.value.splice(index, 1)
  if (kind === 'from' || kind === 'to') s[kind === 'from' ? 0 : 1] = parseTime(value)
  if (kind === 'midnight') s[1] = 1440
  if (kind === 'restrict') s[2] ? s.splice(2, 1) : s.push([])
  if (kind === 'limit' && s[2] && p.value.projects.includes(value)) limit(s, value)
}

const projects = computed(() => (p.value?.projects || []).map((id) => ({
  id, name: nameFor(id),
  note: p.value.blocked?.includes(id) ? '平台已限制' : p.value.excluded?.includes(id) ? '偏好不接' : '',
})))
function formatSlots(slots) {
  return slots.map(([a,b,ids]) => ({
    from: hm(a), to: hm(b), ids, scope: ids?.map(nameFor).join('、') || '按我的接单范围',
  }))
}
const unlimited = computed(() => rows.value.some(s => !s[2]))
const slots = computed(() => formatSlots(rows.value))
function affectedRow(o) {
  const row = list.value.find((r) => r.no === o.no && r.version === o.version)
  const start = o.started || o.start
  const end = (t) => midnight(t) === midnight(start) ? shortTime(t) : localTime(t)
  return {
    title: row ? row.name + ' · ' + row.title : o.assigned || o.invitation ? '已有安排' : '付款暂留',
    no: row?.no,
    time: (!weekly.value && midnight(start) === date.value ? shortTime(start) : localTime(start)) + ' – ' + end(finish(o)),
    held: o.reserved ? end(workEnd(o)) : '',
    extended: o.extended || 0,
  }
}

// 影响名单仍由 scheduleChange 裁定。确认前还要发现同一轮订单新增占用、改期或移出本次调整范围。
function inScope(o) {
  if (!heldBy(o, p.value.id)) return false
  for (let t = midnight(o.started || o.start); t < workEnd(o); t += day) {
    if (weekly.value ? weekday(t) === weekday(date.value) && !p.value.dates[dateKey(t)] : t === date.value) return true
  }
  return false
}
function fail(message) {
  close()
  stale.value = revision !== p.value?.revision
  error.value = message
  toast(message)
}
function check(restore = false, token) {
  const commit = token !== undefined
  if (!shown.value || !available.value || saved || !p.value || original !== p.value) return
  if (commit ? !preview.value || preview.value.id !== token || preview.value.restore !== restore : preview.value) return
  tick()
  if (!p.value || original !== p.value || !shown.value) return
  const orders = records().map((r) => r.order)
  const input = { date: date.value, weekly: weekly.value, restore, revision, slots: rows.value }
  const result = scheduleChange(p.value, orders, input)
  if (result.error) return fail(result.error)
  const draft = JSON.stringify(input)
  if (commit && snapshot.draft !== draft) return fail('时段已修改，请重新预览')
  const occupied = orders.filter(inScope)
  const signature = JSON.stringify([
    occupied.map((o) => [o.no, o.version, o.hold, o.assigned, o.status, o.invitation?.id,
      o.start, o.started, o.item.id, finish(o), workEnd(o), o.extra?.status, o.extra?.paymentNo]),
    result.affected.map((o) => o.no),
  ])
  if (!commit || signature !== snapshot.signature || occupied.some((o,i) => o !== snapshot.occupied[i])) {
    error.value = ''
    snapshot = { draft, signature, occupied }
    const next = restore ? p.value.week[weekday(date.value)] : rows.value
    preview.value = {
      id: ++sequence, restore, changed: commit,
      slots: formatSlots([...next].sort((a,b) => a[0] - b[0])),
      affected: result.affected.map(affectedRow),
    }
    if (commit) toast('占用已变化，请重新核对')
    return
  }
  const savedResult = scheduleChange(p.value, orders, input, true)
  if (savedResult.error) return fail(savedResult.error)
  saved = true
  close()
  back()
}
function confirm(event) {
  if (preview.value) check(preview.value.restore, Number(event.currentTarget.dataset.id))
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import LiveEditor from './components/live_editor.vue'
import { useLiveShiftEditor } from './live-shifts.js'
const {
  ready,
  loading,
  error,
  reload,
  routeDay,
  routeInvalid,
  editorView,
  draftMode,
  draftSlots,
  previewView,
  confirmOpen,
  formError,
  notice,
  noticeTone,
  needsVerification,
  readbackWarning,
  previewing,
  submitting,
  reloading,
  busy,
  canEdit,
  setMode,
  addSlot,
  removeSlot,
  setSlotStart,
  setSlotEnd,
  setSlotRestriction,
  toggleSlotService,
  removeUnknownService,
  requestPreview,
  openConfirm,
  cancelConfirm,
  confirmSave,
  acknowledgeVerification,
  reloadEditor,
  goBack,
} = useLiveShiftEditor()
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="preview ? 'overflow:hidden' : ''" />
  <view v-if="secondAppearance" class="care-page bc care-second">
    <view class="care-header"><custom-page-header back title="编辑时段" /></view>
    <edit-second v-if="p && available" class="edit-b" :title="title" :weekly="weekly" :week-title="weekTitle"
      :overridden="p.dates[dateKey(date)] != null" :unlimited="unlimited" :slots="slots" :projects="projects" :error="error"
      :stale="stale" :rest="p.rest" @change="change" @preview="check($event)" @reload="load" />
    <view v-else class="care-message">当前无法编辑，请从我的排班重新进入。</view>
    <custom-panel v-if="p && preview" :key="preview.id" title="确认排班变化" second sensitive @close="close">
      <view class="review">
        <view v-if="preview.changed" class="bc-alert">占用已变化，请重新核对后再保存。</view>
        <view class="summary">{{ title }}{{ preview.restore ? ' · 恢复' + weekTitle + '的排班' : '' }}</view>
        <view v-for="s in preview.slots" :key="s.from" class="bc-between summary-slot">
          <text>{{ s.from }} – {{ s.to }}</text><text>{{ s.scope }}</text>
        </view>
        <view v-if="!preview.slots.length" class="summary-slot">{{ preview.restore ? '当天没有周排班' : '全天休息' }}</view>
        <view class="summary count">受影响的预约 <text>{{ preview.affected.length }} 笔</text></view>
        <view v-if="preview.affected.length" class="bc-note">原订单、时间和接单人不变，冲突交客服协调。</view>
        <view v-for="(a,i) in preview.affected" :key="i" class="affected">
          <view>{{ a.title }}</view>
          <view>{{ a.time }}</view>
          <view v-if="a.extended || a.held" class="hold">
            <text v-if="a.extended">含加时 {{ a.extended }} 分钟　</text><text v-if="a.held">另预留至 {{ a.held }}</text>
          </view>
          <view class="number" v-if="a.no">订单号 {{ a.no }}</view>
        </view>
        <view class="bc-primary confirm" hover-class="bc-press" aria-role="button" :data-id="preview.id" @tap="confirm">确认保存</view>
      </view>
    </custom-panel>
  </view>
  <view v-else-if="p && available" class="care-page bc care-work" :class="{ 'care-third': thirdAppearance }">
    <view class="care-header"><custom-page-header :inverse="!thirdAppearance" back title="编辑时段" /></view>
    <view class="bc-hero"
      ><view class="bc-head">{{ title }}</view>
      <view class="bc-sub">{{
        weekly ? '每周重复，已单独调整的日期除外' : '本次设置替换当天全部时段，不影响其他日期'
      }}</view>
    </view>
    <view v-if="error" class="bc-alert bc-spaced">{{ error }}</view>
    <view class="bc-card" v-for="(s, i) in rows" :key="i">
      <view class="bc-between"
        ><view class="field-title">时段 {{ i + 1 }}</view
        ><view class="backlink bc-bad remove" @tap="rows.splice(i, 1)">删除</view></view
      >
      <view class="bc-row">
        <picker
          class="bc-grow from"
          mode="time"
          :value="hm(s[0])"
          @change="s[0] = parseTime($event.detail.value)"
          ><view class="bc-line">{{ hm(s[0]) }}</view></picker
        >
        至
        <picker
          class="bc-grow to"
          mode="time"
          :value="s[1] === 1440 ? '23:59' : hm(s[1])"
          @change="s[1] = parseTime($event.detail.value)"
          ><view class="bc-line">{{ hm(s[1]) }}</view></picker
        >
        <view class="bc-link" @tap="s[1] = 1440">至24时</view>
      </view>
      <view class="bc-row" @tap="s[2] ? s.splice(2, 1) : s.push([])"
        >限定项目<text class="status">{{ s[2] ? '已开启' : '全部可接项目' }} ›</text></view
      >
      <view class="bc-options" v-if="s[2]">
        <view
          v-for="id in p.projects"
          :key="id"
          class="bc-chip"
          :class="{ 'bc-on': s[2].includes(id) }"
          @tap="limit(s, id)"
          >{{ nameFor(id) }}</view
        >
      </view>
    </view>
    <view class="bc-card">
      <view v-if="!rows.length" class="bc-note">全天休息，不接受新预约</view>
      <view class="bc-line add" @tap="add">添加时段</view>
      <view class="bc-note">跨日班请分两天设置，如今天 22:00 至 24:00、次日 00:00 至 02:00。</view>
      <view class="bc-row rest" @tap="rows = []">设为全天休息<text>›</text></view>
      <view v-if="!weekly" class="bc-row restore" @tap="check(true)">恢复每周排班<text>›</text></view>
    </view>
    <view class="bc-bar"><view class="bc-primary bc-grow save" @tap="check()">核对并保存</view></view>
    <custom-panel v-if="preview" title="确认排班变化" @close="close">
      <view class="field-title"
        >{{ title }} ·
        {{ preview.restore ? '恢复每周排班' : rows.length ? rows.length + ' 个时段' : '全天休息' }}</view
      >
      <view class="bc-note">受影响预约 {{ preview.affected.length }} 笔，原安排保留，冲突交客服协调。</view>
      <view v-for="(s, i) in preview.affected" :key="i" class="bc-row">{{ s.time }} · {{ s.title }}</view>
      <view class="bc-primary confirm" :data-id="preview.id" @tap="confirm">确认保存</view>
    </custom-panel>
  </view>
  <view v-else-if="thirdAppearance" class="care-page care-third">
    <view class="care-header"><custom-page-header back title="编辑时段" /></view>
    <custom-page-status compact theme-class="care-state" kind="empty" title="当前无法编辑，请从我的排班重新进入。" />
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <page-meta :page-style="confirmOpen ? 'overflow:hidden' : ''" />
  <view class="care-page bc" :class="[{ 'care-second': secondAppearance, 'care-third': thirdAppearance },
      (loading || error || routeInvalid || !ready || !editorView) ? 'care-empty-screen care-safe-end' : '']">
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="编辑排班" />
    </view>
    <view v-if="readbackWarning && !ready && error" class="bc-alert bc-spaced" role="alert">{{ readbackWarning }}</view>
    <custom-page-status
      v-if="loading"
      fill
      class="care-empty-panel"
      theme-class="care-state"
      kind="loading"
      title="正在读取排班…"
    />
    <custom-page-status
      v-else-if="error"
      fill
      class="care-empty-panel"
      theme-class="care-state"
      kind="error"
      :title="error"
      primary="重新加载"
      @primary="reloadEditor"
    />
    <custom-page-status
      v-else-if="routeInvalid"
      fill
      class="care-empty-panel"
      theme-class="care-state"
      kind="empty"
      title="排班参数无效"
      description="请从我的排班页面选择有效日期或每周星期后重新进入。"
      primary="返回排班"
      @primary="goBack"
    />
    <live-editor class="live-edit-content"
      v-else-if="ready && editorView"
      :editor="editorView"
      :draft-mode="draftMode"
      :draft-slots="draftSlots"
      :preview="previewView"
      :confirm-open="confirmOpen"
      :form-error="formError"
      :notice="notice"
      :notice-tone="noticeTone"
      :needs-verification="needsVerification"
      :previewing="previewing"
      :submitting="submitting"
      :reloading="reloading"
      :can-edit="canEdit"
      :second-appearance="!!secondAppearance"
      @mode="setMode"
      @add-slot="addSlot"
      @remove-slot="removeSlot"
      @start="setSlotStart"
      @end="setSlotEnd"
      @restrict="setSlotRestriction"
      @toggle-service="toggleSlotService"
      @remove-unknown="removeUnknownService"
      @preview="requestPreview"
      @open-confirm="openConfirm"
      @cancel-confirm="cancelConfirm"
      @confirm-save="confirmSave"
      @acknowledge="acknowledgeVerification"
      @reload="reloadEditor"
    />
    <custom-page-status
      v-else
      fill
      class="care-empty-panel"
      theme-class="care-state"
      kind="empty"
      title="当前暂不可编辑排班"
      primary="重新加载"
      @primary="reloadEditor"
    />
  </view>
  <!-- #endif -->
</template>
<style scoped>
/* #ifdef PEIZHEN_PREVIEW */
.review { overflow-wrap:anywhere; line-height:1.6; font-size:max(14px,27rpx); font-variant-numeric:tabular-nums; }
.summary { font-weight:650; font-size:max(15px,30rpx); }
.summary-slot { padding:14rpx 0; }
.summary-slot text:first-child { flex-shrink:0; }
.summary-slot text:last-child,.number { color:var(--care-muted); font-size:max(12px,24rpx); }
.summary-slot text:last-child { text-align:right; }
.count { padding:20rpx 0 0; border-top:1px solid var(--care-border); }
.count text,.hold { color:var(--care-link); }
.affected { padding:16rpx 20rpx; border-radius:12rpx; background:#faf8f6; margin-top:12rpx; }
.affected view:first-child { font-weight:600; }
.review .confirm { margin-top:28rpx; }
.care-third .from .bc-line, .care-third .to .bc-line {
  border:none; border-radius:14rpx; background:var(--care-tint); font-size:16px; font-weight:600;
}
.care-third .bc-row .bc-link { display:flex; align-items:center; min-height:44px; white-space:nowrap; }
.care-third .summary-slot { border-color:var(--care-border); }
/* #endif */
</style>
