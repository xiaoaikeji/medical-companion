<script setup>
import { computed, ref } from 'vue'
import { onLoad, onShow, onShareAppMessage } from '@dcloudio/uni-app'
import {
  businessTime,
  lab,
  owner,
  user as a,
  refreshBenefits,
  market as m,
  go,
  requireUser,
  localAccountById,
  accountSlot,
  toast,
  back,
} from '@/store/local.js'
import { cardLabel } from '@/utils/benefit-display.js'
import { demoMode } from '@/store/session.js'
import { money, localTime } from '@/utils/format.js'
import { services } from '@/mock/services.js'
import { careIcons } from '@/config/care-icons.js'
import {
  availability,
  mine,
  gift,
  giftReason,
  transfer,
  validity,
  groups,
  left,
  passState,
  remaining,
} from '@/utils/benefits.js'
const epoch = lab.epoch,
  valid = computed(() => epoch === lab.epoch && lab.role === '用户')
const q = ref({}),
  panel = ref(''),
  at = ref(businessTime()),
  result = ref('')
onLoad((args) => (q.value = args))
onShow(() => {
  if (!valid.value) return
  refreshBenefits()
  at.value = businessTime()
})
const view = computed(() =>
  q.value.key ? 'receive' : q.value.card ? 'card' : q.value.plan ? 'plan' : q.value.tab || 'list',
)
const title = {
  list: '优惠套餐',
  plan: '套餐详情',
  mine: '我的套餐',
  card: '持卡详情',
  gift: '可赠套餐',
  receive: '领取赠卡',
}
const plan = computed(() => view.value === 'plan' && m.plans.find((p) => p.id === q.value.plan))
const owned = computed(() => (valid.value && owner.value ? a.value.passes : []))
const cards = computed(() =>
  owned.value.filter((c) => view.value !== 'gift' || c.gift || !giftReason(a.value, c)),
)
const card = computed(() => owned.value.find((c) => c.id === q.value.card))
const round = computed(() =>
  m.gifts.find((r) => (view.value === 'receive' ? r.key === q.value.key : r.no === card.value?.gift)),
)
const sender = computed(() => localAccountById(round.value?.owner))
const incoming = computed(
  () => round.value?.status === '待领取' && sender.value?.passes.find((c) => c.gift === round.value.no),
)
const product = computed(() => (view.value === 'receive' ? incoming.value : plan.value))
const sales = computed(() => (owner.value ? mine(a.value).filter((x) => x.kind === 'card') : []))
const service = (id) => services.find((x) => x.id === id)
const names = (g) => g.ids.map((id) => service(id)?.name || g.name || '体验陪诊').join(' / ')
const supply = (p) => availability(a.value || { id: null, market: m }, p)
const steps = [
  '在线购卡，到账后查看余次',
  '为本人或家人选择项目和时间',
  '提交预约，占用对应组一次',
  '验证开始时核销，按约定生效',
]
const open = (p) => go('benefits/cards', p)
function start() {
  if (!owner.value || !card.value) return
  const r = gift(a.value, card.value)
  panel.value = ''
  toast(r.error || '已冻结本卡，等待领取')
}
function respond(action) {
  if (!valid.value || !requireUser() || !round.value) return
  const r = round.value
  result.value = transfer(sender.value, a.value, r.key, action) || r.status
  panel.value = ''
  toast(result.value)
}
function book(g, id) {
  if (
    !owner.value ||
    !card.value ||
    !['待激活', '可使用'].includes(passState(card.value, businessTime())) ||
    !left(g) ||
    !service(id)
  )
    return
  go('booking/index', { id, pass: card.value.id, group: g.key })
}
function localReceive() {
  if (demoMode && round.value && owner.value === round.value.owner)
    accountSlot(owner.value === 'demo' ? 'other' : 'demo', false, '', round.value.key)
}
onShareAppMessage(() => ({
  title: '送你一张陪诊服务卡',
  path:
    round.value && round.value.owner === owner.value && round.value.status === '待领取'
      ? '/pages/benefits/cards?key=' + encodeURIComponent(round.value.key)
      : '/pages/index/index',
}))
</script>
<template>
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <view v-if="valid" class="care-page bc care-equity">
    <view class="care-header"><custom-page-header inverse back :title="title[view]" /></view>
    <template v-if="view === 'list'">
      <view class="bc-card"
        ><view class="bc-title">在售方案</view>
        <view
          v-for="p in m.plans.filter((x) => x.enabled)"
          :key="p.id"
          class="bc-row product"
          @tap="open({ plan: p.id })"
        >
          <image lazy-load class="bc-icon" mode="aspectFill" :src="p.photo" /><view class="bc-grow"
            ><view class="strong">{{ p.name }}</view>
            <view class="bc-note"
              >{{ p.desc
              }}<view
                >{{ supply(p).reason || '剩余 ' + supply(p).stock + ' 份'
                }}{{ p.limit ? ' · 限购 ' + p.limit + ' 份' : '' }}</view
              ></view
            ></view
          ><text class="bc-money">¥{{ money(p.price) }}</text></view
        ></view
      >
      <view class="bc-bar"
        ><view class="bc-line bc-grow" @tap="requireUser() && open({ tab: 'mine' })">我的套餐</view></view
      >
    </template>
    <template v-else-if="view === 'plan' || view === 'receive'">
      <template v-if="product">
        <view class="bc-hero cover"
          ><image class="mark" src="/static/care/watermark.png" /><image
            class="bc-icon"
            :src="product.photo"
            mode="aspectFill"
          /><view class="bc-head">{{ product.name }}</view>
          <view class="bc-sub">{{ product.desc }} · {{ product.unit }}</view></view
        >
        <view class="bc-card"
          ><view class="bc-title">服务包含</view>
          <view v-for="g in product.groups" :key="g.key" class="include"
            ><image :src="careIcons.check" /><view
              >{{ names(g) }} · {{ g.total }} 次{{ g.ids.length > 1 ? '共享' : ''
              }}<view class="bc-note"
                >每次 {{ g.minutes }} 分钟{{ product.groups.length > 1 ? ' · 本组独立计次' : '' }}</view
              ></view
            ></view
          >
          <view class="include"
            ><image :src="careIcons.check" />{{ product.giftable ? '首次核销激活' : '购卡到账生效' }} · 有效期
            {{ validity(product) }}</view
          >
          <view class="include" v-if="product.activateDays"
            ><image :src="careIcons.check" />{{
              incoming
                ? '最晚激活 ' + localTime(product.activateBy)
                : '发卡后 ' + product.activateDays + ' 天内激活'
            }}</view
          >
        </view>
        <template v-if="plan"
          ><view class="bc-card"
            ><view class="bc-title">服务流程</view>
            <view class="include" v-for="(s, i) in steps" :key="s"
              ><text class="num">{{ i + 1 }}</text
              >{{ s }}</view
            ></view
          >
          <view class="bc-card"
            ><view class="bc-title">温馨提示</view>
            <view v-if="plan.id === 'six'" class="bc-note"
              >按半天陪诊单买合计 ¥{{ service('halfday').price * 6 }}，全用完预计节省 ¥{{
                money(service('halfday').price * 600 - plan.price)
              }}。会员、券和积分可能改变实际差额。</view
            >
            <view class="bc-note">请按约定的服务项目使用，不能补差换购其他项目。加时单独补款。</view>
            <custom-consultation
              ><view class="bc-row">联系客服<text>›</text></view></custom-consultation
            ></view
          >
          <view class="bc-bar"
            ><view class="bc-grow"
              ><text class="bc-money">¥{{ money(plan.price) }}</text> /{{ plan.unit
              }}<view class="bc-small"
                >剩余 {{ supply(plan).stock }} 份{{ plan.limit ? ' · 限购 ' + plan.limit + ' 份' : '' }}</view
              ></view
            >
            <view
              class="bc-primary buy"
              @tap="!supply(plan).reason && requireUser() && go('benefits/purchase', { plan: plan.id })"
              >{{ supply(plan).reason || '立即购卡' }}</view
            ></view
          ></template
        >
        <template v-else
          ><view class="bc-card"
            >领取后归当前账号，可为自己的家人预约。不能再次赠送。<view class="bc-note"
              >请于 {{ localTime(round.end) }} 前领取，领取不会激活本卡。</view
            ></view
          >
          <view class="bc-bar"
            ><view class="bc-primary bc-grow receive" @tap="respond('领取')">{{
              owner ? '确认领取' : '登录后领取'
            }}</view></view
          ></template
        >
      </template>
      <view v-else class="bc-card"
        ><view class="bc-title">{{ result || round?.status || '入口已失效' }}</view
        ><view class="bc-line mine" @tap="requireUser() && open({ tab: 'mine' })">我的套餐</view></view
      >
    </template>
    <template v-else-if="view === 'mine' || view === 'gift'">
      <view class="bc-hero"
        ><view class="bc-between"
          ><view class="bc-head">{{ view === 'gift' ? '可赠整卡' : '本人持有' }} · {{ cards.length }} 张</view
          ><view class="gold" @tap="open({})">购买套餐 ›</view></view
        ><view class="bc-sub">持卡人可为本人或家人预约，家人无需另行注册。</view></view
      >
      <view v-if="!cards.length" class="bc-card"
        >暂无{{ view === 'gift' ? '可赠的未激活整卡' : '持卡记录' }}</view
      >
      <view v-for="c in cards" :key="c.id" class="bc-card pass" hover-class="bc-press" @tap="open({ card: c.id })"
        ><view class="bc-between"
          ><view class="bc-title">{{ c.name }}</view
          ><text class="bc-tag">{{ passState(c, at) }}</text></view
        >
        <view v-for="g in groups(c)" :key="g.key || g.id" class="bc-row"
          >{{ g.group || g.name
          }}<text>可用 {{ left(g) }} · 已占 {{ g.held }} · 已用 {{ g.used }}</text></view
        >
        <view class="bc-note"
          >{{ cardLabel(c) }} · {{
            c.expires
              ? '有效至 ' + localTime(c.expires)
              : c.activateBy
                ? '激活截止 ' + localTime(c.activateBy)
                : '首用激活'
          }}
          ›</view
        ></view
      >
      <view class="bc-card" v-if="sales.length && view === 'mine'"
        ><view class="bc-title">我的购卡单</view>
        <view class="bc-row sale" v-for="o in sales" :key="o.no" @tap="go('benefits/purchase', { no: o.no })"
          ><view
            >{{ o.name
            }}<view class="bc-note"
              >{{ o.no }}{{ o.card && !owned.some((x) => x.id === o.card) ? ' · 已赠出' : '' }}</view
            ></view
          ><text>{{ o.status }}　¥{{ money(o.amount) }} ›</text></view
        ></view
      >
      <view v-if="demoMode && owner === 'other'" class="lab return" @tap="accountSlot('demo')"
        >开发预览 · 返回原购买账号 ›</view
      >
    </template>
    <template v-else-if="card">
      <view class="bc-hero"
        ><view class="bc-between"
          ><view class="bc-head bc-grow">{{ card.name }}</view
          ><text class="gold">{{ passState(card, at) }}</text></view
        >
        <view class="bc-sub"
          >{{ cardLabel(card) }} · {{ card.buyer && card.buyer !== owner ? '好友赠送' : '本人购买' }}</view
        >
        <view class="bc-sub">{{
          card.expires
            ? '有效至 ' + localTime(card.expires)
            : '首次核销起 ' +
              validity(card) +
              (card.activateBy ? ' · 请于 ' + localTime(card.activateBy) + ' 前激活' : '')
        }}</view></view
      >
      <view v-for="g in groups(card)" :key="g.key || g.id" class="bc-card">
        <view class="bc-title">{{ g.group || g.name }}{{ g.ids.length > 1 ? ' · 共享次数' : '' }}</view>
        <view class="counts"
          ><view v-for="(v, i) in [left(g), g.held, g.used]" :key="i"
            ><view class="strong">{{ v }}</view
            >{{ ['可用', '已占', '已用'][i] }}</view
          ></view
        >
        <view v-if="g.locked || g.revoked" class="bc-note"
          >售后冻结 {{ g.locked || 0 }} · 已作废 {{ g.revoked || 0 }}</view
        >
        <view v-for="id in g.ids" :key="id" class="bc-row use" @tap="book(g, id)"
          >{{ service(id)?.name || '体验陪诊'
          }}<text class="bc-link">{{
            service(id) && left(g) && ['待激活', '可使用'].includes(passState(card, at))
              ? '预约 ›'
              : '暂不可约'
          }}</text></view
        >
      </view>
      <view class="bc-card" v-if="round">
        <view class="bc-title">赠送中 · {{ round.no }}</view
        ><view class="bc-note">领取截止 {{ localTime(round.end) }}，再次分享不会延期。</view>
        <button class="bc-primary" open-type="share">微信分享</button
        ><view class="bc-row withdraw" @tap="panel = '撤回赠送'">撤回赠送<text>›</text></view>
        <view class="lab preview" v-if="demoMode" @tap="localReceive"
          >开发预览 · 用另一个账号打开 ›</view
        ></view
      >
      <view class="bc-card">
        <view v-if="!giftReason(a, card)" class="bc-row gift" @tap="panel = '确认赠送'"
          >整卡赠送<text class="bc-link">赠给亲友 ›</text></view
        >
        <view
          v-if="card.buyer === owner"
          class="bc-row receipt"
          @tap="go('benefits/purchase', { no: card.order })"
          >购卡单与售后<text>›</text></view
        >
        <custom-consultation
          ><view class="bc-row">延期与售后咨询<text>联系客服 ›</text></view></custom-consultation
        ></view
      >
      <custom-panel v-if="panel" :title="panel" @close="panel = ''">
        <view class="bc-note">{{ card.name }} · 共 {{ remaining(card) }} 次</view>
        <view class="bc-note">{{
          round ? '撤回后原分享入口立即失效。' : '发起后本卡冻结。对方领取后您不能再使用，也不能自行取回。'
        }}</view>
        <view class="bc-primary confirm" @tap="round ? respond('撤回') : start()">{{
          panel
        }}</view></custom-panel
      >
    </template>
    <view v-else class="bc-card" @tap="back">无权使用此卡，返回查看最新记录 ›</view>
  </view>
</template>
<style scoped lang="scss">
@import "./benefits.scss";
.cover {
  background: linear-gradient(145deg, var(--care-brand), #123d30 25%, var(--care-accent));
  border-radius: 0 !important;
}
.cover .bc-icon {
  height: 62px;
  width: 62px;
  margin-bottom: 9px;
}
.mark {
  position: absolute;
  right: -32px;
  top: -10px;
  width: 168px;
  height: 168px;
  opacity: 0.12;
}
.include {
  display: flex;
  align-items: flex-start;
  gap: 10px;
  margin: 12px 0;
  font-size: 14px;
  color: #3f594c;
}
.include image {
  width: 16px;
  height: 16px;
}
.num {
  background: #e4f1e9;
  border-radius: 50%;
  width: 22px;
  line-height: 22px;
  font-size: 12px;
  text-align: center;
  color: #1a775b;
}
.counts {
  display: flex;
  justify-content: space-around;
  text-align: center;
  font-size: 12px;
  color: #63796e;
  background: #f1f7f3;
  padding: 12px;
  border-radius: 12px;
}
.counts .strong {
  font-size: 22px;
  margin-bottom: 4px;
}
</style>
