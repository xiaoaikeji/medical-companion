<script setup>
import { secondAppearance } from '@/store/appearance.js'
import { ref } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import { privatePage, user, go, selection, back, toast } from '@/store/local.js'
import { familyHint } from '@/utils/family.js'
const valid = privatePage()
const pick = ref('')
onLoad((q) => {
  pick.value = q.pick || ''
})
function choose(id) {
  if (!pick.value) return go('family/edit', { id })
  if (selection.key !== pick.value) return toast('预约已失效')
  selection.patientId = id
  back()
}
</script>
<template>
  <view class="care-page bc" :class="{ 'care-second': secondAppearance && pick }" v-if="valid">
    <view class="care-header"
      ><custom-page-header :inverse="!secondAppearance || !pick" back :title="pick ? '选择服务对象' : '家庭档案'"
    /></view>
    <view class="bc-note bc-spaced"
      >{{ pick ? '本次请选择一位服务对象' : '仅自己可见，已提交的订单保留原资料' }} ·
      {{ user.family.length }}/10</view
    >
    <view class="bc-card person" v-for="p in user.family" :key="p.id">
      <view class="bc-between choose" hover-class="bc-press" @tap="choose(p.id)">
        <view class="bc-icon bc-default-avatar" aria-hidden="true" />
        <view class="bc-grow"
          ><view class="bc-head">{{ p.name }}</view
          ><view class="bc-note"
            >{{ familyHint(p, user.family) }}</view
          ></view
        >
        <text class="bc-link">{{ pick ? '选择' : '编辑' }} ›</text>
      </view>
      <view class="bc-row docs" @tap="go('family/documents', { id: p.id })"
        >证件管理<text class="bc-link">查看或补充 ›</text></view
      >
    </view>
    <custom-page-status
      v-if="!user.family.length"
      kind="empty"
      theme-class="care-state"
      title="暂无家庭档案"
      description="只填写姓名即可创建档案"
    />
    <view class="bc-bar"
      ><view class="bc-primary bc-grow add" @tap="go('family/edit', { pick })">＋ 新建档案</view></view
    >
  </view>
</template>
