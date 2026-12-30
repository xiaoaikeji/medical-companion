// Tom Select owns focus, ARIA and values. Only the open menu's geometry
// belongs here; its owner may be an ordinary page, a draft, or a review.
window.positionAdminSelect = function positionAdminSelect(widget) {
  const { wrapper, control, dropdown: menu, dropdown_content: content } = widget;
  const inline = menu.parentElement === wrapper;
  let listeners, observer, frame, ancestors, panel, resized;

  const scaleOf = node => node.currentCSSZoom || (node.getBoundingClientRect().width / node.offsetWidth) || 1;

  function bounds() {
    const viewport = window.visualViewport;
    let top = viewport?.offsetTop ?? 0;
    let bottom = top + (viewport?.height ?? window.innerHeight);
    for (const node of ancestors) {
      const scale = scaleOf(node);
      const edge = node.getBoundingClientRect().top + node.clientTop * scale;
      top = Math.max(top, edge);
      bottom = Math.min(bottom, edge + node.clientHeight * scale);
    }
    // In a body with visible overflow, the fixed dialog actions are still
    // not usable menu space.
    if (panel) {
      const rect = panel.getBoundingClientRect();
      top = Math.max(top, rect.top);
      bottom = Math.min(bottom, rect.bottom);
    }
    return { top, bottom };
  }

  function place(allowScroll = false) {
    if (!listeners || !widget.isOpen) return;
    const row = content.querySelector("[data-selectable]") || content.firstElementChild;
    const rowHeight = row?.getBoundingClientRect().height || control.offsetHeight;
    const scale = scaleOf(menu);
    const gap = Math.max(0, parseFloat(getComputedStyle(menu).marginTop) || 0) * scale;
    const trim = (menu.offsetHeight - content.clientHeight) * scale + gap + 1;
    const one = Math.min(content.scrollHeight * scale, rowHeight) + trim;
    const two = Math.min(content.scrollHeight * scale, rowHeight * 2) + trim;

    // Before flipping a last-row menu, make room in the existing scroll
    // area, but never move the control past the visible top.
    if (allowScroll) {
      const scrollers = panel ? ancestors : [...ancestors, document.scrollingElement];
      for (const node of scrollers) {
        if (node.scrollHeight <= node.clientHeight || (node !== document.scrollingElement && !/^(auto|scroll|overlay)$/.test(getComputedStyle(node).overflowY))) continue;
        const { top, bottom } = bounds(), box = control.getBoundingClientRect();
        const shift = Math.min(two - (bottom - box.bottom), box.top - top);
        if (shift > 0) node.scrollTop += Math.ceil(shift / scaleOf(node));
      }
    }

    const { top, bottom } = bounds(), box = control.getBoundingClientRect();
    const below = bottom - box.bottom, above = box.top - top;
    const up = below < one && above > below;
    // max-height only: the native menu cap still applies on large screens.
    content.style.maxHeight = `min(var(--admin-select-max-height), ${Math.max(0, Math.floor(((up ? above : below) - trim) / scale))}px)`;
    if (inline) {
      menu.style.top = up ? "auto" : "100%";
      menu.style.bottom = up ? "100%" : "auto";
    } else {
      // Body- and dialog-portaled menus use their own coordinate system.
      // Correct their rendered offset, including a zoomed app or scrolled parent.
      menu.style.width = (box.width / scale) + "px";
      const rect = menu.getBoundingClientRect(), css = getComputedStyle(menu);
      const destination = up ? box.top - rect.height - gap : box.bottom + gap;
      menu.style.left = ((parseFloat(css.left) || 0) + (box.left - rect.left) / scale) + "px";
      menu.style.top = ((parseFloat(css.top) || 0) + (destination - rect.top) / scale) + "px";
    }
  }

  widget.focus_node.addEventListener("keydown", event => {
    if (event.key !== "Escape" || !widget.isOpen) return;
    event.stopImmediatePropagation();
    event.preventDefault();
    widget.close();
  }, true);
  widget.hook("after", "positionDropdown", () => place());
  widget.on("dropdown_open", () => {
    panel = wrapper.closest(".modal-body, .offcanvas-body");
    panel?.querySelectorAll("[data-bs-toggle='tooltip']").forEach(tip => window.tabler.Tooltip.getInstance(tip)?.hide());
    if (inline && wrapper.closest("[data-action-dialog]")) {
      // Keep the existing Tabler treatment for operation dialogs.
      menu.classList.add("dropdown-menu", "show", "w-100", "p-0");
      menu.dataset.bsPopper = "static";
    }
    ancestors = [];
    for (let node = wrapper.parentElement; node && node !== document.body; node = node.parentElement) {
      if (/^(auto|scroll|hidden|clip|overlay)$/.test(getComputedStyle(node).overflowY)) ancestors.push(node);
    }
    const nativeLimit = getComputedStyle(content).maxHeight;
    content.style.setProperty("--admin-select-max-height", nativeLimit === "none" ? "100vh" : nativeLimit);
    listeners = new AbortController();
    const options = { capture: true, passive: true, signal: listeners.signal };
    const schedule = event => {
      if (event.target instanceof Node && menu.contains(event.target)) return;
      if (event.type === "resize") resized = true;
      if (!frame) frame = requestAnimationFrame(() => {
        frame = 0;
        place(resized);
        resized = false;
      });
    };
    document.addEventListener("scroll", schedule, options);
    window.addEventListener("resize", schedule, options);
    window.visualViewport?.addEventListener("resize", schedule, options);
    window.visualViewport?.addEventListener("scroll", schedule, options);
    // Typing or an async lookup can change the menu height while open.
    observer = new ResizeObserver(() => schedule({}));
    observer.observe(content);
    observer.observe(control);
    place(true);
  });
  function resetPlacement() {
    observer?.disconnect();
    listeners?.abort();
    listeners = null;
    cancelAnimationFrame(frame);
    frame = 0;
    resized = false;
    for (const key of ["top", "bottom", "left", "width"]) menu.style.removeProperty(key);
    content.style.removeProperty("max-height");
    content.style.removeProperty("--admin-select-max-height");
    menu.classList.remove("show");
  }
  widget.on("dropdown_close", resetPlacement);
  widget.on("destroy", resetPlacement);
};

window.initializeAdminSelects = (root = document) => {
  if (!window.TomSelect) return;

  root.querySelectorAll("select[data-enhanced-select]").forEach((select) => {
    if (select.tomselect) return;

    const options = { create: false, copyClassesToDropdown: false, dropdownParent: select.hasAttribute("data-inline-dropdown") ? null : (select.closest(".modal-content") || "body") };
    if (select.dataset.areaOptions) Object.assign(options, window.adminLookupOptions(select.dataset.areaOptions, "地区"));
    const users = select.dataset.userOptions || select.dataset.estimateUsers;
    if (users) Object.assign(options, window.adminLookupOptions(users, "用户", true));
    if (select.multiple && select.hasAttribute("data-removable")) {
      options.render = { item(data) {
        const item = document.createElement("div");
        item.className = "d-inline-flex align-items-center gap-2";
        item.textContent = data.text;
        const remove = document.createElement("button");
        remove.type = "button";
        remove.className = "btn-close p-0";
        remove.setAttribute("aria-label", "移除" + data.text);
        remove.onmousedown = event => { event.preventDefault(); event.stopPropagation(); };
        remove.onclick = event => {
          event.stopPropagation();
          select.tomselect.removeItem(data.value);
        };
        item.append(remove);
        return item;
      } };
    }
    const submitOnChange = select.hasAttribute("data-submit-on-change");
    if (select.dataset.enhancedSelect === "single") options.controlInput = null;
    if (options.controlInput === null || submitOnChange) {
      options.allowEmptyOption = !select.required && Array.from(select.options).some(
        (option) => option.value === "" && option.label.trim() !== ""
      );
    }

    if (select.hasAttribute("data-no-results-text")) {
      options.render ||= {};
      options.render.no_results = () => {
        const message = document.createElement("div");
        message.className = "no-results";
        message.textContent = select.dataset.noResultsText;
        return message;
      };
    }

    // An outstanding search can otherwise reopen the menu after Enter selects a local option.
    if (select.hasAttribute("data-instant-search")) options.refreshThrottle = 0;
    const widget = new window.TomSelect(select, options);
    window.positionAdminSelect(widget);
    if (submitOnChange) widget.on("change", () => select.form?.requestSubmit());
    if (select.hasAttribute("data-filter-links")) {
      widget.on("change", (path) => {
        if (!path || new URL(path, location.href).origin !== location.origin) return;
        const change = new CustomEvent("admin:filter", { bubbles: true, cancelable: true, detail: { path } });
        if (select.dispatchEvent(change)) location.assign(path);
      });
    }
    const control = widget.focus_node;
    ["aria-label", "aria-describedby", "aria-invalid", "aria-required"].forEach((name) => {
      if (select.hasAttribute(name)) control.setAttribute(name, select.getAttribute(name));
    });

    if (options.controlInput === null && widget.settings.placeholder) {
      // The non-searchable control has no input to display its placeholder.
      const placeholder = document.createElement("span");
      placeholder.className = "text-secondary";
      placeholder.textContent = widget.settings.placeholder;
      placeholder.setAttribute("aria-hidden", "true");
      widget.control.append(placeholder);

      const updatePlaceholder = () => placeholder.classList.toggle("d-none", widget.items.length > 0);
      widget.on("item_add", updatePlaceholder);
      widget.on("item_remove", updatePlaceholder);
      updatePlaceholder();
    }
  });
};

document.addEventListener("DOMContentLoaded", () => window.initializeAdminSelects());
