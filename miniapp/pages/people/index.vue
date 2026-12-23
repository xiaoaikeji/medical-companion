<script setup>
import { computed, ref } from 'vue'
import { openOrders } from '@/store/orders.js'
import { people, go, consume } from '@/store/local.js'
import { region, regions, sheet, error, refreshCatalog } from '@/store/catalog.js'
const tags = ['全部', '老年陪诊', '手术陪护', '检查陪诊', '代问诊', '代取报告', '上门助浴']
const selected = ref('全部')
const failed = ref(consume('列表失败'))
const filtered = computed(() =>
  people.value.filter((p) => selected.value === '全部' || p.tags.includes(selected.value))
)
function open(p) {
  go('people/profile', { id: p.id })
}
</script>
<template>
  <page-meta :page-style="sheet ? 'overflow:hidden' : ''" />
  <view class="care-page">
    <view class="care-header"
      ><custom-page-header title="优选服务人员" inverse back />
      <scroll-view
        scroll-x
        :scroll-into-view="'filter-' + Math.max(0, tags.indexOf(selected) - 2)"
        enhanced
        :show-scrollbar="false"
        ><view class="cfilters">
          <view
            v-for="(tag, i) in tags"
            :id="'filter-' + i"
            :key="tag"
            class="cf"
            :class="{ on: selected === tag }"
            @tap="selected = tag"
            >{{ tag }}</view
          >
        </view></scroll-view
      >
    </view>
    <custom-page-status
      v-if="error || failed"
      kind="error"
      theme-class="care-state"
      title="人员加载失败"
      primary="重新加载"
      @primary="failed = false; refreshCatalog()"
    />
    <custom-page-status
      v-else-if="!regions.length" kind="empty" theme-class="care-state" title="暂无可预约地区"
      description="已提交的预约仍可在我的订单查看" primary="查看我的订单" @primary="openOrders('全部')" />
    <custom-page-status v-else-if="!region" kind="empty" theme-class="care-state" title="请选择服务地区"
      primary="选择地区" @primary="sheet = regions.length > 1" />
    <custom-page-status v-else-if="!filtered.length"
      theme-class="care-state"
      kind="empty"
      title="暂无匹配的服务人员"
      :description="region + ' · 试试其他服务项目'"
      primary="查看全部"
      @primary="selected = '全部'"
    />
    <view v-else v-for="p in filtered" :key="p.id" class="cc2" @tap="open(p)">
      <view class="ct2"
        ><image class="av2" mode="aspectFill" :src="'/static/care/' + p.avatar + '.png'" /><view class="bs">
          <view class="nr"
            ><text class="nm">{{ p.name }}</text
            ><text class="ti">{{ p.title }}</text></view
          >
          <view class="ex">{{ p.exp.replace('年经验 · ', '年从业经验 · 已完成') }}</view>
          <view class="rt"
            ><text v-if="p.score" class="star bc-star filled rating" aria-hidden="true" />{{ p.score || '暂无评价'
            }}<text class="vf">· 平台认证</text></view
          ></view
        ></view
      >
      <view class="it">{{ p.intro }}</view>
      <view class="tg"
        ><text class="tag" v-for="t in p.tags" :key="t">{{ t }}</text></view
      >
      <view class="cb2"
        ><view class="pr"><text class="small">¥</text>{{ p.price }}<text class="i">/次起</text></view>
        <view class="ac"
          ><view @tap.stop
            ><custom-consultation><view class="g btn">咨询</view></custom-consultation></view
          ><view class="p btn" @tap.stop="open(p)">立即预约</view></view
        ></view
      >
    </view>
    <view v-if="regions.length > 1 && region" class="care-message" @tap="sheet = true">{{ region || '选择地区' }} · 切换服务地区 ›</view>
    <custom-region v-if="regions.length > 1" panel />
  </view>
</template>
<style scoped>
.cfilters {
  display: flex;
  gap: 8px;
  padding: 12px 14px;
  background: #fff;
  overflow-x: auto;
  width: max-content;
}
.cfilters .cf {
  font-size: 11px;
  color: var(--care-muted);
  white-space: nowrap;
  padding: 6px 13px;
  border-radius: 15px;
  background: var(--care-background);
}
.cfilters .cf.on {
  color: #fff;
  background: var(--care-action);
}
.cc2 {
  background: #fff;
  border-radius: 14px;
  padding: 13px;
  margin: 11px 12px;
  box-shadow: 0 4px 14px rgba(26, 90, 71, 0.05);
}
.cc2 .ct2 {
  display: flex;
  align-items: center;
}
.cc2 .av2 {
  width: 52px;
  height: 52px;
  border-radius: 50%;
  background: #e4f1e9;
}
.cc2 .bs {
  flex: 1;
  margin-left: 10px;
  min-width: 0;
}
.cc2 .nr {
  display: flex;
  align-items: center;
  gap: 7px;
}
.cc2 .nm {
  font-size: 15px;
  font-weight: 700;
}
.cc2 .ti {
  font-size: 10px;
  color: var(--care-accent);
  background: #e4f1e9;
  padding: 2px 7px;
  border-radius: 8px;
}
.cc2 .ex {
  font-size: 10px;
  color: #798d82;
  margin-top: 4px;
}
.cc2 .rt {
  display: flex;
  align-items: center;
  margin-top: 4px;
  font-size: 12px;
  color: #82591d;
}
.cc2 .rt .star {
  font-size: 12px;
  margin-right: 4px;
}
.cc2 .rt .vf {
  color: #576e61;
  margin-left: 4px;
}
.cc2 .it {
  font-size: 11px;
  color: var(--care-muted);
  line-height: 1.6;
  margin-top: 11px;
}
.cc2 .tg {
  margin-top: 9px;
}
.cc2 .tg .tag {
  font-size: 9px;
  color: var(--care-brand);
  background: #e4f1e9;
  padding: 3px 8px;
  border-radius: 5px;
  margin-right: 6px;
}
.cc2 .cb2 {
  display: flex;
  align-items: center;
  justify-content: space-between;
  margin-top: 12px;
  padding-top: 11px;
  border-top: 1px solid var(--care-border);
}
.cc2 .pr {
  font-size: 19px;
  font-weight: 700;
  color: #d96b3b;
}
.cc2 .pr .small {
  font-size: 11px;
}
.cc2 .pr .i {
  font-style: normal;
  font-size: 10px;
  color: #798d82;
  font-weight: 400;
}
.cc2 .ac {
  display: flex;
  gap: 8px;
}
.cc2 .ac .btn {
  font-size: 11px;
  padding: 7px 14px;
  border-radius: 15px;
}
.cc2 .ac .g {
  border: 1px solid var(--care-border);
  color: var(--care-muted);
}
.cc2 .ac .p {
  background: var(--care-action);
  color: #fff;
}
</style>
