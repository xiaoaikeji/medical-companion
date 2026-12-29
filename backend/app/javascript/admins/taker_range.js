document.addEventListener("DOMContentLoaded", () => {
  const main = document.getElementById("taker_area_id");
  const range = document.getElementById("taker_area_ids");
  const parent = document.getElementById("taker_range_parent");
  const clear = document.getElementById("clear-range");
  const summary = document.getElementById("range-summary");
  let selection;
  let changed = false;

  function describe() {
    const count = selection.items.length;
    clear.hidden = !count;
    summary.textContent = count ? `已选 ${count} 个地区，包含各自下级` :
      (changed ? "原范围已清空，请重新选择。留空将覆盖新主地区及全部下级。" : "留空覆盖主地区及全部下级");
    summary.classList.toggle("text-warning", changed && !count);
    summary.classList.toggle("text-secondary", !changed || !!count);
  }

  function initialize() {
    const endpoint = new URL(range.dataset.lookup, location.origin);
    endpoint.searchParams.set("below", main.value);
    range.disabled = !main.value;
    selection = new window.TomSelect(range, {
      ...window.adminLookupOptions(endpoint, "下级地区", true),
      create: false, hideSelected: true, hidePlaceholder: true, copyClassesToDropdown: false,
      placeholder: main.value ? "搜索下级地区，可多选" : "请先选择主地区"
    });
    window.positionAdminSelect(selection);
    selection.on("change", describe);
    describe();
  }

  initialize();
  // Blurring a wrapping Tom Select can move the button before the click,
  // especially on touch devices. Preserve its native keyboard activation.
  clear.addEventListener("mousedown", event => { event.preventDefault(); event.stopPropagation(); });
  clear.addEventListener("click", () => selection.clear());
  main.addEventListener("change", () => {
    if (parent.value === main.value) return;
    changed ||= selection.items.length > 0;
    selection.destroy();
    range.replaceChildren();
    parent.value = main.value;
    initialize();
  });
});
