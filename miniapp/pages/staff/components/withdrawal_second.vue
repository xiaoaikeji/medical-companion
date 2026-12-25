<script setup>
import { careIcons } from '@/config/care-icons.js'
import { staffMoney } from '@/utils/staff-display.js'

defineProps({ form: Object, rows: Array, expanded: String, frozen: Number, canApply: Boolean, demo: Boolean })
const emit = defineEmits(['amount', 'all', 'method', 'tail', 'agree', 'submit', 'toggle', 'withdraw',
  'simulate', 'cash', 'records'])
</script>

<template>
  <view class="withdrawal">
    <template v-if="form">
      <view class="tint">
        <view class="row balance">
          <view class="available" :class="{ large: form.free.length > 12 }">可用余额 <text>{{ form.free }}</text></view>
          <view class="more" hover-class="bc-press" aria-role="button" @tap="emit('records')">提现记录 ›</view>
        </view>
        <view class="paper">
          <view class="label">提现金额</view>
          <view class="row input-row">
            <text class="currency">¥</text>
            <input class="amount" :class="{ long: form.amount.length > 10 }" type="digit"
              :value="form.amount" maxlength="18" placeholder="输入金额" placeholder-class="placeholder"
              :cursor-spacing="130" @input="emit('amount', $event.detail.value)" />
            <view class="more all" hover-class="bc-press" aria-role="button" @tap="emit('all')">全部提现</view>
          </view>
          <view class="fine rule">最低 {{ form.min }}　每天最多申请 {{ form.limit }} 次</view>
          <view class="row fee">手续费<text>{{ form.fee }}</text></view>
          <view class="row net">预计到账<text>{{ form.net }}</text></view>
        </view>
      </view>
      <view class="paper methods">
        <view class="label">本人收款方式</view>
        <view v-for="item in form.methods" :key="item" class="row method" aria-role="radio"
          :aria-checked="form.method === item" hover-class="bc-press" @tap="emit('method', item)">
          <image class="icon" :class="{ card: item === '银行卡' }" :src="item === '微信' ? careIcons.payment : careIcons.pass" />
          <view class="grow">{{ item }}
            <view v-if="item === '微信' && form.method === item" class="fine">{{ form.mask }}</view>
          </view>
          <view class="mark" :class="{ checked: form.method === item }" />
        </view>
        <view v-if="form.method === '银行卡' && form.methods.includes(form.method)" class="row bank">
          模拟卡尾号
          <input class="tail" type="number" :value="form.tail" maxlength="4" placeholder="仅填虚构末四位"
            :cursor-spacing="155" @input="emit('tail', $event.detail.value)" />
        </view>
        <view v-if="!form.methods.length" class="fine rule">暂无开放的收款方式</view>
      </view>
      <view class="fine preview">本地预览，仅用虚构资料。提交即冻结全额。</view>
      <view class="bc-bar action">
        <view v-if="form.error" class="error" role="alert">{{ form.error }}</view>
        <view class="agree" hover-class="bc-press" aria-role="checkbox" :aria-checked="form.agreed" @tap="emit('agree')">
          <view class="mark" :class="{ checked: form.agreed }" />我确认收款账户为本人所有
        </view>
        <view class="bc-primary submit" aria-role="button" hover-class="bc-press"
          @tap="form.sent ? emit('records') : emit('submit')">{{ form.sent ? '查看提现记录' : '核对提现' }}</view>
      </view>
    </template>

    <template v-else>
      <view class="empty" v-if="!rows.length">
        <image class="ticket" src="/static/care/order-blank.svg" />
        <view>暂无提现记录</view>
        <view v-if="canApply" class="more" hover-class="bc-press" aria-role="button" @tap="emit('cash')">申请提现 ›</view>
      </view>
      <template v-else>
        <view v-if="rows.length > 1" class="row total">
          <text>共 {{ rows.length }} 笔</text>
          <text v-if="frozen">提现冻结 {{ staffMoney(frozen) }}</text>
        </view>
        <view v-for="item in rows" :key="item.no" class="record">
          <view class="row header" hover-class="bc-press" aria-role="button" @tap="emit('toggle', item.no)">
            <image class="icon" :class="{ card: item.method === '银行卡' }" :src="item.method === '微信' ? careIcons.payment : careIcons.pass" />
            <view class="grow">
              <view class="row line">
                <text class="label">{{ item.method }}提现申请</text>
                <text class="sum">{{ item.amount }}</text>
              </view>
              <view class="row line">
                <text class="fine">{{ item.at }}</text>
                <text class="status" :class="{ process: !item.closed, attention: item.unknown || item.reason }">
                  {{ item.unknown ? '打款中 · 待核实' : item.status }}
                </text>
              </view>
            </view>
            <view class="arrow" :class="{ up: expanded === item.no }" />
          </view>
          <view v-if="expanded === item.no" class="receipt">
            <view v-for="entry in item.details" :key="entry[0]" class="row fact">
              <text>{{ entry[0] }}</text><text>{{ entry[1] }}</text>
            </view>
            <view v-if="item.reason" class="attention">{{ item.reason }}</view>
            <view v-if="item.note" class="note">{{ item.note }}</view>
            <view v-if="item.canCancel" class="withdraw" aria-role="button" hover-class="bc-press"
              @tap="emit('withdraw', item.no)">撤回申请</view>
          </view>
          <picker v-if="demo && item.events.length && expanded === item.no" class="channel"
            :range="item.events" @change="emit('simulate', { no: item.no, event: item.events[+$event.detail.value] })">
            <view class="simulate">开发预览 · 模拟运营处理结果 ›</view>
          </picker>
        </view>
        <view class="fine preview">本地模拟记录，不涉及真实转账。</view>
      </template>
    </template>
  </view>
</template>

<style scoped>
.withdrawal {
  --fine:max(12px,24rpx);
  --edge:28rpx;
  --label:max(15px,30rpx);
  font-variant-numeric:tabular-nums;
  font-size:max(14px,28rpx);
  overflow-wrap:anywhere;
}
.row { display:flex; align-items:center; justify-content:space-between; gap:18rpx; }
.grow { flex:1; min-width:0; }
.fine,.simulate,.status { font-size:var(--fine); color:var(--care-muted); }
.tint { background:linear-gradient(164deg,#ffe6c2,#fff0dd 36%,var(--care-background) 85%); padding-top:12rpx; }
.balance,.paper,.preview { margin:0 24rpx; }
.balance { flex-wrap:wrap; gap:0 16rpx; color:#704023; padding:0 10rpx 12rpx; }
.available { line-height:1.65; }
.available text { margin-left:8rpx; font-size:max(17px,36rpx); font-weight:600; }
.available.large text { display:block; margin:0; }
.more,.simulate,.withdraw { line-height:44px; text-align:center; font-size:max(13px,26rpx); }
.more { color:var(--care-link); margin-left:auto; font-weight:500; flex:none; }
.paper { background:white; border-radius:20rpx; padding:var(--edge); }
.label,.sum,.net,.currency { font-weight:600; font-size:var(--label); }
.input-row { margin-top:14rpx; padding-bottom:10rpx; min-height:56px; border-bottom:1px solid var(--care-border); }
.currency { font-size:46rpx; }
.amount,.tail { flex:1; min-width:0; height:48px; line-height:48px; }
.amount { font-size:58rpx; font-weight:600; }
.amount.long { font-size:34rpx; }
.placeholder { font-size:38rpx; font-weight:400; color:#aaa49f; }
.rule { margin-top:16rpx; }
.fee { margin:30rpx 0 14rpx; }
.net { color:var(--care-link); }
.net text { font-size:38rpx; }
.methods { margin-top:20rpx; padding-bottom:12rpx; }
.methods .label { margin-bottom:12rpx; }
.method { min-height:max(50px,104rpx); padding:15rpx 0; }
.method + .method,.record + .record { border-top:1px solid var(--care-border); }
.icon { width:44rpx; height:44rpx; flex:none; }
.card { filter:hue-rotate(-132deg) saturate(1.28); }
.method .fine { margin-top:5rpx; }
.mark {
  width:18px; height:18px; border:1px solid #bcb7b0; border-radius:50%; flex:none;
  display:flex; align-items:center; justify-content:center;
}
.checked { border-color:var(--care-action); background:var(--care-action); }
.checked::after { content:''; width:4px; height:8px; border:solid white; border-width:0 2px 2px 0; transform:translateY(-1px) rotate(45deg); }
.bank { background:#faf8f5; border-radius:12rpx; padding:0 20rpx; margin-bottom:12rpx; }
.tail { text-align:right; }
.preview { line-height:1.65; margin:20rpx 34rpx 0; }
.action { flex-direction:column; gap:4px; padding:2px 30rpx calc(14px + env(safe-area-inset-bottom)); box-shadow:none; }
.agree { display:flex; align-items:center; justify-content:center; gap:12rpx; width:100%; min-height:44px; font-size:max(13px,26rpx); }
.error { text-align:center; color:#ae4017; font-size:max(13px,26rpx); padding-top:14rpx; }
.submit { width:100%; font-size:var(--label); }
.total { font-size:max(13px,26rpx); padding:22rpx 30rpx; color:#784924; background:linear-gradient(106deg,#fff6e8,#ffeddb); }
.record { background:white; padding:0 30rpx; display:flow-root; }
.header { min-height:72px; padding:26rpx 0; }
.header .icon { align-self:flex-start; }
.line { gap:4rpx 12rpx; flex-wrap:wrap; }
.line + .line { margin-top:10rpx; }
.sum { font-size:max(16px,34rpx); }
.sum,.status { margin-left:auto; }
.process { color:var(--care-link); }
.attention { color:#945313; }
.arrow { width:12rpx; height:12rpx; border:solid #a7a39e; border-width:0 3rpx 3rpx 0; transform:rotate(-45deg); margin-right:4rpx; flex:none; }
.up { transform:rotate(-135deg); }
.receipt { border-radius:14rpx; background:#faf8f5; padding:18rpx 22rpx; margin-bottom:22rpx; font-size:max(13px,26rpx); }
.fact { align-items:baseline; padding:8rpx 0; }
.fact text:first-child { color:var(--care-muted); flex:none; }
.fact text:last-child { text-align:right; }
.note,.receipt .attention { margin-top:10rpx; font-size:var(--fine); line-height:1.6; }
.note { color:#765132; }
.withdraw { color:var(--care-link); margin:12rpx 0 -14rpx; border-top:1px solid #ece6df; }
.simulate { margin-top:-14rpx; font-size:var(--fine); }
.empty { text-align:center; color:var(--care-muted); padding-top:13vh; }
.ticket { width:220rpx; height:230rpx; display:block; margin:0 auto 16rpx; }
</style>
