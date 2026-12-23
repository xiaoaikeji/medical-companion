<script setup>
import { secondAppearance } from '@/store/appearance.js'
import { reactive, ref, computed } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import { privatePage, user, selection, back, go } from '@/store/local.js'
import { saveFamily, canRemove } from '@/utils/family.js'
const valid = privatePage()
const form = reactive({
  name: '',
  relation: '',
  birthday: '',
  phone: '',
  language: '',
  mobility: '',
  needs: '',
  emergency: '',
  emergencyPhone: '',
})
const pick = ref(''),
  panel = ref(''),
  message = ref(''),
  expand = ref(false)
const matching = computed(() => user.value?.family?.find((p) => p.name === form.name.trim()))
let done = false
onLoad((q) => {
  pick.value = q.pick || ''
  if (q.id) {
    const p = user.value?.family.find((x) => x.id === q.id)
    if (!p) {
      done = true
      message.value = '档案已失效'
      return
    }
    for (const key in form) form[key] = p[key] || ''
    form.id = p.id
  }
})
function finish(id) {
  done = true
  if (pick.value && pick.value === selection.key) {
    selection.patientId = id
    uni.navigateBack({ delta: 2 })
  } else back()
}
function save(confirm = false) {
  if (done || !valid.value) return
  message.value=''
  const result = saveFamily(user.value, form, confirm)
  if (result.id) return finish(result.id)
  if (['重名', '更换本人','同名并更换本人'].includes(result.error)) panel.value = result.error
  else message.value = result.error
}
function remove() {
  message.value = canRemove(user.value, form.id)
  if (message.value) {
    panel.value = ''
    return
  }
  if (!panel.value) {
    panel.value = '删除'
    return
  }
  user.value.family = user.value.family.filter((p) => p.id !== form.id)
  back()
}
</script>
<template>
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <view class="care-page bc" :class="{ 'care-second': secondAppearance && pick }" v-if="valid">
    <view class="care-header"
      ><custom-page-header :inverse="!secondAppearance || !pick" back :title="form.id ? '编辑档案' : '新建档案'"
    /></view>
    <view class="bc-card">
      <view class="bc-title">基础信息</view>
      <view class="bc-row"
        >姓名 *<input :cursor-spacing="120" class="name" v-model="form.name" maxlength="40" placeholder="服务对象姓名"
      /></view>
      <view class="bc-row">与我的关系<input :cursor-spacing="120" v-model="form.relation" placeholder="选填，也可点下方标签" /></view>
      <view class="bc-options"
        ><view
          v-for="r in ['本人', '母亲', '父亲', '家人', '朋友']"
          :key="r"
          class="bc-chip relation"
          :class="{ 'bc-on': form.relation === r }"
          @tap="form.relation = r"
          >{{ r }}</view
        ></view
      >
      <picker mode="date" @change="form.birthday = $event.detail.value"
        ><view class="bc-row"
          >出生日期<text>{{ form.birthday || '选填 ›' }}</text></view
        ></picker
      >
      <view class="bc-row"
        >联系电话<input :cursor-spacing="120" password v-model="form.phone" type="number" placeholder="选填，可不留手机"
      /></view>
    </view>
    <view class="bc-card">
      <view class="bc-between expand" @tap="expand = !expand"
        >照护与紧急联系人<text class="bc-link">{{ expand ? '收起' : '展开' }}</text></view
      >
      <template v-if="expand"
        ><view class="bc-row">语言偏好<input :cursor-spacing="120" v-model="form.language" placeholder="选填" /></view
        ><view class="bc-row">行动能力<input :cursor-spacing="120" v-model="form.mobility" placeholder="选填" /></view
        ><view class="bc-row">照护需求<input :cursor-spacing="120" v-model="form.needs" placeholder="选填" /></view>
        <view class="bc-row">紧急联系人<input :cursor-spacing="120" v-model="form.emergency" placeholder="选填" /></view
        ><view class="bc-row">紧急电话<input :cursor-spacing="120" password v-model="form.emergencyPhone" placeholder="选填" /></view
      ></template>
    </view>
    <view v-if="form.id" class="bc-card"
      ><view class="bc-row" @tap="go('family/documents', { id: form.id })">证件管理<text>›</text></view
      ><view class="bc-row bc-bad remove" @tap="remove">删除档案</view></view
    >
    <view v-if="message" class="bc-alert bc-spaced">{{ message }}</view>
    <view class="bc-bar"
      ><view class="bc-primary bc-grow save" @tap="save()">{{ pick ? '保存并选择' : '保存档案' }}</view></view
    >
    <custom-panel v-if="panel" :second="secondAppearance && !!pick" :title="panel === '重名' ? '已有同名档案' : panel + '档案'" @close="panel = ''">
      <view
        v-if="(panel === '重名'||panel==='同名并更换本人') && matching"
        class="bc-row existing"
        @tap="pick ? finish(matching.id) : go('family/edit', { id: matching.id }, true)"
        >{{ matching.name }} · {{ matching.relation }} · {{ matching.id
        }}<text class="bc-link">{{ pick ? '选择此人' : '查看已有档案' }}</text></view
      >
      <view class="bc-note">{{
        panel === '重名'
          ? '新增会保留两份独立档案。'
          : panel === '同名并更换本人' ? '已有同名档案。新增并设为本人将取消原本人的标记，不转移证件或订单。'
          : panel === '删除'
            ? '删除后不影响已完成订单。'
            : '会取消原档案的本人标记，不移动证件和订单。'
      }}</view>
      <view class="bc-primary confirm" @tap="panel === '删除' ? remove() : save(true)">{{
        panel === '重名' ? '仍要新增' : panel==='同名并更换本人'?'仍要新增并设为本人':'确认' + panel
      }}</view>
    </custom-panel>
  </view>
</template>
