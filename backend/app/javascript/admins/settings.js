const settingsForm = document.querySelector("form.settings-sheet");

if (settingsForm) {
  if (settingsForm.hasAttribute("data-unsaved")) {
    const values = () => new URLSearchParams(new FormData(settingsForm)).toString();
    const original = values();
    let submitting = false;
    settingsForm.addEventListener("submit", event => {
      queueMicrotask(() => { submitting = !event.defaultPrevented; });
    });
    window.addEventListener("pageshow", () => { submitting = false; });
    window.addEventListener("beforeunload", event => {
      if (submitting || (settingsForm.dataset.unsaved !== "true" && values() === original)) return;
      event.preventDefault();
      event.returnValue = "";
    });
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

  settingsForm.querySelector(".alert[role=alert]")?.focus();
}
