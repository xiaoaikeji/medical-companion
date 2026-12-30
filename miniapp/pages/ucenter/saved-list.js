import { computed, ref, shallowRef, watch } from 'vue'
import { onReachBottom } from '@dcloudio/uni-app'
import { readFavoritePeople, readFavoriteServices, setPersonFavorite, setServiceFavorite } from '@/request/people.js'
import { useBuyerArea } from '@/utils/buyer-area.js'
import { formatMinutes } from '@/utils/catalog.js'

function savedItem({ id, item }, service) {
  const unavailable = service ? '服务项目暂不可用' : '服务人员暂不可用'
  return {
    id, key: (service ? 's:' : 'p:') + id,
    name: item ? (service ? item.name : item.nickname) : unavailable,
    info: item ? (service ? formatMinutes(item.duration_minutes) : item.title) : '',
    price: item ? item.price_cents / 100 : null,
    reason: item ? '' : '当前地区不可约',
  }
}

export function useSavedList(group) {
  const { context, current, request, state, location, retry, openAreas, closeAreas, selectArea } = useBuyerArea()
  const list = shallowRef(null)
  const loading = ref(false)
  const failure = ref('')
  const removing = ref(false)
  const rows = computed(() => list.value?.items || [])
  const region = computed(() => location.value.path || '')
  const sheet = computed(() => !!location.value.panel)
  const regions = computed(() => location.value.areas)
  const more = computed(() => !!list.value?.next)
  let revision = 0
  let opening = false

  function notify(title) { uni.showToast({ title, icon: 'none' }) }
  function belongs(ticket, owner) { return ticket === revision && current(owner) }

  async function load(append = false) {
    const target = context.value
    if (!current(target) || loading.value || removing.value || (append && !more.value)) return
    const ticket = ++revision
    const service = group.value === 's'
    const read = service ? readFavoriteServices : readFavoritePeople
    loading.value = true
    failure.value = ''
    try {
      const page = await request(read, { area_id: target.area_id, before_id: append ? list.value.next : null })
      if (!belongs(ticket, target)) return
      const items = page.items.map(row => savedItem(row, service))
      list.value = { items: append ? rows.value.concat(items) : items, next: page.next_before_id }
    } catch {
      if (belongs(ticket, target)) failure.value = append ? '更多收藏加载失败' : '收藏加载失败'
    } finally {
      if (ticket === revision) loading.value = false
    }
  }

  function reset() {
    revision++
    list.value = null
    failure.value = ''
    loading.value = removing.value = opening = false
    if (context.value) return load()
  }
  watch([context, group], reset, { flush: 'sync' })
  function nextPage() {
    if (more.value && !failure.value) return load(true)
  }
  onReachBottom(nextPage)
  function reload() {
    if (state.value || !list.value) return retry()
    return load(true)
  }

  async function remove(key) {
    const target = context.value
    const row = rows.value.find(item => item.key === key)
    if (!row || !current(target) || opening || removing.value || loading.value) return
    const ticket = ++revision
    const write = group.value === 's' ? setServiceFavorite : setPersonFavorite
    removing.value = true
    try {
      await request(write, { owner: target.owner, area_id: target.area_id, id: row.id, favorite: false })
      if (!belongs(ticket, target)) return
      const items = rows.value.filter(item => item !== row)
      list.value = { ...list.value, items }
      if (!items.length && more.value) return reset()
      notify('已取消收藏')
    } catch {
      if (!belongs(ticket, target)) return
      notify('取消结果未确认，正在重新读取')
      return reset()
    } finally {
      if (ticket === revision) removing.value = false
    }
  }

  function visit(row) {
    if (opening || removing.value || !current(context.value)) return
    const item = rows.value.find(item => item.key === row?.key)
    if (!item) return
    if (item.reason) return notify(item.reason)
    const page = group.value === 's' ? 'service/detail' : 'people/profile'
    opening = true
    uni.navigateTo({ url: '/pages/' + page + '?id=' + item.id, fail() {
      opening = false
      notify('暂时无法打开，请重试')
    } })
  }
  function browse() {
    if (!current(context.value) || opening) return
    const url = group.value === 's' ? '/pages/service/index' : '/pages/people/index'
    opening = true
    uni.navigateTo({ url, fail() { opening = false; notify('暂时无法打开，请重试') } })
  }
  const status = computed(() => state.value || (list.value ? null : failure.value
    ? { kind: 'error', title: failure.value, action: '重新加载' }
    : { kind: 'loading', title: '正在读取收藏…' }))
  return { rows, region, sheet, regions, location, openAreas, closeAreas, selectArea, status, visit, browse,
    more, loading, failure, nextPage, reload, remove }
}
