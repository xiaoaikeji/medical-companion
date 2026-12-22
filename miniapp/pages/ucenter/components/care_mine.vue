<script setup>
import { computed, ref, watch } from 'vue'
import { appName } from '@/store/app-configuration.js'
import { cards as originals } from '@/mock/orders.js'
import { careIcons } from '@/config/care-icons.js'
import { avatar, nickname as currentName, chooseAvatar, saving, binding, verifyPhone, mobile } from '@/store/account.js'
import { shortcuts, openOrders, owner } from '@/store/orders.js'
import { onHide, onShow } from '@dcloudio/uni-app'
import {remaining,passState} from '@/utils/benefits.js'
import { demoMode } from '@/store/session.js'
import { checkpoint,market,refreshBenefits,businessTime,team,go,user,notice,allowed,changeRole,lab,accountSlot,resetPreview,exitPreview,toast } from '@/store/local.js'
import { identityMenu } from '@/utils/orders.js'
import { saveFamily } from '@/utils/family.js'
import { lookupNotice } from '@/utils/arrangements.js'
import { pauseApp } from '@/utils/app-access.js'
import { applyPresentation } from '@/store/appearance.js'

const emit = defineEmits(['login','logout','phone','failed','panel'])
defineProps({ phoneLabel: String, links: Array })
const scenarios = ['普通用户','长昵称','审核中','休息中','接单中','人员停用','外观 B','外观 C','应用暂停','模拟账号二','返回账号一','重置样例','切换入驻开关','核验失败','提交失败','登录失败','过期续登','注销检查','账号停用','列表失败','打开上次模拟提醒','补齐至10份档案', ...team.map(w=>'测试账号 · '+w.name),...(demoMode?['保存本轮虚构样例到本机','继续上轮虚构样例','清结测试账号']:[])]
const cards=computed(()=>user.value?.passes?.map(p=>({
 id:p.id,name:p.name,icon:originals.find(x=>x.name===p.name)?.icon||'ticket',balance:passState(p,businessTime())+' · 余'+remaining(p)+'次'
})).sort((a,b)=>Number(a.id==='heart')-Number(b.id==='heart'))||[])
onShow(refreshBenefits)
const level=computed(()=>market.levels[user.value?.level?.rank||0])
const state = ref('普通用户')
const rolePanel = ref(false)
watch(rolePanel, (open) => emit('panel', open))
function closeRolePanel() {
  rolePanel.value = false
}
watch([() => lab.epoch, allowed], closeRolePanel, { flush: 'sync' })
onHide(closeRolePanel)
function openRolePanel() {
  if (owner.value && allowed.value) rolePanel.value = true
}
function enterStaff() {
  if (!rolePanel.value || !owner.value || !allowed.value) return
  rolePanel.value = false
  changeRole(true)
}
const identity = computed(() => identityMenu(user.value?.application, lab.open, allowed.value))
const hasIncome = computed(() => {
  const wallet = user.value?.wallet
  return identity.value.income || wallet?.log.length || wallet?.commission.length || wallet?.requests.length
})
const nickname = computed(() => state.value === '长昵称' ? '陪家人看病的超长昵称测试用户小艾' : currentName.value)
function change({ detail }) {
  const choice = scenarios[detail.value]
  if(choice?.includes('虚构样例'))return checkpoint(choice.startsWith('继续'))
  if(!choice)return
  if(choice.startsWith('测试账号'))return accountSlot(team[Number(detail.value)-22].user,true)
  if(choice==='打开上次模拟提醒'){
    const r=lookupNotice(user.value,notice.value)
    if(r.error)return toast(r.error)
    return go('orders/detail',{no:r.order.no})
  }
  if (choice === '应用暂停') return pauseApp()
  if (choice.startsWith('外观')) return applyPresentation({ appearance: choice.slice(-1) })
  if(choice==='重置样例')return resetPreview()
  if(choice==='模拟账号二'||choice==='返回账号一')return accountSlot(choice==='返回账号一'?'demo':'other')
  if(choice==='切换入驻开关'){lab.open=!lab.open;return toast(lab.open?'已开放申请':'已关闭新申请')}
  if(choice.includes('失败')){lab.fault=choice;return toast('下次'+choice)}
  if(choice==='过期续登')return exitPreview('过期')
  if(choice==='注销检查')return go('ucenter/closure')
  if(choice==='清结测试账号')return accountSlot('settled')
  if(choice==='账号停用')return exitPreview('停用')
  if(!owner.value)return
  if(choice==='补齐至10份档案'){
    for(let i=user.value.family.length;i<10;i++)saveFamily(user.value,{name:'体验家人'+(i+1),relation:'家人'},true)
    return toast('模拟档案已补齐')
  }
  if (user.value.application?.week && ['普通用户','审核中','休息中','接单中','人员停用'].includes(choice))
    return toast('请先切回普通测试账号')
  if(['审核中','休息中','接单中','人员停用'].includes(choice))user.value.application={id:'R01',name:'艾老师',region:'上海',scope:'全市',skill:'陪诊',status:choice==='审核中'?choice:'已通过',bound:true,rest:choice==='休息中',disabled:choice==='人员停用'}
  if(choice==='普通用户')user.value.application=null
  state.value = choice
}
</script>

<template>
  <view class="care-page">
    <view class="care-header"><custom-page-header title="我的" inverse /></view>
    <view class="uhero">
      <view class="umain" :class="{ dual: owner && allowed }" @tap="owner ? go('ucenter/account') : $emit('login')">
        <custom-account-avatar :key="lab.epoch" :guest="!owner" :src="owner ? avatar : ''" :disabled="saving" @login="$emit('login')" @choose="owner && chooseAvatar($event)" />
        <view class="umeta">
          <view class="uname">{{ owner ? nickname : '点击登录' }}</view>
          <view v-if="owner && allowed" class="role-caption">
            <text>用户端</text>
            <text class="member-link" aria-role="button" hover-class="touch" @tap.stop="go('benefits/index')">{{ level.name }} ›</text>
          </view>
          <view v-else class="usub">{{ owner ? '完善资料，享受专属服务' : '登录后查看订单与权益' }}</view>
        </view>
        <view v-if="owner && allowed" class="role-switch" aria-role="button" hover-class="role-pressed"
          :hover-start-time="0" @tap.stop="openRolePanel">
          <image :src="careIcons.swap" aria-hidden="true" />切换到服务人员
        </view>
        <view v-else-if="owner" class="ubadge" hover-class="touch" @tap.stop="go('benefits/index')">{{level.name}}</view>
      </view>
      <view v-if="owner" class="ustats">
        <view class="ustat" hover-class="touch" @tap="go('benefits/index',{tab:'coupons'})"><text class="b">{{user.coupons.filter(c=>!c.held&&c.expires>businessTime()).length}}</text><text class="span">优惠券</text></view><view class="udiv" />
        <view class="ustat" hover-class="touch" @tap="go('benefits/cards',{tab:'mine'})"><text class="b">{{ cards.length }}</text><text class="span">我的卡券</text></view><view class="udiv" />
        <view class="ustat" hover-class="touch" @tap="go('benefits/index',{tab:'points'})"><text class="b">{{user.points}}</text><text class="span">积分</text></view>
      </view>
    </view>
    <template v-if="owner">
      <view class="sec">
        <view class="sh" hover-class="touch" aria-role="button" @tap="openOrders('全部')"><view class="st">我的订单</view><view class="smore">全部订单 {{user.orders.length}} ›</view></view>
        <view class="oentries">
          <view v-for="entry in shortcuts" :key="entry.name" class="oentry" hover-class="touch" aria-role="button" @tap="openOrders(entry.name)">
            <view class="order-icon">
              <image class="art" :src="careIcons[entry.icon]" />
              <text v-if="entry.count" class="badge" :class="entry.icon">{{ entry.count > 99 ? '99+' : entry.count }}</text>
            </view>
            <text class="span">{{ entry.name }}</text>
          </view>
        </view>
      </view>
      <view class="sec">
        <view class="sh" hover-class="touch" aria-role="button" @tap="go('benefits/cards',{tab:'mine'})"><view class="st">我的卡券</view><view class="smore">查看全部 ›</view></view>
        <view v-for="card in cards" :key="card.id" class="citem" hover-class="touch" aria-role="button" @tap="go('benefits/cards',{card:card.id})">
          <image class="art" :src="careIcons[card.icon]" />
          <view class="ci"><text class="cin">{{ card.name }}</text><text class="cid">{{ card.balance }}</text></view>
          <image class="ca" :src="careIcons.arrow" />
        </view>
      </view>
      <view class="sec menu">
        <view class="mi family" hover-class="touch" @tap="go('family/index')"><image class="art" :src="careIcons.person" /><text class="mn">常用就诊人</text><text class="mdesc">管理家人就诊信息</text><image class="marrow" :src="careIcons.arrow" /></view>
        <view class="mi saved end" hover-class="touch" @tap="go('ucenter/saved')"><image class="art" :src="careIcons.favorite" /><text class="mn">我的收藏</text><image class="marrow" :src="careIcons.arrow" /></view>
      </view>
    </template>
    <view class="sec menu">
      <view v-if="owner && identity.title" class="mi join" hover-class="touch" @tap="go('join/index')">
        <image class="art" :src="careIcons.shield" /><text class="mn">{{ identity.title }}</text><text class="mbadge">{{ identity.badge }}</text><image class="marrow" :src="careIcons.arrow" />
      </view>
      <view v-if="owner && hasIncome" class="mi income" hover-class="touch" @tap="go('staff/income')"><image class="art" :src="careIcons.pass" /><text class="mn">我的收入</text><image class="marrow" :src="careIcons.arrow" /></view>
      <custom-consultation><view class="mi" hover-class="touch"><image class="art" :src="careIcons.support" /><text class="mn">联系客服</text><image class="marrow" :src="careIcons.arrow" /></view></custom-consultation>
      <navigator class="mi" hover-class="touch" url="/pages/ucenter/organization"><image class="art" :src="careIcons.about" /><text class="mn">关于{{ appName }}</text><image class="marrow" :src="careIcons.arrow" /></navigator>
      <navigator class="mi" hover-class="touch" :class="{ end: !links.length }" url="/pages/ucenter/feedback"><image class="art" :src="careIcons.document" /><text class="mn">意见反馈</text><image class="marrow" :src="careIcons.arrow" /></navigator>
      <custom-page-link v-for="(link,i) in links" :key="link.id" :link="link"><view class="mi" :class="{ end: i === links.length - 1 }" hover-class="touch"><text class="mn">{{ link.name }}</text><image class="marrow" :src="careIcons.arrow" /></view></custom-page-link>
    </view>
    <view v-if="owner" class="sec menu">
      <custom-phone-authorization :key="lab.epoch" label="验证账号手机" :disabled="binding" @authorized="verifyPhone"
        @denied="toast('未授权，原资料已保留')" @failed="toast('未能获取手机号，请重试')">
        <view class="mi phone" hover-class="touch"><image class="art" :src="careIcons.mobile" /><text class="mn">{{binding ? '正在验证…' : mobile ? '更换手机号' : '绑定手机号'}}</text></view>
      </custom-phone-authorization>
      <view class="mi end" hover-class="touch" @tap="go('ucenter/account')"><image class="art" :src="careIcons.settings" /><text class="mn">账号设置</text><image class="marrow" :src="careIcons.arrow" /></view>
    </view>
    <view v-if="owner" class="logout" @tap="$emit('logout')">退出登录</view>
    <picker :range="scenarios" @change="change"><view class="tools">开发预览 · 测试场景与外观</view></picker>
    <custom-panel v-if="rolePanel && allowed" title="切换身份" @close="rolePanel=false">
      <view class="identity-row current-role" aria-disabled="true">
        <image :src="careIcons.person" aria-hidden="true" />
        <text class="bc-grow">用户端</text>
        <image class="tick" :src="careIcons.check" aria-hidden="true" />当前身份
      </view>
      <view class="identity-row tostaff" hover-class="bc-press" aria-role="button" @tap="enterStaff">
        <image :src="careIcons.work" aria-hidden="true" />
        <view class="bc-grow">服务人员<view class="role-state">{{ identity.badge }}</view></view>
        <text class="bc-link">进入工作台</text><image class="arrow" :src="careIcons.arrow" aria-hidden="true" />
      </view>
    </custom-panel>
    <custom-appearance-tab-bar current="/pages/ucenter/index" />
  </view>
</template>

<style scoped>
.sec { margin:12px; background:white; border-radius:15px; padding:12px 14px; box-shadow:0 4px 16px rgba(26,90,71,.05); }
.sh { display:flex; justify-content:space-between; align-items:center; min-height:36px; }
.st { font-size:16px; font-weight:650; }
.ss { font-size:10px; color:#93A69A; margin-top:2px }
.smore { font-size:12px; color:#90672e; }
.uhero { background:linear-gradient(150deg,#1a5a47,#164d3d 45%,#2e8b6e); padding:20px 16px 0; color:white; border-radius:0 0 20px 20px; }
.umain { display:flex; align-items:center }
.umain .av { width:56px; height:56px; flex:none; border:2px solid rgba(255,255,255,.6); }
.umeta { flex:1; margin:0 8px 0 10px; }
.uname { font-size:17px; font-weight:600 }
.usub { font-size:12px; color:#d4ebdf; margin-top:4px; }
.ubadge { font-size:12px; background:rgba(255,229,180,.09); padding:4px 10px; border-radius:15px; color:#ffe3af; border:1px solid rgba(255,229,180,.42); }
.ustats { display:flex; margin-top:16px; padding:12px 0 14px }
.ustat { flex:1; text-align:center }
.ustat .b { font-size:19px; display:block; font-weight:650; margin-bottom:3px; }
.ustat .span { font-size:12px; color:#e4f1e9; }
.udiv { width:1px; height:24px; background:rgba(255,255,255,.15); margin-top:4px }
.oentries { display:flex; margin:10px -5px 0; }
.oentry { flex:1; min-width:0; display:flex; flex-direction:column; align-items:center; color:#405b4b; font-size:12px; padding:9px 0 3px; }
.order-icon { position:relative; width:24px; height:24px; }
.order-icon .art { display:block; width:100%; height:100%; }
.oentry .span { margin-top:6px; }
.badge {
  position:absolute;
  left:100%;
  top:-7px;
  min-width:16px;
  padding:0 4px;
  box-sizing:border-box;
  line-height:16px;
  text-align:center;
  font-size:11px;
  font-weight:600;
  font-variant-numeric:tabular-nums;
  white-space:nowrap;
  color:white;
  background:#197558;
  border-radius:10px;
}
.badge.orderPay { background:#c4531d; }
.badge.orderDone { color:#53645e; background:#e8eeeb; }
.citem { display:flex; align-items:center; padding:10px 0; border-bottom:1px solid #E2EBE5 }
.citem:last-child { border:none }
.citem .art:first-child { width:26px; height:26px }
.citem .ci { flex:1; margin-left:8px; display:flex; flex-direction:column }
.citem .cin { font-size:14px; font-weight:500; }
.citem .cid { font-size:11px; color:#637b6e; margin-top:3px; }
.citem .ca { width:12px; height:12px; opacity:.5 }
.menu { padding:4px 12px }
.mi { display:flex; align-items:center; min-height:49px; border-bottom:1px solid #edf2ef; }
.mi.end { border:none }
.mi .art { width:21px; height:21px; margin-right:9px }
.mn { min-width:0; font-size:14px; color:#233d30; overflow-wrap:anywhere; }
.mbadge { font-size:10px; color:#896028; background:#fff2da; padding:3px 6px; border-radius:5px; margin-left:7px; }
.mdesc { flex:1; text-align:right; font-size:11px; color:#6b8074; margin-left:8px; }

.logout { margin:14px 12px; background:#fff; border-radius:12px; text-align:center; padding:12px; color:#D96B3B; font-size:13px }
.umain:last-child { padding-bottom:20px; }
.umeta { min-width:0; }
.uname { white-space:nowrap; text-overflow:ellipsis; overflow:hidden; }
.ubadge { flex:none; }

.mi .marrow { width:12px; height:12px; opacity:.55; margin:0 0 0 auto; flex:none; }
.ustats { line-height:1.25; }
.tools { text-align:center; font-size:11px; color:#5c7266; padding:15px; }
.touch { opacity:.68; }
.dual { flex-wrap:wrap; row-gap:10px; }
.dual .role-switch { margin-left:auto; }
.dual .umeta { flex-basis:95px; }
.dual .uname { white-space:normal; overflow-wrap:anywhere; display:-webkit-box; -webkit-box-orient:vertical; -webkit-line-clamp:2; }
.role-caption { display:flex; flex-wrap:wrap; align-items:center; gap:2px 7px; margin-top:3px; font-size:12px; color:#e1f1e9; }
.member-link { color:#ffe3af; padding:3px 0; white-space:nowrap; }
.identity-row { display:flex; gap:8px; align-items:center; padding:14px; border-radius:14px; font-size:13px; }
.identity-row image { width:22px; height:22px; flex:none; }
.identity-row .bc-grow { font-size:16px; font-weight:600; }
.current-role { color:#526b5f; background:#f2f6f4; }
.current-role .tick { width:17px; height:17px; }
.tostaff { margin-top:10px; border:1px solid #a6cabc; }
.tostaff .arrow { width:13px; height:13px; }
.role-state { margin-top:3px; color:#536e60; font-size:12px; font-weight:400; }
@media(max-width:350px) {
  .dual .umeta { flex-basis:72px; }
  .role-caption { gap:1px 5px; }
}
</style>
