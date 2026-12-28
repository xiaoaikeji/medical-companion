document.addEventListener("DOMContentLoaded", () => {
  const tabs = document.querySelector("[data-order-tabs]");
  const sections = document.querySelector("[data-order-sections]");
  if (!tabs || !sections || !window.tabler?.Tab) return;

  const items = [...tabs.querySelectorAll("[role=tab]")];
  const panes = [...sections.querySelectorAll("[data-order-pane]")];
  const findTab = pane => items.find(tab => tab.dataset.bsTarget === "#" + pane?.id);
  const idTarget = () => {
    try { return document.getElementById(decodeURIComponent(location.hash.slice(1))); }
    catch (_) { return null; }
  };
  const key = "appointment-pane:" + tabs.dataset.orderId;
  function lastPane() {
    if (tabs.dataset.orderFeedback !== "true") return null;
    try {
      const previous = new URL(document.referrer);
      if (previous.origin !== location.origin || !(previous.pathname === "/admins/orders/" + tabs.dataset.orderId || previous.pathname.startsWith("/admins/orders/" + tabs.dataset.orderId + "/"))) return null;
      return document.getElementById(sessionStorage.getItem(key));
    } catch (_) { return null; }
  }
  function remember(tab) {
    try { sessionStorage.setItem(key, tab.getAttribute("aria-controls")); } catch (_) { /* storage may be disabled */ }
  }
  const reopened = sections.querySelector("[data-action-dialog][data-reopen]")?.closest("[data-order-pane]");
  const defaultPane = panes[0], hint = document.getElementById(tabs.dataset.initialPane);
  const start = reopened || idTarget()?.closest("[data-order-pane]") ||
    (hint && hint !== defaultPane ? hint : lastPane()) || defaultPane;
  const chosen = findTab(start) || items[0];
  // Keep all original sections available without JS. Only install Tabler's
  // hiding classes after the target and any original reopened dialog are known.
  sections.classList.add("tab-content");
  for (const pane of panes) {
    pane.classList.add("tab-pane");
    pane.classList.toggle("active", pane.id === chosen.getAttribute("aria-controls"));
    pane.classList.toggle("show", pane.id === chosen.getAttribute("aria-controls"));
  }
  for (const tab of items) {
    const active = tab === chosen;
    tab.classList.toggle("active", active);
    tab.setAttribute("aria-selected", String(active));
    tab.tabIndex = active ? 0 : -1;
  }
  tabs.closest("[data-order-tab-card]").hidden = false;

  let synchronizing = false;
  function showHash(initial = false) {
    const target = idTarget();
    const pane = target?.closest("[data-order-pane]") ||
      (!location.hash && !initial ? defaultPane : null);
    const tab = findTab(pane);
    if (!tab) return;
    synchronizing = true;
    try { window.tabler.Tab.getOrCreateInstance(tab).show(); } finally { synchronizing = false; }
    remember(tab);
    if (target && target !== pane && !target.closest(".modal")) {
      for (let node = target.parentElement; node && node !== pane; node = node.parentElement) {
        if (node.matches("details")) node.open = true;
      }
      requestAnimationFrame(() => target.scrollIntoView({block: "start", behavior: "instant"}));
    }
  }
  tabs.addEventListener("shown.bs.tab", event => {
    remember(event.target);
    if (!synchronizing && event.target.dataset.bsTarget !== location.hash) {
      history.pushState(null, "", event.target.dataset.bsTarget);
    }
  });
  window.addEventListener("hashchange", () => showHash());
  window.addEventListener("popstate", () => showHash());
  if (location.hash && !reopened) showHash(true);
  else remember(chosen);
});

