# xread.koplugin

KOReader 阅读插件：把自建 xread / reader3 后端（飞牛 NAS 上的阅读服务）的书架、阅读、目录、缓存和阅读记录接进 KOReader，视觉层移植自 miuread（MIUI 风格书架 / 首页 / 阅读工具栏）。

当前版本：**v0.6.292**。

## 仓库结构

```
xread-koplugin/
├── doc/                文档（全部在这里）
│   ├── README.md                 安装、开发、回归、出包（主文档）
│   ├── KOPlugin热更新发布说明.md 热更新机制、包格式、发布记录
│   ├── WSL1模拟测试指南.md       WSL1（无 VT-x）环境搭建与常见坑
│   └── WSL2模拟测试指南.md       WSL2 环境搭建与常用命令
├── tests/              全量回归（154 个 case，152 例进全量；run_all.sh --resume 可续跑）
└── xread.koplugin/     插件源码（225 文件 / 141 Lua）
```

## 常用入口

- 安装与使用 → [`doc/README.md`](doc/README.md)
- 出包（发布版 tar.gz + 测试版 zip）→ [`doc/README.md`](doc/README.md) 的「发布」一节
- WSL1 环境 → [`doc/WSL1模拟测试指南.md`](doc/WSL1模拟测试指南.md)
- 热更新机制 → [`doc/KOPlugin热更新发布说明.md`](doc/KOPlugin热更新发布说明.md)
- 跑回归 → `cd tests && bash run_all.sh --resume`
- 静态检查 → `bash xread.koplugin/tools/lint.sh`
