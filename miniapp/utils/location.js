import { configurationStatus, organizationProfile } from '@/store/app-configuration.js'
import { canUseApp } from '@/utils/app-access.js'

export function locationPoint({ address_longitude: longitude, address_latitude: latitude }) {
  if (!Number.isFinite(longitude) || Math.abs(longitude) > 180 ||
      !Number.isFinite(latitude) || Math.abs(latitude) > 90 || (latitude === 0 && longitude === 0)) return null
  return { longitude, latitude }
}

export async function openLocation(visible = () => true) {
  if (!await canUseApp() || !visible()) return
  const destination = organizationProfile.value
  const point = configurationStatus.value === 'ready' && locationPoint(destination)
  const unavailable = () => uni.showToast({ title: '地图导航暂不可用，请重试', icon: 'none' })
  if (!point) return unavailable()

  uni.openLocation({
    ...point,
    name: destination.company_name || '目的地',
    address: destination.address || '',
    scale: 18,
    fail: unavailable,
  })
}
