import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { switchable } from '../utils/family.js'
import { services } from '../mock/services.js'
import { now } from '../mock/booking.js'
import { day } from '../utils/format.js'
import { createTeam, dateKey, toMs, renew, reviewProof, qualified } from '../utils/schedule.js'
import { fieldsFor, staffAction, staffView } from '../utils/staff.js'
import { checkSlot } from '../utils/booking.js'

const read = (file) => readFileSync(new URL('../' + file, import.meta.url), 'utf8')
const stripModule = (file) =>
  read(file)
    .replace(/^import [\s\S]*? from '[^']+'\s*$/gm, '')
    .replace(/^export /gm, '')

// 运行真实的 store/staff.js + pages/staff/skills.vue 脚本，替换 uni 生命周期、选图与导航。
function mountSkills(options = {}) {
  const { second = true, demo = true, workerId = 'chen', customize } = options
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
  const wrappedRenew = options.syncFlushOnRenew
    ? (...args) => {
        const res = renew(...args)
        flush()
        return res
      }
    : renew

  const team = createTeam()
  const p = team.find((w) => w.id === workerId)
  if (customize) customize(p, team)

  const active = ref(p.user)
  const user = ref({ id: p.user, application: p })
  const lab = { epoch: 1, role: '服务人员' }
  const clock = ref(now)
  const secondAppearance = ref(second)
  const notices = []
  const calls = []
  const showHooks = []
  const hideHooks = []
  const unloadHooks = []

  let photoHandler = async () => '/static/care/three.png'

  const storeSource = stripModule('store/staff.js')
  const pageSource = read('pages/staff/skills.vue')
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
    onLoad: () => {},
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
    renew: wrappedRenew,
    reviewProof,
    dateKey,
    toMs,
    day,
    secondAppearance,
    demoMode: demo,
    records: () => [],
    businessTime: () => clock.value,
    synchronizeOrders: () => {},
    consume: () => false,
    go: (...args) => calls.push(['go', ...args]),
    back: () => calls.push(['back']),
    toast: (text) => notices.push(text),
    changeRole: (v) => calls.push(['role', v]),
    selectPhoto: () => photoHandler(),
    uni: { pageScrollTo: () => {} },
    setInterval: () => 1,
    clearInterval: () => {},
  }

  const vm = runInNewContext(
    storeSource +
      '\n' +
      pageSource +
      '\n;({ p, time, shown, cert, photo, expiry, edit, choose, submit, toggle, preference, bCertId, bPhoto, bPhotoBroken, bExpiry, bFormError, bErrorField, picking, submitting, certItems, overall, regionInfo, projectItems, summary, activeRenewalCert, bPanelTitle, bExpiryPast, pendingReviewActions, pendingReviewLabels, blockedCount, openRenew, closeRenew, chooseProof, changeExpiry, submitRenew, setPreference, toggleProject, blockedTap, previewReview, previewBlock })',
    context,
  )

  showHooks.forEach((fn) => fn())
  flush()

  return {
    vm,
    p,
    team,
    lab,
    active,
    user,
    clock,
    secondAppearance,
    notices,
    calls,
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

test('B D05 · 组件边界、隐私规范与禁词检查，外观 A 模板完整保留', () => {
  const comp = read('pages/staff/components/skills_second.vue')
  const page = read('pages/staff/skills.vue')
  assert.doesNotMatch(
    comp,
    /@\/(store|mock|request)\/|uni\.(request|navigateTo|redirectTo|switchTab|reLaunch|chooseMedia)\b/,
  )
  assert.match(comp, /defineProps\(/)
  assert.match(comp, /defineEmits\(/)
  assert.doesNotMatch(comp, /已核验执业证书|所有地区|已开通地区/)
  assert.doesNotMatch(page.slice(0, page.indexOf('v-else-if="p"')), /已核验执业证书|所有地区|已开通地区/)
  assert.doesNotMatch(comp, /internalReason|auditNote|cert\.proof|renewal\.path|bPhoto/)
  assert.match(page, /secondAppearance/)
  assert.match(page, /已开通地区/) // 原外观 A 分支保留不动
})

test('B D05 · 区分人员整体资格到期与单证真实有效期，不把整体到期写到单证上', () => {
  const ctx = mountSkills({
    customize: (p) => {
      p.until = now - 1000
      p.certificates.find((c) => c.id === 'halfday').expires = 0
      p.certificates.find((c) => c.id === 'surgery').expires = now + 5 * day
    },
  })
  const { vm } = ctx
  assert.equal(vm.overall.value.overallExpired, true)
  assert.equal(vm.overall.value.badge, '整体资格已到期')
  assert.match(vm.overall.value.note, /分开/)
  const half = vm.certItems.value.find((c) => c.id === 'halfday')
  const surg = vm.certItems.value.find((c) => c.id === 'surgery')
  assert.equal(half.effective, true)
  assert.equal(half.statusLabel, '当前有效')
  assert.equal(half.validityText, '长期有效')
  assert.equal(surg.effective, true)
  assert.equal(surg.statusLabel, '当前有效')
  assert.match(surg.validityText, /有效至/)
  assert.doesNotMatch(JSON.stringify(vm.certItems.value), /已过期/)
})

test('B D05 · 续审中旧证未过期仍有效；过期证续审/驳回绝不显示仍有效；驳回可补交并通过替换', () => {
  const ctx = mountSkills({
    customize: (p) => {
      const half = p.certificates.find((c) => c.id === 'halfday')
      half.expires = now + 10 * day
      const surg = p.certificates.find((c) => c.id === 'surgery')
      surg.expires = now - day
      surg.renewal = { path: 'secret-raw-path', expires: now + 30 * day, status: '待审核' }
      const lang = p.certificates.find((c) => c.id === '英语')
      lang.expires = now - day
      lang.renewal = { path: 'secret-rej-path', expires: now + 20 * day, status: '已驳回', reason: '证件边缘裁切' }
    },
  })
  const { vm, p } = ctx

  // 隐私：白名单展示模型绝不泄漏原图路径
  assert.doesNotMatch(JSON.stringify(vm.certItems.value), /secret-raw-path|secret-rej-path/)

  // 过期 + 续审待审核：不可写仍有效，且不可重复提交
  const surgItem = vm.certItems.value.find((c) => c.id === 'surgery')
  assert.equal(surgItem.effective, false)
  assert.equal(surgItem.statusLabel, '已过期')
  assert.equal(surgItem.canRenew, false)
  assert.doesNotMatch(surgItem.renewal.note, /仍有效/)
  assert.match(surgItem.renewal.note, /原证已失效/)

  // 过期 + 续审驳回：不可写仍有效，显示退回原因，允许补交
  const langItem = vm.certItems.value.find((c) => c.id === '英语')
  assert.equal(langItem.effective, false)
  assert.equal(langItem.canRenew, true)
  assert.equal(langItem.actionLabel, '补交证明')
  assert.equal(langItem.renewal.reason, '证件边缘裁切')
  assert.doesNotMatch(langItem.renewal.note, /仍有效/)

  // 未过期证件发起续审：旧证仍有效
  const nextExpiry = dateKey(now + 40 * day)
  vm.openRenew('halfday')
  vm.bPhoto.value = '/static/care/three.png'
  vm.changeExpiry(nextExpiry)
  vm.submitRenew()
  assert.equal(vm.bCertId.value, '')
  const halfPending = vm.certItems.value.find((c) => c.id === 'halfday')
  assert.equal(halfPending.effective, true)
  assert.equal(halfPending.canRenew, false)
  assert.match(halfPending.renewal.note, /旧证未过期仍有效/)

  // 再次点开待审核项应拦截
  vm.openRenew('halfday')
  assert.equal(vm.bCertId.value, '')

  // 模拟平台退回补充后可补交，再模拟平台审核通过替换原证
  const rejectIdx = vm.pendingReviewActions.value.findIndex((a) => a.id === 'halfday' && !a.pass)
  vm.previewReview(rejectIdx)
  const halfRej = vm.certItems.value.find((c) => c.id === 'halfday')
  assert.equal(halfRej.renewal.status, '已驳回')
  assert.match(halfRej.renewal.note, /原证未过期仍有效/)

  const replacedExpiry = dateKey(now + 90 * day)
  vm.openRenew('halfday')
  assert.equal(vm.bPanelTitle.value, '补交证明材料')
  vm.bPhoto.value = '/static/care/three.png'
  vm.changeExpiry(replacedExpiry)
  vm.submitRenew()

  const passIdx = vm.pendingReviewActions.value.findIndex((a) => a.id === 'halfday' && a.pass)
  vm.previewReview(passIdx)
  const halfAfter = vm.certItems.value.find((c) => c.id === 'halfday')
  assert.equal(halfAfter.renewal.status, '已通过')
  assert.equal(halfAfter.renewal.tone, 'ok')
  assert.equal(halfAfter.renewal.statusLabel, '最近续审已通过')
  assert.equal(halfAfter.renewal.expiresText, '')
  assert.equal(halfAfter.renewal.note, '')
  assert.equal(halfAfter.validityText, '有效至 ' + replacedExpiry)
  assert.equal(p.certificates.find((c) => c.id === 'halfday').expires, toMs(replacedExpiry, '00:00') + day)
})

test('B D05 · 免审技能、停用、缺证明与空数据提示准确，不冒充已核验执业证书', () => {
  const ctx = mountSkills({
    customize: (p) => {
      p.certificates = [
        { id: 'halfday', status: '已通过', proof: true, expires: 0, reviewRequired: false },
        { id: 'surgery', status: '停用', proof: true, expires: 0 },
        { id: 'report', status: '已通过', proof: false, expires: 0 },
      ]
    },
  })
  const { vm } = ctx
  const [exempt, stopped, missingProof] = vm.certItems.value
  assert.equal(exempt.categoryLabel, '免审技能')
  assert.equal(stopped.statusLabel, '已停用')
  assert.equal(stopped.canRenew, false)
  vm.openRenew('surgery')
  assert.equal(vm.bCertId.value, '')
  assert.equal(missingProof.effective, false)
  assert.equal(missingProof.statusLabel, '待补证明')

  // 空数据态
  const emptyCtx = mountSkills({
    customize: (p) => {
      p.certificates = []
      p.projects = []
      p.cities = []
      p.districts = undefined
    },
  })
  assert.equal(emptyCtx.vm.certItems.value.length, 0)
  assert.equal(emptyCtx.vm.projectItems.value.length, 0)
  assert.equal(emptyCtx.vm.regionInfo.value.auditScope, '待平台核实')
  assert.equal(emptyCtx.vm.regionInfo.value.auditScopeUnverified, true)
})

test('B D05 · 更新证明表单校验、重选与取消重选保留原图、提交防重', async () => {
  const ctx = mountSkills()
  const { vm, setPhoto } = ctx
  vm.openRenew('halfday')

  // 缺图校验
  vm.submitRenew()
  assert.equal(vm.bErrorField.value, 'photo')

  // 选图成功
  setPhoto(async () => '/static/care/three.png')
  await vm.chooseProof()
  assert.equal(vm.bPhoto.value, '/static/care/three.png')
  assert.equal(vm.bErrorField.value, '')

  // 取消重选保留原图
  setPhoto(async () => '')
  await vm.chooseProof()
  assert.equal(vm.bPhoto.value, '/static/care/three.png')

  // 重选替换为新图
  setPhoto(async () => '/static/care/six.png')
  await vm.chooseProof()
  assert.equal(vm.bPhoto.value, '/static/care/six.png')

  // 缺日期校验
  vm.submitRenew()
  assert.equal(vm.bErrorField.value, 'expiry')

  // 过去日期校验
  vm.changeExpiry(dateKey(now - day))
  assert.equal(vm.bExpiryPast.value, true)
  vm.submitRenew()
  assert.equal(vm.bErrorField.value, 'expiry')
  assert.match(vm.bFormError.value, /不早于今日/)

  // 合法日期提交（连续二次点击仅提交一次）
  vm.changeExpiry(dateKey(now + 15 * day))
  assert.equal(vm.bExpiryPast.value, false)
  vm.submitRenew()
  assert.equal(vm.bCertId.value, '')
  vm.submitRenew()
  assert.equal(ctx.p.certificates.find((c) => c.id === 'halfday').renewal.status, '待审核')
})

test('B D05 · 地区区分主地区/审核范围/个人偏好；开关只改本人意愿且不解除平台限制', () => {
  // 多城 + 多区（赵女士）
  const zhaoCtx = mountSkills({ workerId: 'zhao' })
  assert.equal(zhaoCtx.vm.regionInfo.value.auditScopeUnverified, false)
  assert.match(zhaoCtx.vm.regionInfo.value.auditScope, /浦东新区/)
  assert.match(zhaoCtx.vm.regionInfo.value.auditScope, /朝阳区/)
  assert.doesNotMatch(zhaoCtx.vm.regionInfo.value.auditScope, /所有地区|已开通地区/)

  // 缺少 cities/districts（陈老师）
  const chenCtx = mountSkills({ workerId: 'chen' })
  assert.equal(chenCtx.vm.regionInfo.value.auditScope, '待平台核实')
  assert.equal(chenCtx.vm.regionInfo.value.auditScopeUnverified, true)
  chenCtx.vm.setPreference('仅主地区')
  assert.equal(chenCtx.p.preference, '仅主地区')
  assert.equal(chenCtx.vm.regionInfo.value.preference, '仅主地区')

  // 先本人关闭 -> 平台限制 -> 恢复平台权限 -> 仍保留本人关闭
  chenCtx.vm.toggleProject('halfday')
  assert.deepEqual([...chenCtx.p.excluded], ['halfday'])
  chenCtx.vm.previewBlock(0)
  const limited = chenCtx.vm.projectItems.value.find((i) => i.id === 'halfday')
  assert.equal(limited.blocked, true)
  assert.equal(limited.checked, false)
  assert.equal(limited.statusText, '本人原已关闭，个人不可自行解除')
  chenCtx.vm.toggleProject('halfday')
  assert.match(chenCtx.notices.at(-1), /平台限制不可自行解除/)
  chenCtx.vm.previewBlock(1)
  assert.deepEqual([...chenCtx.p.blocked], [])
  assert.deepEqual([...chenCtx.p.excluded], ['halfday'])

  // 医疗护理未核实机构 & 专项授权提示
  const luCtx = mountSkills({
    workerId: 'lu',
    customize: (p) => {
      p.medical = true
      p.institutionVerified = false
    },
  })
  const nursing = luCtx.vm.projectItems.value.find((i) => i.id === 'home-nursing')
  assert.ok(nursing.qualifiers.includes('需核实执业与机构'))
})

test('B D05 · 合法选图切前后台继续；关闭再开他证、状态变化、换号/切身份/停用丢弃迟到照片和旧弹层', async () => {
  // 1) 合法选图 onHide -> onShow 继续回填
  const fg = mountSkills()
  const deferred1 = Promise.withResolvers()
  fg.setPhoto(() => deferred1.promise)
  fg.vm.openRenew('halfday')
  const task1 = fg.vm.chooseProof()
  fg.hide()
  fg.show()
  deferred1.resolve('/static/care/three.png')
  await task1
  assert.equal(fg.vm.bCertId.value, 'halfday')
  assert.equal(fg.vm.bPhoto.value, '/static/care/three.png')

  // 2) 关闭 A 再开 B，A 的迟到照片不能串到 B
  const cross = mountSkills()
  const deferredA = Promise.withResolvers()
  cross.setPhoto(() => deferredA.promise)
  cross.vm.openRenew('halfday')
  const taskA = cross.vm.chooseProof()
  cross.vm.closeRenew()
  cross.vm.openRenew('surgery')
  deferredA.resolve('/static/care/six.png')
  await taskA
  assert.equal(cross.vm.bCertId.value, 'surgery')
  assert.equal(cross.vm.bPhoto.value, '')

  // 3) 证件状态外部变为待审/停用，同步关弹层并丢弃迟到照片
  const mutated = mountSkills()
  const deferredM = Promise.withResolvers()
  mutated.setPhoto(() => deferredM.promise)
  mutated.vm.openRenew('halfday')
  const taskM = mutated.vm.chooseProof()
  mutated.p.certificates.find((c) => c.id === 'halfday').status = '停用'
  mutated.vm.bPhoto.value = ''
  mutated.flush()
  assert.equal(mutated.vm.bCertId.value, '')
  deferredM.resolve('/static/care/three.png')
  await taskM
  assert.equal(mutated.vm.bPhoto.value, '')

  // 4) 切身份 / 换号 / 停用 / 解绑均立即隔离并拒绝写操作
  for (const kind of ['role', 'account', 'disabled', 'unbound']) {
    const iso = mountSkills()
    const deferredI = Promise.withResolvers()
    iso.setPhoto(() => deferredI.promise)
    iso.vm.openRenew('halfday')
    const taskI = iso.vm.chooseProof()
    if (kind === 'role') iso.lab.role = '用户'
    if (kind === 'account') iso.active.value = 'other'
    if (kind === 'disabled') iso.p.disabled = true
    if (kind === 'unbound') iso.p.bound = false
    iso.flush()
    assert.equal(iso.vm.bCertId.value, '', kind)
    deferredI.resolve('/static/care/three.png')
    await taskI
    assert.equal(iso.vm.bPhoto.value, '', kind)
    iso.vm.setPreference('仅主地区')
    iso.vm.toggleProject('halfday')
    assert.equal(iso.p.preference, undefined, kind)
    assert.deepEqual(iso.p.excluded, [], kind)
  }
})

test('B D05 · 返修：通过后过期/停用/缺件不标绿生效；审核中去重；单证待审/审核中禁重复开表与提交', () => {
  const comp = read('pages/staff/components/skills_second.vue')
  assert.doesNotMatch(comp, /class="action-muted"/)
  assert.doesNotMatch(comp, /续审审核中/)

  const ctx = mountSkills()
  const { vm, p, clock } = ctx
  const todayStr = dateKey(now)
  const half = p.certificates.find((c) => c.id === 'halfday')
  vm.openRenew('halfday')
  vm.bPhoto.value = '/static/care/three.png'
  vm.changeExpiry(todayStr)
  vm.submitRenew()

  const pendingItem = vm.certItems.value.find((c) => c.id === 'halfday')
  assert.equal(pendingItem.renewal.statusLabel, '续审中')

  const passIdx = vm.pendingReviewActions.value.findIndex((a) => a.id === 'halfday' && a.pass)
  vm.previewReview(passIdx)
  const validNow = vm.certItems.value.find((c) => c.id === 'halfday')
  assert.equal(validNow.effective, true)
  assert.equal(validNow.renewal.tone, 'ok')
  assert.equal(validNow.renewal.statusLabel, '最近续审已通过')
  assert.equal(validNow.renewal.note, '')

  // 业务时间往后推两天：旧通过变历史态，绝不标绿或写生效
  clock.value = now + 2 * day
  ctx.show()
  const expiredLater = vm.certItems.value.find((c) => c.id === 'halfday')
  assert.equal(expiredLater.effective, false)
  assert.equal(expiredLater.statusLabel, '已过期')
  assert.equal(expiredLater.renewal.tone, 'muted')
  assert.doesNotMatch(expiredLater.renewal.statusLabel, /生效/)
  assert.equal(expiredLater.renewal.note, '')

  // 停用与缺件即使有历史通过续审，也不标绿或写生效
  const surg = p.certificates.find((c) => c.id === 'surgery')
  surg.status = '停用'
  surg.renewal = { status: '已通过', expires: now + 30 * day, path: 'secret-disabled' }
  const lang = p.certificates.find((c) => c.id === '英语')
  lang.proof = false
  lang.renewal = { status: '已通过', expires: now + 30 * day, path: 'secret-noproof' }
  const surgItem = vm.certItems.value.find((c) => c.id === 'surgery')
  const langItem = vm.certItems.value.find((c) => c.id === '英语')
  assert.equal(surgItem.renewal.tone, 'muted')
  assert.doesNotMatch(surgItem.renewal.statusLabel, /生效/)
  assert.equal(langItem.renewal.tone, 'muted')
  assert.doesNotMatch(langItem.renewal.statusLabel, /生效/)

  // 单证本身待审核/审核中不可开表或提交；驳回可补交；正常已通过可续审
  for (const st of ['待审核', '审核中']) {
    const pCtx = mountSkills({
      customize: (w) => {
        w.certificates[0].status = st
      },
    })
    assert.equal(pCtx.vm.certItems.value[0].canRenew, false)
    pCtx.vm.openRenew('halfday')
    assert.equal(pCtx.vm.bCertId.value, '')
  }

  // 开表后外部变为审核中，同步关表并拦截提交
  const race = mountSkills()
  race.vm.openRenew('halfday')
  race.vm.bPhoto.value = '/static/care/three.png'
  race.vm.changeExpiry(dateKey(now + 10 * day))
  race.p.certificates[0].status = '审核中'
  race.vm.submitRenew()
  assert.equal(race.vm.bCertId.value, '')
  assert.equal(race.p.certificates[0].renewal, undefined)

  // 单证本身已驳回仍可补交，标题与按钮进入补交文案
  const rejCtx = mountSkills({
    customize: (w) => {
      w.certificates[0].status = '已驳回'
    },
  })
  assert.equal(rejCtx.vm.certItems.value[0].canRenew, true)
  assert.equal(rejCtx.vm.certItems.value[0].actionLabel, '补交证明')
  rejCtx.vm.openRenew('halfday')
  assert.equal(rejCtx.vm.bCertId.value, 'halfday')
  assert.equal(rejCtx.vm.bPanelTitle.value, '补交证明材料')
})

test('B D05 · 返修：逐城区县表缺项不拿别城或全市回填，对齐 qualified，仅主地区不扩大区县', () => {
  // zhao 同时有 cities=[上海, 北京], districts 仅上海浦东新区
  const partial = mountSkills({
    workerId: 'zhao',
    customize: (w) => {
      w.cities = ['上海', '北京']
      w.districts = { 上海: '浦东新区' }
    },
  })
  assert.equal(
    qualified(partial.p, { item: services[0], region: '北京', district: '浦东新区' }, now + 60000),
    false,
  )
  assert.equal(partial.vm.regionInfo.value.auditScope, '上海（浦东新区）')
  assert.doesNotMatch(partial.vm.regionInfo.value.auditScope, /北京|全市/)
  assert.match(partial.vm.regionInfo.value.auditScopeNote, /北京.*待核实/)
  assert.equal(partial.vm.regionInfo.value.onlyMainDesc, '限上海 · 浦东新区新单')

  // 原 zhao 多城多区
  const zhaoOrig = mountSkills({ workerId: 'zhao' })
  assert.equal(zhaoOrig.vm.regionInfo.value.auditScope, '上海（浦东新区）、北京（朝阳区）')
  assert.equal(zhaoOrig.vm.regionInfo.value.auditScopeNote, '')
  assert.equal(zhaoOrig.vm.regionInfo.value.onlyMainDesc, '限上海 · 浦东新区新单')

  // 原 lin 多城全市
  const linOrig = mountSkills({ workerId: 'lin' })
  assert.equal(linOrig.vm.regionInfo.value.auditScope, '上海、北京 · 全市')
  assert.equal(linOrig.vm.regionInfo.value.auditScopeNote, '')
  assert.equal(linOrig.vm.regionInfo.value.onlyMainDesc, '限上海 · 全市新单')

  // 单城单区
  const single = mountSkills({
    workerId: 'chen',
    customize: (w) => {
      w.cities = ['上海']
      w.district = '徐汇区'
      w.scope = '徐汇区'
    },
  })
  assert.equal(single.vm.regionInfo.value.auditScope, '上海 · 徐汇区')
  assert.equal(single.vm.regionInfo.value.auditScopeNote, '')
  assert.equal(single.vm.regionInfo.value.onlyMainDesc, '限上海 · 徐汇区新单')

  // districts 空对象
  const emptyMap = mountSkills({
    workerId: 'zhao',
    customize: (w) => {
      w.cities = ['上海', '北京']
      w.districts = {}
    },
  })
  assert.equal(emptyMap.vm.regionInfo.value.auditScope, '待平台核实')
  assert.equal(emptyMap.vm.regionInfo.value.auditScopeUnverified, true)
  assert.match(emptyMap.vm.regionInfo.value.auditScopeNote, /待核实/)
  assert.equal(emptyMap.vm.regionInfo.value.mainRegion, '上海（区县待核实）')
  assert.equal(emptyMap.vm.regionInfo.value.onlyMainDesc, '仅限主地区已核准范围')

  // cities 空数组
  const emptyCities = mountSkills({
    workerId: 'chen',
    customize: (w) => {
      w.cities = []
      w.districts = undefined
    },
  })
  assert.equal(emptyCities.vm.regionInfo.value.auditScope, '待平台核实')
  assert.equal(emptyCities.vm.regionInfo.value.auditScopeUnverified, true)

  // 缺 cities 与 districts
  const missingBoth = mountSkills({ workerId: 'chen' })
  assert.equal(missingBoth.vm.regionInfo.value.auditScope, '待平台核实')
  assert.equal(missingBoth.vm.regionInfo.value.auditScopeUnverified, true)
  assert.equal(missingBoth.vm.regionInfo.value.auditScopeNote, '未同步城市清单，以平台核准为准')
})

test('B D05 · 返修：正常提交同步监听不误报，仅一次提醒；外部变更仍关表提醒；失权静默清空不重入', () => {
  const ctx = mountSkills({ syncFlushOnRenew: true })
  const { vm, p, notices } = ctx
  vm.openRenew('halfday')
  vm.bPhoto.value = '/static/care/three.png'
  vm.changeExpiry(dateKey(now + 10 * day))
  vm.submitRenew()
  assert.deepEqual(notices, ['续审申请已提交'])
  assert.equal(vm.bCertId.value, '')
  assert.equal(vm.bPhoto.value, '')
  assert.equal(p.certificates[0].renewal.status, '待审核')

  // 本人有效且非提交态，外部更改证件状态仍关闭弹层、清草稿并提醒
  const ext = mountSkills()
  ext.vm.openRenew('surgery')
  ext.vm.bPhoto.value = '/static/care/six.png'
  ext.p.certificates.find((c) => c.id === 'surgery').status = '停用'
  ext.flush()
  assert.equal(ext.vm.bCertId.value, '')
  assert.equal(ext.vm.bPhoto.value, '')
  assert.deepEqual(ext.notices, ['证件状态已更新，请重新核对'])

  // 停用 / 解绑时由 staffKey 清理，不触发「证件状态已更新」提醒
  for (const kind of ['disabled', 'unbound']) {
    const iso = mountSkills()
    iso.vm.openRenew('halfday')
    iso.vm.bPhoto.value = '/static/care/three.png'
    if (kind === 'disabled') iso.p.disabled = true
    if (kind === 'unbound') iso.p.bound = false
    iso.flush()
    assert.equal(iso.vm.bCertId.value, '', kind)
    assert.equal(iso.vm.bPhoto.value, '', kind)
    assert.ok(!iso.notices.includes('证件状态已更新，请重新核对'), kind)
  }
})

test('B D05 · 非 demoMode 下禁止模拟审核与模拟平台权限演示', () => {
  const ctx = mountSkills({
    demo: false,
    customize: (p) => {
      p.certificates[0].renewal = { path: 'x', expires: now + 5 * day, status: '待审核' }
    },
  })
  assert.equal(ctx.vm.pendingReviewActions.value.length, 0)
  ctx.vm.previewReview(0)
  ctx.vm.previewBlock(0)
  assert.equal(ctx.p.certificates[0].renewal.status, '待审核')
  assert.deepEqual(ctx.p.blocked, [])
})

test('A D05 · 外观 A 原逻辑回归保持一致', async () => {
  const ctx = mountSkills({ second: false })
  const { vm, p, setPhoto } = ctx
  const cert = p.certificates[0]
  vm.edit(cert)
  setPhoto(async () => '/static/care/three.png')
  await vm.choose()
  vm.expiry.value = dateKey(now + 20 * day)
  vm.submit()
  assert.equal(cert.renewal.status, '待审核')
  vm.preference({ detail: { value: 1 } })
  assert.equal(p.preference, '仅主地区')
  vm.toggle('halfday')
  assert.deepEqual([...p.excluded], ['halfday'])
})
