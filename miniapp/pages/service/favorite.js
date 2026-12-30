import { computed, ref, watch } from 'vue'
import { onHide, onShow, onUnload } from '@dcloudio/uni-app'
import { readServiceFavorite, setServiceFavorite } from '@/request/people.js'
import { configurationStatus } from '@/store/app-configuration.js'
import { asBuyer, currentBuyerRole, demoMode, isSessionAppCurrent, profile, readProfile, sessionEndReason, signedIn, unverifiedRenewals } from '@/store/session.js'

const positiveInt = value => Number.isSafeInteger(value) && value > 0
const nonEmptyText = value => typeof value === 'string' && value.trim().length > 0

function notify(title) {
  if (typeof uni !== 'undefined' && typeof uni.showToast === 'function' && title) {
    uni.showToast({ title, icon: 'none' })
  }
}

function isReceipt(result, snap) {
  return result !== null && typeof result === 'object' && !Array.isArray(result) &&
    result.id === snap.id && result.area_id === snap.areaId && typeof result.favorite === 'boolean'
}

function isUnknownWriteError(error) {
  if (!error) return true
  if (error.code === 'confirmation_required') return true
  if (error.stage === 'session') return false
  if (error.statusCode >= 400 && error.statusCode < 500) return false
  return true
}

export function useServiceFavorite({ item, area } = {}) {
  const viewEpoch = ref(0)
  const status = ref('idle')
  const confirmed = ref(null)
  let shows = 0
  let seq = 0
  let unloaded = false
  const role = currentBuyerRole()
  function request(action, input) {
    return role ? asBuyer(role, action, input) : action(input)
  }

  function currentOwner() {
    if (demoMode || configurationStatus.value !== 'ready' || !signedIn.value || currentBuyerRole() !== role ||
        sessionEndReason.value === 'account_changed' || !isSessionAppCurrent()) return ''
    const userNo = profile.value?.user_no
    return nonEmptyText(userNo) ? userNo : ''
  }

  function currentServiceId() {
    const id = item?.value?.id
    return positiveInt(id) ? id : null
  }

  function currentAreaId() {
    const id = area?.value?.id
    return positiveInt(id) ? id : null
  }

  const ownerRef = computed(currentOwner)
  const serviceIdRef = computed(currentServiceId)
  const areaIdRef = computed(currentAreaId)

  function snapshot() {
    if (unloaded || !viewEpoch.value) return null
    const owner = currentOwner()
    const id = currentServiceId()
    const areaId = currentAreaId()
    if (!owner || !id || !areaId) return null
    return { seq, owner, id, areaId, renewals: unverifiedRenewals.value }
  }

  function isSnapshotValid(snap) {
    return !!snap && !unloaded && snap.seq === seq && viewEpoch.value > 0 &&
      currentOwner() === snap.owner && currentServiceId() === snap.id &&
      currentAreaId() === snap.areaId && unverifiedRenewals.value === snap.renewals
  }

  function invalidate() {
    seq += 1
  }

  function reset() {
    invalidate()
    confirmed.value = null
    status.value = 'idle'
  }

  async function read(mode = 'loading', userInitiated = false) {
    invalidate()
    const snap = snapshot()
    if (!snap) {
      confirmed.value = null
      status.value = 'idle'
      return
    }
    confirmed.value = null
    status.value = mode
    try {
      const result = await request(readServiceFavorite, { id: snap.id, area_id: snap.areaId })
      if (!isSnapshotValid(snap)) return
      if (!isReceipt(result, snap)) {
        confirmed.value = null
        status.value = 'error'
        if (userInitiated || mode === 'rechecking') notify('收藏状态未确认，请重试')
        return
      }
      confirmed.value = result.favorite
      status.value = 'ready'
    } catch {
      if (!isSnapshotValid(snap)) return
      confirmed.value = null
      status.value = 'error'
      if (userInitiated || mode === 'rechecking') notify('收藏状态加载失败，请重试')
    }
  }

  async function write(desired) {
    if (status.value !== 'ready' || typeof confirmed.value !== 'boolean') return
    invalidate()
    const snap = snapshot()
    if (!snap) {
      confirmed.value = null
      status.value = 'idle'
      return
    }
    status.value = 'saving'
    try {
      const result = await request(setServiceFavorite, {
        owner: snap.owner, id: snap.id, area_id: snap.areaId, favorite: desired,
      })
      if (!isSnapshotValid(snap)) return
      if (!isReceipt(result, snap) || result.favorite !== desired) return read('rechecking')
      confirmed.value = result.favorite
      status.value = 'ready'
    } catch (error) {
      if (!isSnapshotValid(snap)) return
      if (isUnknownWriteError(error)) return read('rechecking')
      if (error?.statusCode === 429) {
        status.value = 'ready'
        notify('请求过于频繁，请稍后重试')
        return
      }
      confirmed.value = null
      status.value = 'error'
      notify('收藏操作失败，请重试')
    }
  }

  function tap() {
    if (unloaded || !viewEpoch.value || !snapshot()) return
    if (status.value === 'loading' || status.value === 'saving' || status.value === 'rechecking') return
    if (status.value === 'error') return read('loading', true)
    if (status.value === 'ready' && typeof confirmed.value === 'boolean') return write(!confirmed.value)
  }

  function retry() {
    if (status.value !== 'error') return
    return read('loading', true)
  }

  function refresh() {
    if (unloaded || !viewEpoch.value || !snapshot()) return
    if (status.value === 'loading' || status.value === 'saving' || status.value === 'rechecking') return
    return read('loading')
  }

  onShow(() => {
    if (unloaded) return
    viewEpoch.value = ++shows
    // 从已登录的冷启动直接进入公开详情时，先取本人资料。读取失败仍可浏览服务。
    if (!demoMode && signedIn.value && !profile.value && isSessionAppCurrent() &&
        configurationStatus.value === 'ready' && !sessionEndReason.value) {
      readProfile().catch(() => {})
    }
  })
  onHide(() => {
    viewEpoch.value = 0
    reset()
  })
  onUnload(() => {
    unloaded = true
    viewEpoch.value = 0
    reset()
  })

  watch([viewEpoch, ownerRef, serviceIdRef, areaIdRef, unverifiedRenewals],
    ([epoch, owner, id, areaId, renewals], [prevEpoch, prevOwner, prevId, prevAreaId, prevRenewals]) => {
      invalidate()
      if (unloaded || !epoch || !owner || !id || !areaId) {
        confirmed.value = null
        status.value = 'idle'
        return
      }
      if (renewals !== prevRenewals && epoch === prevEpoch && owner === prevOwner && id === prevId && areaId === prevAreaId) {
        confirmed.value = null
        status.value = 'error'
        return
      }
      read('loading')
    }, { flush: 'sync' })

  const visible = computed(() => !unloaded && viewEpoch.value > 0 && !!ownerRef.value && !!serviceIdRef.value && !!areaIdRef.value)
  const favorite = computed(() => visible.value && confirmed.value === true)
  const disabled = computed(() => !visible.value || status.value === 'loading' || status.value === 'saving' || status.value === 'rechecking' || status.value === 'idle')
  const label = computed(() => {
    if (!visible.value) return '收藏'
    if (status.value === 'loading') return '加载中'
    if (status.value === 'saving') return '处理中'
    if (status.value === 'rechecking') return '确认中'
    if (status.value === 'error') return '重试'
    return confirmed.value ? '已收藏' : '收藏'
  })

  return { visible, status, favorite, disabled, label, tap, retry, refresh }
}
