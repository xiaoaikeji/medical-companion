import { computed, ref, shallowRef, watch } from 'vue'
import { onLoad, onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'
import { asBuyer, currentBuyerRole, isSessionAppCurrent, profile, readProfile, readSessionRole, signedIn, unverifiedRenewals } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { readAppointment } from '@/request/appointments.js'

// 订单子页只从路由接收原单号。身份、版本和操作权限必须来自本轮读取。
export function useBuyerOrder(reset, load) {
  const context = shallowRef(null)
  const blocked = ref('')
  const failed = ref(false)
  const message = computed(() => blocked.value || (failed.value ? '订单信息已变化或暂时不可用，请重新读取' : '正在读取订单…'))
  const renewal = unverifiedRenewals.value
  let owner = profile.value?.user_no
  let role = currentBuyerRole()
  let number, visible = false, generation = 0

  function clear() {
    generation++
    context.value = null
    reset()
  }
  function deny(reason = '当前订单不可访问') {
    blocked.value = reason
    failed.value = false
    role = owner = null
    clear()
  }
  function allowed() {
    if (blocked.value) return false
    if (!signedIn.value || !isSessionAppCurrent() || configurationStatus.value === 'disabled' ||
        renewal !== unverifiedRenewals.value || (owner && owner !== profile.value?.user_no) ||
        (role && configurationStatus.value === 'ready' && role !== currentBuyerRole())) {
      deny('账号或应用已变化，请重新进入')
      return false
    }
    return true
  }
  function retry() {
    failed.value = true
    clear()
  }
  function current(ticket) {
    if (!visible || ticket !== generation || !allowed()) return false
    if (configurationStatus.value === 'ready') return true
    retry()
    return false
  }

  async function reload() {
    if (!visible || !number || !allowed()) return
    clear()
    failed.value = false
    const ticket = generation
    try {
      await checkAppAccess()
      if (!current(ticket)) return
      if (!owner || renewal) await readProfile()
      if (!current(ticket)) return
      owner = profile.value?.user_no
      if (!owner) throw Error()
      const buyer = currentBuyerRole() || await readSessionRole()
      if (!current(ticket)) return
      if (buyer?.role !== 'user' || currentBuyerRole() !== buyer) return deny('请以用户身份重新进入')
      role = buyer
      const row = await asBuyer(role, readAppointment, number)
      if (!current(ticket)) return
      if (row.number !== number || !Number.isSafeInteger(row.version) || row.version < 0) throw Error()
      const ctx = {
        row,
        target: Object.freeze({ owner, number, version: row.version }),
        current: () => current(ticket),
        deny: () => { if (current(ticket)) deny() },
        async request(action, ...args) {
          if (!current(ticket)) throw Error('请重新打开订单')
          try {
            const result = await asBuyer(buyer, action, ...args)
            if (!current(ticket)) throw Error('请重新打开订单')
            return result
          } catch (error) {
            if (error?.statusCode === 403 || error?.code === 'role_changed' || error?.code === 'role_unavailable') ctx.deny()
            throw error
          }
        },
      }
      context.value = ctx
      await load(ctx)
    } catch (error) {
      if (!current(ticket)) return
      if ([403, 404].includes(error?.statusCode) || error?.code === 'role_changed') return deny()
      retry()
    }
  }

  watch([signedIn, () => profile.value?.user_no, configurationStatus, unverifiedRenewals], () => {
    if (allowed() && context.value && configurationStatus.value !== 'ready') retry()
  }, { flush: 'sync' })
  onLoad(query => {
    const keys = Object.keys(query || {})
    if (keys.length !== 1 || keys[0] !== 'no' || typeof query.no !== 'string' || !/^\d{12}$/.test(query.no)) {
      return deny('请选择有效的预约订单')
    }
    number = query.no
  })
  onShow(() => { visible = true; return reload() })
  onHide(() => { visible = false; clear() })
  onUnload(() => { visible = false; deny('页面已关闭') })
  return { context, message, failed, reload }
}
