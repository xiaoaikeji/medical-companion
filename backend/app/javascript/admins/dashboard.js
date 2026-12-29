document.querySelectorAll("[data-empty-kinds]").forEach(toggle => {
  const empty = document.getElementById(toggle.getAttribute("aria-controls"))
  const update = () => { empty.hidden = !toggle.checked }
  toggle.addEventListener("change", update)
  window.addEventListener("pageshow", update)
  update()
})
