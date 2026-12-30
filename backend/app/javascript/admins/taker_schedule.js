document.addEventListener("DOMContentLoaded", () => {
  const root = document.querySelector("[data-groups='时段']");
  if (!root) return;
  root.querySelectorAll("[data-draft-dialog], #remove-group").forEach(dialog => { dialog.dataset.bsStacked = "true"; });
  const { make, groups, picker, selected, short } = window.adminCatalog;
  const times = row => Array.from(row.querySelectorAll("[data-admin-time-field] input"), input => input.value);
  const limited = row => row.querySelector("input[type=radio]:checked")?.value === "only";
  const catalog = row => row.querySelector("[data-catalog]");
  const update = row => {
    catalog(row).hidden = !limited(row);
    // When the list is hidden, the shorter scrolling modal clips the time dropdown.
    row.closest(".modal-dialog")?.classList.toggle("modal-dialog-scrollable", limited(row));
  };
  // Time pickers inside the slot editor must remain visible above its footer.
  // Keep Tabler's menu and direction; use only the actual scrolling ancestor.
  const scheduleTimes = new WeakSet();
  function revealScheduleTime(field) {
    if (scheduleTimes.has(field)) return;
    scheduleTimes.add(field);
    const input = field.querySelector("input");
    const menu = field.querySelector(".dropdown-menu");
    const columns = [...field.querySelectorAll("[data-time-column]")];
    let frame, activeModal;
    input.setAttribute("aria-controls", menu.id);
    const clipping = () => {
      const body = field.closest(".modal-body");
      const scroller = getComputedStyle(body).overflowY === "auto" ? body : field.closest(".modal");
      const rect = scroller.getBoundingClientRect();
      const viewport = window.visualViewport;
      const top = Math.max(rect.top, viewport?.offsetTop || 0);
      const bottom = Math.min(rect.bottom, viewport ? viewport.offsetTop + viewport.height : window.innerHeight);
      return { scroller, top, bottom };
    };
    function fit() {
      cancelAnimationFrame(frame);
      if (!activeModal?.classList.contains("show") || !menu.classList.contains("show")) return;
      const { top, bottom } = clipping();
      columns.forEach(column => column.style.removeProperty("max-height"));
      const rowsHeight = Math.max(...columns.map(column => column.offsetHeight));
      const chromeHeight = menu.offsetHeight - rowsHeight + input.offsetHeight + 4;
      const remaining = Math.max(40, bottom - top - chromeHeight);
      if (remaining < rowsHeight) columns.forEach(column => { column.style.maxHeight = remaining + "px"; });
      const dropdown = window.tabler.Dropdown.getInstance(input);
      dropdown?.update();
      frame = requestAnimationFrame(() => {
        const { scroller, top, bottom } = clipping();
        const rect = menu.getBoundingClientRect();
        if (rect.bottom > bottom - 2) scroller.scrollTop += Math.ceil(rect.bottom - bottom + 2);
        else if (rect.top < top + 2) scroller.scrollTop -= Math.ceil(top - rect.top + 2);
        dropdown?.update();
      });
    }
    // Tabler handles modal/dropdown keydown in ancestor capture handlers.
    // While this picker is open, keep its two existing option lists local.
    function timeMenuKeys(event) {
      if (!field.contains(event.target) || !menu.classList.contains("show")) return;
      if (event.key === "Escape") {
        event.preventDefault();
        event.stopPropagation();
        window.tabler.Dropdown.getInstance(input)?.hide();
        input.focus({ preventScroll: true });
        return;
      }
      const column = event.target.closest("[data-time-column]");
      if (!column || !["ArrowUp", "ArrowDown", "Home", "End"].includes(event.key)) return;
      const available = [...column.querySelectorAll("button:not(:disabled)")];
      const index = available.indexOf(event.target);
      if (index < 0) return;
      const next = event.key === "Home" ? 0 : event.key === "End" ? available.length - 1 :
        Math.max(0, Math.min(available.length - 1, index + (event.key === "ArrowDown" ? 1 : -1)));
      event.preventDefault();
      event.stopPropagation();
      const button = available[next];
      column.querySelectorAll("button").forEach(option => { option.tabIndex = option === button ? 0 : -1; });
      button.focus({ preventScroll: true });
      const row = button.getBoundingClientRect(), view = column.getBoundingClientRect();
      if (row.bottom > view.bottom) column.scrollTop += row.bottom - view.bottom;
      else if (row.top < view.top) column.scrollTop -= view.top - row.top;
    }
    input.addEventListener("shown.bs.dropdown", () => {
      activeModal = field.closest(".modal");
      activeModal.addEventListener("hidden.bs.modal", cleanup, { once: true });
      window.addEventListener("keydown", timeMenuKeys, true);
      fit();
      window.addEventListener("resize", fit);
      window.visualViewport?.addEventListener("resize", fit);
    });
    function cleanup() {
      cancelAnimationFrame(frame);
      activeModal?.removeEventListener("hidden.bs.modal", cleanup);
      activeModal = null;
      window.removeEventListener("keydown", timeMenuKeys, true);
      window.removeEventListener("resize", fit);
      window.visualViewport?.removeEventListener("resize", fit);
      columns.forEach(column => column.style.removeProperty("max-height"));
    }
    input.addEventListener("hidden.bs.dropdown", cleanup);
  }
  const valid = time => /^([01]\d|2[0-3]):[0-5]\d$/.test(time);
  const form = root.closest("form");
  const find = selector => form.querySelector(selector);
  const data = JSON.parse(form.dataset.schedule);
  const dates = !!data.dates;
  const weekday = day => dates ? String(new Date(day + "T00:00:00Z").getUTCDay() || 7) : day;
  const label = day => "周" + "一二三四五六日"[Number(weekday(day)) - 1];
  const title = day => dates ? day + " " + label(day) : "每" + label(day);
  const original = day => data.dates?.[day] ?? data.weekly[weekday(day)];
  const exception = day => Object.hasOwn(data.dates || {}, day);
  const asSlot = slot => ({
    start: slot.start, end: slot.end, scope: slot.scope || (slot.service_ids ? "only" : "all"),
    service_ids: (slot.service_ids || []).map(String).sort()
  });
  const baseline = day => {
    const slots = original(day);
    return { mode: slots?.length === 0 ? "rest" : "work", slots: (slots || []).map(asSlot) };
  };
  const changes = new Map(Object.entries(data.changes));
  const days = new Set(dates ? [data.anchor, ...changes.keys()] : ["1", "2", "3", "4", "5", "6", "7"]);
  const draft = day => changes.get(day) || baseline(day);
  const mode = () => form.elements["shift[mode]"].value;
  const info = find("[data-mode-info]");
  const error = find("[data-schedule-error]");
  const saveCount = find("[data-save-count]");
  const copy = find("#schedule-copy");
  const dateInput = find("#schedule-dates");
  let current = data.focus, loading = true;

  function showDays() {
    const buttons = [...days].sort().map(day => {
      const state = draft(day);
      const button = make("button", "btn h-auto w-100 flex-column py-2 px-1 gap-1" + (day === current ? " btn-primary" : ""));
      button.type = "button";
      button.dataset.editDay = day;
      button.setAttribute("aria-pressed", String(day === current));
      const name = dates ? day.slice(5).replace("-", "/") + " " + label(day) : label(day);
      const text = make("span", dates ? "fw-medium small" : "fw-medium", name);
      if (changes.has(day)) {
        text.append(make("span", "ms-1", "•"));
        button.title = "有未保存的修改";
      }
      const summary = state.mode === "restore" ? "恢复每周" : state.mode === "rest" ? "休息" :
        state.slots.length ? state.slots.length + " 段" : "未排班";
      button.append(text, make("span", "small " + (day === current ? "text-white" : "text-secondary"), summary));
      const cell = make("div", dates ? "col-4 col-sm-3 col-md-2" : "col-3 col-md");
      cell.append(button);
      button.onclick = () => switchDay(day);
      return cell;
    });
    find("[data-days-list]").replaceChildren(...buttons);
    saveCount.textContent = changes.size ? "（" + changes.size + " 天）" : "";
    find("[data-save-actions] [data-admin-submit]").disabled = !changes.size || !copy.hidden;
    find("[data-copy]").hidden = mode() === "restore";
  }

  function fill(row, slot) {
    const fields = row.querySelectorAll("[data-admin-time-field] input");
    fields[0].value = slot.start;
    fields[1].value = slot.end;
    row.querySelector('input[value="' + (slot.scope === "only" ? "only" : "all") + '"]').checked = true;
    const ids = new Set((slot.service_ids || []).map(String));
    row.querySelectorAll("[data-item] input").forEach(box => { box.checked = ids.delete(box.value); });
    if (ids.size) row.dataset.missing = JSON.stringify([...ids]);
  }

  function readSlot(row) {
    const [start, end] = times(row);
    const ids = selected(row).map(item => item.querySelector("input").value);
    if (row.dataset.missing) ids.push(...JSON.parse(row.dataset.missing));
    return { start, end, scope: limited(row) ? "only" : "all", service_ids: limited(row) ? ids.sort() : [] };
  }

  function remember(rows) {
    if (loading) return;
    error.textContent = "";
    const edit = { mode: mode(), slots: rows.map(readSlot).sort((a, b) => a.start.localeCompare(b.start)) };
    const before = baseline(current);
    if (edit.mode === before.mode && (edit.mode === "rest" || JSON.stringify(edit.slots) === JSON.stringify(before.slots))) {
      changes.delete(current);
    } else {
      changes.set(current, edit);
    }
    showDays();
  }

  function updateMode() {
    root.hidden = mode() !== "work";
    info.hidden = !root.hidden;
    if (mode() === "rest") info.textContent = dates ? "仅这一天休息，其他日期不变。" : title(current) + "全天休息，已调班的日期除外。";
    if (mode() === "restore") {
      const slots = data.weekly[weekday(current)];
      const plan = slots?.length ? slots.map(s => s.start + "–" + s.end).join("、") : slots ? "全天休息" : "未排班";
      info.textContent = "保存后沿用" + label(current) + "安排，" + plan + "。";
    }
  }

  function switchDay(day) {
    loading = true;
    current = day;
    const state = draft(day);
    find("[data-current-day]").textContent = title(day);
    find("[data-origin]").hidden = !dates;
    find("[data-origin]").textContent = exception(day) ? "已调整" : "沿用每周排班";
    if (dates) {
      const restore = find("#shift_mode_restore");
      restore.disabled = !exception(day);
      restore.nextElementSibling.hidden = restore.disabled;
    }
    form.elements["shift[mode]"].value = state.mode;
    editor.replace(state.slots || baseline(day).slots, fill);
    updateMode();
    toggleCopy(false);
    loading = false;
    showDays();
  }

  function toggleCopy(open) {
    copy.hidden = !open;
    find("[data-copy]").setAttribute("aria-expanded", String(open));
    if (open) {
      const targets = [...days].filter(day => day !== current).sort();
      find("[data-copy-notice]").textContent = targets.length ?
        "将用" + title(current) + "的安排替换所选" + (dates ? "日期" : "星期") + "的全部时段，包括未保存的修改。" : "请先在上方加入其他日期。";
      find("[data-targets]").replaceChildren(...targets.map(day => {
        const wrap = make("label", "form-check mb-0");
        const box = make("input", "form-check-input");
        box.type = "checkbox";
        box.value = day;
        wrap.append(box, make("span", "form-check-label", dates ? day : label(day)));
        return wrap;
      }));
      find("[data-all-days]").disabled = !targets.length;
      find("[data-apply-copy]").disabled = true;
    }
    if (!loading) showDays();
  }
  const targets = () => Array.from(copy.querySelectorAll("input:checked"));
  copy.onchange = () => { find("[data-apply-copy]").disabled = !targets().length; };
  find("[data-copy]").onclick = () => toggleCopy(copy.hidden);
  find("[data-cancel-copy]").onclick = () => toggleCopy(false);
  find("[data-all-days]").onclick = () => {
    const select = !!copy.querySelector("input:not(:checked)");
    copy.querySelectorAll("input").forEach(box => { box.checked = select; });
    copy.onchange();
  };
  find("[data-apply-copy]").onclick = () => {
    const source = draft(current);
    if (source.mode === "work" && !source.slots.length) {
      error.textContent = "请先设置时段或选择全天休息。";
      return;
    }
    for (const box of targets()) {
      const day = box.value;
      const before = baseline(day);
      const same = before.mode === source.mode && (source.mode === "rest" ||
        JSON.stringify(before.slots) === JSON.stringify(source.slots));
      if (same && (!dates || exception(day))) changes.delete(day);
      else changes.set(day, source);
    }
    error.textContent = "";
    toggleCopy(false);
  };
  if (dates) find("[data-add-days]").onclick = () => {
    const picked = dateInput.value.split(/[,，]/).map(value => value.trim());
    if (!picked.every(d => /^[1-9]\d{3}-\d\d-\d\d$/.test(d) && !isNaN(Date.parse(d)) && new Date(d).toISOString().startsWith(d))) {
      error.textContent = "请选择有效日期。";
      return;
    }
    picked.forEach(day => days.add(day));
    window.tabler.Datepicker.getInstance(dateInput)?.setSelectedDates([]);
    dateInput.value = "";
    error.textContent = "";
    if (copy.hidden) switchDay(changes.has(current) ? current : picked[0]);
    else toggleCopy(true);
  };

  form.querySelectorAll("[name='shift[mode]']").forEach(button => button.addEventListener("change", () => {
    toggleCopy(false);
    updateMode();
    remember(editor.rows());
  }));
  find("[data-edit-schedule]")?.addEventListener("click", () => {
    find("[data-schedule-review]").remove();
    find("[data-review-actions]").remove();
    find("[data-schedule-draft]").hidden = false;
    find("[data-save-actions]").classList.remove("d-none");
    find("[data-edit-day][aria-pressed=true]").focus();
  });
  form.addEventListener("submit", event => {
    if (find("[data-review-actions]")) {
      if (event.submitter !== find("[data-confirm-schedule]")) {
        event.preventDefault();
        return;
      }
      find("#shift_confirmation").disabled = false;
    }
    if (!changes.size || !copy.hidden || dateInput?.value) {
      event.preventDefault();
      error.textContent = dateInput?.value ? "请先加入所选日期，或清空日期输入框。" : "请先完成排班修改。";
      return;
    }
    find("#shift_changes").value = JSON.stringify(Object.fromEntries(changes));
    find("#shift_focus").value = current;
  });
  form.addEventListener("formdata", event => {
    for (const name of [...event.formData.keys()]) if (name.startsWith("shift[slots]")) event.formData.delete(name);
  });
  const modal = form.closest(".modal");
  function warn(on) {
    (find("[data-review-actions]") || find("[data-save-actions]")).classList.toggle("d-none", on);
    find("[data-discard-days]").hidden = !on;
    const focus = on ? find("[data-continue]") : find("[data-edit-schedule]") || find("[data-save-actions] [data-bs-dismiss]");
    focus.focus({ preventScroll: true });
  }
  modal.addEventListener("hide.bs.modal", event => {
    if (changes.size) { event.preventDefault(); warn(true); }
  });
  find("[data-continue]").onclick = () => warn(false);
  find("[data-abandon-days]").onclick = () => {
    changes.clear();
    window.tabler.Modal.getInstance(modal).hide();
  };
  const editor = groups(root, {
    prepare(row) {
      window.initializeAdminSelects(row);
      window.initializeAdminTimes(row);
      row.querySelectorAll("[data-admin-time-field]").forEach(revealScheduleTime);
      picker(catalog(row)).reset();
    },
    update,
    restore: update,
    validate(row, rows) {
      const [start, stop] = times(row);
      if (!valid(start) || (!valid(stop) && stop !== "24:00") || start >= stop) return "请填写有效起止时间，跨日时请在 24:00 拆开。";
      if (limited(row) && !selected(row).length) return "请至少选择一个有效项目。";
      if (rows.some(other => other !== row && times(other)[0] < stop && times(other)[1] > start)) return "与已有时段重叠，请调整起止时间。";
      delete row.dataset.missing;
    },
    render: remember,
    describe(row) {
      const names = selected(row).map(item => item.dataset.choiceName);
      const lost = row.dataset.missing;
      return [times(row).join("–"), limited(row) ? "仅指定项目" : "全部可接项目",
        limited(row) ? (lost ? "项目已失效，请重新选择" : short(names)) : ""];
    }
  });
  switchDay(current);
});
