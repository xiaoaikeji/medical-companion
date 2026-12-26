document.addEventListener("DOMContentLoaded", () => {
  const root = document.querySelector("[data-template-editor]"); if (!root) return;
  const templates = JSON.parse(root.dataset.templates), events = JSON.parse(root.dataset.events), bindings = JSON.parse(root.dataset.bindings);
  const feedback = root.querySelector("[data-template-feedback]");
  let revision = root.dataset.revision;

  function currentDrafts() {
    const saved = history.state?.templateEditor;
    return saved?.account === root.dataset.url && saved.revision === revision ? saved.drafts : {};
  }
  function storeDrafts(drafts) {
    history.replaceState({ ...history.state, templateEditor: { account: root.dataset.url, revision, drafts } }, "");
  }

  root.querySelectorAll("[data-template-event]").forEach(section => {
    const event = section.dataset.templateEvent, definition = events[event], choice = section.querySelector("[data-template-choice]");
    if (!choice) return;
    const explicit = section.dataset.explicitFields === "true";
    const fields = section.querySelector("[data-template-fields]"), preview = section.querySelector("[data-template-preview]");
    let mapping = {};
    function rememberEdits() {
      feedback.hidden = true;
      storeDrafts({ ...currentDrafts(), [event]: { template_id: choice.value, mapping: { ...mapping } } });
    }
    function enhance(select) { if (window.TomSelect && !select.tomselect) new window.TomSelect(select, { create: false, controlInput: null, dropdownParent: "body", allowEmptyOption: explicit }); }
    function draw(draftMapping = {}) {
      const template = templates.find(t => t.template_id === choice.value);
      if (explicit) {
        fields.parentElement.classList.toggle("d-none", !template);
        section.querySelector("[data-template-save]").classList.toggle("d-none", !template);
        section.querySelector(".card-footer").classList.toggle("d-none", !template && !bindings[event]);
      }
      fields.querySelectorAll("select").forEach(select => select.tomselect?.destroy());
      fields.replaceChildren(); mapping = {};
      const matches = [...(template?.content || "").matchAll(/([^\n{}]*)\{\{\s*(\w+)\.DATA\s*\}\}/g)];
      matches.forEach(([, rawLabel, key]) => {
        const label = rawLabel.trim().replace(/[:：]$/, "") || key;
        const wrap = document.createElement("div"); wrap.className = "mb-3";
        const title = document.createElement("label"); title.className = "form-label"; title.textContent = label + " · " + key;
        const select = document.createElement("select"); select.className = "form-select"; select.id = "field-" + event + "-" + key; title.htmlFor = select.id;
        if (explicit) select.add(new Option("请选择业务数据", ""));
        Object.entries(definition.fields).forEach(([value, spec]) => {
          if (explicit && (/^(time|date)\d*$/.test(key) !== (spec.type === "time") || (/^phrase\d*$/.test(key) && value !== "status"))) return;
          select.add(new Option(spec.label, value));
        });
        const previous = bindings[event]?.template_id === choice.value ? bindings[event].mapping[key] : null;
        const matched = Object.entries(definition.fields).find(([, spec]) => label.includes(spec.label) || spec.label.includes(label));
        const timed = /^(time|date)\d*$/.test(key) ? Object.entries(definition.fields).find(([, spec]) => spec.type === "time") : null;
        const restored = draftMapping[key];
        if (explicit) {
          select.value = restored ?? previous ?? "";
        } else {
          select.value = (Object.hasOwn(definition.fields, restored) && restored) || previous || matched?.[0] || timed?.[0] || Object.keys(definition.fields)[0];
        }
        mapping[key] = select.value;
        select.onchange = () => { mapping[key] = select.value; showPreview(); rememberEdits(); };
        wrap.append(title, select); fields.append(wrap); enhance(select);
      }); showPreview();
    }
    function showPreview() {
      preview.textContent = (templates.find(t => t.template_id === choice.value)?.content || "选择模板后预览字段")
        .replace(/\{\{\s*(\w+)\.DATA\s*\}\}/g, (_, key) => definition.fields[mapping[key]]?.example || ""); preview.style.whiteSpace = "pre-wrap";
    }
    choice.addEventListener("change", () => { draw(); rememberEdits(); });
    draw();
    window.addEventListener("pageshow", () => {
      setTimeout(() => {
        const draft = currentDrafts()[event];
        const selected = draft?.template_id ?? bindings[event]?.template_id ?? "";
        choice.value = templates.some(t => t.template_id === selected) ? selected : "";
        window.tabler.Combobox.getOrCreateInstance(choice).sync();
        draw(draft?.mapping);
      }, 0);
    });
    const save = section.querySelector("[data-template-save]");
    save.onclick = async () => {
      if (save.disabled) return;
      const binding = { template_id: choice.value, mapping: { ...mapping } };
      const templateTitle = choice.selectedOptions[0].textContent;
      window.adminForms.setBusy(root, true);
      root.querySelectorAll("[data-template-event]").forEach(card => { card.inert = true; });
      feedback.hidden = true;
      try {
        const response = await fetch(root.dataset.url, { method: "PATCH", headers: { Accept: "application/json", "Content-Type": "application/json", "X-CSRF-Token": document.querySelector("meta[name='csrf-token']")?.content || "" }, body: JSON.stringify({ template_binding: { event, ...binding, revision } }) });
        const result = await response.json();
        if (window.handleStarterDemoResponse?.(result)) return;
        if (!response.ok) throw new Error(result.error || "绑定未保存");
        const drafts = { ...currentDrafts() };
        delete drafts[event];
        revision = String(result.revision);
        storeDrafts(drafts);
        bindings[event] = binding;
        root.querySelectorAll("[data-template-unbind-revision]").forEach(input => { input.value = revision; });
        section.querySelector("[data-template-unbind]").classList.remove("d-none");
        feedback.className = "alert alert-success";
        feedback.textContent = `已保存「${definition.label}」的模板「${templateTitle}」。`;
        feedback.hidden = false;
        if (explicit) feedback.scrollIntoView({ block: "nearest" });
      } catch (error) {
        feedback.className = "alert alert-danger";
        feedback.textContent = error.message;
        feedback.hidden = false;
        if (explicit) feedback.scrollIntoView({ block: "nearest" });
      }
      finally {
        root.querySelectorAll("[data-template-event]").forEach(card => { card.inert = false; });
        window.adminForms.setBusy(root, false);
      }
    };
  });
});
