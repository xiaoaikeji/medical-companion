document.addEventListener("DOMContentLoaded", () => {
  const form = document.getElementById("membership-level-form");
  const status = form.querySelector("#level_enabled");
  const auto = form.querySelector("#level_auto");
  const paid = form.querySelector("#level_paid");
  function syncField(name, enabled, required) {
    const field = form.elements["level[" + name + "]"];
    field.disabled = !enabled;
    field.required = required;
    field.labels[0].classList.toggle("required", required);
  }

  function update() {
    for (const key of ["count", "amount"]) {
      syncField(key, auto.checked, auto.checked && status.checked && form.dataset.threshold === key);
    }
    syncField("price", paid.checked, paid.checked);
  }

  for (const control of [status, auto, paid]) control.addEventListener("change", update);
  form.addEventListener("formdata", ({ formData }) => {
    for (const box of form.querySelectorAll("input[name='chosen[]']:checked:disabled")) {
      formData.append("retained_services[]", box.value);
    }
    for (const key of ["count", "amount", "price"]) {
      const input = form.elements["level[" + key + "]"];
      if (input.disabled) formData.set("level[retained_" + key + "]", input.value);
    }
  });
  window.addEventListener("pageshow", update);
  update();
});
