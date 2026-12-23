document.addEventListener("DOMContentLoaded", () => {
  const form = document.querySelector("#availability-query");
  form.querySelector("[data-clear-buyer]").addEventListener("click", () => {
    const picker = form.elements.buyer_no.tomselect;
    picker.clear();
    picker.clearOptions();
  });
  const result = document.querySelector("#available-starts");
  if (!result) return;
  const clear = () => { result.hidden = true; };
  form.addEventListener("change", clear);
  form.addEventListener("input", event => {
    if (event.target.name) clear();
  });
});
