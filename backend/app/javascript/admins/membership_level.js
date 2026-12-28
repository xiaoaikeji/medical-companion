document.addEventListener("DOMContentLoaded", () => {
  const form = document.getElementById("membership-level-form");
  const enabled = key => form.elements.namedItem("level[" + key + "]").value === "1";

  function syncField(name, enabled, required) {
    const field = form.elements["level[" + name + "]"];
    field.disabled = !enabled;
    field.required = required;
    field.labels[0].classList.toggle("required", required);
  }

  function update() {
    const automatic = enabled("auto");
    const paid = enabled("paid");
    for (const key of ["count", "amount"]) {
      syncField(key, automatic, automatic && enabled("enabled") && form.dataset.threshold === key);
    }
    syncField("price", paid, paid);
  }

  for (const key of ["enabled", "auto", "paid"]) {
    form.querySelector("#level_" + key).addEventListener("change", update);
  }
  form.addEventListener("formdata", ({ formData }) => {
    for (const box of form.querySelectorAll("input[name='chosen[]']:checked:disabled")) {
      formData.append("retained_services[]", box.value);
    }
    for (const key of ["count", "amount", "price"]) {
      const input = form.elements["level[" + key + "]"];
      if (input.disabled) formData.set("level[retained_" + key + "]", input.value);
    }
  });
  window.addEventListener("pageshow", () => setTimeout(update, 0));
  update();
});
