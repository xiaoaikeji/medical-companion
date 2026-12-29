import { readAccountItem, postAppointmentAction, nonEmptyText, nonNegativeInt } from './account-page.js'

const ORDER_NUMBER = /^[0-9]{12}$/
const PHONE_TAIL = /^[0-9]{4}$/
const PHONE_PATTERN = /^\+?\d[\d ()-]*\d$/
const CONTROL_CHAR = /[\u0000-\u001F\u007F-\u009F]/
const LONG_DIGITS = /\d(?:[\s-]*\d){6}/
const ID_NUMBER = /(?:^|[^A-Za-z0-9])[A-Za-z]{1,2}\d{6}(?:\([0-9Aa]\)|[0-9Aa])(?=$|[^A-Za-z0-9])/
const CONTACT_KEYS = ['number', 'version', 'name', 'phone_tail', 'remark']

const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasOwn = (record, key) => Object.prototype.hasOwnProperty.call(record, key)

function validateContactInput(contact) {
  if (!isRecord(contact)) throw new Error('联系人参数无效')
  const keys = Object.keys(contact)
  if (keys.length === 0) throw new Error('请至少填写一项联系信息')
  for (let i = 0; i < keys.length; i += 1) {
    if (keys[i] !== 'name' && keys[i] !== 'phone') throw new Error('联系人参数无效')
  }

  const out = {}
  if (hasOwn(contact, 'name')) {
    if (typeof contact.name !== 'string' || CONTROL_CHAR.test(contact.name)) throw new Error('联系人姓名无效')
    const name = contact.name.trim()
    if (name.length === 0 || Array.from(name).length > 100) throw new Error('联系人姓名无效')
    out.name = name
  }
  if (hasOwn(contact, 'phone')) {
    if (typeof contact.phone !== 'string' || CONTROL_CHAR.test(contact.phone)) throw new Error('联系电话无效')
    const phone = contact.phone.trim()
    const digits = phone.replace(/\D/g, '').length
    if (phone.length > 30 || !PHONE_PATTERN.test(phone) || digits < 5 || digits > 15) {
      throw new Error('联系电话无效')
    }
    out.phone = phone
  }
  return out
}

function validateRemarkInput(value) {
  if (typeof value !== 'string' || CONTROL_CHAR.test(value)) throw new Error('预约备注无效')
  const remark = value.trim()
  if (Array.from(remark).length > 300 || LONG_DIGITS.test(remark) || ID_NUMBER.test(remark)) {
    throw new Error('预约备注不符合要求')
  }
  return remark
}

function validateChanges(changes) {
  if (!isRecord(changes)) throw new Error('修改参数无效')
  const keys = Object.keys(changes)
  if (keys.length === 0) throw new Error('请至少修改一项信息')
  for (let i = 0; i < keys.length; i += 1) {
    if (keys[i] !== 'contact' && keys[i] !== 'remark') throw new Error('修改参数无效')
  }

  const data = {}
  if (hasOwn(changes, 'contact')) data.contact = validateContactInput(changes.contact)
  if (hasOwn(changes, 'remark')) data.remark = validateRemarkInput(changes.remark)
  return data
}

function projectContact(row, expectedNumber, expectedVersion) {
  if (!isRecord(row)) return null
  for (let i = 0; i < CONTACT_KEYS.length; i += 1) {
    if (!hasOwn(row, CONTACT_KEYS[i])) return null
  }
  if (row.number !== expectedNumber) return null
  if (expectedVersion === null) {
    if (!nonNegativeInt(row.version)) return null
  } else if (!nonNegativeInt(expectedVersion) || row.version !== expectedVersion) {
    return null
  }
  if (typeof row.name !== 'string' || CONTROL_CHAR.test(row.name) || !nonEmptyText(row.name)) return null
  if (Array.from(row.name.trim()).length > 100) return null
  if (typeof row.phone_tail !== 'string' || !PHONE_TAIL.test(row.phone_tail)) return null
  if (typeof row.remark !== 'string' || CONTROL_CHAR.test(row.remark) || Array.from(row.remark).length > 300) {
    return null
  }

  return {
    number: row.number,
    version: row.version,
    name: row.name,
    phone_tail: row.phone_tail,
    remark: row.remark,
  }
}

export async function readAppointmentContact(number) {
  if (arguments.length !== 1 || typeof number !== 'string' || !ORDER_NUMBER.test(number)) {
    throw new Error('预约编号无效')
  }
  return readAccountItem('appointments/' + number + '/contact', '本单联系信息', row => projectContact(row, number, null))
}

export async function updateAppointmentContact(target, changes) {
  if (arguments.length !== 2) throw new Error('修改参数无效')
  const data = validateChanges(changes)
  if (!isRecord(target) || Object.keys(target).length !== 3 ||
      !['owner', 'number', 'version'].every(key => hasOwn(target, key)) ||
      target.version === Number.MAX_SAFE_INTEGER) throw new Error('预约版本无效')
  const number = target.number
  return postAppointmentAction(target, 'contact', data, (row, version) => {
    const result = projectContact(row, number, version + 1)
    if (!result || (data.contact?.name && result.name !== data.contact.name) ||
        (data.contact?.phone && result.phone_tail !== data.contact.phone.replace(/\D/g, '').slice(-4)) ||
        (hasOwn(data, 'remark') && result.remark !== data.remark)) return null
    return result
  })
}
