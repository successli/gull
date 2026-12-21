# Gull 定制 ROADMAP

> 本项目进度快照源；同一事项只留一个当前状态，历史「下一步」不构成授权。

## 当前阶段

日常稳定底座（低维护，当前 `origin/main` `aeee2d7`）：定制版 Gull 已部署至 MacBook Air 与 Mac mini `/Applications/Gull.app`，内置 `:8789` Web Server 并经 Tailscale Serve `:8446` 对外提供 tailnet 手机端阅读。

## 进行中

- 桌面端集成 `zlib` CLI 搜索与下载入库：代码、`ZLibServiceTests`（24 项）及 Release 打包已完成，待亮屏完成 GUI 界面目视验收、`xcodebuild test` 宿主运行与覆盖安装 `/Applications/Gull.app`。
- 待手机真机经 `https://mac-mini.tail5bfd16.ts.net:8446/` 完整验收 Mac mini 41 本书与阅读进度。

## 待办

- 纯日用与必要维护，不主动扩功能；按需跟进上游 `limboy/gull` 关键修复。

## 最近完成

- 2026-12-06 23:26（`aeee2d7`）：优化全文搜索摘要截取（`SearchIndex.swift`）与内置 Web Server 缓存及 gzip 压缩，补充 `GullTests.swift` 回归测试。
- 2026-11-25 11:39（`9fa2f6d`）：支持书籍分享至微信与微信读书打开，修复网页端刷新丢失阅读进度；Air 41 本书与 25 条进度同步至 Mac mini `~/Books/gull-library/`，北辰卡片上线。
- 2026-11-22 23:14（`9cee1dd`）：基于 `v3.4.3` 新增一键开关内置 `:8789` Web Server 与仿原生无限滚动移动端网页阅读端，替代自研 Reading App。

## 最近验证

- 2026-12-21 03:40：`ZLibService` 与 `ZLibSheetView` 集成经 `xcodebuild build-for-testing` 与 Release 构建通过（零错误）；独立无头 Swift 实测纯函数断言、模拟下载落盘＋`LibraryStore` 根目录刷新、自动继承系统代理（`http://127.0.0.1:1082`）、真实 `checkProfile`（`0 / 10`）与真实 `search("人类简史", format: .epub)` 全部通过；因当前锁屏（`CGSSessionScreenIsLocked = true`），`xcodebuild test` GUI 宿主与界面目视验收待亮屏补验。
- 2026-12-06 23:26：本地构建与 `GullTests` 验证通过；Mac mini 与 Air `/Applications/Gull.app` 部署在线。
