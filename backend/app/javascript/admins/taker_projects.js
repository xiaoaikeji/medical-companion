document.addEventListener("DOMContentLoaded", () => {
  const tabs = document.querySelector("[data-taker-tabs]");
  if (tabs) {
    const items = [...tabs.querySelectorAll("[role=tab]")];
    let synchronizing = false;

    async function showSection(initial = false) {
      let target;
      try { target = document.getElementById(decodeURIComponent(location.hash.slice(1))); }
      catch (_) { return; }
      let pane = target?.closest("[data-taker-pane]");
      if (!pane && initial && !location.hash && document.referrer) {
        // The existing qualification return URLs carry the original list query.
        // Recover the originating tab without changing any route or params.
        const previous = new URL(document.referrer);
        if (previous.origin === location.origin && previous.pathname === location.pathname + "/qualification") {
          pane = document.getElementById("qualification-pane");
        }
      }
      if (!pane && !initial && !location.hash) pane = document.getElementById("overview");
      const tab = items.find(item => item.dataset.bsTarget === "#" + pane?.id);
      if (!tab) return;
      synchronizing = true;
      try { await window.tabler.Tab.getOrCreateInstance(tab).show(); } finally { synchronizing = false; }
      if (target && target !== pane) requestAnimationFrame(() => target.scrollIntoView({ block: "start", behavior: "instant" }));
    }

    tabs.addEventListener("shown.bs.tab", event => {
      if (!synchronizing && event.target.dataset.bsTarget !== location.hash) {
        history.pushState(null, "", event.target.dataset.bsTarget);
      }
    });
    window.addEventListener("hashchange", () => showSection());
    window.addEventListener("popstate", () => showSection());
    showSection(true);
  }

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
