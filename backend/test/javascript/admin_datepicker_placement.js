// Run by test/lib/admin_datepicker_placement_test.rb, or directly with node.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const source = fs.readFileSync(path.join(__dirname, "../../app/javascript/admins/datepicker.js"), "utf8");

function page({ viewport = 900, screen = 1200, height = 280, admin = true, left = 100, width = 320, dialog = false,
  list = false, label = null } = {}) {
  const handlers = {}, windowListeners = [], frames = [], observers = [], calls = [];
  const listen = list => (type, handler, options = {}) => list.push({ type, handler, signal: options.signal });
  const styles = {};
  const popup = {
    dataset: {}, scrollTop: 0, listeners: [],
    style: {
      set maxHeight(value) { styles["max-height"] = value; },
      set overflowY(value) { styles["overflow-y"] = value; },
      set top(value) { styles.top = value; },
      set left(value) { styles.left = value; },
      set width(value) { styles.width = value; },
      set minWidth(value) { styles["min-width"] = value; },
      removeProperty(name) { delete styles[name]; },
      setProperty(name, value) { styles[name] = value; }
    },
    getBoundingClientRect: () => ({ height: styles["max-height"] ? Math.min(height, parseFloat(styles["max-height"])) : height }),
    contains: node => node === popup
  };
  popup.addEventListener = listen(popup.listeners);

  const anchor = { top: 0, bottom: 40 };
  let expanded = "false";
  // Label geometry is relative to the input: beside it unless overridden.
  const prefix = label && {
    visibility: "visible",
    box: { width: 74, height: 40, offset: 0, overlap: 1, ...label },
    getBoundingClientRect() {
      const { width: wide, height: tall, offset, overlap } = this.box;
      const start = left - wide + overlap;
      return { left: start, right: start + wide, width: wide, height: tall,
        top: anchor.top + offset, bottom: anchor.top + offset + tall };
    }
  };
  const filter = { querySelector: selector => (selector === ".input-group > label" ? prefix : null) };
  const input = {
    matches: () => admin, closest: selector => (list && selector === ".list-date" ? filter : null),
    setAttribute: (name, value) => { if (name === "aria-expanded") expanded = value; },
    focus: () => calls.push("focus"),
    getBoundingClientRect: () => ({ ...anchor, left, width, right: left + width })
  };
  const window = {
    scrollX: 0,
    scrollY: 100,
    addEventListener: listen(windowListeners),
    requestAnimationFrame: callback => frames.push(callback),
    cancelAnimationFrame: () => { frames.length = 0; },
    tabler: { Datepicker: { getInstance: () => ({ hide: () => { calls.push("hide"); emit("hidden.bs.datepicker"); }, calendar: { context: { mainElement: popup } } }) } }
  };
  class Node {}
  Object.setPrototypeOf(popup, Node.prototype);
  vm.runInNewContext(source, {
    window, Node, AbortController,
    getComputedStyle: element => ({ visibility: element.visibility }),
    document: {
      documentElement: { clientHeight: viewport, clientWidth: screen },
      querySelector: () => (admin && expanded === "true" ? input : null),
      addEventListener: (type, handler) => (handlers[type] ||= []).push(handler)
    },
    ResizeObserver: class {
      constructor(callback) { this.callback = callback; observers.push(this); }
      observe(node) { this.live = true; (this.nodes ||= []).push(node); }
      disconnect() { this.live = false; }
    }
  });

  function emit(type) { return (handlers[type] || []).forEach(handler => handler({ target: input })); }
  const live = () => windowListeners.filter(item => !item.signal?.aborted);
  const flush = () => frames.splice(0).forEach(callback => callback());
  const move = top => { anchor.top = top; anchor.bottom = top + 40; };
  return {
    styles, popup, input, prefix, observers, calls, live, flush, move,
    get expanded() { return expanded; },
    key(key, inside = dialog) {
      const event = { key, stopped: false, prevented: false,
        target: { closest: () => (inside ? {} : null), matches: () => false },
        preventDefault() { this.prevented = true; }, stopPropagation() { this.stopped = true; } };
      (handlers.keydown || []).forEach(handler => handler(event));
      return event;
    },
    open(top) { move(top); emit("shown.bs.datepicker"); },
    close: () => emit("hidden.bs.datepicker"),
    fire(type, target) { live().filter(item => item.type === type).forEach(item => item.handler({ type, target })); flush(); }
  };
}

const px = value => parseFloat(value);

// Room below wins, even past the middle of the screen.
let view = page();
view.open(500);
assert.equal(view.popup.dataset.vcPosition, "bottom");
assert.equal(px(view.styles.top), 540 + 100);
assert.equal(view.styles["max-height"], undefined);

// No room below: open above, clear of the field.
view = page();
view.open(700);
assert.equal(view.popup.dataset.vcPosition, "top");
assert.equal(px(view.styles.top), 700 - 280 - 4 + 100);
assert.equal(view.styles["max-height"], undefined);

// A field at the top edge must never push the calendar off screen.
view = page({ viewport: 640 });
view.open(0);
assert.equal(view.popup.dataset.vcPosition, "bottom");

// Neither side fits: keep the larger one and scroll inside it.
view = page({ viewport: 400 });
view.open(220);
assert.equal(view.popup.dataset.vcPosition, "top");
assert.equal(view.styles["max-height"], "216px");
assert.equal(view.styles["overflow-y"], "auto");
assert.equal(px(view.styles.top), 220 - 216 - 4 + 100);

// Page or modal scrolling is followed; scrolling inside the calendar is not.
view = page();
view.open(700);
view.move(100);
view.fire("scroll", view.popup);
assert.equal(view.popup.dataset.vcPosition, "top");
view.fire("scroll", {});
assert.equal(view.popup.dataset.vcPosition, "bottom");
assert.equal(px(view.styles.top), 140 + 100);
view.move(700);
view.fire("resize");
assert.equal(view.popup.dataset.vcPosition, "top");

// Closing removes listeners, observers and temporary sizing.
view = page({ viewport: 400 });
view.open(220);
view.close();
assert.equal(view.live().length, 0);
assert.equal(view.observers.every(item => !item.live), true);
assert.equal(view.styles["max-height"], undefined);
assert.equal(view.styles["overflow-y"], undefined);

// Reopening does not stack listeners.
view = page();
view.open(100);
const count = view.live().length;
view.open(100);
assert.equal(view.live().length, count);

// Other inputs keep Tabler's own placement.
view = page({ admin: false });
view.open(500);
assert.equal(view.styles.top, undefined);
assert.equal(view.live().length, 0);

// As wide as the input, within 280-420px.
for (const [input, expected] of [[180, 280], [320, 320], [420, 420], [700, 420]]) {
  view = page({ width: input });
  view.open(100);
  assert.equal(view.styles.width, expected + "px", `input ${input}`);
  assert.equal(view.styles["min-width"], expected + "px");
  assert.equal(px(view.styles.left), 100);
}

// Near the right edge it stays on screen; a tiny screen caps the width.
view = page({ screen: 390, left: 250, width: 132 });
view.open(100);
assert.equal(px(view.styles.left), 390 - 8 - 280);
view = page({ screen: 280, left: 30, width: 200 });
view.open(100);
assert.equal(view.styles.width, "264px");
assert.equal(px(view.styles.left), 8);

// The input is observed too: tabs and dialogs resize it without a window resize.
view = page();
view.open(100);
assert(view.observers.some(item => item.nodes.includes(view.input)));
view.close();
assert.equal(view.styles.width, undefined);
assert.equal(view.styles["min-width"], undefined);

// The first Escape closes only the calendar and returns focus to its input.
view = page({ dialog: true });
view.open(100);
let event = view.key("Escape");
assert(event.stopped && event.prevented);
assert.deepEqual(view.calls, ["hide", "focus"]);
assert.equal(view.expanded, "false");
// With the calendar closed the dialog receives Escape as usual.
event = view.key("Escape");
assert(!event.stopped && !event.prevented);
assert.deepEqual(view.calls, ["hide", "focus"]);

// Outside a dialog Tabler still receives the key; other keys are untouched.
view = page();
view.open(100);
event = view.key("Enter");
assert(!event.stopped && !event.prevented && view.calls.length === 0);
event = view.key("Escape");
assert(!event.stopped && event.prevented);
assert.deepEqual(view.calls, ["hide", "focus"]);

// A list range filter spans its label and input while they share a row.
const range = options => page({ list: true, label: {}, left: 554, width: 211, screen: 1440, ...options });
const span = expectedLeft => expectedWidth => {
  assert.equal(px(view.styles.left), expectedLeft);
  assert.equal(view.styles.width, expectedWidth + "px");
};
view = range();
view.open(100);
span(481)(284);
assert.equal(px(view.styles.top), 140 + 100, "vertical placement still follows the input");
view = range({ screen: 390, left: 111, width: 243 });
view.open(100);
span(38)(316);

// Stacked, hidden or absent labels keep the input as the anchor.
for (const [name, label] of Object.entries({
  stacked: { offset: -28, height: 24 },
  "stacked full width": { offset: -28, height: 24, width: 211, overlap: 211 },
  "display none": { width: 0, height: 0 },
  "visually hidden": { width: 1, height: 1 },
  absent: null
})) {
  view = range({ label });
  view.open(100);
  assert.equal(px(view.styles.left), 554, name);
  assert.equal(view.styles.width, "280px", name);
}
view = range();
view.prefix.visibility = "hidden";
view.open(100);
span(554)(280);

// Only list range filters count a label; other date inputs never do.
view = range({ list: false });
view.open(100);
span(554)(280);

// Reflow while open follows the label, without stacking listeners.
view = range();
view.open(100);
assert(view.observers.some(item => item.live && item.nodes.includes(view.prefix)));
const listeners = view.live().length;
view.prefix.box.offset = -44;
view.fire("resize");
span(554)(280);
view.prefix.box.offset = 0;
view.observers.find(item => item.live).callback();
view.flush();
span(481)(284);
assert.equal(view.live().length, listeners);
view.close();
assert.equal(view.observers.every(item => !item.live), true);
assert.equal(view.styles.width, undefined);

// The 420px limit and the 8px screen edges still apply to the combined control.
view = range({ width: 500 });
view.open(100);
span(481)(420);
view = range({ screen: 320, left: 90, width: 243 });
view.open(100);
span(8)(304);
view = range({ screen: 390, left: 300, width: 80 });
view.open(100);
span(390 - 8 - 280)(280);
view = range({ screen: 280, left: 90, width: 180 });
view.open(100);
span(8)(264);
