// The order page supplies the form, effects and signed ticket as one unit.
document.addEventListener("DOMContentLoaded", () => {
  const extra = document.getElementById("extra-review");
  const benefit = document.getElementById("benefit-review");
  const pass = document.getElementById("pass-review");
  const dialog = pass || benefit || extra || document.getElementById("service-review");
  let form = dialog?.querySelector(extra || benefit || pass ? "form" : "form[data-review-step]");
  if (!form) return;

  const find = selector => form.querySelector(selector);
  const scope = pass ? "pass_return" : benefit ? "benefit_review" : extra ? "extra_review" : "service_review";
  const field = key => form.elements.namedItem(scope + "[" + key + "]");
  const tips = "[data-bs-toggle='tooltip']";
  const signature = () => JSON.stringify([...new FormData(form)].filter(([name]) => name !== scope + "[review_note]"));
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

  // Compare decimal input to the original request and current cap without rounding.
  // Only the server preview determines the signed plan.
  function cents(value) {
    const match = /^(\d{1,17})(?:\.(\d{1,2}))?$/.exec(value);
    return match ? BigInt(match[1] + (match[2] || "").padEnd(2, "0")) : null;
  }

  function yuan(value) {
    const fraction = (value % 100n).toString().padStart(2, "0").replace(/0+$/, "");
    return String(value / 100n) + (fraction ? "." + fraction : "") + " 元";
  }

  function amountFeedback(touched = false) {
    const input = field("amount");
    if (!input) return true;
    const value = cents(input.value);
    const limit = BigInt(input.dataset.ceilingCents);
    const requested = input.dataset.requestedCents ? BigInt(input.dataset.requestedCents) : null;
    const button = find("[data-suggestion]");
    if (button) button.classList.toggle("invisible", value === cents(button.dataset.suggestion));

    let error = "", warning = "";
    if (!input.value) {
      if (touched) error = "请填写拟退金额。";
    } else if (value === null) {
      error = "请按元填写金额，最多两位小数。";
    } else if (!value) {
      error = "拟退金额必须大于 0 元。";
    } else if (value > limit) {
      error = "最多可退 " + yuan(limit) + "，已超出 " + yuan(value - limit) + "，请修改拟退金额。";
    } else if (requested !== null && value > requested) {
      warning = "申请 " + yuan(requested) + "，拟退 " + yuan(value) + "，多退 " + yuan(value - requested) + "，请核对。";
    }

    input.setCustomValidity(error);
    input.setAttribute("aria-invalid", String(!!error));
    const banner = find("#review-amount-feedback");
    banner.querySelector("span").textContent = error || warning;
    banner.hidden = !error && !warning;
    if (!banner.hidden && step === 1) banner.scrollIntoView({ block: "nearest" });
    return !error;
  }

  // Both single-step dialogs require a new server preview after edits.
  if (pass) {
    const choice = field("choice");
    if (!choice) return;
    window.initializeAdminSelects(form);
    initSelect(choice);
    const note = field("review_note");
    const syncReason = () => {
      note.required = choice.value !== "recommended";
      note.labels[0].classList.toggle("required", note.required);
    };
    choice.addEventListener("change", syncReason);
    syncReason();
    return;
  }

  if (extra || benefit) {
    dialog.addEventListener("keydown", event => {
      if (event.key === "Enter" && event.target.matches("input")) event.preventDefault();
    });
    if (benefit ? !find("[data-benefit-summary]") : !field("amount")) return;
    window.initializeAdminSelects(form);
    form.querySelectorAll("select").forEach(initSelect);
    const submit = find("[data-admin-submit]");
    const disabled = submit.disabled;
    const summary = find("[data-extra-summary], [data-benefit-summary]");
    const original = [...summary.childNodes];
    reviewed = signature();
    function update() {
      const dirty = reviewed !== signature();
      const valid = benefit || amountFeedback();
      submit.disabled = disabled || dirty || !valid;
      if (dirty) summary.textContent = "方案已修改，请重新试算";
      else summary.replaceChildren(...original);
    }
    form.addEventListener("input", update);
    form.addEventListener("change", update);
    form.addEventListener("submit", event => {
      if (event.submitter?.name !== "recalculate" && (submit.disabled || reviewed !== signature())) event.preventDefault();
    }, true);
    dialog.addEventListener("hide.bs.modal", () => dismissTips());
    update();
    return;
  }

  function shareOptions() {
    const units = find("[data-units]");
    if (!units) return;
    units.hidden = field("card_action").value !== "revoke_groups";
    units.querySelectorAll("input").forEach(input => input.disabled = units.hidden);
  }

  function init(number) {
    window.initializeAdminSelects(form);
    form.querySelectorAll("select").forEach(initSelect);
    form.querySelectorAll(tips).forEach(button => window.tabler.Tooltip.getOrCreateInstance(button));
    shareOptions();
    show(number || Number(form.dataset.reviewStep));
    amountFeedback();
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
    if (!amountFeedback(true)) {
      if (step !== 1) show(1);
      field("amount").focus({ preventScroll: true });
      find("#review-amount-feedback").scrollIntoView({ block: "nearest" });
      return;
    }
    if (field("party")?.dataset.saleParty === "true" && field("party").value === "unknown") {
      show(1);
      fail("请先选择本次责任归属。");
      field("party").tomselect?.focus();
      return;
    }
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
    // An untouched suggestion follows the newly selected shares. A manual
    // amount stays in the form and is compared to the new server estimate.
    const amount = field("amount");
    if (find("[data-shares]")?.dataset.changed && amount && !amount.dataset.edited &&
        amount.value === find("[data-suggestion]")?.dataset.suggestion) body.delete(amount.name);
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
      if (response.ok && field("amount") && !field("amount").value) {
        show(1);
        fail("当前份额没有可用建议，请填写拟退金额。");
        return;
      }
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
    if (event.target === field("card_action")) shareOptions();
    if (event.target.closest("[data-shares]")) find("[data-shares]").dataset.changed = "true";
    if (event.target === field("amount")) {
      field("amount").dataset.edited = "true";
      amountFeedback(true);
    }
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
      delete field("amount").dataset.edited;
      amountFeedback();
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
      if (target < step) {
        find("[data-review-error]").hidden = true;
        show(target);
        if (target === 1) amountFeedback();
      }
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
  dialog.addEventListener("shown.bs.modal", () => amountFeedback());
  init();
});
