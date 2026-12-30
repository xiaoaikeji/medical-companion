import { computed, ref, shallowRef, watch } from 'vue'
import { onLoad, onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'
import { asBuyer, currentBuyerRole, isSessionAppCurrent, profile, readProfile, readSessionRole, signedIn, unverifiedRenewals } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { localTime } from '@/utils/format.js'
import { readAppointment } from '@/request/appointments.js'

// 分别展示原单的履约、支付和退款。取消不代表退款，权益结清也不等于现金支付。
const states = {
  coordinating: '待客服协调', pending_payment: '待支付', pending_settlement: '待权益结清',
  pending_confirmation: '待确认', scheduled: '待服务', in_service: '服务中',
  pending_completion: '待用户确认完成', completed: '已完成', cancelled: '已取消',
}
const payments = {
  unpaid: '未支付', paying: '支付中', paid: '已支付', covered: '权益结清',
  closed: '未付关闭', settling: '待权益结清', review: '待核账',
}
const refunds = { none: '无退款', processing: '退款中', partial: '部分退款', full: '全部退款' }
const time = value => localTime(Date.parse(value))

// 请求层已核过非负安全整数，直接按分分隔，避免大额浮点舍入。
function amount(cents) {
  const digits = String(cents).padStart(3, '0')
  return '¥' + digits.slice(0, -2) + (digits.endsWith('00') ? '' : '.' + digits.slice(-2))
}

function summary(row) {
  const payment = row.payment_status
  return {
    trip: {
      title: states[row.status], name: row.service_name,
      expected: row.status === 'coordinating', time: row.scheduled_at && time(row.scheduled_at),
      note: payment === 'review' || payment === 'paying' ? '付款结果核实中，请勿重复付款' : '',
    },
    number: row.number, created: time(row.created_at), completed: row.completed_at && time(row.completed_at),
    payment: payments[payment], due: row.amount_due === null ? '待确定' : amount(row.amount_due),
    paid: row.paid === null ? '待核实' : amount(row.paid),
    refund: refunds[row.refund_status], returned: amount(row.refunded),
  }
}

export function useAppointmentDetail() {
  const receipt = shallowRef(null)
  const blocked = ref('')
  const failed = ref(false)
  const message = computed(() => blocked.value || (failed.value ? '暂时无法读取订单' : '正在读取订单…'))
  const renewal = unverifiedRenewals.value
  let owner = profile.value?.user_no
  let role = currentBuyerRole()
  let number, visible = false, epoch = 0

  function clear() {
    epoch++
    receipt.value = null
    failed.value = false
  }
  function stop(reason) {
    blocked.value = reason
    owner = role = null
    clear()
  }
  function allowed() {
    if (blocked.value) return false
    if (!isSessionAppCurrent()) stop('应用已切换，请重新打开小程序')
    else if (configurationStatus.value === 'disabled') stop('当前入口不可用')
    else if (!signedIn.value) stop('请返回我的页面重新登录')
    else if (renewal !== unverifiedRenewals.value || (owner && owner !== profile.value?.user_no)) stop('登录账号已变化，请重新进入')
    else if (role && configurationStatus.value === 'ready' && currentBuyerRole() !== role) stop('身份已变化，请重新进入')
    return !blocked.value
  }
  function current(ticket) {
    return visible && ticket === epoch && allowed()
  }
  watch([signedIn, () => profile.value?.user_no, configurationStatus, unverifiedRenewals], () => {
    if (allowed() && receipt.value && configurationStatus.value !== 'ready') {
      clear()
      failed.value = true
    }
  }, { flush: 'sync' })
  onLoad((query = {}) => {
    const keys = Object.keys(query || {})
    if (keys.length !== 1 || keys[0] !== 'no' || typeof query.no !== 'string' || !/^\d{12}$/.test(query.no)) {
      return stop('请选择有效的预约订单')
    }
    number = query.no
  })
  onShow(() => {
    visible = true
    return reload()
  })
  onHide(() => { visible = false; clear() })
  onUnload(() => { visible = false; stop('页面已关闭') })

  async function reload() {
    if (!visible || !number || !allowed()) return
    clear()
    const ticket = epoch
    try {
      await checkAppAccess()
      if (!current(ticket)) return
      if (configurationStatus.value !== 'ready') throw Error()
      if (!profile.value?.user_no) await readProfile()
      if (!current(ticket)) return
      owner = profile.value?.user_no
      if (!owner) throw Error()
      const buyer = currentBuyerRole() || await readSessionRole()
      if (!current(ticket)) return
      if (buyer.role !== 'user' || buyer !== currentBuyerRole()) return stop('请以用户身份重新进入')
      role = buyer
      const row = await asBuyer(role, readAppointment, number)
      if (!current(ticket)) return
      receipt.value = summary(row)
    } catch (error) {
      if (!current(ticket)) return
      if (error?.statusCode === 403 || error?.statusCode === 404) return stop('当前订单不可访问')
      failed.value = true
    }
  }
  return { receipt, message, failed, reload }
}
