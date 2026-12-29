import { parseTimestamp, positiveInt, readAccountPage } from './account-page.js'

const safeInt = value => Number.isSafeInteger(value) && !Object.is(value, -0)

function validDeltas(kind, amount, balanceDelta, heldDelta) {
  if (kind === 'grant' || kind === 'manual_add') return balanceDelta === amount && heldDelta === 0
  if (kind === 'manual_sub' || kind === 'revoke' || kind === 'expire') return balanceDelta === -amount && heldDelta === 0
  if (kind === 'hold') return balanceDelta === 0 && heldDelta === amount
  if (kind === 'release') return balanceDelta === 0 && heldDelta === -amount
  if (kind === 'spend') return balanceDelta === -amount && heldDelta === -amount
  if (kind === 'return') return balanceDelta >= 0 && balanceDelta <= amount && heldDelta === 0
  return false
}

function project(row) {
  if (!positiveInt(row.amount) ||
      !safeInt(row.balance_delta) || !safeInt(row.held_delta) ||
      !validDeltas(row.kind, row.amount, row.balance_delta, row.held_delta) ||
      parseTimestamp(row.created_at) === null) return null

  return {
    id: row.id,
    kind: row.kind,
    amount: row.amount,
    balance_delta: row.balance_delta,
    held_delta: row.held_delta,
    created_at: row.created_at,
  }
}

export function readPointOperations(beforeId = null) {
  return readAccountPage('point_operations', '积分明细', beforeId, project)
}
