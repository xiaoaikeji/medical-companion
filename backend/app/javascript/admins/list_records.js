function listTextFits(text) {
  // CJK glyphs can extend slightly beyond a compact line box without
  // overflowing the two-line clamp.
  const leading = text.classList.contains("text-truncate-2") ? 2 : 0;
  return text.scrollWidth <= text.clientWidth && text.scrollHeight <= text.clientHeight + leading;
}

document.addEventListener("show.bs.tooltip", (event) => {
  const text = event.target;
  if (!text.matches("[data-list-text]")) return;

  if (listTextFits(text)) event.preventDefault();
});

window.addEventListener("resize", () => {
  for (const text of document.querySelectorAll("[data-list-text][aria-describedby]")) {
    if (listTextFits(text)) window.tabler?.Tooltip.getInstance(text)?.hide();
  }
});

function hideUnavailableAvatar(image) {
  if (image instanceof HTMLImageElement && image.hasAttribute("data-user-avatar")) image.hidden = true;
}

document.addEventListener("error", (event) => hideUnavailableAvatar(event.target), true);
document.querySelectorAll("img[data-user-avatar]").forEach((image) => {
  if (image.complete && !image.naturalWidth) hideUnavailableAvatar(image);
});

// 保留上次提交的校验结果。修改只撤下对应旧提示，是否通过由下一次查询判定。
document.querySelectorAll("form[data-date-search] .list-feedback").forEach((panel) => {
  const form = panel.closest("form");
  const heading = panel.querySelector(".feedback-title span");
  const icon = panel.querySelector(".feedback-title svg");
  const title = heading.textContent;
  const fields = Array.from(panel.querySelectorAll(".feedback-item"), (item) => {
    const link = item.querySelector("a");
    const field = document.getElementById(link.hash.slice(1));
    const error = item.querySelector("[id]");
    link.addEventListener("click", (event) => {
      event.preventDefault();
      field.focus();
    });
    return { field, error, item, original: field.value };
  });
  function refresh() {
    for (const { field, error, item, original } of fields) {
      const changed = field.value !== original;
      item.classList.toggle("d-none", changed);
      field.classList.toggle("is-invalid", !changed);
      field.setAttribute("aria-invalid", String(!changed));
      if (changed) field.removeAttribute("aria-describedby");
      else field.setAttribute("aria-describedby", error.id);
    }
    const pending = fields.every(({ item }) => item.classList.contains("d-none"));
    panel.classList.toggle("bg-surface-secondary", pending);
    icon?.classList.toggle("d-none", pending);
    const text = pending ? "日期已修改，请重新搜索" : title;
    if (heading.textContent !== text) heading.textContent = text;
  }
  form.addEventListener("change.bs.datepicker", refresh);
  form.addEventListener("input", refresh);
  form.addEventListener("change", refresh);
  window.addEventListener("pageshow", refresh);
  panel.focus();
});

// 手输后收起浮层，窄屏上才能直接切到另一个日期或点搜索。
document.querySelectorAll("form[data-date-search]").forEach((form) => {
  const dates = Array.from(form.querySelectorAll(".list-date input[data-admin-date-input]"));
  if (!dates.length) return;
  // 首次初始化不能把错误原值（如 2026-02-29）自动换算成另一天。
  const picker = window.tabler?.Datepicker;
  for (const field of dates) {
    if (field.getAttribute("aria-invalid") !== "true" || !picker || picker.getInstance(field)) continue;
    const raw = field.value;
    try {
      field.value = "";
      picker.getOrCreateInstance(field);
    } finally {
      field.value = raw;
    }
  }
  // 手动清空后按住首日时，失焦会触发 change 并重建日期格，使这次点击丢失。
  // 仅在当前框自己的日历按日期时保留焦点，键盘、换月和其他表单按原方式处理。
  document.addEventListener("mousedown", (event) => {
    const field = document.activeElement;
    if (event.button !== 0 || !dates.includes(field)) return;
    const day = event.target.closest("[data-vc-date] button");
    const popup = window.tabler?.Datepicker?.getInstance(field)?.calendar?.context?.mainElement;
    if (day && popup?.contains(day)) event.preventDefault();
  }, true);
  // 日历可能晚于键入或粘贴才打开。再次明确点击时才允许显示。
  const typed = new WeakSet();
  const hide = (field) => picker?.getInstance(field)?.hide();
  form.addEventListener("click", (event) => typed.delete(event.target), true);
  form.addEventListener("input", (event) => {
    const field = event.target;
    if (!event.inputType || !dates.includes(field)) return;
    if (field.value) {
      typed.add(field);
      hide(field);
    } else {
      typed.delete(field);
      picker?.getInstance(field)?.setSelectedDates([]);
    }
  });
  form.addEventListener("focusin", (event) => {
    for (const field of dates) if (field !== event.target) hide(field);
  });
  form.addEventListener("show.bs.datepicker", (event) => {
    if (typed.has(event.target) || (dates.includes(event.target) &&
        dates.includes(document.activeElement) && document.activeElement !== event.target)) {
      event.preventDefault();
    }
  });
});

document.querySelectorAll("[data-record-toggle]").forEach((button) => {
  button.hidden = false;
  button.setAttribute("aria-expanded", "false");
  button.addEventListener("click", () => {
    const expanded = button.getAttribute("aria-expanded") === "true";
    button.setAttribute("aria-expanded", String(!expanded));
  });
});
