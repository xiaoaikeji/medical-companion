<script setup>
import { computed, ref, watch } from 'vue'

const props = defineProps({
  appName: String, banner: Object, scenarios: Array, showRecruitment: Boolean, applied: Boolean,
  region: String, regions: Array, provinces: Object, choosing: Boolean, unopened: String,
  category: String, tabs: Array, cards: Array, failed: Boolean, loading: Boolean,
})
const emit = defineEmits([
  'choose', 'confirm', 'cancel', 'scenario', 'orders', 'select', 'service', 'retry',
  'prices', 'join', 'plans', 'shared', 'people', 'feedback',
])
const title = computed(() => props.appName.length > 7 ? props.appName.slice(0, 6) + '…' : props.appName)
const canChoose = computed(() => props.regions.length > 1)
const cityText = computed(() => props.region || props.unopened || (canChoose.value ? '选城市' : '未开通'))
const missing = ref({})
watch(() => props.cards, () => { missing.value = {} })

// 滚动只改弹层草稿，确认时按当前开放的城市名交还原选区动作。
const groups = computed(() => {
  const options = new Map()
  for (const city of props.regions) {
    const name = props.provinces[city] || '其他地区'
    if (!options.has(name)) options.set(name, [])
    options.get(name).push(city)
  }
  return Array.from(options, ([name, cities]) => ({ name, cities }))
})
const indices = ref([0, 0])
const moving = ref(false)
const cityList = computed(() => groups.value[indices.value[0]]?.cities || [])
const selected = computed(() => cityList.value[indices.value[1]])
watch(() => props.choosing, visible => {
  moving.value = false
  if (!visible) return
  const row = Math.max(0, groups.value.findIndex(group => group.cities.includes(props.region)))
  indices.value = [row, Math.max(0, groups.value[row]?.cities.indexOf(props.region) ?? 0)]
}, { immediate: true })
function roll({ detail }) {
  const [province, city] = detail.value
  if (!props.choosing || !groups.value[province]) return
  indices.value = [province, province === indices.value[0] ? city : 0]
}
function confirm() {
  if (props.choosing && canChoose.value && !moving.value && selected.value) emit('confirm', selected.value)
}
</script>

<template>
  <view class="third-home">
    <view class="nav"><custom-page-header :title="title" /></view>
    <view class="wash" :class="{ loading: loading && !failed }">
      <view class="mast">
        <view class="city" :aria-role="canChoose ? 'button' : 'text'" :aria-label="cityText"
          hover-class="press" @tap="canChoose && emit('choose')">
          <view class="pin" /><text>{{ cityText }}</text><view v-if="canChoose" class="caret" />
        </view>
        <text class="wordmark">{{ appName }}</text>
        <view v-if="regions.length" class="prices" aria-role="button" hover-class="press" @tap="emit('prices')"><text class="coin">¥</text>服务价格</view>
      </view>
      <template v-if="banner">
        <swiper class="carousel" :circular="showRecruitment" :duration="280">
          <swiper-item v-if="showRecruitment">
            <view class="poster recruit" aria-role="button" hover-class="press" @tap="emit('join')">
              <view class="ribbon" />
              <image class="guide" src="/static/care/guide.png" mode="aspectFit" />
              <view class="poster-copy">
                <view class="lead">小艾陪诊师</view>
                <view class="accent">{{ applied ? '申请进度' : '入驻申请' }}</view>
                <view class="subtitle">{{ applied ? '查看本次申请进度' : '了解要求 · 提交资料' }}</view>
              </view>
              <view class="seal">{{ applied ? '查看' : '加入' }}</view>
            </view>
          </swiper-item>
          <swiper-item>
            <view class="poster family" aria-role="button" hover-class="press" @tap="emit('shared')">
              <image class="family-art" mode="aspectFill" src="/static/care/shared.png" />
              <view class="family-copy">为家人预约<view>长者陪伴</view></view>
              <view class="seal">查看</view>
            </view>
          </swiper-item>
        </swiper>
        <view class="quick">
          <view class="entry">
            <custom-consultation label="在线咨询">
              <view class="contact" hover-class="press">
                <image src="/static/care/c-chat.svg" />在线咨询<text>联系平台</text>
              </view>
            </custom-consultation>
          </view>
          <view class="entry plan" hover-class="press" aria-role="button" @tap="emit('plans')">
            <image src="/static/care/c-plan.svg" />服务套餐<text>按需选卡</text>
          </view>
          <view class="entry elder" hover-class="press" aria-role="button" @tap="emit('shared')">
            <image src="/static/care/c-elder.svg" />长者陪伴<text>上门与探访</text>
          </view>
          <view class="entry advisor" hover-class="press" aria-role="button" @tap="emit('people')">
            <image src="/static/care/c-advisor.svg" />陪诊师<text>按专长选人</text>
          </view>
        </view>
      </template>
    </view>
    <view class="catalog">
      <view class="choices" role="tablist">
        <view v-for="tab in tabs" :key="tab.id" class="choice" :class="[tab.id, { active: tab.id === category }]"
          aria-role="tab" :aria-selected="tab.id === category" hover-class="press" @tap="emit('select', tab.id)">
          <image v-if="tab.id === category" class="curve" src="/static/care/c-curve.svg" />
          <text>{{ tab.name }}</text>
        </view>
      </view>
      <view v-if="failed" class="empty">
        <view>服务加载失败</view><view class="sub">暂时无法读取服务项目</view>
        <view class="action retry" aria-role="button" hover-class="press" @tap="emit('retry')">重新加载</view>
      </view>
      <view v-else-if="!region" class="empty">
        <image class="town" src="/static/care/c-city.svg" />
        <view>{{ unopened ? unopened + '暂未开通服务' : canChoose ? '请选择服务城市' : '暂无可预约地区' }}</view>
        <view v-if="canChoose" class="sub"><view v-if="unopened" class="pin" />{{ unopened || '按实际服务地点选择' }}</view>
        <view v-else class="sub">已预约的订单仍可查看</view>
        <view v-if="canChoose" class="action switch" aria-role="button" hover-class="press"
          @tap="emit('choose')">{{ unopened ? '切换城市' : '选择城市' }}</view>
        <view v-else class="action orders" aria-role="button" hover-class="press" @tap="emit('orders')">查看订单</view>
      </view>
      <view v-else-if="loading" class="empty sub">正在加载服务…</view>
      <view v-else-if="!cards.length" class="empty">
        <view>此分类暂无服务</view><view class="sub">试试其他分类{{ canChoose ? '，或切换城市' : '' }}</view>
        <view v-if="canChoose" class="action switch" aria-role="button" hover-class="press" @tap="emit('choose')">切换城市</view>
      </view>
      <template v-else>
        <view v-for="item in cards" :key="item.id" class="product" aria-role="button"
          hover-class="press" @tap="emit('service', item.id)">
          <image v-if="item.photo && !missing[item.id]" class="photo" mode="aspectFill" :src="item.photo"
            @error="missing[item.id] = true" />
          <view v-else class="photo fallback"><image src="/static/care/c-advisor.svg" />暂无图片</view>
          <view class="info">
            <view class="name">{{ item.name }}</view>
            <view class="summary" :class="{ restricted: item.reason }">{{ item.reason || item.summary }}</view>
            <view v-if="item.duration && !item.perVisit" class="duration"><view class="clock" />{{ item.duration }}</view>
            <view class="amount">
              <view class="price">{{ item.price }}<text>元/{{ item.unit }}</text></view>
              <view class="reserve" :class="{ unavailable: item.reason }">{{ item.reason ? '查看说明' : '预约' }}</view>
            </view>
          </view>
        </view>
      </template>
    </view>

    <view class="foot">
      <view class="motto">{{ appName }}<text v-if="banner"> · {{ banner.footer }}</text></view>
      <view class="links">
        <text aria-role="button" @tap="emit('orders')">我的订单</text>
        <text v-if="showRecruitment" aria-role="button" @tap="emit('join')">{{ applied ? '入驻进度' : '申请入驻' }}</text>
        <text aria-role="button" @tap="emit('feedback')">意见反馈</text>
      </view>
      <picker :range="scenarios" @change="emit('scenario', $event.detail.value)">
        <view class="lab">开发预览 · 切换场景</view>
      </picker>
    </view>
    <custom-appearance-tab-bar current="/pages/index/index" />
    <template v-if="choosing && canChoose">
      <view class="veil" @touchmove.stop.prevent @tap="emit('cancel')" />
      <view class="drawer" aria-role="dialog" aria-label="选择城市">
        <view class="close" aria-role="button" aria-label="取消" hover-class="press" @tap="emit('cancel')" />
        <view class="drawer-title">选择城市</view>
        <picker-view class="wheel" :value="indices" indicator-style="height:48px" @change="roll"
          @pickstart="moving = true" @pickend="moving = false">
          <picker-view-column>
            <view v-for="group in groups" :key="group.name" class="option">{{ group.name }}</view>
          </picker-view-column>
          <picker-view-column>
            <view v-for="city in cityList" :key="city" class="option">
              <text :class="{ long: city.length > 8 }">{{ city }}</text>
            </view>
          </picker-view-column>
        </picker-view>
        <button class="action confirm" :aria-disabled="moving" hover-class="press" @tap="confirm">确认</button>
      </view>
    </template>
  </view>
</template>

<style scoped>
.third-home {
  --ocean:#53bfc1;
  --orange:#e77938;
  --ink:#282e32;
  --muted:#687177;
  --mist:linear-gradient(110deg,#59c7a0,#58c6ce);
  --shadow:0 6rpx 27rpx rgba(53,82,89,.065);
  color:var(--ink);
  background:#f4f6f7;
  min-height:100vh;
  font-size:28rpx;
  line-height:1.45;
}
.nav { position:sticky; top:0; z-index:20; background:#fff; }
.wash { padding:0 24rpx; background:linear-gradient(#e0f6fa 0%,#e3f6f9 50%,#fff); }
.wash.loading { min-height:578rpx; }
.mast { display:grid; grid-template-columns:1fr 1.15fr 1fr; align-items:center; height:116rpx; }
.wordmark { font-size:37rpx; letter-spacing:-1rpx; font-weight:850; text-align:center; }
.city,.prices { display:flex; align-items:center; font-size:27rpx; min-width:0; min-height:44px; color:#1f282e; }
.city text,.wordmark,.summary { overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
.caret { flex:none; border:7rpx solid transparent; border-bottom:0; border-top:10rpx solid; margin-left:8rpx; }
.pin { flex:none; width:.68em; height:.68em; position:relative; border:.085em solid; border-radius:60% 60% 60% 15%; transform:rotate(-45deg); margin:-.12em .38em 0 .12em; }
.pin::after { content:''; position:absolute; inset:22%; border:.08em solid; border-radius:50%; }
.prices { justify-content:flex-end; padding-right:18rpx; }
.coin { width:24rpx; height:24rpx; margin-right:7rpx; border:2rpx solid; background:#fff080; box-sizing:border-box; border-radius:50%; display:flex; align-items:center; justify-content:center; font-size:17rpx; font-weight:700; }

.carousel { height:181rpx; border-radius:19rpx; overflow:hidden; box-shadow:0 5rpx 23rpx #355e711e; }
.poster { position:relative; width:100%; height:100%; overflow:hidden; border-radius:19rpx; background:linear-gradient(114deg,#ffd29b,#fff3dc 50%,#fce5d2); }
.poster::before { position:absolute; content:''; inset:0 0 0 67%; background:radial-gradient(#ffc979 1.5rpx,transparent 2rpx) 0 0/14rpx 14rpx; opacity:.36; transform:rotate(-15deg); }
.ribbon { position:absolute; bottom:-125rpx; left:-178rpx; width:490rpx; height:215rpx; border-radius:50%; transform:rotate(13deg); background:linear-gradient(100deg,#ff7849,#ffb43a); }
.guide { width:230rpx; height:220rpx; position:absolute; left:-6rpx; top:2rpx; transform:scaleX(-1); }
.poster-copy,.family-copy { position:absolute; left:29%; width:47%; text-align:center; top:12rpx; font-size:49rpx; font-weight:900; line-height:1.11; color:#271b1b; transform:rotate(-3deg) skewX(-9deg); }
.lead,.accent { -webkit-text-stroke:1.2rpx currentColor; text-shadow:-4rpx 0 #fff,4rpx 0 #fff,0 -4rpx #fff,0 4rpx #fff,3rpx 3rpx #fff,-3rpx -3rpx #fff,-3rpx 3rpx #fff,3rpx -3rpx #fff; }
.accent { color:#ee693b; letter-spacing:4rpx; font-size:51rpx; }
.subtitle { font-size:max(10px,20rpx); color:#914322; font-weight:500; margin-top:11rpx; transform:skewX(9deg) rotate(3deg); }
.seal { position:absolute; right:29rpx; top:30rpx; height:119rpx; width:119rpx; display:flex; align-items:center; justify-content:center; font-size:39rpx; font-style:italic; font-weight:800; border-radius:50%; background:linear-gradient(145deg,#ff9346,#ef6136); color:#fff9e9; box-shadow:0 6rpx 17rpx #c1541e50,inset 0 3rpx 3rpx #ffe6a0; }
.family-art { width:39%; height:100%; mask-image:linear-gradient(90deg,#000 67%,transparent); }
.family-copy { left:34%; width:41%; font-size:40rpx; top:39rpx; }
.family-copy view { color:#d46031; font-size:46rpx; }
.quick { display:flex; margin:0 -8rpx; padding:40rpx 0 51rpx; }
.entry { flex:1; min-width:0; }
.entry,.contact { display:flex; flex-direction:column; align-items:center; font-size:27rpx; line-height:38rpx; font-weight:600; text-align:center; }
.entry image { width:96rpx; height:96rpx; margin-bottom:22rpx; }
.entry text { color:#60686d; font-size:max(11px,23rpx); font-weight:400; line-height:34rpx; margin-top:5rpx; }

.catalog { padding:0 24rpx; background:linear-gradient(#fff,#f4f6f7 295rpx); }
.choices { display:flex; background:var(--mist); height:max(44px,84rpx); border-radius:20rpx 20rpx 0 0; overflow:hidden; box-shadow:0 -4rpx 20rpx #2747430d; }
.choice { flex:1; color:white; display:flex; align-items:center; justify-content:center; font-size:31rpx; font-weight:500; position:relative; }
.choice text { position:relative; }
.active { color:#289fa3; font-weight:650; }
.curve { width:100%; height:100%; position:absolute; inset:0; }
.active:first-child::before,.active:last-child::before { position:absolute; content:''; background:white; width:50%; height:100%; top:0; }
.active:first-child::before { left:0; }
.active:last-child::before { right:0; }
.active::after { content:''; background:var(--ocean); border-radius:5rpx; position:absolute; width:40rpx; height:6rpx; bottom:8rpx; }
.product,.empty { border-radius:0 0 20rpx 20rpx; background:#fff; box-shadow:var(--shadow); }
.product { display:flex; align-items:center; padding:32rpx; gap:26rpx; }
.product + .product { margin-top:26rpx; border-radius:20rpx; }
.photo { width:204rpx; height:204rpx; flex:none; border-radius:25rpx; background:#eaf5f6; }
.fallback { font-size:24rpx; color:#567076; display:flex; align-items:center; justify-content:center; flex-direction:column; gap:12rpx; }
.fallback image { width:68rpx; height:68rpx; opacity:.62; }
.info { min-width:0; flex:1; display:flex; flex-direction:column; min-height:204rpx; }
.name { font-size:35rpx; font-weight:650; line-height:49rpx; overflow-wrap:anywhere; }
.summary { color:#747a7d; font-size:27rpx; line-height:39rpx; margin-top:4rpx; }
.restricted { white-space:normal; color:#9b5b2f; }
.duration { display:flex; align-items:center; gap:9rpx; line-height:40rpx; margin:4rpx 0; font-size:26rpx; color:#d56726; }
.clock { width:22rpx; height:22rpx; border-radius:50%; background:var(--orange); position:relative; }
.clock::before,.clock::after { position:absolute; content:''; width:2rpx; height:7rpx; background:#fff; left:10rpx; bottom:10rpx; }
.clock::after { transform-origin:bottom; transform:rotate(126deg); }
.amount { margin-top:auto; display:flex; gap:6rpx; align-items:flex-end; justify-content:space-between; flex-wrap:wrap; }
.price { color:#e5732f; font-size:44rpx; line-height:1.2; font-weight:500; }
.price text { font-size:25rpx; margin-left:4rpx; font-weight:500; }
.reserve { border-radius:50rpx; min-width:145rpx; text-align:center; font-size:27rpx; font-weight:550; line-height:64rpx; color:#fff; background:linear-gradient(109deg,#43bba9,#39acb2); }
.unavailable { color:#277c80; background:#e5f8f7; font-size:24rpx; }
.empty { text-align:center; font-size:37rpx; font-weight:600; color:#61676a; padding:44rpx 30rpx 78rpx; }
.town { display:block; width:150rpx; height:150rpx; margin:0 auto 42rpx; }
.sub { display:flex; justify-content:center; align-items:center; color:#788388; font-weight:400; font-size:30rpx; margin-top:40rpx; }
.empty.sub { margin:0; min-height:200rpx; }
.action { min-height:44px; display:flex; align-items:center; justify-content:center; background:linear-gradient(108deg,#eb722a,#ef8035); color:white; border-radius:99rpx; font-size:34rpx; width:69%; margin:60rpx auto 0; line-height:88rpx; }
.foot { text-align:center; padding:50rpx 26rpx 24rpx; color:#707e84; font-size:max(11px,22rpx); }
.motto { font-size:26rpx; font-weight:600; color:#73868c; }
.links,.lab { display:flex; align-items:center; justify-content:center; }
.links text { padding:0 22rpx; min-height:42px; display:flex; align-items:center; }
.links text + text::before { content:''; margin-left:-22rpx; margin-right:22rpx; height:20rpx; border-left:1px solid #cfd4d6; }
.lab { min-height:40px; }
.press { opacity:.72; }
.veil,.drawer { position:fixed; left:0; right:0; bottom:0; z-index:12; }
.veil { top:0; background:rgba(0,0,0,.55); }
.drawer { background:white; height:64vh; border-radius:42rpx 42rpx 0 0; display:flex; flex-direction:column; color:#303337; box-sizing:border-box; padding:70rpx 0 max(22rpx,env(safe-area-inset-bottom)); animation:up .21s ease-out; }
.drawer-title { font-size:48rpx; font-weight:650; padding:0 40rpx; }
.close { position:absolute; top:20rpx; right:20rpx; width:44px; height:44px; display:flex; align-items:center; justify-content:center; }
.close::before,.close::after { content:''; position:absolute; width:36rpx; height:1.5px; background:#303337; transform:rotate(45deg); }
.close::after { transform:rotate(-45deg); }
.wheel { flex:1; min-height:0; width:100%; }
.option { display:flex; justify-content:center; align-items:center; text-align:center; padding:0 12rpx; font-size:min(18px,34rpx); line-height:1.25; }
.option .long { max-width:7em; overflow-wrap:anywhere; font-size:min(16px,32rpx); }
.confirm { width:95%; margin:16rpx auto 0; font-size:30rpx; font-weight:600; }
.confirm::after { border:0; }
@keyframes up { from { transform:translateY(100%); } }
@media (prefers-reduced-motion:reduce) { .drawer { animation:none; } }
</style>
