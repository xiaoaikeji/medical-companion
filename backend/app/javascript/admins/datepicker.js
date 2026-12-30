// Keep rendering and selection in Tabler, and open popup fields on explicit activation.
const dateInputSelector = "input[data-admin-date-input]";

// Install the calendar's native click handler before the click reaches the input.
document.addEventListener("click", event => {
  const input = event.target.closest(dateInputSelector);
  if (input) window.tabler.Datepicker.getOrCreateInstance(input);
}, true);

document.addEventListener("click", event => {
  const button = event.target.closest("[data-admin-date-clear]");
  if (!button) return;

  const input = document.getElementById(button.dataset.adminDateClear);
  const target = document.getElementById(button.dataset.adminDatePicker);
  if (!input || !target || !window.tabler?.Datepicker) return;

  const picker = window.tabler.Datepicker.getOrCreateInstance(target);
  picker.setSelectedDates([]);
  picker.hide();
  input.dispatchEvent(new Event("input", { bubbles: true }));
  input.dispatchEvent(new Event("change", { bubbles: true }));
});

document.addEventListener("keydown", event => {
  if (event.defaultPrevented || event.key !== "ArrowDown" || !event.target.matches(dateInputSelector)) return;

  event.preventDefault();
  event.target.click();
});

// The first Escape belongs to the open calendar. Without this it also reaches
// the parent dialog, which closes and resets the draft.
document.addEventListener("keydown", event => {
  if (event.key !== "Escape") return;
  const input = document.querySelector(`${dateInputSelector}[aria-expanded="true"]`);
  if (!input) return;
  event.preventDefault();
  // Keys from inside the popup still reach Tabler; the popup is outside the dialog.
  if (event.target.closest?.(".modal, .offcanvas")) event.stopPropagation();
  window.tabler.Datepicker.getInstance(input)?.hide();
  input.focus({ preventScroll: true });
}, true);

// Tabler's auto placement judges by the screen midpoint, so a field near the
// middle or the top can open upward even with room below, or leave the screen.
// Tabler keeps selection and focus; the size and position of an open popup are
// decided here: as wide as the input, within 280-420px and the screen.
// A list range filter counts its prefix label while the two share a row.
const datePlacements = new WeakMap();

function datePrefix(input) {
  return input.closest(".list-date")?.querySelector(".input-group > label");
}

function dateSpan(prefix, anchor) {
  const label = prefix?.getBoundingClientRect();
  const beside = label && label.width > 1 && label.height > 1 &&
    label.top < anchor.bottom && label.bottom > anchor.top &&
    label.left < anchor.left && label.right <= anchor.left + 2 &&
    getComputedStyle(prefix).visibility !== "hidden";
  const left = beside ? label.left : anchor.left;
  return { left, width: anchor.right - left };
}

function placeAdminDatepicker(input) {
  const popup = window.tabler.Datepicker.getInstance(input)?.calendar?.context.mainElement;
  if (!popup) return;
  datePlacements.get(input)?.();
  const events = new AbortController();
  const prefix = datePrefix(input);
  let frame = 0;

  const position = () => {
    frame = 0;
    const scrolled = popup.scrollTop;
    popup.style.removeProperty("max-height");
    popup.style.removeProperty("overflow-y");
    const anchor = input.getBoundingClientRect();
    const viewport = window.visualViewport;
    const viewTop = viewport?.offsetTop ?? 0;
    const viewBottom = viewTop + (viewport?.height ?? document.documentElement.clientHeight);
    const viewLeft = viewport?.offsetLeft ?? 0;
    const viewWidth = viewport?.width ?? document.documentElement.clientWidth;
    const gap = 4;
    const margin = 8;
    const span = dateSpan(prefix, anchor);
    const width = Math.min(Math.max(span.width, 280), 420, viewWidth - margin * 2);
    popup.style.width = popup.style.minWidth = width + "px";
    const left = Math.max(viewLeft + margin, Math.min(span.left, viewLeft + viewWidth - margin - width));
    popup.style.left = (left + window.scrollX) + "px";
    const height = popup.getBoundingClientRect().height;
    const below = viewBottom - anchor.bottom - gap;
    const above = anchor.top - viewTop - gap;
    const down = below >= height || (above < height && below >= above);
    const space = Math.max(0, down ? below : above);
    if (space < height) {
      popup.style.maxHeight = space + "px";
      popup.style.overflowY = "auto";
      popup.scrollTop = scrolled;
    }
    popup.dataset.vcPosition = down ? "bottom" : "top";
    // Below, Tabler's own margin supplies the gap.
    const top = down ? anchor.bottom : anchor.top - Math.min(height, space) - gap;
    popup.style.top = (top + window.scrollY) + "px";
  };
  const queue = event => {
    // Scrolling inside a constrained calendar must not move it.
    if (event?.type === "scroll" && event.target instanceof Node && popup.contains(event.target)) return;
    if (!frame) frame = window.requestAnimationFrame(position);
  };

  position();
  const passive = { passive: true, signal: events.signal };
  window.addEventListener("resize", queue, passive);
  window.addEventListener("scroll", queue, { ...passive, capture: true });
  window.visualViewport?.addEventListener("resize", queue, passive);
  window.visualViewport?.addEventListener("scroll", queue, passive);
  // Another month or the year view changes the height.
  popup.addEventListener("click", queue, passive);
  // A tab, collapse or dialog can resize the input without a window resize.
  const observer = new ResizeObserver(() => queue());
  observer.observe(popup);
  observer.observe(input);
  if (prefix) observer.observe(prefix);
  datePlacements.set(input, () => {
    events.abort();
    observer.disconnect();
    window.cancelAnimationFrame(frame);
    for (const name of ["width", "min-width", "max-height", "overflow-y"]) popup.style.removeProperty(name);
    datePlacements.delete(input);
  });
}

document.addEventListener("shown.bs.datepicker", event => {
  const input = event.target;
  if (!input.matches(dateInputSelector)) return;

  input.setAttribute("aria-expanded", "true");
  const modal = input.closest(".modal");
  if (modal) {
    const popup = window.tabler.Datepicker.getInstance(input).calendar.context.mainElement;
    popup.style.setProperty("--tblr-datepicker-zindex", Number(getComputedStyle(modal).zIndex) + 1);
  }
  placeAdminDatepicker(input);
});

document.addEventListener("hidden.bs.datepicker", event => {
  if (!event.target.matches(dateInputSelector)) return;
  event.target.setAttribute("aria-expanded", "false");
  datePlacements.get(event.target)?.();
});

document.addEventListener("hide.bs.modal", event => {
  event.target.querySelectorAll(dateInputSelector).forEach(input => window.tabler.Datepicker.getInstance(input)?.hide());
});
