document.addEventListener("DOMContentLoaded", () => {
  const root = document.querySelector("[data-notice-url]");
  if (!root) return;

  // A failed retry edit belongs to the current account dialog. Only a saved edit reloads the list.
  const retryDialog = document.getElementById("notice-settings");
  const interval = retryDialog?.querySelector("#buyer_rule_notice_retry_minutes");
  if (interval) {
    const form = interval.form;
    const originalDescription = interval.getAttribute("aria-describedby");
    const clearError = () => {
      form.querySelector("[data-dialog-error]")?.remove();
      interval.removeAttribute("aria-invalid");
      interval.classList.remove("is-invalid");
      if (originalDescription) interval.setAttribute("aria-describedby", originalDescription);
      else interval.removeAttribute("aria-describedby");
    };
    const showError = (message, invalid = false) => {
      const error = document.createElement("div");
      error.setAttribute("data-dialog-error", "");
      error.setAttribute("role", "alert");
      error.textContent = message;
      if (invalid) {
        error.id = "retry-help";
        error.className = "invalid-feedback d-block";
        interval.after(error);
        interval.classList.add("is-invalid");
        interval.setAttribute("aria-invalid", "true");
        interval.setAttribute("aria-describedby", [error.id, originalDescription].filter(Boolean).join(" "));
        interval.focus();
      } else {
        error.className = "alert alert-danger";
        error.tabIndex = -1;
        form.querySelector(".modal-body").prepend(error);
        error.focus();
      }
    };
    retryDialog.addEventListener("hidden.bs.modal", clearError);
    retryDialog.addEventListener("hide.bs.modal", event => {
      if (form.hasAttribute("aria-busy")) event.preventDefault();
    });
    form.addEventListener("submit", async event => {
      event.preventDefault();
      if (form.hasAttribute("aria-busy")) return;
      clearError();
      window.adminForms.setBusy(form, true);
      interval.readOnly = true;
      try {
        const response = await fetch(form.action, {
          method: "POST", body: new FormData(form), signal: AbortSignal.timeout(15000),
          headers: { "X-Requested-With": "XMLHttpRequest", "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content || "" }
        });
        if (response.status === 403) return showError("无权修改提醒设置，请刷新后核对权限。");
        const result = await response.json();
        if (window.handleStarterDemoResponse?.(result)) return;
        if (response.ok && result.redirect) location.assign(result.redirect);
        else if (result.error) showError(result.error, result.invalid);
        else throw new Error();
      } catch {
        showError("保存结果未确认，请刷新页面核对重试间隔。");
      } finally {
        interval.readOnly = false;
        window.adminForms.setBusy(form, false);
      }
    });
  }

  const feedback = root.querySelector("[data-template-feedback]");
  let timer, action = 0;
  function placeFeedback() {
    // Keep the notice on the first visible divider, clear of the navigation
    // and the text and buttons on both sides of the divider.
    const alert = feedback.firstElementChild;
    if (!alert) return;
    const middle = alert.offsetTop + alert.offsetHeight / 2;
    const row = Array.from(root.querySelectorAll("tr[data-template-event]")).find(item => {
      const box = item.getBoundingClientRect();
      return box.bottom >= middle && box.bottom + middle <= window.innerHeight;
    });
    feedback.style.marginTop = row ? (row.getBoundingClientRect().bottom - middle) + "px" : "";
  }
  window.addEventListener("scroll", placeFeedback, { passive: true });
  function clearFeedback() {
    ++action;
    clearTimeout(timer);
    feedback.replaceChildren();
    return action;
  }

  function report(text, failed = false) {
    const alert = root.querySelector("[data-template-flash]").content.firstElementChild.cloneNode(true);
    if (failed) alert.classList.replace("alert-success", "alert-danger");
    alert.classList.add("py-0", "px-2", "lh-sm", "mb-0");
    alert.textContent = text;
    clearFeedback();
    feedback.append(alert);
    requestAnimationFrame(placeFeedback);
    timer = setTimeout(clearFeedback, failed ? 8000 : 3500);
  }
  const previous = document.querySelector("#content > div > .alert-success");
  if (previous) {
    report(previous.textContent);
    previous.remove();
  }
  document.addEventListener("show.bs.modal", clearFeedback);
  window.addEventListener("pagehide", clearFeedback);

  const headers = { Accept: "application/json", "Content-Type": "application/json",
    "X-CSRF-Token": document.querySelector("meta[name='csrf-token']")?.content || "" };

  function reflect(button, result) {
    const priority = button.hasAttribute("data-priority");
    const active = result.value === (priority ? "important" : "1");
    const next = priority ? (active ? "ordinary" : "important") : (active ? "0" : "1");
    const text = priority ? (active ? "重要" : "普通") : (active ? "已开启" : "已关闭");
    button.dataset.noticeToken = result.token || "";
    button.disabled = !result.token;
    button.value = next;
    button.querySelector("span").textContent = priority ? (active ? "设为普通" : "设为重要") : (active ? "关闭" : "开启");
    const selector = priority ? "[data-importance-state]" : "[data-notice-state]";
    button.closest("tr").querySelectorAll(selector).forEach(item => {
      const unknown = result.value === "unset";
      const tone = unknown ? "warning" : !active ? "secondary" : priority ? "orange" : "success";
      item.className = "badge bg-" + tone + "-lt";
      item.textContent = unknown ? result.status : text;
    });
  }

  let lastButton;
  root.addEventListener("click", async event => {
    const button = event.target.closest("button[data-notice-field]");
    if (!button || (lastButton === button && event.detail > 1) || button.hasAttribute("aria-busy") || !button.dataset.noticeToken) return;
    lastButton = button;
    const id = clearFeedback();
    button.setAttribute("aria-busy", "true");
    const field = button.dataset.noticeField;
    const url = new URL(root.dataset.noticeUrl, location.href);
    url.searchParams.set("field", field);
    const body = { buyer_rule: { [field]: button.value }, buyer_token: { [field]: button.dataset.noticeToken } };
    try {
      const response = await fetch(url, { method: "PATCH", headers, body: JSON.stringify(body) });
      const result = await response.json();
      if (window.handleStarterDemoResponse?.(result)) return;
      if (result.field !== field) throw new Error();
      reflect(button, result);
      if (id === action) report(result.error || "提醒设置已保存", !response.ok);
    } catch {
      // A lost response may follow a committed write. Only read back this
      // field; never repeat the mutation or guess which value won.
      try {
        const response = await fetch(url, { headers });
        const current = await response.json();
        if (!response.ok || current.field !== field) throw new Error();
        reflect(button, current);
        if (id === action) report("保存结果未确认，已显示当前设置", true);
      } catch {
        reflect(button, { value: "unset", status: "请刷新后核对" });
        if (id === action) report("无法核对当前设置，请刷新并检查权限", true);
      }
    } finally {
      button.removeAttribute("aria-busy");
    }
  });

  const dialog = root.querySelector("#template-binding");
  let revision = root.dataset.revision;
  const bindings = JSON.parse(root.dataset.bindings);
  function bindingChanged(item, event, binding, title, result) {
    const drafts = { ...currentDrafts() };
    delete drafts[event];
    revision = String(result.revision);
    storeDrafts(drafts);
    if (binding) bindings[event] = binding;
    else delete bindings[event];
    root.querySelectorAll("[data-template-unbind-revision]").forEach(input => { input.value = revision; });
    item.removeAttribute("data-template-outdated");
    item.querySelectorAll("[data-template-title]").forEach(cell => {
      cell.textContent = title || (cell.tagName === "TD" ? "—" : "");
    });
    item.querySelectorAll("[data-template-status]").forEach(status => {
      status.className = binding ? "badge bg-success-lt" : "badge bg-secondary-lt";
      status.textContent = binding ? "已绑定" : "未绑定";
    });
    const label = item.querySelector("[data-template-edit-label]");
    if (label) label.textContent = binding ? "修改" : "绑定";
    item.querySelector("[data-template-unbind]").classList.toggle("d-none", !binding);
  }
  root.querySelectorAll("[data-template-remove]").forEach(remove => {
    remove.addEventListener("submit", async event => {
      event.preventDefault();
      const name = remove.dataset.templateRemove;
      if (remove.hasAttribute("aria-busy") || !bindings[name]) return;
      remove.setAttribute("aria-busy", "true");
      const id = clearFeedback();
      try {
        const body = JSON.stringify({ template_binding: { event: name, revision } });
        const response = await fetch(remove.action, { method: "DELETE", headers, body });
        const result = await response.json();
        if (window.handleStarterDemoResponse?.(result)) return;
        if (!response.ok) {
          if (id === action) report(result.error || "未能解除绑定", true);
          return;
        }
        const item = root.querySelector(`[data-template-event="${CSS.escape(name)}"]`);
        bindingChanged(item, name, null, "", result);
        if (id === action) report("模板绑定已解除");
      } catch {
        if (id === action) report("无法确认解除结果，请刷新后核对", true);
      } finally {
        remove.removeAttribute("aria-busy");
      }
    });
  });
  if (!dialog) return;
  const templates = JSON.parse(root.dataset.templates), events = JSON.parse(root.dataset.events);
  const form = dialog.querySelector("form"), choice = form.querySelector("[data-template-choice]");
  const fields = form.querySelector("[data-template-fields]"), preview = form.querySelector("[data-template-preview]");
  const error = form.querySelector("[data-template-error]");
  const save = form.querySelector("[data-admin-submit]");
  const guide = form.querySelector("[data-template-guide]");
  let row, key, definition, explicit, template, mapping;

  function currentDrafts() {
    const saved = history.state?.templateEditor;
    return saved?.account === root.dataset.url && saved.revision === revision ? saved.drafts : {};
  }
  function storeDrafts(drafts) {
    history.replaceState({ ...history.state, templateEditor: { account: root.dataset.url, revision, drafts } }, "");
  }
  function rememberEdits() {
    error.hidden = true;
    storeDrafts({ ...currentDrafts(), [key]: { template_id: choice.value, mapping: { ...mapping } } });
  }

  function previewMessage() {
    const values = Object.values(mapping);
    save.disabled = !template || !values.length || values.some(value => !value);
    if (!template) return;
    form.querySelector("[data-preview-title]").textContent = template.title;
    preview.innerText = template.content.replace(/\{\{\s*(\w+)\.DATA\s*\}\}/g,
      (_, name) => definition.fields[mapping[name]]?.example ?? "待选择");
  }

  function clearFields() {
    fields.querySelectorAll("select").forEach(select => select.tomselect?.destroy());
    fields.replaceChildren();
  }

  function draw(restored = {}) {
    template = templates.find(t => t.template_id === choice.value);
    form.querySelector("[data-template-content]").hidden = !template;
    // Size buyer dialogs from their examples. Extra fields scroll within
    // the existing modal body instead of moving the template selector.
    guide.hidden = !explicit;
    guide.classList.toggle("invisible", !!template);
    form.querySelector("[data-template-workspace]").classList.toggle("position-absolute", explicit && !!template);
    clearFields();
    mapping = {};
    const options = Object.entries(definition.fields);
    for (const [, rawLabel, name] of (template?.content || "").matchAll(/([^\n{}]*)\{\{\s*(\w+)\.DATA\s*\}\}/g)) {
      if (Object.hasOwn(mapping, name)) continue;
      const label = rawLabel.trim().replace(/[:：]$/, "") || name;
      const wrap = document.createElement("div");
      const title = document.createElement("label");
      const select = document.createElement("select");
      select.id = "field-" + key + "-" + name;
      select.className = "form-select";
      select.dataset.enhancedSelect = "single";
      select.dataset.inlineDropdown = "true";
      title.className = "form-label text-break";
      title.htmlFor = select.id;
      title.textContent = label;
      const timed = /^(time|date)\d*$/.test(name);
      if (explicit) select.add(new Option("请选择业务数据", ""));
      for (const [value, spec] of options) {
        if (explicit && (timed !== (spec.type === "time") || (/^phrase\d*$/.test(name) && value !== "status"))) continue;
        select.add(new Option(spec.label, value));
      }
      const previous = bindings[key]?.template_id === choice.value ? bindings[key].mapping[name] : null;
      if (explicit) {
        select.value = restored[name] ?? previous ?? "";
      } else {
        const matched = options.find(([, spec]) => label.includes(spec.label) || spec.label.includes(label));
        const time = timed ? options.find(([, spec]) => spec.type === "time") : null;
        select.value = (Object.hasOwn(definition.fields, restored[name]) && restored[name]) || previous || matched?.[0] || time?.[0] || options[0][0];
      }
      mapping[name] = select.value;
      select.onchange = () => { mapping[name] = select.value; previewMessage(); rememberEdits(); };
      wrap.append(title, select);
      fields.append(wrap);
    }
    if (explicit && Object.keys(mapping).length === 1) {
      const conditions = guide.querySelector("[data-template-conditions]").cloneNode(true);
      conditions.className = "mt-2";
      fields.append(conditions);
    }
    window.initializeAdminSelects(fields);
    previewMessage();
  }

  dialog.addEventListener("show.bs.modal", e => {
    row = e.relatedTarget.closest("[data-template-event]");
    key = row.dataset.templateEvent;
    explicit = row.dataset.explicitFields === "true";
    definition = events[key];
    const examples = form.querySelector("[data-template-examples]");
    examples.replaceChildren();
    if (explicit) {
      for (const spec of Object.values(definition.fields)) {
        const pair = document.createElement("div");
        const term = document.createElement("dt"), value = document.createElement("dd");
        term.className = "form-label";
        term.textContent = spec.label;
        value.className = "form-control-plaintext bg-body-tertiary rounded px-3 mb-0 text-break";
        value.textContent = spec.example;
        pair.append(term, value);
        examples.append(pair);
      }
    }
    error.hidden = true;
    const draft = currentDrafts()[key];
    const selected = draft?.template_id ?? bindings[key]?.template_id ?? "";
    form.querySelector(".modal-title").textContent = definition.label;
    form.querySelector("[data-template-stale]").hidden = !row.hasAttribute("data-template-outdated");
    choice.tomselect.setValue(selected, true);
    draw(draft?.mapping);
  });
  dialog.addEventListener("hide.bs.modal", e => {
    if (form.hasAttribute("aria-busy")) e.preventDefault();
  });
  dialog.addEventListener("hidden.bs.modal", () => {
    const drafts = { ...currentDrafts() };
    delete drafts[key];
    storeDrafts(drafts);
    // Remove field listeners before the shared dialog resets its controls.
    row = null;
    clearFields();
  });
  choice.addEventListener("change", () => {
    if (!row) return;
    draw();
    rememberEdits();
  });

  form.addEventListener("submit", async e => {
    e.preventDefault();
    if (save.disabled || !row || form.hasAttribute("aria-busy")) return;
    const binding = { template_id: choice.value, mapping: { ...mapping } };
    const title = template.title;
    const id = clearFeedback();
    window.adminForms.setBusy(form, true);
    form.querySelector(".modal-body").inert = true;
    error.hidden = true;
    try {
      const response = await fetch(root.dataset.url, { method: "PATCH", headers, body: JSON.stringify({ template_binding: { event: key, ...binding, revision } }) });
      const result = await response.json();
      if (window.handleStarterDemoResponse?.(result)) return;
      if (!response.ok) throw new Error(result.error || "绑定未保存");
      bindingChanged(row, key, binding, title, result);
      if (id === action) report("模板已绑定");
    } catch (failure) {
      error.textContent = failure instanceof SyntaxError || failure instanceof TypeError ? "无法确认绑定结果，请刷新后核对" : failure.message;
      error.hidden = false;
      form.querySelector(".modal-body").scrollTop = 0;
      return;
    } finally {
      form.querySelector(".modal-body").inert = false;
      window.adminForms.setBusy(form, false);
    }
    window.tabler.Modal.getInstance(dialog).hide();
  });
});
