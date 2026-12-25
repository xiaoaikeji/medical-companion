<script setup>
import { ref, computed, watch } from 'vue'
import IncomeSecond from './components/income_second.vue'
import { secondAppearance } from '@/store/appearance.js'
import { relation } from '@/utils/staff.js'
import { openOrder } from '@/store/staff.js'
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
import { staffMoney, fundChange } from '@/utils/staff-display.js'
import { localTime, day } from '@/utils/format.js'
import { demoMode } from '@/store/session.js'
const epoch = lab.epoch, owner = active.value, role = lab.role
const staff = role === '服务人员', expired = ref(false)
const a = computed(() =>
  !expired.value && owner && active.value === owner && user.value?.id === owner &&
  epoch === lab.epoch && lab.role === role && (!staff || allowed.value) && usable(user.value) && user.value,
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
const entries = computed(() => {
  if (!w.value) return []
  return index.value ? w.value.log.map(row => ({ ...row, change: fundChange(row) })) : w.value.commission
})
const forecast = computed(() =>
  a.value
    ? records().flatMap(({ order: o }) => {
        if (
          o.legacy ||
          !o.assigned ||
          o.owner === a.value.id ||
          a.value.application?.user !== a.value.id ||
          a.value.application?.id !== o.assigned ||
          ['已完成', '已取消'].includes(o.status)
        )
          return []
        return [{ no: o.no, name: o.name, amount: commission(o) }]
      })
    : [],
)
const secondIncome = computed(() => secondAppearance.value && ['summary', 'ledger'].includes(tab.value))
// 旧页面只属于进入时的账号与身份。停用人员仍可从用户端重新进入本人的钱包。
watch(a, (account) => {
  if (account) return
  expired.value = true
  panel.value = expanded.value = selected.value = ''
  tx.value = null
  amount.value = tail.value = method.value = error.value = ''
  agreed.value = focus.value = false
}, { flush: 'sync' })

// 账务归属与服务单查看权分别核对。只给展示层必要的编号和版本，不传原单、申请或账户。
const related = computed(() => {
  const result = new Map()
  const member = a.value?.application
  if (!secondIncome.value || !allowed.value || !member || member.user !== a.value.id) return result
  for (const { account, order } of records()) {
    if (order.assigned !== member.id || !relation(account, order, member)) continue
    result.set(order.no, { no: order.no, version: order.version })
  }
  return result
})
function viewOrder(link) {
  const row = link && related.value.get(link.no)
  if (!staff || !a.value || !row || row.version !== link.version) return toast('请重新核对服务单')
  openOrder(row)
}
const estimates = computed(() => forecast.value
  .filter(item => related.value.has(item.no))
  .map(item => ({ ...item, link: staff ? related.value.get(item.no) : null })))

// 冻结行保留当时的转入方向。付款已在途或结束时，不再断言“尚未打款”。
function flowNote(item, request) {
  if (!item.frozen) return ''
  if (item.frozen > 0) {
    if (!request || request.closed) return '申请时由可用转入冻结'
    if (request.unknown) return '打款结果待核实，仍在冻结'
    if (request.status === '打款中') return '正在打款，仍在冻结'
  }
  return item.change.note
}

const bills = computed(() => {
  if (!secondIncome.value || !w.value || tab.value !== 'ledger') return []
  const funds = !!index.value
  const lines = new Map(w.value.commission.map(line => [line.no, line]))
  const requests = funds && new Map(w.value.requests.map(row => [row.no, row]))
  return entries.value.map(item => {
    const withdrawal = funds && item.kind.startsWith('提现')
    const line = withdrawal || item.kind === '补偿' ? null : lines.get(item.no)
    const source = line?.base || (item.kind === '补偿' ? item.no : '')
    const link = staff && source ? related.value.get(source) : null
    const id = funds ? item.id : item.no
    const details = []
    if (expanded.value === id) {
      if (funds) {
        details.push(['资金流水', item.id])
        if (item.original) details.push(['原扣款流水', item.original])
        if (item.frozen && item.free) details.push(['冻结变动', staffMoney(item.frozen, '¥', true)])
        details.push(['变动后可用', staffMoney(item.available)], ['变动后冻结', staffMoney(item.locked)])
      } else {
        const paid = item.fund && w.value.log.find(flow => flow.id === item.fund)
        if (paid && paid.no === item.no) details.push(['到账时间', localTime(paid.at)])
        if (item.fund) details.push(['到账流水', item.fund])
        if (item.target) details.push(['核准追回', staffMoney(item.target)])
      }
      if (item.basis) details.push([withdrawal ? '处理结果' : '依据', item.basis])
      if (source && source !== item.no) details.push(['原服务单', source])
      details.push([withdrawal ? '提现申请' : line?.kind === '加时佣金' ? '加时补款单' : '服务单', item.no])
    }
    const status = item.status === '暂停' ? '暂停结算' : item.status
    return {
      id, details, link, kind: item.kind, name: line?.name || '',
      amount: funds ? item.change.amount : staffMoney(item.amount),
      credit: funds && item.free > 0,
      bucket: funds && item.frozen ? (item.free ? '可用' : '冻结') : '',
      time: (funds ? '' : '完单 ') + localTime(item.at),
      state: funds ? flowNote(item, requests.get(item.no)) : status,
      due: !funds && item.status === '待结算' ? localTime(item.settleAt) : '',
    }
  })
})
function toggleEntry(id) {
  if (a.value) expanded.value = expanded.value === id ? '' : id
}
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
onShow(() => {
  if (a.value) synchronizeOrders()
})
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
  <view class="care-page bc" :class="secondIncome ? 'care-second income-b' : 'care-equity'">
    <view class="care-header"><custom-page-header :inverse="!secondIncome" back :title="tabs[tab]" /></view>
    <template v-if="a">
      <income-second v-if="secondIncome" class="wallet-b" :summary="tab === 'summary'" :balance="balance"
        :commissions="w.commission.length" :requests="w.requests.length" :estimates="tab === 'summary' ? estimates : []"
        :index="index" :bills="bills" @filter="filterBy" @toggle="toggleEntry" @order="viewOrder"
        @ledger="open('ledger', $event)" @cash="open('cash')" @records="open('records')" />
      <template v-else-if="tab === 'summary'">
        <view class="bc-hero">
          <view class="bc-between"
            ><view>可用余额（元）</view><text class="gold">{{ staff ? '服务人员' : '本人账号' }}</text></view
          >
          <view class="figure">{{ staffMoney(balance.free, '') }}</view>
          <view class="ledger"
            ><view v-for="(v, i) in [balance.waiting, balance.paused, balance.frozen]" :key="i"
              ><view>{{ staffMoney(v, '') }}</view
              ><text>{{ ['待结算', '暂停结算', '提现冻结'][i] }}</text></view
            ></view
          >
        </view>
        <view class="bc-alert bc-spaced" v-if="balance.owed"
          >待追回 {{ staffMoney(balance.owed) }}，后续可用金额将优先扣回。</view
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
            >{{ f.name }} · {{ f.no }}<text class="bc-nowrap">{{ staffMoney(f.amount) }}</text></view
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
            class="bc-case entry"
            @tap="expanded = expanded === (x.id || x.no) ? '' : x.id || x.no"
          >
            <view class="bc-between entry-heading">
              <text>{{ x.kind }}</text>
              <view class="entry-amount">
                <text v-if="index && x.frozen" class="balance-label">{{ x.free ? '可用' : '支出' }}</text>
                <text class="bc-money">{{ index ? x.change.amount : staffMoney(x.amount) }}</text>
              </view>
            </view>
            <view v-if="index" class="change-note">{{ x.change.note }}</view>
            <view class="bc-note">{{ x.no }} · {{ index ? localTime(x.at) : x.status }} ›</view>
            <view v-if="!index" class="bc-note"
              >{{ x.name }} · {{ x.basis }}<view>预计结算 {{ localTime(x.settleAt) }}</view></view
            >
            <view v-if="expanded === (x.id || x.no)" class="bc-note receipt">
              <template v-if="index"
                >{{ x.id }} · {{ x.basis || x.kind
                }}<view>变动后可用 {{ staffMoney(x.available) }} · 冻结 {{ staffMoney(x.locked) }}</view
                >{{ x.original ? '原流水 ' + x.original : '' }}</template
              >
              <template v-else
                >完单 {{ localTime(x.at)
                }}<view>{{ x.fund ? '到账流水 ' + x.fund : '履约与争议状态复核后结算' }}</view
                >{{ x.target ? '核准追回 ' + staffMoney(x.target) : '' }}</template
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
            /><view class="bc-link all" @tap="amount = (balance.free / 100).toFixed(2)">全部</view></view
          >
          <view class="bc-note"
            >可用 {{ staffMoney(balance.free) }} · 最低 {{ staffMoney(rules.min) }} · 每日 {{ rules.limit }} 次</view
          >
          <view class="bc-row"
            >手续费<text>{{ staffMoney(rules.fee) }}</text></view
          >
          <view class="bc-row"
            >预计实到<text class="bc-money">{{ staffMoney(q.net >= 0 ? q.net : null) }}</text></view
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
          ><view class="bc-head">冻结 {{ staffMoney(balance.frozen) }}</view
          ><view class="bc-sub">审核通过后仍冻结，打款成功仅扣冻结款。</view></view
        >
        <view v-if="!w.requests.length" class="bc-card">暂无提现申请</view>
        <view v-for="r in w.requests" :key="r.no" class="bc-card">
          <view class="bc-between"
            ><text class="bc-money">{{ staffMoney(r.amount) }}</text
            ><text class="bc-link status">{{ r.status }}</text></view
          >
          <view class="bc-note"
            >{{ r.no }} · {{ localTime(r.at) }}<view>{{ r.to.mask }}</view
            >手续费 {{ staffMoney(r.fee) }} · {{ r.receipt ? '实到' : '预计实到' }} {{ staffMoney(r.net) }}</view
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
            >申请金额<text>{{ staffMoney(tx.amount) }}</text></view
          ><view class="bc-row"
            >手续费<text>{{ staffMoney(tx.fee) }}</text></view
          ><view class="bc-row"
            >预计实到<text class="bc-money">{{ staffMoney(tx.net) }}</text></view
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
.income-b { padding-bottom:calc(14px + env(safe-area-inset-bottom)); }
.income-b .dev { padding:14px; font-size:12px; text-align:center; color:var(--care-muted); }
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
.entry-heading { flex-wrap:wrap; font-weight:600; }
.entry-amount { display:flex; gap:6px; align-items:baseline; margin-left:auto; }
.balance-label { color:#526b60; font-size:12px; font-weight:400; }
.entry-heading .bc-money { font-size:18px; }
.change-note { color:#486658; font-size:12px; margin-top:4px; }
.receipt { background:#f1f7f4; color:#3f5d4e; padding:10px 12px; border-radius:10px; }
.entry {
  min-height: 48px;
}
</style>
