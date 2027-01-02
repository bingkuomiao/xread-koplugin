# xread.koplugin 测试用例归档

> 目的：每次大改动后跑同一套用例，结果可比对、截图可回溯。
> 所有脚本在 **WSL Ubuntu** 内运行，路径以本目录（仓库 `tests/`）为基准。
> 后端：0.7.19 起统一 `http://127.0.0.1:7777`（本机 xread 服务，WSL1 共享 localhost 可直接连）；离线验收用例（180/181/182/184）用 `seed_offline_address()` 把地址临时钉到无人监听的 `127.0.0.1:9`，结束时 `settings_restore` 还原。

## 目录结构

```
tests/
├── CASE_INDEX.md          本文件：用例索引 + 判定规则 + 坐标基准
├── lib/                   公共库与夹具生成器：模拟器启停、标记等待、断言、截图
├── cases/*.sh             257 个用例（255 个进全量，82/85 为性能用例）
├── perf/                  性能子集
├── reports/<时间戳>/      每次运行归档：SUMMARY.md + 逐用例日志 + 截图（不入库）
├── webdav_e2e.sh          真实 WebDAV 端到端热更新（本机 7777，手工用例）
└── run_all.sh             统一入口（--resume / --only / --perf / --quick）
```

## 用例清单

| ID | 名称 | 触发方式 | 核心断言 | 耗时 |
|---|---|---|---|---|
| 01_shelf_smoke | 书架加载 + 封面防御 | `XREAD_AUTOTEST=shelf` | `mode=shelf` 标记、截图>20KB、0 图片格式错误、无致命异常 | ~90s |
| 02_reading_open | 开书进正文 | `XREAD_AUTOTEST=open` | `mode=open` 标记、`opening file` 日志、正文截图 | ~90s |
| 03_toolbar | 阅读工具栏 | `open` + `FLOW=panel` | `flow=panel` 标记、`ReaderToolbar build` 日志 | ~90s |
| 04_catalog | 章节目录 | `open` + `FLOW=catalog` | `flow=catalog` 标记、目录截图（章节列表/当前章高亮人工复核） | ~90s |
| 05_back_to_shelf | 正文返回书架 | `open` + `FLOW=panel` + 点(918,313) | `tapped 书架`、`close_book_to_shelf done`、点击前后截图（后台缓存停止日志仅条件出现，不作失败条件） | ~100s |
| 06_home | xread 首页（自绘） | `XREAD_AUTOTEST=home` | `mode=home` 标记、hero 卡/网格截图 | ~90s |
| 07_stats | 阅读记录 | `open` + `FLOW=stats` | `flow=stats` 标记、无 `reading stats failed` | ~90s |
| 08_toolbar_catalog_tap | 工具栏点目录 | `open` + `FLOW=panel` + 点击 | `tapped 目录` 日志、点击前后两张截图 | ~100s |
| 09_syntax | 全量 Lua 语法 | LuaJIT `loadfile` | 部署目录所有 `.lua` 可解析 | <5s |
| 10_package_consistency | 交付包一致性 | md5 | zip / 源码 / WSL 部署三方逐文件匹配 | <5s |
| 11_paging_footer | 连续翻页页脚一致性 | `open` + `XREAD_AUTOTEST_JUMP` + N 次点击 | `footer_title` 条数 ≥ N/2、全部 `v=ok`、无 `footer_mismatch` | ~120s |
| 12_catalog_jump_footer | 目录跳章页脚一致性 | `open` + `FLOW=catalog_jump` + `XREAD_JUMP_TO` | 跳章后有 `footer_title`、全部 `v=ok`、无 `footer_mismatch` | ~90s |
| 13_title_consistency | 四处标题一致性 | `open` + `XREAD_AUTOTEST_JUMP` + `FLOW=title_probe` | `data / toolbar / footer / catalog` 四项归一后逐字相等（NBSP、双向控制符、页脚页码先剥离） | ~130s |
| 14_release_state | 阅读状态释放语义（O4） | `home` + `FLOW=release_state_unit` | `noforce=false`（换章窗口不许清）、`force=true`、`cleared=true`、`books_keep=true`、`verdict=PASS` | ~30s |
| 15_end_tail | 末章追加三级决策（R6/O8） | `home` + `FLOW=end_tail_unit` | `inc=incremental`、`reload=reload`、`skip=skip`、nil 输入安全、`verdict=PASS` | ~30s |
| 16_catalog_3000 | 3000 章目录构建成本（R3/O6）+ 内存基线（O3） | `home` + `FLOW=catalog_3000_unit` | 分页算对（pages=ceil(3000/12)=250）、建第 200 页不比第 1 页慢一个量级（`build200 <= 3*build1+30ms`）、记录章节表内存 | ~30s |
| 17_shelf_merge | 书架刷新「合并不覆盖」（Q3）：本地顺序优先、新书追加、进度取较新 | `home` + `FLOW=shelf_merge_unit` | `order=A书,B书,C书`、`a_idx=300`、`verdict=PASS` | ~30s |
| 18_more_panel | 「更多」上半屏面板（0.6.224） | `home` + `FLOW=more_double` | 卡片贴顶（top ≤6% 屏高）、高度 45%–68%、左右居中边距差 ≤40px | ~40s |
| 19_about_font | 「关于本机」三行版本与「检查更新」同字号 | `home` + `FLOW=about` | 4 行都画出、行高一致（101） | ~40s |
| 20_swipe_single | 边缘横滑「划一次即执行」 | `open` + `FLOW=swipe_unit` | `ret=true`、`confirm=nil`、无 `swipe_confirm ok=0` | ~70s |
| 21_menu_close_repaint | KOReader 菜单关闭后补整屏 full | `home` + `FLOW=menu_watch_unit` | 出现 `menu_close_repaint` 且菜单正常关闭 | ~40s |
| 159_301_nickname | 昵称长度上限与折行 | 静态 + luajit 单元 | `U.display_width` 10 汉字=20 单位、11 汉字拒；两处设置都传 `validate`；工具栏 `multiline` | ~20s |
| 160_302_brand_logo | 首页品牌 logo | 静态 + PIL 资源体检 | `Registry.asset` 存在且校验文件、仅「末尾 X 且前面有字」替换、边长跟「阅」字宽 1.06、资源正方形带 alpha、`is_icon` 夜间链 | ~20s |
| 169_require_paths | 动态 require 路径有效性 | 静态扫描 + luajit 真加载 | 所有 `require(..., "xread.*")` 字面量都能映射到实际文件；按 `local_util` 里的懒加载名能真 require 到 `zh_convert` 并 `汉字↔漢字` 双向转换（0.7.0 搬目录时这行漏改，`Err.safe` 静默吞掉 → 简繁失效且全过程无人报错） | ~5s |
| 170_comic_cache_window | 漫画缓存窗口 / LRU / 容量真文件系统单测 | 静态契约 + luajit | `trimBook` 窗口内全保、散落包按 mtime LRU 淘汰、回收后真实总量 ≤ `comic_cache_mb`、散落不足时边界不越界；`trimGlobal` 多路径 protect；`comic_open` 窗口/重排/裁剪/全局保护源码契约 | <5s |
| 171_comic_multi_book_protect | 多书全局窗口保护（0.7.10 方案 B） | 静态契约 + luajit | `recentIndexByStem` 从磁盘包名反推话号兜底；A 书窗口不被 B 书开书时的全局回收删掉 | <5s |
| 172_comic_read_index | 本地漫画话号文件读写与兜底 | 静态契约 + luajit | `xread_comic_read.json` 的 set/get/indices、非法输入不写入、坏文件按缺失退化 | <5s |
| 173_open_sync_addr_tap | 开书进度优先级 / 地址归一化 / 穿透护栏 / 日志去重（0.7.13） | 静态契约 + luajit | 云端只在比本地更靠后时接管（`cloud > start`）、显式 `opts.index` 不拉云端；`clean_url` 折 `#/` 且保留 query；`split_address` 拆整条链接、拦 `127.0.0.0`、保留 https；`TapBox` 跨控件 0.15s 去重早于 debounce；`[ERR]` 单写、网络失败不打栈、A/B/A 交替折叠 | <5s |
| 174_conn_status_plate | 顶部连接状态及时更新 / 加载牌文案随云端接管（0.7.14） | luajit 单测 + 静态契约 | `setConnecting` 让联通标志回未知、不再压住操作态；`pushConnStatus` 唯一写入口（同步 `_health_ok`）；`refreshConnStatus` seq 丢弃过期结论、`flushConnStatus` 关页补推且未确认连通时真探；地址/账号/设置页关闭接线；登录成功写已连接、失败只探通断；`ActivityStatus` 注入 `mount_core`（否则装配失败）；`ComicPlate.set_title` 与云端接管后重命名 | <5s |
| 175_cache_policy_unify | 小说/漫画缓存策略融合（0.7.15） | luajit 单测 + 静态契约 | `JC.window` 对称/不对称窗口与裁到 1；`JC.plan_evict` 的 `keep=0`（窗口外全删）、`keep=n`（散落只留 n）、额度刀、`over` 回报、受保护项超额度只报不删；`removePack` 连带清 `.done/.man`；`JC.throttle` 三态与 force 放行；两套缓存都必须走同一份计划（不许本地 LRU/本地窗口） | <5s |
| 176_stall_watchdog | 常开卡顿看门狗（0.7.16） | luajit 单测 + 静态契约 | `Perf.stall_rule` 打表：200ms 阈值上下沿、重绘归 paint、10s 待机线、可配阈值、缺参不报错；静态：`stall_watch` 里不许有 `enabled()` 闸（常开）、先 `initLogTap` 再装、限流 3s/500 行/60s 汇总三个常量都实际生效、明细行走 `logger.warn` + `xread ` 前缀、`Perf.phase` 不再受 XREAD_PERF 限制 | <5s |
| 177_catalog_snapshot_order | 目录快照时序与缓存返回值（0.7.17） | luajit 单测 + 静态契约 | 静态：`is_comic` 计算/赋值先于首次 `_cacheSignature`、`isComic(self.book)` 全文件只算一次、`_refreshCacheRows` 不再用 `or` 链回退重算（快照里 `nil` 就是「未缓存」的结论）、无快照时回退分支仍在、`ChapterCache:trimBook` 第二返回值改 `#list - n_removed`；`CacheStates.collect` 实测逐行各算一次、未缓存行写的就是 `nil`、倒序按章节号入桶 | <5s |
| 178_idle_scan | 全盘扫描挪空闲期（0.7.17） | luajit 单测 + 静态契约 | `Idle.due` 打表（quiet/max_wait 边界、缺参不放行、可配）；挂 `InputEvent` 钩子且只装一次；无输入满 quiet 才跑；同键重排不重置 max_wait（一直翻页也按时回收）；cancel 后迟到拍为空操作；静态：`gcSoon` 与漫画全局 `trimGlobal` 都走 `Idle.schedule`、单书 `compute_trim` 不再夹带 `trimGlobal`、无裸 `scheduleIn` | <5s |
| 179_audit_fixes | 0.6.290→0.7.17 审查修复 P1/P2/P3（0.7.18） | luajit 单测 + 静态契约 | P1：`doc_switching_gen` 递增 + 6.5s 同代兜底清标志（带 warn 留痕），回书架/回首页显式清零早于 `_commitReadProgress`，`onCloseDocument` 不许清（换章会误放行）；`clear_session` 一并清 gen。P2：延迟 trim 用排期捕获读点（`reading_fixed`）、签名变化归零 `_cache_idle`、TapBox 去重收窄到同一输入帧（`Idle.frame()`）并升 warn、`clean_url` 只压 path 段保留 query。P3：`Perf.phase` 5s TTL、坏包校验失败关加载牌、EOCD 只认末尾合法记录（实测带伪签名前缀仍取合法尾条目数）、`removePack` 返回真实结果且 `trimBook/trimGlobal` 按真实删除数计票 | <5s |
| 180_check_update_async | 检查更新异步化（0.7.19） | `home` + `FLOW=check_update` | 调用 0.3s 后定时器按时跑（`ui_ok=true`，不冻 UI）；结果卡 3.5s 后仍在屏（`live=true`）；失败给出具体中文原因，不含 `EXdddd` | ~15s |
| 181_test_conn_reason | 测试按钮结论给具体原因（0.7.19） | `home` + `FLOW=test_conn_panel` | 测试管理状态行含「连接失败」+ 中文原因（被拒绝/超时/不可达…），不出现 `EXdddd` | ~15s |
| 182_diag_export_async | 日志导出异步不卡顿（0.7.19） | `home` + `FLOW=diag_export_async` | 调 `export_diag()` 耗时 <0.5s（`ui_ok=true`）；子进程产出诊断包且结果 `ok=true`，上传失败原因非 nil / 不含「HTTP nil」 | ~25s |
| 183_0719_contracts | 0.7.19 无网修复静态契约 | 静态（grep 断言） | 弹窗标题统一「服务异常」；检查更新走 `withBackend` + `runUpdateCheckAsync` + 具体原因；探针/健康检查/HTTP 取原文原因；`exportDiag` 子进程 + 轮询；`openBook` 离线 `offline_catalog` 且与阅读器目录同款（`back_label=返回`）；诊断日志入 `xread-diag` + `Diag.cleanup` + 2MB 轮转；目录只有一处 `CatalogView:new`（`openCatalogView`）；第二轮同类复查：backend/async_http/prefetch/shelf_ui/update/client/pack/bookshelf_view/cover_cache 改取原文原因（E 号仅进日志），`showShelfManage`/`doMoveGroup`/`chooseBookToCache` 改 `withBackend` + `runQuiet` |
| 184_offline_catalog | 离线目录页与阅读器同款（0.7.19） | `home` + `FLOW=offline_catalog` | 离线点目录有缓存、正文未缓存的书：打开目录页且 `back=返回`；调 `on_back()` 后目录关闭并回到书架（`shelf_back=true`） | ~25s |
| 185_update_install_async | 更新安装不阻塞 UI（0.7.19） | `home` + `FLOW=update_install_async` | 两次 `applyUpdateFlow` 调用均 <0.5s 返回（`running=true`）；安装在子进程执行（`child=true`）；失败卡显示原文且不含 E 号；成功提示含变更/未变更数（`changed=true`） | ~25s |
| 186_cloud_progress_async | 开书云同步异步化（0.7.19） | `home` + `FLOW=cloud_progress_async` | `openBook` 调用 <0.4s 返回；等待云端进度期间主线程定时器照常触发（`ticked=true`）；云端更靠后章节接管（`start=2`）并回写进度（`dur=1`） | ~25s |
| 187_prev_chapter_autoload | 小说在读章上一章无条件自动加载（0.7.19） | `home` + `FLOW=prev_chapter_autoload` | 夹具让 `_uiHasOverlay()` 恒真（旧调度器会让路到 60s）、当前章已缓存而上一章未缓存：8s 内上一章落盘（`cached=true`，实测 0.91s）；日志有 `delegate index=2 target=1` 与二次 `skip index=1 reason=cached`（已缓存才跳过） | ~20s |
| 188_hero_landed_chapter_no | 首页 hero 冷启动章号走落盘字段（0.7.19） | 静态契约 + luajit | 5 个进度落盘点都传 chapters；`updateShelfProgress` 用 `ChapterNo.pos(+1)` 写 `durChapterNo/chapterTotalNo/durChapterNoAt`；mergeShelf 保留三字段；hero 以 `durChapterNoAt==dur` 为门禁优先读落盘字段、保留 chapterPos 回退；真数据 458 含 5 条无编号 → pos454=第449话/共453话（旧回退 454/458） | <5s |

### 为什么补 17/18（0.6.190）

- **17**：用户点「刷新」后书架顺序被打回后端顺序、本地刚读到的进度被旧值覆盖 —— 根因是 `putShelf` 整体覆盖。改成 `mergeShelf` 后，这条规则必须能被单测钉住：本地顺序优先、后端新增追加、进度按 `durChapterTime` 取较新。用例直接构造「本地 A(300) + B」对「后端 B(3) + C + A(5)」，断言 `A书,B书,C书` 且 A 仍是 300。
- **18**：0.6.190 曾把「更多」贴右上角，0.6.191 回退居中；0.6.224 按用户要求改成顶部对齐、约占 56% 屏高的上半屏面板，用例同步改为断言贴顶、高度与左右居中。顺带记录一个坑：Xvfb 无窗口管理器时 KOReader 窗口可能被摆到 +264+29，1072 宽的窗口右侧会被 root 裁掉，截图看起来像「面板被裁」——用例截图前先 `xdotool windowmove 0 0`。

### 为什么补 19/20/21（0.6.191）

- **19**：用户要求「插件版本 / 后端版本 / 固件版本」标签与「检查更新」同字号（含冒号）。三行原来标了 `small=true`（14 号），现在统一 18 号；用例断言 4 行都画出、行高一致，并留截图肉眼核对。
- **20**：连划确认被用户判为「弹窗打断动作」，改为边缘一次即执行。用例绕过手意识别直接调 `onReaderSwipe`，断言 `ret=true` 且 `_swipe_confirm` 为空 —— 空就代表没进「再划一次」分支。
- **21**：KOReader 菜单关闭走 `UIManager:close(menu_container)`（不带 refreshtype），兜底是 partial；若菜单下面曾是本插件的半透明遮罩，收起时会留残影。插件在菜单关闭后补一次整屏 full，用例断言该补刷确实发生。

### 为什么补 16（0.6.189）

R3/O6 的疑虑是「目录没虚拟化，3000 章会一次建 3000 行」。目录本身是分页的（每屏 12 行），但这条结论此前只有代码推断、没有实测。16 直接造 3000 章的 Lua 表，量「建第 1 页 / 第 200 页」耗时与内存：实测 `page_size=12 pages=250 build1_ms=11.9 build200_ms=4.0 table_kb=536`，说明构建成本与总章数无关，内存就是章节表本身（3000 章 ≈ 0.5MB）。


### 为什么补 14/15（0.6.188）

- **14**：`releaseReadingState(reason, force)` 是「回首页/关书释放 3000 章目录」的唯一出口，`force` 分支此前零覆盖，改错就是「换章途中目录被清空」或「退出后目录常驻」两种相反故障。
- **15**：R6/O8 的决策从 `onEndOfBook` 里抽成纯函数 `endOfBookTailPlan(doc_end, file_end, total, chapters)` 后，可以直接单测三档（可寻址→增量 38ms 级 / 目录不够→整份重载 762ms / 账本已对齐→跳过），不用造「末章被后台追加」的真机现场。


### 为什么补 13（0.6.185）

用户口径：**当前章节标题 = 菜单栏标题 = 页尾页码标题 = 目录页当前行标题，四处必须一致**。R4（页脚繁简/章号与工具栏不同源）就是这类问题，11/12 只校验页脚与 TOC，不覆盖「目录当前行」与「菜单栏」。

13 的实现要点（踩过的坑都写进代码注释了）：

1. 跳章会重建 ReaderUI，flow 闭包里的 `self` 可能是**旧插件实例**（`self.ui == nil`）。必须用 `SHARED.plugin` 取当前在屏的那个实例，否则 `showReaderCatalog()` 静默早退、目录永远 `n=0`。
2. 页脚不要反调 `textGeneratorMap.book_chapter()`（同一进程内可能拿到占位「正文」）。取**已经画在屏上的** `footer.footer_text.text`，即用户所见。
3. 页脚那串带填充空白与 `1 / 5` 页码，比较前先剥页码、再去 NBSP(U+00A0)/全角空格/双向控制符(U+2068/2069)，否则「看起来一样」却判不等。
4. 目录与菜单栏都是整屏 Modal：先开目录→读当前行→关掉，最后才开菜单栏，否则互相盖住。

### 为什么补 11 / 12（0.6.184）

0.6.168~0.6.180 的「页尾巴码/跳章错章」连续在回归里漏检，原因不是跑得少，而是用例断言结构有洞：

1. **没有一条用例会翻页**。01~08 全部停在「打开/界面存在」，`04_catalog` 只把目录打开截个图，`08` 只点一下目录图标，跳章之后从不校验页脚。
2. **断言是「有标记 + 截图够大 + 无崩溃」**。这类缺陷不抛 Lua 错误、界面照常渲染，只是页脚文字错，三条断言全都能过。
3. **测试书的结构与出问题的真机书不同**。模拟器里的书多是一章一文件或大分片，而真机出问题的是「一份 HTML 拼了 2 章 + 原生 TOC 只解析出 1 条」；旧用例永远走不到那个分支。
4. **判定本身会假阴性**：`footer_title` 的 `v=ok` 只在「正文标题章号」和「TOC 章号」都非空时才比对，TOC 缺章名时直接判 ok。TC-11 现在把 `ttoc` 为空的条数单独记出来，避免继续把「没比过」当成「比过且一致」。

两条新用例分别覆盖「短距离连翻（章末相邻章）」与「目录远跳」，都要求日志级证据，而不是看图。

## 运行方式

从 Windows 调用（推荐）：

```bash
# 大改动后发布：先重打包 zip，再跑全套，全 PASS 才交付
wsl.exe -d Ubuntu -u root -e bash /mnt/d/WorkBuddy/2026-11-22-00-23-49/xread-migration/release.sh

# 只验证不改包
wsl.exe -d Ubuntu -u root -e bash /mnt/d/WorkBuddy/2026-11-22-00-23-49/xread-migration/tests/run_all.sh

# 快速自检（改了 Lua 但不想跑模拟器）
wsl.exe -d Ubuntu -u root -e bash /mnt/d/WorkBuddy/2026-11-22-00-23-49/xread-migration/tests/run_all.sh --quick

# 独立性能批（82 首页构建 + 85 书架构建；先等 load≤1.0 且无残留 luajit，再预热采样）
wsl.exe -d Ubuntu -u root -e bash /mnt/d/WorkBuddy/2026-11-22-00-23-49/xread-migration/tests/run_all.sh --perf

# 只跑某几个用例
wsl.exe -d Ubuntu -u root -e bash /mnt/d/WorkBuddy/2026-11-22-00-23-49/xread-migration/tests/run_all.sh --only 03_toolbar 04_catalog
```

在 WSL 内直接跑：

```bash
bash /mnt/d/WorkBuddy/2026-11-22-00-23-49/xread-migration/tests/run_all.sh
```

## 判定规则

- **失败自动重试一次**：后端偶发挂起/环境抖动（如 KOReader 卡在加载被 240s 超时杀掉、截图 343B）会导致单次失败，`run_all.sh` 自动重跑该用例一次再判定；首次失败日志保留为 `<id>.attempt1.log`，SUMMARY 中标注"已重试2次"。

## autotest 环境变量

- `XREAD_AUTOTEST` = `shelf|open|home`：启动模式
- `XREAD_AUTOTEST_FLOW` = `panel|catalog|stats|shelf|home|cache|panel_stats`：进书后自动动作
- `XREAD_AUTOTEST_ONCE=1`：一次性触发（防重入）
- `XREAD_AUTOTEST_BOOK=<书名子串>`：open 模式优先打开指定书（书架顺序随机，避免撞上坏书/漫画）
- `XREAD_AUTOTEST_BOOK_IDX=<序号>`：open 模式指定打开第几本
- `XREAD_NO_TOC_SCAN=1`：关闭 footer 章节名 TOC 扫描
- 回退开关：`XREAD_SHELF_LEGACY=1`（旧书架）/ `XREAD_PANEL_LEGACY=1`（旧快捷面板）/ `XREAD_SHELF_CACHE=0` / `XREAD_COVER_ASYNC=0` / `XREAD_NO_PREFETCH=1`
- 每个用例 PASS 需同时满足：

1. 插件输出 `[XREAD_AUTOTEST] <tag> done` 验收标记（证明动作真执行了，不是靠截图体积猜）；
2. 截图文件 > 20KB（18KB 左右是 KOReader 卡在启动的失败态）；
3. 日志无 `UNHANDLED EXCEPTION` / `attempt to index nil` / `traceback` 等致命错误；
4. 用例专属断言（如 `tapped 目录`、`closed book cached to chapter`）。

**不算失败的环境噪音**：后端偶发 `bg cache chapter failed: 500`、源站损坏封面导致的 `failed rendering image (MuPDF)`（已有占位图 + 封面魔数校验兜底，TC-01 单独检查格式错误计数）。

## 坐标基准（1072×1448 原图，左上角 0,0）

| 元素 | 坐标 | 备注 |
|---|---|---|
| 工具栏「目录」图标 | (118, 313) | 功能区第 1 格 |
| 工具栏「书架」图标 | (918, 313) | 功能区第 4 格 |
| 书架第 1 本书封面中心 | (146, 345) | 4×3 网格第 1 格 |
| 书架翻页箭头 | (979, 1401) | 底栏右侧 |
| KOReader 顶端菜单 | (536, 60) | 工具标签约 (340, 50)，阅读X约 (133, 133) |

> 截图查看软件常缩放到 808 宽，图上坐标 ×1.327 才是原图坐标。

### 为什么补 35/36/37（0.6.203）

- **35 模态遮罩幂等**：模态浮层的遮罩走 `UICommon.dimBackdrop`，是在**当前缓冲**上原地压暗（`darkenRect`），
  不是覆盖一层新像素；而 `UIManager:setDirty(dialog, "ui")` 默认只把浮层自身标脏，下面一层不重画 ——
  同一片像素被第 2、3、N 次压暗，就成了「连点测试，背景越来越黑」。用例 `modal_darken_unit` 连点 5 次、
  每次量遮罩区 (60,70)-(300,190) 的平均亮度：修复前 177.91 → 108.19 → 65.36 → 39.45 → 24.19 → 14.35
  （一次点击会 paint 两次，所以每点掉约 39%）；修法给 `Overlay` / `QuickPanel` 声明 `self.alpha = 0.5`，
  让 KOReader 走「半透明顶层」分支把下层一并标脏，底色先按原样重画再叠一次遮罩；修复后 6 个采样点全 177.91（极差 0）。
- **36 缓存清除后刷新**：`showCacheManage` 的「实际总占用」原来是一次性 IIFE，外面不留引用；两个「清除」
  按钮只弹 toast 不刷新 → 清了缓存数字还是老的（共 46.0 MB 一动不动）。用例先往章节缓存塞 2MB 假文件、
  开面板、**点真按钮**、再比对「屏上数字」与「重新扫盘的数字」：去掉 `refreshUsage()` 的对照版是
  `total=51.9 / fresh=49.9 / verdict=FAIL`，修复后 `49.9 / 49.9 / PASS`。清除入口顺手提成
  `clearChapterCache/clearComicCache`，验收钩子 `self._cache_ui` 只在 autotest 下建。
- **37 占位页双标题**：正文取不到时，占位正文把章节标题又写进 body（`cached_first = "　　" .. 标题`），
  而 `chapterBlock` 已经用 `<h2>` 画了标题 → 屏上两行「第 313 章 …」。用例同时查源码写法与
  「`<h2>标题</h2>` + 占位正文」拼出来的标题出现次数：旧写法 2 次 → FAIL，修复后 1 次 → PASS。
  顺带撤掉 `hint .. first_text`：原来提示会写两遍。

### 0.6.216 批次 1（P0 组合根 + main 瘦身）

| ID | 名称 | 触发方式 | 核心断言 | 耗时 |
|---|---|---|---|---|
| 86_catalog_jump_debounce | 目录点章合帧 | 静态 | 120ms 合帧、只记录最后一章、目录关闭时不执行 | <5s |
| 87_chapter_switch_progress | 切章等待反馈 | 静态 | 150ms 延迟出卡、独立 `chapter_switch` key、after_open 按 key 收卡 | <5s |
| 88_adjacent_prefetch_contract | 相邻章预取契约 | 静态 | 当前章 1/2 双向触发、无 2s/6s 定时器、每向去重、已缓存跳过 | <5s |
| 89_shelf_remove_keep_page | 删除后保留书架页码 | `home` + `FLOW=shelf_remove_keep_page` | `view_page=2`、`retained=2`、`rebuild=2` | ~90s |
| 90_home_return_no_native_shelf | 返回首页不闪原生书架 | `open` + `FLOW=home_btn` | 有插件全屏层、`close=onClose`、`fm_top=false`、有 `HomePaint` | ~120s |
| 91_plugin_host_composition | 组合根与 main 拆分护栏 | 静态 | `main.lua ≤3200`、核心 5 模块只走 `mount_core`、抽出的 9 类函数已迁出 | <5s |
| 92_comic_open_stale_guard | 漫画首开旧书防护 | 静态 | 打开上下文令牌、所有异步回调先校验、离开阅读器即失效、文案为「漫画加载失败」 | <5s |
| 59_toolbar_home_direct | 工具栏首页直返 | `open` + `FLOW=home_btn_toolbar` | `direct=true`、`ready=true`、`skeleton=false`、`close=onClose`、`top_home=true`、`fm_top=false` | ~120s |

- **为什么补 93**：0.6.217 修「正文工具栏首页先收面板露出正文再回首页」。93 真实呼出工具栏并调用首页按钮，覆盖 `Toolbar:_activate(direct=true)` 的冻结上屏、跳过 DialogTransition、建首页后一次提交，避免只测 `closeBookToHome()` 而漏掉按钮入口。
- **为什么补 92**：0.6.217 修复漫画首开 90s 轮询在用户已打开下一本书后仍弹「漫画下载失败」并可能把旧书切回来的现场。92 用静态断言钉住 `open_ctx` 令牌、`still_current()` 校验位置、旧文案清除和 `releaseReadingState` 失效，避免以后新增轮询分支又绕开保护。
- **为什么补 91**：0.6.216 把 `main.lua` 的私有工具、提示门面、书架入口拆到 `xread/core/local_util.lua`、`xread/panels/feedback.lua`、`xread/book/bookshelf_view.lua`，并把 5 个核心基础设施模块收进 `xread/core/plugin_host.lua`。这类拆分最容易出现的回归不是业务逻辑，而是“main 仍偷偷 install”“抽出的函数反向依赖 main 私有 local”“版本读取路径随文件移动失效”。91 用静态断言把这三类钉住，并强制 `main.lua ≤3200`，避免后续批次把行数再涨回去。

### 0.6.218 批次 2（feature_menus 规格拆分）

| ID | 名称 | 触发方式 | 核心断言 | 耗时 |
|---|---|---|---|---|
| 94_menu_spec_split | 菜单规格拆分 | 静态 | `feature_menus` 只留 install、7 个模块单文件 ≤800、31 个方法不丢不重、全部可 loadfile | <5s |
| 95_home_menu_and_boot_target | 首页系统菜单与启动页 | 静态 | FileManager 候选、残留 `menu_container` 清理、`applyBootTarget` 最多 5 次重试、书架目标先关首页 | <5s |

- **为什么补 94**：0.6.218 把 `feature_menus.lua` 的 2,649 行按「更多 / 升级 / 测试 / 服务与书架 / 账号 / 缓存 / 设置」拆到 `xread/menus/*`。拆文件最怕“少 install 一组、函数名重复覆盖、某个模块又涨回 800 行以上”，94 用方法全集和模块体积两条硬断言钉住。
- **为什么补 95**：0.6.218 同时修两个现场问题——退出书籍后「阅读X / 插件管理」打不开、重启后没进「加载管理」设置的页面。95 钉住三个关键点：菜单候选必须包含 `FileManager.instance/ui`；残留 `menu_container` 必须先用 `Context.in_stack` 判断再清理；`applyBootTarget` 必须重试 5 次，且目标为书架时先关首页再 `openShelf()`。

### 0.6.220（阅读X 按钮真实路径）

| ID | 名称 | 触发方式 | 核心断言 | 耗时 |
|---|---|---|---|---|
| 96_home_header_menu_button | 阅读X按钮菜单 | `open` + flow `home_btn_toolbar_menu` | 工具栏首页直返 → 调 `openReaderMenuFromHome()`；菜单 container 出现且在窗口栈、`header_title menu_ok`、无兜底 toast、无 fatal | ~30s |

- **为什么补 96**：95 只做静态契约，挡不住“候选数组第一个 nil 截断”和“已关闭 ReaderUI 仍挂着 readermenu”这两个运行时问题。96 真实走「正文 → 工具栏首页直返 → 点阅读X」，并断言候选阶段已跳过 `doc=false` 且不在栈上的 readermenu，避免 `page_overlap.lua` 索引 nil ui 后崩溃。

### 0.6.260（首页分段计时与收缩 + 夹具脱网 + 长数组）

| ID | 名称 | 触发方式 | 核心断言 | 耗时 |
|---|---|---|---|---|
| 82_home_build_perf | 首页构建性能（改） | `XREAD_PERF=1` + `home` | 预热 1 次后 5 次 `home_build` 中位 ≤267ms、单次 ≤500ms；分段口径见 `home_build. n=…` 一行 | ~130s |
| 132_soak_paging | 长稳翻页（改脱网） | 本地小说夹具 `127.0.0.1:7791` + `flow=soak` | GC 后堆增量 <256KB、RSS 增量 <8MB；不再依赖 NAS | ~150s |
| 133_cold_open_book | 冷启动开书耗时 | `opentime` + `XREAD_AUTOTEST_ENTRY=home` | `reader_shown - t0` 中位 ≤3500ms、单次 ≤6000ms；必须有 `chapters_ready`/`html_written` | ~150s |
| 134_xchapter_first_screen | 跨话首屏耗时 | `open` + `flow=catalog_jump` | `reader_open note=switch` 中位 ≤1500ms、单次 ≤3000ms | ~150s |
| 62_open_cycle_soak | 开书往返循环内存 | `open` + `flow=open_cycle`（首页垫底→再开书） | 每轮采堆/RSS，GC 后堆增量 <256KB、RSS <8MB | ~200s |
| 63_xchapter_cycle_soak | 跨话循环内存 | `open` + `flow=xchapter_cycle` | 同 135 口径，跑 16 次跨章 | ~220s |

- 夹具：`lib/novel_fixture_src.py`（40 章、`fixture://novel-1`），配套 `common.sh` 的 `novel_src_start` / `seed_address` / `settings_restore`，用例结束必须还原 `settings/xread.lua`。
- 长数组只做趋势判定（不要求零增长），KPW3 真机水位需在设备上跑同一 flow 后回填。

### 独立性能批（82 / 85）

性能用例不再依赖整轮顺序。`--perf` 只跑 82/85，启动前等待 `/proc/loadavg` ≤1.0 且无残留 `luajit`，最多等 300s；82 与 85 都先跑一次不计入中位的预热，再开始采样。

| ID | 名称 | 触发方式 | 核心断言 | 耗时 |
|---|---|---|---|---|
| 82_home_build_perf | 首页构建性能 | `XREAD_PERF=1` + `home` | 预热后 3 次 `home_build` 中位 ≤267ms，单次 ≤500ms | ~80s |
| 85_shelf_build_perf | 书架构建性能 | `XREAD_PERF=1` + `shelf` | 预热后 5 次 `shelf_build` 中位 ≤235ms，单次 ≤500ms | ~150s |

- **为什么拆**：82/85 放在 84 条整轮尾部时，会受前面几十次模拟器启停、封面解码与宿主负载累积影响。0.6.218 整轮曾出现 82 中位 357.8ms、85 中位 344.0ms / 单次 1356.8ms；同一源码单独跑 82 可到 226–242ms。拆成独立批后，结果能区分“代码回归”和“机器/顺序噪声”。

### 0.6.222（首页菜单宿主 + 测试管理入口）

| ID | 名称 | 触发方式 | 核心断言 | 耗时 |
|---|---|---|---|---|
| 97_home_menu_fast_tap | 快速点阅读X | `open` + flow `home_btn_toolbar_menu_fast` | 工具栏首页直返后 1s 内点阅读X；菜单容器出现、在窗口栈、无兜底 toast | ~30s |
| 98_home_menu_without_fm | 无 FM 实例点阅读X | `open` + flow `home_btn_toolbar_menu_nofm` | 清空 `FileManager.instance`/`SHARED.fm`/`SHARED.ui` 后点阅读X；必须现场补建 FM 并打开菜单，无 fatal | ~30s |
| 99_test_manage_in_more | 测试管理入口位置 | 静态 | 「更多」中 缓存管理 < 测试管理 < 关于本机；`main.lua` 不再重复 `showTestManage()` | <5s |
| 100_home_more_plugin | 首页更多→插件管理 | `open` + flow `home_more_plugin` | 退出书籍回首页 → 打开更多面板 → 插件管理；菜单 container 出现且在栈、无兜底 toast | ~35s |
| 101_cover_pipeline_globals | 封面管线全局依赖 | 静态 | `cover_pipeline.lua` 必须 require `GridShelf` 与 `BookFilter`，可 loadfile | <5s |

- **为什么补 97/98**：现场退回首页后点「阅读X」仍弹「系统菜单暂时打不开」，日志候选只剩 `SHARED.fm`/旧 ReaderUI，没有 FileManagerMenu。97 钉住 1s 内快速点击；98 直接清空全部菜单宿主，复现兜底弹窗后再验证补建 FM。
- **为什么补 100/101**：100 覆盖用户实际路径「首页 → 更多 → 插件管理」；101 钉住 0.6.221 现场 `cover_pipeline.lua:219 attempt to index global 'GridShelf'` 的直接根因（拆模块时漏了 require）。

### 0.6.223（诊断包完整性 + 漫画跳章/页脚）

| ID | 名称 | 触发方式 | 核心断言 | 耗时 |
|---|---|---|---|---|
| 102_diag_completeness | 诊断包字段完整 | `home` + flow `diag_export` | 真实导出 zip：version/fullname/model/koreader/screen/pluginRoot 均有效；meta 非空；log.1 无轮转时必须写占位而非 0 字节 | ~25s |
| 103_comic_prefetch_cut | 预取等待契约 | 静态 + luajit | 等待上限 8s；到点 `prefetch_cut` → `SHARED.cancelComicPrefetch("open_priority")` → `startAsyncPack(quickPackOpts(), true)`；无旧 90s `prefetch_timeout` | <5s |
| 104_comic_footer_paint | 漫画页脚补画契约 | 静态 + luajit | `_forceComicFooterPaint` 走 `updateFooterText(true)` + footer dirty；`_scheduleComicFooterPaint` 有代次保护；`openIt` 必经点触发 | <5s |
| 105_comic_prefetch_runtime | 预取切断运行时 | `open` + flow `comic_prefetch_cut`，2s/张慢图源 | 目标话无包且后台正在整话预取时：8s 切断、取消 worker、quick=true 重下 3 页并 `async done`；全程无 90s 干等 | ~55s |

- **为什么补 102**：用户上传的 `xread-diag-20261207-144558.zip` 结构可解包、settings 完整，但 info 全 `?`、screen `0x0`、meta/log.1 0 字节。根因是 `diag.lua` 用 `SHARED.plugin.path` 和全局 `Screen`；102 直接跑真实导出，防“只修了文案没修字段”。
- **为什么补 103/105**：现场日志 `wait_prefetch pid=1935` 后 9s 仍无包，旧逻辑最多干等 90s。103 钉住源码契约；105 用慢图源复现同一路径，并证明取消 worker 后 quick 包能落盘打开。
- **为什么补 104**：CBZ 开书常落在本话最后一页，不触发 PageUpdate；现场日志有 `footer_page 12/12` 却没有 `footer_paint`。104 钉住补画契约，42 在真实冷开里断言两拍 `comic_open@1.3/2.6` 都执行。

### 0.6.224（界面与交互整改）

| ID | 名称 | 触发方式 | 核心断言 | 耗时 |
|---|---|---|---|---|
| 18_more_panel | 更多上半屏 | `home` + flow `more_double` | 顶部对齐、高度 45%–68%、左右居中 | ~40s |
| 106_ui_224_contracts | 0.6.224 界面契约 | 静态 + luajit | 更多半屏/移除两个书架入口/主菜单新增本地书架；日志改后端路径 + 前端日志文案；切章/切源/更新 ack；首页手势全区 + 分页后进书架；标题行间距；页脚紧凑与诊断日志 | <5s |

- **为什么补 106**：本轮改动跨 10 个模块，且既有 18 的“居中”口径已被用户明确推翻。106 用静态契约一次性钉住入口迁移、日志路径语义、三段式 ack 和首页翻页边界，避免以后只改文案或只改一处入口导致回归。
- **18 口径变更**：0.6.191 的居中验收作废；0.6.224 起按顶部上半屏截图几何验收，仍保留 Xvfb 窗口归位。


### 0.6.225（更多面板贴边 / 子页统一半屏 / 首页第一下进书架）

| ID | 名称 | 触发方式 | 核心断言 | 耗时 |
|---|---|---|---|---|
| 18_more_panel | 更多面板贴边半屏 | `home` + flow `more_double` | 顶部 ≤6% 屏高、高度 45%–68%、左右边距 ≤3px（无标题） | ~40s |
| 107_ui_225_contracts | 0.6.225 界面契约 | 静态 | 首页第一下滑 `to_shelf direct`；更多 `hide_title` + 贴边；加载/缓存/测试三页 `align="top"`、`margin=0`；关于本机仍居中；插件管理仍走原系统菜单 | <5s |

- **18 口径变更**：0.6.225 起不再要求“左右居中”，改为贴住左右边；截图仍先 `xdotool windowmove 0 0`。
- **107 说明**：本轮改的是用户可见布局与入口，静态契约一次钉住，防止后续又把外边距/标题加回来。用户明确「插件管理保持现状」，因此该页继续走 KOReader 原生菜单，不纳入半屏改造。

### 0.6.226（更多图标列表 / 测试管理高度收紧）

| ID | 名称 | 触发方式 | 核心断言 | 耗时 |
|---|---|---|---|---|
| 18_more_panel | 更多面板图标列表 | `home` + flow `more_double` | 顶部 ≤6% 屏高、高度 45%–68%、左右边距 ≤3px；截图可见每行左侧图标 + 右侧箭头 | ~40s |
| 109_ui_226_contracts | 0.6.226 界面契约 | 静态 + luajit | 更多五项均有左侧图标（puzzle/download/cache/diagnostics/info）且 `chevron=true`；面板接入 IconRegistry 与 `chevron-right`；测试管理按内容高度收紧 | <5s |
| 110_test_manage_height | 测试管理底部留白 | `home` + flow `test_manage_panel` | 截屏量「最后一行内容」到面板底边 ≤70px；旧 56% 固定高度会失败 | ~50s |

- **109 说明**：用户要求「更多」类似系统设置页的「左图标 + 右箭头」，且明确「测试管理下面留白太多」。109 同时钉住这两点，避免后续改回纯文字列表或恢复 56% 最小高度。
- **110 说明**：新增 `test_manage_panel` 验收 flow，只打开面板不自动关闭，供截图量底部几何；旧版面板底部留白约 200px，新版收紧到 padding+边框范围。

### 0.6.227（书架首屏去重 / 分段计时 / 性能门禁）

| ID | 名称 | 触发方式 | 核心断言 | 耗时 |
|---|---|---|---|---|
| 85_shelf_build_perf | 书架构建性能 | `shelf` × 5 | 首屏 `on_page_changed` 页码未变不得再 `updateItems`；`shelf_build` 中位 ≤235ms、单次 ≤500ms | ~110s |
| 82_home_build_perf | 首页构建性能 | `home` × 5 | 5 样本取中位 ≤267ms、单次 ≤500ms | ~110s |
| 111_ui_227_contracts | 0.6.227 书架计时契约 | 静态 + luajit | header/cards/footer 三段计时、`shelf_card_image` 聚合、首屏页码守卫、冷启动 `boot_net` 标记、版本 ≥0.6.227 | <5s |
| 60_ui_229_dialog_order | 0.6.229 确认框按钮顺序契约 | 静态 | `MessageBox.confirm` 忽略在左、功能按钮在右；本地删除 sticky 且按钮为「移除」；升级提醒「稍后在左、更新在右」 | <5s |
| 61_local_delete_confirm | 0.6.229 本地书架删除确认框 | `home` + `FLOW=local_delete_confirm` | 弹窗外点不消失、按钮「忽略\|移除」、点忽略后能立即重开 | ~20s |
| 115_shelf_swipe_back | 0.6.229 首页/书架环形翻页运行态 | `home` + `FLOW=shelf_swipe_back_unit` | 第 1 页右滑回首页；非首屏右滑先翻上一页；末页继续后滑回首页；左右箭头同样环回 | ~30s |
| 116_comic_chapter_land | 0.6.229 漫画跨话落点运行态 | `open` + `FLOW=comic_chapter_land_unit` | 跳话落话首/话末、正反向跨话落点、换章残余翻页被吞、切章卡片同话只提示一次 | ~70s |
| 117_novel_chapter_land | 0.6.229 小说跨章落点运行态 | `open` + `FLOW=novel_chapter_land_unit` | 跳章落章首/章末、章末后翻落下一章第一页、章首前翻落上一章末页、prev_bridge 落上一章末页 | ~60s |
| 119_novel_paging_sweep | 0.6.229 小说分页全量 + 正文连续性 | `open` + `FLOW=novel_paging_sweep_unit` | 8 章×30 段夹具（max_chapters 压到 1 切成两个文档）：章内+跨章正向 12 页全扫、跨文档后翻落下一章第 1 段、文档内前后镜像、跨文档前翻落上一章末段、跳第 3 章落章首再前后翻；每页正文抽「第N章第M段」记号，页序 +1、段落号单调且相邻页仅允许跨页断 1 段 | ~70s |
| 120_comic_paging_sweep | 0.6.229 漫画分页全量 | `open` + `FLOW=comic_paging_sweep_unit` | 3 话×4 页 CBZ：第1话1→4 跨话 第2话1→4 跨话 第3话1→4 反向 4→1 跨话回第2话 4→1 跨话回第1话 4→1 跳第2话落第1页 +1 -1 -1 回第1话末页；每步校验话号/话内页码/页脚 n / 4 三者一致 | ~90s |

| 188_first_frame_metrics | 0.7.20 首帧埋点静态契约 | 静态 | first_frame 字段齐全、去重早退 reason=dedupe 收口、埋点落在真正上屏回调 | <5s |
| 189_p1_async_contracts | 0.7.22 P1 空目录异步 + 占位先行契约 | 静态 | 空目录子进程拉目录、defer_net reason=placeholder_first、placeholder_open/fill 日志 | <5s |
| 190_p1_placeholder_first | 0.7.22 占位先行运行时验收 | `home` + placeholder_first flow | defer_net→placeholder_open→prefetch_cur done→placeholder_fill ok 链路 | ~40s |
| 191_p2_first_frame_runtime | 0.7.23 首帧埋点运行时验收 | `opentime` + `XREAD_PERF=1` | uncached/cached 两阶段各收口 1 次 first_frame，字段齐全、ms≥open_book ms | ~70s |
| 192_p0_open_prefetch_parallel | 0.7.24 P0-a 开书预取并行运行时 | `home` + `opentime`（未缓存） | 无 prefetch_cur skip reason=sync_on_open；prefetch begin index=1 早于 sync_open | ~70s |
| 193_p0_open_contracts | 0.7.24 P0-a/P0-b 代码契约 | 静态 | force=true 首章预取、cloud_newer 取消旧预取并重预取、首帧前云端闸门与接管/超时日志 | <5s |

- **85 修复说明**：0.6.226 书架中位 266.1ms，分段发现 `_build` 被执行两次。`on_page_changed` 在 `onShow` 时以相同页码触发，回调无条件 `updateItems()`，把 16 张卡重建设一遍。0.6.227 加页码变化守卫后，实测 178.8/312.9/283.0/160.3/179.6ms，中位 179.6ms。
- **82 口径变更**：从 3 样本改为 5 样本取第 3 位，减少宿主负载造成的单点假失败；阈值仍为 267ms。
- **111 说明**：同时钉住性能修复和计时接口，防止后续把首屏守卫删掉或退回每卡 `print/flush` 的高开销测量方式。

## 已知坑（写测试脚本前必读）

1. **Trapper Paused 框**：后台任务（书架加载/开书抓章节）未结束时点击，会弹 `Paused / Continue / Abort`，后续点击全被吃掉。对策：用 `emu_wait_mark` 等插件标记 + `emu_settle` 等画面稳定，别用固定 `sleep` 后盲点。
2. **左上角 (60,50) 是 KOReader 主页图标**，不是空白区，点它会退回文件管理器。
3. **WSL 后台进程不跨 `wsl.exe` 调用存活**：所有点击与截图必须在同一个 `run_all.sh` 进程内完成。
4. **每轮启动前清状态**：`rm -f /tmp/xread_autotest_once /root/.config/koreader/history.lua`，否则会打开上次 quickstart 或不再触发 autotest。
5. **启动入口**必须是 `./lib/koreader/koreader.sh /root`，不是 `./bin/koreader`。

## 归档说明

- 每次 `run_all.sh` 生成 `reports/<时间戳>/`，内含 `SUMMARY.md`（PASS/FAIL 表）、`*.emu.log`（KOReader 原始日志）、`*.case.log`（用例判定日志）、`*.png`（截图）。
- 历史调试脚本保留在 `wsl-setup/`（22 个），**不再维护**；新增/修改用例一律改 `tests/cases/`。
| 336_08125_hero_shelf_order | 0.8.125 首页 Hero/书架排序修复静态契约 | 静态 | 直返首页 stale 时原地刷新、Hero 刷新按钮同步书架、静默排序先合并再清 dirty | <5s |
| 337_08126_shelf_home_sync | 0.8.126 从我的书架返回首页 Hero/书架排序同步 | 静态 | shelf_ui returnToHome 检测 isHomeStale 并 refreshHomeInPlace，直返复用共用判定 | <5s |
| 338_08127_modal_nickname | 0.8.127 登录等待三段式弹窗与昵称放宽 | 静态 | 登录卡操作提示/正在登录/知道了+15s超时取消；昵称 6 汉字/12 英数；全仓无两段式等待弹窗 | <5s |
| 339_08128_account_wifi_contracts | 0.8.128 账号昵称即时刷新/登录失败提示；0.8.138 首页 Wi-Fi 恢复弹窗/正文无动作 | 静态 | 首页顶栏原地更新昵称；strip_error_prefix 有定义且失败卡显示；认证失效显示未登录；首页 Wi-Fi 走 Ctx.WifiInfo.show() 弹窗，正文顶栏无动作 | <5s |
| 356_home_wifi_brand_chapter_full | 0.8.138 首页 Wi-Fi 弹窗/品牌按钮缩小/夜间章节硬件 FULL 全刷 | 静态 | 首页 on_wifi 弹窗且正文无动作；首页品牌文字与 logo 统一 tip.label 并同步正文首格宽度；章节切换 night_call_full 整屏 full 硬件全刷、同章局部 ui | <5s |
| 357_08139_review_fixes | 0.8.139 审查九项修复回归契约 | 静态+luajit | 小说/漫画切换可逆且清旧 cbz；刷新章节带 scope；漫画失败回滚；书架管理弹窗不叠栈；最近阅读/首页更新代次与 pending；切文档失败恢复会话；CardButton 冷却合并重绘；异常路径不主线程同步联网 | <5s |
| 358_08140_exit_native_event | 0.8.140 维护管理退出走原生 Exit 事件链 | 静态 | 退出按钮 broadcastEvent(Exit) 不直调 UIManager:quit；XRead:onExit 收口生命周期并恢复 Kindle 状态栏 | <5s |
| 359_08141_row_press_feedback | 0.8.141 更多设置整行与关于本机检查更新按压黑底白字 | 静态+luajit | MoreRow 整行/图标/箭头按压反色并局部刷新；ParamRow（含检查更新）黑底白字 0.12s 按压反馈与延迟回调；InfoPanel 行绑定面板局部刷新 | <5s |
| 360_08142_comic_fast_open | 0.8.142 漫画快速打开成功不被取消/封面管线 guard/图片HTML拦截 | 静态+luajit | 成功收口走 _finishOpenAttempt、失败走 _abortOpenAttempt；MIN_BYTES 256 与 identityOk 空白归一；cover_pipeline 用 Safe.safe；图片下载拒绝 HTML | <5s |
| 361_08143_row_press_force_repaint | 0.8.143 更多设置行/关于本机检查更新按压黑底白字立即上屏 | 静态+luajit | MoreRow/ParamRow 按下瞬间 forceRePaint 防止被后续关闭或弹窗刷新吞掉；五个更多入口齐全 | <5s |
| 362_08144_flow_review_fixes | 0.8.144 代码流程审查修复契约 | 静态+luajit | 取消登录不弹失败卡；章节打开超时立即收口进度卡与在途键；整本缓存防重入并保证异常回收；导出异常关 task；封面轮询 20s 超时；漫画放弃旧进程清在途记录 | <5s |
| 363_08145_flow_review_round2 | 0.8.145 流程复查修复契约 | 静态+luajit | 搜索失败提前 return 不叠「没有找到」空态弹窗；加入书架 clientTask 启动失败关闭进度卡并提示失败；成功后合并本地书架缓存 | <5s |
| 364_08146_home_return_no_flash | 0.8.146 日间返回首页 5 秒书架闪刷修复 | 静态+luajit | refreshHomeInPlace 传 skip_section_clean；skip 分支取消 home.clean 延迟任务且只 ui 局部刷新；普通页签切换仍保留延迟 full 补刷 | <5s |
| 365_08147_review_fixes_1to7 | 0.8.147 审查问题 1-7 修复契约 | 静态+luajit | 首页同首书按进度签名判 stale；简繁重写原子写并按章内相对页恢复且同步 doc_first/doc_last；整本缓存/整书下载检测子进程退出并收口；Hero 毫秒归一；云进度按账号代次隔离；切号失败清旧书架；本地无时间戳不覆盖云端较新进度 | <5s |
| 366_08148_review_fixes_8to15 | 0.8.148 审查问题 8-15 修复契约 | 静态+luajit | 并发登录等待方独立 scope/取消回调与独立登录任务 scope；目录预取 fork 失败标记回写父进程退避；withBackend 探活校验地址/连接代次与提示框归属；停止封面重试不误杀普通封面任务；applyServerProgress 同步派生章号；时间工具统一到 XUtil 并移除 Hero 直调 os.date | <5s |
| 367_08149_review_fixes_1to13 | 0.8.149 审查问题 1-13 修复契约 | 静态+luajit | 诊断设置按 key 脱敏；开书登录等待方/弹窗隔离；切源 task/scope/代次收口；空目录占位 start=1 且不覆盖旧进度；正文原子写与统一进度队列；进度上传单飞串行与账号代次隔离；更新包强制 MD5/三阶段安装/journal 崩溃恢复；漫画 trim gate 释放与半包拒绝；搜索/加书架/syncProgress 跨作用域收口；账号切换清章节/漫画/上传队列；json_cache 失败不截断旧文件；审查清单 lint 路径修正 | <5s |
| 368_08150_comic_empty_images | 0.8.150 漫画缓存空图片误判与非法内容拦截 | 静态+luajit | pack 删除 os.tmpname 预建空文件并仅接受非空数据、空/短数据判失败；packHasData 校验 ZIP 条目非空；identityGood/packGood/extendIfNeeded 接入并接受合法截断 partial_ok；imageMagicOk 拦截非图片魔数；预取空正文/0 URL 提前失败 | <5s |
| 369_08150_shelf_page_restore | 0.8.150 从正文返回书架保留原页码 | 静态 | RUNTIME_FIELDS 跨实例共享 _shelf_page/_home_shelf_page；shelf_ui 翻页写、bookshelf_view/catalog 读取链保持；禁止回退 SHARED.runtime shelf_page 镜像 | <5s |
| 370_08152_comic_proxy_image_url | 0.8.152 漫画代理图片相对 URL 与登录鉴权 | 静态+luajit | 后端相对 /reader3/bookSourceProxy 图片按 client.address 补全；同源请求带 accessToken/Authorization/X-Secure-Key/X-User-NS；外部绝对 URL 不泄漏鉴权 | <5s |
| 371_08153_comic_part_active_guard | 0.8.153 漫画预取 `.part` 活跃保护 | 静态+luajit | `activeParts` 收集 `_comic_job.part`/`_comic_open_fork.path..".part"`；trim `cleanParts` 跳过活跃包、仅清理超过 300s 的陈旧 `.part`；并发预取连续 trim 不删正在写入的包，任务清空后可回收陈旧 part | <5s |
| 372_08153_home_return_click_guard | 0.8.153 返回首页点击异常退出防护 | 静态+luajit | `installWidgetInvertGuard` 对 widget/`dimen` nil 或宽高不足安全跳过并保留显式 w/h；`protectFmBase` 禁用 FileManager 标题栏 IconButton `allow_flash`；`reassertHomeAboveFm` 在 `home_return` 及下一 tick 纠正首页/FM 层级 | <5s |
| 373_08153_open_feedback_deferred | 0.8.153 开书等待反馈延迟与开书弹窗收敛 | 静态+luajit | 小说/漫画正常开书不立即弹加载牌/ProgressToast/登录等待框/「正在取」toast；超过 2s 仍在加载才显示；完成/取消清理定时器且 stale 不补弹；加载牌存在时不叠 toast；切章等待卡延迟 2s | <5s |
| 374_08154_review_fixes_round2 | 0.8.154 审查建议修复轮 | 静态+luajit | 漫画打开 stale 清理/坏包清理/在途包误删保护；开书慢反馈与登录等待去重；章节进度与本地较新进度合并；关书与保存进度同步；封面鉴权失败 NEED_LOGIN 清理；更新回滚保留 journal；静默探活；零额度 LRU 回收 | <5s |
| 375_08156_review_fixes_round3 | 0.8.156 审查建议修复第三轮 | 静态+luajit | 章节缓存 has/get 口径统一与坏片删除自愈；子进程 scope 清理进度/结果临时文件；更新包解压数量/单文件/总量上限与原子写入；书架管理绑定 home scope 且移动分组成功刷新缓存；缓存面板关闭后异步统计不再刷新旧弹窗 | <5s |
| 376_08156_review_fixes_round4 | 0.8.156 审查建议修复第四轮 | 静态+luajit | 封面 PNG/bb8 与漫画标记原子写；更新下载流式大小上限与整包/md5 分段限额；中断安装 journal 校验 plugin_root/backup_dir；缓存面板关闭后 applyUsage 不再写状态 | <5s |
| 377_08157_review_fixes_round5 | 0.8.157 审查建议修复第五轮 | 静态+luajit | 封面/异步 HTTP/客户端/Net/壁纸同步响应大小上限与超限报错；诊断 zip 写入失败清理与临时文件原子改名/设置 PIN 脱敏；漫画 done 与 meta hdr 原子写；pack 不先删旧包与子进程阻塞回收；本地封面/壁纸唯一临时文件原子替换 | <5s |
| 378_08158_review_fixes_round6 | 0.8.158 审查建议修复第六轮 | 静态 | 漫画预取超时/阻塞回收/改名不删旧包；批量图片与错误原子落盘；bg_cache/壁纸/图标/运行版本/章节戳原子写与 .tmp 清理；封面在途清理；整本缓存与整书导出先读结果再关 task；通用子进程取消阻塞回收；comic_open rename 结果判定 | <5s |
| 379_08159_review_fixes_round7 | 0.8.159 审查建议修复第七轮 | 静态 | 更新包 .part 写入/close 双校验且先校验大小/MD5 再替换旧包；json_cache/chapter_cache/local_util/subproc/封面/壁纸/后台章节追加写 close 校验；漫画预取统一 stopPartWorker 阻塞/异步回收与 .part/.part.txt 退出后清理且异步用 app scope | <5s |
| 380_08158_dark_row_toolbar_refresh | 0.8.158 选中行黑底白字与工具栏/更多面板非闪刷新 | 静态+luajit | 目录管理/翻页管理选中项改黑底白字（含初始态与按压态）；工具栏取消 fast(DU) 首帧与 0.45s 二次精修，改单次非闪 [ui] 区域上屏；点击更多冻结切页一次区域刷新打开半屏面板，半屏更多面板走非闪 [ui] | <5s |
| 381_08160_review_fixes_round8 | 0.8.160 审查建议修复第八轮 | 静态 | 更新安装兜底同步分支异常走 finish_fail 恢复更新安装状态；简介补全子进程 fork 失败回滚 TRIED；开机界面管理弹窗关闭后不再刷新旧弹窗 | <5s |
| 382_08161_review_fixes_round9 | 0.8.161 审查建议修复第九轮 | 静态 | 异步 HTTP cleanup 正确注册与摘除；壁纸同步/更新安装 scope 关闭时复位进行中状态并收口提示；首页原始封面 .bb8 原子写；util close 校验与 move_file_safe 校验失败恢复源文件；漫画预取统计 .part.txt 原子写及 .tmp 清理 | <5s |
| 383_08162_review_fixes_round10 | 0.8.162 审查建议修复第十轮 | 静态 | 检查更新 app scope 关闭时复位 _update_checking/锁并关闭检查弹窗；关于本机面板 loading/fetch/弹窗与 cleanup 摘除；缓存清理 app scope 关闭时取消任务并关闭进度提示 | <5s |
| 384_08163_review_fixes_round11 | 0.8.163 审查建议修复第十一轮 | 静态 | 目录加载 app scope 关闭时关闭 sticky 进度提示并作废旧回调/重试；书架无缓存打开 scope 关闭时复位 _shelf_net_pending；移除书籍作用域关闭/异步失败恢复本地书架缓存 | <5s |
| 385_08164_review_fixes_round12 | 0.8.164 审查建议修复第十二轮 | 静态 | 首页骨架 home scope 关闭时复位 pending 并关闭骨架；简介补全离开首页/子进程失败释放 TRIED 允许返回首页重试；连通测试弹窗关闭作废在飞回调 | <5s |
| 386_08165_review_fixes_round13 | 0.8.165 审查建议修复第十三轮 | 静态 | 首页最近阅读刷新离开首页(left_scope)不弹失败提示且提示绑定首页 scope；首页更新失败弹窗绑定首页 scope 并校验首页存活；冷启动拉书架 left_scope 不弹首页加载失败 | <5s |
| 387_08166_review_fixes_round14 | 0.8.166 审查建议修复第十四轮 | 静态 | 本地书架 _whenReaderPainted 重试继续携带 expected 防旧文档误判提前关书架；openLocalBook 增加本地打开代次，旧 doOpen/after_open 延迟回调不再切换文档或误关新书架 | <5s |
| 388_08168_review_fixes_round15 | 0.8.168 审查建议修复第十五轮 | 静态 | 切换书源确认回调 WallClock.next_tick 携带 app scope 防回调被静默丢弃；书架管理弹窗 closeDialog/markClosed/dialog_alive 收口，关闭/点外/返回后删除、移动分组、在途 toast 与重开弹窗不再作用于已关闭弹窗 | <5s |
| 389_08169_review_fixes_round16 | 0.8.169 审查建议修复第十六轮 | 静态+luajit | 缓存选书预缓存/选书删除入口捕获当前 home/book 视图 scope；withBackend 探活、ensureLoginAsync 与 fetchShelfAsync 全程校验 scope 存活并透传 scope，离开首页/正文后不再弹旧书架菜单或错误提示 | <5s |
| 390_08170_review_fixes_round17 | 0.8.170 审查建议修复第十七轮 | 静态+luajit | 确认移除书籍后的登录等待绑定 app scope 与 on_cancel 回滚，离开首页/正文不再静默取消等待导致本地书架缺失且不执行删除；删除失败提示只在来源视图仍存活时展示 | <5s |
| 391_08171_review_fixes_round18 | 0.8.171 审查建议修复第十八轮 | 静态+luajit | 书架无缓存网络打开捕获当前 home/book 视图 scope，fetchShelfTask 显式传 scope；回调先校验视图存活，离开首页/正文后取消任务且不再渲染书架或弹旧失败提示 | <5s |
| 392_08172_review_fixes_round19 | 0.8.172 审查建议修复第十九轮 | 静态+luajit | 书架无缓存打开入口 openShelf 捕获当前 home/book 视图 scope 并用于 cleanup/ensureLoginAsync/fetchShelfTask，离页时立即复位 _shelf_net_pending 与恢复首页心跳，迟到回调丢弃 | <5s |
| 393_08173_review_fixes_round20 | 0.8.173 审查建议修复第二十轮 | 静态+luajit | 缓存清理正确保存 clientTask 任务句柄使取消/scope 清理可终止子进程；封面重试启动成功后保持在途标记防重复拉取；首页无缓存 openHome 增加打开代次与离页守卫防迟到弹回首页 | <5s |
| 394_08174_review_fixes_round21 | 0.8.174 审查建议修复第二十一轮 | 静态+luajit | clientTask 子进程不可用降级时安排 on_done 回调避免调用方挂起；书架管理移动分组任务捕获 task_err 并区分 unavailable 防重复弹错；缓存面板关闭后 refreshUsageAsync 直接返回不再启动后台统计任务 | <5s |
| 395_08175_delete_wording_and_shelf_flash | 0.8.175 删除书籍文案统一与书架原地刷新 | 静态+luajit | 删除书籍确认框正文/按钮及失败提示、选书删除菜单、批量删除说明、本地书架弹窗统一为“删除”；删书后书架与本地书架原地 updateBooks 普通 ui 刷新，不再关闭重建整页书架 | <5s |
| 396_08176_review_fixes_round22 | 0.8.176 审查建议修复第二十二轮 | 静态+luajit | clientTask 返回 unavailable 时统一交由下一拍 on_done 收口：目录加载不立即弹错/重试，删书、切源、搜索、清缓存、登录、探活、封面补齐均以真实降级原因提示且不重复执行 | <5s |
| 397_08177_review_fixes_round23 | 0.8.177 审查建议修复第二十三轮 | 静态+luajit | 目录加载正确判断 clientTask task 句柄（仅非 unavailable 启动失败立即提示）；0.8s 重试前不再提前关闭进度 toast/摘除 app scope cleanup，重试/离页收口保持有效 | <5s |
| 398_08178_review_fixes_round24 | 0.8.178 审查建议修复第二十四轮 | 静态+luajit | 页脚章内页码估算兜底对 toc 做类型保护（type(toc)==table）避免 toc 为 nil 时 #toc 崩溃，保留 estimate/raw 兜底输出 | <5s |
| 399_08179_review_fixes_round25 | 0.8.179 审查建议修复第二十五轮 | 静态+luajit | 首页心跳启动/停止推进代次，旧探活回调与旧定时器在重启后立即丢弃，避免覆盖新定时器或污染健康状态 | <5s |
| 400_08180_review_fixes_round26 | 0.8.180 审查建议修复第二十六轮 | 静态+luajit | 中断更新恢复的目标路径统一由 journal_root 与 e.rel 以分隔符拼接，修复中断安装恢复时旧文件回滚/新文件删除写到插件目录同级错误路径、原目标残留导致恢复不完整 | <5s |
| 401_08181_review_fixes_round27 | 0.8.181 审查建议修复第二十七轮 | 静态+luajit | 冷启动活动 ReaderUI 缺 runtime.ui/菜单未就绪时，系统管理判定活动阅读器（document/in_stack 并回退 ReaderUI.instance）后不再调用 FileManager:showFiles 退出阅读，同时把 ReaderUI.instance 加入菜单候选 | <5s |
| 402_08182_review_fixes_round28 | 0.8.182 审查建议修复第二十八轮 | 静态+luajit | 壁纸同步降级分支用 guard 捕获同步异常并统一走 finish 收尾，避免 Sync:sync 抛错后 _wallpaper_syncing 永久卡死、任务 scope 未关闭、后续同步被忽略 | <5s |
| 403_08183_review_fixes_round29 | 0.8.183 审查建议修复第二十九轮 | 静态+luajit | 401 自动重登成功后刷新请求 URL 中的 accessToken 查询参数，避免重试请求仍携带旧 token 导致自动重登后依旧鉴权失败 | <5s |
| 404_08184_review_fixes_round30 | 0.8.184 审查建议修复第三十轮 | 静态+luajit | 地址拆分支持方括号 IPv6（带端口/无端口/带路径与 # 路由），保存与回显保留方括号主机，避免合法 IPv6 地址被误判为空；覆盖 IPv6 保存重建、草稿同步与 IPv4 回归 | <5s |
| 405_08185_review_fixes_round31 | 0.8.185 审查建议修复第三十一轮 | 静态+luajit | 缓存管理后台统计/漫画额度回收在 clientTask 被禁用、子进程不可用或子任务失败时退回同步计算与本地 trim，避免“正在统计…”永久停留及调低额度只提示不回收 | <5s |
| 406_08186_review_fixes_round32 | 0.8.186 审查建议修复第三十二轮 | 静态+luajit | 本地书架删除 EPUB 仅在 os.remove 确认成功后才清理随书封面，删除失败时保留封面并提示失败；覆盖失败保留封面、成功同时删除 EPUB 与封面运行态回归 | <5s |
| 407_08187_review_fixes_round33 | 0.8.187 审查建议修复第三十三轮 | 静态+luajit | 整书下载进度循环按 Err.safe 的 ok,value 契约解包，ProgressToast.update 返回 false 时真正中止并提示已取消下载，UI 异常时置 ui_dead 降级让出时间片，避免取消失效与每轮重复抛错 | <5s |
| 408_08188_device_bugfix | 0.8.188 真机反馈三问题修复 | 静态+luajit | 删除后简介补全迟到回调校验书架与当前 hero 不回写、作者前缀去除；打开书即置顶本地书架、同域备用源回退并展开 @get 章节宏；服务端已不存在书删除/进度上报按幂等成功，不再恢复本地书架 | <5s |
| 409_08189_home_refresh_after_remove | 0.8.189 首页删除后即时刷新 | 静态+luajit | 删除后刷新按 UIManager 窗口栈选择真正可见的视图，书架曾打开但被首页盖住时不再只刷新屏幕外书架；首页重建/刷新守卫改用 shelfCoversHome 放行被首页盖住的旧书架，运行态覆盖首页在顶/书架在顶/书架残留不在栈/仅书架四种场景 | <5s |
| 410_08190_open_book_sync | 0.8.190 打开书籍流程返回同步 | 静态+luajit | 首页 Hero、首页书架、书架任意页统一走 openBook；跨实例共享 _last_open_book_url 并在打开时置顶本地书架；isHomeStale 补齐 Hero 被删、书架清空、shelf_total 变化等漏判，返回首页原位刷新 Hero/书架，返回书架保留页码并按最新本地缓存渲染 | <5s |
| 411_08190_delete_sync_dedupe | 0.8.190 删除书籍同步与防重复删除 | 静态+luajit | 删除全入口统一走 removeBookFlow，按书 key 维护 in-flight 与已删除标记，重复确认/重复请求不再发出；删除成功清 last_book_url 并通知工具栏，已删/删除中删除按钮置灰禁用；正文打开时不弹窗，返回首页/书架按最新缓存刷新，删除最后一本切空首页 | <5s |
| 412_08191_press_and_delete_tombstone | 0.8.191 弹窗按压反馈与删除墓碑防回填 | 静态+luajit | 三段式弹窗 CardButton 按下时同步重绘恢复黑底白字按压帧；删除开始即登记本地墓碑，mergeShelf/putShelf 统一过滤迟到的旧书架快照，失败/重新打开时清除墓碑；长按已删除旧卡片不再静默无反应，改为刷新书架自愈移除且不重复发删除请求 | <5s |
| 413_08192_local_shelf_parity | 0.8.192 本地阅读·本地书架删除/打开/刷新一致性 | 静态+luajit | 排查并补齐本地书架独立链路：打开后等阅读器上屏再关本地书架并回首页、每次进入/删除后按文件系统重扫原地更新；缺失文件长按不弹确认直接自愈刷新，确认回调内不抢刷并在下一拍展示删除失败/空书架提示，避免 sticky 确认框吞提示；覆盖取消/失败/成功/重复弹框/缺失文件运行态回归 | <5s |
| 414_08193_readd_deleted_tombstone | 0.8.193 删除后重新加入书籍清除墓碑 | 静态+luajit | 搜索加入书架成功后调用 clearBookRemovedState 清除删除墓碑/已删除标记后再清书架缓存并拉取合并，修复删除后 10 分钟内重新加入同一本书被墓碑持续过滤、书架/首页不显示的问题；覆盖成功清墓碑并回到书架、静态顺序与语法运行态回归 | <5s |
| 415_08194_add_shelf_preserve_cache | 0.8.194 搜索加入书架保留既有本地缓存 | 静态+luajit | 加入书架成功后不再先 clearShelf 清空本地书架，拉取失败/返回空列表/离页 left_scope 时保留原有缓存，拉取成功再与当前缓存合并；覆盖失败与空列表运行态回归 | <5s |
| 416_08195_home_update_scope_guard | 0.8.195 首页更新离页后收口 | 静态+luajit | 首页「更新」异步登录/拉取书架回调补首页 scope 存活校验：用户离页后迟到登录回调不得再发起 fetchShelfAsync，迟到书架回调不得写缓存、重建首页或弹出更新失败提示，离开即清理 _home_update_pending；覆盖两阶段离页运行态与语法回归 | <5s |
| 417_08196_remove_multi_cleanup_key | 0.8.196 多书删除本地缓存清理 key 隔离 | 静态+luajit | 删除成功后的本地章节/元数据/封面清理 Idle key 从固定 `cache.remove_local` 改为按书 key 隔离，连续快速删除多本书不再由后一次 schedule 覆盖前一本的清理任务；覆盖两本书同空闲窗口删除的运行态回归 | <5s |
| 418_08197_readd_cancel_remove_cleanup | 0.8.197 重新上架撤销删除缓存清理 | 静态+luajit | 删除成功后若在空闲清理执行前重新上架同一本书，clearBookRemovedState 取消按书 key 排队的本地缓存清理，清理回调再校验删除标记，拒绝删除新加入书的章节/元数据/缓存文件/封面；覆盖撤销+迟到回调与正常删除清理运行态回归 | <5s |
| 419_08198_close_multi_trim_key | 0.8.198 连续开关多书空闲裁剪 key 隔离 | 静态+luajit | 关书空闲清理 `cache.close_trim` 与漫画裁剪 `cache.comic.trim` 均改为按书 key 隔离，连续开关/裁剪多本书时互不覆盖，两本书的章节 touch/trim、全局 GC 与漫画裁剪均执行；同书重排仍取最新参数 | <5s |
| 420_08199_safe_filename_utf8_truncate | 0.8.199 导出文件名 UTF-8 安全截断 | 静态+luajit | safeFileName 超 80 字节时避开 UTF-8 续字节回退到完整字符边界，避免长中文/emoji 书名被截在字符中间生成非法文件名；覆盖中文、混合、四字节字符、ASCII 与非法字符替换回归 | <5s |
| 421_08200_book_intro_utf8_truncate | 0.8.200 简介截断 UTF-8 安全 | 静态+luajit | 书籍简介清洗按字符数调用 UTF-8 安全截断，长中文/四字节简介不再按 400 字节提前截短或切在半个字符上；覆盖 200/450 汉字、尾部空白与 emoji 回归 | <5s |
| 422_08201_err_readable_utf8_truncate | 0.8.201 错误文案清洗 UTF-8 安全截断 | 静态+luajit | Err.readable_error 超过 90 字节时复用 core/util 导出的 utf8_prefix 按完整字符边界截断后再追加省略号，避免中文/emoji 错误详情被截在字符中间输出非法 UTF-8；覆盖中文、四字节字符、90/91 字节 ASCII 边界与 helper 导出回归 | <5s |
| 423_08202_intro_text_utf8_truncate | 0.8.202 简介兜底清洗 UTF-8 安全截断 | 静态+luajit | uikit/intro_text 整段简介被判噪声退回原文兜底时，把 `:sub(1, 120)` 裸字节截断改为局部 `utf8_prefix(..., 120)`，按完整 UTF-8 字符边界截断，避免混合中文/emoji 的简介兜底产生非法 UTF-8；覆盖中文、四字节字符、ASCII 120 字节边界与短文本回归 | <5s |
| 424_08203_image_protocol_relative_url | 0.8.203 图片协议相对 URL 沿用后端协议 | 静态+luajit | resolve_image_url 对 `//host/path` 不再固定升级为 https，而是按后端地址协议补全（HTTP 后端沿用 http，HTTPS/无后端默认 https）；同源协议相对图片继续注入鉴权，外部图片不泄漏凭据；覆盖 HTTP/HTTPS 后端、同源/外部、无后端与既有相对路径回归 | <5s |
| 425_08204_test_wrap_utf8 | 0.8.204 维护管理路径换行 UTF-8 安全 | 静态+luajit | menus/test.lua 的 wrapFixedLines 改为按完整 UTF-8 字符换行并从字符列表删尾截断，避免后端日志路径含中文/emoji 时在字符内部断开或生成非法 UTF-8 传给 TextBoxWidget；覆盖中文路径、emoji、ASCII 路径与未超宽短文本回归 | <5s |
| 426_08205_backend_error_colon_utf8 | 0.8.205 登录失败前缀全角冒号清洗 UTF-8 安全 | 静态+luajit | net/backend.lua 的 strip_error_prefix 不再使用按字节匹配的 `[:：]` 字符类，改为先删半角冒号前缀再删完整三字节全角冒号前缀，避免残留非法 UTF-8；覆盖全角/半角冒号、空白、空前缀、无前缀、重复前缀与语法回归 | <5s |
| 427_08206_reading_stats_month_range | 0.8.206 阅读记录月统计口径一致 | 静态+luajit | reading_stats_data.inRange("Month") 从自然月改为与 bucketize 6×5 天趋势桶一致的近 30 天窗口，修复月初/月末月总时长、阅读天数与趋势图不一致；覆盖跨月窗口边界、Day/Week/Year 回归与趋势桶总和一致性 | <5s |
| 428_08207_shelf_key_fallback | 0.8.207 MetaCache 书架键回退一致 | 静态+luajit | MetaCache 的 updateShelfProgress/replaceShelfBook/updateShelfIntro/pickRecent 统一使用 shelf_book_key（bookUrl 优先、回退 name），修复仅有 name 的书进度/简介/备用源回写/最近阅读定位静默失败；覆盖 name-only 运行态与 bookUrl 既有行为回归 | <5s |
| 429_08208_chapter_title_number_utf8 | 0.8.208 切章标题章节号 UTF-8 识别 | 静态+luajit | open_chapter 切章等待提示不再用非 ASCII 字节字符类识别「第N章/话/节/回/卷」，统一走 uikit.util.hasChapterNumber 逐 UTF-8 字符解析，修复「第1天/第2周/第3季/第4轮」等被单位字节首字节误判为带编号标题；覆盖合法单位、中文/全角/阿拉伯数字、误判标题与 arabicChapterNo 回归 | <5s |
| 430_08209_chapter_meta_clear | 0.8.209 切章清理旧标题与章号 | 静态+luajit | MetaCache:updateShelfProgress 在章节下标变化时先清空旧 durChapterTitle/durChapterNo/durChapterNoAt（目录缺失/为空/空标题章节不再残留上一章信息），同一章内更新保留原值；quick/close 关书切章无新标题时同步清 book.durChapterTitle；覆盖目录缺失切章、同章更新、空标题切章、正常标题写回与语法回归 | <5s |
| 431_08210_server_progress_chapter_clear | 0.8.210 服务端拒绝进度切章清理旧章节元数据 | 静态+luajit | net/client 的 saveBookProgress 与 MetaCache:applyServerProgress 在服务端进度切章但未带标题/页内位置时，先清理旧 durChapterTitle/durChapterNo/durChapterNoAt 并将缺省页内位置归零，再写回服务端新值或按新章节目录补标题与章号；同一章更新保留既有标题/章号，正常服务端标题优先；覆盖目录缺失切章、同章保留、目录补标题、空标题章节、服务端标题与语法回归 | <5s |
| 432_08211_chapter_no_utf8_class | 0.8.211 章节号解析 UTF-8 整字符 | 静态+luajit | core/chapter_no 的 splitHalf 与中文话号分支不再使用 `[0-9一二...]+` 非 ASCII 字节字符类，改为逐 UTF-8 字符解析数字与单位，修复「第一中章/第一重章/第一中话」等普通汉字因字节落入集合被误拆成第1章并吞字的问题；覆盖误命中标题、合法章/话/全角/中文数字、带空格章号、外传后缀、非开头章号与语法回归 | <5s |
| 433_08212_utf8_truncate_placeholder_log | 0.8.212 占位判定与 HTTP 诊断日志 UTF-8 截断 | 静态+luajit | core/util 导出 utf8_prefix，is_comic_placeholder 超过 60000 字节时优先延伸到下一换行否则按 UTF-8 边界截断，修复跨边界 [图 N] 占位少计/裸字节切字；client_http._rawGet 200 非 JSON 诊断日志 head 改用 XUtil.utf8_prefix(60) 避免中文响应截出非法 UTF-8；覆盖边界占位、长正文/空值回归与诊断日志运行态 | <5s |
| 434_08213_comic_img_extract | 0.8.213 漫画图片地址提取单标签单地址、srcset 与实体解码 | 静态+luajit | net/api.extractImageUrls 单标签按属性优先级只取首个可用地址（data-original/data-src/.../srcset/src），修复懒加载真实图+占位 src 同时入选导致漫画页数翻倍；srcset 判定改为实际属性名并只取首个候选去 1x/宽度描述，修复原模式串 lower 判定恒假导致整段 srcset 当 URL；属性值解码 HTML 实体（含 &amp;/数字实体），修复代理地址查询串原样带 &amp;；覆盖懒加载、重复图、大小写 srcset、data:/javascript: 回退、实体解码、普通多图与语法回归 | <5s |
| 435_08214_merge_shelf_chapter_title_clear | 0.8.214 书架合并本地切章清理服务端旧标题 | 静态+luajit | MetaCache:mergeShelf 的 merge_progress 在本地进度胜出且章节变化时先清除服务端旧 durChapterTitle，再写入本地非空新标题；修复本地切章缺标题（目录不可用/切章清空标题后）合并远端书架仍保留上一章标题导致「新章号+旧标题」错配；同章更新保留既有标题、远端更新不被覆盖、orderDirty 分支同样生效；覆盖本地切章缺标题/带新标题、同章保留、远端优先、orderDirty 分支与语法回归 | <5s |
| 436_08215_local_epub_case | 0.8.215 本地书架大写 .EPUB 扩展名展示与封面一致 | 静态+luajit | quick/local_books 的 localCoverOf/saveLocalCover/本地书架标题剥离扩展名改用大小写无关 stripEpubExt，修复 LocalIndex 已接受大写 .EPUB 但展示标题残留扩展名、无法命中 UPPER.cover.png、补封面写成 UPPER.EPUB.cover.png 的问题；覆盖大写扩展名展示/封面落盘/书架反查/删除清理与语法回归 | <5s |
| 437_08216_plain_text_entity_single_pass | 0.8.216 简介纯文本 HTML 实体单次解码 | 静态+luajit | uikit/util.plain_text 改为单次实体匹配解码，修复先解 &amp; 再解 &lt;/&gt;/&quot;/&apos; 与通用清理导致 &amp;lt; 等转义字面实体被二次解码或清空的问题；覆盖已知实体、双重/三重转义实体、数字/未知实体、残缺实体、HTML 标签与 UTF-8 回归 | <5s |
| 438_08217_chapter_url_macro_fallback | 0.8.217 章节 URL @get 宏兼容 chapterUrl 字段 | 静态+luajit | net/client.expand_chapter_vars 同时展开 url 与 chapterUrl 两个章节地址字段，修复后端仅返回 chapterUrl 或两字段并存时 chapterUrl 中 @get 宏不展开、XUtil.chapterUrl 回退读取未展开地址的问题；覆盖仅 chapterUrl、两字段并存、未知宏保留、无宏不改写、大小写参数匹配与语法回归 | <5s |
| 439_08218_intro_text_entity_single_pass | 0.8.218 英雄简介 HTML 实体单次解码 | 静态+luajit | uikit/intro_text 先去标签后改为单次实体匹配 &(#?%w+); 解码，修复 &amp;lt;/&amp;nbsp;/&amp;#8203; 等转义字面实体先解 &amp; 再被后续 &lt; 或通用实体清理二次解码/清空的问题；覆盖双重/三重转义实体、已知实体、数字与残缺实体、HTML 标签与段落格式回归 | <5s |
| 440_08219_webdav_token_encode | 0.8.219 WebDAV accessToken 查询参数编码 | 静态+luajit | menus/updater 与 menus/wallpaper_sync 的 WebDAV 列表/下载 URL 对 accessToken 做百分号编码（含 + / = & # 及 / 路径分隔符），修复特殊字符 token 被后端按 query 解码成空格或截断导致更新/壁纸同步 401；覆盖两模块四个 URL builder 运行态编码、普通/空 token 回归与语法检查 | <5s |
| 441_08220_chapter_html_entity_single_pass | 0.8.220 章节正文 HTML 实体单次解码 | 静态+luajit | net/api.htmlToText 由先解命名实体再解数字/十六进制实体改为单次匹配解码，修复 &amp;#60;/&amp;#x3C;/&amp;#38; 等转义字面实体先解 &amp; 再被后续数字实体规则二次解码为 &lt; 等字符的问题；覆盖转义十进制/十六进制/amp/lt/nbsp 实体、三重转义、正常命名与数字实体、未知实体、标签与图片占位格式及语法回归 | <5s |
| 442_08221_chapter_cache_logger_scope | 0.8.221 章节缓存 TTL 清理诊断日志 logger 作用域修复 | 静态+luajit | cache/chapter_cache 顶部显式 require("logger")，修复 gcByAge 在 Safe.safe 内直接调用 logger.info 时 KOReader 无全局 logger 导致 nil 异常被吞、TTL 清理诊断日志始终缺失的问题；覆盖作用域静态契约、gcByAge 参数转发/返回值/_dir_cache 重置、books>0 清理日志内容、books=0 不输出日志与语法回归 | <5s |
| 443_08222_err_report_dedup_signature | 0.8.222 Err.report 去重签名使用完整错误文本 | 静态+luajit | core/err.lua 的 Err.report 去重签名由 `tostring(err):sub(1, 80)` 裸字节截断改为复用完整 `err_text`，修复共享前 80 字节前缀、后缀不同的真实错误在 20s 窗口内被误判重复并折叠吞掉 traceback 的问题，同时避免多字节错误按字节截断比较；保留完全相同错误 20s 内折叠与 ERRDUP 累计计数；覆盖超长前缀不同后缀、相同错误重复折叠、中文多字节长错误、日志主行/traceback 与语法回归 | <5s |
| 444_08223_probe_scheme_case | 0.8.223 Probe.parse scheme 大小写无关默认端口 | 静态+luajit | net/backend_probe.lua 的 Probe.parse 将 URL scheme 归一化为小写后再判断默认端口，修复大写/混合大小写 HTTPS 地址被误按 80 端口探测导致探活失败的问题；覆盖 HTTPS/Https 默认 443、HTTP 默认 80、显式端口、路径参数、IPv6、无 scheme、空地址与语法回归 | <5s |
