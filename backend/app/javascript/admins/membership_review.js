document.addEventListener("DOMContentLoaded", () => {
  document.querySelectorAll("select[data-review-choice]").forEach((choice) => {
    const form = choice.form;
    const target = form.querySelector("[data-review-target]");
    const fee = form.querySelector("[data-review-fee]");
    const explanation = form.querySelector("[data-review-reason]");
    const reason = explanation.querySelector("input");
    const sync = () => {
      if (target) {
        const manual = choice.value === "manual";
        target.hidden = !manual;
        const select = target.querySelector("select");
        select.disabled = !manual;
        select.required = manual;
        if (select.tomselect) {
          if (manual) select.tomselect.enable();
          else select.tomselect.disable();
          select.tomselect.focus_node.setAttribute("aria-required", String(manual));
        }
      }
      if (fee) {
        fee.hidden = choice.value !== "approve";
        fee.querySelector("input").disabled = fee.hidden;
      }
      const required = !!choice.value && choice.value !== "recommended";
      explanation.hidden = !required;
      reason.disabled = !required;
      reason.required = required;
    };
    choice.addEventListener("change", sync);
    sync();
  });
});
