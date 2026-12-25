# xread-koplugin 遗留问题清单与治理优先级

统计口径：生产 Lua 文件（排除 dev/，含 main.lua 与 _meta.lua）；服务数按 SHARED.services 命名空间计，行数按生产 Lua 总行数计。数据为 **v0.8.85（2026-12-25）** 实测口径：`prod_files=166`、`prod_lines_baseline=39998`（hard ceiling 40000）、`dep_edges_max=666`、`services_min=35`、`xread_methods_max=7`、`shared_refs_max` 四项均为 0、`test_path_literals_max=0`。

## 已关闭（v0.8.78～v0.8.85）

| 原问题 | 状态 | 落地证据 |
|-|-|-|
| SHARED 顶层隐式共享状态过重（69 字段 / 746 处直接引用，context.lua 别名绕过） | 已关闭 | `core/shared.lua` 私有 `STATE` + 仅 `get/set` 门面；`session` 按 epoch 整体替换；`tasks` 写入声明 owner；`runtime/session/tasks/hooks` 直接字段读写抛错；生产与 dev 直接引用迁为显式方法；`core/context.lua` 的 `ui_source`/`ui_at` 别名写入移除；`shared_refs_max` 全 0；新增 `TC-311` 所有权契约 |
| 生命周期隐式 scope 选择 | 已关闭 | `Subproc` / `Timer` / `Poll` / 弹层任务全部显式传 scope，`explicit_scope_calls=237`；`quick/turn.lua` 定时器显式 `Timer.book_scope()`；`dialog_transition` 经 `Err.app_scope()` 移除到 `core.timer` 依赖边；`TC-310` 守护（v0.8.80 修复其匿名函数块内逗号漏检并补齐 6 处缺 scope 调用） |
| 视图级 `_miu_closed` / `_closed` 无边界 | 已关闭 | 建立 `TC-310` 白名单契约：`local_closed_guards=81`、分布在 26 个文件，仅保留窗口身份判断与关闭幂等职责，不作为异步生命周期拦截 |
| 测试契约残余耦合（1059 处路径字面量、TC-302 chr 拼接绕过、services_min 偏松） | 已关闭 | `test_path_literals_max=0`；`TC-302` 删除 `chr(34)+chr(...)` 拼接绕过；`TC-297` 加强对字符串拼接 / 动态取键的守护；`services_min=35` 与实际服务数一致 |
| 更多设置页点击选项无响应（v0.8.79 回归） | 已关闭（v0.8.80） | `panels/more_panel.lua` 行点击 `lifecycle.next_tick` 显式传 `lifecycle.app()`；全仓补齐 `feature_home` / `comic_open` / `progress_toast` / `local_books` / `open_chapter` 其余 5 处缺 scope 调用；`TC-314` 运行时冒烟覆盖 |
| 正文设置页仍为全屏页 | 已关闭（v0.8.80） | `panels/book_settings_panel.lua` 改用 `MenuBuilder.card_panel{ edge=true }` 缓存管理同款全宽贴顶卡片，`MenuBuilder.layout` 支持 `edge`；✕ / 返回键 / 点弹窗外关闭；`TC-230/261` 覆盖 |
| 正文设置页底部提示与分组顺序 | 已关闭（v0.8.81） | `panels/book_settings_panel.lua` 去掉底部「改动即时生效并自动保存…」提示及未用依赖；分组顺序改为 页面管理 → 同步管理 → 目录管理 → 字体管理；`TC-230/261/314/315` 守护 |
| 正文点「系统管理」退出阅读回到书架 | 已关闭（v0.8.81） | `feature/feature_home.lua` 新增 `reader_alive(ui)`，活动 ReaderUI 菜单存在时不调用 `FileManager:showFiles()`；`TC-315` 静态 + 模拟器 `reader_system_menu_keep` 流程实测正文保持、菜单入栈 |
| 手动测试诊断日志 `EX0005~EX0018 autotest.boot.load` 误报 | 已关闭（v0.8.81） | `main.lua` 改 `Safe.probe(require, "dev.autotest_boot")`，release 包无 dev 模块时静默跳过；仅非 missing 真实加载错误在 Autotest 开启时 warn；`TC-315` 守护 |
| 开书云端接管竞态：旧代次迟到回调清理新代次状态 | 已关闭（v0.8.81） | `feature/feature_open_html.lua` 在 `resumeAndThen`、`waitReaderShown`、`Timer.next_tick` 闭包、`doOpen` 顶部增加 `open_gen ~= self._open_gen` 早退守卫；防止本地 72 章首开旧代次清掉第 90 章接管后的 `doc_switching`/阅读状态；`TC-315` 静态守护 |
| 诊断日志跨版本/轮转后无法区分运行时版本 | 已关闭（v0.8.82） | `core/settings_log.lua` 启动固定 `runtime_version`，会话头双版本字段；启动先轮转再写头、运行期轮转后补 `log file start ... reason=rotate`；`runtime_version.txt` + 回退扫日志写 `runtime switched old -> new`；`updater_package` 通过 `logger.xreadLogBoundary` 写 `upgrade applied package=... runtime=... restart_required=true`（避免新增静态依赖边）；`diag.buildInfo` 增加 `runtime_version=`；新增 `TC-316` 运行期验证并扩充 `TC-102` |
| 正文设置页墨水屏显示不全、右侧出现进度条/滚动条、底部书籍类型行截断 | 已关闭（v0.8.83） | `panels/book_settings_panel.lua` 行高 79→75px、分组标题间距 16/7→10/4，并传 `no_scrollbar=true`；`panels/menu_builder.lua` `card_panel` 超屏时走 `no_bar_scroll` 无滚动条容器，回退分支关闭纵向滚动条；新增 `dev/autotest_flows.lua` 的 `book_settings_comic` 流程与 `TC-317`，实测漫画 5 分组 `panel_h=1395 <= 1448`、`body_h=1327`、`scroll=false`、`vbar=false` |
| 正文设置页漫画「按小说打开」只能单向清除、误点后无恢复入口；漫画页段落缩进冗余 | 已关闭（v0.8.84） | `panels/book_settings_panel.lua` 改为「打开方式」可逆切换行（`按漫画打开` / `按小说打开`），漫画页去掉段落缩进并按「打开方式 → 页尾页码」显示，小说页保留段落缩进默认开并按「段落缩进 → 打开方式 → 页尾页码」显示；删除「书籍类型」分组与旧清除入口；`session/bg_cache.lua` 新增 `setComicMode` 写/删漫画标记并清文本章节缓存，`clearComicMark` 委托该入口；新增 `TC-318` 与 `comic_mode_toggle` 模拟器流程（`before=true off=false mark_off=true on=true mark_on=true`），`TC-317` 同步更新 |
| 页面管理「打开方式」文案/位置不直观，按XX打开不是选项样式 | 已关闭（v0.8.85） | 文案改为「书籍类型」并移到「页尾页码」之后；选项改为「小说 / 漫画」分段按钮，选中项黑底白字（`MenuBuilder.segmented` 新增 `invert` 模式），点击通过 `bg_cache.setComicMode` 可逆切换并即时重绘；小说行序「段落缩进 → 页尾页码 → 书籍类型」，漫画「页尾页码 → 书籍类型」；更新 `TC-317/318` 与模拟器流程 |
| 段落缩进开关是否被自动纠偏架空 | 已确认有效（v0.8.85） | `chapterBlock` 会自动清除源文本段首空白并由 CSS 统一 2em 缩进，但开关会追加 `p { text-indent: 0 !important; }`；模拟器实际点击开/关截图对比，首行从 2em 缩进变为顶格并可恢复；保留小说开关且默认开启 |
| 继续拆剩余头部热点文件 | 本轮不做 | 按用户决定单独立项，不纳入本轮整改 |

## 仍开放

### 1. 生产代码行数几乎没有余量（每批发布硬门槛）

当前 `39998 / 40000` 行，余量 **2 行**。任何新功能、兼容层或测试辅助代码，只要不能先净删等量旧代码或注释，就会撞上 40000 行上限。

### 2. 验证债务尚未关闭（发布风险，不是架构缺陷）

最后一次完整全量回归是 **v0.8.62 的 294/294 PASS**。v0.8.63～v0.8.85 按用户要求只做静态契约、定向用例与发布检查，未跑全量回归。v0.8.85 已通过：lint；`09_syntax`、`10_package_consistency`、`14_release_state`、`41_build_reproducible`、`78_production_slim`、`102_diag_completeness`、`155/157/263/264/302/314/315/316/317/318` 共 16/16 PASS（报告 `tests/reports/20261225-175539`），并完成小说/漫画设置页手动模拟器截图与段落缩进开关实际点击验证；v0.8.84 临时启动的全量回归在需求切换后停止，22 条落盘状态已备份为 `tests/.resume/full.tsv.bak-20261225-0884-partial-22` 并清零；v0.8.84 已通过 15/15 定向用例（报告 `tests/reports/20261225-172908`）；v0.8.83 已通过 14/14 定向用例（报告 `tests/reports/20261225-164250`）；v0.8.82 已通过 lint、`TC-316`、`TC-263`、`TC-176`、`TC-294`～`TC-302`、`TC-102`、`TC-315` 等定向用例（`tests/reports/20261225-154808` 至 `20261225-162219`）；v0.8.81 已通过 `TC-230/261/314/315` 等定向用例。以下路径仍待下一次全量回归覆盖：`core/err` 错误文案加载路径、`reader_toolbar` / `boot_manage` 亮度控件接线、更多面板真实模拟器逐项点击、正文设置卡片各控件的真机交互、开书云端接管竞态修复的完整链路验证，以及 SHARED 所有权和显式 scope 改动的全链路运行验证。

### 3. 诊断日志发现但本轮未修的两处遗留

- **冷启动正文内点「更多 → 系统管理」仍会退出阅读**：`xread-diag-20261225-145825.zip` 显示 v0.8.81 在 14:48:29 出现 `[XRead][HomePaint] mode=ui gen=2` + `menu_close_repaint`，14:48:32 又 `open_book` 并 `close_book switching=true read=0s`；v0.8.81 的 `openReaderMenuFromHome`/`reader_alive` 只覆盖部分路径，FileManager 实例未就绪的冷启动场景仍会复现。14:52:10 漫画正文点系统管理未退出，说明触发条件与具体阅读器/冷启动状态有关。
- **`close_book` 日志阅读时长恒为 0**：`xread/quick/close.lua` 第 76～78 行先清 `session.read_start`，第 109～113 行才计算 `read=os.time()-read_start`，导致日志恒为 `read=0s`（阅读时长统计本身不受影响）。

## 下一步顺序

1. **行数上限**：继续作为每个批次的硬门槛，每批生产行数 ≤ 40000，新增代码先净删等量旧代码。
2. **关闭验证债务**：下一次功能发布前补一轮完整回归（`tests/run_all.sh --resume`，逐用例落盘、跳过已 PASS、可续跑）。
3. 架构整改任务 1～3 已关闭，无待办项；如新改动触碰 `TC-310` / `TC-311` / `TC-297` 契约边界，先按契约修复再发布。
