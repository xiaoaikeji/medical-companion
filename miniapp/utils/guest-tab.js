import { signedIn } from '@/store/session.js'
import { canUseApp } from '@/utils/app-access.js'
import { watch } from 'vue'
import { customTabBar } from '@/store/appearance.js'
import { nativeTabs, userTabs } from '@/config/appearance.js'

let activeTab = ''
let publicEntry = ''
let loginTimer
let openingLogin = false

export function switchFromHomeCard(url) {
  publicEntry = url
  uni.switchTab({ url, fail: () => { publicEntry = '' } })
}

function syncNativeTabBar() {
  const pages = getCurrentPages()
  const current = '/' + pages[pages.length - 1]?.route
  if (![...nativeTabs, ...userTabs].some(tab => tab.url === current)) return
  // A rapid reLaunch may destroy this native tab before the bridge replies.
  const options = { animation: false, fail(error) {
    if (!error?.errMsg?.includes('not TabBar page')) console.warn('底栏状态更新失败')
  } }
  if (customTabBar.value) uni.hideTabBar(options)
  else uni.showTabBar(options)
}

watch(customTabBar, () => {
  const pages = getCurrentPages()
  const route = pages[pages.length - 1]?.route
  if ([...nativeTabs, ...userTabs].some(tab => tab.url === '/' + route)) syncNativeTabBar()
})

export function handleTabShow(url) {
  syncNativeTabBar()
  const changed = activeTab !== url
  const fromHomeCard = publicEntry === url
  activeTab = url
  publicEntry = ''
  // 从二级页返回也会触发 onShow，此时仍是原来的底栏页。
  // #ifdef PEIZHEN_PREVIEW
  return
  // #endif
  if (changed && !fromHomeCard && url !== '/pages/index/index') requestTabLogin(url)
}

export function requestTabLogin(url) {
  if (signedIn.value || openingLogin || publicEntry === url) return
  clearTimeout(loginTimer)
  loginTimer = setTimeout(async () => {
    if (!await canUseApp()) return
    const pages = getCurrentPages()
    if (signedIn.value || openingLogin || '/' + pages[pages.length - 1]?.route !== url) return
    openingLogin = true
    uni.navigateTo({ url: '/pages/ucenter/login', complete: () => { openingLogin = false } })
  }, 0)
}
