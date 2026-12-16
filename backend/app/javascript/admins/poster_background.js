const posterDropzone = document.querySelector("[data-poster-background]");
if (posterDropzone) {
  const input = posterDropzone.querySelector(".dropzone-input");

  posterDropzone.addEventListener("rejected.bs.dropzone", (event) => {
    const { bsTextInvalidType, bsTextTooLarge } = posterDropzone.dataset;
    input.setCustomValidity(event.reason === "size" ? bsTextTooLarge : bsTextInvalidType);
    input.setAttribute("aria-invalid", "true");
  });

  function clearError() {
    input.setCustomValidity("");
    input.removeAttribute("aria-invalid");
    input.removeAttribute("aria-describedby");
    posterDropzone.querySelector(".dropzone-area").classList.remove("border-danger");
    document.getElementById("background-error")?.remove();
  }

  posterDropzone.addEventListener("added.bs.dropzone", clearError);
  posterDropzone.addEventListener("removed.bs.dropzone", clearError);

  window.addEventListener("pageshow", () => {
    setTimeout(() => {
      const dropzone = window.tabler.Dropzone.getOrCreateInstance(posterDropzone);
      const [file] = input.files;
      const [listed] = dropzone.getFiles();
      if (file === listed) return;
      if (file) dropzone.addFiles([file]);
      else dropzone.clear();
    }, 0);
  });
}
