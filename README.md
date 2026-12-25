# xread.koplugin

KOReader 阅读插件：把自建 xread / reader3 后端（飞牛 NAS 上的阅读服务）的书架、阅读、目录、缓存和阅读记录接进 KOReader，视觉层为自研的 MIUI 风格书架 / 首页 / 阅读工具栏。

当前版本：**v0.8.89**。

v0.8.89（2026-12-25）：三项真机 UI 反馈。① 正文设置页：`panels/book_settings_panel.lua` 的「简繁转换」分段控件补传 `invert=true`，选中项改为黑底白字（与页面类型分段一致）；「书籍类型」文案改为「页面类型」。② 插件管理：`menus/boot_manage.lua` 的「合盖休眠」「密码锁屏」改为右侧加粗 `开/关` 的无箭头开关样式，点击直接切换；合盖休眠本机不支持时仍显示「本机不支持」；「密码修改」保持带箭头；`menus/pinlock.lua` 的 `ui_state().lock_value` 统一为 `开/关`（无 PIN 显示 `关`）。③ 关于本机：`menus/update_about.lua` 的设备固件展示去掉半角/全角括号及其内容，纯数字版本号前补 `v`（如 `5.16.2.1.1 (~~otaVersion~~)` → `v5.16.2.1.1`），非版本占位（未知/其他设备）原样保留；展示行新增 `device_firmware` key，模拟器流程补 `about_device_firmware_show=` 日志。④ 验证：lint PASS；生产 Lua 166 文件 / 39997 行（`prod_lines_baseline=39997`，上限 40000）；新增 `TC-319` 并同步更新 `TC-317/318/237/235/256` 与 `tests/lib/pinlock_unit_test.lua`，定向 14 项 PASS（`319/318/317/237/235/256/306/312/290/10/78/14/41/102`，报告 `tests/reports/20261225-220619`；行数基线与发布一致性复核 12 项 PASS（`294/295/296/298/301/302/290/319/78/10/14/41`，报告 `tests/reports/20261225-221512`））；本轮未重新跑全量回归（最近完整口径仍为 v0.8.87 可续跑全量 315/315 PASS）。⑤ 发布：`release/0.8.89/v1/`（stamp `20261225-2206`，`REPRODUCIBLE`），tar 568116 B md5 `6403b150854702ca280a7fb1cb315ccc`、`.tar.gz.md5` md5 `cc906e3c1b8cdc2633606b1f3a041939`、zip 701476 B md5 `d394733daa99947dc677b6e879930b3b`、`.zip.md5` md5 `7e28a7ad93e9b15e315ac3a7d0bbcfe1`、`filelist.json` 292 B md5 `fb367505fdaaaf895d9f5639c64b6a1f`；已部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin`；NAS `plugin/` 与飞书 koplugin 五件已上传并回拉校验字节/MD5 一致（飞书 token：tar `KlDHbCRDTozHhpxYrZHcVg1V6Cc`、tar.md5 `ZJlKbT1vooCuoTx6PSrcdgAS6eh`、zip `MkGjbqpkGo0tVwxd8lpccs8u6wb`、zip.md5 `AgOtbibvuo5zpTxtRQmcjpOp6Hh`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）。

v0.8.88（2026-12-25）：性能优化批次（章节正文 HTML 转义热路径）。① `core/util.lua` `htmlEscape`：三次串联 `gsub("&"/"<"/">")` 改为单次 `gsub("[&<>]", HTML_ESCAPE)` 查表映射，输出逐字符等价；基准整段 ~9.6KB×2000 次 1031.2ms→609.4ms（约 1.69×）。② `core/local_util.lua` `textToHtmlParas`：把每行转义改为整段先 `htmlEscape(body)` 再按行 `trimUnicodeSpaces` + 包裹 `<p>`，转义函数调用由每行 1 次降为每段 1 次；基准 80 行×500 次 375.0ms→250.0ms（约 1.50×），`&<>` 边界与逐行转义结果完全一致。③ 后续候选：`visibleTextLen` 对 208KB HTML 单次约 33.5ms（`looksLikeComic` 首拉/书本探测调用），本轮未改动，留待下一批评估行数余量与等价性。④ 验证：lint PASS；生产 Lua 166 文件 / 39994 行（`prod_lines_baseline=39994`，上限 40000，`local_util_lines_max=551`）、依赖边 666 无环；定向 14 项 PASS（`09_syntax`、`260_0822_feedback`、`78_production_slim`、`155_285_contracts`、`297_0859_test_contract_decoupling`、`301_0863_arch_batch47`、`302_0864_compat_cleanup`、`10_package_consistency`、`117_novel_chapter_land`、`41_build_reproducible`、`133_cold_open_book`、`22_perf_bench`、`82_home_build_perf`、`85_shelf_build_perf`）；实测 `home_build` 中位 64.7ms、`shelf_build` 中位 53.4ms、冷启动开书中位 263ms；本轮未重新跑全量回归（最近完整口径仍为 v0.8.87 可续跑全量 315/315 PASS）。⑤ 发布：`release/0.8.88/v1/`（stamp `20261225-2110`，`REPRODUCIBLE`），tar 568060 B md5 `a9e3948cf08be270fd5a120eea8841e4`、`.tar.gz.md5` md5 `75eec7afd3e90d0865f3d6c7b6573998`、zip 701400 B md5 `53155e3e2cb9fc52d83becfc5a9096d0`、`.zip.md5` md5 `d6e0745bb75d6aa2fdf5d3456df6767b`、`filelist.json` 292 B md5 `f7e570d19ed3b8d1383489af8956ceb9`；已部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin`；NAS `plugin/` 与飞书 koplugin 五件已上传并回拉校验字节/MD5 一致（飞书 token：tar `RiTgbP2ZSosibIxPlqWcZ3KO6Fh`、tar.md5 `TaXebPe7noQMpyx29Wockxqr6u2`、zip `Hq2IberIpoX0YMxaQCQcpR3A6Zq`、zip.md5 `SVhtbU3exo20uVxbGbNcVvhk6jb`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）。

v0.8.87（2026-12-25）：性能优化与全量回归收口（含此前未单独发布的 v0.8.86 段落缩进自动纠正）。① 段落缩进（v0.8.86）：彻底移除正文设置页「段落缩进」开关（`feature/feature_book_settings.lua` 删除 `para_indent` 分支与 `p { text-indent: 0 !important; }` 覆盖，`panels/book_settings_panel.lua` 删除 `indent_row`），小说正文统一由 `chapterHtmlHead` 的 `p { text-indent: 2em }` 控制，`local_util.lua` 自动剔除源文本段首/段尾所有 ASCII 与 Unicode 空白（半角/全角空格、NBSP、U+2000–200A、U+202F、U+205F、制表符、BOM），无缩进自动补 2em、过多/过少缩进自动归一，避免 4em/6em 叠加；小说/漫画设置页统一为 `footer_row → type_row`（页尾页码 → 书籍类型）。② 性能优化（v0.8.87）：`core/local_util.lua` 的 `trimUnicodeSpaces` 改为 `WS_ASCII` + `ws_len_at`/`ws_len_end` 字节边界扫描并只做一次首尾切片，替换原每行最多 16 次 `gsub` + `repeat`；基准（80 行×200 次）混合缩进 468.8ms→15.6ms（约 30×），无缩进 234.4ms→15.6ms（约 15×），语义与旧实现逐字符一致。`core/zh_convert.lua` 的 UTF-8 逐字节循环改为 `(text:gsub("[\128-\255][\128-\191]*", map))`，中文为主文本 9.38→5.31ms/call（约 1.77×），输出逐例一致。③ 全量回归长稳修复：`core/poll.lua` 在轮询自然结束分支补 `entry.fn = nil`，`net/async_http.lua` 三处完成/取消分支同步清理 `entry.fn`，释放被持久 scope `_cleanups` 长时间持有的 `tick/step/req` 闭包，解决 TC-62/63 GC 后堆随轮次增长超阈值；修复后 TC-62 `lua_after_gc drift=+88KB`（修复前 +1585KB FAIL）、TC-63 10 轮 PASS，对应用例已转为 PASS。④ 验证：lint PASS；生产 Lua 166 文件 / 39994 行（`prod_lines_baseline=39994`，上限 40000，`local_util_lines_max=550`）、依赖边 666 无环；可续跑全量回归 315/315 PASS（续跑补跑 10/62/63 全部转 PASS，报告 `tests/reports/20261225-203156`）；⑤ 发布：`release/0.8.87/v1/`（stamp `20261225-2020`，`REPRODUCIBLE`），tar 568001 B md5 `47d688e64ae36f3e84d4c87b9f56fa83`、`.tar.gz.md5` md5 `74596678b3d2a96db1f005693ed43faf`、zip 701350 B md5 `4eb9d6b7271aaf652c1a830e52d7f74f`、`.zip.md5` md5 `5ad6d8a63a0620d2fda188c68ed83588`、`filelist.json` 292 B md5 `cfa9ddfd821b215b17213bd10c636296`；已部署 `/opt/koreader/lib/koreader/plugins/xread.koplugin`；NAS `plugin/` 与飞书 koplugin 五件已上传并回拉校验字节/MD5 一致（飞书 token：tar `Pkheby3kIoooqhxJKnhc63zG6Cb`、tar.md5 `Al8PbstzJoK08txkKbDcPQGS6Pg`、zip `SBT7bKk12odjNFx3i7Qc55g66Kb`、zip.md5 `IbNObguvWoXSRBxuqFwceOka6Kc`、filelist 固定覆盖 `MPcnbWiZ0oCgoUxioo8cY1FL6rz`）。

0.8.86 小说段落缩进全自动纠正并移除开关（2026-12-25）：① 需求：小说统一自动纠正段落缩进（无/过少/过多），不再提供关闭入口，彻底去掉正文设置页「段落缩进」开关。② 实现：`xread/feature/feature_book_settings.lua` 明确段落缩进固定由 HTML 头部 `p { text-indent: 2em }` 控制，删除 `para_indent` 读取与 0 覆盖 CSS；`xread/panels/book_settings_panel.lua` 删除 `indent_row`，小说与漫画页面管理均按 `card({ footer_row, type_row })`（页尾页码 → 书籍类型）；`xread/core/local_util.lua` 的 `trimUnicodeSpaces` 覆盖 ASCII/全角空格/NBSP/U+2000–200A/U+202F/U+205F/制表符/BOM，统一剔除源文本首尾空白后由 CSS 固定 2em，保证无缩进补足、过多或过少归一。③ 验证：同步更新 `TC-260/262/263/318` 契约与 `dev/autotest_flows.lua`（`book_settings_comic` 不再出现段落缩进行）；v0.8.86 构建产物随 v0.8.87 合并发布与归档，不单独对外发布。

v0.8.85（2026-12-25）：正文设置页「页面管理」改为：小说按「段落缩进 → 页尾页码 → 书籍类型」、漫画按「页尾页码 → 书籍类型」显示；原「打开方式」文案改为「书籍类型」，值改为「小说 / 漫画」两段选项，选中项黑底白字（`MenuBuilder.segmented` 新增 `invert` 样式，`panels/book_settings_panel.lua` 复用分段控件并保持面板不关闭），点击可逆调用 `bg_cache.setComicMode`；确认小说「段落缩进」开关有效（模拟器实测开/关会改变首行 2em 缩进，源码前导空白清理为自动纠偏但开关仍通过 `p { text-indent: 0 !important; }` 生效），故保留该开关且默认开启。更新 `TC-317/318`；生产 Lua 行数 39994→39998（上限 40000）。发布包 `release/0.8.85/v1/xread.koplugin_v0.8.85_20261225-1755.tar.gz`；按用户要求不执行全量回归，定向 16/16 PASS。

v0.8.84（2026-12-25）：正文设置页「打开方式」改为可逆切换：移除旧漫画专用「按小说打开 / 清除漫画标记」单向清除与「书籍类型」分组；`panels/book_settings_panel.lua` 在页面管理新增「打开方式」行（显示当前 `按漫画打开` / `按小说打开`，点击在两者间切换并提示重开生效）；漫画设置页去掉「段落缩进」，按「打开方式 → 页尾页码」显示；小说设置页保留「段落缩进」（默认开），按「段落缩进 → 打开方式 → 页尾页码」显示。`session/bg_cache.lua` 新增 `setComicMode(self, book, on)` 可逆写/删漫画标记、更新会话 `is_comic` 并清文本章节缓存，`clearComicMark` 复用该入口。新增 `TC-318` 静态与模拟器 `comic_mode_toggle` 流程，同步更新 `TC-317`；生产 Lua 行数 39999→39994（上限 40000）。发布包 `release/0.8.84/v1/xread.koplugin_v0.8.84_20261225-1726.tar.gz`。

v0.8.83（2026-12-25）：修复正文设置页在墨水屏上显示不全 / 出现右侧滚动条并截断底部「书籍类型」行：`panels/book_settings_panel.lua` 将设置行高由 `L.row_h` 紧凑为 `max(scale(40), L.row_h - scale(2))`、分组标题上下间距由 16/7 收紧为 10/4，并给 `MB.card_panel` 传 `no_scrollbar = true`；`panels/menu_builder.lua` 的 `card_panel` 在 `fullscreen or opts.no_scrollbar` 时使用无滚动条可滚动容器（小屏仍可滑动、不显示进度条），原生 `ScrollableContainer` 分支同步关闭纵向滚动条。新增 `dev/autotest_flows.lua` 的 `book_settings_comic` 流程与 `TC-317` 静态 + 模拟器守护（漫画最坏 5 分组场景下 `panel_h=1395 <= screen_h=1448`、`body_h=1327`、`scroll=false`、`vbar=false`，全部设置项完整显示）；lint PASS、14 项定向用例 PASS（按用户要求不执行全量回归）。发布包 `release/0.8.83/v1/xread.koplugin_v0.8.83_20261225-1642.tar.gz`。

v0.8.82（2026-12-25）：补入诊断日志版本/升级标记，区分热更新前后不同运行时版本：启动会话头写入 `version` + 固定 `runtime_version`；启动先轮转再写头，运行期轮转后补写 `log file start ... reason=rotate`；通过 `runtime_version.txt`（失败回退扫日志）识别版本切换并写 `runtime switched old -> new`；升级包落盘后写 `upgrade applied package=<new> runtime=<old> restart_required=true`；诊断包 `info.txt` 增加 `runtime_version=`，与磁盘 `version=` 分列。发布包 `release/0.8.82/v1/xread.koplugin_v0.8.82_20261225-1621.tar.gz`。

v0.8.81（2026-12-25）：正文设置页去掉底部提示文字并把「同步管理」移到「页面管理」之后；修复正文内点「系统管理」因 `FileManager:showFiles()` 退出阅读回到书架/文件管理器；处理手动测试诊断日志：release 包缺 `dev/autotest_boot` 的 `EX0005~EX0018` 误报改为静默 probe，并修复开书云端接管（本地 72 章 → 云端 90 章）旧 `open_gen` 迟到回调清理新代次 `doc_switching` 的竞态。发布包 `release/0.8.81/v1/xread.koplugin_v0.8.81_20261225-1437.tar.gz`。

## 仓库结构

```
xread-koplugin/
├── doc/                文档（全部在这里）
│   ├── README.md                 安装、开发、回归、出包（主文档）
│   ├── KOPlugin热更新发布说明.md 热更新机制、包格式、发布记录
│   ├── WSL1模拟测试指南.md       WSL1（无 VT-x）环境搭建与常见坑
│   └── WSL2模拟测试指南.md       WSL2 环境搭建与常用命令
├── tests/              全量回归（163 个 case，155 例进全量；run_all.sh --resume 可续跑）
└── xread.koplugin/     插件源码（229 文件 / 145 Lua）
```

## 常用入口

- 安装与使用 → [`doc/README.md`](doc/README.md)
- 出包（发布版 tar.gz + 测试版 zip）→ [`doc/README.md`](doc/README.md) 的「发布」一节
- WSL1 环境 → [`doc/WSL1模拟测试指南.md`](doc/WSL1模拟测试指南.md)
- 热更新机制 → [`doc/KOPlugin热更新发布说明.md`](doc/KOPlugin热更新发布说明.md)
- 性能优化总结 → [`doc/性能优化总结.md`](doc/性能优化总结.md)
- 跑回归 → `cd tests && bash run_all.sh --resume`
- 静态检查 → `bash xread.koplugin/tools/lint.sh`

## 0.7.0 结构约定

- `xread/` 下按层分目录，**只有 `menus.lua`（菜单层合装入口）留在根**；新增模块先进对应层目录，不再往根上放。
- 通用视觉基础与渲染层目录叫 `uikit/`（原 `xreadui/` 改名），`require("xread.uikit.xxx")`；业务面板与弹层组件层目录叫 `panels/`（原 `ui/` 改名），`require("xread.panels.xxx")`。
- `shared.lua` 只登记「决定阅读行为」的会话/UI 状态（59 个字段）；诊断追踪走 `core/trace.lua`。
- 漫画判定统一走 `LocalUtil.isComic(book)`（只回 true/false、异常留 E 号），不要直接调 `isComicBook`。
