document.addEventListener("DOMContentLoaded", () => {
  const root = document.querySelector("[data-template-editor]");
  const dialog = root?.querySelector("#template-binding");
  if (!dialog) return;

  const templates = JSON.parse(root.dataset.templates), events = JSON.parse(root.dataset.events), bindings = JSON.parse(root.dataset.bindings);
  const form = dialog.querySelector("form"), choice = form.querySelector("[data-template-choice]");
  const fields = form.querySelector("[data-template-fields]"), preview = form.querySelector("[data-template-preview]");
  const feedback = root.querySelector("[data-template-feedback]"), error = form.querySelector("[data-template-error]");
  const save = form.querySelector("[data-admin-submit]");
  const guide = form.querySelector("[data-template-guide]");
  let revision = root.dataset.revision, row, key, definition, explicit, template, mapping;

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
    feedback.hidden = error.hidden = true;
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
    if (save.disabled || !row) return;
    const binding = { template_id: choice.value, mapping: { ...mapping } };
    const title = template.title;
    window.adminForms.setBusy(form, true);
    form.querySelector(".modal-body").inert = true;
    error.hidden = true;
    try {
      const response = await fetch(root.dataset.url, { method: "PATCH", headers: { Accept: "application/json", "Content-Type": "application/json", "X-CSRF-Token": document.querySelector("meta[name='csrf-token']")?.content || "" }, body: JSON.stringify({ template_binding: { event: key, ...binding, revision } }) });
      const result = await response.json();
      if (window.handleStarterDemoResponse?.(result)) return;
      if (!response.ok) throw new Error(result.error || "绑定未保存");
      const drafts = { ...currentDrafts() };
      delete drafts[key];
      revision = String(result.revision);
      storeDrafts(drafts);
      bindings[key] = binding;
      root.querySelectorAll("[data-template-unbind-revision]").forEach(input => { input.value = revision; });
      row.removeAttribute("data-template-outdated");
      row.querySelectorAll("[data-template-title]").forEach(item => { item.textContent = title; });
      row.querySelectorAll("[data-template-status]").forEach(item => {
        item.className = "badge bg-success-lt";
        item.textContent = "已绑定";
      });
      row.querySelector("[data-template-edit-label]").textContent = "修改";
      row.querySelector("[data-template-unbind]").classList.remove("d-none");
      feedback.textContent = "已为「" + definition.label + "」绑定「" + title + "」。";
      feedback.hidden = false;
    } catch (failure) {
      error.textContent = failure.message;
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
