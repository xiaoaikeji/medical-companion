import test from 'node:test'
import assert from 'node:assert/strict'
import { directoryPanelKind, emptyDirectory } from '../utils/empty-directory.js'

test('目录已空时，普通标题和带跳转的明确空状态都使用剩余空间', () => {
  for (const status of [null, { title: '此分类暂无服务' },
    { kind: 'empty', title: '可在全部服务中查看当地项目', action: '全部服务', target: 'directory' }]) {
    assert.equal(emptyDirectory({ cards: [], more: false, status }), true)
  }
})

test('加载、错误、地区选择、可翻页和已有项目都不能判为暂无服务', () => {
  for (const status of [{ kind: 'loading' }, { kind: 'error' },
    { title: '暂时无法读取应用配置', action: '重新加载' },
    { title: '请选择服务地区', action: '选择地区', target: 'areas' }]) {
    assert.equal(emptyDirectory({ cards: [], more: false, status }), false)
  }
  assert.equal(emptyDirectory({ cards: [], more: true, status: null }), false)
  assert.equal(emptyDirectory({ cards: [{ id: 1 }], status: null }), false)
})

test('目录首屏失败与正常空结果共用面板，各自保留状态、重试和去向', () => {
  assert.equal(directoryPanelKind(null), '')
  for (const [status, kind] of [
    [null, 'empty'], [{ title: '此分类暂无服务' }, 'empty'],
    [{ kind: 'empty', action: '全部服务', target: 'directory' }, 'empty'],
    [{ kind: 'loading' }, 'loading'], [{ kind: 'error' }, 'error'],
    [{ title: '服务加载失败', action: '重新加载' }, 'error'],
    [{ target: 'areas', action: '选择地区' }, ''],
  ]) {
    assert.equal(directoryPanelKind({ cards: [], status }), kind)
    assert.equal(directoryPanelKind({ cards: [{ id: 1 }], status }), '')
    assert.equal(directoryPanelKind({ cards: [], more: true, status }), '')
  }
})
