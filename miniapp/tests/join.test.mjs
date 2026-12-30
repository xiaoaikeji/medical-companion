import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { canApply, localAccount, submitApplication, switchable } from '../utils/family.js'
import { localTime } from '../utils/format.js'

const read = (path) => readFileSync(new URL('../' + path, import.meta.url))
const joinSource = read('pages/join/index.vue').toString('utf8')
  .replace(/<!-- #ifndef PEIZHEN_PREVIEW -->[\s\S]*?<!-- #endif -->/g, '')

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
  third = false,
  open = true,
  application = null,
  valid = true,
  allowedOverride,
  nowMs = Date.parse('2026-12-18T10:00:00+08:00'),
  selectPhoto = async () => '/tmp/fake-proof.jpg',
} = {}) {
  const scriptMatch = joinSource.match(/<script setup>([\s\S]*?)<\/script>/)
  assert.ok(scriptMatch, 'join/index.vue must contain <script setup>')
  const body = scriptMatch[1]
    .replace(/^[ \t]*\/\/ #ifndef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*\/\/ #endif.*$/gm, '').replace(/^import .*$/gm, '')
  const { ref, reactive, computed, watch } = createSyncVue()

  const state = {
    toasts: [],
    scrolls: [],
    hideKeyboardCount: 0,
    roleChangedCalls: [],
    fault: '',
    nowMs,
    secondAppearance: ref(second),
    valid: ref(valid),
    user: ref(localAccount('demo')),
    lab: reactive({ open }),
    allowed:
      allowedOverride === undefined
        ? computed(() => switchable(state.user.value?.application, state.user.value))
        : ref(allowedOverride),
  }
  state.user.value.application = application

  const context = {
    selectPhoto,
    careIcons: { document: '/static/care/document.png' },
    secondAppearance: state.secondAppearance,
    thirdAppearance: ref(third),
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
    changeRole: (toStaff) => {
      state.roleChanged = toStaff
      state.roleChangedCalls.push(toStaff)
    },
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
      '\n;({ REGIONS, SKILLS, scopes, requirements, REVIEW_OPTIONS, SECOND_REVIEW_OPTIONS, application, step, secondIntro, secondApply, secondProgress, isResubmit, closedForNew, pageTitle, form, message, errorField, focused, submitting, switching, proofFailed, expiryExpired, hasProofImage, regionSummary, progressState, reviewIndex, currentPreviewLabel, panel, selectRegion, selectScope, selectSkill, proof, onProofError, onExpiryChange, toggleAgreed, openProgress, edit, validateForm, openPreview, closePanel, submit, enterWorkbench, review })',
    context,
  )
  return { vm, state }
}

const deferred = () => {
  let resolve
  const promise = new Promise((res) => { resolve = res })
  return { promise, resolve }
}

test('B10, B11, and B12 scope care-second, page classes, and header inverse strictly', () => {
  const { vm, state } = mountJoinScript({ second: true, open: true })
  assert.equal(vm.step.value, '说明')
  assert.equal(vm.secondIntro.value, true)
  assert.equal(vm.secondApply.value, false)
  assert.equal(vm.secondProgress.value, false)
  assert.equal(vm.pageTitle.value, '服务人员入驻')

  // Moving to B11 (申请) turns off secondIntro and enables secondApply only.
  vm.edit()
  assert.equal(vm.step.value, '申请')
  assert.equal(vm.secondIntro.value, false)
  assert.equal(vm.secondApply.value, true)
  assert.equal(vm.secondProgress.value, false)
  assert.equal(vm.pageTitle.value, '入驻申请')

  // Returning to 说明 restores secondIntro and turns off secondApply.
  vm.step.value = '说明'
  assert.equal(vm.secondIntro.value, true)
  assert.equal(vm.secondApply.value, false)
  assert.equal(vm.secondProgress.value, false)

  // Closing recruitment disables all B scopes so closed empty state keeps original styling.
  state.lab.open = false
  assert.equal(vm.secondIntro.value, false)
  assert.equal(vm.secondApply.value, false)
  assert.equal(vm.secondProgress.value, false)

  // Reopening then switching to appearance A disables all B scopes.
  state.lab.open = true
  state.secondAppearance.value = false
  assert.equal(vm.secondIntro.value, false)
  vm.edit()
  assert.equal(vm.secondApply.value, false)
  assert.equal(vm.secondProgress.value, false)

  // Existing application opens directly in B12 (进度) with secondProgress enabled on B only.
  const applied = mountJoinScript({
    second: true,
    open: true,
    application: { id: 'R10', name: '林某', region: '上海', scope: '全市', skill: '就医陪诊', status: '审核中', bound: true },
  })
  assert.equal(applied.vm.step.value, '进度')
  assert.equal(applied.vm.secondIntro.value, false)
  assert.equal(applied.vm.secondApply.value, false)
  assert.equal(applied.vm.secondProgress.value, true)
  assert.equal(applied.vm.pageTitle.value, '申请进度')
  applied.state.secondAppearance.value = false
  assert.equal(applied.vm.secondProgress.value, false)

  // Rejected resubmit updates title only on appearance B and switches scope from B12 to B11.
  const rejected = mountJoinScript({
    second: true,
    open: false,
    application: { id: 'R12', name: '林某', region: '上海', scope: '全市', skill: '就医陪诊', status: '已驳回', note: '请补交清晰证明' },
  })
  assert.equal(rejected.vm.secondProgress.value, true)
  rejected.vm.edit()
  assert.equal(rejected.vm.secondApply.value, true)
  assert.equal(rejected.vm.secondProgress.value, false)
  assert.equal(rejected.vm.isResubmit.value, true)
  assert.equal(rejected.vm.pageTitle.value, '修改并补交')
  rejected.state.secondAppearance.value = false
  assert.equal(rejected.vm.pageTitle.value, '入驻申请')

  // Template bindings must use secondIntro / secondApply / secondProgress (never raw secondAppearance).
  const template = joinSource.match(/<template>([\s\S]*)<\/template>/)?.[1] || ''
  assert.match(template, /'care-second':\s*secondIntro \|\| secondApply \|\| secondProgress/)
  assert.match(template, /'b-join-page':\s*secondIntro/)
  assert.match(template, /'b-apply-page':\s*secondApply/)
  assert.match(template, /'b-progress-page':\s*secondProgress/)
  assert.match(template, /:inverse="!\(thirdAppearance \|\| secondIntro \|\| secondApply \|\| secondProgress\)"/)
  assert.match(template, /<template v-if="secondIntro">/)
  assert.match(template, /<template v-if="secondApply \|\| thirdAppearance">/)
  assert.match(template, /<template v-if="secondProgress">/)
  assert.doesNotMatch(template, /secondAppearance/)

  // A application branch keeps original classes and preview behavior.
  const applySection = template.match(/<template v-else-if="step === '申请'">([\s\S]*?)<template v-else-if="application">/)?.[1] || ''
  const legacyIdx = applySection.lastIndexOf('<template v-else>')
  assert.ok(legacyIdx > 0, 'legacy A apply branch must exist')
  const legacyApply = applySection.slice(legacyIdx)
  assert.match(legacyApply, /class="bc-card"/)
  assert.match(legacyApply, /class="bc-row proof proof-slot"/)
  assert.match(legacyApply, /@tap="panel = true"/)
  assert.match(legacyApply, /<custom-panel v-if="panel" title="确认申请"/)

  // A progress branch keeps original markup and REVIEW_OPTIONS untouched.
  const progressSection = template.match(/<template v-else-if="application">([\s\S]*?)<custom-page-status/)?.[1] || ''
  const legacyProgIdx = progressSection.lastIndexOf('<template v-else>')
  assert.ok(legacyProgIdx > 0, 'legacy A progress branch must exist')
  const legacyProg = progressSection.slice(legacyProgIdx)
  assert.match(legacyProg, /class="bc-hero"/)
  assert.match(legacyProg, /class="bc-card"/)
  assert.match(legacyProg, /:range="REVIEW_OPTIONS"/)
  assert.match(legacyProg, /@tap="valid && changeRole\(true\)"/)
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
  assert.equal(vm.form.material, false)
  assert.equal(vm.form.name, '')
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

test('B12 template expresses each field once, never mixes audit status into skill, and forbids fabricated timelines', () => {
  const template = joinSource.match(/<template>([\s\S]*)<\/template>/)?.[1] || ''
  const b12Section = template.match(/<template v-if="secondProgress">([\s\S]*?)<template v-else>/)?.[1] || ''
  assert.ok(b12Section.length > 0, 'B12 template branch must exist')

  for (const expr of ['application.id', 'application.name', 'regionSummary', 'application.skill', 'application.expiry']) {
    const escaped = expr.replace('.', '\\.')
    const rendered = b12Section.match(new RegExp(`\\{\\{\\s*${escaped}(?:\\s*\\|\\|[^}]*)?\\s*\\}\\}`, 'g')) || []
    assert.equal(rendered.length, 1, `expected ${expr} rendered once in B12, got ${rendered.length}`)
  }

  // Must never print application.status inside the B12 template (avoids confusing skill with audit status).
  assert.doesNotMatch(b12Section, /application\.status/)
  assert.match(b12Section, /仅用于静态预览切换状态，非正式操作/)
  assert.doesNotMatch(
    joinSource,
    /工作日|小时内|天内|初审|复审|终审|优先派单|认证通过|已获认证/,
  )
})

test('B12 covers all review and eligibility states with strict priority and closed-recruitment rules', () => {
  // 1. 审核中 (open & closed): no revise, no enter, no duplicate apply.
  const pending = mountJoinScript({
    second: true,
    open: true,
    application: { id: 'R20', name: '林清禾', region: '上海', scope: '徐汇区', skill: '就医陪诊', status: '审核中', bound: true },
  })
  assert.equal(pending.vm.progressState.value.key, 'pending')
  assert.equal(pending.vm.progressState.value.canRevise, false)
  assert.equal(pending.vm.progressState.value.canEnter, false)
  assert.equal(pending.vm.progressState.value.hasAction, false)
  assert.match(pending.vm.progressState.value.next, /无需重复提交/)
  pending.vm.edit()
  assert.equal(pending.vm.step.value, '进度')
  pending.state.lab.open = false
  assert.match(pending.vm.progressState.value.next, /已关闭新入驻/)
  assert.equal(pending.vm.reviewIndex.value, 5)
  assert.equal(pending.vm.currentPreviewLabel.value, '审核中')

  // 2. 已驳回 (open & closed): displays reason (or fallback) and opens original B11.
  const rejected = mountJoinScript({
    second: true,
    open: false,
    application: { id: 'R21', name: '周明', region: '北京', scope: '海淀区', skill: '代取报告', status: '已驳回', note: '' },
  })
  assert.equal(rejected.vm.progressState.value.key, 'rejected')
  assert.equal(rejected.vm.progressState.value.canRevise, true)
  assert.equal(rejected.vm.progressState.value.canEnter, false)
  assert.equal(rejected.vm.progressState.value.hasAction, true)
  assert.equal(rejected.vm.progressState.value.rejectNote, '请按审核意见修改资料后重新提交。')
  assert.match(rejected.vm.progressState.value.next, /修改并补交/)
  rejected.state.user.value.application.note = '证明边角裁剪不清'
  assert.equal(rejected.vm.progressState.value.rejectNote, '证明边角裁剪不清')
  rejected.vm.edit()
  assert.equal(rejected.vm.step.value, '申请')
  // Repeated edit() while already in B11 must not reset typed draft fields.
  rejected.vm.form.name = '周明已改'
  rejected.vm.edit()
  assert.equal(rejected.vm.form.name, '周明已改')

  // 3. 通过待绑定: explicitly states binding is required, blocks entering workbench.
  const unbound = mountJoinScript({
    second: true,
    open: true,
    application: { id: 'R22', name: '许嘉禾', region: '上海', scope: '浦东新区', skill: '长者陪伴', status: '已通过', bound: false },
  })
  assert.equal(unbound.vm.progressState.value.key, 'unbound')
  assert.equal(unbound.vm.progressState.value.canEnter, false)
  assert.equal(unbound.vm.progressState.value.hasAction, false)
  assert.match(unbound.vm.progressState.value.reason, /核实绑定/)
  unbound.vm.enterWorkbench()
  assert.equal(unbound.state.roleChangedCalls.length, 0)
  assert.deepEqual(unbound.state.toasts, ['当前不具备服务人员资格'])

  // 4. 可进入工作台: allowed true, calls changeRole(true) once, blocks duplicate tap.
  const ready = mountJoinScript({
    second: true,
    open: true,
    application: { id: 'R23', name: '陈念', region: '北京', scope: '全市', skill: '就医陪诊', status: '已通过', bound: true, rest: false },
  })
  assert.equal(ready.vm.progressState.value.key, 'ready')
  assert.equal(ready.vm.progressState.value.canEnter, true)
  assert.equal(ready.vm.progressState.value.hasAction, true)
  ready.vm.enterWorkbench()
  ready.vm.enterWorkbench()
  assert.deepEqual(ready.state.roleChangedCalls, [true])
  assert.equal(ready.vm.switching.value, true)

  // 5. 休息中: allowed true, explains no auto-accepting orders, can enter workbench.
  const resting = mountJoinScript({
    second: true,
    open: true,
    application: { id: 'R24', name: '沈知意', region: '上海', scope: '全市', skill: '就医陪诊', status: '已通过', bound: true, rest: true },
  })
  assert.equal(resting.vm.progressState.value.key, 'rest')
  assert.equal(resting.vm.progressState.value.canEnter, true)
  assert.match(resting.vm.progressState.value.reason, /不会自动接单/)
  resting.vm.enterWorkbench()
  assert.deepEqual(resting.state.roleChangedCalls, [true])

  // 6. 人员停用 overrides 已通过 / 休息中 / 已驳回 / 待绑定.
  for (const base of [
    { status: '已通过', bound: true, rest: false },
    { status: '已通过', bound: true, rest: true },
    { status: '已驳回', bound: true, note: '旧驳回' },
    { status: '已通过', bound: false },
  ]) {
    const disabled = mountJoinScript({
      second: true,
      open: true,
      application: { id: 'R25', name: '顾清扬', region: '上海', scope: '全市', skill: '就医陪诊', disabled: true, ...base },
    })
    assert.equal(disabled.vm.progressState.value.key, 'disabled')
    assert.equal(disabled.vm.progressState.value.title, '人员已停用')
    assert.equal(disabled.vm.progressState.value.canRevise, false)
    assert.equal(disabled.vm.progressState.value.canEnter, false)
    assert.equal(disabled.vm.progressState.value.hasAction, false)
    disabled.vm.edit()
    assert.equal(disabled.vm.step.value, '进度')
    disabled.vm.enterWorkbench()
    assert.equal(disabled.state.roleChangedCalls.length, 0)
  }

  // 7. 档案不可用 (deleted) overrides all.
  const deleted = mountJoinScript({
    second: true,
    open: true,
    application: { id: 'R26', name: '叶青', region: '北京', scope: '朝阳区', status: '已通过', bound: true, deleted: true },
  })
  assert.equal(deleted.vm.progressState.value.key, 'deleted')
  assert.equal(deleted.vm.progressState.value.hasAction, false)
  assert.equal(deleted.vm.currentPreviewLabel.value, '档案不可用')
  deleted.vm.edit()
  assert.equal(deleted.vm.step.value, '进度')
  deleted.vm.enterWorkbench()
  assert.equal(deleted.state.roleChangedCalls.length, 0)

  // 8. 已通过 + bound + allowed=false (e.g. account closed or owner mismatch).
  const ineligible = mountJoinScript({
    second: true,
    open: true,
    allowedOverride: false,
    application: { id: 'R27', name: '温舒', region: '上海', scope: '全市', status: '已通过', bound: true },
  })
  assert.equal(ineligible.vm.progressState.value.key, 'ineligible')
  assert.equal(ineligible.vm.progressState.value.hasAction, false)
  assert.equal(ineligible.vm.currentPreviewLabel.value, '切换状态')
  ineligible.vm.enterWorkbench()
  assert.equal(ineligible.state.roleChangedCalls.length, 0)
})

test('B12 preview switcher resets mutually exclusive flags, handles missing optional fields, and guards invalid accounts', () => {
  const { vm, state } = mountJoinScript({
    second: true,
    open: true,
    application: { id: 'R30', name: '陈老师', region: '上海', scope: '' },
  })
  assert.equal(vm.regionSummary.value, '上海')
  assert.equal(vm.application.value.skill, undefined)

  // Cycle through preview options 4 (disabled) -> 0 (rejected) -> 1 (unbound) -> 2 (ready) -> 3 (rest) -> 5 (pending).
  vm.review({ detail: { value: 4 } })
  assert.equal(vm.progressState.value.key, 'disabled')
  assert.equal(vm.reviewIndex.value, 4)

  vm.review({ detail: { value: 0 } })
  assert.equal(vm.progressState.value.key, 'rejected')
  assert.equal(state.user.value.application.disabled, false)
  assert.equal(vm.progressState.value.rejectNote, '材料不清晰，请重新提交技能证明')

  vm.review({ detail: { value: 1 } })
  assert.equal(vm.progressState.value.key, 'unbound')
  assert.equal(state.user.value.application.note, undefined)

  vm.review({ detail: { value: 2 } })
  assert.equal(vm.progressState.value.key, 'ready')

  vm.review({ detail: { value: 3 } })
  assert.equal(vm.progressState.value.key, 'rest')

  vm.review({ detail: { value: 5 } })
  assert.equal(vm.progressState.value.key, 'pending')
  assert.equal(state.user.value.application.rest, false)
  assert.equal(state.user.value.application.note, undefined)

  // Account switch / invalidation resets switching and blocks all B12 actions.
  vm.review({ detail: { value: 2 } })
  vm.switching.value = true
  state.valid.value = false
  assert.equal(vm.switching.value, false)
  vm.review({ detail: { value: 0 } })
  assert.equal(state.user.value.application.status, '已通过')
  vm.enterWorkbench()
  vm.edit()
  assert.equal(state.roleChangedCalls.length, 0)
  assert.equal(vm.step.value, '进度')
})

const rejectedForm = (id = 'R1') => ({
  id, name: '顾言', region: '上海', scope: '全市', skill: '就医陪诊', expiry: '2028-01-01',
  status: '已驳回', bound: true, note: '请补交证明',
})

test('B11/B12 旧确认无法复活原档、覆盖同账号另一份申请或在原申请移除后新建', async () => {
  for (const second of [true, false]) {
    for (const change of [
      a => { a.application.disabled = true },
      a => { a.application.deleted = true },
      a => { a.application.accountDisabled = true },
      a => { a.application.status = '审核中' },
      a => { a.application.user = 'other' },
      a => { a.application.bound = false },
      a => { a.application.id = 'R9' },
      a => { a.application = rejectedForm('R9') },
      a => { a.application = rejectedForm() },
      a => { a.application = null },
      a => { a.disabled = true },
    ]) {
      const { vm, state } = mountJoinScript({ second, application: rejectedForm() })
      vm.edit()
      vm.form.name = '旧页修改'
      await vm.proof()
      vm.toggleAgreed()
      vm.openPreview()
      assert.equal(vm.panel.value, true)
      const account = state.user.value
      change(account)
      const before = JSON.stringify(account)
      vm.submit()
      assert.equal(JSON.stringify(account), before, String(change))
      assert.equal(vm.panel.value, false)
      assert.equal(vm.form.material, false)
      assert.ok(state.toasts.some(text => text.includes('最新进度')))
    }
  }
})

test('B11 新申请中途已有原单，或换号后迟到的证明与确认均失效', async () => {
  for (const swap of [false, true]) {
    const photo = deferred()
    const { vm, state } = mountJoinScript({ selectPhoto: () => photo.promise })
    vm.edit()
    vm.form.name = '甲'
    const request = vm.proof()
    if (swap) state.user.value = localAccount('other')
    else state.user.value.application = rejectedForm('R9')
    photo.resolve('/tmp/late.jpg')
    await request
    assert.equal(vm.form.material, false)
    assert.equal(vm.form.name, '')
    vm.openPreview()
    assert.equal(vm.panel.value, false)
    assert.equal(state.user.value.application?.id, swap ? undefined : 'R9')
  }
  const { vm, state } = mountJoinScript()
  vm.edit()
  Object.assign(vm.form, rejectedForm(), { agreed: true, material: true })
  vm.openPreview()
  assert.equal(vm.panel.value, true)
  state.user.value.application = rejectedForm('R9')
  vm.submit()
  assert.equal(state.user.value.application.status, '已驳回')
})

test('共用写入口核实账号与原记录，停用后恢复也不能重用上次打开的表单', async () => {
  const { vm, state } = mountJoinScript({ application: rejectedForm() })
  const a = state.user.value
  const source = { account: a, owner: a.id, record: a.application, id: 'R1' }
  const data = { ...rejectedForm(), agreed: true, material: true }
  vm.edit()
  a.application.disabled = true
  assert.ok(submitApplication(a, data, true))
  a.application.disabled = false
  vm.openPreview()
  assert.equal(vm.step.value, '进度')
  a.application = rejectedForm('R9')
  assert.ok(submitApplication(a, data, true, state.nowMs, source))
  assert.equal(a.application.id, 'R9')
  assert.equal(a.application.status, '已驳回')
})

test('C 从本人进度查空记录、提交和原号补交，不经手机号查询或新开申请', async () => {
  const { vm, state } = mountJoinScript({ second: false, third: true })
  vm.openProgress()
  assert.equal(vm.step.value, '进度')
  assert.equal(vm.progressState.value, null)
  vm.edit()
  vm.form.name = '小林'
  vm.selectRegion('北京')
  assert.equal(vm.form.scope, '')
  vm.selectScope('海淀区')
  vm.selectSkill('代取报告')
  await vm.proof()
  vm.onExpiryChange({ detail: { value: '2028-12-01' } })
  vm.openPreview()
  assert.equal(vm.errorField.value, 'agreed')
  vm.toggleAgreed()
  vm.openPreview()
  vm.closePanel()
  assert.equal(vm.application.value, null)
  vm.openPreview()
  vm.submit()
  vm.submit()
  assert.equal(vm.progressState.value.key, 'pending')
  assert.equal(vm.regionSummary.value, '北京 · 海淀区')
  const id = vm.application.value.id
  state.lab.open = false
  vm.review({ detail: { value: 0 } })
  vm.edit()
  assert.equal(vm.pageTitle.value, '修改并补交')
  assert.equal(vm.form.material, false)
  assert.equal(vm.form.agreed, false)
  await vm.proof()
  vm.toggleAgreed()
  vm.openPreview()
  vm.submit()
  assert.equal(vm.application.value.id, id)
  assert.equal(vm.progressState.value.key, 'pending')
  vm.review({ detail: { value: 1 } })
  vm.enterWorkbench()
  assert.deepEqual(state.roleChangedCalls, [])
  vm.review({ detail: { value: 3 } })
  vm.enterWorkbench()
  assert.deepEqual(state.roleChangedCalls, [true])
  assert.equal(vm.application.value.rest, true)
})

test('C 换号、停用或关闭新入驻后旧确认不能写入', async () => {
  for (const change of [s => { s.user.value = localAccount('other') }, s => { s.valid.value = false }, s => { s.lab.open = false }]) {
    const { vm, state } = mountJoinScript({ second: false, third: true })
    const before = state.user.value
    vm.edit()
    Object.assign(vm.form, { name: '模拟申请人', expiry: '2028-01-01', agreed: true, material: true })
    vm.openPreview()
    assert.equal(vm.panel.value, true)
    change(state)
    vm.submit()
    assert.equal(before.application, null)
    assert.equal(state.user.value.application, null)
    assert.equal(vm.panel.value, false)
  }
})
