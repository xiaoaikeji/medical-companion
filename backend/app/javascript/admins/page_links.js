document.addEventListener("DOMContentLoaded", () => {
  const form = document.querySelector("[data-page-link-form]");
  if (!form) return;

  const type = form.querySelector("[data-page-link-type]");
  function updateDestinations() {
    form.querySelectorAll("[data-page-link-fields]").forEach((group) => {
      const active = group.dataset.pageLinkFields === type.value;
      group.hidden = !active;
      group.querySelectorAll("input, select").forEach((field) => {
        field.disabled = !active;
        if (field.tomselect) {
          if (active) field.tomselect.enable();
          else field.tomselect.disable();
        }
      });
    });
  }
  type.addEventListener("change", updateDestinations);
  updateDestinations();
});

// On a rejected save, lead the administrator to the first reported problem.
document.addEventListener("DOMContentLoaded", () => {
  const form = document.querySelector("[data-page-link-form], [data-mini-program-presentation-form]");
  const error = form?.querySelector("[role='alert'], input.is-invalid, select.is-invalid, textarea.is-invalid");
  if (!error) return;

  // Enhanced selects initialize on DOMContentLoaded; focus their visible input.
  requestAnimationFrame(() => (error.tomselect?.focus_node || error).focus());
});
