// Historical prices belong to the order, independent of today's catalog.
const records = [
  ['待服务','全天陪诊','陈老师','市第一人民医院','12-10 08:30','12-08 09:10','1208001',39800],
  ['已完成','代取报告','林护师','市妇幼保健院','12-02 15:00','12-01 10:05','1201003',6800],
  ['待付款','半天陪诊',null,'市中心医院','12-09 13:30','12-08 08:40','1208004',19800],
  ['待客服协调','手术陪护',null,'市第一人民医院（滨江院区）','12-11 10:00','12-08 10:00','1208005',28800],
  ['待确认','半天陪诊',null,'市第一人民医院（南院区）','12-10 08:30','12-08 11:00','1208006',29800],
  ['待用户确认完成','全天陪诊','陈老师','市第一人民医院','12-06 08:30','12-05 08:00','1205001',49800],
  ['已完成','半天陪诊','王大夫','市第一人民医院','12-05 08:30','12-04 08:00','1204001',29800],
  ['已取消','半天陪诊','未安排','市中心医院','12-05 08:30','12-04 07:00','1204002',29800,'退款处理中'],
]
export const orders = records.map(([status,name,person,location,time,created,no,amount,refund]) => ({
  owner: 'demo', status, name, person, location, time: '2026-' + time,
  created: '2026-' + created, no: 'ML2026' + no, refund,
  ...(status === '待客服协调' ? { estimate: amount } : { amount }),
  type: name === '代取报告' ? '代办服务' : '就医陪诊',
}))
orders.push({ ...orders[2], owner: 'other', no: 'OTHER' })
export const cards = [
  { name: '体验卡', balance: '1张可用', icon: 'ticket' },
  { name: '孝心6次卡', balance: '剩余4次', icon: 'pass' },
]
// 专用预览账号，使用真实的分组和计数逻辑验证四格角标与长列表。
export function badgeSamples() {
  const samples = [orders[2], ...Array(99).fill(orders[0]), ...Array(100).fill(orders[1])]
  return samples.map((o, i) => ({
    ...o, no: 'BD' + (20261210000 + i), owner: 'order-badges',
    location: i === 1 ? '市立联合大学附属诊疗示范医院国际门诊中心西院区综合门诊三号楼' : o.location,
  }))
}
