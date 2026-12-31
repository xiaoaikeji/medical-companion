import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const text = readFileSync(new URL('../pages/people/components/shared_third.vue', import.meta.url), 'utf8')

function build(preview) {
  const remove = preview ? 'ifndef' : 'ifdef'
  return text.replace(new RegExp('^[ \\t]*<!-- #' + remove + ' PEIZHEN_PREVIEW[\\s\\S]*?^[ \\t]*<!-- #endif.*$', 'gm'), '')
}

test('live shared companion copy is neutral about required documents', () => {
  const live = build(false)
  assert.ok(live.includes('所需资料以所选服务为准'))
  assert.doesNotMatch(live, /无需医疗资料/)
})

test('offline preview keeps its original copy', () => {
  const preview = build(true)
  assert.ok(preview.includes('普通陪伴无需医疗资料'))
  assert.doesNotMatch(preview, /所需资料以所选服务为准/)
})
