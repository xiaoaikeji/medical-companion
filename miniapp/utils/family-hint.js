// 同名才补充区分信息，仍按档案编号选人。
export function familyHint(person, family) {
  const namesakes = family.filter((p) => p.name === person.name)
  if (namesakes.length < 2) return person.relation || '未填关系'
  let matches = namesakes
  const parts = []
  for (const detail of [
    (p) => p.relation || '未填关系',
    (p) => {
      const year = p.year ?? p.birthday?.slice(0, 4)
      return year && year + ' 年生'
    },
    (p) => {
      const tail = p.phoneTail ?? (/^1\d{10}$/.test(p.phone) && p.phone.slice(-4))
      return tail && '电话尾号 ' + tail
    },
  ]) {
    const value = detail(person)
    if (value) parts.push(value)
    matches = matches.filter((p) => (detail(p) || '') === (value || ''))
    if (matches.length === 1) return parts.join(' · ')
  }
  const index = namesakes.findIndex((p) => p.id === person.id)
  return [...parts, '同名档案 ' + (index + 1)].join(' · ')
}
