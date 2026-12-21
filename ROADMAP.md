# Gull 定制 ROADMAP

> 本项目进度快照源；同一事项只留一个当前状态，历史「下一步」不构成授权。

## 当前阶段

日常稳定底座（低维护）：定制版 Gull 已在 Mac mini 以 `--headless` 无头后台部署至 `/Applications/Gull.app`，内置 `:8789` Web Server（含手机网页端 Z-Library 找书下载）并经 Tailscale Serve `:8446` 对外提供 tailnet 手机端阅读；MacBook Air 保留桌面端构建待亮屏补验。

## 进行中

- 桌面端与手机端 `zlib` 集成收尾：Air 端待亮屏补完 `xcodebuild test` 宿主测试、桌面端 GUI 目视验收与覆盖安装 `/Applications/Gull.app`；手机真机经 `https://mac-mini.tail5bfd16.ts.net:8446/` 实测一次真实下载入库并点击「立即阅读」以及核对 Mac mini 41 本书与阅读进度。

## 待办

- 纯日用与必要维护，不主动扩功能；按需跟进上游 `limboy/gull` 关键修复。

## 最近完成

- 2026-12-21 09:57：新增 `--headless` 无头纯后台模式（`AppDelegate.swift`）与手机／网页端 Z-Library 找书下载入库能力（`WebServer.swift` `/api/zlib/*` 含 SSRF 与目录白名单校验、`mobile.{html,css,js}` 找书弹窗与封面代理）；由 MacBook Air 编译 Release 包并零编译部署至 Mac mini `/Applications/Gull.app` 后台常驻运行，同步 Air 的 `zlib` CLI（v0.0.8）与认证态至 Mac mini。
- 2026-12-21 09:28（`157364c`）：提交并同步桌面端 `zlib` CLI 封装（`ZLibService.swift`、`ZLibSheetView.swift` 与 24 项 `ZLibServiceTests`）。
- 2026-12-06 23:26（`aeee2d7`）：优化全文搜索摘要截取（`SearchIndex.swift`）与内置 Web Server 缓存及 gzip 压缩，补充 `GullTests.swift` 回归测试。
- 2026-11-25 11:39（`9fa2f6d`）：支持书籍分享至微信与微信读书打开，修复网页端刷新丢失阅读进度；Air 41 本书与 25 条进度同步至 Mac mini `~/Books/gull-library/`，北辰卡片上线。
- 2026-11-22 23:14（`9cee1dd`）：基于 `v3.4.3` 新增一键开关内置 `:8789` Web Server 与仿原生无限滚动移动端网页阅读端，替代自研 Reading App。

## 最近验证

- 2026-12-21 09:57：MacBook Air 上 `xcodebuild` Release 构建与 `build-for-testing` 均零错误通过（Air 锁屏状态下 `test-without-building` 宿主挂起，待亮屏补跑）；Mac mini `/Applications/Gull.app` 以 `--headless` 启动成功（常驻约 97 MB 内存），实测 `/api/health`（`headless: true`、`booksCount: 41`）、`/api/zlib/status`、`/api/zlib/profile`（`0 / 10`）、`/api/zlib/search`、`/api/zlib/cover`（真实 JPEG 300x400）、SSRF 防护（400）与目录越界拦截（403）全部通过，内置浏览器打开弹窗搜索并截图视觉验收通过、控制台零错误，Tailscale Serve `:8446` 映射在线。
- 2026-12-21 03:40：`ZLibService` 与 `ZLibSheetView` 集成经 `xcodebuild build-for-testing` 与 Release 构建通过（零错误）；独立无头 Swift 实测纯函数断言、模拟下载落盘＋`LibraryStore` 根目录刷新、自动继承系统代理（`http://127.0.0.1:1082`）、真实 `checkProfile`（`0 / 10`）与真实 `search("人类简史", format: .epub)` 全部通过；因当前锁屏（`CGSSessionScreenIsLocked = true`），`xcodebuild test` GUI 宿主与界面目视验收待亮屏补验。
- 2026-12-06 23:26：本地构建与 `GullTests` 验证通过；Mac mini 与 Air `/Applications/Gull.app` 部署在线。
