<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
// #ifdef PEIZHEN_PREVIEW
import { ref, computed, reactive } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import { records, user, owner, lab, active, allowed, go, toast, consume } from '@/store/local.js'
import {
  reasonFor,
  rate,
  actual,
  finished,
  score,
  live,
  moderate,
  appeal,
  appealResult,
} from '@/utils/reviews.js'
import { localTime } from '@/utils/format.js'
const no = ref(''),
  epoch = lab.epoch,
  staff = lab.role === '服务人员',
  edit = ref(false),
  error = ref(''),
  focus = ref(false)
const third = computed(() => thirdAppearance.value && !staff)
const actor = computed(
  () => epoch === lab.epoch && (staff ? allowed.value && active.value : owner.value) && user.value,
)
const rows = computed(() =>
  actor.value
    ? records().filter(({ account, order }) =>
        staff ? actual(account, order, actor.value) : account === actor.value && finished(order),
      )
    : [],
)
const row = computed(() => rows.value.find((r) => r.order.no === no.value))
const o = computed(() => row.value?.order)
const current = computed(() => o.value?.rating)
const restriction = computed(() => o.value && reasonFor(row.value.account, o.value, actor.value))
const can = computed(() => o.value && !restriction.value)
const list = computed(() => rows.value.filter(({ order: o }) => live(o.rating) || o.appeal))
const avg = computed(() => score(records(), actor.value?.application?.id))
const events = [
  '文字通过',
  '全部通过',
  '图片未通过',
  '文字未通过',
  '结果未知',
  '隐私隐藏',
  '复核恢复',
  '载入样例图',
]
const model = reactive({ stars: 0, text: '', images: [], version: 0 }),
  proof = reactive({ text: '', images: [] })
const selected = ref(null)
onLoad((q) => {
  no.value = q.no || ''
  if (o.value && can.value && (staff || !current.value || current.value.state === '需修改')) begin()
})
function begin() {
  if (third.value && !can.value) return
  if (!staff && current.value) {
    const { stars, text, images, version } = current.value
    Object.assign(model, { stars, text, images: [...images], version })
  }
  edit.value = true
}
function submit() {
  if (!o.value || !can.value || !edit.value) return
  error.value = consume('提交失败')
    ? '网络异常，请重试'
    : rate(row.value.account, o.value, actor.value, model) || ''
  if (!error.value) edit.value = false
}
function simulate(e) {
  const event = events[e.detail.value]
  if (!o.value || staff) return
  if (event === '载入样例图' && edit.value) {
    model.images.push('/static/care/three.png')
    return
  }
  if (!current.value) return
  if (third.value && Number(e.currentTarget?.dataset?.version) !== current.value.version)
    return toast('评价已更新，请查看最新内容')
  const err = moderate(o.value, current.value.version, event)
  if (err) toast(err)
  if (current.value.state === '需修改') begin()
}
function open(r) {
  selected.value = { no: r.order.no, version: r.order.rating.version }
  proof.text = ''
  proof.images = []
  error.value = ''
}
function send() {
  const r = list.value.find((r) => r.order.no === selected.value?.no)
  if (!r) return toast('请刷新收到的评价')
  error.value = appeal(r.account, r.order, actor.value, { ...proof, version: selected.value.version }) || ''
  if (!error.value) selected.value = null
  else focus.value = true
}
// #endif
// #ifndef PEIZHEN_PREVIEW
import { useLiveReview } from './live-review.js'
const {
  order,
  review,
  dueAt,
  version,
  mode,
  canSubmit,
  reason,
  editing,
  confirming,
  submitting,
  needsRefresh,
  formVisible,
  formTitle,
  submitLabel,
  confirmText,
  draftRating,
  draftContent,
  error,
  notice,
  statusText,
  failed,
  reload,
  beginEdit,
  cancelEdit,
  setRating,
  setContent,
  requestConfirm,
  cancelConfirm,
  confirmSubmit,
} = useLiveReview()
// #endif
</script>
<template>
<!-- #ifdef PEIZHEN_PREVIEW -->
  <page-meta :page-style="selected ? 'overflow:hidden' : ''" />
  <view class="care-page bc care-equity" :class="{ 'care-second': secondAppearance, 'adjust-third': thirdAppearance, 'case-third': thirdAppearance }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back :title="no ? '服务评价' : '我的评价'" /></view>
    <template v-if="staff && !no && actor">
      <view v-if="thirdAppearance" class="current">
        <view class="lead">{{ avg || '暂无评价' }}</view>
        <view>仅统计当前公开的评价 · 申诉期间正常计分</view>
      </view>
      <view v-else class="bc-hero"
        ><view class="bc-head">{{ avg || '暂无评价' }}</view
        ><view class="bc-sub">仅统计当前公开的评价 · 申诉期间正常计分</view></view
      >
      <view v-for="entry in list" :key="entry.order.no" class="bc-card received">
        <view v-if="thirdAppearance" class="bc-between case-head">
          <view class="bc-title">{{ entry.order.name }}</view>
          <text class="meta">{{ entry.order.no }}</text>
        </view>
        <view v-else class="bc-title">{{ entry.order.name }} · {{ entry.order.no }}</view>
        <template v-if="live(entry.order.rating)">
          <template v-if="thirdAppearance">
            <view class="bc-between received-user">
              <text class="meta">{{ entry.order.rating.nickname }}</text>
              <view class="stars received-stars">
                <text v-for="n in 5" :key="n" class="bc-star" :class="{ filled: n <= entry.order.rating.stars }" /> {{ entry.order.rating.stars }} 星
              </view>
            </view>
            <view v-if="entry.order.rating.text" class="case-body">{{ entry.order.rating.text }}</view>
          </template>
          <template v-else
            ><view class="bc-between"
              >{{ entry.order.rating.nickname
              }}<text class="stars">{{ entry.order.rating.stars }} 星</text></view
            >
            <view class="bc-note">{{ entry.order.rating.text }}</view>
          </template>
          <custom-case-images :images="entry.order.rating.images" readonly
        /></template>
        <template v-if="entry.order.appeal">
          <view class="bc-row appeal-progress"
            >第 {{ entry.order.appeal.version }} 版申诉<text>{{ entry.order.appeal.status }}</text></view
          >
          <picker
            v-if="!entry.order.appeal.closed"
            :range="['维持原评价', '核实隐私隐藏']"
            class="decision"
            @change="appealResult(entry.order, Number($event.detail.value) === 1)"
            ><view class="dev">开发预览 · 申诉结论 ›</view></picker
          >
        </template>
        <view v-else class="bc-row appeal" @tap="open(entry)"
          >第 {{ entry.order.rating.version }} 版<text class="bc-link">申诉 ›</text></view
        >
      </view>
      <view v-if="!list.length" class="bc-card">还没有收到公开评价</view>
      <custom-panel :second="secondAppearance" v-if="selected" title="评价申诉" @close="selected = null">
        <view :class="thirdAppearance ? 'application' : 'bc-note'">
          申诉针对收到的第 {{ selected.version }} 版，仅平台核实。不会变更订单、结算或资料权限。
        </view>
        <textarea
          v-model="proof.text"
          :focus="focus"
          class="case-text cause"
          :cursor-spacing="100"
          placeholder="请说明原因和事实依据"
        />
        <custom-case-images v-model:images="proof.images" /><view class="bc-alert" v-if="error">{{
          error
        }}</view
        ><view class="bc-primary send" @tap="send">提交申诉</view></custom-panel
      >
    </template>
    <template v-else-if="o">
      <view v-if="thirdAppearance" class="current">
        <view class="lead">{{ staff ? '评价下单人' : o.person || '本次服务' }}<text>{{ o.name }}</text></view>
        <view>订单号 {{ o.no }}</view>
      </view>
      <view v-else class="bc-hero"
        ><view class="bc-head">{{ staff ? '评价下单人' : o.person }}</view
        ><view class="bc-sub">{{ o.name }} · {{ o.no }}</view></view
      >
      <view v-if="!staff && current" class="bc-card">
        <view v-if="third" class="bc-between case-head">
          <view class="meta">第 {{ current.version }} 版 · {{ localTime(current.at) }}</view>
          <text class="bc-link status">{{ current.hidden ? '已隐藏' : current.state }}</text>
        </view>
        <view v-else class="bc-row"
          ><text class="stars">{{ current.stars }} 星 · 第 {{ current.version }} 版</text
          ><text class="bc-link status">{{ current.hidden ? '已隐藏' : current.state }}</text></view
        >
        <view v-if="third && !(edit && can)" class="stars">
          <text v-for="n in 5" :key="n" class="bc-star" :class="{ filled: n <= current.stars }" /> {{ current.stars }} 星
        </view>
        <view :class="third ? 'case-body' : 'bc-note'" v-if="current.text && !(third && edit && can)">{{ current.text }}</view>
        <custom-case-images v-if="!edit || (third && !can)" :images="current.images" readonly />
        <view v-if="current.reason" class="bc-alert">{{ current.reason }}</view>
        <template v-if="third">
          <view v-if="current.hidden" class="bc-note">暂停公开，等待人工复核。</view>
          <view v-else-if="current.state === '检测中'" class="bc-note">图文全部通过后匿名公开，等待期间不计分。</view>
          <view v-else-if="current.first && !edit" class="bc-note">{{
            current.revised ? '已使用修改机会' : can
              ? '可修改一次，截止 ' + localTime(current.first + (actor.editHours ?? 24) * 3600000)
              : '修改期限已过'
          }}</view>
        </template>
        <view v-else-if="current.first" class="bc-note">{{
          current.revised
            ? '已使用修改机会'
            : '可修改一次，截止 ' + localTime(current.first + (actor.editHours ?? 24) * 3600000)
        }}</view>
        <view v-else class="bc-note">图文全部通过后匿名公开，等待期间不计分。</view>
        <view v-if="can && !edit" class="bc-line revise" @tap="begin">修改评价</view>
      </view>
      <view v-if="edit && can" class="bc-card">
        <view v-if="thirdAppearance" class="bc-between rating-head">
          <view class="bc-title">{{ staff ? '本次配合情况' : '本次服务体验' }}</view>
          <view class="meta">{{ model.stars ? model.stars + ' 星' : '请点选星级' }}</view>
        </view>
        <view v-else class="bc-title">{{ staff ? '本次配合情况' : '本次服务体验' }}</view>
        <view v-if="secondAppearance" class="rating-label">{{ model.stars ? model.stars + ' 星' : '请选择星级' }}</view>
        <view class="rating-row"
          ><view
            v-for="n in 5"
            :key="n"
            class="star" :id="'star-' + n" :aria-pressed="model.stars === n"
            :aria-label="n + '星'"
            aria-role="button"
            @tap="model.stars = n"
            ><text class="bc-star" :class="{ filled: n <= model.stars }" /></view
        ></view>
        <view class="bc-note"
          >{{
            staff
              ? '仅授权平台人员可见，请勿评价就医人的健康状况。'
              : '仅星级可直接公开，文字和图片需全部通过检测。'
          }}请避开姓名、病历、证件及联系方式。</view
        >
        <textarea
          class="case-text content"
          v-model="model.text"
          :cursor-spacing="120"
          placeholder="说说本次体验（选填）"
        />
        <custom-case-images v-model:images="model.images" />
        <view v-if="error" class="bc-alert">{{ error }}</view>
        <view class="bc-bar"
          ><view class="bc-primary bc-grow publish" @tap="submit">{{
            model.version ? '提交修改' : '提交评价'
          }}</view></view
        >
      </view>
      <view v-else-if="staff || !current" class="bc-card">{{
        staff && o.reverse ? '已提交 · 仅授权平台人员可查看' : (third && restriction) || '暂无可用评价机会'
      }}</view>
      <picker v-if="!staff" class="moderation" :data-version="current?.version || 0" :range="events" @change="simulate"
        ><view class="dev">开发预览 · 内容检测与样例图 ›</view></picker
      >
      <view v-if="!staff" class="bc-card bc-row profile" @tap="go('people/profile', { id: o.finishedBy })"
        >人员主页<text class="bc-link">查看公开评价 ›</text></view
      >
    </template>
    <view v-else class="bc-card">本单暂无可查看的评价</view>
  </view>
<!-- #endif -->
<!-- #ifndef PEIZHEN_PREVIEW -->
  <view class="care-page bc care-equity" :class="{ 'care-second': secondAppearance, 'adjust-third': thirdAppearance, 'case-third': thirdAppearance, 'care-empty-screen': !order, 'care-safe-end': !order }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back title="服务评价" /></view>
    <template v-if="order">
      <view v-if="thirdAppearance" class="current">
        <view class="lead">{{ order.name }}</view>
        <view>订单号 {{ order.no }}<text v-if="order.completed"> · {{ order.completed }} 完成</text></view>
      </view>
      <view v-else class="bc-hero">
        <view class="bc-head">{{ order.name }}</view>
        <view class="bc-sub">{{ order.no }}<text v-if="order.completed"> · {{ order.completed }} 完成</text></view>
      </view>
      <view v-if="!order.eligible" class="bc-card">
        <view class="bc-note">仅正式完单的订单可评价</view>
        <view class="bc-primary review-action" aria-role="button" @tap="reload">重新加载</view>
      </view>
      <template v-else>
        <view v-if="notice" class="bc-card review-notice" role="status">{{ notice }}</view>
        <view v-if="needsRefresh" class="bc-card">
          <view class="bc-alert">{{ error }}</view>
          <view class="bc-primary review-action" aria-role="button" @tap="reload">重新加载</view>
        </view>
        <view v-if="review" class="bc-card">
          <view v-if="thirdAppearance" class="bc-between case-head">
            <view class="meta">第 {{ version }} 版</view>
            <text class="bc-link status">{{ review.status }}</text>
          </view>
          <view v-else class="bc-row">
            <text class="stars">{{ review.rating }} 星 · 第 {{ version }} 版</text>
            <text class="bc-link status">{{ review.status }}</text>
          </view>
          <view v-if="thirdAppearance" class="stars">
            <text v-for="n in 5" :key="n" class="bc-star" :class="{ filled: n <= review.rating }" /> {{ review.rating }} 星
          </view>
          <view :class="thirdAppearance ? 'case-body' : 'bc-note'">{{ review.content || '仅星级评价' }}</view>
          <view class="bc-row">评价图片<text>{{ review.photoCount }} 张</text></view>
          <view v-if="review.editUntil" class="bc-row">修改截止<text>{{ review.editUntil }}</text></view>
          <view v-if="review.message" class="bc-alert">{{ review.message }}</view>
          <view v-if="review.issues.length" class="bc-alert">待处理项：{{ review.issues.join('、') }}</view>
          <view v-if="canSubmit && !editing" class="bc-line revise" aria-role="button" @tap="beginEdit">{{ mode === 'correct' ? '更正评价' : '修改评价' }}</view>
          <view v-else-if="reason" class="bc-note">{{ reason }}</view>
        </view>
        <view v-else class="bc-card">
          <view class="bc-between case-head">
            <view class="bc-title">评价状态</view>
            <text class="bc-link status">{{ mode === 'expired' ? '已过期' : '未评价' }}</text>
          </view>
          <view v-if="dueAt" class="bc-row">评价截止<text>{{ dueAt }}</text></view>
          <view v-if="reason" class="bc-note">{{ reason }}</view>
        </view>
        <view v-if="formVisible" class="bc-card">
          <view v-if="thirdAppearance" class="bc-between rating-head">
            <view class="bc-title">{{ formTitle }}</view>
            <view class="meta">{{ draftRating ? draftRating + ' 星' : '请点选星级' }}</view>
          </view>
          <view v-else class="bc-title">{{ formTitle }}</view>
          <view v-if="secondAppearance" class="rating-label">{{ draftRating ? draftRating + ' 星' : '请选择星级' }}</view>
          <view class="rating-row" :class="{ 'bc-muted': submitting }">
            <view
              v-for="n in 5"
              :key="n"
              class="star"
              :id="'star-' + n"
              :aria-pressed="draftRating === n"
              :aria-label="n + '星'"
              aria-role="button"
              @tap="setRating(n)"
            ><text class="bc-star" :class="{ filled: n <= draftRating }" /></view>
          </view>
          <view class="bc-note">本次仅支持星级与文字评价，请勿填写姓名、病历、证件或联系方式。</view>
          <textarea
            class="case-text content"
            :value="draftContent"
            :disabled="submitting"
            :cursor-spacing="120"
            placeholder="说说本次体验（选填）"
            @input="setContent($event.detail.value)"
          />
          <view v-if="error" class="bc-alert">{{ error }}</view>
          <view v-if="confirming" class="review-confirm">
            <view class="bc-note">{{ confirmText }}</view>
            <view class="bc-between review-actions">
              <view class="bc-line bc-grow" :class="{ 'bc-muted': submitting }" aria-role="button" @tap="cancelConfirm">返回修改</view>
              <view class="bc-primary bc-grow publish" :class="{ 'bc-muted': submitting }" aria-role="button" @tap="confirmSubmit">{{ submitting ? '提交中…' : '确认提交' }}</view>
            </view>
          </view>
          <view v-else class="bc-between review-actions">
            <view v-if="editing" class="bc-line bc-grow" :class="{ 'bc-muted': submitting }" aria-role="button" @tap="cancelEdit">取消</view>
            <view class="bc-primary bc-grow publish" :class="{ 'bc-muted': submitting }" aria-role="button" @tap="requestConfirm">{{ submitLabel }}</view>
          </view>
        </view>
      </template>
    </template>
    <custom-page-status v-else fill class="care-empty-panel" theme-class="care-state" :kind="failed ? 'error' : 'page'" :title="statusText"
      :primary="failed ? '重新加载' : ''" @primary="reload" />
  </view>
<!-- #endif -->
</template>
<style scoped lang="scss">
@import "./case.scss";
@import "./case-third.scss";
.case-third {
  .rating-head .bc-title { margin:0; }
  .star { width:clamp(44px,14vw,54px); }
  .stars { margin-top:16rpx; font-size:max(15px,31rpx); letter-spacing:3rpx; }
  .stars,.star { color:#ea792b; }
  .revise { margin-top:24rpx; }
  .received-user { flex-wrap:wrap; gap:8rpx 16rpx; align-items:center; }
  .received-stars { margin-top:0; white-space:nowrap; }
  .received .bc-row { margin-top:16rpx; }
  .appeal-progress text { color:var(--care-link); }
}
.rating-label { text-align:center; margin-top:16rpx; font-size:26rpx; color:var(--care-link); }
.care-second .star { color:var(--care-brand); }
.rating-row {
  display: flex;
  justify-content: center;
}
.star {
  width: 50px;
  height: 50px;
  display: flex;
  align-items: center;
  justify-content: center;
  font-size: 31px;
  color: #c8943e;
}
.star:active {
  opacity: 0.6;
}
.stars {
  color: #9b691a;
  font-weight: 600;
}
/* #ifndef PEIZHEN_PREVIEW */
.care-page.bc { padding-bottom: calc(36rpx + env(safe-area-inset-bottom)); overflow-wrap: anywhere; }
.case-third {
  --care-status-action: var(--care-action);
  --care-status-ink: var(--care-text);
  --care-status-muted: var(--care-muted);
}
.review-notice { color: var(--care-link); background: var(--care-tint, #eaf6f0); }
.review-confirm { margin-top: 16rpx; padding-top: 16rpx; border-top: 1px solid var(--care-border); }
.review-actions { margin-top: 20rpx; gap: 16rpx; }
.review-action { margin-top: 16rpx; }
/* #endif */
</style>
