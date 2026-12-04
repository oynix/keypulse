#!/usr/bin/env bash
set -euo pipefail

# 用法：
#   ./scripts/build_app.sh [arm64|x86_64|universal] [输出目录，默认 dist] [版本号，默认自动读取最新 Git Tag]
ARCH="${1:-arm64}"
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Keypulse"
DIST_DIR="${2:-$PROJECT_DIR/dist}"
if [[ "$DIST_DIR" != /* ]]; then
    DIST_DIR="$PROJECT_DIR/$DIST_DIR"
fi

# 版本号优先级：第 3 个参数 > 环境变量 APP_VERSION > 最新 Git Tag（去掉 v 前缀）> 1.0.0
if [[ -n "${3:-}" ]]; then
    APP_VERSION="$3"
elif [[ -z "${APP_VERSION:-}" ]]; then
    GIT_TAG="$(git -C "$PROJECT_DIR" describe --tags --abbrev=0 2>/dev/null || true)"
    APP_VERSION="${GIT_TAG#v}"
    APP_VERSION="${APP_VERSION:-1.0.0}"
fi
APP_BUILD="${APP_BUILD:-$(git -C "$PROJECT_DIR" rev-list --count HEAD 2>/dev/null || echo 1)}"

APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ICON_PNG="$PROJECT_DIR/Assets/AppIcon.png"
ICONSET_DIR="$DIST_DIR/AppIcon.iconset"
ICNS_PATH="$RESOURCES_DIR/AppIcon.icns"

cd "$PROJECT_DIR"

HOST_BIN_NAME="KeypulseNativeHost"

build_single_arch() {
    local target_arch="$1"
    echo "🔨 正在编译 Release 版本 ($target_arch)..." >&2
    swift build --disable-sandbox -c release --arch "$target_arch" >&2
    local bin_dir
    bin_dir="$(swift build --disable-sandbox -c release --arch "$target_arch" --show-bin-path)"
    if [[ ! -f "$bin_dir/${APP_NAME}" || ! -f "$bin_dir/${HOST_BIN_NAME}" ]]; then
        echo "❌ 未找到编译产物：$bin_dir" >&2
        exit 1
    fi
    echo "$bin_dir"
}

# 若尚未准备自定义图标，自动生成默认 1024x1024 图标
if [[ ! -f "$ICON_PNG" ]]; then
    echo "🎨 未找到 Assets/AppIcon.png，正在生成默认应用图标..."
    swift "$PROJECT_DIR/scripts/generate_icon.swift" "$ICON_PNG"
fi

rm -rf "$APP_BUNDLE" "$ICONSET_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$ICONSET_DIR"

case "$ARCH" in
    arm64|x86_64)
        BIN_DIR="$(build_single_arch "$ARCH")"
        cp "$BIN_DIR/$APP_NAME" "$MACOS_DIR/$APP_NAME"
        cp "$BIN_DIR/$HOST_BIN_NAME" "$MACOS_DIR/$HOST_BIN_NAME"
        ;;
    universal)
        ARM64_DIR="$(build_single_arch arm64)"
        X86_64_DIR="$(build_single_arch x86_64)"
        echo "🧬 正在合并 Universal Binary (arm64 + x86_64)..."
        lipo -create "$ARM64_DIR/$APP_NAME" "$X86_64_DIR/$APP_NAME" -output "$MACOS_DIR/$APP_NAME"
        lipo -create "$ARM64_DIR/$HOST_BIN_NAME" "$X86_64_DIR/$HOST_BIN_NAME" -output "$MACOS_DIR/$HOST_BIN_NAME"
        ;;
    *)
        echo "❌ 不支持的架构参数：$ARCH（可选：arm64、x86_64、universal）"
        exit 1
        ;;
esac

echo "📦 正在打包 ${APP_NAME}.app ($ARCH)..."

# 内置 Chromium 浏览器扩展源码到 Resources/BrowserExtension，便于应用内一键释放安装与同步升级
if [[ -d "$PROJECT_DIR/BrowserExtension" ]]; then
    echo "🧩 正在内置 BrowserExtension (版本 $APP_VERSION)..."
    EXT_DEST="$RESOURCES_DIR/BrowserExtension"
    rm -rf "$EXT_DEST"
    cp -R "$PROJECT_DIR/BrowserExtension" "$EXT_DEST"
    find "$EXT_DEST" -name ".DS_Store" -delete
    python3 -c '
import json, sys
path = sys.argv[1]
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)
data["version"] = sys.argv[2]
with open(path, "w", encoding="utf-8") as f:
    json.dump(data, f, ensure_ascii=False, indent=2)
    f.write("\n")
' "$EXT_DEST/manifest.json" "$APP_VERSION"
fi

# 使用 macOS 自带的 sips 生成多分辨率 PNG，再打包为标准 AppIcon.icns
echo "🖼️  正在生成 AppIcon.icns..."
for size in 16 32 128 256 512; do
    double_size=$((size * 2))
    sips -z "$size" "$size" -s format png "$ICON_PNG" --out "$ICONSET_DIR/icon_${size}x${size}.png" >/dev/null
    sips -z "$double_size" "$double_size" -s format png "$ICON_PNG" --out "$ICONSET_DIR/icon_${size}x${size}@2x.png" >/dev/null
done

if ! iconutil -c icns "$ICONSET_DIR" -o "$ICNS_PATH" 2>/dev/null; then
    python3 - "$ICONSET_DIR" "$ICNS_PATH" << 'PYEOF'
import os, struct, sys

iconset_dir, icns_path = sys.argv[1], sys.argv[2]
mapping = [
    (b"icp4", "icon_16x16.png"),
    (b"ic11", "icon_16x16@2x.png"),
    (b"icp5", "icon_32x32.png"),
    (b"ic12", "icon_32x32@2x.png"),
    (b"ic07", "icon_128x128.png"),
    (b"ic13", "icon_128x128@2x.png"),
    (b"ic08", "icon_256x256.png"),
    (b"ic14", "icon_256x256@2x.png"),
    (b"ic09", "icon_512x512.png"),
    (b"ic10", "icon_512x512@2x.png"),
]
chunks = bytearray()
for ostype, filename in mapping:
    with open(os.path.join(iconset_dir, filename), "rb") as f:
        data = f.read()
    chunks += ostype + struct.pack(">I", len(data) + 8) + data

with open(icns_path, "wb") as f:
    f.write(b"icns" + struct.pack(">I", len(chunks) + 8) + chunks)
PYEOF
fi
rm -rf "$ICONSET_DIR"

cat > "$CONTENTS_DIR/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>Keypulse</string>
    <key>CFBundleExecutable</key>
    <string>Keypulse</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.authenticator.keypulse</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Keypulse</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD}</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

# 对整个 .app Bundle 进行 Ad-hoc 签名（尤其是 lipo 合并 universal 后必须重新签名）
echo "✍️  正在进行 Ad-hoc 代码签名..."
codesign --force --deep --sign - "$APP_BUNDLE"

# 刷新 Bundle 时间戳，帮助 Finder / Dock 立即刷新图标缓存
touch "$APP_BUNDLE"

echo "✅ 打包完成：$APP_BUNDLE"
lipo -info "$MACOS_DIR/$APP_NAME"
echo "👉 运行方式：open \"$APP_BUNDLE\""
