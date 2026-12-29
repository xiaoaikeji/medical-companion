import { asBuyer, currentBuyerRole, demoMode, isSessionAppCurrent, profile, requestForUser, signedIn, unverifiedRenewals } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'

function eventId() {
  const piece = () => Math.random().toString(36).slice(2, 12).padEnd(10, '0')
  return 'view_' + Date.now().toString(36) + piece() + piece()
}

// One instance per detail page. Capture before fetching and acknowledge
// only after rendering. The same page uses the same event on refresh.
export function createDetailView() {
  const events = new Map()
  return function prepare(collection, id, areaId) {
    if (demoMode || !['services', 'people'].includes(collection) ||
        ![id, areaId].every(value => Number.isSafeInteger(value) && value > 0)) return null
    const owner = profile.value?.user_no
    const role = currentBuyerRole()
    const revision = unverifiedRenewals.value
    const current = () => signedIn.value && isSessionAppCurrent() && configurationStatus.value === 'ready' &&
      !!owner && profile.value?.user_no === owner && currentBuyerRole() === role && revision === unverifiedRenewals.value
    if (!current()) return null
    const key = collection + '/' + id + '/' + owner
    const event = events.get(key) || { id: eventId(), pending: null, recorded: false }
    events.set(key, event)
    return async function shown() {
      if (!current()) return false
      if (event.recorded) return true
      if (event.pending) return event.pending
      const post = () => requestForUser(collection + '/' + id + '/view', {
        method: 'POST', expectedStatus: 200, data: { area_id: areaId, event_id: event.id },
      }, owner)
      event.pending = (role ? asBuyer(role, post) : post()).then(result => {
        event.recorded = current() && result?.recorded === true
        return event.recorded
      }).catch(() => false).finally(() => { event.pending = null })
      return event.pending
    }
  }
}
