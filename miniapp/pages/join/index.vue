<script setup>
import { selectPhoto } from '@/utils/native.js'
async function proof() {
  const skill = form.skill
  const path = await selectPhoto()
  if (valid.value && path && skill === form.skill && step.value === '申请') form.material = path
}
import { careIcons } from '@/config/care-icons.js'
import { secondAppearance } from '@/store/appearance.js'
import { ref, computed, reactive } from 'vue'
import { privatePage, user, lab, consume, changeRole, allowed, toast } from '@/store/local.js'
import { submitApplication } from '@/utils/family.js'
const requirements = [
  { title: '个人信息', desc: '请填写本人资料，完成身份核验。' },
  { title: '服务范围', desc: '选择一个主服务地区，确认可接单的下级范围。' },
  {
    title: '技能与证明',
    desc: '按实际服务选择能力，提交相应证明和有效期，审核通过后才能承接对应项目。',
    tipTitle: '申请前请准备好相应材料',
    tipDesc: '陪诊培训、相关从业或资格证明。请确保材料清晰且在有效期内。',
  },
  { title: '平台审核', desc: '提交后查看进度。若被退回，请按原因在原申请补交。' },
]
const valid = privatePage()
const application = computed(() => user.value?.application)
const step = ref(application.value ? '进度' : '说明')
const secondIntro = computed(() => secondAppearance.value && step.value === '说明' && lab.open)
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
function openProgress() {
  if (!valid.value) return
  if (application.value) {
    step.value = '进度'
    uni.pageScrollTo({ scrollTop: 0, duration: 0 })
    return
  }
  toast('尚未提交申请')
}
function edit() {
  if (!valid.value) return
  if (!application.value && !lab.open) return toast('暂未开放入驻')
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
  <view
    class="care-page bc"
    :class="{ 'care-second': secondIntro, 'b-join-page': secondIntro }"
    v-if="valid"
  >
    <view class="care-header"
      ><custom-page-header
        :inverse="!secondIntro"
        back
        :title="step === '说明' ? '服务人员入驻' : step === '申请' ? '入驻申请' : '申请进度'"
    /></view>
    <template v-if="step === '说明' && lab.open">
      <template v-if="secondIntro">
        <view class="b-hero">
          <image class="b-hero-art" src="/static/care/recruit-second.jpg" mode="aspectFill" />
          <view class="b-hero-fade" aria-hidden="true" />
          <view class="b-hero-copy">
            <view class="b-slogan">
              <view class="b-slogan-top">灵活接单</view>
              <view class="b-slogan-bottom">用心陪伴</view>
            </view>
            <view class="b-perks">
              <text>身份核验</text>
              <text class="b-perk-sep" aria-hidden="true">|</text>
              <text>技能审核</text>
              <text class="b-perk-sep" aria-hidden="true">|</text>
              <text>平台派单</text>
            </view>
          </view>
        </view>
        <view class="b-sheet">
          <view class="b-sheet-title">
            <view class="b-bars b-bars-left" aria-hidden="true"><view class="b-bar-s" /><view class="b-bar-l" /></view>
            <text>加入要求</text>
            <view class="b-bars b-bars-right" aria-hidden="true"><view class="b-bar-l" /><view class="b-bar-s" /></view>
          </view>
          <view class="b-req-list">
            <view
              class="b-req-item"
              :class="{ 'b-req-item-last': i === requirements.length - 1 }"
              v-for="(item, i) in requirements"
              :key="item.title"
            >
              <text class="b-num">{{ i + 1 }}</text>
              <view class="b-req-body">
                <view class="b-req-title">{{ item.title }}</view>
                <view class="b-req-desc">{{ item.desc }}</view>
                <view v-if="item.tipTitle" class="b-req-tip">
                  <view class="b-req-tip-title">{{ item.tipTitle }}</view>
                  <view class="b-req-tip-desc">{{ item.tipDesc }}</view>
                </view>
              </view>
            </view>
          </view>
        </view>
        <view class="b-dock">
          <view class="b-progress-btn" hover-class="b-press" hover-start-time="0" hover-stay-time="70" aria-role="button" @tap="openProgress">
            <image class="b-progress-icon" src="/static/care/join-progress.svg" mode="aspectFit" aria-hidden="true" />
            <text class="b-progress-label">查看入驻进度</text>
          </view>
          <view class="b-join-btn" hover-class="b-cta-press" hover-start-time="0" hover-stay-time="70" aria-role="button" @tap="edit">立即加入</view>
        </view>
      </template>
      <template v-else>
        <view class="hero"
          ><image src="/static/care/recruit.jpg" mode="aspectFill" class="bg" /><view class="overlay"
            ><text class="brand">小艾陪诊</text><view class="slogan">灵活接单<view>用心陪伴</view></view
            ><view class="perks">身份核验　技能审核　平台派单</view></view
          ></view
        >
        <view class="bc-card"
          ><view class="title">加入要求</view>
          <view class="point" v-for="(item, i) in requirements" :key="item.title"
            ><text class="num">{{ i + 1 }}</text
            ><view class="bc-grow"
              ><view class="bold">{{ item.title }}</view>
              <view class="bc-note">{{ item.desc }}</view>
              <view v-if="item.tipTitle" class="bc-alert"
                >{{ item.tipTitle }}<view class="bc-small">{{ item.tipDesc }}</view></view
              >
            </view></view
          >
        </view>
        <view class="bc-bar"
          ><view class="progress-link" hover-class="bc-press" @tap="openProgress" ><image :src="careIcons.document" mode="aspectFit"/>查看入驻进度</view
          ><view class="bc-primary bc-grow orange join" hover-class="bc-press" @tap="edit">立即加入</view></view
        >
      </template>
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

/* 外观 B · B10 入驻说明（阶段二：沿参考图 18 / 19 构图精修） */
.b-join-page {
  --join-canvas: #f8f3ed;
  --join-ink: #211a16;
  --join-copy: #575049;
  --join-accent-deep: #d95212;
  --join-pill-bg: rgba(176, 76, 16, 0.86);
  --join-tip-border: #f1d3b6;
  --join-tip-ink: #8c3f14;
  --join-tip-copy: #5a4536;
  background: var(--join-canvas);
  padding-bottom: calc(136rpx + constant(safe-area-inset-bottom));
  padding-bottom: calc(136rpx + env(safe-area-inset-bottom, 0px));
}
.b-hero {
  position: relative;
  width: 100%;
  height: 572rpx;
  overflow: hidden;
  background: #f5b47c;
}
.b-hero-art {
  display: block;
  width: 100%;
  height: 100%;
}
.b-hero-fade {
  position: absolute;
  left: 0;
  right: 0;
  bottom: 0;
  height: 136rpx;
  background: linear-gradient(180deg, rgba(248, 243, 237, 0) 0%, var(--join-canvas) 100%);
  pointer-events: none;
}
.b-hero-copy {
  position: absolute;
  left: 34rpx;
  top: 138rpx;
  max-width: 392rpx;
  z-index: 2;
}
.b-slogan {
  font-size: 62rpx;
  font-weight: 800;
  line-height: 1.18;
  letter-spacing: 0.5rpx;
}
.b-slogan-top {
  color: var(--join-accent-deep);
  text-shadow:
    -3rpx 0 0 #fff,
    3rpx 0 0 #fff,
    0 -3rpx 0 #fff,
    0 3rpx 0 #fff,
    -2.5rpx -2.5rpx 0 #fff,
    2.5rpx -2.5rpx 0 #fff,
    -2.5rpx 2.5rpx 0 #fff,
    2.5rpx 2.5rpx 0 #fff,
    0 6rpx 14rpx rgba(154, 62, 16, 0.22);
}
.b-slogan-bottom {
  color: var(--join-ink);
  margin-top: 4rpx;
  text-shadow:
    -3rpx 0 0 #fff,
    3rpx 0 0 #fff,
    0 -3rpx 0 #fff,
    0 3rpx 0 #fff,
    -2.5rpx -2.5rpx 0 #fff,
    2.5rpx -2.5rpx 0 #fff,
    -2.5rpx 2.5rpx 0 #fff,
    2.5rpx 2.5rpx 0 #fff,
    0 6rpx 14rpx rgba(120, 56, 18, 0.16);
}
.b-perks {
  display: inline-flex;
  align-items: center;
  flex-wrap: nowrap;
  gap: 8rpx;
  margin-top: 20rpx;
  padding: 7rpx 18rpx;
  border-radius: 999rpx;
  border: 2rpx solid rgba(255, 255, 255, 0.92);
  background: var(--join-pill-bg);
  box-shadow: 0 4rpx 12rpx rgba(145, 62, 14, 0.18);
  color: #fff;
  font-size: 21rpx;
  line-height: 1.3;
  font-weight: 500;
  white-space: nowrap;
}
.b-perk-sep {
  opacity: 0.72;
}
.b-sheet {
  position: relative;
  z-index: 3;
  margin: -54rpx 24rpx 20rpx;
  padding: 52rpx 30rpx 44rpx;
  border-radius: 32rpx;
  background: var(--care-card);
  box-shadow: 0 10rpx 30rpx rgba(130, 72, 26, 0.07);
}
.b-sheet-title {
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 20rpx;
  font-size: 36rpx;
  font-weight: 700;
  line-height: 1.25;
  color: var(--join-ink);
  margin-bottom: 44rpx;
}
.b-bars {
  display: flex;
  align-items: flex-end;
  gap: 7rpx;
  height: 30rpx;
}
.b-bar-s,
.b-bar-l {
  width: 7rpx;
  border-radius: 999rpx;
}
.b-bar-s {
  height: 18rpx;
  background: #f2c49e;
}
.b-bar-l {
  height: 28rpx;
  background: #ea9154;
}
.b-req-list {
  display: flex;
  flex-direction: column;
  gap: 42rpx;
}
.b-req-item {
  display: flex;
  align-items: flex-start;
  gap: 16rpx;
}
.b-num {
  flex: none;
  flex-shrink: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  width: 40rpx;
  height: 40rpx;
  line-height: 1;
  border-radius: 50%;
  background: linear-gradient(180deg, #f3863b 0%, #e15c1b 100%);
  box-shadow: 0 4rpx 10rpx rgba(225, 92, 27, 0.22);
  color: #fff;
  font-size: 24rpx;
  font-weight: 650;
  margin-top: 2rpx;
  font-variant-numeric: tabular-nums;
}
.b-req-body {
  flex: 1;
  min-width: 0;
  overflow-wrap: anywhere;
}
.b-req-title {
  font-size: 31rpx;
  font-weight: 650;
  line-height: 1.38;
  color: var(--join-ink);
}
.b-req-desc {
  margin-top: 8rpx;
  font-size: 24rpx;
  line-height: 1.62;
  color: var(--join-copy);
}
.b-req-tip {
  margin-top: 18rpx;
  padding: 20rpx 22rpx;
  border-radius: 16rpx;
  background: var(--care-tint);
  border: 1rpx solid var(--join-tip-border);
}
.b-req-tip-title {
  font-size: 25rpx;
  font-weight: 650;
  line-height: 1.4;
  color: var(--join-tip-ink);
}
.b-req-tip-desc {
  margin-top: 6rpx;
  font-size: 23rpx;
  line-height: 1.58;
  color: var(--join-tip-copy);
}
.b-dock {
  position: fixed;
  left: 0;
  right: 0;
  bottom: 0;
  z-index: 8;
  display: flex;
  align-items: center;
  gap: 24rpx;
  padding: 18rpx 30rpx calc(18rpx + constant(safe-area-inset-bottom));
  padding: 18rpx 30rpx calc(18rpx + env(safe-area-inset-bottom, 0px));
  background: var(--care-card);
  border-radius: 28rpx 28rpx 0 0;
  box-shadow: 0 -8rpx 26rpx rgba(78, 44, 18, 0.07);
}
.b-progress-btn {
  flex: none;
  flex-shrink: 0;
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 6rpx;
  min-width: 148rpx;
  min-height: 44px;
  color: var(--care-text);
  user-select: none;
  -webkit-user-select: none;
  transition: opacity 120ms ease-out;
}
.b-progress-icon {
  width: 44rpx;
  height: 44rpx;
  flex: none;
  flex-shrink: 0;
}
.b-progress-label {
  font-size: 21rpx;
  line-height: 1.25;
  white-space: nowrap;
}
.b-join-btn {
  flex: 1;
  min-width: 0;
  min-height: 44px;
  height: 92rpx;
  border-radius: 999rpx;
  background: linear-gradient(100deg, #f07930 0%, #de5616 100%);
  box-shadow: 0 10rpx 22rpx rgba(222, 86, 22, 0.26);
  color: #fff;
  display: flex;
  align-items: center;
  justify-content: center;
  font-size: 32rpx;
  font-weight: 650;
  letter-spacing: 2rpx;
  user-select: none;
  -webkit-user-select: none;
  transition: transform 120ms ease-out, opacity 120ms ease-out;
}
.b-press {
  opacity: 0.7;
}
.b-cta-press {
  opacity: 0.9;
  transform: scale(0.985);
}
@media (max-width: 340px) {
  .b-hero-copy {
    left: 24rpx;
    top: 126rpx;
    max-width: 360rpx;
  }
  .b-slogan {
    font-size: 54rpx;
  }
  .b-perks {
    margin-top: 16rpx;
    padding: 6rpx 14rpx;
    font-size: 19rpx;
    gap: 6rpx;
  }
  .b-sheet {
    margin: -48rpx 18rpx 22rpx;
    padding: 36rpx 24rpx 34rpx;
  }
  .b-sheet-title {
    margin-bottom: 34rpx;
  }
  .b-req-list {
    gap: 28rpx;
  }
  .b-dock {
    padding-left: 20rpx;
    padding-right: 20rpx;
    gap: 16rpx;
  }
  .b-progress-btn {
    min-width: 138rpx;
  }
  .b-progress-label {
    font-size: 20rpx;
  }
  .b-join-btn {
    font-size: 30rpx;
  }
}
@media (prefers-reduced-motion: reduce) {
  .b-progress-btn,
  .b-join-btn {
    transition: none;
  }
  .b-cta-press {
    transform: none;
  }
}
</style>
