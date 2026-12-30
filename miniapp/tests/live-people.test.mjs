import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { makeAreas, mountBuyer } from './buyer-page.mjs'

const directorySource = readFileSync(new URL('../pages/people/directory.js', import.meta.url), 'utf8')
  .replace(/^import .*$/gm, '')
  .replace('export function', 'function')
const indexVue = readFileSync(new URL('../pages/people/index.vue', import.meta.url), 'utf8')
const peopleThirdVue = readFileSync(new URL('../pages/people/components/people_third.vue', import.meta.url), 'utf8')
const personRow = (id, overrides = {}) => ({
  id,
  nickname: '林' + id,
  title: '陪诊员',
  years: 5,
  tags: ['耐心', '陪同'],
  skills: [{ id: 6, name: '陪同', kind: 1, verified: false }],
  price_cents: 18800,
  rating: 4.8,
  review_count: 12,
  favorite: false,
  ...overrides,
})
const pageReply = (area_id, items, { skill_id = null, next_before_id = null } = {}) => ({
  area_id,
  skill_id,
  items,
  next_before_id,
})

const mount = options => mountBuyer(directorySource + '\nusePeopleDirectory()', options)

test('查过权益后刷新应用配置不误退，真实身份变化仍立即阻止旧页面读写', async () => {
  const role = { role: 'user' }
  for (const configurationStatus of ['ready', 'loading']) {
    const p = mount({ role, refreshConfig: true, configurationStatus })
    await p.sync()
    assert.equal(p.asBuyerCalls[0]?.role, role)
    p.reads[0].resolve(pageReply(7, [personRow(2)]))
    await p.sync()
    assert.equal(p.rows.value.length, 1)
    p.hide()
    p.show()
    await p.sync()
    assert.equal(p.asBuyerCalls[1]?.role, role)
    p.setRole({ role: 'user' })
    p.reads[1].resolve(pageReply(7, [personRow(3)]))
    await p.sync()
    assert.equal(p.rows.value.length, 0)
    assert.match(p.status.value.title, /重新进入/)
  }
})

function collectLiveBlocks(source, startMarker, endMarker) {
  const blocks = []
  let index = 0
  while (index < source.length) {
    const start = source.indexOf(startMarker, index)
    if (start < 0) break
    const end = source.indexOf(endMarker, start + startMarker.length)
    assert.ok(end > start, `unclosed ${startMarker}`)
    blocks.push(source.slice(start + startMarker.length, end))
    index = end + endMarker.length
  }
  return blocks
}

test('initial load uses buyer-area request, maps only real public fields, and uses limited count for partial pages', async () => {
  const p = mount({ role: 'buyer-role' })
  await p.sync()
  assert.equal(p.reads.length, 1)
  assert.deepEqual(p.reads[0].keys, ['area_id', 'before_id', 'skill_id'])
  assert.deepEqual({ ...p.reads[0].input }, { area_id: 7, skill_id: null, before_id: null })
  assert.equal(p.asBuyerCalls.length, 1)
  assert.equal(p.asBuyerCalls[0].role, 'buyer-role')
  assert.equal(p.status.value.kind, 'loading')
  assert.equal(p.countLabel.value, '')

  const rows = [
    personRow(50, { price_cents: 0, rating: null, review_count: 0, title: null }),
    personRow(40, { price_cents: 29801, rating: 4.5, review_count: 3, tags: ['耐心', '陪同'] }),
  ]
  p.reads[0].resolve(pageReply(7, rows, { next_before_id: 40 }))
  await p.sync()

  assert.equal(p.status.value, null)
  assert.equal(p.more.value, true)
  assert.equal(p.countLabel.value, '已加载 2+ 位')
  assert.equal(p.rows.value[0].name, '林50')
  assert.equal(p.rows.value[0].initial, '林')
  assert.equal(p.rows.value[0].price, '0')
  assert.equal(p.rows.value[0].score, '')
  assert.equal(p.rows.value[0].ratingText, '暂无评价')
  assert.equal(p.rows.value[0].metaLine, '')
  assert.equal(p.rows.value[0].years, undefined)
  assert.equal(p.rows.value[0].exp, undefined)
  assert.equal(p.rows.value[0].intro, undefined)
  assert.equal(p.rows.value[0].avatar, undefined)

  assert.equal(p.rows.value[1].price, '298.01')
  assert.equal(p.rows.value[1].score, '4.5')
  assert.equal(p.rows.value[1].reviews, '3条评价')
  assert.equal(p.rows.value[1].ratingText, '4.5 · 3条评价')
  assert.equal(p.rows.value[1].metaLine, '陪诊员 · 3条评价')
  assert.deepEqual(Array.from(p.rows.value[1].tags), ['陪同', '耐心'])
})

test('pagination loads on scroll, deduplicates, guards cursor, and supports manual retry without auto-spam', async () => {
  const p = mount()
  await p.sync()
  p.reads[0].resolve(pageReply(7, [personRow(50), personRow(40)], { next_before_id: 40 }))
  await p.sync()

  p.reachBottom()
  p.reachBottom()
  assert.equal(p.reads.length, 2)
  assert.deepEqual({ ...p.reads[1].input }, { area_id: 7, skill_id: null, before_id: 40 })

  // Page 2 failure keeps page 1 rows and stops reachBottom from auto-retrying.
  p.reads[1].reject(new Error('offline'))
  await p.sync()
  assert.equal(p.status.value, null)
  assert.equal(p.failure.value, '更多人员加载失败')
  assert.equal(p.rows.value.length, 2)
  p.reachBottom()
  assert.equal(p.reads.length, 2)

  // Manual retry requests page 2 again, deduplicates overlapping id 40, and updates count when complete.
  p.reload()
  assert.equal(p.reads.length, 3)
  assert.deepEqual({ ...p.reads[2].input }, { area_id: 7, skill_id: null, before_id: 40 })
  p.reads[2].resolve(pageReply(7, [personRow(40), personRow(30, { price_cents: 12050 })], { next_before_id: null }))
  await p.sync()
  assert.equal(p.failure.value, '')
  assert.equal(p.more.value, false)
  assert.deepEqual(Array.from(p.rows.value, row => row.id), [50, 40, 30])
  assert.equal(p.rows.value[2].price, '120.50')
  assert.equal(p.countLabel.value, '3 位服务人员')

  // Non-decreasing cursor is dropped safely on refresh.
  p.hide()
  await p.sync()
  p.show()
  await p.sync()
  p.reads[3].resolve(pageReply(7, [personRow(30)], { next_before_id: 30 }))
  await p.sync()
  p.reachBottom()
  assert.equal(p.reads.length, 5)
  p.reads[4].resolve(pageReply(7, [personRow(20)], { next_before_id: 30 }))
  await p.sync()
  assert.equal(p.more.value, false)
})

test('first-page failure retries manually and area selection delegates to buyer-area', async () => {
  const p = mount()
  await p.sync()
  p.reads[0].reject(new Error('offline'))
  await p.sync()
  assert.equal(p.status.value.kind, 'error')
  assert.equal(p.status.value.action, '重新加载')
  p.reload()
  assert.equal(p.reads.length, 2)
  p.reads[1].resolve(pageReply(7, []))
  await p.sync()
  assert.equal(p.status.value, null)
  assert.equal(p.rows.value.length, 0)
  assert.equal(p.countLabel.value, '0 位服务人员')

  // Switchable missing area uses openAreas on retry and selectArea reloads new area.
  const pick = mount({ areas: makeAreas(null, [7, 8], true) })
  await pick.sync()
  assert.equal(pick.status.value.kind, 'empty')
  assert.equal(pick.status.value.action, '选择地区')
  pick.reload()
  assert.ok(pick.sheet.value)
  await pick.selectArea(8)
  await pick.sync()
  assert.equal(pick.reads.length, 1)
  assert.deepEqual({ ...pick.reads[0].input }, { area_id: 8, skill_id: null, before_id: null })
})

test('skill filters come only from seen actual skill ids, reject invented filters, and discard stale reads', async () => {
  const p = mount()
  await p.sync()
  assert.deepEqual(Array.from(p.filters.value, item => item.id), [null])

  // Unseen/invented skill id cannot trigger a read.
  p.selectSkill(999)
  assert.equal(p.reads.length, 1)

  p.reads[0].resolve(pageReply(7, [
    personRow(50, { skills: [{ id: 6, name: '陪同', kind: 1, verified: false }] }),
    personRow(40, { skills: [{ id: 6, name: '陪同', kind: 1, verified: false }, { id: 9, name: '代办', kind: 2, verified: false }] }),
  ]))
  await p.sync()
  assert.deepEqual(Array.from(p.filters.value, item => [item.id, item.name]), [[null, '全部'], [6, '陪同'], [9, '代办']])

  p.selectSkill(6)
  assert.equal(p.selectedSkill.value, 6)
  assert.equal(p.reads.length, 2)
  assert.deepEqual({ ...p.reads[1].input }, { area_id: 7, skill_id: 6, before_id: null })

  // Switch rapidly to skill 9; late skill 6 response must be ignored.
  p.selectSkill(9)
  assert.equal(p.selectedSkill.value, 9)
  assert.equal(p.reads.length, 3)
  p.reads[1].resolve(pageReply(7, [personRow(50)], { skill_id: 6 }))
  await p.sync()
  assert.equal(p.rows.value.length, 0)
  p.reads[2].resolve(pageReply(7, [], { skill_id: 9 }))
  await p.sync()
  assert.equal(p.status.value, null)
  assert.equal(p.rows.value.length, 0)
  assert.equal(p.selectedSkill.value, 9)

  // Return to all.
  p.selectSkill(null)
  assert.equal(p.reads.length, 4)
  assert.deepEqual({ ...p.reads[3].input }, { area_id: 7, skill_id: null, before_id: null })
  p.reads[3].resolve(pageReply(7, [personRow(50)]))
  await p.sync()
  assert.equal(p.rows.value.length, 1)

  // Area switch resets seen skills and selected skill.
  p.selectSkill(6)
  p.openAreas()
  await p.selectArea(8)
  await p.sync()
  assert.equal(p.selectedSkill.value, null)
  assert.deepEqual(Array.from(p.filters.value, item => item.id), [null])
  assert.equal(p.reads.at(-1).input.area_id, 8)
  assert.equal(p.reads.at(-1).input.skill_id, null)
})

test('stale responses are discarded on hide/show, unload, sign-out, account change, app disable, and unverified renewal', async () => {
  const p = mount()
  await p.sync()
  p.hide()
  await p.sync()
  p.reads[0].resolve(pageReply(7, [personRow(50)]))
  await p.sync()
  assert.equal(p.rows.value.length, 0)

  p.show()
  await p.sync()
  assert.equal(p.reads.length, 2)
  p.reads[1].resolve(pageReply(7, [personRow(42)]))
  await p.sync()
  assert.deepEqual(Array.from(p.rows.value, row => row.id), [42])

  p.hide()
  await p.sync()
  p.show()
  await p.sync()
  p.unload()
  p.reads[2].resolve(pageReply(7, [personRow(99)]))
  await p.sync()
  assert.equal(p.rows.value.length, 0)

  for (const mutate of [
    m => { m.signedIn.value = false },
    m => { m.profile.value = { user_no: 'U2' } },
    m => { m.configurationStatus.value = 'disabled' },
    m => { m.setAppCurrent(false); m.flush() },
    m => { m.unverifiedRenewals.value = 1 },
  ]) {
    const m = mount()
    await m.sync()
    mutate(m)
    await m.sync()
    m.reads[0].resolve(pageReply(7, [personRow(50)]))
    await m.sync()
    assert.equal(m.rows.value.length, 0)
    assert.equal(m.status.value?.kind, 'error')
    m.open(personRow(50))
    assert.equal(m.navigations.length, 0)
  }
})

test('同一账号同地区从主页返回保留技能，重新查询人员，地区变化不沿用', async () => {
  const p = mount()
  await p.sync()
  p.reads[0].resolve(pageReply(7, [personRow(31)]))
  await p.sync()
  p.selectSkill(6)
  p.reads[1].resolve(pageReply(7, [personRow(31)], { skill_id: 6 }))
  await p.sync()
  p.open(p.rows.value[0])
  p.hide()
  await p.sync()
  assert.equal(p.rows.value.length, 0)
  p.show()
  await p.sync()
  assert.equal(p.reads[2].input.skill_id, 6)
  assert.equal(p.selectedSkill.value, 6)
  p.hide()
  await p.sync()
  p.setNextAreas(makeAreas(8))
  p.show()
  await p.sync()
  assert.equal(p.reads[3].input.skill_id, null)
})

test('open navigates only to real listed person ids and blocks duplicate taps until failure or return', async () => {
  const p = mount()
  await p.sync()
  p.reads[0].resolve(pageReply(7, [personRow(31)]))
  await p.sync()

  p.open({ id: 999 })
  p.open({ id: '31' })
  p.open({ id: 0 })
  assert.equal(p.navigations.length, 0)

  p.setFailNav(true)
  p.open(p.rows.value[0])
  assert.deepEqual(p.navigations, ['/pages/people/profile?id=31'])
  assert.equal(p.toasts.length, 1)

  p.setFailNav(false)
  p.open(p.rows.value[0])
  p.open(p.rows.value[0])
  assert.deepEqual(p.navigations, ['/pages/people/profile?id=31', '/pages/people/profile?id=31'])

  // Return resets opening guard.
  p.hide()
  await p.sync()
  p.show()
  await p.sync()
  p.reads[1].resolve(pageReply(7, [personRow(31)]))
  await p.sync()
  p.open(p.rows.value[0])
  assert.equal(p.navigations.length, 3)
})

test('live blocks contain no preview/mock imports or fabricated claims while PEIZHEN_PREVIEW remains intact', () => {
  assert.doesNotMatch(directorySource, /@\/mock\/|store\/local\.js|store\/catalog\.js|store\/orders\.js|setStorage|getStorage/)

  const indexLiveBlocks = collectLiveBlocks(indexVue, '#ifndef PEIZHEN_PREVIEW', '#endif')
  const thirdLiveBlocks = collectLiveBlocks(peopleThirdVue, '#ifndef PEIZHEN_PREVIEW', '#endif')
  assert.ok(indexLiveBlocks.length >= 3)
  assert.ok(thirdLiveBlocks.length >= 4)

  const forbidden = /@\/mock\/|store\/local\.js|store\/catalog\.js|store\/orders\.js|平台认证|年经验|年从业经验|已完成|\/次起|立即预约|选服务|由平台|我的订单|\/static\/care\/.*avatar|p\.avatar|p\.exp|p\.intro/
  for (const block of [...indexLiveBlocks, ...thirdLiveBlocks]) {
    assert.doesNotMatch(block, forbidden)
  }

  const indexPreviewBlocks = collectLiveBlocks(indexVue, '#ifdef PEIZHEN_PREVIEW', '#endif')
  const thirdPreviewBlocks = collectLiveBlocks(peopleThirdVue, '#ifdef PEIZHEN_PREVIEW', '#endif')
  assert.ok(indexPreviewBlocks.some(block => block.includes("from '@/mock/catalog.js'")))
  assert.ok(indexPreviewBlocks.some(block => block.includes('平台认证') && block.includes('立即预约') && block.includes('选服务')))
  assert.ok(thirdPreviewBlocks.some(block => block.includes('平台认证')))
  assert.ok(thirdPreviewBlocks.some(block => block.includes('选服务')))
  assert.ok(indexVue.includes("import { usePeopleDirectory } from './directory.js'"))
  assert.ok(indexVue.includes('<people-third v-else-if="thirdAppearance" :people="rows" @open="open" />'))
})
