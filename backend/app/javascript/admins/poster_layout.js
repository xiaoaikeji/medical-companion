// 原图坐标用于画布、拖拽和导出；与扫码目标、微信请求分离。
window.StarterPosterLayout = {
  box(canvas, values) {
    const [x, y, size] = values.map(Number);
    if (![x, y, size].every(Number.isInteger) || x < 0 || y < 0 || size <= 0 || x + size > canvas.width || y + size > canvas.height) {
      throw new Error("请把二维码完整放在底图内，位置和边长使用整数像素。");
    }
    return { x, y, size };
  },
  draw(canvas, background, code, box) {
    const ctx = canvas.getContext("2d");
    ctx.clearRect(0, 0, canvas.width, canvas.height);
    ctx.drawImage(background, 0, 0, canvas.width, canvas.height);
    if (code && box) {
      ctx.fillStyle = "white";
      ctx.fillRect(box.x, box.y, box.size, box.size);
      ctx.drawImage(code, box.x, box.y, box.size, box.size);
    }
  },
  placeMarker(canvas, marker, box, hasCode) {
    marker.hidden = false;
    Object.assign(marker.style, { left: `${box.x / canvas.width * 100}%`, top: `${box.y / canvas.height * 100}%`, width: `${box.size / canvas.width * 100}%`, height: `${box.size / canvas.height * 100}%` });
    marker.classList.toggle("bg-transparent", hasCode);
    marker.querySelector("[data-poster-placeholder]").hidden = hasCode;
  },
  bindMarker(canvas, marker, fields, canPreview, render) {
    let drag;
    const point = (event) => {
      const rect = canvas.getBoundingClientRect();
      return { x: (event.clientX - rect.left) * canvas.width / rect.width, y: (event.clientY - rect.top) * canvas.height / rect.height };
    };
    marker.addEventListener("pointerdown", (event) => {
      if (!canPreview()) return;
      const box = this.box(canvas, fields.map((input) => input.value));
      drag = { point: point(event), box, resize: event.target.classList.contains("poster-code-handle") };
      marker.setPointerCapture(event.pointerId);
      event.preventDefault();
    });
    marker.addEventListener("pointermove", (event) => {
      if (!drag) return;
      const next = point(event), { point: start, box, resize } = drag;
      const clamp = (n, max) => Math.round(Math.min(max, Math.max(0, n)));
      if (resize) {
        fields[2].value = Math.max(1, clamp(box.size + Math.max(next.x - start.x, next.y - start.y), Math.min(canvas.width - box.x, canvas.height - box.y)));
      } else {
        fields[0].value = clamp(box.x + next.x - start.x, canvas.width - box.size);
        fields[1].value = clamp(box.y + next.y - start.y, canvas.height - box.size);
      }
      render();
    });
    ["pointerup", "pointercancel", "lostpointercapture"].forEach((type) => marker.addEventListener(type, () => { drag = null; }));
    return () => { drag = null; };
  },
  image(src) {
    return new Promise((resolve, reject) => {
      const image = new Image();
      image.onload = () => resolve(image);
      image.onerror = () => reject(new Error("图片加载失败，请重试。"));
      image.src = src;
    });
  }
};
