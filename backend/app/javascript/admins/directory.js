document.addEventListener("DOMContentLoaded", () => {
  const form = document.querySelector("#entry-form, #booking-settings-form, #buyer-notices-form, #buyer-notices");
  if (!form) return;

  const location = form.querySelector("[data-check-location]");
  if (location) {
    const area = form.querySelector("#hospital_area_id");
    const checkbox = location.querySelector("input");
    const update = () => {
      location.hidden = area.value === location.dataset.checkLocation;
    };
    const requireConfirmation = () => {
      checkbox.checked = false;
      update();
    };
    area.addEventListener("change", requireConfirmation);
    form.querySelector("#hospital_address")?.addEventListener("input", requireConfirmation);
    form.querySelector("#hospital_longitude")?.addEventListener("change", requireConfirmation);
    update();
  }

  const error = form.querySelector(".is-invalid") || form.querySelector("[role='alert']");
  if (error) {
    const target = error.tomselect?.focus_node || (error.closest(".ts-wrapper") ? error.querySelector(".ts-control") : error);
    target?.focus();
  }

  form.querySelectorAll("[data-clear-directory]").forEach((button) => {
    const field = document.getElementById(button.dataset.clearDirectory);
    button.addEventListener("click", () => {
      if (field.tomselect) {
        field.tomselect.clear();
        field.tomselect.close();
        button.focus();
      } else {
        field.value = "";
        field.focus();
      }
    });
  });

  const helpButtons = [...form.querySelectorAll('[data-bs-toggle="tooltip"][data-bs-trigger]')];
  function dismissHelp(except) {
    helpButtons.filter((b) => b !== except).forEach((b) => window.tabler?.Tooltip.getInstance(b)?.hide());
  }
  document.addEventListener("click", (event) => dismissHelp(event.target.closest('[data-bs-toggle="tooltip"]')));
  document.addEventListener("keydown", (event) => { if (event.key === "Escape") dismissHelp(null); });
});
