import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  canRemove,
  saveFamily,
  setDocument,
  localAccount,
  submitApplication,
  switchable,
} from '../utils/family.js'
import { loadCatalog } from '../request/catalog.js'
test('same name, unique self and ten file limit are account scoped', () => {
  const a = localAccount('demo')
  const b = localAccount('b')
  assert.equal(saveFamily(a, { name: ' ' }).error, '请填写姓名')
  assert.equal(saveFamily(a, { name: '小艾' }).error, '重名')
  assert.ok(saveFamily(a, { name: '小艾' }, true).id)
  assert.equal(saveFamily(a, { name: '艾', relation: '本人' }).error, '更换本人')
  saveFamily(a, { name: '艾', relation: '本人' }, true)
  assert.equal(a.family.filter((p) => p.relation === '本人').length, 1)
  for (let i = 0; i < 8; i++) saveFamily(a, { name: '亲友' + i })
  assert.equal(a.family.length, 10)
  assert.match(saveFamily(a, { name: '亲友' }).error, /10/)
  assert.equal(b.family.length, 0)
  assert.ok(saveFamily(b, { name: '小艾' }).id)
})
test('edits retain historical snapshots, correction revokes only this item on open orders', () => {
  const a = localAccount('demo')
  a.orders = [
    { patientId: 'p1', name: '历史', grants: { identity: true, medical: true } },
    { patientId: 'p1', grants: { identity: true } },
  ]
  assert.ok(canRemove(a, 'p1'))
  setDocument(a, 'p1', 'identity', 'demoX')
  assert.deepEqual(
    a.orders.map((o) => o.grants),
    [{ medical: true }, {}]
  )
  const { id } = saveFamily(a, { name: '林女士' })
  assert.match(setDocument(a, id, 'identity', ' demox '), /已用/)
  assert.equal(setDocument(a, id, 'medical', 'demoX'), '')
  saveFamily(a, { name: '新名', id: 'p1' })
  assert.equal(a.orders[0].name, '历史')
})
test('returned submission retains application number and binding, status, stop are independent', () => {
  const a = localAccount('demo')
  const input = {
    name: '艾',
    region: '上海',
    scope: '全市',
    skill: '陪诊',
    material: true,
    agreed: true,
    expiry: '2028-01-01',
  }
  assert.ok(submitApplication(a, input, false))
  assert.equal(submitApplication(a, input, true), '')
  const id = a.application.id
  assert.ok(submitApplication(a, input, true))
  assert.ok(!switchable(a.application))
  a.application.status = '已驳回'
  assert.equal(submitApplication(a, input, false), '')
  assert.equal(a.application.id, id)
  a.application.status = '已通过'
  a.application.rest = true
  assert.ok(switchable(a.application))
  assert.ok(!switchable({ ...a.application, bound: false }))
  assert.ok(!switchable({ ...a.application, disabled: true }))
})
test('filter eligibility and minimum local price come from bookable projects', async () => {
  const list = (await loadCatalog('上海')).home.people
  assert.deepEqual(
    list.filter((p) => p.tags.includes('手术陪护')).map((p) => p.price),
    [288]
  )
  assert.deepEqual(
    list.filter((p) => p.tags.includes('代取报告')).map((p) => p.price),
    [188]
  )
  assert.ok(list.some((p) => !p.score))
  assert.ok(!(await loadCatalog('广州')).home.people.some((p) => p.id === 'lin'))
})

test('B01/02/04 regional directory is independent of the home recommendation switch',async()=>{
  const data=await loadCatalog('上海','无推荐')
  assert.equal(data.home.people,undefined)
  assert.equal(data.people.find(p=>p.id==='lin').price,188)
  assert.ok(!(await loadCatalog('广州','无推荐')).people.some(p=>p.id==='lin'))
  assert.deepEqual((await loadCatalog('','零地区')).people,[])
})
test('B08 simultaneous name and self conflicts require both disclosures before committing',()=>{
  const a=localAccount('demo')
  const input={name:'小艾',relation:'本人'}
  assert.equal(saveFamily(a,input).error,'同名并更换本人')
  assert.equal(a.family.length,1)
  assert.equal(a.family[0].relation,'本人')
  saveFamily(a,input,true)
  assert.deepEqual(a.family.map(p=>p.relation),['家人','本人'])
})
test('B11 expiry follows the simulation clock through a date change',()=>{
  const data={name:'体验人员',region:'上海',scope:'全市',skill:'陪诊',material:true,agreed:true,expiry:'2026-12-18'}
  assert.equal(submitApplication(localAccount('demo'),data,true,Date.parse('2026-12-18T23:59:00+08:00')),'')
  assert.ok(submitApplication(localAccount('demo'),data,true,Date.parse('2026-12-19T00:00:00+08:00')))
})
