document.addEventListener("DOMContentLoaded", () => {
  const root = document.querySelector("[data-service-skills]");
  if (!root) return;
  const { all, make, picker, groups } = window.adminCatalog;
  const none = root.querySelector("input[value='1'][name='service[no_skill_required]']");
  const need = root.querySelector("input[value='0'][name='service[no_skill_required]']");
  const selects = row => all(row, "[data-skill-options]");
  const names = select => Array.from(select.selectedOptions, option => option.textContent);
  const either = row => row.querySelector("[data-skill-either] input:checked").value === "1";
  const both = row => selects(row).every(s => s.selectedOptions.length);
  function describe(row, index) {
    const [skills, certs] = selects(row).map(names);
    const one = (values, noun) => values.length > 3 ? values.length + " 项" + noun + "任选一项" :
      values.join("、") + (values.length > 1 ? "任选一项" : "");
    const pair = both(row) && !either(row);
    const rule = pair ? "两栏都要满足" : skills.length + certs.length > 1 ? "任选一项" : "必须满足";
    const expression = pair ? one(skills, "技能") + "，并持有" + one(certs, "资质") :
      both(row) ? (skills.length + certs.length > 3 ? "从 " + skills.length + " 项技能和 " + certs.length + " 项资质中任选一项" : one(skills.concat(certs))) :
      skills.length ? one(skills, "技能") : one(certs, "资质");
    return ["条件组 " + (index + 1), rule, expression || "请选择技能或资质"];
  }
  function prepare(row) {
    for (const select of selects(row)) {
      const box = select.parentElement;
      if (!box.picker) {
        const label = select.dataset.skillOptions;
        box.dataset.picker = "";
        const heading = box.firstElementChild;
        heading.dataset.heading = "";
        select.hidden = true;
        const search = make("input", "form-control");
        search.type = "search";
        search.placeholder = "搜索" + label + "名称";
        search.setAttribute("aria-label", search.placeholder);
        search.dataset.itemQuery = "";
        search.id = select.id + "-query";
        heading.querySelector("label").htmlFor = search.id;
        const options = make("div", "");
        options.dataset.options = "";
        for (const opt of select.options) {
          const item = make("label", "d-flex gap-2 align-items-center px-3 py-2 border-bottom cursor-pointer mb-0");
          item.dataset.item = item.dataset.choiceName = opt.text;
          const check = make("input", "form-check-input m-0 flex-shrink-0");
          check.type = "checkbox";
          check.value = opt.value;
          check.onchange = () => { opt.selected = check.checked; };
          const caption = make("span", "text-truncate", opt.text);
          caption.title = opt.text;
          item.append(check, caption);
          options.append(item);
        }
        const empty = make("div", "text-center text-secondary py-3", "没有匹配的" + label);
        empty.dataset.empty = "";
        options.append(empty);
        box.append(search, options);
      }
      all(box, "[data-item] input").forEach((c, i) => c.checked = select.options[i].selected);
      picker(box).reset();
    }
  }
  for (const row of all(root, "[data-group]")) if (!selects(row).some(s => s.value)) row.remove();
  const editor = groups(root, {
    describe, prepare,
    update(row) {
      row.querySelector("[data-skill-either]").hidden = !both(row);
      row.querySelector("[data-expression]").textContent = "本组要求　" + describe(row, 0)[2];
    },
    validate(row, others) {
      if (!selects(row).some(s => s.value)) return "请至少选择一项技能或资质";
      const key = r => JSON.stringify([selects(r).map(names), both(r) && either(r)]);
      if (others.some(r => key(r) === key(row))) return "条件组重复，请核对已选内容";
    },
    render(rows, summary, add) {
      summary.classList.toggle("d-none", none.checked);
      add.parentElement.hidden = none.checked;
    }
  });
  none.onchange = () => {
    if (!editor.rows().length) return editor.render();
    need.checked = true;
    editor.confirmRemoval("移除全部条件组，改为无需额外技能", () => {
      none.checked = true;
      editor.clear();
    });
  };
  need.onchange = editor.render;
});
