import { ref, watch } from 'vue'
import { onHide, onShow, onUnload } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'
import { currentBuyerRole, currentStaffRole, isSessionAppCurrent, profile, readProfile, readSessionRole, signedIn, unverifiedRenewals } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'

const isWorkingStaff = role => role?.role === 'staff' && role === currentStaffRole() && role.can_enter &&
  [1, 4].includes(role.status)
const isDisabledStaff = role => role?.role === 'user' && role === currentBuyerRole() && !role.can_enter &&
  role.status === 3

export function useStaffScope(reset, load, interruption) {
  return useRoleScope(reset, load, isWorkingStaff, '身份或权限已变化，请返回工作台', interruption)
}

// 仅供本人收支与提现：人员停用但账号正常时，仍可办理自己的历史收入。工作台不得使用。
export function useIncomeScope(reset, load) {
  return useRoleScope(reset, load, role => isWorkingStaff(role) || isDisabledStaff(role),
    '身份或权限已变化，请返回后重新进入')
}

// 每次打开都从本会话重取身份。页面只保存本轮可用的上下文，旧回调不能借用新身份。
function useRoleScope(reset, load, admits, deniedReason, interruption = {}) {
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
    interruption.discard?.()
    clear(deniedReason)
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
      interruption.discard?.()
      clear('请重新读取当前资料')
      return false
    }
    if (context && (context.role.role === 'staff' ? currentStaffRole() : currentBuyerRole()) !== context.role) {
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
      if (!admits(role)) return deny()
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
      if (active(ticket)) {
        interruption.discard?.()
        clear('暂时无法读取，请重试', 'read-failed')
      }
    } finally {
      if (ticket === epoch) loading.value = false
    }
  }

  watch([signedIn, () => profile.value?.user_no, unverifiedRenewals, configurationStatus], () => {
    if (!shown) {
      // 隐藏期间身份变过即作废，即使返回前又恢复为原账号。
      if (!signedIn.value || renewal !== unverifiedRenewals.value || (owner && owner !== profile.value?.user_no) ||
          configurationStatus.value === 'disabled') interruption.discard?.()
      return
    }
    if (authorized(epoch) && context && configurationStatus.value !== 'loading') active(epoch)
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
  onHide(() => {
    interruption.suspend?.()
    hide()
  })
  onUnload(() => {
    interruption.discard?.()
    hide()
  })
  return { ready, loading, error, reload, current: () => ready.value && context?.current() ? context : null }
}
