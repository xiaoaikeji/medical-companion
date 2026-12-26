import { computed, nextTick, ref, shallowRef, watch } from 'vue'
import { onHide, onLoad, onShow, onUnload } from '@dcloudio/uni-app'
import { readService, readServices } from '@/request/services.js'
import { configurationStatus } from '@/store/app-configuration.js'
import { firstAppearance } from '@/store/appearance.js'
import { areaError, confirmBrowsing, refreshServiceAreas, savingArea, serviceAreas } from '@/store/areas.js'
import { signedIn, sessionEndReason } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { latestRequest, formatMinutes } from '@/utils/catalog.js'
import { money } from '@/utils/format.js'

function routeId(value) {
  return /^[1-9]\d*$/.test(value) && Number.isSafeInteger(Number(value)) ? Number(value) : null
}

function displayItem(item) {
  return {
    ...item, summary: item.intro, price: money(item.priceCents),
    original: item.originalPriceCents && money(item.originalPriceCents),
    duration: '预计' + formatMinutes(item.durationMinutes),
    advance: item.advanceMinutes ? '至少提前' + formatMinutes(item.advanceMinutes) + '预约' : '',
  }
}

// Each page owns its requests. A hidden list must not update when the detail page changes context.
export function useServiceBrowser(view) {
  const home = view === 'home'
  const detail = view === 'detail'
  const visible = ref(false)
  const ready = computed(() => visible.value && firstAppearance.value && configurationStatus.value === 'ready')
  const browsing = ref(false)
  const snapshot = computed(() => browsing.value && !savingArea.value &&
    !confirmBrowsing.value && !areaError.value && sessionEndReason.value !== 'account_changed' &&
    serviceAreas.value?.id ? serviceAreas.value : null)
  const area = computed(() => snapshot.value?.areas.find(row => row.id === snapshot.value.id))
  const category = ref(null)
  const categories = shallowRef([])
  const cards = shallowRef([])
  const item = shallowRef(null)
  const maxDays = ref(null)
  const busy = ref(false)
  const more = ref(false)
  const empty = ref(false)
  const failure = shallowRef(null)
  const request = latestRequest()
  let id, previousArea, invalidCategory
  let page = 0, depth = 1
  let areaTask, serviceTask

  function clear() {
    request.invalidate()
    page = 0
    item.value = failure.value = null
    cards.value = []
    more.value = busy.value = empty.value = false
    maxDays.value = null
  }

  function failed(error) {
    busy.value = false
    if (['area_unavailable', 'category_unavailable', 'service_unavailable', 'service_context_changed'].includes(error.code)) {
      clear()
      categories.value = []
      const titles = {
        area_unavailable: '该地区已暂停预约', category_unavailable: '该分类暂不可用',
        service_unavailable: '该项目暂不可用', service_context_changed: '浏览信息已变化',
      }
      failure.value = { title: titles[error.code], action: error.code === 'category_unavailable'
        ? '全部服务' : home ? '重新确认地区' : '返回首页', code: error.code }
      return
    }
    const title = error.statusCode === 429 ? '请求过于频繁，请稍后重试'
      : error.stage === 'session' || error.statusCode === 401 ? '登录状态未确认'
        : page ? '后续项目加载失败' : '服务加载失败'
    failure.value = { title, action: '重新加载' }
  }

  function load() {
    if (!area.value || busy.value) return
    if (invalidCategory) return failed({ code: 'category_unavailable' })
    if (detail && !id) return failed({ code: 'service_unavailable' })
    const areaId = area.value.id
    busy.value = true
    failure.value = null
    serviceTask = request(() => detail ? readService({ areaId, id })
      : readServices({ areaId, categoryId: category.value, page: page + 1 }), result => {
      busy.value = false
      maxDays.value = result.maxDays
      if (detail) {
        item.value = displayItem(result.item)
        return
      }
      page = result.page
      more.value = result.hasMore
      empty.value = page === 1 && !result.items.length
      categories.value = result.categories.filter(row => !home || row.onHomepage)
      const rows = new Map(cards.value.map(row => [row.id, row]))
      for (const row of result.items) {
        if (!home || row.onHomepage) rows.set(row.id, displayItem(row))
      }
      cards.value = [...rows.values()]
      // Home flags are independent of recommendation and can occur beyond the first page.
      if (result.hasMore && (home || page < depth)) load()
    }, failed)
    return serviceTask
  }

  function select(key) {
    if (!area.value || (key !== null && !categories.value.some(row => row.id === key))) return
    if (home) {
      uni.navigateTo({ url: '/pages/service/index' + (key ? '?categoryId=' + key : '') })
      return
    }
    clear()
    invalidCategory = false
    category.value = key
    depth = 1
    uni.pageScrollTo({ scrollTop: 0, duration: 0 })
    return load()
  }

  function openService(key) {
    if (area.value && cards.value.some(row => row.id === key)) uni.navigateTo({ url: '/pages/service/detail?id=' + key })
  }

  function nextPage() {
    if (more.value && !busy.value && !failure.value) return load()
  }

  const status = computed(() => {
    if (configurationStatus.value === 'error') return { title: '暂时无法读取应用配置', action: '重新加载' }
    if ((ready.value && !browsing.value) || configurationStatus.value === 'loading' || savingArea.value) return { title: '正在确认服务地区…' }
    if (!area.value) return { title: areaError.value || serviceAreas.value?.message || '请先确认服务地区', action: '返回首页' }
    if (failure.value) return failure.value
    if (busy.value) return { title: '正在加载服务…' }
    if (empty.value) return { title: category.value ? '此分类暂无服务' : '该地区暂无服务' }
    if (home && !cards.value.length && !categories.value.length) return { title: '可在全部服务中查看当地项目' }
    return null
  })

  function retry() {
    if (configurationStatus.value === 'error') return checkAppAccess()
    if (failure.value?.code === 'category_unavailable') return select(null)
    if (!area.value || failure.value?.code) {
      if (home) return refreshServiceAreas()
      return uni.switchTab({ url: '/pages/index/index' })
    }
    return load()
  }

  onLoad(options => {
    if (detail) id = routeId(options?.id)
    if (view === 'list' && options?.categoryId !== undefined) {
      category.value = routeId(options.categoryId)
      invalidCategory = !category.value
    }
  })
  onShow(() => { visible.value = true })
  onHide(() => {
    if (view === 'list') depth = Math.max(page, 1)
    visible.value = false
  })
  onUnload(() => { visible.value = false; request.invalidate() })

  watch([ready, signedIn], ([active], _, invalidate) => {
    browsing.value = false
    if (!active) return
    let stale = false
    invalidate(() => { stale = true })
    // Let the area store finish clearing the previous identity before deciding which directory to read.
    areaTask = nextTick().then(async () => {
      if (stale) return
      if (!confirmBrowsing.value && (home || !serviceAreas.value)) await refreshServiceAreas()
      if (!stale) browsing.value = true
    })
  }, { flush: 'sync' })
  watch(snapshot, current => {
    clear()
    categories.value = []
    if (!current) return
    if (previousArea && previousArea !== current.id) {
      depth = 1
      category.value = null
    }
    previousArea = current.id
    load()
  }, { flush: 'sync' })

  async function refresh() {
    depth = 1
    await checkAppAccess()
    await areaTask
    await serviceTask
  }
  return { area, category, categories, cards, item, maxDays, status, more, select, openService, nextPage, retry, refresh }
}
