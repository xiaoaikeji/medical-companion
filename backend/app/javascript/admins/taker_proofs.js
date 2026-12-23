// Request the original only while its preview is open. Reopening must reauthorize.
document.querySelectorAll("[data-proof-source]").forEach((modal) => {
  const image = modal.querySelector("img");
  const status = modal.querySelector("[role=status]");
  const clear = () => image.removeAttribute("src");
  modal.addEventListener("show.bs.modal", () => {
    status.textContent = "正在读取图片…";
    image.src = modal.dataset.proofSource;
  });
  image.addEventListener("load", () => { status.textContent = ""; });
  image.addEventListener("error", () => { status.textContent = "无法查看图片，请核对权限和材料。"; });
  modal.addEventListener("hidden.bs.modal", clear);
  window.addEventListener("pagehide", clear);
});

const upload = document.querySelector("[data-proof-upload]");
if (upload) {
  const clear = document.querySelector("[data-clear-proofs]");
  const dropzone = () => window.tabler.Dropzone.getOrCreateInstance(upload);
  const count = document.querySelector("[data-proof-count]");
  function sync() {
    const size = dropzone().getFiles().length;
    count.textContent = `${size} / ${upload.dataset.bsMaxFiles}`;
    clear.classList.toggle("d-none", !size);
  }
  clear.addEventListener("click", () => {
    dropzone().clear();
    sync();
  });
  for (const event of ["added", "removed", "cleared"]) {
    upload.addEventListener(`${event}.bs.dropzone`, () => queueMicrotask(sync));
  }
}
