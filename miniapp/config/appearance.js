// #ifndef PEIZHEN_PREVIEW
export const peopleUrl = '/pages/people/index'
const staffKeys = ['work', 'invitations', 'appointments', 'mine']

// The API controls navigation only. The workspace keeps its complete action set.
function staffNavigation(input) {
  if (!Array.isArray(input) || input.length > staffKeys.length) return null
  const seen = new Set()
  const tabs = []
  for (const row of input) {
    if (!staffKeys.includes(row?.key) || seen.has(row.key) || typeof row.label !== 'string') return null
    const label = row.label.trim()
    if (!label || Array.from(label).length > 12) return null
    seen.add(row.key)
    tabs.push({ key: row.key, label })
  }
  return seen.has('work') && seen.has('mine') ? tabs : null
}
// #endif

const destinations = [
  { icon: 'home', label: '首页', url: '/pages/index/index', link_type: 'tab' },
  { icon: 'profile', label: '我的', url: '/pages/ucenter/index', link_type: 'tab' },
  // #ifndef PEIZHEN_PREVIEW
  { icon: 'people', label: '陪诊师', url: peopleUrl, link_type: 'page' },
  { icon: 'service', label: '服务', url: '/pages/service/index', link_type: 'page' },
  { icon: 'order', label: '订单', url: '/pages/orders/index', link_type: 'page' },
  // #endif
]
export const nativeTabs = destinations.filter(item => item.link_type === 'tab')

export const userTabs = [
  nativeTabs[0],
  // #ifdef PEIZHEN_PREVIEW
  { icon: 'service', label: '服务', url: '/pages/service/index', link_type: 'tab' },
  { icon: 'order', label: '订单', url: '/pages/orders/index', link_type: 'tab' },
  // #endif
  nativeTabs[1],
]

export function normalizePresentation(config, preview = false) {
  const appearance = ['B', 'C'].includes(config?.appearance) ? config.appearance : 'A'
  // #ifdef PEIZHEN_PREVIEW
  if (preview) return { appearance, tab_bar: userTabs }
  // #endif
  const tabs = []
  if (Array.isArray(config?.tab_bar)) {
    for (const item of config.tab_bar) {
      const target = destinations.find(tab => tab.icon === item?.icon)
      if (!target || target.url !== item.url || target.link_type !== item.link_type || tabs.some(tab => tab.icon === target.icon)) continue
      const label = typeof item.label === 'string' && item.label.trim() || target.label
      tabs.push({ ...target, label })
    }
  }
  const result = { appearance, tab_bar: tabs.length ? tabs : nativeTabs }
  // #ifndef PEIZHEN_PREVIEW
  const staff = staffNavigation(config?.staff_tab_bar)
  if (staff) result.staff_tab_bar = staff
  // #endif
  return result
}

export function needsCustomTabBar({ appearance, tab_bar }) {
  return appearance !== 'A' || tab_bar.length !== nativeTabs.length ||
    tab_bar.some((tab, index) => tab.icon !== nativeTabs[index].icon || tab.label !== nativeTabs[index].label)
}
