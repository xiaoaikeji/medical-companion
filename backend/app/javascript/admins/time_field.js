document.addEventListener("DOMContentLoaded", () => window.initializeAdminTimes(document));
// Keep a single HH:mm form value. Closing the menu without applying discards its draft.
window.initializeAdminTimes = (root) => root.querySelectorAll("[data-admin-time-field]").forEach((field) => {
  if (field.dataset.initialized) return;
  field.dataset.initialized = "true";
  const input = field.querySelector("input");
  const columns = [...field.querySelectorAll("[data-time-column]")];
  const apply = field.querySelector("[data-time-apply]");
  const dropdown = () => window.tabler.Dropdown.getOrCreateInstance(input);

  function select(column, value) {
    const options = [...column.children];
    const selected = options.find((button) => button.value === value);
    for (const button of options) {
      button.classList.toggle("active", button === selected);
      button.setAttribute("aria-pressed", String(button === selected));
      button.tabIndex = button === (selected || options[0]) ? 0 : -1;
    }
    column.dataset.value = selected?.value || "";
    const midnight = columns[0].dataset.value === "24";
    for (const minute of columns[1].children) minute.disabled = midnight && minute.value !== "00";
    if (midnight && columns[1].dataset.value !== "00") select(columns[1], "00");
    apply.disabled = columns.some((part) => !part.dataset.value);
  }

  function sync() {
    const parts = input.value.split(":");
    columns.forEach((column, index) => {
      select(column, parts[index]);
      const row = column.querySelector('[tabindex="0"]');
      column.scrollTop = row.offsetTop - column.offsetTop - (column.clientHeight - row.offsetHeight) / 2;
    });
  }

  function commit(value) {
    input.value = value;
    dropdown().hide();
    input.dispatchEvent(new Event("input", { bubbles: true }));
    input.dispatchEvent(new Event("change", { bubbles: true }));
    input.focus();
  }

  input.addEventListener("input", (event) => {
    // Numeric mobile keyboards may have no colon key.
    if (!event.isComposing && /^\d{4}$/.test(input.value)) {
      input.value = input.value.slice(0, 2) + ":" + input.value.slice(2);
    }
    if (input.getAttribute("aria-expanded") === "true") sync();
  });
  input.addEventListener("shown.bs.dropdown", sync);
  input.addEventListener("keydown", (event) => {
    if (event.key !== "ArrowDown") return;
    event.preventDefault();
    dropdown().show();
    columns[0].querySelector('[tabindex="0"]').focus();
  });

  columns.forEach((column) => {
    column.addEventListener("click", (event) => {
      const button = event.target.closest("button");
      if (button) select(column, button.value);
    });
  });
  field.querySelector("[data-time-clear]").addEventListener("click", () => commit(""));
  apply.addEventListener("click", () => commit(columns.map((column) => column.dataset.value).join(":")));
});
