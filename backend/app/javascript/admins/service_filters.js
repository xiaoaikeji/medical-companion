// Keep the normal GET links and form as the fallback. Rails owns the category
// tree, the active path, result set, permissions and pagination in both modes.
// Used by the service and plan lists. The data attribute names the status filter.
document.addEventListener("DOMContentLoaded", () => {
  const root = document.querySelector("[data-category-directory]");
  if (!root || !window.tabler?.Collapse) return;
  const statusKey = root.dataset.categoryDirectory;

  const rows = () => Array.from(root.querySelectorAll(".list-group-item")).filter(row => !row.closest("[inert]"));
  const keyword = () => root.querySelector(".list-search input[name=q]");
  let pending;

  // Row dialogs live inside the list. Replacing it under one would remove the
  // dialog and strand its backdrop, so a response waits until every dialog has
  // fully closed. These events also cover the fade in and out.
  const dialogs = new Set();
  let waiting = [];
  const inDialog = () => dialogs.size > 0 || !!root.querySelector(".modal.show");
  async function dialogsClosed() {
    let waited = false;
    while (inDialog()) {
      waited = true;
      await new Promise(resolve => waiting.push(resolve));
    }
    return waited;
  }
  function releaseDialog(target) {
    dialogs.delete(target);
    waiting.splice(0).forEach(resolve => resolve());
  }
  root.addEventListener("show.bs.modal", event => {
    if (event.defaultPrevented) return;
    dialogs.add(event.target);
    // A later listener may veto opening, in which case there is no hidden event.
    Promise.resolve().then(() => {
      if (event.defaultPrevented) releaseDialog(event.target);
    });
  });
  root.addEventListener("hidden.bs.modal", event => releaseDialog(event.target));

  function transition(previous, before) {
    if (matchMedia("(prefers-reduced-motion: reduce)").matches) return;
    const current = rows();
    const group = current[0].parentElement;
    if (current.length === previous.length) {
      const after = group.getBoundingClientRect().height;
      if (before !== after) {
        group.animate([{ height: before + "px", overflow: "hidden" }, { height: after + "px", overflow: "hidden" }],
          { duration: 180, easing: "ease-out" });
      }
      return;
    }

    // Use the same Tabler collapse as “更多筛选”, only around the added or removed levels.
    const opening = current.length > previous.length;
    const panel = document.createElement("div");
    const tail = document.createElement("div");
    panel.className = opening ? "collapse" : "collapse show";
    tail.className = "list-group list-group-flush border-top";
    panel.append(tail);
    if (!opening) panel.inert = true;
    tail.append(...(opening ? current.slice(previous.length) : previous.slice(current.length)));
    group.classList.add("border-bottom-0");
    group.after(panel);
    const collapse = new window.tabler.Collapse(panel, { toggle: false });
    panel.addEventListener(opening ? "shown.bs.collapse" : "hidden.bs.collapse", () => {
      if (opening) group.append(...tail.children);
      collapse.dispose();
      panel.remove();
    }, { once: true });
    if (opening) collapse.show();
    else collapse.hide();
  }

  function render(next, page) {
    const previous = rows();
    const focused = document.activeElement;
    const focusRow = previous.findIndex(row => row.contains(focused));
    const focusSearch = focused === keyword();
    // A closed dialog hands focus back to its row button. Find that button again.
    let opener;
    if (focused?.matches?.("button") && root.contains(focused)) {
      if (focused.dataset.bsTarget) opener = `[data-bs-target="${CSS.escape(focused.dataset.bsTarget)}"]`;
      else if (focused.form?.id) opener = `#${CSS.escape(focused.form.id)} button`;
    }
    const before = previous[0].parentElement.getBoundingClientRect().height;
    root.querySelectorAll("select[data-filter-links]").forEach(select => select.tomselect?.destroy());
    root.querySelectorAll('[data-bs-toggle="tooltip"], [data-list-text-more]').forEach(el => window.tabler.Tooltip.getInstance(el)?.dispose());
    root.querySelectorAll(".modal").forEach(el => window.tabler.Modal.getInstance(el)?.dispose());
    root.replaceChildren(...next.children);
    window.initializeAdminSelects(root);
    window.initializeAdminListRecords();
    root.querySelectorAll('[data-bs-toggle="tooltip"]').forEach(el => window.tabler.Tooltip.getOrCreateInstance(el));
    if (focusSearch) keyword().focus({ preventScroll: true });
    if (focusRow >= 0) rows()[focusRow]?.querySelector("a.active")?.focus({ preventScroll: true });
    else if (opener) root.querySelector(opener)?.focus({ preventScroll: true });
    transition(previous, before);
    if (page) root.querySelector(".list-search").scrollIntoView({ block: "start" });
  }

  async function update(url, { back = false, page = false } = {}) {
    // History can move while a row dialog is open. A full load also clears its backdrop.
    if (back && inDialog()) return location.replace(url);
    pending?.controller.abort();
    const controller = new AbortController();
    pending = { url, controller };
    root.setAttribute("aria-busy", "true");
    try {
      const response = await fetch(url, { headers: { "X-Requested-With": "XMLHttpRequest", Accept: "text/html" }, signal: controller.signal });
      const html = await response.text();
      const held = await dialogsClosed();
      if (controller.signal.aborted) return;
      const next = new DOMParser().parseFromString(html, "text/html").getElementById(root.id);
      if (response.redirected || response.status === 401 || response.status === 403) {
        location.replace(url);
        return;
      }
      if (!response.ok || !next) throw new Error();
      // After a dialog, keep the reader where they were instead of jumping to the top.
      render(next, page && !held);
      if (!back && url.href !== location.href) history.pushState(null, "", url);
    } catch {
      await dialogsClosed();
      if (controller.signal.aborted) return;
      if (back) return location.replace(url);
      root.querySelectorAll("select[data-filter-links]").forEach(select => {
        const selected = Array.from(select.options).find(option => option.defaultSelected);
        if (selected) select.tomselect?.setValue(selected.value, true);
      });
      let alert = root.querySelector('[role="alert"]');
      if (!alert) {
        alert = document.createElement("div");
        alert.className = "alert alert-danger";
        alert.setAttribute("role", "alert");
        root.querySelector(".list-search").closest(".card").before(alert);
      }
      alert.textContent = root.dataset.directoryError;
    } finally {
      if (!controller.signal.aborted) {
        pending = null;
        root.removeAttribute("aria-busy");
      }
    }
  }

  function follow(event, path) {
    const url = new URL(path, location.href);
    if (url.origin !== location.origin || url.pathname !== location.pathname) return;
    event.preventDefault();
    const row = event.target.closest(".list-group-item");
    // A second click can arrive before the previous response updates the links.
    if (row && pending) {
      const field = row === rows()[0] ? statusKey : "category_id";
      for (const key of [statusKey, "category_id", "q"]) {
        if (field === key) continue;
        const value = pending.url.searchParams.get(key);
        if (value) url.searchParams.set(key, value);
        else url.searchParams.delete(key);
      }
    }
    update(url, { page: !!event.target.closest(".pagination") });
  }

  root.addEventListener("click", event => {
    if (event.defaultPrevented || event.button !== 0 || event.ctrlKey || event.metaKey || event.altKey || event.shiftKey) return;
    const link = event.target.closest(".list-group a.nav-link, .list-search-actions a, .pagination a");
    if (link && !link.target) follow(event, link.href);
  });
  root.addEventListener("admin:filter", event => follow(event, event.detail.path));
  root.addEventListener("submit", event => {
    if (!event.target.matches("form.list-search")) return;
    event.preventDefault();
    const url = new URL(pending?.url || event.target.action, location.href);
    if (!pending) url.search = new URLSearchParams(new FormData(event.target));
    url.searchParams.delete("page");
    const query = keyword().value.trim();
    if (query) url.searchParams.set("q", query);
    else url.searchParams.delete("q");
    update(url);
  });
  function discard() {
    pending?.controller.abort();
    pending = null;
    root.removeAttribute("aria-busy");
  }
  // A confirmed row action is leaving this page, so a response still waiting
  // must not redraw it. Listen on window, after anything that can cancel submit.
  window.addEventListener("submit", event => {
    if (!event.defaultPrevented && root.contains(event.target) && !event.target.matches("form.list-search")) discard();
  });
  window.addEventListener("popstate", () => update(new URL(location.href), { back: true }));
  window.addEventListener("pagehide", discard);
});
