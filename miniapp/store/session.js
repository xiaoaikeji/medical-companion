import { ref } from 'vue'
import { API_ORIGIN, wechatAppId, requestApp } from '../request/http.js'
import { createSessionClient } from '../request/session.js'
import { pauseApp } from '../utils/app-access.js'
import { deviceContext, entrySource } from '../utils/login-context.js'
import { configurationStatus, onAppDisabled } from './app-configuration.js'
import { createEntryQueue } from './entry-scenes.js'

const appId = wechatAppId()
let localSession = false
// #ifdef PEIZHEN_PREVIEW
localSession = !API_ORIGIN && process.env.NODE_ENV !== 'production'
// #endif
export const demoMode = localSession
const storageKey = (demoMode ? 'peizhen-local:' : 'peizhen-session:' + API_ORIGIN + ':') + appId
const saved = uni.getStorageSync(storageKey)
export const signedIn = ref(!!(demoMode ? saved?.user_no : saved?.token))
export const profile = ref(demoMode && signedIn.value ? { user_no: saved.user_no } : null)
export const sessionEndReason = ref('')
// 旧凭证无编号时，续登前后 signedIn 都为 true，依赖原身份的页面仍需收回旧资料。
export const unverifiedRenewals = ref(0)
// The only role authority lives on the server. Keep a page's immutable
// snapshot in memory. Never upgrade an old draft to the newest role token.
let activeRole = null
let roleOwner = ''
let roleRequest = null
let roleGeneration = 0
let roleRequired = false
let buyerScope = null

let profileVersion = 0
let handlingAppDisabled = false
const entries = demoMode ? null : createEntryQueue({ storage: uni, sessionKey: storageKey, submit: postVisit })
if (saved?.token) {
  if (saved.user_no) entries?.activate(saved.user_no)
  else entries?.pruneSessions(saved.session_id)
} else {
  entries?.pruneSessions()
}

function save(value) {
  if (value) uni.setStorageSync(storageKey, value)
  else uni.removeStorageSync(storageKey)
}

const client = createSessionClient({
  saved: demoMode ? null : saved,
  save, deviceContext,
  onUnverifiedRenewal: () => { unverifiedRenewals.value++ },
  loginCode: async () => {
    try { return (await uni.login({ provider: 'weixin' })).code }
    catch { throw new Error('微信登录失败，请重试') }
  },
  // Let createSessionClient validate request freshness before pausing the app or retiring the session.
  send: (path, options) => requestApp(appId, path, options),
  changed: (active, detail) => {
    if (roleRequired || !active) {
      invalidateRole()
      if (!active) roleRequired = false
    }
    sessionEndReason.value = active ? '' : detail || ''
    signedIn.value = active
    if (active) {
      if (client.userNo) entries?.activate(client.userNo, detail)
      else entries?.pruneSessions(client.pendingSessionId)
    } else {
      profileVersion++
      profile.value = null
      entries?.leave()
      if (detail === 'account_disabled') uni.showToast({ title: '账号已停用', icon: 'none' })
      if (detail === 'app_disabled' && !handlingAppDisabled) {
        handlingAppDisabled = true
        try { pauseApp() }
        finally { handlingAppDisabled = false }
      }
    }
  },
})

if (!demoMode) {
  // Configuration and private-endpoint disablement share the same session invalidation path.
  onAppDisabled(() => {
    if (handlingAppDisabled) return
    handlingAppDisabled = true
    try { client.signOut('app_disabled').catch(() => {}) }
    finally { handlingAppDisabled = false }
  })
}

export async function readProfile() {
  if (demoMode) return profile.value
  const version = profileVersion
  let result
  try {
    result = await client.request('me')
  } catch (error) {
    if (error && typeof error === 'object' && !error.stage) error.stage = 'profile'
    throw error
  }
  if (!result?.user_no) {
    const error = new Error('未取得本人资料，请重试')
    error.stage = 'profile'
    throw error
  }
  if (version !== profileVersion) throw new Error('登录状态已更新，请重试')
  profile.value = result
  return profile.value
}

// 分包页面可能晚于会话加载。业务读写以会话初始化时的应用为准。
export function isSessionAppCurrent() {
  return !!appId && wechatAppId() === appId
}

function invalidateRole() {
  roleGeneration++
  activeRole = null
  roleOwner = ''
  roleRequest = null
}

function changedRole() {
  const error = new Error('身份已变化，请重新进入')
  error.code = 'role_changed'
  return error
}

function roleAccount(owner) {
  return !demoMode && isSessionAppCurrent() && configurationStatus.value === 'ready' && signedIn.value &&
    !!owner && owner === profile.value?.user_no && owner === client.userNo
}

function isRole(role, name) {
  return !!role && role === activeRole && role.role === name && !roleRequest && roleAccount(roleOwner)
}

function projection(data) {
  if (!data || typeof data !== 'object' || Array.isArray(data) ||
      !['role', 'role_version', 'can_enter', 'status'].every(k => Object.prototype.hasOwnProperty.call(data, k))) throw changedRole()
  const { role, role_version, can_enter, status } = data
  if (!['user', 'staff'].includes(role) || typeof role_version !== 'string' || !/^[a-f0-9]{64}$/.test(role_version) ||
      (status !== null && (!Number.isInteger(status) || Object.is(status, -0) || status < 0 || status > 4)) ||
      can_enter !== (status === 1 || status === 4) || (role === 'staff' && !can_enter)) throw changedRole()
  return Object.freeze({ role, role_version, can_enter, status })
}

async function resolveRole(target, previous, operation = {}) {
  const owner = profile.value?.user_no
  if (!roleAccount(owner) || roleRequest) throw changedRole()
  if (target && (!isRole(previous, target === 'staff' ? 'user' : 'staff') ||
      (target === 'staff' && !previous.can_enter))) throw changedRole()
  invalidateRole()
  roleRequired = true
  roleRequest = operation
  const current = () => roleRequest === operation && roleAccount(owner)
  try {
    const request = { expectedStatus: 200 }
    if (target) Object.assign(request, { method: 'POST', data: { role_version: previous.role_version } })
    const row = await client.request(target ? 'session/role/' + target : 'session/role', request, current)
    const next = projection(row)
    if (!current() || (target && (next.role !== target || next.role_version === previous.role_version))) throw changedRole()
    roleOwner = owner
    activeRole = next
    return next
  } finally {
    if (roleRequest === operation) roleRequest = null
  }
}

export function currentBuyerRole() {
  return isRole(activeRole, 'user') ? activeRole : null
}

export function currentStaffRole() {
  return isRole(activeRole, 'staff') ? activeRole : null
}

export async function readSessionRole() {
  if (arguments.length) throw changedRole()
  // A rapid hide/show can request the same role while its GET is still pending.
  // Share only that live read. A switch never supplies a role to another page.
  if (roleRequest?.read && roleAccount(roleRequest.owner)) return roleRequest.read
  const operation = { owner: profile.value?.user_no }
  operation.read = resolveRole(null, null, operation)
  return operation.read
}

export async function switchSessionRole(role, target) {
  if (arguments.length !== 2 || !['user', 'staff'].includes(target)) throw changedRole()
  return resolveRole(target, role)
}

async function scopedRequest(role, name, path, options) {
  if (!isRole(role, name)) throw changedRole()
  const current = () => isRole(role, name)
  try {
    const result = await client.request(path, { ...options, roleVersion: role.role_version }, current)
    if (!current()) throw changedRole()
    return result
  } catch (error) {
    if (!current()) throw changedRole()
    if (['role_changed', 'role_unavailable', 'staff_unavailable'].includes(error?.code)) invalidateRole()
    throw error
  }
}

// Only checks, never a cancellation or a waiver. Bind both roles to the initiating page.
export async function requestCancellationCheck(role, section, data) {
  const path = 'account/cancellation/' + section
  if (arguments.length === 2 && ['check', 'progress'].includes(section)) {
    return scopedRequest(role, role?.role, path, { expectedStatus: 200 })
  }
  if (arguments.length !== 3 || !['preview', 'benefits/confirm'].includes(section) ||
      !data || typeof data !== 'object' || Array.isArray(data)) throw changedRole()
  return scopedRequest(role, role?.role, path, { method: 'POST', expectedStatus: 200, data })
}

export async function requestForStaff(role, path, options = {}) {
  if (typeof path !== 'string' || /^staff\/application(?:[/?]|$)/.test(path) ||
    !/^staff\/[a-z0-9_]+(?:\/[a-z0-9_]+)*(?:\?[a-z0-9_=&]+)?$/.test(path)) throw changedRole()
  return scopedRequest(role, 'staff', path, options)
}

// Existing buyer actions issue their request before their first await.
// Scope just that call stack, never unrelated work during the network wait.
export async function asBuyer(role, action, ...args) {
  if (!isRole(role, 'user') || typeof action !== 'function' || buyerScope) throw changedRole()
  let result
  buyerScope = role
  try { result = action(...args) }
  finally { buyerScope = null }
  const value = await result
  if (!isRole(role, 'user')) throw changedRole()
  return value
}

export async function requestForUser(path, options, owner) {
  const version = unverifiedRenewals.value
  const generation = roleGeneration
  const buyerPath = /^(?:patients|appointments|people)(?:[/?]|$)|^services\/(?:favorites(?:\?|$)|\d+\/(?:favorite|view)(?:\?|$))/.test(path)
    || /^pass_offers\/[1-9]\d*\/(?:cover|purchase)(?:\/preview)?$/.test(path)
    || /^membership_purchases(?:\/quote)?$/.test(path)
    || /^staff\/application(?:\/|$)/.test(path)
    || /^(?:membership\/benefits(?:\?|$)|(?:coupons|pass_cards)\/[1-9]\d*$)/.test(path)
    || /^(?:membership_purchases|pass_purchases)\/[1-9]\d*\/payment\/(?:query|checkout)$/.test(path)
  if (buyerPath && roleRequired) {
    if (owner !== undefined && owner !== roleOwner) throw changedRole()
    return scopedRequest(buyerScope, 'user', path, options)
  }
  const current = () => version === unverifiedRenewals.value && (!buyerPath || generation === roleGeneration) &&
    (owner === undefined || (owner === client.userNo && owner === profile.value?.user_no &&
      isSessionAppCurrent() && configurationStatus.value === 'ready'))
  const result = await client.request(path, options, current)
  if (buyerPath && generation !== roleGeneration) throw changedRole()
  return result
}

export async function signIn() {
  if (demoMode) {
    // #ifdef PEIZHEN_PREVIEW
    profile.value ||= { user_no: 'demo' }
    save(profile.value)
    signedIn.value = true
    // #endif
    return
  }
  if (configurationStatus.value === 'disabled') throw new Error('当前小程序已暂停服务')
  await client.signIn()
  try { await readProfile() }
  finally { retryEntryReports() }
}

export async function bindPhone({ code } = {}) {
  if (!signedIn.value) throw new Error('请先登录')
  const version = profileVersion
  if (!code?.trim()) throw new Error('未取得微信手机号凭证')
  if (demoMode) throw new Error('未接入手机号验证服务，未绑定')
  const result = await client.request('phone_binding', { method: 'POST', data: { code }, expectedStatus: 200 })
  if (!signedIn.value || version !== profileVersion) throw new Error('账号状态已更新，请重新查看资料')
  if (!result?.mobile || !result.user_no || result.user_no !== client.userNo) throw new Error('未取得验证手机号，请重试')
  profileVersion++
  profile.value = result
  return result
}

export async function updateProfile({ nickname, avatarPath }) {
  if (!signedIn.value || demoMode) throw new Error('请先使用微信账号登录')
  const version = profileVersion
  const change = avatarPath ? { upload: { filePath: avatarPath, name: 'avatar' } } : { data: { nickname } }
  const result = await client.request('me', { ...change, method: 'PUT', expectedStatus: 200 })
  if (!signedIn.value || version !== profileVersion) throw new Error('账号状态已更新，请重新查看资料')
  if (!result?.user_no || result.user_no !== client.userNo || (avatarPath ? !result.avatar_url : result.nickname !== nickname)) {
    throw new Error('资料未获确认，请重新查看')
  }
  profileVersion++
  profile.value = result
}

export function signOut() {
  return client.signOut()
}

export function retryRevocations() {
  if (!demoMode) client.retryRevocations().catch(() => {})
}

export function retryEntryReports() {
  if (!signedIn.value || !entries) return
  if (client.userNo) {
    entries.retry().catch(() => {})
  } else if (entries.hasPendingSession(client.pendingSessionId)) {
    client.ensurePendingSession()
    identifyAndFlushEntries().catch(() => {})
  }
}

async function identifyAndFlushEntries() {
  const version = profileVersion
  const owner = await client.identifySavedSession()
  if (!owner || owner !== client.userNo || version !== profileVersion) return
  if (entries.pending) await entries.retry()
}

export async function noteEntry(options) {
  if (demoMode) return
  const entry = entrySource(options)
  if (!signedIn.value) {
    entries.add(entry)
    return
  }
  if (client.userNo) {
    entries.add(entry)
    try {
      if (entries.pending) await entries.retry()
      else await postVisit({ intended_user_no: client.userNo })
    } catch { /* A pending source is retried on the next foreground entry or reconnection. */ }
    return
  }
  const version = profileVersion
  if (entry || entries.hasPendingSession(client.pendingSessionId)) {
    const pendingSession = client.ensurePendingSession()
    if (pendingSession) entries.addForSession(pendingSession, entry)
  }
  try {
    // An older saved credential has no owner until its authenticated profile is read.
    const owner = await client.identifySavedSession()
    if (!owner || owner !== client.userNo || version !== profileVersion) return
    if (entries.pending) await entries.retry()
    else await postVisit({ intended_user_no: client.userNo })
  } catch { /* A pending source is retried on the next foreground entry or reconnection. */ }
}

async function postVisit(entry) {
  const options = { method: 'POST', data: { ...deviceContext(), ...entry }, expectedStatus: 204 }
  try { await client.request('entry_scenes', options) }
  catch (error) {
    if (error.code !== 'confirmation_required' || client.userNo !== entry.intended_user_no) throw error
    await client.request('entry_scenes', options)
  }
}
