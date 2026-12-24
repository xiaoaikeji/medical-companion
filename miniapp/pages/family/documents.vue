<script setup>
import { secondAppearance } from '@/store/appearance.js'
import { computed, ref } from 'vue'
import { onLoad, onHide, onUnload } from '@dcloudio/uni-app'
import { privatePage, user, consume, toast } from '@/store/local.js'
import { setDocument } from '@/utils/family.js'
const valid = privatePage()
const id = ref(''),
  edit = ref(''),
  visible = ref(''),
  value = ref(''),
  message = ref('')
const person = computed(() => valid.value && user.value.family.find((p) => p.id === id.value))
const labels = { identity: '身份证', medical: '医保卡' }
onLoad((q) => {
  id.value = q.id
})
function clear() {
  edit.value = visible.value = value.value = message.value = ''
}
onHide(clear)
onUnload(clear)
function view(key) {
  const hide = visible.value === key
  clear()
  if (hide) return
  if (consume('核验失败')) {
    message.value = '本次核验失败，请重新核验'
    return
  }
  if (!person.value?.documents[key]?.startsWith('DEMO-')) {
    message.value = '证件身份核验服务尚未接入，当前仅展示尾号'
    return
  }
  visible.value = key
}
function update() {
  if (!person.value || !edit.value) return
  const error = setDocument(user.value, id.value, edit.value, value.value)
  if (error) return toast(error)
  clear()
  toast('已保存，授权需在订单中另行确认')
}
</script>
<template>
  <page-meta :page-style="edit ? 'overflow:hidden' : ''" />
  <view class="care-page bc" :class="{ 'care-second': secondAppearance }" v-if="person">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance" back title="证件管理" /></view>
    <view class="bc-hero"
      ><view class="bc-head">{{ person.name }}</view
      ><view class="bc-sub">证件按项保存 · 仅限虚构样例</view></view
    >
    <view class="bc-card" v-for="(label, key) in labels" :key="key">
      <view class="bc-title">{{ label }}</view>
      <view class="bc-row"
        >{{
          person.documents[key]
            ? visible === key
              ? person.documents[key]
              : '已保存 · 尾号 ' + person.documents[key].slice(-4)
            : '未填写'
        }}
        <view v-if="person.documents[key]" class="bc-link reveal" @tap="view(key)">{{
          visible === key ? '隐藏' : person.documents[key].startsWith('DEMO-') ? '查看虚构样例' : '核验后查看'
        }}</view>
      </view>
      <view
        class="bc-row change"
        @tap="clear(); edit = key"
        >{{ person.documents[key] ? '更正或清空' : '补充' }}{{ label }}<text>›</text></view
      >
    </view>
    <view class="bc-note bc-spaced">保存不等于授权。更正或清空后，相关未完成订单的该项授权将失效。</view>
    <view class="bc-alert bc-spaced" v-if="message">{{ message }}</view>
    <custom-panel :second="secondAppearance" sensitive v-if="edit" :title="person.name + ' · ' + labels[edit]" @close="clear">
      <input
        class="bc-input number"
        v-model="value"
        password
        :cursor-spacing="100"
        placeholder="只填虚构样例，留空清除"
      />
      <view class="bc-options"
        ><view class="bc-chip example" @tap="value = 'DEMO-' + id + '-A000'">使用模拟资料</view
        ><view class="bc-chip correction" @tap="value = 'DEMO-' + id + '-B000'">模拟更正</view></view
      >
      <view class="bc-primary save" @tap="update">{{ value ? '确认保存' : '确认清空' }}</view>
    </custom-panel>
  </view>
  <view v-else class="care-page bc" :class="{ 'care-second': secondAppearance }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance" back title="证件管理" /></view>
    <view class="bc-card">当前档案不可用，请返回原单核实。</view>
  </view>
</template>
<style scoped lang="scss">
@import "../orders/case.scss";
</style>
