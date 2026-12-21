document.addEventListener("DOMContentLoaded", () => {
  document.querySelectorAll("select[data-review-choice]").forEach((choice) => {
    const form = choice.form;
    const target = form.querySelector("[data-review-target]");
    const fee = form.querySelector("[data-review-fee]");
    const reason = form.querySelector("input[name='review[reason]']");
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
      reason.required = !!choice.value && choice.value !== "recommended";
      reason.labels[0].classList.toggle("required", reason.required);
      reason.placeholder = choice.value === "recommended" ? "采纳建议，可留空" : "请填写复核原因";
    };
    choice.addEventListener("change", sync);
    sync();
  });
});
