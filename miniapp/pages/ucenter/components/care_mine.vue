<script setup>
import { computed, ref } from 'vue'
import { appName } from '@/store/app-configuration.js'
import { cards as originals } from '@/mock/orders.js'
import { careIcons } from '@/config/care-icons.js'
import { avatar, nickname as currentName, chooseAvatar, saving, binding, verifyPhone, mobile } from '@/store/account.js'
import { shortcuts, openOrders, owner } from '@/store/orders.js'
import {onShow} from '@dcloudio/uni-app'
import {remaining,passState} from '@/utils/benefits.js'
import { demoMode } from '@/store/session.js'
import { checkpoint,market,refreshBenefits,businessTime,team,go,user,notice,allowed,changeRole,lab,accountSlot,resetPreview,exitPreview,toast } from '@/store/local.js'
import { saveFamily } from '@/utils/family.js'
import { lookupNotice } from '@/utils/arrangements.js'
import { pauseApp } from '@/utils/app-access.js'
import { applyPresentation } from '@/store/appearance.js'

defineEmits(['login','logout','phone','failed'])
defineProps({ phoneLabel: String, links: Array })
const scenarios = ['普通用户','长昵称','审核中','休息中','接单中','人员停用','外观 B','外观 C','应用暂停','模拟账号二','返回账号一','重置样例','切换入驻开关','核验失败','提交失败','登录失败','过期续登','注销检查','账号停用','列表失败','打开上次模拟提醒','补齐至10份档案', ...team.map(w=>'测试账号 · '+w.name),...(demoMode?['保存本轮虚构样例到本机','继续上轮虚构样例','清结测试账号']:[])]
const cards=computed(()=>user.value?.passes?.map(p=>({
 id:p.id,name:p.name,icon:originals.find(x=>x.name===p.name)?.icon||'ticket',balance:passState(p,businessTime())+' · 余'+remaining(p)+'次'
})).sort((a,b)=>Number(a.id==='heart')-Number(b.id==='heart'))||[])
onShow(refreshBenefits)
const level=computed(()=>market.levels[user.value?.level?.rank||0])
const state = ref('普通用户')
const rolePanel=ref(false)
const identity=computed(()=>{
  const a=user.value?.application
  if(allowed.value) return {title:'切换身份',badge:a.rest?'休息中':'接单中',income:true}
  if(a) return {income:!!a.week||!!a.disabled,title:'申请进度',badge:a.disabled?'人员停用':a.bound?a.status:'待绑定'}
  return {title:'服务人员入驻',badge:'招募中'}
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
      <view class="umain" @tap="owner ? go('ucenter/account') : $emit('login')">
        <custom-account-avatar :guest="!owner" :src="owner ? avatar : ''" :disabled="saving" @login="$emit('login')" @choose="chooseAvatar" />
        <view class="umeta">
          <view class="uname">{{ owner ? nickname : '点击登录' }}</view>
          <view class="usub">{{ owner ? '完善资料，享受专属服务' : '登录后查看订单与权益' }}</view>
        </view>
        <view v-if="owner" class="ubadge" @tap.stop="go('benefits/index')">{{level.name}}</view>
      </view>
      <view v-if="owner" class="ustats">
        <view class="ustat" @tap="go('benefits/index',{tab:'coupons'})"><text class="b">{{user.coupons.filter(c=>!c.held&&c.expires>businessTime()).length}}</text><text class="span">优惠券</text></view><view class="udiv" />
        <view class="ustat" @tap="go('benefits/cards',{tab:'mine'})"><text class="b">{{ cards.length }}</text><text class="span">我的卡券</text></view><view class="udiv" />
        <view class="ustat" @tap="go('benefits/index',{tab:'points'})"><text class="b">{{user.points}}</text><text class="span">积分</text></view>
      </view>
    </view>
    <template v-if="owner">
      <view class="sec">
        <view class="sh" aria-role="button" @tap="openOrders('全部')"><view class="st">我的订单</view><view class="smore">全部订单 {{user.orders.length}} ›</view></view>
        <view class="oentries">
          <view v-for="entry in shortcuts" :key="entry.name" class="oentry" hover-class="touch" aria-role="button" @tap="openOrders(entry.name)">
            <view v-if="entry.count" class="badge">{{ entry.count > 99 ? '99+' : entry.count }}</view>
            <image class="art" :src="careIcons[entry.icon]" /><text class="span">{{ entry.name }}</text>
          </view>
        </view>
      </view>
      <view class="sec">
        <view class="sh" aria-role="button" @tap="go('benefits/cards',{tab:'mine'})"><view class="st">我的卡券</view><view class="smore">查看全部 ›</view></view>
        <view v-for="card in cards" :key="card.id" class="citem" hover-class="touch" aria-role="button" @tap="go('benefits/cards',{card:card.id})">
          <image class="art" :src="careIcons[card.icon]" />
          <view class="ci"><text class="cin">{{ card.name }}</text><text class="cid">{{ card.balance }}</text></view>
          <image class="ca" :src="careIcons.arrow" />
        </view>
      </view>
      <view class="sec menu">
        <view class="mi family" hover-class="touch" @tap="go('family/index')"><image class="art" :src="careIcons.person" /><text class="mn">常用就诊人</text><text class="mdesc">管理家人就诊信息</text><image class="marrow" :src="careIcons.arrow" /></view>
        <view class="mi saved end" hover-class="touch" @tap="go('ucenter/saved')"><text class="art bc-star" aria-hidden="true" /><text class="mn">我的收藏</text><image class="marrow" :src="careIcons.arrow" /></view>
      </view>
    </template>
    <view class="sec menu">
      <view v-if="owner && (lab.open || user.application)" class="mi join" @tap="allowed ? rolePanel=true : go('join/index')">
        <image class="art" :src="careIcons.shield" /><text class="mn">{{ identity.title }}</text><text class="mbadge">{{ identity.badge }}</text><image class="marrow" :src="careIcons.arrow" />
      </view>
      <view v-if="owner && identity.income" class="mi income" @tap="go('staff/income')"><image class="art" :src="careIcons.pass" /><text class="mn">我的收入</text></view>
      <custom-consultation><view class="mi" hover-class="touch"><image class="art" :src="careIcons.support" /><text class="mn">联系客服</text><image class="marrow" :src="careIcons.arrow" /></view></custom-consultation>
      <navigator class="mi" url="/pages/ucenter/organization"><image class="art" :src="careIcons.about" /><text class="mn">关于{{ appName }}</text><image class="marrow" :src="careIcons.arrow" /></navigator>
      <navigator class="mi" :class="{ end: !links.length }" url="/pages/ucenter/feedback"><image class="art" :src="careIcons.document" /><text class="mn">意见反馈</text></navigator>
      <custom-page-link v-for="(link,i) in links" :key="link.id" :link="link"><view class="mi" :class="{ end: i === links.length - 1 }" hover-class="touch"><text class="mn">{{ link.name }}</text></view></custom-page-link>
    </view>
    <view v-if="owner" class="sec menu">
      <custom-phone-authorization label="验证账号手机" :disabled="binding" @authorized="verifyPhone"
        @denied="toast('未授权，原资料已保留')" @failed="toast('未能获取手机号，请重试')">
        <view class="mi phone"><image class="art" :src="careIcons.mobile" /><text class="mn">{{binding ? '正在验证…' : mobile ? '更换手机号' : '绑定手机号'}}</text></view>
      </custom-phone-authorization>
      <view class="mi end" hover-class="touch" @tap="go('ucenter/account')"><image class="art" :src="careIcons.settings" /><text class="mn">账号设置</text></view>
    </view>
    <view v-if="owner" class="logout" @tap="$emit('logout')">退出登录</view>
    <picker :range="scenarios" @change="change"><view class="tools">开发预览 · 切换身份样例与外观</view></picker>
    <custom-panel v-if="rolePanel && allowed" title="切换身份" @close="rolePanel=false">
      <view class="bc-row" @tap="rolePanel=false">用户<text class="bc-link">当前身份</text></view>
      <view class="bc-row tostaff" @tap="changeRole(true)">服务人员<text class="bc-link">{{identity.badge}} · 进入工作台 ›</text></view>
    </custom-panel>
    <custom-appearance-tab-bar current="/pages/ucenter/index" />
  </view>
</template>

<style scoped>
.sec { margin:12px; background:white; border-radius:15px; padding:12px 14px; box-shadow:0 4px 16px rgba(26,90,71,.05); }
.sh { display:flex; justify-content:space-between; align-items:center; min-height:30px; }
.st { font-size:16px; font-weight:650; }
.ss { font-size:10px; color:#93A69A; margin-top:2px }
.smore { font-size:12px; color:#90672e; }
.uhero { background:linear-gradient(150deg,#1a5a47,#164d3d 45%,#2e8b6e); padding:20px 16px 0; color:white; border-radius:0 0 20px 20px; }
.umain { display:flex; align-items:center }
.umain .av { width:56px; height:56px; flex:none; border:2px solid rgba(255,255,255,.6); }
.umeta { flex:1; margin-left:12px }
.uname { font-size:17px; font-weight:600 }
.usub { font-size:12px; color:#d4ebdf; margin-top:4px; }
.ubadge { font-size:11px; background:rgba(255,229,180,.09); padding:4px 10px; border-radius:15px; color:#ffe3af; border:1px solid rgba(255,229,180,.42); }
.ustats { display:flex; margin-top:16px; padding:12px 0 14px }
.ustat { flex:1; text-align:center }
.ustat .b { font-size:19px; display:block; font-weight:650; margin-bottom:3px; }
.ustat .span { font-size:12px; color:#e4f1e9; }
.udiv { width:1px; height:24px; background:rgba(255,255,255,.15); margin-top:4px }
.oentries { display:flex; margin-top:12px }
.oentry { flex:1; display:flex; flex-direction:column; align-items:center; color:#405b4b; font-size:12px; position:relative; padding:3px 0; }
.oentry .art { width:27px; height:27px }
.oentry .span { margin-top:5px }
.badge { position:absolute; top:0; right:12%; min-width:16px; height:16px; line-height:16px; text-align:center; font-size:10px; font-weight:600; color:#fff; background:#d96132; border-radius:8px; padding:0 4px; }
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
.mi .bc-star { color:#2e8b6e; font-size:20px; text-align:center; }
.mn { font-size:14px; color:#233d30; }
.mbadge { font-size:10px; color:#896028; background:#fff2da; padding:3px 6px; border-radius:5px; margin-left:7px; }
.mdesc { flex:1; text-align:right; font-size:11px; color:#6b8074; margin-left:8px; }

.logout { margin:14px 12px; background:#fff; border-radius:12px; text-align:center; padding:12px; color:#D96B3B; font-size:13px }
.umain:last-child { padding-bottom:20px; }
.umeta { min-width:0; }
.uname { white-space:nowrap; text-overflow:ellipsis; overflow:hidden; }
.ubadge { flex:none; }

.mi .marrow { width:12px; height:12px; opacity:.55; margin:0 0 0 auto; padding-left:6px; }
.ustats { line-height:1.25; }
.tools { text-align:center; font-size:11px; color:#5c7266; padding:15px; }
.touch { opacity:.68; }
</style>
