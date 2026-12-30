// Full destination data is fetched only on demand and discarded on close/navigation.
(() => {
  const dialog = document.querySelector("#withdrawal-handling");
  if (!dialog) return;
  const form = dialog.querySelector("form");
  // Escape dismisses an open field hint before cancelling the transfer draft.
  dialog.addEventListener("keydown", event => {
    if (event.key !== "Escape" || event.isComposing || form.querySelector(".ts-wrapper.dropdown-active")) return;
    const hints = form.querySelectorAll("[data-bs-toggle='tooltip'][aria-describedby]");
    if (!hints.length) return;
    event.stopImmediatePropagation();
    hints.forEach(button => window.tabler.Tooltip.getInstance(button)?.hide());
  }, true);
  // Refresh and history navigation return to the original filtered list.
  // Never restore a handled form, account or proof from the back/forward cache.
  const list = form.querySelector("[data-return-url]").dataset.returnUrl;
  window.history.replaceState(window.history.state, "", list);
  window.addEventListener("pageshow", event => {
    if (event.persisted) window.location.replace(list);
  });
  const select = form.querySelector("select");
  const verify = form.querySelector("[data-verify-account]");
  if (!verify) return;
  const stamp = form.querySelector("#transfer_review_stamp");
  const output = form.querySelector("[data-account-output]");
  const labels = { account: "收款账号", name: "收款人姓名", bank: "开户行" };
  let request;
  function clearAccount() {
    request?.abort();
    output.replaceChildren();
    stamp.value = "";
    form.querySelectorAll("[data-sensitive]").forEach(field => { field.value = ""; });
    verify.disabled = false;
  }
  function choose() {
    form.querySelectorAll("[data-outcome]").forEach(group => {
      group.hidden = group.disabled = group.dataset.outcome !== select.value;
    });
    form.querySelectorAll('input[type="checkbox"]').forEach(box => { box.checked = false; });
  }
  select.addEventListener("change", choose);
  choose();
  verify.addEventListener("click", async () => {
    const current = request = new AbortController();
    verify.disabled = true;
    try {
      const response = await fetch(verify.dataset.verifyAccount, {
        method: "POST", cache: "no-store", signal: current.signal,
        headers: { "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content || "", Accept: "application/json" },
        body: new URLSearchParams({ ticket: form.querySelector("#transfer_review_ticket").value })
      });
      if (!response.ok) throw new Error();
      const { account, stamp: receipt } = await response.json();
      if (current.signal.aborted || !dialog.classList.contains("show")) return;
      stamp.value = receipt;
      output.replaceChildren(...Object.entries(account).map(([key, value]) => {
        const line = document.createElement("div");
        line.textContent = labels[key] + " · " + value;
        return line;
      }));
    } catch {
      if (!current.signal.aborted) {
        clearAccount();
        output.textContent = "无法核验，请刷新后检查申请状态和当前权限。";
      }
    }
  });
  dialog.addEventListener("hide.bs.modal", clearAccount);
  window.addEventListener("pagehide", clearAccount);
})();
