<script setup>
defineProps({
  editor: { type: Object, required: true },
  draftMode: { type: String, required: true },
  draftSlots: { type: Array, required: true },
  preview: { type: Object, default: null },
  confirmOpen: Boolean,
  formError: { type: String, default: '' },
  notice: { type: String, default: '' },
  noticeTone: { type: String, default: '' },
  needsVerification: Boolean,
  previewing: Boolean,
  submitting: Boolean,
  reloading: Boolean,
  canEdit: Boolean,
  secondAppearance: Boolean,
})

const emit = defineEmits([
  'mode',
  'add-slot',
  'remove-slot',
  'start',
  'end',
  'restrict',
  'toggle-service',
  'remove-unknown',
  'preview',
  'open-confirm',
  'cancel-confirm',
  'confirm-save',
  'acknowledge',
  'reload',
])

function serviceName(services, id) {
  const hit = services.find((item) => item.id === id)
  return hit ? hit.name : '历史/已移除项目 #' + id
}

function unknownIds(services, ids) {
  const known = new Set(services.map((item) => item.id))
  return ids.filter((id) => !known.has(id))
}
</script>

<template>
  <view class="live-editor">
    <view class="bc-card head-card">
      <view class="bc-between head-line">
        <view class="bc-title head-title">{{ editor.title }}</view>
        <text class="source-tag" :class="editor.source">{{ editor.sourceLabel }}</text>
      </view>
      <view class="bc-note">
        {{
          editor.isWeekly
            ? '每周重复生效，已单独调整的日期不受影响（北京时间）。'
            : '单日调整将替换当天全部时段，不影响其他日期（北京时间）。'
        }}
      </view>
      <view class="bc-row saved-row">
        <text class="field-label">当前已保存</text>
        <text class="bc-val">{{ editor.stateLabel }}{{ editor.slots.length ? ' · ' + editor.slots.length + ' 个时段' : '' }}</text>
      </view>
      <view v-if="editor.slots.length" class="saved-slots">
        <view v-for="(slot, idx) in editor.slots" :key="slot.start + '-' + slot.end + '-' + idx" class="saved-slot">
          <text class="slot-time">{{ slot.start }} – {{ slot.end }}</text>
          <text class="saved-scope" :class="{ warn: slot.hasUnknown }">{{ slot.serviceText }}</text>
        </view>
      </view>
    </view>

    <view
      v-if="notice && !needsVerification"
      class="bc-alert bc-spaced"
      :class="noticeTone === 'success' ? 'notice-success' : 'notice-warning'"
      role="status"
    >
      {{ notice }}
    </view>

    <view v-if="needsVerification" class="bc-card">
      <view class="bc-alert notice-warning" role="alert">{{ notice }}</view>
      <view class="bc-note">系统已重新读取最新已保存排班，请核对上方内容后再决定是否继续修改。</view>
      <view class="action-row">
        <view class="bc-line action-btn" aria-role="button" hover-class="bc-press" @tap="emit('reload')">重新读取</view>
        <view class="bc-primary action-btn" aria-role="button" hover-class="bc-press" @tap="emit('acknowledge')">
          已核对，继续编辑
        </view>
      </view>
    </view>

    <template v-else>
      <view class="bc-card">
        <view class="bc-title">调整方式</view>
        <view class="bc-options mode-options">
          <view
            class="bc-chip mode-chip"
            :class="{ 'bc-on': draftMode === 'work', 'bc-muted': !canEdit }"
            aria-role="button"
            @tap="emit('mode', 'work')"
          >
            安排工作时段
          </view>
          <view
            class="bc-chip mode-chip"
            :class="{ 'bc-on': draftMode === 'rest', 'bc-muted': !canEdit }"
            aria-role="button"
            @tap="emit('mode', 'rest')"
          >
            设为全天休息
          </view>
          <view
            v-if="editor.canRestore"
            class="bc-chip mode-chip"
            :class="{ 'bc-on': draftMode === 'restore', 'bc-muted': !canEdit }"
            aria-role="button"
            @tap="emit('mode', 'restore')"
          >
            恢复每周排班
          </view>
        </view>
        <view v-if="draftMode === 'rest'" class="bc-note">
          保存后当天将设为全天休息，不接受新预约；已有预约不会自动取消，需由客服协调。
        </view>
        <view v-else-if="draftMode === 'restore'" class="bc-note">
          恢复后，当天将按每周排班接单。
        </view>
      </view>

      <template v-if="draftMode === 'work'">
        <view v-for="(slot, i) in draftSlots" :key="slot.uid" class="bc-card slot-card">
          <view class="bc-between slot-head">
            <view class="bc-title head-title">时段 {{ i + 1 }}</view>
            <view class="remove-btn" aria-role="button" hover-class="bc-press" @tap="emit('remove-slot', i)">
              删除
            </view>
          </view>

          <view class="time-row">
            <picker
              class="time-picker"
              mode="time"
              :value="slot.start"
              :disabled="!canEdit"
              @change="emit('start', i, $event.detail.value)"
            >
              <view class="time-box" hover-class="bc-press">{{ slot.start }}</view>
            </picker>
            <text class="time-sep">至</text>
            <picker
              class="time-picker"
              mode="time"
              :value="slot.end === '24:00' ? '23:59' : slot.end"
              :disabled="!canEdit"
              @change="emit('end', i, $event.detail.value)"
            >
              <view class="time-box" hover-class="bc-press">{{ slot.end }}</view>
            </picker>
            <view
              class="midnight-btn"
              :class="{ active: slot.end === '24:00' }"
              aria-role="button"
              hover-class="bc-press"
              @tap="emit('end', i, '24:00')"
            >
              至24:00
            </view>
          </view>

          <view class="bc-options restrict-options">
            <view
              class="bc-chip restrict-chip"
              :class="{ 'bc-on': !slot.restricted, 'bc-muted': !canEdit }"
              aria-role="button"
              @tap="emit('restrict', i, false)"
            >
              不限服务项目
            </view>
            <view
              class="bc-chip restrict-chip"
              :class="{ 'bc-on': slot.restricted, 'bc-muted': !canEdit }"
              aria-role="button"
              @tap="emit('restrict', i, true)"
            >
              指定服务项目
            </view>
          </view>

          <view v-if="slot.restricted" class="service-box">
            <view v-if="unknownIds(editor.services, slot.serviceIds).length" class="bc-alert unknown-box">
              <view>请移除已失效的项目，或选择“不限服务项目”。</view>
              <view class="unknown-list">
                <view
                  v-for="uid in unknownIds(editor.services, slot.serviceIds)"
                  :key="uid"
                  class="unknown-chip"
                  aria-role="button"
                  hover-class="bc-press"
                  @tap="emit('remove-unknown', i, uid)"
                >
                  移除 {{ serviceName(editor.services, uid) }} ×
                </view>
              </view>
            </view>

            <view v-if="editor.services.length" class="bc-options service-options">
              <view
                v-for="svc in editor.services"
                :key="svc.id"
                class="bc-chip service-chip"
                :class="{ 'bc-on': slot.serviceIds.includes(svc.id), 'bc-muted': !canEdit }"
                aria-role="checkbox"
                :aria-checked="slot.serviceIds.includes(svc.id)"
                @tap="emit('toggle-service', i, svc.id)"
              >
                {{ svc.name }}
              </view>
            </view>
            <view v-else class="bc-note">暂无可选项目，请选择“不限服务项目”或全天休息。</view>
          </view>
        </view>

        <view class="bc-card add-card">
          <view v-if="!draftSlots.length" class="bc-note">尚未添加工作时段，请添加时段或改设全天休息。</view>
          <view
            class="bc-line action-btn"
            :class="{ 'bc-muted': !canEdit }"
            aria-role="button"
            hover-class="bc-press"
            @tap="emit('add-slot')"
          >
            添加工作时段
          </view>
          <view class="bc-note">跨日班请分两天设置（例如当日 22:00–24:00、次日 00:00–02:00）；时段不能重叠。</view>
        </view>
      </template>

      <view v-if="formError" class="bc-alert bc-spaced notice-warning" role="alert">{{ formError }}</view>

      <view v-if="preview" class="bc-card preview-card">
        <view class="bc-title">预览结果（尚未保存）</view>
        <view class="bc-row">
          <text class="field-label">变更方式</text>
          <text class="bc-val">{{ preview.modeLabel }}</text>
        </view>
        <view class="bc-row">
          <text class="field-label">原排班</text>
          <text class="bc-val">{{ preview.beforeSummary }}</text>
        </view>
        <view class="bc-row">
          <text class="field-label">变更后</text>
          <text class="bc-val">{{ preview.sourceLabel }} · {{ preview.stateLabel }}</text>
        </view>
        <view v-if="preview.slots.length" class="saved-slots">
          <view
            v-for="(slot, idx) in preview.slots"
            :key="slot.start + '-' + slot.end + '-' + idx"
            class="saved-slot"
          >
            <text class="slot-time">{{ slot.start }} – {{ slot.end }}</text>
            <text class="saved-scope" :class="{ warn: slot.hasUnknown }">{{ slot.serviceText }}</text>
          </view>
        </view>
        <view v-if="preview.hasUnknownServices" class="bc-alert notice-warning">
          恢复后的周排班含历史或已移除的服务项目，请核对是否符合预期。
        </view>

        <view class="bc-row impact-head">
          <text class="field-label">受影响预约</text>
          <text class="bc-val" :class="{ 'warn-text': preview.affectedCount > 0 }">
            {{ preview.affectedCount }} 段
          </text>
        </view>
        <view v-if="preview.contactRequired" class="bc-alert notice-warning">
          需要客服联系协调。系统不会自动取消、改期或调整任何已有预约。
        </view>
        <view v-if="preview.affected.length" class="impact-list">
          <view
            v-for="(item, idx) in preview.affected"
            :key="item.kind + '-' + item.from + '-' + idx"
            class="impact-item"
          >
            <text class="impact-kind">{{ item.kindLabel }}</text>
            <text class="impact-time">{{ item.rangeText }}</text>
          </view>
        </view>
        <view v-else class="bc-note">本次预览未发现受影响的预约时段。</view>
      </view>

      <view class="bc-bar editor-bar">
        <view
          class="bar-btn"
          :class="[preview ? 'bc-line' : 'bc-primary bc-grow', { 'bc-muted': !canEdit }]"
          aria-role="button"
          hover-class="bc-press"
          @tap="emit('preview')"
        >
          {{ previewing ? '正在预览…' : preview ? '重新预览' : '预览变化' }}
        </view>
        <view
          v-if="preview"
          class="bc-primary bc-grow bar-btn"
          :class="{ 'bc-muted': !canEdit }"
          aria-role="button"
          hover-class="bc-press"
          @tap="emit('open-confirm')"
        >
          确认并提交
        </view>
      </view>
    </template>

    <custom-panel
      v-if="confirmOpen && preview"
      sensitive
      :second="secondAppearance"
      title="确认保存排班"
      @close="emit('cancel-confirm')"
    >
      <view class="confirm-body">
        <view class="bc-row">
          <text class="field-label">目标日期</text>
          <text class="bc-val">{{ preview.title }}</text>
        </view>
        <view class="bc-row">
          <text class="field-label">调整方式</text>
          <text class="bc-val">{{ preview.modeLabel }}</text>
        </view>
        <view class="bc-row">
          <text class="field-label">生效结果</text>
          <text class="bc-val">{{ preview.sourceLabel }} · {{ preview.stateLabel }}</text>
        </view>
        <view v-if="preview.slots.length" class="saved-slots">
          <view
            v-for="(slot, idx) in preview.slots"
            :key="slot.start + '-' + slot.end + '-' + idx"
            class="saved-slot"
          >
            <text class="slot-time">{{ slot.start }} – {{ slot.end }}</text>
            <text class="saved-scope" :class="{ warn: slot.hasUnknown }">{{ slot.serviceText }}</text>
          </view>
        </view>
        <view class="bc-row">
          <text class="field-label">受影响预约</text>
          <text class="bc-val" :class="{ 'warn-text': preview.affectedCount > 0 }">
            {{ preview.affectedCount }} 段
          </text>
        </view>
        <view v-if="preview.contactRequired" class="bc-alert notice-warning">
          本次变更需要客服联系协调；确认后仍不会自动调整已有预约。
        </view>
        <view class="action-row">
          <view class="bc-line action-btn" aria-role="button" hover-class="bc-press" @tap="emit('cancel-confirm')">
            返回修改
          </view>
          <view
            class="bc-primary action-btn"
            :class="{ 'bc-muted': submitting || reloading }"
            aria-role="button"
            hover-class="bc-press"
            @tap="emit('confirm-save')"
          >
            {{ submitting ? '正在保存…' : '确认保存' }}
          </view>
        </view>
      </view>
    </custom-panel>
  </view>
</template>

<style scoped>
.live-editor {
  font-variant-numeric: tabular-nums;
  overflow-wrap: anywhere;
  padding-bottom: calc(104px + env(safe-area-inset-bottom));
}
.head-line,
.slot-head {
  align-items: center;
  flex-wrap: wrap;
  gap: 8px;
}
.head-title {
  margin-bottom: 0;
  min-width: 0;
}
.source-tag {
  flex: none;
  padding: 3px 9px;
  border-radius: 6px;
  font-size: 12px;
  font-weight: 500;
  background: var(--care-tint, #ebf6f0);
  color: var(--care-link);
}
.source-tag.none {
  background: var(--care-background);
  color: var(--care-muted);
}
.field-label {
  flex: none;
  white-space: nowrap;
}
.saved-row {
  padding-top: 8px;
}
.saved-slots {
  border-top: 1px solid var(--care-border);
  margin-top: 6px;
  padding-top: 6px;
}
.saved-slot {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 8px;
  padding: 6px 0;
  font-size: 13px;
}
.slot-time {
  flex: none;
  font-weight: 600;
  color: var(--care-text);
  white-space: nowrap;
}
.saved-scope {
  flex: 1;
  min-width: 0;
  text-align: right;
  color: var(--care-muted);
}
.saved-scope.warn,
.warn-text {
  color: #85400d;
  font-weight: 600;
}
.live-editor .bc-alert.notice-success {
  background: #e7f6ed;
  color: #19684d;
}
.live-editor .bc-alert.notice-warning {
  background: #fff4e6;
  color: #85400d;
}
.mode-options,
.restrict-options,
.service-options {
  gap: 8px;
}
.mode-chip,
.restrict-chip {
  flex: 1 1 28%;
  min-width: 0;
  min-height: 44px;
  text-align: center;
  padding: 8px 8px;
}
.service-chip {
  min-height: 40px;
  padding: 8px 12px;
}
.remove-btn {
  min-height: 44px;
  min-width: 48px;
  display: flex;
  align-items: center;
  justify-content: flex-end;
  color: #b24e34;
  font-size: 13px;
  font-weight: 500;
}
.time-row {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 6px;
  margin-top: 8px;
}
.time-picker {
  flex: 1 1 82px;
  min-width: 0;
}
.time-box {
  min-height: 44px;
  border-radius: 10px;
  background: var(--care-background);
  display: flex;
  align-items: center;
  justify-content: center;
  font-size: 15px;
  font-weight: 600;
  color: var(--care-text);
}
.time-sep {
  flex: none;
  color: var(--care-muted);
  font-size: 13px;
}
.midnight-btn {
  flex: none;
  margin-left: auto; /* 换行时仍靠右，对齐结束时间 */
  min-height: 44px;
  padding: 0 10px;
  border-radius: 10px;
  background: var(--care-tint, #ebf6f0);
  color: var(--care-link);
  font-size: 12px;
  font-weight: 500;
  display: flex;
  align-items: center;
  white-space: nowrap;
}
.midnight-btn.active {
  background: var(--care-link);
  color: white;
}
.midnight-btn.bc-press {
  box-shadow: inset 0 0 0 1px var(--care-link);
}
.midnight-btn.active.bc-press {
  opacity: 0.85;
}
.service-box {
  margin-top: 6px;
}
.live-editor .bc-alert.unknown-box {
  background: #fff4e6;
  color: #85400d;
}
.unknown-list {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  margin-top: 8px;
}
.unknown-chip {
  min-height: 36px;
  padding: 6px 10px;
  border-radius: 8px;
  background: white;
  border: 1px solid #e6b88a;
  color: #85400d;
  font-size: 12px;
  display: flex;
  align-items: center;
}
.impact-head {
  margin-top: 6px;
  border-top: 1px dashed var(--care-border);
  padding-top: 10px;
}
.impact-list {
  margin-top: 6px;
}
.impact-item {
  display: flex;
  align-items: center;
  justify-content: space-between;
  flex-wrap: wrap;
  gap: 4px 10px;
  padding: 8px 10px;
  margin-top: 6px;
  border-radius: 10px;
  background: var(--care-background);
  font-size: 13px;
}
.impact-kind {
  font-weight: 600;
  color: var(--care-text);
}
.impact-time {
  color: var(--care-muted);
}
.action-row {
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
  margin-top: 14px;
}
.action-btn {
  flex: 1 1 120px;
  min-height: 44px;
  text-align: center;
}
.editor-bar {
  flex-wrap: wrap;
}
.bar-btn {
  min-width: 0;
  text-align: center;
  padding-inline: 12px;
}
.confirm-body {
  padding: 4px 2px 12px;
}
</style>
