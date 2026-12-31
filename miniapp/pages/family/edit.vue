<script setup>
import { secondAppearance, thirdAppearance } from '@/store/appearance.js'
import { reactive, ref, computed } from 'vue'
// #ifdef PEIZHEN_PREVIEW
import { watch } from 'vue'
import { onLoad } from '@dcloudio/uni-app'
import { privatePage, user, selection, back, go, toast } from '@/store/local.js'
import { familyError, saveFamily, canRemove, familyHint } from '@/utils/family.js'

const valid = privatePage()
const editing = false
const hasPhone = false
const editTheme = computed(() => thirdAppearance.value ? 'care-third' : '')
// #endif
const panel = ref('')
const message = ref('')
const expand = ref(false)
const form = reactive({
  name: '',
  relation: '',
  birthday: '',
  phone: '',
  language: '',
  mobility: '',
  needs: '',
  emergency: '',
  emergencyPhone: '',
})
function closePanel() {
  panel.value = ''
}

// #ifdef PEIZHEN_PREVIEW
const RELATIONS = ['本人', '母亲', '父亲', '家人', '朋友']
const EXTRA_KEYS = ['language', 'mobility', 'needs', 'emergency', 'emergencyPhone']
const CONFLICT_PANELS = ['重名', '更换本人', '同名并更换本人']

const pick = ref('')
const editTitle = computed(() => form.id ? '编辑档案' : '新建档案')
const saveTitle = computed(() => pick.value ? '保存并选择' : '保存档案')
const sensitive = false
const invalidProfile = ref(false)

const matching = computed(() => user.value?.family?.find((p) => p.name === form.name.trim()))
const matches = computed(() =>
  (user.value?.family || []).filter((p) => p.id !== form.id && p.name === form.name.trim()),
)
const filledExtraCount = computed(() =>
  EXTRA_KEYS.reduce((n, k) => n + (String(form[k] || '').trim() ? 1 : 0), 0),
)
const docStatus = computed(() => {
  const p = user.value?.family?.find((x) => x.id === form.id)
  if (!p) return '查看或补充'
  const count = Number(Boolean(p.documents?.identity)) + Number(Boolean(p.documents?.medical))
  return count ? `已保存 ${count} 项` : '查看或补充'
})
const panelTitle = computed(() => {
  if (panel.value === '重名') return '已有同名档案'
  if (panel.value === '同名并更换本人') return '同名并更换本人'
  return panel.value + '档案'
})

let done = false

watch(
  form,
  () => {
    if (!invalidProfile.value && message.value) message.value = ''
  },
  { flush: 'sync' },
)

onLoad((q) => {
  pick.value = q?.pick || ''
  if (q?.id) {
    const p = user.value?.family.find((x) => x.id === q.id)
    if (!p) {
      done = true
      invalidProfile.value = true
      message.value = '档案已失效'
      return
    }
    for (const key in form) form[key] = p[key] || ''
    form.id = p.id
    if (secondAppearance.value && EXTRA_KEYS.some((k) => String(form[k] || '').trim())) {
      expand.value = true
    }
  }
})

function toggleRelation(r) {
  form.relation = form.relation === r ? '' : r
}

function openDocs() {
  if (!valid.value || !form.id) return
  if (!user.value?.family?.some((p) => p.id === form.id)) return toast('档案已失效')
  go('family/documents', { id: form.id })
}

function finish(id) {
  if (done || !valid.value) return
  if (pick.value && pick.value === selection.key) {
    if (!user.value?.family?.some((p) => p.id === id)) {
      closePanel()
      message.value = '档案已失效'
      return toast('档案已失效')
    }
    done = true
    closePanel()
    selection.patientId = id
    if (getCurrentPages().length > 2) uni.navigateBack({ delta: 2 })
    else back()
  } else {
    done = true
    closePanel()
    back()
  }
}

function pickExisting(id) {
  if (done || !valid.value) return
  if (!['重名', '同名并更换本人'].includes(panel.value)) return
  const target = user.value?.family?.find(
    (p) => p.id === id && p.id !== form.id && p.name === form.name.trim(),
  )
  if (!target) {
    closePanel()
    message.value = '档案已失效'
    return toast('档案已失效')
  }
  if (pick.value) {
    if (selection.key !== pick.value) {
      closePanel()
      message.value = '预约已失效，请返回原单重新选择'
      return toast('预约已失效')
    }
    return finish(target.id)
  }
  closePanel()
  go('family/edit', { id: target.id }, true)
}

function save(confirmed = false) {
  if (done || !valid.value) return
  const isConfirm = confirmed === true
  if (isConfirm && !CONFLICT_PANELS.includes(panel.value)) return
  message.value = ''
  const payload = {
    ...form,
    relation: String(form.relation || '').trim(),
    emergency: String(form.emergency || '').trim(),
    emergencyPhone: String(form.emergencyPhone || '').trim(),
  }
  if (pick.value && selection.key !== pick.value) {
    closePanel()
    message.value = '预约已失效，请返回原单重新选择'
    return
  }
  if (isConfirm) {
    const check = familyError(user.value.family, payload, false)
    if (check && !CONFLICT_PANELS.includes(check)) {
      closePanel()
      message.value = check
      if (secondAppearance.value && check === '请补全紧急联系人和电话') expand.value = true
      return
    }
    if (CONFLICT_PANELS.includes(check) && check !== panel.value) {
      panel.value = check
      return
    }
  }
  const result = saveFamily(user.value, payload, isConfirm)
  if (result.id) return finish(result.id)
  if (CONFLICT_PANELS.includes(result.error)) {
    panel.value = result.error
  } else {
    closePanel()
    message.value = result.error
    if (secondAppearance.value && result.error === '请补全紧急联系人和电话') expand.value = true
  }
}

function remove(confirmed = false) {
  if (done || !valid.value || !form.id) return
  const isConfirm = confirmed === true
  if (isConfirm && panel.value !== '删除') return
  if (!user.value?.family?.some((p) => p.id === form.id)) {
    closePanel()
    message.value = '档案已失效'
    return
  }
  const blocked = canRemove(user.value, form.id)
  if (blocked) {
    closePanel()
    message.value = blocked
    return
  }
  if (!isConfirm) {
    message.value = ''
    panel.value = '删除'
    return
  }
  done = true
  closePanel()
  user.value.family = user.value.family.filter((p) => p.id !== form.id)
  back()
}
// #endif
// #ifndef PEIZHEN_PREVIEW
const editTheme = ''
import { useFamilyDirectory } from './directory.js'
import { familyHint } from '@/utils/family-hint.js'

const saveTitle = '保存档案'
const sensitive = true
const extra = reactive({ languages: [], needs: [], clearPhone: false, clearEmergency: false })
const { valid, status, failed, reload, matches, previousSelf, people, save, detail, editing, editTitle, openDocs, reason, remove } =
  useFamilyDirectory({ form, extra, panel, message, expand })
const hasPhone = computed(() => detail.value?.hasPhone)
const reasons = { unused: '不再使用', duplicate: '重复建档', mistake: '建档有误' }

function phoneHint(tail) {
  return (tail ? '尾号 ' + tail : '已保存') + '，留空保留'
}
function togglePhone() {
  form.phone = ''
  extra.clearPhone = !extra.clearPhone
}
function toggleContact() {
  if (!detail.value?.emergency) return
  form.emergency = detail.value.emergency.name
  form.emergencyPhone = ''
  extra.clearEmergency = !extra.clearEmergency
}
// #endif
</script>
<template>
  <page-meta :page-style="panel ? 'overflow:hidden' : ''" />
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <view v-if="valid && secondAppearance" class="care-page care-second bc b-family-edit">
    <view class="care-header">
      <custom-page-header back :title="form.id ? '编辑档案' : '新建档案'" />
    </view>

    <view v-if="invalidProfile" class="b-sheet b-invalid">
      <view class="b-invalid-title">档案已失效</view>
      <view class="bc-note b-invalid-desc">该档案可能已删除或不可访问，请返回列表重新选择。</view>
      <view
        class="bc-primary b-cta b-invalid-cta"
        hover-class="b-cta-press"
        :hover-start-time="0"
        :hover-stay-time="120"
        aria-role="button"
        @tap="back"
      >返回列表</view>
    </view>

    <template v-else>
      <view class="b-sheet">
        <view v-if="!form.id" class="b-form-head b-sep">
          <text class="b-plus" aria-hidden="true">＋</text>
          <text>新增服务对象</text>
        </view>

        <view class="bc-row b-field b-sep">
          <view class="b-label bc-nowrap">
            <text>姓名</text>
            <text class="b-req">*</text>
          </view>
          <input
            class="name b-input"
            v-model="form.name"
            maxlength="40"
            confirm-type="next"
            :cursor-spacing="120"
            placeholder="请填写服务对象姓名"
            placeholder-style="color:#726f6b"
          />
        </view>

        <view class="b-relation-block b-sep">
          <view class="bc-row b-field b-field-bare">
            <text class="b-label bc-nowrap">与我的关系</text>
            <input
              class="b-input"
              v-model="form.relation"
              maxlength="20"
              confirm-type="next"
              :cursor-spacing="120"
              placeholder="选填，也可点下方标签"
              placeholder-style="color:#726f6b"
            />
          </view>
          <view class="bc-options b-chips">
            <view
              v-for="r in RELATIONS"
              :key="r"
              class="bc-chip relation b-chip"
              :class="{ 'bc-on': form.relation === r }"
              hover-class="b-row-press"
              :hover-start-time="0"
              :hover-stay-time="100"
              aria-role="button"
              @tap="toggleRelation(r)"
            >{{ r }}</view>
          </view>
        </view>

        <view class="bc-row b-field b-sep">
          <text class="b-label bc-nowrap">出生日期</text>
          <view class="b-date-wrap bc-grow">
            <picker
              class="bc-grow"
              mode="date"
              :value="form.birthday"
              @change="form.birthday = $event.detail.value"
            >
              <view class="b-date-val b-arrow" :class="{ 'b-placeholder': !form.birthday }">
                {{ form.birthday || '选填' }}
              </view>
            </picker>
            <view
              v-if="form.birthday"
              class="b-clear bc-nowrap"
              hover-class="b-row-press"
              :hover-start-time="0"
              :hover-stay-time="100"
              aria-role="button"
              @tap.stop="form.birthday = ''"
            >清除</view>
          </view>
        </view>

        <view class="bc-row b-field b-sep">
          <text class="b-label bc-nowrap">联系电话</text>
          <input
            class="b-input"
            password
            type="number"
            maxlength="20"
            v-model="form.phone"
            confirm-type="done"
            :cursor-spacing="120"
            placeholder="选填，可不留手机"
            placeholder-style="color:#726f6b"
          />
        </view>

        <view
          class="bc-row b-field expand"
          :class="{ 'b-sep': expand }"
          hover-class="b-row-press"
          :hover-start-time="0"
          :hover-stay-time="120"
          aria-role="button"
          @tap="expand = !expand"
        >
          <text class="b-label bc-nowrap">照护与紧急联系人</text>
          <view class="b-expand-val bc-nowrap">
            <text v-if="!expand && filledExtraCount" class="b-filled-tag">已填 {{ filledExtraCount }} 项</text>
            <text class="bc-link">{{ expand ? '收起' : '展开' }}</text>
            <view class="b-chevron" :class="{ 'b-chevron-up': expand }" aria-hidden="true" />
          </view>
        </view>

        <template v-if="expand">
          <view class="bc-row b-field b-sep">
            <text class="b-label bc-nowrap">语言偏好</text>
            <input
              class="b-input"
              v-model="form.language"
              maxlength="40"
              :cursor-spacing="120"
              placeholder="选填，如普通话、方言"
              placeholder-style="color:#726f6b"
            />
          </view>
          <view class="bc-row b-field b-sep">
            <text class="b-label bc-nowrap">行动能力</text>
            <input
              class="b-input"
              v-model="form.mobility"
              maxlength="40"
              :cursor-spacing="120"
              placeholder="选填，如自理、需轮椅"
              placeholder-style="color:#726f6b"
            />
          </view>
          <view class="bc-row b-field b-sep">
            <text class="b-label bc-nowrap">照护需求</text>
            <input
              class="b-input"
              v-model="form.needs"
              maxlength="80"
              :cursor-spacing="120"
              placeholder="选填，可补充注意项"
              placeholder-style="color:#726f6b"
            />
          </view>
          <view class="bc-row b-field b-sep">
            <text class="b-label bc-nowrap">紧急联系人</text>
            <input
              class="b-input"
              v-model="form.emergency"
              maxlength="30"
              :cursor-spacing="120"
              placeholder="选填"
              placeholder-style="color:#726f6b"
            />
          </view>
          <view class="bc-row b-field b-sep">
            <text class="b-label bc-nowrap">紧急电话</text>
            <input
              class="b-input"
              password
              type="number"
              maxlength="20"
              v-model="form.emergencyPhone"
              :cursor-spacing="120"
              placeholder="选填，填写联系人时必填"
              placeholder-style="color:#726f6b"
            />
          </view>
        </template>

        <view v-if="message" class="bc-alert b-alert" role="alert">{{ message }}</view>

        <view class="b-submit-area">
          <view
            class="bc-primary save b-cta"
            hover-class="b-cta-press"
            :hover-start-time="0"
            :hover-stay-time="120"
            aria-role="button"
            @tap="save(false)"
          >{{ pick ? '保存并选择' : form.id ? '保存修改' : '确认保存' }}</view>
        </view>
      </view>

      <view class="bc-note b-footnote">
        {{ form.id ? '修改资料仅用于新预约，已提交订单保留原资料。' : '仅填写姓名即可建档，选填资料可随时补充。' }}
      </view>

      <template v-if="form.id">
        <view class="b-sheet b-gap">
          <view
            class="bc-row b-field"
            hover-class="b-row-press"
            :hover-start-time="0"
            :hover-stay-time="120"
            aria-role="button"
            @tap="openDocs"
          >
            <text class="b-label bc-nowrap">证件管理</text>
            <view class="b-docs-val b-arrow bc-nowrap" :class="{ 'b-docs-saved': docStatus !== '查看或补充' }">
              {{ docStatus }}
            </view>
          </view>
        </view>

        <view class="b-sheet b-gap">
          <view
            class="b-danger bc-bad remove"
            hover-class="b-row-press"
            :hover-start-time="0"
            :hover-stay-time="120"
            aria-role="button"
            @tap="remove(false)"
          >删除档案</view>
        </view>
      </template>
    </template>

    <custom-panel v-if="panel" second :title="panelTitle" @close="closePanel">
      <view v-if="(panel === '重名' || panel === '同名并更换本人') && matches.length" class="b-matches">
        <view
          v-for="(item, idx) in matches"
          :key="item.id"
          class="bc-between b-match existing"
          :class="{ 'b-sep': idx < matches.length - 1 }"
          hover-class="b-row-press"
          :hover-start-time="0"
          :hover-stay-time="120"
          aria-role="button"
          @tap="pickExisting(item.id)"
        >
          <view class="bc-grow">
            <view class="b-match-name">{{ item.name }}</view>
            <view class="bc-note b-match-sub">{{ familyHint(item, user.family) }}</view>
          </view>
          <view class="bc-link bc-nowrap b-match-act b-arrow">{{ pick ? '选择此人' : '查看' }}</view>
        </view>
      </view>
      <view class="bc-note b-panel-note">{{
        panel === '重名'
          ? '新增会保留两份独立档案，不合并、不覆盖已有资料。'
          : panel === '同名并更换本人'
            ? '已有同名档案。新增并设为本人将取消原本人的标记，不转移证件或订单。'
            : panel === '删除'
              ? '删除后不影响已完成订单，重新添加将创建新档案。'
              : '确认后将取消原档案的本人标记，不移动证件和订单。'
      }}</view>
      <view class="b-panel-actions">
        <view
          class="b-panel-cancel"
          hover-class="b-row-press"
          :hover-start-time="0"
          :hover-stay-time="100"
          aria-role="button"
          @tap="closePanel"
        >取消</view>
        <view
          class="bc-primary bc-grow confirm b-cta b-panel-confirm"
          :class="{ 'b-panel-danger': panel === '删除' }"
          hover-class="b-cta-press"
          :hover-start-time="0"
          :hover-stay-time="100"
          aria-role="button"
          @tap="panel === '删除' ? remove(true) : save(true)"
        >{{
          panel === '重名'
            ? '仍要新增'
            : panel === '同名并更换本人'
              ? '仍要新增并设为本人'
              : '确认' + panel
        }}</view>
      </view>
    </custom-panel>
  </view>
  <!-- #endif -->
  <!-- #ifndef PEIZHEN_PREVIEW -->
  <view v-if="!valid" class="care-page bc care-empty-screen care-safe-end" :class="{ 'care-second': secondAppearance, 'care-third': thirdAppearance }">
    <view class="care-header"><custom-page-header :inverse="!secondAppearance && !thirdAppearance" back :title="editTitle" /></view>
    <custom-page-status fill class="care-empty-panel" theme-class="care-state" :title="status"
      :kind="failed ? 'error' : (secondAppearance || thirdAppearance) ? 'lock' : 'page'"
      :primary="failed ? '重新加载' : ''" @primary="reload" />
  </view>
  <!-- #endif -->
  <view class="care-page bc" :class="editTheme" v-else-if="valid">
    <view class="care-header"
      ><custom-page-header :inverse="!editTheme" back :title="editTitle"
    /></view>
    <view class="bc-card">
      <view class="bc-title">基础信息</view>
      <view class="bc-row"
        >姓名 *<input :cursor-spacing="120" class="name" v-model="form.name" :maxlength="editing ? 100 : 40" placeholder="服务对象姓名"
      /></view>
      <view class="bc-row">与我的关系<input :cursor-spacing="120" v-model="form.relation" placeholder="选填，也可点下方标签" /></view>
      <view class="bc-options"
        ><view
          v-for="r in ['本人', '母亲', '父亲', '家人', '朋友']"
          :key="r"
          class="bc-chip relation"
          :class="{ 'bc-on': form.relation === r }"
          @tap="form.relation = r"
          >{{ r }}</view
        ></view
      >
      <picker mode="date" @change="form.birthday = $event.detail.value"
        ><view class="bc-row"
          >出生日期<text>{{ form.birthday || '选填 ›' }}</text></view
        ></picker
      >
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <view v-if="editing && form.birthday" class="bc-row bc-link" @tap="form.birthday = ''">清空出生日期</view>
      <view v-if="hasPhone" class="bc-row">
        联系电话
        <text v-if="extra.clearPhone" class="bc-note">保存后清空</text>
        <input v-else :cursor-spacing="120" password v-model="form.phone" type="number" :placeholder="phoneHint(detail.phoneTail)" />
        <text class="bc-link" @tap="togglePhone">{{ extra.clearPhone ? '保留' : '清空' }}</text>
      </view>
      <!-- #endif -->
      <view v-if="!hasPhone" class="bc-row"
        >联系电话<input :cursor-spacing="120" password v-model="form.phone" type="number" placeholder="选填，可不留手机"
      /></view>
    </view>
    <view class="bc-card">
      <view class="bc-between expand" @tap="expand = !expand"
        >照护与紧急联系人<text class="bc-link">{{ expand ? '收起' : '展开' }}</text></view
      >
      <template v-if="expand">
        <view class="bc-row">语言偏好<input :cursor-spacing="120" v-model="form.language" placeholder="选填" /></view>
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view v-for="(_, i) in extra.languages" :key="'language'+i" class="bc-row">
          语言偏好 {{ i + 2 }}<input :cursor-spacing="120" v-model="extra.languages[i]" placeholder="留空移除此项" />
        </view>
        <view v-if="editing" class="bc-row bc-link" @tap="extra.languages.push('')">＋ 添加语言</view>
        <!-- #endif -->
        <view class="bc-row">行动能力<input :cursor-spacing="120" v-model="form.mobility" placeholder="选填" /></view>
        <view class="bc-row">照护需求<input :cursor-spacing="120" v-model="form.needs" placeholder="选填" /></view>
        <!-- #ifdef PEIZHEN_PREVIEW -->
        <view class="bc-row">紧急联系人<input :cursor-spacing="120" v-model="form.emergency" placeholder="选填" /></view
        ><view class="bc-row">紧急电话<input :cursor-spacing="120" password v-model="form.emergencyPhone" placeholder="选填" /></view>
        <!-- #endif -->
        <!-- #ifndef PEIZHEN_PREVIEW -->
        <view v-for="(_, i) in extra.needs" :key="'need'+i" class="bc-row">
          照护需求 {{ i + 2 }}<input :cursor-spacing="120" v-model="extra.needs[i]" placeholder="留空移除此项" />
        </view>
        <view v-if="editing" class="bc-row bc-link" @tap="extra.needs.push('')">＋ 添加照护需求</view>
        <template v-if="!extra.clearEmergency">
          <view class="bc-row">紧急联系人<input :cursor-spacing="120" v-model="form.emergency" placeholder="选填" /></view>
          <view class="bc-row">紧急电话<input :cursor-spacing="120" password v-model="form.emergencyPhone"
            :placeholder="detail && detail.emergency ? phoneHint(detail.emergency.phoneTail) : '选填'" /></view>
        </template>
        <view v-if="detail && detail.emergency" class="bc-row" @tap="toggleContact">
          <text v-if="extra.clearEmergency" class="bc-note">保存后清空联系人和电话</text>
          <text class="bc-link">{{ extra.clearEmergency ? '保留' : '清空紧急联系人和电话' }}</text>
        </view>
        <!-- #endif -->
      </template>
    </view>
    <!-- #ifdef PEIZHEN_PREVIEW -->
    <view v-if="form.id" class="bc-card"
      ><view class="bc-row" @tap="go('family/documents', { id: form.id })">证件管理<text>›</text></view
      ><view class="bc-row bc-bad remove" @tap="remove(false)">删除档案</view></view
    >
    <!-- #endif -->
    <!-- #ifndef PEIZHEN_PREVIEW -->
    <view v-if="detail" class="bc-card">
      <view class="bc-row" @tap="openDocs(detail.id)">证件管理<text>›</text></view>
      <view class="bc-row bc-bad remove" @tap="remove(false)">删除档案</view>
    </view>
    <!-- #endif -->
    <view v-if="message" class="bc-alert bc-spaced">{{ message }}</view>
    <view class="bc-bar"
      ><view class="bc-primary bc-grow save" @tap="save(false)">{{ saveTitle }}</view></view
    >
    <custom-panel v-if="panel" :sensitive="sensitive" :second="false" :title="panel === '重名' ? '已有同名档案' : panel + '档案'" @close="closePanel">
      <!-- #ifdef PEIZHEN_PREVIEW -->
      <template v-if="thirdAppearance && (panel === '重名' || panel === '同名并更换本人')">
        <view v-for="person in matches" :key="person.id" class="bc-row existing" @tap="pickExisting(person.id)">
          <view class="bc-grow">{{ person.name }}<view class="bc-note">{{ familyHint(person, user.family) }}</view></view>
          <text class="bc-link">{{ pick ? '选择此人' : '查看已有档案' }} ›</text>
        </view>
      </template>
      <view
        v-else-if="(panel === '重名'||panel==='同名并更换本人') && matching"
        class="bc-row existing"
        @tap="pickExisting(matching.id)"
        >{{ matching.name }} · {{ matching.relation }} · {{ matching.id
        }}<text class="bc-link">{{ pick ? '选择此人' : '查看已有档案' }}</text></view
      >
      <view class="bc-note">{{
        panel === '重名'
          ? (thirdAppearance ? '新增将创建独立档案，已有档案保持不变。' : '新增会保留两份独立档案。')
          : panel === '同名并更换本人' ? '已有同名档案。新增并设为本人将取消原本人的标记，不转移证件或订单。'
          : panel === '删除'
            ? '删除后不影响已完成订单。'
            : '会取消原档案的本人标记，不移动证件和订单。'
      }}</view>
      <view class="bc-primary confirm" @tap="panel === '删除' ? remove(true) : save(true)">{{
        panel === '重名' ? '仍要新增' : panel==='同名并更换本人'?'仍要新增并设为本人':'确认' + panel
      }}</view>
      <!-- #endif -->
      <!-- #ifndef PEIZHEN_PREVIEW -->
      <template v-if="panel === '删除' && detail">
        <view class="bc-row">{{ detail.name }} · {{ familyHint(detail, people) }}</view>
        <view class="bc-note">删除后不再出现在家庭档案中，历史订单保留原资料。本次未保存的修改将丢弃。</view>
        <view class="bc-row">请选择删除原因</view>
        <view class="bc-options">
          <view v-for="(label, key) in reasons" :key="key" class="bc-chip" :class="{ 'bc-on': reason === key }"
            @tap="reason = key">{{ label }}</view>
        </view>
        <view v-if="reason" class="bc-primary confirm" @tap="remove(true)">确认删除</view>
      </template>
      <template v-else>
        <view v-for="person in matches" :key="person.id" class="bc-row existing">
          <text class="bc-note">{{ person.name }} · {{ familyHint(person, people) }}</text>
        </view>
        <view class="bc-note" v-if="matches.length">新增会保留独立档案。</view>
        <view class="bc-note" v-if="previousSelf">设为本人将取消「{{ previousSelf.name }}」的本人标记，不移动证件和订单。</view>
        <view class="bc-primary confirm" @tap="save(true)">{{
          panel === '重名' ? '仍要新增' : panel === '同名并更换本人' ? '仍要新增并设为本人' : '确认更换本人'
        }}</view>
      </template>
      <!-- #endif -->
    </custom-panel>
  </view>
  <!-- #ifdef PEIZHEN_PREVIEW -->
  <custom-page-status v-else-if="thirdAppearance" theme-class="entry-third" kind="empty" title="当前页面已失效"
    description="登录账号或身份已变化，请从首页重新进入。" primary="返回首页" @primary="go('index/index', {}, true)" />
  <!-- #endif -->
</template>
<style scoped>
/* #ifdef PEIZHEN_PREVIEW */
.care-third .bc-options { gap:6px; }
.care-third .relation { flex:1; min-width:44px; padding:6px; }
.care-third .expand { min-height:44px; font-size:15px; font-weight:600; }
.care-third .remove { color:#b5412c; }
.care-third .bc-row input { text-align:right; min-height:40px; font-size:15px; }
.b-family-edit {
  --b-px: 30rpx;
  padding-bottom: calc(56rpx + env(safe-area-inset-bottom, 0px));
}
.b-sheet {
  margin: 20rpx var(--care-gutter) 0;
  background: var(--care-card);
  border-radius: var(--care-radius);
  overflow: hidden;
}
.b-gap {
  margin-top: 24rpx;
}
.b-sep {
  position: relative;
}
.b-sep::after {
  content: '';
  position: absolute;
  inset: auto 0 0;
  height: 1px;
  background: #eae7e2;
  transform: scaleY(0.5);
  transform-origin: 0 100%;
  pointer-events: none;
}
.b-form-head,
.b-danger,
.b-panel-cancel {
  display: flex;
  align-items: center;
  justify-content: center;
}
.b-form-head {
  gap: 8rpx;
  min-height: max(50px, 102rpx);
  padding: 0 var(--b-px);
  font-size: max(15px, 30rpx);
  font-weight: 500;
}
.b-plus {
  font-size: max(17px, 34rpx);
  line-height: 1;
  color: var(--care-muted);
}
.b-family-edit .b-field {
  gap: 20rpx;
  min-height: max(52px, 108rpx);
  padding: 0 var(--b-px);
  border-bottom: none;
  transition: background-color 140ms ease-out;
}
.b-family-edit .b-field:active,
.b-family-edit .b-cta:active {
  opacity: 1;
}
.b-family-edit .b-field-bare {
  min-height: max(48px, 98rpx);
}
.b-label {
  flex: none;
  font-size: max(15px, 30rpx);
  color: var(--care-text);
}
.b-req {
  margin-left: 6rpx;
  color: #c33219;
  font-weight: 600;
}
.b-family-edit .b-input {
  height: max(44px, 88rpx);
  font-size: max(16px, 30rpx);
  font-weight: 500;
  color: #1f1e1c;
  caret-color: var(--care-action);
}
.b-relation-block {
  padding-bottom: 24rpx;
}
.b-family-edit .b-chips {
  gap: 12rpx;
  margin: 0;
  padding: 0 var(--b-px);
}
.b-family-edit .b-chip {
  min-height: 36px;
  padding: 0 22rpx;
  border: 1px solid #e6e3de;
  border-radius: 8rpx;
  background: var(--care-card);
  color: #544b44;
  font-size: max(13px, 26rpx);
  user-select: none;
  transition: background-color 140ms ease-out, border-color 140ms ease-out, color 140ms ease-out;
}
.b-family-edit .b-chip.bc-on {
  background: var(--care-tint);
  border-color: #efac7c;
  color: var(--care-link);
  font-weight: 500;
  box-shadow: none;
}
.b-date-wrap {
  display: flex;
  align-items: center;
  justify-content: flex-end;
  gap: 16rpx;
}
.b-date-val,
.b-clear,
.b-expand-val,
.b-docs-val,
.b-match-act {
  display: inline-flex;
  align-items: center;
}
.b-date-val {
  justify-content: flex-end;
  width: 100%;
  min-height: 44px;
  font-size: max(15px, 30rpx);
  font-weight: 500;
  color: #1f1e1c;
  font-variant-numeric: tabular-nums;
}
.b-placeholder {
  color: var(--care-muted);
  font-weight: 400;
}
.b-clear {
  flex: none;
  min-height: 36px;
  padding: 0 12rpx;
  border-radius: 8rpx;
  font-size: max(13px, 26rpx);
  color: var(--care-muted);
  user-select: none;
}
.b-expand-val {
  gap: 10rpx;
  font-size: max(14px, 28rpx);
}
.b-filled-tag {
  padding: 2rpx 10rpx;
  border-radius: 6rpx;
  background: var(--care-tint);
  color: var(--care-link);
  font-size: max(11px, 22rpx);
  font-weight: 500;
  font-variant-numeric: tabular-nums;
}
.b-chevron {
  width: 11rpx;
  height: 11rpx;
  margin: 0 4rpx 0 2rpx;
  border-right: 3rpx solid #d98253;
  border-bottom: 3rpx solid #d98253;
  transform: rotate(45deg) translate(-2rpx, -2rpx);
  transition: transform 180ms cubic-bezier(0.23, 1, 0.32, 1);
}
.b-chevron-up {
  transform: rotate(-135deg) translate(-2rpx, -2rpx);
}
.b-docs-val {
  font-size: max(14px, 28rpx);
  color: var(--care-muted);
}
.b-docs-saved {
  color: #8f5327;
  font-weight: 500;
}
.b-arrow::after {
  content: '';
  flex: none;
  width: 11rpx;
  height: 11rpx;
  margin: 0 3rpx 0 12rpx;
  border-top: 3rpx solid #c2bdb6;
  border-right: 3rpx solid #c2bdb6;
  transform: rotate(45deg);
}
.b-alert {
  margin: 20rpx var(--b-px) 0;
  background: #fff5ed;
  color: #a93f1f;
  font-size: max(13px, 26rpx);
}
.b-submit-area {
  padding: 28rpx var(--b-px) 32rpx;
}
.b-family-edit .b-cta {
  min-height: 46px;
  border-radius: 10rpx;
  font-size: max(15px, 31rpx);
  user-select: none;
  box-shadow: 0 6rpx 16rpx rgba(233, 99, 34, 0.22);
  transition: transform 140ms cubic-bezier(0.23, 1, 0.32, 1), opacity 140ms ease-out;
}
.b-family-edit .b-cta-press {
  transform: scale(0.985);
  opacity: 0.9;
}
.b-footnote {
  margin: 0;
  padding: 16rpx calc(var(--care-gutter) + 10rpx) 0;
  font-size: max(12px, 24rpx);
}
.b-danger {
  min-height: max(50px, 102rpx);
  font-size: max(15px, 30rpx);
  font-weight: 500;
  user-select: none;
  transition: background-color 140ms ease-out;
}
.b-row-press {
  background: #f7f6f4;
}
.b-invalid {
  padding: 56rpx var(--b-px) 48rpx;
  text-align: center;
}
.b-invalid-title {
  font-size: max(16px, 32rpx);
  font-weight: 600;
  color: #1f1e1c;
}
.b-invalid-desc {
  max-width: 480rpx;
  margin: 12rpx auto 36rpx;
  font-size: max(13px, 26rpx);
}
.b-invalid-cta {
  max-width: 360rpx;
  margin: 0 auto;
}
.b-matches {
  margin-bottom: 18rpx;
  border-radius: 12rpx;
  background: #faf9f7;
  overflow: hidden;
}
.b-match {
  gap: 16rpx;
  min-height: 54px;
  padding: 16rpx 22rpx;
}
.b-match-name {
  font-size: max(15px, 30rpx);
  font-weight: 600;
  color: #1f1e1c;
  overflow-wrap: anywhere;
}
.b-match-sub {
  margin: 4rpx 0 0;
}
.b-match-act {
  flex: none;
  font-size: max(13px, 26rpx);
}
.b-panel-note {
  margin: 0;
  padding: 8rpx 4rpx 28rpx;
  font-size: max(13px, 26rpx);
}
.b-panel-actions {
  display: flex;
  gap: 18rpx;
}
.b-panel-cancel {
  flex: none;
  min-width: 168rpx;
  min-height: 46px;
  padding: 0 24rpx;
  border-radius: 10rpx;
  background: #f2f1ef;
  color: #544b44;
  font-size: max(15px, 30rpx);
  font-weight: 500;
  user-select: none;
}
.b-family-edit .b-panel-confirm {
  box-shadow: none;
  font-size: max(15px, 30rpx);
}
.b-family-edit .b-panel-danger {
  background: #c9472e;
}
@media (prefers-reduced-motion: reduce) {
  .b-family-edit .b-field,
  .b-family-edit .b-chip,
  .b-chevron,
  .b-danger,
  .b-family-edit .b-cta {
    transition: none;
  }
  .b-family-edit .b-cta-press {
    transform: none;
  }
}
@media (max-width: 340px) {
  .b-family-edit {
    --b-px: 22rpx;
  }
  .b-family-edit .b-field {
    gap: 14rpx;
  }
  .b-label {
    font-size: 14px;
  }
  .b-family-edit .b-chip {
    padding: 0 18rpx;
  }
  .b-panel-cancel {
    min-width: 132rpx;
  }
}
/* #endif */
</style>
