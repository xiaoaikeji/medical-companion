import { defineConfig, loadEnv } from 'vite'
import { initPreContext } from '@dcloudio/uni-cli-shared'
import { cpSync } from 'node:fs'
import { resolve } from 'node:path'
import uni from '@dcloudio/vite-plugin-uni'
import { apiTarget } from './config/api.js'

function isHttpsAddress(address) {
  try {
    const url = new URL(address)
    return url.protocol === 'https:' && !url.username && !url.password && !url.search && !url.hash
  } catch {
    return false
  }
}

export default defineConfig(() => {
  const release = process.env.NODE_ENV === 'production'
  const target = apiTarget(release)
  // 开发编译也可以连接正式后台，因此按接口目标读取对应的 .env 文件。
  const env = loadEnv(target, __dirname, 'VITE_PEIZHEN_API_ORIGIN')
  const origin = (env.VITE_PEIZHEN_API_ORIGIN || '').trim().replace(/\/+$/, '')
  if (target === 'production' && !isHttpsAddress(origin)) {
    throw new Error('请在 miniapp/.env.production.local 设置 VITE_PEIZHEN_API_ORIGIN 为本项目的 HTTPS 后台地址')
  }

  // Local business fixtures are independent of the WeChat identity and session transport.
  const preview = !release && target === 'development'
  initPreContext(process.env.UNI_PLATFORM, { ...JSON.parse(process.env.UNI_CUSTOM_CONTEXT || '{}'), PEIZHEN_PREVIEW: preview })
  return {
    plugins: [uni(), preview && {
      name: 'peizhen-preview-art',
      writeBundle({ dir }) {
        cpSync(resolve(__dirname, 'mock/art'), resolve(dir, 'static/care'), { recursive: true })
      },
    }],
    define: { __PEIZHEN_PREVIEW__: preview, 'process.env.VITE_PEIZHEN_API_ORIGIN': JSON.stringify(origin) },
  }
})
