// Touch can leave Tabler's click trigger active after the button loses focus.
const scheduleHelp = "button[data-bs-toggle='tooltip'][data-bs-trigger]";
function dismissScheduleHelp(except) {
  for (const button of document.querySelectorAll(scheduleHelp + "[aria-describedby]")) {
    if (button !== except) window.tabler.Tooltip.getInstance(button)?.hide();
  }
}

document.addEventListener("click", event => dismissScheduleHelp(event.target.closest(scheduleHelp)));
document.addEventListener("keydown", event => {
  if (event.key !== "Escape" || !document.querySelector(scheduleHelp + "[aria-describedby]")) return;
  // The first Escape dismisses the explanation without discarding a shift draft.
  event.stopPropagation();
  dismissScheduleHelp();
}, true);
