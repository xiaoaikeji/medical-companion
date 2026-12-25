import { computed, ref, watch } from 'vue'
import { onShow, onHide, onLoad, onUnload } from '@dcloudio/uni-app'
import {
  active,
  allowed,
  user,
  lab,
  team,
  go,
  records,
  synchronizeOrders,
  businessTime,
  changeRole,
  toast,
  consume,
} from './local.js'
import { fieldsFor, staffAction, staffView } from '../utils/staff.js'
import { secondAppearance } from './appearance.js'
import { checkSlot } from '../utils/booking.js'
import { qualified } from '../utils/schedule.js'
import { services } from '../mock/services.js'
import { localTime } from '../utils/format.js'

export const nameFor = (id) => services.find((s) => s.id === id)?.name || id
export const shortTime = (t) => localTime(t).slice(11)
export function timerLabel(ms, hours = false) {
  const s = Math.max(0, Math.floor(ms / 1000))
  const pad = (n) => String(n).padStart(2, '0')
  return (hours ? pad(Math.floor(s / 3600)) + ':' : '') + pad(Math.floor(s / 60) % 60) + ':' + pad(s % 60)
}
export function openOrder(row) {
  const args = { no: row.no, version: row.version }
  if (secondAppearance.value && row.stage === 'invite') args.round = row.round
  go('staff/detail', args)
}

export function receptionNotice(member, time) {
  if (member.until && member.until <= time) return '资格已到期，暂不能接新单'
  return member.rest ? '休息中，恢复接单后可接受有效邀请' : ''
}

// 先按现有关系裁剪资料。邀请可能仍有效，但当前不具备接受条件，仍可进详情拒接。
function readRow({ account, order }, member, at, time) {
  const row = staffView(account, order, member, at)
  if (!secondAppearance.value || row?.stage !== 'invite') return row
  if (!Number.isSafeInteger(row.round) || row.round < 1) return
  if (member.until && member.until <= time) row.warning = receptionNotice(member, time)
  else if (order.cancelReview) row.warning = '取消待核实，暂不能接单'
  else if (!qualified(member, order, row.end, true)) row.warning = '该项目资格需复核，暂不能接单'
  // 原约开始时刻只限制接受。邀请截止仍按本轮真实倒计时处理，未到期可拒接。
  else if (time >= row.start) row.warning = '已到预约开始时间，不能接单，请联系平台核实'
  else if (member.rest) row.warning = receptionNotice(member, time)
  else if (!checkSlot(account, { ...order, requested: member.id }).person)
    row.warning = '排班或接单条件已变，请联系平台核实'
  return row
}

export function useStaff() {
  const epoch = lab.epoch
  const valid = computed(
    () => !!active.value && allowed.value && lab.role === '服务人员' && lab.epoch === epoch,
  )
  const member = computed(
    () => valid.value && team.find((w) => w.user === active.value && w.id === user.value.application.id),
  )
  const at = ref(Date.now()),
    time = ref(businessTime()),
    shown = ref(false)
  let timer
  function tick() {
    if (!valid.value) return
    at.value = Date.now()
    time.value = businessTime()
    synchronizeOrders()
  }
  function hide() {
    shown.value = false
    clearInterval(timer)
  }
  function check() {
    if (!valid.value && lab.epoch === epoch) changeRole(false)
  }
  watch(valid, (current) => {
    if (!current) hide()
    check()
  })
  onShow(() => {
    hide()
    check()
    if (valid.value) {
      shown.value = true
      tick()
      timer = setInterval(tick, 1000)
    }
  })
  onHide(hide)
  onUnload(hide)
  const list = computed(() =>
    member.value
      ? records()
          .map(entry => readRow(entry, member.value, at.value, time.value))
          .filter(Boolean)
      : [],
  )
  function toggleRest() {
    if (!member.value) return
    member.value.rest = !member.value.rest
    toast(member.value.rest ? '已暂停接新单，原安排保留' : '已恢复接单')
  }
  return { member, at, time, shown, tick, list, toggleRest }
}

export function useStaffOrder() {
  const session = useStaff()
  const { member, at, tick, shown } = session
  const no = ref(''),
    version = ref(0),
    round = ref(0),
    showFields = ref(false),
    emergency = ref(false),
    message = ref('')
  onLoad((q) => {
    no.value = q.no
    version.value = Number(q.version)
    round.value = Number(q.round ?? 0)
  })
  const record = computed(
    () => member.value && records().find((r) => r.order.no === no.value && r.order.version === version.value),
  )
  const row = computed(() => {
    if (!record.value) return
    const current = readRow(record.value, member.value, at.value, session.time.value)
    // 接单不递增订单版本。旧邀请链接不能成为已接订单入口，也不能指向新一轮。
    if (secondAppearance.value && current && current.round !== round.value) return
    return current
  })
  function act(action, data = {}) {
    if (!shown.value) return false
    // 接受前重读本轮、真实截止时间和业务时钟，覆盖两次倒计时刷新之间的变化。
    if (secondAppearance.value && action === '接受') {
      tick()
      const invitation = row.value
      if (invitation?.stage !== 'invite' || invitation.warning) {
        toast(invitation?.warning || '邀请已失效，请查看最新安排')
        return false
      }
    }
    const r = record.value
    if (!r || !row.value) return false
    const error = staffAction(r.account, r.order, member.value, row.value, action, data, businessTime())
    if (!error && action === '接受') round.value = 0
    message.value = error || ''
    if (error) toast(error)
    tick()
    return !error
  }
  let stopChecking
  function closeFields() {
    stopChecking?.()
    stopChecking = undefined
    showFields.value = false
    emergency.value = false
  }
  function reveal(urgent = false) {
    if (secondAppearance.value && urgent && (!fields.value.length || !row.value?.urgent || emergency.value)) return
    closeFields()
    if (act('查看资料', { emergency: urgent, failed: consume('资料读取失败') })) {
      emergency.value = urgent
      showFields.value = true
      // 每次查看对应一次留痕。先结束本次监听再收起，旧权限不能干扰下一次查看。
      if (secondAppearance.value) {
        stopChecking = watch(fields, (current, previous) => {
          if (current.length !== previous.length ||
            current.some(([key, value], i) => key !== previous[i][0] || value !== previous[i][1])) closeFields()
        }, { flush: 'sync' })
      }
    }
  }
  const fields = computed(() =>
    shown.value && showFields.value && row.value
      ? fieldsFor(record.value.account, record.value.order, member.value, emergency.value)
      : [],
  )
  watch(row, (value, previous) => {
    if (!value || value.stage !== 'active' || value.restricted) closeFields()
    if (previous && !value && shown.value) uni.pageScrollTo({ scrollTop: 0, duration: 0 })
  })
  onHide(closeFields)
  onUnload(closeFields)
  function open(page, replace = false) {
    if (row.value) go('staff/' + page, { no: no.value, version: version.value }, replace)
  }
  return { ...session, row, open, act, reveal, closeFields, fields, message }
}
