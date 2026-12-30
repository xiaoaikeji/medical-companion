// Keep the Rails controls as the form's source of truth. Filters never change selection.
window.adminCatalog = (() => {
  const all = (root, selector) => Array.from(root.querySelectorAll(selector));
  const make = (tag, classes, text) => {
    const el = document.createElement(tag);
    el.className = classes;
    if (text != null) el.textContent = text;
    return el;
  };
  const action = (label, classes = "btn btn-sm") => {
    const button = make("button", classes, label);
    button.type = "button";
    return button;
  };
  const selected = root => all(root, "[data-item]").filter(row => row.querySelector("input[type=checkbox]").checked);
  const short = names => names.slice(0, 2).join("、") + (names.length > 2 ? "等 " + names.length + " 项" : "");
  function tags(container, rows, review) {
    if (!container.clientWidth) return;
    container.replaceChildren();
    let first, second;
    for (const [i, row] of rows.entries()) {
      const name = row.dataset.choiceName;
      const item = make("span", "tag bg-blue-lt flex-shrink-0 mw-100");
      item.title = name;
      const drop = action("", "btn-close flex-shrink-0 opacity-75");
      drop.setAttribute("aria-label", "移除" + name);
      drop.onclick = () => row.querySelector("input[type=checkbox]").click();
      item.append(make("span", "text-truncate", name), drop);
      container.append(item);
      first ??= item.offsetTop;
      if (item.offsetTop > first) second ??= item.offsetTop;
      if (item.offsetTop > second) {
        item.remove();
        const more = action("", "tag text-primary fw-semibold");
        container.append(more);
        for (let n = rows.length - i; ; n++) {
          more.textContent = "+" + n;
          if (more.offsetTop <= second || !more.previousSibling) break;
          more.previousSibling.remove();
        }
        more.setAttribute("aria-label", "查看全部 " + rows.length + " 项");
        more.onclick = review;
        break;
      }
    }
  }

  function picker(root) {
    if (root.picker) return root.picker;
    const query = root.querySelector("[data-item-query]");
    const category = root.querySelector("[data-category-filter]");
    const rows = all(root, "[data-item]");
    const list = root.querySelector("[data-options]");
    const empty = root.querySelector("[data-empty]");
    const count = root.querySelector("[data-count]") || make("span", "text-secondary ms-auto");
    const heading = root.querySelector("legend, [data-heading]");
    const ruleTable = root.hasAttribute("data-rule-table");
    heading.append(count);
    const line = make("div", "d-flex gap-2 align-items-start my-2");
    const picked = make("span", "text-nowrap text-secondary lh-lg");
    picked.setAttribute("aria-live", "polite");
    const chips = make("div", "tags-list min-w-0 flex-fill gap-1");
    const label = make("label", "form-check text-nowrap mb-0 ms-auto");
    const only = make("input", "form-check-input");
    only.type = "checkbox";
    label.append(only, "只看已选");
    heading.classList.add("d-flex", "align-items-center", "gap-2", "flex-wrap");
    heading.append(label);
    if (ruleTable) {
      picked.className = "badge bg-primary-lt";
      picked.dataset.selectionCount = "";
      heading.insertBefore(picked, count);
      line.classList.replace("d-flex", "d-none");
      line.append(chips);
    } else {
      line.append(picked, chips);
    }
    list.before(line);
    const scroll = make("div", "dropdown-menu position-static d-block w-100 p-0 z-0 shadow-none overflow-hidden");
    list.before(scroll);
    scroll.append(list);
    const drawer = root.hasAttribute("data-drawer");
    if (drawer) {
      root.classList.add("h-100", "d-flex", "flex-column");
      scroll.classList.remove("overflow-hidden");
      scroll.classList.add("flex-fill", "overflow-y-auto", "overflow-x-hidden");
      list.classList.remove("overflow-auto");
    } else {
      list.classList.add("dropdown-menu-scrollable", "overflow-y-auto");
    }
    const viewport = drawer ? scroll : list;
    const reset = action("清空筛选", "btn btn-sm btn-link");
    empty.append(reset);
    let cache;
    function filter() {
      const key = query.value.trim().toLowerCase();
      const cat = category?.value;
      let total = 0;
      for (const row of rows) {
        const option = row.querySelector("input[type=checkbox]");
        const checked = option.checked && !option.disabled;
        const match = (!cat || row.dataset.categories.split(" ").includes(cat)) &&
          (!only.checked || checked) && row.dataset.item.toLowerCase().includes(key);
        row.classList.toggle("d-none", !match);
        row.classList.toggle("bg-primary-lt", checked);
        if (match) total++;
        const mode = row.querySelector("[data-exception]");
        if (mode) for (const field of all(row, "[data-price]")) field.hidden = mode.value !== "custom";
      }
      count.textContent = key || cat || only.checked ? "匹配 " + total + " / " + rows.length + " 项" : ruleTable ? "" : "共 " + total + " 项";
      empty.hidden = total > 0;
      reset.textContent = only.checked && !key && !cat ? "返回全部" : "清空筛选";
    }
    function chooseCategory(value) {
      if (category?.tomselect) category.tomselect.setValue(value, true);
      else if (category) category.value = value;
    }
    function showOnly(on) {
      if (on && !cache) cache = [query.value, category?.value, viewport.scrollTop];
      only.checked = on;
      query.value = on ? "" : cache?.[0] || "";
      chooseCategory(on ? "" : cache?.[1] || "");
      filter();
      viewport.scrollTop = on ? 0 : cache?.[2] || 0;
      if (!on) cache = null;
    }
    function refresh() {
      const useAll = root.querySelector("input[name='chosen[]']:disabled") != null;
      const choices = useAll ? [] : selected(root);
      label.hidden = useAll;
      picked.textContent = useAll ? "全部适用，可逐项设置例外" : ruleTable ? "已选 " + choices.length + "/" + rows.length : "已选 " + choices.length + " 项";
      if (!ruleTable) tags(chips, choices, () => { showOnly(true); only.focus({ preventScroll: true }); });
      filter();
    }
    query.oninput = () => { filter(); viewport.scrollTop = 0; };
    query.onkeydown = event => {
      if (event.isComposing) return;
      if (event.key === "Enter") {
        event.preventDefault();
        const matches = rows.filter(row => !row.classList.contains("d-none"));
        const check = matches[0]?.querySelector("input[type=checkbox]");
        if (matches.length === 1) check?.click();
        else check?.focus();
      }
    };
    if (category) category.onchange = () => { filter(); viewport.scrollTop = 0; };
    only.onchange = () => showOnly(only.checked);
    reset.onclick = () => {
      if (only.checked && !query.value && !category?.value) showOnly(false);
      else { query.value = ""; chooseCategory(""); filter(); }
      query.focus();
    };
    list.addEventListener("change", refresh);
    const observer = new ResizeObserver(refresh);
    observer.observe(chips);
    refresh();
    root.picker = { refresh, showOnly, reset() {
      cache = null;
      showOnly(false);
      refresh();
    }, destroy() { observer.disconnect(); } };
    return root.picker;
  }

  // Edit one set of inputs outside the parent form. Closing rolls back the draft.
  function edit(dialog, title, fields, { apply, cancel, done, live }) {
    const drawer = dialog.classList.contains("offcanvas");
    const type = drawer ? "offcanvas" : "modal";
    const panel = (drawer ? window.tabler.Offcanvas : window.tabler.Modal).getOrCreateInstance(dialog);
    const placeholder = document.createComment("draft");
    const opener = document.activeElement;
    fields.before(placeholder);
    dialog.querySelector("[data-draft-fields]").append(fields);
    dialog.querySelector("h2").textContent = title;
    dialog.setAttribute("aria-label", title);
    const error = dialog.querySelector("[data-draft-error]");
    const controls = dialog.querySelector("[data-normal]");
    const warning = dialog.querySelector("[data-discard]");
    const tracked = all(fields, "input[name],select[name],textarea[name]");
    const value = field => field.multiple ? Array.from(field.selectedOptions, o => o.value) :
      ["checkbox", "radio"].includes(field.type) ? field.checked : field.value;
    const original = tracked.map(value);
    const changed = () => JSON.stringify(original) !== JSON.stringify(tracked.map(value));
    const discard = on => {
      warning.hidden = !on;
      controls.classList.toggle("d-none", on);
      if (on) warning.querySelector("button").focus();
    };
    let accepted = false, abandoned = false;
    const listeners = new AbortController();
    const options = { signal: listeners.signal };
    function clearError() { error.classList.remove("d-block"); live?.(); }
    fields.addEventListener("input", clearError, options);
    fields.addEventListener("change", clearError, options);
    error.classList.remove("d-block");
    discard(false);
    dialog.querySelector("[data-apply]").onclick = () => {
      const message = apply?.();
      if (message) {
        error.textContent = message;
        error.classList.add("d-block");
        error.scrollIntoView({ block: "nearest" });
        return;
      }
      accepted = true;
      panel.hide();
    };
    dialog.querySelector("[data-stay]").onclick = () => {
      discard(false);
      controls.querySelector("[data-bs-dismiss]").focus({ preventScroll: true });
    };
    dialog.querySelector("[data-abandon]").onclick = () => { abandoned = true; panel.hide(); };
    dialog.addEventListener("hide.bs." + type, event => {
      if (!accepted && !abandoned && changed()) { event.preventDefault(); discard(true); }
    }, options);
    dialog.addEventListener("hidden.bs." + type, () => {
      listeners.abort();
      const modified = accepted && changed();
      if (!accepted) tracked.forEach((field, i) => {
        const before = original[i];
        if (field.multiple) for (const opt of field.options) opt.selected = before.includes(opt.value);
        else if (["checkbox", "radio"].includes(field.type)) field.checked = before;
        else if (field.tomselect) field.tomselect.setValue(before, true);
        else field.value = before;
      });
      placeholder.replaceWith(fields);
      if (!accepted) cancel?.();
      if (modified) tracked[0]?.dispatchEvent(new Event("change", { bubbles: true }));
      if (opener?.isConnected) opener.focus({ preventScroll: true });
      done(accepted);
    }, options);
    dialog.addEventListener("shown.bs." + type, () => {
      for (const catalog of all(fields, "[data-catalog]")) picker(catalog).refresh();
      fields.querySelector("input[type=text],input[type=search]")?.focus({ preventScroll: true });
    }, options);
    live?.();
    panel.show();
  }

  function groups(root, settings) {
    const list = root.querySelector("[data-group-fields]");
    const summary = root.querySelector("[data-summaries]");
    const dialog = root.querySelector("[data-draft-dialog]");
    const add = root.querySelector("[data-add-group]");
    const form = root.closest("form");
    const rows = () => Array.from(list.children);
    let counter = Math.max(0, ...all(list, "[name]").map(el => Number(el.name.match(/\[(\d+)\]/)?.[1] || 0)));
    dialog.remove();
    document.body.append(dialog);
    list.hidden = true;
    const confirm = root.querySelector("#remove-group");
    document.body.append(confirm);
    function confirmRemoval(title, onConfirm, onCancel) {
      const opener = document.activeElement;
      let approved = false;
      confirm.querySelector("h2").textContent = title;
      confirm.querySelector("[data-remove-confirm]").onclick = () => { approved = true; };
      confirm.addEventListener("hidden.bs.modal", () => {
        if (approved) onConfirm();
        else onCancel?.();
        (opener?.isConnected ? opener : add).focus({ preventScroll: true });
      }, { once: true });
      window.tabler.Modal.getOrCreateInstance(confirm).show();
    }
    function remove(row) {
      for (const box of all(row, "[data-picker], [data-catalog]")) box.picker?.destroy();
      for (const select of all(row, "select")) select.tomselect?.destroy();
      row.remove();
    }
    function render() {
      summary.replaceChildren();
      rows().forEach((row, i) => {
        const block = root.querySelector("[data-group-actions]").content.firstElementChild.cloneNode(true);
        const [title, rule, desc] = settings.describe(row, i);
        block.querySelector("[data-title]").textContent = title;
        block.querySelector("[data-rule]").textContent = rule;
        block.querySelector("[data-summary]").textContent = desc;
        block.querySelector("[data-edit]").onclick = () => open(row);
        block.querySelector("[data-remove]").onclick = () => {
          confirmRemoval("移除「" + title + "」", () => { remove(row); render(); notify(); });
        };
        summary.append(block);
      });
      if (!list.children.length) summary.append(make("div", "list-group-item text-secondary", "暂未设置" + root.dataset.groups));
      settings.render?.(rows(), summary, add);
    }
    function notify() {
      form.querySelector("input[name]")?.dispatchEvent(new Event("change", { bubbles: true }));
    }
    function open(row, fresh = false) {
      const index = rows().indexOf(row);
      const name = (fresh ? "新增" : "编辑") + root.dataset.groups + " " + (index + 1);
      settings.prepare(row);
      edit(dialog, name, row, {
        live: () => settings.update(row),
        apply: () => settings.validate(row, rows()),
        cancel: () => { if (fresh) remove(row); else settings.restore?.(row); },
        done(accepted) {
          render();
          if (accepted && fresh) notify();
          summary.querySelectorAll("[data-edit]")[index]?.focus({ preventScroll: true });
        }
      });
    }
    function buildRow() {
      const row = root.querySelector("template").content.firstElementChild.cloneNode(true);
      counter++;
      for (const el of all(row, "[name],[id],[for]")) for (const attr of ["name", "id", "for"]) {
        if (el.hasAttribute(attr)) el.setAttribute(attr, el.getAttribute(attr).replaceAll("NEW_ROW", String(counter)));
      }
      list.append(row);
      return row;
    }
    add.onclick = event => {
      event.preventDefault();
      const row = buildRow();
      window.initializeAdminSelects(row);
      open(row, true);
    };
    render();
    return {
      render, rows, confirmRemoval,
      clear() { rows().forEach(remove); render(); notify(); },
      replace(items, fill) {
        rows().forEach(remove);
        for (const item of items) fill(buildRow(), item);
        render();
      }
    };
  }

  function range(root) {
    const catalog = root.querySelector("[data-catalog]");
    const dialog = root.querySelector("[data-draft-dialog]");
    const holder = make("div", "");
    catalog.before(holder);
    holder.append(catalog);
    holder.hidden = true;
    const bar = make("div", "d-flex align-items-center flex-wrap gap-2 mb-2");
    const label = make("strong", "fw-medium");
    const launch = action("选择" + root.dataset.range, "btn btn-sm ms-auto");
    const icon = root.querySelector("[data-search-icon]")?.content.cloneNode(true);
    if (icon) launch.prepend(icon);
    bar.append(label, launch);
    const preview = make("div", "list-group");
    root.append(bar, preview);
    document.body.append(dialog);
    if (dialog.classList.contains("offcanvas")) catalog.dataset.drawer = "";
    const filters = picker(catalog);
    const coverage = root.closest("form").querySelector("#level_coverage");
    if (coverage) coverage.addEventListener("change", render);
    const open = only => {
      filters.reset();
      if (only) filters.showOnly(true);
      edit(dialog, "选择适用" + root.dataset.range, catalog, { done: render });
    };
    launch.onclick = () => open(false);
    function render() {
      const useAll = coverage?.value === "all";
      if (coverage) {
        for (const check of all(catalog, "input[name='chosen[]']")) check.disabled = useAll;
        launch.lastChild.textContent = useAll ? "设置项目例外" : "选择" + root.dataset.range;
      }
      const choices = useAll ? [] : selected(catalog);
      const exceptions = all(catalog, "[data-exception]").filter(s => s.value !== "inherit");
      label.textContent = (useAll ? "全部" + root.dataset.range : "适用" + root.dataset.range + " · 已选 " + choices.length + " 项") +
        (exceptions.length ? " · " + exceptions.length + " 项例外" : "");
      preview.replaceChildren();
      for (const row of choices.slice(0, 4)) {
        const li = make("div", "list-group-item d-flex align-items-center gap-2");
        const name = make("span", "text-truncate", row.dataset.choiceName);
        name.title = row.dataset.item;
        li.append(name);
        const drop = action("移除", "btn btn-sm btn-ghost-secondary ms-auto");
        drop.prepend(root.querySelector("[data-remove-icon]").content.cloneNode(true));
        drop.onclick = () => { row.querySelector("input[type=checkbox]").click(); render(); };
        li.append(drop);
        preview.append(li);
      }
      if (choices.length > 4) {
        const more = action("查看全部 " + choices.length + " 项", "list-group-item list-group-item-action text-center text-primary");
        more.onclick = () => open(true);
        preview.append(more);
      }
      const missing = catalog.querySelector(".text-danger,.alert");
      if (missing) preview.prepend(missing.cloneNode(true));
    }
    render();
  }
  document.addEventListener("DOMContentLoaded", () => document.querySelectorAll("[data-range]").forEach(range));
  return { all, make, selected, short, picker, groups };
})();
