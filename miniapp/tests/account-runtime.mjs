import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { createSessionClient } from '../request/session.js'

function evaluate(path, context, names) {
  const source = readFileSync(new URL('../' + path + '.js', import.meta.url), 'utf8')
    .replace(/\/\/ #ifdef PEIZHEN_PREVIEW[\s\S]*?\/\/ #endif/g, '')
    .replace(/^import .*|^export \{.*\}/gm, '').replace(/^export /gm, '')
  return runInNewContext(source + '\n;({' + names + '})', context)
}

const ref = value => ({ value })
export const plain = value => JSON.parse(JSON.stringify(value))
export const credential = user_no => ({ token: 'test-' + user_no, expires_at: new Date(Date.now() + 3600000).toISOString(), user_no })
export const ok = data => ({ statusCode: 200, data })
export const expired = { statusCode: 401, data: { code: 'session_expired' } }

export function delayed(reply) {
  let sent, release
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

export function accountRuntime(resource, names, replies, saved = credential('a'), pageApp = 'testA', { demo } = {}) {
  const app = ref('testA'), configurationStatus = ref('ready'), calls = [], writes = []
  const uni = {
    getAccountInfoSync: () => ({ miniProgram: { appId: app.value } }),
    getStorageSync: () => saved, setStorageSync: (_, data) => writes.push(data), removeStorageSync() {}, showToast() {},
    login: async () => ({ code: 'test' }),
    async request(options) {
      calls.push(options)
      if (options.method === 'DELETE') return { statusCode: 204 }
      if (!replies.length) throw Error('offline')
      const next = replies.shift()
      const response = typeof next === 'function' ? await next(options) : await next
      if (response instanceof Error) throw response
      return response
    },
  }
  const api = evaluate('config/api', { process: { env: { VITE_PEIZHEN_API_ORIGIN: 'https://' + resource + '.invalid' } } },
    'API_ORIGIN, buildApiUrl')
  const parts = evaluate('request/photo-parts', { uni }, 'photoParts')
  const http = evaluate('request/http', { ...api, ...parts, uni }, 'wechatAppId, requestApp')
  const common = { ...api, ...http, uni, ref, configurationStatus, onAppDisabled() {},
    pauseApp: () => { configurationStatus.value = 'disabled' } }
  const auth = evaluate('store/session', { ...common, createSessionClient, deviceContext: () => ({}),
    createEntryQueue: () => ({ activate() {}, pruneSessions() {}, leave() {} }),
  }, 'signedIn, profile, isSessionAppCurrent, requestForUser, signOut, readProfile, unverifiedRenewals, demoMode, currentBuyerRole, currentStaffRole, readSessionRole, switchSessionRole, asBuyer, requestForStaff, requestCancellationCheck')
  app.value = pageApp
  const context = demo === undefined ? { ...common, ...auth } : { ...common, ...auth, demoMode: demo }
  const page = evaluate('request/account-page', context, 'readAccountPage, readAccountItem, postAppointmentAction, nonEmptyText, positiveInt, nonNegativeInt, parseTimestamp')
  const cashier = ['appointment-payments', 'purchase-checkout'].includes(resource) ? {
    ...evaluate('utils/wechat-pay', { uni }, 'requestWechatPayment'),
    ...evaluate('request/cashier-params', page, 'cashierParams'),
  } : {}
  if (resource === 'purchase-checkout') {
    Object.assign(cashier, evaluate('request/purchase-payments', { ...context, ...page }, 'queryMembershipPayment, queryPassPayment'))
  }
  const staff = resource === 'staff-orders' ? evaluate('request/staff-projection', {}, 'projectInvitation, projectStaffPage, projectAssignment') : {}
  const plan = ['appointment-overtime', 'staff-overtime'].includes(resource)
    ? evaluate('request/overtime-plan', { ...page }, 'quantity, validTime, planKeys, readPlan') : {}
  const methods = evaluate('request/' + resource, { ...context, ...page, ...cashier, ...staff, ...plan }, names)
  return { ...auth, ...methods, app, configurationStatus, calls, writes, uni }
}
