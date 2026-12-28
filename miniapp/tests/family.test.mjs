import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import {
  familyHint,
  canRemove,
  saveFamily,
  setDocument,
  localAccount,
  submitApplication,
  switchable,
} from '../utils/family.js'
import { loadCatalog } from '../request/catalog.js'
test('same name, unique self and ten file limit are account scoped', () => {
  const a = localAccount('demo')
  const b = localAccount('b')
  assert.equal(saveFamily(a, { name: ' ' }).error, '请填写姓名')
  assert.equal(saveFamily(a, { name: '小艾' }).error, '重名')
  assert.ok(saveFamily(a, { name: '小艾' }, true).id)
  assert.equal(saveFamily(a, { name: '艾', relation: '本人' }).error, '更换本人')
  saveFamily(a, { name: '艾', relation: '本人' }, true)
  assert.equal(a.family.filter((p) => p.relation === '本人').length, 1)
  for (let i = 0; i < 8; i++) saveFamily(a, { name: '亲友' + i })
  assert.equal(a.family.length, 10)
  assert.match(saveFamily(a, { name: '亲友' }).error, /10/)
  assert.equal(b.family.length, 0)
  assert.ok(saveFamily(b, { name: '小艾' }).id)
})
test('edits retain historical snapshots, correction revokes only this item on open orders', () => {
  const a = localAccount('demo')
  a.orders = [
    { patientId: 'p1', name: '历史', grants: { identity: true, medical: true } },
    { patientId: 'p1', grants: { identity: true } },
  ]
  assert.ok(canRemove(a, 'p1'))
  setDocument(a, 'p1', 'identity', 'demoX')
  assert.deepEqual(
    a.orders.map((o) => o.grants),
    [{ medical: true }, {}]
  )
  const { id } = saveFamily(a, { name: '林女士' })
  assert.match(setDocument(a, id, 'identity', ' demox '), /已用/)
  assert.equal(setDocument(a, id, 'medical', 'demoX'), '')
  saveFamily(a, { name: '新名', id: 'p1' })
  assert.equal(a.orders[0].name, '历史')
})
test('returned submission retains application number and binding, status, stop are independent', () => {
  const a = localAccount('demo')
  const input = {
    name: '艾',
    region: '上海',
    scope: '全市',
    skill: '陪诊',
    material: true,
    agreed: true,
    expiry: '2028-01-01',
  }
  assert.ok(submitApplication(a, input, false))
  assert.equal(submitApplication(a, input, true), '')
  const id = a.application.id
  assert.ok(submitApplication(a, input, true))
  assert.ok(!switchable(a.application))
  a.application.status = '已驳回'
  assert.equal(submitApplication(a, input, false), '')
  assert.equal(a.application.id, id)
  a.application.status = '已通过'
  a.application.rest = true
  assert.ok(switchable(a.application))
  assert.ok(!switchable({ ...a.application, bound: false }))
  assert.ok(!switchable({ ...a.application, disabled: true }))
})
test('filter eligibility and minimum local price come from bookable projects', async () => {
  const list = (await loadCatalog('上海')).home.people
  assert.deepEqual(
    list.filter((p) => p.tags.includes('手术陪护')).map((p) => p.price),
    [288]
  )
  assert.deepEqual(
    list.filter((p) => p.tags.includes('代取报告')).map((p) => p.price),
    [188]
  )
  assert.ok(list.some((p) => !p.score))
  assert.ok(!(await loadCatalog('广州')).home.people.some((p) => p.id === 'lin'))
})

test('B01/02/04 regional directory is independent of the home recommendation switch',async()=>{
  const data=await loadCatalog('上海','无推荐')
  assert.equal(data.home.people,undefined)
  assert.equal(data.people.find(p=>p.id==='lin').price,188)
  assert.ok(!(await loadCatalog('广州','无推荐')).people.some(p=>p.id==='lin'))
  assert.deepEqual((await loadCatalog('','零地区')).people,[])
})
test('B08 simultaneous name and self conflicts require both disclosures before committing',()=>{
  const a=localAccount('demo')
  const input={name:'小艾',relation:'本人'}
  assert.equal(saveFamily(a,input).error,'同名并更换本人')
  assert.equal(a.family.length,1)
  assert.equal(a.family[0].relation,'本人')
  saveFamily(a,input,true)
  assert.deepEqual(a.family.map(p=>p.relation),['家人','本人'])
})
test('B11 expiry follows the simulation clock through a date change',()=>{
  const data={name:'体验人员',region:'上海',scope:'全市',skill:'陪诊',material:true,agreed:true,expiry:'2026-12-18'}
  assert.equal(submitApplication(localAccount('demo'),data,true,Date.parse('2026-12-18T23:59:00+08:00')),'')
  assert.ok(submitApplication(localAccount('demo'),data,true,Date.parse('2026-12-19T00:00:00+08:00')))
})

test('B09 namesake profiles isolate saves, selective revocation, duplicate checks and ownership', () => {
  const a = localAccount('demo')
  const other = localAccount('other')
  const first = saveFamily(a, { name: '周芳', relation: '母亲', birthday: '1958-04-12' }).id
  const second = saveFamily(a, { name: '周芳', relation: '家人', birthday: '1962-09-20' }, true).id
  saveFamily(other, { name: '周芳', relation: '母亲' })
  saveFamily(other, { name: '林某', relation: '家人' })
  const foreignOnly = saveFamily(other, { name: '赵某', relation: '家人' }).id
  assert.ok(first && second && foreignOnly)
  assert.ok(!a.family.some((p) => p.id === foreignOnly))

  a.orders = [
    {
      patientId: first,
      status: '待服务',
      requirements: ['identity', 'medical'],
      grants: { identity: 'chen', medical: 'chen' },
    },
    {
      patientId: first,
      status: '已完成',
      requirements: ['identity', 'medical'],
      grants: { identity: 'chen', medical: 'chen' },
    },
    {
      patientId: first,
      status: '已取消',
      requirements: ['identity'],
      grants: { identity: 'chen' },
    },
    {
      patientId: second,
      status: '待服务',
      requirements: ['identity', 'medical'],
      grants: { identity: 'lin', medical: 'lin' },
    },
  ]

  // 保存证件不自动授权未授权订单，且新单仍保持为空授权。
  const freshOrder = { patientId: first, status: '待确认', requirements: ['identity'], grants: {} }
  a.orders.push(freshOrder)
  assert.equal(setDocument(a, first, 'identity', ' DEMO-ID-100x '), '')
  assert.deepEqual(freshOrder.grants, {})

  // 同号无变更（含前后空格与末位 x/X 归一化）不误撤权。
  a.orders[0].grants = { identity: 'chen', medical: 'chen' }
  a.orders[0].status = '待服务'
  assert.equal(setDocument(a, first, 'identity', 'DEMO-ID-100X'), '')
  assert.deepEqual(a.orders[0].grants, { identity: 'chen', medical: 'chen' })
  assert.equal(a.orders[0].status, '待服务')

  // 更正身份证仅撤销当前档案关联未完成订单的身份证授权并回退待确认。
  assert.equal(setDocument(a, first, 'identity', 'DEMO-ID-200X'), '')
  assert.deepEqual(a.orders[0].grants, { medical: 'chen' })
  assert.equal(a.orders[0].status, '待确认')
  assert.deepEqual(a.orders[1].grants, { identity: 'chen', medical: 'chen' })
  assert.equal(a.orders[1].status, '已完成')
  assert.deepEqual(a.orders[2].grants, { identity: 'chen' })
  assert.equal(a.orders[2].status, '已取消')
  assert.deepEqual(a.orders[3].grants, { identity: 'lin', medical: 'lin' })
  assert.equal(a.orders[3].status, '待服务')

  // 清空医保卡仅撤销关联未完成订单的医保卡授权。
  assert.equal(setDocument(a, first, 'medical', 'DEMO-MED-100'), '')
  a.orders[0].grants = { identity: 'chen', medical: 'chen' }
  a.orders[0].status = '待服务'
  assert.equal(setDocument(a, first, 'medical', ''), '')
  assert.deepEqual(a.orders[0].grants, { identity: 'chen' })
  assert.equal(a.orders[0].status, '待确认')
  assert.deepEqual(a.orders[3].grants, { identity: 'lin', medical: 'lin' })

  // 同账号其他档案身份证查重（含空格与末位大小写 x）；医保卡允许重复。
  assert.match(setDocument(a, second, 'identity', ' DEMO-ID-200x '), /已用/)
  assert.equal(setDocument(a, first, 'medical', 'DEMO-MED-SAME'), '')
  assert.equal(setDocument(a, second, 'medical', 'DEMO-MED-SAME'), '')

  // 跨账号写入必须拒绝：对方独有档案不可写，己方同名编号在对方账号也隔离。
  assert.equal(setDocument(a, foreignOnly, 'identity', 'DEMO-FOREIGN'), '档案已失效')
  assert.equal(setDocument(other, first, 'identity', 'DEMO-FOREIGN'), '')
  assert.equal(a.family.find((p) => p.id === first).documents.identity, 'DEMO-ID-200X')
})

test('B09 documents page isolates appearance B, separates actions, masks input and hides on exit', () => {
  const src = readFileSync(new URL('../pages/family/documents.vue', import.meta.url), 'utf8')
  const [scriptBlock, rest] = src.split('</script>')
  const endTemplate = rest.lastIndexOf('</template>')
  const templateBlock = rest.slice(0, endTemplate)
  const styleBlock = rest.slice(endTemplate)
  const [bBranch, legacyBranch = ''] = templateBlock.split(/<view class="care-page bc"[^>]*v-else-if="person">/)

  // 外观 B 独立分支且不套用 A 的 hero 或 case.scss。
  assert.match(bBranch, /v-if="valid && secondAppearance"/)
  assert.doesNotMatch(bBranch, /bc-hero|bc-card/)
  assert.doesNotMatch(styleBlock, /case\.scss/)
  assert.match(legacyBranch, /bc-hero/)
  assert.match(legacyBranch, /:second="false"/)

  // 复用 sensitive 面板，区分补充/更正/清空且清空必须显式布尔确认。
  assert.match(bBranch, /<custom-panel[\s\S]*?second[\s\S]*?sensitive/)
  assert.match(bBranch, /openPanel\(key, 'add'\)/)
  assert.match(bBranch, /openPanel\(key, 'update'\)/)
  assert.match(bBranch, /openPanel\(key, 'clear'\)/)
  assert.match(bBranch, /@tap="submitPanel\(true\)"/)
  assert.match(scriptBlock, /if \(confirmed !== true\) return/)

  // 掩码输入、同名区分且不裸露内部 ID、保留核验失败与未接入限制。
  assert.match(bBranch, /password/)
  assert.match(scriptBlock, /familyHint/)
  assert.doesNotMatch(bBranch, /person\.id/)
  assert.match(scriptBlock, /onHide\(clear\)/)
  assert.match(scriptBlock, /onUnload\(clear\)/)
  assert.match(scriptBlock, /flush:\s*'sync'/)
  assert.match(scriptBlock, /consume\('核验失败'\)/)
  assert.match(scriptBlock, /!doc\.startsWith\('DEMO-'\)/)
})

function createSyncMiniVue() {
  let activeEffect = null
  const effects = new Set()
  const proxyCache = new WeakMap()

  function notify(set) {
    for (const fn of [...set]) fn()
  }
  function makeReactive(raw) {
    if (!raw || typeof raw !== 'object') return raw
    if (proxyCache.has(raw)) return proxyCache.get(raw)
    const deps = new Map()
    const track = (k) => {
      if (!activeEffect) return
      let set = deps.get(k)
      if (!set) deps.set(k, (set = new Set()))
      set.add(activeEffect)
    }
    const trigger = (k) => {
      const set = deps.get(k)
      if (set) notify(set)
    }
    const proxy = new Proxy(raw, {
      get(target, prop, receiver) {
        const val = Reflect.get(target, prop, receiver)
        track(prop)
        return val && typeof val === 'object' ? makeReactive(val) : val
      },
      set(target, prop, val, receiver) {
        const prev = target[prop]
        const ok = Reflect.set(target, prop, val, receiver)
        if (!Object.is(prev, val)) trigger(prop)
        return ok
      },
      deleteProperty(target, prop) {
        const had = Object.prototype.hasOwnProperty.call(target, prop)
        const ok = Reflect.deleteProperty(target, prop)
        if (had) trigger(prop)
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
  function readSource(source) {
    if (typeof source === 'function') return source()
    if (Array.isArray(source)) return source.map(readSource)
    return source?.value
  }
  function watch(source, cb) {
    let running = false
    let oldVal
    const runner = () => {
      if (running) return
      running = true
      const prev = activeEffect
      activeEffect = runner
      let next
      try {
        next = readSource(source)
      } finally {
        activeEffect = prev
      }
      const changed = Array.isArray(source)
        ? next.some((item, idx) => !Object.is(item, oldVal?.[idx]))
        : !Object.is(next, oldVal)
      const previous = oldVal
      oldVal = Array.isArray(next) ? [...next] : next
      try {
        if (changed) cb(next, previous)
      } finally {
        running = false
      }
    }
    const prev = activeEffect
    activeEffect = runner
    try {
      const initial = readSource(source)
      oldVal = Array.isArray(initial) ? [...initial] : initial
    } finally {
      activeEffect = prev
    }
    effects.add(runner)
    return () => effects.delete(runner)
  }
  return { ref, computed, watch, reactive: makeReactive }
}

function mountDocumentsScript() {
  const { ref, computed, watch, reactive } = createSyncMiniVue()
  const rawAccounts = { demo: localAccount('demo'), other: localAccount('other') }
  const accounts = reactive(rawAccounts)
  const first = saveFamily(accounts.demo, { name: '周芳', relation: '家人', birthday: '1958-04-12' }).id
  const second = saveFamily(accounts.demo, { name: '周芳', relation: '家人', birthday: '1962-09-20' }, true).id
  const activeId = ref('demo')
  const secondAppearance = ref(true)
  const valid = ref(true)
  const fault = ref('')
  const toasts = []
  let hideCb = () => {}
  let unloadCb = () => {}
  let loadCb = () => {}
  const user = computed(() => accounts[activeId.value])
  const src = readFileSync(new URL('../pages/family/documents.vue', import.meta.url), 'utf8')
  const script = src.split('<script setup>')[1].split('</script>')[0].replace(/^import .*$/gm, '')
  const vm = runInNewContext(
    `${script}\n;({ edit, panelMode, panelStale, panelError, panelMask, visible, value, message, person, docMask, view, openPanel, fillSample, submitPanel, openLegacyEdit, updateLegacy, clear })`,
    {
      secondAppearance,
      computed,
      ref,
      watch,
      onLoad: (cb) => { loadCb = cb },
      onHide: (cb) => { hideCb = cb },
      onUnload: (cb) => { unloadCb = cb },
      privatePage: () => valid,
      user,
      back: () => {},
      consume: (name) => {
        if (fault.value !== name) return false
        fault.value = ''
        return true
      },
      toast: (msg) => { toasts.push(msg) },
      familyHint,
      setDocument,
      uni: { hideKeyboard() {} },
    },
  )
  loadCb({ id: first })
  return {
    rawAccounts,
    accounts,
    first,
    second,
    activeId,
    secondAppearance,
    valid,
    fault,
    toasts,
    load: (q) => loadCb(q),
    hide: () => hideCb(),
    unload: () => unloadCb(),
    vm,
  }
}

test('B09 masks 1-4 character document values in page and panel while keeping long tails and checks', () => {
  const m = mountDocumentsScript()
  const person = m.accounts.demo.family.find((p) => p.id === m.first)

  // 1–4 位短值（含前后空格）在页面与弹层都完全遮蔽，不露出任何字符，且保留保存/更正/清空。
  for (const shortVal of ['1', 'ab', ' 123 ', '7890']) {
    const trimmed = shortVal.trim()
    m.vm.openPanel('medical', person.documents.medical ? 'update' : 'add')
    m.vm.value.value = shortVal
    m.vm.submitPanel(false)
    const masked = { ...m.vm.docMask('medical') }
    assert.deepEqual(masked, { saved: true, hasTail: false, value: '****', text: '已隐藏 ****' })
    for (const ch of trimmed) assert.ok(!masked.text.includes(ch))

    m.vm.openPanel('medical', 'update')
    assert.deepEqual({ ...m.vm.panelMask.value }, { saved: true, hasTail: false, value: '****', text: '已隐藏 ****' })
    m.vm.clear()

    m.vm.openPanel('medical', 'clear')
    assert.deepEqual({ ...m.vm.panelMask.value }, { saved: true, hasTail: false, value: '****', text: '已隐藏 ****' })
    m.vm.clear()

    // 非 DEMO- 短值仍受未接入核验限制，不伪造成功。
    m.vm.view('medical')
    assert.equal(m.vm.visible.value, '')
    assert.equal(m.vm.message.value, '证件身份核验服务尚未接入，当前仅展示尾号')
  }

  // 清空短值可行且不加真实证件格式规则。
  m.vm.openPanel('medical', 'clear')
  m.vm.submitPanel(true)
  assert.equal(person.documents.medical, '')
  assert.equal(m.vm.docMask('medical').saved, false)

  // 正常长号（5 位及以上）仍仅显示后 4 位，保留 DEMO- 样例展开与核验失败拦截。
  setDocument(m.accounts.demo, m.first, 'identity', ' DEMO-LONG-9876 ')
  assert.deepEqual({ ...m.vm.docMask('identity') }, { saved: true, hasTail: true, value: '9876', text: '尾号 9876' })
  m.vm.openPanel('identity', 'update')
  assert.deepEqual({ ...m.vm.panelMask.value }, { saved: true, hasTail: true, value: '9876', text: '尾号 9876' })
  m.vm.clear()
  m.fault.value = '核验失败'
  m.vm.view('identity')
  assert.equal(m.vm.visible.value, '')
  assert.equal(m.vm.message.value, '本次核验失败，请重新核验')
  m.vm.view('identity')
  assert.equal(m.vm.visible.value, 'identity')
})

test('B09 invalidates stale add/update/clear/legacy panels on target change without affecting other items', () => {
  const m = mountDocumentsScript()
  const person = m.accounts.demo.family.find((p) => p.id === m.first)
  const order = {
    patientId: m.first,
    status: '待服务',
    requirements: ['identity', 'medical'],
    grants: { identity: 'chen', medical: 'chen' },
  }
  m.accounts.demo.orders = [order]

  // 1. 更正面板打开后同档同项被换为「同尾号新值」并重授：旧更正失效，新值与授权保留。
  setDocument(m.accounts.demo, m.first, 'identity', 'DEMO-OLD-1111')
  order.grants.identity = 'chen'
  order.status = '待服务'
  m.vm.openPanel('identity', 'update')
  m.vm.value.value = 'DEMO-STALE-2222'
  setDocument(m.accounts.demo, m.first, 'identity', 'DEMO-NEW-1111')
  order.grants.identity = 'lin'
  order.status = '待服务'
  assert.equal(m.vm.panelStale.value, true)
  assert.equal(m.vm.value.value, '')
  assert.match(m.vm.panelError.value, /已变化/)
  m.vm.fillSample()
  assert.equal(m.vm.value.value, '')
  m.vm.value.value = 'DEMO-STALE-3333'
  assert.match(m.vm.panelError.value, /已变化/)
  m.vm.submitPanel(false)
  assert.equal(person.documents.identity, 'DEMO-NEW-1111')
  assert.equal(order.grants.identity, 'lin')
  assert.equal(order.status, '待服务')

  // ABA：外部改回原值后仍保持失效，必须关闭重开。
  setDocument(m.accounts.demo, m.first, 'identity', 'DEMO-OLD-1111')
  order.grants.identity = 'zhao'
  order.status = '待服务'
  assert.equal(m.vm.panelStale.value, true)
  m.vm.submitPanel(false)
  assert.equal(person.documents.identity, 'DEMO-OLD-1111')
  assert.equal(order.grants.identity, 'zhao')

  // 关闭重开后恢复正常操作，且修改另一项（医保卡）不干扰当前身份证面板。
  m.vm.clear()
  m.vm.openPanel('identity', 'update')
  setDocument(m.accounts.demo, m.first, 'medical', 'DEMO-MED-8888')
  assert.equal(m.vm.panelStale.value, false)
  m.vm.value.value = 'DEMO-UPD-4444'
  m.vm.submitPanel(false)
  assert.equal(person.documents.identity, 'DEMO-UPD-4444')
  assert.equal(person.documents.medical, 'DEMO-MED-8888')

  // 2. 清空面板打开后同档同项被换为「同尾号新值」并重授：旧清空被拦，新值与授权保留。
  m.vm.openPanel('identity', 'clear')
  setDocument(m.accounts.demo, m.first, 'identity', 'DEMO-OTHER-4444')
  order.grants.identity = 'lin'
  order.status = '待服务'
  assert.equal(m.vm.panelStale.value, true)
  m.vm.submitPanel(true)
  assert.equal(person.documents.identity, 'DEMO-OTHER-4444')
  assert.equal(order.grants.identity, 'lin')
  assert.equal(order.status, '待服务')

  // 3. 补充面板打开后外部提前写入同项并授权：旧补充被拦，不覆盖新值与授权。
  m.vm.clear()
  setDocument(m.accounts.demo, m.first, 'medical', '')
  m.vm.openPanel('medical', 'add')
  m.vm.value.value = 'DEMO-MED-STALE'
  setDocument(m.accounts.demo, m.first, 'medical', 'DEMO-MED-FRESH')
  order.grants.medical = 'lin'
  order.status = '待服务'
  assert.equal(m.vm.panelStale.value, true)
  m.vm.value.value = 'DEMO-MED-RETRY'
  m.vm.submitPanel(false)
  assert.equal(person.documents.medical, 'DEMO-MED-FRESH')
  assert.equal(order.grants.medical, 'lin')

  // 4. 非响应式底层直改时，提交入口兜底拦截旧确认。
  m.vm.clear()
  m.vm.openPanel('medical', 'clear')
  const rawPerson = m.rawAccounts.demo.family.find((p) => p.id === m.first)
  rawPerson.documents.medical = 'DEMO-MED-BYPASS'
  order.grants.medical = 'chen'
  order.status = '待服务'
  m.vm.submitPanel(true)
  assert.equal(m.vm.panelStale.value, true)
  assert.match(m.vm.panelError.value, /已变化/)
  assert.equal(rawPerson.documents.medical, 'DEMO-MED-BYPASS')
  assert.equal(order.grants.medical, 'chen')

  // 5. 外观 A legacy 路径同样拦截过期确认。
  m.vm.clear()
  m.secondAppearance.value = false
  m.vm.openLegacyEdit('identity')
  m.vm.value.value = 'DEMO-LEG-OLD'
  setDocument(m.accounts.demo, m.first, 'identity', 'DEMO-LEG-NEW')
  order.grants.identity = 'zhao'
  m.vm.updateLegacy()
  assert.equal(person.documents.identity, 'DEMO-LEG-NEW')
  assert.equal(order.grants.identity, 'zhao')

  // 6. 切档、切账号、离页（onHide / onUnload）均立即清空敏感输入、面板状态与展开态。
  m.secondAppearance.value = true
  m.vm.clear()
  m.vm.view('identity')
  assert.equal(m.vm.visible.value, 'identity')
  m.vm.openPanel('identity', 'update')
  m.vm.value.value = 'DEMO-SENSITIVE'
  m.load({ id: m.second })
  assert.deepEqual([m.vm.edit.value, m.vm.value.value, m.vm.visible.value, m.vm.panelStale.value], ['', '', '', false])

  m.load({ id: m.first })
  m.vm.openPanel('identity', 'update')
  m.vm.value.value = 'DEMO-SENSITIVE'
  m.activeId.value = 'other'
  assert.deepEqual([m.vm.edit.value, m.vm.value.value, m.vm.visible.value], ['', '', ''])

  m.activeId.value = 'demo'
  m.vm.view('identity')
  m.vm.openPanel('identity', 'update')
  m.vm.value.value = 'DEMO-SENSITIVE'
  m.hide()
  assert.deepEqual([m.vm.edit.value, m.vm.value.value, m.vm.visible.value], ['', '', ''])

  m.vm.openPanel('identity', 'update')
  m.vm.value.value = 'DEMO-SENSITIVE'
  m.unload()
  assert.deepEqual([m.vm.edit.value, m.vm.value.value, m.vm.visible.value], ['', '', ''])
})
