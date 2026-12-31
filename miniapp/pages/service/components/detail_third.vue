<script setup>
import { computed, ref, watch } from 'vue'
// #ifdef PEIZHEN_PREVIEW
import { formatMinutes } from '@/utils/catalog.js'
// #endif
const props = defineProps({
  appName: String, notes: Array, overtimeNote: String,
  item: Object, region: String, booking: Object, duration: String, favorite: Boolean,
  favoriteVisible: Boolean, favoriteLabel: String, favoriteDisabled: Boolean,
  person: String, selected: String, action: String, disabled: Boolean, noCards: Boolean,
})
const emit = defineEmits(['save', 'book', 'people'])
const terms = ref(false)
const failed = ref(null)
watch(() => props.item, () => { failed.value = null })
// #ifdef PEIZHEN_PREVIEW
const byline = '小艾陪诊'
const timeRate = computed(() => props.item.extra && !props.item.perVisit
  ? '加时 ' + props.item.extra + ' 元 / ' + formatMinutes(props.item.extraUnitMinutes) + '，双方确认后另付。'
  : '本项目不支持付费加时。')
const otherFees = computed(() => props.item.category === 'sharedchild'
  ? ['代购物品', '门票', '交通费'] : ['挂号与检查', '药品', '停车与寄送'])
// #endif
// #ifndef PEIZHEN_PREVIEW
const byline = computed(() => props.appName)
const timeRate = computed(() => props.overtimeNote)
const otherFees = computed(() => [props.item.excluded || props.item.feeNotice])
// #endif
</script>

<template>
  <view class="intro">
    <view class="poster">
      <image v-if="item.photo && failed !== item.photo" class="visual" mode="aspectFill" :src="item.photo"
        :key="item.photo" :data-photo="item.photo" @error="failed = $event.currentTarget.dataset.photo" />
      <image v-else class="visual fallback" mode="aspectFit" src="/static/care/guide.png" />
      <view class="fade" />
      <view class="caption">
        <text class="caption-byline">{{ byline }}</text>
        <view class="caption-line">服务指南</view>
        <view class="caption-line emphasis">
          <!-- #ifdef PEIZHEN_PREVIEW -->
          {{ item.perVisit ? '按次服务' : duration ? duration + '服务' : '项目介绍' }}
          <!-- #endif -->
          <!-- #ifndef PEIZHEN_PREVIEW -->
          {{ duration }}
          <!-- #endif -->
        </view>
      </view>
    </view>
    <view class="summary">
      <view class="top">
        <view class="subject">{{ item.name }}</view>
        <view class="price">{{ item.price }}<text class="price-unit">元{{ item.unit ? '/' + item.unit : '' }}</text></view>
      </view>
      <view class="meta">
        <view>{{ region }}<text v-if="!booking.reason"> · {{ booking.advance }}</text></view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view class="save" aria-role="button" hover-class="press" @tap="emit('save')"><text class="bc-star" :class="{ filled: favorite }" />{{ favorite ? '已收藏' : '收藏' }}</view>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view v-if="favoriteVisible" class="save" aria-role="button" :aria-disabled="favoriteDisabled" :hover-class="favoriteDisabled ? '' : 'press'" @tap="emit('save')"><text class="bc-star" :class="{ filled: favorite }" aria-hidden="true" />{{ favoriteLabel || (favorite ? '已收藏' : '收藏') }}</view>
        <!-- #endif -->
      </view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view v-if="booking.reason" class="restricted">{{ booking.reason }}<text v-if="noCards">，当前账号暂无对应次卡</text></view>
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <view v-if="booking.reason" class="restricted">{{ booking.reason }}</view>
      <!-- #endif -->
      <view v-if="item.notice" class="brief"><text class="mark">!</text><text>{{ item.notice }}</text></view>
    </view>
  </view>
  <view class="tabs">
    <view v-for="(tab,index) in ['服务介绍','下单须知']" :key="tab" class="tab" :class="{ active: (index === 1) === terms }"
      aria-role="tab" :aria-selected="(index === 1) === terms" @tap="terms = index === 1">
      <image v-if="(index === 1) === terms" class="curve" src="/static/care/c-curve.svg" />
      <text class="tab-label">{{ tab }}</text>
    </view>
  </view>
  <view class="content">
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <view v-if="!booking.reason" class="match" aria-role="button" hover-class="press" @tap="emit('people')">
      <text class="match-text">服务人员</text><text class="match-text who">{{ selected || (person ? '原人员不可约，请重选' : '平台安排') }} ›</text>
    </view>
    <!-- #endif -->
    <template v-if="!terms">
      <view v-if="item.desc || item.tag || item.includes?.length || item.process?.length" class="copy">
        <view v-if="item.desc" class="desc">{{ item.desc }}</view>
        <view v-if="item.tag || item.includes?.length" class="topic">服务内容<text v-if="item.tag" class="tag">{{ item.tag }}</text></view>
        <view v-for="(line,i) in item.includes" :key="i" class="point"><text class="point-index">{{ i + 1 }}、</text>{{ line }}</view>
        <view v-if="item.process?.length" class="headline">服务流程</view>
        <view v-for="(step,i) in item.process" :key="i" class="step"><text class="num">{{ i < 9 ? '0' : '' }}{{ i+1 }}</text><text>{{ step }}</text></view>
      </view>
      <view class="scope">
        <view class="headline">费用说明</view>
        <view class="comparison">
          <view class="included">
            <view class="label">本单服务费</view>
            <!-- #ifdef PEIZHEN_PREVIEW -->
            <view>{{ item.perVisit ? '按次计费' : duration ? '含' + duration + '服务' : '时长待确认' }}</view>
            <view v-if="item.perVisit && duration">{{ duration }}，仅供排班</view>
            <!-- #endif -->
            <!-- #ifndef PEIZHEN_PREVIEW -->
            <view>{{ item.price }}元 · {{ duration }}</view>
            <!-- #endif -->
            <view>{{ timeRate }}</view>
          </view>
          <view class="separate">
            <view class="label">另付费用</view>
            <view v-for="line in otherFees" :key="line">{{ line }}</view>
          </view>
        </view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view class="sub">另付费用请直接付给收费方，平台和服务人员不垫付。</view>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view v-if="item.excluded" class="sub">{{ item.feeNotice }}</view>
        <!-- #endif -->
      </view>
    </template>
    <view class="answers">
      <view v-if="!terms" class="headline">常见问题解答</view>
      <view class="question">
        <view class="ask">什么时候可以预约？</view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view class="answer">{{ booking.reason || (booking.range + booking.start) }}</view>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view class="answer">{{ notes[0] }}。{{ booking.reason || (booking.advance + '，' + notes[1]) }}</view>
        <!-- #endif -->
      </view>
      <view v-if="terms" class="question">
        <view class="ask">本次服务如何计费？</view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view class="answer">{{ item.perVisit ? '按次计费，预计时长仅用于排班。' : duration ? '本次服务包含' + duration + '。' : '时长待确认。' }}{{ timeRate }}
          {{ otherFees.join('、') }}等费用需另付。</view>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view class="answer">服务基础价 {{ item.price }} 元。{{ timeRate }}{{ item.excluded ? '不含' + item.excluded + '。' : '' }}{{ item.feeNotice }}</view>
        <!-- #endif -->
      </view>
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <view v-if="!booking.reason" class="question">
        <view class="ask">如何选择服务人员？</view>
        <view class="answer">点上方「服务人员」可查看可指定的人选，也可由平台安排。实际可约时间以选定人员的排班为准。</view>
      </view>
      <view class="question">
        <view class="ask">在哪里查看预约进度？</view>
        <view class="answer">下单后进入「订单」，点开本次服务查看安排和后续进度。</view>
      </view>
      <!-- #endif -->
      <custom-consultation><view class="help">还有疑问？联系平台 ›</view></custom-consultation>
    </view>
  </view>
  <view class="space" />
  <view class="bottom">
    <button class="reserve" :class="{ 'reserve-disabled': disabled }" :disabled="disabled" hover-class="press" @tap="emit('book')">{{ action }}</button>
  </view>
</template>

<style scoped>
.intro { background:linear-gradient(#c6fbbd,#edfdea 150rpx,#f4f5f9 410rpx); padding:0 32rpx 30rpx; }
.poster { position:relative; margin:0 -32rpx; height:308rpx; overflow:hidden; }
.visual { position:absolute; top:0; right:0; height:100%; width:58%; }
.fallback { width:44%; }
.fade { position:absolute; inset:0; background:linear-gradient(to right,transparent 38%,#defbde 42%,transparent 70%),linear-gradient(0deg,#f4f5f9,transparent 25%); }
.caption { position:absolute; left:39rpx; top:53rpx; font-size:37rpx; font-weight:900; transform:skewX(-8deg); color:#1e2622; line-height:1.22; text-shadow:2rpx 2rpx white; }
.caption .caption-byline { font-size:23rpx; border-radius:12rpx; background:#ffdb57; padding:3rpx 12rpx; text-shadow:none; }
.caption .caption-line { margin-top:7rpx; }
.caption .emphasis { color:#eb7127; font-size:43rpx; }
.summary { position:relative; margin-top:-53rpx; background:white; border-radius:50rpx; padding:28rpx 32rpx 32rpx; }
.top,.meta,.match,.brief,.tabs,.tab,.step,.comparison,.save { display:flex; align-items:center; }
.top,.meta,.match { justify-content:space-between; gap:16rpx; }
.subject { min-width:0; font-size:42rpx; font-weight:650; overflow-wrap:anywhere; }
.price { flex:none; font-size:42rpx; font-weight:650; color:var(--care-price, #bf4e1c); }
.price .price-unit { margin-left:5rpx; font-size:25rpx; }
.meta { color:#60666b; font-size:max(12px,26rpx); }
.save { flex:none; min-height:44px; gap:8rpx; color:#6d5c49; }
.restricted { font-size:26rpx; color:#b75222; padding:4rpx 0 20rpx; }
.brief { gap:18rpx; min-height:88rpx; border:1px solid #545656; border-radius:30rpx; padding:12rpx 22rpx; font-size:max(12px,25rpx); line-height:1.55; }
.mark { display:inline-flex; flex:none; width:27rpx; height:27rpx; justify-content:center; align-items:center; border:2rpx solid #884f21; color:#b7571f; font-weight:bold; border-radius:50%; }
.tabs { background:#f4f5f9; }
.tab { position:relative; flex:1; height:max(44px,90rpx); justify-content:center; color:#505257; font-size:30rpx; }
.tab .tab-label { position:relative; }
.active { color:#292b2d; font-weight:650; }
.curve { position:absolute; inset:0; width:100%; height:100%; }
.active::before { content:''; position:absolute; top:0; bottom:0; width:50%; background:white; }
.active:first-child::before { left:0; }
.active:last-child::before { right:0; }
.content { background:#fff; font-size:max(13px,28rpx); line-height:1.75; color:#494e52; }
.match { min-height:44px; margin:0 56rpx; border-bottom:1px solid #edf1ee; }
.match .match-text:first-child { flex:none; }
.who,.help { color:var(--care-link, #096a69); }
.copy { padding:30rpx 56rpx 64rpx; }
.topic { color:#222; font-weight:600; margin:24rpx 0 12rpx; }
.tag { margin-left:22rpx; font-size:24rpx; color:#b85521; }
.point { padding:6rpx 0; }
.point .point-index { color:#252825; font-weight:600; }
.headline { font-size:46rpx; color:#202522; line-height:1.3; font-weight:750; text-align:center; padding:38rpx 0; }
.step { gap:16rpx; margin-top:13rpx; padding:7rpx 20rpx 7rpx 0; background:#f2fcef; border-radius:40rpx; border:1px solid #8cc889; font-size:max(12px,25rpx); }
.num { flex:none; margin:-8rpx 0 -8rpx -1px; width:62rpx; line-height:60rpx; background:#509e55; color:white; text-align:center; border-radius:32rpx; font-weight:650; }
.scope { background:linear-gradient(#bcf9b5,#ecfbe9 37%,white); padding:0 36rpx 32rpx; border-radius:14rpx; }
.comparison { font-size:max(12px,26rpx); }
.included,.separate { flex:1; text-align:center; padding:30rpx 18rpx; border-radius:36rpx; background:#e8e9e8; }
.included { position:relative; flex:1.12; padding:45rpx 18rpx; background:white; box-shadow:0 8rpx 34rpx #2a56341c; }
.separate { margin-left:-32rpx; padding-left:42rpx; }
.comparison .label { width:85%; margin:0 auto 22rpx; font-weight:600; border-radius:42rpx; color:white; background:#444; }
.included .label { background:#498f4b; }
.sub { text-align:center; margin-top:22rpx; color:#616765; font-size:max(12px,24rpx); }
.answers { padding:14rpx 44rpx; }
.question { margin:26rpx 0; border-radius:25rpx; overflow:hidden; border:1px solid #78b774; background:#f3fdf0; font-size:max(13px,26rpx); }
.ask { border-radius:23rpx; padding:7rpx 22rpx; font-weight:600; background:#4a9651; color:white; }
.answer { padding:14rpx 22rpx 19rpx; }
.help { line-height:48px; text-align:center; font-size:28rpx; }
.bottom { position:fixed; z-index:4; left:0; bottom:0; right:0; border-radius:36rpx 36rpx 0 0; background:white; box-shadow:0 -4rpx 26rpx #32443a0b; padding:20rpx 52rpx calc(18rpx + env(safe-area-inset-bottom)); }
.space { height:calc(150rpx + env(safe-area-inset-bottom)); background:white; }
.reserve { line-height:max(44px,96rpx); font-size:max(16px,34rpx); color:white; background:var(--care-cta, linear-gradient(180deg,#0d817c,#076e6a)); box-shadow:var(--care-cta-shadow, none); border-radius:var(--care-button-radius, 999px); }
.reserve.reserve-disabled { background:#e8ecec; color:#62676a; box-shadow:none; }
.reserve::after { border:0; }
.press { opacity:.72; }
.reserve:not(.reserve-disabled) { transition:opacity 110ms cubic-bezier(.2,.8,.2,1),transform 110ms cubic-bezier(.2,.8,.2,1); }
.reserve:not(.reserve-disabled).press { transform:scale(.985); }
@media (prefers-reduced-motion: reduce) {
  .reserve:not(.reserve-disabled) { transition:none; }
  .reserve:not(.reserve-disabled).press { transform:none; }
}
</style>
