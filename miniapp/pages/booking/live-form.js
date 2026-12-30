import { computed, reactive, ref, shallowRef, watch } from 'vue'
import { onLoad, onShow, onHide, onUnload } from '@dcloudio/uni-app'
import { configurationStatus } from '@/store/app-configuration.js'
import { serviceAreas, refreshServiceAreas, savingArea, confirmBrowsing } from '@/store/areas.js'
import { asBuyer, currentBuyerRole, isSessionAppCurrent, profile, readProfile, readSessionRole, signedIn, unverifiedRenewals } from '@/store/session.js'
import { checkAppAccess } from '@/utils/app-access.js'
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { readService } from '@/request/services.js'
import { readPatientDirectory } from '@/request/patients.js'
import { readAppointmentOptions, previewAppointment, submitAppointment } from '@/request/appointment-intake.js'
import { familyHint } from '@/utils/family-hint.js'
import { formatMinutes, serviceDuration } from '@/utils/catalog.js'
import { openBookingPlace } from './place-link.js'
import { bookingCalendar } from './live-time.js'
import { bookingKey, checkoutPlans, currency, trialView, verifiedPreview, initialReceipt } from './live-checkout.js'

const positive = n => Number.isSafeInteger(n) && n > 0
const id = s => typeof s === 'string' && /^[1-9]\d*$/.test(s) && positive(Number(s)) ? Number(s) : null
const text = (s, max) => typeof s === 'string' && !!s.trim() && !s.includes('\0') && [...s.trim()].length <= max
const phone = s => text(s, 30) && /^\+?\d[\d ()-]*\d$/.test(s.trim()) && /^\d{5,15}$/.test(s.replace(/\D/g, ''))
const contact = (name, number) => ({ name: name.trim(), phone: number.trim() })
const blank = () => ({ patientId: null, contact: '', phone: '', emergency: '', emergencyPhone: '',
  reuse: false, start: 0, location: '', item: null, price: null, days: null, region: '' })

function checkedPlace(next, home) {
  if (!next || !text(next.label, 650)) return null
  const { hospital_id, hospital_name, address, label } = next
  if ([hospital_id, hospital_name, address].filter(v => v !== null).length !== 1) return null
  if (home ? !text(address, 500) : !(positive(hospital_id) || text(hospital_name, 100))) return null
  return { hospital_id, hospital_name, address, label }
}

function serviceView(item) {
  const extra = item.overtime
  const overtime = extra ? '加时每' + formatMinutes(extra.unitMinutes) + ' ' + currency(extra.unitCents) + '，需双方确认后另付' : ''
  const terms = [item.included && '包含' + item.included, item.excluded && '不包含' + item.excluded,
    item.notice, overtime, item.feeNotice].filter(Boolean).join(' · ')
  return { id: item.id, version: item.version, name: item.name, photo: item.coverUrl,
    minutes: item.durationMinutes, lead: item.advanceMinutes, locationType: item.locationType,
    summary: item.intro || formatMinutes(item.durationMinutes), terms }
}

export function useBookingForm() {
  const d = reactive(blank())
  const ready = ref(false), busy = ref(false), message = ref(''), panel = ref(''), dismiss = ref(false)
  const blocked = ref(''), failed = ref(false)
  const receipt = shallowRef(null), unknown = ref(false), overlaps = shallowRef([])
  const finished = () => unknown.value || !!receipt.value
  const statusText = computed(() => blocked.value || receipt.value?.title ||
    (unknown.value ? '提交结果未确认，请先查看我的订单，勿重复提交' : failed.value ? '预约资料暂不可用，请重新加载' : '正在核对预约资料…'))
  const patients = shallowRef([])
  const patient = computed(() => patients.value.find(p => p.id === d.patientId))
  const patientLabel = computed(() => patient.value?.label || '')
  const home = computed(() => d.item?.locationType === 'home')
  const attempted = ref(false), checkedPhone = ref(false), checkedCare = ref(false)
  const urgent = ref(false), reviewed = ref(false)
  const trial = shallowRef(null), estimate = shallowRef(null)
  const total = computed(() => estimate.value || { reason: '费用待核对' })
  const planDisplay = computed(() => estimate.value?.label || '请选择结算方式')
  const notice = computed(() => d.item?.terms || '')
  const valid = computed(() => ready.value && signedIn.value && configurationStatus.value === 'ready')
  const renewal = unverifiedRenewals.value
  let serviceId, areaId, scope, owner = profile.value?.user_no, role = currentBuyerRole()
  let visible = false, epoch = 0, placeVisit = null, selected = null, saved = null
  let plans = [], draft = null, proof = null
  let submitting = false, warning = null
  const times = bookingCalendar(d, panel, available)
  const emergencyError = computed(() => {
    if (!urgent.value || d.reuse) return ''
    if (!text(d.emergency, 100)) return '请填写紧急联系人或沿用本单联系人'
    if (!phone(d.emergencyPhone)) return '请填写有效的紧急电话'
    return ''
  })
  const issues = computed(() => {
    const errors = {}
    if (!patient.value) errors.patient = '请明确选择服务对象'
    if (!text(d.contact, 100)) errors.contact = '请填写本单联系人，最多 100 字'
    if (!phone(d.phone)) errors.phone = '请填写有效的联系电话'
    if (!d.location) errors.location = home.value ? '请填写本次地址' : '请选择就诊医院'
    const window = times.limit.value
    if (!d.start || window.reason || d.start < window.earliest || d.start >= window.end) {
      errors.time = window.reason || '请重新选择服务时间'
    }
    if (urgent.value && (!checkedCare.value || emergencyError.value)) errors.emergency = emergencyError.value || '请确认紧急联系人'
    return errors
  })
  const firstIssue = computed(() => Object.values(issues.value)[0])
  const errors = computed(() => attempted.value ? issues.value : {})
  const fieldWarnings = computed(() => ({ ...errors.value, phone: attempted.value || checkedPhone.value ? issues.value.phone : '' }))

  function resetQuote() {
    plans = []
    warning = null
    overlaps.value = []
    draft = proof = trial.value = estimate.value = null
    reviewed.value = false
  }
  function closePanel() {
    if (busy.value) return
    panel.value = ''
    dismiss.value = false
    trial.value = null
    warning = null
    overlaps.value = []
    plans = []
  }
  function hide() {
    epoch++
    if (submitting) unknown.value = true
    submitting = false
    ready.value = busy.value = attempted.value = checkedPhone.value = false
    message.value = ''
    resetQuote()
    closePanel()
    if (finished()) selected = saved = placeVisit = null
    else if (d.item) saved = { form: { ...d }, person: patient.value, urgent: urgent.value, checked: checkedCare.value }
    Object.assign(d, blank())
    patients.value = []
    urgent.value = checkedCare.value = false
  }
  function stop(reason) {
    hide()
    receipt.value = null
    blocked.value = reason + (unknown.value ? '。提交结果未确认，请先核对原预约' : '')
    failed.value = false
    selected = placeVisit = saved = owner = role = null
  }
  function allowed() {
    if (blocked.value) return false
    if (!isSessionAppCurrent()) stop('应用已切换，请重新打开小程序')
    else if (!signedIn.value || renewal !== unverifiedRenewals.value || (owner && owner !== profile.value?.user_no)) {
      stop('登录状态已变化，请重新进入')
    } else if (configurationStatus.value === 'disabled') stop('当前入口不可用')
    else if (role && configurationStatus.value === 'ready' && role !== currentBuyerRole()) stop('身份已变化，请重新进入')
    else if (savingArea.value || confirmBrowsing.value || (areaId && serviceAreas.value && serviceAreas.value.id !== areaId)) {
      stop('服务地区已变化，请返回重选')
    }
    return !blocked.value
  }
  function current(ticket) {
    return visible && ticket === epoch && allowed()
  }
  function active() {
    return visible && allowed() && valid.value && role === currentBuyerRole() && scope === serviceAreas.value
  }
  function available() {
    return active() && !busy.value && !dismiss.value && !finished()
  }
  watch([signedIn, () => profile.value?.user_no, unverifiedRenewals, configurationStatus, serviceAreas, savingArea, confirmBrowsing], () => {
    if (allowed() && ready.value && (configurationStatus.value !== 'ready' || scope !== serviceAreas.value)) {
      hide()
      failed.value = !finished()
    }
  }, { flush: 'sync' })
  watch(() => [d.patientId, d.contact, d.phone, d.location, d.start, d.emergency, d.emergencyPhone, d.reuse], () => {
    if (!ready.value) return
    resetQuote()
    if (['确认预约信息', '结算方式', '可能重复预约'].includes(panel.value)) panel.value = ''
    message.value = ''
  }, { flush: 'sync' })
  watch(() => [d.emergency, d.emergencyPhone, d.reuse, d.reuse && d.contact, d.reuse && d.phone], () => {
    if (ready.value) checkedCare.value = false
  }, { flush: 'sync' })
  onLoad((q = {}) => {
    serviceId = id(q?.id)
    areaId = id(q?.area)
    if (!serviceId || !areaId || Object.keys(q).sort().join(',') !== 'area,id') stop('请从当前地区的服务项目进入')
  })
  onShow(() => {
    visible = true
    placeVisit = null
    return reload()
  })
  onHide(() => {
    visible = false
    if (receipt.value) stop('预约已提交，请在我的订单中查看')
    else hide()
  })
  onUnload(() => { visible = false; stop('页面已关闭') })

  async function reload() {
    if (!visible || !serviceId || !areaId || !allowed() || busy.value || finished()) return
    hide()
    failed.value = false
    const ticket = epoch
    try {
      await checkAppAccess()
      if (!current(ticket)) return
      if (configurationStatus.value !== 'ready') throw Error()
      if (!owner) await readProfile()
      if (!current(ticket)) return
      owner = profile.value?.user_no
      if (!owner) throw Error()
      const buyer = currentBuyerRole() || await readSessionRole()
      if (!current(ticket)) return
      if (buyer.role !== 'user' || buyer !== currentBuyerRole()) return stop('请以用户身份重新进入')
      role = buyer
      if (!serviceAreas.value) await refreshServiceAreas()
      if (!current(ticket)) return
      const snapshot = serviceAreas.value
      const area = snapshot?.areas.find(row => row.id === areaId)
      if (!area || snapshot.id !== areaId || snapshot.needsSelection) throw Error()
      const { item, maxDays } = await asBuyer(role, readService, { id: serviceId, areaId })
      if (!current(ticket)) return
      if (snapshot !== serviceAreas.value) throw Error()
      if (item.version === undefined || !maxDays || maxDays > 99999) return stop('项目版本或预约日期尚未确认，请返回重选')
      if (!item.requiresPresence) return stop('此项目的办理资料尚未接通，请返回重选')
      const directory = await asBuyer(role, readPatientDirectory)
      if (!current(ticket)) return
      if (snapshot !== serviceAreas.value || directory.owner !== owner || directory.items.some(p => Object.is(p.version, -0))) throw Error()
      scope = snapshot
      patients.value = directory.items.map(p => ({ id: p.id, version: p.version, label: p.name + ' · ' + familyHint(p, directory.items) }))
      const previous = saved
      saved = null
      if (previous) {
        const before = previous.form
        const same = before.item.version === item.version && before.price === item.priceCents &&
          before.item.locationType === item.locationType && before.days === maxDays && before.region === area.path
        if (same) {
          Object.assign(d, before)
          urgent.value = previous.urgent
          checkedCare.value = previous.checked
          if (previous.person && patient.value?.version !== previous.person.version) {
            clearPatient()
            message.value = '家庭档案已变化，请重新选择服务对象'
          }
        } else {
          selected = null
          message.value = '项目或预约条件已变化，请重新填写并核对费用'
        }
      }
      Object.assign(d, { item: serviceView(item), price: item.priceCents, days: maxDays, region: area.path, location: selected?.label || '' })
      times.refreshTime()
      ready.value = true
    } catch (error) {
      if (!current(ticket)) return
      if (error?.statusCode === 404 || error?.statusCode === 403) return stop('预约资料不可用，请返回重选')
      failed.value = true
    }
  }

  function clearPatient() {
    Object.assign(d, { patientId: null, emergency: '', emergencyPhone: '', reuse: false })
    checkedCare.value = false
    resetQuote()
  }
  function family() {
    if (available()) panel.value = '选择服务对象'
  }
  function selectPatient(person) {
    if (!available() || panel.value !== '选择服务对象' || !patients.value.includes(person)) return
    if (d.patientId && d.patientId !== person.id) clearPatient()
    d.patientId = person.id
    closePanel()
  }
  function location() {
    if (!available() || placeVisit) return
    const visit = {}
    placeVisit = visit
    const started = openBookingPlace({ owner, role, areaId, home: home.value, selected: selected && { ...selected } }, next => {
      if (visit !== placeVisit || !allowed() || currentBuyerRole() !== role || serviceAreas.value?.id !== areaId) return
      placeVisit = null
      const place = checkedPlace(next, (saved?.form.item || d.item)?.locationType === 'home')
      if (!place) return
      resetQuote()
      selected = place
      if (ready.value) d.location = place.label
    })
    if (!started) {
      placeVisit = null
      message.value = '暂时无法打开地点选择，请重试'
    }
  }
  function care() {
    if (available() && urgent.value) panel.value = '本次照护'
  }
  function saveCare() {
    if (!available() || !urgent.value || panel.value !== '本次照护') return
    checkedCare.value = true
    if (!emergencyError.value) closePanel()
  }

  function values() {
    times.refreshTime()
    if (!active() || firstIssue.value || !selected || selected.label !== d.location) return null
    const person = contact(d.contact, d.phone)
    return {
      service_id: serviceId, service_version: d.item.version, patient_id: patient.value.id, patient_version: patient.value.version,
      area_id: areaId, hospital_id: selected.hospital_id, hospital_name: selected.hospital_name, address: selected.address,
      at: new Date(d.start).toISOString(), selected_skill_ids: [], requested_taker_id: null, contact: person,
      emergency_contact: urgent.value ? (d.reuse ? person : contact(d.emergency, d.emergencyPhone)) : null,
      accept_coordination: false,
    }
  }
  function warn(text) {
    message.value = text
    panel.value = '请核对预约'
  }
  function handleError(error, input) {
    const duplicate = error.code === 'duplicate_appointment' && error.statusCode === 409 &&
      error.duplicates?.length && error.duplicate?.key === input.key && !input.duplicate && sameDraft(input)
    resetQuote()
    if (duplicate) {
      // 旧键及重复确认只留在本页内存。只有明确另约才带原凭据换键再试算。
      warning = { values: input.values, duplicate: error.duplicate }
      overlaps.value = error.duplicates.map(row => row.number)
      panel.value = '可能重复预约'
    } else if (error.statusCode === 422 && error.code === 'emergency_contact_required') {
      urgent.value = true
      checkedCare.value = false
      message.value = '该项目需要紧急联系人，请确认后重新试算'
      panel.value = '本次照护'
    } else if (error.statusCode === 422 && error.code === 'mobile_verification_required') warn('请先验证下单账号的手机号，再重新试算')
    else if (error.statusCode === 409 && error.code === 'coordination_available') warn('该时段暂时无人可接，请改选服务时间')
    else if (error.statusCode === 409 && error.code === 'duplicate_appointment') warn('已有预约时间重叠，请先核对原单')
    else if (error.statusCode === 409 && error.code === 'appointment_unavailable') warn('请先到「我的订单」核对同一时段的预约，再检查预约条件和结算方式后重新试算')
    else if (error.statusCode === 403 || error.statusCode === 404) stop('预约条件已变化，请返回重选')
    else warn('未能确认预约条件或费用，请核对资料后重新试算')
  }
  function sameDraft(input) {
    return input === draft && JSON.stringify(input.values) === JSON.stringify(values())
  }
  function openPlans() {
    return loadPlans(null)
  }
  function bookAnother() {
    if (!available() || panel.value !== '可能重复预约' || !warning) return
    return loadPlans(warning)
  }
  async function loadPlans(prior) {
    if (!available()) return
    attempted.value = true
    const data = values()
    if (!data) return warn(firstIssue.value || '请重新核对预约资料')
    resetQuote()
    const key = bookingKey()
    if (prior && (prior.duplicate.key === key || JSON.stringify(prior.values) !== JSON.stringify(data))) {
      return warn('预约资料已变化，请重新核对')
    }
    const input = { owner, key, values: data, duplicate: prior?.duplicate || null }
    draft = input
    const ticket = epoch
    busy.value = true
    message.value = panel.value = ''
    try {
      const response = await asBuyer(role, readAppointmentOptions, input)
      if (!current(ticket)) return
      if (!sameDraft(input)) return warn('资料或时间已变化，请重新试算')
      plans = checkoutPlans(response, d.price)
      if (!plans.length) return warn('本次暂无可用的结算方式，请重新核对项目')
      trial.value = trialView(plans)
      panel.value = '结算方式'
    } catch (error) {
      if (current(ticket) && draft === input) handleError(error, input)
    } finally {
      if (ticket === epoch) busy.value = false
    }
  }
  function choosePlan(option) {
    if (!available() || !trial.value?.choices.includes(option) || option.reason) return
    trial.value = trialView(plans, plans.find(p => p.id === option.id))
  }
  function togglePoints() {
    if (!available() || !trial.value?.canToggle) return
    trial.value = trialView(plans, plans.find(p => p.id === trial.value.total.id), !trial.value.usePoints)
  }
  async function savePlan() {
    if (!available() || panel.value !== '结算方式' || !trial.value || trial.value.total.reason) return
    const selectedPlan = plans.find(p => p.id === trial.value.total.id)
    const entry = trial.value.usePoints ? selectedPlan?.points : selectedPlan?.base
    const input = draft
    if (!entry?.quote || !input || !sameDraft(input)) return warn('请重新核对预约资料')
    const ticket = epoch
    busy.value = true
    try {
      const result = await asBuyer(role, previewAppointment, input, entry.selection)
      if (!current(ticket)) return
      if (!sameDraft(input)) return warn('资料或时间已变化，请重新试算')
      estimate.value = verifiedPreview(result, entry, selectedPlan.id)
      proof = result
      plans = []
      trial.value = null
      panel.value = secondAppearance.value ? '费用明细' : '确认预约信息'
    } catch (error) {
      if (current(ticket) && draft === input) handleError(error, input)
    } finally {
      if (ticket === epoch) busy.value = false
    }
  }
  function reviewDraft() {
    if (!available()) return
    if (!proof || !draft || !sameDraft(draft)) return openPlans()
    if (secondAppearance.value && !reviewed.value) return warn('请阅读并确认服务内容和费用说明')
    panel.value = '确认预约信息'
  }

  function viewPrevious(no) {
    if (!available() || panel.value !== '可能重复预约' || !overlaps.value.includes(no)) return
    uni.navigateTo({ url: '/pages/orders/detail?no=' + no })
  }
  function viewOrder() {
    if (!visible || !allowed() || !receipt.value || !role || currentBuyerRole() !== role) return
    uni.redirectTo({ url: '/pages/orders/detail?no=' + receipt.value.number, fail() {} })
  }
  async function confirmBooking() {
    if (!available() || panel.value !== '确认预约信息' || !proof || !draft) return
    if (!sameDraft(draft)) {
      resetQuote()
      return warn('预约资料或时间已变化，请重新试算')
    }
    if ((secondAppearance.value || thirdAppearance.value) && !reviewed.value) {
      return warn('请先核对服务内容和费用说明')
    }
    const ticket = epoch, input = draft, preview = proof
    busy.value = submitting = true
    try {
      const result = await asBuyer(role, submitAppointment, input, preview)
      if (!current(ticket)) return
      receipt.value = initialReceipt(result, input, preview)
    } catch (error) {
      if (!current(ticket)) return
      const declined = (error.statusCode === 400 && error.code === 'invalid_appointment_input') ||
        (error.statusCode === 409 && ['appointment_unavailable', 'coordination_available'].includes(error.code)) ||
        (error.statusCode === 409 && error.code === 'duplicate_appointment' && error.duplicate?.key === input.key && error.duplicates?.length) ||
        (error.statusCode === 422 && ['mobile_verification_required', 'emergency_contact_required'].includes(error.code))
      if (declined) {
        busy.value = submitting = dismiss.value = false
        return handleError(error, input)
      }
      // 网络中断、非约定错误或异常回执均不能证明未落单。收起表单，不提供提交重试。
      unknown.value = true
    }
    submitting = false
    hide()
    if (receipt.value) viewOrder()
  }

  return {
    d, valid, busy, message, statusText, failed, reload, panel, dismiss, closePanel, ...times,
    patients, patient, patientLabel, selectPatient, family, home, location, urgent, emergencyError,
    checkedCare, care, saveCare, checkedPhone, attempted, issues, errors, fieldWarnings, firstIssue,
    staffName: '平台安排', careLabel: computed(() => checkedCare.value && !emergencyError.value ? '已确认' : '请确认紧急联系人'),
    planDisplay, notice, currency, trial, total, reviewed, openPlans, choosePlan, togglePoints, savePlan, reviewDraft,
    trialDuration: computed(() => d.item && serviceDuration(d.item)), pointReason: computed(() => trial.value?.pointReason || ''),
    choiceInfo: p => p.info, maskedPhone: computed(() => '尾号 ' + d.phone.replace(/\D/g, '').slice(-4)),
    receipt, confirmBooking, viewOrder, overlaps, bookAnother, viewPrevious,
  }
}
