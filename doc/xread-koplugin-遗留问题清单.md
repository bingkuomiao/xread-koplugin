# xread-koplugin 遗留问题清单与治理优先级

统计口径：生产 Lua 文件（排除 dev/，含 main.lua 与 _meta.lua）；服务数按 SHARED.services 命名空间计，行数按生产 Lua 总行数计。数据为 **v0.8.119（2026-12-28）** 实测口径：`prod_files=166`、`prod_lines_baseline=40665`（hard ceiling 40665；v0.8.119 实测 40665）、`local_util_lines_max=567`、`dep_edges_max=669`、`services_min=35`、`xread_methods_max=7`、`shared_refs_max` 四项均为 0、`test_path_literals_max=0`。

## 已关闭（v0.8.78～v0.8.115）

| 原问题 | 状态 | 落地证据 |
|-|-|-|
| 夜间正文/工具栏/目录/设置残影与首页刷新闪白（v0.8.115 问题1/2） | 已回退（v0.8.115 回退修正） | 用户真机验收反馈两项未解决，按要求撤回 `repaint.lua`/`home/layout.lua`/`home_view_refresh.lua` 对应改动，恢复 v0.8.114 行为；仅保留问题3三段式弹窗统一；全量回归 328/328 PASS，报告 `tests/reports/20261228-040649/SUMMARY.md` |
| 三段式弹窗分割线偏灰、尺寸不一、内容未垂直居中、连续弹窗重绘（v0.8.115 问题3） | 已修复待真机复测（v0.8.115 回退修正版） | `uikit/dialog_card.lua` 固定 `CARD_H=216` 槽位布局、分割线全部 `C_LINE` 黑色、`CenterContainer` 正文垂直居中，`setContent/setText/hideButtons` 原地更新正文/按钮槽位并局刷；模拟器 h/w/y 三次一致 `386/777/531`，`frame_reuse=true`、`holder_reuse=true`、`center=1/1/1`；全量回归 328/328 PASS |
| 连接测试/诊断状态刷新整面板、贴顶面板整屏压暗（v0.8.114） | 已修复（v0.8.114） | `menus/test.lua` 状态行增量区域并集局刷、`InfoPanel:repaint_row` 单行刷新、`menu_builder.lua` 边缘面板 `dim_backdrop=not edge` 与 `modal.lua` 黑色底边线；已归档 v0.8.114 包 |
| 夜间首页↔我的书架整页切换先整屏变白再变黑（v0.8.113） | 已修复待真机复测（v0.8.113） | 16:22 v0.8.112 诊断确认 `to_shelf first`+`shelf_refresh ok` 与返回首页 `HomePaint mode=full` 为预期 full，无异常额外刷新；`repaint.lua` 新增 `home_shelf_transition_mode()`：夜间首页↔书架前 5 次返回 `ui`（GC16 PARTIAL 无白闪），第 6 次周期 `full` 清底，任意真实 full 后计数清零；正文返回首页仍 full；TC-329 静态+运行态 PASS，更新 TC-227/245/276/305/323/327，lint 与定向 32 例 PASS，tar/zip/filelist 可复现并完成飞书/NAS 回拉校验 |
| 首页返回残缺修复期间累积的猜测性代码（v0.8.104~v0.8.110） | 已清理（v0.8.112） | 删除返回重建新 Home、`_home_return_cleanup` 整内容区补刷、共享 `shelf_page` 镜像、扩展/临时诊断日志、`Screen.refreshFullImp` 监控、`arm_night_full_watch`、legacy 分支与 `direct_full` 兜底；保留 `night_call_base` 碰撞递归 full 放行、动态中继、`resume_render` pending full 保留和夜间漫画换页策略；生产 166 文件 / 40430 行，定向 30 例 PASS |
| 夜间正文点首页返回后页面下部残缺、旧正文残影（v0.8.111 根因修复；v0.8.112 清理收口） | 已修复并真机确认（v0.8.111，v0.8.112 清理完成） | 15:11 真机诊断 `xread-diag-20261227-151110.xml.zip` 确认 `legacy=false issued=true whole=true seq=3>4`、`seq=4>5`，用户复测不再复现；v0.8.112 清理猜测性重建/补刷/legacy 兜底/共享页码镜像与临时诊断，保留 `night_call_base` 碰撞递归 full 放行与动态中继；生产 40430 行，定向 30 例 PASS，tar/zip/filelist 构建可复现并完成飞书/NAS 回拉校验 |
| 夜间正文点首页返回后页面下部残缺、旧正文残影（v0.8.110 修复未闭环） | 未闭环（v0.8.110 真机仍复现） | 热更新动态中继修复了旧闭包失联，但 14:44 真机日志 `legacy=false issued=false` 表明 full 仍在 `_refresh` 碰撞递归中被二次降级 ui，由 v0.8.111 继续第二层根因修复 |
| 夜间正文点首页返回后下部残缺、旧正文残影（v0.8.109 修复未闭环） | 未闭环（v0.8.109 真机仍复现） | 改为返回重建全新 Home 实例后仍出现第二行左下两本缺失及正文残影，证明主因另在热更新 `UIManager._refresh` 旧闭包失联，由 v0.8.110 继续根因修复 |
| 夜间正文点首页返回后中部控制按钮栏永久缺失、底部最近阅读先残缺后部分恢复（v0.8.108） | 已关闭（v0.8.108） | 真机日志确认 `resume_render` 已入队真实 full，根因改为 v0.8.104 `refreshHomeOnReturn` 增量 `updateHero/updateSection` 图层替换与旧层立即释放；改为 `view:update(..., "page")` 整页重建 + `_mark_dirty("section")` 保留 5 秒补偿，新增 cards/actions/尺寸/入队区域/窗口栈诊断；TC-327 PASS |

## 已关闭（v0.8.78～v0.8.107）

| 原问题 | 状态 | 落地证据 |
|-|-|-|
| 夜间正文点首页返回后中部控制按钮栏残缺、底部最近阅读短暂残缺（v0.8.107） | 已关闭（v0.8.107） | 回退 v0.8.106 日间强制 full；`refreshHomeOnReturn` 标记返回清理并把 5 秒补偿区扩为完整 `content_dimen`（Hero+按钮栏+最近阅读），新增 `[HomePaint] resume mode/queued` 确认真实入队模式；TC-327/305/323/274 与定向检查 PASS |

## 已关闭（v0.8.78～v0.8.106）

| 原问题 | 状态 | 落地证据 |
|-|-|-|
| 正文点首页返回后中部控制按钮栏残缺、底部最近阅读短暂残缺（v0.8.106） | 已关闭（v0.8.106） | 日志 `HomePaint mode=full` 后仍按 `[partial]` 上屏；`repaint.lua` `resume_render` 保留 pending full，`close.lua`/`shelf_ui.lua` 复用首页返回走 `Repaint.full_mode()`；TC-274 单测 pending full 保留、TC-327 契约，定向和发布检查 PASS |

## 已关闭（v0.8.78～v0.8.105）

| 原问题 | 状态 | 落地证据 |
|-|-|-|
| v0.8.104 首页底部翻页进书架闪退（v0.8.105） | 已关闭（v0.8.105） | 诊断日志 `unknown SHARED.runtime.shelf_page`；`core/shared.lua` runtime 字段补登记 `shelf_page`；TC-327 增加真实 set/get 运行时校验并 PASS |

## 已关闭（v0.8.78～v0.8.104）

| 原问题 | 状态 | 落地证据 |
|-|-|-|
| 返回首页 Hero/最近阅读不刷新（v0.8.104） | 已关闭（v0.8.104） | `home_screen.refreshHomeOnReturn` 原地更新 Hero+Section；`close.lua`/`shelf_ui.lua` 返回路径调用；TC-327 PASS |
| 空目录弹窗阻止进正文（v0.8.104） | 已关闭（v0.8.104） | `open_book.lua` 合成占位章 + `open_chapter/prefetch` 空目录文本占位、跳过漫画下载；工具栏可换源；TC-327 PASS |
| 书架某页开书后返回跳第一页（v0.8.104） | 已关闭（v0.8.104） | `SHARED.runtime` 共享 `shelf_page`，`bookshelf_view/shelf_ui` 写入与恢复；TC-89/202/271/327 PASS |

## 已关闭（v0.8.78～v0.8.103）

| 原问题 | 状态 | 落地证据 |
|-|-|-|
| 插件管理「自动休眠」与「感应休眠」顺序及命名调整（v0.8.103） | 已关闭（v0.8.103） | `menus/boot_manage.lua` 卡片顺序改为 `cover_row, idle_row`，标题改名「定时休眠」；更新 `TC-225/228/320` 契约并 PASS；生产 Lua 40438 行、依赖边 669 无环 |

## 已关闭（v0.8.78～v0.8.102）

| 原问题 | 状态 | 落地证据 |
|-|-|-|
| 夜间返回首页残缺（full 被内部递归降级 ui）、夜间漫画翻页严重重影（v0.8.102） | 已关闭（v0.8.102） | `uikit/repaint.lua` `_night_full_depth` 放行真实 full 内部递归合并；夜间漫画换页走原生 partial 每 4 页真实 full 清底；lint、定向 `323/326/305/24/164` 与发布检查 `09/41/58/77/78/290/291` PASS；生产 Lua 40438 行、依赖边 669 无环 |

## 已关闭（v0.8.78～v0.8.101）

| 原问题 | 状态 | 落地证据 |
|-|-|-|
| v0.8.100 图标内容指纹被 stat 缓存、`icon_cache_dir` 永久缓存失败状态、连接探活 pending/状态标志残留（v0.8.101） | 已关闭（v0.8.101） | `uikit/icon_registry.lua` 删除 `icon_sig_cache` 每次重算源内容指纹、仅成功创建目录才写 `icon_dir_ready`；`net/backend.lua` `refreshConnStatus` 空地址/回调变更均清 `_conn_pending`，`withBackend` quiet 分支同步 `_local_net_down`；lint、定向 `09/58/199/325/236/174/291`、性能 `82/85` 与发布检查 `09/10/41/58/77/78/290/291` PASS；生产 Lua 40439 行、依赖边 669 无环 |
| v0.8.99 图标缓存在发布包升级后可能永久命中旧图、延迟写盘异常标志卡死（v0.8.100） | 已关闭（v0.8.100） | `uikit/icon_registry.lua` 缓存头加入插件版本/源大小/mtime/内容 hash（`bit` 指纹按 stat 缓存），`icon_mem` 键纳入签名；`Timer.after_global` 失败复位标志并同步落盘；`home/cards_hero.lua` 标题换行判断兼容 `\r`；模拟器验证跨版本与同 mtime 改内容均重渲；lint、定向 `09/10/41/58/77/78/160/199/220/228/254/290/291/314` 与 `82/85` 性能 PASS；生产 Lua 40439 行、依赖边 669 无环 |
| 首页构建图标重复光栅化、Hero 单行书名仍走多行排版（v0.8.99） | 已关闭（v0.8.99） | `uikit/icon_registry.lua` 新增图标位图磁盘/进程内缓存（键含路径哈希/size/btype/stride，mtime 失效，首帧延迟 0.3s 写盘，`Paths.root()` 定位目录）；`home/cards_hero.lua` 单行书名探针 `TextWidget` 快路径并按原生 `line_glyph_extra_height` 对齐高度/基线（43px/33px，回退保留 `TextBoxWidget`）；同进程插桩 12 图标 19.88→9.25ms、单行标题约 3.06→1.71ms；`82_home_build_perf` 两轮中位 49.2/54.9ms（基线 56.6ms，WSL 噪声），`85_shelf_build_perf` 中位 41.1ms 持平；lint、定向 14 项与发布检查 `09/10/41/58/77/78/290/291` PASS；生产 Lua 40385 行、依赖边 669 无环 |
| 白天「更多」面板全屏压暗导致多余整屏刷新（v0.8.98） | 已关闭（v0.8.98） | `panels/more_panel.lua` 恢复 `dim_backdrop = not flush`，白天贴边/半屏「更多」仅刷面板区域 1072×776=831,872 px，整屏 1,552,256 px，面积 -46.4%；居中弹窗保持压暗（`35_modal_darken` 亮度极差 0.00）；`18_more_panel` 复测 PASS（ratio=0.536），更新 `TC-227/229` |
| 与后端偶发断开误报、唤醒后短时不可达被当服务异常（v0.8.98） | 已关闭（v0.8.98） | 诊断包显示唤醒/空闲时 TCP 返回「主机不可达」，后端 `/health` 实测 200（约 55ms）；`net/backend_probe.lua` 新增 `is_local_net_error` 识别链路类失败；`net/backend.lua` 不写 25s 冷却、不弹服务异常/改地址，顶栏显示「未联网」，`refreshConnStatus` 成功恢复并清 `_backend_down`；`menus/autosleep.lua` 唤醒重试 3→6 次（约 15s）；`home/home_ticker.lua` 本机断网 8s 快重探且不弹软提示；`core/activity_status.lua` 新增「未联网」；新增 `TC-325`，更新 `TC-174/236` |
| 首页 Hero / 书架徽标构建重复实现（v0.8.97） | 已关闭（v0.8.97） | `uikit/ui_primitives.lua` 新增共享 `BadgeOutline`/`outlined_badge`（每徽标 2 个 `TextWidget`、8 方向描边绘制偏移、`Safe.safe` 释放）；`home/cards.lua` 与 `uikit/full_shelf_view.lua` 删除各自重复徽标实现并委托共享原语，整页书架每卡少建 7 个 `TextWidget`；`home/cards_hero.lua`「最近阅读」eyebrow 由 `TextBoxWidget` 改单行 `TextWidget`（`max_width` + `truncate_with_ellipsis`）；lint PASS、定向 12 项 + 01_shelf_smoke + 发布后 6 项 PASS、perf 2/2 PASS（`home_build` 静态段 24.3→20.3ms、`shelf_build_cards` 20.2→16.5ms）；生产 Lua 40165→40142 行 |
| 首页构建与书架构建耗时偏高（v0.8.96） | 已关闭（v0.8.96） | `host/shelf_ui.lua` 删除 `showMiuiShelfGrid` 在 `MiuiShelf.show` 后重复的封面准备/遍历 `updateItem`；`home/cards.lua` 书架卡片标题、`home/cards_hero.lua` Hero 四行信息、`home/layout_dashboard.lua` 日期/统计副文案改单行 `Ui.text` 直出；`uikit/ui_scale.lua` metrics 数值比较 + dp 嵌套缓存 + line 缓存；`uikit/tokens.lua` `M.tf` role face 缓存；perf 2/2 PASS：`home_build` 中位 65.3→53.3ms（-18.4%）、`shelf_build` 44.4→38.5ms（-13.3%）；lint、定向 12 项与发布检查 5/5 PASS |
| 插件管理「开合盖休眠」文案不直观（v0.8.96） | 已关闭（v0.8.96） | `menus/boot_manage.lua` 改名为「感应休眠」，开关样式/霍尔 `close=sleep open=wake` 双向行为与说明保留；同步 `TC-225/228/319/320/324` 断言，228 模拟器截图确认显示「感应休眠 / 本机不支持」 |
| 夜间由正文点「首页」返回首页整屏旧正文重影/页面残缺（v0.8.95） | 已关闭（v0.8.95） | 诊断包 `xread-diag-20261226-104209.xml.zip` 显示 10:41:40 `[home_return]` 返回首页、非唤醒路径；根因夜间 `_refresh` 把 `full` 无条件降级 `ui`，v0.8.94 GC16 包装仍下发 `UPDATE_MODE_PARTIAL`，PW3 无法清整屏旧帧。回退 `request_wake_cleanup`/`_wake_cleanup`；`uikit/repaint.lua` 新增 `_home_full_once`/`arm_home_full`/`cancel_home_full`/`home_set_dirty`/`home_show`，夜间仅首页整屏切换原样放行一次真实 `full`，普通刷新保持 GC16 PARTIAL 非闪；`resume_render` 自动放行；`home/home_view.lua`、`quick/close.lua`、`host/shelf_ui.lua`、`uikit/full_shelf_view.lua` 统一走新入口；`menus/autosleep.lua` 移除唤醒清屏；保留「开合盖休眠」与霍尔双向唤醒。更新 `TC-323/324/225/227/245/305/322`，基线 40150/669；lint 与定向 15 项 PASS，未执行全量回归 |
| 夜间漫画/正文/目录/工具栏/弹窗/管理页残影与白闪、「更多」连续闪烁；唤醒/返回首页页面不全（v0.8.94） | 已关闭（v0.8.94） | `uikit/repaint.lua` 新增 `install_night_gc16_ui()` 包装 `Device.screen.refreshUIImp`，夜间临时将 `waveform_ui` 换为 `waveform_full`（PW3 GC16=2）后恢复，实现 `UPDATE_MODE_PARTIAL` 非闪高保真清底；`request_wake_cleanup` 放行夜间唤醒后首次真实 `full` 一次并设 0.8s 兜底整屏 `full`；`reader/comic_plate.lua` 夜间加载牌统一 `ui` 并移除 `fast`(DU)；`menus/autosleep.lua` 唤醒请求清底且 `set_cover_enabled` 日志 `close=sleep open=wake`；`menus/boot_manage.lua` 改名「开合盖休眠」并更新说明（一行不撑高，228 实测 `rows_h=1345 <= 1448`）；新增 `TC-324`，更新 `TC-323/225/228/230/319/320/322`，基线 40146/669；定向用例与 lint PASS，未执行全量回归 |
| 夜间漫画/目录/翻页/工具栏闪白、更多按钮连续闪烁、首页弹窗内容残留（v0.8.93） | 已关闭（v0.8.93） | `uikit/repaint.lua` 新增 `night_eink()`，e-ink 夜间 `_refresh` 把 full/partial/flashui/flashpartial→ui、[partial]→[ui] 非闪上屏；`session/open_book.lua` 本地 CBZ 秒开不显示加载牌，`reader/comic_plate.lua` 夜间改 fast(DU)；`uikit/modal.lua` 标记 `_xread_modal_surface`/`frame_dimen`、区域外扩 6px 并在新模态前撤销 `dialog.restore`；新增 `TC-323`、更新 `TC-309` 日间口径；基线 40084；定向与模拟器 59/90 PASS |
| v0.8.90 诊断日志暴露的唤醒 session 护栏与简繁热重载定位失败（v0.8.92） | 已关闭（v0.8.92） | `menus/autosleep.lua` `onResume` 改 `shared.session:get("open_path")`，避免护栏异常中断唤醒后时钟恢复；`core/local_util.lua` `hotReload` 回调取 `SHARED.runtime:get("ui")` 新 ReaderUI 并在 `current_ui.document` 可用时发 `GotoPage`/更新 footer，失败回退旧 ui；更新 `TC-308`、新增 `TC-322`；基线 40029 / local_util 554；定向 17+ 项与模拟器 PASS |
| 夜间正文返回首页残缺/残影；夜间漫画图片也被反色（v0.8.91） | 已关闭（v0.8.91） | `uikit/repaint.lua` 夜间稳态 `home_transition_mode()` 返回 `Repaint.full_mode()` 清整屏残影；`reader/reader_night.lua` `applyComicNightMode` 仅对 `.cbz` 设置 `doc.configurable.nightmode_document=1/0` 抵消全局反色并清 `resetCallCache`；更新 `TC-245/274/308`、新增 `TC-321` 静态 + 纯 Lua 单测；定向 17 项 PASS |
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
| 小说段落缩进仍需手动开关，关闭后首行顶格且源文本过多/过少空白会叠加 | 已关闭（v0.8.86） | `feature/feature_book_settings.lua` 删除 `para_indent` 分支与 `text-indent: 0 !important` 覆盖；`panels/book_settings_panel.lua` 删除 `indent_row`，小说/漫画页面管理统一 `card({ footer_row, type_row })`；`core/local_util.lua` `trimUnicodeSpaces` 统一剔除半角/全角/NBSP/U+2000–200A/U+202F/U+205F/制表符/BOM，配合 `chapterHtmlHead` 的 `p { text-indent: 2em }` 自动纠正无缩进与过多/过少缩进；更新 `TC-260/262/263/318` |
| 章节正文逐行 HTML 转义重复三次 gsub | 已关闭（v0.8.88） | `core/util.lua` `htmlEscape` 改单次 `[&<>]` gsub 查表（~9.6KB×2000 次 1031.2→609.4ms，约 1.69×）；`core/local_util.lua` `textToHtmlParas` 整段先转义再按行 trim+包裹 `<p>`（80 行×500 次 375.0→250.0ms，约 1.50×）；语义逐字符一致 |
| 段首空白清理与繁简转换位于章节/正文高频热路径 | 已关闭（v0.8.87） | `core/local_util.lua` `trimUnicodeSpaces` 改 `WS_ASCII` + `ws_len_at`/`ws_len_end` 字节边界扫描 + 单次首尾切片（80 行×200 次混合缩进 468.8→15.6ms，约 30×；无缩进 234.4→15.6ms，约 15×）；`core/zh_convert.lua` 改 UTF-8 字符类 `gsub` 映射（中文为主 9.38→5.31ms/call，约 1.77×）；语义与输出逐例一致 |
| 全量回归 TC-62/63 长稳 GC 后 Lua 堆逐轮增长超阈值 | 已关闭（v0.8.87） | `core/poll.lua` 轮询完成分支补 `entry.fn = nil`；`net/async_http.lua` 三处完成/取消分支同步清 `entry.fn`，释放持久 scope `_cleanups` 对 `tick/step/req` 闭包的长期引用；TC-62 `lua_after_gc drift` +1585KB→+88KB PASS，TC-63 10 轮 PASS |
| 正文设置页「简繁转换」选中态与页面类型样式不一致、「书籍类型」文案不直观 | 已关闭（v0.8.89） | `panels/book_settings_panel.lua` 的 `zh_row` 分段补传 `invert=true`，选中项黑底白字；「书籍类型」改为「页面类型」；更新 `TC-318` 与 `dev/autotest_flows.lua` 流程文案，`TC-317` 漫画最坏布局仍 `scroll=false vbar=false` |
| 插件管理「合盖休眠」「密码锁屏」仍是带箭头跳转样式，与开关语义不符 | 已关闭（v0.8.89） | `menus/boot_manage.lua` 两行改为右侧加粗 `开/关` 无箭头样式（合盖不支持显示「本机不支持」，「密码修改」保留箭头）；`menus/pinlock.lua` 的 `ui_state().lock_value` 统一 `开/关`；同步 `tests/lib/pinlock_unit_test.lua` 断言与 `TC-237` 原地刷新契约 |
| 「关于本机」设备固件带 `(~~otaVersion~~)` 括号且缺 `v` 前缀 | 已关闭（v0.8.89） | `menus/update_about.lua` 去掉半角/全角括号内容，纯数字版本前补 `v`（`5.16.2.1.1 (~~otaVersion~~)` → `v5.16.2.1.1`）；展示行加 `device_firmware` key，模拟器日志补 `about_device_firmware_show=`，`TC-256` 断言展示值无括号；新增 `TC-319` |
| 插件管理「合盖休眠」未位于「密码锁屏」之前 | 已关闭（v0.8.90） | `menus/boot_manage.lua` 渲染顺序核实为开机界面→书架布局→休眠管理（自动休眠→合盖休眠）→锁屏管理（密码锁屏→密码修改）；`TC-320` 增加源码顺序契约防回退 |
| 正文设置页选项改动导致菜单栏/面板整屏闪烁 | 已关闭（v0.8.90） | `panels/book_settings_panel.lua` `repaintDialog` 改 `Repaint.region_of` 局部刷新，开关/列表/目录滑动/字体字号回调传入对应行控件；`panels/menu_builder.lua` `SegItem` 记录区域，`MenuBuilder.segmented` 只刷分段控件区域 |
| 解除休眠白天先黑后白、夜间先白后黑整屏反相闪 | 已关闭（v0.8.90） | `menus/pinlock.lua` `show_screen` 改 `Repaint.transition_mode()`，`show_lock`/`unlock_success`/`on_suspend` 改 `Repaint.panel_mode()`，`close_held_screensaver` 临时抑制系统屏保关闭时的 `full` 刷新并由解锁流程统一收口；更新 `TC-238/239/240/241` 与 `pinlock_unit_test.lua` |
| 维护管理按钮缺少统一按压瞬间反馈 | 已关闭（v0.8.90） | `panels/setting_rows.lua` `SegButton` 新增 `_pressed` 瞬态，按下立即黑底白字并经 `on_dirty` 局部刷新，0.12s 后恢复选中态/执行业务回调；`menus/test.lua` 9 个按钮创建点统一接入；新增 `TC-320` 与 `segbutton_unit_test.lua` |
| 继续拆剩余头部热点文件 | 本轮不做 | 按用户决定单独立项，不纳入本轮整改 |

## 仍开放

### 1. 生产代码行数几乎没有余量（每批发布硬门槛）

当前 `40231 / 40231` 行，余量 **0 行**。任何新功能、兼容层或测试辅助代码，只要不能先净删等量旧代码或注释，就会撞上 40231 行基线硬上限。

### 2. 验证债务已关闭（v0.8.87）

最后一次完整全量回归仍为 **v0.8.87 的可续跑全量回归 315/315 PASS**（`tests/.resume/full.tsv` 已 PASS 315 条、未过 0 条；按可续跑约定跳过此前已 PASS 的 312 条，补跑 `10_package_consistency` / `62_open_cycle_soak` / `63_xchapter_cycle_soak` 全部转 PASS，报告 `tests/reports/20261225-203156`）。v0.8.87 已同步通过 lint、定向用例 `302_0864_compat_cleanup` / `82_home_build_perf` / `85_shelf_build_perf` 3/3 PASS；v0.8.85～v0.8.86 期间的段落缩进/书籍类型分段切换/面板显示/日志版本等改动均由全量用例覆盖；v0.8.84 临时启动的全量状态备份为 `tests/.resume/full.tsv.bak-20261225-0884-partial-22`，本轮续跑阶段备份为 `tests/.resume/full.tsv.bak-20261225-0887-resume`。 v0.8.88 为纯性能优化定向验证：lint PASS，`09/260/78/155/297/301/302/10/117/41/133/22/82/85` 共 14 项 PASS（报告 `tests/reports/20261225-210559`～`20261225-213453`），本轮未重新跑全量回归。v0.8.89 为三项真机 UI 调整：lint PASS，新增 `TC-319` 并更新 `TC-317/318/237/235/256` 与 `pinlock_unit_test.lua`，定向 14 项 PASS（`319/318/317/237/235/256/306/312/290/10/78/14/41/102`，报告 `tests/reports/20261225-220619`），并完成行数基线与发布一致性复核 12 项 PASS（`294/295/296/298/301/302/290/319/78/10/14/41`，报告 `tests/reports/20261225-221512`），本轮未重新跑全量回归。v0.8.90～v0.8.93 继续按定向用例验证并在各版本发布记录中落盘。v0.8.94 为夜间 GC16 高保真局刷、唤醒整屏清底与开合盖休眠修复：lint PASS；新增 `TC-324`，更新 `TC-323/225/228/230/319/320/322`；定向用例覆盖 `09/10/14/41/78/126/138/139/225/228/230/245/274/290/294/301/302/305/306/307/308/309/310/313/314/319/320/321/322/323/324` 并全部 PASS（报告 `tests/reports/20261226-102234`、`20261226-102408` 等；首轮 228 说明换行撑高、322 单测缺 repaint mock 已修复并复测）；未重新跑全量回归，最近完整全量仍为 v0.8.87 的 315/315 PASS。v0.8.95 为夜间正文返回首页重影修复：lint PASS；更新 `TC-323/324/225/227/245/305/322`；定向 15 项（`09/13/225/227/228/230/243/245/290/305/319/320/322/323/324`）PASS（报告 `20261226-110959`，单测 `323` `20261226-110852`，`243/290` `20261226-110828`）；未重新跑全量回归。v0.8.96 为性能优化与「感应休眠」改名：lint PASS；同步 `TC-225/228/319/320/324` 与 `TC-156`（shelf_ui 行数下限 180→160），基线 40165/669（166 文件）；定向 12 项 PASS（`20261226-115305`，`156` 调整下限后复跑 `20261226-115516`），性能 2/2 PASS（`home_build` 65.3→53.3ms、`shelf_build` 44.4→38.5ms，报告 `20261226-115538`），发布检查 5/5 PASS（`20261226-115845`）；未重新跑全量回归，最近完整全量仍为 v0.8.87 的 315/315 PASS。v0.8.97 为首页 Hero 与书架徽标构建优化：lint PASS；基线 40142/669（166 文件）；定向 12 项 PASS（`20261226-123708`），`01_shelf_smoke` PASS（`20261226-124311`），性能 2/2 PASS（`home_build` 中位 59.7→58.2ms、`shelf_build` 中位 42.9→42.6ms；静态段 24.3→20.3ms、卡片构建 20.2→16.5ms），发布检查 6 项 PASS（`20261226-124545`）；未跑全量回归。v0.8.98 为本机断网/唤醒连接稳定性 + 白天更多面板取消压暗：lint PASS；基线 40231/669（166 文件，依赖边实测 668 无环）；更新 `TC-174/236/227/229/18`、新增 `TC-325`；定向 15 项（`174/236/227/229/325/18/183/310/322/268/298/302/35/181/78`）PASS，`09/10/41/58/290/77` 发布检查 PASS；`18` 实测更多面板 ratio=0.536、刷新面积 -46.4%，`35` 居中弹窗遮罩幂等 PASS；后端 `/health` 200（约 55ms）；未跑全量回归，最近完整全量仍为 v0.8.87 315/315 PASS。

### 3. 诊断日志发现但本轮未修的两处遗留

- **冷启动正文内点「更多 → 系统管理」仍会退出阅读**：`xread-diag-20261225-145825.zip` 显示 v0.8.81 在 14:48:29 出现 `[XRead][HomePaint] mode=ui gen=2` + `menu_close_repaint`，14:48:32 又 `open_book` 并 `close_book switching=true read=0s`；v0.8.81 的 `openReaderMenuFromHome`/`reader_alive` 只覆盖部分路径，FileManager 实例未就绪的冷启动场景仍会复现。14:52:10 漫画正文点系统管理未退出，说明触发条件与具体阅读器/冷启动状态有关。
- **`close_book` 日志阅读时长恒为 0**：`xread/quick/close.lua` 第 76～78 行先清 `session.read_start`，第 109～113 行才计算 `read=os.time()-read_start`，导致日志恒为 `read=0s`（阅读时长统计本身不受影响）。

## 下一步顺序

1. **行数上限**：继续作为每个批次的硬门槛，每批生产行数 ≤ 40231，新增代码先净删等量旧代码。
2. **验证方式**：后续发布继续执行完整回归（`tests/run_all.sh --resume`，逐用例落盘、跳过已 PASS、可续跑）；如改动核心热路径或装配层，完成后补一轮从头全量。
3. 架构整改任务 1～3 已关闭，无待办项；如新改动触碰 `TC-310` / `TC-311` / `TC-297` 契约边界，先按契约修复再发布。 v0.8.95 为夜间正文返回首页重影修复：lint PASS；更新 `TC-323/324/225/227/245/305/322`；定向 15 项（`09/13/225/227/228/230/243/245/290/305/319/320/322/323/324`）PASS（报告 `20261226-110959`，单测 `323` `20261226-110852`，`243/290` `20261226-110828`）；未重新跑全量回归，最近完整全量仍为 v0.8.87 的 315/315 PASS。v0.8.96 为性能优化 + 「感应休眠」改名：lint PASS；基线 40165/669（166 文件）；定向 12 项 PASS（`20261226-115305`，`156` 复跑 `20261226-115516`），性能 2/2 PASS（`home_build` 65.3→53.3ms、`shelf_build` 44.4→38.5ms，报告 `20261226-115538`），发布检查 5/5 PASS（`20261226-115845`）；未跑全量回归。v0.8.98 为本机断网/唤醒连接稳定性 + 白天更多面板取消压暗：lint PASS；基线 40231/669（166 文件，依赖边实测 668 无环）；更新 `TC-174/236/227/229/18`、新增 `TC-325`；定向 15 项（`174/236/227/229/325/18/183/310/322/268/298/302/35/181/78`）PASS，`09/10/41/58/290/77` 发布检查 PASS；`18` 实测更多面板 ratio=0.536、刷新面积 -46.4%，`35` 居中弹窗遮罩幂等 PASS；后端 `/health` 200（约 55ms）；未跑全量回归，最近完整全量仍为 v0.8.87 315/315 PASS。
