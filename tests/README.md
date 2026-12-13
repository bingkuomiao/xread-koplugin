# 全量回归用例（tests/）

仓库自带的全量回归工程：**154 个 case**，其中 **152 个进全量**（`82_home_build_perf` / `85_shelf_build_perf` 是性能用例，需 `--perf` 单独跑）。

## 目录

```
tests/
├── run_all.sh          统一入口（--resume 续跑 / --only 指定 / --perf 性能 / --quick 语法+包一致性）
├── CASE_INDEX.md       用例索引、判定规则、坐标基准
├── cases/*.sh          154 个用例，编号即执行顺序
├── lib/                公共库与夹具生成器（common.sh、模拟源、基线截图数据等）
├── perf/               性能子集脚本
├── webdav_e2e.sh       真实 NAS 端到端热更新（手工用例，不混进全量）
└── reports/<时间戳>/   每次运行归档：SUMMARY.md + 逐用例日志 + 截图（不入库）
```

## 环境要求

- Linux / WSL + Xvfb（`1072x1448x24`），KOReader 部署在 `/opt/koreader`，Python 3。
- 后端：`http://127.0.0.1:7777`（Legado 兼容服务），或自建 reader3（真机 / 局域网场景）。
- 用例默认用仓库内的 `xread.koplugin/` 作为源码，可用环境变量覆盖：

```bash
export XREAD_PLUGIN_SRC=/path/to/xread.koplugin   # 指定其他工作副本
export XREAD_PKG_DIR=/path/to/release/<版本>/v1    # 用例 10_package_consistency 校验的包
```

## 常用命令

```bash
cd tests
bash run_all.sh --resume                        # 全量 152 例，逐用例落盘，重跑跳过已 PASS
bash run_all.sh --only 07_stats 114_ui_229_contracts
bash run_all.sh --perf                          # 82 / 85 性能用例
bash run_all.sh --quick                         # 只跑 09_syntax + 10_package_consistency
bash webdav_e2e.sh 0.5.9                        # 真实 NAS 端到端（参数=本地降级到的版本）
```

续跑状态写在 `tests/.resume/full.tsv`（`--only` 子集按脚本集合哈希另存）。被中断后直接再启动一次即可接着跑。

## 用例里的「生成器 + 断言」

- `29_updater_guard`：现场造三个更新包（正常 / 旧版本 / 路径穿越），验证 updater 只认合法包。
- `30_comic_open`：现场造 6 页 CBZ，验证漫画页映射。
- `32_repaint_modes`：`XREAD_REPAINT_MODE=full|ui|partial` 强制三档波形，各留一张基线截图。

这些生成器必须和断言一起保留，否则无法重建当时的包结构。

## 边界：设备端探针不在这里

`xread.koplugin/dev/` 里的 autotest 流（`context_ui_unit` / `mem_guard_unit` / `trace_unit` /
`updater_guard_unit` / `comic_layout_unit` 等）属于**运行时注入**：靠 `XREAD_AUTOTEST*` 环境变量触发，生产零副作用，也**不进发布包**。它们是 `tests/` 的下游，不要误移到测试工程里。
