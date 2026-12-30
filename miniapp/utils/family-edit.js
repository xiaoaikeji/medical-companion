// 详情只有电话尾号。号码输入始终从空白开始，只有单独选择清空才删除原值。
export function fillPatientForm(form, extra, detail) {
  Object.assign(form, {
    name: detail.name, relation: detail.relation || '', birthday: detail.birthday || '',
    language: detail.languages[0] || '', mobility: detail.mobility || '', needs: detail.needs[0] || '',
    emergency: detail.emergency?.name || '', phone: '', emergencyPhone: '',
  })
  Object.assign(extra, {
    languages: detail.languages.slice(1), needs: detail.needs.slice(1),
    clearPhone: false, clearEmergency: false,
  })
}

export function changedPatientFields(form, extra, detail) {
  const changes = {}
  for (const key of ['name', 'relation', 'birthday', 'mobility']) {
    const value = form[key].trim()
    if (value !== (detail[key] || '').trim()) changes[key] = value || null
  }
  if (detail.hasPhone && extra.clearPhone) changes.phone = null
  else if (form.phone.trim()) changes.phone = form.phone.trim()

  // 每项独立编辑，标点是原文的一部分。未动的旧数组按原样留在服务端。
  for (const key of ['languages', 'needs']) {
    const values = [key === 'languages' ? form.language : form.needs, ...extra[key]]
      .map(text => text.trim()).filter(Boolean)
    const old = detail[key].map(text => text.trim()).filter(Boolean)
    if (old.length !== values.length || old.some((text, i) => text !== values[i])) {
      changes[key] = values.length ? values : null
    }
  }

  if (detail.emergency && extra.clearEmergency) changes.emergency = null
  else {
    const name = form.emergency.trim(), phone = form.emergencyPhone.trim()
    if (name !== (detail.emergency?.name.trim() || '')) changes.emergency = { name }
    if (phone) changes.emergency = { ...changes.emergency, phone }
  }
  return changes
}
