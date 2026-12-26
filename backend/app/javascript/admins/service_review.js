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
    } else if (input.dataset.wholeDigits && input.value.split(".")[0].length > Number(input.dataset.wholeDigits)) {
      error = "整数部分最多 " + input.dataset.wholeDigits + " 位，请修改拟退金额。";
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

  // Simple confirmations do not enter the three-step review.
  if (pass) {
    const choice = field("choice");
    if (!choice) return;
    window.initializeAdminSelects(form);
    const note = field("review_note");
    const syncReason = () => {
      note.required = choice.value !== "recommended";
      note.labels[0].classList.toggle("required", note.required);
    };
    choice.addEventListener("change", syncReason);
    syncReason();
    return;
  }

  if (benefit || (extra && !form.hasAttribute("data-review-step"))) {
    dialog.addEventListener("keydown", event => {
      if (event.key === "Enter" && event.target.matches("input")) event.preventDefault();
    });
    if (!find("[data-benefit-summary]")) return;
    window.initializeAdminSelects(form);
    const submit = find("[data-admin-submit]");
    const disabled = submit.disabled;
    const summary = find("[data-benefit-summary]");
    const original = [...summary.childNodes];
    reviewed = signature();
    function update() {
      const dirty = reviewed !== signature();
      submit.disabled = disabled || dirty;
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

  function restoreSuggestion() {
    const input = field("amount");
    input.value = find("[data-suggestion]").dataset.suggestion;
    delete input.dataset.edited;
    input.dispatchEvent(new Event("change", { bubbles: true }));
    amountFeedback();
    input.focus();
  }

  function shareOptions() {
    const units = find("[data-units]");
    if (!units) return;
    units.hidden = field("card_action").value !== "revoke_groups";
    units.querySelectorAll("input").forEach(input => input.disabled = units.hidden);
  }

  function init(number) {
    window.initializeAdminSelects(form);
    form.querySelectorAll(tips).forEach(button => window.tabler.Tooltip.getOrCreateInstance(button));
    shareOptions();
    show(number || Number(form.dataset.reviewStep));
    amountFeedback(!!find("[data-amount-error]"));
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
    const sent = signature();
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
      const fresh = doc.getElementById(dialog.id)?.querySelector("form[data-review-step]");
      const returned = key => fresh?.elements.namedItem(scope + "[" + key + "]");
      if ((!response.ok && response.status !== 422) || !fresh || sent !== signature() ||
          returned("number")?.value !== field("number").value ||
          returned("decision")?.value !== field("decision").value ||
          (extra && (returned("segment")?.value !== field("segment").value ||
                     returned("segment")?.dataset.version !== field("segment").dataset.version))) {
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
      if (response.ok && target === 2) {
        const trial = find("[data-trial]");
        trial.textContent = trial.dataset.trial;
      }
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
      button.querySelector("span").textContent = expanded ? "收起明细" : "展开明细";
      find("[data-limit]").classList.toggle("d-flex", !expanded);
      find("[data-limit]").classList.toggle("d-none", expanded);
    } else if (button.hasAttribute("data-suggestion")) {
      restoreSuggestion();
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
    if (!confirming || step !== 3 || reviewed !== signature()) return event.preventDefault();
    if (extra) find("[name=confirm_review]").disabled = false;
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
  dialog.addEventListener("shown.bs.modal", () => amountFeedback(!!find("[data-amount-error]")));
  init();
});
