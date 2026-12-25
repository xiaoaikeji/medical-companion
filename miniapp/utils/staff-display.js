// 金额来源是整数分。输入框仍使用无千分位的可编辑值。
export function staffMoney(cents, symbol = '¥', signed = false) {
  if (!Number.isSafeInteger(cents)) return '—'
  const digits = String(Math.abs(cents)).padStart(3, '0')
  const yuan = digits.slice(0, -2).replace(/\B(?=(\d{3})+(?!\d))/g, ',')
  const sign = cents < 0 ? '−' : signed && cents > 0 ? '+' : ''
  return sign + symbol + yuan + '.' + digits.slice(-2)
}

export function fundChange({ free, frozen }) {
  if (free === 0 && frozen < 0)
    return { amount: staffMoney(frozen), note: '从冻结款打款，可用余额不变' }
  const note = frozen > 0 ? '可用转冻结，尚未打款' : frozen < 0 ? '解冻退回可用余额' : '可用余额变动'
  return { amount: staffMoney(free, '¥', true), note }
}

export function invitationTime(until, now) {
  const seconds = Math.max(0, Math.ceil((until - now) / 1000))
  return {
    label: '剩余 ' + String(Math.floor(seconds / 60)).padStart(2, '0') + ':' + String(seconds % 60).padStart(2, '0'),
    urgent: seconds <= 300,
  }
}

export function taskLabel(row) {
  if (row.restricted) return '资格复核'
  if (row.warning) return row.warning.includes('取消') ? '取消待核实' : '排班复核'
  if (row.extra) return '加时确认'
  if (row.help) return '客服核实中'
  if (row.exit) return '退出' + row.exit
  return row.handover || row.title
}

// 工作台只接收 staffView 过滤过的行。跨日服务仍使用业务时间，邀请倒计时由 invitationTime 提供。
export function workOverview(today, todos, jobs, now) {
  const rank = row => row.status === '服务中' ? 0 : row.end > now ? 1 : 2
  const scheduled = [...today].sort((a, b) => rank(a) - rank(b) || a.start - b.start)
  const scheduledNos = new Set(today.map(row => row.no))
  const visible = new Set([...scheduledNos, ...todos.map(row => row.no)])
  const summary = ({ no, version, round, name, time, area, title }) => ({ no, version, round, name, time, area, title })
  return {
    today: scheduled.map(row => ({ ...summary(row), start: row.start })),
    tasks: todos.map(row => ({
      ...summary(row),
      scheduled: scheduledNos.has(row.no),
      action: row.deadline?.label || taskLabel(row),
      urgent: !!row.deadline?.urgent,
    })),
    recent: jobs.filter(row => !visible.has(row.no)).slice(0, 3).map(summary),
  }
}
