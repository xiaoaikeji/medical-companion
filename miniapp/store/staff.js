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
import { services } from '../mock/services.js'
import { localTime } from '../utils/format.js'

export const nameFor = (id) => services.find((s) => s.id === id)?.name || id
export const shortTime = (t) => localTime(t).slice(11)
export function timerLabel(ms, hours = false) {
  const s = Math.max(0, Math.floor(ms / 1000))
  const pad = (n) => String(n).padStart(2, '0')
  return (hours ? pad(Math.floor(s / 3600)) + ':' : '') + pad(Math.floor(s / 60) % 60) + ':' + pad(s % 60)
}
export const openOrder = (row) => go('staff/detail', { no: row.no, version: row.version })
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
          .map(({ account, order }) => staffView(account, order, member.value, at.value))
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
    showFields = ref(false),
    emergency = ref(false),
    message = ref('')
  onLoad((q) => {
    no.value = q.no
    version.value = Number(q.version)
  })
  const record = computed(
    () => member.value && records().find((r) => r.order.no === no.value && r.order.version === version.value),
  )
  const row = computed(
    () => record.value && staffView(record.value.account, record.value.order, member.value, at.value),
  )
  function act(action, data = {}) {
    const r = record.value
    if (!shown.value || !r || !row.value) return false
    const error = staffAction(r.account, r.order, member.value, row.value, action, data, businessTime())
    message.value = error || ''
    if (error) toast(error)
    tick()
    return !error
  }
  function closeFields() {
    showFields.value = emergency.value = false
  }
  function reveal(urgent = false) {
    closeFields()
    if (act('查看资料', { emergency: urgent, failed: consume('资料读取失败') })) {
      emergency.value = urgent
      showFields.value = true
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
  function open(page, replace = false) {
    if (row.value) go('staff/' + page, { no: no.value, version: version.value }, replace)
  }
  return { ...session, row, open, act, reveal, closeFields, fields, message }
}
