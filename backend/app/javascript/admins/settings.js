// Tabs, the sidebar and other links open a different form. Warn before a draft is lost.
const draftForm = document.querySelector("form[data-unsaved]");
if (draftForm) {
  const values = () => new URLSearchParams(Array.from(new FormData(draftForm), ([name, value]) =>
    [name, value instanceof File ? `${value.name}:${value.size}` : value])).toString();
  let original = values();
  // Controls set up by later scripts are part of the untouched form.
  document.addEventListener("DOMContentLoaded", () => setTimeout(() => { original = values(); }), { once: true });
  let leaving = false;
  // Listen last, after confirmation and demo handlers had a chance to stop the submission.
  window.addEventListener("submit", event => {
    // Confirmed operations such as clearing a configuration submit their own hidden form.
    const confirmed = event.target.id && document.querySelector(`[data-admin-confirm-form="${event.target.id}"]`);
    if (event.target === draftForm || confirmed) leaving = !event.defaultPrevented;
  });
  document.addEventListener("click", event => {
    if (event.target.closest("[data-settings-discard]") && !event.metaKey && !event.ctrlKey && !event.shiftKey) leaving = true;
  });
  window.addEventListener("pageshow", () => { leaving = false; });
  window.addEventListener("beforeunload", event => {
    if (leaving || (draftForm.dataset.unsaved !== "true" && values() === original)) return;
    event.preventDefault();
    event.returnValue = "";
  });
}

const settingsForm = document.querySelector("form.settings-sheet");
if (settingsForm) {
  const impact = settingsForm.querySelector("[data-basis-impact]");
  if (impact) {
    const basis = settingsForm.elements.namedItem("membership[basis]");
    const refresh = () => { impact.hidden = !basis.value || basis.value === impact.dataset.currentBasis; };
    settingsForm.addEventListener("change", refresh);
    window.addEventListener("pageshow", () => setTimeout(refresh, 0));
    refresh();
  }

  const clear = settingsForm.querySelector('.card-footer [data-bs-toggle="modal"]');
  if (clear) {
    const dialog = document.querySelector(clear.dataset.bsTarget);
    dialog?.addEventListener("shown.bs.modal", () => {
      dialog.querySelector('.modal-footer [data-bs-dismiss="modal"]').focus();
    });
    dialog?.addEventListener("keydown", (event) => {
      if (event.key !== "Tab") return;

      // Keep the browser from taking focus into its toolbar at either end of the dialog.
      const buttons = dialog.querySelectorAll("button:not(:disabled)");
      const first = buttons[0];
      const last = buttons[buttons.length - 1];
      if (event.target !== (event.shiftKey ? first : last)) return;

      event.preventDefault();
      (event.shiftKey ? last : first).focus();
    });
  }

  const alert = settingsForm.querySelector(".alert[role=alert]");
  const name = settingsForm.dataset.errorField;
  const rejected = name && (settingsForm.querySelector(`[name="${name}"]:checked`) ||
    settingsForm.querySelector(`[name="${name}"]:not([type="hidden"])`));
  if (rejected) {
    // Enhanced selects initialize on DOMContentLoaded; focus their visible input.
    document.addEventListener("DOMContentLoaded", () =>
      requestAnimationFrame(() => (rejected.tomselect?.focus_node || rejected).focus()), { once: true });
  } else if (alert) {
    alert.focus();
  } else if (settingsForm.hasAttribute("data-settings-error-focus")) {
    // On opted-in configuration forms, guide users back to the first visible
    // field error after a server validation failure (including long settings).
    for (const field of settingsForm.querySelectorAll("input.is-invalid, textarea.is-invalid, select.is-invalid, [aria-invalid=true]")) {
      const target = field.tomselect?.control_input || field;
      if (field.matches(":disabled") || target.matches(":disabled") ||
          !target.getClientRects().length || getComputedStyle(target).visibility !== "visible") continue;

      target.focus({ preventScroll: true });
      (field.closest(".settings-row") || target).scrollIntoView({ block: "center", inline: "nearest" });
      break;
    }
  }
}
