import { computed, ref, watch } from 'vue'
import { owner, user, lab, consume } from './local.js'
import { filters, ownOrders } from '@/utils/orders.js'
import { latestRequest } from '@/utils/catalog.js'
import { previewRequest } from '@/mock/request.js'

export { owner }
export const filter = ref('全部')
export const orderState = ref('idle')
// 只有外部指定分类才重新定位；详情返回沿用原列表和滚动位置。
export const orderEntry = ref(0)
const rows = computed(() => owner.value ? user.value.orders : [])
const latest = latestRequest()
export const visibleOrders = computed(() => ownOrders(rows.value, owner.value, filter.value))
export const orderCount = computed(() => ownOrders(rows.value, owner.value).length)
export const shortcuts = computed(() => filters.slice(1,5).map((name,i) => ({
  name, icon: ['orderPay','orderDate','orderClock','orderDone'][i], count: ownOrders(rows.value, owner.value, name).length,
})))

watch([owner, () => lab.epoch], () => {
  orderEntry.value++
  filter.value = '全部'
  orderState.value = 'idle'
}, { flush: 'sync' })

export async function fetchOrders(mode) {
  const epoch = lab.epoch
  const user = owner.value
  if (!user) return
  if (consume('列表失败')) mode = '加载失败'
  orderState.value = 'loading'
  await latest(() => previewRequest(mode), () => {
    if (user !== owner.value || epoch !== lab.epoch) return
    orderState.value = 'ready'
  }, () => {
    if (user === owner.value && epoch === lab.epoch) orderState.value = 'error'
  })
}

export function openOrders(name) {
  if (!owner.value || !filters.includes(name)) return
  orderEntry.value++
  filter.value = name
  uni.switchTab({ url: '/pages/orders/index' })
}
