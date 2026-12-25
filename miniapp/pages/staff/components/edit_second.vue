<script setup>
defineProps({
  unlimited: Boolean,
  title: String, weekly: Boolean, weekTitle: String, overridden: Boolean,
  slots: Array, projects: Array, error: String, stale: Boolean, rest: Boolean,
})
const emit = defineEmits(['change', 'preview', 'reload'])
function change(kind, index, value) {
  emit('change', { kind, index, value })
}
</script>
<template>
  <view class="editor">
    <view class="intro">
      <view class="line heading"><image src="/static/care/order-visit.svg" />{{ title }}<text v-if="!weekly">{{ weekTitle.slice(1) }}</text>
        <text class="zone">北京时间</text>
      </view>
      <view class="sub">{{ weekly ? '每周重复，跳过已单独调整的日期。' : '替换当天全部时段，想保留的时段也要填。' }}</view>
      <view class="sub" v-if="rest">你已暂停接单，改班后仍需手动恢复接单。</view>
    </view>
    <block v-if="!stale">
      <view class="paper" v-for="(s,i) in slots" :key="i">
        <view class="line row">
          <image class="clock" src="/static/care/order-watch.svg" />
          <view class="title">时段 {{ i + 1 }}</view>
          <view class="remove" hover-class="bc-press" aria-role="button" @tap="change('remove',i)">删除</view>
        </view>
        <view class="line times">
          <picker class="from" mode="time" :value="s.from" @change="change('from',i,$event.detail.value)">
            <view class="selector" hover-class="bc-press">{{ s.from }}<text class="arrow" /></view>
          </picker>
          <text class="to-mark">至</text>
          <picker class="to" mode="time" :value="s.to === '24:00' ? '23:59' : s.to" @change="change('to',i,$event.detail.value)">
            <view class="selector" hover-class="bc-press">{{ s.to }}<text class="arrow" /></view>
          </picker>
          <view v-if="s.to !== '24:00'" class="end" aria-role="button" hover-class="bc-press" @tap="change('midnight',i)">至 24:00</view>
        </view>
        <view class="line limit" hover-class="bc-press" aria-role="switch" :aria-checked="!!s.ids" @tap="change('restrict',i)">
          <text>限定项目</text>
          <view class="switch" :class="{ on: s.ids }"><view /></view>
        </view>
        <view v-if="s.ids" class="projects">
          <view class="sub">{{ projects.length ? '至少选一项，仍按接单偏好和资格核对。' : '暂无可选项目，请关闭限定或核对资格。' }}</view>
          <view class="choices">
            <view class="option" v-for="item in projects" :key="item.id" :class="{ chosen:s.ids.includes(item.id) }"
              hover-class="bc-press" aria-role="checkbox" :aria-checked="s.ids.includes(item.id)" @tap="change('limit', i, item.id)">
              <view class="check" /><view>{{ item.name }}<view v-if="item.note" class="sub">{{ item.note }}</view></view>
            </view>
          </view>
        </view>
      </view>
      <view class="paper actions">
        <view v-if="!slots.length" class="line empty"><view class="title">全天休息</view><text class="sub">已接订单仍保留</text></view>
        <view class="add" hover-class="bc-press" aria-role="button" @tap="change('add')"><view class="plus" />添加时段</view>
        <view class="sub tip" v-if="slots.length">
          <view v-if="unlimited">未限定时，只接本人愿接且有资格的项目。</view>
          跨日分两天填，24:00 只能用作结束时间。
        </view>
      </view>
      <view class="paper" v-if="slots.length || (!weekly && overridden)">
        <view v-if="slots.length" class="line row rest" hover-class="bc-press" aria-role="button" @tap="change('rest')">
          设为全天休息<text class="arrow" />
        </view>
        <view v-if="!weekly && overridden" class="line row restore" hover-class="bc-press" aria-role="button" @tap="emit('preview',true)">
          恢复每周排班<text class="arrow" />
        </view>
      </view>
    </block>
    <view v-else class="paper reload">
      <view>{{ error }}</view>
      <view class="bc-note">载入最新排班后，请重新核对时段。</view>
      <view class="bc-line" hover-class="bc-press" @tap="emit('reload')">重新载入</view>
    </view>
    <view v-if="!stale" class="bc-bar bottom">
      <view v-if="error" class="warning">{{ error }}</view>
      <view class="bc-primary save" aria-role="button" hover-class="bc-press" @tap="emit('preview',false)">预览排班变化</view>
    </view>
  </view>
</template>
<style scoped>
.editor { font-size:max(14px,28rpx); font-variant-numeric:tabular-nums; overflow-wrap:anywhere; }
.line,.selector,.add,.end,.remove,.option { display:flex; align-items:center; }
.intro { background:linear-gradient(white,#fff0e1); padding:20rpx 34rpx 46rpx; margin-bottom:-20rpx; }
.heading { font-size:max(18px,36rpx); font-weight:650; gap:14rpx; margin-bottom:8rpx; }
.heading image,.clock { width:36rpx; height:36rpx; }
.heading text { font-size:max(13px,26rpx); font-weight:500; }
.heading .zone { font-size:max(12px,24rpx); margin-left:auto; color:var(--care-muted); }
.paper { position:relative; background:var(--care-card); border-radius:16rpx; margin:0 20rpx 20rpx; padding:0 26rpx; }
.title { font-weight:650; font-size:max(15px,30rpx); }
.clock { margin-right:12rpx; }
.sub,.warning { color:var(--care-muted); font-size:max(12px,24rpx); line-height:1.6; }
.row,.limit,.empty { min-height:48px; }
.row+.row,.limit { border-top:1px solid var(--care-border); }
.empty,.limit,.rest,.restore { justify-content:space-between; }
.remove,.end { justify-content:flex-end; min-width:44px; min-height:44px; color:var(--care-link); font-size:max(13px,25rpx); }
.remove { margin-left:auto; color:var(--care-muted); }
.times { gap:16rpx; padding:4rpx 0 24rpx; }
.to-mark { color:var(--care-muted); }
.from,.to { flex:1; min-width:0; }
.selector { justify-content:center; border-radius:12rpx; background:#faf8f6; font-size:max(17px,34rpx); min-height:46px; font-weight:600; gap:14rpx; }
.arrow { width:7px; height:7px; border:solid #9b938b; border-width:1.5px 1.5px 0 0; transform:rotate(45deg); }
.selector .arrow { transform:rotate(135deg); margin-top:-3px; }
.switch { width:44px; height:26px; border-radius:14px; padding:2px; background:#d9d7d5; }
.switch view { width:22px; height:22px; border-radius:50%; background:white; box-shadow:0 1px 3px #23150325; transition:transform .14s ease; }
.switch.on,.chosen .check { background:var(--care-brand); border-color:var(--care-brand); }
.on view { transform:translateX(18px); }
.choices { display:grid; grid-template-columns:1fr 1fr; gap:14rpx; padding:18rpx 0 26rpx; }
.option { min-height:44px; padding:12rpx 14rpx; border:1px solid var(--care-border); border-radius:10rpx; gap:10rpx; }
.check { width:16px; height:16px; border:1px solid #ccc6bf; border-radius:50%; flex:none; }
.chosen { border-color:var(--care-brand); color:var(--care-link); background:var(--care-tint); }
.chosen .check::after { content:''; display:block; width:7px; height:4px; border:solid white; border-width:0 0 2px 2px; transform:rotate(-45deg); margin:3px auto; }
.add { justify-content:center; min-height:48px; gap:12rpx; font-weight:600; color:var(--care-link); }
.plus,.plus::after { width:13px; height:1.5px; background:currentColor; }
.plus::after { display:block; content:''; transform:rotate(90deg); }
.tip { padding:18rpx 0; border-top:1px solid var(--care-border); }
.reload { padding:32rpx; }
.bottom { display:block; }
.warning { color:var(--care-link); text-align:center; margin-bottom:10rpx; }
</style>
