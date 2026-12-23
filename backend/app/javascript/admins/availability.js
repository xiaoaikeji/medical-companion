document.addEventListener("DOMContentLoaded", () => {
  const result = document.querySelector("#available-starts");
  if (!result) return;
  const form = document.querySelector("#availability-query");
  const clear = () => { result.hidden = true; };
  form.addEventListener("change", clear);
  form.addEventListener("input", event => {
    if (event.target.name) clear();
  });
});
