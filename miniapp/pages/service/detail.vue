<script setup>
// #ifdef PEIZHEN_PREVIEW
import DetailThird from './components/detail_third.vue'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { careIcons } from '@/config/care-icons.js'
import { computed, ref, watch, nextTick } from 'vue'
import { onLoad, onShow, onPullDownRefresh, onUnload } from '@dcloudio/uni-app'
import { catalog, region, refreshCatalog, preview, startPreview, error } from '@/store/catalog.js'
import { configurationStatus } from '@/store/app-configuration.js'
import { bookingWindow, serviceDuration } from '@/utils/catalog.js'

import { redemptionChoices } from '@/utils/booking.js'
import { go, requireUser, saved, toggleSave, selectableWorkers, businessTime, owner, user, refreshPeople, toast } from '@/store/local.js'
const person = ref('')
const panel = ref('')
const failedImage = ref(false)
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
const description = computed(() => item.value?.desc)
const included = computed(() => item.value?.includes || [])
const processSteps = computed(() => item.value?.process || [])
const checkIcon = computed(() => careIcons.check)
const duration = computed(() => item.value && serviceDuration(item.value))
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
import { computed } from 'vue'
import { onPullDownRefresh } from '@dcloudio/uni-app'
import { useServiceBrowser } from './browser.js'
import { formatMinutes } from '@/utils/catalog.js'
import { money } from '@/utils/format.js'

const { area, item, status, maxDays, retry, refresh } = useServiceBrowser('detail')
const lines = value => value?.split(/\r?\n/).map(line => line.trim()).filter(Boolean) || []
const description = computed(() => item.value?.intro)
const included = computed(() => lines(item.value?.included))
const processSteps = computed(() => lines(item.value?.steps))
const checkIcon = '/static/services/check.svg'
onPullDownRefresh(async () => {
  try { await refresh() } finally { uni.stopPullDownRefresh() }
})
// #endif
</script>

<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <view class="care-page" :class="{ 'care-second': secondAppearance, 'detail-third': thirdAppearance }">
    <view class="care-header"><custom-page-header :title="thirdAppearance && item && !error && item.name.length <= 7 ? item.name + ' · 服务详情' : '服务详情'" :inverse="!secondAppearance && !thirdAppearance" back /></view>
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
  <view class="care-page directory-page">
    <view class="care-header"><custom-page-header title="服务详情" inverse back /></view>
    <custom-page-status v-if="status" theme-class="care-state" :kind="status.action ? 'page' : 'loading'" :title="status.title"
      :primary="status.action" @primary="retry" />
    <template v-else-if="area && item">
  <!-- #endif -->
      <view class="dhero">
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <image v-if="!secondAppearance" class="dlogo" src="/static/care/watermark.png" />
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <image class="dlogo" src="/static/services/canopy.svg" />
        <!-- #endif -->
        <view class="detail-top">
          <!-- #ifdef PEIZHEN_PREVIEW -->
          <image v-if="item.photo && !failedImage" @error="failedImage = true" class="cover" :src="item.photo" mode="aspectFill" />
          <view v-else class="cover bc-empty-photo">暂无图片</view>
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          <image class="cover" mode="aspectFill" aria-hidden="true"
            :src="item.locationType === 'home' ? '/static/services/home.svg' : '/static/services/hospital.svg'" />
          <!-- #endif -->
          <view class="title-copy">
            <view class="dname">{{ item.name }}</view>
            <view v-if="description" class="ddesc">{{ description }}</view>
          </view>
        </view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view class="conditions">{{ reason || (region + ' · ' + booking.advance) }}</view>
        <view v-if="secondAppearance && !reason" class="match" hover-class="bc-press" @tap="pickPerson">
          <text>服务人员</text>
          <text class="who">{{ selected ? '指定 ' + selected.name : person ? '原人员不可约，请重选' : '平台安排' }} ›</text>
        </view>
        <view v-else-if="person && !reason" class="dtag" @tap="person = ''">{{ selected ? '指定 ' + selected.name + ' · 改为平台安排' : '当前人员不可约 · 重新选择或改为平台安排' }}</view>
        <view v-if="closedSale && owner && !cards.length" class="conditions">当前账号暂无可用的对应次卡</view>
        <view v-if="item.tag"  class="dtag">{{ item.tag }}</view>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view class="conditions">{{ area.path }} · {{ item.locationType === 'home' ? '上门' : '到院' }}</view>
        <!-- #endif -->
      </view>
      <view v-if="included.length" class="bc-card">
        <view class="dt">服务包含</view>
        <view v-for="(line,i) in included" :key="i" class="dinc"><image class="art" :src="checkIcon" />{{ line }}</view>
      </view>
      <view v-if="processSteps.length" class="bc-card">
        <view class="dt">服务流程</view>
        <view v-for="(line,i) in processSteps" :key="i" class="dstep"><view class="dn">{{ i + 1 }}</view>{{ line }}</view>
      </view>
      <view class="bc-card">
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view class="dt">温馨提示</view><view class="dnotice">{{ item.notice }}</view>
        <view v-if="!reason" class="dnotice">{{ booking.range }}{{ booking.start }}</view>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view class="dt">预约须知</view>
        <view class="dnotice">{{ item.requiresPresence ? '需服务对象本人参加' : '无需服务对象本人参加' }}</view>
        <view v-if="!maxDays" class="dnotice">暂未开放新预约</view>
        <view v-else class="dnotice">{{ item.advance ? item.advance + '，' : '' }}最远可约到 {{ maxDays }} 天后，具体以排班为准。</view>
        <view v-if="item.notice" class="dnotice">{{ item.notice }}</view>
        <!-- #endif -->
      </view>
      <view class="bc-card">
        <view class="dt">费用说明</view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view class="dnotice"><text v-if="duration">{{ item.perVisit ? '按次收费，' + duration + '，仅用于排班' : '包含' + duration + '服务' }}。</text>{{ item.extra ? '双方同意后可加时，每小时' + item.extra + '元，按小时计费。' : '不支持加时，不收取加时费。' }}</view>
        <view class="dnotice">服务费不含{{ item.category === 'sharedchild' ? '代购物品、门票及交通费' : '挂号、检查、药品、停车和寄送费用' }}，发生时请直接付给收费方，平台和服务人员不垫付。</view>
        <custom-consultation><view class="dcall"><image class="art" :src="careIcons.support" />有任何疑问，联系客服<text class="dar">›</text></view></custom-consultation>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view v-if="item.excluded" class="dnotice">不含{{ item.excluded }}</view>
        <view v-if="item.overtime" class="dnotice">双方确认后可加时，每{{ formatMinutes(item.overtime.unitMinutes) }} ¥{{ money(item.overtime.unitCents) }}。</view>
        <view class="dnotice">{{ item.feeNotice }}</view>
        <!-- #endif -->
      </view>
      <view class="dspace" />
      <view class="dbuy">
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view class="dp"><view><text class="small">¥</text><text class="b">{{ item.price }}</text><text class="du">/{{ item.unit }}</text></view><view class="dps">{{ !duration ? '时长待确认' : item.perVisit ? duration : '含' + duration + '服务' }}</view></view>
        <view class="favorite" aria-role="button" @tap="toggleSave('s:' + id)"><text class="star bc-star" :class="{ filled: saved('s:' + id) }" aria-hidden="true" />{{ saved('s:' + id) ? '已收藏' : '收藏' }}</view>
        <view class="dbtn" aria-role="button" :aria-disabled="!!reason && !redeem" :class="{ disabled: reason && !redeem }" hover-class="pressed" @tap="book">{{ action }}</view>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view class="dp">
          <view class="rate">
            <view><text class="small">¥</text><text class="b">{{ item.price }}</text></view>
            <text v-if="item.original" class="original">¥{{ item.original }}</text>
          </view>
          <view class="dps">{{ item.duration }}</view>
        </view>
        <view class="consult-action">
          <custom-consultation><view class="dbtn">在线客服</view></custom-consultation>
        </view>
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
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
    </template>
  </view>
  <!-- #endif -->
</template>

<style scoped>
.dhero { position:relative; background:linear-gradient(145deg,var(--care-brand),#123d30 25%,var(--care-accent)); padding:20px 16px; color:white; overflow:hidden; }
.dhero .dname { font-size:22px; font-weight:700; letter-spacing:1px; }
.dhero .ddesc { font-size:13px; color:#ebf8ef; line-height:1.5; margin-top:5px; }
.bc-card .dt { font-size:16px; font-weight:650; color:var(--care-brand); padding-left:9px; border-left:3px solid var(--care-gold); margin-bottom:14px; }
.dnotice { font-size:13px; color:#435e50; line-height:1.75; margin-top:7px; }
/* #ifndef PEIZHEN_PREVIEW */
.directory-page { overflow-wrap:anywhere; }
.bc-card { background:var(--care-card); border-radius:var(--care-radius); box-shadow:var(--care-shadow); margin:11px var(--care-gutter); padding:15px 14px; }
.dnotice,.ddesc { white-space:pre-wrap; }
.original { color:var(--care-muted); font-size:12px; text-decoration:line-through; }
.directory-page .dbuy { gap:12px; }
.directory-page .dbuy .dp { min-width:0; }
.consult-action { flex:0 0 40%; }
.rate { display:flex; flex-wrap:wrap; column-gap:8px; align-items:baseline; line-height:1.12; }
/* #endif */
/* #ifdef PEIZHEN_PREVIEW */
.detail-third { --care-background:#f4f5f9; --care-text:#282d30; --care-muted:#657075; --care-link:#177e81; --care-action:#ed762f; }
.detail-third .care-header { background:white; }
.detail-third .bc-link { color:#177e81; }
/* #endif */
.dhero .dlogo { position:absolute; right:-30px; top:-20px; width:150px; height:150px; opacity:.12; pointer-events:none }
.dhero .dtag { display:inline-block; margin-top:10px; font-size:10px; color:#FFF0D2; background:rgba(201,160,99,.35); border:1px solid rgba(228,199,154,.6); padding:3px 10px; border-radius:12px }
.dinc { display:flex; align-items:center; font-size:14px; color:#3f594c; margin-top:10px; }
.dinc .art { width:15px; height:15px; margin-right:8px; margin-top:1px; flex-shrink:0 }
.dstep { display:flex; align-items:center; font-size:14px; color:#3f594c; margin-bottom:14px; position:relative; }
.dstep:last-child { margin-bottom:0 }
.dstep .dn { width:22px; height:22px; border-radius:50%; background:#E4F1E9; color:var(--care-accent); font-size:11px; font-weight:700; display:flex; align-items:center; justify-content:center; margin-right:10px; flex-shrink:0 }
.dcall { display:flex; align-items:center; padding-top:14px; margin-top:12px; border-top:1px dashed #dce7df; font-size:13px; color:#16775d; }
.dcall .art { width:15px; height:15px; margin-right:6px }
.dcall .dar { margin-left:auto }
.dspace { height:66px }
.dbuy { position:absolute; left:0; right:0; bottom:0; height:60px; background:#fff; display:flex; align-items:center; padding:0 14px; border-top:1px solid var(--care-border); box-shadow:0 -4px 14px rgba(18,61,48,.06) }
.dbuy .dp { flex:1 }
.dbuy .dp .b { font-size:22px; color:#D96B3B; font-weight:700 }
.dbuy .dp .small { font-size:12px; color:#D96B3B }
.dbuy .dp .du { color:var(--care-muted); font-size:12px; margin-left:3px; }
.dbuy .dp .dps { font-size:11px; color:var(--care-muted); }
.dbuy .dbtn { background:var(--care-action); color:#fff; font-size:15px; font-weight:600; padding:12px 0; min-width:40%; border-radius:24px; text-align:center; }
.dbuy { position:fixed; height:calc(60px + env(safe-area-inset-bottom)); padding-bottom:env(safe-area-inset-bottom); }
.dspace { height:calc(66px + env(safe-area-inset-bottom)); }
.favorite { display:flex; align-items:center; justify-content:center; flex-direction:column; color:var(--care-accent); font-size:10px; margin-right:10px; width:44px; height:44px; }
.favorite .star { font-size:19px; }
.dbtn { transition:transform .12s; }
.dbuy .disabled { background:#74887d; }
.pressed { transform:scale(.97); }
@media (prefers-reduced-motion: reduce) { .dbtn { transition:none; } }
.detail-top { display:flex; align-items:center; gap:14px; position:relative; }
.cover { width:78px; height:78px; flex:none; border-radius:14px; background:#e4f1e9; }
.title-copy { min-width:0; }
.conditions { position:relative; font-size:12px; color:#ffebc8; margin-top:15px; }
/* #ifdef PEIZHEN_PREVIEW */
.dstep:not(:last-child)::after { content:""; position:absolute; height:14px; width:1px; left:11px; top:100%; background:#cfe6d9; }
.care-second .dhero { margin:20rpx; border-radius:var(--care-radius); color:var(--care-text); background:white; padding:24rpx; }
.care-second .dname { color:var(--care-text); font-size:34rpx; }
.care-second .conditions,.care-second .ddesc,.care-second .dnotice,.care-second .dps { color:var(--care-muted); }
.care-second .dtag,.care-second .dcall { background:var(--care-tint); color:var(--care-link); border-radius:8rpx; }
.care-second .dt,.care-second .dinc,.care-second .dstep,.care-second .favorite { color:var(--care-text); }
.care-second .dn,.care-second .dbtn { background:var(--care-action); border-radius:9rpx; }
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
/* #endif */
</style>
