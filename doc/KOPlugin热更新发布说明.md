# xread.koplugin 热更新发布说明（纯列目录挑最新）

> 适用：飞牛 fpk 后端 + KOReader 阅读X插件。最后更新：2026-12-22（v0.8.13 架构收敛第九批）
>
> **v0.8.13 最新代码（2026-12-22 架构收敛第九批）**：① 通用 UI 基础模块归位：`xread/panels/{layout,ui_common,overlay,dialog_card,card_text,card_autotest}.lua` 6 模块迁入 `xread/uikit/`，全仓源码、dev flow、tests、`tools/lint_baseline.json` 同步替换；`243_0800_architecture_bounds.sh` 将 `uikit` 允许依赖收紧为 `{core,uikit}`，`panels↔uikit` 棘轮由 `17/4` 收紧为 `19/0`（`uikit→panels` 4→0）；② 删除无引用死模块 `xread/menus/json.lua`；将 `xread/core/wall_clock.lua` 墙钟 `now()` 合并进 `xread/core/timer.lua`（导出 `M.now()`）并删除 wall_clock，已有 timer 依赖的 `bookshelf_view`/`host/catalog`/`reader_toolbar_ui` 改用 `Timer.now`，其余调用方统一 require `xread.core.timer`；③ 顺带修复 v0.8.11 遗留的 2 处基线问题：`217_0780_contracts.sh` 同步按钮字号断言对齐 `cfont 17`；`menus/update.lua` 插件管理行高上限 38→34 并补注释，解决 `rows_h=1345/screen_h=1448` 超出 160px 安全区导致底部「修改密码」被裁，228 运行时校验通过并实拍确认整页完整。新增契约 `250_0813_arch_convergence.sh`，38 个测试文件版本断言同步到 0.8.13；lint 全通过，生产 Lua 39982 行（≤40000），依赖边收紧至 684（`58` 棘轮 688→684）、双向环 0、`XRead:` 方法 180，留出代码预算用于后续架构优化。按既有节奏未跑全量回归；定向验证 12/12 PASS：静态/契约/包一致/构建可复现 `09`、`41`、`78`、`10`、`58`、`243`、`250`、`114`、`125`、`249` 与运行时 `217`、`228`（报告 `20261222-073223`、`20261222-073241`、`20261222-073342`、`20261222-073426`、`20261222-073814`）。两次构建 md5 一致 REPRODUCIBLE。产物：`xread.koplugin_v0.8.13_20261222-0733.tar.gz`（596626 B，md5 `947366f6cc0a1116acfca108e20f9dab`）、`.tar.gz.md5`（33 B，md5 `3e820974e09fe6277c2ed5743319d871`）、`.zip`（722811 B，md5 `d165ddd2f3129dd83ed3f9e4bca25dd4`）、`.zip.md5`（33 B，md5 `e51c6837551d3f34416493bf91574e9a`）、`filelist.json`（292 B，md5 `bba61bc2ef459a396f4ff809c4b519be`）。已发布 NAS 并回拉五件 MD5/字节一致（保留 0.8.9 / 0.8.10 / 0.8.11 / 0.8.12 / 0.8.13）；飞书 koplugin 已归档（tar `WnMWb5o26oxHH2xIgP0cwYbr6ff`、tar.md5 `S6yobDIqro9DbmxVwdhcENjN6ae`、zip `I1IVb7Mp4o0rb8xVacvcRBBp628`、zip.md5 `ZXtcbLrHjoZ3FUxpehmcvoiP6Hh`、filelist `MPcnbWiZ0oCgoUxioo8cY1FL6rz`），回拉五件 MD5/字节一致；发布说明已覆盖更新并回拉校验一致；本轮为架构收敛与布局修复，不属于性能优化。
> **v0.8.12 最新代码（2026-12-22 同类页字号补齐）**：按反馈「其他类似的地方也要处理字体」，补审并放大剩余同类页面字号：① 设置页 `menus/settings.lua`（地址管理/账号管理/翻页管理）：标题 22→24、分组 15→17、行 17→19、取值 16→18、提示 13→14、分区说明 13→15；② 书架管理弹窗 `menus/server.lua` `_showShelfManageDialog`：标题 22→24、行 17→19、提示 13→14、行高 46→48；③ 地址管理/账号管理表单 `panels/form_panel.lua`：标题 22→24、行 18→19、提示 13→14；④ 阅读记录整页 `book/reading_stats.lua`：标题 18→22、页签 13→16、总时长大字 28→32、概览标签/说明 11/12→14/13、柱状图日期 10→12、分卡标题 14→17、最高值 11→13、排行书名/时长 12/11→15/13，顺带压掉 4 行历史注释使生产 Lua 保持 39997 行（≤40000）；其余 `dialog_card.lua`（19/17/15 已属大号弹窗字）与已废弃 `quick_panel.lua` 不动。新增契约 `tests/cases/249_0812_remaining_fonts.sh`，35 个既有测试文件版本断言同步到 0.8.12；lint 全通过，生产 Lua 39997 行（上限 40000）。按既有节奏未跑全量回归；定向验证 10/10 PASS：静态/契约/包一致/构建可复现 `249`、`09`、`78`、`10`、`41`、`248`、`114` PASS（报告 `20261222-010651`），运行时 `53_home_settings_panel`、`122_account_form_panel`、`07_stats` PASS（报告 `20261222-010748`，实拍确认设置页/地址表单/阅读记录排版完整无裁切）。两次构建 md5 一致 REPRODUCIBLE。产物：`xread.koplugin_v0.8.12_20261222-0115.tar.gz`（596892 B，md5 `257332d0fd63d80d24902d765c5c43f8`）、`.tar.gz.md5`（33 B，md5 `0c9a2a45e55da09ddd6721a6d0774862`）、`.zip`（723682 B，md5 `da8bcc8e83e274f5ab50fc599c7e7020`）、`.zip.md5`（33 B，md5 `9c98314de97febe1fd1ebed7eba313d1`）、`filelist.json`（292 B，md5 `ca999bab7508bf28de51be5b245c6860`）。已发布 NAS 并回拉五件 MD5/字节一致（保留 0.8.8 / 0.8.9 / 0.8.10 / 0.8.11 / 0.8.12）；飞书 koplugin 已归档（tar `R0vgbXO0aomdIfxegkWcoWw26Uf`、tar.md5 `FMM2bWxR9odTO1xfB4hciLPv61k`、zip `X83gbUezDo6a2YxPjtLcpNf16Lh`、zip.md5 `F45LbJYn6oKw3Ix3R23cw2aw62X`、filelist `MPcnbWiZ0oCgoUxioo8cY1FL6rz`），回拉五件 MD5/字节一致；发布说明已覆盖更新并回拉校验一致；本轮为显示/字号调整，不属于性能优化。
> **v0.8.11 最新代码（2026-12-22 目录直防闪与字号放大）**：① 修复从正文工具栏点「目录」偶现黄圈不规则区域闪烁：根因为旧 `Toolbar:_close` → `DialogTransition.after_close` 两拍链路在目录已显示后仍用 `dialog.restore` 对旧工具栏矩形做局部 `ui` 刷新，覆盖新目录页的封面左上角与目录标题角；现将 `reader_toolbar_ui.lua` 的 `目录` 入口改为 `direct=true`，复用工具栏直达冻结上屏链路（`Overlay.close(repaint=false)` → 跳过 `after_close` 并清理挂起 `dialog.restore` → 执行 `showReaderCatalog` → `resume_render` 一次 `[partial]` 整屏上屏），模拟器日志确认无 `dialog.restore`、无中间工具栏帧。② 放大目录页底部页码：新增 `tokens.lua` 角色 `catalog.pager`（`cfont 14.2/19.2/11.4`），`uikit/pager.lua` 的 `Pager.footer` 支持 `opts.page_big` 选用该角色，仅 `book/catalog_view.lua` 传 `page_big=true`，其余分页页脚不变（`9 / 84` 明显增大加粗）。③ 放大首页第一行与正文阅读工具栏：`tip.title` 16.8→18.4、`tip.label` 10.8→12.2（首页顶栏与正文工具栏首行共用）；`toolbar.*` 角色整体上调约 15%~18%（title 19.2、action 12.2、action_compact 11.4、tab 12.2、section 15.8、location 11.7、chapter 12、menu_label 12.5、menu_item 12.8、menu_hint 12.2）。④ 放大「更多」子页（插件管理/缓存管理/测试管理/关于本机）字号：`panel_metrics.lua` 与 `menu_builder.lua` 标题 22→24、分组 15→17、行 17→19、取值 16→18、提示 13→14；`more_panel.lua` 标题 22→24、行 20→21、小行 14→15、提示 13→14；`menus/cache.lua`、`menus/test.lua`、`menus/update.lua` 分段按钮 15→17、步进按钮 20→22、插件管理行高上限 34→38，并修复缓存页 `faces.value = face_value` 未定义变量为 `face_row`；`setting_rows.lua` 默认分段 15→17、步进值 17→19、按钮 20→22；`menu_builder.lua` 分段控件 15→17。新增契约 `tests/cases/248_0811_catalog_direct_fonts.sh`，并修正 `08_toolbar_catalog_tap.sh` 点击坐标从误点「缓存」的 (242,329) 改为「目录」(120,340)；34 个既有测试文件的版本断言同步到 0.8.11。lint 全通过，生产 Lua 39998 行（上限 40000）。按既有节奏未跑全量回归；定向验证 17/17 PASS：静态/契约/包一致/构建可复现 `248`、`78`、`09`、`10`、`41` PASS（报告 `20261222-003444`、`20261222-003740`），运行时 `08`（修正后实拍确认目录直达与页码放大）、`04`、`59`、`247`、`197`、`19`、`110`、`100`、`18`、`21`、`35`、`73` 全部 PASS（报告 `20261222-003444`、`003109`、`005533`）。两次构建 md5 一致 REPRODUCIBLE。产物：`xread.koplugin_v0.8.11_20261222-0036.tar.gz`（597055 B，md5 `aaa93ac5a45d11559611bc459ccd648e`）、`.tar.gz.md5`（33 B，md5 `4d37d03d20cdb70a5f6b6af47377d143`）、`.zip`（723861 B，md5 `4571ee61bc80f25785f75c6a40cde52d`）、`.zip.md5`（33 B，md5 `426f2e01aad1ae1eabac0ffa1268814f`）、`filelist.json`（292 B，md5 `d35582e0e365fa5a320b8c3ab9163d71`）。已发布 NAS 并回拉五件 MD5/字节一致（保留 0.8.8 / 0.8.9 / 0.8.10 / 0.8.11）；飞书 koplugin 已归档（tar `QjCkbJ4UJoV4Sfx5vXtcMPU66Yd`、tar.md5 `K4pebdvWRoLECix0tnkcOi3z6rc`、zip `E649bt1SsorPHhxoPMRc8JyX6Sd`、zip.md5 `VefZb7c4bowPHBxF17ZcWosh6Db`、filelist `MPcnbWiZ0oCgoUxioo8cY1FL6rz`），回拉五件 MD5/字节一致；发布说明已覆盖更新并回拉校验一致；本轮为显示/字号调整，不属于性能优化。
> **v0.8.10 最新代码（2026-12-21/22 正文阅读体验修复）**：① 缩小正文中部点击呼出工具栏区域：`reader_toolbar_ui.lua` 的 `PAGE_MODES` 四种方案将中部区域由 1/3 缩为 1/5（default/top_left/top_right 上下翻页各 2/5，left_right 左 2/5、中 1/5、右两段各 1/5，四区仍无缝铺满）；② 修复首次开书第一次点中部呼出菜单偶发整屏闪：根因为 `feature_open_html.lua` 开书 `resume_render` 后 `nextTick` 排的两拍 `Repaint.full_if_changed` 以 `screen_fingerprint` 检测整屏像素，首次呼出菜单改变缓冲被误判为迟到正文重绘，触发整屏 `[partial]` 刷新；`repaint.lua` 的 `full_if_changed` 增加输入帧号防护（调度时记录 `xread/core/idle.lua` `frame()` 的 `InputEvent` 帧号，回调前若有任何新输入则跳过整屏 settle），`showMiuiToolbar` 不再单点取消 settle；③ 修复 0.8.9 真机图 3–5 点「设置」先露正文且正文上边缺失/残影：旧 `_close` → `DialogTransition.after_close` 链路先 `restore(old)` 露出正文再下一拍建设置页；现「设置」「字号」「行距」入口走 `direct=true`，`reader_toolbar.lua` 的 `plain_action_item`/`_content_row`/`_device_row`/`_stepper` 透传 direct，`_activate` 冻屏下 `Overlay.close(repaint=false)`、跳过 `after_close`、先 `DialogTransition.cancel_pending()`/`Repaint.cancel_paint("dialog.restore")`、执行 action 后 `resume_render` 一次整体上屏，直接到设置页不出现正文中间帧；同类延迟整屏排查还补强 `feature_home._watchMenuCloseRepaint`：首页菜单关闭延迟整屏刷前检查栈顶，若首页仍被其他浮层遮挡则顺延，首页已关闭则不再刷（`home_view` 的 `home.clean.*` 原有 `foreground_over_home` 保护，全仓 `full_if_changed` 仅 `feature_open_html` 一处调用）。新增契约用例 `247_0810_reader_menu_direct.sh`，同步 33 个测试文件版本断言到 0.8.10；lint 全通过，生产 Lua 39997 行（上限 40000）。按用户要求未跑全量回归；定向验证 `09_syntax`、`78_production_slim`、`247_0810_reader_menu_direct`、`41_build_reproducible` 4/4 PASS（报告 `20261221-235904`），运行时定向 `21_menu_close_repaint`、`59_toolbar_home_direct`、`35_modal_darken`、`73_dialog_matrix` 4/4 PASS（报告 `20261221-235943`），同步模拟器后 `10_package_consistency` PASS（报告 `20261222-000320`）；两次构建 md5 一致 REPRODUCIBLE。产物：`xread.koplugin_v0.8.10_20261222-0002.tar.gz`（597000 B，md5 `c6aefe57adc5bad89ae1d9d9a7257617`）、`.tar.gz.md5`（33 B，md5 `6686c2625dd3ef765c83030fc4a9c684`）、`.zip`（723820 B，md5 `d5c9fc89fc3a93f269a45863e51322a8`）、`.zip.md5`（33 B，md5 `8f8d38a747829494c331b611205124d4`）、`filelist.json`（292 B，md5 `8af0dd0690c4c2755c8ad07fbb7f1185`）。已发布 NAS 并回拉五件 MD5/字节一致（保留 0.8.8 / 0.8.9 / 0.8.10，删除 0.8.7 四件）；飞书 koplugin 已归档（tar `YkdVb7qDconu6AxEtdrc3TX96Wd`、tar.md5 `VPAabC9Kjoee2vxsmC8cu8rJ6Xd`、zip `Hbsjbf3H1oYQJoxeiaJckvv76Db`、zip.md5 `SXmxbrktOoJxndxYsF0cRrzN6Ty`、filelist `MPcnbWiZ0oCgoUxioo8cY1FL6rz`），回拉五件 MD5/字节一致；发布说明已覆盖更新并回拉校验一致；本轮为显示/交互修复，不属于性能优化。
> **v0.8.9 最新代码（2026-12-21 代码回退发布）**：回退 v0.8.6 引入的目录页右侧章节列表灰底提浅：删除 `catalog_view.lua` 中 `LIST_GAP_BG` 及 `colorFromRGBA(0xF4,0xF4,0xF4,0xFF)` / `Color8(0xF4)` 兼容分支，右侧章节区 `FrameContainer` 底板恢复 `Blitbuffer.COLOR_GRAY_E`（0xEE），聚焦行仍保留原有 0xEE 焦点反馈，夜间模式随整屏反色自动处理。新增契约用例 `246_089_catalog_gray_revert.sh` 校验无 `LIST_GAP_BG`/0xF4 特判且底板恢复 `COLOR_GRAY_E`，并同步 32 个测试文件版本断言到 0.8.9；lint 全通过，生产 Lua 39996 行（上限 40000）。定向回归 **12/12 PASS**（`09_syntax`、`10_package_consistency`、`41_build_reproducible`、`78_production_slim`、契约/夜间首页/目录灰底回退 9 例报告 `20261221-231204`；目录页运行用例 `04_catalog`、`12_catalog_jump_footer`、`137_catalog_last_page_top` 3 例报告 `20261221-231236`）；两次构建 md5 一致 REPRODUCIBLE。产物：`xread.koplugin_v0.8.9_20261221-2311.tar.gz`（597324 B，md5 `7d9ba2b2a809fb45e8d7a399800ba3df`）、`.tar.gz.md5`（33 B，md5 `ed09d4c53dfc94452fa7e055967b2bd5`）、`.zip`（724195 B，md5 `c3e5b6dde480406be6d59cec87cf513a`）、`.zip.md5`（33 B，md5 `32ff9b55d0fa50ec114b0ea202558fbd`）、`filelist.json`（290 B，md5 `5a229630fcf06a441677607a48619d7b`）。已发布 NAS 并回拉五件 MD5/字节一致（保留 0.8.7 / 0.8.8 / 0.8.9，删除 0.8.6 四件）；飞书 koplugin 已归档（tar `ZVZebbW3dotNy8xcdAucCD8960f`、tar.md5 `YpmrbIoP0oVpWjx7fidcvkcu6sP`、zip `YpBwbTePmodnWBxPF5IcVSrl6mX`、zip.md5 `TsrNblTImoCtVyxUDvKcgNIO6pc`、filelist `MPcnbWiZ0oCgoUxioo8cY1FL6rz`），回拉五件 MD5/字节一致；发布说明已覆盖更新并回拉校验一致；本轮为代码回退，不属于性能优化。
> **v0.8.7 最新代码（2026-12-21 正式版本发布）**：修复 Kindle 按休眠/电源键进入屏保过程中出现整屏灰白闪烁的问题。① 根因：KOReader 原生 `Screensaver.show()` 在 e-ink 图片屏保模式下先 `Screen:clear()` + `Screen:refreshFull()` 整屏刷白去除残影，再显示屏保壁纸；`xread/menus/pinlock.lua` 虽已包装 `Screensaver.show` 压制该 `refreshFull`，但整段逻辑被限制在启用 PIN 锁屏分支内，未开启 PIN 锁屏时走原版 `orig_show`，因此 Kindle 仍会整屏刷白；② 修复：将 Kindle 设备 + `modeIsImage()` + `withBackground()` 判定移出 PIN 开启分支始终执行，在调用原 `orig_show` 期间临时抑制 `refreshFull`，调用结束（含异常）必恢复；PIN 状态仅用于控制 `runtime.allow_saver_show`，非 Kindle / 非图片屏保行为不变；③ 新增纯 Lua 单测 `tests/lib/saver_white_flash_unit_test.lua` 与用例 `244_087_saver_white_flash.sh`，覆盖未开 PIN 压制、非图片/非 Kindle 不压制、开启 PIN 保持、异常后恢复 `refreshFull`；同步 30 处测试版本断言到 0.8.7。lint 全通过，生产 Lua 39999 行（lua=161，上限 40000，余量 1）；修复定向回归 6/6 PASS（报告 `20261221-200914`），版本/发布契约定向回归 34/34 PASS（报告 `20261221-201153`，含包一致性、构建可复现、生产包减重），全量可续跑回归 **239/239 PASS**（报告 `20261221-201751`，状态 `tests/.resume/full.tsv`）。两次构建 md5 一致 REPRODUCIBLE。产物：`xread.koplugin_v0.8.7_20261221-2010.tar.gz`（597419 B，md5 `13be9290867799b681b08b89cc47a03c`）、`.tar.gz.md5`（33 B，md5 `2927371e5ffc9bc44fa02d7928dbf1a3`）、`.zip`（724324 B，md5 `30e5353cffb49be65c66f07a8f6ed222`）、`.zip.md5`（33 B，md5 `3df318db3c9156794a4629180ff527aa`）、`filelist.json`（290 B，md5 `98d187c0c340a3289334062fbc7a1ae7`）。已发布 NAS 并回拉五件 MD5/字节一致（保留 0.8.5 / 0.8.6 / 0.8.7）；飞书 koplugin 已归档并回拉校验一致（tar `Z12BbkGVdoIMGUxmGq1cVDGk6fh`、tar.md5 `Kbz3bPQg0oZWUWx8SR2chMHC6Lc`、zip `MVGCbV5i3osGVWxjo9LcGwGD6za`、zip.md5 `L8zLbnXbDoBsOHxXY6gcOitl6qd`、filelist `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；本轮为显示修复，架构指标保持不变，最新架构分析仍为 `xread-0.8.5-架构分析.md`。
> **v0.8.6 最新代码（2026-12-21 正式版本发布）**：修复目录页右侧章节列表灰底过重与连续点击首页「同步」卡住。① 目录底板由 `Blitbuffer.COLOR_GRAY_E`（0xEE）提浅至 0xF4（新增 `LIST_GAP_BG`，彩色/32bit 帧缓冲优先 `colorFromRGBA(0xF4,0xF4,0xF4,0xFF)`，老固件回退 `Color8(0xF4)`/`COLOR_GRAY_E`），聚焦行保留 0xEE；② 连续同步卡顿由诊断包 `xread-diag-20261221-165138.zip` 定位到 73 秒主线程阻塞发生在首页重建 `_build_header` 的 `battery-3.svg` 之后、`menu.svg` 渲染之前，根因为 `IconRegistry` 反复对图标做 `lfs.attributes` 与 `ImageWidget:new`：`xread/uikit/icon_registry.lua` 新增 `file_ok` 缓存文件存在性、`is_file()` 缓存 `lfs.attributes(path, "mode") == "file"` 结果并保留静态契约字面量；`xread/feature/feature_home.lua` 的同步完成回调改用 `Repaint.debounce("home.sync.refresh", 0.01, ...)` 延后首页重建，回调先关闭进度卡，下一次事件循环重建首页后再 `finish_sync()`，避免子进程回调重入整页重建。模拟器连续点击 4 次同步首页重建 27–54ms、进度卡正常关闭、无卡住。lint 全通过，生产 Lua 40000 行（lua=161，上限 40000）；全量回归可续跑状态去重后 238/238 PASS（主报告 `20261221-184435`，`10_package_consistency` 收尾补跑 `20261221-192749`，状态 `tests/.resume/full.tsv`）；同步 30 处测试版本断言到 0.8.6，版本/发布定向回归 30/30 PASS（报告 `20261221-194937`）；`10_package_consistency`、`41_build_reproducible` PASS（报告 `20261221-193043`），两次构建 md5 一致 REPRODUCIBLE。产物：`xread.koplugin_v0.8.6_20261221-1929.tar.gz`（597360 B，md5 `adb283575fea84119a47452fcf6d8910`）、`.tar.gz.md5`（33 B，md5 `7129d09e241f1f4393c866d64299b697`）、`.zip`（724249 B，md5 `bc44056933aadfdeaac5cc237a34b4c4`）、`.zip.md5`（33 B，md5 `9196d0a8a71ee8219768c69dfb18bc4c`）、`filelist.json`（290 B，md5 `f1c9b589087371db36b53d6dd273433f`）。已发布 NAS 并回拉五件 MD5/字节一致（保留 0.8.4 / 0.8.5 / 0.8.6）；飞书 koplugin 已归档并回拉校验一致（tar `OjzbbRusIoDxzsx2yCTcOfT06Of`、tar.md5 `DkfvbXmyHo4GT4xWL3xc11m369f`、zip `Ow3YbG4ipoXwH4xYza2cprlo6ef`、zip.md5 `XMCxbbjkAoNqcpx77D4cJFNw6Oc`、filelist `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；本轮为稳定性/体验修复，架构指标保持不变，最新架构分析仍为 `xread-0.8.5-架构分析.md`。
> **v0.8.5 最新代码（2026-12-21 正式版本发布）**：架构收敛第八批 + 封面性能优化。第八批：UI 目录语义化（`xread/xreadui`→`xread/uikit` 27 文件/5782 行，`xread/ui`→`xread/panels` 18 文件/3613 行，`panels↔uikit` 棘轮 17/4）；`core` 业务能力第一批迁出：`updater`/`autosleep`/`wallpaper_sync`/`pinlock`/`frontlight` 迁至 `menus`，`core` 35 文件/6293 行→30 文件/4078 行，`menus` 16 文件/5415 行；`traceStart`/`_traceLine` 下沉为 `SHARED.traceStart` 与 `Plog.set(XRead,{traceLine})` 钩子，`XRead:` 方法数 182→180。依赖边保持 688、双向环 0、全层矩阵 violations=0。性能：封面冷路径新增 BB8 旁路优先 + `ffi/png` 灰度直解 + ImageWidget 回退，`cache/cover_cache` 同步维护/统计/裁剪旁路；`85_shelf_build_perf` 72.1→46.2ms（-35.9%），`shelf_card_image` 41.9→14.2ms（-66.1%），`82_home_build_perf` 83.3→68.0ms（-18.4%）。同步 30 处测试版本断言到 0.8.5；lint 全通过，生产 Lua 39998 行（lua=161，上限 40000，余量 2）；定向回归 42/42 PASS（报告 `20261221-162745`），包一致性 runtime files=250/extras=0/mismatches=0，`78_production_slim` PASS。产物：`xread.koplugin_v0.8.5_20261221-1626.tar.gz`（597174 B，md5 `e7306bea60de30cbdf33630880c51c5f`）、`.zip`（724070 B，md5 `84d688325b3b1e0e0fef362c1836aa1b`）、`filelist.json`（290 B，md5 `d30c70708aaf4057196b39f1747d6fe2`），两次构建 md5 一致 REPRODUCIBLE。已发布 NAS 并回拉五件 MD5/字节一致（保留 0.8.3 / 0.8.4 / 0.8.5）；飞书 koplugin 已归档并回拉校验一致（tar `SkGXbIfkGotDUQxTJw5cnPaC6je`、tar.md5 `LyLmbka6gokhahxzTJ6cveDu6Ic`、zip `GDMrbTU0AoMZ9Wx0OwVc1i3e6Df`、zip.md5 `ClWLbwZRioNyrGx3FZZc7tUL6ec`、filelist `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；架构分析报告已更新为 `xread-0.8.5-架构分析.md` 并回拉校验 MD5 一致（file_token `NuGEbNeRHoxzuexYAhicc5C86fg`，md5 `1e3d65b5658e6e9119d9c0f378f4c1e7`）。
> **v0.8.4 最新代码（2026-12-21 正式版本发布）**：架构收敛第六批/第七批。第六批：`243` 重写为 15 层全层允许依赖矩阵并扫描全层动态字符串穿透，唯一动态装配白名单为 `core/plugin_host.lua`；`cover_cache` 去掉 `net.api` 依赖改为构造函数注入 `request`，`main.lua` 传入 `Client.request`；`reader_toolbar_ui` 去掉 `book.catalog_view` 与 `net.backend_probe` 依赖，改依赖 `core.chapter_no` 并由 `setup(env)` 注入 `BackendProbe`；依赖边 690→688，`ui↔uikit` 棘轮锁定 17/6。第七批：纯数值叶子 `metrics` 从 `ui` 下沉 `core/metrics.lua`，`uikit→ui` 棘轮 6→4；`_stopFooterGuard` 调用点直呼 `Timer.cancel("quick.footer_guard")`，`_cancelComicPrefetch`/`_cancelPrefetchCurrent`/`_cancelBgDirPrefetch`/`_primeComicSidecar` 下沉为 `SHARED` 领域回调，`XRead:` 方法数 187→182。同步 30 处测试版本断言到 0.8.4 及 `CASE_INDEX.md`。架构指标：生产 Lua 39995 行（lua=161，上限 40000，余量 5），依赖边 688、悬空 0、双向环 0、全层矩阵 `violations=0`、`XRead:` 方法 182，lint 全部通过。定向回归 **53/53 PASS**，包一致性 `runtime files=250`、`extras=0`、`mismatches=0`，`78_production_slim` PASS；WebDAV 真机端到端更新 **PASS**（识别远端 0.8.4，下载 250 文件，changed=1 skipped=249，部署 md5 一致）。产物：`xread.koplugin_v0.8.4_20261221-1430.tar.gz`（596803 B，md5 `10e41f11c44ab6d1bec82251446fb494`）、`.zip`（722933 B，md5 `2fa2981c4ef4e21c0c4a4bf2de971729`）、`filelist.json`（290 B，md5 `186c30cb637199abd851e887ef75f7b5`），两次构建 md5 一致 REPRODUCIBLE。已发布 NAS 并回拉五件 MD5 一致；飞书 koplugin 已归档并回拉校验一致（tar `M1YIbVYEdoEYtLxCbYDccTFG6Oh`、tar.md5 `HFIPbggr0oC4upxcgDgcChMS69c`、zip `Ri0Abrr8UoyHlVxbS7icVZP06ac`、zip.md5 `QkXgbY54VoVAurxo9rgcf2l66id`、filelist `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；架构分析报告已更新为 `xread-0.8.4-架构分析.md` 并回拉校验 MD5 一致（file_token `NuGEbNeRHoxzuexYAhicc5C86fg`，md5 `c2a91df82f99110074cba2f22b2bfc21`）。
> **v0.8.3 代码（2026-12-21 正式版本发布）**：架构收敛第四批/第五批。第四批：`core/activity_status.lua` 去掉对 `home.home_view` 的动态依赖，改由 `home/home_screen.lua` 注入 `set_home_updater(MiuiHome.update_header)`；`book_filter.lua` 从 `xread/book` 迁至 `xread/data`；`core/diag.lua` 上传改为调用方注入 `NetApi.request`；`243` 架构守卫增加 core 动态穿透扫描。第五批：`quick_panel.lua` 迁至 `xread/reader`、`feature_chapter_state.lua` 迁至 `xread/cache/chapter_state.lua`、`engine_progress.lua` 迁至 `xread/uikit`，消除三层反向依赖并同步测试/文档/lint_baseline。同步 30 处测试版本断言到 0.8.3，`58` 守卫补充第四/五批迁移说明。生产 Lua 39986 行（lua=161，上限 40000，余量 14），lint 通过；依赖边 690、cycles=0、dangling=0，XRead 方法数 187。首轮定向回归 44 例 43 PASS / 1 FAIL（仅 `78_production_slim` 因 40009 行超限）；压缩 3 个迁移文件注释后重建并复跑关键 11 例全部 PASS（含 10 包一致性、78 行数、58 依赖守卫、243 架构边界及各迁移契约用例），`10_package_consistency` runtime files=250、mismatches=0。产物：`xread.koplugin_v0.8.3_20261221-1129.tar.gz`（596642 B，md5 `2c9411d60af52b3b2710d2d4d50d20f9`）、`.zip`（722717 B，md5 `e5f72a5461d147c283229a47dd61f285`）、filelist.json（290 B，md5 `fe33e65493e5d77bd6ab44b18b257a4a`），两次构建 md5 一致 REPRODUCIBLE。已发布 NAS 并回拉五件字节/MD5 一致（保留 0.8.1 / 0.8.2 / 0.8.3）；飞书 koplugin 已归档并回拉校验一致（tar `GuFJb7xoWo0efcxDaOKc76hh6Jz`、tar.md5 `NYskb1YAaoEDlbxfbBfchw1Q6ie`、zip `VkelbzNS1o1ODSxOHH5cD0kR6Kb`、zip.md5 `ER7Mb99vco2TyYxGxmecSZ3268d`、filelist `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；WebDAV 真机端到端更新 PASS（识别远端 0.8.3，下载 250 文件，changed=1 skipped=249，部署 md5 一致）。
> **v0.8.2 代码（2026-12-21 正式版本发布）**：包含目录页体验整改、日志诊断与第一批架构解耦。功能：目录底部分页时左侧栏不再闪烁，目录左栏封面顶边与右侧标题分割线对齐，返回/倒序按钮底边与末行底部分割线对齐；目录行配色整体调浅并自动适配夜间反色；目录右侧区域支持滑动手势（上滑上一页、下滑下一页、左滑/右滑退出目录页）；补充正文中心点击/外部关闭诊断日志，修复已关闭 AutoSuspend 实例仍被遍历及缓存删除改走 `chapter_cache:remove(book)`。架构：基础设施层到 UI 层反向依赖清零，`net/backend.lua`、`cache/cover_pipeline.lua` 改为 `set_ui(d)` 注入，`plugin_host.set_ui_hooks` 在 `main.lua` 统一注入 Repaint/ProgressToast/Layout，`ui_primitives.TapBox` 去 `uikit.util` 依赖改 `ffi/util`；内部依赖边棘轮 693→691，XRead 方法数 187，生产 Lua 39999 行，lint 通过，定向回归 **42/42 PASS**（版本/架构契约、目录页与日志修复用例），新包 `10_package_consistency` 与 `78_production_slim` PASS，WebDAV 真机端到端更新 **PASS**（识别远端 0.8.2，下载 250 文件，changed=1 skipped=249，部署 md5 一致）。产物：`xread.koplugin_v0.8.2_20261221-1018.tar.gz`（597778 B，md5 `05b14849e103fbfc61bd691d3e896b54`）、`.zip`（723026 B，md5 `c62f535ec96694f21fedecef69636d38`）、filelist.json（290 B，md5 `3f64ec00ce8be86f2075c887c2fbafad`），两次构建 md5 一致 REPRODUCIBLE。已发布 NAS（保留 0.8.0 / 0.8.1 / 0.8.2，回拉五件字节/MD5 一致）；飞书 koplugin 已归档并回拉校验一致（tar `Duf0byVroot6mcxhfbocdtDb61d`、tar.md5 `PH3UbVPegoRONAxRaescTnO86xK`、zip `UApJbBDU4oDdw6xXYWTcWLgW6pf`、zip.md5 `SHgabqRp9oe0qaxoASCcSNpo6xe`、filelist `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）。
> **v0.8.1 代码（2026-12-21 正式版本发布）**：包含 2.35/2.36 性能优化与架构遗留问题修复。性能：normal 档封面 BlitBuffer 32 项有界 LRU + header 测得值 128 项缓存；封面缓存输出改为 8 bit 灰度 PNG，缺失封面队列跳过已有 `cover_path` 的书并去掉重复打开检查，封面缓存目录 10M→3.6M（-64%），独立性能批两例中位耗时 92.6ms（-33%）与 80.7ms（-46.3%）。架构修复：`menus/update.lua` 更新检查/安装异步流程恢复顶层 `update_result_path` / `childUpdateCheck` 调用（修复 `_updateResultPath`/`_childUpdateCheck` nil 崩溃）；`feature/cache/remove.lua` 暴露测试入口 `XRead._doRemoveBook`；`tests/webdav_e2e.sh` 更新留存路径对齐 `xread/update`。同步 30 处测试版本断言到 0.8.1；lint 通过，生产 Lua 39999 行；版本/架构契约 6/6 PASS、关键更新用例 3/3 PASS、quick 2/2 PASS、WebDAV 真机端到端更新 **PASS**（远端识别 0.8.1，下载 250 文件，changed=1 skipped=249，部署 md5 一致）。产物：`xread.koplugin_v0.8.1_20261221-0805.tar.gz`（598223 B，md5 `e6a478acdf187860b8bdcd1f9e0132eb`）、`.zip`（723480 B，md5 `601aacf60fb3fdcac6fb08ea015c5c1e`）、filelist.json（290 B，md5 `47e1afcb4f26edbac084a110d8bd12f3`），两次构建 md5 一致 REPRODUCIBLE。已发布 NAS（保留 0.7.100 / 0.8.0 / 0.8.1，回拉五件字节/MD5 一致）；飞书 koplugin 已归档并回拉校验一致（tar `MAy4baa43oI41rxGeracdCMY6T7`、tar.md5 `QtTsbT4bXoj0eSxD0vNcB5BM6jc`、zip `ZOScbSHwuoOzhExQCHAcTAtP6Zc`、zip.md5 `WFRvbwQk2oYr7Dxxvwach59N6Md`、filelist `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）。
> **v0.8.0 代码（2026-12-21 正式版本发布）**：版本号由 0.7.110 正式升级到 0.8.0，功能代码与 0.7.110 全量回归通过版本一致；同步 30 处测试版本断言到 0.8.0，并补齐 0.7.108–0.7.110 回归契约（环境变量白名单登记 `XREAD_STALL_WATCH`；内部依赖边棘轮按 0.7.108 目录底栏复用 `Pager.footer` 新增 `catalog_view→uikit.pager` 一条更新为 697，无双向依赖）。lint 通过，0.8.0 全量回归 **237/237 PASS**。产物：`xread.koplugin_v0.8.0_20261221-0327.tar.gz`（598857 B，md5 `0ef50592e351afe6d86366c0d351a3c3`）、`.zip`（724282 B，md5 `aa13367e1ab8d0f53798d92e9fd3278d`）、filelist.json（290 B，md5 `4efcb47058bdac458549f74d3aee18b9`），REPRODUCIBLE。已发布 NAS（保留 0.7.98 / 0.7.100 / 0.8.0，回拉五件字节/MD5 一致）；飞书 koplugin 已归档并回拉校验一致（tar `Ol6ZbOjxooGl8TxcLy3cpr0w6Jc`、tar.md5 `T76gbnfRdoPef3xLwthcVPMv6If`、zip `Rtieb0d6NoSuDQxjrAtcNsr46dd`、zip.md5 `EcfgbLNpeooziOxUrXncZG4a66e`、filelist `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）。
> **v0.7.91 最新代码（2026-12-20 真机反馈四项修复）**：① 休眠管理从首页设置页移到「插件管理」页，整页行高/分组间距收紧并精简提示，整屏不滚动；自动休眠选项改为「关闭 / 1 / 5 / 15 / 30 分钟」（新增 1 分钟、去掉 10 分钟，旧 10 分钟设置读到时归一到 15 分钟，默认 15 分钟）；② 「书架布局」3x3/4x4 同步作用于本地书架（`showLocalBooks` 传入 `shelfLayoutMode()`）；③ 修复点击「更多」无反应：`more_panel` 复用去重前先按 `UIManager:isWidgetShown` / 窗口栈校验缓存面板是否真实存活，失效引用立刻清空并重建，关闭时同步清 `more_panel_sig`；④ 隐藏 Kindle 原生状态栏（左上时间 / 右上 Wi-Fi）：在启动、唤醒、首页/我的书架/本地书架显示时经 lipc 关闭 pillow 与 `default_status_bar` 并停掉独立 statusbar 任务；⑤ 契约新增 `228_0791_contracts.sh`（静态 + 纯 Lua 单测 + 模拟器插件管理整屏排版校验），225 契约同步移位到插件管理，211–227 版本断言推进到 0.7.91。
> **v0.7.90 最新代码（2026-12-19 页面切换/更多面板消除整屏黑白闪）**：① 真机首页进正文、正文返回首页出现「整屏反色变黑 → 重叠残影 → 正常」的中间帧，根因是 `Repaint.resume_render()` 与 settle 清理使用 `full_mode()`（Kindle GC16 + UPDATE_MODE_FULL 物理全刷，拍照/肉眼为黑白反相闪）；新增 `Repaint.transition_mode()`：墨水屏返回不参与 partial→full 晋升的 `"[partial]"`（白天 REAGL / 夜晚 GL16_INV 均不触发 GC16 反相），非墨水屏仍 ui，并保留 `XREAD_REPAINT_MODE` 强制档位；开书恢复、换文档 settle、首页 unpark/resume 与原生菜单关闭补刷统一改走该模式；② 点击「更多」按钮整屏先黑后白，根因是贴边白色面板默认 `alpha=0.5 + dimBackdrop` 压暗整屏并整屏刷新；`Modal` 新增 `dim_backdrop=false` 选项，`more_panel` 的贴边/半屏/设置面板默认关闭全屏压暗，只刷新白色面板自身矩形，关闭也仅恢复该矩形；③ `Overlay` deferred 恢复不再 `setDirty("all","full")`，改为旧面板∪新面板矩形局部非闪刷新；顺带把 3 处历史裸 `pcall` 收敛到 `Err.safe`、直呼 setDirty 收敛到 Repaint（lint 全 baseline）；④ 契约新增 `227_0790_contracts.sh`（静态 + transition_mode 纯 Lua 单测）并同步历史版本断言到 0.7.90。
> **v0.7.89 代码（2026-12-19 目录原地翻页 + 页尾页码局部刷 + 醒后主动重连）**：① 目录页「上一页/下一页」与倒序切换改为原地更新：`CatalogView:setPage()` 只重建右侧章节列表与底栏页码/按钮状态，左侧封面/书名/作者/已读、中缝与右上标题条保持原控件原像素；右侧列表区域单独标脏（区域 full 刷），彻底去掉 `Overlay.close + CatalogView:new` 整页重建造成的整屏闪烁/残影，`host/catalog.lua` 仅在结构不可用时回退 reopen；② 正文页尾页码局部刷新：`reader_page` 翻页先 `updateFooterText(false)` 只重排文本，再比较「上次真正上屏文本」与新文本，章节名未变时只标脏右端 `当前页 / 本章总页` 小矩形（实测 94×41，右对齐屏幕右缘），章节切换/首次布局才回退整条页尾区域；新增 `Footer.partialRegionForTextChange/repaintFooter` 并在 `quick/footer.lua` 包装层同步防护，避免整条页尾反复刷新；③ 其他原地更新审计：修复正文工具栏 `updateFromOptions` 只 `TextWidget:setText` 却不标脏的问题（同步/时间/电量/标题/进度等文本变化统一走面板局部 `ui` 刷新）；复核首页顶栏文本/仪表盘、书架删书保页、目录缓存行高亮均已原地局部刷新，保留 WiFi/电量图标换档的 header 局部重建兜底；④ 醒后主动重连：`autosleep.onResume` 唤醒时立即 `clearBackendDown()` 解除旧失败冷却并 `refreshConnStatus("resume")` 主动探活后端，先亮「连接中」再按结果刷新首页 header/正文工具栏「已连接/已断开」；若 Wi-Fi 异步恢复导致首次失败，2.5s 后自动补探一次，休眠时取消补探定时器；⑤ 契约新增 `226_0789_contracts.sh`（静态契约 + 醒后重连纯 Lua 单测 + 模拟器 `catalog_page_inplace_unit` 原地翻页/倒序校验），并同步 211–225 版本断言到 0.7.89。定向回归 39 例通过（目录/页脚/工具栏/休眠/版本契约/首页流程）。
> **v0.7.88 代码（2026-12-19 骨架页品牌 logo + 空闲/盒盖自动休眠）**：① 启动骨架页「阅读X」末尾字母 X 改为首页左上角同款品牌 `brand-x.png` logo（`IconRegistry.widget("brand-x", ..., fallback_text="X")`，按「阅」字实测宽高定尺并水平居中；资源缺失时回退整串「阅读X」）；② 新增 `xread/menus/autosleep.lua` 统一休眠管理：优先复用 KOReader 内置 `AutoSuspend`（保持 Kindle t1 复位），内置插件缺失时才启用本插件 10 分钟兜底定时器，并监听输入重置计时；兜底触发前强制检查 `ReaderUI/FileManager` 底座，避免无 Screensaver UI 导致唤醒后触屏冻结；③ 盒盖自动休眠：首次升级到 0.7.88 一键恢复 Kindle 霍尔传感器开关（覆盖 0.7.72 遗留的 `kindle_hall_effect_sensor_enabled=false`，标记 `cover_sleep_default_0788` 只迁移一次），之后遵循用户在阅读X设置页或 KOReader 原生菜单的开关；④ 设置页新增「休眠管理」：自动休眠（关闭/5/10/15/30 分钟，同步内置 AutoSuspend 阈值与持久化）、合盖休眠（支持机型可开关，不支持显示「本机不支持」）；⑤ 契约新增 `225_0788_contracts.sh`（静态 + 纯 Lua 单测 + 模拟器 `autosleep_probe`）并同步 211–224 版本断言。已发布 NAS（保留 0.7.88/0.7.87/0.7.86，回拉五件 md5/字节一致）；飞书 koplugin 已归档并回拉校验一致（tar `LfqdbXqiLoR2auxHcPAc1pVv6ji`、tar.md5 `KqQvbrTfdolNH0xBTbQcNzSd6xh`、zip `Ke6QbwhceoFTTxx1TxccDbHA6jf`、zip.md5 `CiLtb3E41oiwRdx1QqWcmOYI6jd`、filelist `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）。
> **v0.7.87 代码（2026-12-19 首页夜晚全局生效 + 回首页休眠补修）**：① 首页「夜晚」按钮改为全局开关：切换时递增全局夜晚 epoch 并清空插件级书级覆盖，打开任何书（含此前在正文里单独切过日/夜的书）都跟随本次全局明暗；正文工具栏「夜晚」仍只切换当前书并记录当前 epoch，且不改全局状态。② 修复进入过正文再返回首页后按 Kindle 电源键休眠异常：`closeBookToHome` 用 `onClose` 直返后 `ReaderUI.instance`/`FileManager.instance` 均为 nil，KOReader `Screensaver:setup()` 记录 `Screensaver called without UI instance, skipped`，导致屏幕变暗但无屏保且无法点击；现关书后自动补回常驻 `FileManager.instance` 并把首页抬回其上方（保持不闪原生书架），同时输出 `home_return base_ui fm=... fm_shown=... action=... reader=...` 诊断日志。契约新增 `224_0787_contracts.sh`，模拟器验证首页全局夜晚覆盖旧书级覆盖、正文书级切换不改全局、回首页后 FM 常驻且 Screensaver 可取得 UI。
> **v0.7.86 代码（2026-12-19 布局切换即时生效 + hero 封面尺寸固定）**：① 插件管理切换 4x4/3x3 书架布局后立即重建当前首页，无需翻页/重进首页才生效（新增 `XRead:refreshHomeForShelfLayout()`，布局单选项回调保存后先刷新首页再重开插件管理面板）；② 首页「最近阅读」hero 卡片封面基准固定沿用旧 4列×2行 几何，3x3 下不再随 3列×1行预览放大（`_grid_geometry` 支持 `force_cols`，横竖屏 hero 统一传 `2, 4`）；首页「我的书架」预览仍按 3x3=3列×1行最多3本 / 4x4=4列×2行最多8本。契约新增 `223_0786_contracts.sh`，模拟器运行时验证切换后立即刷新且 3x3/4x4 hero `cover_h=240` 不变。
> **v0.7.85 最新代码（2026-12-19 3x3 首页预览 3列×1行）**：按反馈调整 3x3 布局首页「我的书架」预览：3 列×1 行、最多显示 3 本，封面随单行放大；4x4 布局保持 4 列×2 行、最多 8 本。首页分页、网格几何、封面尺寸与封面补齐统一读取首页行数设置；契约新增 `222_0785_contracts.sh`，模拟器实测 3x3=3列×1行/3本、4x4=4列×2行/8本。
> **v0.7.84 最新代码（2026-12-19 首页布局跟随 + 同步按钮同款 + 加载页去竖线）**：① 首页「我的书架」预览跟随插件管理的 4x4 / 3x3 布局：4x4 为 4 列×2 行（最多 8 本），3x3 为 3 列×2 行（最多 6 本），封面尺寸随列数同步变化；② 插件管理「屏保壁纸」同步按钮改用测试管理页同款 `SettingRows.segButton`（cfont 15、120×seg_h、圆角 6 黑边白底）并经 `MB.ctl_row` 排成左标签右按钮；③ 恢复书架加载页去掉下方占位卡/竖线，仅保留「阅读X」标题与「正在恢复书架…」提示；契约新增 `221_0784_contracts.sh`，模拟器验证首页 3x3/4x4 布局与加载页截图。
> **v0.7.83 最新代码（2026-12-19 壁纸严格镜像 + 电池分档图标）**：插件管理「同步」按钮改为严格镜像，成功获取后端 WebDAV `/wallpaper` 清单后自动删除本机壁纸目录里不在远端清单中的旧图片/文件/子目录（递归清理并统计 `removed`，同步完成提示显示「删除多余 N 个」），保持本机与后端内容完全一致。顶栏电池图标按电量分 4 档：>66% 三条竖线、34%~66% 两条、1%~33% 一条、0% 空电池（`battery-3/2/1/0.svg`），首页与正文顶栏统一走 `IconRegistry.batteryKey()`，电量跨档时首页 header 重建、正文工具栏原地替换图标。契约新增 `220_0783_contracts.sh`，含壁纸镜像清理与电池档位运行时验证。
> **v0.7.82 最新代码（2026-12-19 书架布局）**：插件管理新增「书架布局」区域，提供「4x4布局」「3x3布局」两个单选项并持久化到 `shelf_layout`（默认 4x4）。选中 4x4 时「我的书架」整页每页 4 行 4 列（16 本），选中 3x3 时每页 3 行 3 列（9 本）；几何计算、分页、封面队列/后台补封面统一走 `XRead:shelfLayoutMode()`，切换后立即生效。契约新增 `219_0782_contracts.sh`，模拟器运行时验证 3x3 每页 9 本（20 本→3 页）、4x4 每页 16 本（20 本→2 页）。
>
> **v0.7.81 最新代码（2026-12-19 复测补修）**：修复 0.7.80 仍存在的检查更新关闭残影——`Card:_build` 的 `_card_rect` 改用 `FrameContainer:getSize()` 真实外框（含左右 3px bordersize），关闭/重建只刷内部 `card_w` 导致两侧边框竖线残留在屏上；模拟器新增 `about_check_update` 流程与 `218_0781_contracts.sh`，实测关闭前后卡片区域像素 0 残影（ui 与模拟 `[partial]` 双波形均通过）。
>
> **v0.7.80 最新代码（2026-12-19 真机反馈修复）**：① 修复从「关于本机」点「检查更新」时关于面板与检查更新卡两层错位、关闭后旧面板残影必现——「关于本机」改走与地址管理/账号管理/我的网络相同的 `Modal.on_close → Repaint.close(dialog)` 全量关闭，去掉 `defer`；② 检查更新全流程（正在检查 → 无更新/失败结果 → 有新版本确认）统一复用同一张 MessageBox/Card，只 `setContent` 改中间内容，取消另起 `MessageBox.confirm`；③ `Card:_redrawAfterRebuild` 同步 `_xread_refresh_region = _card_rect`，修复 `setContent` 高度变化后关窗只擦旧矩形造成的边缘残影；`Overlay.show` 在 `resume_deferred()` 接手时补整屏脏区兜底；④ 插件管理「同步」按钮文字改为与左侧标签一致（cfont 17 bold），外框缩至 88×约 30px；契约新增 `217_0780_contracts.sh`。
>
> **v0.7.79 最新代码（2026-12-19 15:28 包，已同步仓库）**：① 0.7.78 诊断导出把 KOReader 安装目录的 `crash.log` 复制到 `<data>/xread/diag/crash.log` 并以 `log/crash.log` 入包（多候选路径探测、只留尾部 2MB、找不到写占位说明）；② 0.7.77/0.7.79 插件管理页屏保壁纸行改为左「后端壁纸文件」（无括号数量）+ 右「同步」按钮；③ 0.7.79 网络弹窗关闭方式统一为业务自关：`InfoPanel` 传 `on_close(dialog)`、`wifi_info` 自行 `Repaint.close(d)`，移除组件层兜底；契约新增 `216_0779_contracts.sh` 并把 211-215 版本/行为断言同步到 0.7.79。
>
> **v0.7.76 已出包（待上传 NAS）**：把后端 WebDAV `/wallpaper` 目录的屏保壁纸同步到本机 `<data>/xread/wallpaper/`，手动按钮入口放在「插件管理」页。新增 `xread/menus/wallpaper_sync.lua`（复用 updater 的 getWebdavFileList/getWebdavFile 通道，带 accessToken 与 401/403 自动重登；图片扩展名筛选；增量跳过同名同大小且 md5 一致者；md5 sidecar 强校验；文件名清洗防路径穿越；二进制以 `wb` 写盘）。`xread/menus/update.lua` 的 `showBootManage` 加「从服务器同步壁纸」行，先关面板再 `UIManager:nextTick` 触发 `syncWallpapers`；同步走子进程 + ProgressToast 进度 + showInfo 结果提示，与更新安装同构。契约 `215_0776_contracts.sh`（并把 211-214 版本断言同步到 0.7.76）。本机用 lupa Lua 运行时 mock WebDAV 真跑验证：图片筛选/二进制写盘/md5 覆盖/路径穿越清洗/增量跳过全部通过。
>
> **v0.7.75 已出包（2026-12-19 13:55，待上传 NAS）**：`xread.koplugin_v0.7.75_20261219-1355.tar.gz`（597300 B，md5 `08e2f45eb0cca5b23009f7af9260a395`） / `.zip`（722140 B，md5 `428841e37671a76a03b64e0b5873ed15`），240 文件，REPRODUCIBLE，`filelist.json` 已指向 0.7.75 tar.gz；沙箱不可达内网 NAS，上传与旧包清理需在本地执行（见发布目录 `upload.sh`）。变更：① 统一目录 `<data>/xread/` 下新增 `wallpaper/` 子目录用于存放屏保壁纸——`core/paths.lua` 新增单一出口 `M.wallpaperDir()`（= `<data>/xread/wallpaper`，单例缓存，沿用 diag/update 模式），`main.lua` 启动迁移块用 `util.makePath(Paths.wallpaperDir())` 确保该目录存在（只建不覆盖）；② 版本号推进到 0.7.75。契约 `214_0775_contracts.sh`（同时把 211/212/213 的版本断言同步到 0.7.75）。
>
> **v0.7.74 已出包（2026-12-19 13:35，待上传 NAS）**：`xread.koplugin_v0.7.74_20261219-1335.tar.gz`（597143 B，md5 `fa65a304712e7ee1ef17accad7fe5083`） / `.zip`（721954 B，md5 `e5db95b2e056a4b3da3eac8a56f1b690`），240 文件，REPRODUCIBLE，`filelist.json` 已指向 0.7.74 tar.gz；沙箱不可达内网 NAS，上传与旧包清理需在本地执行（见发布目录 `upload.sh`）。修复内容：① 「我的网络」点 ✕ 卡死；② 关于本机/阅读记录连闪；③ 骨架屏回退 `full`（0.7.74 曾改 `[partial]` 导致 PW3 上三个占位框只画出一条竖线，本次回退消除）；修复「我的网络」弹窗点 ✕ 卡死只能重启。根因：0.7.66 用 MessageBox(DialogCard)，✕ 会真正 close；0.7.70 改走 InfoPanel(Modal) 后，✕ 是 `CloseButton`，其 `onTap` 调回调后 `return true` 吞掉 tap，Modal 全屏 `onTap`(request_close) 收不到，而「我的网络」spec 无 `on_close`，面板滞留吞掉后续所有点击。修复：`InfoPanel` 的 `on_close` 回调在业务回调后若 widget 仍在屏则兜底 `Repaint.close`（业务已关如「关于本机」则跳过，不重复 close）。本轮同时收敛「关于本机/阅读记录」连闪的重复整屏刷新（见 `xread-koplugin-v0.7.70-连闪修复.patch` 的说明）。契约 `213_0774_contracts.sh`。
>
> **当前线上版本 v0.7.73**：`xread.koplugin_v0.7.73_20261219-1020.tar.gz`（593523 B，md5 `a5b26444a6ae97f8178bdfd5d0d998b4`）
> 配套 `zip`（718032 B，md5 `69378496639756d56d7893eda11d0688`）与 `filelist.json`（292 B，md5 `9746ebf9558ee795d73457cb79c521b7`）已同步；0.7.73 已发布到 `http://192.168.31.51:7777/reader3/webdav/plugin/`，四件 + filelist 全部 PUT 201、回拉 md5/字节数逐项一致；飞书 koplugin 文件夹已归档并回拉校验一致（tar `NQWWb3gkUoLvCaxKUFBcUziC6Z3`、tar.md5 `CLoobs6TToW2xTxlh1fcOy1i6nc`、zip `DlGTbYQk3oe5NHxWqvfclIJk6Rh`、zip.md5 `QG6nb3E8fojj40xnaHLcoDj56Nf`、filelist `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）。
> 0.7.73 变更（真机 0.7.72 反馈）：① 升级弹窗残影真因修复：`Card:_build()` 记录的 `_card_rect` 误加失效的 `top_ratio` 垂直偏移（约 58px），实际 `CenterContainer:paintTo` 只按宽高居中，导致局部清底区域上移、上一窗「取消」和旧底边漏刷；现按真实居中落点计算并裁剪刷新区域，`setText` 高度变化切 `panel_mode`（同高高频刷新仍用 `ui`），InfoPanel/分段按钮/缓存管理/测试管理原地改字也统一 `panel_mode`；② 完全回退 0.7.70 新增的 Kindle 合盖锁屏/霍尔传感器支持及 0.7.72 补救补丁，`main.lua` 不再读写原生霍尔开关，合盖/熄屏完全交由 KOReader/Kindle 原生设置控制。
> **发布后端：`http://192.168.31.51:7777`**（0.7.66 起；本机 `127.0.0.1:7777` 已不监听，历史 0.7.19~0.7.20 用的是本机 7777）。WebDAV 根是 `/reader3/webdav/`（**没有用户名段**），发布目录即 `PUT /reader3/webdav/plugin/<包名>`；集合的 `GET` 返回 405，列目录用 `PROPFIND` + `Depth: 1`（返回的 href 以 `/plugin/` 开头）。Web 控制台入口 `…/#/`，`#/` 是前端路由，配置地址时不要带。
> 上传路径务必带结尾斜杠，否则会落在 dav 根生成 `pluginxread…` 这类垃圾文件（0.7.14 踩过一次，已删净）。`192.168.31.51:7777` 上同名覆盖 `PUT` 返回 500，必须先 `DELETE` 再 `PUT`（0.7.67 实测：DELETE 200/404 → PUT 201）；`filelist.json` 同样先 DELETE 再 PUT。tar/zip 都是新文件名，不受影响。
> 保留 3 个版本：**0.7.73 / 0.7.72 / 0.7.71**，每个版本只留 1 组四件（0.7.73 上线后已按 KEEP=3 删除 0.7.70 四件）；目录里另有 0.6.2xx 历史归档，未清理（列目录按语义版本挑最新，留着不影响）。
> **回退到 v0.7.72**：`xread.koplugin_v0.7.72_20261219-0922.tar.gz`（593961 B，md5 `89e5f7e75cb66216f1e25e6668b2dff0`）；再退一档用 `xread.koplugin_v0.7.71_20261219-0848.tar.gz`（593526 B，md5 `f6e5316f588cf7168a72323ced16d9a3`）。
> 下文各版本章节保留为历史记录；发布流程以「二、发布流程」与 `xread.koplugin/tools/release.sh` 为准。
> 出包规范：**一次出两个包**——`tar.gz` 为发布版（进 `filelist.json`，插件自动更新只装它）、`zip` 为测试版（同源码同 stamp，不进 filelist，手动下载装本地包验灰度）；两包各自带 `.md5`，内部连打两次验 `REPRODUCIBLE`。`dev/`（autotest 注入）不进任何包。
> 目标：**把规范命名的包放进服务端 plugin 目录，真机「关于本机 → 检查更新」即自动挑最新版本安装；手动放包与 `tools/release.sh` 出包完全等价。没有 manifest 清单，目录里的包本身就是唯一事实来源。**

---

## 一、服务端目录与文件

NAS（飞牛应用）上的 WebDAV 用户目录（真实路径由 `XREAD_NAS_REMOTE_DIR` 指定）：

```
/vol1/@appdata/xread/data/webdav/<用户名>/plugin/
├── xread.koplugin_v<版本>_<时间戳>.tar.gz           ← 规范命名的完整插件包（唯一更新入口，0.6.7 起默认格式）
├── xread.koplugin_v<版本>_<时间戳>.tar.gz.md5       ← 同名 md5 sidecar（强校验，发布脚本自动带）
├── xread.koplugin_v<旧版本>_<旧时间戳>.tar.gz        ← 保留的历史包（供按版本挑最新，最多 3 个；.zip/.tgz 同样兼容）
├── filelist.json                                   ← 目录索引（仅 raw 模式/静态托管用，webdav 模式不读）
└── ...
```

> **服务端保留最近 3 个规范包**（`REMOTE_KEEP_PACKAGES=3`）：插件列目录后按包名语义版本挑最新，历史包留着不影响判断，还便于人工回退。出包脚本不管远端，更早的包上传后手动删除。设备端历次包单独留档，见第四节。
> **没有 `manifest2.json`**——包名里的版本 + 包内 `_meta.lua` 就是全部依据，不需要任何清单文件。

两种取包方式（都带鉴权，token 失效 401/403 自动重登一次，不依赖后端版本）：

```
列目录：GET /reader3/getWebdavFileList?path=/plugin&accessToken=<token>
下  载：GET /reader3/getWebdavFile?path=/plugin/<文件>&accessToken=<token>
```

- **唯一流程**：`check()` 列目录 → 过滤出文件名含语义版本的 `xread.koplugin_v*.tar.gz`（兼容 `.zip`/`.tgz`） → 按包名语义版本（相同则 `lastModified`）挑最新 → 下载 → size/md5 校验 → 包内 `_meta.lua` 版本为最终裁决（绝不装旧包/同版本包）。**用户只要把新包丢进目录即可，无需维护清单。**
- 列目录失败（未开 WebDAV / 安全模式关闭 / 路径不存在）会明确报错提示，不再有静默回退；下载整包后按文件级 md5 增量替换（`ffi/archiver` 基于 libarchive，zip/tar.gz/tgz 同一解包接口）。

## 二、压缩包命名规范

```
xread.koplugin_v<版本号>_<YYYYMMDD-HHMMSS>.tar.gz
例：xread.koplugin_v1.0.0_20261125-120000.tar.gz
（`.zip` / `.tgz` 同样识别，插件端按 libarchive 统一解包）
```

- 插件名：`xread.koplugin`
- 版本号：与插件 `_meta.lua` 的 `version` 一致
- 时间：打包时刻（24 小时制），保证唯一、可追溯
- zip 内部根就是插件目录内容（`main.lua`、`_meta.lua`、`xread/…`），解压后直接覆盖插件根目录

## 三、每次发新版本怎么做

### 方式 A：手动放包（最简单，推荐给"别人打好包"的场景）

1. 拿到规范命名的包：`xread.koplugin_v<版本>_<时间戳>.tar.gz`（或 `.zip`/`.tgz`；版本号必须高于线上，且**文件名版本要与包内 `_meta.lua` 的 version 一致**——文件名版本用于“挑最新”，包内版本用于“最终裁决”）。
2. 用任意 WebDAV 客户端把它上传进服务端 `plugin/` 目录（可选：同时上传同名 `.md5` sidecar 做强校验）。
3. 完事——真机检查更新会自动列目录挑到这个最新版本。无需改任何清单、无需跑脚本。

> 只要文件名里的版本号最高，哪怕它的 `lastModified` 不是最新，也会被挑中；反之若一个包时间戳最新但版本更低，不会被误装。

### 方式 B：tools/release.sh 一次出两包（当前标准流程）

1. 改代码后升版本号：编辑 `xread.koplugin/_meta.lua` 的 `version`（必须比线上大）。
2. 在开发机执行：

```bash
cd xread.koplugin
bash tools/release.sh --stamp 20261213-1511     # 产物在 ../release/<版本>/v1/
```

脚本自动：连打两次比对 md5（不一致立即中止）→ 产出 `tar.gz`（发布版）、`zip`（测试版）、两份 `.md5`、`filelist.json`（只登记 tar.gz）→ 打印上传清单与测试版手动安装说明。它**不负责上传、也不清理远端旧包**。

上传时：`tar.gz` + `.tar.gz.md5` + `filelist.json` 覆盖到 `plugin/`；`zip` + `.zip.md5` 同目录放包但不改 filelist。上传后手动删掉第 4 个及更早的包（服务端只留 3 个）。0.7.19 起后端为本机 7777，实测命令（`curl -T` 会自动把文件名拼到结尾斜杠后）：

```bash
D="http://127.0.0.1:7777/reader3/webdav/plugin/"
for f in <包>.tar.gz <包>.zip <包>.tar.gz.md5 <包>.zip.md5; do curl -T "$f" -u <用户>:<密码> "$D"; done
curl -T filelist.json -u <用户>:<密码> "${D}filelist.json"   # 本机可直接覆盖（201）
curl -s -X PROPFIND -H "Depth: 1" -u <用户>:<密码> "$D" | grep -o '<D:href>[^<]*'   # 列目录（GET 返回 405）
```

### 3. 真机点击更新

KOReader → 顶部菜单「工具 → 阅读X · 更多 → 关于本机 → 检查更新」→ 确认 → 自动下载并应用 → 重启生效。
（书架/首页显示后也会静默检查，发现新版仅提示一次，不打扰。）

## 四、插件端热更新流程

```
检查更新
  └─ GET getWebdavFileList?path=/plugin（raw 模式为 <root>filelist.json）
       ├─ 过滤出文件名含语义版本的 xread.koplugin_v*.tar.gz（兼容 .zip/.tgz）
       ├─ 按包名语义版本排序（相同则 lastModified），挑最新 → via=list
       ├─ 语义版本号比较：远端 > 本地？（否则提示已是最新）
       └─ 失败或无候选 → 明确报错（无清单回退路径）
                 ↓ 确认更新
        下载规范包（一次请求，tar.gz/zip/tgz 自适应）
          ├─ 校验 size + md5（md5 取 <包名>.md5 sidecar）
          ├─ 用 KOReader 自带 ffi/archiver 解压（不依赖外部 unzip）
          ├─ 落到 <数据目录>/xread_update/<包名>/（与压缩包同名同级）
          ├─ 逐文件 md5 与本地比对：相同跳过，不同写 .xup_tmp 后原子替换
          ├─ 版本裁决：包内 _meta.lua 版本须高于本地、且与文件名版本一致，
          │            否则整包拒绝（绝不装旧包/错包）
          └─ 全部成功才完成安装；失败保留已下载包与解压目录，下次重试
```

- 增量：虽然下载的是一个整包（当前约 190KB），但**只写变化的文件**，不重复写入 100 多个相同文件；
- 安全：路径校验禁 `..` 与隐藏文件；md5 不符不替换；绝不回退安装旧版本；
- 无弹窗静默检查在插件启动时进行，交互入口在「关于本机」。

### 更新包在设备上的落盘位置

每次更新的压缩包与解压目录都**按包名单独留档**，同级存放，多次更新不会互相覆盖、事后能分辨是哪一版：

```
<KOReader 数据目录>/xread_update/
├── packages.txt                                  ← 已安装包名索引（按时间先后，只留最近 3 条）
├── xread.koplugin_v<版本>_<时间戳>.tar.gz          ← 下载到的原始压缩包（zip/tgz 同）
└── xread.koplugin_v<版本>_<时间戳>/                ← 与压缩包同名、同级的解压目录（完整 110 文件）
    ├── _meta.lua
    ├── main.lua
    └── xread/…
```

- 目录名 = 压缩包名去掉扩展名（`.tar.gz`/`.zip`/`.tgz`），两者**同级**；想确认某次更新装了什么，直接进对应目录看即可；
- 只为最近 **3 次**更新留档（含压缩包与解压目录），更早的自动清理，避免占满设备存储；
- 更新失败时**压缩包与解压目录都保留**（不写本地清单，下次重试），便于排查；
- 更新完成的提示只显示变更/跳过文件数与「正在重启 KOReader…」，不再在提示里显示留存目录（目录仍按上述规则保留，可进 `xread_update/` 查看）。

## 五、当前方案与验证

**当前方案（唯一，无历史兼容路径）**
- 更新入口只有服务端 `plugin/` 目录里的规范包：`xread.koplugin_v<版本>_<时间戳>.tar.gz`（`.zip`/`.tgz` 同样识别），放包即发布；
- 插件列目录（webdav `getWebdavFileList` / raw `filelist.json`）按包名语义版本挑最新（支持 `-test` 等后缀），不按上传时间；
- 下载后校验 size + 同名 `.md5` sidecar，以包内 `_meta.lua` 版本做最终裁决（须高于本地且与文件名一致），文件级 md5 增量替换；
- 发布端 `tools/release.sh` 一次产 `tar.gz`（发布版，进 filelist）+ `zip`（测试版，不进 filelist）+ 各自 `.md5` + `filelist.json`，同 stamp 两次构建 md5 一致；服务端保留最近 3 个包由人工维护；无 manifest 清单、无回退、无旧散文件升级路径。

**包格式与本地更新（v0.6.2 / v0.6.4 起）**
- 包格式：`zip` / `tar.gz` / `tgz` 三种均可（KOReader ffi/archiver 基于 libarchive，自动识别）；
- 本地更新（不联网）：把规范命名的更新包（`xread.koplugin_v<版本>_<时间>.zip|.tar.gz|.tgz`）放到**插件目录内**（v0.6.4 起不再扫描同级目录），再点「更多 → 关于本机 → 检查更新」：**先从服务端列目录检查，服务端不可用或无更高版本时才安装本地包**；安装后源包挪入 `xread_update/` 留存。

**真机端到端验证（2026-11-25，真实 NAS）**
- 上传单个规范包并清理旧包后，WebDAV 列目录能挑中该包、size/md5/包内版本一致；
- 模拟器本地降级到 v0.5.9 → 走 `getWebdavFileList` 列目录 → 识别远端 v0.6.0 → 下载 110 文件 → 增量应用（changed=1、skipped=109）→ 本地升到 v0.6.0；
- main.lua / updater.lua 等文件 md5 与源码一致，同名 zip 与解压目录落盘、110 文件、包索引齐全；`webdav_e2e.sh` 结果 **PASS**。

**v0.6.1 发布（2026-11-25）**
- 移除 KOReader 原生菜单全部「阅读X」注入（`registerToMainMenu`、`addToMainMenu`、菜单排序钩子一并删除），原生菜单恢复纯净；
- 已打包上传 `xread.koplugin_v0.6.1_20261125-154535.zip`（110 文件，md5 `9fccaa46…`），线上 `--check` 校验通过，包内版本与文件名一致。

**v0.6.2 / v0.6.3 发布（2026-11-25）**
- v0.6.2：更新包支持 tar.gz/tgz 格式（zip/tar.gz/tgz 通用），TC-18 实测 PASS；
- v0.6.3：新增本地更新包（规范命名即可被「检查更新」安装，无需联网），TC-19 实测 PASS；
- 线上已发布 `xread.koplugin_v0.6.3_20261125-170752.zip`（110 文件，md5 `4ffef28d…`），`--check` 校验通过。

**v0.6.4 发布（2026-11-25）**
- 恢复原生菜单「阅读X」入口（用户决定加回）：`addToMainMenu` + `registerToMainMenu` + 排序钩子（0.6.294 起固定放在菜单最前），子菜单与之前一致（我的首页/我的书架/地址管理/账号管理/测试连接/关于本机）；
- 本地更新包固定放**插件目录内**（不再扫描同级目录）；检查更新顺序改为**先远端后本地**；
- TC-19 重写（插件目录内放包 + 同级目录负向验证）实测 PASS；模拟器冒烟验证菜单入口与子菜单截图确认；
- 线上已发布 `xread.koplugin_v0.6.4_20261125-172200.zip`（110 文件，191885 字节，md5 `bc0bd3de…`），`--check` 校验通过。

**v0.6.5 修复（2026-11-25）**
- 修首页点「更多」/点标题死机：`showMoreListPanel` 标题行用了 `HorizontalGroup` 但没 require（正文里碰巧有全局残留，首页里是 nil → Lua 崩溃黑屏）；补 require 并全量审计各面板 require；
- 首页左上角「阅读X」点击恢复原行为（呼出 KOReader 原生菜单）。

**v0.6.6 修复（2026-11-25）**
- 书籍设置「设置字体」不再死机：字体列表改用 `cre.getFontFaces()`（点号调用，原写法不存在）；
- 首页「最近阅读」书持久化（`last_book_url`），跨重启仍指向最后打开的书；
- 目录跳章闪回首页：切换文档前先收掉底层首页/书架视图；
- 后台缓存完成不再弹窗。

**v0.6.7 发布（2026-11-25）**
- 更多面板精简为 6 项：我的书架 / 地址管理 / 账号管理 / 缓存管理 / 翻页管理 / 关于本机（去掉「我的首页」「阅读记录」）；
- 默认缓存章数确认为 **3**（含当前章），首页「设置 → 阅读偏好 → 默认缓存章数」与阅读器「设置」面板都可改（1-200）；
- 书架返回首页：首页改单实例（反复进出不再叠出多份首页），返回时优先唤醒栈内首页（瞬间回首页），没有则重建并带失败提示；
- 书架点书变慢：开书前统一取消排队中的目录预取/封面下载、停掉首页心跳（这些都是同步阻塞请求，会和开书抢 UI 线程）；预取上限降到 6 本、间隔 2s；
- 新增 TC-20（书架返回首页）与 `XREAD_AUTOTEST=shelfback|opentime` 验收模式。
- 提示策略（自动检查更新 / 热更新安装 / 测试连接全部保留并完善）：
  - 自动检查更新：首页建好后错峰查一次（一次会话只查一次，不再依赖目录预取状态），发现新版弹一次通知「发现新版本 x → y，到「更多 → 关于本机 → 检查更新」安装」；正在看书时先攒着，回首页再提示，不糊在正文上；
  - 热更新安装：`正在更新 67%（18/27） main.lua` 逐文件进度（按时间节流 150ms，避免刷屏拖慢写盘）；完成后提示变更/跳过文件数并自动重启；
  - 测试连接：成功回报「地址 + 耗时」，失败回报「地址 + 耗时 + 原因」。
- **更新只确认一次**：确认框合并为「更新并重启」（写明立即安装 + 装完自动重启），确认后直接安装并自动重启 KOReader；只有自动重启失败才提示手动重启。
- 手动「检查更新」有回执：已是最新版本会明确提示；服务端与本地都没有包时提示「检查更新失败 + 原因」，不再静默无反应。
- 错误文案统一洗白：去掉 `client.lua:141:` 这类源码位置和整条 URL，常见网络错误映射成中文（无法连接服务器／连接超时／地址无法解析／网络不可达）。
- 更新请求加超时：列目录 10s、下载 30s，后端不可达时不会把首页同步拖死。
- **发布包格式改为 tar.gz**：`publish_update.py`（0.6.291 后已删除，改由 `tools/release.sh` 出包）默认 `--format targz`（`zip`/`tgz` 可选），产物 `xread.koplugin_v<版本>_<时间戳>.tar.gz` + `.md5` sidecar；插件端 0.6.2 起即支持该格式（libarchive 统一解包）。
- 发布上传改为 **Python 打包 + 写 ssh stdin**（不再用 `tar | ssh` shell 管道）：Windows 下经 cmd.exe 转交二进制流曾出现「远端目录空、退出码仍 0」，改为字节流直传并对返回做 `UPLOAD_OK` 断言。
- `--check` 线上列目录修正为 **GET** `getWebdavFileList`（POST 会 405，旧逻辑会误落到 filelist.json）。
- 实测（2026-11-25，真实 NAS + 模拟器）：
  - 线上发布 `xread.koplugin_v0.6.7_20261125-214505.tar.gz`（165831 字节 / 110 文件，md5 `49c6ab19…`），`--check` 通过；
  - 远端 tar.gz 端到端：模拟器降级 0.6.6 → 检查更新识别「0.6.6 → 0.6.7」→ 唯一确认框 → 下载校验解压 → 自动重启，`_meta.lua` 升到 0.6.7；
  - 解压目录 110 个文件逐个 md5 与包内一致（0 不符）；
  - 本地 tar.gz 多文件替换：`changed=2 skipped=108`，版本 0.6.6 → 0.6.7。
- 复测（2026-11-25 22:14，NAS 账号重建后重新发布并复跑，当时文案为旧版）：
  - 重新上传 `xread.koplugin_v0.6.7_20261125-214505.tar.gz`，远端 165831 字节、`md5sum` 与本地一致，`.md5` sidecar 33 字节（`\n` 结尾）、`filelist.json` 单包条目 size/md5 正确；
  - `--check` 再通过：线上挑中该包，包内版本 0.6.7 与文件名一致；
  - 远端端到端复跑：0.6.6 → 0.6.7，`changed 1 skipped 109`，留档 `xread_update/xread.koplugin_v0.6.7_20261125-214505/`，自动重启回文件管理器，无 traceback。

**v0.6.8 发布（2026-11-25）**
- 按钮点击闪现 KOReader 页面：统一改为「同一 UI tick 内完成关书/换页」——开书不再提前关首页/书架（阅读器全屏覆盖），正文「首页/书架」与首页「更新/返回」都不再留 0.15s/0.4s 延时；书架返回不再 `setDirty("all","full")`。模拟器逐帧监视：ReaderUI → xread_home / xread_full_shelf、home → shelf → home 的中间帧均无敌克管理器。
- 账号管理：改用户名/密码/地址后统一清旧 token 按新账号重登，换账号清旧书架缓存；首页昵称、阅读工具栏、地址管理、封面下载、更新检查全部跟着新账号走。
- 关闭按钮统一样式：新增 `xread/panels/ui_common.lua`，所有弹出页（更多/地址/账号/书籍设置/阅读记录/快捷面板）右上角统一为「圆形浅灰底 + 居中 ✕」并贴右上角。
- 按钮语义按后端核实并修正：
  - 首页「更新」= 从后端重新拉书架写本地缓存并重建首页（此前误先关首页导致闪现）；
  - 首页「同步」= 把插件本地进度中比后端新的条目批量推到后端，再拉回最新书架；
  - 正文「缓存」= 后端 `cacheBookSSE`（`count=0`，整本缓存到服务器），长按换书；本地后续章节预取仍由开书后台任务负责；
  - 正文「删除」= 直接删除当前这本书（后端书架 + 本地章节/目录缓存），不再让用户从书单里重新选。
- 新增 `xread/panels/ui_common.lua`，发布包 111 文件。
- 实测（2026-11-26，真实 NAS + 模拟器）：
  - 线上发布 `xread.koplugin_v0.6.8_20261126-002251.tar.gz`（167977 字节 / 111 文件，md5 `6e8f6efc31bc0a89abf68cb2cb7a6604`），远端 md5/sidecar/filelist 一致，`--check` 通过；
  - 远端端到端：模拟器降级 0.6.6 → 检查更新 → 唯一确认框「更新并重启」→ 装完自动重启，`_meta.lua` 0.6.8，`changed 1 skipped 110`；
  - 逐帧窗口监视：正文 → 首页为 `ReaderUI → xread_home`，正文 → 书架为 `ReaderUI → xread_full_shelf`，书架返回为 `home → shelf → home`，中间没有 KOReader 文件管理器帧。

**v0.6.9 发布（2026-11-26）**
- 更多面板移除「缓存管理」：菜单项、`showCacheManage`/`showCacheLevels`、autotest `more_cache` 分支全部清除；面板现为 5 项（我的书架 / 地址管理 / 账号管理 / 翻页管理 / 关于本机）。正文「缓存」按钮与后台整本缓存不受影响。
- 升级提示简化：
  - 自动发现新版（首页通知）：统一为「发现可用新版本，请检查更新」；
  - 手动检查更新无新版：「当前 &lt;版本&gt; 已是最新版本」；有新版确认框改为「新版本 &lt;版本&gt; 已就绪，请尽快更新」；
  - 安装完成提示去掉「更新包已留存」一句，只显示变更/跳过文件数与「正在重启 KOReader…」（留存目录仍保留，见第四节）。
- 实测：更多面板截图确认无缓存管理；手动检查更新回执截图为「当前 0.6.8 已是最新版本」。

**v0.6.10 发布（2026-11-26）**
- 最近阅读卡片按轻阅读样式重排封面右侧信息：作者 · 书源 / 阅读至 N% · 上次阅读时间 / 来源 · 共 N 章 / 上次读到第 X 章 / 简介（多行），文字统一高对比色；
- 卡片右上角「历史 ›」改为刷新图标 ↻：只刷新这一张 hero 卡（`MiuiHome.update_hero`），不重建整页、不打断 30s 心跳与封面重试循环；拉书架强制 `getBookshelf(true)` 并写回缓存；局部刷新失败才退回整页重建。与现有「更新」按钮（整页重建）职责分离，不冲突；
- 正文工具栏新增「下载」按钮（目录 / 缓存 / 下载 / 删除 / 书架）：把整本书导出为 EPUB 到 KOReader/Kindle 本地文档目录（Kindle 上是 `/mnt/us/documents`，其它平台用 `Device.home_dir`/`getDefaultDir`，兜底数据目录）。后端无整本下载接口，按目录逐章 `getBookContent`，优先命中本地章节缓存；带进度提示，完成后回报路径/章数/大小；
- 新增 `xread/book_export.lua`（EPUB 打包：mimetype/container.xml/content.opf/toc.ncx/content.html），发布包 112 文件。
- 实测：首页截图确认分行排版与刷新图标；点击刷新后首页正常无报错；正文工具栏「下载」确认框文案正确；导出单测生成 1922 字节 EPUB，zip 结构完整（mimetype/opf/ncx 齐全）。

**v0.6.295 发布（2026-12-13）**
- 基线：远端 0.6.294（品牌清理：`miuread` 图标/文案全部改回 `xread`，去微信读书痕迹）。
- 目录灰底修复三处（对应「章节缓存样式连续翻页不连贯」）：
  - `xread/session/bg_cache.lua`：后台预取 worker 的 `put` 补 `ch.url`，分片首行带上 `--xread:ch=<hash>` 身份头。原来无头分片被 `chapter_cache:has()` 按「未知身份」放行，目录重排/换源后同序号旧片仍判「已缓存」，灰块散落；
  - `xread/catalog_view.lua`：缓存轮询一次签名变化后继续自调度（原来直接停摆），外部清缓存 / 身份翻转 / 切书重进后灰底能自动回落；
  - `xread/catalog_view.lua`：`ChapterRow:colors()` 拆四态——在读 `0x66`（反白）/ 正在下 `0x99` / 已缓存 `0xBB` / 普通白。
- 出包：`xread.koplugin_v0.6.295_*` tar.gz 566758 B / zip 682922 B（222 文件，REPRODUCIBLE，无 `dev/`）。**未上传 NAS**，构建树后来重建，包已不保留。

**v0.6.296 发布（2026-12-13）**
- 首页/满屏书架左下角 ‹ › 分页箭头下的浅灰方块：`xread/miui/states.lua` 的 `disabled` 分支原来无条件 `bg_role = bg_role or "surface_alt"`，ghost 按钮（`Prims.button(kind="ghost")`，本来就无底色）禁用时被硬塞一块灰底。改为 `if kind ~= "ghost" then ... end`，一处修改同时作用于首页与满屏书架。
- 首页「本地阅读」卡点击去向：整卡原来都跳本地书架，且两层 `TapBox` 叠放只有最后一层收 tap。改成单一输入宿主、按 y 分流——卡头标题带（`pad + title_h`）进本地书架，数据区进阅读记录（`on_stats_page`）；`xread/home/layout.lua` 两处 + `xread/miui/home_view.lua` 局部刷新路径同口径，`xread/home_screen.lua` 新增 `on_stats_page = showReadingStats`。
- 实测：首页灰块消失（同位置像素 244 → 255）；点 y=300 进本地书架、点 y=400 进阅读记录。
- 出包：tar.gz 567175 B（md5 `71c38c51…`）/ zip 683355 B（md5 `19bf6228…`），222 文件。**未上传 NAS**。

**v0.6.297 发布（2026-12-14）**
- **章号口径统一**（真机《姻缘宝典》读到第 194 话，目录左栏写「已读 196/458」）：
  - 新增 `xread/core/chapter_no.lua`：标题里的「第N话/第N章」优先、中文数字归一化，取不到才回退列表下标；总数取最后一条的编号；
  - 目录左栏「已读 N/M」→ `chapterPos`（N=标题编号，M=453 而不是含 5 条通知的 458）；目录页头「共 N 话」→ `totalNo`；目录行标题显式归一化（「第四百二十章」→「第420章」）；
  - 首页 hero「已读 · 第 N 话」「共 N 话」同口径（只读 `meta_cache` 内存快照，不触发读盘）；
  - 五处显示面（hero 卡 / 页尾页码 / 菜单栏中格 / 目录左栏 / 目录行在建）现在是同一个数。
  - 真机数据实测：`pos196 → 194`、`pos458 → 453`；模拟器打开目录截图与菜单栏「第 196 / 453 话」一致。
- 缓存三个尾巴：
  - `chapter_cache:has`：带 url 调用时**无头分片一律判未命中**（原来「未知身份放行」，还连带 `countCachedAhead` 把旧片算作已缓存，自己挡住自己的覆盖路径）；
  - `catalog_view:_cacheSignature`：循环改用 `bookIndex(i)`，倒序目录时签名不再盯开头几章、屏幕显示末尾几章；
  - 灰度注释改成真实差值（0x66→0x99 差 0x33、0x99→0xBB 差 0x22、0xBB→白差 0x44），**配色未动**（换 0x88 才真正等距，待定）。
- 用例：新增 `162_catalog_cache_identity`、`163_catalog_desc_signature`、`164_pager_ghost_paper`、`165_chapter_number`；`161_catalog_read_count` 从断言 `dur+1` 改成断言 `chapterPos`。回归 09/04/06/07/05/03/02/08/10/144/159/161/162/163/164/165 全 PASS。
- 出包：`xread.koplugin_v0.6.297_20261214-0107.tar.gz` 568871 B（md5 `21f06803ee621a57e3b9247cba568eda`）/ `.zip` 685292 B（md5 `d60ef15ee94ca7b2316bff639c916206`），223 文件，两次构建 md5 一致，无 `dev/`。
- **已上传 NAS `plugin/`**：两个包 + 两个 `.md5` + `filelist.json`；远端 `md5sum` 与本地一致，`getWebdavFileList` 可列出，插件「检查更新」会挑中 297。

**v0.6.298 / 0.6.299 / 0.6.300 发布（2026-12-14，已出包，NAS 未上传）**
- v0.6.298：目录一屏 12 行的漫画判定改为视图构建期算一次（`state()` 不再逐行 `lfs.attributes`）；预取子进程写分片前摘掉 `onPut`（fork 会继承目录视图，原来在子进程里白跑签名+刷色）；目录刷新加 `XREAD_PERF=1` 采样（`catalog_refresh rows/changed/rebuild_ms/region`）；`doc/README.md` 新增「已知限制」（>800 章按体积判断、预取灰底最多延迟一拍）。
- v0.6.299：新增 `xread/core/cache_states.lua`，建行 / 签名 / 局部刷色共用一份「本页缓存状态快照」（原来同一页同一瞬间算两遍 12 次 `state()`）；`163` 契约随快照下沉更新。实测 12 行整树重建 0.9 ms，故「只换色不重建」按数据放弃，未做。
- v0.6.300：新增 `xread/core/cache_tick.lua`，轮询从「2s×80 拍」改成按秒计：活跃期 2s，静止 20s 后 4s，累计静止 160s 自停（窗口不变，拍数 80→45）。
- 产物：298 tar.gz 570626 B md5 `2475edd8…` / zip 686405 B `2b4a4d86…`（223 文件）；299 571541 B `b371d92b…` / 687834 B `1fda3063…`（224 文件）；300 572503 B `5054cab4…` / 688987 B `3895027f…`（225 文件，源码 228 文件 / 144 Lua）。均 REPRODUCIBLE。
- 新增用例 `166_catalog_state_probe`、`167_cache_states_snapshot`、`168_cache_tick_backoff`；按用户要求本轮不做全量回归，仅跑 09/04/06/159/161/162/163/164/166/167/168/10 全部 PASS。

**v0.7.0 结构改造（2026-12-14，不排功能，只还技术债）**
- **59 模块归位**：`xread/` 根下原来散着 59 个 `.lua`，现在按层进目录，根下只剩 `menus.lua`（菜单层合装入口）。新增层：`net/`（client / api / backend / backend_probe / async_http / http_client）、`cache/`（chapter_cache / comic_cache / cover_cache / cover_pipeline / meta_cache）、`book/`（书架、目录、书详情、导出、统计）、`reader/`（页脚、夜间、工具栏、漫画排版/加载牌、引擎进度）、`feature/`（9 个 `feature_*`）。`58` 个模块迁进层目录（根下只剩 `menus.lua`），新增 `cache/` `book/` `reader/` `feature/` 四个层；`require`、测试里的硬编码路径（181 处）、`tools/lint_xread.py` 的规则路径一并改写；跨层依赖环仍为 **0**，依赖边 586 → 594（+8 全部来自下面的 `trace` 拆分与 `isComic` 注入，棘轮在用例 92 里同步登记）。
- **miui → uikit**：视觉层目录改名（`require("xread.miui.xxx")` → `require("xread.uikit.xxx")`，149 处引用），名字回到插件自己的命名域，不再和手机 ROM 撞名。
- **SHARED 66 → 59**：把 7 个纯诊断字段（`open_trace*` / `trace_seq` / `_diag_page_key` / `_diag_title_key`）搬进新模块 `xread/core/trace.lua`。它们不参与任何阅读判定，却一直占着状态契约（R8 登记表），谁也不敢删；换书时由 `clear_session` 一并 `trace.reset()`，行为和原来一致。`shared.lua` 现在只登记「决定阅读行为」的 59 个会话/UI 状态。
- **漫画判定三处收敛**：原来四种写法并存——`isComicBook(book) and true or false`（出错就抛）、`guard(function() ... end)`（吞错不留痕）、`isComicBook and isComicBook(book) or false`（依赖没注入就静默 false）。现在统一走 `LocalUtil.isComic(book)`：只回 `true/false`，异常按「不是漫画」处理但留 E 号可回查。顺带修掉一个真 bug——`book_settings_panel` 里的 `isComicBook` 是个**未定义的全局**（生产环境恒为 nil），所以「按小说打开（清除漫画标记）」这一行对真漫画书从来没出现过。
- **并入远端 0.6.301 / 0.6.302**：昵称支持超长折行（设置处限 10 汉字 / 20 字符，输入非法不关窗）、首页品牌标记的 X 换成后端官方 logo（`resources/icons/xread/brand-x.png`，与「阅读」二字同高同基线）。远端 4 个提交在一棵旧目录树上改，这里按新分层重新落点：`menus/settings.lua`、`menus/account.lua`、`ui/form_panel.lua`、`uikit/util.lua`、`uikit/reader_toolbar.lua`、`home/layout.lua`、`uikit/icon_registry.lua` 七处 + 新图标；其中 `form_panel` 的裸 `pcall(require, "xread.message_box")` 改成静态 require（否则 lint R3 记新增 pcall，且 `MessageBox` 拿不到会静默不提示）。依赖边 594 → **598**（+4 已注明来源）。
- 出包：`xread.koplugin_v0.7.0_20261214-1114.tar.gz` 575022 B（md5 `568507fe2f9c1e3dee1d527cb0fc2e47`）/ `.zip` 694733 B（md5 `5f7267f3239bbda26bebe82eb71c357a`），**227 文件（其中 Lua 142，`dev/` 不进包）**，两次构建 md5 一致，REPRODUCIBLE。
- **已上传 NAS `plugin/`**：两个包 + 两个 `.md5` + 重建的 `filelist.json`；远端 `md5sum` 与本地一致，服务端按约定清到最近 3 个版本（0.7.0 / 0.6.302 / 0.6.301，297/294/292/291 已删）。
- **全量回归：163 例全 PASS，0 FAIL**（2026-12-14 11:18 起跑，42 分 19 秒，报告 `tests/reports/20261214-111849/`）。含新增/改写的 45/48/49/91/93/166/167/168、新增的 `159_301_nickname` / `160_302_brand_logo` 与内存水位线 26。
- 回归期间揪出并修掉两个改名副作用（都是真 bug，不是用例问题）：① `icon_registry` 算图标根还在剥 `xread/miui/`，改名后图标读不到 → 字形回退 `face=nil` → `TextWidget:paintTo` 崩，首页整屏白；② `updater` 推插件根只剥一层 `xread/`，模块搬进 `xread/core/` 后读不到 `_meta.lua`，本地版本恒 nil，「检查更新」永远说已是最新。
- 另有 14 处用例断言在 0.7.0 下过时（写死 `isComicBook`、`xread/<模块>.lua` 旧路径、`0.6.2[345]x` 版本正则、cache_fn 调用点数），已一并改为按层定位 / 数值比较，不改产品代码。

**v0.7.1 热修（2026-12-14，简繁转换在 0.7.0 里静默失效）**
- 现象：切「简体/繁体」后正文不变，既不报错也不提示。根因是 0.7.0 把 `zh_convert.lua` 搬进 `xread/core/`，而 `core/local_util.lua` 里那行懒加载还写着 `Err.safe(..., require, "xread/zh_convert")`；require 失败被 `Err.safe` 吞掉，`ZhText` 直接返回原文。
- 为什么回归没抓到：① 全量 163 例里没有一条覆盖简繁；② lint 的 `slash_require` 规则只认直接 `require("…")`，这里是当参数传进去的，规则看不见；③ 失败是静默的，没有任何日志级别能看出来。
- 修法：路径改成 `xread.core.zh_convert`（与全仓点号风格一致）。
- 新增用例 `169_require_paths`（~5s，不启模拟器）：把所有 `require, "xread.*"` 字面量映射成文件逐个校验，再用 KOReader 自带 luajit **按源码里写的那个名字**真加载 `zh_convert`，断言 `汉字 ↔ 漢字` 双向转换。已做反向验证——把路径改回错值，用例同时报「悬空 require」与 `LOAD_FAIL`，不会沉默。
- 出包：`xread.koplugin_v0.7.1_20261214-1229.tar.gz` 575016 B（md5 `a0c23ae3ae2eb8c4d413da9a963cea99`）/ `.zip` 694879 B（md5 `3474c23862ab927a1346e8a479cfff2b`），227 文件，REPRODUCIBLE。
- **已上传 NAS**：远端 md5 一致；`webdav_e2e.sh 0.5.6` PASS（挑中 0.7.1 → 下载 227 文件 → 本地升到 0.7.1）。服务端清到 0.7.1 / 0.7.0 / 0.6.302。

**v0.7.2 / v0.7.3 结构收口（2026-12-14，两批纯搬代码，不排功能）**

批次 1（0.7.2）：拆开 `feature_book_cache`
- 事实核对：1,458 行、110 个 `function`、顶层只暴露一个 `M.setup`；0.6.263 其实已先按链路拆成 `install_remove/download/cache/comic` 四块，只是都还挤在同一个文件里。所以这次是**把四块搬成独立模块**，不是重新切分逻辑。
- 落地：`feature/cache/{remove 126, download 248, cache_ops 231, comic_open 692, pack 219, guard 8}.lua`；`feature_book_cache.lua` 剩 30 行装配（`Pack.init(env)` + 四个 `setup`）。方法仍挂在同一个 `XRead` 上，调用点、日志、错误号全部不变。
- 装配块按仓库约定改名 `M.setup(env)`（用例 91 明确禁止模块再定义 `M.install`）。
- **行数没有下降**：36,335 → 36,434（+99 全是新文件头部的 require）。买到的是「改缓存不用在 1,400 行里定位」，最大文件 1458 → 692 行。

批次 2（0.7.3）：延时任务与异常守卫各收口到一处
- 47 处裸 `UIManager:scheduleIn` 收口到 `core/timer`：新增 `Timer.fire(prefix, delay, fn)`，key 自动唯一——同前缀的多拍**互不撤销**（`landing` 的 0.25/0.6/1.0/1.5/2.0 五个累进探测点就是靠这个才安全），并可按前缀批量撤（关页 `Timer.cancel_prefix`）。
- 兜底只写在一个出口：`Timer` 的 task 统一走 `Err.safe`。此前每个调用点都得自己记得包 guard（`ui/feedback` 里那段注释讲的就是这个坑），漏一处就是「点一下弹错误框并拆掉阅读器」。调用点已经包过 guard 的不会重复记日志（`Err.safe` 见到内层 E 号原样透传）。
- 保留原样的 4 处（本身就是调度器，撤不掉）：`core/timer`（实现本体）、`core/poll`（轮询骨架）、`core/perf`（看门狗自调度）、`core/activity_status`（自带 `clear_timer` 句柄 + `unschedule`）。`reader_page` 的翻页工具栏防抖原来自己持句柄 `unschedule`，改成 `Timer.after(Timer.key_for(self,"page_chrome"))` + `Timer.cancel`，否则直换 `fire` 会撤不到旧拍。
- 20 处 `local function guard(fn, ...) return Err.safe(m, op, nil, fn, ...) end` 统一成 `local guard = Err.scope(m, op).safe`：`Err.scope` 新增**显式 op** 与 `.text` 变体，日志里的 mod/op 与 E 号前缀一字不变（用户报过的号还能 grep 到）。
- lint：`schedule_in` 基线从 21 个文件 53 处压到 4 个骨架文件 6 处；新增 **R10**（禁止手写 guard 样板，must be 0）。两条都做了反向验证——放一个探针文件进去，lint 立刻报红，删掉即恢复 OK。
- 依赖边 623 → 640（+17 就是 17 个文件各多一行 `require("xread.core.timer")`，无新增环，双向依赖仍为 0）。

测试侧欠账（批次 1 留下的，这次一并补）
- 0.7.2 拆分后仍有 **9 条用例按「一个文件」读 `feature_book_cache.lua`** 并断言内容（预取上限、页脚补画、加载牌入口、`Poll.every` 落点、guard 定义、下载进度兜底），读到的已是 30 行空壳——用例红、产品没坏，属于断言绑死了文件位置。
- 处理：新增 `tests/lib/plugin_text.py` 的 `cache_domain(root)`，把装配入口与 `cache/*.lua` 合并成一份文本；`103/104/135/144/84/92_comic_open` 改用它，`71` 直接指向 `cache/download.lua`，`93` 的两处 `Poll.every` 落点改到 `cache/comic_open.lua`，`123` 的 guard 断言改为认 `Err.scope` 形式。
- 教训：**结构搬家必须跑全量（至少全跑结构类用例）**。断言绑死文件位置与产品缺陷长得很像，只看定向结果分不出来。
- 出包：`xread.koplugin_v0.7.3_20261214-1258.tar.gz` 578199 B（md5 `18fdd31fa30d8908db4010a1e9bb518e`）/ `.zip` 702935 B（md5 `7ecbf943e5cf6f20a0345476f22426c9`），233 文件（其中 Lua 148），REPRODUCIBLE。

**v0.7.4 顶栏昵称不再折行、首页与正文对齐（2026-12-14，用户报的显示缺陷）**
- 现象：两页最上面一行昵称的折行行为不一致；正文里三个汉字的昵称也被折成两行；两行整体位置对不齐（要求「样式完全一致，包括位置」）。
- 根因两条：① 正文 toolbar 的昵称条目带 `multiline=true`，`fit_two_lines` 会把 3 个汉字拆成两行，首页一直是单行；② 两页顶栏是**两套独立实现**（`home/layout.lua:_build_header` 与 `uikit/reader_toolbar.lua:_top_status_row`），算法同构但常量各写一套——正文图标 `dp(29,25,38)`、内边距 `dp(6,5,9)`、字号 `toolbar.action` 10.5，首页是 `dp(20,18,28)`/`dp(3,2,5)`/`tip.label` 10.8。于是正文首格比首页品牌格窄 22px，整行右移，行高矮 2px、顶边少 9dp；正文 Wi-Fi 还多一段「Wi-Fi」灰字。
- 修法：昵称统一单行，两页共用 `U.NICKNAME_HEADER_FACE="tip.label"`、`U.NICKNAME_HEADER_RATIO=.32`、`U.nickname_cell_width(natural, area)`；正文状态行度量全换首页同款；首格「首页」按首页品牌格实测占比（`U.HEADER_LEAD_RATIO=122/575`）撑宽、内容贴左；Wi-Fi 改纯图标；行高与上内边距改用首页公式。
- 实测（1072×1448 截图逐列量墨迹）：昵称纵向 `y[52,75]` 两页完全相同；横向起点首页 223 / 正文 222；Wi-Fi 图标 420 / 419。
- 出包：`xread.koplugin_v0.7.4_20261214-1353.tar.gz` 579848 B / `.zip` 704655 B，233 文件（Lua 148），REPRODUCIBLE。**未上传**（线上由 0.7.1 直接跳到 0.7.5）。
- 遗留：常量已共用，但两页的布局逻辑仍是两份（`_build_header` 与 `_top_status_row`），下次只改一边仍会分叉。

**v0.7.5 缓存统计收口（2026-12-14，纯去重）**
- `data/json_cache` 新增 `flat_stats(dir, pattern)`：单层目录（封面 PNG、漫画包）的 `{bytes, files}`。此前 `cover_cache:stats`（15 行）与 `comic_cache.stats`（13 行）各自手写一遍 `lfs.dir` + `lfs.attributes`。
- 两处改为委托：`cover` → `JC.flat_stats(self.dir, "%.png$")`，`comic` → `JC.flat_stats(dir, "%.cbz$")`；与 `stats(root, pattern)` 的分工写进注释（后者统计「每本书一个子目录」的分片缓存，前者统计目录自身的文件）。
- 行数：`cover_cache` 484→472、`comic_cache` 323→314、`json_cache` 235→256，净 0；四套缓存合计 **1520**（用例 48 上限 1550，baseline 1666）。
- 验证：`09_syntax`、`10_package_consistency`、`48_cache_base_guard`、`91`、`92`（依赖边仍 640）、`169_require_paths` 全 PASS；运行时 `36_cache_usage`（屏上占用 == 重新扫盘、清除后数字会动）PASS，`162`/`167`/`07_stats` PASS；lint 全 baseline（`schedule_in` 6、`guard_boilerplate` 0）。
- 出包：`xread.koplugin_v0.7.5_20261214-1446.tar.gz` 580058 B（md5 `08d8a55f9594811cf3a1f9bd4eb0fe89`）/ `.zip` 704919 B（md5 `a1333c079427195caeee4d25df18ea5f`），233 文件，REPRODUCIBLE。**已上传 NAS**，`webdav_e2e.sh 0.5.6` PASS。

**v0.7.6 顶栏布局共用化（2026-12-14，还 0.7.4 的技术债）**
- 0.7.4 只把常量抽到 `util`/`U.*`，`_build_header`（首页）与 `_top_status_row`（正文）仍是两份同构布局，改一边就会让两页再次分叉。这版把「规格 + 排布算法」真正合成一份。
- 新增 `xread/uikit/header_spec.lua`：图标/间距/内边距/触控格度量、行高与上内边距公式、文字像素测量、品牌格几何全部集中；首页与正文都引用同一份，`Skin.dp`/`UiScale.dp` 差异收敛到规格层。
- `xread/uikit/home_header_layout.lua:arrange` 扩展 `no_drop`/`shrink`/`last_fills` 选项，正文排布也走这份「自然宽度 + 均分空白」算法，不再自己写一套按 weight 分格 + 缩窄的代码。
- 两页只保留各自的条目描述（首页「阅读X/昵称/Wi-Fi/同步/时间/电量」、正文「首页/昵称/Wi-Fi/同步/时间/电量/⋯」），度量与摆放完全共用。
- 依赖边棘轮 640→647（+7：`home/layout` 与 `reader_toolbar` 各多一条 `header_spec`、`reader_toolbar` 多一条 `home_header_layout`、`header_spec` 自身三条、`home_header_layout` 一条），无新环、双向依赖仍 0。
- 验证：截图逐列量墨迹，两页昵称仍单行、`y[52,75]` 同列，位置与 0.7.4 一致；结构/UI 用例 `09`/`10`/`159`/`92`/`91`/`48` 全 PASS，运行时 `01`/`02`/`03`/`06`/`123`/`36` 全 PASS，lint 全 baseline。
- 出包：`xread.koplugin_v0.7.6_20261214-1512.tar.gz` 581420 B（md5 `51cd98eb79853fe34774645d4a49436c`）/ `.zip` 706884 B（md5 `532022864cb05c97ab1545be441ff894`），234 文件（其中 Lua 149，新增 `header_spec.lua`），REPRODUCIBLE。**已上传 NAS**，`webdav_e2e.sh 0.5.6` PASS（234 文件、changed=1/skipped=233）。

**v0.7.7 用户报的四个问题（2026-12-14，两份真机日志定位）**
- ① 测试管理页点「测试」直接崩：`xread/menus/test.lua:136` 用了全局 `display_address`（nil），`feature_menus` 的依赖里明明注入了 `env.display_address`，test.lua 却漏取。改为从 env 取局部变量；52 用例补静态断言。
- ② 书架有封面、目录页「无封面」（《晋时归》必现，部分书正常）：目录页 `host/catalog.lua` 只用精确尺寸 `pathFor` + 手扫 12 种 `Layout.shelf(n)`，书架/hero 用的尺寸不在其中就落空。`bestPathFor` 本就是为这场景设计的（精确尺寸落空 → `anyPathFor` 按指纹前缀找任意已缓存尺寸）。目录页改用 `bestPathFor`，删掉手扫 12 尺寸。
- ③④ 漫画闪现文件管理器 + 目录缓存态灰白乱跳，是**同一个根因**：后台预取每落一话就 `trimComicCache(book, target)`，`around` 取的是「刚预取落盘的话」而非「正在阅读的话」。0.7.6 日志铁证：第 9 话 `fast_path bytes=5639591` 后紧接 `comic_trim around=6 freed=5639591`——**正在 switch 打开的第 9 话包被删**；于是 `doc_mismatch doc=nil` → switch 假成功 → 6.5s 超时 → 退回 `showReader` 露出底衬文件管理器（用户截图），目录里第 9 话缓存态也从 cached 掉回 nil（灰白不连贯）。修法：`ComicCache.trimBook` 增加 `extra_protect` 话号数组并全程 pin（数量回收 + 超额度回收两处都跳过），`trimComicCache` 把 `SHARED.index`（当前阅读话）传进去，`trimGlobal` 的 protect 也优先保当前阅读话。
- 另修 139 用例过时判据：加载牌自身顶部 y=0..39 是装饰黑带，原用例取 0~6% 整行把黑带算成「首页残留」（top_dark=0.409 必红）。采样带改到牌内纯白区 6~12%（横向 6%~94% 跳过边框），`png_dark_ratio.py` 支持可选横向百分比参数。
- 验证：09/10/48/52/101/162/167 + 30/42/103/120/126/139/06/03 全 PASS；lint 全 baseline（`bare_global=0`）；四套缓存合计 1528（用例 48 上限 1550）。
- 出包：`xread.koplugin_v0.7.7_20261214-1608.tar.gz` 582401 B（md5 `1ab222f8a7fc07551f49b09172eaa00c`）/ `.zip` 707896 B（md5 `323d600e586bd5a881a1d711e8cc2b20`），234 文件（Lua 149），REPRODUCIBLE。**已上传 NAS**，`webdav_e2e.sh 0.5.6` PASS。

**v0.7.8 → v0.7.12 漫画缓存重构与真机反馈收口（2026-12-14，一次性上线）**
- 五个版本攒在同一次发布：0.7.8 起按用户定的策略重写淘汰（保护窗口 = 当前话-1 / 当前话 / 后 `comic_chapters` 话无条件保留；窗口外散落包按 LRU/mtime + `comic_keep_issues` + `comic_cache_mb` 淘汰）；0.7.9 修 `trimBook` 容量总量口径（散落包未计入 total，额度形同虚设）、切话按锚点重排队列、around 只在窗口内 pin。
- 0.7.10 补跳章裁剪（锚点固定 `start_index`，两批入队完成后统一裁一次，避开 `from_index` 双锚点互删与 `SHARED.index` 未更新的时序坑）+ 方案 B 全局多书窗口保护（新增 `core/comic_read_index.lua` 本地话号文件、磁盘包名反推兜底、话号格式归一化）。
- 0.7.11 修真机「点封面没进书但 hero 卡片已更新」：`feature_home.lua` 两处首页静默重建加阅读态守卫，防止重建后 show 到顶层盖住阅读器。0.7.12 修「读第 354 话 1 时第 353 话 1 先灰、第 353 话 2 后灰」：往前预取由 2 话收成 1 话（方案 A），与保护窗口 `reading-1` 对齐，`start_index-2` 不再作为窗口外散落包落盘。三方案取舍与场景覆盖见 `doc/漫画缓存改造方案.md` 第九节。
- 用例：24/48/58/135/170 契约更新，新增 171（多书保护）/172（话号文件），CASE_INDEX 补登记。合并远端 `cd44945`（78/160 用例调整）后 78 因生产 Lua 实测 37344 超上限 37150 报 FAIL；按项目惯例用 `git diff --numstat` 逐文件核对净增 270 行（comic_open +173、新增 comic_read_index +62、comic_cache +21、feature_home +10、prefetch +1、close +3），确认全是新增功能后重定上限 37420 并写明来源，未裸放宽阈值。
- 验证：lint 全 baseline（long_functions=0、依赖边 649、XRead 方法数 201）；合并后 11 条静态用例（含 78/160）全 PASS，`--quick` 09/10 PASS，运行时 42/43/105 PASS，包一致性在 rsync 部署目录后 PASS。
- 提交：`a886813`（0.7.8~0.7.12 改动）+ `78b2b64`（78 棘轮重定），rebase 到远端 `cd44945` 后推 main（`cd44945..78b2b64`）。
- 出包：`xread.koplugin_v0.7.12_20261214-2145.tar.gz` 587562 B（md5 `b270c27d10b14b75552ec1e23da54a32`）/ `.zip` 713773 B（md5 `9074b2d34979736733f17015396eb078`），**235 文件**（新增 `core/comic_read_index.lua`），REPRODUCIBLE。四件套 + `filelist.json` 已上传，远端 md5 一致；NAS 侧 python3 重算 filelist 指向 0.7.12 tar.gz，`webdav_e2e.sh 0.5.6` **PASS**（挑中 0.7.12、235 文件、changed=1/skipped=234、md5 四处一致、部署还原）。

**v0.7.13 开书进度 / 后端地址 / 点击穿透 / 错误日志（2026-12-14，P0+P1）**
- 起因：`xread-diag-20261214-225153.zip`。① 点封面加载牌写「第354话1」，实际打开「第32话 蝴蝶」；② 换地址后全部接口失败；③ 卡顿后「点更多却进书」；④ 一份日志被错误栈刷掉几百行。
- P0 开书进度：`sync_open` 从「`cloud ~= start` 就覆盖」改成「只有 `cloud > start` 才接管」，并把 `openBook` 扩成 `openBook(book, opts)`（`opts.index` 显式目标章最高优先、且此时不拉云端）。真机那条是云端停在旧设备留下的 32，本地已读到 592 —— 回退重读/旧设备残留不能再把位置往回拉。
- P1 地址：`net/client.lua` 的 `_request` 前统一 `clean_url`（`#/` 折成 `/`、去残余 `#`、scheme 后重复斜杠压一个，**保留 query**，`accessToken` 就在 query 上）；`menus/server.lua` 新增 `split_address`，可拆整条粘贴的链接（`http://192.168.31.65:7777/#/`）、拦 `127.0.0.0`、保留 https 与链接自带端口，保存前校验主机名/端口并给出正确写法；`backendAddress`/`display_address` 做最小归一化；诊断上传兜底地址改 `192.168.31.65`。
- P1 输入：`uikit/ui_primitives.lua` 的 `TapBox` 加跨控件去重（0.15s 内、坐标不同的第二个点击直接吞掉并留 `tap_cross blocked`），治「卡顿后积压点击一次打中两个控件」；只吞一下，下一次点击照常。
- P1 日志：`Err.file_sink` 与 `logger.warn` 同写 `xread_debug.log` 造成的每条错误双写去重（`log_tap.last_write` 比对）；去重从单槽 `last_sig` 改为 `sig → {at,n}` 小表（A/B/A 交替不再互相顶掉）；网络类失败（网络错误/HTTP 失败/超时/连接被拒）只留一行现场、不打栈。
- 用例：新增 `173_open_sync_addr_tap`（luajit 真跑 `Err.report` + 静态契约），CASE_INDEX 登记。
- 验证：lint 全 baseline；静态 11 条（09/10/24/48/58/78/135/160/170/171/172）+ `--quick` 2 条；运行时 `02/06/08/18/42/43/105` 全 PASS（18 点「更多」→ 点行，确认护栏不误吞）；`webdav_e2e.sh 0.5.6` PASS。
- 提交：`5b32cde`，已推 main。
- 出包：`xread.koplugin_v0.7.13_20261214-2344.tar.gz` 591777 B（md5 `1c072634d2babcd758fb1e4df36f7ebe`）/ `.zip` 718204 B（md5 `2e75e3dd5126e7f47857d387ec53c305`），235 文件，REPRODUCIBLE；已上传 192.168.31.51 与 192.168.31.65 两台的 `plugin/`。

**v0.7.14 连接状态及时更新 / 加载牌文案随云端接管（2026-12-15）**
- 起因：`xread-diag-20261215-000939.zip` + 截图。① 后端已恢复，首页顶栏仍挂「已断开」，只有进书才变「已连接」；② 漫画首开加载牌写本地旧话名，云端更靠后接管后话名与实际不符。
- 状态收口：`net/backend.lua:pushConnStatus(ready)` 成为唯一写入口（同时写 `_health_ok`，首页重建不再从旧值画）；新增 `refreshConnStatus(reason, on_done)`（先亮「连接中」→ 2.5s 探活 → 写结论，`_conn_seq` 丢弃过期回调、`_conn_pending` 防重复探）与 `flushConnStatus(reason)`（关页补推，顶栏未确认连通且无在飞探活时真探一次）。
- 触发点：地址页/账号页/设置页 `on_after_close` 各补一次；地址保存统一走 `refreshConnStatus("server_save", cb)`；登录成功 `pushConnStatus(true)`、失败只 `refreshConnStatus("login_fail")`（密码错 ≠ 断网）；`testConnection` 端口通但服务不健康 `pushConnStatus(false)`；`activity_status.lua` 新增 `setConnecting`（联通标志回未知，不再被旧 `false` 压住）。
- 心跳：`rounds % 4 == 1 or _health_ok ~= true`，未确认连通就每轮探，断线期 25s 一拍（原来固定 4 分钟）。
- 牌名：`reader/comic_plate.lua:set_title` 只换文字并重算高度；`open_book` 用 `plate_shown` 记牌来源，云端接管后立刻改名并打 `comic_plate retitle`。
- 装配坑：`ActivityStatus` 必须注入 `mount_core`（`backend` 是 CORE_SPECS），误放 `mount_features` 会 `missing dep` 导致插件整个不加载（模拟器停在 FileManager，24 用例才以「超时」暴露）。
- 用例：新增 `174_conn_status_plate`（状态通道 luajit 单测 + 注入位置在内的静态契约），CASE_INDEX 登记；58 方法数棘轮按 204、78 行数棘轮按 0.7.14 实测重定并写明来源。
- 验证：lint 全 baseline；静态 13 条、运行时 `02/06/08/18/42/43/105` 全 PASS；`webdav_e2e.sh 0.5.6` PASS（0.5.6 → 0.7.14）。
- 提交：`967de8f`，已推 main。
- 出包：`xread.koplugin_v0.7.14_20261215-0051.tar.gz` 594952 B（md5 `dd1d9c0ec508ce6cdd2ff847c59e49a1`）/ `.zip` 721562 B（md5 `c1370f07dbfcf2a8a768ecc1681f6a6c`），235 文件，REPRODUCIBLE；已上传 192.168.31.65（`PUT /reader3/webdav/plugin/`）与 192.168.31.51（scp，KEEP=3 删 0.7.7）。

**v0.7.15 小说/漫画缓存策略融合 + 回收节流（2026-12-15）**
- 起因：`0.7.14` 之后用户要求「小说和漫画的缓存融合也一起做了」。前十节已确认两者不该合并存储层，但**决策层确实被写成了四份**（`chapter_cache:trimBook`、`comic_cache.trimBook`、`comic_cache.trimGlobal`、`json_cache.gc_lru`），0.7.9 的「total 只算窗口话、额度形同虚设」正是四份实现漂移的产物。
- 融合方式：`data/json_cache.lua` 新增 `limit_bytes(mb, fallback)`、`window(kind, center, opts)`、`plan_evict(list, opts)`、`throttle(state, key, now, force, gap)` 四个纯函数。`window` 一处理对称（章节 ±window）与不对称（漫画 -1..+ahead）；`plan_evict` 一处决定「受保护项不动 → 其余按 mtime LRU → 数量刀（`keep`）→ 额度刀（`limit`）→ `over` 回报」。小说退化为 `keep=0, limit=∞`，漫画是 `keep=comic_keep_issues, limit=comic_cache_mb`，全局回收/整本 LRU 是 `keep=nil`。两套缓存只保留「自己的单位怎么遍历、删完清 `.done/.man`」。
- 额度定案：`comic_cache_mb` = 磁盘上所有漫画包的合计上限；单书 `trimBook` 用同一个值，语义是「单书不得超过全局上限」，不是第二份额度。参数/日志统一改名 `quota_mb`，避免下一轮再被读成两个额度。
- 回收节流 + 看门狗：每落一话都全扫 `BOOK_DIR`（几百包 × 2 次 stat + 可能的删除，全在 UI 线程），预取连落三话就叠在同一帧。`TRIM_GAP=1.5s` 内同书只真扫一次、期间请求记 `around` 最后补跑一次；单次超 `0.6s` 记 `comic_trim slow` 并进 `30s` 冷却，冷却期只跑强制回收。`force=true` 用于关书与开书首包（这两处是「必须收敛」的时机）。话号写入从 `compute_trim` 上移到 `trimComicCache` 入口，节流不会吞掉全局保护依赖的话号。
- 依赖与棘轮：窗口/节流判定经 `comic_cache.readingWindow` / `comic_cache.trimGate` 转供，`comic_open` 不新引 `data/json_cache` 与 `core/wall_clock` 两条边，依赖边仍 **649**、`XRead:` 方法数仍 **204**；`M.setup` 因新增节流逻辑一度 734 行触 R7，外壳下沉为模块级 `trim_comic_cache(P, C)` 后恢复（long_functions=0）。生产行数 37666 → 37820，78 棘轮按实测重定 37900 并逐文件写明来源（json_cache +117 / comic_open +51 / chapter_cache +7 / pack、close 各 +2 / comic_cache −25）。
- 用例：新增 `175_cache_policy_unify`（窗口形状、`keep=0`/`keep=n`、额度刀、`over`、`removePack` 连带清 `.done/.man`、`throttle` 三态、两套缓存必须走同一计划），CASE_INDEX 登记；`48`/`170` 中钉在 `comic_cache` 的旧断言迁到 `json_cache`（语义不变、位置下沉）并注明原因。
- 文档：`doc/漫画缓存改造方案.md` 新增第十二节（融合前后对照、API 与参数表、额度定案、节流参数、**明确没合并的存储/身份/预取/TTL 及理由**）。
- 验证：lint 全 baseline；14 条（09/10/24/48/58/78/135/160/170/171/172/173/174/175）PASS；运行时 `103/105/116/162` 与首页 `24/160` PASS；`webdav_e2e.sh 0.5.6` PASS（0.5.6 → 0.7.15）。
- 出包：`xread.koplugin_v0.7.15_20261215-0155.tar.gz` 598824 B（md5 `86b7305b47289e3c91c9e5ad98b5afb7`）/ `.zip` 725897 B（md5 `224a843641b00f02bdc81b994274f67e`），235 文件，REPRODUCIBLE；两台 `plugin/` 均已上传并复核 md5。

**v0.7.16 常开卡顿看门狗（2026-12-15）**
- 起因：0.7.15 之前留的待办第一条「卡顿本身」——0.7.14 的诊断包里，用户说「测试过程卡顿」的那段只剩 78 秒空白，导出前才恢复。`core/perf.lua` 早有 `watchdog()`（100ms 采样、能分 stall/idle_gap、带 phase），但它整体挂在 `XREAD_PERF=1` 下，**用户报障时不会去开环境变量**，线上等于没有。
- 做法：`Perf.stall_watch()` 常开，1s 一拍，判定收进纯函数 `stall_rule(gap, over, painted, opts)`：
  `gap ≥ 10s` → `sleep`（待机/睡醒/外部抓屏，丢）；`over < 200ms` → 不记；空档内有 `setDirty` → `paint`（e-ink full 物理刷新本就 300~500ms，算「该慢」）；其余 `over ≥ 200ms` → `stall` 落一行。
- 落盘：`logger.warn("xread stall over=…ms gap=…ms phase=… ui=… full=… mem_kb=…")` —— `xread ` 前缀才会被分流器接管，`warn` 是 rank 1，「警告」档也写。明细最多一行/3s、整会话 500 行封顶（计数照常累计）；每 60s 有新增卡顿补一行 `stall_summary n=… max=… total=…`。
- 装配：`main.lua:init` 里**先 `initLogTap()` 再 `stall_watch()`**（装早了分流器没就位，写不进文件），用例 176 锁死顺序；自调度走 `core/timer`（R5 不许裸 `scheduleIn`，且 timer 自带抛错兜底）。
- `Perf.phase` 取消 `XREAD_PERF` 限制，改成一次字符串赋值：线上 stall 行才带得出「卡在哪一步」，不再是 `phase=-`。
- 验收钩子：阈值可被 `XREAD_STALL_MS` 覆盖。模拟器上设 `XREAD_STALL_MS=1` 跑首页用例，日志实测出现
  `[warn] xread stall over=2ms gap=1002ms phase=- ui=13 full=0 mem_kb=15289`，间隔正好 3s 一条（限流生效），
  证明「测量 → 判定 → 限流 → 落盘」整条链路是通的；正常不设，走 200ms。
- 用例：新增 `176_stall_watchdog`（`stall_rule` 199/200ms 边界、有/无重绘、9.999s/10s 待机线、阈值可配、缺参不报错；静态：不许有 `enabled()` 闸、先 tap 后装、三个限流常量实际生效、明细走 `warn` 而安装确认走 `info`、`phase` 不受 env 限制）。`48` 里「话号内聚写入」断言随 0.7.15 的节流外壳下沉改指 `P.ReadIndex.set(P.BOOK_DIR, …)`（该用例自 0.7.15 重构后未复跑，本轮补跑发现并修正）。
- 棘轮：依赖边 649 → **650**（`core/perf → core/timer`，看门狗 1s 自调度所需；timer 只依赖 `ui/uimanager` 与 `core/err`，未引入环，双向依赖仍 0，本轮唯一一条边）；生产 Lua 37,986 行，78 棘轮按实测重定 38,040；`XRead:` 方法数仍 204；lint 全 baseline（并顺手把 `M.setup` 从 700 行的 R7 线上拉回：回收参数抽成模块级 `trim_opts`）。
- 验证：16 条（09/10/24/41/48/58/78/135/160/170/171/172/173/174/175/176）PASS；运行时 `103/105`（漫画预取/裁剪）PASS 且日志无卡顿误报（模拟器太快，200ms 阈值下一条都没触发，符合预期）。
- 出包：`xread.koplugin_v0.7.16_20261215-0225.tar.gz` 601270 B（md5 `101f966ea53da683105a27a337c9edc5`）/ `.zip` 728791 B（md5 `a6275bdf71679fa8e003dc0d702c32b8`），235 文件，REPRODUCIBLE；两台 `plugin/` 已上传、远端回读 md5 一致、`filelist.json` 均指向 0.7.16。

**v0.7.17 静态审查 5 处修复 + 全盘扫描挪空闲期（2026-12-15）**
- 起因：对 `2cd86bb`（0.6.288 所在大提交）→ `73a9f6d`（0.7.15）共 54 个提交、两次大重构做静态审查（`require` 无断链、22 个静态扫描未识别的模块都由 `plugin_host` 模块表加载），逐提交读高风险 diff 后确认 **2 处真实遗漏 + 3 处边界**；外加待办里最后一条「全局扫描挪空闲」。
- 五处修复（一次提交）：
  1. `book/catalog_view.lua`：`is_comic = LocalUtil.isComic(self.book)` 上移到 `_cache_sig = _cacheSignature()` 之前。原来首次签名时 `_book_is_comic` 还是 `nil`，`state()` 回退 `isComicBook(book)`，小说书开目录 12 行各 `lfs.attributes` 一次，0.6.298 的「构建期算一次」要等 2s 后第一拍轮询才生效。
  2. `book/catalog_view.lua:_refreshCacheRows`：快照里「未缓存」本身就是 `nil`（与无键不可区分），原来的 `and/or` 链会让多数行每拍现场重算 `cache_fn`（连带 `stat`/`io.open`）。改成先判快照是否存在，存在时 `nil` 直接当结论（`refreshCacheState(nil)` 本来就能清色）；只有整体没有快照才回退。
  3. `cache/chapter_cache.lua:trimBook`：第二返回值改 `#list - n_removed`（原 `#list - #drop` 把删失败的也算成已删）。当前无消费方，属口径修正。
  4. `data/json_cache.lua`：`limit_bytes(mb<=0)` 返回 0 字节（=只留 protect），`plan_evict` 只有 `limit=nil` 才是不限额；修正 0.7.15 把 `limit<=0` 当 `math.huge` 导致 `comic_cache_mb=0` 从「极限清理」翻成「不设额度」的语义反转（`gc_lru` 的「0=不回收」保持原样）。
  5. `core/chapter_no.lua`：`split`/`number` 入口按字面串把全角 `０-９` 转半角（不写字节字符类，避免误伤含 `0x90-0x99` 续字节的汉字），「第１２３章」能取号；话号补中文数字分支（「第三百三十四话」）与章号共用 `cnToNumber`。
- 全局扫描挪空闲：新增 `core/idle.lua` —— 首次排队挂 `UIManager.event_hook("InputEvent")`（与 AutoSuspend 同源）记最后输入，`due(quiet, waited, opts)` 纯判定：距上次输入 ≥ `quiet` 或已等满 `max_wait`（防一直翻页饿死）才放行；同键重排保留 `since[key]` 起算点。
  - `ChapterCache:gcSoon`：`Timer.after("chapter_cache.gc", 8, …)` → `Idle.schedule(…, { quiet = 2, max_wait = 30 })`（并删掉不再用的 `Timer` 依赖）。
  - `comic_open`：`compute_trim` 只做单书 `trimBook`；跨书全局 `trimGlobal` 拆到 `compute_global_trim`，由 `schedule_global_trim` 排 `{ quiet = 2, max_wait = 20 }`，到点按**当时**的 `SHARED.index` 重算保护窗口。
- 用例：新增 `177_catalog_snapshot_order`（顺序/唯一计算点/快照 `nil` 不 `or` 回退/返回口径 + `CacheStates.collect` 实测未缓存行写 `nil`）、`178_idle_scan`（`due` 打表、钩子只装一次、空闲才跑、同键重排不重置 `max_wait`、`cancel` 后迟到拍为空操作 + 静态接线）；`165` 加全角/中文话号并修掉自 0.6.297 起就匹配不上的 hero 断言子串；`175` 加 `limit=0/nil` 语义；`167`/`168` 的 python 断言段补 `|| fail` 门控（原来失败只落退出码不落 `FAIL_REASONS`），`167` 的刷色断言改到新写法。
- 棘轮：依赖边 650 → **653**（`core/idle`→`core.timer`/`core.err` 2 条，`chapter_cache`→`idle`、`comic_open`→`idle` 各 1 条，`chapter_cache` 不再 require `timer` −1）；生产 Lua 37,986 → **38,164**（idle +88、comic_open +41、chapter_no +27、catalog_view +11、json_cache +8、chapter_cache +3），78 棘轮重定 38,244；`XRead:` 方法数不变；lint 全 baseline。
- 验证：静态+单测 15 条 PASS（09/10/48/58/78/165/170/171/172/173/174/175/176/177/178）；模拟器 `36/41/04/30/167/168` 全 PASS；`webdav_e2e.sh 0.5.6` PASS（0.5.6 → 0.7.17，236 文件，changed=1/skipped=235）。
- 出包：`xread.koplugin_v0.7.17_20261215-0259.tar.gz` 605220 B（md5 `5c7e843361e888de1e86399a24dc3c79`）/ `.zip` 732914 B（md5 `1f2bd1ce87dee73f2191c3aed8877f22`），236 文件，REPRODUCIBLE；两台 `plugin/` 已上传、远端回读 md5 一致、`filelist.json` 均指向 0.7.17（.51 仍先 `DELETE` 后 `PUT`），0.7.14 四件已按 KEEP=3 清理。

**v0.7.18 0.6.290→0.7.17 审查修复：P1 换文档标志兜底 + P2/P3 边界（2026-12-15）**
- 起因：对 0.6.290→0.7.17（234 文件、+4858 行）静态审查+逐提交读 diff，确认 1 条 P1、4 条 P2、5 条 P3 及 `154_284_contracts` 环境变量白名单失败。
- **P1（必修）**：`SHARED.doc_switching` 原来只在成功回调里清（`wrapped_after_open → waitReaderShown → resumeAndThen`）。KOReader `ReaderUI:showReader` 在「文件不存在」「格式不支持」两条路径直接 return、永不回调 → 标志永久为真：进度不落盘、关书不清缓存、跳章守卫卡死。
  - `feature/feature_open_html.lua`：`doc_switching_gen` 递增，与 `footer_gate` 共用同一个 6.5s `Timer.fire` 兜底，按代次只清自己那一次（`Plog.dlogw("doc_switch", "timeout clear gen=%d", …)` 留痕）；`SHARED` 登记 `doc_switching_gen` 并进 `SESSION_FIELDS`。
  - `quick/close.lua`：回书架/回首页在 `_commitReadProgress()` 之前显式 `_clearDocSwitching("shelf"/"home")`；**不写在 `onCloseDocument` 顶部**（`switchDocument` 会先 `onClose`，换章中途放行会误清缓存/把换章记成开书）。
- **P2**：① 延迟 trim 闭包捕获排期时读点（`reading_fixed`），换书不再把新书 `SHARED.index` 写进旧书话号/开错保护窗口；② 目录签名变化分支补 `_cache_idle = 0`（接近 160s 自停后灰底不再卡在「正在下」）；③ TapBox 跨控件去重收窄到**同一输入帧**（`core/idle.lua:M.frame()` 每次 `InputEvent` +1），快设备/自动化独立点击不再被吞，吞时升 `logger.warn("xread tap_cross blocked", …)` 可落盘；④ `clean_url` 只对 `?` 之前的 path 压 `//`，query 原样保留。
- **P3**：`Perf.phase` 加 5s TTL（`current_at` / `phase_now()`），常开后 stall 行不再挂过期 phase；坏包校验失败分支补 `ComicPlate.close("pack_failed")`；`comic_cache` EOCD 改认「末尾合法记录」（22 字节头 + 注释长度正好结束在文件尾，伪签名不再抢先）；`removePack` 返回真实删除结果、`trimBook/trimGlobal` 按真实删除数计数；`154_284_contracts` 白名单补 `XREAD_STALL_MS`；文档 `limit_bytes` 残留「`<=0` 不限额」更正为「`0`/负数 = 零额度，`nil` 才不限额」。
- 用例：新增 `179_audit_fixes`（`clear_session` 清 gen、`clean_url` 保 query、`Idle.frame` 递增、EOCD 伪签名/末尾合法记录、`removePack` 返回值、`trimGlobal` 按真实删除计数 + P1/P2/P3 静态契约）；`173` 随 TapBox/clean_url 新写法更新断言；`154` 补白名单；`48` 缓存行数上限 1550→1580（comic_cache +22）。
- 棘轮：依赖边 653 → **654**（`ui_primitives → core.idle`；idle 不反向依赖 UI，双向仍 0）；生产 Lua 38,164 → **38,258**（+94：comic_cache +22、perf +15、close +13、idle +12、feature_open_html +11、comic_open +6、catalog_view +5、ui_primitives +5、client +4、shared +1），78 棘轮重定 38,338；四套缓存合计 1556（≤1580）；`XRead:` 方法数仍 204。
- 验证：静态+单测 18 条 PASS（09/10/48/58/154/165/167/168/170/171/172/173/175/176/177/178/179；其中 10/78/41 用新包复跑 PASS）；模拟器 `12_catalog_jump_footer`（现场 `ready tries=3 ready=true`）、`30_comic_open`、`36_cache_usage`、`88_adjacent_prefetch_contract` 全 PASS；`webdav_e2e.sh 0.5.6` PASS（0.5.6 → 0.7.18，236 文件，changed=1/skipped=235）。
- 出包：`xread.koplugin_v0.7.18_20261215-0825.tar.gz` 607041 B（md5 `f0e07a0706f742be2f0c545188115777`）/ `.zip` 734762 B（md5 `fa3b9750b7f7ab4be398bc7f18ef9e1a`），236 文件，REPRODUCIBLE；两台 `plugin/` 已上传、远端回读 md5 一致、`filelist.json` 均指向 0.7.18（.51 仍先 `DELETE` 后 `PUT`），0.7.15 四件已按 KEEP=3 清理。

**v0.7.19 无网测试 6 项修复：弹窗标题统一 / 检查更新异步 / 测试与导出给具体原因 / 诊断目录收拢（2026-12-15）**
- 起因：用户离线（地址填 `127.0.0.1:9`）实测，反馈 6 项：① 后端不可达卡片标题要叫「服务异常」；② 点「检查更新」没反应也不报错；③ 测试管理点「测试」只显示 `EX0004` 一个码；④ 点「日志导出」等按钮卡顿；⑤ 无网是否影响本地书架；⑥ 诊断日志没清理、没放进 `xread-diag/` 文件夹。
- **① 标题统一**：`net/backend.lua` 的 `showBackendIssue` 默认标题由「连不上服务器」改为「服务异常」，`notifyBackendDown` 由「无法连接后端」改为「服务异常」；`notifyBackendSoftDownOnce` 原本即是「服务异常」。动作类失败（如「获取书架失败」）仍保留各自标题。
- **② 检查更新没反应**：根因是交互检查在主线程同步列目录（离线冻 7~15s），期间排队点击会在结果卡弹出后把它当「点卡片外」关掉；且 `guard` 解包取的是第二返回值（E 号）→ 原因空 →「连不上更新服务」。改为：先 `ProgressToast` 立刻反馈 → `withBackend`(2.5s 探活、quiet) → `runUpdateCheckAsync` fork 子进程列目录、主线程 `Poll.every(0.15)` 轮询结果 JSON → 结果卡显示人话原因（「连接被拒绝/连接超时/网络不可达」等），`_update_checking` 防重入；`checkUpdateBest` 与 `_childUpdateCheck` 失败一律传原文而非 E 号。
- **③ 测试只显示错误码**：根因 `net/backend_probe.lua:childProbe` 把 `Safe.safe` 第二返回值（`EX0004`）写进结果文件，`main.lua:testConnection` 也只取 `guard` 第二返回值。改为取第三返回值原文；`client/http_client` 网络错误为空时兜底「无返回（超时或连接被拒）」/「网络错误（无返回）」，不再打出 `nil`。实测状态行「连接失败：连接被拒绝」。
- **④ 导出/上传卡顿**：`menus/test.lua:exportDiag` 由 UI 线程同步跑 `Diag.export + Diag.upload`（PUT 30s 超时）改为 `ffiutil.runInSubProcess` 子进程执行 + 主线程 `Poll.every(0.15)` 轮询结果 JSON；`_backendUsable()` 为 false 时跳过上传只打本地包，原因写「后端当前连不上，仅保存本地，未上传」；仅当「后端日志文件」块出现/变化才重开面板，否则原地更新状态行。实测调用耗时 0.107s。
- **⑤ 无网本地书架**：书架缓存优先渲染（`shelf_refresh ok src=cache`）、本地 TXT 正常打开、已缓存章节直读；`session/open_book.lua` 新增离线兜底——探活失败（非 E 码）且目录有缓存、非漫画时仍打开目录页（`offline_catalog` 日志），已缓存章照常可读，未缓存章点开走占位页并需联网补抓；完全未缓存的新章仍要联网。目录页与阅读器内呼出的**同一套**：`host/catalog.lua` 把原本两份 `CatalogView:new` 合并成唯一构建入口 `openCatalogView`，书架入口、阅读器入口与离线兜底只差 `back_label`/返回回调；离线目录传 `back_label = "返回"`（与阅读器内一致，返回落回书架），并统一复用 `cover_cache:bestPathFor` 的本地封面，不再「本地有图却显示无封面」。`diagExport` 上传目标/原因同时抽成 `Diag.uploadTarget`、`net_reason`（拒绝/超时/不可达/网络错误）。
- **⑥ 诊断目录与清理**：`core/paths.lua` 新增叶子接口 `diagDir()` = `<data>/xread-diag`、`debugLogPath()`；`settings_log.lua` 首次 `initLogTap` 建目录并把旧 `<data>/xread_books/xread_debug.log(.1)` 迁过去；启动与每次导出后 `Diag.cleanup()`：`Paths.diagDir()` + 旧版散落在 `<data>/` 根下的 `xread-diag-*.zip` 合并扫描，按文件名时间戳只留最近 `KEEP_ZIPS=3` 份（首次启动实测删除 74 个历史包）；调试日志按累计 256KB 检查大小、超过 2MB 轮转 `.1`（只留一份），启动时复位计数。
- **⑦ 同类复查（第二轮）**：逐文件复查「①双套实现 ②E 号当文案 ③无网裸同步请求 ④落盘无清理」四类问题：
  - 双套实现：全仓扫描 `Xxx:new` 多次实例化与跨文件/同文件函数相似度，目录页是唯一多套构建（已并入 `openCatalogView`），其余仅剩 `showCatalog/showReaderCatalog` 两个薄包装与合理的小工具函数。
  - E 号当文案：`net/backend.lua`（`ensureLogin`、`_syncCredentials.doLogin`、`withBackend` 任务失败）、`net/async_http.lua:childFetch`（关于本机→后端版本会显示 `未获取到（E…）`）、`session/prefetch.lua:doOpen`、`host/shelf_ui.lua`（返回首页失败）、`menus/update.lua`（关于页补登录）、`net/client.lua:getServerVersion` 与 `getShelfBookWithCacheInfo`（`tostring(res and res.errorMsg)` 会出 `nil`）、`feature/cache/pack.lua`（漫画打包失败）、`book/bookshelf_view.lua`（获取书架失败卡 note）、`cache/cover_cache.lua:storeFromData` 全部改为取 `safe` 第三返回值（原文），E 号仅进日志；`withBackend` 的 `on_fail` 仍传 E 号以保留 `openBook` 区分探活失败/任务抛错的契约。
  - 无网裸同步：`menus/server.lua:showShelfManage`、`doMoveGroup` 与 `feature/cache/cache_ops.lua:chooseBookToCache` 原来在 UI 线程直接 `getBookshelf/getBookGroups`（无探活、无守卫），无网时冻到超时且 `showShelfManage` 还会误报「书架为空」；统一改为 `withBackend` 探活 + `runQuiet` + 原文原因提示。
  - 落盘/清理：除已收拢的 `xread-diag/` 外，`xread_books/`、`xread_update_pkg/`（KEEP_PACKAGES=3）与 `/tmp` 下的探针/导出/简介/更新检查临时文件均已随流程删除或有保留上限，无新增遗漏。
  - 用例：`183_0719_contracts` 追加上述复査断言（共 7 组）；回归 25 条与 09/10/58/78 复跑全 PASS（第二轮后生产 Lua 38,701，仍 ≤ 38,744）。
- **⑧ 更新安装与开书云同步异步化（第三轮）**：第二轮「未改动但记录在案」的两条阻塞路径一并处理。
  - `menus/update.lua:applyUpdateFlow`：原来在 `runQuiet` 协程里同步跑 `updater:apply`（WebDAV 下载 + 解包 + 逐文件替换），Trapper 的 socket 不让出，大包期间界面实际冻住、只有进度卡文字在变。现拆成 `childApplyUpdate`（子进程执行下载/解包/替换，同步 `client.address/username/password`、按 150ms 节流写进度文件、结果写 JSON）+ `runUpdateInstallAsync`（主线程 `Poll.every(0.15)` 读进度/结果、超时 `terminateSubProcess`、无 fork 时同步兜底）。进度仍走 `ProgressToast.update` 居中卡原地刷新；失败卡取原文而非 E 号；成功后显示「变更%1个，未变更%2个文件」并 `Timer.after` 重启。
  - `feature/feature_book_settings.lua:fetchCloudChapterIndex` 迁出：`session/open_book.lua` 新增 `childCloudProgress`（子进程 `getBookshelf(1, {timeout=4})` 写书架进度 map）+ `ensureCloudProgress`（`Poll.every(0.1)` 轮询，60s TTL 缓存、同键 `pending` 防重入）；开书流程拆出 `continueOpen(cloud, apply_cloud)`，云端结果最多等 1.5s，期间主线程定时器照常跑，超时/失败按本地进度继续，不再阻塞点书。云端更靠后仍接管 `start`、改牌标题并回写 `meta_cache:updateShelfProgress`，`explicit` 指定章节时照旧跳过（`sync_open` 日志语义不变）。
  - 用例：新增 `185_update_install_async`（两次 `applyUpdateFlow` 调用 <0.5s、`child=true`、失败原文无 E 号、成功有变更数）、`186_cloud_progress_async`（`openBook` <0.4s、等待期间 `ticked=true`、云端接管 `start=2` 且 `dur=1`）；`183` 追加第三轮静态断言；`78` 上限 38744→39089（实测 39009）、`94` 菜单行数上限 880→1153（update.lua 实测 1073 行，注明后续应拆 `update_async` 子模块）。
  - 验证：25 条回归 + 12 条引用相关契约 + `29/155/91/94` 全 PASS；实测 `update_install_fail call_dt=0.119 ok=true has_e=false`、`call_dt2=0.016 running=true child=true changed=true`、`cloud_progress_async call_dt=0.123`、`start=2 dur=1 ticked=true dt=0.64`。
- **⑨ 小说在读章上一章无条件自动加载（与漫画融合方案对齐）**：用户真机诊断包 `xread-diag-20261215-140409.zip` 实测「小说在读章的上一章不自动加载、漫画正常」。根因：`session/prefetch.lua:_precachePrevChapter` 走 `_scheduleNetJob(2.5)`，那是为**同步网络任务**写的调度器，`_uiHasOverlay()` 在阅读器里恒为真（顶层是 ReaderUI，不是首页/书架），于是每 1.5s 让路直到 60s 上限才执行；日志实证 `14:02:37 schedule index=18 target=17` → `14:03:40 skip index=17 reason=left_book`（63s），`14:02:11 schedule index=10 target=9` → `14:03:13 left_book` 同样。用户早已切书，上一章永远补不上（图 1 在读第 9 章、第 8 章白底，而后续 10/11 章已灰底）。漫画不走这条链路，`comic_open` 开话即把 `start_index-1` 并入预取队列（`merge 42..42`、`chunk i=42`），所以正常。
  - 改法：与 0.7.15 缓存融合方案「小说/漫画都无条件自动加载在读章的上一章，除非已加载」对齐——开书即入队，只判 `cache:has`（已缓存 `skip reason=cached`）；改用 `Poll.every(0.5, step, 0.2)` 自调度，首拍 0.2s，与漫画「开话即入队」同拍。预取本身是 `_prefetchCurrentContent` 的子进程，不占 UI 线程，不需要让路。
  - 守卫只留书/章一致性（真切走了由新开章自己的预热补它的上一章）；`SHARED.doc_switching` 由「直接放弃」改为最多短等 6 拍（3s）后**无条件入队**；不再检查 `_backendUsable()`、不再因弹层让路。日志由 `schedule` 改为 `enqueue`，`delegate` 改 normal 级便于诊断。
  - 用例：`88_adjacent_prefetch_contract` 静态断言改为「不得再走让路调度器 + 必须开书即入队 + 换文档不得直接放弃」；新增 `187_prev_chapter_autoload`（夹具让 `_uiHasOverlay` 恒真、上一章起始未缓存，实测 0.91s 落盘、日志 `delegate index=2 target=1` 与二次 `skip index=1 reason=cached`）。
- 用例：新增 `180_check_update_async`（`ui_ok=true`、`live=true`、具体原因、不含 E 码）、`181_test_conn_reason`（状态行含中文原因、不含 E 码）、`182_diag_export_async`（调用耗时 <0.5s、`ok=true`、原因非 nil/无「HTTP nil」）、`183_0719_contracts`（6 项静态契约 + 目录唯一构建入口断言 + 第二轮同类复查）、`184_offline_catalog`（离线点书目录页 `back=返回`、点返回 `shelf_back=true`）、`185_update_install_async`、`186_cloud_progress_async`、`187_prev_chapter_autoload`；`38/102` 诊断包路径改为 `xread-diag/`，`39` 种子日志写新目录，`144` 更新为异步实现的新写法；`86` 合帧断言随统一入口改为恰好一处，`156` 的 `showCatalog` 签名补 `opts`，`145` 脏区单元补「先重算签名」（0.7.17 快照语义后该 flow 未同步，属测试自身遗漏）；`88` 断言随第九轮改为「不让路、开书即入队」并补 dev flow `prev_chapter_autoload`。
- 棘轮：生产 Lua 38,258 → **39,009**（第一轮 +402 至 38,660；第二轮 +41 至 38,701；第三轮 +308：update.lua +149、open_book.lua +186、feature_book_settings.lua −27；第四轮 +11：session/prefetch.lua），78 上限最终重定 **39,089**（第四轮实测 39,020，余量 69 未触及上限）；`94_menu_spec_split` 的 update.lua 行数上限 880 → 1153（实测 1073）；依赖边 654 / `XRead:` 方法数 203 仍在上限内（58 PASS）；lint 全 baseline。
- 验证：第四轮后静态+契约+运行时 **34 条全 PASS**（02/09/10/19/29/38/39/48/55/58/78/86/88/91/94/99/102/106/144/145/155/156/157/173/174/179/180/181/182/183/184/185/186/187）（该批次已把第三轮的 25 条与 12 条引用相关契约、`29/155/91/94` 一并纳入）；离线模拟器实测：`check_update ui_ok=true dt=0.36`、`原因：连接被拒绝`、`status=连接失败：连接被拒绝`、`diag_export_async call_dt=0.107 ok=true`、`offline_catalog view=true back=返回`、`shelf_back=true`、`update_install_fail call_dt=0.119 has_e=false`、`cloud_progress_async call_dt=0.123 ticked=true`、`prev_chapter_autoload cached=true dt=0.91`（`delegate index=2 target=1` → `prefetch_cur done index=1 hit=true` → 二次 `skip reason=cached`）。
- 出包：`xread.koplugin_v0.7.19_20261215-1421.tar.gz`（617077 B，md5 `58336cb435a29599f548d0464b0a27f3`）/ `.zip`（744924 B，md5 `1f8668edaf7dc677cb5c4bd892917f98`），236 文件，REPRODUCIBLE（1140/1205/1236/1300 旧包均作废）。**已发布**：四件 + `filelist.json` 上传到 `http://127.0.0.1:7777` 的 `plugin/`（PUT 全 201、filelist 直接覆盖 201、回读两包 md5 一致），删除同版本 1300 旧四件（DELETE 全 200）并按 KEEP=3 保留 0.7.19/18/17；`webdav_e2e.sh 0.5.6` 再次 PASS（0.5.6 → 0.7.19，236 文件，changed=1/skipped=235）。
- 后端切换：0.7.19 起测试/发布后端统一 `http://127.0.0.1:7777`（本机 xread 服务，WSL1 与 Windows 共享 localhost）。`tests/lib/common.sh` 的无备份回落地址随之改为 7777，新增 `seed_offline_address()` 把离线用例（`180/181/182/184`）的地址钉到无人监听的 `127.0.0.1:9` 并在结束时 `settings_restore`，避免「后端可达」把无网验收前提破坏；生产侧 `diag.lua` 的诊断上传兜底地址仍是 `192.168.31.65:7777`（真机默认值，不随测试后端改）。

## 六、常见问题

| 现象 | 原因 / 处理 |
|---|---|
| 检查更新提示"已是最新" | ① 版本号没升；② 服务端没放更高版本包；③ 文件名版本与包内 `_meta.lua` 版本不一致（按文件名挑、按包内版本裁决）；④ 包名里没有语义版本（不会被识别） |
| 提示"无法列出更新目录" | 未开 WebDAV / 安全模式关闭 / `plugin` 路径不存在 / 后端无 `getWebdavFileList`；账号密码变了导致 401（插件自动重登一次） |
| 挑到的包不是最新上传的 | 列目录按**文件名语义版本**优先，`lastModified` 只作同版本兜底；确认新包文件名里的版本号确实更高 |
| 误装了旧包/错包 | 不会发生：下载后以包内 `_meta.lua` 版本为最终裁决，不高于本地或与文件名不符则整包拒绝 |
| 老插件（v0.5.7 前）更新失败 | 老版本升级兼容代码已移除，需手动安装新版插件 |
| 提示固件不支持 zip 解压 | 需要 KOReader 内置 `ffi/archiver`（ArchiveViewer 插件依赖，正常固件都有） |
| 上传失败 | fnOS 禁 scp；脚本用 tar over ssh。确认 SSH 端口（本机 2233）与 root 权限 |

## 七、相关文件

| 文件 | 作用 |
|---|---|
| `xread.koplugin/xread/updater.lua` | 插件端：列目录挑最新、zip 下载/校验/解压/文件级 md5 增量替换、包内版本裁决（无 manifest） |
| `xread.koplugin/tools/release.sh` | **当前发布入口**：一次出发布版 tar.gz + 测试版 zip，各自 md5，只登记 tar.gz 进 filelist.json，内置可复现校验 |
| `xread.koplugin/tools/build_release.py` | 底层可复现构建（同 stamp 多次 md5 一致），被 release.sh 调用 |
| `_meta.lua` | 版本号唯一事实来源 |
| `tests/cases/29_updater_guard.sh` | 升级器装包防线：造旧包 / 版本不符包 / 路径穿越包，验证版本裁决与不越界 |
| `tests/cases/10_package_consistency.sh` | 运行时 tar / 交付 zip / 源码 / 部署一致，包内不得混入 tests/ |
| `tests/cases/41_build_reproducible.sh` | 同一 stamp 两次构建 md5 一致 |
| `tests/webdav_e2e.sh` | 真实 NAS 端到端：本地降级 → 走 webdav 列目录更新 → 校验版本/文件/落盘结构 |

## 八、验证命令

```bash
# 校验线上目录挑中的最新包（size/md5/包内版本，不下载源码）
curl -s -X PROPFIND -H "Depth: 1" -u <用户>:<密码> "http://127.0.0.1:7777/reader3/webdav/plugin/" | grep -o 'xread\.koplugin_v[^"<]*'
# 与本地 release/<版本>/v1/ 下的 .md5 sidecar 逐行比对

# 本地模拟更新全流程（WSL Ubuntu）：列目录更新 + 挑最新 + 包留存
bash tests/run_all.sh --only 29_updater_guard 10_package_consistency 41_build_reproducible

# 真实 NAS 端到端（需先把 release/<版本>/v1 的 tar.gz + .md5 + filelist.json 上传到 plugin/）
bash tests/webdav_e2e.sh 0.5.7   # 参数=把本地降级到的版本

# 查看线上目录清单（浏览器或登录 token 后接口）
# GET /reader3/getWebdavFileList?path=/plugin&accessToken=<登录token>
```
