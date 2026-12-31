import { ref, watch } from 'vue'
import { onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { asBuyer, isSessionAppCurrent, profile, signedIn, readProfile, unverifiedRenewals, currentBuyerRole, currentStaffRole, readSessionRole, switchSessionRole } from '@/store/session.js'
import { readStaffApplication } from '@/request/staff-application.js'
import { readIncome } from '@/request/income.js'

// The role response already includes staff status. Only a first application
// needs an extra check for an open application window. Disabled staff also
// need their own income confirmed before the wallet entry appears.
export function useStaffEntry() {
  const entryLabel = ref('')
  const roleShortcut = ref(false)
  const incomeEntry = ref(false)
  const switching = ref(false)
  let account, renewal, entryRole, shown = false, epoch = 0

  function reset() {
    epoch++
    entryLabel.value = ''
    roleShortcut.value = false
    incomeEntry.value = false
    switching.value = false
    account = null
    entryRole = null
  }
  function available(id) {
    return shown && epoch === id && signedIn.value && isSessionAppCurrent() &&
      configurationStatus.value === 'ready' && renewal === unverifiedRenewals.value &&
      !!account && account === profile.value?.user_no
  }
  function launch() {
    const id = epoch
    switching.value = true
    uni.reLaunch({ url: '/pages/staff/home', fail: () => {
      if (available(id)) {
        roleShortcut.value = true
        entryLabel.value = '返回工作台'
        switching.value = false
      }
    } })
  }
  async function refresh() {
    reset()
    if (!shown || !signedIn.value || !isSessionAppCurrent()) return
    const id = epoch
    renewal = unverifiedRenewals.value
    try {
      await checkAppAccess()
      if (id !== epoch || !shown || !signedIn.value || configurationStatus.value !== 'ready') return
      if (!profile.value?.user_no) await readProfile()
      if (id !== epoch) return
      account = profile.value?.user_no
      if (!available(id)) return
      const role = await readSessionRole()
      if (!available(id)) return
      if (role === currentStaffRole()) return launch()
      if (role !== currentBuyerRole()) return
      entryRole = role
      roleShortcut.value = !!role.can_enter
      if (role.can_enter) entryLabel.value = '切换身份'
      else if (role.status !== null) {
        entryLabel.value = '入驻进度'
        if (role.status === 3) await confirmIncome(id, role)
      } else {
        const application = await asBuyer(role, readStaffApplication)
        if (!available(id) || role !== currentBuyerRole()) return
        if (application.can_apply) entryLabel.value = '申请入驻'
        else if (application.entry === 'existing') entryLabel.value = '重查身份'
      }
    } catch {
      if (available(id)) entryLabel.value = '重查身份'
    }
  }
  async function confirmIncome(id, role) {
    try {
      await readIncome()
      if (available(id) && role === currentBuyerRole()) incomeEntry.value = true
    } catch { /* 未确认时不展示收入入口，下次打开本页重新读取。 */ }
  }
  function enterWorkbench() {
    const id = epoch
    if (!entryLabel.value || switching.value || !available(id)) return
    if (entryLabel.value === '重查身份') return refresh()
    if (currentStaffRole()) return launch()
    const role = currentBuyerRole()
    if (!role || role !== entryRole) return refresh()
    switching.value = true
    const release = () => { if (id === epoch) switching.value = false }
    if (!role.can_enter) {
      return uni.navigateTo({ url: '/pages/join/index', fail: release })
    }
    uni.showModal({
      title: '切换到服务人员', content: '进入工作台查看接单和服务安排，当前接单状态不变。',
      confirmText: '进入工作台', cancelText: '取消',
      fail: release,
      success: async ({ confirm }) => {
        if (!confirm || !available(id)) return release()
        if (role !== currentBuyerRole()) return refresh()
        try {
          const staff = await switchSessionRole(role, 'staff')
          if (!available(id)) return release()
          if (staff === currentStaffRole()) return launch()
        } catch {
          if (!available(id)) return release()
        }
        // A response can be lost after the role changed. Verify, never replay.
        uni.showToast({ title: '正在重新核对身份', icon: 'none' })
        return refresh()
      },
    })
  }
  watch([signedIn, () => profile.value?.user_no, unverifiedRenewals, configurationStatus], () => {
    if (account && (!signedIn.value || account !== profile.value?.user_no || renewal !== unverifiedRenewals.value ||
        !isSessionAppCurrent() || configurationStatus.value === 'disabled')) reset()
  }, { flush: 'sync' })
  onShow(() => { shown = true; return refresh() })
  function hide() { shown = false; reset() }
  onHide(hide)
  onUnload(hide)
  return { entryLabel, roleShortcut, incomeEntry, switching, enterWorkbench }
}
