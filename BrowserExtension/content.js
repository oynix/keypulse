(() => {
  if (window.__keypulseInjected) return;
  window.__keypulseInjected = true;

  // 强 2FA 语义（英文词边界匹配，避免子串误伤如 TextInputWithTokens / hotspot / artifact）
  const STRONG_OTP_EN_REGEX = /(?:^|[^a-z0-9])(one-time-code|one-time-passcode|onetimecode|otp|totp|2fa|tfa|mfa|two-factor|twofactor|two_factor|two-step|twostep|two_step|passcode|authcode|auth-code|auth_code|authenticator|security-code|securitycode|mfacode|otpcode|6-digit|six-digit|otp-token|otp_token|totp-token|totp_token|mfa-token|mfa_token|2fa-token|2fa_token)(?:$|[^a-z0-9])/;
  const STRONG_OTP_ZH_KEYWORDS = [
    "动态码", "动态口令", "动态验证码", "两步验证", "二步验证", "身份验证器", "安全码"
  ];

  // 弱/中 2FA 语义（普通“验证码”或 verification 等，仅在当前域名命中已保存 2FA 账号时才主动弹出）
  const WEAK_OTP_EN_REGEX = /(?:^|[^a-z0-9])(verification|verify-code|verifycode|verify_code|verification-code|verification_code)(?:$|[^a-z0-9])/;
  const WEAK_OTP_ZH_KEYWORDS = [
    "验证码", "身份验证"
  ];

  // 上下文 2FA 提示（去掉易误伤的裸 "one-time"，避免一次性付款等表单误弹）
  const CONTEXT_2FA_EN_REGEX = /(?:^|[^a-z0-9])(authenticator|two-factor|two factor|2-factor|2fa|two-step|two step|2-step|verification code|security code|one-time code|one-time password|6-digit|6 digit|six-digit|totp|mfa|enter the code|backup code)(?:$|[^a-z0-9])/;
  const CONTEXT_2FA_ZH_KEYWORDS = [
    "动态验证码", "两步验证", "二步验证", "身份验证器", "验证器", "动态口令"
  ];

  const USERNAME_KEYWORDS = [
    "username", "user-name", "user_name", "userid", "user-id", "user_id",
    "login", "signin", "sign-in", "email", "e-mail", "account", "mobile", "phone",
    "用户名", "账号", "帐号", "邮箱", "登录名", "手机号", "手机号码"
  ];

  const EXCLUDED_AUTOCOMPLETE = new Set([
    "street-address", "postal-code", "cc-number", "cc-csc", "cc-exp", "name", "given-name", "family-name"
  ]);

  const EXCLUDED_OTP_SELF_KEYWORDS = [
    "email", "e-mail", "username", "user-name", "userid", "passwd",
    "search", "query", "keyword", "filter", "topic", "topics", "tag", "tags",
    "zip", "postal", "postcode", "postal code", "zip code", "street-address",
    "card-number", "credit", "cvv", "cvc",
    "coupon", "promo", "discount", "referral", "invite",
    "country-code", "country_code", "countrycode", "area-code", "area_code",
    "postal-code", "postal_code", "postalcode", "zip-code", "zip_code", "zipcode",
    "order", "tracking", "product",
    "captcha", "sms", "图形验证码", "图片验证码", "短信验证码", "手机号", "邮箱",
    "邮编", "邮政编码", "区号", "邀请码", "优惠码", "折扣码", "搜索"
  ];

  // 少数自定义主题（如 DMIT 使用的 WHMCS 模板）把两步验证输入框命名为 key，且没有
  // otp/code/autocomplete 等语义线索。这里用「name/id 精确命中 + 4~8 位长度」作为弱信号，
  // 仅在当前域名命中已保存 2FA 账号时才弹出，并排除 API key、授权码、优惠券等字段。
  const OTP_KEY_NAME_TOKENS = new Set([
    "key", "authkey", "totpkey", "otpkey", "mfakey", "2fakey", "securitykey", "codekey"
  ]);

  const NON_OTP_KEY_CONTEXT = [
    "api key", "api_key", "apikey", "access key", "secret key", "private key", "public key",
    "ssh key", "license", "licence", "激活码", "授权码", "序列号", "优惠券", "邀请码", "礼品卡"
  ];

  const EXCLUDED_CRED_SELF_KEYWORDS = [
    "search", "query", "keyword", "filter", "topic", "topics", "tag", "tags",
    "zip", "postal", "postcode",
    "street-address", "street_address", "shipping-address", "billing-address", "mailing-address",
    "card-number", "card_number", "cardnumber", "credit-card", "creditcard",
    "cvv", "cvc", "coupon", "promo", "invite", "captcha", "图形验证码", "搜索"
  ];

  let activeInput = null;
  let activeMode = null; // "totp" | "credentials"
  let activeIsManual = false;
  let activeTriggerStrength = "strong"; // "strong" | "weak"
  let lastContextMenuInput = null;
  let isProgrammaticFill = false;
  let requestSeq = 0;
  let hostContainer = null;
  let shadowRoot = null;
  let toastContainer = null;
  let toastShadowRoot = null;
  let toastHideTimer = null;
  let currentItems = [];
  let currentMatchedCount = 0;
  let currentCredentials = [];
  let currentQuery = "";
  let currentStateError = null; // { kind: "disconnected" | "locked" | "needs_setup" | "error", message: string }
  let countdownTimer = null;
  let searchDebounceTimer = null;

  function getEventTarget(e) {
    if (typeof e.composedPath === "function") {
      const path = e.composedPath();
      if (path && path.length > 0) {
        return path[0];
      }
    }
    return e.target;
  }

  function isEditableInput(el) {
    if (!(el instanceof HTMLInputElement)) return false;
    if (el.disabled || el.readOnly) return false;
    const type = (el.type || "text").toLowerCase();
    return ["text", "tel", "number", "password", "email", ""].includes(type);
  }

  function findSplitOTPInputs(input) {
    if (input.maxLength !== 1) return [];
    let container = input.parentElement;
    for (let depth = 0; depth < 3 && container; depth++) {
      const candidates = Array.from(container.querySelectorAll("input")).filter((el) => {
        if (!isEditableInput(el)) return false;
        const rect = el.getBoundingClientRect();
        return rect.width > 0 && rect.height > 0 && el.maxLength === 1;
      });
      if (candidates.length >= 4 && candidates.length <= 8 && candidates.includes(input)) {
        return candidates;
      }
      container = container.parentElement;
    }
    return [];
  }

  function isNonAuthWidget(input) {
    const type = (input.type || "text").toLowerCase();
    if (type === "search") return true;

    const role = (input.getAttribute("role") || "").trim().toLowerCase();
    if (role === "combobox" || role === "searchbox" || role === "spinbutton") {
      return true;
    }

    const hasPopup = (input.getAttribute("aria-haspopup") || "").trim().toLowerCase();
    if (hasPopup === "listbox" || hasPopup === "tree" || hasPopup === "grid" || hasPopup === "dialog") {
      return true;
    }

    const ariaAuto = (input.getAttribute("aria-autocomplete") || "").trim().toLowerCase();
    if (ariaAuto === "list" || ariaAuto === "both") {
      return true;
    }

    return false;
  }

  function countVisibleEditableInputsInScope(input) {
    const scope = input.closest("form") || input.parentElement?.parentElement?.parentElement;
    if (!scope) return 1;
    let count = 0;
    for (const el of scope.querySelectorAll("input, textarea")) {
      if (el instanceof HTMLTextAreaElement) {
        if (el.disabled || el.readOnly) continue;
      } else if (!isEditableInput(el)) {
        continue;
      }
      const rect = el.getBoundingClientRect();
      if (rect.width > 0 && rect.height > 0) {
        count++;
        if (count >= 4) return count;
      }
    }
    return count;
  }

  function has2FAContextText(text) {
    if (!text) return false;
    return CONTEXT_2FA_EN_REGEX.test(text) || CONTEXT_2FA_ZH_KEYWORDS.some((kw) => text.includes(kw));
  }

  function collectSelfHintText(input) {
    // 仅采集语义属性，不拼入 className（避免 UI 组件类名如 TextInputWithTokens / 随机哈希误触发）
    const parts = [
      input.getAttribute("autocomplete") || "",
      input.name || "",
      input.id || "",
      input.placeholder || "",
      input.getAttribute("aria-label") || "",
      input.getAttribute("data-testid") || ""
    ];

    if (input.id) {
      const escapedId = CSS.escape ? CSS.escape(input.id) : input.id;
      const root = input.getRootNode();
      const queryRoot = root && typeof root.querySelector === "function" ? root : document;
      const label = queryRoot.querySelector(`label[for="${escapedId}"]`);
      if (label?.textContent) parts.push(label.textContent);
    }

    const parentLabel = input.closest("label");
    if (parentLabel?.textContent) parts.push(parentLabel.textContent);

    return parts.join(" ").toLowerCase();
  }

  function collectContextText(input) {
    const scope = input.closest("form") || input.parentElement?.parentElement?.parentElement || input.parentElement;
    if (!scope) return "";
    const text = (scope.innerText || scope.textContent || "").replace(/\s+/g, " ").trim();
    return text.slice(0, 600).toLowerCase();
  }

  function hasOtpKeyNameHint(input) {
    const tokens = `${input.name || ""} ${input.id || ""}`
      .toLowerCase()
      .split(/[^a-z0-9]+/)
      .filter(Boolean);
    if (!tokens.some((token) => OTP_KEY_NAME_TOKENS.has(token))) return false;
    const maxLength = input.maxLength;
    return maxLength >= 4 && maxLength <= 8;
  }

  /// 识别验证码输入框并分级：
  /// - "strong"：高置信度（one-time-code、分格框、明确 2FA/TOTP/OTP 属性），允许无条件弹出
  /// - "weak"：中/弱信号（普通“验证码”、短 code/pin、上下文提示、WHMCS key），仅当前域名命中已保存 2FA 账号时才弹出
  function classifyOTPInput(input) {
    if (!isEditableInput(input) || isNonAuthWidget(input)) return null;
    const type = (input.type || "text").toLowerCase();
    if (type === "email") return null;

    const autocomplete = (input.getAttribute("autocomplete") || "").trim().toLowerCase();
    if (autocomplete.includes("one-time-code")) {
      return "strong";
    }

    if (findSplitOTPInputs(input).length >= 4) {
      return "strong";
    }

    if (
      autocomplete === "email" ||
      autocomplete === "username" ||
      autocomplete === "current-password" ||
      autocomplete === "new-password" ||
      EXCLUDED_AUTOCOMPLETE.has(autocomplete)
    ) {
      return null;
    }

    const selfHints = collectSelfHintText(input);
    const hasExcludedSelf = EXCLUDED_OTP_SELF_KEYWORDS.some((kw) => selfHints.includes(kw));
    const hasStrongOTP = STRONG_OTP_EN_REGEX.test(selfHints) || STRONG_OTP_ZH_KEYWORDS.some((kw) => selfHints.includes(kw));

    if (hasExcludedSelf && !hasStrongOTP) {
      return null;
    }

    if (hasStrongOTP) {
      if (
        type === "password" &&
        !STRONG_OTP_EN_REGEX.test(selfHints) &&
        !STRONG_OTP_ZH_KEYWORDS.some((kw) => selfHints.includes(kw))
      ) {
        return null;
      }
      return "strong";
    }

    if (type === "password") {
      return null;
    }

    const hasWeakOTP = WEAK_OTP_EN_REGEX.test(selfHints) || WEAK_OTP_ZH_KEYWORDS.some((kw) => selfHints.includes(kw));
    if (hasWeakOTP) {
      return "weak";
    }

    const visibleInputsCount = countVisibleEditableInputsInScope(input);
    const contextText = visibleInputsCount <= 2 ? collectContextText(input) : "";
    const has2FAContext = has2FAContextText(contextText);

    if (/\b(code|pin)\b/.test(selfHints) && visibleInputsCount <= 2) {
      const inputMode = (input.getAttribute("inputmode") || "").toLowerCase();
      const maxLen = input.maxLength;
      const hasNumericOrShortShape =
        inputMode === "numeric" ||
        type === "tel" ||
        type === "number" ||
        (maxLen >= 4 && maxLen <= 8);
      if (hasNumericOrShortShape || has2FAContext) {
        return "weak";
      }
    }

    if (hasOtpKeyNameHint(input)) {
      const keyContext = `${selfHints} ${collectContextText(input)}`;
      if (!NON_OTP_KEY_CONTEXT.some((kw) => keyContext.includes(kw))) {
        return "weak";
      }
    }

    if (visibleInputsCount <= 2 && has2FAContext) {
      return "weak";
    }

    return null;
  }

  function isLikelyOTPInput(input) {
    return classifyOTPInput(input) !== null;
  }

  function isLikelyPasswordInput(input) {
    if (!isEditableInput(input) || isNonAuthWidget(input)) return false;
    if (isLikelyOTPInput(input)) return false;

    const type = (input.type || "").toLowerCase();
    if (type === "password") {
      return true;
    }

    // 防止部分网站（如政务登录页）在账号框乱写 autocomplete="new-passwords" 导致把账号框误判为密码框
    const selfHints = collectSelfHintText(input);
    const hasUsernameHint = USERNAME_KEYWORDS.some((kw) => selfHints.includes(kw));
    if (hasUsernameHint) {
      return false;
    }

    const autocomplete = (input.getAttribute("autocomplete") || "").toLowerCase();
    const onfocusAttr = (input.getAttribute("onfocus") || "").toLowerCase();
    if (
      autocomplete.includes("current-password") ||
      autocomplete.includes("new-password") ||
      onfocusAttr.includes("password") ||
      /\b(password|passwd|pwd)\b/.test(selfHints) ||
      selfHints.includes("密码")
    ) {
      return true;
    }
    return false;
  }

  function isLikelyUsernameInput(input) {
    if (!isEditableInput(input) || isNonAuthWidget(input)) return false;
    if (isLikelyPasswordInput(input) || isLikelyOTPInput(input)) return false;

    const type = (input.type || "text").toLowerCase();
    const autocomplete = (input.getAttribute("autocomplete") || "").toLowerCase();
    if (EXCLUDED_AUTOCOMPLETE.has(autocomplete)) return false;

    // 明确的语义属性直接命中（如 GitHub 的 autocomplete="username" 或 type="email"）
    if (type === "email" || autocomplete.includes("username") || autocomplete.includes("email")) {
      return true;
    }

    const selfHints = collectSelfHintText(input);
    if (EXCLUDED_CRED_SELF_KEYWORDS.some((kw) => selfHints.includes(kw))) {
      return false;
    }

    if (USERNAME_KEYWORDS.some((kw) => selfHints.includes(kw))) {
      return true;
    }

    // 同一表单内存在密码框，且当前输入框位于密码框之前
    const form = input.closest("form");
    if (form && (type === "text" || type === "")) {
      const hasPasswordInForm = Array.from(form.querySelectorAll("input")).some((el) => isLikelyPasswordInput(el));
      if (hasPasswordInForm) return true;
    }

    return false;
  }

  function detectInputTrigger(input) {
    if (!isEditableInput(input) || isNonAuthWidget(input)) return null;
    const otpStrength = classifyOTPInput(input);
    if (otpStrength) {
      return { mode: "totp", strength: otpStrength };
    }
    if (isLikelyPasswordInput(input) || isLikelyUsernameInput(input)) {
      return { mode: "credentials", strength: "strong" };
    }
    return null;
  }

  function setNativeInputValue(input, value) {
    const descriptor = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value");
    if (descriptor?.set) {
      descriptor.set.call(input, value);
    } else {
      input.value = value;
    }
    input.dispatchEvent(new Event("input", { bubbles: true }));
    input.dispatchEvent(new Event("change", { bubbles: true }));
  }

  function fillCodeIntoInput(input, code) {
    const cleanCode = String(code || "").replace(/\s+/g, "");
    if (!cleanCode) return;

    isProgrammaticFill = true;
    try {
      const splitInputs = findSplitOTPInputs(input);
      if (splitInputs.length >= cleanCode.length) {
        for (let i = 0; i < cleanCode.length; i++) {
          const cell = splitInputs[i];
          cell.focus();
          setNativeInputValue(cell, cleanCode[i]);
          cell.dispatchEvent(new KeyboardEvent("keyup", { key: cleanCode[i], bubbles: true }));
        }
        const lastCell = splitInputs[Math.min(cleanCode.length - 1, splitInputs.length - 1)];
        lastCell.focus();
        return;
      }

      input.focus();
      setNativeInputValue(input, cleanCode);
      input.dispatchEvent(new KeyboardEvent("keyup", { key: cleanCode[cleanCode.length - 1] || "", bubbles: true }));
    } finally {
      isProgrammaticFill = false;
    }
  }

  function extractCurrentUsername(passwordInput) {
    const scope = passwordInput.closest("form") || passwordInput.getRootNode() || document;
    const allInputs = Array.from(scope.querySelectorAll("input"));

    // 1. 优先读取同表单/页面中可见的用户名或邮箱输入框已填的值
    for (const el of allInputs) {
      if (el === passwordInput) continue;
      if (!isLikelyUsernameInput(el)) continue;
      const rect = el.getBoundingClientRect();
      if (rect.width <= 0 || rect.height <= 0) continue;
      const val = (el.value || "").trim();
      if (val) return val;
    }

    // 2. 兜底读取同表单中只读或隐藏的 email / username 字段（常见于两步登录的第二步密码页）
    const form = passwordInput.closest("form");
    if (form) {
      for (const el of Array.from(form.querySelectorAll("input"))) {
        if (el === passwordInput) continue;
        const type = (el.type || "").toLowerCase();
        if (type !== "hidden" && !el.readOnly) continue;
        const hint = `${el.name || ""} ${el.id || ""} ${el.getAttribute("autocomplete") || ""}`.toLowerCase();
        if (!/(email|user|login|account)/.test(hint)) continue;
        const val = (el.value || "").trim();
        if (val.length >= 2 && val.length <= 120 && !/\s/.test(val)) {
          return val;
        }
      }
    }

    return "";
  }

  function fillCredentialIntoForm(targetInput, credential) {
    isProgrammaticFill = true;
    try {
      const scope = targetInput.closest("form") || targetInput.getRootNode() || document;
      const allInputs = Array.from(scope.querySelectorAll("input")).filter((el) => {
        if (!isEditableInput(el)) return false;
        const rect = el.getBoundingClientRect();
        return rect.width > 0 && rect.height > 0;
      });

      const passwordInput = isLikelyPasswordInput(targetInput)
        ? targetInput
        : allInputs.find((el) => isLikelyPasswordInput(el));

      const usernameInput = isLikelyUsernameInput(targetInput)
        ? targetInput
        : allInputs.find((el) => el !== passwordInput && isLikelyUsernameInput(el));

      if (usernameInput && credential.username) {
        usernameInput.focus();
        setNativeInputValue(usernameInput, credential.username);
        usernameInput.dispatchEvent(new KeyboardEvent("keyup", { bubbles: true }));
      }

      if (passwordInput && credential.password) {
        passwordInput.focus();
        setNativeInputValue(passwordInput, credential.password);
        passwordInput.dispatchEvent(new KeyboardEvent("keyup", { bubbles: true }));
      } else if (!usernameInput && !passwordInput) {
        // 兜底：若目标框未归类成功，按内容填入
        const fallbackVal = isLikelyPasswordInput(targetInput) ? credential.password : credential.username;
        if (fallbackVal) {
          targetInput.focus();
          setNativeInputValue(targetInput, fallbackVal);
          targetInput.dispatchEvent(new KeyboardEvent("keyup", { bubbles: true }));
        }
      }
    } finally {
      isProgrammaticFill = false;
    }
  }

  function ensurePopover() {
    if (hostContainer && shadowRoot) return;

    hostContainer = document.createElement("div");
    hostContainer.style.position = "fixed";
    hostContainer.style.zIndex = "2147483647";
    hostContainer.style.top = "0";
    hostContainer.style.left = "0";
    hostContainer.style.display = "none";

    // 使用 closed Shadow DOM 隔离宿主网页脚本读取；全部使用 DOM API 构建，兼容 Trusted Types CSP（如 accounts.google.com）
    shadowRoot = hostContainer.attachShadow({ mode: "closed" });

    const styleEl = document.createElement("style");
    styleEl.textContent = `
        :host {
          all: initial;
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
        }
        .kp-panel {
          width: 316px;
          border-radius: 12px;
          background: rgba(255, 255, 255, 0.96);
          backdrop-filter: blur(18px);
          -webkit-backdrop-filter: blur(18px);
          border: 1px solid rgba(0, 0, 0, 0.12);
          box-shadow: 0 12px 32px rgba(0, 0, 0, 0.18), 0 2px 6px rgba(0, 0, 0, 0.08);
          color: #1d1d1f;
          overflow: hidden;
          user-select: none;
        }
        @media (prefers-color-scheme: dark) {
          .kp-panel {
            background: rgba(34, 34, 38, 0.96);
            border-color: rgba(255, 255, 255, 0.14);
            color: #f5f5f7;
            box-shadow: 0 14px 36px rgba(0, 0, 0, 0.48);
          }
        }
        .kp-header {
          display: flex;
          align-items: center;
          justify-content: space-between;
          padding: 9px 12px 7px;
          border-bottom: 1px solid rgba(128, 128, 128, 0.16);
        }
        .kp-brand {
          display: flex;
          align-items: center;
          gap: 6px;
          font-size: 12.5px;
          font-weight: 600;
        }
        .kp-dot {
          width: 8px;
          height: 8px;
          border-radius: 999px;
          background: #007aff;
        }
        .kp-close {
          border: none;
          background: transparent;
          color: inherit;
          opacity: 0.55;
          cursor: pointer;
          font-size: 15px;
          line-height: 1;
          padding: 2px 5px;
          border-radius: 6px;
        }
        .kp-close:hover {
          opacity: 1;
          background: rgba(128, 128, 128, 0.16);
        }
        .kp-search-wrap {
          padding: 8px 10px 6px;
        }
        .kp-search {
          width: 100%;
          box-sizing: border-box;
          padding: 6px 9px;
          font-size: 12px;
          border-radius: 7px;
          border: 1px solid rgba(128, 128, 128, 0.25);
          background: rgba(128, 128, 128, 0.08);
          color: inherit;
          outline: none;
        }
        .kp-search:focus {
          border-color: #007aff;
        }
        .kp-list {
          max-height: 244px;
          overflow-y: auto;
          padding: 4px 6px 6px;
        }
        .kp-item {
          display: flex;
          align-items: center;
          justify-content: space-between;
          gap: 8px;
          padding: 8px 9px;
          border-radius: 8px;
          cursor: pointer;
          transition: background 0.12s ease;
        }
        .kp-item:hover {
          background: rgba(0, 122, 255, 0.12);
        }
        .kp-meta {
          min-width: 0;
          flex: 1;
        }
        .kp-title-row {
          display: flex;
          align-items: center;
          gap: 5px;
        }
        .kp-title {
          font-size: 12.5px;
          font-weight: 600;
          white-space: nowrap;
          overflow: hidden;
          text-overflow: ellipsis;
        }
        .kp-badge {
          flex-shrink: 0;
          font-size: 9.5px;
          font-weight: 600;
          color: #007aff;
          background: rgba(0, 122, 255, 0.14);
          padding: 1px 5px;
          border-radius: 999px;
        }
        .kp-subtitle {
          font-size: 11px;
          opacity: 0.65;
          white-space: nowrap;
          overflow: hidden;
          text-overflow: ellipsis;
          margin-top: 1px;
        }
        .kp-code-col {
          text-align: right;
          flex-shrink: 0;
        }
        .kp-code {
          font-family: ui-monospace, "SF Mono", Menlo, monospace;
          font-size: 14.5px;
          font-weight: 700;
          letter-spacing: 0.4px;
        }
        .kp-code.expiring {
          color: #ff3b30;
        }
        .kp-rem {
          font-family: ui-monospace, "SF Mono", Menlo, monospace;
          font-size: 10px;
          opacity: 0.6;
          margin-top: 1px;
        }
        .kp-rem.expiring {
          color: #ff3b30;
          opacity: 1;
        }
        .kp-fill-tag {
          font-size: 11px;
          font-weight: 500;
          color: #007aff;
          flex-shrink: 0;
        }
        .kp-empty {
          padding: 16px 14px;
          text-align: center;
          font-size: 12px;
          opacity: 0.82;
          line-height: 1.5;
        }
        .kp-empty-sub {
          opacity: 0.72;
          margin-top: 4px;
        }
        .kp-action-btn {
          margin-top: 10px;
          border: none;
          border-radius: 7px;
          padding: 6px 14px;
          font-size: 12px;
          font-weight: 500;
          color: #fff;
          background: #007aff;
          cursor: pointer;
        }
        .kp-action-btn:hover {
          background: #0066d6;
        }
    `;

    const panelEl = document.createElement("div");
    panelEl.className = "kp-panel";

    const headerEl = document.createElement("div");
    headerEl.className = "kp-header";

    const brandEl = document.createElement("div");
    brandEl.className = "kp-brand";

    const dotEl = document.createElement("span");
    dotEl.className = "kp-dot";

    const brandTitleEl = document.createElement("span");
    brandTitleEl.className = "kp-brand-title";
    brandTitleEl.textContent = "Keypulse";

    brandEl.append(dotEl, brandTitleEl);

    const closeBtn = document.createElement("button");
    closeBtn.className = "kp-close";
    closeBtn.type = "button";
    closeBtn.title = "关闭";
    closeBtn.textContent = "×";

    headerEl.append(brandEl, closeBtn);

    const searchWrapEl = document.createElement("div");
    searchWrapEl.className = "kp-search-wrap";

    const searchInput = document.createElement("input");
    searchInput.className = "kp-search";
    searchInput.type = "text";
    searchInput.placeholder = "搜索服务、账号或拼音...";

    searchWrapEl.appendChild(searchInput);

    const listEl = document.createElement("div");
    listEl.className = "kp-list";

    panelEl.append(headerEl, searchWrapEl, listEl);
    shadowRoot.append(styleEl, panelEl);

    closeBtn.addEventListener("mousedown", (e) => {
      e.preventDefault();
      hidePopover();
    });

    searchInput.addEventListener("input", (e) => {
      currentQuery = e.target.value || "";
      clearTimeout(searchDebounceTimer);
      searchDebounceTimer = setTimeout(() => {
        if (activeMode === "totp") {
          fetchTOTPAccounts();
        }
      }, 120);
    });
    searchInput.addEventListener("keydown", (e) => {
      if (e.key === "Escape") {
        hidePopover();
      }
    });

    hostContainer.addEventListener("mousedown", (e) => {
      const target = e.composedPath()[0];
      if (target !== searchInput) {
        e.preventDefault();
      }
    });

    document.documentElement.appendChild(hostContainer);
  }

  function positionPopover(input) {
    if (!hostContainer || !input) return;
    const rect = input.getBoundingClientRect();
    const panelWidth = 316;
    const panelEstimatedHeight = 290;
    const margin = 8;

    let left = rect.left;
    if (left + panelWidth > window.innerWidth - margin) {
      left = Math.max(margin, window.innerWidth - panelWidth - margin);
    }

    let top = rect.bottom + 6;
    if (top + panelEstimatedHeight > window.innerHeight - margin && rect.top > panelEstimatedHeight) {
      top = Math.max(margin, rect.top - panelEstimatedHeight - 6);
    }

    hostContainer.style.left = `${Math.round(left)}px`;
    hostContainer.style.top = `${Math.round(top)}px`;
  }

  function renderStateError(listEl) {
    const emptyEl = document.createElement("div");
    emptyEl.className = "kp-empty";

    const titleEl = document.createElement("div");
    const subEl = document.createElement("div");
    subEl.className = "kp-empty-sub";

    if (currentStateError.kind === "locked" || currentStateError.kind === "needs_setup") {
      const isSetup = currentStateError.kind === "needs_setup";
      titleEl.textContent = isSetup ? "请先在 Keypulse 中设置主密码" : "Keypulse 已锁定";
      subEl.textContent = isSetup ? "设置主密码并解锁后即可自动填充" : "解锁主窗口后即可使用自动填充";

      const btn = document.createElement("button");
      btn.className = "kp-action-btn";
      btn.type = "button";
      btn.textContent = isSetup ? "打开 Keypulse 设置密码" : "打开 Keypulse 解锁";
      btn.addEventListener("mousedown", (e) => {
        e.preventDefault();
        chrome.runtime.sendMessage({ type: "KEYPULSE_UNLOCK" });
        hidePopover();
      });

      emptyEl.append(titleEl, subEl, btn);
      listEl.replaceChildren(emptyEl);
      return;
    }

    titleEl.textContent = "未连接到本地 Keypulse 服务";
    subEl.textContent = "请点击浏览器右上角 Keypulse 图标复制扩展 ID，并在 Keypulse「设置 → 浏览器扩展集成」中添加授权。";
    emptyEl.append(titleEl, subEl);
    listEl.replaceChildren(emptyEl);
  }

  function renderList() {
    if (!shadowRoot) return;
    const listEl = shadowRoot.querySelector(".kp-list");
    const searchWrap = shadowRoot.querySelector(".kp-search-wrap");
    const brandTitle = shadowRoot.querySelector(".kp-brand-title");
    if (!listEl) return;

    brandTitle.textContent = activeMode === "credentials" ? "Keypulse 登录凭据" : "Keypulse 验证码";
    const shouldShowSearch = activeMode === "totp" && !currentStateError && (currentMatchedCount === 0 || Boolean(currentQuery));
    searchWrap.style.display = shouldShowSearch ? "block" : "none";

    if (currentStateError) {
      renderStateError(listEl);
      return;
    }

    if (activeMode === "credentials") {
      if (!currentCredentials.length) {
        if (activeIsManual) {
          const emptyEl = document.createElement("div");
          emptyEl.className = "kp-empty";
          const titleEl = document.createElement("div");
          titleEl.textContent = "当前站点暂无匹配的账号密码";
          const subEl = document.createElement("div");
          subEl.className = "kp-empty-sub";
          subEl.textContent = `请在 Keypulse 中为账号配置匹配域名（${window.location.hostname}）并填写用户名和密码。`;
          emptyEl.append(titleEl, subEl);
          listEl.replaceChildren(emptyEl);
          return;
        }
        // 严格域名匹配模式下无命中账号时静默隐藏，避免打扰普通输入框
        hidePopover();
        return;
      }

      listEl.replaceChildren();
      currentCredentials.forEach((cred) => {
        const row = document.createElement("div");
        row.className = "kp-item";

        const meta = document.createElement("div");
        meta.className = "kp-meta";

        const titleRow = document.createElement("div");
        titleRow.className = "kp-title-row";

        const title = document.createElement("span");
        title.className = "kp-title";
        title.textContent = cred.title;
        titleRow.appendChild(title);

        const badge = document.createElement("span");
        badge.className = "kp-badge";
        badge.textContent = cred.hasTOTP ? "账密 + 2FA" : "账密";
        titleRow.appendChild(badge);

        meta.appendChild(titleRow);

        const sub = document.createElement("div");
        sub.className = "kp-subtitle";
        sub.textContent = cred.username || "点击填充密码";
        meta.appendChild(sub);

        const fillTag = document.createElement("div");
        fillTag.className = "kp-fill-tag";
        fillTag.textContent = "填充";

        row.appendChild(meta);
        row.appendChild(fillTag);

        row.addEventListener("mousedown", (e) => {
          e.preventDefault();
          if (activeInput) {
            fillCredentialIntoForm(activeInput, cred);
          }
          if (cred.hasTOTP && cred.totpCode) {
            copyTextToClipboard(cred.totpCode).then((copied) => {
              if (copied) {
                const displayCode = cred.formattedTOTPCode || cred.totpCode;
                showToast(`已自动复制 2FA 验证码：${displayCode}`);
              }
            });
          }
          hidePopover();
        });

        listEl.appendChild(row);
      });
      return;
    }

    // TOTP 验证码模式
    if (!currentItems.length) {
      const emptyEl = document.createElement("div");
      emptyEl.className = "kp-empty";
      emptyEl.textContent = currentQuery ? "无匹配的验证码账号" : "Keypulse 中暂无 2FA 账号";
      listEl.replaceChildren(emptyEl);
      return;
    }

    listEl.replaceChildren();
    currentItems.forEach((item) => {
      const row = document.createElement("div");
      row.className = "kp-item";

      const isExpiring = item.remaining <= 5;
      const meta = document.createElement("div");
      meta.className = "kp-meta";

      const titleRow = document.createElement("div");
      titleRow.className = "kp-title-row";

      const title = document.createElement("span");
      title.className = "kp-title";
      title.textContent = item.title;
      titleRow.appendChild(title);

      if (item.matched) {
        const badge = document.createElement("span");
        badge.className = "kp-badge";
        badge.textContent = "匹配当前站点";
        titleRow.appendChild(badge);
      }
      meta.appendChild(titleRow);

      if (item.subtitle) {
        const sub = document.createElement("div");
        sub.className = "kp-subtitle";
        sub.textContent = item.subtitle;
        meta.appendChild(sub);
      }

      const codeCol = document.createElement("div");
      codeCol.className = "kp-code-col";

      const codeEl = document.createElement("div");
      codeEl.className = `kp-code${isExpiring ? " expiring" : ""}`;
      codeEl.textContent = item.formattedCode || item.code;

      const remEl = document.createElement("div");
      remEl.className = `kp-rem${isExpiring ? " expiring" : ""}`;
      remEl.textContent = `${item.remaining}s`;

      codeCol.appendChild(codeEl);
      codeCol.appendChild(remEl);

      row.appendChild(meta);
      row.appendChild(codeCol);

      row.addEventListener("mousedown", (e) => {
        e.preventDefault();
        if (activeInput) {
          fillCodeIntoInput(activeInput, item.code);
        }
        hidePopover();
      });

      listEl.appendChild(row);
    });
  }

  function startCountdown() {
    clearInterval(countdownTimer);
    if (activeMode !== "totp") return;

    countdownTimer = setInterval(() => {
      if (!hostContainer || hostContainer.style.display === "none") return;
      if (activeMode !== "totp" || !currentItems.length) return;

      let needsRefresh = false;
      currentItems = currentItems.map((item) => {
        const nextRem = item.remaining - 1;
        if (nextRem <= 0) {
          needsRefresh = true;
          return { ...item, remaining: item.period || 30 };
        }
        return { ...item, remaining: nextRem };
      });

      if (needsRefresh) {
        fetchTOTPAccounts();
      } else {
        renderList();
      }
    }, 1000);
  }

  function parseResponseError(response) {
    if (chrome.runtime.lastError || !response || response.hostMissing) {
      return { kind: "disconnected", message: "未连接" };
    }
    if (!response.ok) {
      if (response.state === "needs_setup") {
        return { kind: "needs_setup", message: response.error || "请先设置主密码" };
      }
      if (response.state === "locked") {
        return { kind: "locked", message: response.error || "Keypulse 已锁定" };
      }
      return { kind: "error", message: response.error || "请求失败" };
    }
    return null;
  }

  async function copyTextToClipboard(text) {
    const clean = String(text || "").trim();
    if (!clean) return false;
    try {
      if (navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
        await navigator.clipboard.writeText(clean);
        return true;
      }
    } catch {
      // 某些页面或 iframe 未授予 clipboard-write 权限，回退到 execCommand
    }

    try {
      const textarea = document.createElement("textarea");
      textarea.value = clean;
      textarea.setAttribute("readonly", "");
      textarea.style.position = "fixed";
      textarea.style.top = "-9999px";
      textarea.style.left = "-9999px";
      textarea.style.opacity = "0";
      document.documentElement.appendChild(textarea);
      const prevActive = document.activeElement;
      textarea.select();
      const ok = document.execCommand("copy");
      textarea.remove();
      if (prevActive && typeof prevActive.focus === "function") {
        isProgrammaticFill = true;
        try {
          prevActive.focus();
        } finally {
          isProgrammaticFill = false;
        }
      }
      return ok;
    } catch {
      return false;
    }
  }

  function ensureToast() {
    if (toastContainer && toastShadowRoot) return;

    toastContainer = document.createElement("div");
    toastContainer.style.position = "fixed";
    toastContainer.style.zIndex = "2147483647";
    toastContainer.style.top = "16px";
    toastContainer.style.right = "16px";
    toastContainer.style.pointerEvents = "none";
    toastContainer.style.display = "none";

    toastShadowRoot = toastContainer.attachShadow({ mode: "closed" });

    const styleEl = document.createElement("style");
    styleEl.textContent = `
      :host {
        all: initial;
        font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
      }
      .kp-toast {
        display: flex;
        align-items: center;
        gap: 8px;
        padding: 9px 14px;
        border-radius: 10px;
        background: rgba(28, 28, 32, 0.92);
        backdrop-filter: blur(14px);
        -webkit-backdrop-filter: blur(14px);
        border: 1px solid rgba(255, 255, 255, 0.14);
        box-shadow: 0 10px 28px rgba(0, 0, 0, 0.28);
        color: #f5f5f7;
        font-size: 12.5px;
        font-weight: 500;
        letter-spacing: 0.1px;
        transition: opacity 0.2s ease, transform 0.2s ease;
      }
      .kp-toast-dot {
        width: 8px;
        height: 8px;
        border-radius: 999px;
        background: #34c759;
        flex-shrink: 0;
      }
    `;

    const toastEl = document.createElement("div");
    toastEl.className = "kp-toast";

    const dotEl = document.createElement("span");
    dotEl.className = "kp-toast-dot";

    const textEl = document.createElement("span");
    textEl.className = "kp-toast-text";

    toastEl.append(dotEl, textEl);
    toastShadowRoot.append(styleEl, toastEl);
    document.documentElement.appendChild(toastContainer);
  }

  function showToast(message) {
    ensureToast();
    const textEl = toastShadowRoot.querySelector(".kp-toast-text");
    if (textEl) textEl.textContent = message;
    toastContainer.style.display = "block";

    clearTimeout(toastHideTimer);
    toastHideTimer = setTimeout(() => {
      if (toastContainer) {
        toastContainer.style.display = "none";
      }
    }, 2600);
  }

  function fetchTOTPAccounts() {
    const seq = ++requestSeq;
    const isWeakAuto = !activeIsManual && activeTriggerStrength === "weak";

    chrome.runtime.sendMessage(
      {
        type: "KEYPULSE_QUERY",
        host: window.location.hostname,
        query: currentQuery
      },
      (response) => {
        if (seq !== requestSeq || activeMode !== "totp") return;
        const err = parseResponseError(response);
        if (err) {
          // 弱信号自动触发时遇到未连接/锁定等状态静默隐藏，避免打扰普通表单
          if (isWeakAuto) {
            hidePopover();
            return;
          }
          currentStateError = err;
          currentItems = [];
          currentMatchedCount = 0;
          hostContainer.style.display = "block";
          renderList();
          return;
        }

        currentStateError = null;
        currentItems = response.items || [];
        currentMatchedCount = response.matchedCount || 0;

        // 弱信号自动触发必须当前站点命中已保存 2FA 账号才展示浮层
        if (isWeakAuto && currentMatchedCount === 0 && !currentQuery) {
          hidePopover();
          return;
        }

        hostContainer.style.display = "block";
        renderList();
        startCountdown();
      }
    );
  }

  function fetchStrictCredentials() {
    const seq = ++requestSeq;
    chrome.runtime.sendMessage(
      {
        type: "KEYPULSE_QUERY_CREDENTIALS",
        host: window.location.hostname
      },
      (response) => {
        if (seq !== requestSeq || activeMode !== "credentials") return;
        const err = parseResponseError(response);
        if (err) {
          // 凭据框仅在已锁定/未设置主密码或手动触发时显示提示；自动触发未连接时静默避免刷屏报错
          if (activeIsManual || err.kind === "locked" || err.kind === "needs_setup") {
            currentStateError = err;
            currentCredentials = [];
            hostContainer.style.display = "block";
            renderList();
          } else {
            hidePopover();
          }
          return;
        }
        currentStateError = null;
        let credentials = response.credentials || [];

        // 当点击的是密码框时，尝试读取已填写的账号作为额外过滤条件（手动唤出时展示该站全部账号方便挑选）
        if (!activeIsManual && activeInput && isLikelyPasswordInput(activeInput) && credentials.length > 0) {
          const detectedUsername = extractCurrentUsername(activeInput);
          if (detectedUsername) {
            const lower = detectedUsername.toLowerCase();
            const exactMatches = credentials.filter((c) => (c.username || "").trim().toLowerCase() === lower);
            if (exactMatches.length > 0) {
              credentials = exactMatches;
            } else {
              credentials = credentials.filter((c) => (c.username || "").trim().toLowerCase().includes(lower));
            }
          }
        }

        currentCredentials = credentials;
        if (currentCredentials.length > 0 || activeIsManual) {
          hostContainer.style.display = "block";
          renderList();
        } else {
          hidePopover();
        }
      }
    );
  }

  function showPopover(input, mode, options = {}) {
    const manual = Boolean(options.manual);
    const strength = options.strength || "strong";

    activeInput = input;
    activeMode = mode;
    activeIsManual = manual;
    activeTriggerStrength = strength;
    currentQuery = "";
    currentStateError = null;
    ensurePopover();

    const searchInput = shadowRoot.querySelector(".kp-search");
    if (searchInput) searchInput.value = "";

    positionPopover(input);
    if (mode === "totp") {
      clearInterval(countdownTimer);
      if (manual || strength === "strong") {
        hostContainer.style.display = "block";
      } else {
        // 弱信号先保持隐藏，等确认当前域名有匹配 2FA 账号后再展示
        hostContainer.style.display = "none";
      }
      fetchTOTPAccounts();
    } else {
      // 凭据模式先查询严格域名匹配结果，命中、处于锁定态或手动唤出时再展示浮层
      clearInterval(countdownTimer);
      fetchStrictCredentials();
    }
  }

  function hidePopover() {
    requestSeq++;
    if (hostContainer) {
      hostContainer.style.display = "none";
    }
    clearInterval(countdownTimer);
    countdownTimer = null;
    activeInput = null;
    activeMode = null;
    activeIsManual = false;
    activeTriggerStrength = "strong";
  }

  function handleTargetActivation(target) {
    if (isProgrammaticFill) return;
    const trigger = detectInputTrigger(target);
    if (trigger) {
      showPopover(target, trigger.mode, { manual: false, strength: trigger.strength });
    }
  }

  function resolveManualTargetInput(fromContextMenu) {
    if (fromContextMenu && lastContextMenuInput && document.contains(lastContextMenuInput) && isEditableInput(lastContextMenuInput)) {
      return lastContextMenuInput;
    }
    const active = document.activeElement;
    if (active && isEditableInput(active)) {
      return active;
    }
    if (lastContextMenuInput && document.contains(lastContextMenuInput) && isEditableInput(lastContextMenuInput)) {
      return lastContextMenuInput;
    }
    return null;
  }

  chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
    if (!message || message.type !== "KEYPULSE_MANUAL_OPEN") {
      return false;
    }

    const fromContextMenu = Boolean(message.fromContextMenu);
    // 快捷键广播给所有 frame 时，仅当前拥有焦点的 frame 响应
    if (!fromContextMenu && !document.hasFocus()) {
      return false;
    }

    const targetInput = resolveManualTargetInput(fromContextMenu);
    if (!targetInput) {
      if (fromContextMenu) {
        showToast("请先点击一个可编辑输入框");
      }
      sendResponse({ ok: false });
      return false;
    }

    const mode = message.mode === "credentials" ? "credentials" : "totp";
    showPopover(targetInput, mode, { manual: true, strength: "strong" });
    sendResponse({ ok: true });
    return false;
  });

  document.addEventListener("contextmenu", (e) => {
    const target = getEventTarget(e);
    if (isEditableInput(target)) {
      lastContextMenuInput = target;
    }
  }, true);

  document.addEventListener("focusin", (e) => {
    handleTargetActivation(getEventTarget(e));
  }, true);

  document.addEventListener("click", (e) => {
    if (hostContainer && e.composedPath().includes(hostContainer)) {
      return;
    }
    const target = getEventTarget(e);
    const trigger = detectInputTrigger(target);
    if (trigger) {
      showPopover(target, trigger.mode, { manual: false, strength: trigger.strength });
    } else if (hostContainer && hostContainer.style.display !== "none") {
      hidePopover();
    }
  }, true);

  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape" && hostContainer && hostContainer.style.display !== "none") {
      hidePopover();
    }
  }, true);

  window.addEventListener("scroll", () => {
    if (activeInput && hostContainer && hostContainer.style.display !== "none") {
      positionPopover(activeInput);
    }
  }, true);

  window.addEventListener("resize", () => {
    if (activeInput && hostContainer && hostContainer.style.display !== "none") {
      positionPopover(activeInput);
    }
  });
})();
