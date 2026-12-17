<script setup>
import {addPoints,claim,groupFor,refreshAccount} from '@/utils/benefits.js'
import { careIcons } from '@/config/care-icons.js'
import { ref, computed, reactive, watch } from 'vue'
import { onLoad, onShow, onUnload } from '@dcloudio/uni-app'
import { privatePage, user, go, selection, toast } from '@/store/local.js'
import { binding, needsMobile, verifyPhone } from '@/store/account.js'
import { lab } from '@/store/local.js'
import { catalog, region, regions } from '@/store/catalog.js'
import { place } from '@/store/booking.js'
import { serviceDuration } from '@/utils/catalog.js'
import { settle } from '@/utils/settlement.js'
import { checkSlot, windowFor, pickPatient, draftError, offers, quote, submit } from '@/utils/booking.js'
import { localTime, formatTime, day, minute, now, workers, money, simulation } from '@/mock/booking.js'
const valid = privatePage()
const d = reactive({
  key: 'D' + Date.now(),
  requested: '',
  patientId: '',
  contact: '',
  phone: '',
  location: '',
  region: '',
  task: '',
  delivery: '',
  ability: '',
  care: {},
  start: 0,
  remark: '',
  emergency: '',
  emergencyPhone: '',
  reuse: false,
  plan: '',
  usePoints: true,
  scenario: '',
})
const panel = ref(''),
  dayIndex = ref(0),
  message = ref(''),
  mode = ref(''),
  busy = ref(false),
  original = ref(''),
  error = ref(false)
watch(
  () => [d.patientId, d.item?.id, d.start],
  () => {
    duplicate = false
  }
)
const previous = ref(''),
  suggested = ref('')
const patient = computed(() => user.value?.family?.find((p) => p.id === d.patientId))
const person = computed(() => workers.find((p) => p.id === d.requested))
const agency = computed(() => d.item.category === 'agency')
const elder = computed(() => d.item.category === 'sharedchild')
const home = computed(() => elder.value || d.item.category === 'nursing' || d.item.id === 'chronic')
const urgent = computed(() => d.item.category === 'nursing' || d.item.id === 'surgery')
const choices = computed(() => offers(user.value, d))
const total = computed(() => quote(user.value, d))
watch(()=>[d.plan,d.item?.id],()=>{
  const plan=choices.value.find(p=>p.id===d.plan)
  const g=groupFor(user.value.passes.find(c=>c.id===plan?.pass),plan?.group)
  if (d.item) d.item.minutes=g?.minutes||catalog.value?.items.find(i=>i.id===d.item.id)?.minutes||d.item.minutes
})
const limit = computed(() => windowFor(d))
const constraints = computed(() => checkSlot(user.value, d))
const preferences = { language: '沟通语言', mobility: '行动情况', needs: '照护需求' }
const otherWorkers = computed(() =>
  user.value.team.filter((p) => !p.rest && !p.disabled && !p.excluded.includes(d.item.id) && p.user!==user.value.id && p.projects.includes(d.item.id) && (!p.cities || p.cities.includes(d.region)))
)
onLoad((q) => {
  const item = catalog.value?.items.find((i) => i.id === q.id)
  if (!valid.value || !item) return
  const old = user.value.orders.find((o) => o.no === q.again)
  d.item = { ...item }
  if(q.pass){


    d.plan=q.group?q.pass+'-'+q.group:q.pass

  }
  d.region = old?.region || region.value
  d.price = Math.round(item.price * 100)
  d.days = catalog.value.days
  d.requested = old?.assigned || old?.requested || q.person || ''
  if (old) {
    suggested.value = user.value.family.find((p) => p.id === old.patientId)?.name || '原档案已失效'
    message.value = '再次预约，请确认人员、服务对象和新的时段'
  }
})
onShow(() => {
  if (!valid.value) return
  refreshAccount(user.value)
  if (selection.key === d.key && selection.patientId) {
    pickPatient(d, selection.patientId)
    selection.key = selection.patientId = ''
  }
  if (place.key === d.key && place.result) {
    const changed = place.result.region !== d.region
    Object.assign(d, place.result)
    if (changed) {
      d.start = 0
      d.reuse = false
      d.emergency = d.emergencyPhone = ''
      message.value = '已切换服务地，保留对象与联系人，请重新核对人员、时间和必需资料'
    }
    place.result = null
  }
})
onUnload(() => {
  if (place.key === d.key) {
    place.key = ''
    place.result = null
  }
})
function family() {
  selection.key = d.key
  selection.patientId = ''
  go('family/index', { pick: d.key })
}
function location() {
  place.key = d.key
  place.result = null
  go('booking/place', { region: d.region, home: home.value ? 1 : 0 })
}
const fields = reactive({})
function care() {
  if (!patient.value) return toast('请先选择服务对象')
  for (const k in preferences) fields[k] = d.care[k] ?? patient.value[k] ?? ''
  panel.value = '本次照护'
}
function selectTime(start) {
  const s = checkSlot(user.value, { ...d, start })
  if (s.error) return toast(s.error)
  if (s.empty) return toast('该时段已满，请改选或联系平台')
  d.start = start
  d.undecided = false
  panel.value = message.value = ''
}
function chooseDay(x) {
  if (!x.disabled) dayIndex.value = x.i
}
const dates = computed(() =>
  Array.from({ length: (d.days || 0) + 2 }, (_, i) => {
    const start = now - 540 * minute + i * day
    return {
      i,
      label: i ? formatTime(start).slice(0, 5) : '今天',
      start,
      disabled: start >= limit.value.end || start + day <= limit.value.earliest,
    }
  })
)
const times = computed(() => {
  const date = dates.value[dayIndex.value]
  const earliest = limit.value.earliest
  const list = d.item.nightWindow
    ? [0, 60, 120, 1320, 1380]
    : [480, 540, 600, 660, 780, 840, 900, 960, 1020, 1080]
  if (earliest >= date.start && earliest < date.start + day) list.push((earliest - date.start) / minute)
  return Array.from(new Set(list))
    .sort((a, b) => a - b)
    .map((m) => {
      const start = date.start + m * minute
      const s = checkSlot(user.value, { ...d, start })
      return { start, label: localTime(start).slice(-5), disabled: !!s.error || s.empty }
    })
})
function calendar() {
  dayIndex.value = Math.max(
    0,
    dates.value.findIndex((x) => (d.start ? x.start <= d.start && x.start + day > d.start : !x.disabled))
  )
  panel.value = '服务时间'
}
function simulate(e) {
  const index = +e.detail.value
  mode.value = simulation[index]
  if (index === 17 || index === 18) lab.verifyMobile = index === 17
  d.scenario = [2, 3, 4, 5, 6, 15].includes(index) ? mode.value : ''
  message.value = ''
  if (index === 1)
    Object.assign(d, {
      contact: '体验家属',
      phone: '10000000000',
      task: agency.value ? '代取检查报告' : '',
      delivery: agency.value ? '当面交接' : '',
    })
  if (index === 7) {
    const a=user.value
    if(!a.level.rank)a.level={rank:1,source:'体验赠送'}
    if(!a.pointLog.some(l=>l.no==='体验积分'))addPoints(a,3000,'体验积分','活动赠分')
    claim(a,'service')
    d.plan = ''
  }
  if (index === 8 && user.value.coupons[0]) {
    d.plan = user.value.coupons[0].id
    user.value.coupons[0].expires = 0
  }
  if (index === 11) d.offset = (d.offset || 0) + 1
  if (index === 12 && user.value.passes[0]) user.value.passes[0].expires = 0
  if (index === 16) error.value = true
}
function warn(s) {
  message.value = s
  panel.value = '请核对预约'
}
let duplicate = false
async function send(coordinate = false) {
  if (!valid.value || busy.value) return
  panel.value = ''
  if (previous.value) return showOrder(user.value.orders.find((x) => x.no === previous.value))
  const err = draftError(user.value, d)
  if (err || !regions.value.includes(d.region)) return warn(err || '服务地区未开通')
  if (needsMobile.value) return warn('请先验证账号手机')
  if (total.value.reason) return warn(total.value.reason + '，请重新选择结算方式')
  const shown = total.value
  if (mode.value === '提交时变价') {
    d.price += 1000
    d.item.price = d.price / 100
    mode.value = ''
    return warn('服务售价已从 ¥' + money(shown.price) + ' 变为 ¥' + money(d.price) + '，请确认新的合计后再提交')
  }
  busy.value = true
  if (mode.value === '慢响应') await new Promise((r) => setTimeout(r, 1800))
  busy.value = false
  if (!valid.value) return
  if (mode.value === '提交失败') {
    mode.value = ''
    return warn('网络不可用，已保留草稿，请重试')
  }
  const live = catalog.value?.items.find((x) => x.id === d.item.id)
  if (!live || live.stopped || live.offSale || catalog.value.days !== d.days)
    return warn('项目或开放条件已变更，请返回项目重新核对')
  if (needsMobile.value) return warn('请先验证账号手机')
  const r = submit(user.value, d, shown, { coordinate, duplicate })
  duplicate = false
  if (r.error) return warn(r.error)
  if (r.duplicate) {
    original.value = r.duplicate
    panel.value = '可能重复预约'
    return
  }
  if (r.empty) {
    panel.value = '暂无人可接'
    return
  }
  previous.value = r.order.no
  if (mode.value === '提交超时') return warn('提交超时，请重试以查询原单，不会重复下单')
  showOrder(r.order)
}
function showOrder(o) {
  if (o.status === '待付款' && !o.amount) settle(user.value, o)
  go(
    o.status === '待付款' ? 'booking/pay' : o.status === '待客服协调' ? 'orders/detail' : 'booking/result',
    { no: o.no },
    true
  )
}
function refuse() {
  toast('未授权，预约草稿已保留')
  panel.value = ''
}
function again() {
  duplicate = true
  send()
}
</script>
<template>
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <view v-if="valid" class="care-page bc checkout">
    <view class="care-header"><custom-page-header title="确认订单" inverse back /></view>
    <custom-page-status
      v-if="error || !d.item"
      theme-class="care-state"
      kind="error"
      title="预约资料暂不可用"
      description="请返回重选或重试"
      primary="重新加载"
      @primary="error = false"
    />
    <template v-else>
      <view v-if="busy" class="sending" @touchmove.stop.prevent>正在核对预约，请稍候</view>
      <view class="bc-card">
        <view class="bc-title">服务信息</view>
        <view class="bc-between"
          ><view class="icon"><image :src="careIcons.document" /></view
          ><view class="bc-grow"
            ><view class="name">{{ d.item.name }}</view
            ><view class="summary">{{ d.item.summary }}</view></view
          ><text class="price">¥{{ money(d.price) }}</text></view
        >
      </view>
      <view v-if="message" class="bc-alert bc-spaced">{{ message }}</view>
      <view class="bc-card">
        <view class="bc-title">{{ agency ? '代办信息' : home ? '上门信息' : '就诊信息' }}</view>
        <view class="bc-row patient" @tap="family"
          >服务对象<text class="bc-val"
            >{{
              patient
                ? patient.name + ' · ' + (patient.relation || patient.id)
                : suggested
                  ? '原对象 ' + suggested + ' · 去确认'
                  : '请选择服务对象'
            }}
            ›</text
          ></view
        >
        <view class="bc-row staff" @tap="panel = '服务人员'"
          >服务人员<text class="bc-val">{{ person ? '指定 ' + person.name : '平台安排' }} ›</text></view
        >
        <view class="bc-row"
          >本单联系人<input
            class="contact"
            v-model="d.contact"
            password
            :cursor-spacing="120"
            placeholder="请填写联系人姓名"
        /></view>
        <view class="bc-row"
          >联系电话<input
            class="phone"
            v-model="d.phone"
            password
            maxlength="11"
            :cursor-spacing="120"
            placeholder="本次可接听的电话"
        /></view>
        <template v-if="agency">
          <view class="bc-row"
            >办理事项<input class="task" v-model="d.task" :cursor-spacing="120" placeholder="如代取检查报告"
          /></view>
          <view class="bc-row delivery" @tap="panel = '交接方式'"
            >交接方式<text class="bc-val">{{ d.delivery || '请选择' }} ›</text></view
          >
        </template>
        <view class="bc-row location" @tap="location"
          >{{ elder ? '长者所在地' : home ? '本次地址' : '服务医院'
          }}<text class="bc-val"
            >{{ d.location || d.region + (agency ? ' · 可后补' : ' · 请选择') }} ›</text
          ></view
        >
        <view class="bc-row date" @tap="calendar"
          >服务时间<text class="bc-val"
            >{{ d.start ? localTime(d.start) : d.undecided ? '待补时间' : '选择可约时段' }} ›</text
          ></view
        >
        <view v-if="!agency" class="bc-row care" @tap="care"
          >本次照护<text class="bc-val"
            >{{
              d.ability
                ? '指定' + d.ability
                : urgent && !d.reuse && !d.emergency
                  ? '确认紧急联系人'
                  : d.care.confirmed
                    ? '已确认'
                    : '照护偏好与能力'
            }}
            ›</text
          ></view
        >
        <view class="bc-note" v-if="agency">证件可后补，客服将核实医院、交接地点及所需材料。</view>
        <view v-if="elder" class="bc-note">按长者所在地安排服务，可留家属电话，无需长者手机或医疗资料。</view>
        <view v-if="d.start && (constraints.error || constraints.empty)" class="bc-alert">{{
          constraints.error || '当前时段暂时无人可接，可改时间或提交客服协调'
        }}</view>
      </view>
      <view class="bc-card">
        <view class="bc-title">费用明细</view>
        <view class="bc-row"
          >服务费用<text>¥{{ money(d.price) }}</text></view
        >
        <view class="bc-row plan" @tap="panel = '结算方式'"
          >结算与优惠<text class="bc-val">{{ total.reason || total.label }} ›</text></view
        >
        <view class="bc-row" v-if="total.off"
          >{{ total.pass ? '占用1次' : '优惠' }}<text>−¥{{ money(total.off) }}</text></view
        >
        <view class="bc-row" v-if="total.points"
          >使用 {{ total.points }} 积分<text>−¥{{ money(total.credit) }}</text></view
        >
        <view class="bc-row"
          >备注<input v-model="d.remark" :cursor-spacing="120" placeholder="选填，可填写特殊需求"
        /></view>
        <view class="bc-note"
          >{{ serviceDuration(d.item) }} · {{ d.item.includes.join('、') }}。{{ d.item.notice }}</view
        >
        <view class="bc-note"
          >{{
            d.item.extra ? '加时每小时 ¥' + d.item.extra + '，需双方确认后另付' : '本项目不支持付费加时'
          }}。挂号、检查、药品、停车等现场自付，平台及人员不垫付。</view
        >
      </view>
      <picker class="simulate" :range="simulation" @change="simulate"
        ><view class="bc-note bc-spaced">开发预览 · {{ mode || '切换预约样例' }} ›</view></picker
      >
      <view class="bc-bar"
        ><view class="bc-small"
          >{{ constraints.empty ? '预估' : '合计' }}
          <text class="bc-money amount">{{ total.reason ? '请重选' : '¥' + money(total.amount) }}</text></view
        >
        <custom-phone-authorization class="account-gate" v-if="needsMobile && !previous" label="验证账号手机" :disabled="binding"
          @authorized="verifyPhone" @denied="refuse" @failed="toast('验证失败，预约草稿已保留')">
          <view class="bc-primary verify">{{ binding ? '正在验证…' : '验证账号手机' }}</view>
        </custom-phone-authorization>
        <view v-else class="bc-primary submit" @tap="send()">{{
          busy
            ? '正在提交…'
            : previous
              ? '重试查询'
              : !total.amount && !total.reason
                ? '确认使用权益'
                : '提交订单'
        }}</view>
      </view>
      <custom-panel v-if="panel" :title="panel" @close="panel = ''">
        <template v-if="panel === '服务时间'">
          <view class="bc-note">{{ limit.range }}{{ limit.start }}</view>
          <scroll-view
            scroll-x
            :scroll-into-view="'date-' + Math.max(0, dayIndex - 2)"
            enhanced
            :show-scrollbar="false"
            ><view class="days">
              <view
                v-for="x in dates"
                :key="x.i"
                class="bc-chip day"
                :id="'date-' + x.i"
                :class="{ 'bc-on': dayIndex === x.i, 'bc-muted': x.disabled }"
                @tap="chooseDay(x)"
                >{{ x.label }}</view
              >
            </view></scroll-view
          >
          <view class="bc-options"
            ><view
              v-for="x in times"
              :key="x.start"
              class="bc-chip time"
              :class="{ 'bc-muted': x.disabled, 'bc-on': x.start === d.start }"
              @tap="selectTime(x.start)"
              >{{ x.label }}</view
            ></view
          >
          <view class="bc-note">{{ serviceDuration(d.item) }} · 浅色时段不符合条件或已满</view>
          <view
            v-if="agency"
            class="bc-line undecided"
            @tap="d.start = 0; d.undecided = true; panel = ''"
            >稍后与客服补时间</view
          >
        </template>
        <template v-if="panel === '交接方式'"
          ><view
            v-for="s in ['当面交接', '寄送到家', '由客服联系确认']"
            :key="s"
            class="bc-row delivery-option"
            @tap="d.delivery = s; panel = ''"
            >{{ s }}<text>›</text></view
          ></template
        >
        <template v-if="panel === '服务人员'">
          <view
            class="bc-row platform"
            @tap="d.requested = ''; panel = ''"
            >平台安排<text>›</text></view
          >
          <view
            class="bc-row option"
            v-for="p in otherWorkers"
            :key="p.id"
            @tap="d.requested = p.id; panel = ''"
            >{{ p.name }}<text>{{ p.district || d.region }} ›</text></view
          >
        </template>
        <template v-if="panel === '本次照护'">
          <view class="bc-note">仅确认本次内容，修改不会写回家庭档案。</view>
          <view v-for="(v, k) in preferences" :key="k" class="bc-row"
            >{{ v }}<input v-model="fields[k]" :cursor-spacing="120" placeholder="选填" /><text
              class="bc-link"
              @tap="d.care[k] = fields[k]"
              >{{ d.care[k] === fields[k] ? '已确认' : '确认' }}</text
            ></view
          >
          <view class="bc-note">指定能力才限制人选</view>
          <view class="bc-options"
            ><view
              v-for="x in ['', '英语', '日语']"
              :key="x"
              class="bc-chip ability"
              :class="{ 'bc-on': d.ability === x }"
              @tap="d.ability = x"
              >{{ x || '不指定' }}</view
            ></view
          >
          <template v-if="urgent">
            <view class="bc-row reuse" @tap="d.reuse = !d.reuse"
              >紧急联系人<text>{{ d.reuse ? '✓ 同本单联系人' : '沿用本单联系人' }}</text></view
            >
            <view class="bc-row" v-if="!d.reuse"
              ><input password v-model="d.emergency" placeholder="紧急联系人" /><input
                password
                v-model="d.emergencyPhone"
                placeholder="紧急电话"
            /></view>
          </template>
          <view
            class="bc-primary done"
            @tap="d.care.confirmed = true; panel = ''"
            >保存已确认内容</view
          >
        </template>
        <template v-if="panel === '结算方式'">
          <view class="bc-note">比较实付，试算不会扣减权益。会员优惠与券二选一。</view>
          <view class="bc-row choice" v-for="p in choices" :key="p.id" @tap="!p.reason && (d.plan = p.id)">
            <view class="bc-grow"
              >{{ total.id === p.id ? '✓ ' : '' }}{{ p.label
              }}<view class="bc-note">{{
                p.reason || p.info || (!p.combine ? '不可叠加积分' : '用' + p.points + '分抵 ¥' + money(p.credit))
              }}</view></view
            >
            <text v-if="!p.reason" class="bc-link">实付 ¥{{ money(p.amount) }}</text>
          </view>
          <view class="bc-row coupons" @tap="go('benefits/index',{tab:'coupons'})">领取优惠券<text class="bc-link">去领券 ›</text></view>
          <view class="bc-row points" v-if="!total.pass" @tap="d.usePoints = !d.usePoints"
            >积分 {{ user.points }} · {{d.item.pointsRate??100}}分抵1元，最多抵{{d.item.pointsCap??10}}%<text>{{
              !total.combine ? '不可用' : d.usePoints ? '已启用' : '未启用'
            }}</text></view
          >
          <view class="bc-primary done" @tap="panel = ''">确认选择</view>
        </template>
        <template v-if="panel === '请核对预约'"
          ><view class="bc-alert">{{ message }}</view
          ><view class="bc-primary done" @tap="panel = ''">知道了</view></template
        >
        <template v-if="panel === '可能重复预约'">
          <view class="bc-note">该对象已有相同项目预约 {{ original }}</view>
          <view class="bc-between"
            ><view class="bc-line original" @tap="go('orders/detail', { no: original })">查看原单</view
            ><view class="bc-primary again" @tap="again">仍要另约</view></view
          >
        </template>
        <template v-if="panel === '暂无人可接'">
          <view class="bc-note">该时段暂时无人可接，可改时间或提交客服协调，暂不收费。</view>
          <view class="bc-between"
            ><view class="bc-line" @tap="calendar">改时间</view
            ><view class="bc-primary coordinate" @tap="send(true)">提交客服协调</view></view
          >
        </template>
      </custom-panel>
    </template>
  </view>
</template>
<style scoped>
.sending {
  position: fixed;
  inset: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  color: white;
  background: #082a20ad;
  z-index: 45;
}
.checkout .bc-title {
  font-size: 14px;
  margin-bottom: 13px;
}
.name,
.price {
  font-size: 15px;
  font-weight: 700;
  color: #1a5a47;
}
.price {
  color: #d96b3b;
}
.summary {
  white-space: nowrap;
  text-overflow: ellipsis;
  overflow: hidden;
  font-size: 11px;
  color: #798d82;
  margin-top: 4px;
}
.icon {
  width: 46px;
  height: 46px;
  border-radius: 12px;
  background: linear-gradient(135deg, #2e8b6e, #1a5a47);
  display: flex;
  align-items: center;
  justify-content: center;
}
.icon image {
  width: 24px;
  height: 24px;
  filter: brightness(0) invert(1);
}
.checkout .bc-row {
  font-size: 12px;
  min-height: 41px;
  padding: 5px 0;
}
.checkout .bc-row input {
  font-size: 13px;
}
.days {
  display: flex;
  width: max-content;
  gap: 6px;
  margin: 9px 0;
}
.day {
  flex: none;
}
.time {
  width: 22%;
}
.submit {
  padding: 12px 26px;
}
</style>
