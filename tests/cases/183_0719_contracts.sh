#!/bin/bash
# TC-183 0.7.19 无网测试 6 项修复契约
# 1) 后端不可达/服务异常弹窗标题统一「服务异常」；
# 2) 检查更新走 withBackend 探活 + 子进程异步 + 具体原因（不抛 E 号）；
# 3) 探活子进程写人话原因（第三返回值），测试按钮不再只剩 EX 码；
# 4) 诊断导出/上传子进程化（UI 线程不阻塞）；
# 5) 离线点书有目录缓存时开目录页（offline_catalog）；
# 6) 诊断日志/诊断包统一进 <data>/xread-diag，启动清理只留 3 份 + 2MB 轮转。
CASE_ID="183_0719_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-183 0.7.19 无网修复契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel):
    return (root / rel).read_text(encoding="utf-8")

def need(text, needle, msg):
    assert needle in text, msg

meta = read("_meta.lua")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 7, 19), f"版本号低于 0.7.19：{ver}"

# ---- 1 标题统一「服务异常」 ----
be = read("xread/net/backend.lua")
need(be, 'title = opts.title or _("服务异常")', "showBackendIssue 默认标题不是「服务异常」")
need(be, 'showBackendIssue{ title = _("服务异常")', "notifyBackendDown 标题不是「服务异常」")
assert '_("无法连接后端")' not in be, "backend.lua 仍残留「无法连接后端」标题"
assert '_("连不上服务器")' not in be, "backend.lua 仍残留「连不上服务器」标题"

# ---- 2 检查更新异步 + 具体原因 ----
up = read("xread/menus/update.lua")
need(up, "local function runUpdateCheckAsync(plugin, on_done, timeout_s)", "缺少异步检查更新函数")
need(up, "ProgressToast.show(_(\"正在检查更新…\")", "检查更新没有即时进度提示")
assert "function XRead:checkForUpdateInteractive()" in up, "缺少交互检查更新入口"
i = up.index("function XRead:checkForUpdateInteractive()")
body = up[i:i + 6000]
need(body, "self:withBackend(", "检查更新未走后端探活守卫")
need(body, "runUpdateCheckAsync(self, on_result, 25)", "检查更新未用子进程/超时包装")
need(body, "ProgressToast.close()", "检查更新结束未关进度卡")
need(up, "error(tostring(rinfo or rmanifest), 0)", "checkUpdateBest 失败仍只抛 E 号")
need(up, "writeResult({ ok = false, err = tostring(res_err or res) })", "子进程失败未写人话原因")

# ---- 3 子进程写原文，不再把 E 号当原因 ----
bp = read("xread/net/backend_probe.lua")
need(bp, "local ok, err, err_text = Safe.safe(", "childProbe 未取 Safe.safe 第三返回值")
need(bp, 'result = "ERR " .. tostring(err_text or err)', "childProbe 未写人话原因")
mn = read("main.lua")
need(mn, "local ok, res, res_text = guard(", "testConnection 未取健康检查原文原因")
need(mn, "tostring(res_text or res)", "testConnection 失败未用原文原因")
cl = read("xread/net/client.lua")
need(cl, "无返回（超时或连接被拒）", "client httpGet 网络错误仍可能打出 nil")
hc = read("xread/net/http_client.lua")
need(hc, "网络错误（无返回）", "http_client 缺错误兜底文案")

# ---- 4 诊断导出/上传子进程化 ----
tst = read("xread/menus/test.lua")
need(tst, "diag_btn._busy", "exportDiag 缺防重入")
need(tst, "ffiutil.runInSubProcess", "exportDiag 未子进程化")
need(tst, "Poll.every(0.15", "exportDiag 未轮询子进程结果")
assert "_test_manage_ui" in tst, "测试管理面板缺失"

# ---- 5 离线开目录 ----
ob = read("xread/session/open_book.lua")
need(ob, "offline_catalog", "openBook 离线目录兜底日志缺失")
need(ob, 'not tostring(reason):match("^E[A-Z]%d%d%d%d$")', "离线兜底未排除 E 码原因")
need(ob, 'self:showCatalog(book, chapters, start - 1, 1, nil, nil, {', "离线兜底未打开目录页")
need(ob, 'back_label = _("返回")', "离线目录未与阅读器内目录同款（缺「返回」按钮）")
cat = read("xread/host/catalog.lua")
assert cat.count("CatalogView:new{") == 1, "目录页存在多套 CatalogView 构建（应统一走 openCatalogView）"
need(cat, "local function openCatalogView(self, book, chapters, cfg)", "缺少统一目录构建入口")
need(cat, "cover_path = self.cover_cache:bestPathFor(book, layout.cover_w, layout.cover_h)", "目录未复用已缓存封面")

# ---- 6 诊断目录收拢 + 清理 + 轮转 ----
pth = read("xread/core/paths.lua")
need(pth, '"/xread-diag"', "diagDir 未指向 xread-diag")
need(pth, "function M.diagDir()", "缺少 Paths.diagDir")
dg = read("xread/core/diag.lua")
need(dg, "KEEP_ZIPS = 3", "诊断包保留数不是 3")
need(dg, "function Diag.cleanup(", "缺少 Diag.cleanup")
need(dg, "function Diag.uploadTarget(", "缺少 uploadTarget")
need(dg, "net_reason", "缺少 upload 人话原因")
sl = read("xread/core/settings_log.lua")
need(sl, "Paths.diagDir()", "日志未放进 diagDir")
need(sl, "D.cleanup()", "启动未清理历史诊断包")
need(sl, "rotate_log_if_needed", "日志缺轮转")
need(sl, "LOG_MAX_BYTES", "日志缺大小上限常量")
print("OK 183 contracts")
PY
RC=$?
if [ "$RC" != "0" ]; then fail "0.7.19 契约断言失败"; fi

case_finish
