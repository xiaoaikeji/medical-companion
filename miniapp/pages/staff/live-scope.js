import { ref, watch } from 'vue'
import { onHide, onShow, onUnload } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'
import { currentStaffRole, isSessionAppCurrent, profile, readProfile, readSessionRole, signedIn, unverifiedRenewals } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'

// 每次打开都从本会话重取身份。页面只保存本轮可用的上下文，旧回调不能借用新身份。
export function useStaffScope(reset, load) {
  const ready = ref(false)
  const loading = ref(false)
  const error = ref('')
  const renewal = unverifiedRenewals.value
  let owner = profile.value?.user_no
  let epoch = 0
  let shown = false
  let context = null
  let denied = false
  let pendingWrite = null
  let interrupted = false

  function clear(reason = '', cause) {
    epoch++
    ready.value = false
    loading.value = false
    context = null
    error.value = reason
    reset(cause)
  }

  function deny() {
    denied = true
    clear('身份或权限已变化，请返回工作台')
  }

  function authorized(ticket) {
    if (!shown || epoch !== ticket || denied) return false
    if (!isSessionAppCurrent() || !signedIn.value || renewal !== unverifiedRenewals.value ||
        (owner && owner !== profile.value?.user_no) || configurationStatus.value === 'disabled') {
      deny()
      return false
    }
    return true
  }

  function active(ticket) {
    if (!authorized(ticket)) return false
    if (configurationStatus.value !== 'ready') {
      clear('请重新读取当前资料')
      return false
    }
    if (context && currentStaffRole() !== context.role) {
      deny()
      return false
    }
    return true
  }

  function handleError(ticket, cause) {
    if (!shown || ticket !== epoch) return
    if ([401, 403].includes(cause?.statusCode) ||
        ['role_changed', 'role_unavailable', 'staff_unavailable'].includes(cause?.code)) deny()
  }

  async function reload() {
    if (!shown || loading.value || denied) return
    clear()
    const ticket = epoch
    if (!authorized(ticket)) return
    loading.value = true
    try {
      // A page can reappear before the prior write completes. Wait for it to
      // settle, but use only a fresh read to decide what is now permitted.
      if (pendingWrite) await pendingWrite.catch(() => {})
      if (!authorized(ticket)) return
      await checkAppAccess()
      if (!active(ticket)) return
      if (!owner || renewal) await readProfile()
      if (!active(ticket)) return
      owner = profile.value?.user_no
      if (!owner) throw Error()
      const role = await readSessionRole()
      if (!active(ticket)) return
      if (role?.role !== 'staff' || role !== currentStaffRole() || !role.can_enter ||
          ![1, 4].includes(role.status)) return deny()
      const current = () => active(ticket)
      context = Object.freeze({
        role, owner, current,
        interrupted,
        acknowledge() {
          if (current()) interrupted = false
        },
        async write(action, ...args) {
          if (!current() || interrupted || pendingWrite) throw Error('请先核对当前状态')
          pendingWrite = context.request(action, ...args)
          try { return await pendingWrite }
          finally { pendingWrite = null }
        },
        async request(action, ...args) {
          if (!current()) throw Error('请重新打开页面')
          try {
            const result = await action(role, ...args)
            if (!current()) throw Error('请重新打开页面')
            return result
          } catch (cause) {
            handleError(ticket, cause)
            throw cause
          }
        },
      })
      await load(context)
      if (current()) ready.value = true
    } catch (cause) {
      handleError(ticket, cause)
      if (active(ticket)) clear('暂时无法读取，请重试', 'read-failed')
    } finally {
      if (ticket === epoch) loading.value = false
    }
  }

  watch([signedIn, () => profile.value?.user_no, unverifiedRenewals, configurationStatus], () => {
    if (shown && authorized(epoch) && context && configurationStatus.value !== 'loading') active(epoch)
  }, { flush: 'sync' })
  function hide() {
    if (pendingWrite) interrupted = true
    shown = false
    clear()
  }
  onShow(() => {
    shown = true
    if (denied) return deny()
    return reload()
  })
  onHide(hide)
  onUnload(hide)
  return { ready, loading, error, reload, current: () => ready.value && context?.current() ? context : null }
}
