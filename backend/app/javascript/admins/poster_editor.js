document.addEventListener("DOMContentLoaded", async () => {
  const form = document.querySelector("#poster-editor");
  if (!form) return;
  const layout = window.StarterPosterLayout;
  const canvas = form.querySelector("[data-poster-canvas]");
  const marker = form.querySelector("[data-poster-box]");
  const status = form.querySelector("[data-poster-status]");
  const positionError = form.querySelector("[data-poster-position-error]");
  const preview = form.querySelector("[data-poster-preview]");
  const previewLabel = preview.querySelector("[data-poster-preview-label]") || preview;
  const download = form.querySelector("[data-poster-download]");
  const fields = ["qr_x", "qr_y", "qr_size"].map((name) => form.elements[`poster[${name}]`]);
  const field = (name) => form.elements[`poster[${name}]`];
  const kind = field("target_kind"), app = field("app_id"), channel = field("official_account_qrcode_id");
  const backgroundInput = field("background");
  const appOptions = Array.from(app.options).map((option) => option.cloneNode(true));
  const codeOptions = Array.from(channel.options).map((option) => option.cloneNode(true));
  let background, code, generation = 0;
  const needsSave = () => backgroundInput.files.length > 0;
  const canPreview = () => Boolean(background) && !needsSave();
  const message = (text, failed = false) => {
    status.textContent = text;
    status.classList.toggle("text-danger", failed);
    status.classList.toggle("text-secondary", !failed);
  };
  function replaceOptions(select, options) {
    const value = select.value;
    select.tomselect?.destroy();
    select.replaceChildren(...options.map((option) => option.cloneNode(true)));
    select.value = options.some((option) => option.value === value) ? value : "";
    window.initializeAdminSelects(form);
  }
  function invalidatePreview(text) {
    generation += 1;
    code = null;
    stopDrag();
    preview.disabled = !canPreview();
    previewLabel.textContent = "预览海报";
    message(needsSave() ? "已选择新底图，请先保存，完成图片方向校正后再预览。" : text);
    render();
  }
  function targetsChanged(source, text = "扫码目标已更新，请预览海报。") {
    if (source === kind) replaceOptions(app, appOptions.filter((option) => !option.value || option.dataset.appType === kind.value));
    if (source === kind || source === app) replaceOptions(channel, codeOptions.filter((option) => !option.value || option.dataset.appId === app.value));
    form.querySelectorAll("[data-target-kind]").forEach((area) => { area.hidden = area.dataset.targetKind !== kind.value; });
    invalidatePreview(text);
  }
  function render() {
    canvas.hidden = !canPreview();
    download.disabled = true;
    marker.hidden = true;
    positionError.hidden = true;
    status.hidden = false;
    if (canvas.hidden) return;
    let box;
    try {
      box = layout.box(canvas, fields.map((input) => input.value));
    } catch (error) {
      layout.draw(canvas, background, null, null);
      status.hidden = true;
      positionError.textContent = error.message;
      positionError.hidden = false;
      return;
    }
    layout.draw(canvas, background, code, box);
    layout.placeMarker(canvas, marker, box, Boolean(code));
    download.disabled = !code;
  }
  form.querySelectorAll("[data-code-input]").forEach((input) => input.addEventListener(input.tagName === "SELECT" ? "change" : "input", () => targetsChanged(input)));
  fields.forEach((input) => input.addEventListener("input", render));
  const dropzone = backgroundInput.closest("[data-poster-background]");
  ["added", "removed"].forEach((action) => {
    dropzone.addEventListener(`${action}.bs.dropzone`, () => {
      queueMicrotask(() => invalidatePreview("请预览海报。"));
    });
  });
  const stopDrag = layout.bindMarker(canvas, marker, fields, canPreview, render);
  preview.addEventListener("click", async () => {
    if (!canPreview()) return;
    render();
    if (!positionError.hidden) return;
    const current = ++generation;
    preview.disabled = true;
    message("正在获取扫码图片…");
    try {
      const target = Object.fromEntries(["target_kind", "app_id", "official_account_qrcode_id", "page_path", "page_query"].map((name) => [name, field(name).value]));
      const response = await fetch(form.dataset.codeUrl, { method: "POST", headers: { "Content-Type": "application/json", "Accept": "application/json", "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content || "" }, body: JSON.stringify({ target }) })
        .catch(() => { throw new Error("网络连接失败。"); });
      const data = await response.json()
        .catch(() => { throw new Error("未收到有效响应。"); });
      if (!response.ok) {
        const error = new Error(data.error || "取码失败，请重试。");
        error.code = data.code;
        throw error;
      }
      const image = await layout.image(data.image);
      if (generation !== current) return;
      code = image;
      render();
      message("预览已就绪，可下载原图 PNG。位置和目标修改后请保存。");
      previewLabel.textContent = "重新预览";
    } catch (error) {
      if (generation !== current) return;
      code = null; render();
      if (window.handleStarterDemoResponse?.(error)) message("");
      else message(error.code === "demo_submission_blocked" ? error.message : `${error.message} 已保留填写内容，可重试。`, true);
      previewLabel.textContent = "重试预览";
    } finally {
      if (generation === current) preview.disabled = !canPreview();
    }
  });
  download.addEventListener("click", () => {
    if (!canPreview() || !code || download.disabled) return;
    const current = generation;
    render();
    if (download.disabled) return;
    canvas.toBlob((blob) => {
      if (generation !== current || !canPreview()) return;
      if (!blob) { message("PNG 生成失败，请重试。", true); return; }
      const url = URL.createObjectURL(blob), link = document.createElement("a");
      link.href = url;
      link.download = `${field("name").value || "海报"}.png`;
      link.click();
      setTimeout(() => URL.revokeObjectURL(url), 1000);
    }, "image/png");
  });
  targetsChanged(kind, kind.value ? "请预览海报。" : "选择扫码目标后预览。");
  try {
    background = await layout.image(form.dataset.background);
    canvas.width = background.naturalWidth;
    canvas.height = background.naturalHeight;
    preview.disabled = !canPreview();
    render();
  } catch (error) { message(error.message, true); }
});
