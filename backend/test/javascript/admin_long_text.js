// Run by test/lib/admin_long_text_test.rb, or directly with node.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const source = fs.readFileSync(path.join(__dirname, "../../app/javascript/admins/long_text.js"), "utf8");

// A block whose text needs `lines` lines of 20px at its current width.
function block(lines, width = 300) {
  const classes = new Set(), attributes = { "aria-expanded": "false" }, handlers = {};
  const state = { lines, width };
  const body = {
    get clientWidth() { return state.width; },
    get scrollHeight() { return state.lines * 20; },
    get clientHeight() { return 20 * (classes.has("text-truncate-2") ? Math.min(2, state.lines) : state.lines); },
    classList: {
      add: name => classes.add(name),
      toggle: (name, on) => { on ? classes.add(name) : classes.delete(name); }
    }
  };
  const button = {
    hidden: true, textContent: "展开全文",
    getAttribute: name => attributes[name],
    setAttribute: (name, value) => { attributes[name] = value; },
    addEventListener: (type, handler) => { handlers[type] = handler; }
  };
  return {
    state, button,
    clamped: () => classes.has("text-truncate-2"),
    expanded: () => attributes["aria-expanded"],
    click: () => handlers.click(),
    querySelector: selector => selector === "button" ? button : body
  };
}

const short = block(2), long = block(5), hidden = block(5, 0);
const blocks = [short, long, hidden];
const listeners = {};
let resized;
vm.runInNewContext(source, {
  document: {
    addEventListener: (type, handler) => { listeners[type] = handler; },
    querySelectorAll: () => blocks
  },
  requestAnimationFrame: callback => callback(),
  ResizeObserver: class { constructor(callback) { resized = callback; } observe() {} },
  WeakMap
});
listeners.DOMContentLoaded();
const resize = item => resized([{ target: item, contentRect: { width: item.state.width } }]);
blocks.forEach(resize);

// Two lines need no control. Only real overflow is clamped.
assert.deepEqual([short.button.hidden, short.clamped()], [true, false]);
assert.deepEqual([long.button.hidden, long.clamped()], [false, true]);
assert.deepEqual([hidden.button.hidden, hidden.clamped()], [true, false]);

// Opening history reveals a block that could not be measured before.
hidden.state.width = 300;
listeners.toggle();
assert.deepEqual([hidden.button.hidden, hidden.clamped()], [false, true]);

long.click();
assert.deepEqual([long.expanded(), long.button.textContent, long.clamped()], ["true", "收起", false]);
// Expanded text stays open across a resize.
long.state.width = 280;
resize(long);
assert.deepEqual([long.button.hidden, long.clamped()], [false, false]);
long.click();
assert.deepEqual([long.expanded(), long.button.textContent, long.clamped()], ["false", "展开全文", true]);

// Wider screens drop the control, narrower ones bring it back.
Object.assign(long.state, { width: 900, lines: 1 });
resize(long);
assert.deepEqual([long.button.hidden, long.clamped()], [true, false]);
Object.assign(short.state, { width: 180, lines: 4 });
resize(short);
assert.deepEqual([short.button.hidden, short.clamped()], [false, true]);
