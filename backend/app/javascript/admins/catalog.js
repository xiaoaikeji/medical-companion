document.addEventListener("DOMContentLoaded", () => {
  for (const picker of document.querySelectorAll("[data-catalog]")) {
    const filter = picker.querySelector("[data-category-filter]");
    const query = picker.querySelector("[data-item-query]");
    const rows = Array.from(picker.querySelectorAll("[data-item]"));
    function refresh() {
      for (const row of rows) {
        const matched = !filter?.value || row.dataset.categories.split(" ").includes(filter.value);
        const mode = row.querySelector("[data-exception]");
        row.hidden = !matched || !row.dataset.item.toLowerCase().includes(query.value.trim().toLowerCase());
        for (const input of row.querySelectorAll("[data-price]")) {
          input.hidden = mode.value !== "custom";
        }
      }
      picker.querySelector("[data-count]").textContent =
        "已选 " + rows.filter(row => row.querySelector("input[type=checkbox]").checked).length + " 项";
      picker.querySelector("[data-empty]").hidden = rows.some(row => !row.hidden);
    }
    picker.addEventListener("input", refresh);
    picker.addEventListener("change", refresh);
    refresh();
  }
});
