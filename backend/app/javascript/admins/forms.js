// Tabler handles the modal; this binding confirms account disabling and marks real submissions busy.
window.adminForms = {
  needsDisableConfirmation(form) {
    if (!form.dataset.disableConfirmation || form.dataset.confirmed === "true") return false;

    const field = form.dataset.disableField || "administrator[enabled]";
    return new FormData(form).get(field) === (form.dataset.disableValue || "false");
  },

  setBusy(form, busy) {
    if (busy) form.setAttribute("aria-busy", "true");
    else form.removeAttribute("aria-busy");

    form.querySelectorAll("[data-admin-submit]").forEach((button) => {
      if (busy ? button.disabled : !button.hasAttribute("data-admin-submitting")) return;
      button.toggleAttribute("data-admin-submitting", busy);
      button.disabled = busy;
      button.querySelector("[data-admin-submit-icon]")?.classList.toggle("d-none", busy);
      button.querySelector(".spinner-border").classList.toggle("d-none", !busy);
    });
  }
};

// Keep archive-only fields out of ordinary submissions and native form validation.
document.addEventListener("DOMContentLoaded", () => {
  document.querySelectorAll("template[data-archive-reason]").forEach(template => {
    const state = document.getElementById(template.dataset.archiveReason);
    const field = template.content.firstElementChild;
    const sync = () => {
      const value = state.value ?? state.querySelector("input:checked")?.value;
      const changed = (value === "archived") !== (template.dataset.wasArchived === "true");
      if (changed && !field.isConnected) template.after(field);
      if (!changed && field.isConnected) template.content.append(field);
    };
    state.addEventListener("change", sync);
    window.addEventListener("pageshow", () => setTimeout(sync, 0));
    sync();
  });
});

// A changed draft must be estimated again. Stale required controls must not block it.
document.addEventListener("DOMContentLoaded", () => {
  document.querySelectorAll("[data-forecast]").forEach(preview => {
    const form = preview.closest("form");
    const invalidate = event => {
      if (!event.target.name || preview.contains(event.target)) return;
      preview.remove();
      form.removeEventListener("input", invalidate);
      form.removeEventListener("change", invalidate);
    };
    form.addEventListener("input", invalidate);
    form.addEventListener("change", invalidate);
  });
});

// Let the IME handle candidate selection before the Tabler menu handles navigation.
document.addEventListener("keydown", (event) => {
  if ((event.isComposing || event.keyCode === 229) && event.target.matches?.(".combobox-search-input")) {
    event.stopPropagation();
  }
}, true);

document.addEventListener("submit", (event) => {
  const form = event.target.closest("form[data-admin-form]");
  if (!form || event.defaultPrevented) return;

  if (window.adminForms.needsDisableConfirmation(form)) {
    event.preventDefault();
    const modal = document.getElementById(form.dataset.disableConfirmation);
    const trigger = event.submitter;
    if (form.id === "booking-settings-form") {
      modal.addEventListener("shown.bs.modal", () => modal.querySelector(".modal-footer [data-bs-dismiss='modal']:not([data-admin-confirm-form])")?.focus(), { once: true });
      modal.addEventListener("hidden.bs.modal", () => {
        if (form.dataset.confirmed !== "true") trigger?.focus();
      }, { once: true });
    }
    window.tabler.Modal.getOrCreateInstance(modal).show();
    return;
  }

  window.adminForms.setBusy(form, true);
});

document.addEventListener("click", (event) => {
  const button = event.target.closest("[data-admin-confirm-form]");
  if (!button) return;
  const form = document.getElementById(button.dataset.adminConfirmForm);
  if (!form) return;
  form.dataset.confirmed = "true";
  const confirmInput = button.dataset.confirmInput && form.elements.namedItem(button.dataset.confirmInput);
  if (confirmInput) confirmInput.value = "1";
  const submitter = document.getElementById(button.dataset.adminConfirmSubmitter || "");
  form.requestSubmit(submitter || undefined);
});

// Restore controls when a completed form is brought back from the browser's page cache.
window.addEventListener("pageshow", (event) => {
  // History traversal can restore native form values after pageshow.
  setTimeout(() => {
    document.querySelectorAll('select[data-bs-toggle="combobox"]').forEach(select => {
      window.tabler.Combobox.getOrCreateInstance(select).sync();
    });
  }, 0);
  document.querySelectorAll("form[data-admin-form]").forEach((form) => {
    delete form.dataset.confirmed;
    if (form.id === "booking-settings-form") form.elements.namedItem("confirm_close").value = "0";
    window.adminForms.setBusy(form, false);
  });
  if (event.persisted) {
    document.querySelectorAll("input[data-write-only], textarea[data-write-only]").forEach((input) => { input.value = ""; });
  }
});

document.addEventListener("shown.bs.modal", (event) => {
  if (event.target.matches("[data-plugin-dialog]")) {
    // Tom Select's generated search field opens the menu on focus.
    event.target.querySelector("input[type=text][name]:enabled")?.focus();
  }
});

// Closing an independent operation cancels its draft, including a previously selected review decision.
document.addEventListener("hidden.bs.modal", (event) => {
  const form = event.target.matches("[data-action-dialog]") && event.target.querySelector("form");
  if (!form || form.hasAttribute("aria-busy")) return;
  // A rejected reason is part of the server-rendered draft, not its initial blank state.
  for (const field of form.querySelectorAll("textarea[data-clear-on-cancel=true]")) field.defaultValue = "";
  for (const error of form.querySelectorAll("[data-dialog-error]")) error.remove();
  form.reset();
  for (const select of form.querySelectorAll("select")) {
    const original = Array.from(select.options).find(o => o.defaultSelected)?.value || select.options[0]?.value;
    if (select.tomselect) select.tomselect.setValue(original, true);
    else select.value = original;
    select.dispatchEvent(new Event("change", { bubbles: true }));
  }
});

// Reuse the trigger so Tabler restores focus to the correct row on close.
document.addEventListener("DOMContentLoaded", () => {
  const dialog = document.querySelector("[data-action-dialog][data-reopen]");
  if (dialog) document.querySelector(`[data-bs-target="#${dialog.id}"]`)?.click();
});

// Each page supplies its own impact copy, independent of any single editor.
document.addEventListener("DOMContentLoaded", () => {
  const button = document.querySelector("[data-change-impact]");
  if (button) {
    const popover = window.tabler.Popover.getOrCreateInstance(button, {
      placement: "right", fallbackPlacements: ["bottom", "top"], container: "body", trigger: "hover focus",
      content: button.dataset.changeImpact
    });
    button.addEventListener("click", () => button.focus());
    document.addEventListener("keydown", e => { if (e.key === "Escape") popover.hide(); });
    document.addEventListener("pointerdown", e => { if (!button.contains(e.target)) popover.hide(); });
  }
});
