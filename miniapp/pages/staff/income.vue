<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { ref, computed, watch } from 'vue'
import WithdrawalSecond from './components/withdrawal_second.vue'
import IncomeSecond from './components/income_second.vue'
import BalanceThird from './components/balance_third.vue'
import { relation } from '@/utils/staff.js'
import { openOrder } from '@/store/staff.js'
import { onLoad, onShow, onHide } from '@dcloudio/uni-app'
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
  recoveryCases,
  recoverIncome,
  receiveAs,
} from '@/utils/income.js'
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
const secondWithdrawal = computed(() => secondAppearance.value && ['cash', 'records'].includes(tab.value))
const methods = computed(() => rules.value?.methods?.filter(s => ['微信', '银行卡'].includes(s)) || [])
const sent = ref(false)
const myRequests = computed(() => w.value?.requests.filter(r => r.owner === owner) || [])
const request = no => w.value?.requests.find(r => r.no === no && r.owner === owner)
const pending = r => !!r && r.owner === owner && !r.closed && r.status === '待审核'

// 保留原输入规则。长金额从十进制文本直接取分，避免乘除 100 产生一分偏差。
function inputCents(value) {
  const text = String(value).trim()
  if (!/^\d+(\.\d{1,2})?$/.test(text)) return NaN
  const [yuan, fraction = ''] = text.split('.')
  return Number(yuan + fraction.padEnd(2, '0'))
}
function quote() {
  return a.value && cashQuote(a.value, inputCents(amount.value), method.value, tail.value)
}
const q = computed(quote)
const dest = computed(() => a.value && receiveAs(a.value, method.value, tail.value))
const form = computed(() => {
  if (!a.value || tab.value !== 'cash') return null
  const { fee, min, limit } = rules.value
  return {
    free: staffMoney(balance.value.free), min: staffMoney(min), limit, fee: staffMoney(fee),
    net: staffMoney(q.value.net > 0 && !q.value.error ? q.value.net : null),
    amount: amount.value, methods: methods.value, method: method.value,
    tail: method.value === '银行卡' ? tail.value : '', mask: dest.value?.mask || '',
    agreed: agreed.value, error: error.value, sent: sent.value,
  }
})
function all() {
  if (a.value) editAmount(staffMoney(balance.value.free, '').replace(/,/g, ''))
}
function editAmount(text) {
  error.value = ''
  amount.value = text
}
function editTail(text) {
  error.value = ''
  agreed.value = false
  tail.value = text
}
function acknowledge() {
  if (!dest.value) {
    error.value = method.value === '银行卡' ? '请填写虚构卡号的末四位' : '请选择已开放的收款方式'
    return
  }
  error.value = ''
  agreed.value = !agreed.value
}

const history = computed(() => myRequests.value.map(r => {
  const details = []
  const paid = r.status === '已打款'
  if (expanded.value === r.no) {
    details.push(['申请编号', r.no], ['本人收款', r.to.mask])
    if (r.reviewed) details.push(['审核通过', localTime(r.reviewed)])
    if (r.closed) details.push([paid ? '打款时间' : '处理时间', localTime(r.closed)])
    if (paid || !r.closed) {
      details.push(['手续费', staffMoney(r.fee)])
      if (r.fee) details.push([paid ? '实际打款' : '预计到账', staffMoney(r.net)])
    }
    if (paid && r.receipt) details.push(['模拟凭据', r.receipt])
  }
  const note = r.unknown ? '款项仍冻结，请勿重复申请。'
    : r.closed ? (paid ? '' : '已全额解冻，不收手续费。核准追回另列在资金变动中。')
      : r.status === '待打款' ? '审核已通过，申请金额仍冻结。' : '申请金额已冻结。'
  return {
    no: r.no, method: r.to.method, at: localTime(r.at), status: r.status,
    amount: staffMoney(r.amount), note, reason: r.note, details,
    canCancel: pending(r), unknown: !!r.unknown, closed: !!r.closed,
    events: demoMode ? eventsFor(r) : [],
  }
}))

// 审核与转账仅为本地开发事件。过期的选择不能顺着新状态继续处理。
function eventsFor(r) {
  if (!r || r.closed) return []
  if (pending(r)) return ['通过', '驳回']
  if (r.status === '待打款') return ['开始打款']
  if (r.status === '打款中') return r.unknown ? ['核实成功', '核实失败'] : ['未知', '核实成功', '核实失败']
  return []
}
function demoResult({ no, event }) {
  const row = request(no)
  if (demoMode && eventsFor(row).includes(event)) process(row, channel.indexOf(event))
}
const key = 'withdraw-' + Date.now()
const channel = ['通过', '开始打款', '未知', '核实成功', '核实失败', '驳回']
const dev = ref([])
const eventSources = new Map()
function refreshEvents() {
  if (!demoMode || !a.value) return
  // 保存选择器打开前的原单与依据，执行时再查原记录，避免按新列表位置核错单。
  eventSources.clear()
  const labels = ['推进至下一结算日', '业务时间前进 1 天', '核准追回 100 元', '冲正原扣款', '下一次提交失败']
  for (const d of recoveryCases(a.value)) {
    const index = eventSources.size ? labels.length : 2
    labels[index] = '核准追回 100 元 · ' + d.no + ' · ' + d.kind + d.ref
    eventSources.set(index, d)
  }
  dev.value = labels
}
onLoad((args) => {
  if (!a.value) return
  tab.value = Object.hasOwn(tabs, args.tab) ? args.tab : 'summary'
  index.value = Number(args.index) === 1 ? 1 : 0
  const previous = w.value.dest?.method
  method.value = methods.value.includes(previous) ? previous : methods.value[0] || ''
  tail.value = /^\d{4}$/.test(w.value.dest?.tail) ? w.value.dest.tail : ''
})
onShow(() => {
  if (a.value) synchronizeOrders()
  refreshEvents()
})
function open(t, i = 0) {
  if (a.value) go('staff/income', { tab: t, index: i })
}
function simulate(i) {
  if (!a.value || !demoMode) return
  const event = dev.value[i]
  if (!event) return
  const f = w.value.log.find((f) => f.kind === '追回')
  let failure = ''
  if (i === 0) {
    const next = w.value.commission.filter((x) => x.status === '待结算')
    if (!next.length) return toast('暂无待结算')
    advanceTo(Math.min(...next.map((c) => c.settleAt)))
  } else if (i === 1) advanceTo(businessTime() + day)
  else if (i === 2 || eventSources.has(i)) {
    const source = eventSources.get(i)
    const x = source && w.value.commission.find(c => c.no === source.no && c.base === source.base)
    failure = x ? recoverIncome(a.value, x.no, x.amount - 10000, '本地运营按原佣金核准追回', source)
      : '暂无关联原服务或加时的争议依据'
  } else if (i === 3)
    failure = f ? correct(a.value, f.id, 'fix-' + f.id, -f.free, '本地运营核实误扣') : '无原扣款'
  else lab.fault = '提交失败'
  synchronizeOrders()
  refreshEvents()
  toast(failure || event)
}
function filterBy(i) {
  index.value = i
  expanded.value = ''
}
function use(s) {
  if (!methods.value.includes(s) || method.value === s) return
  method.value = s
  agreed.value = false
  error.value = ''
}
function dismiss() {
  panel.value = selected.value = ''
  tx.value = null
}
function ask(item) {
  if (!a.value || panel.value || tab.value !== 'records') return
  const row = request(typeof item === 'string' ? item : item?.no)
  if (!pending(row)) return toast('申请状态已变化，请查看最新进度')
  selected.value = row.no
  tx.value = { amount: row.amount, to: { ...row.to } }
  panel.value = '撤回提现'
}

// 除当前报价，核对时的规则、旧收款设置和可用余额也必须保持有效。
function context() {
  const { min, limit, fee, methods: available } = terms(a.value)
  const { free, owed } = totals(a.value)
  const original = w.value.dest
  return JSON.stringify([amount.value, method.value, tail.value, agreed.value, min, limit, fee,
    available, free, owed, w.value.requests.length,
    original?.method, original?.tail])
}
function query() {
  if (!a.value || panel.value || sent.value || tab.value !== 'cash') return
  focus.value = false
  const offer = quote()
  error.value = !methods.value.length ? '暂无开放的收款方式'
    : offer.error || (!agreed.value ? '请确认收款方式属于本人' : '')
  if (error.value) {
    focus.value = !!offer.error
    return
  }
  tx.value = { ...offer, context: context() }
  panel.value = '核对提现'
}
function changed() {
  if (!panel.value || !a.value || !tx.value) return false
  const prior = tx.value
  if (panel.value === '撤回提现') {
    const row = request(selected.value)
    return !pending(row) || row.amount !== prior.amount || row.to.mask !== prior.to.mask
  }
  const offer = quote()
  return !agreed.value || !!offer.error || context() !== prior.context ||
    offer.amount !== prior.amount || offer.net !== prior.net || offer.fee !== prior.fee ||
    offer.to?.method !== prior.to.method || offer.to?.mask !== prior.to.mask
}
function invalidateReview() {
  const cancel = panel.value === '撤回提现'
  dismiss()
  if (cancel) return toast('申请状态已变化，请查看最新进度')
  agreed.value = false
  error.value = '提现信息已变化，请重新核对'
}
watch(changed, stale => { if (stale) invalidateReview() }, { flush: 'sync' })
onHide(() => { if (panel.value) dismiss() })
function confirm() {
  if (!a.value || !panel.value || !tx.value) return
  if (changed()) return invalidateReview()
  const cancel = panel.value === '撤回提现', no = selected.value
  const offer = cancel ? null : quote()
  dismiss()
  if (cancel) {
    const err = withdrawEvent(a.value, no, '撤回', { actor: a.value })
    toast(err || '已撤回，冻结款已释放')
    return
  }
  if (sent.value) return
  if (consume('提交失败')) {
    error.value = '网络异常，已保留输入，请核对原记录后重试'
    return
  }
  const wallet = w.value, before = wallet.dest
  wallet.dest = { method: method.value, tail: method.value === '银行卡' ? tail.value : '' }
  const result = withdrawFunds(a.value, a.value, offer, key)
  if (result.error) {
    wallet.dest = before
    error.value = result.error
    return
  }
  sent.value = true
  go('staff/income', { tab: 'records' }, true)
}
function process(r, i) {
  if (!a.value || !demoMode || tab.value !== 'records' || request(r.no) !== r) return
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
// #endif
// #ifndef PEIZHEN_PREVIEW
import LiveIncome from './components/live_income.vue'
import { useLiveIncome } from './live-income.js'
const {
  ready,
  loading,
  error,
  tab,
  pageTitle,
  summary,
  entries,
  entriesLoaded,
  entriesNextBeforeId,
  entriesLoading,
  entriesLoadingMore,
  entriesError,
  expandedEntryId,
  withdrawals,
  withdrawalsLoaded,
  withdrawalsNextBeforeId,
  withdrawalsLoading,
  withdrawalsLoadingMore,
  withdrawalsError,
  expandedWithdrawal,
  highlightedWithdrawal,
  inspectingWithdrawal,
  inspectError,
  rules,
  rulesLoading,
  rulesError,
  amountInput,
  selectedChannel,
  channelInputs,
  agreed,
  formError,
  effectiveAvailableText,
  activeChannelFields,
  estimatedQuote,
  previewDisplay,
  pendingCancel,
  previewing,
  submitting,
  preparingCancel,
  cancelling,
  verifying,
  needsReview,
  reviewVerifiedRead,
  reviewMessage,
  notice,
  noticeTone,
  busy,
  hasPanel,
  canStartPreview,
  switchTab,
  reload,
  refreshSummary,
  refreshEntries,
  loadMoreEntries,
  toggleEntry,
  refreshWithdrawals,
  loadMoreWithdrawals,
  toggleWithdrawal,
  inspectWithdrawal,
  refreshRules,
  setAmount,
  fillAllAvailable,
  setChannel,
  setChannelField,
  toggleAgreed,
  requestPreview,
  cancelPreview,
  confirmWithdrawalAction,
  requestCancelWithdrawal,
  dismissCancel,
  confirmCancelWithdrawal,
  verifyLatest,
  acknowledgeReview,
} = useLiveIncome()
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <view class="care-page bc" :class="secondAppearance ? ['care-second', tab === 'cash' ? 'cash-b' : 'income-b'] : thirdAppearance ? 'care-third care-equity' : 'care-equity'">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back :title="tabs[tab]" /></view>
    <template v-if="a">
      <income-second v-if="secondIncome" class="wallet-b" :summary="tab === 'summary'" :balance="balance"
        :commissions="w.commission.length" :requests="w.requests.length" :estimates="tab === 'summary' ? estimates : []"
        :index="index" :bills="bills" @filter="filterBy" @toggle="toggleEntry" @order="viewOrder"
        @ledger="open('ledger', $event)" @cash="open('cash')" @records="open('records')" />
      <withdrawal-second v-else-if="secondWithdrawal" class="withdraw-b"
        :form="form" :rows="tab === 'records' ? history : []" :expanded="expanded"
        :frozen="balance.frozen" :demo="demoMode" :can-apply="balance.free > 0 && !balance.owed"
        @amount="editAmount" @all="all" @method="use" @tail="editTail" @agree="acknowledge"
        @submit="query" @toggle="toggleEntry" @withdraw="ask" @simulate="demoResult"
        @records="open('records')" @cash="open('cash')" />
      <template v-else-if="tab === 'summary'">
        <balance-third v-if="thirdAppearance" :staff="staff" :free="staffMoney(balance.free, '')"
          :waiting="staffMoney(balance.waiting, '')" :paused="staffMoney(balance.paused, '')"
          :frozen="staffMoney(balance.frozen, '')" />
        <view v-else class="bc-hero">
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
            /><view class="bc-link all" @tap="all">全部</view></view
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
        <view v-for="r in myRequests" :key="r.no" class="bc-card">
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
      <custom-panel v-if="panel" :title="panel" :second="secondWithdrawal" :sensitive="secondWithdrawal" @close="dismiss">
        <view v-if="secondWithdrawal && tx" class="review">
          <view class="bc-between"><text>本人收款</text><text>{{ tx.to.mask }}</text></view>
          <template v-if="panel === '核对提现'">
            <view class="bc-between">申请金额<text>{{ staffMoney(tx.amount) }}</text></view>
            <view class="bc-between">手续费<text>{{ staffMoney(tx.fee) }}</text></view>
            <view class="bc-between total">预计到账<text>{{ staffMoney(tx.net) }}</text></view>
            <view class="hint">提交后冻结申请全额。预计 1 至 3 个工作日，以实际处理结果为准。</view>
          </template>
          <template v-else>
            <view class="bc-between">申请编号<text>{{ selected }}</text></view>
            <view class="bc-between total">解冻金额<text>{{ staffMoney(tx.amount) }}</text></view>
            <view class="hint">撤回免手续费。全额解冻后，如有核准追回款项，将另列扣回。</view>
          </template>
        </view>
        <view class="bc-note" v-else-if="panel === '撤回提现'"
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
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <page-meta :page-style="hasPanel ? 'overflow:hidden' : ''" />
  <live-income class="live-income-content"
    :second-appearance="secondAppearance"
    :third-appearance="thirdAppearance"
    :ready="ready"
    :loading="loading"
    :error="error"
    :tab="tab"
    :page-title="pageTitle"
    :summary="summary"
    :entries="entries"
    :entries-loaded="entriesLoaded"
    :entries-next-before-id="entriesNextBeforeId"
    :entries-loading="entriesLoading"
    :entries-loading-more="entriesLoadingMore"
    :entries-error="entriesError"
    :expanded-entry-id="expandedEntryId"
    :withdrawals="withdrawals"
    :withdrawals-loaded="withdrawalsLoaded"
    :withdrawals-next-before-id="withdrawalsNextBeforeId"
    :withdrawals-loading="withdrawalsLoading"
    :withdrawals-loading-more="withdrawalsLoadingMore"
    :withdrawals-error="withdrawalsError"
    :expanded-withdrawal="expandedWithdrawal"
    :highlighted-withdrawal="highlightedWithdrawal"
    :inspecting-withdrawal="inspectingWithdrawal"
    :inspect-error="inspectError"
    :rules="rules"
    :rules-loading="rulesLoading"
    :rules-error="rulesError"
    :amount-input="amountInput"
    :selected-channel="selectedChannel"
    :channel-inputs="channelInputs"
    :agreed="agreed"
    :form-error="formError"
    :effective-available-text="effectiveAvailableText"
    :active-channel-fields="activeChannelFields"
    :estimated-quote="estimatedQuote"
    :preview-display="previewDisplay"
    :pending-cancel="pendingCancel"
    :previewing="previewing"
    :submitting="submitting"
    :preparing-cancel="preparingCancel"
    :cancelling="cancelling"
    :verifying="verifying"
    :needs-review="needsReview"
    :review-verified-read="reviewVerifiedRead"
    :review-message="reviewMessage"
    :notice="notice"
    :notice-tone="noticeTone"
    :busy="busy"
    :can-start-preview="canStartPreview"
    @switch-tab="switchTab"
    @reload="reload"
    @refresh-summary="refreshSummary"
    @refresh-entries="refreshEntries"
    @load-more-entries="loadMoreEntries"
    @toggle-entry="toggleEntry"
    @refresh-withdrawals="refreshWithdrawals"
    @load-more-withdrawals="loadMoreWithdrawals"
    @toggle-withdrawal="toggleWithdrawal"
    @inspect-withdrawal="inspectWithdrawal"
    @refresh-rules="refreshRules"
    @amount="setAmount"
    @fill-all="fillAllAvailable"
    @channel="setChannel"
    @field="setChannelField($event.name, $event.value)"
    @toggle-agreed="toggleAgreed"
    @preview="requestPreview"
    @cancel-preview="cancelPreview"
    @confirm-withdrawal="confirmWithdrawalAction"
    @request-cancel="requestCancelWithdrawal"
    @dismiss-cancel="dismissCancel"
    @confirm-cancel="confirmCancelWithdrawal"
    @verify="verifyLatest"
    @acknowledge="acknowledgeReview"
  />
  <!-- #endif -->
</template>
<style scoped>
/* #ifdef PEIZHEN_PREVIEW */
.cash-b { padding-bottom:calc(166px + env(safe-area-inset-bottom)); }
.income-b { padding-bottom:calc(14px + env(safe-area-inset-bottom)); }
.review { font-size:14px; font-variant-numeric:tabular-nums; }
.review .bc-between { padding:16rpx 0; color:var(--care-muted); }
.review .bc-between text:last-child { color:var(--care-text); text-align:right; overflow-wrap:anywhere; }
.review .total { border-top:1px solid var(--care-border); color:var(--care-link); font-weight:600; }
.review .total text:last-child { color:var(--care-link); font-size:max(18px,36rpx); }
.review .hint { color:#805129; background:var(--care-tint); font-size:13px; line-height:1.55; padding:20rpx; margin:10rpx 0 24rpx; border-radius:10rpx; }
.care-second .dev { padding:14px; font-size:12px; text-align:center; color:var(--care-muted); }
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
.care-third .receipt { color:var(--care-text); background:#edf9f8; }
.care-third .entry-heading { align-items:baseline; gap:6px; }
.care-third .entry-amount { min-width:0; overflow-wrap:anywhere; flex-wrap:wrap; justify-content:flex-end; }
.care-third .entry { border-color:var(--care-border); }
/* #endif */
</style>
