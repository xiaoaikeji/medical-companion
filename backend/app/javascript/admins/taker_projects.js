document.addEventListener("DOMContentLoaded", () => {
  const filters = document.querySelectorAll("#projects [data-project-filter]");
  const rows = document.querySelectorAll("#projects [data-match]");
  for (const button of filters) {
    button.addEventListener("click", () => {
      const key = button.dataset.projectFilter;
      for (const filter of filters) {
        filter.classList.toggle("active", filter === button);
        filter.setAttribute("aria-pressed", String(filter === button));
      }
      for (const row of rows) row.hidden = key !== "all" && row.dataset.match !== key;
    });
  }
});
