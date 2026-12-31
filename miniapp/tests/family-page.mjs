import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { accountRuntime } from './account-runtime.mjs'
import { familyHint } from '../utils/family-hint.js'
import * as fields from '../utils/family-edit.js'

export function formal(file) {
  return readFileSync(new URL('../' + file, import.meta.url), 'utf8')
    .replace(/^[ \t]*(?:\/\/|<!--|\/\*) #ifdef PEIZHEN_PREVIEW[\s\S]*?^[ \t]*(?:\/\/|<!--|\/\*) #endif.*$/gm, '')
}

function evaluate(file, context, names) {
  const script = formal(file).split('</script>')[0].replace('<script setup>', '')
    .replace(/^import .*$/gm, '').replace(/^export /gm, '')
  return runInNewContext(script + '\n;({' + names + '})', { ...context }, { filename: file })
}

// 多个页面共享同一份会话、请求和一次性选人状态。只替代导航、Vue 生命周期和网络。
export function familySession(replies, theme = 'A') {
  const session = accountRuntime('patient-actions',
    'readPatientDocuments, savePatientDocument, archivePatient, readArchivedPatients, restorePatient', replies)
  Object.assign(session, evaluate('request/patients.js', session,
    'readPatientDirectory, createPatient, readPatientDetails, updatePatient'))
  session.profile.value = { user_no: 'a' }
  const routes = [], notices = []
  let hooks
  const ref = value => ({ value })
  const context = {
    ...session, ...fields, familyHint,
    firstAppearance: ref(theme === 'A'), secondAppearance: ref(theme === 'B'), thirdAppearance: ref(theme === 'C'),
    ref, shallowRef: ref, computed: getter => ({ get value() { return getter() } }),
    reactive(value) {
      const current = hooks
      const proxy = new Proxy(value, {
        set(obj, key, next) {
          if (obj[key] === next) return true
          obj[key] = next
          current.changed(proxy)
          return true
        },
      })
      return proxy
    },
    watch: (source, fn) => hooks.watches.push({ source, fn }),
    onLoad: fn => { hooks.load = fn }, onHide: fn => { hooks.hide = fn },
    onShow: fn => { hooks.show = fn }, onUnload: fn => { hooks.unload = fn },
    checkAppAccess: async () => {},
    getCurrentPages: () => [{ route: 'pages/family/index' }, { route: 'pages/family/edit' }],
    uni: {
      navigateTo: options => routes.push(options),
      navigateBack: () => routes.push('back'), showToast: ({ title }) => notices.push(title),
    },
  }
  Object.assign(context, evaluate('pages/family/directory.js', context, 'useFamilyDirectory'))
  Object.assign(context, evaluate('pages/family/document-form.js', context, 'useDocumentActions'))
  function mount(page, query = {}) {
    hooks = {
      watches: [],
      changed(source) {
        for (const w of this.watches) if (source === w.source || (!source && Array.isArray(w.source))) w.fn()
      },
    }
    const keys = {
      index: 'valid, people, openEdit, openDocs, canAdd, openAdd',
      edit: 'valid, form, panel, closePanel, message, expand, matches, previousSelf, extra, editing, editTitle, detail, save, togglePhone, toggleContact, phoneHint, openDocs, reason, remove',
      documents: 'edit, value, message, openItem, closeItem, submitItem, selected, hint, states, clearing, toggleClear, invalid',
    }
    const script = evaluate('pages/family/' + page + '.vue', context, 'failed, status, reload,' + keys[page])
    hooks.load(query)
    return Object.assign(hooks, script)
  }
  function entry() {
    return Object.fromEntries(new URLSearchParams(routes.at(-1).url.split('?')[1]))
  }
  return { ...context, mount, entry, routes, notices, writesToServer: () => session.calls.filter(c => c.method === 'POST') }
}
