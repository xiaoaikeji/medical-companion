document.addEventListener("DOMContentLoaded", () => {
  const form = document.getElementById("membership-level-form");
  if (!form) return;
  const enabled = key => form.elements.namedItem("level[" + key + "]").value === "1";

  function syncField(name, enabled, required) {
    const field = form.elements["level[" + name + "]"];
    field.disabled = !enabled;
    field.required = required;
    field.labels[0].classList.toggle("required", required);
    field.closest("[data-upgrade-field]").hidden = !enabled && !field.classList.contains("is-invalid");
  }

  function update() {
    const automatic = enabled("auto");
    const paid = enabled("paid");
    for (const key of ["count", "amount"]) {
      syncField(key, automatic, automatic && enabled("enabled") && form.dataset.threshold === key);
    }
    syncField("price", paid, paid);
    const thresholds = form.querySelector("[data-upgrade-thresholds]");
    const price = form.querySelector("[data-upgrade-price]");
    thresholds.hidden = !Array.from(thresholds.querySelectorAll("[data-upgrade-field]")).some(field => !field.hidden);
    price.hidden = price.querySelector("[data-upgrade-field]").hidden;
    thresholds.classList.toggle("col-md-6", !price.hidden);
    price.classList.toggle("ms-md-auto", thresholds.hidden);
    thresholds.querySelectorAll("[data-upgrade-field]").forEach(field => field.classList.toggle("col-md-6", price.hidden));
  }

  for (const key of ["enabled", "auto", "paid"]) {
    form.querySelector("#level_" + key).addEventListener("change", update);
  }
  form.addEventListener("formdata", ({ formData }) => {
    for (const box of form.querySelectorAll("input[name='chosen[]']:checked:disabled")) {
      formData.append("retained_services[]", box.value);
    }
    for (const key of ["count", "amount", "price"]) {
      const input = form.elements["level[" + key + "]"];
      if (input.disabled) formData.set("level[retained_" + key + "]", input.value);
    }
  });
  window.addEventListener("pageshow", () => setTimeout(update, 0));
  update();
  const invalid = form.querySelector(".is-invalid:not([disabled])");
  invalid?.focus();

  const modal = document.getElementById(form.dataset.disableConfirmation);
  const save = form.querySelector("[data-admin-submit]");
  modal?.addEventListener("shown.bs.modal", () => modal.querySelector(".modal-footer button[data-bs-dismiss]")?.focus());
  modal?.addEventListener("hidden.bs.modal", () => { if (form.dataset.confirmed !== "true") save?.focus(); });

  // This picker is shared with offers. Adapt only the membership instance, after
  // its existing draft controller and Tom Select have been initialized.
  const catalog = form.querySelector("[data-catalog]");
  const dialog = form.querySelector("[data-draft-dialog]");
  if (catalog && dialog) setTimeout(() => prepareMembershipCatalog(form, catalog, dialog), 0);
});

function prepareMembershipCatalog(form, catalog, dialog) {
  const list = catalog.querySelector("[data-options]");
  const scroll = list.parentElement;
  const panel = dialog.querySelector(".modal-body");
  if (!panel || !scroll.classList.contains("dropdown-menu")) return;
  dialog.querySelector(".modal-dialog").classList.add("modal-fullscreen-md-down");

  // Keep the original picker result scroller, so its category/selection
  // filters and scroll restoration still use the same element.
  scroll.classList.remove("dropdown-menu");
  scroll.classList.add("border-0");
  list.classList.remove("dropdown-menu-scrollable");
  list.classList.add("overflow-auto");

  const summary = document.createElement("p");
  summary.className = "small mb-2 text-secondary";
  const minimum = form.elements.namedItem("level[minimum]");
  const discount = form.elements.namedItem("level[discount]");
  const refreshSummary = () => {
    const values = /^(?:\d+)(?:\.\d{1,2})?$/.test(minimum.value.trim()) && /^(?:\d+)(?:\.\d{1,2})?$/.test(discount.value.trim());
    summary.textContent = (values ? "满 " + minimum.value + " 元减 " + discount.value + " 元。 " : "") +
      "单项例外优先于勾选范围，确认选择后仍需保存整页。";
  };
  scroll.before(summary);
  dialog.addEventListener("show.bs.modal", refreshSummary);
  refreshSummary();

  const header = list.firstElementChild;
  if (header && !header.hasAttribute("data-item")) {
    header.classList.add("bg-surface-secondary", "mx-0", "flex-shrink-0");
    scroll.prepend(header);
  }
  // The nested fieldset has an intrinsic min-size. Use the dialog's real
  // viewport budget for the result list instead of a fixed row count.
  const fitResults = () => {
    if (!dialog.classList.contains("show")) return;
    const shell = dialog.querySelector(".modal-dialog");
    const css = getComputedStyle(shell);
    const panelCSS = getComputedStyle(panel);
    const viewport = window.visualViewport?.height || window.innerHeight;
    const occupied = (parseFloat(css.marginTop) || 0) + (parseFloat(css.marginBottom) || 0) +
      dialog.querySelector(".modal-header").offsetHeight + dialog.querySelector(".modal-footer").offsetHeight +
      (list.getBoundingClientRect().top - panel.getBoundingClientRect().top + panel.scrollTop) +
      (parseFloat(panelCSS.paddingBottom) || 0);
    // If the chrome really consumes the whole short window, keep a small
    // usable scroller and allow the existing dialog body to scroll as well.
    list.style.maxHeight = Math.max(80, Math.floor(viewport - occupied - 2)) + "px";
  };
  dialog.addEventListener("shown.bs.modal", fitResults);
  window.addEventListener("resize", fitResults);
  const filterSizes = new ResizeObserver(fitResults);
  for (const node of catalog.children) if (node !== scroll) filterSizes.observe(node);
  if (header) filterSizes.observe(header);

  // A touch on truncated label text is a disclosure, not a checkbox
  // activation; the actual checkbox and its untruncated labels remain native.
  catalog.addEventListener("click", event => {
    const text = event.target.closest("[data-list-text]");
    if (text?.closest("label") && window.matchMedia("(any-pointer: coarse)").matches &&
        (text.scrollWidth > text.clientWidth || text.scrollHeight > text.clientHeight + 2)) {
      event.preventDefault();
    }
  });

  // Keep the complete service and category text available via the shared
  // list-text control. Only add the missing mobile field caption.
  for (const select of catalog.querySelectorAll("[data-exception]")) {
    const caption = document.createElement("span");
    caption.className = "form-label text-secondary d-md-none mb-1";
    caption.textContent = "优惠规则";
    select.before(caption);
  }
  // Reserve scrollable room at the final row while a menu is open. Only the
  // available space changes; positionAdminSelect keeps ownership of direction,
  // maximum height, Escape, keyboard handling and re-positioning.
  const room = document.createElement("div");
  room.hidden = true;
  room.setAttribute("aria-hidden", "true");
  list.append(room);
  for (const select of catalog.querySelectorAll("select[data-enhanced-select]")) {
    const widget = select.tomselect;
    if (!widget) continue;
    widget.on("dropdown_open", () => {
      const control = widget.control.getBoundingClientRect();
      const body = list.getBoundingClientRect();
      const natural = widget.dropdown_content.scrollHeight + widget.dropdown.offsetHeight - widget.dropdown_content.clientHeight + 4;
      const deficit = natural - (body.bottom - control.bottom);
      if (deficit <= 0 || body.height < natural + control.height || control.top - body.top < deficit) return;
      room.hidden = false;
      room.style.height = Math.ceil(natural) + "px";
      list.scrollTop += Math.ceil(deficit);
      widget.positionDropdown();
    });
    widget.on("dropdown_close", () => { room.hidden = true; room.style.removeProperty("height"); });
  }
}
