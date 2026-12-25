// The order page supplies the form, effects and signed ticket as one unit.
document.addEventListener("DOMContentLoaded", () => {
  const dialog = document.getElementById("service-review");
  let form = dialog?.querySelector("form[data-review-step]");
  if (!form) return;

  const find = selector => form.querySelector(selector);
  const field = key => form.elements.namedItem("service_review[" + key + "]");
  const tips = "[data-bs-toggle='tooltip']";
  const signature = () => JSON.stringify([...new FormData(form)].filter(([name]) => name !== "service_review[review_note]"));
  let step, reviewed, request, confirming = false;

  function dismissTips(except) {
    for (const button of form.querySelectorAll(tips)) {
      if (button !== except) window.tabler.Tooltip.getInstance(button)?.hide();
    }
  }

  function initSelect(select) {
    const widget = select.tomselect;
    if (!widget) return;
    widget.focus_node.addEventListener("keydown", event => {
      if (event.key !== "Escape" || !widget.isOpen) return;
      event.stopImmediatePropagation();
      event.preventDefault();
      widget.close();
    }, true);
    widget.on("dropdown_open", menu => {
      dismissTips();
      const frame = find(".modal-body").getBoundingClientRect();
      const box = widget.wrapper.getBoundingClientRect();
      menu.classList.add("dropdown-menu", "show", "w-100", "p-0");
      menu.dataset.bsPopper = "static";
      const space = frame.bottom - box.bottom;
      widget.wrapper.classList.toggle("dropup", space < menu.offsetHeight + 6 && box.top - frame.top > space);
      const bounds = menu.getBoundingClientRect();
      if (bounds.top < frame.top || bounds.bottom > frame.bottom) menu.scrollIntoView({ block: "nearest" });
    });
    widget.on("dropdown_close", () => {
      widget.wrapper.classList.remove("dropup");
      widget.dropdown.classList.remove("show");
    });
  }

  function show(number) {
    dismissTips();
    for (const select of form.querySelectorAll("select")) select.tomselect?.close();
    step = number;
    for (const section of form.querySelectorAll("[data-panel]")) section.hidden = Number(section.dataset.panel) !== step;
    for (const button of form.querySelectorAll("nav [data-to]")) {
      const current = Number(button.dataset.to) === step;
      button.parentElement.classList.toggle("active", current);
      button.classList.toggle("text-reset", !current);
      button.classList.toggle("text-primary", current);
      button.classList.toggle("fw-semibold", current);
      if (current) button.setAttribute("aria-current", "step");
      else button.removeAttribute("aria-current");
    }
    find("header [data-to]").classList.toggle("invisible", step === 1);
    find("footer [data-bs-dismiss]").hidden = step !== 1;
    find("[data-prev]").hidden = step === 1;
    find("[data-next]").hidden = step === 3;
    find("[data-finish]").hidden = step !== 3;
    find(".modal-body").scrollTop = 0;
    if (dialog.classList.contains("show")) find("[aria-current]").focus({ preventScroll: true });
  }

  function suggestion() {
    const button = find("[data-suggestion]");
    if (button) button.hidden = field("amount").value === button.dataset.suggestion;
  }

  function init(number) {
    window.initializeAdminSelects(form);
    form.querySelectorAll("select").forEach(initSelect);
    form.querySelectorAll(tips).forEach(button => window.tabler.Tooltip.getOrCreateInstance(button));
    suggestion();
    show(number || Number(form.dataset.reviewStep));
    reviewed = step === 3 ? signature() : null;
  }

  function fail(message) {
    const error = find("[data-review-error]");
    error.textContent = message;
    error.hidden = false;
    find(".modal-body").scrollTop = 0;
    reviewed = null;
    find("[data-admin-submit]").disabled = true;
  }

  async function preview(target) {
    // Recalculate through the existing endpoint. Only a fresh, complete form can replace the draft.
    for (const input of form.querySelectorAll("input:not([type=hidden])")) {
      if (input.validity.valid) continue;
      show(Number(input.closest("[data-panel]").dataset.panel));
      input.reportValidity();
      return;
    }
    const unavailable = find("option:checked:disabled");
    if (unavailable) {
      show(2);
      fail("原选择已失效，请重新选择后试算。");
      unavailable.closest("select").tomselect?.focus();
      return;
    }
    const body = new FormData(form);
    body.set("recalculate", "1");
    const controller = new AbortController();
    request = controller;
    find("[data-loading]").classList.remove("invisible");
    form.inert = true;
    form.setAttribute("aria-busy", "true");
    try {
      const response = await fetch(form.action, { method: "POST", body, signal: controller.signal, redirect: "error" });
      if (response.status === 403 || response.status === 401) return location.reload();
      const doc = new DOMParser().parseFromString(await response.text(), "text/html");
      if (request !== controller) return;
      const fresh = doc.querySelector("#service-review form[data-review-step]");
      if ((!response.ok && response.status !== 422) || !fresh ||
          fresh.elements.namedItem("service_review[number]").value !== field("number").value) {
        return fail("无法取得最新试算，请刷新原单后核对办理进度和权限。");
      }
      form.querySelectorAll(tips).forEach(button => window.tabler.Tooltip.getInstance(button)?.dispose());
      form.querySelectorAll("select").forEach(select => select.tomselect?.destroy());
      form.replaceWith(fresh);
      form = fresh;
      init(response.ok ? target : null);
      if (response.ok && target === 2) find("[data-trial]").textContent = "已试算，留空按建议";
    } catch (error) {
      if (!controller.signal.aborted) fail("试算未完成，请检查网络后重新试算。");
    } finally {
      if (request === controller) {
        find("[data-loading]").classList.add("invisible");
        form.inert = false;
        form.removeAttribute("aria-busy");
        request = null;
      }
    }
  }

  dialog.addEventListener("input", event => {
    if (event.target === field("amount")) suggestion();
    if (event.target.closest("[data-panel='2']")) find("[data-trial]").textContent = "有改动，请重新试算";
  });

  dialog.addEventListener("click", event => {
    const button = event.target.closest("button");
    dismissTips(event.target.closest(tips));
    if (!button || request || confirming) return;
    if (button.hasAttribute("data-details")) {
      const expanded = find("#review-details").classList.toggle("d-none") === false;
      button.setAttribute("aria-expanded", expanded);
      button.textContent = expanded ? "收起明细" : "展开明细";
      find("[data-limit]").classList.toggle("d-flex", !expanded);
      find("[data-limit]").classList.toggle("d-none", expanded);
    } else if (button.hasAttribute("data-suggestion")) {
      field("amount").value = button.dataset.suggestion;
      suggestion();
      field("amount").focus();
    } else if (button.hasAttribute("data-admin-submit") && step === 3) {
      if (event.detail > 1) return;
      if (reviewed !== signature()) return preview(3);
      if (!form.reportValidity()) return;
      confirming = true;
      form.requestSubmit();
    } else if (button.hasAttribute("data-recalculate")) {
      preview(2);
    } else {
      const target = button.hasAttribute("data-prev") ? step - 1 : button.hasAttribute("data-next") ? step + 1 : Number(button.dataset.to);
      if (target < step) show(target);
      if (target > step) preview(target);
    }
  });

  dialog.addEventListener("keydown", event => {
    if (event.key === "Enter" && !event.isComposing && event.target.matches("input, [data-admin-submit]")) {
      event.preventDefault();
    }
    if (event.key === "Escape" && find("[data-bs-toggle='tooltip'][aria-describedby]")) {
      event.stopImmediatePropagation();
      dismissTips();
    }
  }, true);
  dialog.addEventListener("submit", event => {
    if (!confirming || step !== 3 || reviewed !== signature()) event.preventDefault();
  });
  dialog.addEventListener("hide.bs.modal", () => {
    request?.abort();
    request = null;
    dismissTips();
    if (!confirming) {
      find("[data-loading]").classList.add("invisible");
      form.inert = false;
      form.removeAttribute("aria-busy");
      show(1);
    }
  });
  init();
});
