import { computed, nextTick, ref, shallowRef, watch } from 'vue'
import { onHide, onLoad, onShow, onUnload } from '@dcloudio/uni-app'
import { createDetailView } from '@/request/detail-views.js'
import { readService, readServices } from '@/request/services.js'
import { configurationStatus } from '@/store/app-configuration.js'
import { firstAppearance, secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { areaError, chooseServiceArea, confirmBrowsing, refreshServiceAreas, savingArea, serviceAreas } from '@/store/areas.js'
import { signedIn, sessionEndReason } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { latestRequest, formatMinutes } from '@/utils/catalog.js'
import { money } from '@/utils/format.js'

const secondNames = { clock: '半天陪诊', agency: '代办服务', care: '护理服务' }
const shortcutNames = { ...secondNames, family: '长者陪伴' }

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
  const companion = view === 'companion'
  const companionId = ref(null)
  const prepareView = detail && createDetailView()
  const visible = ref(false)
  const prices = computed(() => view === 'list' && thirdAppearance.value)
  const ready = computed(() => visible.value && (firstAppearance.value || secondAppearance.value || thirdAppearance.value) && configurationStatus.value === 'ready')
  const browsing = ref(false)
  const snapshot = computed(() => browsing.value && !savingArea.value &&
    !confirmBrowsing.value && !areaError.value && sessionEndReason.value !== 'account_changed' &&
    serviceAreas.value?.id ? serviceAreas.value : null)
  const area = computed(() => snapshot.value?.areas.find(row => row.id === snapshot.value.id))
  const category = ref(null)
  const focus = shallowRef(null)
  let entry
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
      areas: ready.value && !savingArea.value && !confirmBrowsing.value && !areaError.value ? current?.areas || [] : [],
      id: selected?.id,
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
    companionId.value = null
  }

  function clear() {
    request.invalidate()
    page = 0
    item.value = failure.value = null
    rows.value = []
    if (focus.value || companion) category.value = null
    focus.value = null
    clearHomeEntries()
    more.value = busy.value = empty.value = false
    maxDays.value = null
  }

  function failed(error) {
    busy.value = false
    if (companion && (error.code === 'category_unavailable' || error.code === 'companion_unavailable')) {
      clear()
      failure.value = { kind: 'empty', title: '当地暂未开放长者陪伴', action: '重新加载' }
      return
    }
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
        action: error.code === 'category_unavailable' || (entry && error.code === 'service_unavailable') ? '全部服务' : home ? '重新确认地区' : '返回首页',
      }
      return
    }
    const title = error.statusCode === 429 ? '请求过于频繁，请稍后重试'
      : error.stage === 'session' || error.statusCode === 401 ? '登录状态未确认'
        : page ? '后续项目加载失败' : '服务加载失败'
    failure.value = { title, action: '重新加载' }
  }

  // 入口参数只标识点击时的目标。重新进入、换地区后按当前应用的首笔目录重新核对。
  function readPage(areaId, checking) {
    if (detail) return readService({ areaId, id })
    if (checking) return readServices({ areaId, categoryId: null, page: 1 })
    if (focus.value?.project) {
      return readService({ areaId, id: focus.value.project }).then(result => ({
        page: 1, hasMore: false, categories: [], items: [result.item], maxDays: result.maxDays,
      }))
    }
    return readServices({ areaId, categoryId: home || prices.value ? null : category.value, page: page + 1 })
  }

  function load() {
    if (!area.value || busy.value) return
    if (invalidCategory && !prices.value) return failed({ code: 'category_unavailable' })
    if (detail && !id) return failed({ code: 'service_unavailable' })
    const areaId = area.value.id
    busy.value = true
    failure.value = null
    const acknowledge = detail && signedIn.value && prepareView('services', id, areaId)
    const checking = companion ? !category.value : !focus.value && entry
    serviceTask = request(() => readPage(areaId, checking), result => {
      busy.value = false
      // 每次进入或切换地区先从未筛选的目录确认绑定，不信任链接里的分类。
      if ((home && !page) || (companion && checking)) {
        companionId.value = result.home?.shortcuts.find(row => row.icon === 'family')?.target ?? null
        if (companion) {
          if (!companionId.value) return failed({ code: 'companion_unavailable' })
          category.value = companionId.value
          return load()
        }
      }
      if (checking) {
        const matched = secondAppearance.value && !result.home && result.secondShortcuts?.some(row =>
          row.icon === checking.icon && row.target === checking.target)
        if (matched) {
          const project = checking.icon === 'clock' ? checking.target : null
          focus.value = { title: secondNames[checking.icon], project }
          category.value = project ? null : checking.target
          return load()
        }
        entry = null
        depth = 1
        category.value = null
      }
      maxDays.value = result.maxDays
      if (detail) {
        item.value = {
          ...displayItem(result.item),
          includes: lines(result.item.included), process: lines(result.item.steps),
        }
        if (acknowledge && result.item.id === id) {
          const displayed = item.value
          nextTick().then(() => {
            if (ready.value && signedIn.value && !status.value && area.value?.id === areaId &&
                item.value === displayed) return acknowledge()
          }).catch(() => {}) // View analytics never block the detail.
        }
        return
      }
      page = result.page
      // 首页只接受当前地区第一笔无分类结果，后续页仅追加项目。
      if (home && page === 1 && result.home) {
        banner.value = result.home.banner
        shortcuts.value = result.home.shortcuts.map(row => ({ ...row, name: shortcutNames[row.icon], shared: true }))
      } else if (home && firstAppearance.value && page === 1) {
        banner.value = result.banner ?? null
        shortcuts.value = result.shortcuts ?? []
      } else if (home && secondAppearance.value && page === 1) {
        banner.value = result.secondBanner ?? null
        shortcuts.value = (result.secondShortcuts || []).map(row => ({ ...row, name: secondNames[row.icon] }))
      } else if (home && shortcuts.value.length) {
        // 后页不能添加入口，当前目录中已失效的分类要立即收回。
        shortcuts.value = shortcuts.value.filter(item => item.icon === 'clock' ||
          result.categories.some(root => root.id === (item.category ?? item.target)))
        if (!shortcuts.value.some(row => row.icon === 'family')) companionId.value = null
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
      if ((home || prices.value) && !result.hasMore && !categories.value.some(tab => tab.id === category.value)) {
        category.value = hasOther.value ? null : categories.value[0]?.id ?? null
      }
      // Home flags are independent of recommendation and can occur beyond the first page.
      if (result.hasMore && (home || prices.value || page < depth)) load()
    }, failed)
    return serviceTask
  }

  // 项目可单独上首页，所属一级分类不一定上首页。保留这些项目可达，不能伪造分类。
  const hasOther = computed(() => home && rows.value.some(row =>
    !categories.value.some(tab => tab.id === row.categoryId)))
  const tabs = computed(() => {
    if (companion) return []
    const group = categories.value
    return group.length && (hasOther.value || !home)
      ? [{ id: null, name: '全部' }, ...group] : group
  })

  function select(key) {
    if (companion) return
    if (!area.value || (key !== null && !categories.value.some(row => row.id === key))) return
    if (prices.value) {
      category.value = key
      uni.pageScrollTo({ scrollTop: 0, duration: 0 })
      return
    }
    if (home) {
      if (key === null && !hasOther.value) return
      category.value = key
      return
    }
    clear()
    entry = null
    invalidCategory = false
    category.value = key
    depth = 1
    uni.pageScrollTo({ scrollTop: 0, duration: 0 })
    return load()
  }

  function visit(url, needsArea = true) {
    if (opening || !ready.value || (needsArea && !area.value)) return
    opening = true
    uni.navigateTo({ url, fail() {
      opening = false
      uni.showToast({ title: '暂时无法打开', icon: 'none' })
    } })
  }

  function openDirectory() {
    if (!home) return
    if (!area.value) return openAreas()
    const selected = thirdAppearance.value && categories.value.some(row => row.id === category.value)
    visit('/pages/service/index' + (selected ? '?categoryId=' + category.value : ''))
  }

  function openFeedback() {
    if (home && thirdAppearance.value) visit('/pages/ucenter/feedback', false)
  }

  function openCompanion() {
    if (home && companionId.value && !areaPanel.value) visit('/pages/people/shared')
  }

  function openService(key) {
    if (companion && (!companionId.value || areaPanel.value)) return
    if (prices.value && (busy.value || failure.value || more.value)) return
    if (cards.value.some(row => row.id === key)) openServiceLink(key)
  }

  const bookingRestriction = computed(() => {
    if (!maxDays.value) return '暂未开放新预约'
    if (item.value?.version === undefined) return '项目信息未确认，请刷新后再试'
    if (!item.value.requiresPresence) return '代办项目暂不支持在线预约，请联系客服'
    return ''
  })
  const canBook = computed(() => detail && !bookingRestriction.value && item.value?.id === id && !!area.value && !status.value)
  const bookingAction = computed(() => !canBook.value ? '暂停预约' : signedIn.value ? '立即预约' : '登录后预约')
  function openBooking() {
    if (!canBook.value) return
    visit(signedIn.value ? '/pages/booking/index?id=' + id + '&area=' + area.value.id : '/pages/ucenter/login')
  }

  function openShortcut(item) {
    if (!home || !ready.value || !item || areaPanel.value) return
    const shared = shortcuts.value.find(row => row.shared && row.icon === item.icon)
    if (shared) {
      if (shared.target !== item.target) return
      if (shared.icon === 'family') return openCompanion()
      if (shared.icon === 'clock') return openServiceLink(shared.target)
      return visit('/pages/service/index?categoryId=' + shared.target)
    }
    if (secondAppearance.value) {
      const current = shortcuts.value.find(row => row.icon === item?.icon && row.target === item.target)
      if (current) visit('/pages/service/index?entry=' + current.icon + '&target=' + current.target)
      return
    }
    const current = shortcuts.value.find(row => row.icon === item?.icon && row.category === item.category)
    if (current) visit('/pages/service/index?categoryId=' + current.category)
  }

  function openServiceLink(key) { visit('/pages/service/detail?id=' + key) }

  function openBanner(key) {
    if (home && ready.value && banner.value && key === banner.value.serviceId) openServiceLink(key)
  }

  function nextPage() {
    if (more.value && !busy.value && !failure.value) return load()
  }

  const status = computed(() => {
    if (configurationStatus.value === 'error') return { title: '暂时无法读取应用配置', action: '重新加载' }
    if ((ready.value && !browsing.value) || configurationStatus.value === 'loading' || savingArea.value) return { kind: 'loading', title: '正在确认服务地区…' }
    if ((companion || (home && secondAppearance.value) || (thirdAppearance.value && !detail)) && !area.value) {
      if (areaError.value) return { title: areaError.value, action: confirmBrowsing.value ? '游客浏览' : '重新加载' }
      if (serviceAreas.value?.needsSelection) return { title: '请选择服务地区', action: '选择地区', target: 'areas' }
      return { kind: 'empty', title: serviceAreas.value?.message || '暂无可预约地区' }
    }
    if (!area.value) return { title: areaError.value || serviceAreas.value?.message || '请先确认服务地区', action: '返回首页' }
    if (failure.value) return failure.value
    if (busy.value) return { kind: 'loading', title: '正在加载服务…' }
    if (companion && empty.value) return { kind: 'empty', title: '当地暂无陪伴项目' }
    if (empty.value) return { title: !home && !prices.value && category.value ? '此分类暂无服务' : '该地区暂无服务' }
    // 目录非空时先看所有首页项目，单个空分类不影响其他分类。
    if (home && secondAppearance.value && page > 0 && !more.value && !rows.value.length) {
      return { kind: 'empty', title: '可在全部服务中查看当地项目', action: '全部服务', target: 'directory' }
    }
    if (home && !cards.value.length && categories.value.length) return { title: '此分类暂无服务' }
    if (home && !cards.value.length && !categories.value.length) {
      return { title: thirdAppearance.value ? '可在服务价格中查看当地项目' : '可在全部服务中查看当地项目' }
    }
    return null
  })

  function retry() {
    if (configurationStatus.value === 'error') return checkAppAccess()
    if ((companion || (home && secondAppearance.value) || (thirdAppearance.value && !detail)) && !area.value) {
      if (serviceAreas.value?.needsSelection && !areaError.value) return openAreas()
      return refreshServiceAreas(true)
    }
    if (status.value?.target === 'directory') return openDirectory()
    if (companion && !page && !busy.value && !failure.value?.code) clear()
    if (failure.value?.code === 'category_unavailable' || (entry && failure.value?.code === 'service_unavailable')) return select(null)
    if (entry && !page && focus.value && area.value && !busy.value) clear()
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
    } else if (view === 'list' && Object.keys(secondNames).includes(options?.entry) && routeId(options.target)) {
      entry = { icon: options.entry, target: routeId(options.target) }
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

  watch([ready, signedIn, secondAppearance, thirdAppearance], ([active], _, invalidate) => {
    browsing.value = false
    if (!active) return
    let stale = false
    invalidate(() => { stale = true })
    // Let the area store finish clearing the previous identity before deciding which directory to read.
    areaTask = nextTick().then(async () => {
      if (stale) return
      if (!confirmBrowsing.value && (home || companion || !serviceAreas.value)) await refreshServiceAreas()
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
  // C 价格表按原顺序连续显示所有分组。完整读完再显示，分类只决定哪组在前。
  const priceGroups = computed(() => {
    if (!prices.value || status.value || more.value) return []
    const groups = new Map(categories.value.map(({ id, name }) => [id, { id, name, items: [] }]))
    for (const row of rows.value) groups.get(row.categoryId)?.items.push(row)
    return [...groups.values()]
  })

  const directory = computed(() => ({
    tabs: tabs.value, cards: cards.value, status: status.value, more: !home && more.value,
  }))
  return {
    area, category, categories, cards, item, maxDays, status, more, directory, focus,
    select, openDirectory, openService, banner, openBanner, shortcuts, openShortcut, nextPage, retry, refresh,
    canBook, bookingRestriction, bookingAction, openBooking,
    location, openAreas, closeAreas, selectArea, priceGroups, openFeedback, companionId, openCompanion,
  }
}
