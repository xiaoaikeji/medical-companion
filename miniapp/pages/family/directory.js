import { computed, ref, shallowRef, watch } from 'vue'
import { onLoad, onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'
import { firstAppearance } from '@/store/appearance.js'
import { isSessionAppCurrent, signedIn, profile, readProfile, unverifiedRenewals, currentBuyerRole, asBuyer } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { readPatientDirectory, createPatient, readPatientDetails, updatePatient } from '@/request/patients.js'
import { readPatientDocuments, savePatientDocument, archivePatient } from '@/request/patient-actions.js'
import { fillPatientForm, changedPatientFields } from '@/utils/family-edit.js'

// 只传一次性页间标记，旧链接、分享或直接填写编号不能选人。
let pending
let sequence = 0

function buyerRole() {
  return typeof currentBuyerRole === 'function' ? currentBuyerRole() : null
}

// 每个页面只保留本次可见期间的名单。草稿不落盘，也不随账号迁移。
export function useFamilyDirectory(editor, documents) {
  const directory = shallowRef(null)
  const target = ref(null)
  const detail = shallowRef(null)
  const editing = computed(() => !!editor && !!target.value)
  const editTitle = computed(() => editing.value ? '编辑档案' : '新建档案')
  const unavailable = ref('')
  const failed = ref(false)
  const saving = ref(false)
  const reason = ref('')
  const result = ref('')
  const people = computed(() => directory.value?.items || [])
  const limit = computed(() => directory.value?.limit)
  const canAdd = computed(() => !!limit.value && people.value.length < limit.value)
  const restriction = computed(() => !limit.value ? '暂未取得档案上限，当前仅可查看' : '已达家庭档案上限，请先管理已有档案')
  const valid = computed(() => !!directory.value && configurationStatus.value === 'ready' &&
    !result.value && (!editor || (editing.value ? !!detail.value && !!limit.value : canAdd.value)))
  const status = computed(() => {
    if (unavailable.value) return unavailable.value
    if (failed.value) {
      if (saved?.archived) return '删除已受理，暂时无法核对名单'
      if (documents) return documentReceipt ? '已保存，暂时无法核对证件状态' : '暂时无法读取证件状态'
      return saved ? '已保存，暂时无法核对档案' : '暂时无法读取家庭档案'
    }
    if (result.value) return result.value
    if (saving.value) return '正在保存档案'
    if (documents) return '正在读取证件状态'
    if (directory.value && !canAdd.value) return restriction.value
    return '正在读取家庭档案'
  })

  let visible = false
  const role = buyerRole()
  let owner, saved, outgoing, version, documentReceipt
  let opening = false
  let generation = 0
  let retryDraft = false
  let notice = ''
  function request(action, ...args) {
    // 进入时已有身份核对的页面必须沿用同一份本人身份。未切换登录沿用会话层原校验。
    return role ? asBuyer(role, action, ...args) : action(...args)
  }
  function forgetEntry() {
    if (outgoing && pending === outgoing) pending = null
    outgoing = null
  }
  function clearList() {
    generation++
    directory.value = null
    detail.value = null
    reason.value = ''
    if (editor) editor.panel.value = ''
    if (documents) documents.clear()
  }
  function clearDraft() {
    if (!editor) return
    retryDraft = false
    notice = ''
    for (const key of Object.keys(editor.form)) editor.form[key] = ''
    Object.assign(editor.extra, { languages: [], needs: [], clearPhone: false, clearEmergency: false })
    editor.message.value = ''
    editor.expand.value = false
  }
  function stop(reason) {
    forgetEntry()
    clearList()
    unavailable.value = reason
    owner = saved = documentReceipt = null
    if (documents) documents.message.value = ''
    failed.value = saving.value = false
    result.value = ''
    clearDraft()
  }
  function checkOwner() {
    if (unavailable.value) return false
    if (!isSessionAppCurrent()) stop('应用已切换，请重新打开小程序')
    else if (!signedIn.value) stop('请返回我的页面重新登录')
    else if (owner && owner !== profile.value?.user_no) stop('账号已变化，请重新进入')
    else if (configurationStatus.value === 'ready' && role !== buyerRole()) stop('身份已变化，请重新进入')
    else if (configurationStatus.value === 'disabled' ||
        (configurationStatus.value === 'ready' && !firstAppearance.value)) stop('当前入口不可用')
    return !unavailable.value
  }
  watch([signedIn, () => profile.value?.user_no, configurationStatus, firstAppearance], checkOwner, { flush: 'sync' })
  watch(unverifiedRenewals, () => stop('登录状态已变化，请重新进入'), { flush: 'sync' })
  onLoad((query = {}) => {
    if (query.pick != null || query.id != null) return stop('当前入口不可用')
    if (query.entry == null && !documents) return
    const destination = documents ? 'documents' : editor ? 'edit' : null
    if (!pending || pending.destination !== destination || pending.key !== query.entry || pending.role !== role ||
        pending.owner !== profile.value?.user_no || pending.renewal !== unverifiedRenewals.value) {
      return stop('请选择当前账号的家庭档案')
    }
    owner = pending.owner
    target.value = pending.id
    version = pending.version
    pending = null
    checkOwner()
  })
  onHide(() => {
    visible = false
    clearList()
    if (editing.value) clearDraft()
    if (documents) documents.message.value = ''
  })
  onUnload(() => {
    visible = false
    stop('页面已关闭')
  })
  onShow(() => {
    visible = true
    forgetEntry()
    opening = false
    if (!saving.value) return reload()
  })

  function current(ticket) {
    return visible && ticket === generation && checkOwner()
  }
  function reload() {
    return refresh(retryDraft)
  }
  async function refresh(keepDraft) {
    if (!visible || !checkOwner() || saving.value) return
    retryDraft = keepDraft
    clearList()
    const ticket = generation
    failed.value = false
    try {
      await checkAppAccess()
      if (!current(ticket)) return
      if (configurationStatus.value !== 'ready') throw Error()
      if (!profile.value?.user_no || (!owner && unverifiedRenewals.value)) await readProfile()
      if (!current(ticket)) return
      owner = profile.value?.user_no
      if (!owner) throw Error()
      const next = await request(readPatientDirectory)
      if (!current(ticket)) return
      if (next.owner !== owner) throw Error()
      if (saved) {
        // 只按成功回执核对。回读失败或返回失败时仍然只能重读。
        const row = next.items.find(p => p.id === saved.id)
        const found = saved.archived ? !row : row?.version === saved.version
        if (!found) {
          result.value = saved.archived ? '名单已变化，请返回核对删除结果' : '档案已保存，名单已变化，请返回核对'
          return
        }
        if (editing.value && !saved.archived) {
          await request(readPatientDetails, next, saved.id)
          if (!current(ticket)) return
        }
        result.value = saved.archived ? '档案已删除' : '档案已保存'
        const previous = getCurrentPages().slice(-2)[0]
        if (previous?.route === 'pages/family/index') uni.navigateBack()
        else uni.redirectTo({ url: '/pages/family/index' })
        return
      }
      if (editing.value || documents) {
        const row = next.items.find(p => p.id === target.value)
        if (!row) return stop('档案已不可用，请返回家庭档案')
        if (!next.limit) return stop('暂未取得档案上限，请返回名单核对')
        const record = await request(documents ? readPatientDocuments : readPatientDetails, next, row.id)
        if (!current(ticket)) return
        const changed = record.version !== version
        if (documents) {
          if (documentReceipt) {
            const expected = documentReceipt
            const matches = record.version === expected.version && record.saved.length === expected.saved.length &&
              record.saved.every(type => expected.saved.includes(type))
            documents.message.value = matches ? notice : '证件状态已变化，请核对最新档案'
            documentReceipt = null
          } else documents.message.value = notice || (changed ? '档案已变化，请重新核对' : '')
          notice = ''
        } else {
          if (!keepDraft || changed) fillPatientForm(editor.form, editor.extra, record)
          if (changed || notice) editor.message.value = notice || '档案已变化，已读取最新资料，请重新核对'
          notice = ''
        }
        version = record.version
        detail.value = record
      }
      retryDraft = false
      directory.value = next
      return next
    } catch (error) {
      if (current(ticket) && error.code === 'role_changed') return stop('身份已变化，请重新进入')
      if (current(ticket)) failed.value = true
    }
  }

  function openAdd() {
    if (opening || !visible || !checkOwner() || !valid.value || !canAdd.value) return
    opening = true
    uni.navigateTo({ url: '/pages/family/edit', fail: () => {
      opening = false
      uni.showToast({ title: '暂时无法打开新增页，请重试', icon: 'none' })
    } })
  }

  function canManage() {
    return visible && !opening && checkOwner() && !saving.value && valid.value && !!limit.value
  }
  function openMember(destination, id) {
    if (!canManage()) return
    const row = people.value.find(p => p.id === id)
    if (!row || (editor && (editor.panel.value || id !== target.value))) return
    if (editor && Object.keys(changedPatientFields(editor.form, editor.extra, detail.value)).length) {
      editor.message.value = '请先保存档案修改，再管理证件'
      return
    }
    opening = true
    outgoing = pending = { destination, key: String(++sequence), owner, role, renewal: unverifiedRenewals.value, id, version: row.version }
    const path = destination === 'documents' ? '/pages/family/documents' : '/pages/family/edit'
    uni.navigateTo({ url: path + '?entry=' + outgoing.key, fail: () => {
      forgetEntry()
      opening = false
      uni.showToast({ title: '暂时无法打开档案，请重试', icon: 'none' })
    } })
  }

  const openEdit = id => openMember('edit', id)
  const openDocs = id => openMember('documents', id)
  const page = { valid, status, failed, reload, people, limit, canAdd, restriction }
  if (documents) {
    return { ...page, detail, canManage, submit: (type, value) => change({ type, value }) }
  }
  if (!editor) return { ...page, openAdd, openEdit, openDocs }

  // 证件和删除均消耗当前版本的一次操作机会，失败也必须重读才可再办。
  async function change({ type, value, reason }) {
    if (!canManage() || !detail.value) return
    const original = detail.value
    const snapshot = directory.value
    clearList()
    const ticket = generation
    saving.value = true
    try {
      const receipt = documents
        ? await request(savePatientDocument, original, type, value)
        : await request(archivePatient, snapshot, original.id, reason)
      if (!checkOwner()) return
      if (documents) {
        documentReceipt = receipt
        notice = receipt.version === original.version ? '号码未变更' : value === null ? '已清空该项证件' : '该项证件已保存'
      } else {
        saved = { ...receipt, archived: true }
        clearDraft()
      }
    } catch (error) {
      if (!checkOwner()) return
      if (error.code === 'role_changed') return stop('身份已变化，请重新进入')
      notice = actionError(error)
    } finally {
      saving.value = false
    }
    if (!visible || !checkOwner()) return
    await refresh(!documents && ticket === generation)
  }

  // 首次保存不附带确认。409 后只从重新取得的名单构造确认，关闭、改字或离页即失效。
  const matches = computed(() => editing.value ? [] : people.value.filter(p => p.name === editor.form.name.trim()))
  const previousSelf = computed(() => editor.form.relation.trim() === '本人' &&
    people.value.find(p => p.id !== target.value && p.relation === '本人'))
  let draftVersion = 0
  function changed() {
    draftVersion++
    editor.panel.value = ''
    editor.message.value = ''
  }
  watch(editor.form, changed, { flush: 'sync' })
  watch(editor.extra, changed, { flush: 'sync' })

  async function save(confirmed) {
    if (!canManage() || editor.panel.value === '删除') return
    const { form, extra, panel, message, expand } = editor
    if ((confirmed === true) !== !!panel.value) return
    if (!form.name.trim()) { message.value = '请填写姓名'; return }
    const original = detail.value
    const existing = original?.emergency
    if ((!existing && !!form.emergency.trim() !== !!form.emergencyPhone.trim()) ||
        (existing && !extra.clearEmergency && !form.emergency.trim())) {
      message.value = '请补全紧急联系人和电话'
      expand.value = true
      return
    }
    const changes = original && changedPatientFields(form, extra, original)
    if (changes && !Object.keys(changes).length) { message.value = '请先修改档案'; return }
    const confirmation = {}
    if (confirmed === true) {
      if (matches.value.length) confirmation.sameName = matches.value.map(p => p.id)
      const old = previousSelf.value
      if (old) confirmation.replaceSelf = [old.id, old.version]
    }
    const submittedVersion = draftVersion
    const snapshot = directory.value
    clearList()
    const ticket = generation
    message.value = ''
    saving.value = true
    let conflict = false, reread = ''
    try {
      const receipt = original
        ? await request(updatePatient, snapshot, original, changes, confirmation)
        : await request(createPatient, snapshot, form, confirmation)
      if (!checkOwner()) return
      saved = receipt
      clearDraft()
    } catch (error) {
      if (!checkOwner()) return
      if (error.code === 'patient_confirmation_required') conflict = true
      else if (error.code === 'role_changed') return stop('身份已变化，请重新进入')
      else if (error.code === 'confirmation_required') message.value = '登录已恢复，请重新确认保存'
      else if (error.code === 'invalid_patient' || error.code === 'invalid_patient_form') {
        message.value = original ? actionError(error) : error.message
      }
      else if (original) reread = error.code === 'patient_changed' ? '档案已变化，请重新核对后修改' : '未确认保存结果，请核对最新档案'
      else message.value = '未确认保存结果，请先核对家庭档案，避免重复新增'
    } finally {
      saving.value = false
    }
    if (!checkOwner() || !visible) return
    const sameVisit = ticket === generation
    if (reread) {
      clearDraft()
      notice = reread
    }
    const next = await refresh(sameVisit && !reread)
    if (!conflict || !sameVisit || submittedVersion !== draftVersion) return
    if (!next || next !== directory.value || !valid.value || (original && original.version !== detail.value.version)) return
    if (matches.value.length) panel.value = previousSelf.value ? '同名并更换本人' : '重名'
    else if (previousSelf.value) panel.value = '更换本人'
    else message.value = '名单已变化，请重新核对后保存'
  }

  function remove(confirmed) {
    if (!canManage() || !editing.value) return
    if (confirmed === false && !editor.panel.value) {
      reason.value = ''
      editor.panel.value = '删除'
    } else if (confirmed === true && editor.panel.value === '删除' && ['unused', 'duplicate', 'mistake'].includes(reason.value)) {
      return change({ reason: reason.value })
    }
  }

  return { ...page, save, matches, previousSelf, detail, editing, editTitle, openDocs, reason, remove }
}

function actionError(error) {
  if (error.code === 'patient_dependencies_unverified') return '订单和绑定权益尚未核实，暂不能删除'
  if (error.code === 'patient_changed') return '档案已变化，请重新核对'
  if (error.code === 'confirmation_required') return '登录已恢复，请重新核对后操作'
  if (error.code === 'invalid_patient' || error.code === 'invalid_patient_form') {
    const known = ['请先处理未完成订单', '请先处理绑定的有效套餐', '身份证号已绑定，请查看已有档案', '证件号码只能填写在对应的证件栏',
      '请核对出生日期', '请核对档案偏好及紧急联系人的姓名和电话', '本人标记已变化，请刷新后再操作']
    if (known.includes(error.message)) return error.message
    return '请核对档案资料后再试'
  }
  if (error.code === 'invalid_patient_action') return '请核对本次操作内容'
  return '操作结果未确认，请先核对最新档案'
}
