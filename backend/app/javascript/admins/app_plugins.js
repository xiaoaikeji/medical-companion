document.addEventListener("shown.bs.modal", (event) => {
  if (event.target.matches("[data-plugin-dialog]")) {
    event.target.querySelector("input[type=text]")?.focus();
  }
});

// Reuse the trigger so Tabler restores focus to the correct row on close.
document.addEventListener("DOMContentLoaded", () => {
  const dialog = document.querySelector("[data-plugin-dialog][data-reopen]");
  if (dialog) document.querySelector(`[data-bs-target="#${dialog.id}"]`)?.click();
});
