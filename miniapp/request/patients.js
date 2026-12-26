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
  if (replaceSelf) {
    const old = directory.items.find(row => row.relation === '本人')
    if (data.patient_form.relationship !== '本人' || !old || !Array.isArray(replaceSelf) ||
        replaceSelf.length !== 2 || old.id !== replaceSelf[0] || old.version !== replaceSelf[1]) {
      throw new Error('请重新确认原本人档案')
    }
    data.replace_self = [old.id, old.version]
  }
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
