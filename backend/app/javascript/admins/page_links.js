document.addEventListener("DOMContentLoaded", () => {
  const form = document.querySelector("[data-page-link-form]");
  if (!form) return;

  const type = form.querySelector("[data-page-link-type]");
  function updateDestinations() {
    form.querySelectorAll("[data-page-link-fields]").forEach((group) => {
      const active = group.dataset.pageLinkFields === type.value;
      group.hidden = !active;
      group.querySelectorAll("input, select").forEach((field) => {
        field.disabled = !active;
        if (field.tomselect) {
          if (active) field.tomselect.enable();
          else field.tomselect.disable();
        }
      });
    });
    // A disabled fieldset is neither submitted nor validated, including its required fields.
    form.querySelectorAll("[data-page-link-hide]").forEach((group) => {
      const hidden = group.dataset.pageLinkHide.split(" ").includes(type.value);
      group.hidden = hidden;
      group.disabled = hidden;
    });
  }
  type.addEventListener("change", updateDestinations);
  updateDestinations();
});

// On a rejected save, lead the administrator to the first reported problem.
document.addEventListener("DOMContentLoaded", () => {
  const form = document.querySelector("[data-page-link-form], [data-mini-program-presentation-form]");
  const error = form?.querySelector("[role='alert'], input.is-invalid, select.is-invalid, textarea.is-invalid");
  if (!error) return;

  // Enhanced selects initialize on DOMContentLoaded; focus their visible input.
  requestAnimationFrame(() => (error.tomselect?.focus_node || error).focus());
});

// Show the tab containing the first invalid control before native validation moves focus.
document.addEventListener("invalid", event => {
  const panel = event.target.closest("[data-mini-program-presentation-form] [role=tabpanel]");
  if (panel && !panel.classList.contains("active") && !panel.closest("form").querySelector(".tab-pane.active :invalid")) {
    document.getElementById(panel.getAttribute("aria-labelledby"))?.click();
  }
}, true);

// Mirror the server's sort order, preserving the form's order for ties.
document.addEventListener("DOMContentLoaded", () => {
  document.querySelectorAll("[data-nav-preview]").forEach((preview) => {
    const panel = preview.closest("[role=tabpanel]");
    const list = preview.querySelector("[role=list]");
    const rows = [...panel.querySelectorAll("[data-nav-row]")];
    function renderPreview() {
      const items = rows.filter(row => row.querySelector("input[type=hidden], input:checked")?.value === "1")
        .map(row => {
          const item = document.createElement("div");
          item.className = "col overflow-hidden d-flex flex-column align-items-center gap-1";
          item.setAttribute("role", "listitem");
          const label = document.createElement("span");
          label.className = "small text-truncate w-100";
          label.textContent = row.querySelector("input[type=text]").value.trim() || "—";
          label.title = label.textContent;
          item.append(row.querySelector("svg").cloneNode(true), label);
          return { order: Number(row.querySelector("input[type=number]").value), item };
        });
      items.sort((a, b) => a.order - b.order);
      list.replaceChildren(...items.map(({ item }) => item));
      preview.hidden = !items.length;
    }
    panel.addEventListener("input", renderPreview);
    renderPreview();
  });
});
