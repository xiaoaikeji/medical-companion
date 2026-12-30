import { runInNewContext } from 'node:vm'
import { readFileSync } from 'node:fs'
import { accountRuntime, ok } from './account-runtime.mjs'
import * as format from '../utils/format.js'

export const buyer = { role: 'user', role_version: 'a'.repeat(64), can_enter: true, status: 1 }
export const list = (items = [], next_before_id = null) => ok({ items, next_before_id })

export function source(file, preview = false) {
  const contents = readFileSync(new URL('../' + file, import.meta.url), 'utf8')
  const remove = preview ? 'ifndef' : 'ifdef'
  return contents.replace(new RegExp('^[ \\t]*(?://|<!--) #' + remove +
    ' PEIZHEN_PREVIEW[\\s\\S]*?^[ \\t]*(?://|<!--) #endif.*$', 'gm'), '')
}

function evaluate(file, context, names) {
  const code = source(file).split('</script>')[0].replace('<script setup>', '')
    .replace(/^import .*$/gm, '').replace(/^export /gm, '')
  return runInNewContext(code + '\n;({' + names + '})', { ...context }, { filename: file })
}

// 用同一份会话驱动页面和各请求，保留真实字段投影、身份校验、分页与请求头。
export function benefitPage(query, replies, appearance = 'A', role = buyer) {
  const session = accountRuntime('membership', 'readMembership', [ok(role), ...replies])
  session.profile.value = { user_no: 'a', display_name: '虚构用户', avatar_url: '', phone: '隐藏资料' }
  const changes = [], hooks = {}, navigation = []
  const ref = value => ({ value })
  const context = {
    ...session, ...format, ref, shallowRef: ref, computed: get => ({ get value() { return get() } }),
    watch: (source, handler) => changes.push({ source, handler }),
    secondAppearance: ref(appearance === 'B'), thirdAppearance: ref(appearance === 'C'),
    onShow: fn => { hooks.show = fn }, onLoad: fn => { hooks.load = fn },
    onHide: fn => { hooks.hide = fn }, onUnload: fn => { hooks.unload = fn },
    checkAppAccess: async () => {},
    uni: { navigateTo: options => navigation.push(options), showToast() {} },
  }
  for (const [name, methods] of Object.entries({
    'account-page': 'readAccountPage,readAccountItem,positiveInt,nonNegativeInt,parseTimestamp,nonEmptyText',
    'areas': 'readServiceAreas', 'membership-purchases': 'readMembershipPurchases',
    'benefit-scopes': 'readMembershipBenefits,readCouponScope', points: 'readPoints',
    'point-batches': 'readPointBatches', 'point-operations': 'readPointOperations',
    coupons: 'readCoupons,claimCoupon', 'coupon-offers': 'readCouponOffers',
  })) Object.assign(context, evaluate('request/' + name + '.js', context, methods))
  Object.assign(context, evaluate('pages/benefits/display.js', context, 'membershipView,purchaseView,operationView,batchView,dueSoon,couponView'))
  Object.assign(context, evaluate('pages/benefits/live.js', context, 'useBenefits'))
  const page = evaluate('pages/benefits/index.vue', context,
    'tab, records, valid, status, failed, reload, account, member, area, pages, more, openHistory, openPurchase, fees, points, movements, lots,' +
    'frozen, choice, selectFilter, expandedId, expand, countText, couponBlocks, scopeText,' +
    'claiming, claimNotice, collect, retryResult, needsReview')
  hooks.load(query)
  return { ...session, ...page, ...hooks, navigation,
    changed(field) {
      for (const { source, handler } of changes) if (field === source || (!field && Array.isArray(source))) handler()
    },
    paths: () => session.calls.map(c => c.url.split('/testA/')[1]),
  }
}
