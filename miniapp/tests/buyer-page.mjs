import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

const buyerAreaSource = readFileSync(new URL('../utils/buyer-area.js', import.meta.url), 'utf8')
  .replace(/^import .*$/gm, '')
  .replace('export function', 'function')
const makeRef = initial => {
  let inner = initial
  const subs = new Set()
  return {
    get value() {
      if (activeTracker) subs.add(activeTracker)
      return inner
    },
    set value(next) {
      if (Object.is(inner, next)) return
      inner = next
      for (const sub of Array.from(subs)) sub()
    },
  }
}
let activeTracker = null
const makeComputed = getter => {
  let dirty = true
  let cached
  const subs = new Set()
  const invalidate = () => {
    if (dirty) return
    dirty = true
    for (const sub of Array.from(subs)) sub()
  }
  return {
    get value() {
      if (activeTracker) subs.add(activeTracker)
      if (dirty) {
        const prev = activeTracker
        activeTracker = invalidate
        try { cached = getter() } finally { activeTracker = prev }
        dirty = false
      }
      return cached
    },
  }
}
const tick = () => new Promise(resolve => setImmediate(resolve))
const ref = makeRef
export const makeAreas = (id, ids = [id], canSwitch = ids.length > 1) => ({
  id,
  canSwitch,
  areas: ids.map(rowId => ({ id: rowId, name: '地区' + rowId, path: '省 / 地区' + rowId })),
})
export function mountBuyer(script, overrides = {}, bindings = {}) {
  const reads = [], navigations = [], toasts = [], asBuyerCalls = [], hooks = {}, watchers = []
  let appCurrent = overrides.appCurrent ?? true
  let buyerRole = overrides.role ?? null
  let autoFailNav = false
  let areaErrorNext = ''
  let nextAreas = overrides.areas ?? makeAreas(7, [7, 8], true)
  let accessError = false
  let profileError = false

  const readSource = s => typeof s === 'function' ? s() : s.value
  const watch = (source, callback, options = {}) => {
    const many = Array.isArray(source)
    const read = () => many ? source.map(readSource) : [readSource(source)]
    let previous = read()
    const run = (force = false) => {
      const next = read()
      if (!force && next.every((value, index) => previous[index] === value)) return
      const old = previous
      previous = next
      callback(many ? next : next[0], many ? old : old[0])
    }
    watchers.push(run)
    if (options.immediate) run(true)
  }
  function flush() {
    for (let i = 0; i < 6; i++) watchers.forEach(fn => fn())
  }
  async function sync() {
    flush()
    await tick()
    flush()
  }

  const readPeople = input => {
    const task = Promise.withResolvers()
    reads.push({ ...task, input: { ...input }, keys: Object.keys(input).sort() })
    return task.promise
  }

  const context = {
    ref,
    shallowRef: ref,
    computed: makeComputed,
    watch,
    onLoad: fn => { hooks.load = fn },
    onShow: fn => { hooks.show = fn },
    onHide: fn => { hooks.hide = fn },
    onUnload: fn => { hooks.unload = fn },
    onReachBottom: fn => { hooks.reachBottom = fn },
    readPeople,
    configurationStatus: ref(overrides.configurationStatus ?? 'ready'),
    areaError: ref(overrides.areaError ?? ''),
    savingArea: ref(false),
    serviceAreas: ref(overrides.serviceAreas ?? nextAreas),
    signedIn: ref(overrides.signedIn ?? true),
    profile: ref(Object.hasOwn(overrides, 'profile') ? overrides.profile : { user_no: 'U1' }),
    unverifiedRenewals: ref(overrides.unverifiedRenewals ?? 0),
    currentBuyerRole: () => context.configurationStatus.value === 'ready' ? buyerRole : null,
    isSessionAppCurrent: () => appCurrent,
    asBuyer: (role, action, input) => {
      asBuyerCalls.push({ role, input: { ...input } })
      return action(input)
    },
    checkAppAccess: async () => {
      if (accessError) throw new Error('access_failed')
      if (overrides.refreshConfig) {
        context.configurationStatus.value = 'loading'
        flush()
        context.configurationStatus.value = 'ready'
      }
      flush()
    },
    readProfile: async () => {
      if (profileError) throw new Error('profile_failed')
      if (overrides.profileAfterRead) context.profile.value = overrides.profileAfterRead
      flush()
    },
    refreshServiceAreas: async () => {
      context.areaError.value = areaErrorNext
      if (!areaErrorNext) context.serviceAreas.value = nextAreas
      flush()
    },
    chooseServiceArea: async (_list, id) => {
      nextAreas = makeAreas(id, nextAreas.areas.map(row => row.id), nextAreas.canSwitch)
      context.serviceAreas.value = nextAreas
      flush()
    },
    uni: {
      navigateTo: opts => {
        navigations.push(opts.url)
        if (autoFailNav) opts.fail?.()
      },
      showToast: payload => toasts.push(payload),
    },
  }

  Object.assign(context, bindings)
  const api = runInNewContext(buyerAreaSource + '\n' + script, context)
  hooks.load?.(overrides.query)
  if (overrides.show !== false) hooks.show()
  return {
    ...context,
    ...api,
    ...hooks,
    flush,
    sync,
    reads,
    navigations,
    toasts,
    asBuyerCalls,
    setAppCurrent(value) { appCurrent = value },
    setRole(value) { buyerRole = value },
    setFailNav(value) { autoFailNav = value },
    setAreaErrorNext(value) { areaErrorNext = value },
    setNextAreas(value) { nextAreas = value },
    setAccessError(value) { accessError = value },
    setProfileError(value) { profileError = value },
  }
}
