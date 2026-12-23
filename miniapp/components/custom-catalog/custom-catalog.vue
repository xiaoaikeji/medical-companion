<script setup>
import { careIcons } from '@/config/care-icons.js'
import { computed, ref, watch } from 'vue'
import { catalog, error, region, regions, sheet } from '@/store/catalog.js'
import { serviceCards } from '@/utils/catalog.js'
const props = defineProps({ category: String, home: Boolean })
const emit = defineEmits(['select', 'service', 'retry', 'orders'])
const failed = ref({})
watch(catalog, () => { failed.value = {} })
const cards = computed(() => serviceCards(catalog.value, props.category, region.value))
</script>

<template>
  <view class="bc-section">
    <view v-if="home" class="hothead"><text class="b">热门服务</text><text class="span">专业陪诊师陪同就医</text></view>
    <custom-page-status v-if="error" compact theme-class="care-state" kind="error" title="服务加载失败"
      description="暂时无法获取服务项目，请稍后重试" primary="重新加载" @primary="emit('retry')" />
    <custom-page-status v-else-if="!region && regions.length" compact theme-class="care-state" kind="empty"
      title="请选择服务地区" description="选择就医地点所在的城市，查看当地服务" primary="选择地区" @primary="sheet = true" />
    <custom-page-status v-else-if="!region" compact theme-class="care-state" kind="empty" title="暂无可预约地区"
      description="已预约的服务仍可在订单中查看" primary="查看订单" @primary="emit('orders')" />
    <view v-else-if="!catalog" class="care-message">正在加载服务…</view>
    <view v-else>
      <view class="svctabs">
        <view v-for="tab in catalog.categories" :key="tab.id" class="svctab" aria-role="button" :aria-selected="category === tab.id" :class="{ on: category === tab.id }" @tap="emit('select', tab.id)">{{ tab.name }}</view>
      </view>
      <view class="svclist">
        <view v-for="item in cards" :key="item.id" class="svcitem" hover-class="touch" aria-role="button" @tap="emit('service', item.id)">
          <image v-if="item.photo && !failed[item.id]" class="si" :src="item.photo" mode="aspectFill" lazy-load @error="failed[item.id] = true" />
          <view v-else class="si bc-empty-photo">暂无图片</view>
          <view class="svcinfo">
            <view class="svctitle">{{ item.name }}</view>
            <view class="svcdesc">{{ item.summary }}</view>
            <view v-if="item.duration" class="svcdur"><image class="art" :src="careIcons.clock" />{{ item.duration }}{{ item.advance ? ' · ' + item.advance : '' }}</view>
            <view class="svcbot">
              <view class="svcpr"><text class="b">{{ item.price }}</text><text class="i">元 / {{ item.unit }}</text></view>
              <view class="svcbook">{{ item.reason ? '查看说明' : '预约' }}</view>
            </view>
            <text v-if="item.reason" class="svcdesc">{{ item.reason }}</text>
          </view>
        </view>
        <custom-page-status v-if="!cards.length" compact theme-class="care-state" kind="empty"
          title="此分类暂无服务" description="试试其他分类，或切换服务地区" />
      </view>
    </view>
  </view>
</template>

<style scoped>
.svctabs { display:flex; height:44px; background:linear-gradient(135deg,#19765a,#17674f); border-radius:14px 14px 0 0; overflow:hidden; margin:0 -12px 4px; }
.svctab { flex:1; display:flex; align-items:center; justify-content:center; font-size:13px; color:#fff; position:relative; z-index:1 }
.svctab.on { color:#16614d; font-weight:600; z-index:3; }
.svctab.on:before { content:""; position:absolute; inset:0; background:#fff; clip-path:polygon(14% 0,100% 0,86% 100%,0 100%); z-index:-1 }
.svctab:first-child.on:before { clip-path:polygon(0 0,100% 0,86% 100%,0 100%); }
.svctab:last-child.on:before { clip-path:polygon(14% 0,100% 0,100% 100%,0 100%); }
.svctab:only-child.on:before { clip-path:none; }
.svctab.on:after { content:""; position:absolute; bottom:6px; left:32%; width:36%; height:2px; background:#0E9B88; border-radius:2px; z-index:1 }
.svclist { display:flex; flex-direction:column; }
.svcitem { display:flex; padding:13px 0; align-items:center; border-bottom:1px solid #ecf2ef; }
.svcitem .si { width:90px; height:90px; border-radius:10px; flex:none; }
.svcinfo { flex:1; min-width:0; margin-left:12px; }
.svctitle { font-size:16px; font-weight:600; }
.svcdesc { display:block; color:var(--care-muted); font-size:11px; margin-top:4px; line-height:1.5; }
.svcdur { display:flex; align-items:center; font-size:11px; color:#587164; margin-top:5px; }
.svcdur .art { width:12px; height:12px; margin-right:3px }
.svcbot { display:flex; justify-content:space-between; align-items:center; margin-top:6px; flex-wrap:wrap; }
.svcpr { color:var(--care-price); font-weight:600; white-space:nowrap }
.svcpr .b { font-size:19px }
.svcpr .i { font-size:11px; margin-left:3px; font-weight:400; }
.svcbook { font-size:12px; font-weight:600; color:white; background:linear-gradient(135deg,#19785a,#145e49); padding:7px 18px; border-radius:18px; transition:transform .12s; }
.hothead { display:flex; align-items:baseline; padding:14px 2px 10px; }
.hothead .b { font-size:16px; font-weight:650; }
.hothead .span { font-size:11px; color:#63796b; margin-left:8px; }
.bc-section { padding-top:0; padding-bottom:var(--care-gutter); }
.b { font-weight:700; }

.touch .svcbook { transform:scale(.97); }
@media (prefers-reduced-motion: reduce) { .svcbook { transition:none; } }
.svcitem:last-child { border:0; padding-bottom:6px; }
</style>
