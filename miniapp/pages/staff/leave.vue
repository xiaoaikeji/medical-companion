<script setup>
import { computed, ref } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import { useStaff } from '@/store/staff.js'
import { dateKey, toMs, impacts, applyLeave } from '@/utils/schedule.js'
import { decideLeave } from '@/utils/staff.js'
import { localTime } from '@/utils/format.js'
import { records, toast } from '@/store/local.js'
const { member: p, time, tick } = useStaff()
const dates = ref(['', '']),
  times = ref(['', '']),
  reason = ref(''),
  message = ref('')
onLoad((q) => {
  dates.value = [0, 1].map(() => dateKey(Number(q.date) || time.value))
})
const start = computed(() => toMs(dates.value[0], times.value[0]))
const end = computed(() => toMs(dates.value[1], times.value[1]))
const overlap = computed(() =>
  p.value && start.value < end.value
    ? impacts(
        p.value,
        records().map((r) => r.order),
        start.value,
        end.value,
      ).map(
        (o) =>
          o.time +
          ' · ' +
          (o.started ? '协调交接' : o.assigned ? '申请退出' : o.invitation ? '撤回邀请' : '付款暂留'),
      )
    : [],
)
function send() {
  if (!p.value) return
  if (end.value <= time.value) return toast('请假结束时间已过')
  message.value =
    applyLeave(
      p.value,
      records().map((r) => r.order),
      start.value,
      end.value,
      reason.value,
    ) || ''
  if (message.value) return toast(message.value)
  reason.value = ''
  times.value = ['', '']
  toast('已提交，请假时段暂停新单')
}
function revoke(leave) {
  if (!p.value || !p.value.leaves.includes(leave)) return
  leave.status = '已撤销'
  p.value.revision++
}
function decide(l, c, e) {
  const approved = +e.detail.value === 0
  if (c) {
    const error = decideLeave(p.value, l, c, records().find((r) => r.order.no === c.no)?.order, approved)
    if (error) toast(error)
  } else l.status = approved ? '已批准' : '已驳回'
  tick()
}
const choices = ['客服核实通过', '客服驳回']
</script>
<template>
  <view v-if="p" class="care-page bc care-work">
    <view class="care-header"><custom-page-header inverse back title="请假与处理进度" /></view>
    <view class="bc-card">
      <view class="bc-title">申请请假</view>
      <view v-for="(label, i) in ['开始', '结束']" :key="i" class="bc-row">
        {{ label
        }}<picker class="day" mode="date" :value="dates[i]" @change="dates[i] = $event.detail.value"
          ><view class="backlink">{{ dates[i] }} ›</view></picker
        >
        <picker class="time" mode="time" @change="times[i] = $event.detail.value"
          ><view class="backlink">{{ times[i] || '选择时间' }} ›</view></picker
        >
      </view>
      <textarea
        class="reason"
        v-model="reason"
        placeholder="填写请假原因，仅本人和有权限的工作人员可见"
        :cursor-spacing="100"
      />
      <view v-if="start < end" class="bc-alert"
        >重叠预约 {{ overlap.length }} 笔<view v-for="(s, i) in overlap" :key="i">{{ s }}</view></view
      >
      <view class="bc-note">提交后暂停该时段新单，已接服务仍须履约，等待客服逐笔处理。</view>
      <view class="bc-bad" v-if="message">{{ message }}</view>
      <view class="bc-primary submit" @tap="send">提交申请</view>
    </view>
    <view class="bc-card">
      <view class="bc-title">处理进度</view>
      <view class="bc-note" v-if="!p.leaves.length">暂无请假记录</view>
      <view v-for="l in p.leaves" :key="l.no">
        <view class="bc-row"
          ><view
            >{{ localTime(l.start) }}<view>至 {{ localTime(l.end) }}</view></view
          >
          <text class="bc-tag">{{ l.end <= time ? '已结束' : l.status }}</text></view
        >
        <view class="bc-note">{{ l.reason }}</view>
        <view v-for="c in l.cases" :key="c.no" class="bc-row">
          <view
            >{{ c.kind }} · {{ c.result }}<view class="bc-note">{{ c.time }}</view></view
          >
          <picker
            v-if="c.result === '待协调' && l.status === '待处理'"
            :range="choices"
            @change="decide(l, c, $event)"
            ><view class="bc-chip">模拟客服</view></picker
          >
        </view>
        <view v-if="l.status === '待处理' && !l.cases.length"
          ><picker :range="choices" @change="decide(l, null, $event)"
            ><view class="bc-note">开发预览 · 模拟客服处理 ›</view></picker
          ></view
        >
        <view
          v-if="['待处理', '已批准'].includes(l.status) && l.end > time"
          class="backlink revoke bc-bad"
          @tap="revoke(l)"
        >撤销请假<text class="revoke-note">已处理的改派不变</text></view>
      </view>
    </view>
  </view>
</template>
<style scoped>
.revoke-note { color:#566d60; font-weight:400; font-size:12px; margin-left:10px; }
</style>
