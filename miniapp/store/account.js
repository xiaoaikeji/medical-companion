import { computed, ref } from 'vue'
import { active, user, lab, toast, cacheKey } from './local.js'
import { profile, demoMode, updateProfile, bindPhone } from './session.js'
import { bookingPolicy } from './app-configuration.js'

export const avatar = computed(() => (demoMode ? user.value?.avatar : profile.value?.avatar_url))
export const nickname = computed(() =>
  demoMode ? user.value?.nickname : profile.value?.nickname || profile.value?.display_name,
)
export const mobile = computed(() => (!demoMode && profile.value?.mobile) || '')
export const needsMobile = computed(
  () => (bookingPolicy.value.verify_mobile ?? lab.verifyMobile) && !mobile.value,
)
export const saving = ref(false)
export const binding = ref(false)

// Only nickname and the local saved file are remembered for offline test accounts.
export async function saveAccount(change) {
  if (saving.value || !active.value) return
  const epoch = lab.epoch
  const account = user.value
  saving.value = true
  let saved
  try {
    if (!demoMode) await updateProfile(change)
    else {
      if (change.avatarPath) {
        const file = await new Promise((resolve, reject) => {
          uni.getFileSystemManager().saveFile({
            tempFilePath: change.avatarPath,
            success: resolve,
            fail: reject,
          })
        })
        saved = file.savedFilePath
        if (!saved) throw new Error('头像未保存，请重试')
      }
      if (epoch !== lab.epoch) return
      const data = { nickname: change.nickname || account.nickname, avatar: saved || account.avatar }
      uni.setStorageSync(cacheKey(account.id), data)
      const old = account.avatar
      Object.assign(account, data)
      if (saved && old && old !== saved) uni.getFileSystemManager().removeSavedFile({ filePath: old, fail() {} })
      saved = null
    }
    if (epoch === lab.epoch) toast(demoMode ? '资料已保存在本机' : '资料已更新')
  } catch (e) {
    if (epoch === lab.epoch) toast(e.message || '未能保存，原资料已保留')
  } finally {
    if (saved) uni.getFileSystemManager().removeSavedFile({ filePath: saved, fail() {} })
    saving.value = false
  }
}
export function chooseAvatar(avatarPath) {
  if (avatarPath) return saveAccount({ avatarPath })
}
export async function verifyPhone(detail) {
  if (!active.value || binding.value) return
  const epoch = lab.epoch
  binding.value = true
  try {
    await bindPhone(detail)
    if (epoch === lab.epoch) toast('手机号已验证，请核对资料')
  } catch (e) {
    if (epoch === lab.epoch) toast(e.message || '验证失败，已保留原资料')
  } finally {
    binding.value = false
  }
}
