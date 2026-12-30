import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { localAccount, switchable } from '../utils/family.js'
import { services } from '../mock/services.js'
import { now } from '../mock/booking.js'
import { minute, day, localTime } from '../utils/format.js'
import { submit, quote, checkSlot } from '../utils/booking.js'
import { accept, settle, updateStatus } from '../utils/settlement.js'
import { startService } from '../utils/fulfillment.js'
import {
  staffView,
  staffAction,
  fieldsFor,
  reviewCheckIn,
  reviewExit,
  reportAfter,
} from '../utils/staff.js'
import { createTeam, qualified } from '../utils/schedule.js'
import { initBenefits } from '../utils/benefits.js'
import { createMarket } from '../mock/benefits.js'

const read = (file) => readFileSync(new URL('../' + file, import.meta.url), 'utf8')
const stripModule = (file) =>
  read(file)
    .replace(/^import [\s\S]*? from '[^']+'\s*$/gm, '')
    .replace(/^export /gm, '')

// 运行真实的 store/staff.js + pages/staff/arrival.vue 脚本，替换 uni 生命周期、异步原生能力与导航。
function mountArrival(options = {}) {
  const { second = true, usePass = false, itemId = 'halfday', startOffset = 120 * minute } = options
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
  const item = { ...services.find((s) => s.id === itemId), feedbackRequired: true }
  const start = now + startOffset
  const draft = {
    item,
    price: item.price * 100,
    days: 7,
    region: '上海',
    district: '浦东新区',
    patientId: 'p1',
    key: 'arr-test',
    start,
    contact: '家属',
    phone: '10000000000',
    campus: '东',
    location: '市第一人民医院 · 东院区',
    requested: p.id,
  }
  let chosenPlan = ''
  if (usePass) {
    const pass = a.passes.find((c) => c.ids.includes(item.id) || c.id === 'heart')
    if (pass) chosenPlan = pass.id
  }
  const qResult = quote(a, { ...draft, plan: chosenPlan })
  const created = submit(a, { ...draft, plan: chosenPlan }, qResult)
  assert.ok(created.order, created.error)
  const o = created.order
  settle(a, o)
  assert.equal(accept(a, o, p.id, o.invitation.id, Date.now()), undefined)
  updateStatus(a, o)

  const active = ref(p.user)
  const user = ref({ id: p.user, application: p })
  const lab = { epoch: 1, role: '服务人员' }
  const clock = ref(start)
  const secondAppearance = ref(second)
  const calls = []
  const notices = []
  const showHooks = []
  const hideHooks = []
  const loadHooks = []
  const unloadHooks = []
  const scrolls = []

  let locationHandler = async () => ({ latitude: 31.23, longitude: 121.47 })
  let photoHandler = async () => '/static/care/three.png'

  const storeSource = stripModule('store/staff.js')
  const pageSource = read('pages/staff/arrival.vue')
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
    localTime,
    secondAppearance,
    records: () => [{ account: a, order: o }],
    businessTime: () => clock.value,
    synchronizeOrders: () => {},
    consume: () => false,
    go: (path, args, replace) => calls.push(['go', path, args, replace]),
    back: () => calls.push(['back']),
    toast: (text) => notices.push(text),
    changeRole: (v) => calls.push(['role', v]),
    selectPhoto: (camOnly) => photoHandler(camOnly),
    uni: {
      getLocation: (opts) => locationHandler(opts),
      pageScrollTo: (opts) => scrolls.push(opts),
    },
    setInterval: () => 1,
    clearInterval: () => {},
  }

  const vm = runInNewContext(
    storeSource +
      '\n' +
      pageSource +
      '\n;({ r, shown, act, time, message, tick, locating, capturing, submitting, point, photo, note, reason, failed, exception, code, codeError, formError, helpPanel, canCheckin, canVerify, contactDisabled, helpDisabled, canReportAbsent, absentReason, locate, camera, clearPhoto, editNote, editReason, selectReason, toggleException, check, start, openService, editCode, clearCode, requestHelp, confirmHelp, dismissHelp, logContact, headerTitle })',
    context,
  )

  const mountQuery = options.query || { no: o.no, version: o.version }
  loadHooks.forEach((fn) => fn(mountQuery))
  showHooks.forEach((fn) => fn())
  flush()

  return {
    vm,
    a,
    o,
    p,
    lab,
    active,
    clock,
    secondAppearance,
    calls,
    notices,
    scrolls,
    flush,
    setLocation: (fn) => (locationHandler = fn),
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

test('B D11 · 组件模板和边界规范：无 store/mock/导航，无明文敏感字段，无“缺少无”', () => {
  const comp = read('pages/staff/components/arrival_second.vue')
  const page = read('pages/staff/arrival.vue')
  assert.doesNotMatch(comp, /@\/(store|mock|request)\/|uni\.(request|navigateTo|redirectTo|switchTab|reLaunch|getLocation|chooseMedia)\b/)
  assert.match(comp, /defineEmits\(/)
  assert.doesNotMatch(comp, /缺少无/)
  assert.doesNotMatch(comp, /暂暂停/)
  assert.doesNotMatch(comp, /还需等约/)
  assert.doesNotMatch(comp, /验证码已通过核验/)
  assert.match(comp, /停止受限服务，配合交接/)
  assert.match(comp, /<text class="step-name">签到<\/text>/)
  assert.match(comp, /<text class="step-name">开工验证<\/text>/)
  assert.doesNotMatch(comp, /<text class="step-name">到场签到<\/text>/)
  assert.match(comp, /\.kind\s*\{[\s\S]*?margin:\s*0;/)
  assert.doesNotMatch(page.slice(0, page.indexOf('<template v-else>')), /已验证开始/)
  assert.doesNotMatch(comp, /order\.code|latitude|longitude|order\.phone|order\.emergency/)
  const inputs = [...comp.matchAll(/<input\b[^>]*>/g)].map((m) => m[0])
  const codeInputs = inputs.filter((tag) => tag.includes('b-code-input'))
  assert.equal(codeInputs.length, 1)
  assert.match(codeInputs[0], /type="number"/)
  assert.match(codeInputs[0], /maxlength="6"/)
  assert.match(comp, /class="b-note-input"[\s\S]*?:cursor-spacing="120"/)
  assert.match(page, /secondAppearance/)
  assert.match(page, /缺少\{\{ missing \|\| '无' \}\}/) // A/C 原模板保留
  assert.doesNotMatch(page.slice(0, page.indexOf('<template v-else>')), /缺少无/)
})

test('B D11 · 正常签到：缺项拦截，定位+拍照+说明后进入待验证且不计服务时长、不核销', async () => {
  const ctx = mountArrival({ usePass: true })
  const { vm, o } = ctx
  assert.equal(vm.canCheckin.value, true)
  assert.equal(vm.headerTitle.value, '到场签到')

  // 无说明拦截
  vm.check()
  assert.match(vm.formError.value, /到场位置|现场情况/)
  assert.ok(!o.arrived)

  // 有说明无定位/照片且未展开异常签到拦截
  vm.editNote({ detail: { value: '东院区门诊大厅一层' } })
  vm.check()
  assert.match(vm.formError.value, /定位.*现场照片/)
  assert.ok(!o.arrived)

  // 单次定位 + 拍照
  await vm.locate()
  assert.ok(vm.point.value)
  assert.equal(vm.failed.value, false)
  await vm.camera()
  assert.equal(vm.photo.value, '/static/care/three.png')

  // 展开异常但两项齐全，提交仍按正常签到（reason 为空），且可清除照片测试
  vm.toggleException()
  vm.selectReason('现场禁拍')
  vm.check()
  ctx.flush()

  assert.ok(o.arrived > 0)
  assert.equal(o.started, undefined)
  assert.equal(o.status, '待服务')
  assert.equal(o.checkin.status, '已签到')
  assert.equal(o.checkin.reason, undefined)
  assert.ok(o.quote.pass)
  assert.equal(o.used, undefined)
  assert.equal(vm.point.value, null)
  assert.equal(vm.photo.value, '')
  assert.equal(vm.note.value, '')
  assert.equal(vm.reason.value, '')
  assert.equal(vm.headerTitle.value, '验证开始')
  assert.equal(ctx.notices.at(-1), '已签到，请验证开始')

  // 不可重复签到
  assert.equal(vm.canCheckin.value, false)
  vm.check()
  assert.equal(o.arrived, ctx.o.arrived)
})

test('B D11 · 定位失败自动展开异常，待核禁验码，退回可重提，核准后迟到按实到算仍须验证', async () => {
  const ctx = mountArrival()
  const { vm, a, o, clock } = ctx
  ctx.setLocation(async () => {
    throw new Error('denied')
  })
  await vm.locate()
  assert.equal(vm.failed.value, true)
  assert.equal(vm.exception.value, true)
  assert.equal(vm.point.value, null)

  vm.editNote({ detail: { value: '门诊北门导诊台旁' } })
  vm.check()
  assert.match(vm.formError.value, /异常原因/)

  vm.selectReason('现场禁拍且定位失败')
  const reportedAt = o.start + 10 * minute
  clock.value = reportedAt
  vm.check()
  ctx.flush()

  assert.equal(o.checkin.status, '客服核实中')
  assert.ok(!o.arrived)
  assert.equal(vm.canCheckin.value, false)
  assert.equal(vm.canVerify.value, false)
  assert.equal(vm.headerTitle.value, '签到核实进度')

  // 待核期间尝试验码被拦截
  vm.editCode({ detail: { value: '123456' } })
  vm.start()
  assert.equal(o.started, undefined)
  assert.equal(ctx.calls.length, 0)

  // 客服退回补充后可重新提交
  assert.equal(reviewCheckIn(a, o, false, 0, reportedAt + 2 * minute), undefined)
  vm.tick()
  ctx.flush()
  assert.equal(vm.canCheckin.value, true)
  assert.equal(o.checkin.status, '需补充')

  vm.toggleException()
  vm.selectReason('定位失败')
  vm.editNote({ detail: { value: '已补充一楼急诊旁标识说明' } })
  vm.check()
  ctx.flush()
  assert.equal(o.checkin.status, '客服核实中')

  // 客服按真实到场时间核准：晚 10 分钟，而非审核通过的晚 20 分钟；且仍须验证开始
  assert.equal(reviewCheckIn(a, o, true, reportedAt, reportedAt + 10 * minute), undefined)
  vm.tick()
  ctx.flush()
  assert.equal(o.late, 10)
  assert.equal(reportAfter(o), reportedAt + 30 * minute)
  assert.equal(o.status, '待服务')
  assert.ok(!o.started)
  assert.equal(vm.canVerify.value, true)
})

test('B D12 · 单个原生输入保留前导零与粘贴，错码不跳页保留可改，验对清空并跳 service 且只核销一次', async () => {
  const ctx = mountArrival({ usePass: true })
  const { vm, o, calls } = ctx
  await vm.locate()
  await vm.camera()
  vm.editNote({ detail: { value: '大厅服务台' } })
  vm.check()
  ctx.flush()

  // 强制构造前导零虚构验证码测试前导零保留
  o.code = '004821'

  // 位数不足不跳页且保留前导零
  vm.editCode({ detail: { value: '0048' } })
  assert.equal(vm.code.value, '0048')
  vm.start()
  assert.equal(vm.codeError.value, '请输入完整的 6 位数字')
  assert.equal(vm.code.value, '0048')
  assert.equal(calls.length, 0)

  // 非数字畸形输入拦截
  vm.editCode({ detail: { value: '00a821' } })
  vm.start()
  assert.equal(vm.codeError.value, '请输入完整的 6 位数字')
  assert.equal(calls.length, 0)

  // 错码（含前导零）不跳页、不清空、不核销
  vm.editCode({ detail: { value: '000000' } })
  vm.start()
  assert.match(vm.codeError.value, /未通过/)
  assert.equal(vm.code.value, '000000')
  assert.equal(vm.message.value, '')
  assert.equal(o.started, undefined)
  assert.equal(o.used, undefined)
  assert.equal(calls.length, 0)

  // 粘贴带首尾空白的前导零正确码：去空白且保留前导零通过，清空输入框并 replace 跳至 staff/service
  vm.editCode({ detail: { value: ' 004821 ' } })
  assert.equal(vm.code.value, '004821')
  vm.start()
  ctx.flush()
  assert.equal(o.status, '服务中')
  assert.equal(o.started, ctx.clock.value)
  assert.equal(o.code, '')
  assert.equal(vm.code.value, '')
  assert.equal(calls.length, 1)
  assert.equal(calls[0][0], 'go')
  assert.equal(calls[0][1], 'staff/service')
  assert.deepEqual({ ...calls[0][2] }, { no: o.no, version: o.version })
  assert.equal(calls[0][3], true)
  assert.equal(o.used, true)

  // 重复点击不可再验证或重扣
  const usedBefore = o.used
  vm.start()
  assert.equal(calls.length, 1)
  assert.equal(o.used, usedBefore)
})

test('B D12 · 三类异常入口分离与失联等待时点（较晚者+30分钟）', async () => {
  // 早到 10 分钟，等待基准应为预约时间 start，而非 arrived
  const ctx = mountArrival()
  const { vm, o, clock } = ctx
  clock.value = o.start - 10 * minute
  await vm.locate()
  await vm.camera()
  vm.editNote({ detail: { value: '提前到达东院区' } })
  vm.check()
  ctx.flush()

  assert.equal(reportAfter(o), o.start + 30 * minute)
  assert.equal(vm.canReportAbsent.value, false)
  assert.match(vm.absentReason.value, /登记至少一次联系结果/)

  // 未登记联系不可上报
  vm.requestHelp('联系不上用户')
  assert.equal(vm.helpPanel.value, '')

  // 登记已联系上仍不可上报
  vm.logContact({ detail: { value: 2 } })
  ctx.flush()
  assert.equal(vm.canReportAbsent.value, false)
  assert.match(vm.absentReason.value, /已联系上/)

  // 登记未接听但未到 reportAt 仍不可上报
  vm.logContact({ detail: { value: 0 } })
  clock.value = reportAfter(o) - 1
  vm.tick()
  ctx.flush()
  assert.equal(vm.canReportAbsent.value, false)
  assert.match(vm.absentReason.value, /未到最早可上报时间/)

  // 到达 reportAt 后打开确认弹层并提交
  clock.value = reportAfter(o)
  vm.tick()
  ctx.flush()
  assert.equal(vm.canReportAbsent.value, true)
  vm.requestHelp('联系不上用户')
  assert.equal(vm.helpPanel.value, '联系不上用户')
  vm.confirmHelp()
  ctx.flush()
  assert.equal(vm.helpPanel.value, '')
  assert.match(o.help.status, /联系不上用户/)
  assert.equal(vm.canVerify.value, false)
  assert.equal(vm.helpDisabled.value, true)

  // 不可重复提交无法取得验证码或缺少材料
  vm.requestHelp('无法取得验证码')
  assert.equal(vm.helpPanel.value, '')

  // 独立测试：无法取得验证码与缺少材料入口
  const ctx2 = mountArrival()
  await ctx2.vm.locate()
  await ctx2.vm.camera()
  ctx2.vm.editNote({ detail: { value: '门口' } })
  ctx2.vm.check()
  ctx2.flush()
  ctx2.vm.requestHelp('无法取得验证码')
  assert.equal(ctx2.vm.helpPanel.value, '无法取得验证码')
  ctx2.vm.confirmHelp()
  assert.match(ctx2.o.help.status, /无法取得验证码/)

  const ctx3 = mountArrival()
  await ctx3.vm.locate()
  await ctx3.vm.camera()
  ctx3.vm.editNote({ detail: { value: '门口' } })
  ctx3.vm.check()
  ctx3.o.requirements = ['identity']
  updateStatus(ctx3.a, ctx3.o)
  ctx3.vm.tick()
  ctx3.flush()
  assert.equal(ctx3.vm.canVerify.value, false)
  ctx3.vm.requestHelp('缺少材料')
  assert.equal(ctx3.vm.helpPanel.value, '缺少材料')
  ctx3.vm.confirmHelp()
  assert.match(ctx3.o.help.status, /缺少材料/)
})

test('B D11/D12 · 改派、撤权、迟到回调、onHide 与外观 A 兼容性', async () => {
  // 1. 在途拍照触发 onHide -> onShow，不打断同单拍照，但清掉验证码与求助弹层
  const ctx = mountArrival()
  let resolvePhoto
  ctx.setPhoto(() => new Promise((res) => (resolvePhoto = res)))
  await ctx.vm.locate()
  const camPromise = ctx.vm.camera()
  ctx.hide()
  ctx.show()
  resolvePhoto('/static/care/three.png')
  await camPromise
  assert.equal(ctx.vm.photo.value, '/static/care/three.png')

  // 签到后 onHide 清空验证码与已开弹层
  ctx.vm.editNote({ detail: { value: '大厅' } })
  ctx.vm.check()
  ctx.flush()
  ctx.vm.editCode({ detail: { value: '001122' } })
  ctx.vm.requestHelp('无法取得验证码')
  ctx.hide()
  assert.equal(ctx.vm.code.value, '')
  assert.equal(ctx.vm.helpPanel.value, '')

  // 2. 异步定位未返回前改派/版本号递增/退出批准：丢弃迟到定位且清空全部草稿
  for (const revoke of ['改派', '版本递增', '退出批准', '停用权限', '切账号']) {
    const c = mountArrival()
    let resolveLoc
    c.setLocation(() => new Promise((res) => (resolveLoc = res)))
    const pLoc = c.vm.locate()
    c.vm.editNote({ detail: { value: '待清空说明' } })
    if (revoke === '改派') c.o.assigned = 'other'
    if (revoke === '版本递增') c.o.version++
    if (revoke === '退出批准') {
      c.o.exit = { status: '待审核' }
      reviewExit(c.o, true)
    }
    if (revoke === '停用权限') c.p.disabled = true
    if (revoke === '切账号') c.lab.epoch++
    c.flush()
    resolveLoc({ latitude: 31.23, longitude: 121.47 })
    await pLoc
    assert.equal(c.vm.r.value, undefined, revoke)
    assert.equal(c.vm.point.value, null, revoke)
    assert.equal(c.vm.note.value, '', revoke)
    assert.equal(c.vm.locating.value, false, revoke)
    assert.equal(c.vm.canCheckin.value, false, revoke)
  }

  // 3. 弹层打开后若订单状态变更，确认弹层自动收起且不可提交
  const c4 = mountArrival()
  await c4.vm.locate()
  await c4.vm.camera()
  c4.vm.editNote({ detail: { value: '大厅' } })
  c4.vm.check()
  c4.flush()
  c4.vm.requestHelp('无法取得验证码')
  assert.equal(c4.vm.helpPanel.value, '无法取得验证码')
  c4.o.assigned = 'other'
  c4.flush()
  assert.equal(c4.vm.helpPanel.value, '')
  c4.vm.confirmHelp()
  assert.equal(c4.o.help, undefined)

  // 4. 外观 A 保持原路径可用，且不受 B 失权清理监听影响
  const cA = mountArrival({ second: false })
  assert.equal(cA.vm.headerTitle.value, '到场签到')
  await cA.vm.locate()
  await cA.vm.camera()
  cA.vm.editNote({ detail: { value: '东门' } })
  cA.o.restricted = true
  cA.o.qualificationReview = '资格需客服复核，暂不能开始'
  cA.flush()
  assert.equal(cA.vm.note.value, '东门')
  cA.o.restricted = false
  cA.o.qualificationReview = ''
  cA.flush()
  cA.vm.check()
  cA.flush()
  assert.ok(cA.o.arrived > 0)
  assert.equal(cA.vm.headerTitle.value, '验证开始')
  assert.equal(startService(cA.a, cA.o, cA.o.version, cA.o.code, false, cA.clock.value), undefined)
})

test('B D12 · 失去验码条件立即清空本地验证码与错误，恢复不重现且不改原单码，A/C 不受影响', async () => {
  const cases = [
    {
      name: '资格受限',
      disable: (o) => {
        o.restricted = true
        o.qualificationReview = '资格需客服复核，暂不能开始'
      },
      restore: (o) => {
        o.restricted = false
        o.qualificationReview = ''
      },
    },
    {
      name: '取消待核实',
      disable: (o) => {
        o.cancelReview = true
      },
      restore: (o) => {
        o.cancelReview = false
      },
    },
    {
      name: '材料失权',
      disable: (o, a) => {
        o.requirements = ['identity']
        updateStatus(a, o)
      },
      restore: (o, a) => {
        o.requirements = []
        updateStatus(a, o)
      },
    },
    {
      name: '已向客服求助',
      disable: (o) => {
        o.help = { reason: '无法取得验证码', status: '无法取得验证码 · 客服核实中' }
      },
      restore: (o) => {
        o.help = null
      },
    },
  ]

  for (const item of cases) {
    const ctx = mountArrival()
    const { vm, a, o } = ctx
    await vm.locate()
    await vm.camera()
    vm.editNote({ detail: { value: '东院区门诊大厅' } })
    vm.check()
    ctx.flush()
    const originalCode = o.code

    // 正常态先输错码确认可保留可改
    vm.editCode({ detail: { value: '000000' } })
    vm.start()
    assert.ok(vm.code.value === '000000' && vm.codeError.value.length > 0, item.name + ' 正常错码保留')

    // 填入原单有效码后立即失去验码条件（断言仅用布尔比较，不输出任何有效码）
    vm.editCode({ detail: { value: originalCode } })
    assert.equal(vm.code.value === originalCode, true, item.name + ' 写入成功')
    item.disable(o, a)
    ctx.flush()

    assert.equal(vm.canVerify.value, false, item.name + ' canVerify=false')
    assert.equal(vm.code.value, '', item.name + ' 清空本地输入')
    assert.equal(vm.codeError.value, '', item.name + ' 清空错误')

    // 禁用态下再触发输入仍不可写入
    vm.editCode({ detail: { value: '123456' } })
    assert.equal(vm.code.value, '', item.name + ' 禁用态阻断输入')

    // 恢复条件后本地码不重现，原单验证码保持不变
    item.restore(o, a)
    ctx.flush()
    assert.equal(vm.canVerify.value, true, item.name + ' 恢复可验码')
    assert.equal(vm.code.value, '', item.name + ' 恢复后不重现旧输入')
    assert.equal(o.code === originalCode, true, item.name + ' 原单验证码未变')
  }

  // 外观 A 不受 B 专属清空监听影响
  const ctxA = mountArrival({ second: false })
  await ctxA.vm.locate()
  await ctxA.vm.camera()
  ctxA.vm.editNote({ detail: { value: '大厅' } })
  ctxA.vm.check()
  ctxA.flush()
  const codeA = ctxA.o.code
  ctxA.vm.editCode({ detail: { value: codeA } })
  ctxA.o.restricted = true
  ctxA.o.qualificationReview = '资格需客服复核，暂不能开始'
  ctxA.flush()
  assert.equal(ctxA.vm.code.value === codeA, true, '外观 A 原行为保留')
})

test('B D11 · 签到前资格失效清敏感草稿并作废迟到回调，恢复不重现，普通 onHide/onShow 保留', async () => {
  // 1. 已采集草稿后资格失效 -> 同单同版本立即清空，恢复不重现
  const ctx = mountArrival()
  const { vm, o } = ctx
  await vm.locate()
  await vm.camera()
  vm.editNote({ detail: { value: '待清空位置说明' } })
  vm.toggleException()
  vm.selectReason('现场禁拍')
  assert.ok(vm.point.value && vm.photo.value && vm.note.value && vm.reason.value)

  o.restricted = true
  o.qualificationReview = '资格需客服复核，暂不能开始'
  ctx.flush()
  assert.equal(vm.canCheckin.value, false)
  assert.equal(vm.point.value, null)
  assert.equal(vm.photo.value, '')
  assert.equal(vm.note.value, '')
  assert.equal(vm.reason.value, '')
  assert.equal(vm.exception.value, false)

  // 失权期间表单输入无效
  vm.editNote({ detail: { value: '越权输入' } })
  vm.selectReason('定位失败')
  vm.toggleException()
  assert.equal(vm.note.value, '')
  assert.equal(vm.reason.value, '')
  assert.equal(vm.exception.value, false)

  // 恢复资格后草稿不重现
  o.restricted = false
  o.qualificationReview = ''
  ctx.flush()
  assert.equal(vm.canCheckin.value, true)
  assert.equal(vm.point.value, null)
  assert.equal(vm.photo.value, '')
  assert.equal(vm.note.value, '')

  // 2. 在途异步定位/拍照遇资格失效 -> 迟到回调被作废
  let resolveLoc
  let resolveCam
  ctx.setLocation(() => new Promise((res) => (resolveLoc = res)))
  ctx.setPhoto(() => new Promise((res) => (resolveCam = res)))
  const pLoc = vm.locate()
  const pCam = vm.camera()
  o.restricted = true
  o.qualificationReview = '资格需客服复核，暂不能开始'
  ctx.flush()
  resolveLoc({ latitude: 31.23, longitude: 121.47 })
  resolveCam('/static/care/three.png')
  await Promise.all([pLoc, pCam])
  assert.equal(vm.point.value, null)
  assert.equal(vm.photo.value, '')
  assert.equal(vm.locating.value, false)
  assert.equal(vm.capturing.value, false)

  // 3. 正常状态下短暂 onHide/onShow 不清除已采凭证，也不打断在途拍照
  o.restricted = false
  o.qualificationReview = ''
  ctx.flush()
  let resolveNormalCam
  ctx.setLocation(async () => ({ latitude: 31.23, longitude: 121.47 }))
  ctx.setPhoto(() => new Promise((res) => (resolveNormalCam = res)))
  await vm.locate()
  vm.editNote({ detail: { value: '正常说明保留' } })
  const camP = vm.camera()
  ctx.hide()
  ctx.show()
  resolveNormalCam('/static/care/three.png')
  await camP
  assert.ok(vm.point.value)
  assert.equal(vm.photo.value, '/static/care/three.png')
  assert.equal(vm.note.value, '正常说明保留')
})

test('B D12 · 待验文案去重且不默认所有订单核销次卡，保留导航与原按钮', () => {
  const second = read('pages/staff/components/arrival_second.vue')
  const page = read('pages/staff/arrival.vue')
  assert.ok(second.includes("return '已到场'"))
  assert.ok(second.includes('>服务验证码</text>'))
  assert.ok(second.includes("'验证后开始计时。用次卡预约的订单同时核销。'"))
  assert.ok(second.includes('验证后开始计时，用次卡预约的订单同时核销。'))
  assert.ok(!second.includes("'待验证开始'"))
  assert.ok(!second.includes('验证开始服务'))
  assert.ok(!second.includes('开始计时并核销次卡'))
  assert.ok(!second.includes('才开始计时与核销'))
  assert.ok(page.includes("'验证开始'"))
  assert.ok(page.includes('>验证并开始服务</view>'))
})
