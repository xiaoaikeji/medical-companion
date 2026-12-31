<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { computed, ref, watch } from 'vue'
import { onShow, onHide } from '@dcloudio/uni-app'
import ClosureSecond from './components/closure_second.vue'
import ClosureThird from './components/closure_third.vue'
import {
  lab, active, allowed, go, user, records, exitPreview, refreshBenefits, synchronizeOrders,
  changeRole, toast, consume,
} from '@/store/local.js'
import { demoMode } from '@/store/session.js'
import { clearance, closeAccount } from '@/utils/closure.js'
import { claim, when } from '@/utils/benefits.js'
import { staffMoney } from '@/utils/staff-display.js'
import { totals, usable } from '@/utils/income.js'
import { relation } from '@/utils/staff.js'
import { actual } from '@/utils/reviews.js'

const epoch = lab.epoch, owner = active.value, role = lab.role, account = user.value
const staff = role === '服务人员', identity = account?.identity
const invalid = ref(false), visible = ref(false), failed = ref(false), revision = ref(0)
const a = computed(() => !invalid.value && epoch === lab.epoch && lab.role === role &&
  owner && owner === active.value && user.value === account && account?.id === owner &&
  usable(account) && account.identity === identity && (!staff || allowed.value) && account)
const verified = ref(false), waiver = ref(''), panel = ref(false), message = ref(''), busy = ref(false)
const events = ['测试身份核验通过', '测试身份核验失败', '模拟归属异常', '客服已核实归属', '领取本活动新人礼']
const result = computed(() => {
  // 手动复查时，即使没有响应式写入，也要按当前业务时钟重算到期权益。
  if (!a.value || failed.value || !revision.value) return
  return clearance(a.value, records())
})
const free = computed(() => {
  const { points, coupons } = result.value || {}
  return [points && points + ' 积分', coupons && coupons + ' 张免费券'].filter(Boolean).join('、')
})

// 核验只属于本页、本人和当次权益。数量没变但换了券或积分批次也要重看。
const snapshot = computed(() => {
  if (!result.value) return ''
  const p = account.application
  return JSON.stringify([account.identity, p?.id, p?.user, p?.status, p?.bound, p?.disabled, p?.deleted,
    result.value, account.coupons.filter(c => !c.held && !c.used && c.expires > when(account)),
    account.batches.filter(b => b.free > 0).map(b => [b.id, b.free, b.expires])])
})
const listVersion = ref(0)
const changed = '账号或待办事项有变化，请重新核对。'
function reset(note = '') {
  verified.value = panel.value = false
  waiver.value = ''
  message.value = note
}
watch(a, current => {
  if (!current) {
    invalid.value = true
    reset()
  }
}, { flush: 'sync' })
watch(snapshot, () => {
  listVersion.value++
  if (panel.value || verified.value || waiver.value) reset(changed)
}, { flush: 'sync' })

function check() {
  if (!a.value || !visible.value) return false
  if (lab.busy) {
    reset('账号处理尚未完成，请稍后重试。')
    return false
  }
  const before = snapshot.value
  try {
    synchronizeOrders()
    refreshBenefits()
    if (!a.value) return false
    failed.value = false
    revision.value++
    if (before && before !== snapshot.value) {
      reset(changed)
      return false
    }
    return !!result.value
  } catch {
    failed.value = true
    reset()
    return false
  }
}
function refresh(notify = false) {
  if (busy.value) return
  reset()
  if (check() && notify === true) toast(result.value.locks.length ? '已复查，仍有待办事项' : '已重新检查')
}
onShow(() => { visible.value = true; refresh() })
onHide(() => { visible.value = false; reset() })

function waive() {
  if (busy.value || panel.value || !demoMode || !check() || !result.value.waiver) return
  const selected = !!waiver.value
  if (secondAppearance.value) {
    if (result.value.locks.length) return
    reset()
  }
  waiver.value = selected ? '' : result.value.waiver
}
function handle(i) {
  if (!demoMode || busy.value || panel.value || !result.value || !check()) return
  if (i === 0 || i === 1) {
    if (result.value.locks.length) return toast('请先处理未办事项')
    if (secondAppearance.value && result.value.waiver !== waiver.value) return toast('请先确认放弃免费权益')
    verified.value = i === 0 && !consume('核验失败')
    message.value = verified.value ? '仅本地测试身份核验完成，请本人确认。' : '身份核验未通过，原账号仍保留。'
  } else if (i === 2 || i === 3) {
    if (i === 3 && !account.identityRisk) return toast('当前没有待核实的归属问题')
    reset()
    account.identityRisk = i === 2
    if (i === 3) {
      refresh()
      if (result.value) message.value = '模拟归属核实完成，已重新检查两端事项。'
    } else message.value = '仅模拟待核实状态，未向客服提交资料。'
  } else if (i === 4) {
    reset(claim(account, 'service', '新人') || '已领取本活动新人礼')
  }
}

const labels = {
  'staff/income': '收入与提现', 'staff/detail': '服务人员待办', 'orders/review': '服务人员待办',
  'benefits/purchase': '会员与权益', 'benefits/cards': '会员与权益', 'benefits/index': '会员与权益',
}
const staffLink = item => ['staff/detail', 'orders/review'].includes(item.page)
function groupOf(item) {
  if (item.page) return labels[item.page] || '订单与售后'
  if (item.title === '账号异常') return '账号归属'
  if (item.title === '会员资格待复核') return '会员与权益'
  if (['人员申请审核中', '履约费用待核定'].includes(item.title)) return '服务人员待办'
  return '待客服核实'
}
function canReadJob(item) {
  const member = account.application
  if (!allowed.value || !member || member.user !== owner) return false
  const no = item.args.no || item.note
  const row = records().find(r => r.order.no === no)
  if (!row) return false
  if (item.page === 'staff/detail') {
    const stage = relation(row.account, row.order, member)
    return !!stage && (stage !== 'invite' || row.order.invitation.id === item.args.round)
  }
  return actual(row.account, row.order, account)
}
function action(item) {
  if (!item.page) return ''
  if (item.page === 'staff/income') return item.args.tab ? '查记录' : '查账'
  if (staffLink(item) !== staff) return staff ? '切到用户端' : '切到工作台'
  return item.page === 'orders/detail' ? '看订单' : '查看'
}
const fundKeys = { 待结算: 'waiting', 暂停结算: 'paused', 可用余额: 'free', 冻结款: 'frozen', 待追回: 'owed' }
const groups = computed(() => {
  const sections = new Map()
  const funds = result.value && totals(account)
  for (const [index, item] of (result.value?.locks || []).entries()) {
    const name = groupOf(item)
    if (!sections.has(name)) sections.set(name, [])
    const restricted = (staffLink(item) || item.title === '履约费用待核定') && !canReadJob(item)
    const key = item.page === 'staff/income' && fundKeys[item.title]
    sections.get(name).push({
      id: listVersion.value + '-' + index,
      title: name === '账号归属' ? '待客服核实身份' : item.title,
      amount: key ? staffMoney(funds[key]) : '',
      note: name === '账号归属' ? '请联系下方客服，核实后再检查' : restricted
        ? '请联系客服核对原服务安排' : key ? item.note.split(' · ')[1] : item.note,
      link: restricted ? '' : action(item),
    })
  }
  return Array.from(sections, ([name, rows]) => ({ name, rows }))
})
function visitRow(id) {
  if (typeof id !== 'string' || !/^\d+-\d+$/.test(id)) return
  const [version, index] = id.split('-')
  if (+version === listVersion.value) visit(index)
}
function visit(index) {
  const item = result.value?.locks[index]
  if (!item?.page || busy.value || panel.value || !check()) return
  const isStaff = staffLink(item)
  if (isStaff && !canReadJob(item)) return toast('接单身份或原安排有变，请联系客服核实')
  reset()
  if (item.page !== 'staff/income' && isStaff !== staff) return changeRole(isStaff)
  go(item.page, item.args)
}
function ready() {
  if (!demoMode || busy.value || !check()) return false
  if (result.value.locks.length) return toast('请先处理未办事项')
  if (!verified.value) return toast('请先核验本人身份')
  if (result.value.waiver !== waiver.value) return toast('请确认剩余权益')
  return true
}
function next() {
  if (!panel.value && ready() === true) panel.value = true
}
async function confirm() {
  if (!panel.value || ready() !== true) return
  busy.value = true
  panel.value = false
  const path = account.avatar
  const error = closeAccount(account, user.value, records(), {
    verified: verified.value, id: owner, waiver: waiver.value, confirm: true,
  })
  if (error) {
    reset(error)
    busy.value = false
    return
  }
  if (path) uni.getFileSystemManager().removeSavedFile({ filePath: path, fail() {} })
  await exitPreview('注销')
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import LiveClosure from './components/live_closure.vue'
import { useLiveClosure } from './live-closure.js'
const {
  check,
  ownerSummary,
  previewView,
  loading,
  failed,
  blockedReason,
  previewing,
  confirming,
  selectedCouponIds,
  pointsChecked,
  selectionHint,
  notice,
  noticeTone,
  canView,
  busy,
  canRetry,
  statusTitle,
  statusDescription,
  canPreview,
  canConfirmNow,
  refresh,
  startPreview,
  toggleCoupon,
  togglePoints,
  toggleAllBenefits,
  confirmBenefits,
} = useLiveClosure()
// #endif
</script>
<template>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <view class="care-page bc" :class="secondAppearance ? 'care-second' : thirdAppearance ? 'care-third care-equity' : 'care-equity'">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="注销账号" /></view>
    <view v-if="!a" class="care-message">{{ busy ? '正在退出测试账号…' : '账号状态已变，请返回后重新进入。' }}</view>
    <view v-else-if="!result" class="care-message">
      当前无法核对注销条件
      <view class="bc-line keep" @tap="refresh">重新检查</view>
    </view>
    <closure-second v-else-if="secondAppearance" class="closure-b" :groups="groups" :count="result.locks.length"
      :free="free" :selected="!!waiver" :verified="verified" :message="message" :demo="demoMode"
      :events="events" @visit="visitRow" @refresh="refresh(true)"
      @waive="waive" @simulate="handle" @next="next" />
    <template v-else>
    <closure-third v-if="thirdAppearance" :groups="groups" :count="result.locks.length"
      :waiver="result.waiver" :selected="!!waiver && waiver === result.waiver"
      @visit="visitRow" @refresh="refresh(true)" @waive="waive" />
    <template v-else>
    <view class="bc-hero">
      <view class="bc-head">{{
        result.locks.length ? '还有 ' + result.locks.length + ' 项待处理' : '两端业务检查完成'
      }}</view>
      <view class="bc-sub"
        >注销后用户和服务人员身份一同失效。家庭档案和授权将清理，重新注册不会恢复。</view
      ></view
    >
    <view class="bc-card">
      <view class="bc-title">订单、权益与资金</view>
      <view v-for="(x, i) in result.locks" :key="i" class="bc-row lock" @tap="visit(i)">
        <view class="bc-grow"
          >{{ x.title }}<view class="bc-note">{{ x.note }}</view></view
        >
        <text class="bc-link">{{ x.page ? '去处理 ›' : '人工核实' }}</text></view
      >
      <view v-if="!result.locks.length" class="bc-note">未发现未完订单、待退权益或未结资金。</view>
      <view class="bc-row refresh" @tap="refresh">重新检查<text class="bc-link">刷新 ›</text></view></view
    >
    <view class="bc-card" v-if="result.waiver">
      <view class="bc-title">剩余免费权益</view>
      <view class="bc-note">{{ result.waiver }}。放弃后将无法找回。</view>
      <view class="bc-row waive" @tap="waive"
        >本人确认放弃以上权益<text class="bc-link">{{
          waiver === result.waiver ? '✓ 已确认' : '未确认'
        }}</text></view
      >
    </view>
    </template>
    <view class="bc-card">
      <view class="bc-title">本人核验</view>
      <view class="bc-note"
        >仅退出登录可保留账号。注销后必要交易凭据按要求限制访问并保留。{{
          demoMode ? '本地预览不注销真实微信账号。' : '请联系平台核实身份。'
        }}</view
      >
      <view v-if="message" class="bc-alert">{{ message }}</view>
      <picker v-if="demoMode" class="simulate" :range="events" @change="handle(+$event.detail.value)"
        ><view class="dev">开发预览 · 核验与客服结果 ›</view></picker
      >
      <custom-consultation><view class="bc-line">联系客服处理未结事项</view></custom-consultation>
    </view>
    <view class="bc-bar">
      <view class="bc-primary bc-grow next" :class="{ 'bc-muted': !!result.locks.length }" @tap="next">
        {{ result.locks.length ? '处理后再注销' : '下一步' }}
      </view>
    </view>
    </template>
    <custom-panel v-if="panel && a && result" sensitive :second="secondAppearance" title="确认注销测试账号" @close="reset()">
      <view v-if="secondAppearance" class="review">
        <view>两端将同时退出，家庭档案和授权将清理，重新注册也无法恢复。</view>
        <view v-if="free" class="loss">同时放弃 {{ free }}</view>
        <view class="bc-note">仅对本地测试账号生效，不影响微信账号。</view>
      </view>
      <view v-else class="bc-alert"
        >本人已了解两端将立即退出，资料与授权不可恢复。{{ waiver ? '确认放弃 ' + waiver + '。' : '' }}</view>
      <view class="bc-primary confirm" @tap="confirm">本人确认注销</view>
      <view class="bc-line keep" @tap="reset()">保留账号</view>
    </custom-panel>
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <view
    class="care-page bc live-closure"
    :class="[secondAppearance ? 'care-second' : thirdAppearance ? 'care-third care-equity' : 'care-equity',
      !canView ? 'care-empty-screen care-safe-end' : '']"
  >
    <view class="care-header">
      <custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="注销条件检查" />
    </view>
    <live-closure class="live-closure-content" :class="{ 'care-empty-slot': !canView }"
      :second-appearance="secondAppearance"
      :third-appearance="thirdAppearance"
      :can-view="canView"
      :loading="loading"
      :failed="failed"
      :blocked-reason="blockedReason"
      :status-title="statusTitle"
      :status-description="statusDescription"
      :can-retry="canRetry"
      :busy="busy"
      :owner-summary="ownerSummary"
      :check="check"
      :preview-view="previewView"
      :previewing="previewing"
      :confirming="confirming"
      :selected-coupon-ids="selectedCouponIds"
      :points-checked="pointsChecked"
      :can-preview="canPreview"
      :can-confirm-now="canConfirmNow"
      :selection-hint="selectionHint"
      :notice="notice"
      :notice-tone="noticeTone"
      @refresh="refresh(true)"
      @preview="startPreview"
      @toggle-coupon="toggleCoupon"
      @toggle-points="togglePoints"
      @toggle-all="toggleAllBenefits"
      @confirm="confirmBenefits"
    />
  </view>
  <!-- #endif -->
</template>
<style scoped>
/* #ifdef PEIZHEN_PREVIEW */
.keep { margin-top: 12px; }
.review { line-height: 1.65; margin-bottom: 16px; }
.loss { margin-top: 10px; font-weight: 600; color: var(--care-link); }
.care-third .confirm { background:#b6402b; }
.care-third .keep { color:var(--care-link); }
/* #endif */
</style>
