const form = document.querySelector("form[data-wechat-pay-settings]");
if (form) {
  const version = form.elements.namedItem("wechat_pay[version]");
  const merchant = form.elements.namedItem("wechat_pay[merchant_id]");
  const notice = form.querySelector("[data-merchant-change]");
  const backup = form.querySelector("[data-remove-backup]");
  const backupInputs = [...form.querySelectorAll('[name^="wechat_pay[backup_verification_"]')];
  const configuredMerchant = form.dataset.configuredMerchant;
  const currentMerchant = () => merchant.value.trim() || configuredMerchant;
  const initialMerchant = currentMerchant();
  const originalForm = !configuredMerchant || initialMerchant === configuredMerchant;
  let lastMerchant = initialMerchant;

  const credentials = [...form.querySelectorAll("[data-merchant-credential]")].map((group) => {
    const input = group.querySelector("input, textarea");
    const label = group.querySelector("label");
    const status = group.querySelector("[data-credential-status]");
    const source = group.querySelector("[data-configuration-source]");
    return { input, label, status, source, writeOnly: input.hasAttribute("data-write-only"), warning: group.querySelector("[data-credential-warning]"),
      configured: group.dataset.credentialConfigured === "true", placeholder: input.placeholder,
      requirement: group.dataset.credentialRequirement };
  });
  const changingMerchant = () => Boolean(configuredMerchant) && currentMerchant() !== configuredMerchant;
  const savedBackup = backupInputs.some((input) => input.closest("[data-merchant-credential]").dataset.credentialConfigured === "true");
  const showBackup = () => {
    const saved = !changingMerchant() && savedBackup;
    const removing = backup.querySelector("input[type=checkbox]").checked;
    backup.hidden = !saved && !backupInputs.some((input) => input.value.trim()) && !removing;
    backup.querySelectorAll("input").forEach(input => { input.disabled = backup.hidden; });
  };
  const showFields = () => {
    const changing = changingMerchant();
    notice.hidden = !changing;
    notice.querySelectorAll("[data-merchant-version]").forEach((text) => {
      text.hidden = text.dataset.merchantVersion !== version.value;
    });
    form.querySelectorAll("[data-payment-version]").forEach((fieldset) => {
      const active = fieldset.dataset.paymentVersion === version.value && !(changing && fieldset.hasAttribute("data-original-merchant"));
      fieldset.hidden = !active;
      fieldset.disabled = !active;
    });
    credentials.forEach(({ input, label, status, source, writeOnly, warning, configured, placeholder, requirement }) => {
      const required = requirement === "always" || (changing && requirement === "new-merchant");
      label.classList.toggle("required", required);
      input.required = required;
      if (writeOnly) {
        const effective = configured && !changing;
        status.textContent = effective ? "已配置" : "未配置";
        status.classList.toggle("bg-success-lt", effective);
        status.classList.toggle("bg-secondary-lt", !effective);
        if (warning) warning.hidden = changing;
      } else if (source) source.hidden = changing || !originalForm;
      const originalPlaceholder = originalForm || required ? placeholder : "留空保留原商户配置";
      input.placeholder = changing ? "" : originalPlaceholder;
    });
    showBackup();
  };
  const changeMerchant = () => {
    const owner = currentMerchant();
    if (lastMerchant && owner !== lastMerchant) {
      credentials.forEach(({ input, writeOnly }) => {
        input.value = !writeOnly && owner === configuredMerchant && originalForm ? input.defaultValue : "";
      });
      form.querySelectorAll("input[type=checkbox]").forEach((input) => { input.checked = false; });
    }
    lastMerchant = owner;
    showFields();
  };
  merchant.addEventListener("input", changeMerchant);
  merchant.addEventListener("change", changeMerchant);
  version.addEventListener("change", showFields);
  backupInputs.forEach((input) => input.addEventListener("input", showBackup));
  showFields();
}
