// 服务目录的正常空结果可能只有标题。保留加载、翻页、异常和可操作的其他状态。
export function emptyDirectory({ cards, status, more }) {
  if (cards?.length || more) return false
  return !status || status.kind === 'empty' || (!status.kind && !status.action)
}

// 页面和列表使用同一个判断。首屏失败保留重试语义，翻页失败仍留在已有列表下方。
export function directoryPanelKind(directory) {
  if (!directory || directory.cards?.length || directory.more) return ''
  if (emptyDirectory(directory)) return 'empty'
  const status = directory.status
  if (status.target === 'areas') return ''
  return status.kind || 'error'
}
