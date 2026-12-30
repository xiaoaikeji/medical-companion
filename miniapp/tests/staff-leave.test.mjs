import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { switchable } from '../utils/family.js'
import { services } from '../mock/services.js'
import { now } from '../mock/booking.js'
import { day, minute, localTime } from '../utils/format.js'
import { createTeam, dateKey, toMs, impacts, applyLeave, onLeave, workEnd, qualified } from '../utils/schedule.js'
import { decideLeave, fieldsFor, staffAction, staffView } from '../utils/staff.js'
import { checkSlot } from '../utils/booking.js'

const read = (file) => readFileSync(new URL('../' + file, import.meta.url), 'utf8')
const stripModule = (file) =>
  read(file)
    .replace(/^import [\s\S]*? from '[^']+'\s*$/gm, '')
    .replace(/^export /gm, '')

function makeOrder(overrides = {}) {
  const start = overrides.start ?? now + 2 * 60 * minute
  const minutes = overrides.minutes ?? 120
  return {
    no: overrides.no ?? 'PZ' + Math.floor(Math.random() * 100000),
    version: overrides.version ?? 1,
    name: overrides.name ?? '半天就医陪诊',
    item: overrides.item ?? { id: 'halfday', name: '半天就医陪诊', minutes },
    time: overrides.time ?? localTime(start).slice(5),
    start,
    started: overrides.started ?? 0,
    ended: overrides.ended ?? 0,
    status: overrides.status ?? '待服务',
    hold: overrides.hold ?? 'chen',
    assigned: overrides.assigned ?? '',
    invitation: overrides.invitation ?? null,
    patient: overrides.patient ?? '王秘密',
    contact: overrides.contact ?? '张机密',
    phone: overrides.phone ?? '13800009999',
    emergency: overrides.emergency ?? '李紧急',
    emergencyPhone: overrides.emergencyPhone ?? '13900008888',
    location: overrides.location ?? '某私密门牌号 101',
    documents: overrides.documents ?? { identity: '310101199001010000' },
    grants: overrides.grants ?? {},
    code: overrides.code ?? '884422',
    ...overrides,
  }
}

function mountLeave(options = {}) {
  const {
    second = true,
    demo = true,
    workerId = 'chen',
    query = {},
    orders = [],
    customize,
  } = options

  const syncSet = new Set()
  const listeners = new Set()
  const ref = (initial) => {
    let val = initial
    return {
      get value() {
        return val
      },
      set value(next) {
        if (val === next) return
        val = next
        syncSet.forEach((fn) => fn())
      },
    }
  }
  const computed = (fn) => ({
    get value() {
      return fn()
    },
  })
  const watch = (source, cb, opts) => {
    const readSource = () => {
      const value = typeof source === 'function' ? source() : source.value
      return Array.isArray(value) ? [...value] : value
    }
    let prev = readSource()
    const check = () => {
      const curr = readSource()
      const changed = Array.isArray(curr)
        ? curr.length !== prev.length || curr.some((v, i) => v !== prev[i])
        : curr !== prev
      if (changed) {
        const old = prev
        prev = curr
        cb(curr, old)
      }
    }
    listeners.add(check)
    if (opts?.flush === 'sync') syncSet.add(check)
    return () => {
      listeners.delete(check)
      syncSet.delete(check)
    }
  }
  const flush = () => listeners.forEach((fn) => fn())

  const team = createTeam()
  const p = team.find((w) => w.id === workerId)
  if (customize) customize(p, team)

  const recordList = orders.map((order) => ({ account: { id: 'demo' }, order }))
  const active = ref(p.user)
  const user = ref({ id: p.user, application: p })
  const lab = { epoch: 1, role: '服务人员' }
  const clock = ref(now)
  const secondAppearance = ref(second)
  const notices = []
  const calls = []
  const loadHooks = []
  const showHooks = []
  const hideHooks = []
  const unloadHooks = []

  const storeSource = stripModule('store/staff.js')
  const pageSource = read('pages/staff/leave.vue')
    .replace(/^[ \t]*\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*\/\/ #endif.*$/gm, '')
    .split('</script>')[0]
    .replace('<script setup>', '')
    .replace(/^import [\s\S]*? from '[^']+'\s*$/gm, '')

  const context = {
    ref,
    computed,
    watch,
    onLoad: (fn) => loadHooks.push(fn),
    onShow: (fn) => showHooks.push(fn),
    onHide: (fn) => hideHooks.push(fn),
    onUnload: (fn) => unloadHooks.push(fn),
    lab,
    active,
    user,
    allowed: computed(() => switchable(user.value?.application, user.value)),
    team,
    services,
    staffView,
    staffAction,
    fieldsFor,
    qualified,
    checkSlot,
    nameFor: (id) => services.find((s) => s.id === id)?.name || id,
    dateKey,
    toMs,
    impacts,
    applyLeave,
    onLeave,
    workEnd,
    decideLeave,
    localTime,
    secondAppearance,
    demoMode: demo,
    records: () => recordList,
    businessTime: () => clock.value,
    synchronizeOrders: () => {},
    consume: () => false,
    go: (...args) => calls.push(['go', ...args]),
    back: () => calls.push(['back']),
    toast: (text) => notices.push(text),
    changeRole: (v) => calls.push(['role', v]),
    uni: { pageScrollTo: () => {} },
    setInterval: () => 1,
    clearInterval: () => {},
  }

  const vm = runInNewContext(
    storeSource +
      '\n' +
      pageSource +
      '\n;({ p, time, shown, dates, times, reason, message, start, end, overlap, send, revoke, decide, choices, bStartDate, bStartTime, bEndDate, bEndTime, bReason, bFormError, bErrorField, submitting, revoking, confirmModal, revokeModal, bRangeError, bPreview, bOverview, bForm, bLeaves, previewActions, previewActionLabels, onChangeDate, onChangeTime, onInputReason, openSubmit, closeConfirm, confirmSubmit, openRevoke, closeRevoke, confirmRevoke, previewDecide, onConfirmTap, onRevokeConfirmTap })',
    context,
  )

  loadHooks.forEach((fn) => fn(query))
  showHooks.forEach((fn) => fn())
  flush()

  return {
    vm,
    p,
    team,
    recordList,
    lab,
    active,
    user,
    clock,
    secondAppearance,
    notices,
    calls,
    flush,
    hide: () => {
      hideHooks.forEach((fn) => fn())
      flush()
    },
    show: () => {
      showHooks.forEach((fn) => fn())
      flush()
    },
    unload: () => {
      unloadHooks.forEach((fn) => fn())
      flush()
    },
  }
}

test('B D08 · 组件边界、隐私白名单与外观 A 模板完整保留', () => {
  const comp = read('pages/staff/components/leave_second.vue')
  const page = read('pages/staff/leave.vue')
  assert.doesNotMatch(
    comp,
    /@\/(store|mock|request)\/|uni\.(request|navigateTo|redirectTo|switchTab|reLaunch)\b/,
  )
  assert.match(comp, /defineProps\(/)
  assert.match(comp, /defineEmits\(/)
  assert.doesNotMatch(comp, /patient|contact|emergency|documents|grants|模拟客服\b(?<!处理待协调项)/)
  assert.match(page, /secondAppearance/)
  assert.match(page, /v-else-if="p" class="care-page bc care-work"/)
  assert.match(page, /revoke-note/)
  assert.match(comp, /开发预览 · 仅静态演示（非本人自批）/)
})

test('B D08 · onLoad 传 date 初始化、非法参数回退与跨天计算', () => {
  const target = now + 2 * day
  const ctx = mountLeave({ query: { date: String(target) } })
  assert.equal(ctx.vm.bStartDate.value, dateKey(target))
  assert.equal(ctx.vm.bEndDate.value, dateKey(target))
  assert.equal(ctx.vm.dates.value[0], dateKey(target))

  // 跨 1 天
  ctx.vm.onChangeTime({ index: 0, value: '22:00' })
  ctx.vm.onChangeDate({ index: 1, value: dateKey(target + day) })
  ctx.vm.onChangeTime({ index: 1, value: '08:00' })
  assert.equal(ctx.vm.bForm.value.crossDay, true)
  assert.equal(ctx.vm.bForm.value.crossDayBadge, '次日')
  assert.match(ctx.vm.bForm.value.durationText, /^跨至次日 · 共 10 小时/)

  // 开始日期推后到晚于结束日期时自动对齐结束日期
  ctx.vm.onChangeDate({ index: 0, value: dateKey(target + 3 * day) })
  assert.equal(ctx.vm.bEndDate.value, dateKey(target + 3 * day))
  assert.equal(ctx.vm.bForm.value.crossDay, false)

  // 非法/缺失参数回退到当前业务日期
  const fallbackCtx = mountLeave({ query: { date: 'not-a-date' } })
  assert.equal(fallbackCtx.vm.bStartDate.value, dateKey(now))
})

test('B D08 · 拦截缺时间、开始≥结束、已过期、重叠请假和空白原因，且保留有效输入', () => {
  const existingStart = now + 4 * day
  const existingEnd = existingStart + 4 * 60 * minute
  const ctx = mountLeave({
    customize: (p) => {
      p.leaves.push({
        no: 'L90',
        start: existingStart,
        end: existingEnd,
        reason: '已有预约事项',
        cases: [],
        status: '已批准',
      })
      p.leave = [[now + 6 * day, now + 6 * day + 2 * 60 * minute]]
    },
  })

  // 缺时间
  ctx.vm.onInputReason('家里有急事')
  ctx.vm.openSubmit()
  assert.equal(ctx.vm.confirmModal.value, null)
  assert.equal(ctx.vm.bReason.value, '家里有急事')
  assert.equal(ctx.vm.bFormError.value, '请选择完整的开始和结束时间')

  // 开始 >= 结束
  ctx.vm.onChangeDate({ index: 0, value: dateKey(now + day) })
  ctx.vm.onChangeDate({ index: 1, value: dateKey(now + day) })
  ctx.vm.onChangeTime({ index: 0, value: '15:00' })
  ctx.vm.onChangeTime({ index: 1, value: '15:00' })
  assert.equal(ctx.vm.bRangeError.value, '结束时间须晚于开始时间')
  ctx.vm.openSubmit()
  assert.equal(ctx.vm.confirmModal.value, null)
  assert.equal(ctx.vm.bReason.value, '家里有急事')

  // 已过期
  ctx.vm.onChangeDate({ index: 0, value: dateKey(now - day) })
  ctx.vm.onChangeDate({ index: 1, value: dateKey(now - day) })
  ctx.vm.onChangeTime({ index: 0, value: '09:00' })
  ctx.vm.onChangeTime({ index: 1, value: '11:00' })
  assert.equal(ctx.vm.bRangeError.value, '请假结束时间已过，请重新选择')

  // 与 p.leaves 重叠
  ctx.vm.onChangeDate({ index: 0, value: dateKey(existingStart) })
  ctx.vm.onChangeDate({ index: 1, value: dateKey(existingEnd) })
  ctx.vm.onChangeTime({ index: 0, value: localTime(existingStart).slice(11) })
  ctx.vm.onChangeTime({ index: 1, value: localTime(existingEnd + 30 * minute).slice(11) })
  assert.equal(ctx.vm.bRangeError.value, '该时段已有请假记录，请调整起止时间')

  // 与 p.leave 重叠
  const legacyStart = now + 6 * day
  ctx.vm.onChangeDate({ index: 0, value: dateKey(legacyStart) })
  ctx.vm.onChangeDate({ index: 1, value: dateKey(legacyStart) })
  ctx.vm.onChangeTime({ index: 0, value: localTime(legacyStart).slice(11) })
  ctx.vm.onChangeTime({ index: 1, value: localTime(legacyStart + 60 * minute).slice(11) })
  assert.equal(ctx.vm.bRangeError.value, '该时段已有请假记录，请调整起止时间')

  // 空白/纯空格原因
  ctx.vm.onChangeDate({ index: 0, value: dateKey(now + 2 * day) })
  ctx.vm.onChangeDate({ index: 1, value: dateKey(now + 2 * day) })
  ctx.vm.onChangeTime({ index: 0, value: '09:00' })
  ctx.vm.onChangeTime({ index: 1, value: '12:00' })
  ctx.vm.onInputReason('   ')
  ctx.vm.openSubmit()
  assert.equal(ctx.vm.confirmModal.value, null)
  assert.equal(ctx.vm.bErrorField.value, 'reason')
  assert.equal(ctx.vm.bFormError.value, '请填写请假原因')
  assert.equal(ctx.vm.bStartTime.value, '09:00')
  assert.equal(ctx.vm.bEndTime.value, '12:00')
})

test('B D08 · 四类重叠预约分别分类展示，且不泄漏隐私或付款占位单号', () => {
  const base = toMs(dateKey(now + day), '09:00')
  const invite = makeOrder({
    no: 'PZ-INV',
    start: base,
    status: '待确认',
    assigned: '',
    invitation: { id: 1, staff: 'chen', until: Date.now() + 30 * 60_000 },
  })
  const assigned = makeOrder({
    no: 'PZ-ASG',
    start: base + 60 * minute,
    status: '待服务',
    assigned: 'chen',
  })
  const started = makeOrder({
    no: 'PZ-RUN',
    start: base + 120 * minute,
    started: base + 120 * minute,
    status: '服务中',
    assigned: 'chen',
  })
  const payHold = makeOrder({
    no: 'PZ-HOLD-SECRET',
    name: '绝密项目名称',
    start: base + 180 * minute,
    status: '待付款',
    assigned: '',
    invitation: null,
  })
  const ctx = mountLeave({ orders: [invite, assigned, started, payHold] })
  ctx.vm.onChangeDate({ index: 0, value: dateKey(base) })
  ctx.vm.onChangeDate({ index: 1, value: dateKey(base) })
  ctx.vm.onChangeTime({ index: 0, value: '08:00' })
  ctx.vm.onChangeTime({ index: 1, value: '16:00' })

  const pv = ctx.vm.bPreview.value
  assert.equal(pv.visible, true)
  assert.equal(pv.total, 4)
  assert.deepEqual(
    JSON.parse(JSON.stringify(pv.counts.map((c) => [c.key, c.count]))),
    [
      ['invite', 1],
      ['assigned', 1],
      ['in_service', 1],
      ['payment_hold', 1],
    ],
  )
  const serialized = JSON.stringify(pv)
  assert.doesNotMatch(serialized, /王秘密|张机密|13800009999|李紧急|13900008888|某私密门牌号|310101199001010000|884422/)
  assert.doesNotMatch(serialized, /PZ-HOLD-SECRET|绝密项目名称/)
  const holdItem = pv.items.find((x) => x.category === 'payment_hold')
  assert.equal(holdItem.kindLabel, '付款占位复核')
  assert.equal(holdItem.no, '')
  assert.equal(holdItem.serviceName, '')
})

test('B D08 · 两笔付款占位的展示键互异，确认、处理进度和撤销均不传原单信息', () => {
  const start = toMs(dateKey(now + day), '09:00')
  const holds = ['A', 'B'].map((id) => makeOrder({
    no: 'HOLD_PRIVATE_' + id, name: '占位私有项目' + id, start, status: '待付款',
    item: { id: 'halfday', name: '占位私有项目' + id, minutes: 60 },
  }))
  const assigned = makeOrder({ no: 'VISIBLE', name: '已接陪诊', start, assigned: 'chen' })
  const { vm, p } = mountLeave({ orders: [...holds, assigned] })
  for (const index of [0, 1]) vm.onChangeDate({ index, value: dateKey(start) })
  vm.onChangeTime({ index: 0, value: '08:00' })
  vm.onChangeTime({ index: 1, value: '13:00' })
  vm.onInputReason('临时请假')
  const checkDisplay = (items) => {
    const hidden = items.filter((x) => x.category === 'payment_hold')
    assert.equal(hidden.length, 2)
    assert.ok(hidden.every((x) => x.key && x.timeText && !x.no))
    assert.notEqual(hidden[0].key, hidden[1].key)
    assert.equal(items.find((x) => x.category === 'assigned').no, assigned.no)
    // 只检查组件参数与实际渲染的确认条目。原单号仍用于内部关联和核对签名。
    const display = [vm.bOverview, vm.bForm, vm.bPreview, vm.bLeaves, vm.previewActionLabels].map((x) => x.value)
    assert.doesNotMatch(JSON.stringify([...display, items]), /HOLD_PRIVATE|占位私有项目/)
    return hidden.map((x) => x.key)
  }
  checkDisplay(vm.bPreview.value.items)
  vm.openSubmit()
  checkDisplay(vm.confirmModal.value.items)
  assert.equal(vm.confirmModal.value.items[2].serviceName, assigned.name)
  vm.confirmSubmit(vm.confirmModal.value.id)
  const leave = p.leaves[0]
  assert.equal(leave.cases[0].no, holds[0].no)
  assert.equal(leave.cases[1].no, holds[1].no)
  assert.ok(vm.previewActionLabels.value.some((label) => label.includes('付款待核实')))
  const keys = checkDisplay(vm.bLeaves.value[0].cases)
  vm.openRevoke(leave.no)
  vm.confirmRevoke(vm.revokeModal.value.id)
  assert.equal(leave.status, '已撤销')
  assert.deepEqual(checkDisplay(vm.bLeaves.value[0].cases), keys)
})

test('B D08 · 确认弹层取消保留输入、变化需核对、防重复提交且保留已接单', () => {
  const base = toMs(dateKey(now + day), '09:00')
  const existing = makeOrder({
    no: 'PZ-KEEP',
    start: base + 30 * minute,
    status: '待服务',
    assigned: 'chen',
  })
  const ctx = mountLeave({ orders: [existing] })
  ctx.vm.onChangeDate({ index: 0, value: dateKey(base) })
  ctx.vm.onChangeDate({ index: 1, value: dateKey(base) })
  ctx.vm.onChangeTime({ index: 0, value: '09:00' })
  ctx.vm.onChangeTime({ index: 1, value: '13:00' })
  ctx.vm.onInputReason('家人陪护复诊')

  // 打开弹层后取消，保留所有输入
  ctx.vm.openSubmit()
  assert.equal(ctx.vm.confirmModal.value.total, 1)
  ctx.vm.closeConfirm()
  assert.equal(ctx.vm.confirmModal.value, null)
  assert.equal(ctx.vm.bReason.value, '家人陪护复诊')
  assert.equal(ctx.vm.bStartTime.value, '09:00')

  // 重开后外部新增重叠单 -> 必须拦截并刷新 token 要求核对
  ctx.vm.openSubmit()
  const staleToken = ctx.vm.confirmModal.value.id
  ctx.recordList.push({
    account: { id: 'demo' },
    order: makeOrder({
      no: 'PZ-NEW-INV',
      start: base + 90 * minute,
      status: '待确认',
      assigned: '',
      invitation: { id: 1, staff: 'chen', until: Date.now() + 30 * 60_000 },
    }),
  })
  ctx.vm.confirmSubmit(staleToken)
  assert.equal(ctx.p.leaves.length, 0)
  assert.equal(ctx.vm.confirmModal.value.changed, true)
  assert.equal(ctx.vm.confirmModal.value.total, 2)
  assert.notEqual(ctx.vm.confirmModal.value.id, staleToken)

  // 旧 token 无效
  ctx.vm.confirmSubmit(staleToken)
  assert.equal(ctx.p.leaves.length, 0)

  // 新 token 确认提交，连续点击只提交一次
  const freshToken = ctx.vm.confirmModal.value.id
  ctx.vm.confirmSubmit(freshToken)
  ctx.vm.confirmSubmit(freshToken)
  assert.equal(ctx.p.leaves.length, 1)
  assert.equal(ctx.p.leaves[0].cases.length, 2)
  assert.equal(onLeave(ctx.p, base, base + 60 * minute), true) // 暂停冲突新单
  assert.equal(existing.assigned, 'chen') // 已接订单仍保留
  assert.equal(ctx.vm.bReason.value, '')
  assert.equal(ctx.vm.bStartTime.value, '')
  assert.equal(ctx.vm.bEndTime.value, '')
})

test('B D08 · 撤销请假不恢复已处理改派/撤回，状态不误显已结束且变更需核对', () => {
  const base = toMs(dateKey(now + day), '10:00')
  const o1 = makeOrder({
    no: 'PZ-C1',
    start: base,
    status: '待服务',
    assigned: 'chen',
  })
  const o2 = makeOrder({
    no: 'PZ-C2',
    start: base + 120 * minute,
    status: '待确认',
    assigned: '',
    invitation: { id: 2, staff: 'chen', until: Date.now() + 45 * 60_000 },
  })
  const ctx = mountLeave({ orders: [o1, o2] })
  applyLeave(ctx.p, [o1, o2], base, base + 240 * minute, '突发急事')
  const leave = ctx.p.leaves[0]

  // 先用 demo 模拟客服处理第 1 笔（退出已批准）
  ctx.vm.previewDecide(0)
  assert.equal(o1.assigned, '')
  assert.equal(o1.needsConsent, true)
  assert.equal(leave.cases[0].result, '退出已批准，待用户确认新安排')

  // 打开撤销弹层期间，第 2 笔也被处理 -> 要求重新核对
  ctx.vm.openRevoke(leave.no)
  const oldToken = ctx.vm.revokeModal.value.id
  assert.equal(ctx.vm.revokeModal.value.handledCount, 1)
  assert.equal(ctx.vm.revokeModal.value.pendingCount, 1)
  ctx.vm.previewDecide(0) // 处理剩余的 PZ-C2
  assert.equal(leave.status, '已批准')
  ctx.vm.confirmRevoke(oldToken)
  assert.equal(leave.status, '已批准')
  assert.equal(ctx.vm.revokeModal.value.changed, true)
  assert.equal(ctx.vm.revokeModal.value.handledCount, 2)
  assert.equal(ctx.vm.revokeModal.value.pendingCount, 0)

  // 新 token 撤销
  ctx.vm.confirmRevoke(ctx.vm.revokeModal.value.id)
  assert.equal(leave.status, '已撤销')
  assert.equal(onLeave(ctx.p, base, base + 60 * minute), false) // 释放新单拦截
  assert.equal(o1.assigned, '') // 已处理的退出不回滚
  assert.equal(o1.needsConsent, true)
  assert.equal(o2.invitation, null) // 已撤回的邀请不恢复

  // 过结束时刻后，已撤销/已驳回不误显为「已结束」
  ctx.p.leaves.push({
    no: 'L-REJ',
    start: now - 5 * 60 * minute,
    end: now - 60 * minute,
    reason: '历史驳回',
    cases: [],
    status: '已驳回',
  })
  ctx.clock.value = base + 10 * 60 * minute
  ctx.vm.time.value = ctx.clock.value
  ctx.flush()
  const revokedView = ctx.vm.bLeaves.value.find((x) => x.no === leave.no)
  const rejectedView = ctx.vm.bLeaves.value.find((x) => x.no === 'L-REJ')
  assert.equal(revokedView.statusLabel, '已撤销')
  assert.equal(revokedView.canRevoke, false)
  assert.equal(rejectedView.statusLabel, '已驳回')
  assert.equal(rejectedView.canRevoke, false)
})

test('B D08 · demoMode=false 时不暴露也不允许执行模拟客服操作', () => {
  const base = toMs(dateKey(now + day), '09:00')
  const o = makeOrder({ no: 'PZ-NODE', start: base, status: '待服务', assigned: 'chen' })
  const ctx = mountLeave({ demo: false, orders: [o] })
  applyLeave(ctx.p, [o], base, base + 120 * minute, '私事')
  assert.equal(ctx.vm.previewActions.value.length, 0)
  assert.equal(ctx.vm.previewActionLabels.value.length, 0)
  ctx.vm.previewDecide(0)
  assert.equal(ctx.p.leaves[0].status, '待处理')
  assert.equal(o.assigned, 'chen')
})

test('B D08 · 切身份、停用、解绑、换账号、切外观与 onHide 的弹层及草稿隔离', () => {
  const base = toMs(dateKey(now + day), '09:00')
  const ctx = mountLeave()
  ctx.vm.onChangeDate({ index: 0, value: dateKey(base) })
  ctx.vm.onChangeDate({ index: 1, value: dateKey(base) })
  ctx.vm.onChangeTime({ index: 0, value: '09:00' })
  ctx.vm.onChangeTime({ index: 1, value: '12:00' })
  ctx.vm.onInputReason('隐私原因草稿')
  ctx.vm.openSubmit()
  assert.ok(ctx.vm.confirmModal.value)

  // onHide 只关弹层，保留同人草稿
  ctx.hide()
  assert.equal(ctx.vm.confirmModal.value, null)
  assert.equal(ctx.vm.bReason.value, '隐私原因草稿')
  ctx.show()

  // 切外观关闭 B 弹层
  ctx.vm.openSubmit()
  ctx.secondAppearance.value = false
  ctx.flush()
  assert.equal(ctx.vm.confirmModal.value, null)
  ctx.secondAppearance.value = true
  ctx.flush()

  // 停用立即清空弹层和私密原因
  ctx.vm.openSubmit()
  ctx.p.disabled = true
  ctx.flush()
  assert.equal(ctx.vm.confirmModal.value, null)
  assert.equal(ctx.vm.bReason.value, '')
  ctx.p.disabled = false
  ctx.flush()

  // 解绑立即清空
  ctx.vm.onInputReason('再次输入原因')
  ctx.vm.onChangeTime({ index: 0, value: '10:00' })
  ctx.vm.onChangeTime({ index: 1, value: '13:00' })
  ctx.vm.openSubmit()
  ctx.p.bound = false
  ctx.flush()
  assert.equal(ctx.vm.confirmModal.value, null)
  assert.equal(ctx.vm.bReason.value, '')
  ctx.p.bound = true
  ctx.flush()

  // 切身份为「用户」
  ctx.vm.onInputReason('用户端不可见')
  ctx.vm.onChangeTime({ index: 0, value: '10:00' })
  ctx.vm.onChangeTime({ index: 1, value: '13:00' })
  ctx.vm.openSubmit()
  ctx.lab.role = '用户'
  ctx.flush()
  assert.equal(ctx.vm.confirmModal.value, null)
  assert.equal(ctx.vm.bReason.value, '')
  ctx.lab.role = '服务人员'
  ctx.flush()

  // 切换账号/人员
  const other = ctx.team.find((w) => w.id === 'lin')
  ctx.vm.onInputReason('陈老师私密原因')
  ctx.active.value = other.user
  ctx.user.value = { id: other.user, application: other }
  ctx.flush()
  assert.equal(ctx.vm.bReason.value, '')
  assert.equal(ctx.vm.p.value.id, 'lin')
})

test('B D08 · 外观 A 原有 send/revoke/decide 逻辑保持正常', () => {
  const base = toMs(dateKey(now + day), '09:00')
  const o = makeOrder({ no: 'PZ-A1', start: base, status: '待服务', assigned: 'chen' })
  const ctx = mountLeave({ second: false, orders: [o] })
  ctx.vm.dates.value = [dateKey(base), dateKey(base)]
  ctx.vm.times.value = ['09:00', '12:00']
  ctx.vm.reason.value = 'A版请假'
  assert.equal(ctx.vm.overlap.value.length, 1)
  ctx.vm.send()
  assert.equal(ctx.p.leaves.length, 1)
  ctx.vm.decide(ctx.p.leaves[0], ctx.p.leaves[0].cases[0], { detail: { value: 0 } })
  assert.equal(o.assigned, '')
  ctx.vm.revoke(ctx.p.leaves[0])
  assert.equal(ctx.p.leaves[0].status, '已撤销')
  assert.equal(o.assigned, '')
})
