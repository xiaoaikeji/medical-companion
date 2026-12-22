document.addEventListener("DOMContentLoaded", () => {
  const account = document.querySelector("[data-estimate-users]");
  const user = account?.tomselect;
  const source = document.getElementById("estimate_app_id")?.tomselect;
  if (!user || !source) return;

  const apps = Object.values(source.options).filter(option => option.value);
  const clear = document.querySelector("[data-clear-buyer]");
  function updateSources() {
    const selected = user.getValue();
    const ids = user.options[selected]?.apps || [];
    const choices = apps.filter(option => ids.includes(Number(option.value)));
    const current = source.getValue();
    source.clear();
    source.clearOptions();
    source.addOptions(choices);
    if (choices.length === 1) source.setValue(choices[0].value);
    else if (choices.some(option => option.value === current)) source.setValue(current);
    source.input.required = !!selected;
    source.isRequired = !!selected;
    source.focus_node.setAttribute("aria-required", String(!!selected));
    source.wrapper.parentElement.querySelector('label')?.classList.toggle("required", !!selected);
    if (selected) source.enable();
    else source.disable();
    clear.hidden = !selected;
  }

  if (user.getValue()) user.options[user.getValue()].apps = JSON.parse(account.dataset.apps);
  user.on("change", updateSources);
  clear.addEventListener("click", () => user.clear());
  updateSources();
});
