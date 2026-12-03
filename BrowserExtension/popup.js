const statusEl = document.getElementById("status");
const descEl = document.getElementById("desc");
const setupBox = document.getElementById("setupBox");
const unlockBox = document.getElementById("unlockBox");
const unlockBtn = document.getElementById("unlockBtn");
const extIdEl = document.getElementById("extId");
const copyBtn = document.getElementById("copyBtn");

const extensionId = chrome.runtime.id;
extIdEl.textContent = extensionId;

copyBtn.addEventListener("click", async () => {
  try {
    await navigator.clipboard.writeText(extensionId);
    copyBtn.textContent = "已复制";
    setTimeout(() => {
      copyBtn.textContent = "复制 ID";
    }, 1500);
  } catch {
    copyBtn.textContent = "复制失败";
  }
});

unlockBtn.addEventListener("click", () => {
  chrome.runtime.sendMessage({ type: "KEYPULSE_UNLOCK" }, () => {
    window.close();
  });
});

chrome.runtime.sendMessage({ type: "KEYPULSE_PING" }, (response) => {
  if (chrome.runtime.lastError || !response || response.hostMissing) {
    statusEl.textContent = "未连接";
    statusEl.className = "status warn";
    descEl.textContent = "尚未授权当前浏览器扩展。打开 Keypulse 应用的「设置（⌘,）」添加下方扩展 ID 即可连接：";
    setupBox.style.display = "block";
    unlockBox.style.display = "none";
    return;
  }

  if (!response.ok) {
    if (response.state === "needs_setup") {
      statusEl.textContent = "未设置密码";
      statusEl.className = "status warn";
      descEl.textContent = "Keypulse 尚未设置主密码，设置主密码并解锁后即可使用自动填充功能。";
      unlockBtn.textContent = "打开 Keypulse 设置主密码";
    } else {
      statusEl.textContent = "已锁定";
      statusEl.className = "status warn";
      descEl.textContent = "Keypulse 当前处于锁定状态（或未运行），请先解锁主窗口后再使用自动填充。";
      unlockBtn.textContent = "打开 Keypulse 解锁";
    }
    unlockBox.style.display = "block";
    setupBox.style.display = "none";
    return;
  }

  statusEl.textContent = "已连接";
  statusEl.className = "status ok";
  descEl.textContent = "已安全连接本地 Keypulse。点击登录框（严格匹配域名）或 2FA 验证码框即可自动弹出列表并一键填入。";
  setupBox.style.display = "none";
  unlockBox.style.display = "none";
});
