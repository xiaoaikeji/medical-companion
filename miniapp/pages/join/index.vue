<script setup>
import { selectPhoto } from '@/utils/native.js'
async function proof() {
  const skill = form.skill
  const path = await selectPhoto()
  if (valid.value && path && skill === form.skill && step.value === '申请') form.material = path
}
import { careIcons } from '@/config/care-icons.js'
import { ref, computed, reactive } from 'vue'
import { privatePage, user, lab, consume, changeRole, allowed, toast } from '@/store/local.js'
import { submitApplication } from '@/utils/family.js'
const valid = privatePage()
const application = computed(() => user.value?.application)
const step = ref(application.value ? '进度' : '说明')
const form = reactive({
  name: '',
  region: '上海',
  scope: '全市',
  skill: '就医陪诊',
  expiry: '',
  material: false,
  agreed: false,
})
const scopes = { 上海: ['全市', '徐汇区', '浦东新区'], 北京: ['全市', '海淀区', '朝阳区'] }
const message = ref(''),
  panel = ref(false)
function edit() {
  if (application.value) Object.assign(form, application.value, { material: false, agreed: false })
  step.value = '申请'
  uni.pageScrollTo({ scrollTop: 0, duration: 0 })
}
function submit() {
  if (!panel.value || !valid.value) return
  panel.value = false
  message.value = consume('提交失败')
    ? '提交失败，已保留资料，请重试'
    : submitApplication(user.value, form, lab.open)
  if (!message.value) step.value = '进度'
  uni.pageScrollTo({ scrollTop: 0, duration: 0 })
}
function review(e) {
  const i = Number(e.detail.value)
  const a = application.value
  if (!valid.value || !a) return
  if (i === 0) {
    a.status = '已驳回'
    a.note = '材料不清晰，请重新提交技能证明'
  } else {
    a.status = '已通过'
    a.bound = i !== 1
    a.disabled = i === 4
    a.rest = i === 3
  }
}
</script>
<template>
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <view class="care-page bc" v-if="valid">
    <view class="care-header"
      ><custom-page-header
        inverse
        back
        :title="step === '说明' ? '服务人员入驻' : step === '申请' ? '入驻申请' : '申请进度'"
    /></view>
    <template v-if="step === '说明' && lab.open">
      <view class="hero"
        ><image src="/static/care/recruit.jpg" mode="aspectFill" class="bg" /><view class="overlay"
          ><text class="brand">小艾陪诊</text><view class="slogan">灵活接单<view>用心陪伴</view></view
          ><view class="perks">身份核验　技能审核　平台派单</view></view
        ></view
      >
      <view class="bc-card"
        ><view class="title">加入要求</view>
        <view class="point" v-for="(s, i) in ['个人信息', '服务范围', '技能与证明', '平台审核']" :key="s"
          ><text class="num">{{ i + 1 }}</text
          ><view class="bc-grow"
            ><view class="bold">{{ s }}</view>
            <view class="bc-note">{{
              [
                '请填写本人资料，完成身份核验。',
                '选择一个主服务地区，确认可接单的下级范围。',
                '按实际服务选择能力，提交相应证明和有效期，审核通过后才能承接对应项目。',
                '提交后查看进度。若被退回，请按原因在原申请补交。',
              ][i]
            }}</view>
            <view v-if="i === 2" class="bc-alert"
              >申请前请准备好相应材料<view class="bc-small"
                >陪诊培训、相关从业或资格证明。请确保材料清晰且在有效期内。</view
              ></view
            >
          </view></view
        >
      </view>
      <view class="bc-bar"
        ><view class="progress-link" hover-class="bc-press" @tap="toast('尚未提交申请')" ><image :src="careIcons.document" mode="aspectFit"/>查看入驻进度</view
        ><view class="bc-primary bc-grow orange join" hover-class="bc-press" @tap="edit">立即加入</view></view
      >
    </template>
    <template v-else-if="step === '申请'">
      <view v-if="message" class="bc-alert bc-spaced">{{ message }}</view>
      <view class="bc-card"
        ><view class="bc-title">申请资料</view
        ><view class="bc-row">姓名<input class="name" v-model="form.name" placeholder="填写模拟姓名" /></view>
        <view class="bc-row"
          >主地区<view class="bc-options"
            ><view
              class="bc-chip region"
              v-for="r in ['上海', '北京']"
              :key="r"
              :class="{ 'bc-on': r === form.region }"
              @tap="form.region = r; form.scope = ''"
              >{{ r }}</view
            ></view
          ></view
        >
        <view class="bc-note">服务范围 · 更换主地区后请重新选择</view>
        <view class="bc-options"
          ><view
            class="bc-chip scope"
            v-for="s in scopes[form.region]"
            :key="s"
            :class="{ 'bc-on': s === form.scope }"
            @tap="form.scope = s"
            >{{ s }}</view
          ></view
        >
      </view>
      <view class="bc-card"
        ><view class="bc-title">申请技能</view>
        <view class="bc-options"
          ><view
            class="bc-chip skill"
            v-for="s in ['就医陪诊', '代取报告', '长者陪伴']"
            :key="s"
            :class="{ 'bc-on': s === form.skill }"
            @tap="form.skill = s; form.material = false; form.expiry = ''"
            >{{ s }}</view
          ></view
        >
        <view
          class="bc-row proof proof-slot" hover-class="bc-press" aria-role="button"
          @tap="proof"
          ><image v-if="form.material" class="proof-thumb" :src="form.material" mode="aspectFill" />
          <view class="bc-grow"><text class="bc-bad">*</text> 技能证明</view>
          <text class="bc-link">{{ form.material ? '已选 · 重新选择' : '选择照片' }} ›</text></view
        >
        <picker mode="date" @change="form.expiry = $event.detail.value"
          ><view class="bc-row"
            >有效期至<text>{{ form.expiry || '选择日期 ›' }}</text></view
          ></picker
        >
        <view class="bc-note agree" aria-role="checkbox" :aria-checked="form.agreed" @tap="form.agreed = !form.agreed">
          <view class="checkmark" :class="{ checked: form.agreed }" />
          <text>已核对资料，同意平台核实身份、服务范围及技能</text>
        </view>
      </view>
      <view class="bc-bar"><view class="bc-primary bc-grow preview" @tap="panel = true">预览申请</view></view>
      <custom-panel v-if="panel" title="确认申请" @close="panel = false"
        ><view class="bc-note">{{ form.name }} · {{ form.region }} {{ form.scope }} · {{ form.skill }}</view
        ><view class="bc-note">证明有效期至 {{ form.expiry || '未填写' }} · 仅模拟提交</view
        ><view class="bc-primary submit" @tap="submit">确认提交</view></custom-panel
      >
    </template>
    <template v-else-if="application">
      <view class="bc-hero"
        ><view class="bc-head">{{ application.disabled ? '人员已停用' : application.status }}</view
        ><view class="bc-sub">入驻申请 · {{ application.id }}</view></view
      >
      <view class="bc-card"
        ><view class="bc-title">申请进度</view
        ><view class="bc-row"
          >{{ application.name }}<text>{{ application.region }} · {{ application.scope }}</text></view
        ><view class="bc-row"
          >{{ application.skill }}<text>{{ application.status }}</text></view
        >
        <view class="bc-alert" v-if="application.status === '已驳回'">{{ application.note }}</view>
        <view class="bc-note" v-else>{{
          !application.bound
            ? '等待平台核实账号绑定，暂不能切换身份。'
            : allowed
              ? '已完成账号绑定，可切换身份。'
              : '请等待平台核实。'
        }}</view>
        <view class="bc-primary revise" v-if="application.status === '已驳回'" @tap="edit">修改并补交</view>
        <view class="bc-primary switch" v-if="allowed" @tap="valid && changeRole(true)">进入工作台</view>
      </view>
      <picker :range="['退回补交', '通过待绑定', '通过已绑定', '休息中', '人员停用']" @change="review"
        ><view class="bc-note bc-spaced">开发预览 · 模拟审核结果 ›</view></picker
      >
    </template>
    <custom-page-status v-else theme-class="care-state" kind="empty" title="暂未开放入驻" />
  </view>
</template>
<style scoped>
.agree { min-height:44px; display:flex; gap:9px; align-items:center; color:#465f53; }
.checkmark { flex:none; width:20px; height:20px; border:1px solid #7d9f90; border-radius:6px; }
.checked { background:#176b51; border-color:#176b51; }
.checked::after { content:''; display:block; width:5px; height:10px; border:solid white; border-width:0 2px 2px 0; margin:2px auto; transform:rotate(45deg); }
.title{display:flex;align-items:center;justify-content:center;gap:10px}
.title::before,.title::after{content:'';width:33px;height:1px;background:var(--care-gold)}
.progress-link{display:flex;flex-direction:column;align-items:center;min-width:72px;font-size:12px;color:var(--care-muted);gap:4px}
.progress-link image{width:20px;height:20px}

.hero,
.bg {
  height: 170px;
  width: 100%;
  position: relative;
}
.overlay {
  position: absolute;
  inset: 0;
  background: linear-gradient(90deg, #164e40f5, #164e40bc 41%, #164e4012 85%);
  padding: 22px 16px;
  color: white;
}
.brand,
.perks {
  font-size: 11px;
}
.brand {
  border-radius: 16px;
  padding: 4px 9px;
  background: #ffffff3d;
}
.slogan {
  font-size: 27px;
  font-weight: 700;
  line-height: 1.25;
  margin: 10px 0;
}
.title {
  text-align: center;
  font-weight: 700;
  margin-bottom: 15px;
}
.point {
  display: flex;
  gap: 10px;
  margin: 12px 0;
}
.num {
  border-radius: 50%;
  background: #f39a25;
  color: #482704;
  font-weight: 600;
  flex: none;
  width: 18px;
  height: 18px;
  line-height: 18px;
  text-align: center;
  font-size: 11px;
}
.bold {
  font-weight: 650;
  font-size: 13px;
}
.orange {
  color: #482704;
  background: linear-gradient(120deg, #f7aa22, #f08a18);
}
</style>
