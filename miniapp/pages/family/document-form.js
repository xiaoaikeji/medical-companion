import { computed, ref } from 'vue'
import { familyHint } from '@/utils/family-hint.js'
import { useFamilyDirectory } from './directory.js'

const types = { identity: 1, medical: 2 }

export function useDocumentActions({ edit, value, message }) {
  const clearing = ref(false)
  const invalid = ref('')
  let snapshot
  function closeItem() {
    if (edit.value) uni.hideKeyboard?.()
    snapshot = null
    edit.value = value.value = invalid.value = ''
    clearing.value = false
  }

  const { valid, people, detail, canManage, submit, status, failed, reload } =
    useFamilyDirectory(null, { clear: closeItem, message })
  const selected = computed(() => valid.value && people.value.find(p => p.id === detail.value?.id))
  const hint = computed(() => selected.value ? familyHint(selected.value, people.value) : '')
  const states = computed(() => ({
    identity: !!detail.value?.saved.includes(types.identity),
    medical: !!detail.value?.saved.includes(types.medical),
  }))

  function openItem(key) {
    if (!canManage() || !selected.value || edit.value || !['identity', 'medical'].includes(key)) return
    message.value = value.value = invalid.value = ''
    // 保留请求层核对过的原对象。页面重读、离开和失效都会销毁本次确认。
    snapshot = detail.value
    edit.value = key
  }
  function toggleClear() {
    if (!canManage() || !selected.value || !states.value[edit.value]) return
    value.value = invalid.value = ''
    clearing.value = !clearing.value
  }
  function submitItem(confirmed) {
    if (confirmed !== true || !canManage() || !selected.value || !edit.value || detail.value !== snapshot) return
    if (clearing.value && !states.value[edit.value]) return
    const number = clearing.value ? null : value.value.trim()
    if (number !== null && (!number || Array.from(number).length > 32 || /[\u0000-\u001f\u007f-\u009f]/.test(value.value))) {
      invalid.value = '请核对证件号码，需填写 1 至 32 个字符'
      return
    }
    return submit(types[edit.value], number)
  }
  return { openItem, closeItem, submitItem, selected, hint, states, status, failed, reload, clearing, toggleClear, invalid }
}
