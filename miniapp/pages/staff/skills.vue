<script setup>
import { ref } from 'vue'
import { useStaff, nameFor } from '@/store/staff.js'
import { renew, reviewProof, dateKey, toMs } from '@/utils/schedule.js'
import { selectPhoto } from '@/utils/native.js'
import { toast } from '@/store/local.js'
import { day } from '@/utils/format.js'
const { member: p, time } = useStaff()
const cert = ref(null),
  photo = ref(''),
  expiry = ref('')
function validUntil(c) {
  const until = p.value.until
  return until && (!c.expires || until < c.expires) ? until : c.expires
}
function expired(c) {
  return validUntil(c) && validUntil(c) <= time.value
}
function edit(c) {
  cert.value = c
  photo.value = expiry.value = ''
}
async function choose() {
  const current = cert.value
  const path = await selectPhoto()
  if (path && current === cert.value && p.value) photo.value = path
}
function submit() {
  if (!p.value || !cert.value) return
  const error = renew(p.value, cert.value.id, photo.value, toMs(expiry.value, '00:00') + day, time.value)
  if (error) return toast(error)
  cert.value = null
  toast('续审申请已提交')
}
function toggle(id) {
  const w = p.value
  if (!w) return
  if (w.blocked.includes(id)) return toast('平台限制不可自行解除')
  w.excluded = w.excluded.includes(id) ? w.excluded.filter((x) => x !== id) : [...w.excluded, id]
}
function preference(e) {
  const value = ['按审核范围', '仅主地区'][e.detail.value]
  if (p.value) p.value.preference = value
}
</script>
<template>
  <page-meta :page-style="cert ? 'overflow:hidden' : ''" />
  <view class="care-page bc care-work" v-if="p">
    <view class="care-header"><custom-page-header inverse back title="技能与接单偏好" /></view>
    <view class="bc-card">
      <view class="bc-title">技能资质</view>
      <view v-for="c in p.certificates" :key="c.id" class="bc-row">
        <view class="bc-grow">
          <view class="field-title">{{ nameFor(c.id) }}</view>
          <view class="bc-note validity">
            <text class="bc-tag" :class="{ expired: expired(c) || c.status !== '已通过' }">{{ expired(c) ? '已过期' : c.status }}</text>
            {{ validUntil(c) ? '有效至 ' + dateKey(validUntil(c) - 1) : '长期有效' }}
          </view>
          <view v-if="c.renewal" class="status">续审{{ c.renewal.status }} {{ c.renewal.reason || '' }}</view>
        </view>
        <picker
          v-if="c.renewal && c.renewal.status === '待审核'"
          :range="['本地审核通过', '退回补充']"
          @change="reviewProof(c, +$event.detail.value === 0)"
          ><view class="bc-chip">模拟审核</view></picker
        >
        <view v-else class="proof" hover-class="bc-press" aria-role="button" @tap="edit(c)">更新证明</view>
      </view>
      <view class="bc-note">新材料审核通过并生效前，按原证有效期接单。</view>
    </view>
    <view class="bc-card">
      <view class="bc-title">服务范围</view>
      <view class="bc-row"
        >主地区<text>{{ p.region }} · {{ p.scope }}</text></view
      >
      <view class="bc-row"
        >审核范围<text class="bc-val"
          >{{ (p.cities || []).join('、') || '已开通地区' }} · {{ p.scope }}</text
        ></view
      >
      <picker :range="['按审核范围', '仅主地区']" @change="preference"
        ><view class="bc-row"
          >地区偏好<text class="status">{{ p.preference || '按审核范围' }} ›</text></view
        ></picker
      >
    </view>
    <view class="bc-card">
      <view class="bc-title">接单项目</view>
      <view v-for="id in p.projects" :key="id" class="bc-row">
        <text class="bc-grow">{{ nameFor(id) }}</text>
        <text v-if="p.blocked.includes(id)" class="bc-bad">平台已限制</text>
        <switch
          color="#23765c"
          :aria-label="nameFor(id)"
          :disabled="p.blocked.includes(id)"
          :checked="!p.excluded.includes(id) && !p.blocked.includes(id)"
          @change="toggle(id)"
        />
      </view>
      <view class="bc-note">关闭只影响新单。接单仍需符合有效资质、专项授权和机构要求。</view>
    </view>
    <picker
      :range="['平台限制第一项', '恢复平台权限']"
      @change="p.blocked = +$event.detail.value ? [] : [p.projects[0]]"
      ><view class="footnote">开发预览 · 项目权限 ›</view></picker
    >
    <custom-panel v-if="cert" title="更新证明材料" @close="cert = null">
      <view class="field-title">{{ nameFor(cert.id) }}</view>
      <view class="bc-note">仅用于本机演示，请选择不含个人资料的测试图片。</view>
      <view class="bc-row" @tap="choose"
        ><text><text class="bc-bad">*</text> 证明照片</text><text class="status">{{ photo ? '已选择 · 重选' : '选择照片' }} ›</text></view
      >
      <picker mode="date" @change="expiry = $event.detail.value"
        ><view class="bc-row"
          >有效期至<text>{{ expiry || '选择日期' }} ›</text></view
        ></picker
      >
      <view class="bc-primary" @tap="submit">提交续审</view>
    </custom-panel>
  </view>
</template>
<style scoped>
.care-work .footnote { text-align:center; margin-top:22px; color:#516f60; font-size:13px; }
.validity { display:flex; align-items:center; flex-wrap:wrap; gap:6px; margin:5px 0 0; }
.validity .expired { color:#a24328; background:#fff0e7; }
.proof { display:flex; align-items:center; min-height:44px; flex:none; color:#176b51; font-size:13px; font-weight:500; }
</style>
