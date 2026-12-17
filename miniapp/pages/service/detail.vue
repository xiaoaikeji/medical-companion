<script setup>
import { careIcons } from '@/config/care-icons.js'
import { computed, ref, watch, nextTick } from 'vue'
import { onLoad, onPullDownRefresh, onUnload } from '@dcloudio/uni-app'
import { catalog, region, refreshCatalog, preview, startPreview, error } from '@/store/catalog.js'
import { configurationStatus } from '@/store/app-configuration.js'
import { bookingWindow, serviceDuration } from '@/utils/catalog.js'

import { go, requireUser, saved, toggleSave, people } from '@/store/local.js'
import { now as sampleTime } from '@/mock/booking.js'
const person = ref('')
const selected = computed(() => people.value.find(p => p.id === person.value && p.projects.includes(id.value)))
const id = ref('')
const item = computed(() => preview.value && catalog.value?.items.find(row => row.id === id.value))
const booking = computed(() => bookingWindow(item.value, region.value, catalog.value?.days, sampleTime))
const reason = computed(() => booking.value.reason)
const duration = computed(() => item.value && serviceDuration(item.value))
function browse() {
  uni.switchTab({ url: '/pages/service/index' })
}
function book() {
  if (reason.value) return uni.showToast({ title: reason.value, icon: 'none' })
  if (person.value && !selected.value) return go('people/index')
  if(requireUser())go('booking/index',{id:id.value,person:person.value})
}
let viewed = false
let closed = false
onLoad(query => { id.value = query.id; person.value = query.person || '' })
onUnload(() => { closed = true })
watch(configurationStatus, startPreview, { immediate: true })
watch(item, async value => {
  if (!value || viewed || error.value) return
  await nextTick()
  if (closed || !item.value) return
  viewed = true
  console.info('本地详情浏览', value.id)
})
onPullDownRefresh(async () => {
  try { await refreshCatalog() } finally { uni.stopPullDownRefresh() }
})
</script>

<template>
  <view class="care-page">
    <view class="care-header"><custom-page-header title="服务详情" inverse back /></view>
    <custom-page-status v-if="error" theme-class="care-state" kind="error" title="服务加载失败"
      description="暂时无法获取项目详情，请稍后重试" primary="重新加载" @primary="refreshCatalog" />
    <custom-page-status v-else-if="!item && catalog" theme-class="care-state" kind="empty" title="项目已下架"
      description="可返回服务列表，查看其他可预约项目" primary="浏览服务" @primary="browse" />
    <view v-else-if="!item" class="care-message">正在加载服务…</view>
    <view v-else>
      <view class="dhero">
        <image class="dlogo" src="/static/care/watermark.png" />
        <view class="detail-top">
          <image v-if="item.photo" class="cover" :src="item.photo" mode="aspectFill" />
          <view v-else class="cover bc-empty-photo">暂无图片</view>
          <view class="title-copy">
        <view class="dname">{{ item.name }}</view><view class="ddesc">{{ item.desc }}</view>
          </view>
        </view>
        <view class="conditions">{{ reason || (region + ' · ' + booking.advance) }}</view>
        <view v-if="person" class="dtag" @tap="person = ''">{{ selected ? '指定 ' + selected.name + ' · 改为平台安排' : '当前人员不可约 · 重新选择或改为平台安排' }}</view>
        <view v-if="item.tag"  class="dtag">{{ item.tag }}</view>
      </view>
      <view class="dcard">
        <view class="dt">服务包含</view>
        <view v-for="line in item.includes" :key="line" class="dinc"><image class="art" :src="careIcons.check" />{{ line }}</view>
      </view>
      <view class="dcard">
        <view class="dt">服务流程</view>
        <view v-for="(line,i) in item.process" :key="line" class="dstep"><view class="dn">{{ i + 1 }}</view>{{ line }}</view>
      </view>
      <view class="dcard">
        <view class="dt">温馨提示</view><view class="dnotice">{{ item.notice }}</view>
        <view v-if="!reason" class="dnotice">{{ booking.range }}{{ booking.start }}</view>
      </view>
      <view class="dcard">
        <view class="dt">费用说明</view>
        <view class="dnotice"><text v-if="duration">{{ item.perVisit ? '按次收费，' + duration + '，仅用于排班' : '包含' + duration + '服务' }}。</text>{{ item.extra ? '双方同意后可加时，每小时' + item.extra + '元，按小时计费。' : '不支持加时，不收取加时费。' }}</view>
        <view class="dnotice">服务费不含{{ item.category === 'sharedchild' ? '代购物品、门票及交通费' : '挂号、检查、药品、停车和寄送费用' }}，发生时请直接付给收费方，平台和服务人员不垫付。</view>
        <custom-consultation><view class="dcall"><image class="art" :src="careIcons.support" />有任何疑问，联系客服<text class="dar">›</text></view></custom-consultation>
      </view>
      <view class="dspace" />
      <view class="dbuy">
        <view class="dp"><view><text class="small">¥</text><text class="b">{{ item.price }}</text><text class="du">/{{ item.unit }}</text></view><view class="dps">{{ !duration ? '时长待确认' : item.perVisit ? '按次收费' : '含' + duration + '服务' }}</view></view>
        <view class="favorite" aria-role="button" @tap="toggleSave('s:' + id)"><text class="star bc-star" :class="{ filled: saved('s:' + id) }" aria-hidden="true" />{{ saved('s:' + id) ? '已收藏' : '收藏' }}</view>
        <view class="dbtn" aria-role="button" :aria-disabled="!!reason" :class="{ disabled: reason }" hover-class="pressed" @tap="book">{{ reason ? '暂停预约' : '立即预约' }}</view>
      </view>
    </view>
  </view>
</template>

<style scoped>
.dhero { position:relative; background:linear-gradient(145deg,#1a5a47,#123d30 25%,#2e8b6e); padding:20px 16px; color:white; overflow:hidden; }
.dhero .dlogo { position:absolute; right:-30px; top:-20px; width:150px; height:150px; opacity:.12; pointer-events:none }
.dhero .dname { font-size:22px; font-weight:700; letter-spacing:1px; }
.dhero .ddesc { font-size:13px; color:#ebf8ef; line-height:1.5; margin-top:5px; }
.dhero .dtag { display:inline-block; margin-top:10px; font-size:10px; color:#FFF0D2; background:rgba(201,160,99,.35); border:1px solid rgba(228,199,154,.6); padding:3px 10px; border-radius:12px }
.dcard { background:#fff; border-radius:14px; padding:15px 14px; margin:11px 12px; box-shadow:0 4px 16px rgba(26,90,71,.05) }
.dcard .dt { font-size:16px; font-weight:650; color:#1a5a47; padding-left:9px; border-left:3px solid #c9a063; margin-bottom:14px; }
.dinc { display:flex; align-items:center; font-size:14px; color:#3f594c; margin-top:10px; }
.dinc .art { width:15px; height:15px; margin-right:8px; margin-top:1px; flex-shrink:0 }
.dstep { display:flex; align-items:center; font-size:14px; color:#3f594c; margin-bottom:14px; position:relative; }
.dstep:last-child { margin-bottom:0 }
.dstep .dn { width:22px; height:22px; border-radius:50%; background:#E4F1E9; color:#2E8B6E; font-size:11px; font-weight:700; display:flex; align-items:center; justify-content:center; margin-right:10px; flex-shrink:0 }
.dnotice { font-size:13px; color:#435e50; line-height:1.75; margin-top:7px; }
.dcall { display:flex; align-items:center; padding-top:14px; margin-top:12px; border-top:1px dashed #dce7df; font-size:13px; color:#16775d; }
.dcall .art { width:15px; height:15px; margin-right:6px }
.dcall .dar { margin-left:auto }
.dspace { height:66px }
.dbuy { position:absolute; left:0; right:0; bottom:0; height:60px; background:#fff; display:flex; align-items:center; padding:0 14px; border-top:1px solid #E2EBE5; box-shadow:0 -4px 14px rgba(18,61,48,.06) }
.dbuy .dp { flex:1 }
.dbuy .dp .b { font-size:22px; color:#D96B3B; font-weight:700 }
.dbuy .dp .small { font-size:12px; color:#D96B3B }
.dbuy .dp .du { color:#5c7266; font-size:12px; margin-left:3px; }
.dbuy .dp .dps { font-size:11px; color:#5c7266; }
.dbuy .dbtn { background:linear-gradient(135deg,#2e8b6e,#1a5a47); color:#fff; font-size:15px; font-weight:600; padding:12px 0; min-width:40%; border-radius:24px; text-align:center; }
.dbuy { position:fixed; height:calc(60px + env(safe-area-inset-bottom)); padding-bottom:env(safe-area-inset-bottom); }
.dspace { height:calc(66px + env(safe-area-inset-bottom)); }
.favorite { display:flex; align-items:center; justify-content:center; flex-direction:column; color:#2e8b6e; font-size:10px; margin-right:10px; width:44px; height:44px; }
.favorite .star { font-size:19px; }
.dbtn { transition:transform .12s; }
.dbuy .disabled { background:#74887d; }
.pressed { transform:scale(.97); }
@media (prefers-reduced-motion: reduce) { .dbtn { transition:none; } }
.detail-top { display:flex; align-items:center; gap:14px; position:relative; }
.cover { width:78px; height:78px; flex:none; border-radius:14px; background:#e4f1e9; }
.title-copy { min-width:0; }
.conditions { position:relative; font-size:12px; color:#ffebc8; margin-top:15px; }
.dstep:not(:last-child)::after { content:""; position:absolute; height:14px; width:1px; left:11px; top:100%; background:#cfe6d9; }
</style>
