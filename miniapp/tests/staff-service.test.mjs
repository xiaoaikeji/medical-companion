import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { localAccount, setDocument, switchable } from '../utils/family.js'
import { services } from '../mock/services.js'
import { now } from '../mock/booking.js'
import { minute, localTime } from '../utils/format.js'
import { submit, quote, finish, checkSlot } from '../utils/booking.js'
import { accept, settle, updateStatus } from '../utils/settlement.js'
import { grant } from '../utils/arrangements.js'
import {
  arrive,
  startService,
  requestExtra,
  approveExtra,
  payExtra,
  confirmCompletion,
  block,
} from '../utils/fulfillment.js'
import {
  staffView,
  staffAction,
  fieldsFor,
  synchronize,
  handoverCandidates,
  coordinateHandover,
} from '../utils/staff.js'
import { staffMoney } from '../utils/staff-display.js'
import { createTeam, qualified } from '../utils/schedule.js'
import { initBenefits } from '../utils/benefits.js'
import { createMarket } from '../mock/benefits.js'

const read = (file) => readFileSync(new URL('../' + file, import.meta.url), 'utf8')
const stripModule = (file) =>
  read(file)
    .replace(/^import [\s\S]*? from '[^']+'\s*$/gm, '')
    .replace(/^export /gm, '')

// 运行真实的 store/staff.js + pages/staff/service.vue 脚本，替换 uni 生命周期、异步选图与导航。
function mountService(options = {}) {
  const {
    second = true,
    itemId = 'halfday',
    extra = 50,
    extraUnitMinutes = 60,
    feedbackRequired = true,
    startOffset = -45 * minute,
    started = true,
    requireIdentity = false,
    grantIdentity = false,
    dayOffset = 0,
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
  const p = team.find((w) => w.id === 'chen')
  const a = initBenefits(localAccount('demo'), createMarket())
  a.team = team
  const baseItem = services.find((s) => s.id === itemId)
  const item = { ...baseItem, extra, extraUnitMinutes, feedbackRequired }
  // 基准预约时间设为当天 12:00（北京时间，满足 lead=120 分钟且 12:00+4h+多段加时仍在 08:00–20:00 内）。
  const dayStart = Math.floor((now + 480 * minute) / (1440 * minute)) * (1440 * minute) - 480 * minute
  const start = dayStart + dayOffset * 1440 * minute + 12 * 60 * minute
  const draft = {
    item,
    price: item.price * 100,
    days: 7,
    region: '上海',
    district: '浦东新区',
    patientId: 'p1',
    key: 'svc-test',
    start,
    contact: '家属',
    phone: '10000000000',
    campus: '东',
    location: '市第一人民医院 · 东院区',
    requested: p.id,
    ...(itemId === 'surgery' ? { emergency: '应急家属', emergencyPhone: '10000000001' } : {}),
  }
  const qResult = quote(a, draft)
  const created = submit(a, draft, qResult)
  assert.ok(created.order, created.error)
  const o = created.order
  settle(a, o)
  assert.equal(accept(a, o, p.id, o.invitation.id, Date.now()), undefined)
  if (requireIdentity) {
    setDocument(a, 'p1', 'identity', 'DEMO-ID-1')
    o.requirements = ['identity']
    if (grantIdentity) grant(a, o, 'identity', o.version)
  }
  updateStatus(a, o)

  const currentTime = start - startOffset
  if (started) {
    assert.equal(arrive(a, o, start), undefined)
    o.checkin = {
      staff: p.id,
      note: '门诊大厅',
      photo: '/static/care/checkin-only.png',
      point: { latitude: 31.23, longitude: 121.47 },
      reportedAt: start,
      status: '已签到',
    }
    assert.equal(startService(a, o, o.version, o.code, false, start), undefined)
  }

  const active = ref(p.user)
  const user = ref({ id: p.user, application: p })
  const lab = { epoch: 1, role: '服务人员' }
  const clock = ref(currentTime)
  const secondAppearance = ref(second)
  const calls = []
  const notices = []
  const previews = []
  const showHooks = []
  const hideHooks = []
  const loadHooks = []
  const unloadHooks = []
  const scrolls = []

  let photoHandler = async () => '/static/care/three.png'

  const storeSource = stripModule('store/staff.js')
  const pageSource = read('pages/staff/service.vue')
    .replace(/^[ \t]*\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*\/\/ #endif.*$/gm, '')
    .split('</script>')[0]
    .replace('<script setup>', '')
    .replace(/^import [\s\S]*? from '[^']+'\s*$/gm, '')

  const context = {
    ref,
    computed,
    watch,
    onShow: (fn) => showHooks.push(fn),
    onHide: (fn) => hideHooks.push(fn),
    onLoad: (fn) => loadHooks.push(fn),
    onUnload: (fn) => unloadHooks.push(fn),
    lab,
    active,
    user,
    allowed: computed(() => switchable(p, user.value)),
    team,
    staffView,
    staffAction,
    fieldsFor,
    qualified,
    checkSlot,
    staffMoney,
    localTime,
    minute,
    secondAppearance,
    records: () => [{ account: a, order: o }],
    businessTime: () => clock.value,
    synchronizeOrders: () => synchronize(a, o, Date.now(), clock.value),
    consume: () => false,
    go: (path, args, replace) => calls.push(['go', path, args, replace]),
    back: () => calls.push(['back']),
    toast: (msg) => notices.push(msg),
    changeRole: (v) => calls.push(['role', v]),
    selectPhoto: () => photoHandler(),
    uni: {
      navigateTo: (opts) => calls.push(['navigateTo', opts.url]),
      previewImage: (opts) => previews.push(opts),
      pageScrollTo: (opts) => scrolls.push(opts),
    },
    setInterval: () => 1,
    clearInterval: () => {},
  }

  const vm = runInNewContext(
    storeSource +
      '\n' +
      pageSource +
      '\n;({ r, shown, act, time, fields, reveal, closeFields, message, tick, open, text, images, panel, units, unitsInput, reason, picking, submitting, formError, panelError, isActiveStarted, isHistory, isPreStart, headerTitle, elapsed, canEditFeedback, canViewAuth, canApplyExtra, canRespondExtra, canAbandonExtra, canHandover, canInterrupt, completeBlockReason, canComplete, isEarlyComplete, quickUnitOptions, parsedUnits, extraPreview, feedbackSummary, openReveal, editFeedback, photo, removePhoto, previewPhoto, selectUnits, editUnits, selectReason, editReason, ask, confirm, dismissPanel, goIncome })',
    context,
  )

  loadHooks.forEach((fn) => fn(options.query || { no: o.no, version: o.version }))
  showHooks.forEach((fn) => fn())
  flush()

  return {
    vm,
    a,
    o,
    p,
    team,
    lab,
    active,
    clock,
    secondAppearance,
    calls,
    notices,
    previews,
    scrolls,
    flush,
    setPhoto: (fn) => (photoHandler = fn),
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

test('B D13 · 组件边界与规范：无 store/mock/导航，无明文敏感字段，A/C 保留', () => {
  const comp = read('pages/staff/components/service_second.vue')
  const page = read('pages/staff/service.vue')
  assert.doesNotMatch(
    comp,
    /@\/(store|mock|request)\/|uni\.(request|navigateTo|redirectTo|switchTab|reLaunch|chooseMedia)\b/,
  )
  assert.match(comp, /defineEmits\(/)
  assert.doesNotMatch(comp, /order\.(phone|emergencyPhone|code|documents)/)
  assert.doesNotMatch(comp, /已入账/)
  assert.doesNotMatch(comp, /走安全处理途径/)
  assert.doesNotMatch(comp, /<text v-else class="extra-wait">待下单人确认<\/text>/)
  assert.match(comp, /extraWaitText/)
  assert.match(comp, /未入账/)
  assert.match(comp, /本项目不支持付费加时/)
  assert.match(comp, /签到照单独保留/)
  assert.match(page, /:second="true"/)
  assert.match(page, /secondAppearance/)
  assert.match(page, /class="b-feedback-input"|class="panel-reason"/)
  assert.match(comp, /:cursor-spacing="128"/)
  assert.match(page, /:cursor-spacing="100"/)
  assert.match(page, /:cursor-spacing="110"/)
  // 确保 A/C 原模板完整保留
  assert.match(page, /<!-- 原外观 A\/C 分支逐字保留 -->/)
  assert.match(page, /class="elapsed"/)
  assert.match(page, /class="bc-line extra"/)
})

test('B D13 · 授权资料按需查看、应急电话与 onHide 自动关闭', () => {
  const ctx = mountService({ itemId: 'surgery', startOffset: -20 * minute, dayOffset: 3 })
  ctx.o.emergency = '应急家属'
  ctx.o.emergencyPhone = '10000000001'
  ctx.vm.openReveal()
  assert.ok(ctx.vm.fields.value.some(([k]) => k === '服务对象'))
  assert.ok(!ctx.vm.fields.value.some(([k]) => k === '紧急电话'))
  ctx.vm.reveal(true)
  assert.ok(ctx.vm.fields.value.some(([k]) => k === '紧急电话'))
  ctx.hide()
  assert.equal(ctx.vm.fields.value.length, 0)
})

test('B D13 · 实际开始计时、不支持加时无无效按钮', () => {
  const ctx = mountService({ startOffset: -75 * minute })
  assert.equal(ctx.vm.elapsed.value, '01:15:00')
  assert.equal(ctx.vm.headerTitle.value, '服务进度')

  const noExtra = mountService({ itemId: 'halfday', extra: 0, feedbackRequired: false })
  assert.equal(noExtra.vm.canApplyExtra.value, false)
  noExtra.vm.ask('申请加时')
  assert.equal(noExtra.vm.panel.value, '')
})

test('B D13 · 加时申请、校验、核实中、关单、到账延长与晚到冲突', () => {
  const ctx = mountService({ extra: 50, extraUnitMinutes: 60 })
  const { vm, a, o } = ctx
  const originalEnd = finish(o)

  vm.ask('申请加时')
  assert.equal(vm.panel.value, '申请加时')
  for (const bad of ['0', '-1', '1.5', 'abc', '']) {
    vm.editUnits({ detail: { value: bad } })
    assert.equal(vm.extraPreview.value.valid, false, 'invalid: ' + bad)
    vm.confirm()
    assert.match(vm.panelError.value, /整数份数/)
    assert.equal(o.extra, undefined)
  }

  vm.selectUnits(1)
  assert.equal(vm.extraPreview.value.minutes, 60)
  assert.equal(vm.extraPreview.value.amount, 5000)
  assert.equal(vm.extraPreview.value.projectedEnd, originalEnd + 60 * minute)
  vm.confirm()
  ctx.flush()

  assert.equal(o.extra.status, '待双方确认')
  assert.equal(o.extra.by, '人员')
  assert.equal(finish(o), originalEnd)
  assert.equal(vm.canComplete.value, false)
  assert.equal(vm.canRespondExtra.value, false)
  assert.equal(vm.canAbandonExtra.value, true)

  // 双方同意后进入待补款、核实中、关单 -> 原结束时间均不变
  assert.equal(approveExtra(a, o, '下单人'), undefined)
  vm.tick()
  ctx.flush()
  assert.equal(finish(o), originalEnd)
  assert.equal(vm.canAbandonExtra.value, false)
  assert.equal(payExtra(a, o, '核实中'), undefined)
  assert.equal(finish(o), originalEnd)
  assert.equal(payExtra(a, o, '关单', true), undefined)
  vm.tick()
  ctx.flush()
  assert.equal(finish(o), originalEnd)
  assert.equal(o.segments.at(-1).status, '未付已关闭')

  // 到账冲突不延长，进入款项待客服核实
  assert.equal(requestExtra(a, o, 1, '下单人'), undefined)
  vm.tick()
  ctx.flush()
  assert.equal(vm.canRespondExtra.value, true)
  vm.ask('同意加时')
  assert.equal(vm.panel.value, '同意加时')
  vm.confirm()
  ctx.flush()
  assert.equal(o.extra.status, '待补款')
  assert.equal(finish(o), originalEnd)

  o.scenario = '下一单占用'
  assert.equal(payExtra(a, o, '成功'), undefined)
  o.scenario = ''
  vm.tick()
  ctx.flush()
  assert.equal(finish(o), originalEnd)
  assert.equal(o.segments.at(-1).status, '款项待客服核实')

  // 正常补款成功才延长结束时间
  assert.equal(requestExtra(a, o, 1, '下单人'), undefined)
  assert.equal(approveExtra(a, o, '人员'), undefined)
  assert.equal(payExtra(a, o, '成功'), undefined)
  vm.tick()
  ctx.flush()
  assert.equal(finish(o), originalEnd + 60 * minute)
  assert.equal(o.segments.at(-1).status, '已付待履行')

  // 放弃加时
  assert.equal(requestExtra(a, o, 1, '下单人'), undefined)
  vm.tick()
  ctx.flush()
  vm.ask('放弃加时')
  assert.equal(vm.panel.value, '放弃加时')
  vm.confirm()
  ctx.flush()
  assert.equal(o.extra, null)
})

test('B D13 · 反馈必填/选填、增删图片上限、签到照隔离与选图切前后台保留草稿', async () => {
  const ctx = mountService({ feedbackRequired: true })
  const { vm, o } = ctx

  // 必填为空拦截
  vm.ask('完成')
  assert.equal(vm.panel.value, '')
  assert.match(vm.formError.value, /填写文字反馈或添加至少 1 张/)
  // 签到照不进入反馈图
  assert.equal(vm.images.value.length, 0)
  assert.equal(o.checkin.photo, '/static/care/checkin-only.png')

  // 在途选图期间触发 onHide -> onShow：保留合法反馈草稿与在途选图，仅关弹层与授权资料
  vm.reveal()
  assert.ok(vm.fields.value.length > 0)
  vm.editFeedback({ detail: { value: '陪同完成抽血与B超检查' } })
  let resolvePhoto
  ctx.setPhoto(() => new Promise((res) => (resolvePhoto = res)))
  const pPick = vm.photo()
  // 连点不重复打开选图
  const pPickDup = vm.photo()
  ctx.hide()
  assert.equal(vm.fields.value.length, 0)
  assert.equal(vm.text.value, '陪同完成抽血与B超检查')
  ctx.show()
  resolvePhoto('/static/care/three.png')
  await Promise.all([pPick, pPickDup])
  assert.deepEqual([...vm.images.value], ['/static/care/three.png'])

  // 预览与删图
  vm.previewPhoto(0)
  assert.equal(ctx.previews.length, 1)
  vm.removePhoto(0)
  assert.equal(vm.images.value.length, 0)

  // 上限 6 张
  ctx.setPhoto(async () => '/static/care/three.png')
  for (let i = 0; i < 7; i++) await vm.photo()
  assert.equal(vm.images.value.length, 6)

  // 选填项目允许空反馈提交
  const opt = mountService({ feedbackRequired: false, startOffset: -250 * minute })
  assert.equal(opt.vm.isEarlyComplete.value, false)
  opt.vm.ask('完成')
  assert.equal(opt.vm.panel.value, '完成')
  opt.vm.confirm()
  opt.flush()
  assert.equal(opt.o.status, '待用户确认完成')
})

test('B D13 · 交接、中断、提前结束与正常提交四条路径清晰区分，完成即收权不伪造完单/入账', () => {
  // 1. 申请交接：原因必填，生效前保留原安排，阻断加时与完成，保留中断
  const h = mountService({ feedbackRequired: true })
  h.vm.ask('申请交接')
  h.vm.confirm()
  assert.match(h.vm.panelError.value, /交接原因/)
  h.vm.selectReason('身体不适')
  h.vm.confirm()
  h.flush()
  assert.equal(h.o.handover.status, '待客服交接')
  assert.equal(h.vm.r.value.stage, 'active')
  assert.equal(h.vm.canApplyExtra.value, false)
  assert.equal(h.vm.canComplete.value, false)
  assert.equal(h.vm.canInterrupt.value, true)

  // 2. 中断：停止计时、收权、暂停自动完成
  h.vm.ask('中断')
  h.vm.confirm()
  assert.match(h.vm.panelError.value, /中断原因/)
  h.vm.selectReason('人员突发状况')
  h.vm.confirm()
  h.flush()
  assert.equal(h.o.early, true)
  assert.equal(h.o.completeAt, 0)
  assert.equal(h.vm.r.value.stage, 'history')
  assert.equal(h.vm.fields.value.length, 0)
  assert.deepEqual(fieldsFor(h.a, h.o, h.p), [])

  // 3. 提前结束：仍待下单人确认，非正式完单，立即收权
  const e = mountService({ startOffset: -30 * minute, requireIdentity: true, grantIdentity: true })
  assert.equal(e.vm.isEarlyComplete.value, true)
  e.vm.reveal()
  assert.ok(e.vm.fields.value.length > 0)
  e.vm.editFeedback({ detail: { value: '约定事项已提前完成，用户同意结束' } })
  e.vm.ask('完成')
  e.vm.confirm()
  e.flush()
  assert.equal(e.o.early, false)
  assert.equal(e.o.status, '待用户确认完成')
  assert.ok(e.o.completeAt > 0)
  assert.equal(e.vm.fields.value.length, 0)
  assert.equal(e.vm.text.value, '')
  assert.deepEqual(e.o.grants, {})
  assert.deepEqual(fieldsFor(e.a, e.o, e.p), [])
  assert.equal(e.vm.r.value.stage, 'history')

  // 4. 正常提交 -> 确认完单
  const n = mountService({ startOffset: -260 * minute })
  assert.equal(n.vm.isEarlyComplete.value, false)
  n.vm.editFeedback({ detail: { value: '按约完成全部陪诊' } })
  n.vm.ask('完成')
  n.vm.confirm()
  n.flush()
  assert.equal(n.o.status, '待用户确认完成')
  assert.equal(n.vm.r.value.stage, 'history')
  assert.equal(n.vm.headerTitle.value, '服务记录')
  assert.equal(confirmCompletion(n.o), undefined)
  n.vm.tick()
  n.flush()
  // confirmCompletion 递增 version，旧版本页不再显示该单
  assert.equal(n.vm.r.value, undefined)
  assert.equal(n.o.status, '已完成')
})

test('B D13 · 资格受限立即清空草稿与资料、作废迟到选图，恢复不重现，仅留安全途径', async () => {
  const ctx = mountService({ requireIdentity: true, grantIdentity: true })
  const { vm, o } = ctx
  vm.editFeedback({ detail: { value: '受限前草稿' } })
  let resolvePhoto
  ctx.setPhoto(() => new Promise((res) => (resolvePhoto = res)))
  const pPick = vm.photo()
  vm.reveal()
  vm.ask('申请加时')
  assert.equal(vm.panel.value, '申请加时')

  o.restricted = true
  o.qualificationReview = '资格失效，请停止受限服务，客服协调交接中'
  ctx.flush()
  resolvePhoto('/static/care/three.png')
  await pPick

  assert.equal(vm.text.value, '')
  assert.equal(vm.images.value.length, 0)
  assert.equal(vm.panel.value, '')
  assert.equal(vm.fields.value.length, 0)
  assert.equal(vm.canEditFeedback.value, false)
  assert.equal(vm.canViewAuth.value, false)
  assert.equal(vm.canApplyExtra.value, false)
  assert.equal(vm.canComplete.value, false)
  assert.equal(vm.canHandover.value, true)
  assert.equal(vm.canInterrupt.value, true)

  // 恢复后旧草稿不重现
  o.restricted = false
  o.qualificationReview = ''
  ctx.flush()
  assert.equal(vm.text.value, '')
  assert.equal(vm.images.value.length, 0)

  // 受限态仍可安全申请交接
  o.restricted = true
  o.qualificationReview = '资格失效，请停止受限服务，客服协调交接中'
  ctx.flush()
  vm.ask('申请交接')
  assert.equal(vm.panel.value, '申请交接')
  vm.selectReason('资格受限需交接')
  vm.confirm()
  ctx.flush()
  assert.equal(o.handover.status, '待客服交接')
})

test('B D13 · 改派、交接生效、版本递增、停用、切账号丢弃迟到选图与旧弹层，外观 A 保留', async () => {
  for (const kind of ['改派', '交接生效', '版本递增', '停用权限', '切账号']) {
    const c = mountService()
    c.vm.editFeedback({ detail: { value: '敏感草稿' } })
    let resolvePhoto
    c.setPhoto(() => new Promise((res) => (resolvePhoto = res)))
    const pPick = c.vm.photo()
    c.vm.ask('申请交接')
    if (kind === '改派') c.o.assigned = 'other'
    if (kind === '交接生效') {
      c.o.handover = { status: '待客服交接', reason: '交接', at: c.clock.value }
      const next = handoverCandidates(c.a, c.o, c.clock.value)[0]
      assert.ok(next)
      assert.equal(coordinateHandover(c.a, c.o, next.id, c.o.version, c.clock.value, true), undefined)
    }
    if (kind === '版本递增') c.o.version++
    if (kind === '停用权限') c.p.disabled = true
    if (kind === '切账号') c.lab.epoch++
    c.flush()
    resolvePhoto('/static/care/three.png')
    await pPick
    assert.equal(c.vm.r.value, undefined, kind)
    assert.equal(c.vm.text.value, '', kind)
    assert.equal(c.vm.images.value.length, 0, kind)
    assert.equal(c.vm.panel.value, '', kind)
    assert.equal(c.vm.picking.value, false, kind)
  }

  // 弹层打开后状态变动自动关闭，旧确认不执行
  const stale = mountService()
  stale.vm.ask('完成')
  assert.equal(stale.vm.panel.value, '') // 必填拦截
  stale.vm.editFeedback({ detail: { value: 'ok' } })
  stale.vm.ask('完成')
  assert.equal(stale.vm.panel.value, '完成')
  stale.o.handover = { status: '待客服交接', reason: '突增', at: stale.clock.value }
  stale.flush()
  assert.equal(stale.vm.panel.value, '')
  stale.vm.confirm()
  assert.equal(stale.o.status, '服务中')

  // 外观 A 不触发 B 专属清理逻辑，保留原行为
  const aCtx = mountService({ second: false })
  aCtx.vm.editFeedback({ detail: { value: '外观A保留' } })
  aCtx.o.restricted = true
  aCtx.o.qualificationReview = '资格失效'
  aCtx.flush()
  assert.equal(aCtx.vm.text.value, '外观A保留')
})

test('B D13 · 交接待核实期间禁发起和同意已有加时、旧弹层自动收起、保留安全放弃与原补款', () => {
  // 1. 复现路径：先由下单人发起加时，再申请交接
  const ctx = mountService({ extra: 50, extraUnitMinutes: 60 })
  const { vm, a, o, flush } = ctx
  const originalEnd = finish(o)
  assert.equal(requestExtra(a, o, 1, '下单人'), undefined)
  vm.tick()
  flush()
  assert.equal(vm.canRespondExtra.value, true)

  vm.ask('申请交接')
  vm.selectReason('身体不适')
  vm.confirm()
  flush()
  assert.equal(o.handover.status, '待客服交接')
  assert.equal(vm.canApplyExtra.value, false)
  assert.equal(vm.canRespondExtra.value, false)
  assert.equal(vm.canAbandonExtra.value, true)
  assert.equal(vm.canInterrupt.value, true)

  // 入口阻断同意加时，不进入待补款、不占 reserved、不改原结束时间
  vm.ask('同意加时')
  assert.equal(vm.panel.value, '')
  assert.equal(o.extra.status, '待双方确认')
  assert.ok(!o.reserved)
  assert.equal(finish(o), originalEnd)

  // 2. 弹窗打开后变为待交接：同步自动收起，确认前重查亦不通过
  const stale = mountService({ extra: 50, extraUnitMinutes: 60 })
  assert.equal(requestExtra(stale.a, stale.o, 1, '下单人'), undefined)
  stale.vm.tick()
  stale.flush()
  stale.vm.ask('同意加时')
  assert.equal(stale.vm.panel.value, '同意加时')
  stale.o.handover = { status: '待客服交接', reason: '身体不适', at: stale.clock.value }
  stale.flush()
  assert.equal(stale.vm.panel.value, '')
  stale.vm.confirm()
  assert.equal(stale.o.extra.status, '待双方确认')
  assert.ok(!stale.o.reserved)

  // 3. 交接待核实期间仍可安全放弃未确认提议，且不取消订单或解除交接
  vm.ask('放弃加时')
  assert.equal(vm.panel.value, '放弃加时')
  vm.confirm()
  flush()
  assert.equal(o.extra, null)
  assert.equal(o.handover.status, '待客服交接')
  assert.equal(o.status, '服务中')
  assert.equal(finish(o), originalEnd)

  // 4. 普通同意仍正常；进入待补款后再申请交接，保留原补款与 reserved
  const paid = mountService({ extra: 50, extraUnitMinutes: 60 })
  assert.equal(requestExtra(paid.a, paid.o, 1, '下单人'), undefined)
  paid.vm.tick()
  paid.flush()
  assert.equal(paid.vm.canRespondExtra.value, true)
  paid.vm.ask('同意加时')
  assert.equal(paid.vm.panel.value, '同意加时')
  paid.vm.confirm()
  paid.flush()
  assert.equal(paid.o.extra.status, '待补款')
  assert.equal(paid.o.reserved, 60)

  paid.vm.ask('申请交接')
  paid.vm.selectReason('突发事务')
  paid.vm.confirm()
  paid.flush()
  assert.equal(paid.vm.canRespondExtra.value, false)
  assert.equal(paid.vm.canAbandonExtra.value, false)
  assert.equal(paid.o.extra.status, '待补款')
  assert.equal(paid.o.reserved, 60)

  // 5. 资格受限 + 已有下单人加时：既不可发起也不可同意或放弃，保留原请求及交接/中断入口
  const restricted = mountService({ extra: 50, extraUnitMinutes: 60 })
  assert.equal(requestExtra(restricted.a, restricted.o, 1, '下单人'), undefined)
  restricted.o.restricted = true
  restricted.o.qualificationReview = '资格失效，请停止受限服务，客服协调交接中'
  restricted.flush()
  assert.equal(restricted.vm.canApplyExtra.value, false)
  assert.equal(restricted.vm.canRespondExtra.value, false)
  assert.equal(restricted.vm.canAbandonExtra.value, false)
  assert.equal(restricted.vm.canHandover.value, true)
  assert.equal(restricted.vm.canInterrupt.value, true)
  assert.equal(restricted.o.extra.status, '待双方确认')
})
