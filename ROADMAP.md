# Gull 定制 ROADMAP

> 本项目进度快照源；同一事项只留一个当前状态，历史「下一步」不构成授权。

## 当前阶段

日常稳定底座（低维护）：定制版 Gull 已在 Mac mini 由 LaunchAgent `com.successli.gull` 以 `--headless` 无头常驻（`/Applications/Gull.app`，`:8789` / Tailscale Serve `:8446`，常驻约 70 MB 内存），手机端阅读与 Z-Library 搜书下载入库已真机验收通过；已发布首个自用版 GitHub Release `v3.4.3-custom.1`。

## 进行中

- Air 桌面端收尾：待 MacBook Air 亮屏补跑 `xcodebuild test`（`WebServerTests` / `ZLibServiceTests`）、桌面端 Z-Library 弹窗目视验收并清理临时 `git stash`（`pre-sync-20261221`）。

## 待办

- 纯日用与必要维护，不主动扩功能；按需跟进上游 `limboy/gull` 关键修复。

## 最近完成

- 2026-12-21 10:21（`3ce7112`、`d611d17`）：改造 `.github/workflows/release.yml` 为 `macos-26` 无公证 ad-hoc 打包发布链（`actions/checkout@v7`），云端发布首个自用版 GitHub Release `v3.4.3-custom.1`；配置 Mac mini 开机无头自启 LaunchAgent `com.successli.gull`；MacBook Air 对齐 `origin/main` 并覆盖安装新版 `/Applications/Gull.app`。
- 2026-12-21 09:57（`94f89c6`）：新增 `--headless` 无头纯后台模式（`AppDelegate.swift`）与手机／网页端 Z-Library 找书下载入库能力（`WebServer.swift` `/api/zlib/*` 含 SSRF 与目录白名单校验、`mobile.{html,css,js}` 找书弹窗与封面代理）；由 MacBook Air 编译 Release 包并零编译部署至 Mac mini `/Applications/Gull.app` 后台常驻运行，同步 Air 的 `zlib` CLI（v0.0.8）与认证态至 Mac mini。
- 2026-12-21 09:28（`157364c`）：提交并同步桌面端 `zlib` CLI 封装（`ZLibService.swift`、`ZLibSheetView.swift` 与 24 项 `ZLibServiceTests`）。
- 2026-12-06 23:26（`aeee2d7`）：优化全文搜索摘要截取（`SearchIndex.swift`）与内置 Web Server 缓存及 gzip 压缩，补充 `GullTests.swift` 回归测试。
- 2026-11-25 11:39（`9fa2f6d`）：支持书籍分享至微信与微信读书打开，修复网页端刷新丢失阅读进度；Air 41 本书与 25 条进度同步至 Mac mini `~/Books/gull-library/`，北辰卡片上线。
- 2026-11-22 23:14（`9cee1dd`）：基于 `v3.4.3` 新增一键开关内置 `:8789` Web Server 与仿原生无限滚动移动端网页阅读端，替代自研 Reading App。

## 最近验证

- 2026-12-21 10:43：主人手机真机经北辰「Gull 阅读（Mac mini）」（`https://mac-mini.tail5bfd16.ts.net:8446/`）实测「Z-Library 找书 → 下载入库 → 立即阅读」完整闭环通过；核对 Mac mini `/api/health` 书库数由 `41` 增至 `42`，`/api/zlib/profile` 实时更新为 `1 / 10`（剩余 `9`），`com.successli.gull` 无头常驻稳定在 `0.0%` CPU、约 `70 MB` 内存（0.9%）。
- 2026-12-21 09:57：MacBook Air 上 `xcodebuild` Release 构建与 `build-for-testing` 均零错误通过（Air 锁屏状态下 `test-without-building` 宿主挂起，待亮屏补跑）；Mac mini `/Applications/Gull.app` 以 `--headless` 启动成功（常驻约 97 MB 内存），实测 `/api/health`（`headless: true`、`booksCount: 41`）、`/api/zlib/status`、`/api/zlib/profile`（`0 / 10`）、`/api/zlib/search`、`/api/zlib/cover`（真实 JPEG 300x400）、SSRF 防护（400）与目录越界拦截（403）全部通过，内置浏览器打开弹窗搜索并截图视觉验收通过、控制台零错误，Tailscale Serve `:8446` 映射在线。
- 2026-12-21 03:40：`ZLibService` 与 `ZLibSheetView` 集成经 `xcodebuild build-for-testing` 与 Release 构建通过（零错误）；独立无头 Swift 实测纯函数断言、模拟下载落盘＋`LibraryStore` 根目录刷新、自动继承系统代理（`http://127.0.0.1:1082`）、真实 `checkProfile`（`0 / 10`）与真实 `search("人类简史", format: .epub)` 全部通过；因当前锁屏（`CGSSessionScreenIsLocked = true`），`xcodebuild test` GUI 宿主与界面目视验收待亮屏补验。
- 2026-12-06 23:26：本地构建与 `GullTests` 验证通过；Mac mini 与 Air `/Applications/Gull.app` 部署在线。
