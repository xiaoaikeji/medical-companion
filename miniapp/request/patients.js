import { isSessionAppCurrent, profile, requestForUser, signedIn } from '../store/session.js'
import { configurationStatus } from '../store/app-configuration.js'

function checkContext() {
  if (!isSessionAppCurrent()) throw new Error('应用已切换，请重新打开小程序')
  if (configurationStatus.value !== 'ready') throw new Error('应用状态已变化，请重新加载')
  if (!signedIn.value) throw new Error('请先登录')
}

function invalid() {
  throw new Error('家庭档案信息未获确认，请重新加载')
}

// 不接收账号或档案筛选条件，不做游客回退，也不在本地保存档案。
export async function readPatients() {
  return (await readPatientDirectory()).items
}

export async function readPatientDirectory() {
  checkContext()
  const owner = profile.value?.user_no
  const data = await requestForUser('patients', { expectedStatus: 200 })
  checkContext()
  if (owner && owner !== profile.value?.user_no) throw new Error('账号已切换，请重新读取家庭档案')
  if (!Array.isArray(data?.items)) invalid()
  // 旧响应仍可读；缺少当前上限或尚未核实资料归属时不开放新增。
  const limit = data.patient_limit ?? null
  if (limit !== null && !(Number.isSafeInteger(limit) && limit > 0)) invalid()
  const ids = new Set()
  const items = data.items.map(row => {
    if (!Number.isSafeInteger(row?.id) || row.id <= 0 || ids.has(row.id) ||
        !Number.isSafeInteger(row.version) || row.version < 0 ||
        typeof row.name !== 'string' || !row.name.trim() ||
        !(row.relationship === null || typeof row.relationship === 'string') ||
        !(row.year === null || Number.isSafeInteger(row.year)) ||
        !(row.phone_tail === null || (typeof row.phone_tail === 'string' && /^\d{4}$/.test(row.phone_tail)))) invalid()
    ids.add(row.id)
    return { id: row.id, version: row.version, name: row.name, relation: row.relationship,
      year: row.year, phoneTail: row.phone_tail }
  })
  return { items, limit, owner: owner || null }
}

function patientForm(form) {
  if (form.id != null) throw new Error('请从新增档案入口重新填写')
  const name = form.name?.trim()
  if (!name) throw new Error('请填写姓名')
  const patient = { name }
  if (form.relation?.trim()) patient.relationship = form.relation.trim()
  if (form.birthday) patient.birthday = form.birthday
  if (form.phone?.trim()) patient.phone = form.phone.trim()
  const details = {}
  if (form.language?.trim()) details.languages = [form.language.trim()]
  if (form.mobility?.trim()) details.mobility = form.mobility.trim()
  if (form.needs?.trim()) details.care_needs = [form.needs.trim()]
  const contact = form.emergency?.trim(), phone = form.emergencyPhone?.trim()
  if (!!contact !== !!phone) throw new Error('请补全紧急联系人和电话')
  if (contact) details.emergency_contact = { name: contact, phone }
  if (Object.keys(details).length) patient.profile = details
  return patient
}

function confirmedSelf(directory, relationship, pair, targetId) {
  const old = directory.items.find(row => row.relation === '本人' && row.id !== targetId)
  if (relationship !== '本人' || !old || !Array.isArray(pair) ||
      pair.length !== 2 || old.id !== pair[0] || old.version !== pair[1]) {
    throw new Error('请重新确认原本人档案')
  }
  return [old.id, old.version]
}

const saving = new WeakSet()

// 仅传用户本次明确确认的同名编号和原本人版本。成功后用新名单复核，不能靠姓名猜新增对象。
export async function createPatient(directory, form, { sameName, replaceSelf } = {}) {
  checkContext()
  const owner = directory?.owner
  if (!owner || owner !== profile.value?.user_no || !directory.limit) throw new Error('请重新读取家庭档案')
  if (directory.items.length >= directory.limit) throw new Error('已达家庭档案上限，请先管理已有档案')
  if (saving.has(directory)) throw new Error('正在保存档案')
  const data = { patient_form: patientForm(form) }
  if (sameName) {
    const ids = directory.items.filter(row => row.name === data.patient_form.name).map(row => row.id)
    if (!ids.length || !Array.isArray(sameName) || ids.length !== sameName.length ||
        ids.some((id, index) => id !== sameName[index])) throw new Error('请重新确认同名档案')
    data.same_name = ids
  }
  if (replaceSelf) data.replace_self = confirmedSelf(directory, data.patient_form.relationship, replaceSelf)
  saving.add(directory)
  try {
    const result = await requestForUser('patients', { method: 'POST', data, expectedStatus: 201 })
    checkContext()
    if (owner !== profile.value?.user_no) throw new Error('账号已切换，请重新读取家庭档案')
    if (!Number.isSafeInteger(result?.id) || result.id <= 0 || !Number.isSafeInteger(result.version) || result.version < 0) invalid()
    return { id: result.id, version: result.version }
  } finally {
    saving.delete(directory)
  }
}

function currentRow(directory, id) {
  checkContext()
  if (!directory?.owner || directory.owner !== profile.value?.user_no || !Array.isArray(directory.items) ||
      !Number.isSafeInteger(id) || id <= 0) invalid()
  const row = directory.items.find(p => p.id === id)
  if (!row || !Number.isSafeInteger(row.version) || row.version < 0) invalid()
  return row
}

function checkVersion(row, version) {
  if (row.version !== version) {
    const error = new Error('档案已变化，请重新读取名单')
    error.code = 'patient_changed'
    throw error
  }
}

function textArray(list) {
  if (list === undefined) return []
  if (!Array.isArray(list) || !list.every(value => typeof value === 'string')) invalid()
  return [...list]
}

function tail(value) {
  if (value !== null && !(typeof value === 'string' && /^\d{4}$/.test(value))) invalid()
  return value
}

// 仅从已核账号的名单进入。详情对象不包含可直接回填或误提交的电话。
export async function readPatientDetails(directory, id) {
  currentRow(directory, id)
  const data = await requestForUser('patients/' + id, { expectedStatus: 200 })
  const row = currentRow(directory, id)
  if (data?.id !== id) invalid()
  checkVersion(row, data.version)
  const info = data.profile
  const contact = info?.emergency_contact
  if (data.name !== row.name || data.relationship !== row.relation ||
      !(data.birthday === null || typeof data.birthday === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(data.birthday)) ||
      typeof data.has_phone !== 'boolean' || (!data.has_phone && data.phone_tail !== null) ||
      !info || typeof info !== 'object' || Array.isArray(info) ||
      (info.mobility !== undefined && typeof info.mobility !== 'string') ||
      (contact !== undefined && (typeof contact?.name !== 'string' || !contact.name.trim()))) invalid()
  return {
    id, version: row.version, owner: directory.owner, name: row.name, relation: row.relation,
    birthday: data.birthday, hasPhone: data.has_phone, phoneTail: tail(data.phone_tail),
    languages: textArray(info.languages), mobility: info.mobility ?? null, needs: textArray(info.care_needs),
    emergency: contact ? { name: contact.name, phoneTail: tail(contact.phone_tail) } : null,
  }
}

function changedText(value) {
  if (typeof value !== 'string' || !value.trim()) throw new Error('请核对修改内容')
  return value.trim()
}

// 只提交用户改动的字段，null 明确清除。多选原值按数组保留，不拆分或猜测分隔符。
function patientChanges(detail, changes) {
  if (!changes || !Object.keys(changes).length) throw new Error('请先修改档案')
  const patient = {}, info = {}
  for (const [key, value] of Object.entries(changes)) {
    if (key === 'name') patient.name = changedText(value)
    else if (['relation', 'birthday', 'phone'].includes(key)) {
      patient[key === 'relation' ? 'relationship' : key] = value === null ? null : changedText(value)
    } else if (key === 'languages' || key === 'needs') {
      if (value !== null && !Array.isArray(value)) invalid()
      info[key === 'needs' ? 'care_needs' : key] = value === null ? null : value.map(changedText)
    } else if (key === 'mobility') info.mobility = value === null ? null : changedText(value)
    else if (key === 'emergency') {
      if (value === null) {
        info.emergency_contact = null
        continue
      }
      if (!value || typeof value !== 'object' || !Object.keys(value).length ||
          Object.keys(value).some(field => !['name', 'phone'].includes(field))) invalid()
      if (!detail.emergency && (!value.name || !value.phone)) throw new Error('请补全紧急联系人和电话')
      info.emergency_contact = {}
      for (const [field, text] of Object.entries(value)) info.emergency_contact[field] = changedText(text)
    } else invalid()
  }
  if (Object.keys(info).length) patient.profile = info
  return patient
}

export async function updatePatient(directory, detail, changes, { replaceSelf } = {}) {
  const id = detail?.id
  const row = currentRow(directory, id)
  if (directory.owner !== detail.owner) invalid()
  checkVersion(row, detail.version)
  if (row.name !== detail.name || row.relation !== detail.relation) invalid()
  if (saving.has(directory)) throw new Error('正在保存档案')
  const data = { version: row.version, patient_form: patientChanges(detail, changes) }
  if (replaceSelf) data.replace_self = confirmedSelf(directory, data.patient_form.relationship, replaceSelf, id)
  saving.add(directory)
  try {
    const result = await requestForUser('patients/' + id, { method: 'PATCH', data, expectedStatus: 200 })
    currentRow(directory, id)
    if (result?.id !== id || !Number.isSafeInteger(result.version) || result.version < data.version) invalid()
    return { id, version: result.version }
  } finally {
    saving.delete(directory)
  }
}
