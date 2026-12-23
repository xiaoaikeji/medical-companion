export async function previewRequest(scene) {
  await new Promise(resolve => setTimeout(resolve, scene === '慢响应' ? 1600 : 130))
  if (scene === '加载失败') throw new Error('加载失败')
}
