<script setup>
import { computed, ref, watch } from 'vue'
// #ifdef PEIZHEN_PREVIEW
import { formatMinutes } from '@/utils/catalog.js'
// #endif

const props = defineProps({
  byline: String, groups: Array, category: [String, Number], status: Object, region: String, switchable: Boolean,
  failed: Boolean, loading: Boolean, picking: Boolean, fill: Boolean,
})
const emit = defineEmits(['choose', 'retry', 'orders', 'group', 'service', 'pick', 'close'])
const active = computed(() => props.groups.find(g => g.id === props.category) || props.groups[0])
// 选中的分类排到最前，其他分类仍可连续往下看。
const sections = computed(() => active.value
  ? [active.value, ...props.groups.filter(group => group !== active.value)] : [])
// #ifdef PEIZHEN_PREVIEW
function timing(item) { return item.reason || (item.perVisit ? '按次服务' : '服务时间 ' + item.duration) }
const entries = computed(() => sections.value.flatMap(group => group.items))
const pickLabel = computed(() => entries.value.some(item => !item.reason) ? '选择项目预约'
  : entries.value.some(item => item.offSale && !item.stopped) ? '查看旧卡兑换项目' : '')
const extraFees = computed(() => entries.value
  .filter(item => item.extra && !item.perVisit && !item.stopped))
// #endif
// #ifndef PEIZHEN_PREVIEW
function timing(item) { return item.duration }
// #endif
const missing = ref({})
watch(() => props.groups, () => { missing.value = {} })
</script>

<template>
  <view class="price-guide" :class="{ 'care-empty-slot': fill }">
    <view class="banner">
      <image src="/static/care/guide.png" class="guide" mode="aspectFit" />
      <view class="byline">{{ byline }}</view>
      <view class="slogan">“陪诊服务<view class="slogan-sub">价格清单”</view></view>
    </view>
    <view class="directory">
      <view v-if="active" class="categories">
        <view v-for="group in groups" :key="group.id" class="category" :class="{ active: active.id === group.id }"
          aria-role="tab" :aria-selected="active.id === group.id" hover-class="pressed" @tap="emit('group', group.id)">
          <image v-if="active.id === group.id" class="curve" src="/static/care/c-curve.svg" />
          <text class="category-label">{{ group.name }}</text>
        </view>
      </view>
      <view class="city-row" :aria-role="switchable ? 'button' : 'text'" @tap="switchable && emit('choose')">
        <text class="city-label">服务地区</text><text class="city">{{ region || (switchable ? '请选择' : status?.action || loading ? '' : '暂无开放地区') }}</text>
        <text class="switch" v-if="switchable">切换城市 ›</text>
      </view>
    </view>
    <view v-if="fill" class="empty-panel care-empty-slot">
      <custom-page-status class="care-empty-slot" fill theme-class="care-state" art="service"
        :kind="status?.kind || (status?.action ? 'error' : 'empty')"
        :title="status?.title || '当前地区暂无服务'" :primary="status?.action" @primary="emit('retry')" />
    </view>
    <view v-else-if="status" class="empty">{{ status.title }}<button v-if="status.action" class="empty-action" @tap="emit('retry')">{{ status.action }}</button></view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <view v-else-if="failed" class="empty">暂时无法读取服务价格<button class="empty-action" @tap="emit('retry')">重新加载</button></view>
    <view v-else-if="!region" class="empty">
      {{ switchable ? '按实际服务地点选择城市' : '暂未开放预约，已有订单仍可查看' }}
      <button v-if="switchable" class="empty-action" @tap="emit('choose')">选择城市</button>
      <button v-else class="empty-action" @tap="emit('orders')">查看订单</button>
    </view>
    <view v-else-if="loading" class="empty">正在加载价格…</view>
    <!-- #endif -->
    <view v-for="group in sections" v-else :key="group.id" class="section">
      <view class="heading">{{ group.name }}</view>
      <view class="items">
        <view v-if="!group.items.length" class="absent">此分类暂无服务</view>
        <view v-for="item in group.items" :key="item.id" class="entry" aria-role="button" hover-class="pressed"
          @tap="emit('service', item.id)">
          <image v-if="item.photo && missing[item.id] !== item.photo" class="pic" :key="item.photo" :src="item.photo" mode="aspectFill"
            :data-photo="item.photo" @error="missing[item.id] = $event.currentTarget.dataset.photo" />
          <view v-else class="pic missing-photo" aria-hidden="true"><view class="picture-frame" /></view>
          <view class="copy">
            <view class="name">{{ item.name }}</view>
            <view class="timing" :class="{ warn: item.reason }">{{ timing(item) }}</view>
          </view>
          <view class="cost">
            <view><text class="money">{{ item.price }}</text> 元{{ item.unit ? '/' + item.unit : '' }}</view>
            <text v-if="(item.browseOnly ? item.originalPriceCents > item.priceCents : item.original > item.price) && !item.reason" class="original">原价 ¥{{ item.original }}</text>
          </view>
        </view>
      </view>
    </view>
  </view>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <view v-if="entries.length" class="tips">
    <view class="plus">加时收费</view>
    <view v-for="item in extraFees" :key="item.id">{{ item.name }}加时 {{ item.extra }} 元 / {{ formatMinutes(item.extraUnitMinutes) }}，须双方确认后另付。</view>
    <view>{{ extraFees.length ? '其余项目不支持付费加时。' : '当前项目不支持付费加时。' }}</view>
    <view>以上为服务基础价，优惠和用卡以确认订单为准。</view>
  </view>
  <template v-if="pickLabel">
    <view class="spacer" />
    <view class="bar"><button class="pick" hover-class="pressed" @tap="emit('pick')">{{ pickLabel }}</button></view>
    <custom-panel v-if="picking" title="选择服务项目" @close="emit('close')">
      <view v-for="group in sections" :key="group.id">
        <view v-if="group.items.length" class="pick-group">{{ group.name }}</view>
        <view v-for="item in group.items" :key="item.id" class="pick-item" @tap="emit('service', item.id)">
          <view>{{ item.name }}<view v-if="item.reason" class="timing warn">{{ item.reason }}</view></view>
          <text class="pick-price">{{ item.price }} 元/{{ item.unit }} ›</text>
        </view>
      </view>
    </custom-panel>
  </template>
  <!-- #endif -->
</template>

<style scoped>
.price-guide { background:linear-gradient(155deg,#fff2c5 0,#fff7df 155rpx,#dbf4ee 500rpx,var(--care-background) 940rpx); padding:0 var(--care-gutter) var(--care-gutter); border-radius:0 0 24rpx 24rpx; }
.banner { position:relative; overflow:hidden; height:304rpx; padding:49rpx 30rpx 0; box-sizing:border-box; }
.banner::before { content:''; position:absolute; right:-40rpx; top:0; width:340rpx; height:340rpx; background:radial-gradient(circle,#fffce2,transparent 72%); }
.guide { position:absolute; top:21rpx; right:6rpx; height:350rpx; width:322rpx; }
.byline { color:var(--care-link); max-width:55%; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; font-size:25rpx; font-weight:600; letter-spacing:5rpx; margin-bottom:20rpx; }
.slogan { font-weight:900; font-size:59rpx; line-height:1.17; letter-spacing:-2rpx; transform:skewX(-9deg); color:#123e40; }
.slogan .slogan-sub { padding-left:80rpx; }
.directory,.items,.empty { background:white; border-radius:22rpx; overflow:hidden; }
.directory { padding-bottom:24rpx; }
.empty-panel { margin-top:var(--care-gutter, 20rpx); background:white; border-radius:22rpx; overflow:hidden; }
.categories { background:var(--care-rail); display:flex; }
.category { flex:1; min-height:44px; height:86rpx; font-size:max(13px,28rpx); color:white; position:relative; display:flex; align-items:center; justify-content:center; }
.category .category-label { position:relative; }
/* #ifndef PEIZHEN_PREVIEW */
.categories { overflow-x:auto; }
.category { min-width:max-content; padding:0 10rpx; }
/* #endif */
.curve { position:absolute; width:100%; height:100%; inset:0; }
.active { color:var(--care-link); font-weight:650; }
.category::after { content:''; position:absolute; height:3px; width:20px; border-radius:3px; background:var(--care-accent); bottom:5px; left:50%; opacity:0; transform:translateX(-50%) scaleX(.86); transition:opacity 100ms ease-out,transform 100ms ease-out; }
.active::after { opacity:1; transform:translateX(-50%); }
@media (prefers-reduced-motion: reduce) {
  .category::after { transition:none; transform:translateX(-50%); }
}
.active:first-child::before,.active:last-child::before { content:''; position:absolute; top:0; bottom:0; width:50%; background:white; }
.active:first-child::before { left:0; }
.active:last-child::before { right:0; }
.city-row { display:flex; align-items:center; margin:22rpx 28rpx 0; min-height:44px; padding:0 20rpx; border-radius:11rpx; background:#f8f8f7; font-size:max(12px,25rpx); gap:16rpx; }
.city-label,.switch { flex:none; color:var(--care-link); }
.switch { margin-left:auto; }
.city { overflow-wrap:anywhere; }
.heading { color:#163e3d; font-size:34rpx; font-weight:700; transform:skewX(-7deg); padding:20rpx 30rpx; }
.items { padding:5rpx 36rpx; box-shadow:0 6rpx 24rpx #155a5b0e; }
.entry,.pick-item { display:flex; align-items:center; min-height:136rpx; gap:22rpx; }
.pic.missing-photo { display:flex; align-items:center; justify-content:center; background:var(--care-tint, #e3f6f4); }
.picture-frame {
  position:relative; width:48%; height:42%; box-sizing:border-box; overflow:hidden;
  border:1.5px solid var(--care-accent, #198e88); border-radius:4px;
}
.picture-frame::before {
  content:''; position:absolute; left:12%; top:12%; width:22%; height:26%; border-radius:50%; background:var(--care-gold, #e5ad55);
}
.picture-frame::after {
  content:''; position:absolute; inset:18% 0 0; background:var(--care-accent, #198e88);
  clip-path:polygon(0 82%, 25% 46%, 42% 64%, 72% 8%, 100% 53%, 100% 100%, 0 100%);
}
.pic { flex:none; width:84rpx; height:84rpx; border-radius:50%; background:#f8f9f8; }
.copy { flex:1; min-width:0; padding:14rpx 0; overflow-wrap:anywhere; }
.name { font-weight:600; font-size:30rpx; }
.timing,.absent { margin-top:10rpx; color:#72757b; font-size:max(12px,24rpx); }
.warn { color:#af4c18; }
.absent,.empty { text-align:center; padding:42rpx 0; }
.empty { margin-top:22rpx; font-size:28rpx; }
.cost { text-align:right; flex:none; font-size:26rpx; color:#252326; font-variant-numeric:tabular-nums; }
.money { font-size:41rpx; font-weight:600; }
.original { color:#a0603c; border:1rpx dashed #d6a782; padding:0 6rpx; font-size:max(11px,21rpx); text-decoration:line-through; }
.tips { padding:43rpx 34rpx 48rpx; background:#f4f5f8; color:#65676c; font-size:max(12px,25rpx); text-align:center; line-height:1.75; }
.plus { font-size:31rpx; font-weight:650; color:#ca5c23; margin-bottom:12rpx; }
.spacer { height:144rpx; }
.bar { position:fixed; left:0; right:0; padding:35rpx 42rpx 13rpx; bottom:calc(max(49px,108rpx) + env(safe-area-inset-bottom)); background:white; border-radius:34rpx 34rpx 0 0; box-shadow:0 -4rpx 28rpx #4037110c; z-index:4; }
.pick,.empty .empty-action { border:0; line-height:max(44px,96rpx); font-size:35rpx; border-radius:var(--care-button-radius, 999px); color:white; background:var(--care-cta); }
.pressed { opacity:.72; }
.pick::after,.empty .empty-action::after { border:0; }
.empty .empty-action { width:60%; font-size:30rpx; margin-top:28rpx; background:var(--care-cta, linear-gradient(180deg,#0d817c,#076e6a)); box-shadow:var(--care-cta-shadow, none); }
.pick-item { min-height:104rpx; font-size:30rpx; justify-content:space-between; border-bottom:1px solid #eef1f1; }
.pick-group { font-size:26rpx; color:#956044; padding:15rpx 16rpx; background:#fff9e4; border-radius:12rpx; }
.pick-item .pick-price { flex:none; color:#ac501f; }
@media(max-width:340px) { .items { padding:5rpx 24rpx; } .entry { gap:16rpx; } }
</style>
