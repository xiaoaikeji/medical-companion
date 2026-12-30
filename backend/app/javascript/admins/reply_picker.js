document.addEventListener("DOMContentLoaded", () => {
  document.querySelectorAll("[data-reply-picker]").forEach(picker => {
    const form = picker.closest("form");
    const mode = form.querySelector("#scan-mode");
    const select = picker.querySelector("[data-reply-choice]");
    // The host page may place these actions in its header, outside the form.
    const create = document.querySelector("[data-reply-new]");
    const edit = document.querySelector("[data-reply-edit]");
    const hint = picker.querySelector("[data-reply-edit-hint]");
    const revision = form.querySelector("[data-reply-revision]");
    let popup, savedReplyId = picker.dataset.savedReplyId || "";
    const changedReply = () => picker.dataset.codeId && select.value && select.value !== savedReplyId;

    window.initializeAdminSelects(form);
    function updatePicker() {
      const active = mode.value === "reply" || mode.value === "both";
      picker.classList.toggle("d-none", !active);
      picker.disabled = !active;
      if (select.tomselect) {
        if (active) select.tomselect.enable();
        else select.tomselect.disable();
      } else {
        select.disabled = !active;
      }
      for (const button of [create, edit]) button.classList.toggle("d-none", !active);
      create.disabled = !active;
      edit.disabled = !active || !select.value;
      hint.classList.toggle("d-none", !active || !changedReply());
    }

    mode.addEventListener("change", updatePicker);
    select.addEventListener("change", updatePicker);
    updatePicker();
    if (picker.dataset.previewEditor) {
      for (const button of [create, edit]) {
        button.onclick = () => document.getElementById(picker.dataset.previewEditor)?.focus();
      }
      return;
    }
    create.onclick = () => {
      popup = window.open(picker.dataset.new, "peizhen-reply-" + picker.dataset.appId, "width=1100,height=850");
    };
    edit.onclick = () => {
      if (changedReply()) return;
      const url = picker.dataset.editBase + "/" + encodeURIComponent(select.value) + "/edit?inline=1" +
        (picker.dataset.codeId ? "&qrcode_id=" + picker.dataset.codeId : "");
      popup = window.open(url, "peizhen-reply-" + picker.dataset.appId, "width=1100,height=850");
    };
    window.addEventListener("message", event => {
      if (event.origin !== location.origin || event.source !== popup || event.data.type !== "starter.reply.saved" || String(event.data.appId) !== picker.dataset.appId) return;
      const row = event.data;
      if (String(row.qrcode_id) === picker.dataset.codeId) savedReplyId = row.id;
      if (select.tomselect) {
        select.tomselect.addOption({ value: row.id, text: row.name });
        select.tomselect.updateOption(row.id, { value: row.id, text: row.name });
        select.tomselect.setValue(row.id);
      } else {
        select.add(new Option(row.name, row.id));
        select.value = row.id;
      }
      revision.value = row.revision;
      updatePicker();
    });
  });
});
