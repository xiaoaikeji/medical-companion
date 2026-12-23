<script setup>
import { ref, computed } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import { useStaff, nameFor } from '@/store/staff.js'
import { records, back, toast } from '@/store/local.js'
import { scheduleChange, copy, dateKey, ranges, weekday, hm, parseTime } from '@/utils/schedule.js'
const { member: p } = useStaff()
const date = ref(0),
  weekly = ref(false),
  rows = ref([]),
  preview = ref(null),
  error = ref('')
let revision
onLoad((q) => {
  if (!p.value) return
  date.value = Number(q.date)
  weekly.value = q.weekly === '1'
  revision = p.value.revision
  rows.value = copy(weekly.value ? p.value.week[weekday(date.value)] : ranges(p.value, date.value))
})
const title = computed(() =>
  weekly.value ? '每周' + '日一二三四五六'[weekday(date.value)] : dateKey(date.value),
)
function limit(s, id) {
  if (s[2].includes(id)) s[2] = s[2].filter((x) => x !== id)
  else s[2].push(id)
}
function check(restore = false, commit = false) {
  if (!p.value) return
  const result = scheduleChange(
    p.value,
    records().map((r) => r.order),
    {
      date: date.value,
      weekly: weekly.value,
      restore,
      revision,
      slots: rows.value,
    },
  )
  error.value = result.error || ''
  if (error.value) {
    preview.value = null
    return toast(error.value)
  }
  const affected = result.affected.map(
    (o) => o.time + ' · ' + (o.assigned ? '已接单' : o.invitation ? '邀请待接' : '付款占位'),
  )
  const signature = result.affected.map((o) => o.no + '-' + o.version).join()
  if (!commit || signature !== preview.value?.signature) {
    preview.value = { affected, signature, restore }
    if (commit) toast('占用已变化，请重新确认')
    return
  }
  scheduleChange(
    p.value,
    records().map((r) => r.order),
    { date: date.value, weekly: weekly.value, restore, revision, slots: rows.value },
    true,
  )
  preview.value = null
  back()
}
function add() {
  const from = rows.value[rows.value.length - 1]?.[1] || 480
  if (from >= 1440) return toast('已到当天结束，请调整上一时段')
  rows.value.push([from, Math.min(1440, from + 240)])
}
</script>
<template>
  <page-meta :page-style="preview ? 'overflow:hidden' : ''" />
  <view v-if="p" class="care-page bc care-work">
    <view class="care-header"><custom-page-header inverse back title="编辑时段" /></view>
    <view class="bc-hero"
      ><view class="bc-head">{{ title }}</view>
      <view class="bc-sub">{{
        weekly ? '每周重复，已单独调整的日期除外' : '本次设置替换当天全部时段，不影响其他日期'
      }}</view>
    </view>
    <view v-if="error" class="bc-alert bc-spaced">{{ error }}</view>
    <view class="bc-card" v-for="(s, i) in rows" :key="i">
      <view class="bc-between"
        ><view class="field-title">时段 {{ i + 1 }}</view
        ><view class="backlink bc-bad remove" @tap="rows.splice(i, 1)">删除</view></view
      >
      <view class="bc-row">
        <picker
          class="bc-grow from"
          mode="time"
          :value="hm(s[0])"
          @change="s[0] = parseTime($event.detail.value)"
          ><view class="bc-line">{{ hm(s[0]) }}</view></picker
        >
        至
        <picker
          class="bc-grow to"
          mode="time"
          :value="s[1] === 1440 ? '23:59' : hm(s[1])"
          @change="s[1] = parseTime($event.detail.value)"
          ><view class="bc-line">{{ hm(s[1]) }}</view></picker
        >
        <view class="bc-link" @tap="s[1] = 1440">至24时</view>
      </view>
      <view class="bc-row" @tap="s[2] ? s.splice(2, 1) : s.push([])"
        >限定项目<text class="status">{{ s[2] ? '已开启' : '全部可接项目' }} ›</text></view
      >
      <view class="bc-options" v-if="s[2]">
        <view
          v-for="id in p.projects"
          :key="id"
          class="bc-chip"
          :class="{ 'bc-on': s[2].includes(id) }"
          @tap="limit(s, id)"
          >{{ nameFor(id) }}</view
        >
      </view>
    </view>
    <view class="bc-card">
      <view v-if="!rows.length" class="bc-note">全天休息，不接受新预约</view>
      <view class="bc-line add" @tap="add">添加时段</view>
      <view class="bc-note">跨日班请分两天设置，如今天 22:00 至 24:00、次日 00:00 至 02:00。</view>
      <view class="bc-row rest" @tap="rows = []">设为全天休息<text>›</text></view>
      <view v-if="!weekly" class="bc-row restore" @tap="check(true)">恢复每周排班<text>›</text></view>
    </view>
    <view class="bc-bar"><view class="bc-primary bc-grow save" @tap="check()">核对并保存</view></view>
    <custom-panel v-if="preview" title="确认排班变化" @close="preview = null">
      <view class="field-title"
        >{{ title }} ·
        {{ preview.restore ? '恢复每周排班' : rows.length ? rows.length + ' 个时段' : '全天休息' }}</view
      >
      <view class="bc-note">受影响预约 {{ preview.affected.length }} 笔，原安排保留，冲突交客服协调。</view>
      <view v-for="(s, i) in preview.affected" :key="i" class="bc-row">{{ s }}</view>
      <view class="bc-primary confirm" @tap="check(preview.restore, true)">确认保存</view>
    </custom-panel>
  </view>
</template>
