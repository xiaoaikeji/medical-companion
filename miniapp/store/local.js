import { wallet, reconcile } from '../utils/income.js'
import { score } from '../utils/reviews.js'
import { createMarket } from '../mock/benefits.js'
import { initBenefits, refreshAccount, transfer } from '../utils/benefits.js'
import { createTeam, copy } from '../utils/schedule.js'
import { now } from '../mock/booking.js'
import { synchronize } from '../utils/staff.js'
import { services } from '../mock/services.js'
import { restoreSamples } from '../utils/settlement.js'
// 仅开发预览。账号按编号隔离，只有离线测试账号主动保存的虚构样例可跨编译续用。
import { computed, reactive, ref, watch } from 'vue'
import { onShow } from '@dcloudio/uni-app'
import { signedIn, profile, signIn, signOut, demoMode } from '@/store/session.js'
import { configurationStatus, onAppDisabled } from '@/store/app-configuration.js'
import { catalog, preview, region } from '@/store/catalog.js'
import { badgeSamples, orders } from '@/mock/orders.js'
import { localAccount, switchable } from '@/utils/family.js'
import { bookableDates, publicPeople, workerOptions } from '@/utils/people.js'

const accounts = reactive({})
export const market = reactive(createMarket())
export const localAccountById = (id) => accounts[id]
export function refreshBenefits() {
  for (const r of market.gifts)
    if (r.status === '待领取' && r.end <= businessTime())
      transfer(accounts[r.owner], accounts[r.owner], r.key, '到期')
  for (const account of Object.values(accounts)) refreshAccount(account)
}
export const team = reactive(createTeam())
let serial = 1
let reference = Date.now()
export const businessTime = () => now + Date.now() - reference
export function advanceTo(at) {
  if (at > businessTime()) reference = now + Date.now() - at
}
export function records() {
  return Object.values(accounts).flatMap((account) => account.orders.map((order) => ({ account, order })))
}
export function synchronizeOrders() {
  const rows = records()
  for (const { account, order } of rows) synchronize(account, order, Date.now(), businessTime())
  reconcile(rows, team, localAccountById, businessTime())
}
function attach(account) {
  initBenefits(account, market)
  const trial = account.passes.find((c) => c.id === 'first' && c.ids[0] === 'trial')
  if (trial) Object.assign(trial, { ids: ['halfday'], minutes: 120 })
  account.lookup = localAccountById
  account.agenda = () => records().map((r) => r.order)
  account.nextNumber = () => ++serial
  account.time = businessTime
  account.team = team
  wallet(account)
  account.identity ??= account.id
  const worker = team.find((w) => w.user === account.id)
  if (worker) {
    account.application = worker
    account.nickname = worker.name
  }
  return account
}
const slot = ref('demo')
export const lab = reactive({
  open: true,
  verifyMobile: false,
  fault: '',
  role: '用户',
  epoch: 0,
  closed: false,
  disabled: false,
  busy: false,
})
export const active = computed(
  () =>
    configurationStatus.value !== 'disabled' &&
    !lab.disabled &&
    !lab.closed &&
    signedIn.value &&
    profile.value?.user_no &&
    (demoMode ? slot.value : profile.value.user_no),
)
export const cacheKey = (id) => 'peizhen:profile:' + uni.getAccountInfoSync?.()?.miniProgram?.appId + ':' + id
export const owner = computed(() => lab.role === '用户' && active.value)
export const user = computed(() => active.value && accounts[active.value])
export const fallback = '/pages/index/index'
export const allowed = computed(() => {
  const a = user.value
  const app = a?.application
  return switchable(app, a) && (!app.week || team.includes(app))
})
export const toast = (title) => uni.showToast({ title, icon: 'none' })
export const back = () =>
  getCurrentPages().length > 1 ? uni.navigateBack() : uni.switchTab({ url: fallback })
export const notice = ref(null)
export const selection = reactive({ key: '', patientId: '' })

function invalidate() {
  lab.epoch++
  notice.value = null
  lab.role = '用户'
  selection.key = selection.patientId = ''
}
watch(
  active,
  (id) => {
    invalidate()
    if (id && !accounts[id]) {
      const account = attach(localAccount(id, demoMode && id === 'order-badges' ? badgeSamples() : orders))
      if (id === lab.successor) account.identity = lab.original
      if (demoMode) {
        const saved = uni.getStorageSync(cacheKey(id))
        if (saved?.nickname) account.nickname = saved.nickname
        if (saved?.avatar) account.avatar = saved.avatar
      }
      accounts[id] = account
    }
    if (id) {
      restoreSamples(accounts[id], services)
      refreshBenefits()
    }
  },
  { immediate: true, flush: 'sync' },
)
onAppDisabled(invalidate)

const opening = new Set()
export function go(path, args = {}, replace = false) {
  if (!preview.value) return
  const params = Object.keys(args)
    .filter((k) => args[k] != null)
    .map((k) => encodeURIComponent(k) + '=' + encodeURIComponent(args[k]))
  const url = '/pages/' + path + (params.length ? '?' + params.join('&') : '')
  if (opening.has(url)) return
  opening.add(url)
  const open = replace ? uni.redirectTo : uni.navigateTo
  open({
    url,
    fail: () => toast('打开失败，请返回重试'),
    complete: () =>
      setTimeout(() => {
        opening.delete(url)
      }, 260),
  })
}
export function requireUser() {
  if (owner.value) return true
  if (!active.value) go('ucenter/login')
  return false
}
export function privatePage() {
  const epoch = lab.epoch
  const valid = computed(() => !!owner.value && epoch === lab.epoch)
  onShow(() => {
    if (!valid.value && preview.value) uni.reLaunch({ url: fallback })
  })
  return valid
}
export function consume(name) {
  if (lab.fault !== name) return false
  lab.fault = ''
  return true
}
export function changeRole(staff) {
  if (staff && lab.role === '服务人员') return
  if (staff && !allowed.value) return toast('当前不具备服务人员资格')
  invalidate()
  if (staff) {
    const app = user.value.application
    if (!app.week) {
      const model =
        team.find((w) =>
          w.projects.includes({ 就医陪诊: 'halfday', 代取报告: 'report', 长者陪伴: 'sc-talk' }[app.skill]),
        ) || team[0]
      const id = 'local-' + user.value.id
      const project = { 就医陪诊: 'halfday', 代取报告: 'report', 长者陪伴: 'sc-talk' }[app.skill] || 'halfday'
      const data = {
        ...copy(model),
        ...app,
        user: user.value.id,
        id,
        projects: [project],
        cities: [app.region],
        district: app.scope === '全市' ? '' : app.scope,
        certificates: [
          {
            id: project,
            status: '已通过',
            proof: app.material || true,
            expires: app.expiry ? Date.parse(app.expiry + 'T23:59:59+08:00') : 0,
          },
        ],
        districts: undefined,
        week: Array.from({ length: 7 }, () => []),
        dates: {},
        leaves: [],
        history: [],
        excluded: [],
        blocked: [],
      }
      const pos = team.findIndex((w) => w.id === id)
      if (pos >= 0) team.splice(pos, 1, data)
      else team.push(data)
      user.value.application = team.find((w) => w.id === id)
    }
    lab.role = '服务人员'
  }
  const epoch = lab.epoch
  uni.reLaunch({
    url: staff ? '/pages/join/staff' : fallback,
    fail() {
      if (epoch !== lab.epoch) return
      invalidate()
      toast('切换失败，请从首页重试')
      uni.switchTab({ url: fallback })
    },
  })
}
export function restoreLogin() {
  const a = accounts[slot.value]
  if (!demoMode || !a || !lab.disabled || a.closed) return
  a.accountDisabled = false
  if (a.application) a.application.accountDisabled = false
  accountSlot(a.id)
}
export function accountSlot(id, staff = false, no = '', giftKey = '') {
  if (!demoMode) return toast('当前使用后台账号')
  invalidate()
  if (accounts[id]?.closed || accounts[id]?.accountDisabled) return toast('原账号不可用')
  lab.disabled = lab.closed = false
  lab.fault = ''
  slot.value = id
  if (!signedIn.value) signIn()
  if (staff && allowed.value) return changeRole(true)
  if (staff) toast('当前不具备服务人员资格')
  uni.reLaunch({
    url: giftKey
      ? '/pages/benefits/cards?key=' + encodeURIComponent(giftKey)
      : no
        ? '/pages/orders/detail?no=' + encodeURIComponent(no)
        : fallback,
  })
}
// Opt-in handoff between development builds. Never store session credentials or profile images.
const fixtureKey = () => cacheKey('synthetic-orders-v5')
export function checkpoint(restore = false) {
  if (!demoMode || !owner.value || owner.value !== 'demo') return toast('请使用下单测试账号')
  if (!restore) {
    const samples = Object.fromEntries(
      Object.entries(accounts).map(([id, { market, team, application, ...a }]) => [id, a]),
    )
    const synthetic = JSON.parse(
      JSON.stringify({ market, accounts: samples, team, serial, time: businessTime() }, (key, v) =>
        key === 'images' && Array.isArray(v)
          ? v.filter((p) => typeof p === 'string' && p.startsWith('/static/care/'))
          : [
                'avatar',
                'material',
                'images',
                'photo',
                'point',
                'access',
                'phone',
                'emergencyPhone',
                'mobile',
                'payout',
                'proofs',
              ].includes(key) && !(typeof v === 'string' && v.startsWith('/static/care/'))
            ? undefined
            : v,
      ),
    )
    try {
      uni.setStorageSync(fixtureKey(), synthetic)
    } catch {
      return toast('本机存储失败，请检查空间')
    }
    return toast('本机测试进度已保存')
  }
  const data = uni.getStorageSync(fixtureKey())
  if (!data?.accounts?.demo || !data.market?.sales) return toast('没有本轮记录')
  if (market.sales.length || records().some((r) => !r.order.legacy))
    return toast('本轮已有交易，请先核对当前进度')
  Object.assign(market, data.market)
  team.splice(0, team.length, ...data.team)
  serial = data.serial
  reference = Date.now() - (data.time - now)
  for (const [id, item] of Object.entries(data.accounts)) {
    for (const o of item.orders) {
      if (o.rating) o.rating.images ??= []
      if (o.report) o.report.images ??= []
      for (const c of o.complaints || []) c.images ??= []
    }
    accounts[id] = attach(item)
  }
  refreshBenefits()
  accountSlot('demo')
}
export function resetPreview() {
  if (demoMode) uni.removeStorageSync(fixtureKey())
  if (!demoMode) return toast('当前使用后台账号')
  lab.verifyMobile = false
  for (const id of Object.keys(accounts)) {
    uni.removeStorageSync(cacheKey(id))
    if (accounts[id].avatar)
      uni.getFileSystemManager().removeSavedFile({ filePath: accounts[id].avatar, fail() {} })
    delete accounts[id]
  }
  Object.assign(market, createMarket())
  notice.value = null
  lab.original = lab.successor = ''
  lab.open = true
  team.splice(0, team.length, ...createTeam())
  reference = Date.now()
  accounts.demo = attach(localAccount('demo', orders))
  accounts.other = attach(localAccount('other'))
  restoreSamples(accounts.demo, services)
  accountSlot('demo')
}
export async function exitPreview(reason) {
  if (!demoMode) return toast('当前使用后台账号')
  if (lab.busy) return
  lab.busy = true
  try {
    if (reason === '注销') {
      const a = user.value
      if (!a?.closed) return toast('请先完成注销检查')
      notice.value = null
      uni.removeStorageSync(cacheKey(a.id))
      const snapshot = uni.getStorageSync(fixtureKey())
      if (snapshot?.accounts?.[a.id]) uni.removeStorageSync(fixtureKey())
      lab.original = a.identity
      lab.closed = true
      slot.value = lab.successor = 'fresh-' + Date.now()
    }
    if (reason === '停用') {
      user.value.accountDisabled = true
      if (user.value.application) user.value.application.accountDisabled = true
      lab.disabled = true
    }
    await signOut()
    if (reason === '过期' && !lab.closed && !lab.disabled && configurationStatus.value === 'demo')
      await signIn()
    uni.reLaunch({ url: reason === '过期' ? fallback : '/pages/ucenter/login' })
  } finally {
    lab.busy = false
  }
}
let lastKey = '',
  clicked = 0
export function toggleSave(key) {
  if (lastKey === owner.value + key && Date.now() - clicked < 400) return
  lastKey = owner.value + key
  clicked = Date.now()
  if (!requireUser()) return
  const list = user.value.saved
  const i = list.indexOf(key)
  if (i === -1) list.unshift(key)
  else list.splice(i, 1)
  toast(i < 0 ? '已收藏' : '已取消收藏')
}
export function saved(key) {
  return !!owner.value && user.value.saved.includes(key)
}
// 演示指定人员不可选时的入口，不改动工作台的实际排班。
export const bookingTeam = computed(() => {
  const scene = catalog.value?.scene
  if (scene === '无可指定人员') return []
  if (scene === '人员休息') return team.map(w => w.id === 'chen' ? { ...w, rest: true } : w)
  if (scene === '长姓名与项目') return team.map(w => {
    const profile = catalog.value.people.find(p => p.id === w.id)
    return profile ? { ...w, name: profile.name, title: profile.title } : w
  })
  return team
})

const checkedAt = ref(businessTime())
export function refreshPeople() {
  checkedAt.value = businessTime()
}
function audience(rows) {
  return { id: active.value, team: bookingTeam.value, orders: rows.map(r => r.order) }
}
export function selectableWorkers(draft, account = audience(records())) {
  return workerOptions(account, draft, bookingTeam.value)
}
export const people = computed(() => {
  const rows = records()
  return publicPeople(catalog.value, audience(rows), checkedAt.value)
    .map(person => ({ ...person, score: score(rows, person.id) }))
})
export function personItems(id) {
  const person = people.value.find(p => p.id === id)
  if (!person) return []
  const account = audience(records())
  const worker = account.team.find(p => p.id === id)
  return catalog.value.items.filter(item => person.projects.includes(item.id)).map(item => ({
    ...item,
    dates: bookableDates(account, worker, {
      item, region: region.value, days: catalog.value.days, clockAt: checkedAt.value,
    }, true),
  }))
}
