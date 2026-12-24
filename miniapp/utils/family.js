import { demoPasses, now } from '../mock/booking.js'
import { localTime } from './format.js'
// 同名才补充区分信息，仍按档案编号选人。
export function familyHint(person, family) {
  const namesakes = family.filter((p) => p.name === person.name)
  if (namesakes.length < 2) return person.relation || '未填关系'
  let matches = namesakes
  const parts = []
  for (const detail of [
    (p) => p.relation || '未填关系',
    (p) => p.birthday && p.birthday.slice(0, 4) + ' 年生',
    (p) => /^1\d{10}$/.test(p.phone) && '电话尾号 ' + p.phone.slice(-4),
  ]) {
    const value = detail(person)
    if (value) parts.push(value)
    matches = matches.filter((p) => (detail(p) || '') === (value || ''))
    if (matches.length === 1) return parts.join(' · ')
  }
  const index = namesakes.findIndex((p) => p.id === person.id)
  return [...parts, '同名档案 ' + (index + 1)].join(' · ')
}

export function familyError(list, form, confirmed = false) {
  if (!form.name.trim()) return '请填写姓名'
  if (!form.id && list.length >= 10) return '最多保存10份档案，请先管理已有档案'
  if (form.id && !list.some((p) => p.id === form.id)) return '档案已失效'
  if (!!form.emergency !== !!form.emergencyPhone) return '请补全紧急联系人和电话'
  if (!confirmed && form.relation === '本人' && list.some((p) => p.id !== form.id && p.relation === '本人'))
    return !form.id && list.some(p=>p.name===form.name.trim())?'同名并更换本人':'更换本人'
  if (!confirmed && !form.id && list.some((p) => p.name === form.name.trim())) return '重名'
  return ''
}

export function saveFamily(account, form, confirmed = false) {
  const error = familyError(account.family, form, confirmed)
  if (error) return { error }
  const id = form.id || 'p' + ++account.sequence
  if (form.relation === '本人') {
    for (const p of account.family) if (p.relation === '本人') p.relation = '家人'
  }
  const target = account.family.find((p) => p.id === id)
  if (!target) account.family.push({ id, documents: {} })
  Object.assign(target || account.family[account.family.length - 1], form, { name: form.name.trim(), id })
  return { id }
}

export function canRemove(account, id) {
  if (account.orders.some((o) => o.patientId === id && !['已完成', '已取消'].includes(o.status)))
    return '有关联的未完成订单，暂不可删除'
  if (account.passes.some((c) => c.patientId === id && c.count)) return '已绑定有效次卡，暂不可删除'
  return ''
}

export function setDocument(account, id, key, value) {
  const person = account.family.find((p) => p.id === id)
  if (!person || !['identity', 'medical'].includes(key)) return '档案已失效'
  const code = value.trim().replace(/x$/, 'X')
  if (code && key === 'identity' && account.family.some((p) => p.id !== id && p.documents.identity === code))
    return '该证件已用于本账号其他档案'
  if (person.documents[key] === code) return ''
  person.documents[key] = code
  for (const o of account.orders) {
    if (o.patientId !== id || ['已完成', '已取消'].includes(o.status)) continue
    if (o.grants) delete o.grants[key]
    if (o.status === '待服务' && o.requirements?.includes(key)) o.status = '待确认'
  }
  return ''
}

export function switchable(app, account) {
  if (!app?.bound || app.accountDisabled || app.deleted || app.status !== '已通过' || app.disabled)
    return false
  if (account && (account.closed || account.disabled || account.accountDisabled)) return false
  // 本地自主申请在首次切换时才加入排班表，已入表人员必须仍绑定本账号。
  return !account || (!app.week && app.user === undefined) || app.user === account.id
}
export function localAccount(id, orders = []) {
  return {
    id,
    nickname: id === 'demo' ? '小艾用户' : '体验用户',
    avatar: '',
    sequence: 1,
    family:
      id === 'demo' ? [{ id: 'p1', name: '小艾', relation: '本人', language: '普通话', documents: {} }] : [],
    saved: [],
    application: null,
    orders: orders.filter((o) => o.owner === id).map((o) => ({ ...o, patientId: 'p1' })),
    passes: id === 'demo' ? demoPasses() : [],
    points: 0,
    coupons: [],
    member: false,
  }
}

export function canApply(account, open, source) {
  if (!account?.id || account.closed || account.disabled || account.accountDisabled) return false
  const current = account.application
  // 新申请也要绑定进入时的空记录，不能在另一份申请出现后变成补交。
  if (source && (source.account !== account || source.owner !== account.id ||
    source.record !== current || source.id !== current?.id)) return false
  if (!current) return !!open
  return !!current.id && current.status === '已驳回' && !current.disabled && !current.deleted &&
    !current.accountDisabled && current.bound !== false &&
    (current.user === undefined ? !current.week : current.user === account.id)
}

export function submitApplication(account, data, open, at = now, source) {
  if (!canApply(account, open, source)) return '暂不接受新的申请'
  if (!data.name?.trim() || !data.region || !data.scope || !data.skill || !data.material || !data.agreed)
    return '请补全资料、证明并确认申请说明'
  if (!(Date.parse(data.expiry) >= Date.parse(localTime(at).slice(0,10)))) return '请核对证明有效期'
  account.application = {
    ...data,
    id: account.application?.id || 'R' + ++account.sequence,
    status: '审核中',
    bound: true,
    disabled: false,
  }
  return ''
}
