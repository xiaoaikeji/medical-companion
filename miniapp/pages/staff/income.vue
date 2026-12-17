<script setup>
import { ref, computed } from 'vue'
import { onLoad, onShow } from '@dcloudio/uni-app'
import {
  user,
  active,
  allowed,
  lab,
  businessTime,
  advanceTo,
  synchronizeOrders,
  records,
  go,
  toast,
  consume,
} from '@/store/local.js'
import {
  commission,
  totals,
  usable,
  terms,
  cashQuote,
  withdrawFunds,
  withdrawEvent,
  correct,
  recoverIncome,
  receiveAs,
} from '@/utils/income.js'
import { cents } from '@/utils/refunds.js'
import { localTime, money, day } from '@/mock/booking.js'
import { demoMode } from '@/store/session.js'
const epoch = lab.epoch,
  staff = lab.role === '服务人员'
const a = computed(
  () => active.value && epoch === lab.epoch && (!staff || allowed.value) && usable(user.value) && user.value,
)
const w = computed(() => a.value?.wallet)
const balance = computed(() => a.value && totals(a.value))
const rules = computed(() => a.value && terms(a.value))
const tabs = { summary: '我的收入', ledger: '收入与资金明细', cash: '申请提现', records: '提现记录' }
const tab = ref('summary'),
  index = ref(0),
  amount = ref(''),
  method = ref(''),
  tail = ref(''),
  agreed = ref(false),
  error = ref(''),
  panel = ref(''),
  selected = ref(''),
  focus = ref(false),
  expanded = ref(''),
  tx = ref(null)
const entries = computed(() => (w.value ? (index.value ? w.value.log : w.value.commission) : []))
const forecast = computed(() =>
  a.value
    ? records().flatMap(({ order: o }) => {
        if (
          o.legacy ||
          !o.assigned ||
          o.owner === a.value.id ||
          a.value.application?.id !== o.assigned ||
          ['已完成', '已取消'].includes(o.status)
        )
          return []
        return [{ no: o.no, name: o.name, amount: commission(o) }]
      })
    : [],
)
const q = computed(() => a.value && cashQuote(a.value, cents(amount.value), method.value, tail.value))
const dest = computed(() => a.value && receiveAs(a.value, method.value, tail.value))
const key = 'withdraw-' + Date.now()
const channel = ['通过', '开始打款', '未知', '核实成功', '核实失败', '驳回']
const dev = ['推进至下一结算日', '业务时间前进 1 天', '核准追回 100 元', '冲正原扣款', '下一次提交失败']
onLoad((args) => {
  if (!a.value) return
  tab.value = Object.hasOwn(tabs, args.tab) ? args.tab : 'summary'
  index.value = Number(args.index) === 1 ? 1 : 0
  method.value = w.value.dest?.method || rules.value.methods[0]
  tail.value = w.value.dest?.tail || ''
})
onShow(synchronizeOrders)
function open(t, i = 0) {
  if (a.value) go('staff/income', { tab: t, index: i })
}
function simulate(i) {
  if (!a.value || !demoMode) return
  const x = w.value.commission.find((c) => c.status === '已到账')
  const f = w.value.log.find((f) => f.kind === '追回')
  let failure = ''
  if (i === 0) {
    const next = w.value.commission.filter((x) => x.status === '待结算')
    if (!next.length) return toast('暂无待结算')
    advanceTo(Math.min(...next.map((c) => c.settleAt)))
  } else if (i === 1) advanceTo(businessTime() + day)
  else if (i === 2)
    failure = x ? recoverIncome(a.value, x.no, x.amount - 10000, '本地运营按原佣金核准追回') : '暂无到账佣金'
  else if (i === 3)
    failure = f ? correct(a.value, f.id, 'fix-' + f.id, -f.free, '本地运营核实误扣') : '无原扣款'
  else lab.fault = '提交失败'
  synchronizeOrders()
  toast(failure || dev[i])
}
function filterBy(i) {
  index.value = i
  expanded.value = ''
}
function use(s) {
  method.value = s
  agreed.value = false
}
function ask(r) {
  selected.value = r.no
  panel.value = '撤回提现'
}
function query() {
  focus.value = false
  if (!a.value) return
  error.value = q.value.error || (!agreed.value ? '请确认收款方式属于本人' : '')
  if (error.value) {
    focus.value = !!q.value.error
    return
  }
  w.value.dest = { method: method.value, tail: tail.value }
  tx.value = q.value
  panel.value = '核对提现'
}
function confirm() {
  if (!a.value || !panel.value) return
  const action = panel.value
  panel.value = ''
  if (action === '撤回提现') {
    const err = withdrawEvent(a.value, selected.value, '撤回', { actor: a.value })
    toast(err || '已撤回，冻结款已释放')
    return
  }
  if (consume('提交失败')) {
    error.value = '网络异常，已保留输入，请核对原记录后重试'
    return
  }
  const result = withdrawFunds(a.value, a.value, tx.value, key)
  if (result.error) {
    error.value = result.error
    return
  }
  go('staff/income', { tab: 'records' }, true)
}
function process(r, i) {
  if (!a.value || !demoMode) return
  const event = channel[i]
  const error = withdrawEvent(a.value, r.no, event, {
    operator: '本地运营',
    receipt: 'TEST-' + r.no,
    amount: r.net,
    mask: r.to.mask,
    reason: ['核实失败', '驳回'].includes(event) ? '收款信息核对未通过，请核实后再申请' : '',
  })
  if (error) toast(error)
}
</script>
<template>
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <view class="care-page bc equity">
    <view class="care-header"><custom-page-header inverse back :title="tabs[tab]" /></view>
    <template v-if="a">
      <template v-if="tab === 'summary'">
        <view class="bc-hero">
          <view class="bc-between"
            ><view>可用余额（元）</view><text class="gold">{{ staff ? '服务人员' : '本人账号' }}</text></view
          >
          <view class="figure">{{ money(balance.free) }}</view>
          <view class="ledger"
            ><view v-for="(v, i) in [balance.waiting, balance.paused, balance.frozen]" :key="i"
              ><view>{{ money(v) }}</view
              ><text>{{ ['待结算', '暂停结算', '提现冻结'][i] }}</text></view
            ></view
          >
        </view>
        <view class="bc-alert bc-spaced" v-if="balance.owed"
          >待追回 ¥{{ money(balance.owed) }}，后续可用金额将优先扣回。</view
        >
        <view class="bc-card"
          ><view class="bc-title">我的账单</view>
          <view class="bc-row commission" @tap="open('ledger')"
            >佣金明细<text class="bc-link">{{ w.commission.length }} 笔 ›</text></view
          >
          <view class="bc-row flow" @tap="open('ledger', 1)"
            >资金变动<text class="bc-link">收支与冻结 ›</text></view
          >
          <view class="bc-row records" @tap="open('records')"
            >提现记录<text class="bc-link">{{ w.requests.length }} 笔 ›</text></view
          >
        </view>
        <view v-if="forecast.length" class="bc-card"
          ><view class="bc-title">预估收入</view>
          <view v-for="f in forecast" :key="f.no" class="bc-row"
            >{{ f.name }} · {{ f.no }}<text>¥{{ money(f.amount) }}</text></view
          ><view class="bc-note">正式完单后按实际履约核定。</view></view
        >
        <view class="bc-note bc-spaced">佣金到期复核后转入余额，出发补偿核准后单列入账。</view>
        <view class="bc-bar"><view class="bc-primary bc-grow cash" @tap="open('cash')">申请提现</view></view>
      </template>
      <template v-else-if="tab === 'ledger'">
        <view class="bc-card"
          ><view class="bc-options">
            <view
              v-for="(s, i) in ['服务佣金', '资金变动']"
              :key="s"
              class="bc-chip bc-grow filter"
              :class="{ 'bc-on': index === i }"
              @tap="filterBy(i)"
              >{{ s }}</view
            ></view
          >
          <view
            v-for="x in entries"
            :key="x.id || x.no"
            class="case entry"
            @tap="expanded = expanded === (x.id || x.no) ? '' : x.id || x.no"
          >
            <view class="bc-between"
              ><text>{{ x.kind }}</text
              ><text class="bc-money"
                >{{ index && x.free > 0 ? '+' : '' }}{{ index && !x.free ? '冻结 −' : '' }}¥{{
                  money(index ? x.free || -x.frozen : x.amount)
                }}</text
              ></view
            >
            <view class="bc-note">{{ x.no }} · {{ index ? localTime(x.at) : x.status }} ›</view>
            <view v-if="!index" class="bc-note"
              >{{ x.name }} · {{ x.basis }}<view>预计结算 {{ localTime(x.settleAt) }}</view></view
            >
            <view v-if="expanded === (x.id || x.no)" class="bc-alert">
              <template v-if="index"
                >{{ x.id }} · {{ x.basis || x.kind
                }}<view>变动后可用 ¥{{ money(x.available) }} · 冻结 ¥{{ money(x.locked) }}</view
                >{{ x.original ? '原流水 ' + x.original : '' }}</template
              >
              <template v-else
                >完单 {{ localTime(x.at)
                }}<view>{{ x.fund ? '到账流水 ' + x.fund : '履约与争议状态复核后结算' }}</view
                >{{ x.target ? '核准追回 ¥' + money(x.target) : '' }}</template
              >
            </view>
          </view>
          <view v-if="!entries.length" class="bc-note">暂无相关流水</view></view
        >
      </template>
      <template v-else-if="tab === 'cash'">
        <view class="bc-card">
          <view class="bc-title">提现金额</view>
          <view class="bc-row"
            ><text class="bc-money">¥</text
            ><input
              class="amount"
              type="digit"
              :focus="focus"
              :cursor-spacing="130"
              v-model="amount"
              placeholder="输入金额"
            /><view class="bc-link all" @tap="amount = money(balance.free)">全部</view></view
          >
          <view class="bc-note"
            >可用 ¥{{ money(balance.free) }} · 最低 ¥{{ money(rules.min) }} · 每日 {{ rules.limit }} 次</view
          >
          <view class="bc-row"
            >手续费<text>¥{{ money(rules.fee) }}</text></view
          >
          <view class="bc-row"
            >预计实到<text class="bc-money">¥{{ money(q.net > 0 ? q.net : 0) }}</text></view
          ></view
        >
        <view class="bc-card">
          <view class="bc-title">本人收款方式</view>
          <view class="bc-options"
            ><view
              v-for="s in rules.methods"
              :key="s"
              class="bc-chip method"
              :class="{ 'bc-on': s === method }"
              @tap="use(s)"
              >{{ s }}</view
            ></view
          >
          <view v-if="method === '银行卡'" class="bc-row"
            >模拟卡尾号<input
              class="tail"
              type="number"
              maxlength="4"
              placeholder="仅填虚构末四位"
              :cursor-spacing="120"
              v-model="tail"
              @input="agreed = false"
          /></view>
          <view class="bc-row agree" @tap="agreed = !agreed"
            ><text>{{ dest?.mask || '请核对收款信息' }}</text
            ><text class="bc-link">{{ agreed ? '✓ 已确认' : '确认本人' }}</text></view
          >
          <view class="bc-note"
            >本地预览，仅使用虚构资料。提交后冻结申请全额，预计 1 至 3 个工作日，以实际结果为准。</view
          >
          <view v-if="error" class="bc-alert">{{ error }}</view>
        </view>
        <view class="bc-bar"><view class="bc-primary bc-grow submit" @tap="query">核对提现</view></view>
      </template>
      <template v-else>
        <view class="bc-hero"
          ><view class="bc-head">冻结 ¥{{ money(balance.frozen) }}</view
          ><view class="bc-sub">审核通过后仍冻结，核实转账成功才扣除。</view></view
        >
        <view v-if="!w.requests.length" class="bc-card">暂无提现申请</view>
        <view v-for="r in w.requests" :key="r.no" class="bc-card">
          <view class="bc-between"
            ><text class="bc-money">¥{{ money(r.amount) }}</text
            ><text class="bc-link status">{{ r.status }}</text></view
          >
          <view class="bc-note"
            >{{ r.no }} · {{ localTime(r.at) }}<view>{{ r.to.mask }}</view
            >手续费 ¥{{ money(r.fee) }} · {{ r.receipt ? '实到' : '预计实到' }} ¥{{ money(r.net) }}</view
          >
          <view v-if="r.unknown" class="bc-alert">转账结果待核实，仍在冻结。请勿重新申请。</view>
          <view v-if="r.receipt || r.note" class="bc-note">{{ r.note || '本地凭据 ' + r.receipt }}</view>
          <view v-if="r.status === '待审核'" class="bc-line withdraw" @tap="ask(r)">撤回申请</view>
          <picker
            class="channel"
            v-if="demoMode && !r.closed"
            :range="channel"
            @change="process(r, +$event.detail.value)"
            ><view class="dev">开发预览 · 运营与打款结果 ›</view></picker
          >
        </view></template
      >
      <picker class="simulate" v-if="demoMode" :range="dev" @change="simulate(+$event.detail.value)"
        ><view class="dev">开发预览 · 业务时间与资金事件 ›</view></picker
      >
      <custom-panel v-if="panel" :title="panel" @close="panel = ''">
        <view class="bc-note" v-if="panel === '撤回提现'"
          >全额解冻，不收手续费。若有已核准追回，解冻后按原单另列扣回。</view
        >
        <template v-else-if="tx"
          ><view class="bc-row"
            >申请金额<text>¥{{ money(tx.amount) }}</text></view
          ><view class="bc-row"
            >手续费<text>¥{{ money(tx.fee) }}</text></view
          ><view class="bc-row"
            >预计实到<text class="bc-money">¥{{ money(tx.net) }}</text></view
          ><view class="bc-row"
            >本人收款<text>{{ tx.to.mask }}</text></view
          ></template
        >
        <view class="bc-primary confirm" @tap="confirm">{{
          panel === '撤回提现' ? '确认撤回' : '确认提交申请'
        }}</view></custom-panel
      > </template
    ><view v-else class="bc-card">当前无查看权限，请重新进入本人账号。</view>
  </view>
</template>
<style scoped>
.figure {
  font-variant-numeric: tabular-nums;
  font-weight: 650;
  font-size: 34px;
  margin: 10px 0;
  overflow-wrap: anywhere;
}
.amount {
  font-size: 22px;
  text-align: left;
  padding: 6px;
}
.all {
  line-height: 44px;
}
.entry {
  min-height: 48px;
}
</style>
