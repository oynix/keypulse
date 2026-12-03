#!/usr/bin/env bash
set -euo pipefail

# 用法：
#   ./scripts/install_browser_host.sh <EXTENSION_ID_1> [EXTENSION_ID_2 ...]
# 示例：
#   ./scripts/install_browser_host.sh abcdefghijklmnopqrstuvwxyzabcdef
# 说明：
#   1. 编译 KeypulseNativeHost Release 二进制并安装到 ~/Library/Application Support/Keypulse/
#   2. 自动向 Chrome、Arc（及已安装的 Edge / Brave）写入 Native Messaging Host 清单

if [[ "$#" -lt 1 ]]; then
    echo "用法：$0 <扩展ID1> [扩展ID2 ...]"
    echo "提示：在 Chrome / Arc 中加载 BrowserExtension/ 后，点击扩展图标即可直接复制安装命令。"
    exit 1
fi

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
HOST_NAME="com.authenticator.keypulse.host"
INSTALL_DIR="$HOME/Library/Application Support/Keypulse"
HOST_BIN="$INSTALL_DIR/KeypulseNativeHost"

cd "$PROJECT_DIR"

echo "🔨 正在编译 KeypulseNativeHost (release)..."
swift build --disable-sandbox -c release --product KeypulseNativeHost
BIN_PATH="$(swift build --disable-sandbox -c release --show-bin-path)/KeypulseNativeHost"

if [[ ! -f "$BIN_PATH" ]]; then
    echo "❌ 未找到编译产物：$BIN_PATH"
    exit 1
fi

mkdir -p "$INSTALL_DIR"
cp "$BIN_PATH" "$HOST_BIN"
chmod 755 "$HOST_BIN"

# 构造 allowed_origins JSON 数组
ORIGINS_JSON=""
for ext_id in "$@"; do
    clean_id="$(echo "$ext_id" | tr -d '[:space:]')"
    if [[ -n "$clean_id" ]]; then
        if [[ -n "$ORIGINS_JSON" ]]; then
            ORIGINS_JSON+=$',\n'
        fi
        ORIGINS_JSON+="    \"chrome-extension://${clean_id}/\""
    fi
done

MANIFEST_CONTENT=$(cat <<EOF
{
  "name": "${HOST_NAME}",
  "description": "Keypulse Native Messaging Host for Chromium browsers",
  "path": "${HOST_BIN}",
  "type": "stdio",
  "allowed_origins": [
${ORIGINS_JSON}
  ]
}
EOF
)

# 默认始终为 Chrome 和 Arc 写入配置；若存在 Edge / Brave 配置目录则一并写入
TARGET_DIRS=(
    "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"
    "$HOME/Library/Application Support/Arc/User Data/NativeMessagingHosts"
)

if [[ -d "$HOME/Library/Application Support/Microsoft Edge" ]]; then
    TARGET_DIRS+=("$HOME/Library/Application Support/Microsoft Edge/NativeMessagingHosts")
fi
if [[ -d "$HOME/Library/Application Support/BraveSoftware/Brave-Browser" ]]; then
    TARGET_DIRS+=("$HOME/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts")
fi

for dir in "${TARGET_DIRS[@]}"; do
    mkdir -p "$dir"
    printf '%s\n' "$MANIFEST_CONTENT" > "$dir/${HOST_NAME}.json"
    echo "✅ 已注册：$dir/${HOST_NAME}.json"
done

echo ""
echo "🎉 注册完成！现在在 Chrome / Arc 中点击 Keypulse 扩展图标即可看到「已连接」。"
