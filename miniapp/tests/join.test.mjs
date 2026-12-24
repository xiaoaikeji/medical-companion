import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { canApply, localAccount, submitApplication, switchable } from '../utils/family.js'
import { localTime } from '../utils/format.js'

const read = (path) => readFileSync(new URL('../' + path, import.meta.url))
const joinSource = read('pages/join/index.vue').toString('utf8')

function createSyncVue() {
  let activeEffect = null
  const proxyCache = new WeakMap()

  function notify(set) {
    if (!set) return
    for (const fn of [...set]) fn()
  }

  function makeReactive(raw) {
    if (!raw || typeof raw !== 'object') return raw
    if (proxyCache.has(raw)) return proxyCache.get(raw)
    const deps = new Map()
    const track = (key) => {
      if (!activeEffect) return
      let set = deps.get(key)
      if (!set) deps.set(key, (set = new Set()))
      set.add(activeEffect)
    }
    const trigger = (key) => notify(deps.get(key))
    const proxy = new Proxy(raw, {
      get(target, prop, receiver) {
        const value = Reflect.get(target, prop, receiver)
        track(prop)
        return value && typeof value === 'object' ? makeReactive(value) : value
      },
      set(target, prop, value, receiver) {
        const prev = target[prop]
        const ok = Reflect.set(target, prop, value, receiver)
        if (!Object.is(prev, value)) trigger(prop)
        return ok
      },
    })
    proxyCache.set(raw, proxy)
    return proxy
  }

  function ref(initial) {
    const subs = new Set()
    let val = initial && typeof initial === 'object' ? makeReactive(initial) : initial
    return {
      __v_isRef: true,
      get value() {
        if (activeEffect) subs.add(activeEffect)
        return val
      },
      set value(next) {
        const prev = val
        val = next && typeof next === 'object' ? makeReactive(next) : next
        if (!Object.is(prev, val)) notify(subs)
      },
    }
  }

  function computed(getter) {
    return {
      get value() {
        return getter()
      },
    }
  }

  function touchDeep(val, seen = new Set()) {
    if (!val || typeof val !== 'object' || seen.has(val)) return
    seen.add(val)
    for (const key of Object.keys(val)) touchDeep(val[key], seen)
  }

  function watch(source, cb) {
    let oldVal
    const runner = () => {
      const prev = activeEffect
      activeEffect = runner
      let nextVal
      try {
        if (typeof source === 'function') nextVal = source()
        else if (source?.__v_isRef) nextVal = source.value
        else {
          touchDeep(source)
          nextVal = source
        }
      } finally {
        activeEffect = prev
      }
      if (oldVal !== undefined) cb(nextVal, oldVal)
      else if (source?.__v_isRef && !Object.is(nextVal, undefined)) oldVal = nextVal
      oldVal = nextVal
    }
    const prev = activeEffect
    activeEffect = runner
    try {
      if (typeof source === 'function') oldVal = source()
      else if (source?.__v_isRef) oldVal = source.value
      else {
        touchDeep(source)
        oldVal = source
      }
    } finally {
      activeEffect = prev
    }
  }

  return { ref, reactive: makeReactive, computed, watch }
}

function mountJoinScript({
  second = true,
  open = true,
  application = null,
  valid = true,
  nowMs = Date.parse('2026-12-18T10:00:00+08:00'),
  selectPhoto = async () => '/tmp/fake-proof.jpg',
} = {}) {
  const scriptMatch = joinSource.match(/<script setup>([\s\S]*?)<\/script>/)
  assert.ok(scriptMatch, 'join/index.vue must contain <script setup>')
  const body = scriptMatch[1].replace(/^import .*$/gm, '')
  const { ref, reactive, computed, watch } = createSyncVue()

  const state = {
    toasts: [],
    scrolls: [],
    hideKeyboardCount: 0,
    fault: '',
    nowMs,
    secondAppearance: ref(second),
    valid: ref(valid),
    user: ref(localAccount('demo')),
    lab: reactive({ open }),
    allowed: ref(false),
  }
  state.user.value.application = application

  const context = {
    selectPhoto,
    careIcons: { document: '/static/care/document.png' },
    secondAppearance: state.secondAppearance,
    ref,
    computed,
    reactive,
    watch,
    privatePage: () => state.valid,
    user: state.user,
    lab: state.lab,
    consume: (name) => {
      if (state.fault !== name) return false
      state.fault = ''
      return true
    },
    changeRole: (toStaff) => { state.roleChanged = toStaff },
    allowed: state.allowed,
    toast: (title) => state.toasts.push(title),
    businessTime: () => state.nowMs,
    canApply,
    submitApplication,
    localTime,
    uni: {
      pageScrollTo: (opts) => state.scrolls.push(opts),
      hideKeyboard: () => { state.hideKeyboardCount++ },
    },
  }

  const vm = runInNewContext(
    body +
      '\n;({ REGIONS, SKILLS, scopes, requirements, application, step, secondIntro, secondApply, isResubmit, closedForNew, pageTitle, form, message, errorField, focused, submitting, proofFailed, expiryExpired, hasProofImage, panel, selectRegion, selectScope, selectSkill, proof, onProofError, onExpiryChange, toggleAgreed, openProgress, edit, validateForm, openPreview, closePanel, submit, review })',
    context,
  )
  return { vm, state }
}

const deferred = () => {
  let resolve
  const promise = new Promise((res) => { resolve = res })
  return { promise, resolve }
}

test('B10 and B11 scope care-second, page classes, and header inverse strictly', () => {
  const { vm, state } = mountJoinScript({ second: true, open: true })
  assert.equal(vm.step.value, '说明')
  assert.equal(vm.secondIntro.value, true)
  assert.equal(vm.secondApply.value, false)
  assert.equal(vm.pageTitle.value, '服务人员入驻')

  // Moving to B11 (申请) turns off secondIntro and enables secondApply only.
  vm.edit()
  assert.equal(vm.step.value, '申请')
  assert.equal(vm.secondIntro.value, false)
  assert.equal(vm.secondApply.value, true)
  assert.equal(vm.pageTitle.value, '入驻申请')

  // Returning to 说明 restores secondIntro and turns off secondApply.
  vm.step.value = '说明'
  assert.equal(vm.secondIntro.value, true)
  assert.equal(vm.secondApply.value, false)

  // Closing recruitment disables secondIntro so closed empty state keeps original styling.
  state.lab.open = false
  assert.equal(vm.secondIntro.value, false)
  assert.equal(vm.secondApply.value, false)

  // Reopening then switching to appearance A disables both B scopes.
  state.lab.open = true
  state.secondAppearance.value = false
  assert.equal(vm.secondIntro.value, false)
  vm.edit()
  assert.equal(vm.secondApply.value, false)

  // Existing application opens directly in B12 (进度) with both B scopes false.
  const applied = mountJoinScript({
    second: true,
    open: true,
    application: { id: 'R10', name: '林某', region: '上海', scope: '全市', skill: '就医陪诊', status: '审核中', bound: true },
  })
  assert.equal(applied.vm.step.value, '进度')
  assert.equal(applied.vm.secondIntro.value, false)
  assert.equal(applied.vm.secondApply.value, false)
  assert.equal(applied.vm.pageTitle.value, '申请进度')

  // Rejected resubmit updates title only on appearance B.
  const rejected = mountJoinScript({
    second: true,
    open: false,
    application: { id: 'R12', name: '林某', region: '上海', scope: '全市', skill: '就医陪诊', status: '已驳回', note: '请补交清晰证明' },
  })
  rejected.vm.edit()
  assert.equal(rejected.vm.secondApply.value, true)
  assert.equal(rejected.vm.isResubmit.value, true)
  assert.equal(rejected.vm.pageTitle.value, '修改并补交')
  rejected.state.secondAppearance.value = false
  assert.equal(rejected.vm.pageTitle.value, '入驻申请')

  // Template bindings must use secondIntro / secondApply (never raw secondAppearance).
  const template = joinSource.match(/<template>([\s\S]*)<\/template>/)?.[1] || ''
  assert.match(template, /'care-second':\s*secondIntro \|\| secondApply/)
  assert.match(template, /'b-join-page':\s*secondIntro/)
  assert.match(template, /'b-apply-page':\s*secondApply/)
  assert.match(template, /:inverse="!\(secondIntro \|\| secondApply\)"/)
  assert.match(template, /<template v-if="secondIntro">/)
  assert.match(template, /<template v-if="secondApply">/)
  assert.doesNotMatch(template, /secondAppearance/)

  // A/C application branch keeps original classes and preview behavior.
  const applySection = template.match(/<template v-else-if="step === '申请'">([\s\S]*?)<template v-else-if="application">/)?.[1] || ''
  const legacyIdx = applySection.lastIndexOf('<template v-else>')
  assert.ok(legacyIdx > 0, 'legacy A/C apply branch must exist')
  const legacyApply = applySection.slice(legacyIdx)
  assert.match(legacyApply, /class="bc-card"/)
  assert.match(legacyApply, /class="bc-row proof proof-slot"/)
  assert.match(legacyApply, /@tap="panel = true"/)
  assert.match(legacyApply, /<custom-panel v-if="panel" title="确认申请"/)
})

test('B10 interaction rules: unsubmitted progress toast, jump to B11, applied B12 even when closed, closed block, invalid guard', () => {
  // Unsubmitted + open
  const m1 = mountJoinScript({ second: true, open: true })
  assert.equal(m1.vm.requirements.length, 4)
  m1.vm.openProgress()
  assert.deepEqual(m1.state.toasts, ['尚未提交申请'])
  assert.equal(m1.vm.step.value, '说明')
  m1.vm.edit()
  assert.equal(m1.vm.step.value, '申请')
  assert.equal(m1.state.scrolls.length, 1)

  // Unsubmitted + closed recruitment blocks edit() and submitApplication()
  const m2 = mountJoinScript({ second: true, open: false })
  assert.equal(canApply(m2.state.user.value, false), false)
  m2.vm.edit()
  assert.equal(m2.vm.step.value, '说明')
  assert.deepEqual(m2.state.toasts, ['暂未开放入驻'])
  assert.equal(
    submitApplication(m2.state.user.value, {
      name: '张某', region: '上海', scope: '全市', skill: '就医陪诊', material: '/tmp/a.jpg', expiry: '2099-01-01', agreed: true,
    }, false),
    '暂不接受新的申请',
  )

  // Existing application stays reachable in 进度 even when recruitment is closed
  const m3 = mountJoinScript({
    second: true,
    open: false,
    application: { id: 'R11', name: '陈某', region: '上海', scope: '全市', skill: '就医陪诊', status: '审核中', bound: true },
  })
  assert.equal(m3.vm.step.value, '进度')
  assert.equal(switchable(m3.state.user.value.application, m3.state.user.value), false)
  m3.vm.openProgress()
  assert.equal(m3.vm.step.value, '进度')
  assert.deepEqual(m3.state.toasts, [])

  // After switching account or losing permission (valid === false), all actions are blocked
  const m4 = mountJoinScript({ second: true, open: true, valid: false })
  m4.vm.openProgress()
  m4.vm.edit()
  m4.vm.panel.value = true
  m4.vm.submit()
  assert.equal(m4.vm.step.value, '说明')
  assert.deepEqual(m4.state.toasts, [])
})

test('B10 keeps required real copy, forbids reference-image claims, and isolates B assets from A', () => {
  for (const required of [
    '服务人员入驻',
    '灵活接单',
    '用心陪伴',
    '身份核验',
    '技能审核',
    '平台派单',
    '加入要求',
    '个人信息',
    '服务范围',
    '技能与证明',
    '平台审核',
    '申请前请准备好相应材料',
    '查看入驻进度',
    '立即加入',
  ]) {
    assert.ok(joinSource.includes(required), `missing required copy: ${required}`)
  }

  assert.doesNotMatch(
    joinSource,
    /年龄|18~60|民事行为|90天|报名咨询|报名专员|报考课程|医疗陪诊顾问|国开|人社|卫健委|医师资格|护士资格|收入可观|时间自由|结算透明|保障齐全/,
  )

  assert.ok(joinSource.includes('/static/care/recruit.jpg'))
  assert.ok(joinSource.includes('careIcons.document'))
  assert.ok(joinSource.includes('/static/care/recruit-second.jpg'))
  assert.ok(joinSource.includes('/static/care/join-progress.svg'))

  const recruitA = read('mock/art/recruit.jpg')
  const recruitB = read('mock/art/recruit-second.jpg')
  const progressSvg = read('mock/art/join-progress.svg').toString('utf8')
  assert.equal(recruitA[0], 0xff)
  assert.equal(recruitA[1], 0xd8)
  assert.equal(recruitB[0], 0xff)
  assert.equal(recruitB[1], 0xd8)
  assert.ok(!recruitA.equals(recruitB), 'recruit-second.jpg must be distinct from recruit.jpg')
  assert.match(progressSvg, /<svg\b[^>]*viewBox=/)
})

test('B11 new application full flow trims name, keeps input on preview return, and submits cleanly', async () => {
  const { vm, state } = mountJoinScript({ second: true, open: true })
  vm.edit()
  vm.form.name = '  林清禾  '
  vm.selectRegion('北京')
  assert.equal(vm.form.scope, '')
  vm.selectScope('海淀区')
  vm.selectSkill('代取报告')
  await vm.proof()
  vm.onExpiryChange({ detail: { value: '2027-12-31' } })
  vm.toggleAgreed()

  vm.openPreview()
  assert.equal(vm.panel.value, true)
  assert.equal(state.hideKeyboardCount, 1)

  // Closing preview preserves all user input.
  vm.closePanel()
  assert.equal(vm.panel.value, false)
  assert.equal(vm.form.name, '  林清禾  ')
  assert.equal(vm.form.region, '北京')
  assert.equal(vm.form.scope, '海淀区')
  assert.equal(vm.form.skill, '代取报告')
  assert.equal(vm.form.material, '/tmp/fake-proof.jpg')
  assert.equal(vm.form.expiry, '2027-12-31')
  assert.equal(vm.form.agreed, true)

  // Reopen preview and submit.
  vm.openPreview()
  vm.submit()
  assert.equal(vm.step.value, '进度')
  assert.equal(vm.message.value, '')
  assert.equal(state.user.value.application.name, '林清禾')
  assert.equal(state.user.value.application.region, '北京')
  assert.equal(state.user.value.application.scope, '海淀区')
  assert.equal(state.user.value.application.skill, '代取报告')
  assert.equal(state.user.value.application.status, '审核中')
  assert.equal(state.user.value.application.note, undefined)
  assert.equal(state.user.value.sequence, 2)
})

test('B11 rejected resubmit reuses original id, clears stale note, resets proof/agreement, and works when closed', async () => {
  const original = {
    id: 'R8',
    name: '周明',
    region: '上海',
    scope: '徐汇区',
    skill: '就医陪诊',
    expiry: '2027-06-30',
    material: '/tmp/old.jpg',
    agreed: true,
    status: '已驳回',
    note: '材料不清晰，请重新提交技能证明',
    bound: true,
    disabled: false,
  }
  const { vm, state } = mountJoinScript({ second: true, open: false, application: original })
  assert.equal(vm.step.value, '进度')
  assert.equal(vm.closedForNew.value, false)

  vm.edit()
  assert.equal(vm.step.value, '申请')
  assert.equal(vm.form.name, '周明')
  assert.equal(vm.form.region, '上海')
  assert.equal(vm.form.scope, '徐汇区')
  assert.equal(vm.form.expiry, '2027-06-30')
  assert.equal(vm.form.material, false)
  assert.equal(vm.form.agreed, false)
  assert.equal(vm.form.id, undefined)
  assert.equal(vm.form.note, undefined)
  assert.equal(vm.form.status, undefined)

  // Cannot resubmit without selecting fresh proof and checking agreement.
  vm.openPreview()
  assert.equal(vm.panel.value, false)
  assert.equal(vm.errorField.value, 'material')

  await vm.proof()
  vm.toggleAgreed()
  vm.openPreview()
  assert.equal(vm.panel.value, true)
  vm.submit()

  assert.equal(vm.step.value, '进度')
  assert.equal(state.user.value.application.id, 'R8')
  assert.equal(state.user.value.application.status, '审核中')
  assert.equal(state.user.value.application.note, undefined)
  assert.equal(state.user.value.application.material, '/tmp/fake-proof.jpg')
})

test('B11 region and skill switches only clear dependent fields when actually changing', async () => {
  const { vm } = mountJoinScript({ second: true, open: true })
  vm.edit()
  vm.form.name = '陈念'
  vm.selectScope('徐汇区')

  // Re-tapping active region must not clear scope.
  vm.selectRegion('上海')
  assert.equal(vm.form.scope, '徐汇区')

  // Switching region clears old scope and rejects stale cross-region scope.
  vm.selectRegion('北京')
  assert.equal(vm.form.region, '北京')
  assert.equal(vm.form.scope, '')
  vm.selectScope('徐汇区')
  assert.equal(vm.form.scope, '')

  await vm.proof()
  vm.onExpiryChange({ detail: { value: '2027-10-01' } })

  // Re-tapping active skill must not clear proof or expiry.
  vm.selectSkill('就医陪诊')
  assert.equal(vm.form.material, '/tmp/fake-proof.jpg')
  assert.equal(vm.form.expiry, '2027-10-01')

  // Switching skill clears proof, expiry, and proofFailed flag.
  vm.onProofError()
  assert.equal(vm.proofFailed.value, true)
  vm.selectSkill('长者陪伴')
  assert.equal(vm.form.material, false)
  assert.equal(vm.form.expiry, '')
  assert.equal(vm.proofFailed.value, false)
})

test('B11 photo cancel preserves previous image and discards all stale async callbacks', async () => {
  const queue = []
  const { vm, state } = mountJoinScript({
    second: true,
    open: true,
    selectPhoto: () => {
      const d = deferred()
      queue.push(d)
      return d.promise
    },
  })
  vm.edit()

  // Initial pick succeeds.
  const p0 = vm.proof()
  queue[0].resolve('/tmp/initial.jpg')
  await p0
  assert.equal(vm.form.material, '/tmp/initial.jpg')

  // Cancel keeps existing photo.
  const pCancel = vm.proof()
  queue[1].resolve('')
  await pCancel
  assert.equal(vm.form.material, '/tmp/initial.jpg')

  // Stale callback after switching skill away and back must be discarded.
  const pStaleSkill = vm.proof()
  vm.selectSkill('代取报告')
  vm.selectSkill('就医陪诊')
  queue[2].resolve('/tmp/stale-skill.jpg')
  await pStaleSkill
  assert.equal(vm.form.material, false)

  // Overlapping picks: older pick resolving after newer pick must not overwrite.
  const pOlder = vm.proof()
  const pNewer = vm.proof()
  queue[4].resolve('/tmp/newer.jpg')
  await pNewer
  assert.equal(vm.form.material, '/tmp/newer.jpg')
  queue[3].resolve('/tmp/older.jpg')
  await pOlder
  assert.equal(vm.form.material, '/tmp/newer.jpg')

  // Stale callback resolving after account switch / valid=false must be discarded.
  const pAfterInvalid = vm.proof()
  state.valid.value = false
  queue[5].resolve('/tmp/after-invalid.jpg')
  await pAfterInvalid
  assert.equal(vm.form.material, '/tmp/newer.jpg')
})

test('B11 validation, clock-aware expiry, failed submit recovery, and error auto-clear', async () => {
  const { vm, state } = mountJoinScript({ second: true, open: true })
  vm.edit()

  // Blank/whitespace name
  vm.form.name = '   '
  vm.openPreview()
  assert.equal(vm.errorField.value, 'name')
  assert.equal(vm.message.value, '请填写申请人姓名')

  // Editing clears error automatically via sync watch.
  vm.form.name = '沈知意'
  assert.equal(vm.message.value, '')
  assert.equal(vm.errorField.value, '')

  // Missing scope
  vm.selectRegion('北京')
  vm.openPreview()
  assert.equal(vm.errorField.value, 'scope')
  vm.selectScope('朝阳区')

  // Missing proof
  vm.openPreview()
  assert.equal(vm.errorField.value, 'material')
  await vm.proof()

  // Missing expiry
  vm.openPreview()
  assert.equal(vm.errorField.value, 'expiry')

  // Today passes before midnight; fails after midnight advances businessTime.
  vm.onExpiryChange({ detail: { value: '2026-12-18' } })
  vm.toggleAgreed()
  assert.equal(vm.expiryExpired.value, false)
  vm.openPreview()
  assert.equal(vm.panel.value, true)
  vm.closePanel()

  state.nowMs = Date.parse('2026-12-19T00:05:00+08:00')
  assert.equal(vm.expiryExpired.value, true)
  vm.openPreview()
  assert.equal(vm.panel.value, false)
  assert.equal(vm.errorField.value, 'expiry')

  // Fix expiry, fail submit once, ensure inputs stay intact, then retry cleanly.
  vm.onExpiryChange({ detail: { value: '2027-01-31' } })
  state.fault = '提交失败'
  vm.openPreview()
  vm.submit()
  assert.equal(vm.panel.value, false)
  assert.equal(vm.step.value, '申请')
  assert.equal(vm.message.value, '提交失败，已保留资料，请重试')
  assert.equal(vm.form.name, '沈知意')
  assert.equal(vm.form.scope, '朝阳区')
  assert.equal(vm.form.material, '/tmp/fake-proof.jpg')
  assert.equal(vm.form.expiry, '2027-01-31')
  assert.equal(vm.form.agreed, true)

  vm.openPreview()
  vm.submit()
  assert.equal(vm.step.value, '进度')
  assert.equal(state.user.value.application.status, '审核中')
})

test('B11 prevents duplicate submit, blocks stale open page when closed, and clears state on invalid', async () => {
  // Duplicate submit creates only one application.
  const m1 = mountJoinScript({ second: true, open: true })
  m1.vm.edit()
  m1.vm.form.name = '许嘉禾'
  await m1.vm.proof()
  m1.vm.onExpiryChange({ detail: { value: '2027-05-01' } })
  m1.vm.toggleAgreed()
  m1.vm.openPreview()
  m1.vm.submit()
  m1.vm.submit()
  assert.equal(m1.state.user.value.sequence, 2)
  assert.equal(m1.state.user.value.application.id, 'R2')

  // Closing recruitment after entering B11 and opening confirmation modal must block submit.
  const m2 = mountJoinScript({ second: true, open: true })
  m2.vm.edit()
  m2.vm.form.name = '顾清扬'
  await m2.vm.proof()
  m2.vm.onExpiryChange({ detail: { value: '2027-05-01' } })
  m2.vm.toggleAgreed()
  m2.vm.openPreview()
  assert.equal(m2.vm.panel.value, true)
  m2.state.lab.open = false
  assert.equal(m2.vm.closedForNew.value, true)
  m2.vm.submit()
  assert.equal(m2.vm.panel.value, false)
  assert.equal(m2.vm.step.value, '申请')
  assert.equal(m2.vm.errorField.value, 'closed')
  assert.equal(m2.vm.message.value, '暂不接受新的申请')
  assert.equal(m2.state.user.value.application, null)

  // Preview on stale closed page is also blocked.
  m2.vm.openPreview()
  assert.equal(m2.vm.panel.value, false)
  assert.equal(m2.vm.errorField.value, 'closed')

  // Invalidating account closes open modal and clears transient errors.
  m2.vm.panel.value = true
  m2.state.valid.value = false
  assert.equal(m2.vm.panel.value, false)
  assert.equal(m2.vm.message.value, '')
  assert.equal(m2.vm.errorField.value, '')
  assert.equal(m2.vm.submitting.value, false)
})
