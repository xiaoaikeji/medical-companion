<script setup>
import { computed } from 'vue'
import { compensationResult } from '@/utils/income.js'
import {
  lab,
  active,
  accountSlot,
  user,
  records,
  advanceTo,
  businessTime,
  changeRole,
  toast,
  synchronizeOrders,
} from '@/store/local.js'
import { demoMode } from '@/store/session.js'
import { cancel, startService, resolve, confirmCompletion } from '@/utils/fulfillment.js'
import { withdraw } from '@/utils/settlement.js'
import { reviewCheckIn, reviewExit, reportAfter, relation } from '@/utils/staff.js'
import { finish } from '@/utils/booking.js'
import { minute } from '@/mock/booking.js'
const props = defineProps({ no: String })
const emit = defineEmits(['updated'])
const record = computed(() => records().find((r) => r.order.no === props.no))
const actions = computed(() => {
  const o = record.value?.order
  const names = ['切到下单测试账号', '资格到期', '恢复资格', '停用接单权限', '资料读取失败']
  if (!o) return names
  if (o.invitation) names.push('本轮邀请到期', '客服撤回邀请')
  if (!o.started) names.push('时钟至预约时刻', '时钟前进10分钟')
  if (o.checkin?.status === '客服核实中') names.push('客服核实到场', '客服退回补充')
  if (o.exit?.status === '待审核') names.push('客服批准退出', '客服驳回退出')
  if (o.arrived && !o.started) names.push('时钟至失联上报时刻')
  if (o.help) names.push('客服已联系，恢复验证', '客服核实协助开始')
  if (o.help?.reason === '联系不上用户') names.push('客服核实失联未履约')
  if (o.status === '服务中') names.push('时钟至服务结束', '时钟前进30分钟', '时钟前进1小时')
  if (o.handover && !o.ended) names.push('客服确认原人员继续履约')
  if (o.completeAt) names.push('模拟满24小时')
  if (o.early) names.push('客服核实部分履约')
  if (o.compensation?.status === '待审核') names.push('客服驳回补偿', '客服核准补偿 30 元')
  return names
})
function run(e) {
  const name = actions.value[e.detail.value]
  if (!demoMode || !active.value || lab.role !== '服务人员' || !name) return
  const p = user.value.application,
    r = record.value,
    o = r?.order,
    now = businessTime()
  if (!p || p.disabled || (props.no && (!r || !relation(r.account, o, p)))) return
  if (name === '切到下单测试账号') return accountSlot(o?.owner || 'demo', false, o?.no)
  if (name === '资料读取失败') lab.fault = name
  if (name === '资格到期') p.until = now - 1
  if (name === '恢复资格') p.until = 0
  if (name === '停用接单权限') {
    p.disabled = true
    return changeRole(false)
  }
  let error
  if (o) {
    if (name === '本轮邀请到期') {
      o.invitation.until = Date.now()
      withdraw(o, o.invitation.id, '已超时')
    }
    if (name === '客服撤回邀请') withdraw(o, o.invitation.id)
    if (name === '时钟至预约时刻') advanceTo(o.start)
    if (name === '时钟前进10分钟') advanceTo(now + 10 * minute)
    if (name === '时钟至失联上报时刻') advanceTo(reportAfter(o))
    if (name === '时钟至服务结束') advanceTo(finish(o))
    if (name === '时钟前进30分钟') advanceTo(now + 30 * minute)
    if (name === '时钟前进1小时') advanceTo(now + 60 * minute)
    if (['客服核实到场', '客服退回补充'].includes(name))
      error = reviewCheckIn(r.account, o, name === '客服核实到场', o.checkin.reportedAt, now)
    if (['客服批准退出', '客服驳回退出'].includes(name)) error = reviewExit(o, name === '客服批准退出')
    if (name === '客服已联系，恢复验证') o.help = null
    if (name === '客服核实协助开始') error = startService(r.account, o, o.version, '', true, now)
    if (name === '客服核实失联未履约' && o.help?.reason === '联系不上用户')
      error = cancel(r.account, o, '失联未履约', true)
    if (name === '客服确认原人员继续履约' && !o.restricted) o.handover = null
    if (name === '模拟满24小时') error = confirmCompletion(o)
    if (name === '客服核实部分履约') resolve(o, '提前中断')
    if (name === '客服驳回补偿') error = compensationResult(user.value, o, 0, '凭证无法核实出发时间')
    if (name === '客服核准补偿 30 元')
      error = compensationResult(user.value, o, 3000, '已核实出发凭证，平台承担')
  }
  synchronizeOrders()
  emit('updated')
  toast(error || name)
}
</script>
<template>
  <picker v-if="demoMode && active && lab.role === '服务人员'" :range="actions" @change="run">
    <view class="staff-lab">开发预览 · 切换测试账号与场景 ›</view>
  </picker>
</template>
<style scoped>
.staff-lab {
  padding: 16px 8px;
  color: #62786e;
  font-size: 12px;
  text-align: center;
}
</style>
