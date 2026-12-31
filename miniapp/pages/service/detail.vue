<script setup>
import { computed, ref, watch } from 'vue'
import { careIcons } from '@/config/care-icons.js'

const failedImage = ref(null)
import DetailThird from './components/detail_third.vue'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
const status = null
import { nextTick } from 'vue'
import { onLoad, onShow, onPullDownRefresh, onUnload } from '@dcloudio/uni-app'
import { catalog, region, refreshCatalog, preview, startPreview, error } from '@/store/catalog.js'
import { configurationStatus } from '@/store/app-configuration.js'
import { bookingWindow, serviceDuration } from '@/utils/catalog.js'

import { redemptionChoices } from '@/utils/booking.js'
import { go, requireUser, saved, toggleSave, selectableWorkers, businessTime, owner, user, refreshPeople, toast } from '@/store/local.js'
const person = ref('')
const panel = ref('')
const at = ref(businessTime())
function refresh() {
  at.value = businessTime()
  refreshPeople()
}
onShow(refresh)
const id = ref('')
const item = computed(() => preview.value && catalog.value?.items.find(row => row.id === id.value))
const booking = computed(() => bookingWindow(item.value, region.value, catalog.value?.days, at.value))
const reason = computed(() => booking.value.reason)
const candidates = computed(() => !item.value || reason.value ? [] : selectableWorkers({
  item: item.value, region: region.value, days: catalog.value.days, clockAt: at.value,
}))
const selected = computed(() => candidates.value.find(p => p.id === person.value))
const cards = computed(() => owner.value ? redemptionChoices(user.value, item.value, region.value, catalog.value?.days, at.value) : [])
const closedSale = computed(() => item.value?.offSale && !item.value.stopped)
const redeem = computed(() => closedSale.value && (!owner.value || !!cards.value.length))
function choose(id) {
  person.value = id
  panel.value = ''
}
function useCard(p) {
  refresh()
  panel.value = ''
  if (!requireUser()) return
  if (!cards.value.some(c => c.id === p.id)) return toast('权益已变化，请重新核对')
  go('booking/index', { id: id.value, pass: p.pass, group: p.group })
}
const action = computed(() => redeem.value ? (owner.value ? '使用旧卡预约' : '登录查看次卡')
  : reason.value ? '暂停预约' : person.value && !selected.value ? '重新选人' : '立即预约')
function pickPerson() {
  refresh()
  if (item.value && !reason.value) panel.value = '选择服务人员'
}
const duration = computed(() => item.value && serviceDuration(item.value))
const durationLabel = computed(() => !duration.value ? '时长待确认' : item.value.perVisit ? duration.value : '含' + duration.value + '服务')
const notes = computed(() => reason.value ? [] : [booking.value.range + booking.value.start])
const fees = computed(() => {
  if (!item.value) return []
  const row = item.value
  const time = !duration.value ? '' : (row.perVisit ? '按次收费，' + duration.value + '，仅用于排班' : '包含' + duration.value + '服务') + '。'
  return [
    time + (row.extra ? '双方同意后可加时，每小时' + row.extra + '元，按小时计费。' : '不支持加时，不收取加时费。'),
    '服务费不含' + (row.category === 'sharedchild' ? '代购物品、门票及交通费' : '挂号、检查、药品、停车和寄送费用') + '，发生时请直接付给收费方，平台和服务人员不垫付。',
  ]
})
function browse() {
  uni.switchTab({ url: '/pages/service/index' })
}
function book() {
  refresh()
  if (error.value || !item.value) return
  if (redeem.value) {
    if (requireUser()) panel.value = '选择可用次卡'
    return
  }
  if (reason.value) return toast(reason.value)
  if (person.value && !selected.value) {
    if (secondAppearance.value || thirdAppearance.value) panel.value = '选择服务人员'
    else go('people/index')
    return
  }
  if (requireUser()) go('booking/index', { id: id.value, person: person.value })
}
let viewed = false
let closed = false
onLoad(query => { id.value = query.id; person.value = query.person || '' })
onUnload(() => { closed = true })
watch(configurationStatus, startPreview, { immediate: true })
watch([item, error], async ([value]) => {
  if (!value || viewed || error.value) return
  await nextTick()
  if (closed || !item.value || error.value || viewed) return
  viewed = true
  console.info('本地详情浏览', value.id)
})
onPullDownRefresh(async () => {
  try { await refreshCatalog() } finally { uni.stopPullDownRefresh() }
})
// #endif
// #ifndef PEIZHEN_PREVIEW
import { onPullDownRefresh } from '@dcloudio/uni-app'
import { useServiceBrowser } from './browser.js'
import { useServiceFavorite } from './favorite.js'
import { appName } from '@/store/app-configuration.js'
import { formatMinutes } from '@/utils/catalog.js'
import { money } from '@/utils/format.js'

const { area, item, status, maxDays, retry, refresh, canBook, bookingRestriction: reason,
  bookingAction, openBooking } = useServiceBrowser('detail')
const {
  visible: favoriteVisible,
  favorite: isFavorite,
  label: favoriteLabel,
  disabled: favoriteDisabled,
  tap: tapFavorite,
  refresh: refreshFavorite,
} = useServiceFavorite({ item, area })
const error = false
const region = computed(() => area.value?.path)
const booking = computed(() => ({ advance: item.value?.advance, reason: reason.value }))
const durationLabel = computed(() => item.value?.duration)
const notes = computed(() => !item.value ? [] : [
  [item.value.locationType === 'home' ? '上门' : '到院', item.value.requiresPresence ? '需服务对象本人参加' : '无需服务对象本人参加'].join(' · '),
  reason.value || '最远可约到 ' + maxDays.value + ' 天后，具体以排班为准。',
])
const overtimeNote = computed(() => {
  const overtime = item.value?.overtime
  return overtime ? '双方确认后可加时，每' + formatMinutes(overtime.unitMinutes) + ' ¥' + money(overtime.unitCents) + '。' : '不支持加时，不收取加时费。'
})
const fees = computed(() => {
  if (!item.value) return []
  const { excluded, feeNotice } = item.value
  return [excluded && '不含' + excluded, overtimeNote.value, feeNotice].filter(Boolean)
})
onPullDownRefresh(async () => {
  try { await refresh(); await refreshFavorite() } finally { uni.stopPullDownRefresh() }
})
// #endif
watch(item, () => { failedImage.value = null })
</script>

<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <!-- #endif -->
  <view class="care-page" :class="{ 'care-empty-screen': !!status, 'care-safe-end': !!status, 'care-second': secondAppearance, 'detail-third': thirdAppearance }">
    <view class="care-header"><custom-page-header :title="thirdAppearance && item && !error && item.name.length <= 7 ? item.name + ' · 服务详情' : '服务详情'" :inverse="!secondAppearance && !thirdAppearance" back /></view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <custom-page-status v-if="error" theme-class="care-state" kind="error" title="服务加载失败"
      description="暂时无法获取项目详情，请稍后重试" primary="重新加载" @primary="refreshCatalog" />
    <custom-page-status v-else-if="!item && catalog" theme-class="care-state" kind="empty" title="项目已下架"
      description="可返回服务列表，查看其他可预约项目" primary="浏览服务" @primary="browse" />
    <view v-else-if="!item" class="care-message">正在加载服务…</view>
    <view v-else>
      <detail-third v-if="thirdAppearance" :item="item" :region="region" :booking="booking" :duration="duration"
        :person="person" :selected="selected ? selected.name : ''" :favorite="saved('s:' + id)"
        :action="action" :disabled="!!reason && !redeem" :no-cards="!!(closedSale && owner && !cards.length)"
        @save="toggleSave('s:' + id)" @book="book" @people="pickPerson" />
      <template v-else>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
    <custom-page-status v-if="status" fill class="care-empty-panel" theme-class="care-state" :kind="status.kind || (status.action ? 'error' : 'loading')" :title="status.title"
      :primary="status.action" @primary="retry" />
    <detail-third v-else-if="thirdAppearance && area && item" :item="item" :region="region" :booking="booking"
      :app-name="appName" :duration="durationLabel" :notes="notes" :overtime-note="overtimeNote"
      :favorite="isFavorite" :favorite-visible="favoriteVisible" :favorite-label="favoriteLabel"
      :favorite-disabled="favoriteDisabled" @save="tapFavorite" :action="bookingAction" :disabled="!canBook" @book="openBooking" />
    <template v-else-if="area && item">
  <!-- #endif -->
      <view class="dhero">
        <image v-if="!secondAppearance" class="dlogo" src="/static/care/watermark.png" />
        <view class="detail-top">
          <image v-if="item.photo && item.photo !== failedImage" :key="item.photo" :data-photo="item.photo"
            @error="failedImage = $event.currentTarget.dataset.photo" class="cover" :src="item.photo" mode="aspectFill" />
          <view v-else class="cover bc-empty-photo cover-missing">暂无图片</view>
          <view class="title-copy">
            <view class="dname">{{ item.name }}</view>
            <view v-if="item.desc" class="ddesc">{{ item.desc }}</view>
          </view>
        </view>
        <view class="conditions">{{ reason || (region + ' · ' + booking.advance) }}</view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view v-if="secondAppearance && !reason" class="match" hover-class="bc-press" @tap="pickPerson">
          <text>服务人员</text>
          <text class="who">{{ selected ? '指定 ' + selected.name : person ? '原人员不可约，请重选' : '平台安排' }} ›</text>
        </view>
        <view v-else-if="person && !reason" class="dtag" @tap="person = ''">{{ selected ? '指定 ' + selected.name + ' · 改为平台安排' : '当前人员不可约 · 重新选择或改为平台安排' }}</view>
        <view v-if="closedSale && owner && !cards.length" class="conditions">当前账号暂无可用的对应次卡</view>
        <!-- #endif -->
        <view v-if="item.tag" class="dtag">{{ item.tag }}</view>
      </view>
      <view v-if="item.includes && item.includes.length" class="bc-card">
        <view class="dt">服务包含</view>
        <view v-for="(line,i) in item.includes" :key="i" class="dinc"><image class="art" :src="careIcons.check" />{{ line }}</view>
      </view>
      <view v-if="item.process && item.process.length" class="bc-card">
        <view class="dt">服务流程</view>
        <view v-for="(line,i) in item.process" :key="i" class="dstep"><view class="dn">{{ i + 1 }}</view>{{ line }}</view>
      </view>
      <view class="bc-card">
        <view class="dt">温馨提示</view>
        <view v-if="item.notice" class="dnotice">{{ item.notice }}</view>
        <view v-for="(line,i) in notes" :key="i" class="dnotice">{{ line }}</view>
      </view>
      <view class="bc-card">
        <view class="dt">费用说明</view>
        <view v-for="(line,i) in fees" :key="i" class="dnotice">{{ line }}</view>
        <custom-consultation><view class="dcall"><image class="art" :src="careIcons.support" />有任何疑问，联系客服<text class="dar">›</text></view></custom-consultation>
      </view>
      <view class="dspace" />
      <view class="dbuy">
        <view class="dp">
          <view><text class="small">¥</text><text class="b">{{ item.price }}</text><text v-if="item.unit" class="du">/{{ item.unit }}</text><text v-if="item.browseOnly && item.original" class="original">¥{{ item.original }}</text></view>
          <view class="dps">{{ durationLabel }}</view>
        </view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view class="favorite" aria-role="button" @tap="toggleSave('s:' + id)"><text class="star bc-star" :class="{ filled: saved('s:' + id) }" aria-hidden="true" />{{ saved('s:' + id) ? '已收藏' : '收藏' }}</view>
        <view class="dbtn" aria-role="button" :aria-disabled="!!reason && !redeem" :class="{ disabled: reason && !redeem }" hover-class="pressed" @tap="book">{{ action }}</view>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view v-if="favoriteVisible" class="favorite" aria-role="button" :aria-disabled="favoriteDisabled" @tap="tapFavorite"><text class="star bc-star" :class="{ filled: isFavorite }" aria-hidden="true" />{{ favoriteLabel }}</view>
        <view class="dbtn" aria-role="button" :aria-disabled="!canBook" :class="{ disabled: !canBook }" hover-class="pressed" @tap="openBooking">{{ bookingAction }}</view>
        <!-- #endif -->
      </view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      </template>
      <custom-panel v-if="panel" :second="secondAppearance" :title="panel" @close="panel = ''">
        <template v-if="panel === '选择服务人员'">
          <view class="bc-row platform" hover-class="bc-press" @tap="choose('')">由平台安排<text class="bc-link">{{ person ? '选择' : '✓ 已选' }}</text></view>
          <view v-if="!candidates.length" class="bc-note">当前地区暂无可指定人员，可由平台按地点和时段匹配。</view>
          <view v-for="p in candidates" :key="p.id" class="bc-row candidate" hover-class="bc-press" @tap="choose(p.id)">
            <view class="bc-grow">{{ p.name }}<view class="bc-note">{{ p.title ? p.title + ' · ' : '' }}{{ p.district || region }}</view></view>
            <text class="bc-link">{{ p.id === person ? '✓ 已选' : '指定' }}</text>
          </view>
        </template>
        <template v-else>
          <view class="bc-note">项目已停售，仅可使用有效次卡。预约时还须核对所选时段。</view>
          <view v-for="c in cards" :key="c.id" class="bc-row redeem" @tap="useCard(c)">
            <view class="bc-grow">{{ c.label }}<view class="bc-note">{{ c.info }}</view></view>
            <text class="bc-link">选择 ›</text>
          </view>
        </template>
      </custom-panel>
    </view>
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    </template>
    <!-- #endif -->
  </view>
</template>

<style scoped>
.dhero { position:relative; background:linear-gradient(145deg,var(--care-brand),#123d30 25%,var(--care-accent)); padding:20px 16px; color:white; overflow:hidden; }
.dhero .dname { font-size:22px; font-weight:700; letter-spacing:1px; }
.dhero .ddesc { font-size:13px; color:#ebf8ef; line-height:1.5; margin-top:5px; }
.bc-card .dt { font-size:16px; font-weight:650; color:var(--care-brand); padding-left:9px; border-left:3px solid var(--care-gold); margin-bottom:14px; }
.dnotice { font-size:13px; color:#435e50; line-height:1.75; margin-top:7px; }
/* #ifndef PEIZHEN_PREVIEW */
.care-page { overflow-wrap:anywhere; }
.dnotice,.ddesc { white-space:pre-wrap; }
.original { margin-left:8px; color:var(--care-muted); font-size:12px; text-decoration:line-through; }
/* #endif */
.detail-third { --care-background:#f4f5f9; --care-text:#282d30; --care-muted:#657075; --care-link:#096a69; --care-action:#087772; --care-brand:#0a7776; --care-accent:#19928e; --care-price:#bf4e1c; --care-tint:#e8f7f5; --care-status-action:#087772; --care-cta:linear-gradient(180deg,#0d817c,#076e6a); --care-cta-shadow:inset 0 1px 0 rgba(255,255,255,.18),0 2px 6px rgba(8,119,114,.2); }
.detail-third .care-header { background:white; }
.detail-third .bc-link { color:var(--care-link); }
.dhero .dlogo { position:absolute; right:-30px; top:-20px; width:150px; height:150px; opacity:.12; pointer-events:none }
.dhero .dtag { display:inline-block; margin-top:10px; font-size:10px; color:#FFF0D2; background:rgba(201,160,99,.35); border:1px solid rgba(228,199,154,.6); padding:3px 10px; border-radius:12px }
.dinc { display:flex; align-items:center; font-size:14px; color:#3f594c; margin-top:10px; }
.dinc .art { width:15px; height:15px; margin-right:8px; margin-top:1px; flex-shrink:0 }
.dstep { display:flex; align-items:center; font-size:14px; color:#3f594c; margin-bottom:14px; position:relative; }
.dstep:last-child { margin-bottom:0 }
.dstep .dn { width:22px; height:22px; border-radius:50%; background:#E4F1E9; color:var(--care-accent); font-size:11px; font-weight:700; display:flex; align-items:center; justify-content:center; margin-right:10px; flex-shrink:0 }
.dcall { display:flex; align-items:center; padding-top:14px; margin-top:12px; border-top:1px dashed #dce7df; font-size:13px; color:var(--care-link, #126349); }
.dcall .art { width:15px; height:15px; margin-right:6px }
.dcall .dar { margin-left:auto }
.dspace { height:66px }
.dbuy { position:absolute; left:0; right:0; bottom:0; height:60px; background:#fff; display:flex; align-items:center; padding:0 14px; border-top:1px solid var(--care-border); box-shadow:0 -4px 14px rgba(18,61,48,.06) }
.dbuy .dp { flex:1 }
.dbuy .dp .b { font-size:22px; color:var(--care-price, #b64f1d); font-weight:700 }
.dbuy .dp .small { font-size:12px; color:var(--care-price, #b64f1d) }
.dbuy .dp .du { color:var(--care-muted); font-size:12px; margin-left:3px; }
.dbuy .dp .dps { font-size:11px; color:var(--care-muted); }
.dbuy .dbtn { background:var(--care-cta, linear-gradient(135deg,#217a5e,#104d40)); box-shadow:var(--care-cta-shadow, none); color:#fff; font-size:15px; font-weight:600; padding:12px 0; min-height:44px; box-sizing:border-box; min-width:40%; border-radius:var(--care-button-radius, 999px); text-align:center; }
.dbuy { position:fixed; height:calc(60px + env(safe-area-inset-bottom)); padding-bottom:env(safe-area-inset-bottom); }
.dspace { height:calc(66px + env(safe-area-inset-bottom)); }
.favorite { display:flex; align-items:center; justify-content:center; flex-direction:column; color:var(--care-accent); font-size:10px; margin-right:10px; width:44px; height:44px; }
.favorite .star { font-size:19px; }
.dbtn:not(.disabled) { transition:opacity 110ms cubic-bezier(.2,.8,.2,1),transform 110ms cubic-bezier(.2,.8,.2,1); }
.dbuy .disabled { background:#74887d; box-shadow:none; }
.dbtn:not(.disabled).pressed { opacity:.72; transform:scale(.985); }
@media (prefers-reduced-motion: reduce) {
  .dbtn:not(.disabled) { transition:none; }
  .dbtn:not(.disabled).pressed { transform:none; }
}
.detail-top { display:flex; align-items:center; gap:14px; position:relative; }
.cover { width:78px; height:78px; flex:none; border-radius:14px; background:#e4f1e9; }
.title-copy { min-width:0; }
.conditions { position:relative; font-size:12px; color:#ffebc8; margin-top:15px; }
.dstep:not(:last-child)::after { content:""; position:absolute; height:14px; width:1px; left:11px; top:100%; background:#cfe6d9; }
.care-second .dhero { margin:20rpx; border-radius:var(--care-radius); color:var(--care-text); background:white; padding:24rpx; }
.care-second .dname { color:var(--care-text); font-size:34rpx; }
.care-second .conditions,.care-second .ddesc,.care-second .dnotice,.care-second .dps { color:var(--care-muted); }
.care-second .dtag,.care-second .dcall { background:var(--care-tint); color:var(--care-link); border-radius:8rpx; }
.care-second .dt,.care-second .dinc,.care-second .dstep,.care-second .favorite { color:var(--care-text); }
.care-second .dn { background:var(--care-action); border-radius:9rpx; }
.care-second .dt { border-left-color:var(--care-accent, #ef792b); }
.care-second .art { filter:brightness(0) saturate(100%) invert(53%) sepia(91%) saturate(1600%) hue-rotate(344deg); }
.care-second .dp,.care-second .b { color:var(--care-price); }
.care-second .disabled { background:#aaa; }
.care-second .dstep .dn { color:white; }
.care-second .dhero .dtag { color:var(--care-link); background:var(--care-tint); }
.match { display:flex; align-items:center; justify-content:space-between; gap:16rpx; min-height:44px; border-top:1px solid var(--care-border); margin:20rpx 0 -14rpx; font-size:26rpx; }
.match text:first-child,.candidate .bc-link { flex:none; }
.who { text-align:right; color:var(--care-link); overflow-wrap:anywhere; }
.care-second .cover { width:158rpx; height:158rpx; border-radius:10rpx; background:var(--care-tint); }
.care-second .dname { overflow-wrap:anywhere; }
.care-second .dcall { padding:22rpx; border:0; }
.care-second .dbuy { box-shadow:none; z-index:5; }
.care-second .dp .b,.care-second .dp .small { color:var(--care-price); }
</style>
