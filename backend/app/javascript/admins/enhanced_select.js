window.initializeAdminSelects = (root = document) => {
  if (!window.TomSelect) return;

  function positionDialogSelect(widget, panel) {
    widget.focus_node.addEventListener("keydown", event => {
      if (event.key !== "Escape" || !widget.isOpen) return;
      event.stopImmediatePropagation();
      event.preventDefault();
      widget.close();
    }, true);
    widget.on("dropdown_open", menu => {
      for (const tip of panel.querySelectorAll("[data-bs-toggle='tooltip']")) {
        window.tabler.Tooltip.getInstance(tip)?.hide();
      }
      menu.classList.add("dropdown-menu", "show", "w-100", "p-0");
      menu.dataset.bsPopper = "static";

      // A dialog can change height or scrolling mode between openings.
      // Keep the menu inside the visible body, clear of its header and footer.
      const viewport = window.visualViewport;
      const top = viewport?.offsetTop ?? 0;
      const bottom = top + (viewport?.height ?? window.innerHeight);
      const frame = panel.getBoundingClientRect();
      const box = widget.wrapper.getBoundingClientRect();
      const clipped = getComputedStyle(panel).overflowY !== "visible";
      const within = Math.max(frame.bottom - box.bottom, box.top - frame.top);
      // A short, non-scrolling body is not a clipping boundary. Prefer the
      // space between header and footer when the menu fits there.
      const inside = clipped || within >= menu.offsetHeight;
      const below = Math.floor((inside ? Math.min(frame.bottom, bottom) : bottom) - box.bottom);
      const above = Math.floor(box.top - (inside ? Math.max(frame.top, top) : top));
      const up = menu.offsetHeight > below && above > below;
      widget.wrapper.classList.toggle("dropup", up);
      const content = widget.dropdown_content;
      const room = (up ? above : below) - (menu.offsetHeight - content.offsetHeight);
      const limit = parseFloat(getComputedStyle(content).maxHeight);
      if (!Number.isFinite(limit) || room < limit) content.style.maxHeight = Math.max(0, room) + "px";
    });
    widget.on("dropdown_close", () => {
      widget.wrapper.classList.remove("dropup");
      widget.dropdown.classList.remove("show");
      widget.dropdown_content.style.removeProperty("max-height");
    });
  }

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

    const widget = new window.TomSelect(select, options);
    const panel = select.closest("[data-action-dialog] .modal-body");
    if (panel && select.hasAttribute("data-inline-dropdown")) positionDialogSelect(widget, panel);
    if (submitOnChange) widget.on("change", () => select.form?.requestSubmit());
    if (select.hasAttribute("data-filter-links")) {
      widget.on("change", (path) => {
        if (path && new URL(path, location.href).origin === location.origin) location.assign(path);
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
