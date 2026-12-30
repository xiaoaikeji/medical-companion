export const feedbackUrl = '/pages/ucenter/feedback'

const destinations = [
  { icon: 'home', label: '首页', url: '/pages/index/index', link_type: 'tab' },
  { icon: 'profile', label: '我的', url: '/pages/ucenter/index', link_type: 'tab' },
  { icon: 'feedback', label: '意见反馈', url: feedbackUrl, link_type: 'page' },
  // #ifndef PEIZHEN_PREVIEW
  // 正式版的服务、订单是普通页面，仅在应用配置下发时进入底栏。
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
  return { appearance, tab_bar: tabs.length ? tabs : nativeTabs }
}

export function needsCustomTabBar({ appearance, tab_bar }) {
  return appearance !== 'A' || tab_bar.length !== nativeTabs.length ||
    tab_bar.some((tab, index) => tab.icon !== nativeTabs[index].icon || tab.label !== nativeTabs[index].label)
}
