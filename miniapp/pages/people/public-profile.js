import { ref, shallowRef, computed, watch, nextTick } from 'vue'
import { onLoad, onReachBottom } from '@dcloudio/uni-app'
import { useBuyerArea } from '@/utils/buyer-area.js'
import { formatMinutes } from '@/utils/catalog.js'
import { money } from '@/utils/format.js'
import { createDetailView } from '@/request/detail-views.js'
import { readPerson, setPersonFavorite } from '@/request/people.js'
import { readPublicReviewPhoto } from '@/request/people-review-photo.js'

export function usePublicProfile() {
  const { context, current, request, location, state, retry, openAreas, closeAreas, selectArea } = useBuyerArea()
  const prepare = createDetailView()
  const id = ref(null)
  const person = shallowRef(null)
  const reviews = shallowRef([])
  const more = ref(null)
  const error = ref('')
  const loading = ref(false)
  const saving = ref(false)
  const picture = shallowRef(null)
  const region = computed(() => location.value.path || '')
  const regions = computed(() => location.value.areas)
  const sheet = computed(() => !!location.value.panel)
  let sequence = 0
  let opening = false

  onLoad(query => {
    const value = query?.id
    if (/^[1-9]\d*$/.test(value) && Number.isSafeInteger(Number(value))) id.value = Number(value)
  })
  const status = computed(() => {
    if (!id.value) return { kind: 'empty', title: '请重新选择服务人员', action: '查看人员' }
    if (state.value) return state.value
    if (person.value) return null
    if (error.value === 'unavailable') return { kind: 'empty', title: '当前地区暂不可约', action: '重新选人' }
    return error.value ? { kind: 'error', title: error.value, action: '重试' }
      : { kind: 'loading', title: '正在读取人员资料…' }
  })
  function notify(title) { uni.showToast({ title, icon: 'none' }) }
  function belongs(ticket, owner) { return ticket === sequence && current(owner) }
  function closePhoto() { picture.value = null }

  function reset() {
    sequence++
    person.value = null
    closePhoto()
    reviews.value = []
    more.value = null
    error.value = ''
    opening = loading.value = saving.value = false
    if (id.value && context.value) return load()
  }
  watch([context, id], reset, { flush: 'sync' })

  async function load(append = false) {
    const target = context.value
    if (loading.value || saving.value || !id.value || !current(target) || (append && !more.value)) return
    const ticket = sequence
    loading.value = true
    error.value = ''
    const seen = !append && prepare('people', id.value, target.area_id)
    try {
      const input = { id: id.value, area_id: target.area_id, before_id: append ? more.value : null }
      const result = await request(readPerson, input)
      if (!belongs(ticket, target)) return
      if (append && (result.review_count !== person.value.reviewCount || result.rating !== person.value.score)) {
        notify('评价已更新，正在重新加载')
        return reset()
      }
      if (!append) {
        person.value = {
          id: result.id, name: result.nickname, title: result.title || '', intro: result.intro,
          exp: result.years ? result.years + '年经验' : '', score: result.rating, reviewCount: result.review_count,
          tags: [...new Set([...result.tags, ...result.skills.map(skill => skill.name)])],
          favorite: result.favorite, district: '',
          items: result.services.map(item => ({
            id: item.id, name: item.name, price: money(item.price_cents), duration: formatMinutes(item.duration_minutes),
          })),
        }
      }
      more.value = result.reviews.next_before_id
      reviews.value = append ? reviews.value.concat(result.reviews.items) : result.reviews.items
      if (seen) {
        await nextTick()
        if (belongs(ticket, target) && person.value) void seen()
      }
    } catch (e) {
      if (!belongs(ticket, target)) return
      error.value = append ? '更多评价加载失败' : e?.statusCode === 404 ? 'unavailable' : '人员资料加载失败'
    } finally {
      if (ticket === sequence) loading.value = false
    }
  }
  function nextReviews() { return load(true) }
  onReachBottom(() => { if (!error.value && more.value) return nextReviews() })

  async function favorite() {
    const target = context.value
    const row = person.value
    if (!row || !current(target) || saving.value || opening) return
    const ticket = sequence
    saving.value = true
    try {
      const result = await request(setPersonFavorite, { owner: target.owner, area_id: target.area_id, id: row.id, favorite: !row.favorite })
      if (belongs(ticket, target)) person.value = { ...row, favorite: result.favorite }
    } catch {
      if (!belongs(ticket, target)) return
      notify('收藏状态未确认，正在重新读取')
      return reset()
    } finally {
      if (ticket === sequence) saving.value = false
    }
  }

  async function showPhoto(reviewId, position) {
    const target = context.value
    const row = reviews.value.find(r => r.id === reviewId)
    if (!row?.photo_count || !current(target) || picture.value || !Number.isSafeInteger(position) ||
        position < 1 || position > row.photo_count) return
    const ticket = sequence
    const pending = { position }
    picture.value = pending
    try {
      const result = await request(readPublicReviewPhoto, {
        id: id.value, area_id: target.area_id, owner: target.owner, review_id: row.id, version: row.version,
        photo_count: row.photo_count, position,
      })
      if (belongs(ticket, target) && picture.value === pending) {
        picture.value = { position, src: 'data:' + result.content_type + ';base64,' + result.base64 }
      }
    } catch {
      if (belongs(ticket, target) && picture.value === pending) {
        closePhoto()
        notify('图片不可用，请重新查看评价')
      }
    }
  }
  function navigate(url, replace = false) {
    if (opening) return
    opening = true
    const options = { url, fail() { opening = false; notify('暂时无法打开，请重试') } }
    if (replace) uni.redirectTo(options)
    else uni.navigateTo(options)
  }
  function viewService(item) {
    if (current(context.value) && person.value?.items.some(row => row.id === item?.id)) {
      navigate('/pages/service/detail?id=' + item.id)
    }
  }
  function others() {
    if (opening) return
    if (getCurrentPages().slice(-2)[0]?.route === 'pages/people/index') return uni.navigateBack()
    navigate('/pages/people/index', true)
  }
  function reload() {
    if (!id.value || error.value === 'unavailable') return others()
    if (state.value) return retry()
    return reset()
  }
  return { location, status, sheet, region, regions, openAreas, closeAreas, selectArea, reload, person, reviews,
    more, nextReviews, error, loading, favorite, saving, showPhoto, closePhoto, picture, viewService, others }
}
