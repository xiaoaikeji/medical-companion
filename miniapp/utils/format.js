// 按北京时间展示。金额以分传入，整元省略小数。
export const minute = 60_000
export const day = 1440 * minute
export const chinaOffset = 480 * minute

export const localTime = (ms) =>
  ms ? new Date(ms + chinaOffset).toISOString().slice(0, 16).replace('T', ' ') : '时间待补'
export const money = (cents) => (cents / 100).toFixed(2).replace(/\.00$/, '')
export const formatTime = (ms) => localTime(ms).slice(5)
