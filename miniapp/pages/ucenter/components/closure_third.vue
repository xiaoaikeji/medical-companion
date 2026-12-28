<script setup>
import { reactive } from 'vue'

defineProps({ groups: Array, count: Number, waiver: String, selected: Boolean })
const emit = defineEmits(['visit', 'refresh', 'waive'])
const expanded = reactive({})
function visibleRows(group) {
  return group.rows.length > 3 && !expanded[group.name] ? group.rows.slice(0, 2) : group.rows
}
</script>

<template>
  <view class="bc-card summary">
    <view class="bc-between">
      <text class="bc-head">{{ count ? '还有 ' + count + ' 项待处理' : '两端业务检查完成' }}</text>
      <text class="refresh bc-link" hover-class="bc-press" aria-role="button" @tap="emit('refresh')">重新检查</text>
    </view>
    <view class="hint">注销后用户和服务人员身份一同失效。家庭档案和授权将清理，重新注册不会恢复。</view>
  </view>
  <view v-if="!count" class="bc-card">未发现未完订单、待退权益或未结资金。</view>
  <view v-for="group in groups" :key="group.name" class="bc-card lock-group">
    <view class="bc-between group-head">
      <text class="bc-title">{{ group.name }}</text>
      <text class="group-total">共 {{ group.rows.length }} 项</text>
    </view>
    <view v-for="row in visibleRows(group)" :key="row.id" class="bc-row lock" :hover-class="row.link ? 'bc-press' : 'none'"
      @tap="row.link && emit('visit', row.id)">
      <view class="bc-grow">
        <view>{{ row.title }} <text v-if="row.amount" class="amount">{{ row.amount }}</text></view>
        <view v-if="row.note" class="hint">{{ row.note }}</view>
      </view>
      <text v-if="row.link" class="bc-link">{{ row.link }} ›</text>
      <text v-else class="hint">人工核实</text>
    </view>
    <view v-if="group.rows.length > 3" class="group-toggle bc-link" hover-class="bc-press" aria-role="button"
      :aria-expanded="!!expanded[group.name]" @tap="expanded[group.name] = !expanded[group.name]">
      {{ expanded[group.name] ? '收起' : '展开其余 ' + (group.rows.length - 2) + ' 项' }}
    </view>
  </view>
  <view v-if="waiver" class="bc-card">
    <view class="bc-title">剩余免费权益</view>
    <view class="bc-alert">{{ waiver }}。放弃后将无法找回。</view>
    <view class="waive" aria-role="checkbox" :aria-checked="selected" hover-class="bc-press" @tap="emit('waive')">
      <text class="tick" :class="{ selected }">{{ selected ? '✓' : '' }}</text>
      <text>本人确认放弃以上权益</text>
    </view>
  </view>
</template>

<style scoped>
.summary { background:linear-gradient(125deg,#d9f5f2,#f0fcfa); padding-top:20rpx; padding-bottom:28rpx; }
.refresh { display:flex; align-items:center; min-height:44px; flex:none; }
.hint { font-size:13px; color:var(--care-muted); margin-top:4px; line-height:1.6; }
.lock-group { padding-bottom:6px; }
.group-head { margin-bottom:6px; }
.group-head .bc-title { margin:0; }
.group-total { color:var(--care-muted); font-size:13px; }
.group-toggle { min-height:44px; display:flex; align-items:center; justify-content:center; font-size:14px; }
.lock .bc-link { flex:none; max-width:38%; }
.amount { color:var(--care-price); font-weight:600; }
.waive { display:flex; gap:10px; align-items:center; min-height:48px; }
.tick { display:flex; justify-content:center; align-items:center; width:18px; height:18px; border:1px solid #8ea4a6; border-radius:5px; }
.tick.selected { color:white; background:var(--care-action); border-color:var(--care-action); }
</style>
