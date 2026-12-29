// Tabler copies the target text. Keep feedback and manual selection in this receipt.
document.querySelectorAll("[data-receipt-feedback]").forEach(feedback => {
  const modal = feedback.closest(".modal");
  let timer;
  const clear = () => {
    clearTimeout(timer);
    feedback.textContent = "";
  };
  modal.addEventListener("hidden.bs.modal", clear);
  modal.querySelectorAll("[data-bs-toggle='clipboard']").forEach(button => {
    button.addEventListener("click", () => window.tabler.Tooltip.getInstance(button.parentElement)?.hide());
    button.addEventListener("copied.bs.clipboard", () => {
      clear();
      feedback.classList.remove("text-danger");
      feedback.textContent = "已" + button.getAttribute("aria-label");
      timer = setTimeout(clear, 2000);
    });
    button.addEventListener("error.bs.clipboard", () => {
      clear();
      window.tabler.Clipboard.getInstance(button)?.reset();
      feedback.classList.add("text-danger");
      feedback.textContent = "复制失败，请手动复制";
      window.getSelection()?.selectAllChildren(modal.querySelector(button.dataset.bsTarget));
    });
  });
});

// Tabler's auto placement can use the screen midpoint instead of the height
// available below the field in the compact refund filters. Let Tabler keep
// all input, range, horizontal, keyboard, and focus handling; constrain only
// this receipt-list date popup while it is open.
const receiptDate = document.querySelector(".financial-list input[data-admin-date-input]");
receiptDate?.addEventListener("shown.bs.datepicker", () => {
  const popup = window.tabler.Datepicker.getInstance(receiptDate)?.calendar?.context.mainElement;
  if (!popup) return;
  const events = new AbortController();
  let frame = 0;

  const position = () => {
    frame = 0;
    popup.style.removeProperty("max-height");
    popup.style.removeProperty("overflow-y");
    const anchor = receiptDate.getBoundingClientRect();
    const viewTop = window.visualViewport?.offsetTop || 0;
    const viewHeight = window.visualViewport?.height || document.documentElement.clientHeight;
    const below = Math.max(0, viewTop + viewHeight - anchor.bottom);
    const above = Math.max(0, anchor.top - viewTop);
    const gap = 4;
    const natural = popup.getBoundingClientRect().height;
    const down = below >= natural + gap || (above < natural + gap && below >= above);
    const space = Math.max(0, (down ? below : above) - gap);
    if (space < natural) {
      popup.style.maxHeight = space + "px";
      popup.style.overflowY = "auto";
    }
    popup.dataset.vcPosition = down ? "bottom" : "top";
    const top = down ? anchor.bottom : anchor.top - popup.getBoundingClientRect().height - gap;
    popup.style.top = (top + window.scrollY) + "px";
  };
  const queue = (event) => {
    if (event?.target instanceof Node && popup.contains(event.target)) return;
    if (!frame) frame = window.requestAnimationFrame(position);
  };
  position();
  const passive = { passive: true, signal: events.signal };
  window.addEventListener("resize", queue, passive);
  window.addEventListener("scroll", queue, { ...passive, capture: true });
  window.visualViewport?.addEventListener("resize", queue, passive);
  window.visualViewport?.addEventListener("scroll", queue, passive);
  receiptDate.addEventListener("hidden.bs.datepicker", () => {
    events.abort();
    window.cancelAnimationFrame(frame);
    popup.style.removeProperty("max-height");
    popup.style.removeProperty("overflow-y");
  }, { once: true });
});
