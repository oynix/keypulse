const NATIVE_HOST_NAME = "com.authenticator.keypulse.host";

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

function resolveHost(message, sender) {
  if (message.host) return message.host;
  if (sender?.tab?.url) {
    try {
      return new URL(sender.tab.url).hostname;
    } catch {
      return "";
    }
  }
  return "";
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
    sendToNativeHost({
      action: "query",
      host: resolveHost(message, sender),
      query: message.query || ""
    }).then(sendResponse);
    return true;
  }

  if (message.type === "KEYPULSE_QUERY_CREDENTIALS") {
    sendToNativeHost({
      action: "query_credentials",
      host: resolveHost(message, sender)
    }).then(sendResponse);
    return true;
  }

  return false;
});
