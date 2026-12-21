<script setup>
import { computed, ref } from 'vue'
import { onLoad, onShow } from '@dcloudio/uni-app'
import { go, changeRole, records, consume } from '@/store/local.js'
import { avatar, saving, chooseAvatar } from '@/store/account.js'
import {score} from '@/utils/reviews.js'
import { useStaff, openOrder, timerLabel, shortTime } from '@/store/staff.js'
import { dateKey, ranges, hm } from '@/utils/schedule.js'
import { localTime } from '@/mock/booking.js'
import { careIcons } from '@/config/care-icons.js'
const { member: p, at, time, list, toggleRest } = useStaff()
const titles = ['工作台', '接单', '服务订单', '我的']
const tabs = ['待服务', '服务中', '待确认完成', '历史']
const index = ref(0),
  filter = ref(0),
  failed = ref(false),
  limit = ref(20)
const invites = computed(() =>
  list.value.filter((r) => r.stage === 'invite').sort((a, b) => a.until - b.until),
)
const closed = computed(() =>
  p.value
    ? records().flatMap(({ order }) =>
        (order.rounds || [])
          .filter((r) => r.staff === p.value.id && r.result !== '已接单')
          .map((r) => ({ result: r.result, time: localTime(r.at) })),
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
      .join('、') || '今日休息',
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
const links = [
  ['calendar', '我的排班', 'staff/schedule'],
  ['shield', '技能与偏好', 'staff/skills'],
  ['document', '请假进度', 'staff/leave'],
  ['support', '联系客服', ''],
]
function select(i, f = 0) {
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
  if (index.value === 1 && !invites.value.length && live.value.length) filter.value = 0
})
</script>
<template>
  <view v-if="p" class="care-page work">
    <view class="care-header"
      ><custom-page-header :title="titles[index]" inverse />
      <view v-if="index === 2" class="segments">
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
    <template v-if="index === 0">
      <view class="bc-hero">
        <view class="bc-between"
          ><view class="bc-head">{{ p.name }}</view
          ><view class="framed rest" @tap="toggleRest">{{ p.rest ? '恢复接单' : '暂停接单' }}</view></view
        >
        <view class="bc-sub">{{
          p.rest ? '休息中 · 仍可处理已接订单' : '接单中 · ' + p.region + ' · ' + p.scope
        }}</view>
        <view class="summary">
          <view @tap="select(1)"
            ><text>{{ invites.length }}</text
            >待接邀请</view
          >
          <view @tap="select(2)"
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
        <view class="bc-title">待处理 · {{ todos.length }}</view>
        <view v-for="r in todos.slice(0, 3)" :key="r.no" class="bc-row todo" @tap="openOrder(r)">
          <view class="field-title bc-grow">{{ r.name }}</view>
          <view class="status"
            >{{
              r.until
                ? '剩余 ' + timerLabel(r.until - at + 999)
                : r.restricted
                  ? '资格复核'
                  : r.extra
                    ? '加时确认'
                    : r.help || r.exit || r.handover || r.title
            }}
            ›</view
          >
          <view class="bc-note when">{{ r.time }} · {{ r.area }}</view>
        </view>
      </view>
      <view class="bc-card">
        <view class="bc-between"
          ><view class="bc-title">今日安排</view
          ><view class="status schedule" @tap="go('staff/schedule')"
            >{{ dateKey(time).slice(5) }} · 排班 ›</view
          ></view
        >
        <view class="bc-note">{{ work }}</view>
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
      <view v-if="index === 1" class="bc-hero">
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
          <view class="bc-between"
            ><view class="type"><image :src="careIcons.clock" />{{ r.type }}</view
            ><text class="status" :class="{ deadline: r.until }">{{
              r.until ? '剩余 ' + timerLabel(r.until - at + 999) : r.title
            }}</text></view
          >
          <view class="bc-rule" />
          <view class="field-title">{{ r.name }}</view>
          <view class="meta"><image :src="careIcons.person" />{{ r.person }}</view>
          <view class="meta"><image :src="careIcons.pin" />{{ r.area }}</view>
          <view class="meta"><image :src="careIcons.calendar" />{{ r.time }}</view>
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
              >预估佣金 <text class="bc-money">¥{{ r.estimate }}</text></view
            ><view v-else class="bc-small">{{ r.no }}</view>
            <view class="bc-line">{{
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
      <view class="bc-hero">
        <view class="bc-between"
          ><custom-account-avatar :src="avatar" :disabled="saving" @choose="chooseAvatar" />
          <view class="bc-grow"
            ><view class="bc-head">{{ p.name }}</view
            ><view class="bc-sub"
              >{{ p.title || '服务人员' }} · {{ p.rest ? '休息中' : '接单中' }}</view
            ></view
          >
          <text class="framed" @tap="toggleRest">{{ p.rest ? '恢复接单' : '暂停接单' }}</text>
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
          ><image class="symbol" :src="careIcons.check" /><text class="bc-grow">我的评价</text
          >{{ score(records(),p.id) || '暂无评价' }} ›</view
        >
        <view class="bc-row income" @tap="go('staff/income')"
          ><image class="symbol" :src="careIcons.pass" /><text class="bc-grow">我的收入</text>›</view
        >
        <view class="bc-row account" @tap="go('ucenter/account')"
          ><image class="symbol" :src="careIcons.settings" /><text class="bc-grow">账号设置</text>›</view
        >
      </view>
      <view class="bc-line bc-spaced switch" @tap="changeRole(false)">切回用户身份</view>
    </template>
    <custom-staff-lab class="dev-staff" />
    <custom-appearance-tab-bar class="staff-tabs" current="" :staff-index="index" @select="select" />
  </view>
</template>
<style scoped>
.todo {
  flex-wrap: wrap;
  gap: 4px 10px;
}
.todo .when {
  width: 100%;
  margin: 0;
}
.todo .status {
  max-width: 55%;
}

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
  background: #2e8b6e;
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
  width: 24px;
  height: 24px;
}
.empty {
  padding: 26px 0;
  text-align: center;
  font-size: 13px;
  color: #63796e;
}
.type,
.bottom {
  display: flex;
  gap: 7px;
  font-size: 12px;
  color: #547467;
  align-items: center;
}
.type image {
  width: 14px;
  height: 14px;
}
.bottom {
  margin-top: 15px;
  border-top: 1px dashed #dceae2;
  padding-top: 12px;
  justify-content: space-between;
}
.bottom .bc-line {
  font-size: 13px;
  min-height: 40px;
}
.deadline {
  color: #a35623;
  font-size: 16px;
}
</style>
