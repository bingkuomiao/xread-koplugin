# xread.koplugin

KOReader 阅读插件：把自建 xread / reader3 后端（飞牛 NAS 上的阅读服务）的书架、阅读、目录、缓存和阅读记录接进 KOReader，视觉层为自研的 MIUI 风格书架 / 首页 / 阅读工具栏。

当前版本：**v0.8.85**。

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
