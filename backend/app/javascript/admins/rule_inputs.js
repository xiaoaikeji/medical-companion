// Submit only the active project amount. Switching units never reuses the other amount.
document.addEventListener("DOMContentLoaded", () => {
  const mode = document.getElementById("service_commission_mode");
  if (!mode) return;
  const sync = () => {
    const active = mode.querySelector("input:checked")?.value;
    for (const row of mode.closest("form").querySelectorAll("[data-commission-input]")) {
      const field = row.querySelector("input");
      row.hidden = row.dataset.commissionInput !== active;
      field.disabled = row.hidden;
      field.required = !row.hidden;
      field.labels[0].classList.toggle("required", !row.hidden);
    }
  };
  mode.addEventListener("change", sync);
  window.addEventListener("pageshow", () => setTimeout(sync, 0));
  sync();
});

// The disabled field stays in the editor. Its value is submitted separately from its availability.
document.addEventListener("DOMContentLoaded", () => {
  const form = document.getElementById("service_state")?.closest("form") || document.querySelector("form.settings-sheet");
  if (!form) return;
  const name = id => form.querySelector("#" + id);
  const summary = form.querySelector("[data-rule-summary]");
  const booking = name("booking_settings_max_days");
  const service = name("service_redeem");
  const config = form.querySelector("[data-points-summary]");
  const defaults = JSON.parse(config?.dataset.pointsSummary || "{}");
  const input = key => name((service ? "service_" : "point_settings_") + key);
  const value = key => input(key).value.trim() || String(defaults[key] ?? "");
  function refresh() {
    if (booking) {
      const days = booking.value;
      summary.textContent = !days ? "暂停新预约" : booking.validity.valid ? "今天及未来 " + days + " 天可约" : "";
      return;
    }
    if (!input("per_yuan")) return;
    const on = service ? (service.value ? service.value === "1" : defaults.redeem) : name("point_settings_redeem_1").checked;
    for (const key of ["per_yuan", "cap"]) {
      const field = input(key);
      field.disabled = !on;
      if (!service) {
        field.required = on;
        field.labels[0].classList.toggle("required", on);
      }
    }
    const rate = value("per_yuan"), cap = value("cap"), reward = value("reward");
    const parts = [];
    if (service) parts.push([service, input("cap"), input("per_yuan"), input("reward")].some(f => f.value) ? "单独设置" : "沿用全局");
    if (!on || (cap && +cap === 0)) parts.push("不抵扣");
    else if (+rate > 0 && +cap > 0 && +cap <= 100) parts.push(rate + " 积分抵 1 元，上限 " + cap + "%");
    if (reward && +reward >= 0) parts.push(+reward === 0 ? "不赠分" : "实付每元赠 " + reward + " 分");
    (config || summary).textContent = parts.join(" · ");
  }
  form.addEventListener("formdata", event => {
    for (const key of ["per_yuan", "cap"]) {
      const field = input(key);
      if (!field?.disabled) continue;
      const valid = key === "cap" ? /^\d+(\.\d{1,2})?$/.test(field.value) && +field.value <= 100 :
        /^\d+$/.test(field.value) && +field.value >= 1 && +field.value <= 999999;
      if (valid || (service && !field.value && !field.validity.badInput)) event.formData.set(field.name, field.value);
    }
  });
  for (const event of ["change", "input"]) form.addEventListener(event, refresh);
  window.addEventListener("pageshow", refresh);
  refresh();
});
