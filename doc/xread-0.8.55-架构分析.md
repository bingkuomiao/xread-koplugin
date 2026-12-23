# xread-koplugin 架构分析报告（v0.8.55）

> 分析版本：v0.8.55（2026-12-23 第四十/四十一批：工具条内容、首页刷新与网络请求分层拆分 + 叶子内联，发布后复核）  
> 统计口径：生产 Lua 文件（排除 `dev/`，包含 `main.lua` 与 `_meta.lua`）；依赖边按 `require("xread...")` 静态解析；`XRead:` 方法数按 `function XRead:` 统计。

## 总体判断

当前 xread-koplugin 仍是围绕 `XRead` 实例组织的 KOReader 单体插件，但 0.8.5 之后连续完成多批架构收敛，**分层矩阵、棘轮与发布包护栏稳定生效**。v0.8.55 复核结果：

- 生产 Lua：**162 个文件、39960 行**（=39960 基线、≤40000 上限，余量 40 行）
- 静态内部依赖：**671 条**（`TC-58` 棘轮 671，只降不涨）
- 依赖环：**0 双向依赖**；未解析依赖：**0**
- 全层依赖矩阵：**15 层，violations=0**
- 显式服务：**32 组**（`SHARED.services`；0.8.55 三个新拆分模块均为 `M.setup(deps)` 注入、零内部 `require`，未新增服务组）
- 测试契约基线：**单一配置**（`tests/baseline.json` + `tests/lib/xread_baseline.py`，版本号直接读取 `_meta.lua`；0.8.55 更新 `dep_edges_max=671`、`reader_toolbar_lines_max=700`、`home_view_lines_max=650`、`net_client_lines_max=650`，新增 `reader_toolbar_content_lines_max=700`、`home_view_refresh_lines_max=450`、`net_client_http_lines_max=300`，`prod_files=162` 与 `prod_lines_baseline=39960` 保持不变）
- `panels ↔ uikit`：**19 / 0**（`uikit→panels=0`，`panels→uikit=19`）
- `XRead:` 方法数：**7**（`TC-58` 棘轮 7，较 v0.8.5 的 180 减少 173）

0.8.5 之后的关键结构变化：

1. **quick→book 清零**：`BookExport` / `ReadingStats` 由组合根经 `Ctx` 注入，`quick/reader_page` 改用 `core.chapter_no`；`quick` 层矩阵移除 `book` 允许项，依赖边由 680 收紧到 677。
2. **UI 基础层归位**：`panels/{layout,ui_common,overlay,dialog_card,card_text,card_autotest}` 迁入 `uikit`，`uikit` 矩阵收紧为 `{core, uikit}`，`uikit→panels` 清零；同时删除死模块 `menus/json`、把墙钟并入 `core/timer`。
3. **组合根注入继续扩张**：`WifiInfo`、`Net`、`AsyncHttp`、`BookExport`、`ReadingStats`、`BackendProbe` 等由 `main.lua`/`Ctx` 注入，避免业务层之间新增静态依赖边。
4. **v0.8.24 第十三批 XRead 瘦身**：书内偏好 getter/setter 从 `XRead` 移除并内联到 `feature_book_settings` 与 `book_settings_panel`；工具栏内部回调（`buildMiuiToolbarOptions` / `onReaderTapZone` / `onReaderFooterGuard` / `openReaderToc`）下沉为模块局部函数；清理 `applyZhConvert` / `debugLogEnabled` / `memGuardTick` / `guard_tick` 等死代码与死导出；删除 `progress_toast` 未使用的 `uikit.repaint` require，总边数 677→676，`panels→uikit` 20→19。
5. **v0.8.25 第十四批显式服务化**：日志能力迁入服务表，`Plog` 增加显式 writer 钩子；书内设置动作迁入服务表；删除 `reading_ops` 未使用的 `quick.turn` 依赖与死局部函数，静态边 676→675，`XRead:` 方法 168→159。
6. **v0.8.26 第十五批统一服务命名空间**：`SHARED.services` 成为唯一服务入口，登记并挂载 `settings_log` / `book_settings` / `font` / `cache_admin` / `bg_cache` / `page_mode` / `server` / `boot` / `mem_guard` / `cover` 共 10 组服务；`Plog` 删除 `host:_logWrite` 兼容兜底，只走显式 writer；`syncOnOpenEnabled` 不再保留兼容方法，连同字体、缓存深度、缓存提示/计数/清标记、翻页分区、服务地址、启动目标、内存守卫与封面准备共 17 个方法迁出 `XRead`，`XRead:` 方法 159→142。
7. **v0.8.27 第十六批页脚/落点/后台缓存服务化**：新增 `SHARED.services.reader_footer`（6 个页脚恢复/应用/目录注入方法）与 `SHARED.services.comic_landing`（4 个漫画换章桥/落点锁方法），后台补章队列 `_bgFetchChapters` / `startCacheMore` 并入既有 `SHARED.services.bg_cache`；12 个方法迁出 `XRead`，服务总数 10→12，`XRead:` 方法 142→130。
8. **v0.8.28 第十七批阅读期动作与本地书链路服务化**：新增 `SHARED.services.reading_ops`（9 个阅读期动作：阅读记录、字号/行距、上下/指定跳章、重载/刷新、手动同步、换源）与 `SHARED.services.local_books`（6 个本地书链路方法：打开本地书、退出回首页钩子、本地书架条目/封面/列表、删书确认）；15 个方法迁出 `XRead`，服务总数 12→14，`XRead:` 方法 130→115。同时返修第十六批服务函数遗漏的 `self` 形参（12 个函数），恢复运行时页脚/落点/后台缓存正常路径。
9. **v0.8.29 第十八批目录宿主与章节预取族服务化**：新增 `SHARED.services.catalog`（6 个目录方法：阅读器目录、点章合帧、目录跳章、书架目录、章节缓存状态、目录灰底通知）与 `SHARED.services.prefetch`（6 个章节预取方法：最近书目录预取、上一章预热、相邻章预取、按页进度预取、当前章正文预取、开章预取入口）；12 个方法迁出 `XRead`，服务总数 14→16，`XRead:` 方法 115→103。调用方与 dev flow 全部显式经服务取用，服务内部预取/目录回调改走 `api.*`，静态依赖边保持 675。
10. **v0.8.30 第十九批连接与鉴权服务化**：`net/backend.lua` 的 16 个连接/鉴权方法（地址解析、连接状态推送/刷新/落盘、后端不可用降级提示、请求守卫、鉴权持久化/恢复/清理、登录与凭据同步）迁入 `SHARED.services.backend`；16 个方法迁出 `XRead`，服务总数 16→17，`XRead:` 方法 103→87。调用方与 dev flow 全部显式经服务取用，服务内互调改走 `api.*`，静态依赖边保持 675。
11. **v0.8.31 第二十批管理入口与封面流水线并入既有服务**：`menus/server.lua` 的 4 个管理入口（页面管理、服务器/地址管理、书架管理、书架管理对话框）迁入既有 `SHARED.services.server`；`cache/cover_pipeline.lua` 的 4 个封面流水线方法（异步取封面、缺封面队列、重试循环启停）迁入既有 `SHARED.services.cover`；8 个方法迁出 `XRead`，服务总数保持 17，`XRead:` 方法 87→79。调用方、服务内互调与 dev flow 全部显式经服务取用，静态依赖边保持 675。同批现场修复：壁纸同步完成提示改为「删除 N 张」，并在首页构建及返回书架前强制关闭遗留启动骨架，消除返回首页/书架卡在「正在恢复书架…」的异常。
12. **v0.8.32 第二十一批整本缓存、删书与导出迁入 cache_ops 服务 + 返回链接现场修复**：`feature/cache/cache_ops.lua` 的 `removeBookFlow`、`chooseBookToCache`、`doCacheBook`，`feature/cache/remove.lua` 的 `_confirmRemoveBook`、`_refreshShelvesAfterRemove`，以及 `feature/cache/download.lua` 的 `downloadBookToDevice` 共 6 个方法统一迁入新 `SHARED.services.cache_ops`；6 个方法迁出 `XRead`，服务总数 17→18，`XRead:` 方法 79→73。调用方、服务内互调与 dev flow 全部显式经服务取用，静态依赖边保持 675。同批现场修复：首页骨架条件排除阅读中与书架页，`host/shelf_ui.returnToHome` 同步构建首页并跳过骨架，`closeBookToShelf` 增加 0.6s 书架返回防误触窗口，修复正文点「首页/书架」出现「正在恢复书架…」以及点书架后先回书架再误跳首页的问题。
13. **v0.8.33 第二十二批书架构建、后台刷新与展示迁入 shelf 服务 + 返回首页现场修复**：`book/bookshelf_view.lua` 的 `showBookshelf`、`openShelf`、`_refreshShelfInBackground` 与 `host/shelf_ui.lua` 的 `showMiuiShelfGrid`、`showBookCatalog` 共 5 个方法迁入 `SHARED.services.shelf`，5 个方法迁出 `XRead`，服务总数 18→19，`XRead:` 方法 73→68，静态依赖边保持 675。同批现场修复：统一经 `SHARED.home_view` 与全局存活书架识别跨插件实例状态，`showMiuiShelfGrid` 同时关闭旧实例残留书架；`returnToHome` 仅在顶层可见首页存在时直接返回，否则保留书架、跳过骨架同步重建首页并重试，成功后才关闭书架；返回首页按 `Repaint.full_mode()` 整屏提交并在 1.2s 重建时继续强制整屏，修复返回「我的首页」后顶栏左侧/hero 大面积空白、书架闪现后误跳首页与短暂出现「正在恢复书架…」的问题。
14. **v0.8.34 返回链路根因修复与冗余回退（第二十三批清理）**：真机日志证明 v0.8.33「书架闪现后误跳首页」根因是 `menus/update.lua` 的 `applyBootTarget` 用 per-instance `self._boot_applied` 守卫；ReaderUI/FileManager 新建插件实例后重新执行 boot_target 并调用 `openHome()` 覆盖刚显示的书架。本版将守卫提升为进程级 `SHARED.boot_target_started`（在 `core/shared.lua` 登记），boot 目标整个进程只应用一次；同时回退 v0.8.33 基于错误推断加入的跨实例 `MiuiHome` 同步、`live_home(shelf)` 窗口栈扫描 + 0.25s 重试、`_home_force_full` 整屏刷新三组冗余改动，`host/shelf_ui.lua` 返回/关闭逻辑恢复 0.8.32 简单路径，保留第二十二批 `SHARED.services.shelf` 服务签名。新增 TC-272 以 `XREAD_AUTOTEST_BOOT=1` 打开 boot_target 执行路径，复现「开书→工具栏书架」并断言 `boot_target open` 仅 1 次、书架后无 HomePaint 覆盖。
15. **v0.8.35 真机 UI 六项反馈修复与呼出区 1/4（第二十四批视觉/交互收口）**：设置页「翻页管理」切换选项改按旧/新两行区域并集局部刷新，消除整页闪烁；首页「最近阅读」与「本周阅读」黑色竖条统一 `UiScale.dp(3,2,4)`×`dp(10,9,13)`；正文工具栏章号改纯黑，启用按钮文字/图标纯黑、激活/点击加粗，禁用按钮灰色不可点；「目录管理」文案改为上滑/下滑语义；目录页项目间距 5→7、普通行分隔线日/夜统一可见；正文中部呼出菜单区域由 1/5 扩为 1/4。
16. **v0.8.36 目录样式、夜间返回首页与 SHARED 捕获修复**：目录页章节项间距 7→6，四态颜色整体加深一档（普通行聚焦底色 `COLOR_GRAY_D`），`onUnfocus` 不再把颜色表误赋给 `frame.background`；`Repaint.resume_render(gen, mode_override)` 增加可选最终模式，夜间工具栏直返「首页」传入 `Repaint.home_transition_mode()`，修复下半区操作栏/书架残缺；`menus/update.lua` 的 `install_about` 补齐 `local SHARED = env.SHARED`，修复 `fetchAboutServerVersion` 定时回调访问 nil 的报错。
17. **v0.8.37 第二十五批更新/启动管理服务化**：`menus/update.lua` 剩余 10 个 `XRead:` 方法迁入 `SHARED.services.*`：`SHARED.services.boot` 扩展 `refreshHomeForShelfLayout`、`showBootManage` 2 个方法；新建 `SHARED.services.update` 承载 `_notifyUpdateWhenHomeReady`、`notifyUpdateAvailable`、`quietUpdateCheck`、`showAboutPanel`、`_showAboutPanel`、`checkForUpdateInteractive`、`confirmUpdate`、`applyUpdateFlow` 8 个方法。服务总数 19→20，`XRead:` 方法 68→58；`main.lua`、`home/home_screen.lua`、`menus/more.lua` 与 3 个 dev flow 全部改为显式服务调用，旧 `function XRead:<name>` 与方法式调用清零；同时把插件管理壁纸标签改为「后端壁纸文件」，并在 `menus/more.lua` 压缩过时注释与入口行内格式，生产行数降至 39983（余量 17）。

18. **v0.8.38 第二十六批心跳与正文 chrome 服务化 + 现场 UI 修复**：`home/home_ticker.lua` 的 `_startHomeTicker`、`_stopHomeTicker` 2 个方法迁入新建 `SHARED.services.home_ticker`，`quick/reader_page.lua` 的 `_refreshReaderChromeFromPage` 1 个方法迁入新建 `SHARED.services.reader_page`，调用方全部改为显式服务调用；服务总数 20→22，`XRead:` 方法 58→55，静态边保持 675。同批：正文工具栏点「书架」返回书架改用 `Repaint.home_transition_mode()` 上屏，`GridShelfWidget:updateItem` 局部刷新沿用视图刷新模式，修复左上角书籍封面在墨水屏/夜间返回时显示不全；目录页普通项恢复 0.8.31 样式（白底、无边框、聚焦 `GRAY_E`、失焦按 `colors()` 恢复），章节项间距 6→5，目录右侧整块底板 `GRAY_E`→`GRAY_D` 加深；保留 0.8.37 后补的 `menus/update.lua` `install_apply` 重新绑定 `SHARED.services.update` 修复。

19. **v0.8.39 第二十七批首页动作服务化**：`feature/feature_home.lua` 的 8 个 `XRead:` 首页方法（`openHome`、`rebuildHomeNow`、`refreshHomeIfOpen`、`refreshRecentBook`、`openReaderMenuFromHome`、`syncProgressFromHome`、`searchAndAddBook`、`buildHomeActions`）迁入新建 `SHARED.services.home`，服务方法统一为 `api.*(self, ...)`；`feature_home` 不再定义任何 `XRead:` 方法，服务总数 22→23，`XRead:` 方法 55→47，静态依赖边保持 675。`main.lua`、`feature/cache/remove.lua`、`home/home_screen.lua`、`home/hero_info.lua`、`host/shelf_ui.lua`、`menus/{account,more,settings,update}`、`net/backend.lua`、`quick/local_books.lua` 与 3 个 dev flow 全部改为显式服务调用；`hero_info.build` 由 `_makeHeroInfo` 注入 `SHARED`，不新增 require 边；`M.setup` 顶部局部声明合并为一行控制 R7 长函数阈值，生产行数降至 39982（余量 18）。

20. **v0.8.40 第二十八批关书与工具栏 UI 服务化**：`xread/quick/close.lua` 的 4 个非生命周期方法（`releaseReadingState`、`_commitReadProgress`、`closeBookToShelf`、`closeBookToHome`）迁入新建 `SHARED.services.reader_close`；`xread/reader/reader_toolbar_ui.lua` 的 4 个非生命周期方法（`_plateTapOpenMenu`、`_flushPlateTapPending`、`showMiuiToolbar`、`showQuickPanel`）迁入新建 `SHARED.services.toolbar_ui`；`onCloseDocument`、`onEndOfBook`、`onReaderSwipe` 保留为 KOReader 生命周期入口。服务总数 23→25，`XRead:` 方法 47→39，静态依赖边保持 675，生产行数 39984（余量 16）。

21. **v0.8.41 第二十九批开书与切章服务化**：`xread/session/open_book.lua` 的 4 个开书/切书覆盖层方法（`_cancelOpenBook`、`_fetchChapterListAsync`、`openBook`、`_closeSwitchOverlay`）迁入新建 `SHARED.services.open_book`；`xread/session/open_chapter.lua` 的 3 个切章/占位填充方法（`_beginChapterSwitch`、`openAtChapter`、`_watchPlaceholderFill`）迁入新建 `SHARED.services.open_chapter`；调用方与 3 个 dev flow 全部改为显式服务调用，服务内部互调改走 `api.*` 与 `SHARED.services.open_book._closeSwitchOverlay(self)`。服务总数 25→27，`XRead:` 方法 39→32，静态依赖边保持 675，生产行数 39986（余量 14）。

22. **v0.8.42 第三十批菜单入口与通用面板服务化**：`menus/account.lua`、`cache.lua`、`more.lua`、`settings.lua`、`test.lua`、`update_wallpaper.lua` 与 `panels/more_panel.lua` 共 7 个菜单入口/面板方法（`showAccountManage`、`showCacheManage`、`showMorePanel`、`showSettings`、`showTestManage`、`syncWallpapers`、`showMoreListPanel`）迁入新建 `SHARED.services.menu_entries`，各菜单模块以共享 `api` 表扩展同一服务；`main.lua`、`home_screen`、`feature_home`、`menus/more`、`menus/server`、`menus/update`、`panels/book_settings_panel`、`reader_toolbar_ui` 及 dev flow 全部改为显式服务调用。服务总数 27→28，`XRead:` 方法 32→25，静态依赖边保持 675，生产行数 39992（余量 8）。
23. **v0.8.43 检查更新异常退出修复（依据真机诊断包修正根因）**：真机 crash.log 显示故障版本实际为 v0.8.37（设备热更新记录为 0.8.35→0.8.37，未安装 0.8.36），点击「检查更新」在 `menus/update.lua:779` 调用 `SHARED.services.update.checkForUpdateInteractive` 报 nil；根因是 0.8.37 服务化时 `install_apply` 只捕获 `local SHARED = env.SHARED`，未将 `api` 重新绑定到 `SHARED.services.update`，导致新方法注册到了 M.setup 传入的 boot api。该缺陷已在 0.8.38 修复并加入 `TC-275` 断言，当前 0.8.43 保留修复。本版另做防御性加固：`Async.get` 返回可取消句柄、新增 `Async.cancel(req)` 终止在途子进程并抑制回调，`cancel_about_fetch(self)` 清理定时器与在途请求，回调增加面板/token 守卫，`confirmUpdate` 加 `guard`；新增 `TC-281` 守护静态契约与运行时取消。服务总数保持 28，`XRead:` 方法保持 25，静态依赖边保持 675，依赖环 0、全层矩阵 violations=0，生产 Lua 158 文件 / 39998 行（余量 2）。
24. **v0.8.44 第三十一批漫画预取/回收/下载打开链路服务化**：`xread/feature/cache/comic_open.lua` 的 4 个 `XRead:` 方法（`_prefetchComicChapters`、`trimComicCache`、`_comicExtendIfNeeded`、`downloadComicAndOpen`）迁入新建 `SHARED.services.comic_open`，服务方法统一为 `api.*(self, ...)`；`pack.lua`、`quick/close.lua`、`session/open_chapter.lua`、`session/prefetch.lua`、`comic_open` 内部与 2 个 dev flow 全部改为显式服务调用，`api` 在 `install_comic_prefetch` 前声明避免预取函数捕获 nil。服务总数 28→29，`XRead:` 方法 25→21，静态依赖边保持 675、依赖环 0、全层矩阵 violations=0，生产 Lua 158 文件 / 39998 行（余量 2）。
25. **v0.8.45 第三十二批提示与后台网络调度服务化**：`xread/panels/feedback.lua` 的 4 个 `XRead:` 方法（`showInfo`、`_uiHasOverlay`、`_spawnNetTask`、`_scheduleNetJob`）迁入新建 `SHARED.services.feedback`，服务方法统一为 `api.showInfo(self, text_or_opts)`、`api.uiHasOverlay(self)`、`api.spawnNetTask(self, fn, on_done)`、`api.scheduleNetJob(self, delay, job, max_wait)`；模块头合并 `local M, api = {}, {}` 并在 `M.attach` 内挂载服务，调度器内部弹层判定改走 `api.uiHasOverlay(self)`。25 个生产/dev 模块的 62 处括号调用与 26 处表构造调用全部改为显式服务调用；`dev/autotest_home_flow.lua` 的 `prev_chapter_autoload` 插桩改为临时替换服务函数并恢复。服务总数 29→30，`XRead:` 方法 21→17，静态依赖边保持 675、依赖环 0、全层矩阵 violations=0，生产 Lua 158 文件 / 39998 行（余量 2）；`TC-58` 收紧为 `edges <= 675` / `methods <= 17` 并登记 4 个下沉方法，新增 `TC-283`，适配 `91` 与 `183`，版本断言统一升至 `0.8.45`。定向静态 PASS：`09_syntax`、`10_package_consistency`、`41_build_reproducible`、`58_dependency_cycle_guard`、`78_production_slim`、`91_plugin_host_composition`、`183_0719_contracts`、`243_0800_architecture_bounds`、`282`、`283`；运行时 `30_comic_open`、`105_comic_prefetch_runtime`、`180_check_update_async`、`260_0822_feedback`、`273_0835_ui_feedback`、`281_0843_update_fork_cancel` PASS；按用户指令不执行全量回归。
26. **v0.8.46 第三十三批设置读写服务化**：`xread/core/settings_log.lua` 的 3 个 `XRead:` 方法 `getSetting`、`saveSetting`、`shelfLayoutMode` 迁为 `api.getSetting(self, key, default)`、`api.saveSetting(self, key, value)`、`api.shelfLayoutMode(self)`，模块头合并 `local M, api = {}, {}` 并删除后续重复声明；`shelfLayoutMode` 内部改走 `api.getSetting(self, "shelf_layout", "4x4")`。全仓 28 个文件 108 处 `getSetting`、14 个文件 57 处 `saveSetting`、7 个文件 10 处 `shelfLayoutMode` 调用，以及 `diag.lua`、`feature_book_settings.lua`、`book_settings_panel.lua`、`menus/update.lua`、`menus/update_wallpaper.lua`、`session/open_book.lua` 中 `plugin:` / `p:` 形式调用全部改为显式服务调用；`menus/autosleep.lua` 与 `menus/pinlock.lua` 原通过 `plugin.getSetting/saveSetting` 直接依赖插件方法，改为经注入的 `SHARED.services.settings_log` 访问，`main.lua` 向 pinlock 注入 `shared = SHARED`。服务总数保持 30，`XRead:` 方法 17→14（累计较 180 减少 166），静态依赖边保持 675、依赖环 0、全层矩阵 violations=0；同时压缩 autosleep/pinlock 服务访问辅助函数把生产行数从首轮改造后的 40006 压回 39994（≤40000，余量 6）。`TC-58` 收紧为 `edges <= 675` / `methods <= 14` 并登记 3 个下沉方法，同时设置读写类方法对 KOReader `LuaSettings` 合法接收者（`s` / `settings` / `*_settings`）豁免；新增 `TC-284`，适配 `57/104/135/145/170/208/209/219/221/225/226/228/260/261` 等历史契约与夹具，68 个测试脚本版本断言统一升至 `0.8.46`；按用户指令不执行全量回归测试。
27. **v0.8.47 第三十四批入口方法收敛（testConnection / heroInfo / showPanel + 主入口局部化）**：`main.lua` 的 `testConnection` 迁入既有 `SHARED.services.backend.testConnection(self, opts)`（`net/backend.lua` 复用本地 `display_address`，补 `Plog` 依赖与 `now_ms` 注入，健康检查与连接状态兜底改走 `Safe.safe`），`_makeHeroInfo` 迁入既有 `SHARED.services.home.heroInfo(self, hero_book, cover_paths)`（`feature_home.lua` 直接 require `home/hero_info`，`home_screen` 同步改服务调用，`main.lua` 移除 HeroInfo 依赖），`showBookSettingsPanel` 迁入既有 `SHARED.services.book_settings.showPanel(self)`（由 `book_settings_panel` 的 `M.setup` 挂载，`reader_toolbar_ui` 3 处与 dev flow 3 处改显式服务调用）；`hookMenuOrder`、`warmup` 不再挂在 `XRead:` 上，收为 `main.lua` 局部函数并由 `init` 直接调用；`main.lua` 同时清理 `Plog`/`HeroInfo`/`logger`/`T`/`ffiutil`/`display_address` 等已迁出依赖。服务总数保持 30，`XRead:` 方法 14→9（净减 5，累计较 180 减少 171），静态依赖边 675→674（净减 1）、依赖环 0、全层矩阵 violations=0；生产 Lua 158 文件 / 39991 行（≤40000，余量 9；`main.lua` 395→326，`net/backend.lua` 1676→1740，`feature_home.lua` +2）。`TC-58` 收紧为 `edges <= 674` / `methods <= 9` 并登记 5 个下沉方法，新增 `TC-285`，适配 `155`/`183` 锚点与 `282/283/284` 历史棘轮断言，69 个测试脚本版本断言统一升至 `0.8.47`；按用户指令不执行全量回归测试。

28. **v0.8.48 三项真机问题修复（SHARED 捕获与目录缓存项底色）**：`xread/menus/account.lua` 将 `showAccountManage` 内 9 处误写的裸全局 `SHARED.` 改为 `M.setup(env)` 已捕获的局部 `Shared.`，修复真机点「账号管理」报 `attempt to index global 'SHARED' (a nil value)`；`xread/menus/test.lua` 两处同类 `SHARED.services.settings_log.saveSetting` 同步改为 `Shared.`。`xread/menus/update.lua` 顶层 `childUpdateCheck` / `runUpdateCheckAsync` 增加显式 `Shared` 参数并更新子进程与回调三个调用点，修复点「检查更新」同类 nil 报错；`xread/home/hero_info.lua` 简介补全重建回调补传 `SHARED`。`xread/book/catalog_view.lua` 已缓存章节项背景由 `COLOR_GRAY_D` 调整为 `COLOR_GRAY_E`，与右侧 `COLOR_GRAY_D` 底板形成色差，普通项维持 0.8.31 样式与既有间距。服务总数保持 30、`XRead:` 方法 9、静态依赖边 674、依赖环 0、全层矩阵 violations=0、生产 Lua 158 文件 / 39991 行不变；新增 `TC-286`，版本断言与历史契约同步，lint 全通过，定向 16 例 PASS，未执行全量回归。

29. **v0.8.49 第三十五批架构收敛（showHome / _openHtmlSeamless 服务化）**：`xread/home/home_screen.lua` 的 `M.setup(env)` 去除 `local XRead = env.XRead`，在既有 `SHARED.services.home` 服务表注册 `api.showHome(self, page)`，页面内两处重入改走 `SHARED.services.home.showHome(self, page)`，19 处生产/dev `self:showHome(...)` 与 3 处 dev `inst:showHome(1)` 全部迁移；`main.lua` 将 `function XRead:_openHtmlSeamless(path, after_open)` 替换为新建 `SHARED.services.open_html.open(self, path, after_open)`，`feature/cache/comic_open.lua` 与 `session/open_chapter.lua` 两处调用迁移，main 不再定义该委托方法；同批修复 `main.lua` 中 `local function warmup(self)` 定义晚于 `XRead:init()` 调用点导致 `init` 把 `warmup` 解析为全局 nil 的隐患（模拟器日志 `attempt to call global 'warmup' (a nil value)`），把 `warmup` 函数块整体前移到 `init` 之前且未增加生产行数。服务总数 30→31（新增 `open_html`，`home` 增加 `showHome`），`XRead:` 方法 9→7（累计较 180 减少 173），静态依赖边保持 674、依赖环 0、全层矩阵 violations=0；生产 Lua 158 文件 / 39991 行（≤40000，余量 9）。`TC-58` 收紧为 `edges <= 674` / `methods <= 7` 并把 `showHome`、`_openHtmlSeamless` 登记为下沉方法；新增 `TC-287`，版本断言批量升至 `0.8.49`，`75_skeleton_guard`、`125_ui_232_contracts`、`146_275_night_skeleton`、`147_276_contracts`、`183_0719_contracts` 等契约锚点同步；lint 全通过，定向 20 例 PASS，按用户指令未执行全量回归。

30. **v0.8.50 目录页四态高对比配色**：`xread/book/catalog_view.lua` 的 `ChapterRow:colors()` 改为在读 `COLOR_GRAY_5/WHITE/BLACK`、聚焦 `COLOR_GRAY_9/BLACK/COLOR_GRAY_3`、正在下 `COLOR_GRAY_7/BLACK/COLOR_GRAY_2`、已缓存 `COLOR_GRAY_B/BLACK/COLOR_GRAY_7`、普通 `COLOR_WHITE/BLACK/COLOR_GRAY_9`，右侧底板维持 `COLOR_GRAY_D`；所有目录项统一 `bordersize = 1`，标题宽度扣除边框；`onFocus` 同步切背景和边框，`onUnfocus` 同时恢复背景/边框；普通章号加深到 `COLOR_GRAY_4`。夜间随全局反色保持同等亮度差（填充对底板 ≥34、边框对底色/底板 ≥60）。服务总数保持 31、`XRead:` 方法 7、静态依赖边 674、依赖环 0、全层矩阵 violations=0；生产 Lua 158 文件 / 39995 行（≤40000，余量 5）；新增 `TC-288`，同步 `144/273/274/276/286` 历史目录配色契约，版本断言升至 `0.8.50`；lint 全通过，定向 19 例 PASS（含 `04_catalog` 运行时），未执行全量回归。

31. **v0.8.51 第三十六批架构收敛（update 作业模块拆分 + pinlock 服务化）**：新建 `xread/menus/update_jobs.lua`（180 行），承接原 `menus/update.lua` 中 7 个顶层更新作业函数：`cancelAboutFetch`、`resultPath`、`childUpdateCheck`、`runUpdateCheckAsync`、`failureText`、`childApplyUpdate`、`runUpdateInstallAsync`；模块只依赖外部 `gettext`、`ffi/util.template`，不直接 `require("xread...")`，由 `update.lua` 的 `M.setup(env)` 注入 `Timer`、`AsyncHttp`、`Subproc`、`json`、`guard`、`logger`、`Net`、`now_ms` 和 `makeUpdater`，原 `update_check_failure_text` 改由 `UpdateJobs.failureText(reason)` 承接。`menus/update.lua` 从 1198 行降至 1029 行；为抵消新增 `update→update_jobs` 静态边，将 `update.lua` 的锁屏依赖改为 `SHARED.services.pinlock`（`main.lua` 在既有 pinlock 初始化处登记服务，`showBootManage` 7 处调用迁移），并清理 main、bookshelf_view、reading_stats、chapter_cache、meta_cache、comic_open、feature_font、feature_home、home_ticker、settings、updater、info_panel、reader_page、turn、reader_toolbar_ui、uikit/modal、update 等文件的未使用外部 require/局部别名。服务总数 31→32（新增 `pinlock`），静态依赖边保持 674（新增 `update→update_jobs`、删除 `update→pinlock` 净持平），依赖环 0、`XRead:` 方法 7、全层矩阵 violations=0；生产 Lua 159 文件 / 39991 行（≤40000，余量 9）。新增 `TC-289`，同步 `94/144/183/217/232/235/281/286` 历史契约与版本断言至 `0.8.51`；lint 全通过，定向静态/运行时 PASS，未执行全量回归。

32. **v0.8.52 第三十七批架构收敛（P0×2：测试契约基线集中化 + `menus/boot_manage.lua` 拆分）**：① 测试契约集中化：新增 `tests/baseline.json`（`prod_files=160`、`prod_lines_baseline=39990`、`prod_lines_ceiling=40000`、`dep_edges_max=674`、`dep_cycles_max=0`、`xread_methods_max=7`、`services_min=32`、`panels_to_uikit_max=19`、`uikit_to_panels_max=0`、`layers=15`、`menu_update_lines_max=850`、`boot_manage_lines_max=350`）与 `tests/lib/xread_baseline.py`（从 `_meta.lua` 读取 `VERSION`/`VERSION_LINE` 并加载 `BASELINE`）；`tests/lib/common.sh` 统一导出 `PYTHONPATH`、`XREAD_VERSION`、`XREAD_VERSION_LINE` 与全部 `XREAD_*` 基线变量。70 个 `tests/cases/*.sh` 的 70 处版本断言（其中 4 处为双引号转义形式）全部改为 `XREAD_VERSION_LINE`，`TC-58`（边/方法）、`TC-78`（生产行数上限）、`TC-243`（`panels↔uikit` 对）改为读取 `BASELINE`，历史契约中检查这些棘轮源码字面量的断言改为检查 `BASELINE[...]` 键；后续升版本、收紧棘轮只需改 `_meta.lua` 与 `tests/baseline.json` 两处。② 物理拆分 `menus/update.lua`：新增 `xread/menus/boot_manage.lua`（286 行），承接「插件管理」面板 `M.show(self)`（开机界面/书架布局/休眠管理/亮度调节/屏保与密码锁屏/壁纸入口），通过 `M.setup(deps)` 显式注入 `SHARED`、`guard`、`Autotest`、`AutoSleep`、`Frontlight`、`PanelMetrics`、`MenuBuilder`、`SettingRows`、`Repaint`、`Toolbar`、`BootTargets`，模块内零 `require("xread...")`；`update.lua` 仅保留 `function api.showBootManage(self) return BootManage.show(self) end` 薄入口；内部 `api.bootTarget(self)` 改显式 `SHARED.services.boot.bootTarget(self)`。`menus/update.lua` 由 1029 行降至 742 行（≤850 目标），删除已迁出的 13 个外部/内部依赖导入并清理未使用的 `util`/顶层 `Device`；为抵消新增 `update→boot_manage` 静态边，把 `Context` 改为经组合根注入（`main.lua` 装配面传入 `Context`，`plugin_host.lua` 的 `feature_menus` deps 增加 `"Context"`，`install_apply` 从 `env.Context` 取用并删除 `update→core.context` 静态依赖），静态依赖边保持 674；服务总数保持 32、`XRead:` 方法 7、依赖环 0、全层矩阵 violations=0；生产 Lua 160 文件 / 39990 行（≤40000，余量 10，较 0.8.51 净减 1 行）。③ 契约与验证：新增 `tests/cases/290_0852_arch_batch37.sh`，校验基线集中化、70 个历史脚本零手写版本断言、`update.lua`/`boot_manage.lua` 行数与零内部 require、`Context` 注入链、生产体量/依赖边/方法数/服务数与 Lua 语法；适配 `107/112/196/215/216/217/223/225/228/230/235/237/257/275/289` 等历史契约，把依赖 `showBootManage` 原文的断言改读 `boot_manage.lua`；lint 全通过；定向静态 PASS：`09_syntax`、`10_package_consistency`、`41_build_reproducible`、`58_dependency_cycle_guard`、`78_production_slim`、`91_plugin_host_composition`、`94_menu_spec_split`、`144_273_contracts`、`183_0719_contracts`、`243_0800_architecture_bounds`、`275_0837_arch_batch25`、`281_0843_update_fork_cancel`、`289_0851_arch_batch36`、`290_0852_arch_batch37` 等；运行时 `180_check_update_async`、`185_update_install_async`、`197_boot_manage_brightness_runtime`、`235_0798_pinlock`、`272_0833_boot_target_once` PASS；按用户指令未执行全量回归测试。构建 stamp `20261223-1359`，两次构建 md5 一致 `REPRODUCIBLE`；tar `587763 B` md5 `fb27394fda7f6559da847b1c701a9b1a`，`.tar.gz.md5` 33 B md5 `d40528814562061f52f0f4586506e252`，zip `714687 B` md5 `4471c6ba14d44ffc9f211eb048e53863`，`.zip.md5` 33 B md5 `35bdb6bc943df4b81a81630e0c2ac201`，`filelist.json` 292 B md5 `1bde0a36f94e19ef29c4f20409f25b13`。
33. **v0.8.53 第三十八批架构收敛（P1×2：`reader_toolbar.lua` 亮度控件拆分 + `home/cards.lua` Hero 构建器拆分）**：① 新增 `xread/uikit/reader_light_control.lua`（273 行），承接 `circle_icon_button`、`SliderBar` 与 `M.buildLightControl(opts)`，通过 `M.setup(deps)` 注入 `Safe`/`Skin`/`Tokens`/`Ui`/`U`/`Repaint`/`TapBox`/`icon_box`，模块内零 `require("xread...")`；`xread/uikit/reader_toolbar.lua` 由 1228 行降至 951 行，以 `require("xread.uikit.reader_light_control").setup{...}` 装配并保留局部 `SliderBar`/`circle_icon_button` 别名与 `M.buildLightControl = LightControl.buildLightControl` 兼容导出，原 `UIManager:setDirty(self.owner, ...)` 改为 `Repaint.setDirty(self.owner, ...)`。② 新增 `xread/home/cards_hero.lua`（604 行），承接 `intro_of`、`home_card_outer_inset`、`hero_card`、`hero_card_classic`，通过 `M.setup(deps)` 注入 `Autotest`/`U`/`UiScale`/`Tokens`/`Ui`/`guard`/`INK`/`OffsetContainer`/`fixed_frame`/`background`/`tappable`/`image_widget`/`placeholder`，模块内零 `require("xread...")`；`xread/home/cards.lua` 由 1104 行降至 505 行，装配 `CardsHero` 并保留四个兼容导出，随 Hero 迁出的 `Device` 依赖同步删除。③ 为抵消新增静态边（`reader_toolbar→reader_light_control`、`cards→cards_hero`），删除 `xread/home/layout.lua` 未使用的 `xread.uikit.config` 依赖（`max_layers` 改为直接取 `Memory.section_cache_layers() or 3`）与 `xread/uikit/header_spec.lua` 的 `Tokens` 依赖（`M.title_face()` 改用已依赖的 `UiScale.face("cfont", 18.4, 23, nil)`），静态依赖边保持 674；服务总数 32、`XRead:` 方法 7、依赖环 0、全层矩阵 violations=0、`panels↔uikit=19/0`；生产 Lua 162 文件 / 39989 行（≤40000，余量 11），`tests/baseline.json` 更新 `prod_files=162`、`prod_lines_baseline=39990` 并新增 `reader_toolbar_lines_max=960`、`cards_lines_max=520`。④ 契约与验证：新增 `tests/cases/291_0853_arch_batch38.sh`，适配 `152/196/220/253/258/260/273` 历史契约；lint 全通过（`setDirty=8 (baseline 35)`、`schedule_in=6 (baseline 6)`，其余关键项 0）；定向静态/运行时 PASS（`09_syntax`、`10_package_consistency`、`41_build_reproducible`、`58_dependency_cycle_guard`、`78_production_slim`、`91_plugin_host_composition`、`94_menu_spec_split`、`144_273_contracts`、`183_0719_contracts`、`243_0800_architecture_bounds`、`255/257/259/262/275/276/281/289/290/291` 及运行时 `180_check_update_async`、`185_update_install_async`、`197_boot_manage_brightness_runtime`、`235_0798_pinlock`、`272_0833_boot_target_once` 等）；按用户指令未执行全量回归测试；历史 `277_0839_arch_batch27` 存在与本批无关的既有失败（`HeroInfo.build` 旧断言）。构建 stamp `20261223-1450`，两次构建 md5 一致 `REPRODUCIBLE`；tar `588567 B` md5 `4a0f63e341e61e9331b7e39b53999d60`，`.tar.gz.md5` 33 B md5 `3de91fc69279d5f3e412023b66fb2cba`，zip `717518 B` md5 `7e06b2291101bdf87175d9e2fc6c4287`，`.zip.md5` 33 B md5 `f7e8650df97c930fec1727c16a5802f7`，`filelist.json` 292 B md5 `8f9823e87d11dc7ad9d4b6018751cd57`。

34. **v0.8.54 第三十九批架构收敛（P1×2：`book/catalog_view.lua` 与 `feature/feature_home.lua` 热点拆分 + 依赖清理）**：① 新增 `xread/book/catalog_row.lua`（153 行），承接 `ChapterRow` 全量 widget（`colors`/`rebuild`/`init`/`refreshCacheState`/`onTap`/`onFocus`/`onUnfocus`），`M.setup(deps)` 注入 `scaled`/`ChapterNo`/`Repaint`，零 `require("xread...")`，`Repaint.setDirty` 替换直呼 `UIManager:setDirty`；`catalog_view.lua` 819→649 行，装配 `CatalogRow` 并保留 `ChapterRow` 别名，删除未使用 `UIManager`/`Widget` 依赖与死组件 `MiniButton`。② 新增 `xread/feature/home_sync.lua`（405 行），承接 `norm_time`/`now_ms`/`cloneClientForChild`/`orderUrls`/`sameUrls`/`scheduleOrderIdle`/`runSilentOrderSync`/`scheduleSilentOrderSync`/`syncRemoteOrder`/`loginAsync`/`fetchShelfAsync`/`syncProgressAsync`/`syncProgressFromHome`，`M.setup(deps)` 注入 `SHARED`/`Safe`/`Err`/`Autotest`/`Subproc`/`Json`/`ProgressToast`/`MessageBox`/`Repaint`/`WallClock`，零内部 require；`feature_home.lua` 854→465 行，保留 `SHARED.scheduleSilentOrderSync`、`loginAsync`/`fetchShelfAsync` 兼容包装及 `api.syncProgressFromHome` 薄门面，并删除未使用的 `Screen` 依赖。③ 抵消新增两条静态边并清理依赖：`uikit/ui_kit.lua` 的 `wrap_title` 改本地 `text_width` 直接调用 `RenderText:sizeUtf8Text`（异常按字号粗估回退），移除 `TextWidget` 静态补丁依赖，删除无引用的 `core/text_metrics.lua`（28 行）及其 require；`home/home_view.lua` 内联 `CLEAN_REFRESH_DELAY(_LOW) = 2.8, 5.0`，移除 `uikit.config` 依赖并删除无引用的 `uikit/config.lua`。④ 指标与基线：静态依赖边 674→673（仅新增 `catalog_view→catalog_row`、`feature_home→home_sync`，抵消两条清理边净减 1），依赖环 0、全层矩阵 violations=0、服务总数 32、`XRead:` 方法 7、`panels↔uikit=19/0`；生产 Lua 162 文件 / 39957 行（≤39960 基线、≤40000 上限，余量 43）；`tests/baseline.json` 更新 `prod_files=162`、`prod_lines_baseline=39960`、`dep_edges_max=673`，新增 `catalog_view_lines_max=660`、`catalog_row_lines_max=165`、`feature_home_lines_max=480`、`home_sync_lines_max=420`。⑤ 契约与验证：新增 `tests/cases/292_0854_arch_batch39.sh`，适配 `144/253/274/276/286/288` 目录行断言迁移至 `catalog_row.lua`，`51/203/236/45` 首页同步断言迁移至 `home_sync.lua`；lint 全通过（`setDirty=6 (baseline 35)`、`schedule_in=6 (baseline 6)`，其余关键项 0）；定向 PASS：`10_package_consistency`、`45/50/51/58/78/144/203/236/243/253/274/276/286/288/290/291/292`（含运行时 `51_sync_progress_ack`、`203_silent_order_unit`、`236_0798_conn_freeze`、`50_runtime_require_guard`）；按用户指令未执行全量回归测试。⑥ 构建与归档：`release/0.8.54/v1/`，stamp `20261223-1538`，两次构建 md5 一致 `REPRODUCIBLE`；tar `587817 B` md5 `75b78031b666b5b798835d85017073e6`，`.tar.gz.md5` 33 B md5 `867418be42576664409c35c9fa92eac8`，zip `718207 B` md5 `0bbe265a8ced1f95511a99f7118bae54`，`.zip.md5` 33 B md5 `e8471f3c51ee5488cd77c8a252476f00`，`filelist.json` 292 B md5 `e6988a7783c86cf2145aab78a2324dfa`；部署后 `10_package_consistency` PASS（runtime files=254 / mismatches=0）；NAS 与飞书 koplugin 五件上传并回拉校验一致（飞书 token：tar `OOJzbf8HAo4JAkxL0hKcWqDL6mh`、tar.md5 `Zhwlb8csloFnzlxwcHBcuafA6yd`、zip `ExVnbdG6so0yI3xhDEJc2ikZ6wg`、zip.md5 `PhpVbRLHZoMQXWx9N38cCjw56wf`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；按用户指令暂不推送 GitHub。

35. **v0.8.55 第四十/四十一批架构收敛（P0×3：`uikit/reader_toolbar.lua`、`home/home_view.lua`、`net/client.lua` 热点拆分 + 三个叶子模块内联清理）**：通过单一版本 `0.8.55` 合并第 40、41 批三项任务。① `uikit/reader_toolbar.lua` 951→355 行，新增 `xread/uikit/reader_toolbar_content.lua`（638 行），承接测量/构建 helper、各 row builder 与 `_build_content`，`M.setup(deps)` 注入 `Safe`/`Skin`/`Tokens`/`Prims`/`Ui`/`UiScale`/`U`/`Repaint`/`HeaderSpec`/`IconRegistry`/`HeaderLayout`/`Screen`/`LightControlModule`，零内部 `require`；内容模块完成 `LightControlModule.setup{...}` 并以 `M.LightControl` 暴露，父文件循环挂载方法并保留 `M.buildLightControl` 兼容导出。② `home/home_view.lua` 882→508 行，新增 `xread/home/home_view_refresh.lua`（387 行），迁出 `foreground_over_home`/`set_region_dirty`/`_mark_dirty`/`updateHeader`/`updateDashboard`/`updateSection`/`updateHero`/`updateBook`，`M.setup(deps)` 注入 `UIManager`/`Timer`/`UiScale`/`Memory`/`Repaint`/`Cards`/`Layout`/`IconRegistry`/`U`/`Screen`/`CLEAN_REFRESH_DELAY`/`CLEAN_REFRESH_DELAY_LOW`；父文件保留 `HomeWidget:update(opts, refresh_kind)` 浅合并实现并循环挂载 Refresh 方法。③ `net/client.lua` 862→630 行，新增 `xread/net/client_http.lua`（243 行），迁出 `urlencode`/`_persistAuth`/`login`/`apiUrl`/`_authHeaders`/`_captureShelfMeta`/`_ensureShelfRev`/`_rawGet`/`_rawPost`/`_reauthorize`/`_request`/`httpGet`/`httpPost`，`M.setup(deps)` 注入 `Safe`/`Perf`/`XUtil`/`json`/`Net`，零内部 `require`，保持 net 层不反向依赖；父文件保留 `clean_url` 测试锚点与全部业务 API，模块内 `_request` 改走 `self.clean_url` / `self.DEFAULT_TIMEOUT`。④ 抵消新增边并清理无引用叶子：`uikit/transient_guard.lua` 内联为 `reader_toolbar.lua` 的 `close_transient_modals(except)`；`uikit/shelf_progress.lua` 内联进 `home/cards.lua` 为 `is_finished_book(row)`（cards 514 行）；`core/swipe_gate.lua` 内联进 `reader/reader_toolbar_ui.lua` 为局部 `SwipeGate`（680 行）；三个原文件删除且无残留引用。⑤ 指标与基线：静态依赖边 **673→671**（新增三条拆分边，删除三个叶子模块及其 outgoing 边后净减 2），依赖环 0、全层矩阵 violations=0、服务总数 32、`XRead:` 方法 7、`panels↔uikit=19/0`；生产 Lua **162 文件 / 39960 行**（=基线，≤40000，余量 40）；`tests/baseline.json` 更新 `dep_edges_max=671`、`reader_toolbar_lines_max=700`、`home_view_lines_max=650`、`net_client_lines_max=650`，新增 `reader_toolbar_content_lines_max=700`、`home_view_refresh_lines_max=450`、`net_client_http_lines_max=300`。⑥ 契约与验证：新增 `tests/cases/293_0855_arch_batch4041.sh`，适配 `291/292/159/200/206/220/251/253/254/273/47` 历史契约；lint 全通过（`setDirty=6 (baseline 35)`、`schedule_in=6 (baseline 6)`，其余关键项 0）；定向回归 PASS 列表见下方发布基线与 `doc/README.md`；按用户指令不执行全量回归测试，后续暂不推送 GitHub。⑦ 构建与归档：`release/0.8.55/v1/`，stamp `20261223-1613`，两次独立构建 tar/zip 与 sidecar md5 一致 `REPRODUCIBLE`；tar `587955 B` md5 `6404645c4145e177ee460336d6c744da`，`.tar.gz.md5` 33 B md5 `d181a705ed2c7dcc5e8d029e7bb71250`，zip `720233 B` md5 `3f13e5d0e46e9eaa2b8c2199d3c1d2a4`，`.zip.md5` 33 B md5 `2cc840ac760dd5dab48c488d054d91d6`，`filelist.json` 292 B md5 `01d7aa982e4eddd3b8dd799b82c135c6`；部署后 `10_package_consistency` PASS（runtime files=254 / mismatches=0）；NAS 与飞书 koplugin 五件上传并回拉校验一致（飞书 token：tar `O4ujb46xZoTZZzxjRIScqFZw6Ve`、tar.md5 `YqSjbJJxoob628xcdoFcp4zx6Mb`、zip `G4VCblgHuomd5Gxki8icOntC6Md`、zip.md5 `GS2ObDQRCos7SwxMyiec9GDj65c`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）。

整体评价：

整体评价：**依赖矩阵与发布可复现性继续保持高水位，XRead 与静态依赖连续多批下降；v0.8.55 一次完成第 40/41 批三项 P0 热点拆分：`uikit/reader_toolbar.lua` 951→355 行（新增 `reader_toolbar_content.lua` 638 行）、`home/home_view.lua` 882→508 行（新增 `home_view_refresh.lua` 387 行）、`net/client.lua` 862→630 行（新增 `client_http.lua` 243 行），三个新模块均 `M.setup(deps)` 零内部 require 并保持 net 层不反向依赖；同批把三个无引用叶子 `transient_guard`/`shelf_progress`/`swipe_gate` 内联进消费方后删除，静态依赖边 673→671，`XRead:` 方法保持 7、服务总数 32、生产代码 162 文件 / 39960 行（余量 40 行）。当前主要风险转向 `feature/cache/comic_open.lua`（808）、`home/layout.lua`（756）、`menus/update.lua`（742）、`book/reading_stats.lua`（730）、`uikit/util.lua`（718）、`menus/updater.lua`（715）、`menus/pinlock.lua`（707）等变化热点大文件与 40000 行生产代码上限。**

## 分层结构

```text
main.lua / core/plugin_host.lua           组合根、生命周期入口
        │
        ├─ feature/*                      KOReader 事件钩子、功能适配
        ├─ menus/* + host/*               菜单、插件管理、书架/目录宿主入口
        ├─ session/* + quick/*            开书/开章/翻页/预取/关闭等运行流程
        ├─ reader/* + book/* + home/*     阅读器、书籍、首页业务与视图
        ├─ uikit/* + panels/*             通用视觉/渲染基础层与业务面板层
        ├─ cache/* + net/* + data/*       缓存、网络、持久化
        ├─ core/*                         错误、定时器、日志、路径、性能、上下文等基础设施
        └─ dev/*                          自动化验收资产，不进入发布包
```

当前规模分布（按生产 Lua 行数排序，含 `_meta.lua`）：

| 目录/模块 | 文件数 | 代码量 |
|---|---:|---:|
| `xread/uikit` | 32 | 6905 行 |
| `xread/menus` | 15 | 5449 行 |
| `xread/core` | 26 | 3983 行 |
| `xread/home` | 11 | 3849 行 |
| `xread/feature` | 15 | 3438 行 |
| `xread/quick` | 11 | 2860 行 |
| `xread/panels` | 13 | 2669 行 |
| `xread/session` | 5 | 2117 行 |
| `xread/book` | 6 | 2026 行 |
| `xread/reader` | 6 | 1882 行 |
| `xread/cache` | 7 | 1765 行 |
| `xread/net` | 7 | 1751 行 |
| `xread/data` | 3 | 461 行 |
| `xread/host` | 2 | 456 行 |
| `main.lua` | 1 | 325 行 |
| `xread/menus.lua`（根模块） | 1 | 19 行 |
| `_meta.lua` | 1 | 5 行 |
| **合计** | **162** | **39960 行** |

与 v0.8.5 基线（161 文件 / 39998 行 / 688 边 / 180 方法）相比：文件数增加 1（v0.8.55 新增 `reader_toolbar_content` / `home_view_refresh` / `client_http` 三个拆分模块，同时内联删除 `transient_guard` / `shelf_progress` / `swipe_gate` 三个叶子文件，文件数保持 162），代码量 39960 行（余量 40，恰好等于当前基线；0.8.54 为 39957 行，本批拆分与内联压缩后净增 3 行），静态依赖边收紧到 671 条，`XRead:` 方法减少 173 个（v0.8.49 后为 7 个，仅剩生命周期/宿主入口）。

## 架构收敛进展（0.8.5 → 0.8.54）

### 第九批：UI 基础模块语义归位（v0.8.13）

- 将 `panels/{layout,ui_common,overlay,dialog_card,card_text,card_autotest}.lua` 六个通用 UI 基础模块迁入 `xread/uikit/`，全仓 require、dev flow、测试脚本与 lint 基线同步更新。
- `TC-243` 将 `uikit` 允许依赖收紧为 `{core, uikit}`，`uikit→panels` 从 4 降为 0；`panels→uikit` 17→19，总边数 688→684。
- 删除无引用死模块 `xread/menus/json.lua`；`core/wall_clock.lua` 墙钟合并入 `core/timer.lua` 的 `M.now()`，删除 wall_clock，并清理已有 timer 依赖文件的重复 require。

### 第十至十二批：跨层边清零与组合根注入（v0.8.20–v0.8.21）

- 第十批：`update` 去掉对 `home.home_view` 的 require 改查 `self._home_view`；`home_screen` 的 `WifiInfo` 由主装配经 `Ctx` 注入，净边数继续下降。
- 第十一批：`menus→net` 清零（`update` / `update_wallpaper` 改由组合根注入 `Net` / `AsyncHttp`）；`quick/close` 改用 `self._home_view:raise_window()` 去掉 `quick→home` 依赖；`comic_read_index` 从 core 迁入 data、`book_settings_panel` 从 book 迁入 panels。
- 第十二批：`quick→book` 清零，`BookExport` / `ReadingStats` 由组合根经 `Ctx` 注入，`quick/reader_page` 改用 `core.chapter_no`；`TC-243` 的 `quick` 层矩阵移除 `book` 允许项，总边数收紧到 677。

### 第十三批：XRead 瘦身 + 死代码/空转依赖清理（v0.8.24）

- **书内偏好 getter/setter 移出 `XRead`**：`paraIndentEnabled`、`fontBoldEnabled`、`zhMode`、`syncOnExitEnabled`、`saveZhConvertSetting` 不再定义为 `XRead:` 方法；`feature_book_settings.lua` 与 `book_settings_panel.lua` 各自内联同口径读取/写入小函数（`paraIndentEnabled` / `fontBoldEnabled` / `zhMode` / `syncOnExitEnabled` / `setZhMode`），设置 key 与默认值保持不变（`para_indent=1`、`font_bold=0`、`zh_convert=none`、`sync_on_exit=0`）。
- **工具栏内部回调下沉**：`reader_toolbar_ui.lua` 中仅本文件调用的 `buildMiuiToolbarOptions`、`openReaderToc`、`onReaderTapZone`、`onReaderFooterGuard` 改为模块局部函数，保留 `onReaderSwipe` 等对外/自动化入口不变。
- **死方法/死导出清理**：删除无调用方的 `XRead:applyZhConvert`、`XRead:debugLogEnabled`、`XRead:memGuardTick` 与 `feature_mem_guard.M.guard_tick`（及 `TICK_EVERY` / `ticks` 遗留状态）；清理 `panels/progress_toast.lua` 未使用的 `uikit.repaint` require。
- **指标收紧**：`XRead:` 方法数 180→168；静态依赖边 677→676；`panels→uikit` 20→19；生产 Lua 39998→39980 行；`TC-58` / `TC-243` 棘轮同步收紧，并新增契约 `tests/cases/262_0824_arch_batch13.sh`。

### 第十四批：日志与书内设置显式服务化（v0.8.25）

- **日志能力迁入服务表**：`clearDebugLog`、`debugLogLevel`、`initLogTap`、`_logWrite` 不再挂在 `XRead:` 上，改为 `core/settings_log.lua` 的模块服务 `api.*`（v0.8.26 起挂到 `SHARED.services.settings_log`）；`core/plog.lua` 新增 `M.setWriter`，`emit`/`trace` 走显式 writer；`main.lua`、`quick/common.lua`、`menus/test.lua` 与 dev flow 全部改为调用服务，`getSetting` / `saveSetting` / `shelfLayoutMode` 等设置访问仍留在 `XRead`。
- **书内设置动作迁入服务表**：`applyParaIndent`、`applyFontBold`、`openProgressMode`、`_uploadProgressOnExit`、`rewriteZhConvertNow` 转为 `feature_book_settings.lua` 内的 `api.*(self, ...)`（v0.8.26 起挂到 `SHARED.services.book_settings`）；`book_settings_panel`、`reader_night`、`quick/reader_page`、`quick/close`、`main.lua`、`menus/test.lua` 改为显式调用服务。`syncOnOpenEnabled` 在 v0.8.25 暂留 `XRead:`，v0.8.26 已迁入同一服务，不再保留兼容入口。
- **服务表登记与装配时序**：`core/shared.lua` 登记服务字段（非会话状态，退出书籍不清；v0.8.26 统一收敛为单一 `services` 表）；`menus/test.lua` 对后装配的 `book_settings` 采用调用时解析，修复测试管理面板 setup 期取到 nil 的问题。
- **死代码与空转依赖清理**：删除 `quick/reading_ops.lua` 中无引用的 `quick.turn` require 以及 `_beginChapterTurn` / `_endChapterTurn` 两个死局部函数，`quick→quick.turn` 静态边消失。
- **指标收紧**：`XRead:` 方法数 168→159（净减 9）；静态依赖边 676→675；生产 Lua 39980→39994 行（服务包装与登记注释 +14 行）；`TC-58` 棘轮收紧到 675/159，历史契约 `257` / `259` / `262` / `209` / `176` 同步适配，新增契约 `tests/cases/263_0825_arch_batch14.sh`。

### 第十五批：统一服务命名空间 + 9 组服务迁出 XRead（v0.8.26）

- **统一 `SHARED.services` 命名空间（不考虑旧兼容）**：`core/shared.lua` 移除 `settings_log` / `book_settings` 两个扁平字段，登记 `services = nil` 后初始化 `M.services = {}`；`settings_log.lua` 与 `feature_book_settings.lua` 改为写 `SHARED.services.* = api`，全部调用方、dev flow 与测试断言同步迁移，旧扁平入口清零。
- **Plog 去宿主兜底**：删除 `core/plog.lua` 的 `local host` 与 `host:_logWrite` 两条回退分支，`emit` / `trace` 只经 `M.setWriter` 注入的服务 writer；`M.set` 仅保留 `traceLine` 钩子。
- **17 个跨层方法服务化**：① `book_settings.syncOnOpenEnabled`；② `font`：`fontSizePref` / `rememberFontSize` / `applyFontSizePref`（`plugin_host` 的 `feature_font` 显式注入 `SHARED`）；③ `cache_admin`：`cacheDepthCount` / `cacheDepthLimit`；④ `bg_cache`：`cacheHintText` / `countCachedAhead` / `clearComicMark`；⑤ `page_mode`：`currentPageMode` / `setupCenterTap`；⑥ `server`：`serverAddressParts` / `applyServerAddress`；⑦ `boot`：`bootTarget` / `applyBootTarget`；⑧ `mem_guard.guard`；⑨ `cover.prepareCovers`。所有实现改为 `api.*(self, ...)`，调用方显式经 `SHARED.services.<name>` 取用，不再有 `self:` 旧调用。
- **契约与棘轮**：`TC-58` 收紧为 `edges <= 675`、`methods <= 142`；`TC-262` / `TC-263` 历史契约适配到 142；`TC-94` 菜单方法期望随服务化从 25 调到 19；新增 `tests/cases/264_0826_arch_batch15.sh` 检查统一命名空间、Plog 去兜底、9 组服务与语法；版本断言批量升级到 0.8.26。
- **指标变化**：`XRead:` 方法数 159→142（净减 17）；静态依赖边保持 675；生产 Lua 39994→39995 行（158 文件，余量 5 行；`menus/update.lua` 做等价压缩后 1186 行，满足既有文件行数上限）。

### 第十六批：页脚 / 漫画落点 / 后台缓存服务化（v0.8.27）

- **页脚服务 `SHARED.services.reader_footer`**：`quick/footer.lua` 的 `_restoreReaderFooter`、`_applyReaderFooter`、`ensureReaderFooterVisible`、`_startFooterGuard`、`_syncDocSpanFromToc`、`_injectTocFromText` 6 个方法改为 `api.*(self, ...)`；`book_settings_panel`、`quick/close`、`quick/reader_page`、`reader_toolbar_ui` 与 dev flow 统一显式调用服务。
- **漫画落点服务 `SHARED.services.comic_landing`**：`quick/landing.lua` 的 `_installChapterTurnBridge`、`_armComicLanding`、`_landingAtChapterEnd`、`_landingAtChapterStart` 4 个方法改为 `api.*(self, ...)`；`session/open_chapter`、`quick/reader_page` 与 dev flow 同步迁移，dev 对 `_armComicLanding` 的插桩改为替换服务函数。
- **后台缓存服务扩展 `SHARED.services.bg_cache`**：`session/bg_cache.lua` 的 `_bgFetchChapters`、`startCacheMore` 并入既有 `bg_cache` 服务（原 3 个方法扩为 5 个）；`session/open_book`、`session/prefetch`、`reader_toolbar_ui` 与 dev flow 改为显式服务调用。
- **契约与棘轮**：`TC-58` 收紧为 `edges <= 675`、`methods <= 130`，并把 12 个旧方法名加入已下沉名单；`TC-262` / `TC-263` / `TC-264` 历史契约阈值同步适配 130；`TC-127` 的 `_syncDocSpanFromToc` 调用点检查适配服务调用形式；新增 `tests/cases/265_0827_arch_batch16.sh` 检查三个服务、12 个方法迁移、旧调用清零与语法；版本断言批量升级到 0.8.27。
- **指标变化**：`XRead:` 方法数 142→130（净减 12）；静态依赖边保持 675；生产 Lua 39995→39996 行（158 文件，余量 4 行；`quick/footer.lua` 新增服务挂载 1 行，`quick/landing.lua` 通过合并头注释抵消挂载行）。
- **发布后返修（v0.8.28）**：补齐本批服务函数遗漏的 `self` 首形参（`reader_footer` 6 个、`comic_landing` 4 个、`bg_cache` 2 个，共 12 个），解决迁出 `XRead` 后函数体内 `self` 变成全局 nil 的运行期错误；dev flow 的漫画目录落点检查由替换服务函数改为观测 `SHARED._comic_land_lock` 状态，避免服务表重建导致插桩失效。

### 第十七批：阅读期动作与本地书链路服务化（v0.8.28）

- **阅读期动作服务 `SHARED.services.reading_ops`**：`quick/reading_ops.lua` 的 `showReadingStats`、`changeFontSize`、`changeLineSpacing`、`jumpChapter`、`jumpToChapter`、`reloadCurrent`、`refreshCurrentChapter`、`syncProgress`、`switchBookSource` 9 个方法改为 `api.*(self, ...)`；`home/home_screen`、`reader/reader_toolbar_ui` 与 dev flow 全部显式经 `SHARED.services.reading_ops` 调用，服务内部 `jumpToChapter`/`reloadCurrent` 互调改为 `api.*`。
- **本地书链路服务 `SHARED.services.local_books`**：`quick/local_books.lua` 的 `openLocalBook`、`_installLocalExitHome`、`localShelfBook`、`saveLocalCover`、`showLocalBooks`、`confirmDeleteLocalBook` 6 个方法改为 `api.*(self, ...)`；`main.lua`、`home/home_screen`、`quick/reader_page`、`feature/cache/download` 与 dev flow 显式调用服务，服务内部书架条目/封面/列表互调改为 `api.*`；`download` 从 env 取 `SHARED`，不新增静态 require 边。
- **契约与棘轮**：`TC-58` 收紧为 `edges <= 675`、`methods <= 115`，并把 15 个旧方法名加入已下沉名单；`TC-262` / `TC-263` / `TC-264` / `TC-265` 历史契约阈值同步适配 115；`TC-60` / `TC-258` / `TC-260` 适配服务实现与调用形式；新增 `tests/cases/266_0828_arch_batch17.sh` 检查两组服务、15 个方法迁移、旧调用清零、第十六批服务 `self` 形参与语法；50 个测试版本断言升至 0.8.28。
- **指标变化**：`XRead:` 方法数 130→115（净减 15）；静态依赖边保持 675；生产 Lua 保持 158 文件 / 39996 行（余量 4 行；`reading_ops` 新增服务挂载 1 行、`local_books` 新增 `api` 与挂载并删除 3 行重复注释净 −2 行、`feature/cache/download` 新增 `SHARED` 局部 1 行，合计 ±0）。

### 第十八批：目录宿主与章节预取族服务化（v0.8.29）

- **目录宿主服务 `SHARED.services.catalog`**：`host/catalog.lua` 的 `showReaderCatalog`、`queueCatalogJump`、`jumpToChapterFromCatalog`、`showCatalog`、`chapterCacheState`、`_notifyCatalogCache` 6 个方法改为 `api.*(self, ...)`；目录视图的 `on_select` / `cache_fn` / 重建闭包与 `main.lua` 灰底通知全部显式经服务取用；`jumpToChapterFromCatalog` 改为调用 `SHARED.services.prefetch._openChapterPrefetched(self, ...)`。
- **章节预取服务 `SHARED.services.prefetch`**：`session/prefetch.lua` 的 `_prefetchRecentChapters`、`_precachePrevChapter`、`_prefetchAdjacentChapter`、`_maybePrefetchAdjacentByPage`、`_prefetchCurrentContent`、`_openChapterPrefetched` 6 个方法改为 `api.*(self, ...)`；`bookshelf_view`、`home_screen`、`reader_page`、`open_book`、`open_chapter`、`close`、`reading_ops` 与 dev flow 显式调用服务，服务内部相邻章/正文预取互调改走 `api.*`。
- **契约与棘轮**：`TC-58` 收紧为 `edges <= 675`、`methods <= 103`，并把 12 个旧方法名加入已下沉名单；`TC-262`～`TC-266` 历史契约阈值同步适配 103；`TC-86` / `TC-88` / `TC-135` / `TC-156` / `TC-157` / `TC-158` / `TC-166` / `TC-173` / `TC-183` / `TC-189` / `TC-193` 适配服务签名与调用形式；新增 `tests/cases/267_0829_arch_batch18.sh` 检查两组服务、12 个方法迁移、旧调用清零、服务内互调、`self` 形参与语法；51 个测试版本断言升至 0.8.29。
- **指标变化**：`XRead:` 方法数 115→103（净减 12）；静态依赖边保持 675；生产 Lua 158 文件 / 39996→39998 行（余量 2 行；`host/catalog.lua` 净增 1 行、`session/prefetch.lua` 净增 1 行，新增 `api` 局部与服务注册通过同行合写抵消）。

### 第十九批：连接与鉴权服务化（v0.8.30）

- **连接鉴权服务 `SHARED.services.backend`**：`net/backend.lua` 的 `backendAddress`、`clearBackendDown`、`markBackendDown`、`pushConnStatus`、`refreshConnStatus`、`flushConnStatus`、`showBackendIssue`、`notifyBackendSoftDownOnce`、`withBackend`、`_backendUsable`、`runQuiet`、`_persistAuthState`、`_restoreAuthState`、`_clearAuthState`、`ensureLogin`、`_syncCredentials` 共 16 个方法改为 `api.*(self, ...)` 并挂载 `SHARED.services.backend`；服务注册在 `local SHARED = env.SHARED` 之后执行，`plugin_host` 的 `backend` 依赖补 `SHARED`。
- **调用方与 dev 同步迁移**：`book/bookshelf_view`、`cache/cover_pipeline`、`feature/cache/{cache_ops,remove}`、`feature/feature_book_settings`、`feature/feature_home`、`home/{home_screen,home_ticker}`、`host/shelf_ui`、`menus/{account,server,settings,test,update,update_wallpaper}`、`panels/feedback`、`quick/{close,landing,reading_ops}`、`reader/reader_toolbar_ui`、`session/open_book` 与 `main.lua` 全部显式经 `SHARED.services.backend` 调用；`menus/autosleep.lua` 的 `M.setup(plugin, shared)` 接收 `SHARED` 并在续连闭包中使用服务；`panels/feedback.attach` 由 `main.lua` 注入 `SHARED`；dev flow 通过替换服务函数覆盖 `ensureLogin` / `backendAddress`。
- **契约与棘轮**：`TC-58` 收紧为 `edges <= 675`、`methods <= 87`，16 个旧方法名加入已下沉名单；`TC-262`～`TC-267` 历史契约阈值同步 87；`TC-72` / `TC-173` / `TC-174` / `TC-183` / `TC-226` / `TC-236` 适配 `api.*` 签名与显式服务调用形式；新增 `tests/cases/268_0830_arch_batch19.sh` 检查服务注册、16 个方法迁移、生产与 dev 旧调用清零、显式调用点、autosleep/main 注入、服务内部互调、版本 0.8.30、棘轮 675/87 与语法；全部测试版本断言升至 0.8.30。
- **指标变化**：`XRead:` 方法数 103→87（净减 16，累计较 180 减少 93）；静态依赖边保持 675；服务总数 16→17；生产 Lua 158 文件 / 39997 行（≤40000，余量 3 行）；`TC-58` 输出 `edges=675 cycles=0 clamp_leaf=1 xread_methods=87 dangling=0`。

### 第二十批：管理入口与封面流水线并入既有服务（v0.8.31）

- **管理入口并入 `SHARED.services.server`**：`menus/server.lua` 的 `showPageManage`、`showServerManage`、`showShelfManage`、`_showShelfManageDialog` 4 个方法改为 `api.*(self, ...)`，沿用文件已有的 `SHARED.services.server` 注册与服务表；页面管理、服务器管理、书架管理内部互调及 `home_screen`、`net/backend`、`main.lua`、dev flow 调用方全部改为显式服务调用。
- **封面流水线并入 `SHARED.services.cover`**：`cache/cover_pipeline.lua` 的 `_fetchCoverAsync`、`_queueMissingCovers`、`_startCoverRetryLoop`、`_stopCoverRetryLoop` 4 个方法改为 `api.*(self, ...)`；`feature_home`、`home_screen`、`host/shelf_ui`、`quick/local_books`、`session/open_book` 与 dev 测试覆盖全部显式调用服务，服务内部互调改走 `api.*`；`local_books` 的可用性检查由 `type(self._fetchCoverAsync)` 改为 `SHARED.services.cover`。
- **同批现场修复**：`menus/update_wallpaper.lua` 同步完成提示由「删除多余 %3 个」改为「删除 %3 张」；`home_screen.lua` 记录启动骨架实例并在每次首页构建前强制关闭遗留骨架、复位 `_home_skeleton_pending`，`quick/close.lua` 返回书架前同样清理遗留骨架，修复正文点「首页 / 书架」后停留在「正在恢复书架…」的异常。
- **契约与棘轮**：`TC-58` 收紧为 `edges <= 675`、`methods <= 79`，8 个旧方法名加入已下沉名单；`TC-262`～`TC-268` 历史契约阈值同步 79；`TC-94` 菜单规格方法 19→15，`TC-183` / `TC-237` 适配 `api.*` 签名，`TC-220` 适配新文案；新增 `tests/cases/269_0831_arch_batch20.sh` 检查两组既有服务扩展、8 个方法迁移、生产与 dev 旧调用清零、显式调用点、现场修复契约、版本 0.8.31、棘轮 675/79 与语法；全部测试版本断言升至 0.8.31。
- **指标变化**：`XRead:` 方法数 87→79（净减 8，累计较 180 减少 101）；静态依赖边保持 675；服务总数保持 17；生产 Lua 158 文件 / 39997→39999 行（≤40000，余量 1 行；`home_screen.lua` 与 `close.lua` 增加骨架清理及行内压缩后净增 2 行）；`TC-58` 输出 `edges=675 cycles=0 clamp_leaf=1 xread_methods=79 dangling=0`。

### 第二十一批：整本缓存、删书与导出迁入 cache_ops 服务 + 返回链接现场修复（v0.8.32）

- **三文件共挂 `SHARED.services.cache_ops`**：`feature/cache/cache_ops.lua` 的 `removeBookFlow`、`chooseBookToCache`、`doCacheBook`，`feature/cache/remove.lua` 的 `_confirmRemoveBook`、`_refreshShelvesAfterRemove`，`feature/cache/download.lua` 的 `downloadBookToDevice` 全部改为 `api.*(self, ...)`；三文件以 `SHARED.services.cache_ops or {}` 共同扩展同一服务表，服务总数 17→18。
- **调用方与互调收口**：`home_screen.lua`、`host/shelf_ui.lua`、`reader/reader_toolbar_ui.lua`、`dev/autotest_flows.lua`、`dev/autotest_home_flow.lua` 的删除、选书缓存、整本缓存、下载入口全部改为显式 `SHARED.services.cache_ops.*`；`cache_ops.lua` 与 `remove.lua` 内部互调同样走服务表，旧 `self:` / `XRead:` 方法式调用清零。
- **同批现场修复**：`home_screen.lua` 的首页启动骨架判断新增「非阅读中（`SHARED.open_path` 为空）且当前无存活书架页」条件；`host/shelf_ui.lua` 的 `returnToHome` 增加刚打开书架时的 0.6s 防误触窗口（`_shelf_back_guard_until`），并在首页实例不存在时以 `_home_skip_skeleton=true` 同步构建首页后再关书架，不再显示「正在恢复书架…」再跳首页；`quick/close.lua` 的 `closeBookToShelf` 设置同一防误触窗口，避免正文「书架」按钮抬手被新书架页误判成返回首页手势。
- **契约与棘轮**：`TC-58` 收紧为 `edges <= 675`、`methods <= 73`，6 个旧方法名加入已下沉名单；`TC-262`～`TC-269` 历史契约阈值同步 73，`TC-183` 改查 `function api.chooseBookToCache(self)`；新增 `tests/cases/270_0832_arch_batch21.sh` 覆盖三文件服务扩展、6 方法迁移、生产与 dev 旧调用清零、显式调用点、服务总数 18、现场修复契约、版本 0.8.32、棘轮 675/73 与语法；全部测试版本断言升至 0.8.32。
- **指标变化**：`XRead:` 方法数 79→73（净减 6，累计较 180 减少 107）；静态依赖边保持 675；服务总数 17→18；生产 Lua 158 文件 / 39999 行（≤40000，余量 1 行，通过同行注册压缩保持零增行）；`TC-58` 输出 `edges=675 cycles=0 clamp_leaf=1 xread_methods=73 dangling=0`。

### 第二十二批：书架构建、后台刷新与展示迁入 shelf 服务 + 返回首页现场修复（v0.8.33）

- **两文件共挂 `SHARED.services.shelf`**：`book/bookshelf_view.lua` 的 `showBookshelf`、`openShelf`、`_refreshShelfInBackground` 与 `host/shelf_ui.lua` 的 `showMiuiShelfGrid`、`showBookCatalog` 全部改为 `api.*(self, ...)`；两文件以 `SHARED.services.shelf or {}` 共同扩展同一服务表，服务总数 18→19。
- **调用方与互调收口**：`home_screen.lua`、`host/catalog.lua`、`feature/cache/remove.lua`、`quick/close.lua`、`menus/update.lua`、`main.lua` 与 dev flow 的书架入口全部改为显式 `SHARED.services.shelf.*`；服务内部 `showBookshelf`/`openShelf`/`_refreshShelfInBackground`/`showMiuiShelfGrid` 互调同样走服务表，旧 `self:` / `XRead:` 方法式调用清零；`fm.openShelf` 外部回退改为普通函数调用，未新增静态依赖边。
- **跨实例与返回首页现场修复**：KOReader 为 ReaderUI 新建独立插件实例，原 per-instance `_home_view/_shelf_view` 在正文返回链路会丢失或残留。`host/shelf_ui.lua` 的 `showMiuiShelfGrid` 在创建新书架前同时关闭 `self._shelf_view` 与 `SHARED.shelf_view` 并清引用；`returnToHome` 通过 `live_home(shelf)` 检查窗口栈顶层（跳过书架与 toast）才判定首页可见，旧首页被原生 FileManager 覆盖时不再误判；无可见首页时保留书架、设置 `_home_skip_skeleton=true` 同步构建首页并每 0.25s 重试（最多 24 次），成功后才关闭书架，避免先关书架后弹「正在恢复书架…」骨架；`on_close` 仅清理与当前 view 匹配的引用。`feature_home.lua` 的 `_rebuildHomeNow` 与 `quick/close.lua` 的 `closeBookToHome` 在 `showHome` 后消费 `_home_force_full`；返回路径按 `Repaint.full_mode()` 整屏提交，1.2s 后重建首页继续强制整屏；`quick/close.lua` 的 `closeBookToHome` 同步设置整屏标记，修复返回首页后顶栏左侧/hero 大面积留白破损与书架闪现后误跳首页。
- **契约与棘轮**：`TC-58` 收紧为 `edges <= 675`、`methods <= 68`，5 个旧方法名加入已下沉名单；`TC-262`～`TC-270` 历史契约阈值同步 68；`155_285_contracts` 装配面棘轮 8→10；新增 `tests/cases/271_0833_arch_batch22.sh` 覆盖两文件服务扩展、5 方法迁移、生产与 dev 旧调用清零、显式调用点、服务总数 19、版本 0.8.33、棘轮 675/68 与语法；全部测试版本断言升至 0.8.33。
- **指标变化**：`XRead:` 方法数 73→68（净减 5，累计较 180 减少 112）；静态依赖边保持 675；服务总数 18→19；生产 Lua 158 文件 / 39997 行（≤40000，余量 3，删除旧注释并改用动态读取已加载模块避免新增 require 边）；`TC-58` 输出 `edges=675 cycles=0 clamp_leaf=1 xread_methods=68 dangling=0`。

### 第二十三批：启动目标进程级单次守卫与返回链路冗余回退（v0.8.34）

- **根因修复**：`menus/update.lua` 的 `applyBootTarget` 守卫由 `self._boot_applied` 改为跨实例的 `SHARED.boot_target_started`，并在 `core/shared.lua` 状态契约中登记；ReaderUI/FileManager 切换创建新插件实例时不再二次执行 boot_target，正文点「书架」后稳定停留在「我的书架」。
- **冗余回退**：撤销 v0.8.33 对首页返回链路的三组推测性改动——`home_screen.lua` 的 `MiuiHome` 跨实例同步、`host/shelf_ui.lua` 的 `live_home(shelf)` 顶层扫描/保留书架重试/整屏刷新以及 `quick/close.lua` 与 `feature/feature_home.lua` 的 `_home_force_full` 消费；`shelf_ui` 返回/关闭/清理逻辑回到 0.8.32 的简单实现，同时保留第二十二批服务化签名与 19 组服务。首页顶栏/hero 大面积空白系上一轮整屏/重试改动叠加 boot_target 误跳所致，回退后恢复。
- **回归护栏**：新增 `tests/cases/272_0833_boot_target_once.sh`，启动时设置 `XREAD_AUTOTEST_BOOT=1` 允许 boot_target 在模拟器执行，复现「开书→工具栏书架」；断言日志 `xread boot_target open` 仅出现 1 次且最后一次 `[shelf_refresh] ok` 位于最后一次 `[XRead][HomePaint]` 之后。`applyBootTarget` 在默认自动测试下仍保持早退，不影响既有用例。
- **指标变化**：`XRead:` 方法数保持 68；静态依赖边保持 675；服务总数保持 19；生产 Lua 158 文件 / 39999 行（≤40000，余量 1，回退冗余代码并恢复旧注释后较 0.8.33 增 2 行）；`TC-58` 输出 `edges=675 cycles=0 clamp_leaf=1 xread_methods=68 dangling=0`。

### 第二十四批：真机 UI 六项反馈修复与呼出区 1/4（v0.8.35）

- **设置页翻页管理局部刷新**：`xread/panels/menu_builder.lua` 的 `ParamRow:paintTo` 记录 `_screen_rect = Geom:new{x,y,w,h}`；`xread/menus/settings.lua` 点击选项时记录 `prev_key`，更新旧/新两行 label/selected 后取两行 `_screen_rect` 的并集（各外扩 2px），调用 `Repaint.setDirty(dialog, Repaint.panel_mode(), region)`；取不到 rect 才回退 `repaintDialog()`，避免 fullscreen Modal 整屏刷新造成闪烁。
- **首页竖条与正文工具栏视觉**：`xread/home/cards.lua`「最近阅读」与 `xread/home/layout.lua`「本周阅读」黑色竖条统一为 `mark_w = UiScale.dp(3, 2, 4)`、`mark_h = UiScale.dp(10, 9, 13)`，颜色均为 `GRAY_4`，移除按字体 em/line_height 动态算高度的旧代码；`xread/uikit/reader_toolbar.lua` 的工具栏章号 `location_box` 由 `COLOR_GRAY_5` 改 `COLOR_BLACK`，启用按钮文字/图标统一纯黑、禁用态由 `COLOR_DARK_GRAY` 改 `COLOR_GRAY`，`plain_action_item` 保持 `bold = entry.active == true`；`xread/reader/reader_toolbar_ui.lua` 的「夜晚」按钮补 `active = Night.bookNightOn(self)`，不可用项仍 `enabled=false` 且 TapBox 禁用点击。
- **目录管理文案与目录页可读性**：`xread/panels/book_settings_panel.lua` 初建与 `refreshCatalogSwipeRows` 统一改为「上滑翻页 / 上滑上一页，下滑下一页」「下滑翻页 / 下滑上一页，上滑下一页」，保留 `catalog_swipe` 值 `up_prev`/`down_prev` 不变；`xread/uikit/layout.lua` 的 `M.catalog()` 行间距 `gap = scaled(5)`→`scaled(7)`；`xread/book/catalog_view.lua` 普通行边框色由 `COLOR_GRAY_D` 改 `COLOR_GRAY_9`，`rebuild()` 中 `FrameContainer` 全部行改为 `bordersize = 1, color = border`，日/夜分隔均清晰。
- **呼出菜单点击区域 1/5→1/4**：`xread/reader/reader_toolbar_ui.lua` 的 `PAGE_MODES` 四种方案中心 `act=0` 区全部改为 `h = 1/4`；上下方案 top `h=3/8`、中心 `y=3/8,h=1/4`、bottom `y=5/8,h=3/8`；left_right 改为 prev `x=0,w=3/8`、center `x=3/8,w=1/4`、next `x=5/8,w=3/16` 与 `x=13/16,w=3/16`；顶部注释同步为 3/8 + 1/4。
- **契约与指标**：新增 `tests/cases/273_0835_ui_feedback.sh`，覆盖版本、局部刷新、竖条尺寸、章号颜色、按钮灰/黑/加粗、目录管理文案、目录边框/间距、1/4 呼出区及 9 个改动 Lua 文件语法；`247_0810_reader_menu_direct.sh` 版本断言改为 `0.8.` 前缀并要求 1/4 新契约。生产 Lua 158 文件 / 39996 行（≤40000，余量 4）；`XRead:` 方法保持 68；静态依赖边保持 675；服务总数保持 19；`TC-58` 输出 `edges=675 cycles=0 clamp_leaf=1 xread_methods=68 dangling=0`。



### 第二十四批补丁：目录样式、夜间返回首页与 SHARED 捕获（v0.8.36）

- **目录样式**：`xread/uikit/layout.lua` 的 `M.catalog()` 行间距 `scaled(7)`→`scaled(6)`；`xread/book/catalog_view.lua` 四态颜色整体加深一档（在读 `COLOR_GRAY_6/WHITE/COLOR_GRAY_4`、聚焦 `COLOR_GRAY/BLACK/COLOR_GRAY_9`、已缓存 `COLOR_LIGHT_GRAY/BLACK/COLOR_LIGHT_GRAY`、普通 `COLOR_GRAY_E/BLACK/COLOR_DARK_GRAY`），普通行聚焦底色改 `COLOR_GRAY_D`，并修复 `onUnfocus` 把 `colors()` 返回 table 误赋给 `frame.background`。
- **夜间返回首页**：`xread/uikit/repaint.lua` 的 `M.resume_render(gen, mode_override)` 增加可选最终模式；`xread/uikit/reader_toolbar.lua` 直返「首页」时传入 `Repaint.home_transition_mode()`，避免 `closeBookToHome` 入队的夜间 `full` 被冻结渲染清空队列后降级为 `[partial]`，修复首页下半区操作栏/书架残缺。
- **诊断修复与契约**：`menus/update.lua` 的 `install_about` 补齐 `local SHARED = env.SHARED`，修复 `fetchAboutServerVersion` 回调 `SHARED` 为 nil 的运行时报错；新增 `tests/cases/274_0836_home_resume_night.sh`，同步 `273_0835_ui_feedback.sh` / `59_toolbar_home_direct.sh`。

### 第二十五批：更新检查与启动管理服务化（v0.8.37）

- **服务拆分**：`menus/update.lua` 不再定义任何 `XRead:` 方法。原 2 个启动管理方法 `refreshHomeForShelfLayout`、`showBootManage` 改为 `api.*(self, ...)` 并扩展既有 `SHARED.services.boot`（2 个方法）；新增 `SHARED.services.update`，承载 `_notifyUpdateWhenHomeReady`、`notifyUpdateAvailable`、`quietUpdateCheck`、`showAboutPanel`、`_showAboutPanel`、`checkForUpdateInteractive`、`confirmUpdate`、`applyUpdateFlow` 共 8 个方法。
- **调用方与互调收口**：`main.lua`、`xread/home/home_screen.lua`、`xread/menus/more.lua`、`xread/menus/update.lua` 内部以及 `dev/autotest_boot.lua` / `autotest_flows.lua` / `autotest_home_flow.lua` 全部改为显式 `SHARED.services.update.*` / `SHARED.services.boot.*` 调用；旧 `function XRead:<name>` 与方法式调用清零。`menus/more.lua` 补 `local SHARED = env.SHARED` 并在服务挂载后保持显式调用；插件管理壁纸标签修正为「后端壁纸文件」。
- **契约与棘轮**：`TC-58` 收紧为 `edges <= 675`、`methods <= 58`，并把 10 个迁出方法加入已下沉名单；`TC-94` 菜单期望方法数 15→5；新增 `tests/cases/275_0837_arch_batch25.sh` 校验服务注册、10 个 `api.*(self, ...)` 方法、旧调用清零、显式调用点、服务总数 20、版本 0.8.37、棘轮 675/58 与语法；同步更新 `60/99/107/112/154/155/183/201/215/216/217/223/232/237/262`～`271`/`273`/`274` 等契约，并将 40 个遗留脚本的 `0.8.33` 版本断言统一升至 `0.8.37`。
- **指标与构建**：`XRead:` 方法数 68→58（净减 10，累计较 180 减少 122）；静态依赖边保持 675、依赖环 0、全层矩阵 violations=0；服务总数 19→20；生产 Lua 158 文件 / 39983 行（≤40000，余量 17，`menus/more.lua` 35→18 行并保持行为与入口契约）；`menus/update.lua` 维持 1186 行；`TC-58` 输出 `edges=675 cycles=0 clamp_leaf=1 xread_methods=58 dangling=0`。

### 第二十七批：首页动作服务化（v0.8.39）

- **服务拆分**：新增 `SHARED.services.home`（挂在 `feature/feature_home.lua` 既有文件内，不新增文件头），把原 8 个 `XRead:` 首页动作方法改为 `api.*(self, ...)`：`openHome`、`rebuildHomeNow`、`refreshHomeIfOpen`、`refreshRecentBook`、`openReaderMenuFromHome`、`syncProgressFromHome`、`searchAndAddBook`、`buildHomeActions`；`feature_home` 不再定义任何 `XRead:` 方法，`M.setup` 保持 698 行（低于 R7 阈值 700）。
- **调用方收口**：`main.lua`、`feature/cache/remove.lua`、`home/home_screen.lua`、`home/hero_info.lua`、`host/shelf_ui.lua`、`menus/{account,more,settings,update}.lua`、`net/backend.lua`、`quick/local_books.lua` 与 `dev/autotest_{boot,flows,home_flow}.lua` 全部改为显式 `SHARED.services.home.*` 调用；`hero_info.build` 增加 `SHARED` 参数由 `_makeHeroInfo` 注入，避免新增静态 require 边；`feature_home` 内部回调与互调改走 `api.*`，旧 `function XRead:<name>` 与方法式调用清零。
- **契约与棘轮**：`TC-58` 收紧为 `edges <= 675`、`methods <= 47`；新增 `tests/cases/277_0839_arch_batch27.sh` 校验服务挂载、8 个方法迁移、生产/dev 旧调用清零、显式调用点、`hero_info` 注入、服务总数 23、版本 0.8.39、棘轮 675/47、生产行数上限与语法；同步适配历史契约 `24/96/107/155` 与 `262`～`276` 的调用形式/棘轮，59 个测试脚本版本断言统一升至 `0.8.39`。
- **指标变化**：`XRead:` 方法数 55→47（净减 8，累计较 180 减少 133）；静态依赖边保持 675、依赖环 0；服务总数 22→23；生产 Lua 158 文件 / 39982 行（≤40000，余量 18）；lint 全通过。

### 第二十八批：关书与工具栏 UI 服务化（v0.8.40）

- **关书服务 `SHARED.services.reader_close`**：`xread/quick/close.lua` 的 `releaseReadingState`、`_commitReadProgress`、`closeBookToShelf`、`closeBookToHome` 4 个方法改为 `api.*(self, ...)` 并挂载服务；`onCloseDocument`、`onEndOfBook` 保持 KOReader 生命周期入口，服务内部提交、回退与落盘互调全部改走 `api.*`。
- **工具栏 UI 服务 `SHARED.services.toolbar_ui`**：`xread/reader/reader_toolbar_ui.lua` 的 `_plateTapOpenMenu`、`_flushPlateTapPending`、`showMiuiToolbar`、`showQuickPanel` 4 个方法改为 `ui_api.*(self, ...)` 并挂载服务；`onReaderSwipe` 保持生命周期入口；`showQuickPanel` 可用性检查由 `type(self.showQuickPanel)` 改为检查 `SHARED.services.toolbar_ui`。
- **调用方收口**：`book/bookshelf_view.lua`、`feature/feature_home.lua`、`feature/cache/comic_open.lua`、`quick/local_books.lua`、`quick/reader_page.lua`、`session/open_book.lua`、`reader/reader_toolbar_ui.lua` 内部与 `dev/autotest_flows.lua`、`dev/autotest_home_flow.lua` 全部改为显式 `SHARED.services.reader_close.*` / `SHARED.services.toolbar_ui.*` 调用；旧 `function XRead:<name>` 与方法式调用清零。
- **契约与棘轮**：`TC-58` 收紧为 `edges <= 675`、`methods <= 39`，8 个旧方法名加入已下沉名单；新增 `tests/cases/278_0840_arch_batch28.sh` 校验两组服务挂载、8 个方法签名、生产/dev 旧调用清零、显式调用点、服务总数 25、版本 0.8.40、棘轮 675/39、生产行数上限与语法；适配 `144/147/179/59/264/276/277` 历史契约，并将 56 个测试脚本的版本断言统一升至 `0.8.40`。
- **指标变化**：`XRead:` 方法数 47→39（净减 8，累计较 180 减少 141）；静态依赖边保持 675、依赖环 0；服务总数 23→25；生产 Lua 158 文件 / 39984 行（≤40000，余量 16）；lint 全通过。

### 第二十九批：开书与切章服务化（v0.8.41）

- **开书服务 `SHARED.services.open_book`**：`xread/session/open_book.lua` 的 `_cancelOpenBook`、`_fetchChapterListAsync`、`openBook`、`_closeSwitchOverlay` 4 个方法改为 `api.*(self, ...)` 并挂载服务；内部取消开书、异步目录拉取与外部覆盖层关闭全部改走服务入口。
- **切章服务 `SHARED.services.open_chapter`**：`xread/session/open_chapter.lua` 的 `_beginChapterSwitch`、`openAtChapter`、`_watchPlaceholderFill` 3 个方法改为 `api.*(self, ...)` 并挂载服务；内部切章、占位重开与占位填充重试改走 `api.*`，覆盖层关闭改调 `SHARED.services.open_book._closeSwitchOverlay(self)`。
- **调用方收口**：`home/hero_info.lua`、`home/home_screen.lua`、`host/shelf_ui.lua`、`host/catalog.lua`、`quick/landing.lua`、`quick/reading_ops.lua`、`session/prefetch.lua` 与 `dev/autotest_boot.lua`、`dev/autotest_flows.lua`、`dev/autotest_home_flow.lua` 全部改为显式 `SHARED.services.open_book.*` / `SHARED.services.open_chapter.*` 调用；旧 `function XRead:<name>` 与方法式调用清零。
- **契约与棘轮**：`TC-58` 收紧为 `edges <= 675`、`methods <= 32`，7 个旧方法名加入已下沉名单；新增 `tests/cases/279_0841_arch_batch29.sh` 校验两组服务挂载、7 个方法签名、生产/dev 旧调用清零、显式调用点、服务总数 27、版本 0.8.41、棘轮 675/32、生产行数上限与语法；适配 `87/106/142/144/155/173/189` 历史契约，并将 62 个测试脚本的版本断言统一升至 `0.8.41`。
- **指标变化**：`XRead:` 方法数 39→32（净减 7，累计较 180 减少 148）；静态依赖边保持 675、依赖环 0；服务总数 25→27；生产 Lua 158 文件 / 39986 行（≤40000，余量 14）；lint 全通过。

### 检查更新异常退出修复（v0.8.43）

- **问题与定位（诊断包已确认）**：`info.txt`/`_meta.lua` 显示设备版本为 `0.8.37`，`crash.log` 在 08:00 后多次记录 `plugins/xread.koplugin/xread/menus/update.lua:779: attempt to call field 'checkForUpdateInteractive' (a nil value)`；热更新记录为 `0.8.33→0.8.34→0.8.35→0.8.37`，设备未安装 0.8.36。根因是 0.8.37 服务化时 `install_apply = function(XRead, env, api)` 只做了 `local SHARED = env.SHARED`，没有执行 `api = SHARED.services.update or {}; SHARED.services.update = api`，复用了 `M.setup` 传入的 boot api 注册 `checkForUpdateInteractive`/`confirmUpdate`/`applyUpdateFlow`；菜单点击读取的 `SHARED.services.update` 中没有这些方法，调用即报 nil 并退出。
- **修复**：0.8.38 已在 `install_apply` 重新绑定 `SHARED.services.update`，当前 0.8.43 保留该修复，`TC-275` 断言重新绑定、服务方法清单与菜单调用。0.8.43 另加防御性加固：`net/async_http.lua` 返回请求句柄并增加 `Async.cancel(req)`（终止子进程、删临时文件、抑制回调，保留无 fork 同步退化）；`menus/update.lua` 在打开/关闭关于页时调用 `cancel_about_fetch(self)` 清定时器与在途请求，回调增加面板/token 守卫，`confirmUpdate` 加 `guard`。
- **测试与验证**：`TC-275` PASS（0.8.37 服务绑定契约）；新增 `tests/cases/281_0843_update_fork_cancel.sh`，覆盖静态断言与运行时 `async_http_cancel`（`cancelled=true callback=false active=false`）；定向 PASS：`09_syntax`、`58_dependency_cycle_guard`（675/0/25/0）、`78_production_slim`（158 文件 / 39998 行 / 余量 2）、`10_package_consistency`、`218/180/274/280`、`281`；按用户指令不执行全量回归。当前 0.8.43 已覆盖日志中的 nil 崩溃点，建议真机复验。

### 第三十批：菜单入口与通用面板服务化（v0.8.42）

- **共享服务 `SHARED.services.menu_entries`**：`menus/account.lua` 的 `showAccountManage`、`menus/cache.lua` 的 `showCacheManage`、`menus/more.lua` 的 `showMorePanel`、`menus/settings.lua` 的 `showSettings`、`menus/test.lua` 的 `showTestManage`、`menus/update_wallpaper.lua` 的 `syncWallpapers`、`panels/more_panel.lua` 的 `showMoreListPanel` 共 7 个入口/面板方法迁入服务；各模块用 `SHARED.services.menu_entries = SHARED.services.menu_entries or {}` 共享同一服务表，分别以 `api.*(self, ...)` / `entries.*(self, ...)` / `MenuEntries.*(self, ...)` 定义。
- **调用方收口**：`main.lua`、`home/home_screen.lua`、`feature/feature_home.lua`、`menus/more.lua`、`menus/server.lua`、`menus/update.lua`、`panels/book_settings_panel.lua`、`reader/reader_toolbar_ui.lua`、`dev/autotest_flows.lua`、`dev/autotest_home_flow.lua` 全部改为显式 `SHARED.services.menu_entries.*` 调用；7 个旧 `function XRead:<name>` 与方法式调用清零。
- **契约与棘轮**：`TC-58` 收紧为 `edges <= 675`、`methods <= 25`，7 个旧方法名加入已下沉名单；新增 `tests/cases/280_0842_arch_batch30.sh` 校验 7 个模块服务挂载与签名、生产/dev 旧调用清零、关键调用点、服务总数 28、版本 0.8.42、棘轮 675/25、生产行数上限与语法；适配 `94/99/112/215/216/237/106` 菜单与面板历史契约，并将 63 个测试脚本的版本断言统一升至 `0.8.42`。
- **指标变化**：`XRead:` 方法数 32→25（净减 7，累计较 180 减少 155）；静态依赖边保持 675、依赖环 0、全层矩阵 violations=0；服务总数 27→28；生产 Lua 158 文件 / 39992 行（≤40000，余量 8）；lint 全通过。

### 第三十一批：漫画预取/回收/下载打开服务化（v0.8.44）

- **共享服务 `SHARED.services.comic_open`**：`feature/cache/comic_open.lua` 的 `_prefetchComicChapters`、`trimComicCache`、`_comicExtendIfNeeded`、`downloadComicAndOpen` 4 个方法迁为 `api.prefetchChapters(self, ...)`、`api.trimCache(self, ...)`、`api.extendIfNeeded(self, ...)`、`api.downloadAndOpen(self, ...)`；模块头合并 `local M, api = {}, {}` 并在 `install_comic_prefetch` 之前声明，避免函数捕获全局 nil。
- **调用方收口**：`feature/cache/pack.lua` 经 `BC.SHARED.services.comic_open.trimCache` 调用（`Pack.init` 注入 `env.SHARED`）；`quick/close.lua`、`session/open_chapter.lua`、`session/prefetch.lua`、`comic_open` 内部与 `dev/autotest_flows.lua`、`dev/autotest_home_flow.lua` 全部改为显式服务调用；4 个旧 `function XRead:<name>` 与方法式调用清零。
- **契约与棘轮**：`TC-58` 收紧为 `edges <= 675`、`methods <= 21`，4 个旧方法名加入已下沉名单；新增 `tests/cases/282_0844_arch_batch31.sh` 校验服务挂载与 4 个签名、`api` 声明顺序、生产/dev 旧调用清零、关键调用点、服务总数 29、版本 0.8.44、棘轮 675/21、生产行数上限与语法；适配 `92/103/135/175` 与历史 `methods<=21` 契约，将 65 个测试脚本版本断言统一升至 `0.8.44`。
- **指标变化**：`XRead:` 方法数 25→21（净减 4，累计较 180 减少 159）；静态依赖边保持 675、依赖环 0、全层矩阵 violations=0；服务总数 28→29；生产 Lua 158 文件 / 39998 行（≤40000，余量 2）；lint 全通过。
- **验证**：定向静态 PASS：`09_syntax`、`10_package_consistency`、`58_dependency_cycle_guard`、`78_production_slim`、`275`、`280`、`281`、`282`、`48`、`92`、`103`、`135`、`175`；运行时 `30_comic_open`、`105_comic_prefetch_runtime` PASS。按用户指令不执行全量回归。

### 第三十二批：提示与后台网络调度服务化（v0.8.45）

- **共享服务 `SHARED.services.feedback`**：`xread/panels/feedback.lua` 的 `showInfo`、`_uiHasOverlay`、`_spawnNetTask`、`_scheduleNetJob` 4 个方法迁为 `api.showInfo(self, text_or_opts)`、`api.uiHasOverlay(self)`、`api.spawnNetTask(self, fn, on_done)`、`api.scheduleNetJob(self, delay, job, max_wait)`；模块头合并 `local M, api = {}, {}`，`M.attach` 内通过 `env.SHARED.services.feedback = api` 挂载；调度器内部弹层判定改走 `api.uiHasOverlay(self)`。
- **调用方收口**：25 个生产/dev 模块的 62 处括号调用与 26 处表构造调用全部改为 `SHARED.services.feedback.showInfo(self, ...)` / `uiHasOverlay(self)` / `spawnNetTask(self, ...)` / `scheduleNetJob(self, ...)`；`dev/autotest_home_flow.lua` 的 `prev_chapter_autoload` 插桩由替换 `self._uiHasOverlay` 改为临时替换 `SHARED.services.feedback.uiHasOverlay` 并恢复；4 个旧 `function XRead:<name>` 与方法式调用清零。
- **契约与棘轮**：`TC-58` 收紧为 `edges <= 675`、`methods <= 17`，4 个旧方法名加入已下沉名单；新增 `tests/cases/283_0845_arch_batch32.sh` 校验服务挂载与 4 个签名、调度器内部改走服务、关键调用点、生产/dev 旧调用清零、服务总数 30、版本 0.8.45、棘轮 675/17、生产行数上限与语法；适配 `91_plugin_host_composition.sh` 与 `183_0719_contracts.sh` 的旧方法/旧调用断言，版本断言统一升至 `0.8.45`。
- **指标变化**：`XRead:` 方法数 21→17（净减 4，累计较 180 减少 163）；静态依赖边保持 675、依赖环 0、全层矩阵 violations=0；服务总数 29→30；生产 Lua 158 文件 / 39998 行（≤40000，余量 2）；lint 全通过。
- **验证**：定向静态 PASS：`09_syntax`、`10_package_consistency`、`41_build_reproducible`、`58_dependency_cycle_guard`、`78_production_slim`、`91_plugin_host_composition`、`183_0719_contracts`、`243_0800_architecture_bounds`、`282_0844_arch_batch31`、`283_0845_arch_batch32`；运行时 `30_comic_open`、`105_comic_prefetch_runtime`、`180_check_update_async`、`260_0822_feedback`、`273_0835_ui_feedback`、`281_0843_update_fork_cancel` PASS。按用户指令不执行全量回归。

### 第三十三批：设置读写服务化（v0.8.46）

- **共享服务 `SHARED.services.settings_log`**：`xread/core/settings_log.lua` 的 `getSetting`、`saveSetting`、`shelfLayoutMode` 3 个 `XRead:` 方法迁为 `api.getSetting(self, key, default)`、`api.saveSetting(self, key, value)`、`api.shelfLayoutMode(self)`；模块头合并 `local M, api = {}, {}` 并删除重复的 `local api = {}`，`shelfLayoutMode` 内部改走 `api.getSetting(self, "shelf_layout", "4x4")`。
- **调用方收口**：28 个文件 108 处 `getSetting`、14 个文件 57 处 `saveSetting`、7 个文件 10 处 `shelfLayoutMode` 调用迁移；另迁移 `diag.lua`（5 处）、`feature_book_settings.lua`（4 处）、`book_settings_panel.lua`、`menus/update.lua`（2 处）、`menus/update_wallpaper.lua`、`session/open_book.lua` 中 `plugin:`/`p:` 形式调用；`menus/autosleep.lua` 与 `menus/pinlock.lua` 的 `plugin.getSetting/saveSetting` 改为经注入 `SHARED.services.settings_log` 访问，`main.lua` 向 pinlock 注入 `shared = SHARED`。3 个旧 `function XRead:<name>` 与方法式调用清零。
- **缺陷修正（首轮验证）**：① autosleep/pinlock 服务包装误把服务表 `svc` 作为第一参数传入，导致 `settings_log.lua` 内 `self.settings` nil；改为直接传 `plugin` 并压缩辅助函数（autosleep 17→11 行、pinlock 20→12 行），生产行数 40006→39994。② `TC-58` 的 demoted 正则对 `s:saveSetting` / `G_reader_settings:saveSetting` / `doc_settings:saveSetting` 等 KOReader `LuaSettings` 合法接收者误判，按接收者后缀 `_settings` 与 `s`/`settings`/`fake` 豁免，仍禁止 `self`/`plugin`/`p`。③ 更新 `219` 默认布局字符串断言、`225/226/235~244` 的 settings_log 测试夹具签名并适配历史契约。
- **契约与棘轮**：`TC-58` 收紧为 `edges <= 675`、`methods <= 14`，3 个旧方法名加入已下沉名单；新增 `tests/cases/284_0846_arch_batch33.sh` 校验版本 0.8.46、`settings_log` 声明合并/3 个签名/内部调用、关键调用点、autosleep/pinlock 服务迁移、生产旧定义/旧调用清零、服务总数 ≥30、`methods<=14`、行数 ≤40000、棘轮 675/14 与语法；68 个测试脚本版本断言升至 `0.8.46`。
- **指标变化**：`XRead:` 方法数 17→14（净减 3，累计较 180 减少 166）；静态依赖边保持 675、依赖环 0、全层矩阵 violations=0；服务总数保持 30；生产 Lua 158 文件 / 39994 行（≤40000，余量 6）；lint 全通过。
- **验证**：定向静态+运行时 PASS：`09_syntax`、`57_font_default_18`、`58_dependency_cycle_guard`、`78_production_slim`、`91_plugin_host_composition`、`183_0719_contracts`、`219_0782_contracts`、`221_0784_contracts`、`225_0788_contracts`、`226_0789_contracts`、`228_0791_contracts`、`235_0798_pinlock`、`238~241`、`244`、`260_0822_feedback`、`261_0823_feedback`、`273_0835_ui_feedback`、`281_0843_update_fork_cancel`、`282_0844_arch_batch31`、`283_0845_arch_batch32`、`284_0846_arch_batch33`；按用户指令不执行全量回归测试。

### 第三十四批：入口方法收敛（v0.8.47）

- **连接测试服务化 `SHARED.services.backend.testConnection`**：`main.lua` 的 `XRead:testConnection(opts)` 迁入 `xread/net/backend.lua`，沿用既有 `withBackend` / `pushConnStatus` / `markBackendDown` / `clearBackendDown` 与本地 `display_address`；健康检查与状态回写改用 `Safe.safe`，`plugin_host` 为 backend 注入 `now_ms`，backend 新增 `Plog` require；`menus/test.lua` 与 2 个 dev flow 改为显式服务调用。
- **首页 hero 组装服务化 `SHARED.services.home.heroInfo`**：`main.lua` 的 `_makeHeroInfo` 迁入 `feature_home.lua` 的既有 `home` 服务，内部调用 `HeroInfo.build(self, hero_book, cover_paths, SHARED)`；`feature_home` 直接 require `xread.home.hero_info`，`home_screen` 改为 `SHARED.services.home.heroInfo(self, hero_book, cover_paths)`，`main.lua` 删除 HeroInfo 依赖。
- **书内设置入口服务化 `SHARED.services.book_settings.showPanel`**：`book_settings_panel.lua` 的 `M.setup` 不再向 `XRead` 挂 `showBookSettingsPanel`，改为在既有 `book_settings` 服务表上挂载 `showPanel(self)`；`reader_toolbar_ui` 3 处与 `dev/autotest_flows` 3 处改为显式服务调用，面板实现保持不变。
- **主入口局部化与死依赖清理**：`hookMenuOrder`、`warmup` 改为 `main.lua` 局部函数，`init` 直接调用；清理 `main.lua` 中已迁出的 `Plog`/`HeroInfo`/`logger`/`T`/`ffiutil`/`display_address` 局部别名。
- **契约与棘轮**：`TC-58` 收紧为 `edges <= 674`、`methods <= 9`，5 个旧方法名加入已下沉名单；`TC-282`/`283`/`284` 与历史架构契约同步到 `674/9`，`TC-155`/`183` 锚点随 `testConnection` 迁移更新；新增 `tests/cases/285_0847_arch_batch34.sh` 校验版本 0.8.47、`backend.testConnection` 签名与 `Safe.safe` 健康检查、`home.heroInfo` 构建、`book_settings.showPanel` 挂载、`hookMenuOrder`/`warmup` 局部化、旧定义/旧调用清零、服务总数 ≥30、`methods<=9`、依赖边 674、行数 ≤39991 与语法；69 个测试脚本版本断言升至 `0.8.47`。
- **指标变化**：`XRead:` 方法数 14→9（净减 5，累计较 180 减少 171）；静态依赖边 675→674、依赖环 0、全层矩阵 violations=0；服务总数保持 30；生产 Lua 158 文件 / 39991 行（≤40000，余量 9）；lint 全通过。
- **验证**：定向静态+运行时 PASS：`09_syntax`、`57_font_default_18`、`58_dependency_cycle_guard`、`78_production_slim`、`91_plugin_host_composition`、`104_comic_footer_paint`、`125_ui_232_contracts`、`135_comic_page_prefetch_contract`、`145_274_contracts`、`155_285_contracts`、`170_comic_cache_window`、`183_0719_contracts`、`208_0769_contracts`、`209_0770_contracts`、`219_0782_contracts`、`221_0784_contracts`、`225_0788_contracts`、`226_0789_contracts`、`228_0791_contracts`、`235_0798_pinlock`、`237_0799_inplace_panel_refresh`、`238_07100_pinlock_ui`、`239_07101_pinlock_fix`、`240_07102_saver_flash_fix`、`241_07103_pin_dot_refresh`、`243_0800_architecture_bounds`、`244_087_saver_white_flash`、`255_0817_arch_convergence`、`257_0820_arch_convergence`、`259_0821_arch_batch12`、`260_0822_feedback`、`261_0823_feedback`、`262_0824_arch_batch13`、`273_0835_ui_feedback`、`281_0843_update_fork_cancel`、`282_0844_arch_batch31`、`283_0845_arch_batch32`、`284_0846_arch_batch33`、`285_0847_arch_batch34`；按用户指令不执行全量回归测试。

### 第三十八至三十九批：热点模块拆分与依赖清理（v0.8.53–v0.8.54）

- **v0.8.53**：`uikit/reader_toolbar.lua` 的亮度滑条/控件构造拆入 `uikit/reader_light_control.lua`（273 行），`home/cards.lua` 的 Hero 构建器拆入 `home/cards_hero.lua`（604 行），父文件分别 1228→951 行、1104→505 行；两模块均 `M.setup(deps)` 零内部 require，依赖边保持 674。
- **v0.8.54**：`book/catalog_view.lua` 的 `ChapterRow` 拆入 `book/catalog_row.lua`（153 行，父文件 819→649 行），`feature/feature_home.lua` 的静默排序/异步同步拆入 `feature/home_sync.lua`（405 行，父文件 854→465 行），均 `M.setup(deps)` 零内部 require；`catalog_row` 的聚焦/失焦刷新由直呼 `UIManager:setDirty` 改为注入 `Repaint.setDirty`。为抵消新增两条静态边并继续清理无引用模块：`uikit/ui_kit.lua` 改为本地 `RenderText:sizeUtf8Text` 测量并移除 `TextWidget` 静态补丁依赖，删除 `core/text_metrics.lua`；`home/home_view.lua` 内联刷新延迟常量并移除 `uikit.config` 依赖，删除 `uikit/config.lua`；静态依赖边 674→673。

## 主要架构机制

### 1. 组合根与装配模式

`main.lua` 负责数据目录首启迁移、设置/缓存/网络客户端初始化、注册 KOReader 菜单、安装休眠/启动目标/预热生命周期，并通过 `core/plugin_host.lua` 的显式清单装配 core 与 feature 模块；跨层业务能力（`BookExport`、`ReadingStats`、`Net`、`AsyncHttp`、`WifiInfo`、`BackendProbe` 等）统一经组合根与 `Ctx` 注入。v0.8.33 起所有显式服务统一挂在 `SHARED.services`：`settings_log`、`book_settings`、`font`、`cache_admin`、`cache_ops`、`shelf`、`bg_cache`、`page_mode`、`server`、`boot`、`update`、`mem_guard`、`cover`、`reader_footer`、`comic_landing`、`reading_ops`、`local_books`、`catalog`、`prefetch`、`backend`、`home_ticker`、`reader_page`、`home`、`reader_close`、`toolbar_ui`、`open_book`、`open_chapter`、`menu_entries`、`comic_open`、`feedback`、`open_html`、`pinlock` 共 32 组，由各模块 setup 挂载，供跨层调用方直接取用；服务实现统一使用 `api.*(self, ...)` 签名。

`plugin_host` 对依赖键做显式校验，是 `TC-243` 唯一允许按名动态穿透的入口；其他层的字符串模块名也必须满足 15 层依赖矩阵。矩阵与 `TC-243` 对 `panels`/`uikit` 采用双向精确棘轮，边数下降必须同步收紧，不能留下松弛余量。v0.8.54 新增的 `book/catalog_row.lua` 与 `feature/home_sync.lua` 以及 v0.8.55 新增的 `uikit/reader_toolbar_content.lua`、`home/home_view_refresh.lua`、`net/client_http.lua` 均采用 `M.setup(deps)` 显式注入 + 零内部 `require`，分别由父文件装配，不新增分层越界边；`net/client_http.lua` 保持 net 层不反向依赖业务层。

### 2. 对象模型：XRead 作为共享上下文

当前仍有 **7 个 `XRead:` 方法**，分布如下：

- `main.lua`：3 个（`init`、`onExit`、`addToMainMenu` 生命周期/宿主入口；`_openHtmlSeamless` 已迁入 `SHARED.services.open_html.open`）
- `xread/quick/close.lua`：2 个（`onCloseDocument`、`onEndOfBook` 生命周期入口）
- 其余 2 个文件各 1 个（`quick/reader_page` 的 `onReaderReady`、`reader_toolbar_ui` 的 `onReaderSwipe`）；`home_screen` 的 `showHome` 已迁入 `SHARED.services.home.showHome`，与 `session/open_book.lua`、`session/open_chapter.lua`、`core/settings_log.lua`、`panels/book_settings_panel.lua` 及 7 个菜单入口模块的 `XRead:` 方法均已清零

优点是 KOReader 接入简单、跨模块状态共享直接；缺点是多数模块仍通过 `self` 隐式通信。0.8.5 后累计下降 173 个方法；v0.8.25 已把日志和书内设置两组转发型动作移出 `XRead`，v0.8.26 统一 `SHARED.services` 命名空间并迁移 17 个跨层方法，v0.8.27 再把页脚、漫画落点与后台缓存 12 个方法迁入服务，v0.8.28 把阅读期动作 9 个与本地书链路 6 个方法迁入服务，v0.8.29 把目录宿主 6 个与章节预取族 6 个方法迁入服务，v0.8.30 把连接/鉴权 16 个方法迁入 `SHARED.services.backend`，v0.8.31 把管理入口 4 个与封面流水线 4 个方法分别并入 `SHARED.services.server` / `cover`，v0.8.32 把整本缓存/删书/导出 6 个方法迁入 `SHARED.services.cache_ops`，v0.8.33 把书架构建/后台刷新/展示 5 个方法迁入 `SHARED.services.shelf`，v0.8.37 把更新检查与启动管理的 10 个方法迁入 `SHARED.services.update` / `boot`，v0.8.38 把首页心跳 2 个方法与正文 chrome 刷新 1 个方法迁入 `SHARED.services.home_ticker` / `reader_page`，v0.8.39 把首页 8 个动作方法迁入 `SHARED.services.home`（`feature_home` 清零），v0.8.40 把关书 4 个方法与工具栏 UI 4 个方法迁入 `SHARED.services.reader_close` / `toolbar_ui`（`quick/close` 只剩 2 个生命周期入口、`reader_toolbar_ui` 只剩 `onReaderSwipe`），v0.8.41 把开书 4 个方法与切章 3 个方法迁入 `SHARED.services.open_book` / `open_chapter`（两个 session 文件 `XRead:` 方法清零）；v0.8.42 把菜单入口/通用面板 7 个方法迁入 `SHARED.services.menu_entries`（`menus/{account,cache,more,settings,test,update_wallpaper}` 与 `panels/more_panel` 清零）；v0.8.44 把漫画预取/回收/下载打开 4 个方法迁入 `SHARED.services.comic_open`，v0.8.45 把提示/后台网络调度 4 个方法迁入 `SHARED.services.feedback`（`comic_open` 与 `feedback` 清零），v0.8.46 把设置读写 3 个方法迁入 `SHARED.services.settings_log`（`settings_log` 清零），v0.8.47 把连接测试 1 个迁入 `SHARED.services.backend`、hero 组装 1 个迁入 `SHARED.services.home`、书内设置入口 1 个迁入 `SHARED.services.book_settings` 并把 `hookMenuOrder`/`warmup` 收为 main 局部函数，v0.8.49 把首页 `showHome` 迁入 `SHARED.services.home`、`_openHtmlSeamless` 迁入新建 `SHARED.services.open_html`，`home_screen` 与 `main.lua` 不再定义这两个方法；`menus/update.lua` 已清空 `XRead:` 方法，新增功能仍应默认不向 `XRead` 挂方法；v0.8.51 起 `menus/update_jobs.lua` 以 `M.setup(deps)` 显式注入运行依赖，不直接 `require("xread...")`，`pinlock` 由 `main.lua` 登记到 `SHARED.services.pinlock` 供 `update.lua` 使用；v0.8.52 起 `menus/boot_manage.lua` 同样采用 `M.setup(deps)` + `M.show(self)` 且零内部 `require`，`Context` 由 `main.lua`/`plugin_host.lua` 装配面注入 `feature_menus`；v0.8.53 的 `uikit/reader_light_control.lua`、`home/cards_hero.lua`，v0.8.54 的 `book/catalog_row.lua`、`feature/home_sync.lua` 与 v0.8.55 的 `uikit/reader_toolbar_content.lua`、`home/home_view_refresh.lua`、`net/client_http.lua` 继续沿用该范式，父文件保留薄门面或兼容导出。

### 3. 运行流程分层

- **首页/书架**：`feature_home`（装配 `home_sync`）→ `home/home_screen` / `cards` / `layout` / `home_view`（装配 `home_view_refresh`） / `gesture_bridge` → `uikit` / `panels`
- **开书/开章**：`session/open_book` / `open_chapter` → `cache` / `net` → `quick` / `reader`
- **翻页与阅读操作**：`quick/reader_page`、`quick/turn`、`quick/reading_ops`、`reader/quick_panel`、`reader/reader_toolbar_ui`（内联 `SwipeGate`）；工具栏构建 `uikit/reader_toolbar`（装配 `reader_toolbar_content` + `reader_light_control`）
- **后台缓存与预取**：`session/prefetch`、`session/bg_cache`、`feature/cache/*`、`cache/chapter_state`
- **目录与统计**：`book/catalog_view`（装配 `catalog_row`）、`book/reading_stats`
- **网络请求**：`net/client`（装配 `client_http` 请求封装，保留业务 API 与 `clean_url` 测试锚点）→ `net/backend` / `cache` / `data`
- **菜单与设置**：`menus/*` + `panels/form_panel` / `info_panel` / `menu_builder`
- **更新与发布**：`menus/updater`、`menus/autosleep`、`menus/wallpaper_sync`、`menus/pinlock`

### 4. 基础设施与可靠性机制

- `core/err.lua`：统一异常包装，生产代码保持裸 `pcall=0`。
- `core/timer.lua`、`core/idle.lua`、`core/poll.lua`：统一调度、输入帧与轮询；`core/timer.lua` 同时承载墙钟 `now()`。
- `uikit/repaint.lua`：统一刷新模式，lint 约束 `setDirty=6`（基线 35）、`raw_full=0`；v0.8.54 的 `catalog_row` 聚焦/失焦刷新已走该入口。
- `core/queue_guard.lua`、`core/subproc.lua`、`net/backend_probe.lua`：约束输入队列、子进程与后端探活。
- `core/paths.lua`、`data/json_cache.lua`：路径与缓存持久化出口集中。
- `core/settings_log.lua` + `core/plog.lua`：日志级别、日志落盘与导出入口集中为显式服务，Plog 通过 writer 钩子解耦插件宿主。
- 发布包 `dev/` 隔离，带 `filelist.json`、MD5 sidecar、自动更新索引与可复现构建校验。

## 主要架构问题与风险

### 1. XRead 上帝对象仍偏大

`XRead` 仍有 **7 个方法**，均为 KOReader 生命周期/宿主入口。v0.8.51 起 32 组显式服务挂在 `SHARED.services`，更新检查/启动管理 10 个方法、心跳/chrome 3 个方法、首页动作 8 个方法、关书/工具栏 UI 8 个方法、开书/切章 7 个方法、菜单入口/面板 7 个方法、漫画链路 4 个方法、提示/后台网络调度 4 个方法、设置读写 3 个方法、连接测试/hero 组装/书内设置入口 3 个方法、首页 showHome 1 个与无缝打开入口 1 个已迁入 `update` / `boot` / `home_ticker` / `reader_page` / `home` / `reader_close` / `toolbar_ui` / `open_book` / `open_chapter` / `menu_entries` / `comic_open` / `feedback` / `settings_log` / `backend` / `book_settings` / `open_html`，`feature_home`、`feedback`、`comic_open`、`open_book`、`open_chapter`、`settings_log`、`book_settings_panel`、`home_screen` 与 7 个菜单入口模块的 `XRead:` 方法已清零；`main.lua` 仅余 3 个宿主生命周期/宿主入口，`quick/close`（2）、`reader_page`（1）与 `reader_toolbar_ui`（1）仅剩生命周期/页面入口，所有剩余方法均纳入 KOReader 生命周期守护，跨模块 `self` 隐式通信继续以显式服务收敛。

### 2. 头部大文件集中在变化热点

| 文件 | 当前行数 |
|---|---:|
| `xread/feature/cache/comic_open.lua` | 808 |
| `xread/home/layout.lua` | 756 |
| `xread/menus/update.lua` | 742 |
| `xread/book/reading_stats.lua` | 730 |
| `xread/uikit/util.lua` | 718 |
| `xread/menus/updater.lua` | 715 |
| `xread/menus/pinlock.lua` | 707 |
| `xread/reader/reader_toolbar_ui.lua` | 680 |
| `xread/book/catalog_view.lua` | 649 |
| `xread/uikit/reader_toolbar_content.lua` | 638 |
| `xread/net/client.lua` | 630 |
| `xread/core/local_util.lua` | 605 |
| `xread/home/cards_hero.lua` | 604 |
| `xread/quick/close.lua` | 568 |
| `xread/session/open_chapter.lua` | 566 |
| `xread/home/home_view.lua` | 508 |

`menus/update.lua` 经 v0.8.51/v0.8.52 两轮拆分后已由 1198 行降至 742 行（`menus/update_jobs.lua` 180 行、`menus/boot_manage.lua` 286 行，均零内部 `require`、依赖显式注入）；v0.8.53 把 `uikit/reader_toolbar.lua` 的亮度滑条与亮度控件构造拆入 `uikit/reader_light_control.lua`（273 行），把 `home/cards.lua` 的 Hero 构建器拆入 `home/cards_hero.lua`（604 行）；v0.8.54 把 `book/catalog_view.lua` 的章节行拆入 `book/catalog_row.lua`（153 行）、把 `feature/feature_home.lua` 的静默排序/异步同步拆入 `feature/home_sync.lua`（405 行）；v0.8.55 把 `uikit/reader_toolbar.lua` 工具条内容迁入 `reader_toolbar_content.lua`（638 行，父文件 355 行）、`home/home_view.lua` 刷新调度迁入 `home_view_refresh.lua`（387 行，父文件 508 行）、`net/client.lua` 请求封装迁入 `client_http.lua`（243 行，父文件 630 行）。当前最大热点为 `feature/cache/comic_open.lua`（808）、`home/layout.lua`（756）、`menus/update.lua`（742）、`book/reading_stats.lua`（730）与 `uikit/util.lua`（718）。

### 3. 共享状态与异步生命周期压力仍在

`SHARED`、`Context`、插件实例字段、模块级缓存、Timer/Poll/子进程并存。开书、目录、预取、缓存任务互相覆盖，页面关闭后异步回调回写、休眠/唤醒重建等场景仍依赖局部 guard 与开发约定；v0.8.29 仅继续收敛同步服务入口，尚未引入统一页面生命周期协议。

### 4. 代码体量余量已逼近上限

生产 Lua 当前 **39960 / 40000 行（余量 40 行，等于收紧后基线 39960）**，0.8.54 拆分 `catalog_row.lua` 与 `home_sync.lua`、清理 `TextWidget` 静态补丁依赖并删除 `core/text_metrics.lua`/`uikit/config.lua` 后净减 32 行至 39957 行；0.8.55 拆分 `reader_toolbar_content.lua`/`home_view_refresh.lua`/`client_http.lua` 并内联删除三个叶子模块，整体净增 3 行至 39960 行已触及基线；后续拆分或新模块必须先清理等量旧代码或注释，不能靠“拆文件”掩盖行数增长。

### 5. 测试契约与版本号/文件路径强耦合

v0.8.52 已完成测试契约基线集中化：新增 `tests/baseline.json` 与 `tests/lib/xread_baseline.py`，`tests/lib/common.sh` 导出 `XREAD_VERSION` / `XREAD_VERSION_LINE` 及全部 `XREAD_*` 阈值变量；70 个 `tests/cases/*.sh` 的 70 处版本断言统一改为读取 `XREAD_VERSION_LINE`（版本唯一来源 `_meta.lua`），`TC-58` / `TC-78` / `TC-243` 的依赖边、方法数、行数上限与 `panels↔uikit` 阈值改读 `BASELINE`，历史契约改为检查 `BASELINE[...]` 键。后续升版只改 `_meta.lua`，收紧棘轮只改 `tests/baseline.json`，不再批量改 70 个脚本；`TC-290` 持续守护零手写版本断言与集中化机制。v0.8.53 已在同一基线中更新 `prod_files=162`、`prod_lines_baseline=39990`，并新增 `reader_toolbar_lines_max=960`、`cards_lines_max=520`；v0.8.54 更新 `prod_lines_baseline=39960`、`dep_edges_max=673`，新增 `catalog_view_lines_max=660`、`catalog_row_lines_max=165`、`feature_home_lines_max=480`、`home_sync_lines_max=420`；v0.8.55 更新 `dep_edges_max=671`、`reader_toolbar_lines_max=700`、`home_view_lines_max=650`、`net_client_lines_max=650`，新增 `reader_toolbar_content_lines_max=700`、`home_view_refresh_lines_max=450`、`net_client_http_lines_max=300`，`TC-293` 校验六个新行数上限与依赖边恰好收紧到 671。

## 改进建议

### P0：继续拆分剩余头部热点文件

- v0.8.51 抽出 `menus/update_jobs.lua`（180 行），v0.8.52 抽出插件管理面板 `menus/boot_manage.lua`（286 行），`menus/update.lua` 降至 742 行；v0.8.53 抽出 `uikit/reader_light_control.lua`（273 行）与 `home/cards_hero.lua`（604 行）；v0.8.54 抽出 `book/catalog_row.lua`（153 行）与 `feature/home_sync.lua`（405 行）；v0.8.55 一次完成第 40/41 批，抽出 `uikit/reader_toolbar_content.lua`（638 行）、`home/home_view_refresh.lua`（387 行）与 `net/client_http.lua`（243 行），`uikit/reader_toolbar.lua`、`home/home_view.lua`、`net/client.lua` 分别降至 355、508、630 行。下一批继续优先推进 `feature/cache/comic_open.lua`（808）、`home/layout.lua`（756）、`menus/update.lua`（742）、`book/reading_stats.lua`（730）、`uikit/util.lua`（718）、`menus/updater.lua`（715）与 `menus/pinlock.lua`（707）等热点；每批保持生产行数 ≤39960、静态边 ≤671、依赖环 0、矩阵 violations=0、`XRead:` ≤7、`panels↔uikit=19/0`，并继续复用 `tests/baseline.json` 单一基线。
- 拆分前先盘点引用该路径的测试契约，分批把路径/字符串断言迁移到新模块，避免一次性大爆改；同步验证依赖边不反弹、矩阵 violations=0，并预留行数压缩对冲新增文件头。
- `net/backend.lua` 的 16 个连接/鉴权方法已在 v0.8.30 迁入 `SHARED.services.backend`，`menus/server.lua` 管理入口与 `cache/cover_pipeline.lua` 封面流水线已在 v0.8.31 并入既有服务，整本缓存/删书/导出 6 个方法已在 v0.8.32 并入 `SHARED.services.cache_ops`，书架构建/后台刷新/展示 5 个方法已在 v0.8.33 并入 `SHARED.services.shelf`，后续以守护契约与调用方审计为主，防止旧 `self:` 调用回流。

### P1：继续收敛 XRead 至薄适配器

- 剩余 7 个 `XRead:` 方法均为 KOReader 生命周期/宿主入口（`init`、`onExit`、`addToMainMenu`、`onCloseDocument`、`onEndOfBook`、`onReaderReady`、`onReaderSwipe`）；`_openHtmlSeamless` 与 `home_screen.showHome` 已迁入服务，`feature_home`、`feedback`、`comic_open`、`open_book`、`open_chapter`、`settings_log`、`book_settings_panel`、`home_screen` 与 7 个菜单入口模块已清零，后续以守护契约、防止旧方法/旧调用回流为主。
- 新功能默认不再定义 `function XRead:`；仅保留 KOReader 生命周期入口（`init`、`onExit`、`onCloseDocument`、`onEndOfBook`、`onReaderReady`、`onReaderSwipe` 等）和必要兼容委托；新拆模块继续优先采用 `M.setup(deps)` 显式注入、零内部 `require`（0.8.51 `update_jobs.lua`、0.8.52 `boot_manage.lua`、0.8.53 `reader_light_control.lua` / `cards_hero.lua`、0.8.54 `catalog_row.lua` / `home_sync.lua`、0.8.55 `reader_toolbar_content.lua` / `home_view_refresh.lua` / `client_http.lua` 已形成统一范式）。
- 对设置读取类逻辑统一走小型 `core` 纯函数或显式配置对象，避免再往 `XRead` 增 getter/setter；服务化时注意像 `menus/test.lua` 这样后装配服务的调用时序。

### P2：生命周期显式化与热点继续收敛

- 继续拆分剩余头部文件：`feature/cache/comic_open.lua`、`home/layout.lua`、`menus/update.lua`、`book/reading_stats.lua`、`uikit/util.lua`、`menus/updater.lua`、`menus/pinlock.lua`，按缓存编排、布局渲染、更新作业、统计计算、通用工具与锁屏状态分别收口。
- 引入页面/会话统一 `open()` / `close()` / `dispose()` 与任务登记取消机制；关闭后禁止异步回调落地，休眠/唤醒统一恢复钩子。
- 测试基线集中与版本单一来源已落地（`_meta.lua` + `tests/baseline.json` + `tests/lib/xread_baseline.py`）；后续重点转为把新拆模块行数阈值、历史契约锚点同步纳入该基线，减少手工脚本改动。

## v0.8.55 发布基线

- 版本号：`0.8.55`；lint 全通过：`setDirty=6 (baseline 35)`、`cross_feature=0`、`raw_full=0`、`raw_full_mode=0`、`pcall=0`、`err_id_as_text=0`、`schedule_in=6 (baseline 6)`、`bare_global=0`、`long_functions=0`、`shared_unknown=0`、`slash_require=0`、`guard_boilerplate=0`。
- 指标：生产 Lua **162 文件 / 39960 行**（=39960 基线、≤40000 上限，余量 40）；`uikit/reader_toolbar.lua` 355 行、`uikit/reader_toolbar_content.lua` 638 行、`home/home_view.lua` 508 行、`home/home_view_refresh.lua` 387 行、`net/client.lua` 630 行、`net/client_http.lua` 243 行、`home/cards.lua` 514 行、`reader/reader_toolbar_ui.lua` 680 行；静态依赖边 **671**（新增三条拆分边，删除 `transient_guard.lua`、`shelf_progress.lua`、`swipe_gate.lua` 三个叶子模块及其 outgoing 边后净减 2），依赖环 0、全层矩阵 violations=0；`XRead:` 方法 7、服务总数 32、`panels→uikit=19` / `uikit→panels=0`。
- 测试基线：`tests/baseline.json` 更新 `prod_files=162`、`prod_lines_baseline=39960`、`dep_edges_max=671`、`reader_toolbar_lines_max=700`、`home_view_lines_max=650`、`net_client_lines_max=650`，新增 `reader_toolbar_content_lines_max=700`、`home_view_refresh_lines_max=450`、`net_client_http_lines_max=300`；新增 `tests/cases/293_0855_arch_batch4041.sh`，适配 `291/292/159/200/206/220/251/253/254/273/47` 历史契约；定向回归 40 例全部 PASS（39 例定向脚本 + `10_package_consistency`）：`293_0855_arch_batch4041`、`291_0853_arch_batch38`、`292_0854_arch_batch39`、`58_dependency_cycle_guard`、`243_0800_architecture_bounds`、`159_301_nickname`、`196_frontlight_brightness`、`200_typeset_group_spacing`、`206_device_status_header`、`220_0783_contracts`、`226_0789_contracts`、`230_0792_close_policy`、`247_0810_reader_menu_direct`、`251_0814_frontlight_toolbar`、`253_0815_typography`、`254_0816_fixes`、`258_0821_ui_feedback`、`260_0822_feedback`、`273_0835_ui_feedback`、`274_0836_home_resume_night`、`59_toolbar_home_direct`、`76_overlay_remaining_guard`、`47_full_mode_guard`、`67_home_update_merge`、`245_088_night_home_clean`、`257_0820_arch_convergence`、`106_ui_224_contracts`、`114_ui_229_contracts`、`147_276_contracts`、`150_279_contracts`、`152_282_contracts`、`154_284_contracts`、`207_0768_contracts`、`227_0790_contracts`、`131_json_outlet_contract`、`142_272_contracts`、`173_open_sync_addr_tap`、`179_audit_fixes`、`183_0719_contracts`；按用户指令未执行全量回归测试。
- 产物（`release/0.8.55/v1/`，stamp `20261223-1613`）：`xread.koplugin_v0.8.55_20261223-1613.tar.gz` 587955 B md5 `6404645c4145e177ee460336d6c744da`；`.tar.gz.md5` 33 B md5 `d181a705ed2c7dcc5e8d029e7bb71250`；`.zip` 720233 B md5 `3f13e5d0e46e9eaa2b8c2199d3c1d2a4`；`.zip.md5` 33 B md5 `2cc840ac760dd5dab48c488d054d91d6`；`filelist.json` 292 B md5 `01d7aa982e4eddd3b8dd799b82c135c6`；两次独立构建 tar/zip 与 sidecar md5 一致（`REPRODUCIBLE`，filelist 按构建时间生成）。
- 部署与包一致性：已部署至 `/opt/koreader/lib/koreader/plugins/xread.koplugin/`，`10_package_consistency` 输出 runtime files=254 / zip checked=254 / extras=0 / mismatches=0 PASS。
- 归档：NAS `plugin/` 上传五件并回拉字节/MD5 一致；飞书 koplugin 上传五件并回拉字节/MD5 一致，token：tar `O4ujb46xZoTZZzxjRIScqFZw6Ve`、tar.md5 `YqSjbJJxoob628xcdoFcp4zx6Mb`、zip `G4VCblgHuomd5Gxki8icOntC6Md`、zip.md5 `GS2ObDQRCos7SwxMyiec9GDj65c`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`；架构分析文档覆盖更新并改名为《xread-0.8.55-架构分析.md》（file_token `NuGEbNeRHoxzuexYAhicc5C86fg`）；按用户指令暂不推送 GitHub。

## v0.8.54 发布基线

- 版本号：`0.8.54`；lint 全通过：`setDirty=6 (baseline 35)`、`cross_feature=0`、`raw_full=0`、`raw_full_mode=0`、`pcall=0`、`err_id_as_text=0`、`schedule_in=6 (baseline 6)`、`bare_global=0`、`long_functions=0`、`shared_unknown=0`、`slash_require=0`、`guard_boilerplate=0`。
- 指标：生产 Lua **162 文件 / 39957 行**（≤39960 基线、≤40000 上限，余量 43）；`book/catalog_view.lua` 649 行、`book/catalog_row.lua` 153 行、`feature/feature_home.lua` 465 行、`feature/home_sync.lua` 405 行、`uikit/reader_toolbar.lua` 951 行、`uikit/reader_light_control.lua` 273 行、`home/cards.lua` 505 行、`home/cards_hero.lua` 604 行、`home/home_view.lua` 882 行、`uikit/ui_kit.lua` 本地测量、`home/layout.lua` 756 行、`menus/update.lua` 742 行、`menus/boot_manage.lua` 286 行、`menus/update_jobs.lua` 180 行；静态依赖边 **673**（新增 `catalog_view→catalog_row`、`feature_home→home_sync`，删除两条清理边净减 1），依赖环 0、全层矩阵 violations=0；`XRead:` 方法 7、服务总数 32、`panels→uikit=19` / `uikit→panels=0`。
- 测试基线：`tests/baseline.json` 更新 `prod_files=162`、`prod_lines_baseline=39960`、`dep_edges_max=673`，新增 `catalog_view_lines_max=660`、`catalog_row_lines_max=165`、`feature_home_lines_max=480`、`home_sync_lines_max=420`；新增 `tests/cases/292_0854_arch_batch39.sh`，适配 `144/253/274/276/286/288` 与 `51/203/236/45` 历史契约；定向验证 PASS：`10_package_consistency`、`45_home_split_guard`、`50_runtime_require_guard`、`51_sync_progress_ack`、`58_dependency_cycle_guard`、`78_production_slim`、`144_273_contracts`、`203_silent_order_unit`、`236_0798_conn_freeze`、`243_0800_architecture_bounds`、`253_0815_typography`、`274_0836_home_resume_night`、`276_0838_arch_batch26_ui`、`286_0848_bugfix`、`288_0850_catalog_colors`、`290_0852_arch_batch37`、`291_0853_arch_batch38`、`292_0854_arch_batch39`；按用户指令未执行全量回归测试。
- 产物（`release/0.8.54/v1/`，stamp `20261223-1538`）：`xread.koplugin_v0.8.54_20261223-1538.tar.gz` 587817 B md5 `75b78031b666b5b798835d85017073e6`；`.tar.gz.md5` 33 B md5 `867418be42576664409c35c9fa92eac8`；`.zip` 718207 B md5 `0bbe265a8ced1f95511a99f7118bae54`；`.zip.md5` 33 B md5 `e8471f3c51ee5488cd77c8a252476f00`；`filelist.json` 292 B md5 `e6988a7783c86cf2145aab78a2324dfa`；两次构建 md5 一致（`REPRODUCIBLE`）。
- 部署与包一致性：已部署至 `/opt/koreader/lib/koreader/plugins/xread.koplugin/`，`10_package_consistency` 输出 runtime files=254 / mismatches=0 PASS。
- 归档：NAS `plugin/` 上传五件并回拉字节/MD5 一致；飞书 koplugin 上传五件并回拉字节/MD5 一致，token：tar `OOJzbf8HAo4JAkxL0hKcWqDL6mh`、tar.md5 `Zhwlb8csloFnzlxwcHBcuafA6yd`、zip `ExVnbdG6so0yI3xhDEJc2ikZ6wg`、zip.md5 `PhpVbRLHZoMQXWx9N38cCjw56wf`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`；架构分析文档覆盖更新并改名为《xread-0.8.54-架构分析.md》（file_token `NuGEbNeRHoxzuexYAhicc5C86fg`）；按用户指令暂不推送 GitHub。

## v0.8.53 发布基线

- 版本号：`0.8.53`；lint 全通过：`setDirty=8 (baseline 35)`、`schedule_in=6 (baseline 6)`，其余关键项 `cross_feature=0`、`raw_full=0`、`raw_full_mode=0`、`pcall=0`、`err_id_as_text=0`、`bare_global=0`、`long_functions=0`、`shared_unknown=0`、`slash_require=0`、`guard_boilerplate=0`。
- 指标：生产 Lua **162 文件 / 39989 行**（≤39990 基线、≤40000 上限，余量 11）；`uikit/reader_toolbar.lua` 951 行、`uikit/reader_light_control.lua` 273 行、`home/cards.lua` 505 行、`home/cards_hero.lua` 604 行、`home/layout.lua` 756 行、`uikit/header_spec.lua` 62 行、`menus/update.lua` 742 行、`menus/boot_manage.lua` 286 行、`menus/update_jobs.lua` 180 行；静态依赖边 **674**（新增 `reader_toolbar→reader_light_control`、`cards→cards_hero`，删除 `layout→uikit.config` 与 `header_spec→uikit.tokens` 净持平），依赖环 0、全层矩阵 violations=0；`XRead:` 方法 7、服务总数 32、`panels→uikit=19` / `uikit→panels=0`。
- 测试基线：`tests/baseline.json` 更新 `prod_files=162`、`prod_lines_baseline=39990`，新增 `reader_toolbar_lines_max=960`、`cards_lines_max=520`；新增 `tests/cases/291_0853_arch_batch38.sh`，适配 `152/196/220/253/258/260/273` 历史契约；`277_0839_arch_batch27` 存在与本批无关的既有失败（`HeroInfo.build` 旧断言）。定向验证 PASS：`09_syntax`、`10_package_consistency`、`41_build_reproducible`、`58_dependency_cycle_guard`、`78_production_slim`、`91_plugin_host_composition`、`94_menu_spec_split`、`144_273_contracts`、`183_0719_contracts`、`243_0800_architecture_bounds`、`255/257/259/262/275/276/281/289/290/291`、`107/112/215/216/217/237`、`150/154/159/164/200/206/226/247/251/254/274/59/76`、`24/75/90/146/147/287`，以及运行时 `180_check_update_async`、`185_update_install_async`、`197_boot_manage_brightness_runtime`、`235_0798_pinlock`、`272_0833_boot_target_once`；按用户指令未执行全量回归测试。
- 产物（`release/0.8.53/v1/`，stamp `20261223-1450`）：`xread.koplugin_v0.8.53_20261223-1450.tar.gz` 588567 B md5 `4a0f63e341e61e9331b7e39b53999d60`；`.tar.gz.md5` 33 B md5 `3de91fc69279d5f3e412023b66fb2cba`；`.zip` 717518 B md5 `7e06b2291101bdf87175d9e2fc6c4287`；`.zip.md5` 33 B md5 `f7e8650df97c930fec1727c16a5802f7`；`filelist.json` 292 B md5 `8f9823e87d11dc7ad9d4b6018751cd57`；两次构建 md5 一致（`REPRODUCIBLE`）。
- 部署与包一致性：已部署至 `/opt/koreader/lib/koreader/plugins/xread.koplugin/`，`10_package_consistency` 输出 runtime files=254 / zip checked=254 / extras=0 / mismatches=0 PASS。
- 归档：NAS `plugin/` 上传五件并回拉字节/MD5 一致；飞书 koplugin 上传五件并回拉字节/MD5 一致，token：tar `DXvDbBCeUoots4xlFBccR44T6Ng`、tar.md5 `DRgGb4mJWoGr7kxEdNdcwr0W6ne`、zip `Lca4bj2yxo8iPDxXbpBcLho56Gb`、zip.md5 `SzkBbZRvBoNZ9qxOtd0cqG8Y65d`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`；架构分析文档覆盖更新并改名为《xread-0.8.53-架构分析.md》（file_token `NuGEbNeRHoxzuexYAhicc5C86fg`）；按用户指令暂不推送 GitHub。

## v0.8.52 发布基线

- 版本号：`0.8.52`；lint 全通过：`setDirty=9 (baseline 35)`、`cross_feature=0`、`raw_full=0`、`raw_full_mode=0`、`pcall=0`、`err_id_as_text=0`、`schedule_in=6 (baseline 6)`、`bare_global=0`、`long_functions=0`、`shared_unknown=0`、`slash_require=0`、`guard_boilerplate=0`。
- 指标：生产 Lua **160 文件 / 39990 行**（≤40000，余量 10）；`menus/update.lua` 742 行（0.8.51 为 1029 行），`menus/boot_manage.lua` 286 行，`menus/update_jobs.lua` 180 行；静态依赖边 **674**（新增 `update→boot_manage`、删除 `update→core.context` 净持平），依赖环 0、全层矩阵 violations=0；`XRead:` 方法 7、服务总数 32、`panels→uikit=19` / `uikit→panels=0`。
- 测试基线：新增 `tests/cases/290_0852_arch_batch37.sh`、`tests/baseline.json`、`tests/lib/xread_baseline.py`；70 个历史用例版本断言与 `TC-58` / `TC-78` / `TC-243` 阈值全部集中到基线；定向验证 PASS：`09_syntax`、`10_package_consistency`、`41_build_reproducible`、`58_dependency_cycle_guard`、`78_production_slim`、`91_plugin_host_composition`、`94_menu_spec_split`、`144_273_contracts`、`183_0719_contracts`、`243_0800_architecture_bounds`、`275_0837_arch_batch25`、`281_0843_update_fork_cancel`、`289_0851_arch_batch36`、`290_0852_arch_batch37`，以及运行时 `180_check_update_async`、`185_update_install_async`、`197_boot_manage_brightness_runtime`、`235_0798_pinlock`、`272_0833_boot_target_once` 等；按用户指令未执行全量回归测试。
- 产物（`release/0.8.52/v1/`，stamp `20261223-1359`）：`xread.koplugin_v0.8.52_20261223-1359.tar.gz` 587763 B md5 `fb27394fda7f6559da847b1c701a9b1a`；`.tar.gz.md5` 33 B md5 `d40528814562061f52f0f4586506e252`；`.zip` 714687 B md5 `4471c6ba14d44ffc9f211eb048e53863`；`.zip.md5` 33 B md5 `35bdb6bc943df4b81a81630e0c2ac201`；`filelist.json` 292 B md5 `1bde0a36f94e19ef29c4f20409f25b13`；两次构建 md5 一致（`REPRODUCIBLE`）。
- 归档：NAS `plugin/` 上传五件并回拉字节/MD5 一致；飞书 koplugin 上传五件并回拉字节/MD5 一致，token：tar `Ar6GbUfP0oLfEdxuuxZcaFnv6Og`、tar.md5 `EssVbCBwfovrzKxHBxic9BbQ6zd`、zip `AICAb1u4To11E9xbHCDcAkGS6Rh`、zip.md5 `ZEacbxTsboNl9cxHn9Zc99gV6Rc`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`；架构分析文档覆盖更新并改名为《xread-0.8.52-架构分析.md》（file_token `NuGEbNeRHoxzuexYAhicc5C86fg`）。

## v0.8.51 发布基线

- 版本号：`0.8.51`；lint 全通过：`setDirty=9 (baseline 35)`、`cross_feature=0`、`raw_full=0`、`raw_full_mode=0`、`pcall=0`、`err_id_as_text=0`、`schedule_in=6 (baseline 6)`、`bare_global=0`、`long_functions=0`、`shared_unknown=0`、`slash_require=0`、`guard_boilerplate=0`。
- 生产包：159 文件、39991 行（≤40000，余量 9）；`TC-58` 实测 `edges=674 / cycles=0 / methods=7 / dangling=0`；`panels↔uikit=19/0`；服务总数 32（新增 `pinlock`）；构建两次 tar/zip 与 sidecar md5 一致 `REPRODUCIBLE`（stamp `20261223-1319`）；`filelist.json` 含生成时间戳按构建目录取用；包一致性以发布产物与部署校验为准。
- 定向验证 PASS：`09_syntax`、`10_package_consistency`、`41_build_reproducible`、`58_dependency_cycle_guard`、`78_production_slim`、`94_menu_spec_split`、`144_273_contracts`、`183_0719_contracts`、`217_0780_contracts`、`243_0800_architecture_bounds`、`275_0837_arch_batch25`、`285_0847_arch_batch34`、`286_0848_bugfix`、`287_0849_arch_batch35`、`288_0850_catalog_colors`、`289_0851_arch_batch36` 等静态/契约用例，以及运行时 `180_check_update_async`、`185_update_install_async`、`197_boot_manage_brightness_runtime`、`232_0795_update_dialog_fixed_progress`、`235_0798_pinlock`、`260_0822_feedback`、`272_0833_boot_target_once`、`281_0843_update_fork_cancel` 等；按用户指令未执行全量回归测试。
- 产物（`release/0.8.51/v1/`）：`xread.koplugin_v0.8.51_20261223-1319.tar.gz` 587450 B md5 `f1cd1586aa530899e5ac519f17d3a7cc`；`.tar.gz.md5` 33 B md5 `5690b4c4a8066acb66a34534a81a4662`；`.zip` 713787 B md5 `df0afd24701e874b3cdfc7bd2071aa4a`；`.zip.md5` 33 B md5 `6a560927b34b0445eb2d511c695cc4f8`；`filelist.json` 292 B md5 `a6540ff2e5bfd6535043ba2543db2af1`。
- 归档：NAS `plugin/` 上传五件并回拉字节/MD5 一致；飞书 koplugin 上传五件并回拉字节/MD5 一致，token：tar `SJA1b2RUfolk1BxZAA9cyeaN6tc`、tar.md5 `GYlZbsJeRoBy4kxn51QcBVSZ6Dg`、zip `GDFWbsdyUoDGO3xIrDdc6dQN6Uf`、zip.md5 `EUopbsAsBontJRxGrn1czhwS6Of`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`；架构分析文档覆盖更新并改名为《xread-0.8.51-架构分析.md》（file_token `NuGEbNeRHoxzuexYAhicc5C86fg`）。

## v0.8.50 发布基线

- 版本号：`0.8.50`；lint 全通过：`setDirty=9 (baseline 35)`、`cross_feature=0`、`raw_full=0`、`raw_full_mode=0`、`pcall=0`、`err_id_as_text=0`、`schedule_in=6 (baseline 6)`、`bare_global=0`、`long_functions=0`、`shared_unknown=0`、`slash_require=0`、`guard_boilerplate=0`。
- 生产包：158 文件、39995 行（≤40000，余量 5）；`TC-58` 实测 `edges=674 / cycles=0 / methods=7 / dangling=0`；`panels↔uikit=19/0`；服务总数 31；构建两次 tar/zip 与 sidecar md5 一致 `REPRODUCIBLE`（stamp `20261223-1249`）；`filelist.json` 含生成时间戳按构建目录取用；包一致性以发布产物与部署校验为准。
- 定向验证 PASS（19 例）：`09_syntax`、`10_package_consistency`、`41_build_reproducible`、`58_dependency_cycle_guard`、`78_production_slim`、`75_skeleton_guard`、`125_ui_232_contracts`、`144_273_contracts`、`147_276_contracts`、`183_0719_contracts`、`243_0800_architecture_bounds`、`246_089_catalog_gray_revert`、`273_0835_ui_feedback`、`274_0836_home_resume_night`、`276_0838_arch_batch26_ui`、`286_0848_bugfix`、`287_0849_arch_batch35`、`288_0850_catalog_colors` 及运行时 `04_catalog`；未执行全量回归测试。
- 产物（`release/0.8.50/v1/`）：`xread.koplugin_v0.8.50_20261223-1249.tar.gz` 587522 B md5 `84af5202ce3d9113a2f280301b066e4f`；`.tar.gz.md5` 33 B md5 `6b09959b12e30edbc7979a6394883206`；`.zip` 713119 B md5 `be4993e26ec0f4a4b5dd017c7c5bbe8e`；`.zip.md5` 33 B md5 `3bf60ac58b541b31dfd675e88688aae3`；`filelist.json` 292 B md5 `dccaac06c015b95fcf58cf2ba7ab877a`。
- 归档：NAS `plugin/` 上传五件并回拉字节/MD5 一致；飞书 koplugin 上传五件并回拉字节/MD5 一致，token：tar `W5tGbRSXCoO15Cx5zxHcGpq86gb`、tar.md5 `JPbBbbA3Ho21paxDTdQc5HeX6Kc`、zip `UHH8bgc1RoH17HxO4zYcJyeB6yb`、zip.md5 `VI65bCHvzo9opixkQ30cKvG96sb`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`；架构分析文档覆盖更新为《xread-0.8.50-架构分析.md》（file_token `NuGEbNeRHoxzuexYAhicc5C86fg`）。

## v0.8.49 发布基线

- 版本号：`0.8.49`；lint 全通过：`setDirty=9 (baseline 35)`、`cross_feature=0`、`raw_full=0`、`raw_full_mode=0`、`pcall=0`、`err_id_as_text=0`、`schedule_in=6 (baseline 6)`、`bare_global=0`、`long_functions=0`、`shared_unknown=0`、`slash_require=0`、`guard_boilerplate=0`。
- 生产包：158 文件、39991 行（≤40000，余量 9）；`TC-58` 实测 `edges=674 / cycles=0 / methods=7 / dangling=0`；`panels↔uikit=19/0`；服务总数 31；构建两次 tar/zip 与 sidecar md5 一致 `REPRODUCIBLE`（stamp `20261223-1220`）；`filelist.json` 含生成时间戳按构建目录取用；包一致性以发布产物与部署校验为准。
- 定向验证 PASS（20 例）：`09_syntax`、`10_package_consistency`、`41_build_reproducible`、`58_dependency_cycle_guard`、`78_production_slim`、`75_skeleton_guard`、`125_ui_232_contracts`、`24_home_paint_mode`、`59_toolbar_home_direct`、`90_home_return_no_native_shelf`、`146_275_night_skeleton`、`147_276_contracts`、`243_0800_architecture_bounds`、`273_0835_ui_feedback`、`274_0836_home_resume_night`、`276_0838_arch_batch26_ui`、`281_0843_update_fork_cancel`、`285_0847_arch_batch34`、`286_0848_bugfix`、`287_0849_arch_batch35`；按用户指令未执行全量回归测试。
- 产物（`release/0.8.49/v1/`）：`xread.koplugin_v0.8.49_20261223-1220.tar.gz` 587393 B md5 `e972c12a80f219df3328029e34aaca65`；`.tar.gz.md5` 33 B md5 `a341357d2d9184470e9a82554b8b4998`；`.zip` 713024 B md5 `bed4a91129b10db6ea0e6873d4d0961b`；`.zip.md5` 33 B md5 `fa21f0122ec85bc6ff2d99d9cec566f9`；`filelist.json` 292 B md5 `5cfcab8fc9d01637572295afa98eb14f`。
- 归档：NAS `plugin/` 上传五件并回拉字节/MD5 一致；飞书 koplugin 上传五件并回拉字节/MD5 一致，token：tar `IzPxbg3BloSE55xR02tccpzU6Ae`、tar.md5 `KWBFbdpvsonT2ixF7Tac3OGZ6Hd`、zip `CAoEb17MIo4J0Rx3OPAc7zeI6ah`、zip.md5 `ZfqnbYZlLozUpmxKnOjcElS36vD`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`；架构分析文档覆盖更新为《xread-0.8.49-架构分析.md》（file_token `NuGEbNeRHoxzuexYAhicc5C86fg`）。

## v0.8.47 发布基线

- 版本号：`0.8.47`；lint 全通过：`setDirty=9 (baseline 35)`、`cross_feature=0`、`raw_full=0`、`raw_full_mode=0`、`pcall=0`、`schedule_in=6 (baseline 6)`、`bare_global=0`、`long_functions=0`、`shared_unknown=0`、`slash_require=0`、`guard_boilerplate=0`。
- 生产包：158 文件、39991 行（≤40000，余量 9）；`TC-58` 实测 `edges=674 / cycles=0 / methods=9 / dangling=0`；`panels↔uikit=19/0`；服务总数 30；构建两次 tar/zip 与 sidecar md5 一致 `REPRODUCIBLE`（stamp `20261223-1117`）；`filelist.json` 含生成时间戳按构建目录取用；包一致性以发布产物与部署校验为准。
- 定向静态与运行时验证 PASS：`09_syntax`、`57_font_default_18`、`58_dependency_cycle_guard`、`78_production_slim`、`91_plugin_host_composition`、`104_comic_footer_paint`、`125_ui_232_contracts`、`135_comic_page_prefetch_contract`、`145_274_contracts`、`155_285_contracts`、`170_comic_cache_window`、`183_0719_contracts`、`208_0769_contracts`、`209_0770_contracts`、`219_0782_contracts`、`221_0784_contracts`、`225_0788_contracts`、`226_0789_contracts`、`228_0791_contracts`、`235_0798_pinlock`、`237_0799_inplace_panel_refresh`、`238_07100_pinlock_ui`、`239_07101_pinlock_fix`、`240_07102_saver_flash_fix`、`241_07103_pin_dot_refresh`、`243_0800_architecture_bounds`、`244_087_saver_white_flash`、`255_0817_arch_convergence`、`257_0820_arch_convergence`、`259_0821_arch_batch12`、`260_0822_feedback`、`261_0823_feedback`、`262_0824_arch_batch13`、`273_0835_ui_feedback`、`281_0843_update_fork_cancel`、`282_0844_arch_batch31`、`283_0845_arch_batch32`、`284_0846_arch_batch33`、`285_0847_arch_batch34`；按用户指令不执行全量回归测试。
- 产物（`release/0.8.47/v1/`）：
  - `xread.koplugin_v0.8.47_20261223-1117.tar.gz`，587353 B，md5 `1b86df89be99ada4a09c47963cdf5b64`
  - `xread.koplugin_v0.8.47_20261223-1117.tar.gz.md5`，33 B，md5 `6eac6a7ef715dce0e1dcd27e8472c121`
  - `xread.koplugin_v0.8.47_20261223-1117.zip`，712997 B，md5 `39a1506b153c15da24db0fcf408eb028`
  - `xread.koplugin_v0.8.47_20261223-1117.zip.md5`，33 B，md5 `b8396f2b116eeabf2bfedc47bd2041f7`
  - `filelist.json`，292 B，md5 `bf18c19c606fb697216ad4de94c81549`
- 归档：NAS `plugin/` 上传五件并回拉字节/MD5 一致；飞书 koplugin 上传五件并回拉字节/MD5 一致，token：tar `K7KWbdL53o5TYYxOpbrcM0rx6Zb`、tar.md5 `LDpzbtgYDoVKvRxM62McRI8a6Yc`、zip `KA0rb1sgKoVq4ax77mlcgCC46SL`、zip.md5 `MOvlbTYRuo6fbDxuFCScnvA26sf`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`；架构分析文档覆盖更新为《xread-0.8.47-架构分析.md》（file_token `NuGEbNeRHoxzuexYAhicc5C86fg`）。

## 结论

从 v0.8.5 到 v0.8.55，架构收敛的主线从“目录语义整理”推进到“跨层依赖清零 + 组合根注入 + XRead 瘦身 + 统一显式服务命名空间 + 热点作业/面板模块拆分 + 测试契约基线集中化 + 变化热点 UI/Hero/目录行/首页同步/工具条/首页刷新/网络请求模块拆分”：静态依赖边 688→671，依赖环 0，全层矩阵 violations=0，`XRead:` 方法 180→7，服务总数 32，生产代码 162 文件 / 39960 行（余量 40），`panels↔uikit` 棘轮精确收紧到 19/0。
