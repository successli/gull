# Gull 定制 ROADMAP

> 本项目进度快照源；同一事项只留一个当前状态，历史「下一步」不构成授权。

## 当前阶段

日常稳定底座（低维护）：定制版 Gull 已在 Mac mini 由 LaunchAgent `com.successli.gull` 以 `--headless` 无头常驻（`/Applications/Gull.app`，`:8789` / Tailscale Serve `:8446`，常驻约 70 MB 内存），手机端阅读与 Z-Library 搜书下载入库已真机验收通过；已发布首个自用版 GitHub Release `v3.4.3-custom.1`。

## 进行中

- Air 桌面端收尾：待 MacBook Air 亮屏补跑 `xcodebuild test`（`WebServerTests` / `ZLibServiceTests`）、桌面端 Z-Library 弹窗目视验收并清理临时 `git stash`（`pre-sync-20261221`）。

## 待办

- 纯日用与必要维护，不主动扩功能；按需跟进上游 `limboy/gull` 关键修复。

## 最近完成

- 2026-12-27 21:19：完成 **Folio 桌面端「极简纯净全鼠标版」改造与 `macOS 14.0+` 向下兼容打包**（面向家人日常高频阅读，完整保留 `--headless` 手机端服务）：① 新增 `Compatibility.swift` 跨版本适配层并将工程部署目标降至 `macOS 14.0`（arm64），禁用 Sparkle 自动拉取上游更新防止覆盖定制版；② 彻底移除桌面端所有高亮入口（工具栏、右键、菜单、面板），默认隐藏工具栏「网页服务／Z-Library」（收归设置页折叠「高级选项」），全桌面界面简体中文化；③ 新增高颜值封面书架首页 `LibraryHomeView.swift`（继续阅读大卡、全书库即时搜索、全部／在读／收藏／已读完筛选、封面网格与列表切换、单本／多本电子书一键导入与拖拽导入、新建分类／移动分类／改名／安全移至废纸篓全鼠标菜单），侧边栏补齐「我的书架」入口、「最近阅读」与实时进度百分比；④ 上线工具栏实时「外观与主题」弹出卡片，新增 6 套浅色简洁主题（纯白／暖米／羊皮纸／淡青／晨雾／浅樱）＋ 4 套柔和深色主题（柔墨／深炭／松烟／静夜）、苹方／宋体／楷体／冬青黑中文字体、13--26 pt 步进字号、版心宽、首行缩进与两端对齐；⑤ 强化全鼠标阅读与搜索（翻页模式左右边缘点击与悬浮 `‹ / ›` 按钮、底部柔和鼠标控制条切章／切模式／专注收侧栏、书内搜索结果统计与鼠标「上一处／下一处」跳转、长目录筛选），并打包 `build/dist/Folio-macOS14-arm64.dmg`。

- 2026-12-22 16:10：为 Folio 新增**微信读书风格 3D 封面原地展开翻书进阅读页动效**与**前后端结构化定位日志**（`WebServer.swift`＋`mobile.{css,js}`＋`sw.js` 升至 `gull-shell-v5`）：① 点击书架封面卡时原地测量坐标并创建 3D 书本层（`.folio-book-launch`），封面绕左书脊轴先轻掀再彻底翻开露出当前主题纸面与正文（与真实加载并行，慢书自动展示纸面标题加载条，加载失败则优雅合回原封面；返回书架改为柔和微缩淡出）；② `WebServer.swift` 新增直写 `stderr`（`~/Library/Logs/gull-headless.err.log`）的结构化 `[FolioWeb]` 错误／慢请求／`POST /api/client-log` 前端错误日志；`mobile.js` 补齐 `Load failed` 等常见错误的中文翻译、瞬时网络断开自动重试一次与 `window.__folioDiagLogs` 诊断队列；已重编部署至 Mac mini `/Applications/Gull.app` 并重启 `com.successli.gull`（未提交／未推送）。
- 2026-12-22 15:49：为 Folio 网页／手机阅读端新增克制微动效体系（`mobile.css`＋`mobile.js`＋`sw.js` 升至 `gull-shell-v4`）：封面卡与继续阅读大卡悬停轻浮与按压回弹、书架 Tab 与网格／列表切换轻淡入及前 10 张封面轻错峰浮现、按钮／底导图标微弹与明暗切换图标旋转、进度条宽度平滑过渡、Toast 弹性浮起淡出、桌面 Popover 缩放淡入与高亮跳转定位脉冲，全程尊重 `prefers-reduced-motion`；已重签部署至 Mac mini `/Applications/Gull.app` 并重启 `com.successli.gull`（未提交／未推送）。
- 2026-12-22 15:36：完成轻量品牌改名为 **Folio**（零数据丢失，保留底层 `me.limboy.gull` Bundle ID、书库路径、LaunchAgent 与手机离线缓存键名）：同步更新 macOS App 显示名与界面（`Info.plist` `CFBundleDisplayName`、`MainMenu.swift`、`AboutWindow.swift`、`WindowViews.swift`、`ZLibSheetView.swift`、`WebServer.swift` `/api/health`）、手机网页端与 PWA（`mobile.html`、`manifest.webmanifest`、`icon.svg`、`reader.html`、`mobile.js` 提示文案、`sw.js` 外壳缓存升至 `gull-shell-v2` 并保留 `gull-book-assets-v1`），以及北辰服务卡片（`beichen/services.json` `Folio 阅读`）；已于 Mac mini Release 重编并覆盖部署 `/Applications/Gull.app` 重启 `com.successli.gull`（未提交／未推送）。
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

- 2026-12-27 21:19：`node --check Gull/Resources/Web/reader.js` 与 `git diff --check` 零错误；`xcodebuild` `macOS 14.0` arm64 Release 构建零错误通过、`GullTests` 52/52 测试通过（1.53s）；`otool -l` 确认 `LC_BUILD_VERSION minos 14.0`、`Info.plist` 确认 `LSMinimumSystemVersion=14.0` / `CFBundleDisplayName=Folio` / `SUEnableAutomaticChecks=NO`；产出 `build/dist/Folio-macOS14-arm64.dmg`（5.7 MB，`codesign --verify --deep --strict` 通过）；独立只读盲审（Claude `glm-5.4[1m]`）确认零 critical/high 并已修复翻页热区遮挡、移动分类闪切／独立窗口跟随、macOS 14 顶距兜底与书架视图记忆 4 项问题；Mac mini 线上无头服务 `:8789/api/health` 保持正常（43 本书）。边界：MacBook Air 与老婆 macOS 14/15 实机安装目视验收待主人装机后复核。

- 2026-12-22 16:10：Mac mini `-jobs 2` Release 编译（25s）通过、`codesign --verify --deep --strict` 通过并重启 `com.successli.gull`（`/sw.js` 升至 `gull-shell-v5`）；内置 WebKit 浏览器实测：① 点击书架封面触发 `.folio-book-launch`（`is-expanding` → 3D 翻开 → 无缝进入《三联生活周刊》89,087 字正文并彻底清理过渡层，截图目视验收通过）；② 点击「首页」柔和微缩返回书架无残留；③ 点击异常书《Make Time》（`d45485e57fa1e930`）验证失败后封面自动合回、弹出中文提示「打开失败：书籍文件损坏或格式异常（非标准 EPUB）」，同时在 `~/Library/Logs/gull-headless.err.log` 实测落盘 3 条带北京时间与书名／错误详情的 `[FolioWeb]` 服务端与客户端诊断日志。边界：未提交／未推送，手机真机体验待主人复核。
- 2026-12-22 15:49：`node --check mobile.js sw.js` 与 `git diff --check` 通过；同步 Web 资源重签 `/Applications/Gull.app`（`codesign --verify --deep --strict` 通过）并重启 `com.successli.gull`，`/sw.js` 返回 `gull-shell-v4`；内置 WebKit 浏览器实测全链路动效并截深色模式图目视复验：提前捕获并修复了 `loading="lazy"` 封面图 `opacity: 0` 卡空白框与 `color-mix()` 顶栏／侧栏主题异步闪烁两个 WebKit 真机问题，修复后 52 张封面全部锐利渲染、深浅色全区域瞬间同步切换、Tab 切回 10 张错峰入场、列表／网格切换、Toast 弹性显现并自动消隐、控制台零报错。边界：未提交／未推送，手机真机与 macOS 桌面端 SwiftUI 动画未改动。
- 2026-12-22 15:36：Mac mini `-jobs 2` Release 构建零错误通过（31s），停止旧进程后覆盖部署 `/Applications/Gull.app` 且 `codesign --verify --deep --strict` 通过，`CFBundleDisplayName` 确认为 `Folio`；重启 `com.successli.gull` 后 `:8789/api/health` 与 Tailscale Serve `https://mac-mini.tail5bfd16.ts.net:8446/api/health` 均返回 `app: "Folio"`、`booksCount: 43`、`headless: true`（常驻约 101 MB 内存），`/manifest.webmanifest` 返回 `Folio 阅读` / `Folio`；内置 WebKit 浏览器访问 `http://127.0.0.1:8789/` 截图目视验收通过（侧栏与主标题均为 `Folio`、43 本书／18 本最近阅读／1 本已离线书完整保留、可见旧名 `Gull` 残留 `0`、横向溢出 `false`、控制台零报错）；北辰 `service-links.test.mjs` 4/4 通过且 `/api/services` 已实时展示 `Folio 阅读`。边界：未提交／未推送，MacBook Air 桌面端待后续同步，手机主屏旧 PWA 图标需删旧重加刷新名称。
- 2026-12-22 10:02：完成 `node --check mobile.js` 与 `git diff --check` 零错误检查；Chrome CDP 模拟 `390×844` @2x 手机视口截图验收首页浅色／深色、阅读态顶栏（书名可用宽度 `117px`）、排版与分享底部 Sheet（贴底 `bottom=844px`、全中文）全部通过；同步重签 Mac mini `/Applications/Gull.app`（`codesign --verify --deep --strict` 通过）并重启 `com.successli.gull` 后，直连 `https://mac-mini.tail5bfd16.ts.net:8446/` 端到端核验通过（`scrollWidth=390`、`allShelfTop=540`、无重复第 1 本、控制台零错误，`/api/health` 43 本书，常驻 `0.0%` CPU / 约 `99 MB` 内存）。
- 2026-12-21 20:40：更新 `mobile.{css,js}` 并同步重签至 Mac mini `/Applications/Gull.app`；内置浏览器双 `390×750` 视口实测验收：「找书」打开后紧贴底部导航栏上方（`zlibBottom=692` / `tabBarTop=691`）且高亮「找书」，切到「已下载」自动收起；打开书籍触发 `.is-entering` 滑入动画，滚动 `2500px` 并点击正文后顶栏仍固定在 `top=0`、`transform: none`；触发下载原书后 `exportedHistory` 即刻写入并刷新 `share-offline-status`，控制台零错误。
- 2026-12-21 20:35：更新 `mobile.{html,css,js}` 并同步重签至 Mac mini `/Applications/Gull.app`；内置浏览器实测桌面阅读态与 `390×750` 手机阅读态顶栏均清晰显示 `首页` 按钮且零溢出（`371 / 371px`），桌面与手机端点击均即时回到书架首页、清空 `#book/...` hash，控制台零错误。
- 2026-12-21 20:23：Mac mini Release 构建（`-jobs 2`）零错误通过，`GullTests/WebServerTests` 7/7 全部通过（含新增 `positionLastReadAtAndOfflineRoutes`）；新版已覆盖部署至 Mac mini `/Applications/Gull.app` 并经 `com.successli.gull` 拉起，实测 `:8789` 与 Tailscale Serve `https://mac-mini.tail5bfd16.ts.net:8446/` 均正常返回 `/sw.js`（含 `Service-Worker-Allowed: /`）、`/manifest.webmanifest`、`/icon.svg`；内置浏览器完成桌面与双 390×750 手机视口截图验收：18 本历史进度书籍全部展示于「最近」视图，离线下载《三联生活周刊（2025年第22期）》全部 101 个资源（15.5 MB）写入 `IndexedDB + Cache API` 并在「已下载」清晰可管，重新打开阅读页毫秒级恢复至 `58%`（`scrollY=109412`）。待主人 iPhone 真机复测断网离线阅读与添加到主屏幕体验。
- 2026-12-21 10:43：主人手机真机经北辰「Gull 阅读（Mac mini）」（`https://mac-mini.tail5bfd16.ts.net:8446/`）实测「Z-Library 找书 → 下载入库 → 立即阅读」完整闭环通过；核对 Mac mini `/api/health` 书库数由 `41` 增至 `42`，`/api/zlib/profile` 实时更新为 `1 / 10`（剩余 `9`），`com.successli.gull` 无头常驻稳定在 `0.0%` CPU、约 `70 MB` 内存（0.9%）。
- 2026-12-21 09:57：MacBook Air 上 `xcodebuild` Release 构建与 `build-for-testing` 均零错误通过（Air 锁屏状态下 `test-without-building` 宿主挂起，待亮屏补跑）；Mac mini `/Applications/Gull.app` 以 `--headless` 启动成功（常驻约 97 MB 内存），实测 `/api/health`（`headless: true`、`booksCount: 41`）、`/api/zlib/status`、`/api/zlib/profile`（`0 / 10`）、`/api/zlib/search`、`/api/zlib/cover`（真实 JPEG 300x400）、SSRF 防护（400）与目录越界拦截（403）全部通过，内置浏览器打开弹窗搜索并截图视觉验收通过、控制台零错误，Tailscale Serve `:8446` 映射在线。
- 2026-12-21 03:40：`ZLibService` 与 `ZLibSheetView` 集成经 `xcodebuild build-for-testing` 与 Release 构建通过（零错误）；独立无头 Swift 实测纯函数断言、模拟下载落盘＋`LibraryStore` 根目录刷新、自动继承系统代理（`http://127.0.0.1:1082`）、真实 `checkProfile`（`0 / 10`）与真实 `search("人类简史", format: .epub)` 全部通过；因当前锁屏（`CGSSessionScreenIsLocked = true`），`xcodebuild test` GUI 宿主与界面目视验收待亮屏补验。
- 2026-12-06 23:26：本地构建与 `GullTests` 验证通过；Mac mini 与 Air `/Applications/Gull.app` 部署在线。
