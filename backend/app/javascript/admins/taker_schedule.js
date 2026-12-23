document.addEventListener("DOMContentLoaded", () => {
  const root = document.querySelector("[data-groups='时段']");
  if (!root) return;
  root.querySelectorAll("[data-draft-dialog], #remove-group").forEach(dialog => { dialog.dataset.bsStacked = "true"; });
  const { groups, picker, selected, short } = window.adminCatalog;
  const times = row => Array.from(row.querySelectorAll("[data-admin-time-field] input"), input => input.value);
  const limited = row => row.querySelector("input[type=radio]:checked")?.value === "only";
  const catalog = row => row.querySelector("[data-catalog]");
  const update = row => {
    catalog(row).hidden = !limited(row);
    // When the list is hidden, the shorter scrolling modal clips the time dropdown.
    row.closest(".modal-dialog")?.classList.toggle("modal-dialog-scrollable", limited(row));
  };
  const valid = time => /^([01]\d|2[0-3]):[0-5]\d$/.test(time);
  groups(root, {
    prepare(row) {
      window.initializeAdminTimes(row);
      picker(catalog(row)).reset();
    },
    update,
    restore: update,
    validate(row, rows) {
      const [start, stop] = times(row);
      if (!valid(start) || (!valid(stop) && stop !== "24:00") || start >= stop) return "请填写有效起止时间，跨日时请在 24:00 拆开。";
      if (limited(row) && !selected(row).length) return "请至少选择一个有效项目。";
      if (rows.some(other => other !== row && times(other)[0] < stop && times(other)[1] > start)) return "与已有时段重叠，请调整起止时间。";
    },
    describe(row) {
      const names = selected(row).map(item => item.dataset.choiceName);
      const lost = row.querySelector(".text-danger");
      return [times(row).join("–"), limited(row) ? "仅指定项目" : "全部可接项目",
        limited(row) ? (lost ? "项目已失效，请重新选择" : short(names)) : ""];
    }
  });
  const form = root.closest("form");
  const toggle = () => { root.hidden = form.querySelector("[name='shift[mode]']:checked").value !== "work"; };
  form.querySelectorAll("[name='shift[mode]']").forEach(button => button.addEventListener("change", toggle));
  toggle();
});
