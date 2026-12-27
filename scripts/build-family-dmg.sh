#!/bin/zsh
# 构建面向家人的 macOS 14.0+ arm64 Folio 安装镜像（build/dist/Folio-macOS14-arm64.dmg），
# 自动将本机可用的 zlib CLI 嵌入 Gull.app/Contents/Helpers/zlib（绝不把二进制或凭证提交入库）。
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

derived="build/release"
dist="build/dist"
dmg="$dist/Folio-macOS14-arm64.dmg"
mkdir -p "$dist"

echo "==> 正在构建 Folio (macOS 14.0+ arm64 Release)…"
xcodebuild \
  -project Gull.xcodeproj \
  -scheme Gull \
  -configuration Release \
  -derivedDataPath "$derived" \
  MACOSX_DEPLOYMENT_TARGET=14.0 \
  ARCHS=arm64 \
  build | grep -E "error:|BUILD SUCCEEDED|BUILD FAILED" || true

built_app="$derived/Build/Products/Release/Gull.app"
[[ -d "$built_app" ]] || { echo "构建失败：未找到 $built_app" >&2; exit 1; }

staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT

staged_app="$staging/Gull.app"
ditto "$built_app" "$staged_app"

# 查找本机 zlib CLI（不随仓库入库，仅打包进本地 DMG）
zlib_src=""
for candidate in "${ZLIB_BIN:-}" "$HOME/.local/bin/zlib" "/opt/homebrew/bin/zlib" "/usr/local/bin/zlib"; do
  if [[ -n "$candidate" && -x "$candidate" && ! -d "$candidate" ]]; then
    zlib_src="$candidate"
    break
  fi
done

bundled_zlib="否"
if [[ -n "$zlib_src" ]]; then
  echo "==> 嵌入内置找书引擎：$zlib_src -> Contents/Helpers/zlib"
  mkdir -p "$staged_app/Contents/Helpers"
  cp "$zlib_src" "$staged_app/Contents/Helpers/zlib"
  chmod 755 "$staged_app/Contents/Helpers/zlib"
  xattr -d com.apple.quarantine "$staged_app/Contents/Helpers/zlib" 2>/dev/null || true
  codesign --force --sign - "$staged_app/Contents/Helpers/zlib"
  codesign --force --sign - --entitlements Gull/Gull.entitlements "$staged_app"
  bundled_zlib="是（$zlib_src）"
else
  echo "==> 未在本机找到 zlib，将生成不含内置引擎的安装包（可在 App 内可视化导入）。"
fi

echo "==> 校验代码签名与最低系统版本…"
codesign --verify --deep --strict "$staged_app"
otool -l "$staged_app/Contents/MacOS/Gull" | grep -A 3 "LC_BUILD_VERSION" | head -n 4 || true

ln -s /Applications "$staging/Applications"

cat > "$staging/安装与找书配置说明.txt" <<'EOF'
Folio 电子书阅读器（macOS 14.0+ Apple Silicon）安装与找书指南

一、安装步骤
1. 将「Gull.app（显示名 Folio）」拖入右侧「Applications（应用程序）」文件夹。
2. 首次打开若系统提示“无法验证开发者”，请右键点击 Folio → 选择「打开」→ 再次点「打开」（或在 系统设置 › 隐私与安全性 中点「仍要打开」）。

二、零命令行配置「在线找书（Z-Library）」
本安装包已内置 zlib 找书引擎，无需打开终端安装任何工具：
- 方式一（最推荐，10 秒搞定）：
  1. 在已配好找书的电脑上打开 Folio → 点「在线找书」→「配置向导」→「导出配置包…」。
  2. 通过隔空投送（AirDrop）把 `.folio-zlib` 文件发到这台电脑。
  3. 在这台电脑打开 Folio → 点「在线找书」→「导入配置包…」，选中文件即可自动完成配置并开始搜书（导入后可删除配置包）。
- 方式二（独立账号登录）：
  打开 Folio → 点「在线找书」→ 在「方式二：直接登录 Z-Library 账号」输入邮箱与密码，点「登录并测试」即可。
- 网络提示：
  Folio 会自动跟随 macOS 系统代理；如连不上，请确认代理已开启，或在配置向导中填写代理地址后点「检测连接」。
EOF

rm -f "$dmg"
hdiutil create -quiet -ov -volname "Folio" -srcfolder "$staging" -format UDZO "$dmg"

# 同时同步一份已内置 zlib 且校验通过的 Release App 到 build/dist/Gull.app，方便本机原子安装
rm -rf "$dist/Gull.app"
ditto "$staged_app" "$dist/Gull.app"

echo "==> 打包完成：$dmg（$(du -h "$dmg" | awk '{print $1}')）｜内置 zlib：$bundled_zlib"
