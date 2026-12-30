import { computed, ref, shallowRef, watch } from 'vue'
import { onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'
import { areaError, chooseServiceArea, refreshServiceAreas, savingArea, serviceAreas } from '@/store/areas.js'
import { asBuyer, currentBuyerRole, isSessionAppCurrent, signedIn, profile, readProfile, unverifiedRenewals } from '@/store/session.js'
import { checkAppAccess } from './app-access.js'

// 收藏和人员目录都按本次访问的账号、当前开放地区取数。页面隐藏后，旧请求不再属于新的一次访问。
export function useBuyerArea() {
  const ready = ref(false)
  const blocked = ref('')
  const failed = ref(false)
  const panel = shallowRef(null)
  let visible = false
  // 应用配置刷新时，身份暂时不可用。等首次读到有效配置再绑定，此后只允许原身份。
  let role = configurationStatus.value === 'ready' ? currentBuyerRole() : undefined
  let owner = profile.value?.user_no
  let generation = 0

  function clear() {
    generation++
    ready.value = false
    panel.value = null
  }
  function stop() {
    clear()
    blocked.value = '账号或应用已变化，请返回后重新进入'
  }
  function matches() {
    return signedIn.value && isSessionAppCurrent() && !blocked.value &&
      (configurationStatus.value !== 'ready' || role === undefined || currentBuyerRole() === role) &&
      configurationStatus.value !== 'disabled' && (!owner || owner === profile.value?.user_no)
  }
  watch([signedIn, () => profile.value?.user_no, configurationStatus], () => {
    if (!matches()) stop()
  }, { flush: 'sync' })
  watch(unverifiedRenewals, stop, { flush: 'sync' })

  async function refresh() {
    if (!visible || blocked.value) return
    clear()
    const ticket = generation
    failed.value = false
    if (!matches()) return stop()
    try {
      await checkAppAccess()
      if (ticket !== generation) return
      if (!matches()) return stop()
      if (configurationStatus.value !== 'ready') throw Error()
      if (role === undefined) role = currentBuyerRole()
      if (!owner || unverifiedRenewals.value) await readProfile()
      if (ticket !== generation) return
      if (!matches()) return stop()
      owner = profile.value?.user_no
      if (!owner) throw Error()
      await refreshServiceAreas()
      if (ticket !== generation) return
      if (!matches()) return stop()
      ready.value = true
    } catch {
      if (ticket === generation) failed.value = true
    }
  }

  const directory = computed(() => ready.value && configurationStatus.value === 'ready' &&
    !savingArea.value && !areaError.value ? serviceAreas.value : null)
  const location = computed(() => {
    const list = directory.value
    const area = list?.areas.find(row => row.id === list.id)
    return {
      id: area?.id, path: area?.path, areas: list?.areas || [], guest: false,
      label: savingArea.value ? '切换中…' : area?.name || (list?.canSwitch ? '选地区' : '服务地区'),
      switchable: !!list?.canSwitch, panel: panel.value,
    }
  })
  const context = computed(() => {
    const id = directory.value?.id
    return id && matches() ? { owner, area_id: id } : null
  })
  function current(snapshot) {
    if (!matches()) { stop(); return false }
    return !!snapshot && context.value === snapshot
  }
  function request(action, input) {
    return role ? asBuyer(role, action, input) : action(input)
  }
  const state = computed(() => {
    if (blocked.value) return { kind: 'error', title: blocked.value }
    if (failed.value || configurationStatus.value === 'error' || (ready.value && areaError.value)) {
      return { kind: 'error', title: areaError.value || '暂时无法确认账号或服务地区', action: '重新加载' }
    }
    if (!ready.value || savingArea.value || configurationStatus.value !== 'ready') {
      return { kind: 'loading', title: '正在读取服务地区…' }
    }
    if (!context.value) return location.value.switchable
      ? { kind: 'empty', title: '请先选择服务地区', action: '选择地区' }
      : { kind: 'empty', title: '暂无开放的服务地区', action: '重新加载' }
    return null
  })
  function openAreas() {
    if (location.value.switchable && matches()) panel.value = serviceAreas.value
  }
  function closeAreas() { panel.value = null }
  async function selectArea(id) {
    const list = panel.value
    closeAreas()
    if (list && matches() && location.value.switchable) await chooseServiceArea(list, id)
  }
  function retry() {
    if (state.value?.kind === 'empty' && location.value.switchable) return openAreas()
    return refresh()
  }
  watch(serviceAreas, closeAreas, { flush: 'sync' })
  onShow(() => { visible = true; return refresh() })
  function leave() { visible = false; clear() }
  onHide(leave)
  onUnload(leave)
  return { location, context, current, request, state, openAreas, closeAreas, selectArea, retry, refresh }
}
