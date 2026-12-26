import { computed, nextTick, ref, shallowRef, watch } from 'vue'
import { onHide, onLoad, onShow, onUnload } from '@dcloudio/uni-app'
import { readService, readServices } from '@/request/services.js'
import { configurationStatus } from '@/store/app-configuration.js'
import { firstAppearance, secondAppearance } from '@/store/appearance.js'
import { areaError, chooseServiceArea, confirmBrowsing, refreshServiceAreas, savingArea, serviceAreas } from '@/store/areas.js'
import { signedIn, sessionEndReason } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { latestRequest, formatMinutes } from '@/utils/catalog.js'
import { money } from '@/utils/format.js'

function routeId(value) {
  return /^[1-9]\d*$/.test(value) && Number.isSafeInteger(Number(value)) ? Number(value) : null
}

function lines(value) {
  return value?.split(/\r?\n/).map(line => line.trim()).filter(Boolean) || []
}

function displayItem(item) {
  return {
    ...item, photo: item.coverUrl, browseOnly: true, desc: item.intro, tag: item.tags, summary: item.intro, price: money(item.priceCents),
    original: item.originalPriceCents && money(item.originalPriceCents),
    duration: '预计' + formatMinutes(item.durationMinutes),
    advance: item.advanceMinutes ? '至少提前' + formatMinutes(item.advanceMinutes) + '预约' : '无需提前预约',
  }
}

// Each page owns its requests. A hidden list must not update when the detail page changes context.
export function useServiceBrowser(view) {
  const home = view === 'home'
  const detail = view === 'detail'
  const visible = ref(false)
  const ready = computed(() => visible.value && (firstAppearance.value || secondAppearance.value) && configurationStatus.value === 'ready')
  const browsing = ref(false)
  const snapshot = computed(() => browsing.value && !savingArea.value &&
    !confirmBrowsing.value && !areaError.value && sessionEndReason.value !== 'account_changed' &&
    serviceAreas.value?.id ? serviceAreas.value : null)
  const area = computed(() => snapshot.value?.areas.find(row => row.id === snapshot.value.id))
  const category = ref(null)
  const categories = shallowRef([])
  const rows = shallowRef([])
  const banner = shallowRef(null)
  const shortcuts = shallowRef([])
  // 首页按项目自己的展示标记跨页汇总，点分类只过滤本页，不改列表页查询。
  const cards = computed(() => home && category.value !== null
    ? rows.value.filter(row => row.categoryId === category.value) : rows.value)
  const areaPanel = shallowRef(null)
  const location = computed(() => {
    const current = serviceAreas.value
    const selected = current?.areas.find(row => row.id === current.id)
    return {
      label: savingArea.value ? '切换中…' : selected?.name || (current?.canSwitch ? '选地区' : current ? '未开放' : '服务地区'),
      path: selected?.path, switchable: !!(ready.value && current?.canSwitch && !savingArea.value),
      guest: !signedIn.value, panel: areaPanel.value,
    }
  })
  function openAreas() {
    if (location.value.switchable) areaPanel.value = serviceAreas.value
  }
  function closeAreas() { areaPanel.value = null }
  function selectArea(id) {
    const current = areaPanel.value
    closeAreas()
    if (current && location.value.switchable) return chooseServiceArea(current, id)
  }
  watch([ready, serviceAreas, signedIn], closeAreas, { flush: 'sync' })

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
  let opening = false

  function clearHomeEntries() {
    banner.value = null
    shortcuts.value = []
  }

  function clear() {
    request.invalidate()
    page = 0
    item.value = failure.value = null
    rows.value = []
    clearHomeEntries()
    more.value = busy.value = empty.value = false
    maxDays.value = null
  }

  function failed(error) {
    busy.value = false
    if (error.stage === 'session' || [401, 403].includes(error.statusCode)) clearHomeEntries()
    if (['area_unavailable', 'category_unavailable', 'service_unavailable', 'service_context_changed'].includes(error.code)) {
      clear()
      categories.value = []
      const titles = {
        area_unavailable: '该地区已暂停预约', category_unavailable: '该分类暂不可用',
        service_unavailable: '该项目暂不可用', service_context_changed: '浏览信息已变化',
      }
      failure.value = {
        title: titles[error.code], code: error.code,
        kind: error.code === 'service_unavailable' ? 'empty' : 'error',
        action: error.code === 'category_unavailable' ? '全部服务' : home ? '重新确认地区' : '返回首页',
      }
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
      : readServices({ areaId, categoryId: home ? null : category.value, page: page + 1 }), result => {
      busy.value = false
      maxDays.value = result.maxDays
      if (detail) {
        item.value = {
          ...displayItem(result.item),
          includes: lines(result.item.included), process: lines(result.item.steps),
        }
        return
      }
      page = result.page
      // 首页只接受当前地区第一笔无分类结果，后续页仅追加项目。
      if (home && firstAppearance.value && page === 1) {
        banner.value = result.banner ?? null
        shortcuts.value = result.shortcuts ?? []
      } else if (home && shortcuts.value.length) {
        // 后页不能添加入口，当前目录中已失效的分类要立即收回。
        shortcuts.value = shortcuts.value.filter(item => result.categories.some(root => root.id === item.category))
      }
      more.value = result.hasMore
      empty.value = page === 1 && !result.items.length
      categories.value = result.categories.filter(row => !home || row.onHomepage)
      const indexed = new Map(rows.value.map(row => [row.id, row]))
      for (const row of result.items) {
        if (home && !row.onHomepage) indexed.delete(row.id)
        else indexed.set(row.id, displayItem(row))
      }
      rows.value = [...indexed.values()]
      if (home && !result.hasMore && !categories.value.some(tab => tab.id === category.value)) {
        category.value = hasOther.value ? null : categories.value[0]?.id ?? null
      }
      // Home flags are independent of recommendation and can occur beyond the first page.
      if (result.hasMore && (home || page < depth)) load()
    }, failed)
    return serviceTask
  }

  // 项目可单独上首页，所属一级分类不一定上首页。保留这些项目可达，不能伪造分类。
  const hasOther = computed(() => home && rows.value.some(row =>
    !categories.value.some(tab => tab.id === row.categoryId)))
  const tabs = computed(() => {
    const group = categories.value
    return group.length && (hasOther.value || !home)
      ? [{ id: null, name: '全部' }, ...group] : group
  })

  function select(key) {
    if (!area.value || (key !== null && !categories.value.some(row => row.id === key))) return
    if (home) {
      if (key === null && !hasOther.value) return
      category.value = key
      return
    }
    clear()
    invalidCategory = false
    category.value = key
    depth = 1
    uni.pageScrollTo({ scrollTop: 0, duration: 0 })
    return load()
  }

  function visit(url) {
    if (opening || !area.value) return
    opening = true
    uni.navigateTo({ url, fail() {
      opening = false
      uni.showToast({ title: '暂时无法打开', icon: 'none' })
    } })
  }

  function openDirectory() {
    if (home) visit('/pages/service/index')
  }

  function openService(key) {
    if (cards.value.some(row => row.id === key)) visit('/pages/service/detail?id=' + key)
  }

  function openShortcut(item) {
    if (!home || !ready.value) return
    const current = shortcuts.value.find(row => row.icon === item?.icon && row.category === item.category)
    if (current) visit('/pages/service/index?categoryId=' + current.category)
  }

  function openBanner(key) {
    if (home && ready.value && banner.value && key === banner.value.serviceId) visit('/pages/service/detail?id=' + key)
  }

  function nextPage() {
    if (more.value && !busy.value && !failure.value) return load()
  }

  const status = computed(() => {
    if (configurationStatus.value === 'error') return { title: '暂时无法读取应用配置', action: '重新加载' }
    if ((ready.value && !browsing.value) || configurationStatus.value === 'loading' || savingArea.value) return { kind: 'loading', title: '正在确认服务地区…' }
    if (home && secondAppearance.value && !area.value) {
      if (areaError.value) return { title: areaError.value, action: confirmBrowsing.value ? '游客浏览' : '重新加载' }
      if (serviceAreas.value?.needsSelection) return { title: '请选择服务地区', action: '选择地区' }
      return { kind: 'empty', title: serviceAreas.value?.message || '暂无可预约地区' }
    }
    if (!area.value) return { title: areaError.value || serviceAreas.value?.message || '请先确认服务地区', action: '返回首页' }
    if (failure.value) return failure.value
    if (busy.value) return { kind: 'loading', title: '正在加载服务…' }
    if (empty.value) return { title: !home && category.value ? '此分类暂无服务' : '该地区暂无服务' }
    // 目录非空时先看所有首页项目，单个空分类不影响其他分类。
    if (home && secondAppearance.value && page > 0 && !more.value && !rows.value.length) {
      return { kind: 'empty', title: '可在全部服务中查看当地项目', action: '全部服务', target: 'directory' }
    }
    if (home && !cards.value.length && categories.value.length) return { title: '此分类暂无服务' }
    if (home && !cards.value.length && !categories.value.length) return { title: '可在全部服务中查看当地项目' }
    return null
  })

  function retry() {
    if (configurationStatus.value === 'error') return checkAppAccess()
    if (home && secondAppearance.value && !area.value) {
      if (serviceAreas.value?.needsSelection && !areaError.value) return openAreas()
      return refreshServiceAreas(true)
    }
    if (status.value?.target === 'directory') return openDirectory()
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
  onShow(() => {
    opening = false
    visible.value = true
  })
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
  const directory = computed(() => ({
    tabs: tabs.value, cards: cards.value, status: status.value, more: !home && more.value,
  }))
  return {
    area, category, categories, cards, item, maxDays, status, more, directory,
    select, openDirectory, openService, banner, openBanner, shortcuts, openShortcut, nextPage, retry, refresh,
    location, openAreas, closeAreas, selectArea,
  }
}
