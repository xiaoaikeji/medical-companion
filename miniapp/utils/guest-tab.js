import { signedIn } from '@/store/session.js'
import { canUseApp } from '@/utils/app-access.js'
import { watch } from 'vue'
import { customTabBar } from '@/store/appearance.js'
import { nativeTabs } from '@/config/appearance.js'

let activeTab = ''
let publicEntry = ''
let loginTimer
let openingLogin = false

export function switchFromHomeCard(url) {
  publicEntry = url
  uni.switchTab({ url, fail: () => { publicEntry = '' } })
}

function syncNativeTabBar() {
  if (customTabBar.value) uni.hideTabBar({ animation: false })
  else uni.showTabBar({ animation: false })
}

watch(customTabBar, () => {
  const pages = getCurrentPages()
  const route = pages[pages.length - 1]?.route
  if (nativeTabs.some(tab => tab.url === '/' + route)) syncNativeTabBar()
})

export function handleTabShow(url) {
  syncNativeTabBar()
  const changed = activeTab !== url
  const fromHomeCard = publicEntry === url
  activeTab = url
  publicEntry = ''
  // 从二级页返回也会触发 onShow，此时仍是原来的底栏页。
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
