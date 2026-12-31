<script setup>
defineProps({
  selectedDay: { type: String, required: true },
  isToday: Boolean,
  weekdayLabel: { type: String, default: '' },
  schedule: { type: Object, default: null },
  dateLoading: Boolean,
  dateError: { type: String, default: '' },
})
const emit = defineEmits(['step', 'select', 'today', 'retry', 'edit'])
</script>

<template>
  <view class="live-shift">
    <view class="bc-card date-card">
      <view class="date-nav">
        <view class="nav-btn" aria-role="button" aria-label="前一天" hover-class="bc-press" @tap="emit('step', -1)">
          前一天
        </view>
        <picker class="date-picker" mode="date" :value="selectedDay" @change="emit('select', $event.detail.value)">
          <view class="date-value" hover-class="bc-press">
            <text class="date-main">{{ selectedDay }}</text>
            <text class="date-sub">{{ weekdayLabel }} · 切换日期</text>
          </view>
        </picker>
        <view class="nav-btn" aria-role="button" aria-label="后一天" hover-class="bc-press" @tap="emit('step', 1)">
          后一天
        </view>
      </view>
      <view class="bc-between date-meta">
        <text class="bc-note meta-text">按北京时间显示</text>
        <view v-if="!isToday" class="today-btn" aria-role="button" hover-class="bc-press" @tap="emit('today')">
          回到今天
        </view>
      </view>
    </view>

    <view v-if="dateLoading" class="bc-card">
      <view class="bc-note">正在读取 {{ selectedDay }} 排班…</view>
    </view>

    <view v-else-if="dateError" class="bc-card">
      <view class="bc-alert" role="alert">{{ dateError }}</view>
      <view class="bc-line action-btn" aria-role="button" hover-class="bc-press" @tap="emit('retry')">重新读取</view>
    </view>

    <view v-else-if="schedule" class="bc-card">
      <view class="bc-between card-head">
        <view class="bc-title head-title">{{ schedule.title }}</view>
        <text class="source-tag" :class="schedule.source">{{ schedule.sourceLabel }}</text>
      </view>
      <view class="bc-row state-row">
        <text class="field-label">排班状态</text>
        <text class="bc-val">{{ schedule.stateLabel }}</text>
      </view>

      <view v-if="schedule.slots.length" class="slot-list">
        <view v-for="(slot, idx) in schedule.slots" :key="slot.start + '-' + slot.end + '-' + idx" class="slot-item">
          <text class="slot-time">{{ slot.start }} – {{ slot.end }}</text>
          <text class="slot-scope" :class="{ warn: slot.hasUnknown }">{{ slot.serviceText }}</text>
        </view>
      </view>
      <view v-else class="bc-note empty-note">
        {{
          schedule.state === 'rest'
            ? '当天已设为全天休息，不接受新预约。'
            : '当天尚未设置排班，如需接单请添加工作时段。'
        }}
      </view>

      <view v-if="schedule.hasUnknownServices" class="bc-alert">
        部分时段含历史或已移除的服务项目。编辑时请显式调整，系统不会自动放宽为全部服务。
      </view>
      <view class="bc-note hint-note">
        此页面仅展示真实排班设置，不包含未核实的预约占用或可接时段推算；调整排班前将由服务端预览受影响预约。
      </view>
    </view>

    <view class="bc-bar shift-bar">
      <view
        class="bc-line bc-grow bar-btn"
        :class="{ 'bc-muted': dateLoading || !schedule }"
        aria-role="button"
        hover-class="bc-press"
        @tap="emit('edit', true)"
      >
        编辑每{{ weekdayLabel }}
      </view>
      <view
        class="bc-primary bc-grow bar-btn"
        :class="{ 'bc-muted': dateLoading || !schedule }"
        aria-role="button"
        hover-class="bc-press"
        @tap="emit('edit', false)"
      >
        调整当天
      </view>
    </view>
  </view>
</template>

<style scoped>
.live-shift {
  font-variant-numeric: tabular-nums;
  overflow-wrap: anywhere;
  padding-bottom: calc(96px + env(safe-area-inset-bottom));
}
.date-card {
  padding-bottom: 10px;
}
.date-nav {
  display: flex;
  align-items: center;
  gap: 8px;
}
.nav-btn {
  flex: none;
  min-height: 44px;
  min-width: 58px;
  padding: 0 8px;
  display: flex;
  align-items: center;
  justify-content: center;
  border-radius: 10px;
  background: var(--care-tint, #ebf6f0);
  color: var(--care-link);
  font-size: 13px;
  font-weight: 500;
}
.nav-btn.bc-press {
  box-shadow: inset 0 0 0 1px var(--care-link);
}
.date-picker {
  flex: 1;
  min-width: 0;
}
.date-value {
  min-height: 44px;
  padding: 6px 8px;
  border-radius: 10px;
  background: var(--care-background);
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  text-align: center;
}
.date-main {
  font-size: 16px;
  font-weight: 650;
  color: var(--care-text);
  line-height: 1.25;
}
.date-sub {
  font-size: 12px;
  color: var(--care-muted);
  margin-top: 2px;
}
.date-meta {
  margin-top: 6px;
  min-height: 36px;
  flex-wrap: wrap;
}
.meta-text {
  margin: 0;
}
.today-btn {
  min-height: 44px;
  padding: 0 8px;
  display: flex;
  align-items: center;
  color: var(--care-link);
  font-size: 13px;
  font-weight: 500;
}
.card-head {
  align-items: center;
  flex-wrap: wrap;
  gap: 8px;
  margin-bottom: 10px;
}
.head-title {
  margin-bottom: 0;
  min-width: 0;
}
.source-tag {
  flex: none;
  padding: 3px 9px;
  border-radius: 6px;
  font-size: 12px;
  font-weight: 500;
  background: var(--care-tint, #ebf6f0);
  color: var(--care-link);
}
.source-tag.none {
  background: var(--care-background);
  color: var(--care-muted);
}
.field-label {
  flex: none;
  white-space: nowrap;
}
.slot-list {
  margin-top: 4px;
}
.slot-item {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 10px;
  padding: 12px 0;
  border-bottom: 1px solid var(--care-border);
  font-size: 14px;
}
.slot-item:last-child {
  border-bottom: none;
}
.slot-time {
  flex: none;
  font-weight: 600;
  color: var(--care-text);
  white-space: nowrap;
}
.slot-scope {
  flex: 1;
  min-width: 0;
  text-align: right;
  color: var(--care-muted);
  font-size: 13px;
  line-height: 1.5;
}
.slot-scope.warn {
  color: #85400d;
}
.empty-note {
  padding: 10px 0 4px;
  font-size: 14px;
}
.hint-note {
  margin-top: 12px;
  padding-top: 10px;
  border-top: 1px solid var(--care-border);
}
.action-btn {
  margin-top: 10px;
  width: 100%;
  min-height: 44px;
}
.shift-bar {
  flex-wrap: wrap;
}
.bar-btn {
  min-width: 0;
  text-align: center;
  padding-inline: 10px;
}
</style>
