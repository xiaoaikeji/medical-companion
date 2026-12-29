import { nonEmptyText, nonNegativeInt, parseTimestamp, positiveInt, readAccountPage } from './account-page.js'

const STATUSES = new Set(['inactive', 'active', 'held', 'gifting', 'expired', 'exhausted', 'refunded'])

function project(row) {
  if (!nonEmptyText(row.name) || !STATUSES.has(row.status) ||
      !Array.isArray(row.groups) || row.groups.length === 0) return null
  for (const time of [row.activate_by, row.activated_at, row.expires_at]) {
    if (time !== null && parseTimestamp(time) === null) return null
  }
  if (row.activated_at && row.expires_at && row.activated_at > row.expires_at) return null

  const groups = []
  for (const group of row.groups) {
    if (!group || typeof group !== 'object' || Array.isArray(group) ||
        !nonEmptyText(group.title) || !positiveInt(group.units) ||
        !nonNegativeInt(group.remaining) || group.remaining > group.units) return null
    groups.push({ title: group.title, units: group.units, remaining: group.remaining })
  }

  return {
    id: row.id,
    name: row.name,
    status: row.status,
    activate_by: row.activate_by,
    activated_at: row.activated_at,
    expires_at: row.expires_at,
    groups,
  }
}

export function readPassCards(beforeId = null) {
  return readAccountPage('pass_cards', '套餐卡信息', beforeId, project)
}
