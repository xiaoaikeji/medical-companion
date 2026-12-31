// 服务目录的正常空结果可能只有标题。保留加载、翻页、异常和可操作的其他状态。
export function emptyDirectory({ cards, status, more }) {
  if (cards?.length || more) return false
  return !status || status.kind === 'empty' || (!status.kind && !status.action)
}
