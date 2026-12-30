// Run by test/lib/admin_setting_drafts_test.rb, or directly with node.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const read = name => fs.readFileSync(path.join(__dirname, "../../app/javascript/admins", name), "utf8");
const listeners = () => {
  const handlers = {};
  return {
    addEventListener: (type, handler) => { (handlers[type] ||= []).push(handler); },
    emit: (type, event = {}) => (handlers[type] || []).forEach(handler => handler(event))
  };
};

// The unsaved-draft warning shared by every tabbed settings form.
function draftPage({ unsaved = "false", confirmForm = null } = {}) {
  const fields = [["name", "old"]];
  const form = { id: "main", dataset: { unsaved } };
  const window = listeners();
  const document = listeners();
  document.querySelector = selector => {
    if (selector === "form[data-unsaved]") return form;
    if (selector === `[data-admin-confirm-form="${confirmForm}"]`) return {};
    return null;
  };
  class File { constructor(name, size) { this.name = name; this.size = size; } }
  vm.runInNewContext(read("settings.js"), {
    window, document, File, URLSearchParams, setTimeout: callback => callback(),
    FormData: class { [Symbol.iterator]() { return fields.map(field => [...field])[Symbol.iterator](); } }
  });
  document.emit("DOMContentLoaded");
  return {
    form, window, document, fields, File,
    warns() {
      let warned = false;
      window.emit("beforeunload", { preventDefault: () => { warned = true; } });
      return warned;
    }
  };
}

let page = draftPage();
assert.equal(page.warns(), false, "an untouched form leaves silently");
page.fields[0][1] = "new";
assert.equal(page.warns(), true, "an edited form warns");
page.window.emit("submit", { target: page.form, defaultPrevented: true });
assert.equal(page.warns(), true, "a stopped submission keeps the warning");
page.window.emit("submit", { target: { id: "logout" }, defaultPrevented: false });
assert.equal(page.warns(), true, "another form still warns");
page.window.emit("submit", { target: page.form, defaultPrevented: false });
assert.equal(page.warns(), false, "saving does not warn");
page.window.emit("pageshow");
assert.equal(page.warns(), true, "a restored page warns again");

page = draftPage();
page.fields.push(["image", new page.File("photo.png", 10)]);
assert.equal(page.warns(), true, "a chosen file is a draft");

page = draftPage({ unsaved: "true" });
assert.equal(page.warns(), true, "a rejected save is still a draft");
page.document.emit("click", { target: { closest: () => ({}) } });
assert.equal(page.warns(), false, "the cancel link discards on purpose");

page = draftPage({ unsaved: "true", confirmForm: "clear-form" });
page.window.emit("submit", { target: { id: "clear-form" }, defaultPrevented: false });
assert.equal(page.warns(), false, "a confirmed clear operation does not warn twice");

// A segmented form reveals the rejected field.
function segmentedPage(errorField) {
  const shown = [];
  let focused = null;
  const control = pane => ({ closest: () => ({ id: pane }), focus() { focused = this; } });
  const fields = { "booking_settings[wait_minutes]": control("booking-limits") };
  const form = listeners();
  form.dataset = errorField ? { errorField } : {};
  form.querySelector = selector => {
    const target = selector.match(/data-bs-target="#([^"]+)"/);
    if (target) return target[1];
    return selector.endsWith(":checked") ? null : fields[selector.match(/name="([^"]+)"/)[1]];
  };
  const document = listeners();
  document.getElementById = () => form;
  vm.runInNewContext(read("setting_segments.js"), {
    document, setTimeout: () => {}, requestAnimationFrame: callback => callback(),
    window: { tabler: { Tab: { getOrCreateInstance: tab => ({ show: () => shown.push(tab) }) } } }
  });
  document.emit("DOMContentLoaded");
  return { form, shown, control, focused: () => focused, field: fields["booking_settings[wait_minutes]"] };
}

let segments = segmentedPage("booking_settings[wait_minutes]");
assert.deepEqual(segments.shown, ["booking-limits"]);
assert.equal(segments.focused(), segments.field);

segments = segmentedPage();
assert.deepEqual(segments.shown, []);
segments.form.emit("invalid", { target: segments.control("booking-records") });
segments.form.emit("invalid", { target: segments.control("booking-reminders") });
assert.deepEqual(segments.shown, ["booking-records"], "only the first invalid field decides the segment");
