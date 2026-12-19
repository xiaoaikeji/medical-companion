import { computed, ref, reactive } from 'vue'
import { onLoad, onShow } from '@dcloudio/uni-app'
import {mine} from '../utils/benefits.js'
import { privatePage, user, go, synchronizeOrders } from './local.js'
import { updateStatus } from '../utils/settlement.js'
import { confirmCompletion } from '../utils/fulfillment.js'
import { orderCard } from '../utils/orders.js'

export function currentOrder(purchases=false) {
  const valid = privatePage()
  const no = ref('')
  const order = computed(
    () => valid.value && (purchases?[...user.value.orders,...mine(user.value)]:user.value.orders).find((o) => o.owner === user.value.id && o.no === no.value)
  )
  const card = computed(() => order.value && orderCard(order.value))
  onLoad((q) => {
    no.value = q.no
  })
  onShow(() => {
    synchronizeOrders()
    if (order.value) {
      updateStatus(user.value, order.value)
      if (order.value.completeAt && Date.now() >= order.value.completeAt) confirmCompletion(order.value)
    }
  })
  function open(page, replace = false) {
    if (order.value) go(page, { no: no.value }, replace)
  }
  return { order, card, open }
}

export const place = reactive({ key: '', result: null })
