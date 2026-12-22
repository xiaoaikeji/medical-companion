document.addEventListener("DOMContentLoaded", () => {
  const root = document.querySelector("[data-service-skills]");
  if (!root) return;
  const template = root.querySelector("template");
  const list = root.querySelector("[data-skill-rows]");
  let index = list.children.length;
  function refresh() {
    const rows = list.querySelectorAll("[data-skill-row]");
    for (const row of rows) {
      const selected = [...row.querySelectorAll("select")].every(select => select.value);
      row.querySelector("[data-skill-either]").hidden = !selected;
      row.querySelector("[data-remove-skill]").hidden = rows.length === 1;
    }
  }
  root.addEventListener("change", refresh);
  root.addEventListener("click", event => {
    if (event.target.closest("[data-add-skill]")) {
      const fragment = template.content.cloneNode(true);
      for (const elem of fragment.querySelectorAll("[name],[id],[for]")) {
        for (const attr of ["name", "id", "for"]) {
          if (elem.hasAttribute(attr)) elem.setAttribute(attr, elem.getAttribute(attr).replace("NEW_ROW", String(index)));
        }
      }
      index++;
      list.append(fragment);
      window.initializeAdminSelects(list.lastElementChild);
      refresh();
    }
    if (event.target.closest("[data-remove-skill]")) {
      const row = event.target.closest("[data-skill-row]");
      row.querySelectorAll("select").forEach(select => select.tomselect?.destroy());
      row.remove();
      refresh();
    }
  });
  refresh();
});
