document.addEventListener("DOMContentLoaded", () => {
  const root = document.querySelector("[data-service-skills]");
  if (!root) return;
  const { all, make, picker, groups } = window.adminCatalog;
  const none = root.querySelector("input[value='1'][name='service[no_skill_required]']");
  const need = root.querySelector("input[value='0'][name='service[no_skill_required]']");
  const selects = row => all(row, "[data-skill-options]");
  const names = select => Array.from(select.selectedOptions, option => option.textContent);
  const either = row => row.querySelector("[data-skill-either] input:checked").value === "1";
  const both = row => selects(row).every(s => s.selectedOptions.length);
  function describe(row, index) {
    const [skills, certs] = selects(row).map(names);
    const one = (values, noun) => values.length > 3 ? values.length + " 项" + noun + "任选一项" :
      values.join("、") + (values.length > 1 ? "任选一项" : "");
    const pair = both(row) && !either(row);
    const rule = pair ? "两类都要满足" : skills.length + certs.length > 1 ? "任选一项" : "必须满足";
    const expression = pair ? one(skills, "技能") + "，并持有" + one(certs, "资质") :
      both(row) ? (skills.length + certs.length > 3 ? "从 " + skills.length + " 项技能和 " + certs.length + " 项资质中任选一项" : one(skills.concat(certs))) :
      skills.length ? one(skills, "技能") : one(certs, "资质");
    return ["条件组 " + (index + 1), rule, expression || "请选择技能或资质"];
  }
  const dialog = root.querySelector("[data-draft-dialog]");
  dialog.classList.add("service-condition-dialog");
  const panel = dialog.querySelector(".modal-dialog");
  panel.classList.replace("modal-xl", "modal-lg");
  panel.classList.add("modal-fullscreen-md-down");
  dialog.querySelector(".modal-body").classList.add("p-3", "p-sm-4");
  const note = make("span", "ms-2 small text-secondary d-none d-sm-inline", "保存整页后生效");
  dialog.querySelector(".modal-title").after(note);

  // Reading a clipped name must not move the checkbox underneath the pointer.
  for (const host of [root, dialog]) {
    let tip;
    const dismiss = () => { tip?.dispose(); tip = null; };
    host.addEventListener("focusin", event => {
      dismiss();
      const target = event.target;
      const text = target.closest("[data-item]")?.querySelector("span") || target.closest("[data-summary]");
      if (!text || text.scrollHeight <= text.clientHeight + 2) return;
      tip = window.tabler.Tooltip.getOrCreateInstance(target, {
        title: text.textContent, trigger: "manual", container: host === dialog ? dialog : document.body, animation: false
      });
      tip.show();
    });
    host.addEventListener("focusout", dismiss);
    host.addEventListener("scroll", dismiss, true);
    host.addEventListener("keydown", event => {
      if (tip && event.key === "Escape") { event.stopImmediatePropagation(); dismiss(); }
    }, true);
    host.addEventListener("hide.bs.modal", dismiss);
  }

  // Keep the shared picker's filter/keyboard/selection logic; show counts instead of
  // a second list of chips. The named select stays the form's source of truth.
  function compactPicker(box, select) {
    const query = box.querySelector("[data-item-query]");
    const heading = box.querySelector("[data-heading]");
    const count = make("span", "");
    count.dataset.count = "";
    heading.append(count);
    const badge = make("span", "badge bg-primary-lt");
    heading.querySelector("label").after(badge);
    const status = make("div", "form-hint my-1");
    status.dataset.matchInfo = "";
    status.setAttribute("aria-live", "polite");
    const other = make("span", "");
    picker(box);
    const chips = box.querySelector(".tags-list");
    chips.parentElement.classList.replace("d-flex", "d-none");
    status.append(count, other);
    const list = box.querySelector("[data-options]");
    // Match the confirmed sample: the match count belongs inside the fixed result pane.
    list.prepend(status);
    list.parentElement.classList.add("border-0");
    function describeCount() {
      const term = query.value.trim().toLowerCase();
      status.hidden = !term && !heading.querySelector("input").checked;
      const selected = Array.from(select.selectedOptions);
      badge.textContent = "已选 " + selected.length + "/" + select.length;
      const outside = term ? selected.filter(opt => !opt.text.toLowerCase().includes(term)).length : 0;
      other.textContent = outside ? " · 另有 " + outside + " 项已选" : "";
    }
    box.addEventListener("input", describeCount);
    box.addEventListener("change", describeCount);
    box.addEventListener("click", describeCount);
    if (!select.length) box.querySelector("[data-empty] button").hidden = true;
    return describeCount;
  }

  const describeCounts = new WeakMap();
  function prepare(row) {
    for (const select of selects(row)) {
      const box = select.parentElement;
      if (!box.picker) {
        const label = select.dataset.skillOptions;
        box.dataset.picker = "";
        const heading = box.firstElementChild;
        heading.dataset.heading = "";
        select.hidden = true;
        const search = make("input", "form-control");
        search.type = "search";
        search.placeholder = "搜索" + label + "名称";
        search.setAttribute("aria-label", search.placeholder);
        search.dataset.itemQuery = "";
        search.id = select.id + "-query";
        heading.querySelector("label").htmlFor = search.id;
        const options = make("div", "");
        options.dataset.options = "";
        for (const opt of select.options) {
          const item = make("label", "d-flex gap-2 align-items-center px-2 py-1 rounded cursor-pointer mb-0");
          item.dataset.item = item.dataset.choiceName = opt.text;
          const check = make("input", "form-check-input m-0 flex-shrink-0");
          check.type = "checkbox";
          check.value = opt.value;
          check.onchange = () => { opt.selected = check.checked; };
          const caption = make("span", "text-truncate-2 text-break lh-sm", opt.text);
          caption.title = opt.text;
          item.append(check, caption);
          options.append(item);
        }
        const empty = make("div", "text-center text-secondary py-3", select.length ? "没有匹配的" + label : "暂无可用" + label);
        empty.dataset.empty = "";
        options.append(empty);
        box.append(search, options);
        describeCounts.set(box, compactPicker(box, select));
      }
      all(box, "[data-item] input").forEach((c, i) => c.checked = select.options[i].selected);
      picker(box).reset();
      describeCounts.get(box)();
    }
  }
  for (const row of all(root, "[data-group]")) if (!selects(row).some(s => s.value)) row.remove();
  const editor = groups(root, {
    describe, prepare,
    update(row) {
      row.querySelector("[data-skill-either]").hidden = !both(row);
      row.querySelector("[data-skill-single]").hidden = both(row);
      row.querySelector("[data-expression]").textContent = describe(row, 0)[2];
    },
    validate(row, others) {
      if (!selects(row).some(s => s.value)) return "请至少选择一项技能或资质";
      const key = r => JSON.stringify([selects(r).map(names), both(r) && either(r)]);
      if (others.some(r => key(r) === key(row))) return "条件组重复，请核对已选内容";
    },
    render(rows, summary, add) {
      for (const text of all(summary, "[data-summary]")) {
        text.classList.add("text-truncate-2");
        text.title = text.textContent;
        text.tabIndex = 0;
      }
      summary.classList.toggle("d-none", none.checked);
      add.parentElement.hidden = none.checked;
    }
  });
  none.onchange = () => {
    if (!editor.rows().length) return editor.render();
    need.checked = true;
    editor.confirmRemoval("移除全部条件组，改为无需额外技能或资质", () => {
      none.checked = true;
      editor.clear();
    });
  };
  need.onchange = editor.render;
});
