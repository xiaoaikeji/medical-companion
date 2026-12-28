<script setup>
import StaffOrdersSecond from './components/staff_orders_second.vue'
import BoardThird from './components/board_third.vue'
import StaffSecond from './components/staff_second.vue'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { computed, ref } from 'vue'
import { onLoad, onShow } from '@dcloudio/uni-app'
import { go, changeRole, records, consume, businessTime, toast } from '@/store/local.js'
import { avatar, saving, chooseAvatar } from '@/store/account.js'
import {score} from '@/utils/reviews.js'
import { useStaff, openOrder, shortTime, receptionNotice } from '@/store/staff.js'
import { invitationTime, staffMoney, taskLabel, workOverview } from '@/utils/staff-display.js'
import { dateKey, ranges, hm } from '@/utils/schedule.js'
import { localTime } from '@/utils/format.js'
import { careIcons } from '@/config/care-icons.js'
const { member: p, at, time, list, tick, toggleRest: changeRest, shown } = useStaff()
const titles = ['工作台', '接单', '服务订单', '我的']
const tabs = ['待服务', '服务中', '待确认完成', '历史']
const index = ref(0),
  filter = ref(0),
  failed = ref(false),
  limit = ref(20)
const expanded = ref(false)
const invites = computed(() =>
  list.value.filter((r) => r.stage === 'invite').sort((a, b) => a.until - b.until)
    .map(r => ({ ...r, deadline: invitationTime(r.until, at.value) })),
)
const closed = computed(() =>
  p.value
    ? records().flatMap(({ order }) =>
        order.owner === p.value.user ? [] : (order.rounds || [])
          .filter((r) => r.staff === p.value.id && r.result !== '已接单')
          .map((r) => ({ result: r.result, time: localTime(r.at), at: r.at })),
      )
    : [],
)
const jobs = computed(() => list.value.filter((r) => r.stage !== 'invite').sort((a, b) => b.start - a.start))
const live = computed(() => jobs.value.filter((r) => r.stage === 'active').reverse())
const today = computed(() =>
  live.value.filter((r) => dateKey(r.start) <= dateKey(time.value) && dateKey(r.end) >= dateKey(time.value)),
)
const work = computed(
  () =>
    ranges(p.value, time.value)
      .map(([a, b]) => hm(a) + '–' + hm(b))
      .join('、'),
)
const todos = computed(() => [
  ...invites.value,
  ...live.value.filter(
    (r) => r.restricted || r.warning || r.help || r.missing?.length || r.extra || r.exit || r.handover,
  ),
])
const count = computed(() => jobs.value.filter((r) => r.status === '待用户确认完成').length)
const filtered = computed(() =>
  jobs.value.filter(
    (r) =>
      [
        ['待确认', '待服务'].includes(r.status),
        r.status === '服务中',
        r.status === '待用户确认完成',
        ['已完成', '已取消'].includes(r.status),
      ][filter.value],
  ),
)
const rows = computed(() => (index.value === 1 ? invites.value : filtered.value.slice(0, limit.value)))
const ended = computed(() => index.value === 1 && filter.value === 1)
const listTabs = computed(() => index.value === 1
  ? [!failed.value && invites.value.length ? '待接邀请 ' + invites.value.length : '待接邀请', '已结束']
  : tabs)
const results = computed(() => ended.value && !failed.value
  ? [...closed.value].sort((a, b) => b.at - a.at).slice(0, limit.value).map(({ result, time }) => ({ result, time }))
  : [])
const notice = computed(() => index.value === 1 && !ended.value && p.value ? receptionNotice(p.value, time.value) : '')
const emptyText = computed(() => index.value === 1
  ? (ended.value ? '暂无已结束的邀请' : '暂无待接邀请')
  : ['暂无待服务订单', '暂无进行中的服务', '暂无等待用户确认的订单', '暂无历史订单'][filter.value])

function serviceNotice(r) {
  if (r.restricted || r.warning || r.help) return r.restricted || r.warning || r.help
  if (r.exit) return '退出申请 · ' + r.exit
  if (r.handover) return r.handover
  if (r.checkin === '客服核实中') return '到场签到待客服核实'
  if (r.extra?.status === '待双方确认')
    return r.extra.by === '下单人' ? '用户申请加时，待你确认' : '已申请加时，待用户确认'
  if (r.stage === 'compensation' && r.compensation) return '出发与到场补偿 · ' + r.compensation
  if (r.paused) return '暂停自动完成'
  return r.early ? '提前结束，已处理' : ''
}

// 只给列表传递摘要，不带办理事项、授权资料和付款明细。
const summaries = computed(() => {
  if (failed.value || ended.value) return []
  return rows.value.map(r => {
    const { no, version, round, name, time, area, person, type, deadline } = r
    const start = time || localTime(r.start)
    const finish = localTime(r.end)
    const until = finish.slice(0, 10) === start.slice(0, 10) ? finish.slice(11) : finish.slice(5)
    const warning = deadline ? r.warning : serviceNotice(r)
    return {
      no, version, round, name, area, person, type, deadline, warning,
      period: start + ' – ' + until,
      title: r.title,
      action: deadline ? (warning ? '查看邀请' : '处理邀请') : r.stage === 'compensation' ? '查看补偿' : '查看详情',
      commission: deadline ? staffMoney(r.estimate) : '',
    }
  })
})
function openItem(item) {
  if (!shown.value || !p.value || failed.value || ended.value || secondPanel.value) return
  tick()
  const row = rows.value.find(r => r.no === item.no && r.version === item.version && r.round === item.round)
  if (row) openOrder(row)
  else toast('安排已变化，请查看最新列表')
}
const links = [
  ['calendar', '我的排班', 'staff/schedule'],
  ['shield', '技能与偏好', 'staff/skills'],
  ['document', '请假进度', 'staff/leave'],
  ['support', '联系客服', ''],
]
const secondPanel = computed(() => secondAppearance.value && (index.value === 0 || index.value === 3))
const identity = computed(() => {
  if (!p.value) return null
  const { name, title, rest, region, scope, until } = p.value
  const expired = !!until && until <= time.value
  const state = expired ? '资格到期' : rest ? '休息中' : '接单中'
  const action = expired ? '查看资格' : rest ? '恢复接单' : '暂停接单'
  return { name, title, rest, region, scope, state, action, expired }
})
function toggleRest() {
  if (secondAppearance.value) {
    if (!secondPanel.value || !shown.value || !p.value) return
    // 资格可能在两次页面计时之间到期，只复核人员整体期限。
    time.value = businessTime()
    if (identity.value.expired) return toast('资格已到期，暂不能接新单')
  }
  changeRest()
}
function thirdReception() {
  if (!thirdAppearance.value || !shown.value || !p.value || ![0, 3].includes(index.value)) return
  // 点按时可能已经跨过资格期限，不能沿用上次刷新时的接单按钮。
  time.value = businessTime()
  if (identity.value.expired) return go('staff/skills')
  changeRest()
}
const overview = computed(() => {
  if (!p.value || index.value !== 0) return null
  const board = workOverview(today.value, todos.value, jobs.value, time.value)
  return {
    ...board,
    today: board.today.map(row => ({ ...row, clock: shortTime(row.start) })),
    date: dateKey(time.value).slice(5).replace('-', '月') + '日',
    work: work.value,
    invites: invites.value.length,
    pending: count.value,
  }
})
const rating = computed(() => index.value === 3 && p.value ? score(records(), p.value.id) : '')
function openSummary(item) {
  if (!item || !shown.value || !p.value || index.value !== 0) return
  const row = list.value.find(r => r.no === item.no && r.version === item.version && r.round === item.round)
  if (row) openOrder(row)
}
function showToday() {
  const { statusBarHeight } = uni.getWindowInfo()
  uni.pageScrollTo({ selector: '#today', offsetTop: -(statusBarHeight + 70), duration: 200 })
}
function select(i, f = 0) {
  expanded.value = false
  index.value = i
  filter.value = f
  limit.value = 20
  failed.value = !!consume('列表失败')
  uni.pageScrollTo({ scrollTop: 0, duration: 0 })
}
onLoad((q) => {
  if (q.tab) select(Number(q.tab))
})
onShow(() => {
  if (!secondAppearance.value && index.value === 1 && !invites.value.length && live.value.length) filter.value = 0
})
</script>
<template>
  <view v-if="p" class="care-page care-work" :class="{ 'care-second': secondAppearance, 'care-third': thirdAppearance }">
    <view class="care-header"
      ><custom-page-header :title="titles[index]" :inverse="!secondAppearance && !thirdAppearance" />
      <view v-if="secondAppearance && !secondPanel" class="staff-strip" role="tablist">
        <view v-for="(s, i) in listTabs" :key="i" :id="'staff-filter-' + i" class="staff-filter"
          :class="{ current: i === filter }" role="tab" :aria-selected="i === filter"
          hover-class="bc-press" @tap="select(index, i)">{{ s }}</view>
      </view>
      <view v-else-if="index === 2" class="segments">
        <view
          v-for="(s, i) in tabs"
          :key="s"
          class="filter"
          :class="{ chosen: i === filter }"
          @tap="select(2, i)"
          >{{ s }}</view
        >
      </view>
    </view>
    <StaffSecond
      v-if="secondPanel" class="work-b" :identity="identity" :board="overview" :rating="rating"
      :links="links" :avatar="avatar" :saving="saving" :expanded="expanded"
      @rest="toggleRest" @user="p && shown && changeRole(false)" @avatar="p && shown && chooseAvatar($event)"
      @navigate="p && shown && go($event)" @select="select" @order="openSummary" @expand="expanded = !expanded"
    />
    <StaffOrdersSecond v-else-if="secondAppearance" class="orders-b"
      :failed="failed" :rows="summaries" :results="results" :empty-text="emptyText"
      :more="ended ? limit < closed.length : index === 2 && limit < filtered.length"
      :notice="notice"
      @visit="openItem" @retry="select(index, filter)" @more="limit += 20" />
    <template v-else-if="index === 0">
      <board-third v-if="thirdAppearance" :identity="identity"
        :invites="invites.length" :today="today.length" :waiting="count"
        @rest="thirdReception" @skills="p && shown && go('staff/skills')"
        @invites="select(1)" @today="showToday" @waiting="select(2, 2)" />
      <view v-else class="bc-hero">
        <view class="bc-between"
          ><view class="bc-head">{{ p.name }}</view
          ><view class="rest" aria-role="button" hover-class="bc-press" @tap="toggleRest"><text>{{ p.rest ? '恢复接单' : '暂停接单' }}</text></view></view
        >
        <view class="bc-sub">{{
          p.rest ? '休息中 · 仍可处理已接订单' : '接单中 · ' + p.region + ' · ' + p.scope
        }}</view>
        <view class="summary">
          <view @tap="select(1)"
            ><text>{{ invites.length }}</text
            >待接邀请</view
          >
          <view @tap="showToday"
            ><text>{{ today.length }}</text
            >今日安排</view
          >
          <view @tap="select(2, 2)"
            ><text>{{ count }}</text
            >待确认完成</view
          >
        </view>
      </view>
      <view v-if="todos.length" class="bc-card">
        <view class="bc-between todo-heading">
          <view class="bc-title">待处理 · {{ todos.length }}</view>
          <view v-if="todos.length > 3" class="more-tasks" aria-role="button" hover-class="bc-press"
            @tap="expanded = !expanded">{{ expanded ? '收起' : '查看全部 ' + todos.length + ' 项' }}</view>
        </view>
        <view v-for="r in (expanded ? todos : todos.slice(0, 3))" :key="r.no" class="bc-row todo" @tap="openOrder(r)">
          <view class="field-title bc-grow">{{ r.name }}</view>
          <text v-if="r.deadline" class="deadline" :class="{ urgent: r.deadline.urgent }">{{ r.deadline.label }}</text>
          <text v-else class="task-action">{{ taskLabel(r) }}</text>
          <image class="chevron" :src="careIcons.arrow" aria-hidden="true" />
          <view class="bc-note when">{{ r.time }} · {{ r.area }}</view>
        </view>
      </view>
      <view class="bc-card">
        <view class="bc-between" id="today">
          <view class="bc-title">今日安排</view
          ><view class="status schedule" @tap="go('staff/schedule')"
            >{{ dateKey(time).slice(5) }} · 排班 ›</view
          ></view
        >
        <view class="bc-note">{{ work || '今日休息' }}</view>
        <view v-for="r in today" :key="r.no" class="bc-row" @tap="openOrder(r)">
          <view class="status">{{ shortTime(r.start) }}</view
          ><view class="bc-grow"
            >{{ r.name }}<view class="bc-note">{{ r.area }}</view></view
          ><text class="bc-tag">{{ r.title }}</text>
        </view>
        <view v-if="!today.length" class="empty">今天暂无服务安排</view>
      </view>
      <view class="bc-card shortcuts">
        <view v-for="link in links" :key="link[1]" class="quick">
          <view v-if="link[2]" @tap="go(link[2])"
            ><image class="symbol" :src="careIcons[link[0]]" />{{ link[1] }}</view
          >
          <custom-consultation v-else
            ><view class="consult"
              ><image class="symbol" :src="careIcons.support" />联系客服</view
            ></custom-consultation
          >
        </view>
      </view>
      <view class="bc-card">
        <view class="bc-between"
          ><view class="bc-title">最近服务</view
          ><view class="status" @tap="select(2, 3)">历史订单 ›</view></view
        >
        <view v-for="r in jobs.slice(0, 3)" :key="r.no" class="bc-row" @tap="openOrder(r)">
          <view
            >{{ r.name }}<view class="bc-note">{{ r.time }}</view></view
          ><text>{{ r.title }} ›</text>
        </view>
        <view v-if="!jobs.length" class="empty">接单后可在这里查看进度</view>
      </view>
    </template>
    <template v-else-if="index === 1 || index === 2">
      <view v-if="index === 1 && thirdAppearance && identity.expired" class="bc-hero">
        <view class="bc-head">{{ identity.state }}</view>
        <view class="bc-sub">暂不能接新单，请核对资格</view>
      </view>
      <view v-else-if="index === 1" class="bc-hero">
        <view class="bc-head">{{ p.rest ? '休息中' : '收到的邀请 · ' + invites.length }}</view>
        <view class="bc-sub">{{
          p.rest ? '恢复接单后才能接受有效邀请' : '仅显示发给你的邀请，到期后由客服重新协调'
        }}</view>
      </view>
      <custom-page-status
        v-if="failed"
        theme-class="care-state"
        kind="error"
        title="读取失败"
        primary="重新加载"
        @primary="failed = false"
      />
      <template v-else>
        <view v-if="!rows.length" class="bc-card empty">{{
          index === 1 ? '暂无待接邀请' : '暂无此类服务订单'
        }}</view>
        <view class="bc-card job" v-for="r in rows" :key="r.no" @tap="openOrder(r)">
          <view class="bc-between">
            <view class="field-title bc-grow">{{ r.name }}</view>
            <text v-if="r.deadline" class="deadline" :class="{ urgent: r.deadline.urgent }">{{ r.deadline.label }}</text>
            <text v-else class="order-status" :class="{
              pending: r.status === '待确认' || r.status === '待用户确认完成',
              done: r.status === '已完成' || r.status === '已取消',
            }">{{ r.title }}</text>
          </view>
          <view class="meta"><image :src="careIcons.calendar" />{{ r.time }}</view>
          <view class="meta"><image :src="careIcons.pin" />{{ r.area }}</view>
          <view class="meta"><image :src="careIcons.person" />{{ r.person }} · {{ r.type }}</view>
          <view
            v-if="r.restricted || r.warning || r.help || r.exit || r.handover || r.paused || r.early"
            class="bc-alert"
            >{{
              r.restricted ||
              r.warning ||
              r.help ||
              r.exit ||
              r.handover ||
              (r.paused ? '暂停自动完成' : '提前结束，已处理')
            }}</view
          >
          <view class="bottom">
            <view v-if="r.until"
              >预估佣金 <text class="bc-money">{{ staffMoney(r.estimate) }}</text></view
            ><view v-else class="bc-small">{{ r.no }}</view>
            <view class="job-action" :class="r.deadline?.urgent ? 'bc-primary' : 'bc-line'" aria-role="button" hover-class="bc-press">{{
              r.until ? '处理邀请' : r.stage === 'compensation' ? '查看补偿' : '查看详情'
            }}</view>
          </view>
        </view>
        <view v-if="index === 2 && limit < filtered.length" class="empty" @tap="limit += 20">查看更多</view>
        <view v-if="index === 1 && closed.length" class="bc-card">
          <view class="bc-title">已结束的邀请</view>
          <view v-for="(item, i) in closed.slice(-10)" :key="i" class="bc-row"
            >{{ item.time }}<text>{{ item.result }}</text></view
          >
        </view>
      </template>
    </template>
    <template v-else>
      <view v-if="thirdAppearance" class="bc-hero staff-hero">
        <view class="bc-between hero-bar">
          <text>服务人员</text>
          <view class="hero-switch" aria-role="button" hover-class="bc-press"
            @tap.stop="p && shown && changeRole(false)">
            <view class="switch-label"><image :src="careIcons.swap" aria-hidden="true" />切回用户端</view>
          </view>
        </view>
        <view class="bc-between hero-body">
          <custom-account-avatar :src="avatar" :disabled="saving" @choose="p && shown && chooseAvatar($event)" />
          <view class="staff-meta">
            <view class="staff-name">{{ identity.name }}</view>
            <view v-if="identity.title && identity.title !== '服务人员'" class="staff-title">{{ identity.title }}</view>
          </view>
        </view>
        <view class="bc-between hero-foot">
          <view class="bc-grow">
            <view class="hero-state">{{ identity.state }}</view>
            <view v-if="identity.expired || identity.rest" class="state-hint">
              {{ identity.expired ? '暂不能接新单' : '仍可处理已接订单' }}
            </view>
          </view>
          <view class="hero-act" aria-role="button" hover-class="bc-press" @tap="thirdReception">
            <text>{{ identity.action }}</text>
          </view>
        </view>
      </view>
      <view v-else class="bc-hero staff-profile">
        <view class="bc-between staff-info">
          <custom-account-avatar :src="avatar" :disabled="saving" @choose="p && chooseAvatar($event)" />
          <view class="staff-meta">
            <view class="staff-name">{{ p.name }}</view>
            <view class="staff-title">服务人员<text v-if="p.title && p.title !== '服务人员'"> · {{ p.title }}</text></view>
          </view>
          <view class="role-switch" aria-role="button" hover-class="role-pressed" :hover-start-time="0"
            @tap.stop="p && changeRole(false)">
            <view class="role-face"><image :src="careIcons.swap" aria-hidden="true" />切回用户端</view>
          </view>
        </view>
        <view class="bc-between reception">
          <text>{{ p.rest ? '休息中 · 仍可处理已接订单' : '接单中' }}</text>
          <view class="rest" aria-role="button" hover-class="bc-press" @tap="toggleRest"><text>{{ p.rest ? '恢复接单' : '暂停接单' }}</text></view>
        </view>
      </view>
      <view class="bc-card bc-list">
        <view v-for="link in links.slice(0, 3)" :key="link[1]" class="bc-row menu" @tap="go(link[2])"
          ><image class="symbol" :src="careIcons[link[0]]" /><text class="bc-grow">{{ link[1] }}</text
          ><text>›</text></view
        >
      </view>
      <view class="bc-card bc-list">
        <view class="bc-row reviews" @tap="go('orders/review')"
          ><image class="symbol" :src="careIcons.favorite" /><text class="bc-grow">我的评价</text
          >{{ score(records(),p.id) || '暂无评价' }} ›</view
        >
        <view class="bc-row income" @tap="go('staff/income')"
          ><image class="symbol" :src="careIcons.pass" /><text class="bc-grow">我的收入</text>›</view
        >
        <view class="bc-row account" @tap="go('ucenter/account')"
          ><image class="symbol" :src="careIcons.settings" /><text class="bc-grow">账号设置</text>›</view
        >
      </view>
    </template>
    <custom-staff-lab class="dev-staff" />
    <custom-appearance-tab-bar class="staff-tabs" current="" :staff-index="index" @select="select" />
  </view>
  <view v-else-if="thirdAppearance" class="care-page care-third">
    <view class="care-header"><custom-page-header back title="工作台" /></view>
    <custom-page-status compact theme-class="care-state" kind="empty" title="当前无法查看，请返回核对服务人员身份。" />
  </view>
</template>
<style scoped>
.staff-strip { display:flex; background:#fff; }
.staff-filter { flex:1; text-align:center; height:max(44px,98rpx); line-height:max(44px,98rpx); color:var(--care-muted); font-size:max(13px,29rpx); }
.staff-filter.current { font-weight:600; color:#343331; border-bottom:3rpx solid #393939; }
.care-work .symbol { width:21px; height:21px; flex:none; }
.staff-profile { padding:20px 16px 6px; }
.staff-meta { flex:1; min-width:0; overflow-wrap:anywhere; }
.staff-name { font-size:17px; font-weight:600; }
.staff-title { font-size:12px; color:#e1f1e9; margin-top:5px; line-height:1.5; }
.care-third .staff-hero { padding:4px 16px 8px; }
.hero-bar { font-size:13px; color:#e2fbf8; }
.hero-switch,.hero-act { display:flex; align-items:center; min-height:44px; flex:none; }
.switch-label { display:flex; align-items:center; gap:4px; padding:6px 11px; background:#ffffff22; border-radius:20px; color:white; }
.switch-label image { width:14px; height:14px; }
.hero-body { padding:4px 0 14px; gap:12px; }
.hero-body .staff-name { font-size:18px; }
.hero-body .staff-name,.hero-body .staff-title { text-wrap:balance; }
.hero-body .staff-title,.state-hint { font-size:13px; color:#e2fbf8; }
.hero-foot { border-top:1px solid #ffffff40; padding-top:6px; }
.hero-state { font-size:14px; font-weight:600; }
.state-hint { margin-top:3px; }
.hero-act text { font-size:13px; font-weight:600; color:var(--care-link); background:white; padding:7px 14px; border-radius:20px; }
.reception { font-size:13px; border-top:1px solid rgba(255,255,255,.2); margin-top:16px; padding-top:5px; }
.rest { display:flex; align-items:center; justify-content:center; min-height:44px; flex:none; font-size:13px; font-weight:500; }
.rest text { border:1px solid #ffffff66; padding:6px 12px; border-radius:18px; }
.todo {
  flex-wrap: wrap;
  gap: 4px 8px;
}
.todo .when {
  width: 100%;
  margin: 0;
  color:#526b60;
}
.todo-heading { margin:-9px 0 0; min-height:40px; }
.todo-heading .bc-title { margin:0; }
.more-tasks { font-size:13px; color:#176b51; padding:12px 0 12px 10px; }
.todo .chevron { width:12px; height:12px; }
.task-action { max-width:48%; font-weight:500; color:#84551b; font-size:13px; }
.todo .field-title { font-size:15px; }

.summary,
.shortcuts,
.segments {
  display: flex;
  justify-content: space-around;
  align-items: center;
  text-align: center;
  font-size: 12px;
}
.summary {
  margin-top: 16px;
  color: #e2f1e7;
}
.summary view {
  flex: 1;
}
.summary text {
  display: block;
  font-size: 21px;
  font-weight: 600;
  color: white;
}
.segments {
  background: white;
  color: #557163;
  font-size: 13px;
}
.filter {
  padding: 15px 4px;
  position: relative;
}
.chosen {
  color: #147354;
  font-weight: 650;
}
.chosen::after {
  content: '';
  position: absolute;
  bottom: 4px;
  height: 3px;
  width: 24px;
  left: calc(50% - 12px);
  border-radius: 3px;
  background: var(--care-accent);
}
.quick,
.consult {
  text-align: center;
  flex: 1;
  font-size: 12px;
  color: #315343;
}
.quick .symbol {
  display: block;
  margin: 0 auto 8px;
  width: 38px;
  height: 38px;
  box-sizing:border-box;
  padding:8px;
  background:#edf7f1;
  border-radius:13px;
}
.empty {
  padding: 26px 0;
  text-align: center;
  font-size: 13px;
  color: #63796e;
}
.bottom {
  display:flex; gap:8px; align-items:center; flex-wrap:wrap;
  color:#526c60; font-size:12px; margin-top:12px; padding-top:10px;
  border-top:1px solid #e6eeea; justify-content:space-between;
}
.job .meta { margin-top:7px; }
.job .job-action { flex:none; min-height:40px; font-size:13px; padding:9px 15px; margin-left:auto; }
.job .bc-money { font-size:18px; white-space:nowrap; }
.bottom .bc-small { flex:1; min-width:0; }
.order-status { flex:none; font-size:12px; font-weight:600; color:#176b51; background:#e7f6ed; padding:4px 9px; border-radius:14px; }
.order-status.pending { background:#fff1e6; color:#a4451d; }
.order-status.done { background:#f2f5f3; color:#52665c; }
.care-third .more-tasks, .care-third .task-action, .care-third .chosen { color:var(--care-link); }
.care-third .empty, .care-third .bottom, .care-third .segments { color:var(--care-muted); }
.care-third .quick, .care-third .consult { color:var(--care-text); min-width:0; }
.care-third .quick .symbol { background:var(--care-tint); border-radius:50%; }
.care-third .job .job-action { border-radius:40rpx; min-height:44px; }
.care-third .filter { flex:1; text-align:center; padding:14px 1px; }
.care-third .chosen::after { bottom:0; width:36px; left:calc(50% - 18px); }
</style>
