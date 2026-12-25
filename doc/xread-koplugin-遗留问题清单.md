# xread-koplugin 遗留问题清单与治理优先级

统计口径：生产 Lua 文件（排除 dev/，含 main.lua 与 _meta.lua）；服务数按 SHARED.services 命名空间计，行数按生产 Lua 总行数计。数据为 **v0.8.79（2026-12-25）** 实测口径：`prod_files=166`、`prod_lines_baseline=39995`（hard ceiling 40000）、`dep_edges_max=666`、`services_min=35`、`xread_methods_max=7`、`shared_refs_max` 四项均为 0、`test_path_literals_max=0`。

## 已关闭（v0.8.78～v0.8.79）

| 原问题 | 状态 | 落地证据 |
|-|-|-|
| SHARED 顶层隐式共享状态过重（69 字段 / 746 处直接引用，context.lua 别名绕过） | 已关闭 | `core/shared.lua` 私有 `STATE` + 仅 `get/set` 门面；`session` 按 epoch 整体替换；`tasks` 写入声明 owner；`runtime/session/tasks/hooks` 直接字段读写抛错；生产与 dev 直接引用迁为显式方法；`core/context.lua` 的 `ui_source`/`ui_at` 别名写入移除；`shared_refs_max` 全 0；新增 `TC-311` 所有权契约 |
| 生命周期隐式 scope 选择 | 已关闭 | `Subproc` / `Timer` / `Poll` / 弹层任务全部显式传 scope，`explicit_scope_calls=237`；`quick/turn.lua` 定时器显式 `Timer.book_scope()`；`dialog_transition` 经 `Err.app_scope()` 移除到 `core.timer` 依赖边；`TC-310` 守护 |
| 视图级 `_miu_closed` / `_closed` 无边界 | 已关闭 | 建立 `TC-310` 白名单契约：`local_closed_guards=81`、分布在 26 个文件，仅保留窗口身份判断与关闭幂等职责，不作为异步生命周期拦截 |
| 测试契约残余耦合（1059 处路径字面量、TC-302 chr 拼接绕过、services_min 偏松） | 已关闭 | `test_path_literals_max=0`；`TC-302` 删除 `chr(34)+chr(...)` 拼接绕过；`TC-297` 加强对字符串拼接 / 动态取键的守护；`services_min=35` 与实际服务数一致 |
| 继续拆剩余头部热点文件 | 本轮不做 | 按用户决定单独立项，不纳入本轮整改 |

## 仍开放

### 1. 生产代码行数几乎没有余量（每批发布硬门槛）

当前 `39995 / 40000` 行，只剩 **5 行** 余量。任何新功能、兼容层或测试辅助代码，只要不能先净删等量旧代码或注释，就会撞上 40000 行上限。

### 2. 验证债务尚未关闭（发布风险，不是架构缺陷）

最后一次完整全量回归是 **v0.8.62 的 294/294 PASS**。v0.8.63～v0.8.79 按用户要求只做静态契约、定向用例与发布检查，未跑全量回归。v0.8.79 已通过：lint；非模拟器静态/契约批 120/120 PASS（`tests/reports/20261225-122119`）；定向运行用例 6/6 PASS（`tests/reports/20261225-122844`）；发布后定向检查 10/10 PASS（`tests/reports/20261225-124900`）。以下路径仍待下一次全量回归覆盖：`core/err` 错误文案加载路径、`reader_toolbar` / `boot_manage` 亮度控件接线，以及本批 SHARED 所有权和显式 scope 改动的全链路运行验证。

## 下一步顺序

1. **行数上限**：继续作为每个批次的硬门槛，每批生产行数 ≤ 40000，新增代码先净删等量旧代码。
2. **关闭验证债务**：下一次功能发布前补一轮完整回归（`tests/run_all.sh --resume`，逐用例落盘、跳过已 PASS、可续跑）。
3. 架构整改任务 1～3 已关闭，无待办项；如新改动触碰 `TC-310` / `TC-311` / `TC-297` 守护边界，先按契约修复再发布。
