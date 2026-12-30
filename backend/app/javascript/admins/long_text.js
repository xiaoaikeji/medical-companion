// 超过两行的长文字收起为两行，按钮展开全文。脚本未加载时原样显示全文。
document.addEventListener("DOMContentLoaded", () => {
  const blocks = [...document.querySelectorAll("[data-long-text]")];
  const parts = block => [block.querySelector("[data-long-text-body]"), block.querySelector("button")];
  function measure(block) {
    const [body, button] = parts(block);
    // Hidden tabs and closed history have no width yet. They are measured once shown.
    if (!body.clientWidth) return;
    body.classList.add("text-truncate-2");
    // CJK glyphs can sit slightly outside a two-line box without being clipped.
    const overflows = body.scrollHeight > body.clientHeight + 2;
    body.classList.toggle("text-truncate-2", overflows && button.getAttribute("aria-expanded") !== "true");
    button.hidden = !overflows;
  }
  for (const block of blocks) {
    const [body, button] = parts(block);
    button.addEventListener("click", () => {
      const open = button.getAttribute("aria-expanded") !== "true";
      button.setAttribute("aria-expanded", String(open));
      button.textContent = open ? "收起" : "展开全文";
      body.classList.toggle("text-truncate-2", !open);
    });
  }
  // Only a width change can alter the line count. Clamping changes the height, which must not measure again.
  const widths = new WeakMap();
  const sizes = new ResizeObserver(entries => entries.forEach(({ target, contentRect }) => {
    if (widths.get(target) === contentRect.width) return;
    widths.set(target, contentRect.width);
    requestAnimationFrame(() => measure(target));
  }));
  blocks.forEach(block => sizes.observe(block));
  // Opening the record history or switching tabs reveals blocks. toggle does not bubble, so capture it.
  const remeasure = () => requestAnimationFrame(() => blocks.forEach(measure));
  document.addEventListener("toggle", remeasure, true);
  document.addEventListener("shown.bs.tab", remeasure);
});
