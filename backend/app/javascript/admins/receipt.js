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
    modal.addEventListener("hidden.bs.modal", () => window.tabler.Clipboard.getInstance(button)?.reset());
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
