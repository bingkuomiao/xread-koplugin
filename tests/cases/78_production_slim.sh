#!/bin/bash
# TC-78 生产包减重（0.6.211，0.6.231 重定基线）
# 验收：
#   1) 运行时包不含 dev/ 验收 flow；
#   2) 依赖 flow 的用例仍可从源码 dev/ 目录加载；
#   3) 生产 Lua 行数按棘轮口径卡：以 0.6.226 的 34,978 行为基线，每次成批新增
#      功能后按最新实测值重定上限并留约 80 行余量，同时在常量处写明本次增量
#      来源，绝不裸放宽阈值。当前上限 40,000（0.7.46 实测 39,993，硬目标 ≤40000）。
#      0.6.211 时定的「相对 0.6.210 净减 1400 行」是一次性减重目标，
#      0.6.227-231 修翻页/漫画预取/表单去重净增约 900 行后已失效。
CASE_ID="78_production_slim"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-78 生产包减重"

PKG_DIR="$PKG_DIR" PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import glob, os, sys, zipfile
from xread_baseline import BASELINE
pkg = os.environ["PKG_DIR"]
src = os.environ["PLUGIN_SRC"]
zips = sorted(glob.glob(os.path.join(pkg, "xread.koplugin_v*.zip")), key=os.path.getmtime)
if not zips:
    print("FAIL: 没有交付 zip")
    sys.exit(1)
p = zips[-1]
z = zipfile.ZipFile(p)
names = z.namelist()
dev = [n for n in names if n.startswith("xread.koplugin/dev/")]
if dev:
    print("FAIL: 生产包含 dev 资产: " + ", ".join(dev[:5]))
    sys.exit(1)
lua = [n for n in names if n.startswith("xread.koplugin/") and n.endswith(".lua")]
lines = sum(len(z.read(n).decode("utf-8", "replace").splitlines()) for n in lua)
BASE_226 = 34978   # 0.6.226 实测生产 Lua 行数
CEILING = BASELINE["prod_lines_ceiling"]   # 0.7.41：按用户要求压到 40000 以内，实测 39959（较 0.7.40 的 40172 净减 213 行）。收敛 core/subproc.lua 子进程临时文件/fork/轮询骨架（更新检查/安装、诊断导出、后端探活、异步 HTTP、简介补全、云进度）、Client:syncSettings 凭据同步与 writeAtomic，设置页复用 MenuBuilder.show_panel；0.7.42 再清理 4 条未使用 require，实测 39955；0.7.43 周统计单卡原位刷新与日期缓存净增 21 行，实测 39976（余量 24）；0.7.44 清理死字号角色 button.label + 后台补章延后到 after_open 与自动跳章时序修复，实测 39987（余量 13）；0.7.45 同步去重第二次 getBookshelf + 关书自动上报进度，删重复注释后实测 39984（余量 16）；0.7.46 首页更新/同步改子进程异步执行并压注释，实测 39999（余量 1）；0.7.48 弹窗按钮整段高亮/文字居中+诊断同值落盘优化并压注释，实测 39991（余量 9）；0.7.49 书架同步接口改造+弹窗第三段压低压实，删历史注释行后实测 39864（余量 136）；0.7.50 弹窗第三段精确 100px 与正文垂直居中，删无效 logger.debug，实测 39870（余量 130）
                  # 0.7.20：P2 首帧埋点等新增 + R3/R7/缓存行数修复（净 +19 行）后重定，原 39089（0.7.19 实测 39009）
                  # 80 行余量。净增 +308 逐项核对：menus/update.lua +149（childApplyUpdate 子进程
                  # 下载/解包/替换 + runUpdateInstallAsync 轮询进度与结果 JSON + 失败卡原文 +
                  # 无 fork 同步兜底）、session/open_book.lua +186（云同步改子进程拉书架 +
                  # 1.5s 上限异步等待/60s 缓存 + continueOpen 拆分 + 超时回退本地进度）、
                  # feature/feature_book_settings.lua −27（同步 fetchCloudChapterIndex 迁出）。
                  # 全是本轮要修的阻塞路径与必要注释，无等价代码重复。
                  # 0.7.19：无网测试 6 项修复（弹窗标题统一、检查更新异步+具体原因、
                  # 测试按钮中文原因、导出/上传子进程化、离线开目录、诊断日志入 xread-diag
                  # 并自动清理轮转），按 0.7.19 实测 38660 重定并留 80 行余量。
                  # 净增 +402 逐项核对：menus/test.lua +134（exportDiag 改子进程 + Poll 轮询 +
                  # finish 原地更新状态行 + 防重入）、menus/update.lua +102（runUpdateCheckAsync
                  # 子进程检查 + interactive 重写为 withBackend/ProgressToast 立即反馈 + 具体原因
                  # 格式化）、core/diag.lua +85（listDiagZips/cleanup 保留 3 份 + uploadTarget/
                  # net_reason 人话原因）、core/settings_log.lua +42（DIAG_DIR 迁移旧日志 +
                  # 启动 cleanup + 2MB 轮转 .1）、session/open_book.lua +23（探活失败但有目录
                  # 缓存时改开目录页 offline_catalog，与阅读器目录同款「返回」按钮）、
                  # core/paths.lua +12（diagDir/debugLogPath 收进叶子模块）、
                  # net/http_client.lua +4、main.lua +2、net/backend.lua +2（标题「服务异常」）、
                  # net/backend_probe.lua +2（写人话原因而非 E 号）、net/client.lua +1
                  # （网络错误兜底文案）、_meta.lua ±0（版本号）；host/catalog.lua −7
                  # （两套 CatalogView 构建合并成 openCatalogView，离线目录复用同一入口）。
                  # 全是这轮要修的行为与必要注释，无等价代码重复。
                  # 头注释里的上限以本常量为准。
                  # 0.7.18：0.6.290→0.7.17 审查修复（P1 换文档兜底 + P2/P3 细节），按 0.7.18 实测 38258 重定并留 80 行余量。
                  # 净增 +94 逐项核对：comic_cache +22（EOCD 末尾合法记录校验 + removePack 返回值 + 计数）、
                  # perf +15（Perf.phase TTL/current_at）、close +13（显式退出清 doc_switching 助手与两处调用）、
                  # idle +12（M.frame 输入帧号）、feature_open_html +11（doc_switching_gen + 6.5s 兜底）、
                  # comic_open +6（延迟 trim 捕获读点 + 坏包关加载牌）、catalog_view +5（签名变化归零 _cache_idle）、
                  # ui_primitives +5（同帧去重 + warn 留痕）、client +4（clean_url 分段只压 path）、shared +1
                  # （doc_switching_gen 登记）。全是这轮要修的行为与必要注释，无等价代码重复。
                  # 0.7.17：静态审查 5 处修复 + 全盘扫描挪空闲期，按 0.7.17 实测 38164 重定并留 80 行余量。
                  # 净增 +178 逐项核对：core/idle.lua +88（新模块：InputEvent 钩子 + due 纯判定 +
                  # around/max_wait 排队）、comic_open +41（单书裁剪与全局回收拆成两个函数 +
                  # schedule_global_trim + 注释）、chapter_no +27（全角转半角 + 中文话号分支 +
                  # 口径注释）、catalog_view +11（is_comic 前移 + 快照 nil 直取分支）、
                  # json_cache +8（limit=0 语义对齐注释与两行判定）、chapter_cache +3（gcSoon 改走
                  # Idle、删掉 Timer 依赖）。全是这轮要修的行为与必要注释，无等价代码重复。
                  # 0.7.16：常开卡顿看门狗，按 0.7.16 实测 37986 重定并留 54 行余量。
                  # 增量：core/perf.lua +144（stall_rule/stall_watch/统计口、两层分工注释、
                  # 自调度改走 core/timer）、main.lua +4（安装点与顺序说明）、
                  # feature/cache/comic_open.lua +10（trim_opts 抽出后净增，同时把 M.setup
                  # 从 700 行的 R7 线上拉回）。为了让「用户说卡了」在日志里留证据，这笔是
                  # 必须付的：XREAD_PERF 的采样只在调性能时开，线上等于没有。
                  # 0.7.15：缓存融合（json_cache 的 window/plan_evict/throttle 三个纯函数 +
                  # comic 回收节流/看门狗 + 小说 trimBook 改走共用计划）按 0.7.15 实测 37820
                  # 重定并留 80 行余量。净增 +154 逐项核对：json_cache +117（三个纯函数及其
                  # 口径注释，替代的是四处重复实现）、comic_open +51（节流状态机与 force 时机
                  # 注释、窗口转供）、chapter_cache +7（改走共用计划）、pack/close 各 +2
                  # （force 参数与说明）、comic_cache −25（trimBook/trimGlobal 两段各砍一半，
                  # 决策下沉）。0.7.14 注释里写的 37610 与 zip 实测 37666 有 56 行口径差，
                  # 本轮按 zip 重新复核基线，不再沿用旧数字。
                  # 0.7.14：0.7.13 开书进度优先级/地址归一化/穿透护栏/日志去重 + 0.7.14 连接状态
                  # 单一写入口与加载牌改名后，按 0.7.14 实测（37610）重定并留 80 行余量。
                  # 较 0.7.12（37344）净增 266 行，逐项核对：0.7.13 +171（client clean_url 收口、
                  # server split_address/校验、ui_primitives 跨控件去重、err 去重表、settings_log 双写
                  # 去重、open_book opts 显式目标章、diag 兜底地址）；0.7.14 +95（backend
                  # pushConnStatus 唯一写入口与三处调用、activity_status setConnecting、
                  # home_ticker 断线补探、comic_plate set_title、open_book 牌名随云同步）。
                  # 全是新增行为与必要注释，不是等价代码重复。0.7.13 出包后未同步重跑 78
                  # （37515 已越 37420），本轮一并补正。
                  # 历史：0.7.12 实测 37344→37420；0.7.7 实测 37074→37150；
                  # 0.6.288 36755→36800；0.6.289 36842→36900。
                  # 再涨就得先合并等价代码。
if lines > CEILING:
    print(f"FAIL: 生产 Lua 行数 {lines} 超棘轮上限 {CEILING}"
          f"（0.6.226 基线 {BASE_226}，已增 {lines - BASE_226:+d}）")
    sys.exit(1)
from xread_contract import resolve_rel
for key in ("main", "feature/feature_home", "core/err"):
    must = "xread.koplugin/" + resolve_rel(key)
    if must not in names:
        print("FAIL: 生产包缺 " + must)
        sys.exit(1)
for flow in ("autotest_flows.lua", "autotest_home_flow.lua"):
    pth = os.path.join(src, "dev", flow)
    if not os.path.isfile(pth):
        print("FAIL: 源码 dev 缺 " + flow)
        sys.exit(1)
print(f"zip={os.path.basename(p)} lua={len(lua)} lines={lines}"
      f" base226={BASE_226} delta={lines - BASE_226:+d} ceiling={CEILING}"
      f" headroom={CEILING - lines} dev_entries=0")
PY
[ "$?" -eq 0 ] || fail "生产包减重未达标"

case_finish
