// Address selection supplies a place only. Never import the address book phone or addressee.
export function homeAddress(address, regions) {
  const city = address?.cityName?.trim().replace(/市$/, '')
  const region = regions.find((name) => name.replace(/市$/, '') === city)
  if (!region) throw new Error('所选城市暂未开通，请重选或手填')
  if (!address.detailInfo?.trim()) throw new Error('地址不完整，请手动补充')
  return { region, detail: [address.countyName, address.detailInfo].filter(Boolean).join(' ') }
}

export async function requestReminder(api, template) {
  if (!template?.trim()) return '预约提醒模板尚未配置，可从原单查看进度'
  try {
    const result = await api.requestSubscribeMessage({ tmplIds: [template] })
    return result[template] === 'accept' ? '微信已授权，提醒投递尚未接入' : '未订阅，可从原单查看进度'
  } catch {
    return '未能订阅，可稍后重试或从原单查看进度'
  }
}

export async function selectPhoto(cameraOnly = false) {
  try {
    const result = await uni.chooseMedia({
      count: 1,
      mediaType: ['image'],
      sourceType: cameraOnly ? ['camera'] : ['album', 'camera'],
    })
    return result.tempFiles[0].tempFilePath
  } catch (error) {
    if (!/cancel/i.test(error?.errMsg || '')) uni.showToast({ title: '未能读取照片，请重试', icon: 'none' })
    return ''
  }
}
