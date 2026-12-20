# gull（Gull 电子书阅读器定制）项目规范

> GitHub 仓库：https://github.com/successli/gull （fork 自 `limboy/gull`）｜ 当前状态：日常稳定底座（低维护）｜ 独立仓库开发，跨项目总览在 `fuxi`。

## 项目定位与核心功能

基于上游 `limboy/gull` 二次定制的原生 macOS 电子书阅读器（Swift 6 + AppKit + SwiftUI，macOS 26+ arm64），作为自用主力电子书客户端并替代已停用的自研 Reading App。

- 桌面原生阅读：本地书库扫描、EPUB/PDF 解析与高亮批注、全文搜索索引与摘要截取。
- 内置手机网页阅读服务（`:8789`）：一键开关的 `NWListener` HTTP 服务器（`Gull/App/WebServer.swift`），提供仿原生无限滚动移动端阅读页（`Gull/Resources/Web/mobile.{html,css,js}`）、gzip 压缩与缓存，支持双机经 Tailscale Serve `:8446` 供手机访问。
- 跨端协作增强：支持书籍分享至微信／微信读书打开，并具备网页端刷新防进度覆盖保护。

## 核心目录结构

```text
gull/
├── Gull/
│   ├── App/           # 应用入口、设置窗口、Sparkle 更新与内置 WebServer.swift（:8789）
│   ├── Model/         # 书库扫描、封面、高亮存储、阅读设置与全文搜索索引 SearchIndex.swift
│   ├── Parsing/       # 电子书格式解析
│   ├── Reader/        # PDF / WebView 阅读控制器与自定义 Scheme
│   ├── Views/         # 侧边栏、窗口视图与书库界面
│   └── Resources/Web/ # 手机端网页阅读资源（mobile.html / mobile.css / mobile.js）
├── GullTests/         # 单元测试（含全文搜索与 WebServer 缓存回归测试）
├── project.yml        # XcodeGen 工程配置（Swift 6、macOS 26.0、arm64、Sparkle）
└── scripts/           # Release 打包脚本（build-release.sh / release.sh）
```

## 文档与进度入口

- 上游说明：`README.md`
- 定制进度与验证快照：`ROADMAP.md`
- 跨项目状态与双机服务说明：`/Users/successli/SourceCode/fuxi/content/projects/status.md`、`/Users/successli/SourceCode/fuxi/system/integrations/services.md`

## 约定与注意事项

- 上游协作：定制改动集中维护在 `WebServer.swift`、`SearchIndex.swift`、`Resources/Web/` 与最小 UI 接入点，便于后续同步 `upstream`（`limboy/gull`）。
- 端口与双机落位：内置 Web Server 固定使用 `:8789`（避开 fuxi `:8788`、PlantUML `:8790`），Mac mini 与 MacBook Air 均装至 `/Applications/Gull.app` 并经 Tailscale Serve `:8446` 暴露给 tailnet；两机书库（如 mini `~/Books/gull-library/`）与阅读进度各自维护。
- 本地构建：使用完整 Xcode（若 `xcode-select` 指向 CommandLineTools，则显式加 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`）；无 Developer ID 凭据时走 ad-hoc 签名，不走上游 Sparkle 公证发布链。

## 项目红线

- 严禁向 `upstream`（`limboy/gull`）执行 push；个人定制仅推送至 fork `origin`（`successli/gull`），且推前须有明确授权。
- 不将真实书库文件、个人阅读进度或 Apple 签名密钥提交入库。
- 覆盖安装 `/Applications/Gull.app` 前先退出正在运行的 Gull 进程，避免数据文件写冲突。

## 常用命令与验证

构建与运行单元测试：

```bash
xcodebuild -project Gull.xcodeproj -scheme Gull -configuration Debug test
```

本地 Release 构建（产出 `.app`）：

```bash
xcodebuild -project Gull.xcodeproj -scheme Gull -configuration Release -derivedDataPath build/release build
```

内置 Web Server 健康检查（启动 App 并开启网页服务后）：

```bash
curl -fsS http://127.0.0.1:8789/ | head -n 5
```
