import { computed, ref, shallowRef, watch } from 'vue'
import { onHide, onLoad, onReachBottom, onShow, onUnload } from '@dcloudio/uni-app'
import { readHospitals } from '@/request/areas.js'
import { configurationStatus } from '@/store/app-configuration.js'
import { currentBuyerRole, isSessionAppCurrent, profile, signedIn, unverifiedRenewals } from '@/store/session.js'
import { homeAddress } from '@/utils/native.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { takeBookingPlace, closeBookingPlace } from './place-link.js'

const positiveInt = value => Number.isSafeInteger(value) && value > 0
const nonEmptyText = value => typeof value === 'string' && value.trim().length > 0
const charLen = value => Array.from(value).length
const normalizeKeyword = value => Array.from((value || '').trim()).slice(0, 200).join('')

function notify(title) {
  if (typeof uni !== 'undefined' && typeof uni.showToast === 'function' && title) {
    uni.showToast({ title, icon: 'none' })
  }
}

function validateHospitalRow(row) {
  if (!row || !positiveInt(row.id) || !positiveInt(row.areaId) ||
      !nonEmptyText(row.name) || !nonEmptyText(row.address) || !nonEmptyText(row.areaName)) {
    return null
  }
  return {
    id: row.id,
    name: row.name,
    address: row.address,
    areaId: row.areaId,
    areaName: row.areaName,
  }
}

function mergeHospitals(existing, incoming) {
  const seen = new Set()
  const merged = []
  for (const row of existing) {
    if (seen.has(row.id)) continue
    seen.add(row.id)
    merged.push(row)
  }
  for (const row of incoming) {
    if (seen.has(row.id)) continue
    seen.add(row.id)
    merged.push(row)
  }
  return merged
}

function formatHomeAddress(region, detail) {
  const cleanDetail = detail.trim()
  const cityStem = region.replace(/市$/, '')
  return cleanDetail.includes(cityStem) ? cleanDetail : region + ' ' + cleanDetail
}

export function useLiveBookingPlace({ debounceMs = 250 } = {}) {
  const valid = ref(false)
  const checking = computed(() => configurationStatus.value === 'loading')
  const city = ref('')
  const home = ref(false)
  const search = ref('')
  const value = ref('')
  const message = ref('')
  const items = shallowRef([])
  const selectedHospitalId = ref(null)
  const listStatus = ref('idle')
  const statusMessage = ref('')
  const hasMore = ref(false)
  const loading = ref(false)
  const loadingMore = ref(false)
  const moreError = ref('')
  const saving = ref(false)
  let edit = null
  let unloaded = false
  let requestTicket = 0
  let currentPage = 0
  let activeKeyword = ''
  let debounceTimer = null
  let pickingAddress = false
  let initialRenewals = 0

  const canManualHospital = computed(() =>
    valid.value && !home.value && ['open', 'empty', 'closed'].includes(listStatus.value)
  )

  function clearDebounce() {
    if (debounceTimer !== null) {
      clearTimeout(debounceTimer)
      debounceTimer = null
    }
  }

  function invalidate() {
    clearDebounce()
    requestTicket++
    valid.value = false
    saving.value = false
    pickingAddress = false
    city.value = ''
    home.value = false
    search.value = ''
    value.value = ''
    message.value = ''
    items.value = []
    selectedHospitalId.value = null
    listStatus.value = 'idle'
    statusMessage.value = ''
    hasMore.value = false
    loading.value = false
    loadingMore.value = false
    moreError.value = ''
    currentPage = 0
    activeKeyword = ''
  }

  function checkCurrent() {
    if (unloaded || !edit) {
      invalidate()
      return false
    }
    if (!signedIn.value || !isSessionAppCurrent() || unverifiedRenewals.value !== initialRenewals) {
      invalidate()
      return false
    }
    // The global page onShow refresh briefly makes currentBuyerRole() unavailable.
    // Suspend reads and choices until that same refresh has verified this visit.
    if (checking.value) return false
    if (configurationStatus.value !== 'ready' || !edit.current()) {
      invalidate()
      return false
    }
    return true
  }

  watch([
    signedIn,
    configurationStatus,
    () => profile.value?.user_no,
    () => isSessionAppCurrent(),
    () => currentBuyerRole(),
    unverifiedRenewals,
  ], () => {
    if (edit && valid.value) checkCurrent()
  }, { flush: 'sync' })

  async function fetchHospitals({ keyword = activeKeyword, page = 1, append = false } = {}) {
    if (!checkCurrent() || home.value) return
    if (append && (loading.value || loadingMore.value || !hasMore.value || listStatus.value !== 'open')) return
    const q = normalizeKeyword(keyword)
    const ticket = ++requestTicket
    const areaId = edit.areaId
    if (append) {
      loadingMore.value = true
      moreError.value = ''
    } else {
      activeKeyword = q
      currentPage = 0
      hasMore.value = false
      moreError.value = ''
      loadingMore.value = false
      items.value = []
      listStatus.value = 'loading'
      statusMessage.value = ''
      loading.value = true
    }
    try {
      const result = await readHospitals({ areaId, keyword: q, page })
      if (checking.value) await checkAppAccess()
      if (ticket !== requestTicket || !checkCurrent() || home.value) return
      if (!result || typeof result !== 'object' ||
          result.areaId !== areaId || result.keyword !== q ||
          !['open', 'empty', 'closed'].includes(result.status) ||
          !Array.isArray(result.items) || typeof result.hasMore !== 'boolean') {
        throw new Error('invalid_hospitals')
      }
      if (result.status !== 'closed' && result.page !== page) throw new Error('page_mismatch')
      if (result.status === 'closed') {
        if (result.items.length || result.hasMore) throw new Error('invalid_closed')
        items.value = []
        hasMore.value = false
        currentPage = 0
        moreError.value = ''
        listStatus.value = 'closed'
        statusMessage.value = nonEmptyText(result.message) ? result.message : '医院列表暂未开启，请联系客服核实'
        return
      }
      if (result.status === 'empty') {
        if (result.items.length || result.hasMore) throw new Error('invalid_empty')
        if (append) {
          hasMore.value = false
          moreError.value = ''
          return
        }
        items.value = []
        hasMore.value = false
        currentPage = 0
        listStatus.value = 'empty'
        statusMessage.value = nonEmptyText(result.message) ? result.message : '找不到医院，可手动填写医院全名和院区信息'
        return
      }
      if (!result.items.length) throw new Error('empty_open')
      const ids = new Set()
      const validatedRows = []
      for (const raw of result.items) {
        const clean = validateHospitalRow(raw)
        if (!clean || ids.has(clean.id)) throw new Error('invalid_row')
        ids.add(clean.id)
        validatedRows.push(clean)
      }
      items.value = append ? mergeHospitals(items.value, validatedRows) : mergeHospitals([], validatedRows)
      currentPage = page
      hasMore.value = result.hasMore
      listStatus.value = 'open'
      statusMessage.value = ''
      moreError.value = ''
    } catch {
      if (checking.value) await checkAppAccess()
      if (ticket !== requestTicket || !checkCurrent() || home.value) return
      if (append) {
        moreError.value = '更多院区加载失败'
      } else {
        items.value = []
        hasMore.value = false
        currentPage = 0
        listStatus.value = 'error'
        statusMessage.value = '院区加载失败，请重试'
      }
    } finally {
      if (ticket === requestTicket) {
        loading.value = false
        loadingMore.value = false
      }
    }
  }

  watch(search, next => {
    if (!valid.value || home.value || unloaded) return
    clearDebounce()
    const q = normalizeKeyword(next)
    if (q === activeKeyword && listStatus.value !== 'idle' && listStatus.value !== 'error') return
    if (debounceMs <= 0) {
      fetchHospitals({ keyword: q, page: 1, append: false })
    } else {
      debounceTimer = setTimeout(() => {
        debounceTimer = null
        fetchHospitals({ keyword: search.value, page: 1, append: false })
      }, debounceMs)
    }
  })

  function submitSearch() {
    clearDebounce()
    if (!checkCurrent() || home.value) return
    return fetchHospitals({ keyword: search.value, page: 1, append: false })
  }

  function retry() {
    clearDebounce()
    if (!checkCurrent() || home.value) return
    return fetchHospitals({ keyword: search.value, page: 1, append: false })
  }

  function loadMore() {
    if (checkCurrent() && !home.value && listStatus.value === 'open' &&
        hasMore.value && !loading.value && !loadingMore.value && !moreError.value) {
      return fetchHospitals({ keyword: activeKeyword, page: currentPage + 1, append: true })
    }
  }

  function retryMore() {
    if (checkCurrent() && !home.value && listStatus.value === 'open' &&
        hasMore.value && !loading.value && !loadingMore.value) {
      return fetchHospitals({ keyword: activeKeyword, page: currentPage + 1, append: true })
    }
  }

  function submit(next) {
    if (!checkCurrent() || saving.value) return false
    saving.value = true
    let accepted = false
    try {
      accepted = !!edit.choose(next)
    } catch {
      accepted = false
    }
    if (accepted) {
      value.value = ''
      search.value = ''
      message.value = ''
      return true
    }
    saving.value = false
    if (!checkCurrent()) return false
    notify('未能确认地点，请核对后重试')
    return false
  }

  function chooseHospital(row) {
    if (!checkCurrent() || home.value || saving.value || listStatus.value !== 'open') return false
    if (!row || !positiveInt(row.id) || activeKeyword !== normalizeKeyword(search.value)) return false
    const verified = items.value.find(item => item.id === row.id)
    if (!verified || verified.name !== row.name || verified.areaId !== row.areaId) return false
    return submit({
      hospital_id: verified.id,
      hospital_name: null,
      address: null,
      label: verified.name,
    })
  }

  function chooseManual() {
    if (!checkCurrent() || saving.value) return false
    if (!home.value && !canManualHospital.value) return false
    const clean = value.value.trim()
    if (!clean) {
      notify(home.value ? '请填写详细地址' : '请填写医院和院区')
      return false
    }
    const limit = home.value ? 500 : 100
    if (charLen(clean) > limit) {
      notify(home.value ? '详细地址不能超过500个字' : '医院名称不能超过100个字')
      return false
    }
    return submit(home.value
      ? { hospital_id: null, hospital_name: null, address: clean, label: clean }
      : { hospital_id: null, hospital_name: clean, address: null, label: clean })
  }

  async function chooseHome() {
    if (!checkCurrent() || !home.value || saving.value || pickingAddress) return
    pickingAddress = true
    const ticket = requestTicket
    let raw
    try {
      raw = await uni.chooseAddress()
      if (checking.value) await checkAppAccess()
    } catch {
      if (ticket === requestTicket && checkCurrent() && !saving.value) {
        message.value = '未取得微信地址，请手动填写。已保留原有内容。'
      }
      return
    } finally {
      pickingAddress = false
    }
    if (ticket !== requestTicket || !checkCurrent() || !home.value || saving.value) return
    const sanitized = {
      cityName: typeof raw?.cityName === 'string' ? raw.cityName : '',
      countyName: typeof raw?.countyName === 'string' ? raw.countyName : '',
      detailInfo: typeof raw?.detailInfo === 'string' ? raw.detailInfo : '',
    }
    try {
      const selected = homeAddress(sanitized, [edit.city])
      const formatted = formatHomeAddress(selected.region, selected.detail)
      if (charLen(formatted) > 500) {
        message.value = '地址不能超过500个字，请手动精简后使用'
        return
      }
      value.value = formatted
      message.value = ''
    } catch (error) {
      message.value = error?.message || '所选城市暂未开通，请重选或手填'
    }
  }

  onLoad(async query => {
    if (checking.value) await checkAppAccess()
    if (unloaded) return
    const taken = takeBookingPlace(query)
    if (!taken || typeof taken !== 'object' ||
        !positiveInt(taken.areaId) || !nonEmptyText(taken.city) ||
        typeof taken.home !== 'boolean' ||
        typeof taken.current !== 'function' || typeof taken.choose !== 'function') {
      invalidate()
      return
    }
    edit = taken
    initialRenewals = unverifiedRenewals.value
    if (!checkCurrent()) return
    city.value = edit.city
    home.value = edit.home
    valid.value = true
    if (edit.home) {
      if (nonEmptyText(edit.selected?.address)) value.value = edit.selected.address
    } else if (positiveInt(edit.selected?.hospital_id)) {
      selectedHospitalId.value = edit.selected.hospital_id
    } else if (nonEmptyText(edit.selected?.hospital_name)) {
      value.value = edit.selected.hospital_name
    }
    if (!edit.home) {
      await Promise.resolve()
      if (checking.value) await checkAppAccess()
      if (!unloaded && valid.value) return fetchHospitals({ keyword: '', page: 1, append: false })
    }
  })

  onShow(() => {
    if (edit && valid.value) checkCurrent()
  })

  onHide(() => {
    if (edit && valid.value) checkCurrent()
  })

  onUnload(() => {
    unloaded = true
    const currentEdit = edit
    edit = null
    invalidate()
    if (currentEdit) closeBookingPlace(currentEdit)
  })

  onReachBottom(loadMore)

  return {
    valid,
    checking,
    city,
    home,
    search,
    value,
    message,
    items,
    selectedHospitalId,
    listStatus,
    statusMessage,
    hasMore,
    loading,
    loadingMore,
    moreError,
    canManualHospital,
    chooseHospital,
    chooseManual,
    chooseHome,
    submitSearch,
    retry,
    loadMore,
    retryMore,
  }
}
