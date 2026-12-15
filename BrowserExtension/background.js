const NATIVE_HOST_NAME = "com.authenticator.keypulse.host";
const MENU_FILL_TOTP_ID = "keypulse-fill-totp";
const MENU_FILL_CREDENTIALS_ID = "keypulse-fill-credentials";

function ensureContextMenus() {
  if (!chrome.contextMenus) return;
  chrome.contextMenus.removeAll(() => {
    chrome.contextMenus.create({
      id: MENU_FILL_TOTP_ID,
      title: "Keypulse：填充 2FA 验证码",
      contexts: ["editable"]
    });
    chrome.contextMenus.create({
      id: MENU_FILL_CREDENTIALS_ID,
      title: "Keypulse：填充账号密码",
      contexts: ["editable"]
    });
  });
}

chrome.runtime.onInstalled.addListener(() => {
  ensureContextMenus();
});

chrome.runtime.onStartup.addListener(() => {
  ensureContextMenus();
});

function triggerManualOpenInTab(tabId, mode, options = {}) {
  if (typeof tabId !== "number") return;
  const payload = {
    type: "KEYPULSE_MANUAL_OPEN",
    mode,
    fromContextMenu: Boolean(options.fromContextMenu)
  };
  const sendOptions = typeof options.frameId === "number" ? { frameId: options.frameId } : undefined;
  chrome.tabs.sendMessage(tabId, payload, sendOptions, () => {
    // 忽略特殊页面（如 chrome://）未注入 content script 的错误
    void chrome.runtime.lastError;
  });
}

if (chrome.contextMenus) {
  chrome.contextMenus.onClicked.addListener((info, tab) => {
    if (!tab?.id) return;
    if (info.menuItemId === MENU_FILL_TOTP_ID) {
      triggerManualOpenInTab(tab.id, "totp", { frameId: info.frameId, fromContextMenu: true });
    } else if (info.menuItemId === MENU_FILL_CREDENTIALS_ID) {
      triggerManualOpenInTab(tab.id, "credentials", { frameId: info.frameId, fromContextMenu: true });
    }
  });
}

if (chrome.commands) {
  chrome.commands.onCommand.addListener((command) => {
    const mode =
      command === "open-keypulse-credentials"
        ? "credentials"
        : command === "open-keypulse-totp"
          ? "totp"
          : null;
    if (!mode) return;

    chrome.tabs.query({ active: true, currentWindow: true }, (tabs) => {
      const activeTab = tabs && tabs[0];
      if (!activeTab?.id) return;
      triggerManualOpenInTab(activeTab.id, mode, { fromContextMenu: false });
    });
  });
}

function sendToNativeHost(payload) {
  return new Promise((resolve) => {
    chrome.runtime.sendNativeMessage(NATIVE_HOST_NAME, payload, (response) => {
      if (chrome.runtime.lastError) {
        resolve({
          ok: false,
          hostMissing: true,
          state: "disconnected",
          error: chrome.runtime.lastError.message || "无法连接本地 Keypulse 服务"
        });
        return;
      }
      resolve(response || { ok: false, state: "locked", error: "本地 Keypulse 返回空响应" });
    });
  });
}

function resolveTopHost(sender) {
  if (sender?.tab?.url) {
    try {
      return new URL(sender.tab.url).hostname;
    } catch {
      return "";
    }
  }
  return "";
}

function resolveHost(message, sender) {
  return message.host || resolveTopHost(sender);
}

async function queryWithTopHostFallback(action, frameHost, topHost, extraPayload = {}) {
  const primary = await sendToNativeHost({
    action,
    host: frameHost,
    ...extraPayload
  });

  // 跨域 iframe 登录页（如 www.alipan.com 内嵌 passport.aliyundrive.com）：若 iframe 域名未命中，回退使用浏览器顶层地址栏域名匹配
  const shouldFallback =
    primary &&
    primary.ok &&
    topHost &&
    topHost !== frameHost &&
    (primary.matchedCount || 0) === 0;

  if (!shouldFallback) {
    return primary;
  }

  const fallback = await sendToNativeHost({
    action,
    host: topHost,
    ...extraPayload
  });
  if (fallback && fallback.ok && (fallback.matchedCount || 0) > 0) {
    return fallback;
  }
  return primary;
}

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (!message || typeof message !== "object") {
    return false;
  }

  if (message.type === "KEYPULSE_PING") {
    sendToNativeHost({ action: "ping" }).then(sendResponse);
    return true;
  }

  if (message.type === "KEYPULSE_UNLOCK") {
    sendToNativeHost({ action: "unlock" }).then(sendResponse);
    return true;
  }

  if (message.type === "KEYPULSE_QUERY") {
    const frameHost = resolveHost(message, sender);
    const topHost = resolveTopHost(sender);
    queryWithTopHostFallback("query", frameHost, topHost, { query: message.query || "" }).then(sendResponse);
    return true;
  }

  if (message.type === "KEYPULSE_QUERY_CREDENTIALS") {
    const frameHost = resolveHost(message, sender);
    const topHost = resolveTopHost(sender);
    queryWithTopHostFallback("query_credentials", frameHost, topHost).then(sendResponse);
    return true;
  }

  return false;
});
