#!/bin/zsh
# 构建面向家人的 macOS 14.0+ arm64 Folio 纯原生安装镜像（build/dist/Folio-macOS14-arm64.dmg），
# 纯 Swift 内置 Z-Library EAPI 找书引擎，零外部二进制依赖。
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

derived="build/release"
dist="build/dist"
dmg="$dist/Folio-macOS14-arm64.dmg"
mkdir -p "$dist"

echo "==> 正在构建 Folio (macOS 14.0+ arm64 Release，纯原生引擎)…"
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
Folio 已纯原生内置 Z-Library 找书引擎（支持实时下载进度、书籍详情与读者书评，无需安装任何外部工具）：
- 方式一（最推荐，10 秒搞定）：
  1. 在已配好找书的电脑上打开 Folio → 点「在线找书」→「配置向导」→「导出配置包…」。
  2. 通过隔空投送（AirDrop）把 `.folio-zlib` 文件发到这台电脑。
  3. 在这台电脑打开 Folio → 点「在线找书」→「导入配置包…」，选中文件即可自动完成配置并开始搜书（导入后可删除配置包）。
- 方式二（独立账号登录 / Cookie 导入）：
  打开 Folio → 点「在线找书」→ 在「方式二」直接输入 Z-Library 邮箱密码登录，或点击「导入浏览器 Cookie…」导入 Netscape 格式 Cookie 文件。
- 网络提示：
  Folio 会自动跟随 macOS 系统代理；如连不上，请确认代理已开启，或在配置向导中填写代理地址、点「检测并使用」切换镜像域名。
EOF

rm -f "$dmg"
hdiutil create -quiet -ov -volname "Folio" -srcfolder "$staging" -format UDZO "$dmg"

# 同时同步一份已校验的 Release App 到 build/dist/Gull.app，方便本机或局域网原子安装
rm -rf "$dist/Gull.app"
ditto "$staged_app" "$dist/Gull.app"

echo "==> 打包完成：$dmg（$(du -h "$dmg" | awk '{print $1}')）｜纯原生 Swift EAPI 引擎"
