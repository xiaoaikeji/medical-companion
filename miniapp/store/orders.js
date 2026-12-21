import { computed, ref, watch } from 'vue'
import { owner, user, lab } from './local.js'
import { filters, ownOrders } from '@/utils/orders.js'
import { latestRequest } from '@/utils/catalog.js'
import { previewRequest } from '@/request/catalog.js'

export { owner }
export const filter = ref('全部')
export const orderState = ref('idle')
const rows = computed(() => owner.value ? user.value.orders : [])
const latest = latestRequest()
export const visibleOrders = computed(() => ownOrders(rows.value, owner.value, filter.value))
export const shortcuts = computed(() => filters.slice(1,5).map((name,i) => ({
  name, icon: ['orderPay','orderDate','orderClock','orderDone'][i], count: ownOrders(rows.value, owner.value, name).length,
})))

watch(owner, () => {
  filter.value = '全部'
  orderState.value = 'idle'
}, { flush: 'sync' })

export async function fetchOrders(mode) {
  const epoch = lab.epoch
  const user = owner.value
  if (!user) return
  orderState.value = 'loading'
  await latest(async () => {
    await previewRequest(mode)

  }, () => {
    if (user !== owner.value || epoch !== lab.epoch) return
    orderState.value = 'ready'
  }, () => {
    if (user === owner.value && epoch === lab.epoch) orderState.value = 'error'
  })
}

export function openOrders(name) {
  filter.value = name
  uni.switchTab({ url: '/pages/orders/index' })
}
