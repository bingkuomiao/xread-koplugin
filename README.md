# xread.koplugin

KOReader 阅读插件：把自建 xread / reader3 后端（飞牛 NAS 上的阅读服务）的书架、阅读、目录、缓存和阅读记录接进 KOReader，视觉层为自研的 MIUI 风格书架 / 首页 / 阅读工具栏。

当前版本：**v0.8.79**。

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
