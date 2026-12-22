# xread.koplugin

KOReader 阅读插件：把自建 xread / reader3 后端（飞牛 NAS 上的阅读服务）的书架、阅读、目录、缓存和阅读记录接进 KOReader，视觉层为自研的 MIUI 风格书架 / 首页 / 阅读工具栏。

当前版本：**v0.8.20**，241 个文件（其中 Lua 154 个；`xread/` 下 152 个，另加 `main.lua` 与 `_meta.lua`）。

热更新为**纯列目录模式**：插件列服务端 `plugin/` 目录，按包名里的语义版本挑最新规范包（tar.gz / zip / tgz 均可）安装，放包即发布，不需要清单文件；也支持把规范命名（`xread.koplugin_v<版本>_<时间戳>.<扩展名>`）的包放进插件目录，用「更多 → 关于本机 → 检查更新」离线安装（先查服务端，服务端不可用或无更高版本才装本地包）。

## 目录结构

```
xread-koplugin/
  README.md            入口（本文件在 doc/README.md）
  doc/                 文档目录：README / 热更新说明 / WSL1·WSL2 测试指南 / 开书进度与输入治理 / 漫画缓存改造方案 / 开书与开漫画性能分析 / 性能优化总结
  tests/               全量回归：cases + lib + perf（reports 不入库）
  xread.koplugin/      插件源码
    main.lua             入口装配（463 行）：只挂菜单、生命周期与转发
    _meta.lua            版本号唯一来源
    xread/
      core/              零件层：plugin_host（装配面）、poll / timer / plog / paths / json、
                         err / util / zh_convert，以及 shared（状态契约）与 trace（诊断追踪）
      net/               网络层：client（reader3 请求）、api、backend、backend_probe、async_http、http_client
      cache/             缓存层：chapter_cache、chapter_state、comic_cache、cover_cache、cover_pipeline、meta_cache
      data/              数据层：json_cache.lua（缓存基类）、book_filter.lua（书籍类型过滤纯函数）、
                         comic_read_index.lua（漫画本地话号数据）
      host/              shelf_ui.lua / catalog.lua（书架与目录宿主）
      book/              书与视图：bookshelf_view、catalog_view、book_export、
                         book_intro、reading_stats
      home/              首页：layout / cards / home_screen / home_date / home_ticker
      reader/            阅读器侧：reader_footer / reader_night / reader_toolbar_ui /
                         quick_panel（正文中部快捷面板） / comic_layout / comic_plate
      session/           开书链路：open_book / open_chapter / prefetch / bg_cache
      feature/           功能适配层：feature_*（9 个，各自 expose setup）；
                         feature/cache/ 是书本缓存链路的四个装配块（remove / download /
                         cache_ops / comic_open）+ 共用的 pack（漫画三件套）与 guard
      quick/             阅读期快捷操作：翻页、页脚、漫画、本地书、阅读记录入口
      menus/             菜单与面板装配：more / account / server / settings / cache / update
      panels/            业务面板与弹层组件层：layout、info_panel、form_panel、menu_builder、overlay、
                         dialog_card、message_box、more_panel、progress_toast、setting_rows、book_settings_panel 等
      uikit/             通用视觉基础与渲染层：tokens、图标、组件原语、repaint、阅读器/首页视图、
                         engine_progress（开书进度条重定位）
      menus.lua          菜单层合装入口（xread/ 根下唯一的散文件）
    dev/                 autotest 注入（boot / flows / home_flow）；只留在仓库，不进发布包
    resources/           图标资源（80 个文件）
    tools/               release.sh（一次出两包）、build_release.py、lint.sh
```

分层约束：跨层依赖环为 0；装配动作统一收在 `core/plugin_host.lua`，`main.lua` 不再承载业务装配。
0.8.20 第十一批架构收敛：menus→net、quick→home、book→panels、core→data 清零，全仓内部依赖边降至 680；`core` 仅允许依赖自身，`net`/`reader`/`book`/`quick`/`menus` 按实际依赖收紧矩阵。

## 安装

1. 把 `xread.koplugin/` 整个目录复制到 KOReader 的 `plugins/` 下。
2. 重启 KOReader，首次配置：从 KOReader 文件管理器打开 `xread_books/` 下任意一本书，轻点屏幕中间呼出快捷面板 →「更多」→「账号管理 / 地址管理」填后端地址、账号、密码。
3. 之后从「我的书架」选书阅读即可。

## 本地开发 / 回归测试

环境：WSL Ubuntu + KOReader 模拟器。WSL1（无 VT-x）见 `doc/WSL1模拟测试指南.md`，WSL2 见 `doc/WSL2模拟测试指南.md`。

仓库自带全量回归：`tests/` 下 **166 个 case**，其中 164 个进全量（82 / 85 是性能用例，需 `--perf` 单独跑）。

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
