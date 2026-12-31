// Run from backend/: node --test test/javascript/service_filters_test.mjs
// Uses only Node built-ins and a minimal stand-in for the list page.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import vm from "node:vm";

const source = readFileSync(new URL("../../app/javascript/admins/service_filters.js", import.meta.url), "utf8");
const settle = () => new Promise(resolve => setImmediate(resolve));

function page() {
  const listeners = { document: {}, root: {}, window: {} };
  const on = scope => (type, listener) => (listeners[scope][type] ||= []).push(listener);
  const log = { replaced: 0, pushed: [], reloaded: [], scrolled: 0, focused: [] };
  const location = new URL("https://admin.test/admins/offers");
  location.replace = url => log.reloaded.push(String(url));

  const body = {};
  const document = { activeElement: body, addEventListener: on("document") };
  const group = { getBoundingClientRect: () => ({ height: 10 }) };
  const row = { parentElement: group, closest: () => null, contains: () => false };
  const keyword = { focus() {} };
  const search = { scrollIntoView: () => log.scrolled++ };
  const replacementButton = { focus: () => log.focused.push("replacement") };
  const root = {
    id: "offer-directory",
    dataset: { categoryDirectory: "status" },
    addEventListener: on("root"),
    setAttribute() {},
    removeAttribute() {},
    contains: element => element !== body,
    querySelectorAll: selector => (selector === ".list-group-item" ? [row] : []),
    querySelector: selector => {
      if (selector === ".list-search input[name=q]") return keyword;
      if (selector === ".list-search") return search;
      if (selector === "#status_marketing_offer_1 button") return replacementButton;
      return null;
    },
    replaceChildren: () => log.replaced++
  };
  document.querySelector = () => root;

  vm.runInNewContext(source, {
    document, location, URL, URLSearchParams, AbortController,
    CSS: { escape: value => value },
    history: { pushState: (_state, _title, url) => log.pushed.push(String(url)) },
    matchMedia: () => ({ matches: true }),
    fetch: async () => ({ ok: true, status: 200, redirected: false, text: async () => "<html></html>" }),
    DOMParser: class {
      parseFromString() { return { getElementById: () => ({ children: [] }) }; }
    },
    window: {
      tabler: { Collapse: class {} },
      addEventListener: on("window"),
      initializeAdminSelects() {},
      initializeAdminListRecords() {}
    }
  });
  listeners.document.DOMContentLoaded[0]();

  const emit = (scope, type, event = {}) => {
    const sent = { defaultPrevented: false, preventDefault() { this.defaultPrevented = true; }, ...event };
    (listeners[scope][type] || []).forEach(listener => listener(sent));
    return sent;
  };
  const filter = ({ paginate = false } = {}) => emit("root", "admin:filter", {
    detail: { path: "/admins/offers?status=active" },
    target: { closest: selector => (paginate && selector === ".pagination" ? {} : null) }
  });
  return { log, emit, filter, document, location };
}

test("a slow response waits through the whole dialog, then applies once", async () => {
  const { log, emit, filter, document } = page();
  const modal = {};
  filter({ paginate: true });
  // The dialog is still fading in: Bootstrap has not added .show yet.
  emit("root", "show.bs.modal", { target: modal });
  await settle();
  assert.equal(log.replaced, 0);
  assert.deepEqual(log.pushed, []);

  // Cancel returns focus to the row's button before the list is replaced.
  document.activeElement = { matches: () => true, dataset: {}, form: { id: "status_marketing_offer_1" } };
  emit("root", "hidden.bs.modal", { target: modal });
  await settle();
  assert.equal(log.replaced, 1);
  assert.deepEqual(log.pushed, ["https://admin.test/admins/offers?status=active"]);
  assert.equal(log.scrolled, 0);
  assert.deepEqual(log.focused, ["replacement"]);
});

test("a confirmed row action drops the waiting response", async () => {
  const { log, emit, filter } = page();
  const modal = {};
  filter();
  emit("root", "show.bs.modal", { target: modal });
  await settle();
  emit("window", "submit", { target: { matches: () => false } });
  emit("root", "hidden.bs.modal", { target: modal });
  await settle();
  assert.equal(log.replaced, 0);
  assert.deepEqual(log.pushed, []);
});

test("a cancelled submit or a prevented dialog does not hold back the list", async () => {
  const { log, emit, filter } = page();
  filter();
  emit("root", "show.bs.modal", { target: {}, defaultPrevented: true });
  emit("window", "submit", { target: { matches: () => false }, defaultPrevented: true });
  await settle();
  assert.equal(log.replaced, 1);
});

test("history moving under a dialog reloads the whole page", () => {
  const { log, emit, location } = page();
  emit("root", "show.bs.modal", { target: {} });
  emit("window", "popstate");
  assert.deepEqual(log.reloaded, [location.href]);
  assert.equal(log.replaced, 0);
});

test("a later listener vetoing a dialog never strands the next filter", async () => {
  const { log, emit, filter } = page();
  filter();
  emit("root", "show.bs.modal", { target: {} }).preventDefault();
  await settle();
  assert.equal(log.replaced, 1);
});
