import { configurationStatus } from '@/store/app-configuration.js'
import { confirmBrowsing, savingArea, serviceAreas } from '@/store/areas.js'
import { currentBuyerRole, isSessionAppCurrent, profile, signedIn, unverifiedRenewals } from '@/store/session.js'

// The URL identifies an in-memory visit only. The address never enters page options or storage.
let visit = null
let sequence = 0
const positive = n => Number.isSafeInteger(n) && n > 0
const text = (s, max) => typeof s === 'string' && !!s.trim() && !s.includes('\0') && [...s].length <= max

function location(row, home) {
  if (!row || !text(row.label, 650)) return null
  const { hospital_id, hospital_name, address, label } = row
  if ([hospital_id, hospital_name, address].filter(v => v !== null).length !== 1) return null
  if (home ? !text(address, 500) : !(positive(hospital_id) || text(hospital_name, 100))) return null
  return { hospital_id, hospital_name, address, label }
}

export function openBookingPlace({ owner, role, areaId, home, selected }, onChosen) {
  const snapshot = serviceAreas.value
  const city = snapshot?.areas.find(row => row.id === areaId)?.name
  if (!positive(areaId) || snapshot?.id !== areaId || snapshot.needsSelection || !city ||
      !owner || !role || typeof home !== 'boolean' || typeof onChosen !== 'function') return false
  if (visit?.edit.current()) return false
  const renewal = unverifiedRenewals.value
  const token = String(++sequence)
  const current = () => configurationStatus.value === 'ready' && isSessionAppCurrent() &&
    signedIn.value && profile.value?.user_no === owner && unverifiedRenewals.value === renewal &&
    currentBuyerRole() === role && serviceAreas.value === snapshot && !savingArea.value && !confirmBrowsing.value
  if (!current()) return false
  const edit = {
    areaId, city, home, selected: location(selected, home),
    current: () => visit?.edit === edit && current(),
    choose(row) {
      const next = location(row, home)
      if (!next || !edit.current() || !visit.taken) return false
      visit = null
      onChosen(next)
      uni.navigateBack({ delta: 1, fail() { uni.showToast({ title: '请返回预约页核对地点', icon: 'none' }) } })
      return true
    },
  }
  visit = { token, edit, taken: false }
  function cancel() {
    if (visit?.edit !== edit || visit.taken) return
    visit = null
    onChosen(null)
    uni.showToast({ title: '地点选择未打开，请重试', icon: 'none' })
  }
  try {
    uni.navigateTo({ url: '/pages/booking/place?visit=' + token, fail: cancel })
    return true
  } catch {
    cancel()
    return false
  }
}

export function takeBookingPlace(query) {
  if (!visit || visit.taken || query?.visit !== visit.token || Object.keys(query).length !== 1) return null
  if (!visit.edit.current()) {
    visit = null
    return null
  }
  visit.taken = true
  return visit.edit
}

export function closeBookingPlace(edit) {
  if (visit?.edit === edit) visit = null
}
