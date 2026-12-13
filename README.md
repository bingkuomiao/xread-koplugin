# xread.koplugin

KOReader 阅读插件：把自建 xread / reader3 后端（飞牛 NAS 上的阅读服务）的书架、阅读、目录、缓存和阅读记录接进 KOReader，视觉层移植自 miuread（MIUI 风格书架 / 首页 / 阅读工具栏）。

当前版本：**v0.6.291**，225 个文件（其中 Lua 141 个）。

热更新为**纯列目录模式**：插件列服务端 `plugin/` 目录，按包名里的语义版本挑最新规范包（tar.gz / zip / tgz 均可）安装，放包即发布，不需要清单文件；也支持把规范命名（`xread.koplugin_v<版本>_<时间戳>.<扩展名>`）的包放进插件目录，用「更多 → 关于本机 → 检查更新」离线安装（先查服务端，服务端不可用或无更高版本才装本地包）。

## 目录结构

```
xread.koplugin/
  main.lua             入口装配（463 行）：只挂菜单、生命周期与转发
  _meta.lua            版本号唯一来源
  xread/
    core/              零件层：plugin_host（装配面）、poll、timer、plog、paths、json
    net/               api.lua（reader3 请求封装）
    data/              json_cache.lua（缓存基类）
    host/              shelf_ui.lua / catalog.lua（书架与目录宿主）
    home/              首页：layout / cards / 视图
    session/           开书链路：open_book / open_chapter / prefetch / bg_cache
    quick/             阅读期快捷操作：翻页、页脚、漫画、本地书、阅读记录入口
    menus/             菜单与面板装配：more / account / server / settings / cache / update
    ui/                面板基础件：layout、info_panel、form_panel、menu_builder、overlay
    miui/              miuread 视觉层：tokens、图标、组件、书架/首页/工具栏视图
    err.lua            safe/guard：可回查错误号的调用包装
  （client / chapter_cache / comic_cache / reading_stats / 书架与目录视图等主体模块在 xread/ 根）
  dev/                 autotest 注入（boot / flows / home_flow），生产零副作用
  resources/           图标资源（80 个文件）
  tools/               build_release.py、lint.sh（lint_xread.py + 基线）
```

分层约束：跨层依赖环为 0；装配动作统一收在 `core/plugin_host.lua`，`main.lua` 不再承载业务装配。

## 安装

1. 把 `xread.koplugin/` 整个目录复制到 KOReader 的 `plugins/` 下。
2. 重启 KOReader，首次配置：从 KOReader 文件管理器打开 `xread_books/` 下任意一本书，轻点屏幕中间呼出快捷面板 →「更多」→「账号管理 / 地址管理」填后端地址、账号、密码。
3. 之后从「我的书架」选书阅读即可。

## 本地开发 / 回归测试

环境：WSL Ubuntu + KOReader 模拟器（详见 `WSL2模拟测试指南.md`）。

> 仓库里的 `tests/` 是 2026-11 的早期快照（48 例、无续跑）。当前完整回归工程是 **152 例 + 可续跑**，位于开发机的 `/root/work/rev2/tests`；下面的 `TESTS` 指该目录（在该目录内可直接写 `bash run_all.sh ...`）。

```bash
# 全量回归：152 例；逐用例把结果落盘，重跑自动跳过已 PASS
bash "$TESTS/run_all.sh" --resume

# 指定用例（用 tests/cases/ 下的文件名，不带 .sh）
bash "$TESTS/run_all.sh" --only 07_stats 114_ui_229_contracts

# 性能用例（82 / 85，默认不混进全量）
bash "$TESTS/run_all.sh" --perf

# 静态检查（额度基线在 tools/lint_baseline.json，只允许不高于基线）
bash tools/lint.sh
```

可续跑机制：状态写在 `$TESTS/.resume/full.tsv`（`--only` 子集按脚本集合哈希另存）。被中断（例如切换执行环境带走 WSL 进程）后直接再启动一次即可接着跑，不会从头重来。

## 发布

```bash
# 1) 升版本：改 xread.koplugin/_meta.lua 的 version
# 2) 可复现构建：同一 --stamp 多次构建 md5 一致
python3 tools/build_release.py --out release/<ver>/v1 --stamp 20261213-1511
python3 tools/build_release.py --out release/<ver>/v1 --stamp 20261213-1511 --verify
# 3) 上传 tar.gz / zip / md5 到 NAS plugin 目录，并覆盖 filelist.json
```

发布约定：`tar.gz` 为发布版、`zip` 为测试版；包内版本与文件名版本必须一致（用例 `10_package_consistency` 会校验）。

## 文档索引

| 文档 | 内容 |
| --- | --- |
| `KOPlugin热更新发布说明.md` | 热更新机制、包格式、历史发布记录 |
| `WSL2模拟测试指南.md` | 模拟器环境、用例组织与常用命令 |
| `HANDOFF.md` | 2026-11-21 的项目交接快照（v0.5.0 时代，仅作历史参考） |
| `交接说明-0.6.142.md` 等带版本号文档 | 各批次整改与测试规范的当时记录 |
