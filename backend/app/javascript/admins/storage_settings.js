// Storage-specific binding; controls and layout keep using the existing Tabler components.
const updateStorageFields = (container) => {
  const service = container.querySelector("[data-storage-service] select")?.value;
  container.querySelectorAll("[data-storage-provider]").forEach((fieldset) => {
    const enabled = fieldset.dataset.storageProvider === service;
    fieldset.hidden = !enabled;
    fieldset.disabled = !enabled;
  });
};

document.addEventListener("DOMContentLoaded", () => {
  document.querySelectorAll("[data-storage-settings]").forEach(updateStorageFields);
});

document.addEventListener("change", (event) => {
  const container = event.target.closest("[data-storage-settings]");
  if (container && event.target.matches("[data-storage-service] select")) updateStorageFields(container);
});

window.addEventListener("pageshow", (event) => {
  const restored = event.persisted || performance.getEntriesByType("navigation")[0]?.type === "back_forward";
  document.querySelectorAll("[data-storage-settings]").forEach((container) => {
    if (restored) container.querySelectorAll("input[data-write-only]").forEach((input) => { input.value = ""; });
    updateStorageFields(container);
  });
});
