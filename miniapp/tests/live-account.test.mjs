import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { createSessionClient } from '../request/session.js'

const accountPageFile = 'pages/ucenter/account.vue'
const liveLogicFile = 'pages/ucenter/live-account.js'
const liveViewFile = 'pages/ucenter/components/live_account.vue'

function source(file, preview = false) {
  const text = readFileSync(new URL('../' + file, import.meta.url), 'utf8')
  const remove = preview ? 'ifndef' : 'ifdef'
  return text.replace(
    new RegExp('^[ \\t]*(?://|<!--|/\\*) #' + remove +
      ' PEIZHEN_PREVIEW[\\s\\S]*?^[ \\t]*(?://|<!--|/\\*) #endif.*$', 'gm'),
    ''
  )
}

function evaluateModule(file, context, names) {
  const text = readFileSync(new URL('../' + file, import.meta.url), 'utf8')
    .replace(/^[ \t]*\/\/ #ifdef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*\/\/ #endif.*$/gm, '')
    .replace(/^import [\s\S]*? from '[^']+'[ \t]*$/gm, '')
    .replace(/^export \{.*$/gm, '')
    .replace(/^export /gm, '')
  return runInNewContext(text + '\n;({' + names + '})', { ...context }, { filename: file })
}

function evaluateVue(file, context, names) {
  const code = source(file)
    .split('</script>')[0]
    .replace('<script setup>', '')
    .replace(/^import .*$/gm, '')
    .replace(/^export /gm, '')
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: file })
}

function createSyncVue() {
  let activeEffect = null
  const effects = new Set()

  function notify(subs) {
    for (const fn of [...subs]) fn()
  }

  function ref(initial) {
    const subs = new Set()
    let current = initial
    return {
      __v_isRef: true,
      get value() {
        if (activeEffect) subs.add(activeEffect)
        return current
      },
      set value(next) {
        if (Object.is(current, next)) return
        current = next
        notify(subs)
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

  function readSource(src) {
    if (typeof src === 'function') return src()
    if (Array.isArray(src)) return src.map(readSource)
    return src?.value
  }

  function watch(src, cb) {
    let running = false
    let prevVal
    const runner = () => {
      if (running) return
      running = true
      const prevEffect = activeEffect
      activeEffect = runner
      let nextVal
      try {
        nextVal = readSource(src)
      } finally {
        activeEffect = prevEffect
      }
      const changed = Array.isArray(src)
        ? nextVal.some((item, idx) => !Object.is(item, prevVal?.[idx]))
        : !Object.is(nextVal, prevVal)
      const oldVal = prevVal
      prevVal = Array.isArray(nextVal) ? [...nextVal] : nextVal
      try {
        if (changed) cb(nextVal, oldVal)
      } finally {
        running = false
      }
    }
    const prevEffect = activeEffect
    activeEffect = runner
    try {
      const initial = readSource(src)
      prevVal = Array.isArray(initial) ? [...initial] : initial
    } finally {
      activeEffect = prevEffect
    }
    effects.add(runner)
    return () => effects.delete(runner)
  }

  return { ref, shallowRef: ref, computed, watch }
}

const credential = (user_no, token = 'tok-' + user_no) => ({
  token,
  logout_token: 'logout-' + user_no,
  expires_at: new Date(Date.now() + 3600000).toISOString(),
  user_no,
})

const ok = data => ({ statusCode: 200, data })
const expired = () => ({ statusCode: 401, data: { code: 'session_expired', message: '登录已过期' } })
const plain = value => JSON.parse(JSON.stringify(value))
const wait = ms => new Promise(resolve => setTimeout(resolve, ms))

function delayed(reply) {
  let sent
  let release
  const started = new Promise(resolve => { sent = resolve })
  const response = new Promise(resolve => { release = () => resolve(reply) })
  return {
    started,
    release,
    handler: () => {
      sent()
      return response
    },
  }
}

const makeProfile = (overrides = {}) => ({
  user_no: '10000001',
  nickname: '林先生',
  display_name: '林先生',
  avatar_url: 'https://cdn.example.invalid/avatar-old.png',
  mobile: '13800138001',
  ...overrides,
})

function createHarness({
  owner = '10000001',
  saved = credential(owner),
  replies = [],
  canReview = true,
  reviewTimeoutMs = 25,
  appearance = 'A',
  appId = 'testA',
  storageWritable = true,
  navigateToFail = false,
  switchTabFail = false,
} = {}) {
  const vue = createSyncVue()
  const app = vue.ref(appId)
  const configurationStatus = vue.ref('ready')
  const calls = []
  const toasts = []
  const navCalls = []
  const storage = { value: saved ? plain(saved) : null, writable: storageWritable }
  const hooks = { show: null, hide: null, unload: null }
  const flags = { navigateToFail, switchTabFail }

  async function nextReply(options) {
    if (!replies.length) throw new Error('offline')
    const item = replies.shift()
    const response = typeof item === 'function' ? await item(options) : item
    if (response instanceof Error) throw response
    return response
  }

  const uni = {
    getAccountInfoSync: () => ({ miniProgram: { appId: app.value } }),
    getStorageSync: () => storage.value,
    setStorageSync: (_, data) => {
      if (!storage.writable) throw new Error('storage full')
      storage.value = plain(data)
    },
    removeStorageSync: () => {
      if (!storage.writable) throw new Error('storage locked')
      storage.value = null
    },
    login: async () => ({ code: 'wx-login-code' }),
    canIUse: feature => feature === 'input.bindnicknamereview' && canReview,
    showToast: opts => toasts.push(opts),
    navigateTo: opts => {
      navCalls.push({ method: 'navigateTo', url: opts.url })
      if (flags.navigateToFail) opts.fail?.({ errMsg: 'navigateTo:fail' })
      else opts.success?.()
    },
    switchTab: opts => {
      navCalls.push({ method: 'switchTab', url: opts.url })
      if (flags.switchTabFail) opts.fail?.({ errMsg: 'switchTab:fail' })
      else opts.success?.()
    },
    reLaunch: opts => {
      navCalls.push({ method: 'reLaunch', url: opts.url })
      opts.success?.()
    },
    async request(options) {
      calls.push({ kind: 'request', ...options })
      return nextReply(options)
    },
    async uploadFile(options) {
      calls.push({ kind: 'uploadFile', ...options })
      const response = await nextReply(options)
      return {
        statusCode: response.statusCode,
        data: typeof response.data === 'string' ? response.data : JSON.stringify(response.data),
      }
    },
  }

  const api = evaluateModule(
    'config/api.js',
    { process: { env: { VITE_PEIZHEN_API_ORIGIN: 'https://account.invalid' } } },
    'API_ORIGIN, buildApiUrl'
  )
  const parts = evaluateModule('request/photo-parts.js', { uni }, 'photoParts')
  const http = evaluateModule('request/http.js', { ...api, ...parts, uni }, 'wechatAppId, requestApp')
  const session = evaluateModule(
    'store/session.js',
    {
      ...api,
      ...http,
      uni,
      ref: vue.ref,
      configurationStatus,
      onAppDisabled() {},
      pauseApp: () => { configurationStatus.value = 'disabled' },
      createSessionClient,
      deviceContext: () => ({}),
      createEntryQueue: () => ({ activate() {}, pruneSessions() {}, leave() {} }),
    },
    'signedIn, profile, sessionEndReason, unverifiedRenewals, isSessionAppCurrent, readProfile, updateProfile, bindPhone, signOut, demoMode'
  )

  const checkAppAccess = async () => {
    if (configurationStatus.value === 'loading') configurationStatus.value = 'ready'
  }

  const live = evaluateModule(
    liveLogicFile,
    {
      ...vue,
      onShow: cb => { hooks.show = cb },
      onHide: cb => { hooks.hide = cb },
      onUnload: cb => { hooks.unload = cb },
      configurationStatus,
      ...session,
      checkAppAccess,
      uni,
      setTimeout,
      clearTimeout,
    },
    'EMPTY_ACCOUNT, useLiveAccount'
  )

  const ui = evaluateVue(
    accountPageFile,
    {
      secondAppearance: vue.ref(appearance === 'B'),
      thirdAppearance: vue.ref(appearance === 'C'),
      useLiveAccount: (opts = {}) => live.useLiveAccount({ reviewTimeoutMs, ...opts }),
    },
    'ready,keepLiveMounted,viewAccount,statusView,renderKey,inputKey,nicknameDraft,nicknameLength,nicknameError,reviewing,queuedSave,nicknameReviewed,canSaveNickname,savingNickname,avatarBusy,phoneBusy,signingOut,avatarDisabled,nicknameInputDisabled,phoneDisabled,logoutDisabled,closureDisabled,notice,noticeTone,logoutConfirmOpen,onNicknameInput,onNicknameFocus,onNicknameBlur,onNicknameReview,saveNickname,chooseAvatar,authorizePhone,onPhoneDenied,onPhoneFailed,requestLogout,cancelLogout,confirmLogout,openClosure,onStatusAction'
  )

  const pathOf = call => call.url.split('/testA/')[1]
  return {
    ...session,
    ...ui,
    app,
    configurationStatus,
    storage,
    flags,
    calls,
    toasts,
    navCalls,
    show: () => hooks.show?.(),
    hide: () => hooks.hide?.(),
    unload: () => hooks.unload?.(),
    paths: () => calls.map(c => c.kind + ':' + (c.method || 'POST') + ':' + pathOf(c)),
    profileGets: () => calls.filter(c => c.kind === 'request' && c.method === 'GET' && pathOf(c) === 'me'),
    nicknamePuts: () => calls.filter(c => c.kind === 'request' && c.method === 'PUT' && pathOf(c) === 'me'),
    avatarUploads: () => calls.filter(c => c.kind === 'uploadFile' && pathOf(c) === 'me'),
    phonePosts: () => calls.filter(c => c.kind === 'request' && c.method === 'POST' && pathOf(c) === 'phone_binding'),
    logoutDeletes: () => calls.filter(c => c.kind === 'request' && c.method === 'DELETE' && pathOf(c) === 'session'),
  }
}

test('normal load exposes only phone last four and explicit nickname save re-reads without erasing other fields', async () => {
  const initial = makeProfile()
  const updated = makeProfile({ nickname: '林大夫', display_name: '林大夫' })
  const h = createHarness({
    canReview: false,
    replies: [
      ok(initial),
      ok(updated),
      ok(updated),
    ],
  })

  await h.show()
  assert.equal(h.ready.value, true)
  assert.equal(h.viewAccount.value.nickname, '林先生')
  assert.equal(h.viewAccount.value.avatarUrl, initial.avatar_url)
  assert.equal(h.viewAccount.value.hasMobile, true)
  assert.equal(h.viewAccount.value.phoneTail, '8001')
  assert.equal('user_no' in h.viewAccount.value, false)
  assert.equal('mobile' in h.viewAccount.value, false)
  assert.equal(JSON.stringify(h.viewAccount.value).includes('13800138001'), false)
  assert.equal(h.canSaveNickname.value, false)

  // Blur alone never saves.
  assert.equal(h.onNicknameInput('  林大夫  '), true)
  assert.equal(h.canSaveNickname.value, true)
  assert.equal(h.onNicknameBlur({ detail: { value: '  林大夫  ' } }), true)
  assert.equal(h.nicknamePuts().length, 0)

  // Explicit save sends only nickname, re-reads profile, and keeps avatar & phone tail.
  assert.equal(await h.saveNickname(), true)
  assert.equal(h.nicknamePuts().length, 1)
  assert.deepEqual(plain(h.nicknamePuts()[0].data), { nickname: '林大夫' })
  assert.equal(h.profileGets().length, 2)
  assert.equal(h.viewAccount.value.nickname, '林大夫')
  assert.equal(h.viewAccount.value.avatarUrl, initial.avatar_url)
  assert.equal(h.viewAccount.value.phoneTail, '8001')
  assert.equal(h.noticeTone.value, 'success')
  assert.equal(h.notice.value, '昵称已保存')
  assert.equal(h.canSaveNickname.value, false)
})

test('native nickname review handles slow callbacks, review-before-blur, rejection, timeouts and stale events', async () => {
  const initial = makeProfile()
  const updated = makeProfile({ nickname: '新昵称', display_name: '新昵称' })
  const h = createHarness({
    canReview: true,
    reviewTimeoutMs: 30,
    replies: [ok(initial), ok(updated), ok(updated)],
  })
  await h.show()

  // A callback with no tracked attempt may belong to older text and never authorizes the draft.
  assert.equal(h.onNicknameInput('预审昵称'), true)
  assert.equal(h.onNicknameReview({ detail: { pass: true, timeout: false }, currentTarget: { dataset: { key: h.inputKey.value } } }), false)
  assert.equal(h.nicknameReviewed.value, false)
  assert.equal(h.nicknamePuts().length, 0)

  // Editing invalidates prior review and triggers rejection on pass:false.
  assert.equal(h.onNicknameInput('违规词'), true)
  assert.equal(h.nicknameReviewed.value, false)
  assert.equal(h.onNicknameBlur({ detail: { value: '违规词' } }), true)
  assert.equal(h.reviewing.value, true)
  assert.equal(h.onNicknameReview({ detail: { pass: false }, currentTarget: { dataset: { key: h.inputKey.value } } }), false)
  assert.equal(h.reviewing.value, false)
  assert.match(h.nicknameError.value, /未通过/)
  assert.equal(h.saveNickname(), false)
  assert.equal(h.nicknamePuts().length, 0)

  // Native timeout flag (even with pass:true) rejects save.
  assert.equal(h.onNicknameInput('超时昵称'), true)
  assert.equal(h.onNicknameBlur({ detail: { value: '超时昵称' } }), true)
  assert.equal(h.onNicknameReview({ detail: { pass: true, timeout: true }, currentTarget: { dataset: { key: h.inputKey.value } } }), false)
  assert.match(h.nicknameError.value, /超时/)
  assert.equal(h.saveNickname(), false)

  // Local timer timeout ignores late pass:true callback.
  assert.equal(h.onNicknameInput('慢超时'), true)
  assert.equal(h.saveNickname(), true)
  assert.equal(h.queuedSave.value, true)
  await wait(45)
  assert.equal(h.reviewing.value, false)
  assert.equal(h.queuedSave.value, false)
  assert.match(h.nicknameError.value, /超时/)
  assert.equal(h.onNicknameReview({ detail: { pass: true }, currentTarget: { dataset: { key: h.inputKey.value } } }), false)
  assert.equal(h.nicknamePuts().length, 0)

  // Mismatched dataset.key callback is ignored; slow valid callback after save executes exactly one write.
  assert.equal(h.onNicknameInput('新昵称'), true)
  assert.equal(h.saveNickname(), true)
  assert.equal(h.saveNickname(), false) // Double tap rejected while queued.
  assert.equal(
    h.onNicknameReview({ detail: { pass: true }, currentTarget: { dataset: { key: h.inputKey.value + 99 } } }),
    false
  )
  assert.equal(h.nicknamePuts().length, 0)
  assert.equal(
    await h.onNicknameReview({ detail: { pass: true }, currentTarget: { dataset: { key: h.inputKey.value } } }),
    true
  )
  assert.equal(h.nicknamePuts().length, 1)
  assert.equal(h.viewAccount.value.nickname, '新昵称')
  assert.equal(h.noticeTone.value, 'success')
})

test('late nickname review callback after hide is ignored and cannot write', async () => {
  const h = createHarness({
    canReview: true,
    reviewTimeoutMs: 200,
    replies: [ok(makeProfile())],
  })
  await h.show()
  const oldKey = h.inputKey.value
  assert.equal(h.onNicknameInput('隐藏前昵称'), true)
  assert.equal(h.saveNickname(), true)
  h.hide()
  assert.equal(h.ready.value, false)
  assert.equal(h.nicknameDraft.value, '')
  assert.equal(h.reviewing.value, false)
  assert.equal(h.onNicknameReview({ detail: { pass: true }, currentTarget: { dataset: { key: oldKey } } }), false)
  assert.equal(h.nicknamePuts().length, 0)
})

const inputEvent = (key, detail) => ({ detail, currentTarget: { dataset: { key } } })
const review = (h, key = h.inputKey.value, detail = { pass: true, timeout: false }) =>
  h.onNicknameReview(inputEvent(key, detail))
const typeAndBlur = (h, value) => {
  h.onNicknameInput(value)
  return h.onNicknameBlur(inputEvent(h.inputKey.value, { value }))
}

async function reviewHarness(options = {}) {
  const h = createHarness({ reviewTimeoutMs: 200, replies: [ok(makeProfile())], ...options })
  await h.show()
  return h
}

test('two unanswered reviews on one input are unverifiable in either callback order', async () => {
  const updated = makeProfile({ nickname: '乙昵称改', display_name: '乙昵称改' })
  const h = await reviewHarness({ replies: [ok(makeProfile()), ok(updated), ok(updated)] })
  const first = h.inputKey.value
  typeAndBlur(h, '甲昵称')
  assert.equal(h.onNicknameFocus(inputEvent(first, {})), true)
  assert.equal(typeAndBlur(h, '乙昵称'), false)
  assert.match(h.nicknameError.value, /无法确认/)
  assert.notEqual(h.inputKey.value, first)
  assert.equal(h.nicknameDraft.value, '乙昵称')

  // Whichever result comes first, the old native input can authorize nothing.
  assert.equal(review(h, first), false)
  assert.equal(review(h, first), false)
  assert.equal(h.nicknameReviewed.value, false)
  assert.equal(h.saveNickname(), false)
  assert.equal(h.nicknamePuts().length, 0)

  // A real edit on the fresh input is verifiable again.
  typeAndBlur(h, '乙昵称改')
  assert.equal(review(h), true)
  assert.equal(await h.saveNickname(), true)
  assert.deepEqual(plain(h.nicknamePuts().map(call => call.data)), [{ nickname: '乙昵称改' }])
})

test('a delayed result for A is dropped while B is typed and only B result saves B', async () => {
  const updated = makeProfile({ nickname: '乙昵称', display_name: '乙昵称' })
  const h = await reviewHarness({ replies: [ok(makeProfile()), ok(updated), ok(updated)] })
  const key = h.inputKey.value
  typeAndBlur(h, '甲昵称')
  h.onNicknameFocus(inputEvent(key, {}))
  h.onNicknameInput('乙昵称')

  assert.equal(review(h), false)
  assert.equal(h.inputKey.value, key, 'the focused input is never replaced')
  assert.equal(h.nicknameDraft.value, '乙昵称')
  assert.equal(h.nicknameReviewed.value, false)
  assert.equal(h.nicknameError.value, '')

  h.onNicknameBlur(inputEvent(key, { value: '乙昵称' }))
  assert.equal(h.saveNickname(), true)
  assert.equal(h.nicknamePuts().length, 0)
  assert.equal(await review(h), true)
  assert.deepEqual(plain(h.nicknamePuts().map(call => call.data)), [{ nickname: '乙昵称' }])
})

test('abandoned, unaddressed and malformed review callbacks fail closed', async () => {
  // A local timeout retires an unfocused input, so its late pass is stale.
  const slow = await reviewHarness({ reviewTimeoutMs: 10 })
  const slowKey = slow.inputKey.value
  typeAndBlur(slow, '慢昵称')
  await wait(25)
  assert.match(slow.nicknameError.value, /超时/)
  assert.notEqual(slow.inputKey.value, slowKey)
  assert.equal(review(slow, slowKey), false)
  assert.equal(slow.nicknamePuts().length, 0)

  const h = await reviewHarness()
  typeAndBlur(h, '新昵称')
  // An echo of the same text does not invalidate the attempt.
  h.onNicknameInput('新昵称')
  assert.equal(h.reviewing.value, true)
  assert.equal(h.onNicknameReview({ detail: { pass: true } }), false)
  assert.equal(h.reviewing.value, true)
  assert.equal(review(h, h.inputKey.value, {}), false)
  assert.match(h.nicknameError.value, /无法确认/)
  assert.equal(h.saveNickname(), false)
  assert.equal(h.nicknamePuts().length, 0)
})

test('queued nickname save cannot survive hide, renewal or owner change', async () => {
  for (const change of [
    async h => { h.hide(); await h.show() },
    async h => { h.unverifiedRenewals.value += 1 },
    async h => { h.profile.value = { user_no: '99999999' } },
  ]) {
    const h = await reviewHarness({ replies: [ok(makeProfile()), ok(makeProfile())] })
    const key = h.inputKey.value
    h.onNicknameInput('排队昵称')
    assert.equal(h.saveNickname(), true)
    await change(h)
    assert.equal(review(h, key), false)
    assert.equal(review(h), false)
    assert.equal(h.nicknameReviewed.value, false)
    assert.equal(h.nicknamePuts().length, 0)
  }
})

test('each nickname input key creates its own native input', () => {
  const view = source(liveViewFile)
  assert.match(view, /<input\s+v-for="key in \[inputKey\]"\s+:key="key"[\s\S]*?:data-key="key"/)
  assert.match(view, /@focus="emit\('focus-nickname', \$event\)"/)
  assert.match(source(accountPageFile), /@focus-nickname="onNicknameFocus"/)
})

test('avatar upload works directly and safely stages returning from system picker', async () => {
  const initial = makeProfile()
  const withAvatar1 = makeProfile({ avatar_url: 'https://cdn.example.invalid/avatar-1.png' })
  const withAvatar2 = makeProfile({ avatar_url: 'https://cdn.example.invalid/avatar-2.png' })
  const h = createHarness({
    replies: [
      ok(initial),
      ok(withAvatar1), ok(withAvatar1),
      ok(withAvatar1), ok(withAvatar2), ok(withAvatar2),
    ],
  })
  await h.show()

  // Direct upload preserves nickname & phone tail.
  assert.equal(h.onNicknameInput('未保存草稿'), true)
  assert.equal(await h.chooseAvatar('wxfile://tmp/a1.png'), true)
  assert.equal(h.avatarUploads().length, 1)
  assert.equal(h.avatarUploads()[0].name, 'avatar')
  assert.equal(h.avatarUploads()[0].formData._method, 'PUT')
  assert.equal(h.viewAccount.value.avatarUrl, withAvatar1.avatar_url)
  assert.equal(h.viewAccount.value.nickname, '林先生')
  assert.equal(h.nicknameDraft.value, '未保存草稿')
  assert.equal(h.viewAccount.value.phoneTail, '8001')
  assert.equal(h.noticeTone.value, 'success')
  assert.equal(h.notice.value, '头像已更新')

  // System picker flow: hide -> chooseAvatar -> show uploads only after fresh profile check.
  h.hide()
  assert.equal(h.ready.value, false)
  assert.equal(h.chooseAvatar('wxfile://tmp/a2.png'), true)
  assert.equal(h.chooseAvatar('wxfile://tmp/dup.png'), false) // Reject double picker callback.
  assert.equal(h.avatarUploads().length, 1)
  await h.show()
  assert.equal(h.avatarUploads().length, 2)
  assert.equal(h.avatarUploads()[1].filePath, 'wxfile://tmp/a2.png')
  assert.equal(h.viewAccount.value.avatarUrl, withAvatar2.avatar_url)
  assert.equal(h.noticeTone.value, 'success')
})

test('staged avatar during reload uploads after load, but is discarded on second hide, owner change or unload', async () => {
  // hide -> show (loading) -> chooseAvatar -> load resolves -> upload runs.
  const updated = makeProfile({ avatar_url: 'https://cdn.example.invalid/avatar-3.png' })
  const gate2 = delayed(ok(makeProfile()))
  const p = createHarness({ replies: [ok(makeProfile()), gate2.handler, ok(updated), ok(updated)] })
  await p.show()
  p.hide()
  const showPromise = p.show()
  await gate2.started
  assert.equal(p.chooseAvatar('wxfile://tmp/during-load.png'), true)
  assert.equal(p.avatarUploads().length, 0)
  gate2.release()
  await showPromise
  assert.equal(p.avatarUploads().length, 1)
  assert.equal(p.viewAccount.value.avatarUrl, updated.avatar_url)

  // Discarded on second hide before show completes.
  const secondHide = createHarness({ replies: [ok(makeProfile()), ok(makeProfile())] })
  await secondHide.show()
  secondHide.hide()
  assert.equal(secondHide.chooseAvatar('wxfile://tmp/stale.png'), true)
  secondHide.hide()
  await secondHide.show()
  assert.equal(secondHide.avatarUploads().length, 0)

  // Discarded on owner change.
  const ownerChanged = createHarness({ replies: [ok(makeProfile()), ok(makeProfile({ user_no: '99999999' }))] })
  await ownerChanged.show()
  ownerChanged.hide()
  assert.equal(ownerChanged.chooseAvatar('wxfile://tmp/other-owner.png'), true)
  await ownerChanged.show()
  assert.equal(ownerChanged.avatarUploads().length, 0)
  assert.equal(ownerChanged.ready.value, false)

  // Discarded on unload.
  const unloaded = createHarness({ replies: [ok(makeProfile())] })
  await unloaded.show()
  unloaded.hide()
  assert.equal(unloaded.chooseAvatar('wxfile://tmp/unloaded.png'), true)
  unloaded.unload()
  assert.equal(unloaded.avatarUploads().length, 0)
  assert.equal(unloaded.chooseAvatar('wxfile://tmp/after-unload.png'), false)
})

test('phone authorization binds once, re-reads profile, exposes only last four and handles denied/failed', async () => {
  const initial = makeProfile({ mobile: '' })
  const bound = makeProfile({ mobile: '13900139876' })
  const h = createHarness({
    replies: [ok(initial), ok(bound), ok(bound)],
  })
  await h.show()
  assert.equal(h.viewAccount.value.hasMobile, false)
  assert.equal(h.viewAccount.value.phoneTail, '')

  assert.equal(h.onPhoneDenied(), true)
  assert.equal(h.noticeTone.value, 'info')
  assert.equal(h.phonePosts().length, 0)

  assert.equal(h.onPhoneFailed(), true)
  assert.equal(h.noticeTone.value, 'warning')
  assert.equal(h.phonePosts().length, 0)

  assert.equal(h.onNicknameInput('草稿保留'), true)
  assert.equal(await h.authorizePhone({ code: '  wx-phone-code  ' }), true)
  assert.equal(h.phonePosts().length, 1)
  assert.deepEqual(plain(h.phonePosts()[0].data), { code: 'wx-phone-code' })
  assert.equal(h.viewAccount.value.hasMobile, true)
  assert.equal(h.viewAccount.value.phoneTail, '9876')
  assert.equal(JSON.stringify(h.viewAccount.value).includes('13900139876'), false)
  assert.equal(JSON.stringify(h.viewAccount.value).includes('wx-phone-code'), false)
  assert.equal(h.nicknameDraft.value, '草稿保留')
  assert.equal(h.noticeTone.value, 'success')
  assert.equal(h.notice.value, '账号手机已更新（尾号 9876）')
})

test('invalid inputs send zero requests and uncertain writes never declare success or leak raw errors', async () => {
  const initial = makeProfile()
  const h = createHarness({
    canReview: false,
    replies: [
      ok(initial),
      // 500 error with secret message + re-read
      { statusCode: 500, data: { message: 'SECRET_DB_STACK' } },
      ok(initial),
      // 401 session_expired -> POST session -> confirmation_required (not auto-retried) + re-read
      expired(),
      ok(credential('10000001', 'renewed-tok')),
      ok(initial),
      // Write succeeds with new nickname, but re-read drifts back to old nickname
      ok(makeProfile({ nickname: '漂移测试' })),
      ok(initial),
      // Write succeeds, but re-read fails -> uncertain reload state; next reload warns
      ok(makeProfile({ nickname: '回读失败' })),
      new Error('offline'),
      ok(makeProfile({ nickname: '回读失败' })),
    ],
  })
  await h.show()

  for (const bad of ['', '   ', 'a'.repeat(101), 'bad\nname', '林先生']) {
    h.onNicknameInput(bad)
    assert.equal(h.saveNickname(), false)
  }
  assert.equal(h.chooseAvatar(''), false)
  assert.equal(h.chooseAvatar('bad\npath'), false)
  assert.equal(await h.authorizePhone({}), false)
  assert.equal(await h.authorizePhone({ code: '  ' }), false)
  assert.equal(await h.authorizePhone({ code: 'bad\ncode' }), false)
  assert.equal(h.nicknamePuts().length, 0)
  assert.equal(h.avatarUploads().length, 0)
  assert.equal(h.phonePosts().length, 0)

  // 500 error: never declares success, never leaks SECRET_DB_STACK.
  h.onNicknameInput('测试500')
  assert.equal(await h.saveNickname(), false)
  assert.equal(h.noticeTone.value, 'warning')
  assert.equal(h.notice.value.includes('SECRET_DB_STACK'), false)

  // 401 session_expired -> confirmation_required: never replays PUT me.
  h.onNicknameInput('测试401')
  assert.equal(await h.saveNickname(), false)
  assert.equal(h.noticeTone.value, 'warning')
  assert.equal(h.notice.value, '登录已恢复，未再次提交，请核对最新资料')
  assert.equal(h.nicknamePuts().length, 2)

  // Re-read drift: warning instead of success.
  h.onNicknameInput('漂移测试')
  assert.equal(await h.saveNickname(), false)
  assert.equal(h.noticeTone.value, 'warning')
  assert.match(h.notice.value, /不一致/)

  // Post-write re-read failure: uncertain reload screen, then warning after manual reload.
  h.onNicknameInput('回读失败')
  assert.equal(await h.saveNickname(), false)
  assert.equal(h.ready.value, false)
  assert.equal(h.statusView.value.kind, 'error')
  assert.match(h.statusView.value.title, /待核实/)
  assert.equal(await h.onStatusAction(), true)
  assert.equal(h.ready.value, true)
  assert.equal(h.noticeTone.value, 'warning')
  assert.match(h.notice.value, /请核对/)
})

test('concurrent writes are mutually exclusive and stale writes never clear newer write locks', async () => {
  const initial = makeProfile()
  const firstWrite = delayed(ok(makeProfile({ nickname: '第一次' })))
  const secondWrite = delayed(ok(makeProfile({ nickname: '第二次' })))
  const h = createHarness({
    canReview: false,
    replies: [
      ok(initial),
      firstWrite.handler,
      ok(initial),
      secondWrite.handler,
      ok(makeProfile({ nickname: '第二次' })),
    ],
  })
  await h.show()
  h.onNicknameInput('第一次')
  const w1 = h.saveNickname()
  await firstWrite.started

  // While writing nickname, all other mutations and navigations are blocked.
  assert.equal(h.savingNickname.value, true)
  assert.equal(h.saveNickname(), false)
  assert.equal(h.chooseAvatar('wxfile://tmp/blocked.png'), false)
  assert.equal(await h.authorizePhone({ code: 'blocked-code' }), false)
  assert.equal(h.requestLogout(), false)
  assert.equal(h.openClosure(), false)
  assert.equal(h.avatarUploads().length, 0)
  assert.equal(h.phonePosts().length, 0)

  // Hide, re-show, start a second write; settling the first write must not clear the second write's busy flag.
  h.hide()
  assert.equal(h.savingNickname.value, false)
  await h.show()
  h.onNicknameInput('第二次')
  const w2 = h.saveNickname()
  await secondWrite.started
  assert.equal(h.savingNickname.value, true)

  firstWrite.release()
  await w1
  assert.equal(h.savingNickname.value, true)
  assert.equal(h.viewAccount.value.nickname, '林先生')

  secondWrite.release()
  // The late first response advanced the session profile version. The new
  // value is visible on re-read, but the second write cannot claim success.
  assert.equal(await w2, false)
  assert.equal(h.savingNickname.value, false)
  assert.equal(h.viewAccount.value.nickname, '第二次')
  assert.equal(h.noticeTone.value, 'warning')
  assert.equal(h.nicknamePuts().length, 2)
})

test('owner, app, renewal, account_disabled and app_disabled changes immediately clear state and block actions', async () => {
  // Owner change.
  const ownerCase = createHarness({ replies: [ok(makeProfile())] })
  await ownerCase.show()
  ownerCase.onNicknameInput('私密草稿')
  ownerCase.requestLogout()
  ownerCase.profile.value = { user_no: '99999999' }
  assert.equal(ownerCase.ready.value, false)
  assert.equal(ownerCase.nicknameDraft.value, '')
  assert.equal(ownerCase.logoutConfirmOpen.value, false)
  assert.equal(ownerCase.viewAccount.value.phoneTail, '')
  assert.equal(ownerCase.saveNickname(), false)

  // App switch.
  const appCase = createHarness({ replies: [ok(makeProfile())] })
  await appCase.show()
  appCase.app.value = 'otherApp'
  appCase.configurationStatus.value = 'error'
  assert.equal(appCase.ready.value, false)
  assert.match(appCase.statusView.value.title, /应用已切换/)

  // Unverified renewal.
  const renewalCase = createHarness({ replies: [ok(makeProfile())] })
  await renewalCase.show()
  renewalCase.onNicknameInput('旧会话草稿')
  renewalCase.unverifiedRenewals.value += 1
  assert.equal(renewalCase.ready.value, false)
  assert.equal(renewalCase.nicknameDraft.value, '')
  assert.match(renewalCase.statusView.value.title, /登录状态已变化/)

  // account_disabled on write.
  const disabledCase = createHarness({
    canReview: false,
    replies: [
      ok(makeProfile()),
      { statusCode: 403, data: { code: 'account_disabled', message: '账号已停用' } },
      { statusCode: 204, data: '' },
    ],
  })
  await disabledCase.show()
  disabledCase.onNicknameInput('停用测试')
  assert.equal(await disabledCase.saveNickname(), false)
  assert.equal(disabledCase.ready.value, false)
  assert.equal(disabledCase.statusView.value.title, '账号已停用')
  assert.equal(disabledCase.storage.value, null)

  // app_disabled on configuration change.
  const pausedCase = createHarness({ replies: [ok(makeProfile())] })
  await pausedCase.show()
  pausedCase.configurationStatus.value = 'disabled'
  assert.equal(pausedCase.ready.value, false)
  assert.equal(pausedCase.statusView.value.title, '当前服务暂不可用')
})

test('logout requires confirmation, respects logout_storage_failed, and distinguishes local vs server exit', async () => {
  // Normal exit: confirmation required, cancel is safe, double confirm sends single DELETE.
  const normal = createHarness({
    replies: [ok(makeProfile()), { statusCode: 204, data: '' }],
  })
  await normal.show()
  assert.equal(normal.confirmLogout(), false)
  assert.equal(normal.requestLogout(), true)
  assert.equal(normal.logoutConfirmOpen.value, true)
  assert.equal(normal.cancelLogout(), true)
  assert.equal(normal.logoutDeletes().length, 0)

  assert.equal(normal.requestLogout(), true)
  const p1 = normal.confirmLogout()
  const p2 = normal.confirmLogout()
  assert.equal(p2, false)
  assert.equal(await p1, true)
  assert.equal(normal.logoutDeletes().length, 1)
  assert.equal(normal.storage.value, null)
  assert.equal(normal.toasts.at(-1).title, '已退出登录')
  assert.deepEqual(normal.navCalls, [{ method: 'switchTab', url: '/pages/index/index' }])

  // Storage failure: stays on page with retry action and never navigates until storage recovers.
  const storageFail = createHarness({
    storageWritable: false,
    replies: [ok(makeProfile()), { statusCode: 204, data: '' }, { statusCode: 204, data: '' }],
  })
  await storageFail.show()
  assert.equal(storageFail.requestLogout(), true)
  assert.equal(await storageFail.confirmLogout(), false)
  assert.equal(storageFail.statusView.value.title, '退出尚未完成')
  assert.equal(storageFail.statusView.value.primary, '重试退出')
  assert.equal(storageFail.navCalls.length, 0)
  assert.equal(storageFail.toasts.length, 0)

  storageFail.storage.writable = true
  assert.equal(await storageFail.onStatusAction(), true)
  assert.equal(storageFail.storage.value, null)
  assert.equal(storageFail.toasts.at(-1).title, '已退出登录')
  assert.deepEqual(storageFail.navCalls, [{ method: 'switchTab', url: '/pages/index/index' }])

  // Local exit when server DELETE fails: clears local token, warns server pending, navigates home.
  const localOnly = createHarness({
    replies: [ok(makeProfile()), { statusCode: 503, data: { message: 'unavailable' } }],
  })
  await localOnly.show()
  assert.equal(localOnly.requestLogout(), true)
  assert.equal(await localOnly.confirmLogout(), true)
  assert.equal(localOnly.storage.value.token, undefined)
  assert.deepEqual(localOnly.storage.value, { revocations: ['logout-10000001'] })
  assert.equal(localOnly.toasts.at(-1).title, '本机已退出，退出状态待确认')
  assert.deepEqual(localOnly.navCalls, [{ method: 'switchTab', url: '/pages/index/index' }])
})

test('closure link navigates only to closure page with double-tap guard and never cancels', async () => {
  const h = createHarness({ replies: [ok(makeProfile())] })
  await h.show()
  assert.equal(h.openClosure(), true)
  assert.equal(h.openClosure(), false)
  assert.deepEqual(h.navCalls, [{ method: 'navigateTo', url: '/pages/ucenter/closure' }])
  assert.equal(h.calls.some(c => c.url.includes('cancellation')), false)
})

test('compile-time isolation keeps preview intact and live build clean across A/B/C themes', () => {
  const preview = source(accountPageFile, true)
  for (const token of ['saveAccount', 'verifyPhone', 'account_third.vue', 'store/account.js', 'store/local.js']) {
    assert.ok(preview.includes(token), token)
  }
  assert.doesNotMatch(preview, /live-account|live_account/)

  const live = source(accountPageFile) + '\n' + source(liveLogicFile) + '\n' + source(liveViewFile)
  for (const token of [
    'readProfile', 'updateProfile', 'bindPhone', 'signOut',
    'choose-avatar', 'custom-account-avatar', 'custom-phone-authorization',
    'input.bindnicknamereview', '@nicknamereview',
    '查看注销条件', '/pages/ucenter/closure', 'care-second', 'care-third',
    'nickname-input', 'field-label', 'max-width: 340px',
  ]) {
    assert.ok(live.includes(token), token)
  }
  assert.doesNotMatch(
    live,
    /store\/(?:local|account)|\/mock\/|family\/index|requestCancellationCheck|account\/cancellation|setStorage|getStorage|removeStorage|saveFile|console\.|\bonLoad\b|error\.message/
  )
})
