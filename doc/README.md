# xread.koplugin

KOReader 阅读插件：把自建 xread / reader3 后端（飞牛 NAS 上的阅读服务）的书架、阅读、目录、缓存和阅读记录接进 KOReader，视觉层为自研的 MIUI 风格书架 / 首页 / 阅读工具栏。

当前版本：**v0.8.55**，254 个文件（其中 Lua 162 个；`xread/` 下 160 个，另加 `main.lua` 与 `_meta.lua`）。

热更新为**纯列目录模式**：插件列服务端 `plugin/` 目录，按包名里的语义版本挑最新规范包（tar.gz / zip / tgz 均可）安装，放包即发布，不需要清单文件；也支持把规范命名（`xread.koplugin_v<版本>_<时间戳>.<扩展名>`）的包放进插件目录，用「更多 → 关于本机 → 检查更新」离线安装（先查服务端，服务端不可用或无更高版本才装本地包）。

## 目录结构

```
xread-koplugin/
  README.md            入口（本文件在 doc/README.md）
  doc/                 文档目录：README / 热更新说明 / WSL1·WSL2 测试指南 / 开书进度与输入治理 / 漫画缓存改造方案 / 开书与开漫画性能分析 / 性能优化总结
  tests/               全量回归：cases + lib + perf（reports 不入库）
  xread.koplugin/      插件源码
    main.lua             入口装配（325 行）：只挂菜单、生命周期与转发
    _meta.lua            版本号唯一来源
    xread/
      core/              零件层：plugin_host（装配面）、poll / timer / plog / paths / json、
                         err / util / zh_convert，以及 shared（状态契约）与 trace（诊断追踪）
      net/               网络层：client（reader3 请求）、api、backend、backend_probe、async_http、http_client
      cache/             缓存层：chapter_cache、chapter_state、comic_cache、cover_cache、cover_pipeline、meta_cache
      data/              数据层：json_cache.lua（缓存基类）、book_filter.lua（书籍类型过滤纯函数）、
                         comic_read_index.lua（漫画本地话号数据）
      host/              shelf_ui.lua / catalog.lua（书架与目录宿主）
      book/              书与视图：bookshelf_view、catalog_view（含 catalog_row）、book_export、
                         book_intro、reading_stats
      home/              首页：layout / cards / home_screen / home_date / home_ticker
      reader/            阅读器侧：reader_footer / reader_night / reader_toolbar_ui /
                         quick_panel（正文中部快捷面板） / comic_layout / comic_plate
      session/           开书链路：open_book / open_chapter / prefetch / bg_cache
      feature/           功能适配层：feature_*（9 个，各自 expose setup；feature_home 装配 home_sync）
                         feature/cache/ 是书本缓存链路的四个装配块（remove / download /
                         cache_ops / comic_open）+ 共用的 pack（漫画三件套）与 guard
      quick/             阅读期快捷操作：翻页、页脚、漫画、本地书、阅读记录入口
      menus/             菜单与面板装配：more / account / server / settings / cache / update（含 update_jobs / boot_manage）
      panels/            业务面板与弹层组件层：layout、info_panel、form_panel、menu_builder、overlay、
                         dialog_card、message_box、more_panel、progress_toast、setting_rows、book_settings_panel 等
      uikit/             通用视觉基础与渲染层：tokens、图标、组件原语、repaint、阅读器/首页视图、
                         engine_progress（开书进度条重定位）
      menus.lua          菜单层合装入口（xread/ 根下唯一的散文件）
    dev/                 autotest 注入（boot / flows / home_flow）；只留在仓库，不进发布包
    resources/           图标资源（87 个文件）
    tools/               release.sh（一次出两包）、build_release.py、lint.sh
```

分层约束：跨层依赖环为 0；装配动作统一收在 `core/plugin_host.lua`，`main.lua` 不再承载业务装配。

0.8.55 第四十/四十一批架构收敛（P0×3：`uikit/reader_toolbar.lua` 工具条内容拆分 + `home/home_view.lua` 首页刷新拆分 + `net/client.lua` 请求封装拆分 + 叶子模块内联清理）：① 新增 `xread/uikit/reader_toolbar_content.lua`（638 行），承接工具条测量/构建 helper、各 row builder 与 `_build_content`，`M.setup(deps)` 注入 `Safe`/`Skin`/`Tokens`/`Prims`/`Ui`/`UiScale`/`U`/`Repaint`/`HeaderSpec`/`IconRegistry`/`HeaderLayout`/`Screen`/`LightControlModule`，零内部 `require`，完成 `LightControlModule.setup{...}` 并以 `M.LightControl` 暴露；`reader_toolbar.lua` 951→355 行，循环挂载方法并保留 `M.buildLightControl` 兼容导出。② 新增 `xread/home/home_view_refresh.lua`（387 行），迁出 `foreground_over_home`/`set_region_dirty`/`_mark_dirty`/`updateHeader`/`updateDashboard`/`updateSection`/`updateHero`/`updateBook`，`M.setup(deps)` 注入 `UIManager`/`Timer`/`UiScale`/`Memory`/`Repaint`/`Cards`/`Layout`/`IconRegistry`/`U`/`Screen`/`CLEAN_REFRESH_DELAY`/`CLEAN_REFRESH_DELAY_LOW`；`home_view.lua` 882→508 行，保留 `HomeWidget:update(opts, refresh_kind)` 浅合并实现并循环挂载 Refresh 方法。③ 新增 `xread/net/client_http.lua`（243 行），迁出 `urlencode`/`_persistAuth`/`login`/`apiUrl`/`_authHeaders`/`_captureShelfMeta`/`_ensureShelfRev`/`_rawGet`/`_rawPost`/`_reauthorize`/`_request`/`httpGet`/`httpPost`，`M.setup(deps)` 注入 `Safe`/`Perf`/`XUtil`/`json`/`Net`，零内部 `require`、net 层不反向依赖；`net/client.lua` 862→630 行，保留 `clean_url` 测试锚点与全部业务 API。④ 抵消新增边并清理无引用叶子：`uikit/transient_guard.lua` 内联为 `reader_toolbar.lua` 的 `close_transient_modals(except)`；`uikit/shelf_progress.lua` 内联进 `home/cards.lua` 为 `is_finished_book(row)`（cards 514 行）；`core/swipe_gate.lua` 内联进 `reader/reader_toolbar_ui.lua` 为局部 `SwipeGate`（680 行）；三个原文件删除且无残留引用。⑤ 指标与基线：静态依赖边 673→671（新增三条拆分边、删除三个叶子及其 outgoing 边后净减 2），依赖环 0、全层矩阵 violations=0、服务 32、`XRead:` 方法 7、`panels→uikit=19`/`uikit→panels=0`；生产 Lua 162 文件 / 39960 行（=39960 基线、≤40000 上限，余量 40）；`tests/baseline.json` 更新 `dep_edges_max=671`、`reader_toolbar_lines_max=700`、`home_view_lines_max=650`、`net_client_lines_max=650`，新增 `reader_toolbar_content_lines_max=700`、`home_view_refresh_lines_max=450`、`net_client_http_lines_max=300`。⑥ 契约与验证：新增 `tests/cases/293_0855_arch_batch4041.sh`，适配 `291/292/159/200/206/220/251/253/254/273/47` 历史契约；lint 全通过；定向回归 40 例全部 PASS（39 例定向脚本 + `10_package_consistency`）；按用户指令未执行全量回归测试。⑦ 构建与归档：`release/0.8.55/v1/`，stamp `20261223-1613`，两次独立构建 tar/zip 与 sidecar md5 一致 `REPRODUCIBLE`；tar `587955 B` md5 `6404645c4145e177ee460336d6c744da`，`.tar.gz.md5` 33 B md5 `d181a705ed2c7dcc5e8d029e7bb71250`，zip `720233 B` md5 `3f13e5d0e46e9eaa2b8c2199d3c1d2a4`，`.zip.md5` 33 B md5 `2cc840ac760dd5dab48c488d054d91d6`，`filelist.json` 292 B md5 `01d7aa982e4eddd3b8dd799b82c135c6`；部署后 `10_package_consistency` PASS（runtime files=254 / mismatches=0）；NAS 与飞书 koplugin 五件已上传并回拉校验一致（飞书 token：tar `O4ujb46xZoTZZzxjRIScqFZw6Ve`、tar.md5 `YqSjbJJxoob628xcdoFcp4zx6Mb`、zip `G4VCblgHuomd5Gxki8icOntC6Md`、zip.md5 `GS2ObDQRCos7SwxMyiec9GDj65c`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；架构分析文档更新为《xread-0.8.55-架构分析.md》；按用户指令暂不推送 GitHub。

0.8.54 第三十九批架构收敛（P1×2：`book/catalog_view.lua` 章节行拆分 + `feature/feature_home.lua` 首页同步拆分）：① 新增 `xread/book/catalog_row.lua`（153 行），承接 `ChapterRow` 全量 widget（`colors`/`rebuild`/`init`/`refreshCacheState`/`onTap`/`onFocus`/`onUnfocus`），`M.setup(deps)` 注入 `scaled`/`ChapterNo`/`Repaint`，模块内零 `require("xread...")`，聚焦/失焦刷新改走 `Repaint.setDirty`；`catalog_view.lua` 819→649 行，装配 `CatalogRow` 并保留 `ChapterRow` 别名，删除未使用的 `UIManager`/`Widget` 依赖与死组件 `MiniButton`。② 新增 `xread/feature/home_sync.lua`（405 行），承接 `norm_time`/`now_ms`/`cloneClientForChild`/`orderUrls`/`sameUrls`/`scheduleOrderIdle`/`runSilentOrderSync`/`scheduleSilentOrderSync`/`syncRemoteOrder`/`loginAsync`/`fetchShelfAsync`/`syncProgressAsync`/`syncProgressFromHome`，`M.setup(deps)` 注入 `SHARED`/`Safe`/`Err`/`Autotest`/`Subproc`/`Json`/`ProgressToast`/`MessageBox`/`Repaint`/`WallClock`，零内部 require；`feature_home.lua` 854→465 行，保留静默排序、登录/拉书架与首页同步薄门面，并删除未使用的 `Screen` 依赖。③ 抵消新增两条静态边并清理依赖：`uikit/ui_kit.lua` 的 `wrap_title` 改本地 `RenderText:sizeUtf8Text` 测量并移除 `TextWidget` 静态补丁依赖，删除无引用的 `core/text_metrics.lua`；`home/home_view.lua` 内联刷新延迟常量并移除 `uikit.config` 依赖，删除无引用的 `uikit/config.lua`，静态依赖边 674→673。④ 指标与基线：服务 32、`XRead:` 方法 7、依赖环 0、全层矩阵 violations=0、`panels→uikit=19`/`uikit→panels=0`；生产 Lua 162 文件 / 39957 行（≤39960 基线、≤40000 上限，余量 43），`tests/baseline.json` 更新 `dep_edges_max=673`、`prod_lines_baseline=39960` 并新增 `catalog_view_lines_max=660`、`catalog_row_lines_max=165`、`feature_home_lines_max=480`、`home_sync_lines_max=420`。⑤ 契约与验证：新增 `tests/cases/292_0854_arch_batch39.sh`，适配 `144/253/274/276/286/288` 与 `51/203/236/45` 历史契约；lint 全通过；定向 PASS（`45/50/51/58/78/144/203/236/243/253/274/276/286/288/290/291/292` 及 `10_package_consistency`）；按用户指令未执行全量回归测试。⑥ 构建与归档：`release/0.8.54/v1/`，stamp `20261223-1538`，两次构建 md5 一致 `REPRODUCIBLE`；tar `587817 B` md5 `75b78031b666b5b798835d85017073e6`，`.tar.gz.md5` 33 B md5 `867418be42576664409c35c9fa92eac8`，zip `718207 B` md5 `0bbe265a8ced1f95511a99f7118bae54`，`.zip.md5` 33 B md5 `e8471f3c51ee5488cd77c8a252476f00`，`filelist.json` 292 B md5 `e6988a7783c86cf2145aab78a2324dfa`；部署后 `10_package_consistency` PASS（runtime files=254 / mismatches=0）；NAS 与飞书 koplugin 五件已上传并回拉校验一致（飞书 token：tar `OOJzbf8HAo4JAkxL0hKcWqDL6mh`、tar.md5 `Zhwlb8csloFnzlxwcHBcuafA6yd`、zip `ExVnbdG6so0yI3xhDEJc2ikZ6wg`、zip.md5 `PhpVbRLHZoMQXWx9N38cCjw56wf`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；架构分析文档更新为《xread-0.8.54-架构分析.md》；按用户指令暂不推送 GitHub。

0.8.53 第三十八批架构收敛（P1×2：`uikit/reader_toolbar.lua` 亮度控件拆分 + `home/cards.lua` Hero 构建器拆分）：① 新增 `xread/uikit/reader_light_control.lua`（273 行），承接 `circle_icon_button`、`SliderBar` 与 `M.buildLightControl(opts)`，`M.setup(deps)` 注入 `Safe`/`Skin`/`Tokens`/`Ui`/`U`/`Repaint`/`TapBox`/`icon_box`，模块内零 `require("xread...")`；`reader_toolbar.lua` 1228→951 行，以 `require("xread.uikit.reader_light_control").setup{...}` 装配，保留局部 `SliderBar`/`circle_icon_button` 别名与 `M.buildLightControl` 兼容导出，原 `UIManager:setDirty` 改走 `Repaint.setDirty`。② 新增 `xread/home/cards_hero.lua`（604 行），承接 `intro_of`、`home_card_outer_inset`、`hero_card`、`hero_card_classic`，`M.setup(deps)` 注入 `Autotest`/`U`/`UiScale`/`Tokens`/`Ui`/`guard`/`INK`/`OffsetContainer`/`fixed_frame`/`background`/`tappable`/`image_widget`/`placeholder`，零内部 `require`；`home/cards.lua` 1104→505 行并保留兼容导出，迁出的 `Device` 依赖同步删除。③ 为抵消新增的两条静态边（`reader_toolbar→reader_light_control`、`cards→cards_hero`），删除 `home/layout.lua` 未使用的 `uikit.config` 依赖（`max_layers` 改直接取 `Memory.section_cache_layers() or 3`）与 `uikit/header_spec.lua` 的 `Tokens` 依赖（`M.title_face()` 改用已依赖的 `UiScale.face("cfont", 18.4, 23, nil)`），静态依赖边保持 674；服务 32、`XRead:` 方法 7、依赖环 0、全层矩阵 violations=0、`panels→uikit=19`/`uikit→panels=0`；生产 Lua 162 文件 / 39989 行（≤40000，余量 11），`tests/baseline.json` 更新 `prod_files=162`、`prod_lines_baseline=39990` 并新增 `reader_toolbar_lines_max=960`、`cards_lines_max=520`。④ 契约与验证：新增 `tests/cases/291_0853_arch_batch38.sh`，适配 `152/196/220/253/258/260/273` 历史契约；lint 全通过（`setDirty=8 (baseline 35)`、`schedule_in=6 (baseline 6)`，其余关键项 0）；定向静态/运行时 PASS（`09_syntax`、`10_package_consistency`、`41_build_reproducible`、`58_dependency_cycle_guard`、`78_production_slim`、`91_plugin_host_composition`、`94_menu_spec_split`、`144_273_contracts`、`183_0719_contracts`、`243_0800_architecture_bounds`、`255/257/259/262/275/276/281/289/290/291`、`107/112/215/216/217/237`、`150/154/159/164/200/206/226/247/251/254/274/59/76`、`24/75/90/146/147/287` 及运行时 `180_check_update_async`、`185_update_install_async`、`197_boot_manage_brightness_runtime`、`235_0798_pinlock`、`272_0833_boot_target_once`）；按用户指令未执行全量回归测试；历史 `277` 为与本批无关既有失败。⑤ 构建与归档：`release/0.8.53/v1/`，stamp `20261223-1450`，两次构建 md5 一致 `REPRODUCIBLE`；tar `588567 B` md5 `4a0f63e341e61e9331b7e39b53999d60`，`.tar.gz.md5` 33 B md5 `3de91fc69279d5f3e412023b66fb2cba`，zip `717518 B` md5 `7e06b2291101bdf87175d9e2fc6c4287`，`.zip.md5` 33 B md5 `f7e8650df97c930fec1727c16a5802f7`，`filelist.json` 292 B md5 `8f9823e87d11dc7ad9d4b6018751cd57`；NAS 与飞书 koplugin 五件已上传并回拉校验一致（飞书 token：tar `DXvDbBCeUoots4xlFBccR44T6Ng`、tar.md5 `DRgGb4mJWoGr7kxEdNdcwr0W6ne`、zip `Lca4bj2yxo8iPDxXbpBcLho56Gb`、zip.md5 `SzkBbZRvBoNZ9qxOtd0cqG8Y65d`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）；部署后 `10_package_consistency` PASS（runtime files=254 / mismatches=0）；按用户指令暂不推送 GitHub。

0.8.52 第三十七批架构收敛（P0×2：测试契约基线集中化 + `menus/boot_manage.lua` 拆分）：① 测试基线集中化：新增 `tests/baseline.json`（生产文件/行数、依赖边、依赖环、`XRead:` 方法数、服务数、`panels↔uikit` 19/0、15 层矩阵与菜单模块行数阈值）与 `tests/lib/xread_baseline.py`（从 `_meta.lua` 读取版本、加载基线）；`tests/lib/common.sh` 统一导出 `PYTHONPATH`、`XREAD_VERSION`、`XREAD_VERSION_LINE` 与全部 `XREAD_*` 阈值环境变量。70 个既有测试脚本的 70 处版本断言全部改为读取 `XREAD_VERSION_LINE`，`TC-58`（依赖边/方法数）、`TC-78`（生产行数上限）、`TC-243`（`panels↔uikit` 对）改读 `BASELINE`，历史契约检查 `BASELINE[...]` 键，后续升版只改 `_meta.lua`、收紧棘轮只改 `tests/baseline.json`。② 面板拆分：新增 `xread/menus/boot_manage.lua`（286 行），以 `M.setup(deps)` + `M.show(self)` 承接原 `update.lua` 中 `showBootManage` 的「插件管理」面板（开机界面/书架布局/休眠管理/亮度调节/屏保与密码锁屏/壁纸入口），模块零内部 `require("xread...")`，依赖由 `update.lua` 注入；`menus/update.lua` 仅保留薄入口并删除已迁出的 13 个依赖导入及未使用 `util`/顶层 `Device`，从 1029 行降至 742 行。为抵消新增 `update→boot_manage` 静态边，`Context` 改由组合根经 `main.lua` 装配面与 `plugin_host.lua` 的 `feature_menus` deps 注入，`update.lua` 删除 `update→core.context` 静态依赖，静态依赖边保持 674；服务总数保持 32、`XRead:` 方法 7、依赖环 0、全层矩阵 violations=0；生产 Lua 160 文件 / 39990 行（≤40000，余量 10）。③ 契约与验证：新增 `tests/cases/290_0852_arch_batch37.sh`，适配 `107/112/196/215/216/217/223/225/228/230/235/237/257/275/289` 历史契约（面板断言改读 `boot_manage.lua`）；lint 全通过；定向静态 PASS：`09_syntax`、`10_package_consistency`、`41_build_reproducible`、`58_dependency_cycle_guard`、`78_production_slim`、`91_plugin_host_composition`、`94_menu_spec_split`、`144_273_contracts`、`183_0719_contracts`、`243_0800_architecture_bounds`、`275_0837_arch_batch25`、`281_0843_update_fork_cancel`、`289_0851_arch_batch36`、`290_0852_arch_batch37`；运行时 PASS：`180_check_update_async`、`185_update_install_async`、`197_boot_manage_brightness_runtime`、`235_0798_pinlock`、`272_0833_boot_target_once`；按用户指令未执行全量回归测试。④ 构建与归档：`release/0.8.52/v1/`，stamp `20261223-1359`，两次构建 md5 一致 `REPRODUCIBLE`；tar `587763 B` md5 `fb27394fda7f6559da847b1c701a9b1a`，`.tar.gz.md5` 33 B md5 `d40528814562061f52f0f4586506e252`，zip `714687 B` md5 `4471c6ba14d44ffc9f211eb048e53863`，`.zip.md5` 33 B md5 `35bdb6bc943df4b81a81630e0c2ac201`，`filelist.json` 292 B md5 `1bde0a36f94e19ef29c4f20409f25b13`；NAS 与飞书 koplugin 五件已上传并回拉校验一致（飞书 token：tar `Ar6GbUfP0oLfEdxuuxZcaFnv6Og`、tar.md5 `EssVbCBwfovrzKxHBxic9BbQ6zd`、zip `AICAb1u4To11E9xbHCDcAkGS6Rh`、zip.md5 `ZEacbxTsboNl9cxHn9Zc99gV6Rc`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）。

0.8.51 第三十六批架构收敛（update 作业模块拆分 + pinlock 服务化）：新建 `xread/menus/update_jobs.lua`（180 行），承接原 `menus/update.lua` 中 7 个顶层更新检查/安装作业函数（`cancelAboutFetch`、`resultPath`、`childUpdateCheck`、`runUpdateCheckAsync`、`failureText`、`childApplyUpdate`、`runUpdateInstallAsync`），模块只依赖外部 `gettext`、`ffi/util.template`，不直接 require xread，由 `update.lua` 的 `M.setup(env)` 注入 `Timer`、`AsyncHttp`、`Subproc`、`json`、`guard`、`logger`、`Net`、`now_ms` 与 `makeUpdater`；`update.lua` 从 1198 行降至 1029 行。为抵消新增静态边，`update.lua` 的锁屏依赖改走 `SHARED.services.pinlock`（`main.lua` 在既有 pinlock 初始化处登记服务，`showBootManage` 7 处调用迁移），并清理 main、bookshelf_view、reading_stats、chapter_cache、meta_cache、comic_open、feature_font、feature_home、home_ticker、settings、updater、info_panel、reader_page、turn、reader_toolbar_ui、uikit/modal、update 等文件的未使用外部 require/局部别名。服务总数 31→32（新增 `pinlock`），静态依赖边保持 674（新增 `update→update_jobs`、删除 `update→pinlock` 净持平）、依赖环 0、全层矩阵 violations=0、`XRead:` 方法 7；生产 Lua 159 文件 / 39991 行（≤40000，余量 9）；新增 `tests/cases/289_0851_arch_batch36.sh`，同步 `94/144/183/217/232/235/281/286` 历史契约与全部版本断言至 `0.8.51`；lint 全通过；定向静态/运行时 PASS（含 `09_syntax`、`10_package_consistency`、`41_build_reproducible`、`58_dependency_cycle_guard`、`78_production_slim`、`243_0800_architecture_bounds`、`289_0851_arch_batch36`、`180_check_update_async`、`185_update_install_async`、`197_boot_manage_brightness_runtime`、`232_0795_update_dialog_fixed_progress`、`235_0798_pinlock`、`260_0822_feedback`、`272_0833_boot_target_once`、`281_0843_update_fork_cancel` 等），按用户指令未执行全量回归。构建 stamp `20261223-1319`，`REPRODUCIBLE`；tar `587450 B` md5 `f1cd1586aa530899e5ac519f17d3a7cc`，tar.md5 md5 `5690b4c4a8066acb66a34534a81a4662`，zip `713787 B` md5 `df0afd24701e874b3cdfc7bd2071aa4a`，zip.md5 md5 `6a560927b34b0445eb2d511c695cc4f8`，filelist `292 B` md5 `a6540ff2e5bfd6535043ba2543db2af1`；NAS 与飞书 koplugin 五件已上传并回拉校验一致。

0.8.50 目录页四态高对比配色（夜间同步）：目录行五态改用高对比源色并统一 1px 描边——在读 `COLOR_GRAY_5` 底白字黑边；聚焦 `COLOR_GRAY_9` 底黑字 `COLOR_GRAY_3` 边；正在下 `COLOR_GRAY_7` 底黑字 `COLOR_GRAY_2` 边；已缓存 `COLOR_GRAY_B` 底黑字 `COLOR_GRAY_7` 边；普通 `COLOR_WHITE` 底黑字 `COLOR_GRAY_9` 边；右侧底板维持 `COLOR_GRAY_D`（0xDD）。普通章号由 `COLOR_GRAY_6` 加深为 `COLOR_GRAY_4`；聚焦态同时切换背景与 `frame.color`，失焦按 `colors()` 恢复背景和边框；所有行 `bordersize = 1` 且标题可用宽度扣掉左右边框，避免描边挤压文字。夜间整屏反色后各态与底板亮度差保持不变，填充与底板色差 ≥34、边框与自身底色/底板色差 ≥60（静态校验），`04_catalog` 模拟器截图确认正常/已缓存/在读层次清晰。指标保持：服务 31、`XRead:` 方法 7、静态依赖边 674、依赖环 0、全层矩阵 violations=0，生产 Lua 158 文件 / 39995 行（≤40000，余量 5）；新增 `tests/cases/288_0850_catalog_colors.sh`，同步 `144/273/274/276/286` 历史目录配色契约，版本断言升至 `0.8.50`；lint 全通过；定向 19 例 PASS（18 例静态/构建契约 + `04_catalog` 运行时），未执行全量回归。构建 stamp `20261223-1249`，`REPRODUCIBLE`；tar `587522 B` md5 `84af5202ce3d9113a2f280301b066e4f`，tar.md5 md5 `6b09959b12e30edbc7979a6394883206`，zip `713119 B` md5 `be4993e26ec0f4a4b5dd017c7c5bbe8e`，zip.md5 md5 `3bf60ac58b541b31dfd675e88688aae3`，filelist `292 B` md5 `dccaac06c015b95fcf58cf2ba7ab877a`；NAS 与飞书 koplugin 五件已上传并回拉校验一致。

0.8.49 第三十五批架构收敛（首页展示与无缝打开入口服务化）：`xread/home/home_screen.lua` 的 `M.setup(env)` 不再捕获 `XRead`，在 `SHARED.services.home` 服务表上注册 `api.showHome(self, page)`，生产与 dev 共 19 处 `self:showHome(...)` 与 3 处 `inst:showHome(1)` 全部改为 `SHARED.services.home.showHome(...)` 显式服务调用，两处内部重入改走 `SHARED.services.home.showHome(self, page)`；`main.lua` 的 `function XRead:_openHtmlSeamless(path, after_open)` 替换为新建 `SHARED.services.open_html.open(self, path, after_open)`，`xread/feature/cache/comic_open.lua` 与 `xread/session/open_chapter.lua` 两处调用迁移，main 不再保留该委托方法。同批修复 `main.lua` 中 `local function warmup(self)` 定义晚于 `XRead:init()` 调用点的作用域隐患（Lua 会在 `init` 中把 `warmup` 解析成全局 nil，模拟器日志报 `attempt to call global 'warmup' (a nil value)`），把 `warmup` 函数块整体前移到 `init` 之前且未增加生产行数。服务总数 30→31（新增 `open_html`，`home` 增加 `showHome`），`XRead:` 方法 9→7（累计较 180 减少 173，仅剩 KOReader 生命周期/宿主入口），静态依赖边保持 674、依赖环 0、全层矩阵 violations=0，生产 Lua 158 文件 / 39991 行（≤40000，余量 9）；`TC-58` 棘轮收紧为 `edges <= 674` / `methods <= 7` 并登记 `showHome`、`_openHtmlSeamless` 两个下沉方法；新增 `tests/cases/287_0849_arch_batch35.sh`，版本断言批量升至 `0.8.49`，`75_skeleton_guard`、`125_ui_232_contracts`、`146_275_night_skeleton`、`147_276_contracts`、`183_0719_contracts` 等契约锚点同步；lint 全通过（`setDirty=9 (baseline 35), cross_feature=0, raw_full=0, raw_full_mode=0, pcall=0, err_id_as_text=0, schedule_in=6 (baseline 6), bare_global=0, long_functions=0, shared_unknown=0, slash_require=0, guard_boilerplate=0`）；定向 20 例 PASS（`09_syntax`、`10_package_consistency`、`41_build_reproducible`、`58_dependency_cycle_guard`、`78_production_slim`、`75_skeleton_guard`、`125_ui_232_contracts`、`24_home_paint_mode`、`59_toolbar_home_direct`、`90_home_return_no_native_shelf`、`146_275_night_skeleton`、`147_276_contracts`、`243_0800_architecture_bounds`、`273_0835_ui_feedback`、`274_0836_home_resume_night`、`276_0838_arch_batch26_ui`、`281_0843_update_fork_cancel`、`285_0847_arch_batch34`、`286_0848_bugfix`、`287_0849_arch_batch35`）；按用户指令未执行全量回归。构建 stamp `20261223-1220`，tar `587393 B` md5 `e972c12a80f219df3328029e34aaca65`，tar.md5 md5 `a341357d2d9184470e9a82554b8b4998`，zip `713024 B` md5 `bed4a91129b10db6ea0e6873d4d0961b`，zip.md5 md5 `fa21f0122ec85bc6ff2d99d9cec566f9`，filelist `292 B` md5 `5cfcab8fc9d01637572295afa98eb14f`，可复现构建 `REPRODUCIBLE`；NAS 与飞书 koplugin 五件已上传并回拉校验一致。

0.8.48 三项真机问题修复：① 账号管理崩溃：`menus/account.lua` 的 `M.setup(env)` 已定义局部 `Shared = env.SHARED`，但 `showAccountManage` 内 9 处误写为大写全局 `SHARED.`，点击「账号管理」触发 `attempt to index global 'SHARED' (a nil value)`；已全部改为 `Shared.`，并同步修正 `menus/test.lua` 两处同类 `SHARED.services.settings_log.saveSetting`。② 检查更新报错：`menus/update.lua` 顶层 helper `childUpdateCheck` / `runUpdateCheckAsync` 位于 `M.setup` 外且未捕获 `SHARED`，子进程检查更新访问全局 `SHARED` 为空；改为显式透传 `Shared` 参数并更新三个调用点，同时修复 `home/hero_info.lua` 简介补全重建回调 `M.build(..., SHARED)` 透传。③ 目录页已缓存章节项与右侧 `COLOR_GRAY_D` 底板同色粘连：`book/catalog_view.lua` 的 `ChapterRow:colors()` 已缓存项背景由 `COLOR_GRAY_D` 改 `COLOR_GRAY_E`，普通项仍保持 0.8.31 的 `COLOR_WHITE / COLOR_BLACK / COLOR_GRAY_D` 与既有间距，聚焦/失焦逻辑不变。指标与服务规模保持不变：服务 30、`XRead:` 方法 9、静态依赖边 674、依赖环 0、全层矩阵 violations=0，生产 Lua 158 文件 / 39991 行。新增 `tests/cases/286_0848_bugfix.sh`（静态断言 + 置 `SHARED=nil` 加载 `account.lua` 的 Lua 运行时账号管理单测）；同步版本断言与 `144/183/274/276/284` 契约，并把历史测试中 `methods <= 14` 残留统一改 `methods <= 9`。定向 PASS：`09_syntax`、`10_package_consistency`、`41_build_reproducible`、`52_test_connection_address`、`58_dependency_cycle_guard`、`78_production_slim`、`144_273_contracts`、`180_check_update_async`、`183_0719_contracts`、`273_0835_ui_feedback`、`274_0836_home_resume_night`、`276_0838_arch_batch26_ui`、`281_0843_update_fork_cancel`、`284_0846_arch_batch33`、`285_0847_arch_batch34`、`286_0848_bugfix`（PASS=16 FAIL=0）；按用户未要求不执行全量回归。lint 全通过；两次构建 tar/zip 与 sidecar md5 一致 `REPRODUCIBLE`（stamp `20261223-1150`），已发布 NAS 并对五件回拉 `cmp` 一致。

0.8.47 第三十四批架构收敛（入口方法收敛）：`main.lua` 的 `testConnection` 迁入既有 `SHARED.services.backend.testConnection(self, opts)`（`net/backend.lua` 补齐 `Plog` 依赖与 `now_ms` 注入，健康检查与连接状态回写走 `Safe.safe`），`_makeHeroInfo` 迁入既有 `SHARED.services.home.heroInfo(self, hero_book, cover_paths)`（`feature_home` 直接 require `home/hero_info`，`home_screen` 改服务调用，`main.lua` 移除 HeroInfo 依赖），`showBookSettingsPanel` 迁入既有 `SHARED.services.book_settings.showPanel(self)`（由 `book_settings_panel` 的 `M.setup` 挂载，`reader_toolbar_ui` 与 dev flow 改显式服务调用）；`hookMenuOrder`、`warmup` 收为 `main.lua` 局部函数，清理 main 中已迁出的 `Plog`/`HeroInfo`/`logger`/`T`/`ffiutil`/`display_address` 依赖。服务总数保持 30，`XRead:` 方法 14→9（累计较 180 减少 171），静态依赖边 675→674、依赖环 0、全层矩阵 violations=0，生产 Lua 158 文件 / 39991 行（余量 9；`main.lua` 395→326，`net/backend.lua` 1676→1740，`feature_home.lua` +2）。`TC-58` 收紧为 `edges <= 674` / `methods <= 9` 并登记 5 个下沉方法，同步适配 `155`/`183` 与历史架构契约的棘轮字符串，新增 `TC-285`，69 个测试脚本版本断言升至 `0.8.47`。定向 PASS：`09_syntax`、`57`、`58`、`78`、`91`、`104`、`125`、`135`、`145`、`155`、`170`、`183`、`208`、`209`、`219`、`221`、`225`、`226`、`228`、`235`、`237`、`238`～`241`、`243`、`244`、`255`、`257`、`259`、`260`、`261`、`262`、`273`、`281`～`285`、`10_package_consistency`、`41_build_reproducible`、`52_test_connection_address`；按用户指令不执行全量回归测试。lint 全通过；两次构建 tar/zip 与 sidecar md5 一致 `REPRODUCIBLE`（stamp `20261223-1117`），已发布 NAS 与飞书 koplugin 并回拉校验一致。

0.8.46 第三十三批架构收敛（设置读写服务化）：`xread/core/settings_log.lua` 的 3 个 `XRead` 方法（`getSetting`、`saveSetting`、`shelfLayoutMode`）迁为 `api.getSetting(self, key, default)`、`api.saveSetting(self, key, value)`、`api.shelfLayoutMode(self)`，模块头合并 `local M, api = {}, {}` 并删除重复声明，`shelfLayoutMode` 内部改走 `api.getSetting(self, "shelf_layout", "4x4")`。28 个文件 108 处 `getSetting`、14 个文件 57 处 `saveSetting`、7 个文件 10 处 `shelfLayoutMode`，以及 `diag`/`feature_book_settings`/`book_settings_panel`/`menus/update`/`menus/update_wallpaper`/`session/open_book` 中 `plugin:`/`p:` 形式调用全部迁为显式服务调用；`menus/autosleep.lua` 与 `menus/pinlock.lua` 经注入的 `SHARED.services.settings_log` 访问，`main.lua` 向 pinlock 注入 `shared = SHARED`，并压缩两个文件的服务访问辅助函数（17→11 行、20→12 行）把首轮 40006 行压回 39994。服务总数保持 30，`XRead:` 方法 17→14（累计较 180 减少 166），静态依赖边保持 675、依赖环 0、全层矩阵 violations=0，生产 Lua 158 文件 / 39994 行（余量 6）；`TC-58` 收紧为 `edges <= 675` / `methods <= 14` 并登记 3 个下沉方法、对 KOReader `LuaSettings` 合法接收者豁免，新增 `TC-284`，适配 `57/104/135/145/170/208/209/219/221/225/226/228/260/261` 等历史契约并将 68 个测试脚本版本断言升至 `0.8.46`。定向 PASS：`09_syntax`、`57`、`58`、`78`、`91`、`10_package_consistency`、`41_build_reproducible`、`183`、`219`、`221`、`225`、`226`、`228`、`235`、`238~241`、`243`、`244`、`260`、`261`、`273`、`281~284`；按用户指令不执行全量回归测试。lint 全通过；两次构建 tar/zip 与 sidecar md5 一致 `REPRODUCIBLE`（stamp `20261223-1048`），已发布 NAS 与飞书 koplugin 并回拉校验一致。

0.8.45 第三十二批架构收敛（提示与后台网络调度服务化）：`xread/panels/feedback.lua` 的 4 个 `XRead` 方法（`showInfo`、`_uiHasOverlay`、`_spawnNetTask`、`_scheduleNetJob`）迁入新建 `SHARED.services.feedback`，统一为 `api.showInfo/uiHasOverlay/spawnNetTask/scheduleNetJob(self, ...)`；模块头合并 `local M, api = {}, {}`，`M.attach` 用 `env.SHARED.services.feedback = api` 挂载，调度器内部弹层判定改走 `api.uiHasOverlay(self)`。25 个生产/dev 模块的 62 处括号调用与 26 处表构造调用全部迁移为显式服务调用；`dev/autotest_home_flow.lua` 的 `prev_chapter_autoload` 插桩改为临时替换服务函数并恢复。服务总数 29→30，`XRead:` 方法 21→17（累计较 180 减少 163），静态依赖边保持 675、依赖环 0、全层矩阵 violations=0，生产 Lua 158 文件 / 39998 行（余量 2）；`TC-58` 收紧为 `edges <= 675` / `methods <= 17` 并登记 4 个下沉方法，新增 `TC-283`，适配 `91`/`183` 并统一版本断言到 `0.8.45`。定向静态 PASS：`09_syntax`、`10_package_consistency`、`41_build_reproducible`、`58_dependency_cycle_guard`、`78_production_slim`、`91_plugin_host_composition`、`183_0719_contracts`、`243_0800_architecture_bounds`、`282/283`；运行时 `30_comic_open`、`105_comic_prefetch_runtime`、`180_check_update_async`、`260_0822_feedback`、`273_0835_ui_feedback`、`281_0843_update_fork_cancel` PASS；按用户指令不执行全量回归测试。构建 tar/zip 与 sidecar md5 两次一致 `REPRODUCIBLE`（stamp `20261223-1006`），NAS 与飞书 koplugin 五件及架构文档已归档回拉校验。

0.8.44 第三十一批架构收敛（漫画预取/回收/下载打开链路服务化）：`xread/feature/cache/comic_open.lua` 的 4 个 `XRead` 方法（`_prefetchComicChapters`、`trimComicCache`、`_comicExtendIfNeeded`、`downloadComicAndOpen`）迁入新建 `SHARED.services.comic_open`，统一为 `api.prefetchChapters/trimCache/extendIfNeeded/downloadAndOpen(self, ...)`；`pack.lua`、`quick/close.lua`、`session/open_chapter.lua`、`session/prefetch.lua`、`comic_open` 内部与 2 个 dev flow 改为显式服务调用，`api` 提升到 `install_comic_prefetch` 之前声明。服务总数 28→29，`XRead:` 方法 25→21，静态依赖边保持 675、依赖环 0、全层矩阵 violations=0，生产 Lua 158 文件 / 39998 行（余量 2）；`TC-58` 收紧为 `edges <= 675` / `methods <= 21` 并登记 4 个下沉方法，新增 `TC-282`，适配 `48/92/103/135/175` 与历史契约并将 65 个测试脚本版本断言升至 `0.8.44`。定向静态 PASS：`09_syntax`、`10_package_consistency`、`58_dependency_cycle_guard`、`78_production_slim`、`275/280/281/282/48/92/103/135/175`；运行时 `30_comic_open`、`105_comic_prefetch_runtime` PASS；按用户指令不执行全量回归测试。构建 tar/zip 与 sidecar md5 两次一致 `REPRODUCIBLE`（stamp `20261223-0945`），NAS 与飞书 koplugin 五件及架构文档已归档回拉校验。

0.8.43 检查更新异常退出修复（依据真机诊断包修正根因）：真机 crash.log 显示故障版本实际为 v0.8.37（设备热更新记录为 0.8.35→0.8.37，未安装 0.8.36），点击「检查更新」在 `menus/update.lua:779` 调用 `SHARED.services.update.checkForUpdateInteractive` 报 nil；根因是 0.8.37 更新/启动管理服务化时 `install_apply` 未将局部 `api` 重新绑定到 `SHARED.services.update`，导致 `checkForUpdateInteractive`/`confirmUpdate`/`applyUpdateFlow` 注册到 boot api。该缺陷已在 0.8.38 修复，当前 0.8.43 已保留重新绑定并由 `TC-275` 守护；本版另加入 AsyncHttp 在途请求取消与回调守卫作为防御性加固（`Async.get` 返回可取消句柄、`Async.cancel(req)` 终止子进程并抑制回调、`cancel_about_fetch(self)` 清定时器与在途请求、回调面板/token 守卫与 `confirmUpdate` guard），新增 `TC-281` 覆盖静态与运行时取消行为，并同步 64 个既有测试脚本版本断言。服务总数保持 28，`XRead:` 方法 25，静态依赖边 675、环 0、全层矩阵 violations=0，生产 Lua 158 文件 / 39998 行（余量 2）；构建 tar/zip 与 sidecar md5 两次一致 `REPRODUCIBLE`（stamp `20261223-0900`），NAS 与飞书五件及架构文档已归档回拉校验；按用户指令不执行全量回归测试。当前 0.8.43 已覆盖日志中的 nil 崩溃点，建议真机复验。

0.8.42 第三十批架构收敛（菜单入口与通用面板服务化）：`menus/account.lua`、`cache.lua`、`more.lua`、`settings.lua`、`test.lua`、`update_wallpaper.lua` 与 `panels/more_panel.lua` 的 7 个入口/面板方法（`showAccountManage`、`showCacheManage`、`showMorePanel`、`showSettings`、`showTestManage`、`syncWallpapers`、`showMoreListPanel`）迁入新建 `SHARED.services.menu_entries`；`main.lua`、`home_screen`、`feature_home`、`menus/more`、`menus/server`、`menus/update`、`book_settings_panel`、`reader_toolbar_ui` 与 dev flow 全部改为显式服务调用；`XRead:` 方法 32→25（累计较 180 减少 155），服务总数 27→28，静态依赖边保持 675、依赖环 0、全层矩阵 violations=0，生产 Lua 158 文件 / 39992 行（余量 8）；`TC-58` 收紧 `methods <= 25`，新增 `TC-280` 并适配菜单/面板历史契约；按本轮指令不执行全量回归。
0.8.41 第二十九批架构收敛（开书与切章服务化）：`xread/session/open_book.lua` 的 `_cancelOpenBook`、`_fetchChapterListAsync`、`openBook`、`_closeSwitchOverlay` 4 个方法迁入新建 `SHARED.services.open_book`，`xread/session/open_chapter.lua` 的 `_beginChapterSwitch`、`openAtChapter`、`_watchPlaceholderFill` 3 个方法迁入新建 `SHARED.services.open_chapter`；`home/hero_info`、`home/home_screen`、`host/shelf_ui`、`host/catalog`、`quick/landing`、`quick/reading_ops`、`session/prefetch` 与 3 个 dev flow 全部改为显式服务调用，两个 session 文件的 `XRead:` 方法清零。生产 Lua 158 文件 / 39986 行（≤40000，余量 14），服务总数 25→27，`XRead:` 方法 39→32（较 180 减少 148），静态依赖边保持 675、环 0、全层矩阵 violations=0；lint 全通过；`TC-58` 收紧 675/32，新增 TC-279 并同步 7 个历史契约与 62 个版本断言到 0.8.41。

0.8.37 第二十五批架构收敛（更新/启动管理服务化）：`menus/update.lua` 剩余 10 个 `XRead:` 方法迁入 `SHARED.services.boot`（`refreshHomeForShelfLayout`、`showBootManage`）与新建 `SHARED.services.update`（`_notifyUpdateWhenHomeReady`、`notifyUpdateAvailable`、`quietUpdateCheck`、`showAboutPanel`、`_showAboutPanel`、`checkForUpdateInteractive`、`confirmUpdate`、`applyUpdateFlow`）；`main.lua`、`home/home_screen.lua`、`menus/more.lua`、`menus/update.lua` 内部及 dev flow 全部改为显式服务调用，旧 `XRead:` 方法式调用清零，插件管理壁纸标签修正为「后端壁纸文件」。生产 Lua 158 文件 / 39983 行（≤40000，余量 17），`menus/update.lua` 1186 行，服务总数 20，`XRead:` 方法 58（较 180 减少 122），静态依赖边 675、环 0、全层矩阵 violations=0；lint 全通过；`TC-58` 收紧 675/58，`TC-94` 菜单期望方法 15→5，新增 TC-275 并同步 40 个遗留版本断言到 0.8.37；定向静态/运行时复测通过；tar.gz/zip 与 sidecar md5 两次构建一致 REPRODUCIBLE（stamp `20261223-0143`），NAS 与飞书 koplugin 已归档回拉校验，架构文档更新为 `xread-0.8.37-架构分析.md`。

0.8.36 目录样式与夜间返回首页修复：① 目录页章节项间距 `scaled(7)`→`scaled(6)`，在读/聚焦/已缓存/普通四态整体加深一档（普通行聚焦底色 `COLOR_GRAY_D`），并修复 `onUnfocus` 把颜色表误赋给 `frame.background` 的问题；② 修复夜间正文工具栏点「首页」返回后首页下半区操作栏/书架残缺：`Repaint.resume_render(gen, mode_override)` 增加可选最终模式，工具栏直返「首页」传入 `Repaint.home_transition_mode()`，避免 `closeBookToHome` 的夜间 `full` 刷新被冻屏队列清空后降级为 `[partial]`；③ 诊断包定位 `menus/update.lua` 的 `install_about` 缺少 `local SHARED = env.SHARED` 导致 `fetchAboutServerVersion` 定时回调访问 `SHARED` 报 nil，已补齐捕获。生产 Lua 158 文件 / 40000 行（上限 40000），`XRead:` 方法 68、依赖边 675、服务 19，lint 全通过；新增 TC-274 并同步 TC-273/TC-59，定向验证通过；tar.gz/zip 与 sidecar md5 两次构建一致 REPRODUCIBLE。

0.8.35 真机 UI 六项反馈修复与呼出区 1/4：设置页翻页管理选项切换局部刷新去整页闪烁；首页「最近阅读/本周阅读」黑色竖条尺寸统一；正文工具栏章号/可用项文字改纯黑并激活加粗；目录管理文案改为上滑/下滑翻页且目录行距 5→7、普通行分隔线 `COLOR_GRAY_9` 并统一 1px 边框；正文中部呼出菜单点击区域由 1/5 扩为 1/4。

0.8.34 返回链路根因修复与冗余回退（第二十三批清理）：真机日志确认 v0.8.33 正文点「书架」后误跳首页的根因是 `menus/update.lua` 的 `applyBootTarget` 使用 per-instance `_boot_applied`，ReaderUI/FileManager 新建插件实例后重启 boot_target 并调用 `openHome()` 覆盖书架；本版改为进程级 `SHARED.boot_target_started`（已在 `core/shared.lua` 登记），启动目标全进程仅应用一次。同步回退 v0.8.33 基于错误推断加入的跨实例 `MiuiHome` 同步、`live_home(shelf)` 栈顶扫描 + 重试、`_home_force_full` 整屏刷新三组冗余改动，`host/shelf_ui.lua` 返回/关闭逻辑恢复 0.8.32 简单路径，保留 `SHARED.services.shelf` 服务签名（68 方法 / 19 服务 / 675 静态边 / 158 文件 / 39999 行，lint 全通过）；新增 TC-272，以 `XREAD_AUTOTEST_BOOT=1` 强制开启 boot_target 路径，验证开书→工具栏书架后 boot_target 只执行 1 次且书架后不再被 HomePaint 覆盖；回退冗余逻辑后首页顶栏/hero 空白问题恢复。
0.8.33 第二十二批架构收敛 + 返回首页现场修复：`book/bookshelf_view.lua` 的 `showBookshelf`、`openShelf`、`_refreshShelfInBackground` 与 `host/shelf_ui.lua` 的 `showMiuiShelfGrid`、`showBookCatalog` 共 5 个书架构建/刷新/展示方法统一迁入 `SHARED.services.shelf`；5 个方法迁出 `XRead`（73→68，累计较 180 减少 112），服务总数 18→19，调用方与服务内互调全部显式经 `SHARED.services.shelf`，未新增静态依赖边；生产 Lua 158 文件 / 40000 行（≤40000），内部依赖边保持 675，`panels↔uikit` 保持 19/0，全层矩阵 violations=0；新增 TC-271 守护本批契约。同批现场修复：跨插件实例统一取 `SHARED.home_view`/存活书架，`showMiuiShelfGrid` 开关新书架时同时关闭旧实例残留书架；`returnToHome` 仅在顶层可见首页存在时直接返回，否则保留书架、跳过骨架同步重建首页并重试，成功后才关闭书架；返回首页按 `Repaint.full_mode()` 整屏提交并在 1.2s 重建时继续强制整屏，修复返回「我的首页」后顶栏左侧/hero 大面积空白与书架闪现后误跳首页、短暂出现「正在恢复书架…」的问题；`closeBookToHome` 同步设置整屏刷新标记。`feature/cache/cache_ops.lua` 3 个整本缓存与删除流程方法（`removeBookFlow`、`chooseBookToCache`、`doCacheBook`）、`feature/cache/remove.lua` 2 个删书确认/书架刷新方法（`_confirmRemoveBook`、`_refreshShelvesAfterRemove`）与 `feature/cache/download.lua` 的 `downloadBookToDevice` 统一迁入 `SHARED.services.cache_ops`；6 个方法迁出 `XRead`（79→73，累计较 180 减少 107），服务总数 17→18，调用方与 dev flow 全部显式经服务取用，服务内互调改走 `api.*`，未新增静态依赖边；生产 Lua 158 文件 / 39999 行（≤40000），内部依赖边保持 675，`panels↔uikit` 保持 19/0，全层矩阵 violations=0；新增 TC-270 守护本批契约。同批修复：首页骨架条件排除阅读中与书架页，`shelf_ui.returnToHome` 兜底同步构建首页且跳过骨架，`closeBookToShelf` 设置 0.6s 书架返回防误触窗口，修复正文点「首页/书架」出现「正在恢复书架…」以及点书架先回书架后误跳首页的问题。

0.8.31 第二十批架构收敛 + 现场修复：`menus/server.lua` 4 个管理入口（页面管理、服务器/地址管理、书架管理、书架管理对话框）并入既有 `SHARED.services.server`，`cache/cover_pipeline.lua` 4 个封面流水线方法（异步取封面、缺封面队列、重试循环启停）并入既有 `SHARED.services.cover`；8 个方法迁出 `XRead`（87→79，累计较 180 减少 101），服务总数保持 17，调用方与 dev flow 全部显式经服务取用，服务内互调改走 `api.*`，未新增静态依赖边；生产 Lua 158 文件 / 39999 行（≤40000），内部依赖边保持 675，`panels↔uikit` 保持 19/0，全层矩阵 violations=0；新增 TC-269 守护本批契约。同批修复：壁纸同步完成提示改为「删除 N 张」；首页构建与返回书架前强制清理遗留启动骨架，修复正文点「首页/书架」卡在「正在恢复书架…」的异常。

0.8.30 第十九批架构收敛：`net/backend.lua` 16 个连接/鉴权方法（地址解析、连接状态推送/刷新/落盘、后端不可用降级提示、请求守卫、鉴权持久化/恢复/清理、登录与凭据同步）迁入 `SHARED.services.backend`；16 个方法迁出 `XRead`（103→87，累计较 180 减少 93），调用方全部显式经 `SHARED.services` 取用，服务内互调改走 `api.*`，未新增静态依赖边；生产 Lua 158 文件 / 39997 行（≤40000），内部依赖边保持 675，`panels↔uikit` 保持 19/0，全层矩阵 violations=0；新增 TC-268 守护本批契约。

0.8.29 第十八批架构收敛：目录宿主 6 个方法（阅读器目录、点章合帧、目录跳章、书架目录、章节缓存状态、目录灰底通知）迁入 `SHARED.services.catalog`，章节预取族 6 个方法（最近书目录预取、上一章预热、相邻章预取、按页进度预取、当前章正文预取、开章预取入口）迁入 `SHARED.services.prefetch`；12 个方法迁出 `XRead`（115→103），调用方全部显式经 `SHARED.services` 取用，服务内互调改走 `api.*`，未新增静态依赖边；生产 Lua 158 文件 / 39998 行（≤40000），内部依赖边保持 675，`panels↔uikit` 保持 19/0，全层矩阵 violations=0。

0.8.28 第十七批架构收敛：阅读期动作 9 个方法（阅读记录、字号/行距、上下/指定跳章、重载/刷新、手动同步、换源）迁入 `SHARED.services.reading_ops`，本地书链路 6 个方法（打开本地书、退出回首页钩子、本地书架条目/封面/列表、删书确认）迁入 `SHARED.services.local_books`；15 个方法迁出 `XRead`（130→115），调用方全部显式经 `SHARED.services` 取用，服务内互调改走 `api.*`，未新增静态依赖边；生产 Lua 158 文件 / 39996 行（≤40000），内部依赖边保持 675，`panels↔uikit` 保持 19/0，全层矩阵 violations=0。

0.8.27 第十六批架构收敛：页脚恢复/应用/目录注入 6 个方法迁入 `SHARED.services.reader_footer`，漫画换章桥/落点锁 4 个方法迁入 `SHARED.services.comic_landing`，后台补章队列 `_bgFetchChapters` / `startCacheMore` 并入既有的 `SHARED.services.bg_cache`；12 个方法迁出 `XRead`（142→130），调用方全部显式经 `SHARED.services` 取用，未新增静态依赖边；生产 Lua 158 文件 / 39996 行（≤40000），内部依赖边保持 675，`panels↔uikit` 保持 19/0，全层矩阵 violations=0。

0.8.26 第十五批架构收敛：引入统一 `SHARED.services` 服务命名空间（`settings_log` / `book_settings` / `font` / `cache_admin` / `bg_cache` / `page_mode` / `server` / `boot` / `mem_guard` / `cover`），Plog 去掉 `host:_logWrite` 兼容兜底，17 个跨层方法迁出 `XRead`（159→142）；生产 Lua 158 文件 / 39995 行（≤40000），内部依赖边保持 675，`panels↔uikit` 保持 19/0，全层矩阵 violations=0。

0.8.25 第十四批架构收敛：日志能力迁入服务表（Plog 增加显式 writer 钩子），书内设置动作迁入服务表，清理 `quick/reading_ops.lua` 未使用的 `quick.turn` 依赖与死局部函数；生产 Lua 158 文件 / 39994 行（≤40000），内部依赖边收紧至 675，`XRead:` 方法数 159，`panels↔uikit` 保持 19/0，全层矩阵 violations=0。

0.8.22 真机反馈八项：关于本机「屏幕分辨率」改「屏幕信息」；本地书正文工具栏保留「书源」并与前光同款置灰；换源确认去掉当前阅读行、精简提示；进度卡「知道了」改为即时收起；首页「我的书架 共 N 本」数量恢复灰色；仪表盘「本周阅读」增加与 hero 最近阅读一致的黑块竖条；段落缩进由 CSS 统一 2em 并自动剔除源文本自带的半角/全角缩进（无则补、过多则纠正）；正文设置新增「目录翻页」区域，可选「上划上一页，下划下一页 / 下划上一页，上划下一页」。

0.8.21 第十二批架构收敛：quick→book 清零（`BookExport`/`ReadingStats` 由组合根经 `Ctx` 注入，`reader_page` 位置文案改用 `core.chapter_no`），全仓内部依赖边降至 677；`quick` 依赖矩阵移除 `book`，`XRead` 方法数维持 180 上限。上一批（0.8.20 第十一批）已完成 menus→net、quick→home、book→panels、core→data 清零。

## 安装

1. 把 `xread.koplugin/` 整个目录复制到 KOReader 的 `plugins/` 下。
2. 重启 KOReader，首次配置：从 KOReader 文件管理器打开 `xread_books/` 下任意一本书，轻点屏幕中间呼出快捷面板 →「更多」→「账号管理 / 地址管理」填后端地址、账号、密码。
3. 之后从「我的书架」选书阅读即可。

## 本地开发 / 回归测试

环境：WSL Ubuntu + KOReader 模拟器。WSL1（无 VT-x）见 `doc/WSL1模拟测试指南.md`，WSL2 见 `doc/WSL2模拟测试指南.md`。

仓库自带全量回归：`tests/` 下 **277 个 case**，其中 275 个进全量（82 / 85 是性能用例，需 `--perf` 单独跑）。

```bash
cd tests

# 全量回归：逐用例落盘，重跑自动跳过已 PASS
bash run_all.sh --resume

# 指定用例（用 cases/ 下的文件名，不带 .sh）
bash run_all.sh --only 07_stats 114_ui_229_contracts

# 性能用例（82 / 85，默认不混进全量）
bash run_all.sh --perf
```

可续跑机制：状态写在 `tests/.resume/full.tsv`（`--only` 子集按脚本集合哈希另存）。被中断（例如切换执行环境带走 WSL 进程）后直接再启动一次即可接着跑，不会从头重来。

用例默认用仓库内的 `xread.koplugin/` 作为源码；要指向别的工作副本或指定待校验的包：

```bash
export XREAD_PLUGIN_SRC=/path/to/xread.koplugin
export XREAD_PKG_DIR=/path/to/release/<版本>/v1   # 用例 10_package_consistency 用
```

静态检查（额度基线在 `xread.koplugin/tools/lint_baseline.json`，只允许不高于基线）：

```bash
bash xread.koplugin/tools/lint.sh
```

## 发布（一次出发布版 + 测试版）

```bash
# 1) 升版本：改 xread.koplugin/_meta.lua 的 version
# 2) 一次出两个包（内部连打两次比对 md5，输出 REPRODUCIBLE 才继续）
cd xread.koplugin && bash tools/release.sh --stamp 20261213-1511
#    产物：release/<版本>/v1/
#      xread.koplugin_v<版本>_<stamp>.tar.gz   + .tar.gz.md5   ← 发布版
#      xread.koplugin_v<版本>_<stamp>.zip      + .zip.md5      ← 测试版
#      filelist.json                                          ← 只登记 tar.gz
# 3) 上传：tar.gz/.md5 + filelist.json 覆盖到 NAS plugin/；zip/.md5 同目录放包但不改 filelist
```

两版定义与差别：

| | 发布版 | 测试版 |
| --- | --- | --- |
| 格式 | `.tar.gz` | `.zip` |
| 是否进 `filelist.json` | 是 | 否 |
| 获取方式 | 插件「检查更新」自动拉到 | 手动下载放插件目录，走「检查更新」装本地包 |
| 用途 | 全部设备升级 | 单机验证、回滚、灰度 |

两个包同一份源码、同一个 `--stamp` 构建，md5 可复现；`dev/` 目录（autotest 注入）被排除在包外，不进任何发布物。包内版本与文件名版本必须一致（用例 `10_package_consistency` 校验）。

代码只有 `main` 一条线：测试版与发布版同源码，差别只在封装格式和是否进 `filelist.json`，因此不需要单独的 test 分支；要给某台设备验灰度，发 zip 让它本地安装即可，验证完想回退就发上一版 zip。

## 已知限制

| 限制 | 原因 | 影响 |
| --- | --- | --- |
| 章数 > 800 的长篇，目录灰底只按分片体积判断，不校验章节身份 | `chapter_state.lua` 在 `#chapters > 800` 时把 url 置空；带 url 时 `chapter_cache:has` 要 `io.open` 读首行，几千章逐行 open 在 KPW3 上是秒级 | 目录重排 / 换源过的长篇，同序号的旧分片可能仍显示「已缓存」（灰底虚报）；点进去会重新抓取，正文不受影响 |
| 后台预取写分片不会即时刷新目录灰底 | 预取在 fork 子进程里，拿不到主进程 UI；0.6.298 起子进程写前直接摘掉 onPut 回调 | 灰底随轮询推进（活跃期 2s，静止 20s 后降为 4s），最多延迟一拍；累计静止 160s 自停后，需要一次翻页或重开目录才会继续 |

## 文档索引

| 文档 | 内容 |
| --- | --- |
| `doc/README.md` | 本文件：安装、开发、回归、出包 |
| `doc/性能优化总结.md` | 0.7.20~0.7.36 性能优化批次总结：开书首帧并行与云端闸门、漫画并发/布局缓存、封面目录指纹索引、章号解析与目录总数缓存、周统计 SQL 范围查询、首页单行字段 TextWidget 优化及实测数据 |
| `doc/漫画缓存改造方案.md` | 漫画 CBZ 缓存链路改造 + 小说/漫画缓存对照：0.7.8~0.7.12 已落地项（相邻窗口、容量口径、切话重排、跳章裁剪、多书全局保护、首页守卫、往前预取对齐）、当前更新/淘汰规则总表、目录章节四档样式与灰底判定变迁、**0.7.15 缓存融合（窗口/淘汰/节流三个纯函数与小说共用、额度语义定案、明确不合并的部分）**、**0.7.17 全盘扫描挪空闲期（`core/idle.lua`：`gcSoon` 与漫画跨书 `trimGlobal` 按「无输入 ≥2s 或等满上限」才跑，按当时阅读位置重算保护）**、**0.7.18 审查修复（延迟 trim 读点捕获、EOCD 仅认末尾合法记录、坏包关加载牌、removePack/trim 按真实删除计数）** 、**0.7.19 在读章上一章无条件预取与漫画对齐（小说不再因弹层让路到 60s，TC-187）** |
| `doc/开书进度与输入治理.md` | 0.7.13：开书目标章优先级（显式 ＞ 云端更靠后 ＞ 本地）、后端地址规范（`#/` 折成 `/`、127.0.0.0 拦截、粘贴整条链接）、点击穿透护栏、错误日志去重与网络失败不打栈；0.7.14：连接状态唯一写入口与关页主动刷新、加载牌文案随云端接管；0.7.16：常开卡顿看门狗（主线程 > 200ms 落一行、重绘/待机自动排除、3s 限流与 60s 总账、`XREAD_STALL_MS` 验收钩子）；0.7.17：静态审查 5 处修复（目录快照 `is_comic` 时序、快照 `nil` 不再回退重算、`trimBook` 返回口径、`limit=0` 语义、全角/中文话号）+ 空闲调度；0.7.18：0.6.290→0.7.17 审查修复（P1 `doc_switching` 6.5s 代次兜底 + 显式退出清零；P2 延迟 trim 读点/`_cache_idle` 归零/TapBox 同帧去重/`clean_url` 保留 query；P3 `Perf.phase` TTL、坏包关牌、EOCD、删除计数） |
| `doc/KOPlugin热更新发布说明.md` | 热更新机制、包格式、历史发布记录 |
| `doc/WSL1模拟测试指南.md` | 无 VT-x 机器的 WSL1 搭法、差异与常见坑 |
| `doc/WSL2模拟测试指南.md` | 模拟器环境、用例组织与常用命令 |
