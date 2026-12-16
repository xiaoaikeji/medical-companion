(() => {
  document.querySelectorAll("[data-single-image-field]").forEach((field) => {
    if (field.dataset.singleImageBound) return;
    field.dataset.singleImageBound = "true";

    const file = field.querySelector("input[type=file]");
    const preview = field.querySelector("[data-image-preview]");
    const saved = field.querySelector("[data-image-saved]");
    const selected = field.querySelector("[data-image-selected]");
    const thumbnail = selected?.querySelector("img");
    const button = field.querySelector("[data-image-remove]");
    const removal = field.querySelector("[data-image-remove-value]");
    const empty = field.querySelector("[data-image-empty]");
    const avatarError = field.querySelector("[data-avatar-error]");
    const pickerLabel = field.querySelector("[data-image-picker-label]");
    const trigger = field.querySelector("[data-image-trigger]");
    if (!file || !preview || !selected || !thumbnail || !button) return;

    const clearLabel = button.dataset.imageClearLabel;
    let previewUrl;

    function clearServerError() {
      trigger?.classList.remove("border-danger");
      field.querySelector("#image-error")?.remove();
      file.removeAttribute("aria-invalid");
      file.removeAttribute("aria-describedby");
    }

    function render() {
      const hasFile = file.files.length > 0;
      const removing = !hasFile && removal?.value === "1";
      const hasSaved = Boolean(saved);

      selected.classList.toggle("d-none", !previewUrl);
      saved?.classList.toggle("d-none", Boolean(previewUrl));

      const showPreview = Boolean(previewUrl || (hasSaved && !(empty && removing)));
      preview.classList.toggle("d-none", !showPreview);
      empty?.classList.toggle("d-none", showPreview);
      preview.classList.toggle("opacity-50", removing && !empty);

      if (pickerLabel) {
        const hasVisibleImage = Boolean(previewUrl || (hasSaved && !removing));
        pickerLabel.textContent = hasVisibleImage
          ? (pickerLabel.dataset.replaceLabel || "更换图片")
          : (pickerLabel.dataset.chooseLabel || "选择图片");
      }

      button.classList.toggle("d-none", !removal && !hasFile);
      const undoMode = removing || (hasFile && (Boolean(clearLabel) || hasSaved));
      button.classList.toggle(empty ? "btn-danger" : "btn-outline-danger", !undoMode);
      button.querySelector("[data-image-trash]")?.classList.toggle("d-none", undoMode);
      button.querySelector("[data-image-undo]")?.classList.toggle("d-none", !undoMode);

      const actionLabel = hasFile
        ? (clearLabel || (hasSaved ? "撤销更换" : "清除选择"))
        : (removing ? "撤销移除" : "移除");
      const labelTarget = button.querySelector("[data-image-action-label]");
      if (labelTarget) labelTarget.textContent = actionLabel;
    }

    function clearPreview() {
      if (previewUrl) URL.revokeObjectURL(previewUrl);
      previewUrl = undefined;
      thumbnail.removeAttribute("src");
    }

    function syncFile(clearError = false) {
      clearPreview();
      if (avatarError) avatarError.textContent = "";
      if (clearError) clearServerError();

      const image = file.files[0];
      if (image) {
        if (empty && !["image/jpeg", "image/png", "image/webp"].includes(image.type)) {
          file.value = "";
          if (avatarError) avatarError.textContent = "请选择 JPG、PNG 或 WebP 图片。";
          trigger?.classList.add("border-danger");
        } else if (image.type.startsWith("image/")) {
          if (removal) removal.value = "0";
          previewUrl = URL.createObjectURL(image);
          thumbnail.src = previewUrl;
        }
      }
      render();
    }

    file.addEventListener("change", () => syncFile(true));
    window.addEventListener("pageshow", () => {
      if (file.files.length) syncFile(false);
      else render();
    });

    button.addEventListener("click", () => {
      if (file.files.length) {
        file.value = "";
        clearPreview();
        if (avatarError) avatarError.textContent = "";
        clearServerError();
      } else if (removal) {
        removal.value = removal.value === "1" ? "0" : "1";
      }
      render();
      if (empty && button.classList.contains("d-none")) file.focus();
    });

    thumbnail.addEventListener("error", () => {
      if (!previewUrl) return;
      if (avatarError) {
        file.value = "";
        avatarError.textContent = "无法读取图片，请重新选择。";
        trigger?.classList.add("border-danger");
      }
      clearPreview();
      render();
    });

    render();
  });
})();
