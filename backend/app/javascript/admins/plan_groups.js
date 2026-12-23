document.addEventListener("DOMContentLoaded", () => {
  const root = document.querySelector("[data-groups='兑换组']");
  if (!root || !window.adminCatalog) return;
  const { selected, short, groups, picker, make } = window.adminCatalog;
  const field = (row, id) => row.querySelector('[id^="' + id + '-"]');
  const byGroup = () => document.querySelector("#offer_unequal_1")?.checked;
  const activation = document.querySelector("#offer_activation");
  const limit = document.querySelector("#offer_activate_days");
  const gift = document.querySelector("#offer_gift");
  const notes = row => {
    const units = field(row, "units").value;
    return units ? (selected(row).length > 1 ? "组内共用 " : "独立计次 ") + units + " 次" : "未设置次数";
  };
  function reference(row) {
    const price = field(row, "reference");
    if (!price) return;
    price.setAttribute("aria-required", String(byGroup()));
    price.disabled = !byGroup();
    price.placeholder = byGroup() ? "请输入单次参考价值" : "每次等值，无需填写";
    price.labels[0].classList.toggle("required", byGroup());
  }
  const initial = root.querySelector("[data-group-fields] [data-group]:only-child");
  if (initial && !selected(initial).length && !["group", "units", "minutes", "reference"].some(id => field(initial, id)?.value)) {
    for (const select of initial.querySelectorAll("select")) select.tomselect?.destroy();
    initial.remove();
  }
  const editor = groups(root, {
    prepare(row) {
      reference(row);
      const catalog = row.querySelector("[data-catalog]");
      if (!catalog) return;
      picker(catalog).reset();
      if (!row.querySelector("[data-units]")) {
        const badge = make("span", "badge bg-blue-lt");
        badge.dataset.units = "";
        catalog.querySelector("[data-count]").before(badge);
      }
    },
    update(row) {
      const badge = row.querySelector("[data-units]");
      if (badge) badge.textContent = notes(row);
    },
    describe(row, i) {
      const minutes = field(row, "minutes")?.value;
      const price = field(row, "reference")?.value;
      const names = selected(row).map(item => item.dataset.choiceName);
      const details = [short(names) || "尚未选择服务", minutes ? minutes + " 分钟 / 次" : "按服务时长"];
      if (byGroup()) details.push(price ? price + " 元 / 次" : "待填参考价值");
      return [field(row, "group").value.trim() || "兑换组 " + (i + 1), notes(row), details.join(" · ")];
    },
    validate(row, others) {
      const title = field(row, "group").value.trim();
      if (!title) return "请填写组名";
      if (others.some(other => field(other, "group").value.trim() === title)) return "已有同名兑换组";
      if (!/^[1-9]\d*$/.test(field(row, "units").value)) return "请输入正整数次数";
      if (!selected(row).length) return "请至少选择一项服务";
      const time = field(row, "minutes")?.value;
      if (time && !/^[1-9]\d*$/.test(time)) return "请填写有效的约定时长";
      const bad = selected(row).find(item => time && item.dataset.minutes && item.dataset.minutes !== time);
      if (bad) return bad.dataset.choiceName + "为 " + bad.dataset.minutes + " 分钟，请核对时长或留空";
      const price = field(row, "reference")?.value;
      if (byGroup() && (!/^\d{1,8}(\.\d{1,2})?$/.test(price) || +price <= 0)) return "请填写正数参考价值，最多两位小数";
    }
  });
  function refresh() {
    gift.disabled = limit.disabled = activation.value !== "first";
    for (const row of editor.rows()) reference(row);
    editor.render();
  }
  activation.addEventListener("change", refresh);
  document.getElementById("offer_unequal")?.addEventListener("change", refresh);
  window.addEventListener("pageshow", refresh);
  activation.form.addEventListener("formdata", event => {
    const data = event.formData;
    if (limit.disabled && !limit.validity.badInput) data.set("offer[retained_days]", limit.value);
    if (gift.disabled) data.set("offer[retained_gift]", gift.checked ? "1" : "0");
    for (const row of editor.rows()) {
      const price = field(row, "reference");
      if (price?.disabled) data.set(price.name.replace("[reference]", "[retained_reference]"), price.value);
    }
  });
  refresh();
});
