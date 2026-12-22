# Gull 定制 ROADMAP

> 本项目进度快照源；同一事项只留一个当前状态，历史「下一步」不构成授权。

## 当前阶段

日常稳定底座（低维护）：定制版 Gull 已在 Mac mini 由 LaunchAgent `com.successli.gull` 以 `--headless` 无头常驻（`/Applications/Gull.app`，`:8789` / Tailscale Serve `:8446`，常驻约 70 MB 内存），手机端阅读与 Z-Library 搜书下载入库已真机验收通过；已发布首个自用版 GitHub Release `v3.4.3-custom.1`。

## 进行中

- Air 桌面端收尾：待 MacBook Air 亮屏补跑 `xcodebuild test`（`WebServerTests` / `ZLibServiceTests`）、桌面端 Z-Library 弹窗目视验收并清理临时 `git stash`（`pre-sync-20261221`）。

## 待办

- 纯日用与必要维护，不主动扩功能；按需跟进上游 `limboy/gull` 关键修复。

## 最近完成

- 2026-12-22 10:02：完成手机网页端首页减法与整体 UI/布局重构（`mobile.{html,css,js}`）：移除首页无反馈的 `AA` 排版按钮改为轻量单图标明暗切换，隐藏手机顶栏重复「找书」入口并将底栏「找书」改为云下载图标；手机端页头改为随滚动自然收起，排序按钮收归「全部书库」工具条；修复「继续阅读」与「最近阅读」第 1 本重复展示、移除首页多余的已下载摘要卡并压扁继续阅读卡片；瘦身手机阅读态顶栏移除重叠抽屉按钮；排版与分享弹窗全中文化并在手机端改为贴底上拉 Sheet，同时补齐封面 1px 内描边与弱化网格 `EPUB` 噪音；已重签部署至 Mac mini `/Applications/Gull.app` 并重启 `com.successli.gull`。
- 2026-12-21 20:40：完成 4 项手机端交互细化：移除顶栏滚动与点击正文自动隐藏（`#reader-top-bar` 常驻可见）；手机端「找书」改为普通层贴合底部导航栏上方，保留底栏随时切换并高亮当前 Tab；新增打开书籍滑入与返回书架退出/淡入动画（尊重 `prefers-reduced-motion`）；分享拉取原书时优先复用并写入 `Cache API`，下载完成即刻记入「已下载」记录与角标，分享弹窗同步识别离线/已下载原书状态。
- 2026-12-21 20:35：补充全端显式「返回首页」入口，阅读态顶栏新增独立 `首页` 胶囊按钮（桌面端与侧边栏折叠并列，手机端替代单纯 `<` 箭头），侧边栏与抽屉顶部 `Gull` 标题同步改为可点击回首页按钮。
- 2026-12-21 20:23：增强手机端阅读体验，新增「书架首页（继续阅读大卡 + 最近阅读横滑 + 全部书库网格/列表）」与「书架 / 最近 / 已下载 / 找书」4 栏底导；后端 `ReadingPosition` 增加向后兼容的可选 `lastReadAt` 时间戳并放行 PWA 静态路由（`/sw.js`、`/manifest.webmanifest`、`/icon.svg`）；基于 `IndexedDB + Cache API + Service Worker` 实现手机端一键离线缓存（正文、图片、封面、PDF）、占用空间统计、删除与断网阅读进度自动补传，并单列「已导出原书记录」区分系统导出与本机离线；同时修复后台/隐藏标签页下 `rAF` 挂起导致阅读进度停在 `0%` 的隐患。
- 2026-12-21 10:21（`3ce7112`、`d611d17`）：改造 `.github/workflows/release.yml` 为 `macos-26` 无公证 ad-hoc 打包发布链（`actions/checkout@v7`），云端发布首个自用版 GitHub Release `v3.4.3-custom.1`；配置 Mac mini 开机无头自启 LaunchAgent `com.successli.gull`；MacBook Air 对齐 `origin/main` 并覆盖安装新版 `/Applications/Gull.app`。
- 2026-12-21 09:57（`94f89c6`）：新增 `--headless` 无头纯后台模式（`AppDelegate.swift`）与手机／网页端 Z-Library 找书下载入库能力（`WebServer.swift` `/api/zlib/*` 含 SSRF 与目录白名单校验、`mobile.{html,css,js}` 找书弹窗与封面代理）；由 MacBook Air 编译 Release 包并零编译部署至 Mac mini `/Applications/Gull.app` 后台常驻运行，同步 Air 的 `zlib` CLI（v0.0.8）与认证态至 Mac mini。
- 2026-12-21 09:28（`157364c`）：提交并同步桌面端 `zlib` CLI 封装（`ZLibService.swift`、`ZLibSheetView.swift` 与 24 项 `ZLibServiceTests`）。
- 2026-12-06 23:26（`aeee2d7`）：优化全文搜索摘要截取（`SearchIndex.swift`）与内置 Web Server 缓存及 gzip 压缩，补充 `GullTests.swift` 回归测试。
- 2026-11-25 11:39（`9fa2f6d`）：支持书籍分享至微信与微信读书打开，修复网页端刷新丢失阅读进度；Air 41 本书与 25 条进度同步至 Mac mini `~/Books/gull-library/`，北辰卡片上线。
- 2026-11-22 23:14（`9cee1dd`）：基于 `v3.4.3` 新增一键开关内置 `:8789` Web Server 与仿原生无限滚动移动端网页阅读端，替代自研 Reading App。

## 最近验证

- 2026-12-22 10:02：完成 `node --check mobile.js` 与 `git diff --check` 零错误检查；Chrome CDP 模拟 `390×844` @2x 手机视口截图验收首页浅色／深色、阅读态顶栏（书名可用宽度 `117px`）、排版与分享底部 Sheet（贴底 `bottom=844px`、全中文）全部通过；同步重签 Mac mini `/Applications/Gull.app`（`codesign --verify --deep --strict` 通过）并重启 `com.successli.gull` 后，直连 `https://mac-mini.tail5bfd16.ts.net:8446/` 端到端核验通过（`scrollWidth=390`、`allShelfTop=540`、无重复第 1 本、控制台零错误，`/api/health` 43 本书，常驻 `0.0%` CPU / 约 `99 MB` 内存）。
- 2026-12-21 20:40：更新 `mobile.{css,js}` 并同步重签至 Mac mini `/Applications/Gull.app`；内置浏览器双 `390×750` 视口实测验收：「找书」打开后紧贴底部导航栏上方（`zlibBottom=692` / `tabBarTop=691`）且高亮「找书」，切到「已下载」自动收起；打开书籍触发 `.is-entering` 滑入动画，滚动 `2500px` 并点击正文后顶栏仍固定在 `top=0`、`transform: none`；触发下载原书后 `exportedHistory` 即刻写入并刷新 `share-offline-status`，控制台零错误。
- 2026-12-21 20:35：更新 `mobile.{html,css,js}` 并同步重签至 Mac mini `/Applications/Gull.app`；内置浏览器实测桌面阅读态与 `390×750` 手机阅读态顶栏均清晰显示 `首页` 按钮且零溢出（`371 / 371px`），桌面与手机端点击均即时回到书架首页、清空 `#book/...` hash，控制台零错误。
- 2026-12-21 20:23：Mac mini Release 构建（`-jobs 2`）零错误通过，`GullTests/WebServerTests` 7/7 全部通过（含新增 `positionLastReadAtAndOfflineRoutes`）；新版已覆盖部署至 Mac mini `/Applications/Gull.app` 并经 `com.successli.gull` 拉起，实测 `:8789` 与 Tailscale Serve `https://mac-mini.tail5bfd16.ts.net:8446/` 均正常返回 `/sw.js`（含 `Service-Worker-Allowed: /`）、`/manifest.webmanifest`、`/icon.svg`；内置浏览器完成桌面与双 390×750 手机视口截图验收：18 本历史进度书籍全部展示于「最近」视图，离线下载《三联生活周刊（2025年第22期）》全部 101 个资源（15.5 MB）写入 `IndexedDB + Cache API` 并在「已下载」清晰可管，重新打开阅读页毫秒级恢复至 `58%`（`scrollY=109412`）。待主人 iPhone 真机复测断网离线阅读与添加到主屏幕体验。
- 2026-12-21 10:43：主人手机真机经北辰「Gull 阅读（Mac mini）」（`https://mac-mini.tail5bfd16.ts.net:8446/`）实测「Z-Library 找书 → 下载入库 → 立即阅读」完整闭环通过；核对 Mac mini `/api/health` 书库数由 `41` 增至 `42`，`/api/zlib/profile` 实时更新为 `1 / 10`（剩余 `9`），`com.successli.gull` 无头常驻稳定在 `0.0%` CPU、约 `70 MB` 内存（0.9%）。
- 2026-12-21 09:57：MacBook Air 上 `xcodebuild` Release 构建与 `build-for-testing` 均零错误通过（Air 锁屏状态下 `test-without-building` 宿主挂起，待亮屏补跑）；Mac mini `/Applications/Gull.app` 以 `--headless` 启动成功（常驻约 97 MB 内存），实测 `/api/health`（`headless: true`、`booksCount: 41`）、`/api/zlib/status`、`/api/zlib/profile`（`0 / 10`）、`/api/zlib/search`、`/api/zlib/cover`（真实 JPEG 300x400）、SSRF 防护（400）与目录越界拦截（403）全部通过，内置浏览器打开弹窗搜索并截图视觉验收通过、控制台零错误，Tailscale Serve `:8446` 映射在线。
- 2026-12-21 03:40：`ZLibService` 与 `ZLibSheetView` 集成经 `xcodebuild build-for-testing` 与 Release 构建通过（零错误）；独立无头 Swift 实测纯函数断言、模拟下载落盘＋`LibraryStore` 根目录刷新、自动继承系统代理（`http://127.0.0.1:1082`）、真实 `checkProfile`（`0 / 10`）与真实 `search("人类简史", format: .epub)` 全部通过；因当前锁屏（`CGSSessionScreenIsLocked = true`），`xcodebuild test` GUI 宿主与界面目视验收待亮屏补验。
- 2026-12-06 23:26：本地构建与 `GullTests` 验证通过；Mac mini 与 Air `/Applications/Gull.app` 部署在线。
