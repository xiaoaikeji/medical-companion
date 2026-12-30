import { computed, ref, shallowRef, watch } from 'vue'
import { onLoad, onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'
import { asBuyer, currentBuyerRole, isSessionAppCurrent, profile, readProfile, readSessionRole, signedIn, unverifiedRenewals } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { localTime } from '@/utils/format.js'
import { readAppointment } from '@/request/appointments.js'
import { readAppointmentMaterials, readAppointmentCompletion } from '@/request/appointment-progress.js'
import { readAppointmentFeedbackStatus } from '@/request/appointment-feedback-status.js'
import { states, payments, refunds, amount } from './display.js'
import { useBuyerActions } from './live-actions.js'

const materials = { none: '无需材料', missing: '待补材料', waiting: '接单后授权', consent: '待逐项授权', ready: '材料已齐' }
const time = value => localTime(Date.parse(value))
const price = cents => '¥' + amount(cents)

function summary(row) {
  const payment = row.payment_status
  return {
    no: row.number, status: states[row.status], name: row.service_name,
    expected: row.status === 'coordinating', time: row.scheduled_at && time(row.scheduled_at),
    note: payment === 'review' || payment === 'paying' ? '付款结果核实中，请勿重复付款' : '',
    created: time(row.created_at), completed: row.completed_at && time(row.completed_at),
    payment: payments[payment], due: row.amount_due === null ? '待确定' : price(row.amount_due),
    paid: row.paid === null ? '待核实' : price(row.paid),
    refund: refunds[row.refund_status], returned: row.refunded > 0 ? price(row.refunded) : null,
  }
}

function canCheckMaterials(row) {
  return ['pending_confirmation', 'scheduled'].includes(row.status) && !row.completed_at &&
    row.amount_due !== null && ['paid', 'covered'].includes(row.payment_status) &&
    row.refund_status === 'none' && row.refunded === 0
}

function checkoutLabel(row) {
  if (row.completed_at || row.refund_status !== 'none' || row.refunded !== 0) return ''
  if (row.status === 'pending_settlement' && row.payment_status === 'settling' && row.amount_due === 0 && row.paid === 0) {
    return '确认权益结清'
  }
  if (row.status !== 'pending_payment' || !(row.amount_due > 0)) return ''
  if (row.payment_status === 'unpaid' && row.paid === 0) return '去付款'
  return ['paying', 'review'].includes(row.payment_status) ? '核对付款结果' : ''
}

export function useAppointmentDetail() {
  const order = shallowRef(null)
  const journey = computed(() => {
    if (!order.value) return null
    const { status, name, expected, time, note } = order.value
    return { title: status, name, expected, time, note }
  })
  const progress = shallowRef([])
  const progressError = ref('')
  const canChange = ref(false)
  const canReview = ref(false)
  const checkout = ref('')
  const canExtend = ref(false)
  let opening = false
  const blocked = ref('')
  const problem = ref('')
  const failed = computed(() => !!problem.value)
  const message = computed(() => blocked.value || problem.value || '正在读取订单…')
  const renewal = unverifiedRenewals.value
  let owner = profile.value?.user_no
  let role = currentBuyerRole()
  let number, visible = false, epoch = 0
  const actions = useBuyerActions({
    ticket: () => epoch, current, reload, stop,
    asBuyer: (action, ...args) => asBuyer(role, action, ...args),
  })

  function clear() {
    epoch++
    opening = false
    canChange.value = false
    canReview.value = false
    checkout.value = ''
    canExtend.value = false
    actions.reset()
    order.value = null
    progress.value = []
    progressError.value = problem.value = ''
  }
  function retry(reason = '暂时无法读取订单') {
    clear()
    problem.value = reason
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
    if (!visible || ticket !== epoch || !allowed()) return false
    if (configurationStatus.value === 'ready') return true
    retry()
    return false
  }
  watch([signedIn, () => profile.value?.user_no, configurationStatus, unverifiedRenewals], () => {
    if (allowed() && order.value && configurationStatus.value !== 'ready') retry()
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
      if (row.number !== number || !Number.isSafeInteger(row.version) || row.version < 0) throw Error()
      canChange.value = canCheckMaterials(row)
      canReview.value = row.status === 'completed' && !!row.completed_at
      checkout.value = checkoutLabel(row)
      canExtend.value = row.status === 'in_service' && !row.completed_at &&
        ['paid', 'covered'].includes(row.payment_status) && row.refund_status === 'none' && row.refunded === 0
      order.value = summary(row)
      actions.read(row, { owner, number, version: row.version })
      await readProgress(row, ticket)
    } catch (error) {
      if (!current(ticket)) return
      if (error?.statusCode === 403 || error?.statusCode === 404) return stop('当前订单不可访问')
      retry()
    }
  }

  async function readProgress(row, ticket) {
    const checklist = canCheckMaterials(row)
    if (!checklist && !['pending_completion', 'completed'].includes(row.status)) return
    let checkingFeedback = false
    try {
      const result = await asBuyer(role, checklist ? readAppointmentMaterials : readAppointmentCompletion, number)
      if (!current(ticket)) return
      // 各接口独立加锁。只有同一原单、同一版本的进度才能和本次金额一起展示。
      if (result.number !== number || result.version !== row.version ||
          (!checklist && (result.state !== row.status || result.completed_at !== row.completed_at))) {
        return retry('订单已变化，请重新加载')
      }
      if (!checklist) actions.completion(result)
      if (checklist) {
        const lines = [{ label: '本单材料', value: materials[result.progress] }]
        if (result.due_at && ['missing', 'consent'].includes(result.progress)) {
          lines.push({ label: '补交截止', value: time(result.due_at) })
        }
        progress.value = lines
        return
      }

      const lines = [{ label: '服务结束', value: time(result.ended_at) }]
      if (result.state === 'pending_completion') {
        lines.push({ label: '自动确认', value: result.paused ? '已暂停' : time(result.due_at) })
      }
      progress.value = lines
      if (result.label === '提前结束，已处理') {
        order.value = { ...order.value, status: result.label }
        return
      }

      // 只验本轮是否提交，反馈正文、照片和已读操作不在详情页读取范围内。
      checkingFeedback = true
      const feedback = await asBuyer(role, readAppointmentFeedbackStatus, { owner, number, version: row.version })
      if (!current(ticket)) return
      progress.value = [...lines, { label: '服务反馈', value: feedback.status === 'submitted' ? '已提交' : '选填，已跳过' }]
    } catch (error) {
      if (!current(ticket)) return
      if (error?.statusCode === 403) return stop('当前订单不可访问')
      if (error?.statusCode === 409) return retry('订单进度待核实，请重新加载')
      // 清单尚未核定、服务中断未提交反馈等情形可返回 404，不据此推断无需材料或已跳过。
      if (error?.statusCode === 404 && (checklist || checkingFeedback)) return
      const section = checkingFeedback ? '反馈状态' : checklist ? '材料进度' : '完成进度'
      progressError.value = section + '暂时无法核实'
    }
  }
  function openSection(section) {
    const ticket = epoch
    if (opening || !order.value || !current(ticket) || actions.view.value.panel || actions.view.value.notice) return
    if (!['after', 'complaint', 'change', 'review', 'pay', 'extra'].includes(section)) return
    if ((section === 'pay' && !checkout.value) || (section === 'extra' && !canExtend.value)) return
    if ((section === 'change' && !canChange.value) || (section === 'review' && !canReview.value)) return
    opening = true
    uni.navigateTo({
      url: (section === 'pay' ? '/pages/booking/pay' : '/pages/orders/' + section) + '?no=' + number,
      fail() {
        if (!current(ticket)) return
        opening = false
        uni.showToast({ title: '暂时无法打开，请稍后重试', icon: 'none' })
      },
    })
  }
  return { order, journey, progress, progressError, message, failed, reload, actions, canChange, canReview, checkout, canExtend, openSection }
}
