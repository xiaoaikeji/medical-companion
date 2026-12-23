<script setup>
import { secondAppearance } from '@/store/appearance.js'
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
const nativeDistrict=ref('')
onLoad((q) => {
  from.value = city.value = decodeURIComponent(q.region)
  home.value = q.home === '1'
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
  <view class="care-page bc" :class="{ 'care-second': secondAppearance }" v-if="valid">
    <view class="care-header"
      ><custom-page-header :inverse="!secondAppearance" back :title="home ? '本次上门地址' : '选择医院和院区'"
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
      <view v-if="secondAppearance" class="address-label">本次详细地址</view>
      <textarea v-if="secondAppearance" class="bc-input manual long-entry" :cursor-spacing="130" auto-height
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
        <view v-for="h in list" :key="h.id" class="bc-row site" @tap="choose(h)"
          ><view class="bc-grow"
            >{{ h.name }}<view class="bc-note">{{ h.address }}</view></view
          ><text>›</text></view
        >
        <view v-if="!list.length" class="bc-note">未找到院区，请手填</view>
      </view>
      <view class="bc-card"
        ><view class="bc-title">其他医院</view>
        <textarea v-if="secondAppearance" class="bc-input manual long-entry" :cursor-spacing="130" auto-height maxlength="140" v-model="value" placeholder="填写医院全名及院区" />
        <input v-else class="bc-input manual" :cursor-spacing="120" v-model="value" placeholder="填写医院全名及院区" />
        <view class="bc-note">仅用于本单，不加入医院库。未明确区县时只匹配全市人员。</view>
      </view>
    </template>
    <view class="bc-bar"
      ><view class="bc-primary bc-grow save" @tap="choose()">{{
        home ? '使用这个地址' : '使用手填医院'
      }}</view></view
    >
    <custom-panel v-if="panel" :second="secondAppearance" :title="panel" @close="panel = ''">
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
