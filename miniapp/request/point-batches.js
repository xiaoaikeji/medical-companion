import { nonNegativeInt, parseTimestamp, positiveInt, readAccountPage } from './account-page.js'

const KINDS = new Set(['grant', 'manual_add', 'return'])

function project(row) {
  if (!KINDS.has(row.kind) || !nonNegativeInt(row.available) || !nonNegativeInt(row.held) ||
      !positiveInt(row.available + row.held)) return null

  const createdMs = parseTimestamp(row.created_at)
  if (createdMs === null) return null

  if (row.expires_at !== null) {
    const expiresMs = parseTimestamp(row.expires_at)
    if (expiresMs === null || expiresMs < createdMs) return null
  }

  return {
    id: row.id,
    kind: row.kind,
    available: row.available,
    held: row.held,
    created_at: row.created_at,
    expires_at: row.expires_at,
  }
}

// 到期后的冻结项仍可能待确认，按服务端返回的可用和冻结数展示。
export function readPointBatches(beforeId = null) {
  return readAccountPage('point_batches', '积分批次', beforeId, project)
}
