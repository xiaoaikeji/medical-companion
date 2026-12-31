import { computed, ref, shallowRef } from 'vue'
import { readStaffMaintenance, readStaffProjects, submitStaffSkill, setStaffProjectPreference } from '@/request/staff-maintenance.js'
import { chinaOffset, day, localTime } from '@/utils/format.js'
import { useStaffScope } from './live-scope.js'

const PAGE_SIZE = 20
const MAX_REREAD_PAGES = 10
const REVISION_RE = /^[a-f0-9]{64}$/
const ISO_UTC_MS_RE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/
const DATE_KEY_RE = /^(\d{4})-(\d{2})-(\d{2})$/
const LOCAL_PHOTO_RE = /^(?:wxfile:\/\/|https?:\/\/tmp\/|\/(?!\/))/
const CONTROL_CHAR_RE = /[\u0000-\u001f\u007f]/
const UNSAFE_REASON_RE = /:\/\/|\/rails\/|[\x00-\x1f\x7f]|(?:\d[ ()-]*){7}|\S+@\S+\.\S+/i
const REQUIREMENT_KEYS = ['review_required', 'proof_required', 'expiry_required']

const owns = (row, key) => Object.prototype.hasOwnProperty.call(row, key)
const isRecord = value => value !== null && typeof value === 'object' && !Array.isArray(value)
const hasKeys = (row, keys) => isRecord(row) && keys.every(key => owns(row, key))
const positiveInt = value => Number.isSafeInteger(value) && value > 0
const nonNegativeInt = value => Number.isSafeInteger(value) && value >= 0 && !Object.is(value, -0)
const nonEmptyText = value => typeof value === 'string' && value.trim().length > 0 && !value.includes('\0')
const isRevision = value => typeof value === 'string' && REVISION_RE.test(value)

export function isSafeLocalPhotoPath(value) {
  return typeof value === 'string' &&
    value.trim().length > 0 &&
    value.trim() === value &&
    LOCAL_PHOTO_RE.test(value) &&
    !CONTROL_CHAR_RE.test(value) &&
    !value.split('/').includes('..')
}

export function parseIsoUtcMs(value) {
  if (typeof value !== 'string' || !ISO_UTC_MS_RE.test(value)) return null
  const ms = Date.parse(value)
  if (!Number.isFinite(ms) || new Date(ms).toISOString() !== value) return null
  return ms
}

export function isValidStaffRole(role) {
  return isRecord(role) &&
    role.role === 'staff' &&
    role.can_enter === true &&
    (role.status === 1 || role.status === 4) &&
    isRevision(role.role_version)
}

function isAuthOrRoleError(error) {
  return ['role_changed', 'role_unavailable', 'staff_unavailable'].includes(error?.code) ||
    error?.statusCode === 401 ||
    error?.statusCode === 403
}

export function beijingTodayKey(nowMs = Date.now()) {
  if (!Number.isFinite(nowMs)) return ''
  return new Date(nowMs + chinaOffset).toISOString().slice(0, 10)
}

export function beijingDateToExpiresAt(dateStr, nowMs = Date.now()) {
  if (typeof dateStr !== 'string') return { ok: false, reason: 'format', expiresMs: NaN }
  const match = DATE_KEY_RE.exec(dateStr.trim())
  if (!match) return { ok: false, reason: 'format', expiresMs: NaN }
  const year = Number(match[1])
  const month = Number(match[2])
  const date = Number(match[3])
  if (year < 2000 || year > 2099 || month < 1 || month > 12 || date < 1 || date > 31) {
    return { ok: false, reason: 'invalid', expiresMs: NaN }
  }
  const utcMidnight = Date.UTC(year, month - 1, date)
  const check = new Date(utcMidnight)
  if (check.getUTCFullYear() !== year || check.getUTCMonth() !== month - 1 || check.getUTCDate() !== date) {
    return { ok: false, reason: 'invalid', expiresMs: NaN }
  }
  const expiresMs = utcMidnight - chinaOffset + day
  if (!Number.isFinite(expiresMs) || !Number.isFinite(nowMs) || !(expiresMs > nowMs)) {
    return { ok: false, reason: 'past', expiresMs }
  }
  const iso = new Date(expiresMs).toISOString()
  if (!iso.endsWith(':00.000Z')) return { ok: false, reason: 'invalid', expiresMs }
  return { ok: true, iso, expiresMs, displayText: localTime(expiresMs) }
}

function validateArea(row) {
  if (!hasKeys(row, ['id', 'name']) || !positiveInt(row.id) || !nonEmptyText(row.name)) return null
  return { id: row.id, name: row.name }
}

function validateSkillRow(row) {
  if (!hasKeys(row, ['id', 'name', 'kind', 'status', 'effective', 'enabled', 'can_submit', 'expires_at', 'renewal'])) {
    return null
  }
  const { id, name, kind, status, effective, enabled, can_submit, expires_at, renewal } = row
  if (!positiveInt(id) || !nonEmptyText(name)) return null
  if (kind !== 1 && kind !== 2) return null
  if (!nonNegativeInt(status) || status > 3) return null
  if (typeof effective !== 'boolean' || typeof enabled !== 'boolean' || typeof can_submit !== 'boolean') return null
  if (effective && (!enabled || status !== 1)) return null
  if (expires_at !== null && parseIsoUtcMs(expires_at) === null) return null
  if (renewal !== null && (![1, 3].includes(status) || !['pending', 'approved', 'rejected'].includes(renewal))) {
    return null
  }
  const normalized = { id, name, kind, status, effective, enabled, can_submit, expires_at, renewal }
  if (can_submit) {
    const requirements = row.requirements
    if (!enabled || ![1, 2].includes(status) || renewal === 'pending') return null
    if (!hasKeys(requirements, REQUIREMENT_KEYS) || !REQUIREMENT_KEYS.every(key => typeof requirements[key] === 'boolean')) {
      return null
    }
    normalized.requirements = {
      review_required: requirements.review_required,
      proof_required: requirements.proof_required,
      expiry_required: requirements.expiry_required,
    }
  }
  if ((status === 2 || renewal === 'rejected') && owns(row, 'reason')) {
    if (!nonEmptyText(row.reason) || UNSAFE_REASON_RE.test(row.reason)) return null
    normalized.reason = row.reason
  }
  return normalized
}

export function validateMaintenancePayload(raw) {
  const invalid = () => { throw new Error('资料校验失败，请重新加载') }
  if (!hasKeys(raw, ['revision', 'profile', 'skills']) || !isRevision(raw.revision) || !Array.isArray(raw.skills)) {
    invalid()
  }
  const p = raw.profile
  if (!hasKeys(p, ['nickname', 'title', 'intro', 'years', 'tags', 'area', 'areas'])) invalid()
  if (!nonEmptyText(p.nickname)) invalid()
  if ((p.title !== null && !nonEmptyText(p.title)) || (p.intro !== null && !nonEmptyText(p.intro))) invalid()
  if (p.years !== null && !nonNegativeInt(p.years)) invalid()
  if (!Array.isArray(p.tags) || !Array.from(p.tags).every(nonEmptyText)) invalid()
  if (!Array.isArray(p.areas)) invalid()
  const mainArea = validateArea(p.area)
  if (!mainArea) invalid()
  const otherAreas = []
  const seenAreas = new Set([mainArea.id])
  for (let i = 0; i < p.areas.length; i += 1) {
    const area = validateArea(p.areas[i])
    if (!area || seenAreas.has(area.id)) invalid()
    seenAreas.add(area.id)
    otherAreas.push(area)
  }
  const skills = []
  const seenSkills = new Set()
  for (let i = 0; i < raw.skills.length; i += 1) {
    const item = validateSkillRow(raw.skills[i])
    if (!item || seenSkills.has(item.id)) invalid()
    seenSkills.add(item.id)
    skills.push(item)
  }
  return {
    revision: raw.revision,
    profile: {
      nickname: p.nickname,
      title: p.title,
      intro: p.intro,
      years: p.years,
      tags: [...p.tags],
      area: mainArea,
      areas: otherAreas,
    },
    skills,
  }
}

function validateProjectRow(row) {
  if (!hasKeys(row, ['id', 'name', 'state', 'accepting', 'blocked', 'can_change', 'revision'])) return null
  const { id, name, state, accepting, blocked, can_change, revision } = row
  if (!positiveInt(id) || !nonEmptyText(name)) return null
  if (state !== 'selling' && state !== 'closed') return null
  if (typeof accepting !== 'boolean' || typeof blocked !== 'boolean' || typeof can_change !== 'boolean') return null
  if (blocked && can_change) return null
  if (!isRevision(revision)) return null
  return { id, name, state, accepting, blocked, can_change, revision }
}

export function validateProjectsPage(raw, { beforeId = null, seenIds = new Set(), seenCursors = new Set(), lastId = null } = {}) {
  if (beforeId !== null && !positiveInt(beforeId)) return null
  if (seenCursors.has(beforeId)) return null
  if (!hasKeys(raw, ['items', 'next_before_id']) || !Array.isArray(raw.items) || raw.items.length > PAGE_SIZE) {
    return null
  }
  let previous = beforeId
  let last = lastId
  const items = []
  const batchIds = new Set()
  for (let i = 0; i < raw.items.length; i += 1) {
    const row = validateProjectRow(raw.items[i])
    if (!row) return null
    if (seenIds.has(row.id) || batchIds.has(row.id)) return null
    if (previous !== null && row.id >= previous) return null
    if (last !== null && row.id >= last) return null
    batchIds.add(row.id)
    previous = row.id
    last = row.id
    items.push(row)
  }
  const next = raw.next_before_id
  if (next !== null) {
    if (items.length !== PAGE_SIZE || !positiveInt(next) || next !== previous) return null
    if (seenCursors.has(next) || (beforeId !== null && next >= beforeId)) return null
  }
  return { items, nextBeforeId: next, lastId: last }
}

export function projectProfile(rawProfile, roleStatus) {
  const otherAreaNames = Object.freeze(rawProfile.areas.map(area => area.name))
  const statusLabel = roleStatus === 1 ? '接单中' : roleStatus === 4 ? '休息中' : '服务人员'
  const statusTone = roleStatus === 1 ? 'ok' : 'muted'
  const yearsText = rawProfile.years === null
    ? ''
    : rawProfile.years === 0
      ? '从业未满 1 年'
      : '从业 ' + rawProfile.years + ' 年'
  return Object.freeze({
    nickname: rawProfile.nickname,
    title: rawProfile.title || '',
    intro: rawProfile.intro || '',
    years: rawProfile.years,
    yearsText,
    tags: Object.freeze([...rawProfile.tags]),
    statusLabel,
    statusTone,
    mainAreaName: rawProfile.area.name,
    otherAreaNames,
    allAreasText: [rawProfile.area.name, ...otherAreaNames].join('、'),
  })
}

export function projectSkillItem(row) {
  const kindLabel = row.kind === 2 ? '资质' : '技能'
  let statusLabel = '待审核'
  let statusTone = 'warn'
  let statusNote = ''

  if (row.status === 0) {
    statusLabel = '待审核'
    statusTone = 'warn'
    statusNote = '当前申请正在审核中，通过并生效前暂不可用于接单'
  } else if (row.status === 1) {
    statusLabel = '已通过'
    statusTone = row.effective ? 'ok' : 'warn'
    if (!row.enabled) {
      statusNote = '该项能力当前未启用，暂不可提交或用于接单匹配'
    } else if (row.effective) {
      statusNote = row.expires_at
        ? '当前有效，按所列有效期与平台规则参与接单匹配'
        : '当前有效，按平台规则参与接单匹配'
    } else {
      statusNote = '主状态为已通过，但当前未生效（可能已到期或待补齐材料），暂不可用于新单匹配'
    }
  } else if (row.status === 2) {
    statusLabel = '已驳回'
    statusTone = 'danger'
    statusNote = '审核未通过，未生效；可按要求修改后重新提交'
  } else if (row.status === 3) {
    statusLabel = '已停用'
    statusTone = 'muted'
    statusNote = '该项已停用，当前不可提交，也不可用于接单匹配'
  }

  const expiresMs = row.expires_at ? parseIsoUtcMs(row.expires_at) : null
  const expiresAtText = expiresMs !== null ? '有效期至 ' + localTime(expiresMs) : '未设到期时间'
  const statusReason = row.status === 2 && row.reason ? row.reason : ''

  let requirements = null
  let actionLabel = ''
  if (row.can_submit && row.requirements) {
    const req = row.requirements
    requirements = Object.freeze({
      reviewRequired: req.review_required,
      proofRequired: req.proof_required,
      expiryRequired: req.expiry_required,
      reviewLabel: req.review_required ? '需平台审核' : '免审直接生效',
      proofLabel: req.proof_required ? '需上传证明图片' : '证明图片选填',
      expiryLabel: req.expiry_required ? '需填写有效期' : '有效期选填',
    })
    if (row.status === 2 || row.renewal === 'rejected') {
      actionLabel = '重新提交'
    } else if (!req.review_required && !row.effective) {
      actionLabel = '提交生效'
    } else if (req.proof_required) {
      actionLabel = row.effective ? '更新证明' : '补充证明'
    } else {
      actionLabel = row.effective ? '更新提交' : '补充提交'
    }
  }

  let renewal = null
  if (row.renewal === 'pending') {
    renewal = Object.freeze({
      status: 'pending',
      label: '续审待审核',
      tone: 'warn',
      reason: '',
      note: row.status === 3
        ? '该项已停用，历史续审仍待核实，仅作展示，当前不可接单。'
        : row.effective
          ? '原有效状态与有效期在续审通过并生效前保持不变。'
          : '当前未生效，需等待续审通过并生效后才会恢复。',
    })
  } else if (row.renewal === 'rejected') {
    renewal = Object.freeze({
      status: 'rejected',
      label: '续审已驳回',
      tone: 'danger',
      reason: row.reason || '',
      note: row.status === 3
        ? '该项已停用，续审驳回记录仅作展示，不可自行重新提交。'
        : row.effective
          ? '原有效状态与有效期仍按当前主状态计算，可按原因补交材料。'
          : '当前未生效，需按要求补交并通过后才会恢复。',
    })
  } else if (row.renewal === 'approved') {
    renewal = Object.freeze({
      status: 'approved',
      label: row.status === 3 ? '历史续审已通过' : '最近续审已通过',
      tone: row.effective ? 'ok' : 'muted',
      reason: '',
      note: row.status === 3
        ? '仅作历史记录展示，当前以已停用状态为准。'
        : row.effective
          ? '当前有效状态与有效期以上方主状态为准。'
          : '历史续审曾通过，但当前未生效，以上方主状态为准。',
    })
  }

  return Object.freeze({
    id: row.id,
    name: row.name,
    kind: row.kind,
    kindLabel,
    status: row.status,
    statusLabel,
    statusTone,
    effective: row.effective,
    enabled: row.enabled,
    effectiveLabel: row.effective ? '当前有效' : '当前未生效',
    effectiveTone: row.effective ? 'ok' : (row.status === 3 || !row.enabled ? 'muted' : 'warn'),
    expiresAtText,
    statusNote,
    statusReason,
    canSubmit: row.can_submit,
    requirements,
    actionLabel,
    renewal,
  })
}

export function projectProjectItem(row) {
  const stateLabel = row.state === 'selling' ? '项目在售' : '项目已停售'
  const stateTone = row.state === 'selling' ? 'ok' : 'muted'
  const note = row.blocked
    ? '平台已限制，个人不可自行解除'
    : !row.can_change
      ? '当前不可自助修改接单意愿'
      : '仅表示个人新单意愿，不影响已接订单'
  return Object.freeze({
    id: row.id,
    name: row.name,
    state: row.state,
    stateLabel,
    stateTone,
    accepting: row.accepting,
    preferenceLabel: row.accepting ? '愿意接新单' : '暂不接新单',
    blocked: row.blocked,
    canChange: row.can_change,
    actionLabel: row.accepting ? '设为暂不接新单' : '设为愿意接新单',
    note,
  })
}

function sameRequirements(a, b) {
  if (!a && !b) return true
  if (!a || !b) return false
  return REQUIREMENT_KEYS.every(key => a[key] === b[key])
}

function sameSkillSnapshot(a, b) {
  if (!a || !b) return false
  return a.id === b.id &&
    a.enabled === b.enabled &&
    a.status === b.status &&
    a.effective === b.effective &&
    a.renewal === b.renewal &&
    a.can_submit === b.can_submit &&
    a.expires_at === b.expires_at &&
    (a.reason || '') === (b.reason || '') &&
    sameRequirements(a.requirements, b.requirements)
}

function matchesDraft(meta, draft) {
  return Boolean(meta && meta.can_submit &&
    meta.status === draft.status &&
    meta.renewal === draft.renewal &&
    sameRequirements(meta.requirements, draft.requirements))
}

function validateSkillReceipt(rawReceipt, draft) {
  const receipt = validateMaintenancePayload(rawReceipt)
  if (receipt.revision === draft.revision) return null
  const item = receipt.skills.find(entry => entry.id === draft.skillId)
  if (!item || !item.enabled) return null
  if (!draft.requirements.review_required) {
    if (!item.effective || item.status !== 1 || (item.renewal !== null && item.renewal !== 'approved')) return null
  } else {
    if (item.can_submit || (item.status !== 0 && item.renewal !== 'pending')) return null
  }
  return { receipt, item }
}

export function useLiveSkills(options = {}) {
  const now = typeof options?.now === 'function' ? options.now : () => Date.now()

  const profile = shallowRef(null)
  const skills = shallowRef([])
  const projects = shallowRef([])
  const projectsHasMore = ref(false)
  const loadingMoreProjects = ref(false)
  const projectsMoreError = ref('')
  const notice = ref('')
  const noticeTone = ref('')
  const maintenanceNeedsReload = ref(false)
  const projectsNeedsReload = ref(false)

  const activeSkill = shallowRef(null)
  const draftPhoto = ref('')
  const draftPhotoBroken = ref(false)
  const draftExpiryDate = ref('')
  const skillFormError = ref('')
  const skillErrorField = ref('')
  const pickingPhoto = ref(false)
  const submittingSkill = ref(false)

  const pendingProjectConfirm = shallowRef(null)
  const submittingProject = ref(false)
  const busyProjectId = ref(null)

  // Private closure state: revisions, role snapshots, pagination cursors and drafts stay out of view refs.
  let loadedCtx = null
  let loadedOwner = ''
  let loadedRole = null
  let loadedRoleVersion = ''
  let maintenanceRevision = ''
  const skillMetaById = new Map()
  const projectRevisions = new Map()
  const projectMetaById = new Map()
  const seenProjectIds = new Set()
  const seenProjectCursors = new Set()
  let lastProjectId = null
  let nextBeforeId = null
  let loadedProjectPages = 0
  let skillSubmitDraft = null
  let pendingProjectDraft = null
  let operationId = 0
  // The one open native picker. `form` is set only while that picker has the page hidden.
  let photoTask = null

  function dropPhotoTask() {
    const task = photoTask
    photoTask = null
    task?.done(false)
  }

  // The picker hides the page once. Any further hide is a real departure.
  function suspendPhotoTask() {
    const task = photoTask
    if (!task) return
    if (task.hidden || task.draft !== skillSubmitDraft) return dropPhotoTask()
    task.hidden = true
    task.form = {
      photo: draftPhoto.value,
      photoBroken: draftPhotoBroken.value,
      expiryDate: draftExpiryDate.value,
      error: skillFormError.value,
      errorField: skillErrorField.value,
    }
  }

  // Called after a complete fresh read; nothing from before the hide is trusted to authorize.
  function restorePhotoDraft(ctx) {
    const task = photoTask
    if (!task?.form) return
    const { draft, form } = task
    const item = skills.value.find(entry => entry.id === draft.skillId)
    if (draft.owner !== ctx.owner || draft.roleVersion !== ctx.role.role_version ||
        draft.roleStatus !== ctx.role.status || draft.revision !== maintenanceRevision ||
        !item || !matchesDraft(skillMetaById.get(draft.skillId), draft)) {
      dropPhotoTask()
      noticeTone.value = 'warning'
      notice.value = '身份或技能状态已更新，请重新核对后再选择照片'
      return
    }
    task.form = null
    task.draft = skillSubmitDraft = { ...draft, role: ctx.role }
    activeSkill.value = item
    draftPhoto.value = form.photo
    draftPhotoBroken.value = form.photoBroken
    draftExpiryDate.value = form.expiryDate
    skillFormError.value = form.error
    skillErrorField.value = form.errorField
    pickingPhoto.value = true
    settlePhotoTask()
  }

  function settlePhotoTask() {
    const task = photoTask
    // Wait until the picker has answered and its own draft is on screen.
    if (!task?.outcome || task.draft !== skillSubmitDraft) return
    photoTask = null
    pickingPhoto.value = false
    const { draft, outcome, done } = task
    if (!loadedCtx?.current() || draft.role !== loadedRole || draft.role.role_version !== draft.roleVersion ||
        draft.revision !== maintenanceRevision) {
      return done(false)
    }
    done(applyPickedPhoto(outcome))
  }

  function applyPickedPhoto({ failed, errMsg, path }) {
    if (failed) {
      if (!/cancel/i.test(errMsg)) {
        skillErrorField.value = 'photo'
        skillFormError.value = '未能读取照片，请重试'
      }
      return false
    }
    if (!isSafeLocalPhotoPath(path)) {
      skillErrorField.value = 'photo'
      skillFormError.value = '所选图片路径不可用，请重新选择'
      return false
    }
    draftPhoto.value = path
    draftPhotoBroken.value = false
    if (skillErrorField.value === 'photo') {
      skillErrorField.value = ''
      skillFormError.value = ''
    }
    return true
  }

  function clearSkillDraft() {
    dropPhotoTask()
    skillSubmitDraft = null
    activeSkill.value = null
    draftPhoto.value = ''
    draftPhotoBroken.value = false
    draftExpiryDate.value = ''
    skillFormError.value = ''
    skillErrorField.value = ''
    pickingPhoto.value = false
  }

  function clearProjectDraft() {
    pendingProjectDraft = null
    pendingProjectConfirm.value = null
  }

  function reset() {
    operationId += 1
    if (!photoTask?.form) dropPhotoTask()
    loadedCtx = null
    loadedOwner = ''
    loadedRole = null
    loadedRoleVersion = ''
    maintenanceRevision = ''
    skillMetaById.clear()
    projectRevisions.clear()
    projectMetaById.clear()
    seenProjectIds.clear()
    seenProjectCursors.clear()
    lastProjectId = null
    nextBeforeId = null
    loadedProjectPages = 0
    skillSubmitDraft = null
    pendingProjectDraft = null

    profile.value = null
    skills.value = []
    projects.value = []
    projectsHasMore.value = false
    loadingMoreProjects.value = false
    projectsMoreError.value = ''
    notice.value = ''
    noticeTone.value = ''
    maintenanceNeedsReload.value = false
    projectsNeedsReload.value = false

    activeSkill.value = null
    draftPhoto.value = ''
    draftPhotoBroken.value = false
    draftExpiryDate.value = ''
    skillFormError.value = ''
    skillErrorField.value = ''
    pickingPhoto.value = false
    submittingSkill.value = false

    pendingProjectConfirm.value = null
    submittingProject.value = false
    busyProjectId.value = null
  }

  function applyMaintenance(validated, roleStatus) {
    maintenanceRevision = validated.revision
    skillMetaById.clear()
    for (let i = 0; i < validated.skills.length; i += 1) {
      const item = validated.skills[i]
      skillMetaById.set(item.id, item)
    }
    profile.value = projectProfile(validated.profile, roleStatus)
    skills.value = Object.freeze(validated.skills.map(projectSkillItem))
    maintenanceNeedsReload.value = false
  }

  function applyProjectsState({ items, nextBeforeId: nextCursor, lastId, seenIds, seenCursors, pagesRead }) {
    projectRevisions.clear()
    projectMetaById.clear()
    seenProjectIds.clear()
    seenProjectCursors.clear()
    for (const id of seenIds) seenProjectIds.add(id)
    for (const cursor of seenCursors) seenProjectCursors.add(cursor)
    const projected = []
    for (let i = 0; i < items.length; i += 1) {
      const row = items[i]
      projectRevisions.set(row.id, row.revision)
      projectMetaById.set(row.id, {
        id: row.id,
        name: row.name,
        state: row.state,
        accepting: row.accepting,
        blocked: row.blocked,
        can_change: row.can_change,
      })
      projected.push(projectProjectItem(row))
    }
    lastProjectId = lastId
    nextBeforeId = nextCursor
    loadedProjectPages = pagesRead
    projects.value = Object.freeze(projected)
    projectsHasMore.value = nextCursor !== null
    projectsMoreError.value = ''
    projectsNeedsReload.value = false
  }

  async function load(ctx) {
    if (!ctx || typeof ctx.current !== 'function') throw new Error('当前身份不可用，请重新进入')
    if (!ctx.current()) return
    if (!isValidStaffRole(ctx.role) || !nonEmptyText(ctx.owner)) {
      throw new Error('请以有效服务人员身份进入')
    }
    const expectedOwner = ctx.owner
    const expectedRole = ctx.role
    const expectedRoleVersion = ctx.role.role_version
    const op = ++operationId

    const rawMaintenance = await ctx.request(readStaffMaintenance)
    if (op !== operationId || !ctx.current() || ctx.owner !== expectedOwner ||
        ctx.role !== expectedRole || ctx.role.role_version !== expectedRoleVersion) {
      return
    }
    const validatedMaint = validateMaintenancePayload(rawMaintenance)

    const rawProjects = await ctx.request(readStaffProjects)
    if (op !== operationId || !ctx.current() || ctx.owner !== expectedOwner ||
        ctx.role !== expectedRole || ctx.role.role_version !== expectedRoleVersion) {
      return
    }
    const freshSeenIds = new Set()
    const freshSeenCursors = new Set()
    const validatedPage = validateProjectsPage(rawProjects, {
      beforeId: null,
      seenIds: freshSeenIds,
      seenCursors: freshSeenCursors,
      lastId: null,
    })
    if (!validatedPage) throw new Error('项目列表校验失败，请重新加载')

    freshSeenCursors.add(null)
    for (let i = 0; i < validatedPage.items.length; i += 1) {
      freshSeenIds.add(validatedPage.items[i].id)
    }
    loadedCtx = ctx
    loadedOwner = expectedOwner
    loadedRole = expectedRole
    loadedRoleVersion = expectedRoleVersion
    applyMaintenance(validatedMaint, expectedRole.status)
    applyProjectsState({
      items: validatedPage.items,
      nextBeforeId: validatedPage.nextBeforeId,
      lastId: validatedPage.lastId,
      seenIds: freshSeenIds,
      seenCursors: freshSeenCursors,
      pagesRead: 1,
    })
    restorePhotoDraft(ctx)
  }

  const { ready, loading, error, reload, current } = useStaffScope(reset, load, {
    suspend: suspendPhotoTask,
    discard: dropPhotoTask,
  })

  function activeContext() {
    const ctx = current()
    if (!ctx || ctx !== loadedCtx || !ctx.current()) return null
    if (ctx.owner !== loadedOwner || ctx.role !== loadedRole || ctx.role.role_version !== loadedRoleVersion) return null
    if (!isValidStaffRole(ctx.role)) return null
    return ctx
  }

  function isSameActiveContext(ctx, owner, role, roleVersion) {
    return current() === ctx &&
      ctx === loadedCtx &&
      ctx.current() &&
      ctx.owner === owner &&
      ctx.role === role &&
      ctx.role.role_version === roleVersion
  }

  async function safeReload() {
    try {
      await reload()
    } catch {
      // Scope manages error state.
    }
  }

  const busy = computed(() =>
    loadingMoreProjects.value || pickingPhoto.value || submittingSkill.value || submittingProject.value
  )
  const canView = computed(() => Boolean(ready.value && !loading.value && !error.value && profile.value && current()))
  const needsReload = computed(() => maintenanceNeedsReload.value || projectsNeedsReload.value)
  const modalOpen = computed(() => Boolean(activeSkill.value || pendingProjectConfirm.value))
  const statusTitle = computed(() => {
    if (loading.value) return '正在核对服务人员资料…'
    if (error.value) return error.value
    return '当前身份暂不可查看'
  })

  const summary = computed(() => ({
    effectiveSkills: skills.value.filter(item => item.effective).length,
    totalSkills: skills.value.length,
    attentionSkills: skills.value.filter(
      item => !item.effective || item.renewal?.status === 'pending' || item.renewal?.status === 'rejected'
    ).length,
    acceptingProjects: projects.value.filter(item => item.accepting).length,
    loadedProjects: projects.value.length,
    projectsHasMore: projectsHasMore.value,
  }))

  const todayKey = computed(() => beijingTodayKey(now()))
  const draftExpiryParsed = computed(() =>
    draftExpiryDate.value ? beijingDateToExpiresAt(draftExpiryDate.value, now()) : null
  )
  const draftExpiryPast = computed(() => Boolean(draftExpiryParsed.value && !draftExpiryParsed.value.ok))
  const draftExpiryPreview = computed(() =>
    draftExpiryParsed.value?.ok ? '提交为北京时间 ' + draftExpiryParsed.value.displayText : ''
  )

  async function reloadPage() {
    if (submittingSkill.value || submittingProject.value) return
    await safeReload()
  }

  async function loadMoreProjects() {
    const ctx = activeContext()
    if (!ctx || loadingMoreProjects.value || submittingSkill.value || submittingProject.value || pickingPhoto.value) {
      return false
    }
    if (projectsNeedsReload.value || !projectsHasMore.value || nextBeforeId === null || seenProjectCursors.has(nextBeforeId)) {
      return false
    }
    const op = ++operationId
    const cursor = nextBeforeId
    const owner = ctx.owner
    const role = ctx.role
    const roleVersion = ctx.role.role_version
    loadingMoreProjects.value = true
    projectsMoreError.value = ''
    try {
      const raw = await ctx.request(readStaffProjects, cursor)
      if (op !== operationId || !isSameActiveContext(ctx, owner, role, roleVersion) || nextBeforeId !== cursor) {
        return false
      }
      const page = validateProjectsPage(raw, {
        beforeId: cursor,
        seenIds: seenProjectIds,
        seenCursors: seenProjectCursors,
        lastId: lastProjectId,
      })
      if (!page) {
        projectsNeedsReload.value = true
        projectsMoreError.value = '项目分页数据重复或异常，已拒绝合并，请重新加载核对'
        return false
      }
      seenProjectCursors.add(cursor)
      const nextProjected = [...projects.value]
      for (let i = 0; i < page.items.length; i += 1) {
        const row = page.items[i]
        seenProjectIds.add(row.id)
        projectRevisions.set(row.id, row.revision)
        projectMetaById.set(row.id, {
          id: row.id,
          name: row.name,
          state: row.state,
          accepting: row.accepting,
          blocked: row.blocked,
          can_change: row.can_change,
        })
        nextProjected.push(projectProjectItem(row))
      }
      lastProjectId = page.lastId
      nextBeforeId = page.nextBeforeId
      loadedProjectPages += 1
      projects.value = Object.freeze(nextProjected)
      projectsHasMore.value = page.nextBeforeId !== null
      return true
    } catch (err) {
      if (op !== operationId || !isSameActiveContext(ctx, owner, role, roleVersion)) return false
      if (isAuthOrRoleError(err)) {
        loadingMoreProjects.value = false
        await safeReload()
        return false
      }
      if (err?.code === 'invalid_staff_maintenance') {
        projectsNeedsReload.value = true
        projectsMoreError.value = '项目列表异常，请重新加载'
        return false
      }
      projectsMoreError.value = '加载更多项目失败，请重试或重新加载'
      return false
    } finally {
      if (op === operationId && isSameActiveContext(ctx, owner, role, roleVersion)) {
        loadingMoreProjects.value = false
      }
    }
  }

  function openSkillSubmit(skillId) {
    const ctx = activeContext()
    if (!ctx || busy.value || pendingProjectConfirm.value || maintenanceNeedsReload.value) return false
    const meta = skillMetaById.get(skillId)
    const viewItem = skills.value.find(item => item.id === skillId)
    if (!meta || !viewItem || meta.can_submit !== true || meta.enabled !== true ||
        (meta.status !== 1 && meta.status !== 2) || meta.renewal === 'pending' || !meta.requirements ||
        !isRevision(maintenanceRevision)) {
      return false
    }
    clearSkillDraft()
    skillSubmitDraft = {
      skillId: meta.id,
      revision: maintenanceRevision,
      owner: ctx.owner,
      role: ctx.role,
      roleVersion: ctx.role.role_version,
      roleStatus: ctx.role.status,
      status: meta.status,
      renewal: meta.renewal,
      requirements: { ...meta.requirements },
    }
    activeSkill.value = viewItem
    return true
  }

  function closeSkillModal() {
    if (submittingSkill.value) return false
    clearSkillDraft()
    return true
  }

  async function chooseSkillPhoto() {
    const ctx = activeContext()
    const draft = skillSubmitDraft
    if (!ctx || !draft || pickingPhoto.value || submittingSkill.value || submittingProject.value ||
        loadingMoreProjects.value || maintenanceNeedsReload.value) {
      return false
    }
    if (draft.owner !== ctx.owner || draft.role !== ctx.role || draft.roleVersion !== ctx.role.role_version ||
        draft.revision !== maintenanceRevision) {
      clearSkillDraft()
      noticeTone.value = 'warning'
      notice.value = '技能状态已更新，请重新核对后再选择照片'
      return false
    }
    if (typeof uni === 'undefined' || typeof uni.chooseMedia !== 'function') {
      skillErrorField.value = 'photo'
      skillFormError.value = '当前环境不支持选择图片'
      return false
    }
    let done
    const applied = new Promise(resolve => { done = resolve })
    const task = { draft, done, hidden: false, form: null, outcome: null }
    photoTask = task
    pickingPhoto.value = true
    let outcome
    try {
      const result = await uni.chooseMedia({
        count: 1,
        mediaType: ['image'],
        sourceType: ['album', 'camera'],
      })
      outcome = { path: result?.tempFiles?.[0]?.tempFilePath }
    } catch (err) {
      outcome = { failed: true, errMsg: err?.errMsg || '' }
    }
    // A dropped task already resolved `applied` with false.
    if (photoTask === task) {
      task.outcome = outcome
      settlePhotoTask()
    }
    return applied
  }

  function clearSkillPhoto() {
    if (!skillSubmitDraft || pickingPhoto.value || submittingSkill.value) return false
    draftPhoto.value = ''
    draftPhotoBroken.value = false
    if (skillErrorField.value === 'photo') {
      skillErrorField.value = ''
      skillFormError.value = ''
    }
    return true
  }

  function markDraftPhotoBroken() {
    if (draftPhoto.value) draftPhotoBroken.value = true
  }

  function setSkillExpiry(value) {
    if (!skillSubmitDraft || submittingSkill.value) return false
    draftExpiryDate.value = typeof value === 'string' ? value.trim() : ''
    if (skillErrorField.value === 'expiry') {
      skillErrorField.value = ''
      skillFormError.value = ''
    }
    return true
  }

  function clearSkillExpiry() {
    if (!skillSubmitDraft || submittingSkill.value) return false
    draftExpiryDate.value = ''
    if (skillErrorField.value === 'expiry') {
      skillErrorField.value = ''
      skillFormError.value = ''
    }
    return true
  }

  async function submitSkill() {
    const ctx = activeContext()
    const draft = skillSubmitDraft
    if (!ctx || !draft || submittingSkill.value || submittingProject.value ||
        loadingMoreProjects.value || pickingPhoto.value || maintenanceNeedsReload.value) {
      return false
    }
    const latestMeta = skillMetaById.get(draft.skillId)
    if (draft.owner !== ctx.owner || draft.role !== ctx.role || draft.roleVersion !== ctx.role.role_version ||
        draft.revision !== maintenanceRevision || !matchesDraft(latestMeta, draft)) {
      clearSkillDraft()
      noticeTone.value = 'warning'
      notice.value = '技能状态已更新，请重新核对后再提交'
      return false
    }

    const req = draft.requirements
    const photo = draftPhoto.value
    if (req.proof_required && !photo) {
      skillErrorField.value = 'photo'
      skillFormError.value = '请先选择证明图片'
      return false
    }
    if (photo && !isSafeLocalPhotoPath(photo)) {
      skillErrorField.value = 'photo'
      skillFormError.value = '所选证明图片不可用，请重新选择'
      return false
    }

    const expiryRaw = draftExpiryDate.value.trim()
    let expiresAtIso = ''
    if (req.expiry_required && !expiryRaw) {
      skillErrorField.value = 'expiry'
      skillFormError.value = '请选择有效期日期'
      return false
    }
    if (expiryRaw) {
      const parsed = beijingDateToExpiresAt(expiryRaw, now())
      if (!parsed.ok) {
        skillErrorField.value = 'expiry'
        skillFormError.value = parsed.reason === 'past'
          ? '有效期需不早于今日（北京时间），请重新选择'
          : '有效期日期无效，请重新选择'
        return false
      }
      expiresAtIso = parsed.iso
    }

    // Build exact input contract: omit every optional field unless supplied/applicable.
    const input = { revision: draft.revision, skill_id: draft.skillId }
    if (!req.review_required) input.effective = true
    if (expiresAtIso) input.expires_at = expiresAtIso
    if (photo) input.photo = photo

    const op = ++operationId
    const owner = ctx.owner
    const role = ctx.role
    const roleVersion = ctx.role.role_version
    skillErrorField.value = ''
    skillFormError.value = ''
    notice.value = ''
    noticeTone.value = ''
    submittingSkill.value = true

    try {
      const rawReceipt = await ctx.request(submitStaffSkill, input)
      if (op !== operationId || !isSameActiveContext(ctx, owner, role, roleVersion)) return false

      let validatedReceipt = null
      try {
        validatedReceipt = validateSkillReceipt(rawReceipt, draft)
      } catch {
        validatedReceipt = null
      }
      clearSkillDraft()

      if (!validatedReceipt) {
        await rereadMaintenanceAfterSkillWrite(ctx, owner, role, roleVersion, op, {
          kind: 'ambiguous',
          draft,
        })
        return false
      }
      await rereadMaintenanceAfterSkillWrite(ctx, owner, role, roleVersion, op, {
        kind: 'saved',
        draft,
        receipt: validatedReceipt.receipt,
        receiptItem: validatedReceipt.item,
      })
      return true
    } catch (err) {
      if (op !== operationId || !isSameActiveContext(ctx, owner, role, roleVersion)) return false
      if (isAuthOrRoleError(err)) {
        clearSkillDraft()
        submittingSkill.value = false
        await safeReload()
        return false
      }
      const statusCode = err?.statusCode
      const kind = statusCode === 409
        ? 'conflict'
        : err?.code === 'confirmation_required'
          ? 'session_refreshed'
          : (statusCode === 400 || statusCode === 422)
            ? 'validation'
            : 'ambiguous'
      await rereadMaintenanceAfterSkillWrite(ctx, owner, role, roleVersion, op, { kind, draft })
      return false
    } finally {
      if (op === operationId && isSameActiveContext(ctx, owner, role, roleVersion)) {
        submittingSkill.value = false
      }
    }
  }

  async function rereadMaintenanceAfterSkillWrite(ctx, owner, role, roleVersion, op, outcome) {
    try {
      const rawFresh = await ctx.request(readStaffMaintenance)
      if (op !== operationId || !isSameActiveContext(ctx, owner, role, roleVersion)) return
      const fresh = validateMaintenancePayload(rawFresh)
      const freshItem = fresh.skills.find(entry => entry.id === outcome.draft.skillId)
      applyMaintenance(fresh, role.status)

      if (outcome.kind === 'saved') {
        if (fresh.revision === outcome.receipt.revision && sameSkillSnapshot(freshItem, outcome.receiptItem)) {
          if (!outcome.draft.requirements.review_required) {
            const expMs = freshItem.expires_at ? parseIsoUtcMs(freshItem.expires_at) : null
            noticeTone.value = 'success'
            notice.value = '已提交「' + freshItem.name + '」，当前已生效' +
              (expMs !== null ? '，有效期至 ' + localTime(expMs) : '')
          } else if (freshItem.renewal === 'pending') {
            noticeTone.value = 'info'
            notice.value = '已提交「' + freshItem.name + '」续审材料，当前待审核；通过前保留原状态与有效期'
          } else {
            noticeTone.value = 'info'
            notice.value = '已提交「' + freshItem.name + '」审核材料，当前待审核，通过并生效后可用于接单'
          }
        } else {
          noticeTone.value = 'warning'
          notice.value = '提交已返回，但最新技能状态已有变化，请以当前显示为准'
        }
        return
      }

      const canKeepForm = outcome.kind === 'validation' &&
        skillSubmitDraft === outcome.draft &&
        fresh.revision === outcome.draft.revision &&
        freshItem &&
        freshItem.can_submit &&
        freshItem.status === outcome.draft.status &&
        freshItem.renewal === outcome.draft.renewal &&
        sameRequirements(freshItem.requirements, outcome.draft.requirements)

      if (canKeepForm) {
        skillFormError.value = '提交内容未通过校验，请核对证明图片或有效期后重新提交'
        return
      }

      clearSkillDraft()
      noticeTone.value = 'warning'
      if (outcome.kind === 'conflict') {
        notice.value = '资料版本或状态已变化，本次提交未生效，已刷新最新技能状态'
      } else if (outcome.kind === 'session_refreshed') {
        notice.value = '登录状态已恢复，本次提交未自动重发，已刷新最新状态请核对'
      } else if (outcome.kind === 'validation') {
        notice.value = '提交内容未通过校验且状态已变化，已刷新最新技能状态请核对'
      } else {
        notice.value = '提交结果未获确认，未自动重试，已刷新最新技能状态请核对'
      }
    } catch (err) {
      if (op !== operationId || !isSameActiveContext(ctx, owner, role, roleVersion)) return
      clearSkillDraft()
      if (isAuthOrRoleError(err)) {
        submittingSkill.value = false
        await safeReload()
        return
      }
      maintenanceNeedsReload.value = true
      noticeTone.value = 'warning'
      notice.value = outcome.kind === 'saved'
        ? '提交回执已返回，但暂时无法重新核对最新状态，请重新加载确认'
        : '提交未获确认且暂时无法刷新最新状态，请先重新加载核对'
    }
  }

  function requestProjectPreference(projectId) {
    const ctx = activeContext()
    if (!ctx || busy.value || activeSkill.value || projectsNeedsReload.value) return false
    const meta = projectMetaById.get(projectId)
    const origRev = projectRevisions.get(projectId)
    // Rely strictly on official can_change and blocked flags; never infer eligibility.
    if (!meta || meta.can_change !== true || meta.blocked !== false || !isRevision(origRev)) {
      return false
    }
    const targetAccepting = !meta.accepting
    pendingProjectDraft = {
      id: meta.id,
      name: meta.name,
      state: meta.state,
      fromAccepting: meta.accepting,
      targetAccepting,
      originalRevision: origRev,
      owner: ctx.owner,
      role: ctx.role,
      roleVersion: ctx.role.role_version,
    }
    pendingProjectConfirm.value = Object.freeze({
      id: meta.id,
      name: meta.name,
      stateLabel: meta.state === 'selling' ? '项目在售' : '项目已停售',
      fromLabel: meta.accepting ? '愿意接新单' : '暂不接新单',
      targetLabel: targetAccepting ? '愿意接新单' : '暂不接新单',
    })
    return true
  }

  function cancelProjectConfirm() {
    if (submittingProject.value) return false
    clearProjectDraft()
    return true
  }

  async function rereadProjectsUpTo(ctx, targetId, minPages, op, owner, role, roleVersion) {
    const maxPages = Math.max(minPages + 1, MAX_REREAD_PAGES)
    const freshSeenIds = new Set()
    const freshSeenCursors = new Set()
    const allItems = []
    let cursor = null
    let lastId = null
    let pagesRead = 0
    let foundRow = null

    try {
      while (pagesRead < maxPages) {
        const raw = cursor === null
          ? await ctx.request(readStaffProjects)
          : await ctx.request(readStaffProjects, cursor)
        if (op !== operationId || !isSameActiveContext(ctx, owner, role, roleVersion)) {
          return { aborted: true }
        }
        const page = validateProjectsPage(raw, {
          beforeId: cursor,
          seenIds: freshSeenIds,
          seenCursors: freshSeenCursors,
          lastId,
        })
        if (!page) return { ok: false, authError: false }
        freshSeenCursors.add(cursor)
        for (let i = 0; i < page.items.length; i += 1) {
          const row = page.items[i]
          freshSeenIds.add(row.id)
          allItems.push(row)
          if (row.id === targetId) foundRow = row
        }
        lastId = page.lastId
        cursor = page.nextBeforeId
        pagesRead += 1
        if (cursor === null) break
        if (pagesRead >= minPages && (foundRow !== null || (lastId !== null && lastId < targetId))) break
      }
      return {
        ok: true,
        items: allItems,
        nextBeforeId: cursor,
        lastId,
        seenIds: freshSeenIds,
        seenCursors: freshSeenCursors,
        pagesRead,
        foundRow,
      }
    } catch (err) {
      if (op !== operationId || !isSameActiveContext(ctx, owner, role, roleVersion)) {
        return { aborted: true }
      }
      return { ok: false, authError: isAuthOrRoleError(err) }
    }
  }

  async function confirmProjectPreference() {
    const ctx = activeContext()
    const draft = pendingProjectDraft
    if (!ctx || !draft || submittingProject.value || submittingSkill.value ||
        loadingMoreProjects.value || pickingPhoto.value || projectsNeedsReload.value) {
      return false
    }
    const latestMeta = projectMetaById.get(draft.id)
    const latestRev = projectRevisions.get(draft.id)
    if (draft.owner !== ctx.owner || draft.role !== ctx.role || draft.roleVersion !== ctx.role.role_version ||
        !latestMeta || latestMeta.can_change !== true || latestMeta.blocked !== false ||
        latestMeta.accepting !== draft.fromAccepting || latestRev !== draft.originalRevision) {
      clearProjectDraft()
      noticeTone.value = 'warning'
      notice.value = '项目状态已变化，请重新核对后再修改'
      return false
    }

    // Consume draft synchronously to prevent duplicate submissions.
    clearProjectDraft()
    const op = ++operationId
    const owner = ctx.owner
    const role = ctx.role
    const roleVersion = ctx.role.role_version
    const minPages = Math.max(1, loadedProjectPages)
    notice.value = ''
    noticeTone.value = ''
    projectsMoreError.value = ''
    submittingProject.value = true
    busyProjectId.value = draft.id

    try {
      const receipt = await ctx.request(setStaffProjectPreference, {
        id: draft.id,
        revision: draft.originalRevision,
        accepting: draft.targetAccepting,
      })
      if (op !== operationId || !isSameActiveContext(ctx, owner, role, roleVersion)) return false

      const validReceipt = validateProjectRow(receipt)
      const receiptMatches = Boolean(
        validReceipt &&
        validReceipt.id === draft.id &&
        validReceipt.accepting === draft.targetAccepting &&
        validReceipt.can_change === true &&
        validReceipt.blocked === false &&
        validReceipt.revision !== draft.originalRevision
      )

      const reread = await rereadProjectsUpTo(ctx, draft.id, minPages, op, owner, role, roleVersion)
      if (reread.aborted) return false
      if (!reread.ok) {
        if (reread.authError) {
          submittingProject.value = false
          busyProjectId.value = null
          await safeReload()
          return false
        }
        projectsNeedsReload.value = true
        noticeTone.value = 'warning'
        notice.value = receiptMatches
          ? '偏好修改回执已返回，但重新读取项目列表核对失败，请重新加载确认'
          : '修改结果未获确认且重新读取项目列表失败，请重新加载确认'
        return receiptMatches
      }

      applyProjectsState(reread)
      const found = reread.foundRow
      if (!receiptMatches) {
        noticeTone.value = 'warning'
        notice.value = '修改回执状态异常，已重新读取项目列表，请以当前显示为准'
        return false
      }
      if (!found && reread.nextBeforeId !== null) {
        noticeTone.value = 'warning'
        notice.value = '已刷新前部项目列表，暂未定位到原项目，请继续加载或重新核对'
      } else if (!found) {
        noticeTone.value = 'warning'
        notice.value = '已重新读取项目列表，未找到原项目记录，请以当前列表为准'
      } else if (found.blocked) {
        noticeTone.value = 'warning'
        notice.value = '已重新读取项目列表，「' + found.name + '」当前已被平台限制，个人不可自行解除，请以当前显示为准'
      } else if (found.accepting !== draft.targetAccepting) {
        noticeTone.value = 'warning'
        notice.value = '已重新读取项目列表，「' + found.name + '」的接单意愿与本次提交不一致，请以当前显示为准'
      } else if (found.revision !== validReceipt.revision || found.can_change !== validReceipt.can_change ||
                 found.state !== validReceipt.state) {
        noticeTone.value = 'warning'
        notice.value = '已重新读取项目列表，「' + found.name + '」状态或版本又有变化，请以当前显示为准'
      } else {
        noticeTone.value = 'success'
        notice.value = '已更新「' + found.name + '」的接单意愿为' +
          (found.accepting ? '愿意接新单' : '暂不接新单') + '（仅影响新单偏好）'
      }
      return true
    } catch (err) {
      if (op !== operationId || !isSameActiveContext(ctx, owner, role, roleVersion)) return false
      if (isAuthOrRoleError(err)) {
        submittingProject.value = false
        busyProjectId.value = null
        await safeReload()
        return false
      }
      const reread = await rereadProjectsUpTo(ctx, draft.id, minPages, op, owner, role, roleVersion)
      if (reread.aborted) return false
      if (!reread.ok) {
        if (reread.authError) {
          submittingProject.value = false
          busyProjectId.value = null
          await safeReload()
          return false
        }
        projectsNeedsReload.value = true
        noticeTone.value = 'warning'
        notice.value = '修改结果未获确认且暂时无法刷新项目列表，请先重新加载核对'
        return false
      }
      applyProjectsState(reread)
      noticeTone.value = 'warning'
      if (err?.statusCode === 409) {
        notice.value = '项目状态或版本已变化，本次偏好修改未生效，已刷新最新列表'
      } else if (err?.code === 'confirmation_required') {
        notice.value = '登录状态已恢复，本次修改未自动重发，已刷新最新列表请核对'
      } else if (err?.statusCode === 400 || err?.statusCode === 422) {
        notice.value = '当前项目暂不支持此次修改，已刷新最新列表请核对'
      } else {
        notice.value = '修改结果未获确认，未自动重试，已刷新最新列表请核对'
      }
      return false
    } finally {
      if (op === operationId && isSameActiveContext(ctx, owner, role, roleVersion)) {
        submittingProject.value = false
        busyProjectId.value = null
      }
    }
  }

  return {
    ready,
    loading,
    error,
    canView,
    statusTitle,
    needsReload,
    busy,
    modalOpen,
    profile,
    summary,
    skills,
    projects,
    projectsHasMore,
    loadingMoreProjects,
    projectsMoreError,
    notice,
    noticeTone,
    maintenanceNeedsReload,
    projectsNeedsReload,
    activeSkill,
    draftPhoto,
    draftPhotoBroken,
    draftExpiryDate,
    draftExpiryPreview,
    draftExpiryPast,
    todayKey,
    skillFormError,
    skillErrorField,
    pickingPhoto,
    submittingSkill,
    pendingProjectConfirm,
    submittingProject,
    busyProjectId,
    reloadPage,
    loadMoreProjects,
    openSkillSubmit,
    closeSkillModal,
    chooseSkillPhoto,
    clearSkillPhoto,
    markDraftPhotoBroken,
    setSkillExpiry,
    clearSkillExpiry,
    submitSkill,
    requestProjectPreference,
    cancelProjectConfirm,
    confirmProjectPreference,
  }
}
