import { contact } from '@/store/app-configuration.js'

export function openEnterpriseChat() {
  const config = contact.value
  if (!config.consult_corp_id || !config.consult_url) return false
  const fail = () => uni.showToast({ title: '微信客服暂时无法打开，请重试', icon: 'none' })
  if (typeof wx === 'undefined' || !wx.openCustomerServiceChat) fail()
  else wx.openCustomerServiceChat({ corpId: config.consult_corp_id, extInfo: { url: config.consult_url }, fail })
  return true
}
