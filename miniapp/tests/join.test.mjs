import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { canApply, localAccount, submitApplication, switchable } from '../utils/family.js'

const read = (path) => readFileSync(new URL('../' + path, import.meta.url))
const joinSource = read('pages/join/index.vue').toString('utf8')

function mountJoinScript({ second = true, open = true, application = null, valid = true } = {}) {
  const scriptMatch = joinSource.match(/<script setup>([\s\S]*?)<\/script>/)
  assert.ok(scriptMatch, 'join/index.vue must contain <script setup>')
  const body = scriptMatch[1].replace(/^import .*$/gm, '')

  const state = {
    toasts: [],
    scrolls: [],
    fault: '',
    secondAppearance: { value: second },
    valid: { value: valid },
    user: { value: localAccount('demo') },
    lab: { open },
    allowed: { value: false },
  }
  state.user.value.application = application

  const ref = (v) => ({ value: v })
  const reactive = (obj) => obj
  const computed = (fn) => ({ get value() { return fn() } })

  const context = {
    selectPhoto: async () => '/tmp/fake-proof.jpg',
    careIcons: { document: '/static/care/document.png' },
    secondAppearance: state.secondAppearance,
    ref,
    computed,
    reactive,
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
    submitApplication,
    uni: { pageScrollTo: (opts) => state.scrolls.push(opts) },
  }

  const vm = runInNewContext(
    body + '\n;({ requirements, application, step, secondIntro, form, message, panel, openProgress, edit, submit, review })',
    context,
  )
  return { vm, state }
}

test('B10 scopes care-second, b-join-page and header inverse strictly to appearance B open intro', () => {
  const { vm, state } = mountJoinScript({ second: true, open: true })
  assert.equal(vm.step.value, '说明')
  assert.equal(vm.secondIntro.value, true)

  // Moving to B11 (申请) turns off secondIntro so B11 keeps original styling and inverse header.
  vm.edit()
  assert.equal(vm.step.value, '申请')
  assert.equal(vm.secondIntro.value, false)

  // Returning to 说明 restores secondIntro while open and on appearance B.
  vm.step.value = '说明'
  assert.equal(vm.secondIntro.value, true)

  // Closing recruitment disables secondIntro so closed empty state keeps original styling.
  state.lab.open = false
  assert.equal(vm.secondIntro.value, false)

  // Reopening then switching to appearance A disables secondIntro.
  state.lab.open = true
  state.secondAppearance.value = false
  assert.equal(vm.secondIntro.value, false)

  // Existing application opens directly in B12 (进度) with secondIntro === false even on appearance B.
  const applied = mountJoinScript({
    second: true,
    open: true,
    application: { id: 'R10', name: '林某', region: '上海', scope: '全市', skill: '就医陪诊', status: '审核中', bound: true },
  })
  assert.equal(applied.vm.step.value, '进度')
  assert.equal(applied.vm.secondIntro.value, false)

  // Template bindings must use secondIntro exclusively (never raw secondAppearance).
  const template = joinSource.match(/<template>([\s\S]*)<\/template>/)?.[1] || ''
  assert.match(template, /'care-second':\s*secondIntro/)
  assert.match(template, /'b-join-page':\s*secondIntro/)
  assert.match(template, /:inverse="!secondIntro"/)
  assert.match(template, /<template v-if="secondIntro">/)
  assert.doesNotMatch(template, /secondAppearance/)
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

  // Appearance A keeps original illustration and icon; B uses dedicated assets.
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
