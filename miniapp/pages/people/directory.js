import { computed, ref, shallowRef, watch } from 'vue'
import { onReachBottom } from '@dcloudio/uni-app'
import { readPeople } from '@/request/people.js'
import { useBuyerArea } from '@/utils/buyer-area.js'

const positiveInt = value => Number.isSafeInteger(value) && value > 0

function formatPrice(cents) {
  const yuan = Math.floor(cents / 100)
  const rem = cents % 100
  return rem ? yuan + '.' + String(rem).padStart(2, '0') : String(yuan)
}

function personCard(row) {
  const name = row.nickname
  const initial = Array.from(name)[0] || ''
  const title = row.title || ''
  const hasReviews = row.review_count > 0 && row.rating !== null
  const score = hasReviews ? String(row.rating) : ''
  const reviews = hasReviews ? row.review_count + '条评价' : ''
  const ratingText = hasReviews ? score + ' · ' + reviews : '暂无评价'
  const metaLine = [title, reviews].filter(Boolean).join(' · ')
  const skills = Array.isArray(row.skills) ? row.skills.map(s => ({ id: s.id, name: s.name })) : []
  const tags = Array.from(new Set([...skills.map(s => s.name), ...(Array.isArray(row.tags) ? row.tags : [])]))
  return {
    id: row.id,
    name,
    initial,
    title,
    score,
    reviews,
    ratingText,
    metaLine,
    tags,
    skills,
    price: formatPrice(row.price_cents),
    favorite: row.favorite,
  }
}

function mergeRows(existing, incoming) {
  const seen = new Set()
  const merged = []
  for (const row of existing) {
    if (!seen.has(row.id)) {
      seen.add(row.id)
      merged.push(row)
    }
  }
  for (const row of incoming) {
    if (!seen.has(row.id)) {
      seen.add(row.id)
      merged.push(row)
    }
  }
  return merged
}

function mergeSkills(existing, items) {
  const seen = new Set(existing.map(skill => skill.id))
  const next = existing.slice()
  for (const item of items) {
    if (!Array.isArray(item?.skills)) continue
    for (const skill of item.skills) {
      if (!positiveInt(skill?.id) || typeof skill?.name !== 'string' || !skill.name.trim()) continue
      if (seen.has(skill.id)) continue
      seen.add(skill.id)
      next.push({ id: skill.id, name: skill.name })
    }
  }
  return next
}

function notify(title) {
  if (typeof uni !== 'undefined' && typeof uni.showToast === 'function' && title) {
    uni.showToast({ title, icon: 'none' })
  }
}

export function usePeopleDirectory() {
  const { context, current, request, state, location, retry, openAreas, closeAreas, selectArea } = useBuyerArea()
  const list = shallowRef(null)
  const seenSkills = shallowRef([])
  const selectedSkill = ref(null)
  const loading = ref(false)
  const failure = ref('')
  let revision = 0
  let opening = false
  let lastFilter

  const rows = computed(() => list.value?.items || [])
  const filters = computed(() => [{ id: null, name: '全部' }, ...seenSkills.value])
  const activeFilterIndex = computed(() => {
    const idx = filters.value.findIndex(item => item.id === selectedSkill.value)
    return idx >= 0 ? idx : 0
  })
  const region = computed(() => location.value.path || '')
  const sheet = computed(() => !!location.value.panel)
  const regions = computed(() => location.value.areas)
  const more = computed(() => !!list.value?.next)
  const status = computed(() => state.value || (list.value ? null : failure.value
    ? { kind: 'error', title: failure.value, action: '重新加载' }
    : { kind: 'loading', title: '正在查找服务人员…' }))
  const countLabel = computed(() => {
    if (status.value || !list.value) return ''
    return more.value ? '已加载 ' + rows.value.length + '+ 位' : rows.value.length + ' 位服务人员'
  })

  function belongs(ticket, target, skillId) {
    return ticket === revision && current(target) && selectedSkill.value === skillId
  }

  async function load(append = false) {
    const target = context.value
    const skillId = selectedSkill.value
    if (!current(target) || loading.value || (append && !more.value)) return
    const beforeId = append ? list.value.next : null
    if (append && !positiveInt(beforeId)) return
    const ticket = ++revision
    loading.value = true
    failure.value = ''
    try {
      const page = await request(readPeople, { area_id: target.area_id, skill_id: skillId, before_id: beforeId })
      if (!belongs(ticket, target, skillId)) return
      if (!page || page.area_id !== target.area_id || page.skill_id !== skillId || !Array.isArray(page.items)) {
        throw new Error('invalid_people_page')
      }
      seenSkills.value = mergeSkills(seenSkills.value, page.items)
      const incoming = page.items.map(personCard)
      const items = append ? mergeRows(rows.value, incoming) : mergeRows([], incoming)
      const next = positiveInt(page.next_before_id) && (beforeId === null || page.next_before_id < beforeId)
        ? page.next_before_id
        : null
      list.value = { items, next }
    } catch {
      if (belongs(ticket, target, skillId)) failure.value = append ? '更多人员加载失败' : '人员加载失败'
    } finally {
      if (ticket === revision) loading.value = false
    }
  }

  function resetContext(target, previous) {
    // 返回同一地区再查所选技能。页面隐藏时只记筛选项，不保留人员名单。
    if (previous && selectedSkill.value !== null) {
      lastFilter = { owner: previous.owner, area: previous.area_id,
        skill: seenSkills.value.find(item => item.id === selectedSkill.value) }
    }
    revision++
    list.value = null
    seenSkills.value = []
    selectedSkill.value = null
    failure.value = ''
    loading.value = false
    opening = false
    if (target) {
      if (lastFilter?.skill && lastFilter.owner === target.owner && lastFilter.area === target.area_id) {
        selectedSkill.value = lastFilter.skill.id
        seenSkills.value = [lastFilter.skill]
      }
      lastFilter = null
      return load(false)
    }
  }

  watch(context, resetContext, { flush: 'sync', immediate: true })

  function selectSkill(id) {
    if (!current(context.value)) return
    if (id !== null && !seenSkills.value.some(item => item.id === id)) return
    if (selectedSkill.value === id) return
    selectedSkill.value = id
    revision++
    list.value = null
    failure.value = ''
    loading.value = false
    return load(false)
  }

  function nextPage() {
    if (more.value && !failure.value && !loading.value) return load(true)
  }

  onReachBottom(nextPage)

  function reload() {
    if (state.value) return retry()
    if (!list.value) return load(false)
    if (more.value) return load(true)
  }

  function open(person) {
    if (opening || !current(context.value)) return
    const id = person?.id
    if (!positiveInt(id) || !rows.value.some(row => row.id === id)) return
    opening = true
    uni.navigateTo({
      url: '/pages/people/profile?id=' + id,
      fail() {
        opening = false
        notify('暂时无法打开，请重试')
      },
    })
  }

  return {
    rows,
    filters,
    selectedSkill,
    activeFilterIndex,
    countLabel,
    region,
    regions,
    sheet,
    location,
    status,
    more,
    loading,
    failure,
    selectSkill,
    openAreas,
    closeAreas,
    selectArea,
    nextPage,
    reload,
    open,
  }
}
