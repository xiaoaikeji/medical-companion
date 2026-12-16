// Keep draft values and native file previews in the current document.
window.starterDemoMessage = document.getElementById("demo-feedback").content.textContent.trim();

window.showStarterDemoFeedback = (container = document.querySelector("#content > div")) => {
  document.getElementById("demo-submission-feedback")?.remove();
  const alert = document.getElementById("demo-feedback").content.firstElementChild.cloneNode(true);
  alert.id = "demo-submission-feedback";
  alert.classList.add("w-100");
  container.prepend(alert);
  alert.scrollIntoView({ block: "nearest" });
};

// Scope cleanup to the closing panel. A stacked dialog may already own the next alert.
for (const eventName of ["hidden.bs.modal", "hidden.bs.offcanvas"]) {
  document.addEventListener(eventName, (event) => {
    event.target.querySelector("#demo-submission-feedback")?.remove();
  });
}

window.handleStarterDemoResponse = (response, container) => {
  if (response?.code !== "demo_submission_blocked") return false;
  const panel = container?.closest(".offcanvas, .modal");
  if (!panel || (panel.classList.contains("show") && !panel.classList.contains("hiding"))) {
    window.showStarterDemoFeedback(container);
  }
  return true;
};

document.addEventListener("submit", (event) => {
  const form = event.target;
  if (form.method !== "post" || form.matches("[data-demo-read], [data-qrcode-refresh], [data-refund-draft]")) return;
  if (window.adminForms?.needsDisableConfirmation(form)) return;

  event.preventDefault();
  event.stopImmediatePropagation();
  delete form.dataset.confirmed;
  const container = form.closest(".modal.show")?.querySelector(".modal-body") || document.querySelector("#content > div");
  window.showStarterDemoFeedback(container);
}, true);
