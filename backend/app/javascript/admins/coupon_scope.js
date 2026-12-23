for (const key of ["period", "scope"]) {
  const control = document.getElementById("offer_" + key);
  function refresh() {
    for (const panel of document.querySelectorAll("[data-" + key + "]")) {
      panel.hidden = panel.dataset[key] !== control.value;
      for (const field of panel.querySelectorAll("input, select")) {
        if (field.tomselect) {
          if (panel.hidden) field.tomselect.disable();
          else field.tomselect.enable();
        } else if (!field.closest(".ts-wrapper")) {
          field.disabled = panel.hidden;
        }
      }
    }
  }
  control.addEventListener("change", refresh);
  refresh();
}

// Preserve the alternate period as an editor default, never as part of the active validity window.
document.getElementById("offer_period").form.addEventListener("formdata", ({ formData }) => {
  for (const key of ["days", "start", "finish"]) {
    const input = document.getElementById("offer_" + key);
    if (input.disabled && input.value) formData.set("offer[retained_" + key + "]", input.value);
  }
});
