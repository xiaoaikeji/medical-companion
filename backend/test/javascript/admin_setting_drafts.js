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

// A rejected save leads straight to the reported field, otherwise to the alert.
function rejectedPage(errorField) {
  let focused = null;
  const control = () => ({ focus() { focused = this; } });
  const alert = control();
  const field = control();
  const form = {
    dataset: errorField ? { errorField } : {},
    hasAttribute: () => false,
    querySelector: selector => {
      if (selector === ".alert[role=alert]") return alert;
      if (!selector.startsWith('[name="booking_settings[wait_minutes]"]')) return null;
      return selector.endsWith(":checked") ? null : field;
    }
  };
  const document = listeners();
  document.querySelector = selector => selector === "form.settings-sheet" ? form : null;
  vm.runInNewContext(read("settings.js"), { document, window: listeners(), requestAnimationFrame: callback => callback() });
  document.emit("DOMContentLoaded");
  return { focused: () => focused, alert, field };
}

let rejected = rejectedPage("booking_settings[wait_minutes]");
assert.equal(rejected.focused(), rejected.field);

rejected = rejectedPage();
assert.equal(rejected.focused(), rejected.alert);
