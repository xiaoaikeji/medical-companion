<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { computed, ref } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import { homeAddress } from '@/utils/native.js'
import { place } from '@/store/booking.js'
import { privatePage, back, toast } from '@/store/local.js'
import { regions } from '@/store/catalog.js'
import { hospitalList } from '@/mock/booking.js'
const valid = privatePage()
const from = ref(''),
  city = ref(''),
  home = ref(false),
  search = ref(''),
  value = ref(''),
  message = ref(''),
  panel = ref('')
const key = place.key
const saving = ref(false)
const nativeDistrict = ref('')
const campus = ref('')
onLoad((q) => {
  from.value = city.value = decodeURIComponent(q.region)
  home.value = q.home === '1'
  if (key && valid.value && place.result && thirdAppearance.value && place.result.region === city.value) {
    const current = place.result
    place.result = null
    campus.value = current.campus || ''
    if (!campus.value) {
      const prefix = city.value + ' · '
      value.value = current.location.startsWith(prefix) ? current.location.slice(prefix.length) : current.location
      nativeDistrict.value = current.district || ''
    }
  }
})
const list = computed(() =>
  hospitalList(city.value).filter((x) => (x.name + x.address).includes(search.value.trim()))
)
function choose(h, confirmed = false) {
  if (!valid.value || key !== place.key || saving.value) return
  if (!regions.value.includes(city.value)) return toast('该地区未开通')
  if (!h && !value.value.trim()) return toast(home.value ? '请填写详细地址' : '请填写医院和院区')
  if (!confirmed && from.value !== city.value) {
    panel.value = '切换服务地区'
    return
  }
  saving.value = true
  place.result = {
    region: city.value,
    campus: h?.id || '',
    district: h?.district || nativeDistrict.value,
    location: h ? h.name : city.value + ' · ' + value.value.trim(),
  }
  back()
}
async function chooseHome() {
  let address
  try {
    address = await uni.chooseAddress()
  } catch {
    if (valid.value && key === place.key && !saving.value)
      message.value = '未取得微信地址，请手动填写。已保留原有内容。'
    return
  }
  if (!valid.value || key !== place.key || saving.value) return
  try {
    const selected = homeAddress(address, regions.value)
    nativeDistrict.value = address.countyName || ''
    city.value = selected.region
    value.value = selected.detail
    message.value = ''
  } catch (error) {
    message.value = error.message
  }
}
</script>
<template>
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <view class="care-page bc" :class="{ 'care-second': secondAppearance, 'booking-c place-c': thirdAppearance }" v-if="valid">
    <view class="care-header"
      ><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back :title="home ? '本次上门地址' : '选择医院和院区'"
    /></view>
    <view class="bc-card" v-if="home">
      <view class="bc-title">服务所在地</view>
      <view class="bc-row wechat" @tap="chooseHome">从微信地址选择<text>›</text></view>
      <view v-if="message" class="bc-alert">{{ message }}</view>
      <picker :range="regions" @change="city = regions[$event.detail.value]; nativeDistrict=''"
        ><view class="bc-row"
          >服务城市<text class="bc-val">{{ city }} ▾</text></view
        ></picker
      >
      <view v-if="secondAppearance || thirdAppearance" class="address-label">本次详细地址</view>
      <textarea v-if="secondAppearance || thirdAppearance" class="bc-input manual long-entry" :cursor-spacing="130" auto-height
        v-model="value" @input="nativeDistrict=''" placeholder="区县、街道及详细地址" />
      <input v-else
        @input="nativeDistrict=''"
        class="bc-input manual"
        :cursor-spacing="120"
        v-model="value"
        placeholder="区县、街道及详细地址"
      />
      <view class="bc-note">仅用于这次上门。订单提交后，微信地址的更改不影响原单。</view>
    </view>
    <template v-else>
      <view class="bc-card">
        <view class="bc-title">{{ city }} · 院区查询</view>
        <input class="bc-input search" :cursor-spacing="120" v-model="search" placeholder="搜索医院、院区或地址" />
        <view v-for="h in list" :key="h.id" class="bc-row site" :class="{ current: thirdAppearance && campus === h.id }" @tap="choose(h)">
          <view v-if="thirdAppearance" class="hospital" aria-hidden="true"><view /></view>
          <view class="bc-grow"
            >{{ h.name }}<view class="bc-note">{{ h.address }}</view></view
          ><text class="end">{{ thirdAppearance && campus === h.id ? '已选' : '›' }}</text></view
        >
        <view v-if="!list.length" class="bc-note">未找到院区，请手填</view>
      </view>
      <view class="bc-card"
        ><view class="bc-title">其他医院</view>
        <textarea v-if="secondAppearance || thirdAppearance" class="bc-input manual long-entry" :cursor-spacing="130" auto-height maxlength="140" v-model="value" placeholder="填写医院全名及院区" />
        <input v-else class="bc-input manual" :cursor-spacing="120" v-model="value" placeholder="填写医院全名及院区" />
        <view class="bc-note">仅用于本单，不加入医院库。未明确区县时只匹配全市人员。</view>
      </view>
    </template>
    <view class="bc-bar"
      ><view class="bc-primary bc-grow save" @tap="choose()">{{
        home ? '使用这个地址' : '使用手填医院'
      }}</view></view
    >
    <custom-panel v-if="panel" :second="secondAppearance || thirdAppearance" :title="panel" @close="panel = ''">
      <template v-if="panel === '切换服务地区'"
        ><view class="bc-note">本次地址在{{ city }}，将从{{ from }}切换至{{ city }}，重新核对人员和时段。</view
        ><view class="bc-primary confirm" @tap="choose(null, true)">确认切换</view></template
      >
    </custom-panel>
  </view>
</template>
<style scoped>
.care-second .address-label { margin:18rpx 0 12rpx; font-size:27rpx; }
.care-second .bc-input { box-sizing:border-box; min-height:44px; width:100%; }
.care-second .long-entry { min-height:68px; line-height:1.6; padding:12px; overflow-wrap:anywhere; }
.care-second .site { min-height:126rpx; }
.care-second .bc-note { line-height:1.6; }
</style>
<style scoped lang="scss" src="./checkout-third.scss"></style>
<style scoped>
.place-c .bc-card { background:white; margin:24rpx; padding:28rpx 32rpx; border-radius:28rpx; box-shadow:none; }
.place-c .bc-title { color:#242631; border:0; display:flex; align-items:center; gap:12rpx; font-size:33rpx; padding:0; margin-bottom:18rpx; }
.place-c .bc-title::before { content:''; width:8rpx; height:30rpx; border-radius:6rpx; background:#43b6b1; }
.place-c .bc-input { box-sizing:border-box; width:100%; min-height:44px; padding:18rpx 22rpx; border-radius:18rpx; background:#f5f6fa; color:#22242a; font-size:max(14px,28rpx); }
.place-c .long-entry { min-height:170rpx; line-height:1.6; overflow-wrap:anywhere; }
.place-c .site { min-height:142rpx; gap:22rpx; font-size:30rpx; }
.place-c .bc-note { margin:6rpx 0; }
.place-c .hospital { display:flex; align-items:center; justify-content:center; width:72rpx; height:72rpx; border-radius:22rpx; flex:none; background:#e9f9f7; }
.place-c .hospital view { width:38rpx; height:38rpx; background:linear-gradient(#1ba39d,#1ba39d) center / 100% 33% no-repeat,linear-gradient(#1ba39d,#1ba39d) center / 33% 100% no-repeat; }
.place-c .current .hospital { background:#bfeee8; }
.place-c .current { color:#117570; }
.place-c .end { color:#7d8791; font-size:26rpx; flex:none; }
.place-c .wechat { background:#edf9f7; border:0; border-radius:16rpx; padding:16rpx 22rpx; color:#126e6e; margin:18rpx 0 8rpx; }
.place-c .address-label { margin:24rpx 0; color:#22252b; font-size:29rpx; }
.place-c .bc-row { border-color:#edf0f3; }
.place-c .bc-bar { padding-left:46rpx; padding-right:46rpx; }
.place-c .bc-val { flex:none; font-weight:500; }
</style>
