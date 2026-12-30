// A settings form split into segments still saves as one form. Bring a rejected field into view.
document.addEventListener("DOMContentLoaded", () => {
  const form = document.getElementById("booking-settings-form");
  if (!form) return;
  const show = (field) => {
    const pane = field.closest(".tab-pane");
    if (pane) window.tabler.Tab.getOrCreateInstance(form.querySelector(`[data-bs-target="#${pane.id}"]`)).show();
  };
  // Native validation reports the first invalid field, which must be visible by then.
  let reported = false;
  form.addEventListener("invalid", (event) => {
    if (reported) return;
    reported = true;
    show(event.target);
    setTimeout(() => { reported = false; });
  }, true);
  const name = form.dataset.errorField;
  const field = name && (form.querySelector(`[name="${name}"]:checked`) || form.querySelector(`[name="${name}"]:not([type="hidden"])`));
  if (!field) return;
  show(field);
  // Enhanced selects initialize on DOMContentLoaded; focus their visible input.
  requestAnimationFrame(() => (field.tomselect?.focus_node || field).focus());
});
