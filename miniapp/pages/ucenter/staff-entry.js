import { ref, watch } from 'vue'
import { onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { isSessionAppCurrent, profile, signedIn, readProfile, unverifiedRenewals, currentBuyerRole, currentStaffRole, readSessionRole, switchSessionRole } from '@/store/session.js'
import { readStaffProfile } from '@/request/staff-self.js'

// The profile only controls whether the entry is visible. The session role
// returned by the server is the sole authority for changing workspaces.
export function useStaffEntry() {
  const entryLabel = ref('')
  const switching = ref(false)
  let account, renewal, shown = false, epoch = 0

  function reset() {
    epoch++
    entryLabel.value = ''
    switching.value = false
    account = null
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
      const person = await readStaffProfile()
      if (!available(id) || !person.can_enter) return
      const role = await readSessionRole()
      if (!available(id) || !role.can_enter) return
      if (role === currentStaffRole()) return launch()
      if (role === currentBuyerRole()) entryLabel.value = '切换身份'
    } catch {
      if (available(id)) entryLabel.value = '重查身份'
    }
  }
  function enterWorkbench() {
    const id = epoch
    if (!entryLabel.value || switching.value || !available(id)) return
    if (entryLabel.value === '重查身份') return refresh()
    if (currentStaffRole()) return launch()
    const role = currentBuyerRole()
    if (!role?.can_enter) return refresh()
    switching.value = true
    const release = () => { if (id === epoch) switching.value = false }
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
  return { entryLabel, switching, enterWorkbench }
}
