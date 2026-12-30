document.addEventListener("DOMContentLoaded", () => {
  const tabs = document.querySelector("[data-taker-tabs]");
  const previous = document.referrer && new URL(document.referrer);
  const fromSkill = previous && previous.origin === location.origin &&
    ["qualification", "submit_skill", "review_skill"].some(action => previous.pathname === location.pathname + "/" + action);
  if (tabs) {
    const items = [...tabs.querySelectorAll("[role=tab]")];
    let synchronizing = false;

    async function showSection(initial = false) {
      let target;
      try { target = document.getElementById(decodeURIComponent(location.hash.slice(1))); }
      catch (_) { return; }
      let pane = target?.closest("[data-taker-pane]");
      if (!pane && initial && !location.hash && fromSkill) pane = document.getElementById("qualification-pane");
      if (!pane && !initial && !location.hash) pane = document.getElementById("overview");
      const tab = items.find(item => item.dataset.bsTarget === "#" + pane?.id);
      if (!tab) return;
      synchronizing = true;
      try { await window.tabler.Tab.getOrCreateInstance(tab).show(); } finally { synchronizing = false; }
      if (target?.classList.contains("collapse")) window.tabler.Collapse.getOrCreateInstance(target, { toggle: false }).show();
      if (target && target !== pane) requestAnimationFrame(() => target.scrollIntoView({ block: "start", behavior: "instant" }));
    }

    tabs.addEventListener("shown.bs.tab", event => {
      if (!synchronizing && event.target.dataset.bsTarget !== location.hash) {
        history.pushState(null, "", event.target.dataset.bsTarget);
      }
    });
    // Remember an opened review list so Back from an original order restores it.
    const reviews = document.getElementById("public-review-list");
    reviews?.addEventListener("shown.bs.collapse", () => history.replaceState(history.state, "", "#public-review-list"));
    reviews?.addEventListener("hidden.bs.collapse", () => history.replaceState(history.state, "", "#public-rating"));
    window.addEventListener("hashchange", () => showSection());
    window.addEventListener("popstate", () => showSection());
    showSection(true);
  }

  // Keep the original rows and their signed dialogs together. Only the visible slice changes.
  for (const pager of document.querySelectorAll("[data-taker-pages]")) {
    const card = pager.closest(".card");
    const rows = [...card.querySelectorAll("[data-match], [data-skill-id]")];
    const filters = card.querySelectorAll("[data-project-filter]");
    const size = Number(pager.dataset.takerPages);
    const back = pager.querySelector("[data-previous]");
    const next = pager.querySelector("[data-next]");
    const error = card.querySelector("[data-reopen]");
    const skill = fromSkill && previous.searchParams.get("skill_id");
    const target = rows.find(row => error ? row.querySelector('[data-bs-target="#' + error.id + '"]') :
      skill && row.dataset.skillId === skill);
    let matches = rows;
    let start = 0;

    function display(offset) {
      start = Math.max(0, offset);
      const visible = new Set(matches.slice(start, start + size));
      for (const row of rows) row.hidden = !visible.has(row);
      pager.hidden = matches.length <= size;
      back.disabled = start === 0;
      next.disabled = start + size >= matches.length;
      pager.querySelector("span").textContent = (start + 1) + "–" + (start + visible.size) + " / " + matches.length;
    }

    for (const button of filters) {
      button.addEventListener("click", () => {
        const key = button.dataset.projectFilter;
        for (const filter of filters) {
          filter.classList.toggle("active", filter === button);
          filter.setAttribute("aria-pressed", String(filter === button));
        }
        matches = rows.filter(row => key === "all" || row.dataset.match === key);
        display(0);
      });
    }
    function turn(offset) {
      display(offset);
      const row = matches[start];
      row.tabIndex = -1;
      row.focus({ preventScroll: true });
      card.scrollIntoView({ block: "start", behavior: "instant" });
    }
    back.addEventListener("click", () => turn(start - size));
    next.addEventListener("click", () => turn(start + size));
    display(Math.floor(rows.indexOf(target) / size) * size);
    if (target && error) error.addEventListener("hidden.bs.modal", () => target.scrollIntoView({ block: "center" }), { once: true });
  }
});
