#!/bin/bash
# TC-183 0.7.19 无网测试 6 项修复契约
# 1) 后端不可达/服务异常弹窗标题统一「服务异常」；
# 2) 检查更新走 withBackend 探活 + 子进程异步 + 具体原因（不抛 E 号）；
# 3) 探活子进程写人话原因（第三返回值），测试按钮不再只剩 EX 码；
# 4) 诊断导出/上传子进程化（UI 线程不阻塞）；
# 5) 离线点书有目录缓存时开目录页（offline_catalog）；
# 6) 诊断日志/诊断包统一进运行产物根下 diag 子目录（0.7.19 <data>/xread-diag → 0.7.62 <data>/xread/diag），启动清理只留 3 份 + 2MB 轮转。
CASE_ID="183_0719_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-183 0.7.19 无网修复契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

def need(text, needle, msg):
    assert needle in text, msg

meta = read("_meta")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 7, 19), f"版本号低于 0.7.19：{ver}"

# ---- 1 标题统一「服务异常」 ----
be = read("net/backend")
need(be, 'title = opts.title or _("服务异常")', "showBackendIssue 默认标题不是「服务异常」")
need(be, 'api.showBackendIssue(self, { title = _("服务异常")', "notifyBackendDown 标题不是「服务异常」")
assert '_("无法连接后端")' not in be, "backend.lua 仍残留「无法连接后端」标题"
assert '_("连不上服务器")' not in be, "backend.lua 仍残留「连不上服务器」标题"

# ---- 2 检查更新异步 + 具体原因 ----
up = read("menus/update")
jobs = read("menus/update_jobs")
need(jobs, "function api.runUpdateCheckAsync(plugin, on_done, timeout_s, Shared, checkBest, scope)", "缺少异步检查更新函数")
need(up, 'msg = _("正在检查更新…")', "检查更新没有即时进度提示")
assert "function api.checkForUpdateInteractive(self)" in up, "缺少交互检查更新入口"
i = up.index("function api.checkForUpdateInteractive(self)")
j = up.find("\n    function api.", i + 1)
body = up[i:j if j > 0 else len(up)]
need(body, "SHARED.services.backend.withBackend(self, ", "检查更新未走后端探活守卫")
need(body, "local app_scope = Timer.app_scope()", "检查更新未捕获显式 app scope")
need(body, "UpdateJobs.runUpdateCheckAsync(self, on_result, 25, SHARED, checkUpdateBest, app_scope)", "检查更新未用子进程/超时包装")
need(body, "box:setContent{", "检查更新结果卡未原地刷新")
need(body, "SHARED.services.update.confirmUpdate(self, reuse_box)", "升级确认未复用检查更新卡片")
# 0.7.67：检查中卡片即为三段式（带「取消」按钮），取消后晚到结果/失败不再另弹新窗
need(body, 'text = _("取消")', "检查中弹窗缺三段式「取消」按钮")
need(body, "if cancelled then return", "取消后晚到结果未静默丢弃")
need(body, 'note = _("正在连接更新服务，请稍候。")', "检查中弹窗缺少与结果卡同构的说明行")
need(up + read("menus/update_about"), "error(tostring(rinfo or rmanifest), 0)", "checkUpdateBest 失败仍只抛 E 号")
need(jobs, "writeResult({ ok = false, err = tostring(res_err or res) })", "子进程失败未写人话原因")

# ---- 3 子进程写原文，不再把 E 号当原因 ----
bp = read("net/backend_probe")
need(bp, "local ok, err, err_text = Safe.safe(", "childProbe 未取 Safe.safe 第三返回值")
need(bp, 'result = "ERR " .. tostring(err_text or err)', "childProbe 未写人话原因")
be = read("net/backend")
need(be, 'api.clientTask(self, "backend.health", function(c)', "testConnection 健康检查未走子进程")
need(be, "tostring(res_text or res or \"\")", "testConnection 失败未用原文原因")
cl = read("net/client")
need(cl, "无返回（超时或连接被拒）", "client httpGet 网络错误仍可能打出 nil")
hc = read("net/http_client")
need(hc, "网络错误（无返回）", "http_client 缺错误兜底文案")

# ---- 4 诊断导出/上传子进程化 ----
tst = read("menus/test")
need(tst, "diag_btn._busy", "exportDiag 缺防重入")
need(tst, "Subproc.start{", "exportDiag 未子进程化")
need(tst, "Subproc.watch(pid, {", "exportDiag 未轮询子进程结果")
assert "_test_manage_ui" in tst, "测试管理面板缺失"

# ---- 5 离线开目录 ----
ob = read("session/open_book")
need(ob, "offline_catalog", "openBook 离线目录兜底日志缺失")
need(ob, 'not tostring(reason):match("^E[A-Z]%d%d%d%d$")', "离线兜底未排除 E 码原因")
need(ob, 'SHARED.services.catalog.showCatalog(self, book, chapters, start - 1, 1, nil, nil, {', "离线兜底未打开目录页")
need(ob, 'back_label = _("返回")', "离线目录未与阅读器内目录同款（缺「返回」按钮）")
cat = read("host/catalog")
assert cat.count("CatalogView:new{") == 1, "目录页存在多套 CatalogView 构建（应统一走 openCatalogView）"
need(cat, "local function openCatalogView(self, book, chapters, cfg)", "缺少统一目录构建入口")
need(cat, "cover_path = self.cover_cache:bestPathFor(book, layout.cover_w, layout.cover_h)", "目录未复用已缓存封面")

# ---- 6 诊断目录收拢 + 清理 + 轮转 ----
pth = read("core/paths")
need(pth, 'M.root() .. "/diag"', "diagDir 未指向 xread/diag（0.7.62 运行产物统一根下）")
need(pth, "function M.diagDir()", "缺少 Paths.diagDir")
dg = read("core/diag")
need(dg, "KEEP_ZIPS = 3", "诊断包保留数不是 3")
need(dg, "function Diag.cleanup(", "缺少 Diag.cleanup")
need(dg, "function Diag.uploadTarget(", "缺少 uploadTarget")
need(dg, "net_reason", "缺少 upload 人话原因")
sl = read("core/settings_log")
need(sl, "Paths.diagDir()", "日志未放进 diagDir")
need(sl, "D.cleanup()", "启动未清理历史诊断包")
need(sl, "rotate_log_if_needed", "日志缺轮转")
need(sl, "LOG_MAX_BYTES", "日志缺大小上限常量")

# ---- 7 同类复查（0.7.19 第二轮）：错误原文不再被 E 号顶掉 + 无网入口不再裸同步 ----
assert "readable_error_parts(err)" not in be, "backend.lua 仍有把 E 号当文案的 readable_error_parts(err)"
need(be, "readable_error_parts(tostring(err_text or err_id))", "ensureLogin/doLogin 未取原文原因")
need(be, "local ok_fn, err_id, err_text = Safe.safe(fn)", "withBackend 任务失败未取原文")
need(be, "Safe.safe(opts.on_fail, err_id)", "withBackend on_fail 传参契约被改（需保持 E 号）")
ah = read("net/async_http")
need(ah, "local ok, err_id, err_text = Safe.safe(", "async_http childFetch 未取第三返回值")
need(ah, 'tostring(err_text or err_id):gsub', "async_http 仍把 E 号写进结果文件")
need(ah, "local ok_req, code, _, req_err = Net.request(", "async_http childFetch 未取 Net.request 第4返回值（失败原因）")
need(ah, 'tostring(req_err or "网络错误")', "async_http 网络失败原因未写回结果文件")
pf = read("session/prefetch")
need(pf, "local ok, err_id, err_text = guard(", "openChapterPrefetched 失败未取原文")
su = read("host/shelf_ui")
need(su, "local ok, err_id, err_text = guard(function() SHARED.services.home.showHome(", "返回首页失败未取原文")
need(up + read("menus/update_about"), "Backend.ensureLoginAsync(self, function(ok_login, login_err)", "关于页补登录未改异步")
need(read("menus/update_about"), "finishFetch(nil, nil, nil, tostring(login_err or \"登录失败\"))", "关于页异步登录失败未回写失败原因")
need(cl, "local ok, res, res_text = Safe.safe(", "getServerVersion 失败未取原文")
pk = read("feature/cache/pack")
need(pk, "local ok_loop, loop_err_id, loop_err_text = guard(", "漫画打包失败未取原文")
need(pk, "return 0, 0, tostring(loop_err_text or loop_err_id)", "漫画打包失败仍返回 E 号")
bv = read("book/bookshelf_view")
need(bv, "local ok, books, books_err", "书架加载失败未取原文")
assert "note = tostring(books)" not in bv, "书架失败卡 note 仍可能显示 E 号"
cc = read("cache/cover_cache")
need(cc, "local ok, result, result_text = Safe.safe(", "封面解码失败未取原文")
sv = read("menus/server")
i = sv.index("function api.showShelfManage(self)")
body = sv[i:i + 1400]
need(body, "SHARED.services.backend.withBackend(self, ", "书架管理未探活直接同步请求")
need(body, "readable_error(tostring(books_err or books or \"\"))", "书架管理失败未给具体原因")
i = sv.index("local function doMoveGroup()")
body = sv[i:i + 1800]
need(body, "SHARED.services.backend.withBackend(self, ", "移动分组未探活")
co = read("feature/cache/cache_ops")
i = co.index("function api.chooseBookToCache(self)")
body = co[i:i + 2200]
need(body, "Backend.withBackend(self, ", "选择缓存书籍未探活")
need(body, "Backend.ensureLoginAsync(self, function(ok_login)", "选择缓存书籍未异步登录")
need(body, "fetchShelfAsync(self, auth_epoch, function(ok, books)", "选择缓存书籍未异步取书架")
assert "self.client:getBookshelf()" not in body, "选择缓存书籍残留主线程同步 getBookshelf"
need(co, "guard(function() return c:getBookshelf() end)", "选择缓存书籍子进程未加异常守卫")

# ---- 8 更新安装与开书云同步异步化（0.7.19 第三轮） ----
need(jobs, "function api.childApplyUpdate(plugin, manifest, progress_path, result_path, Shared)",
     "更新安装缺子进程入口")
need(jobs, "function api.runUpdateInstallAsync(plugin, manifest, on_progress, on_done, timeout_s, Shared, scope)",
     "更新安装缺异步包装")
need(jobs, "D.Subproc.watch(pid, {", "更新安装主线程未轮询子进程进度/结果")
need(jobs, "D.Subproc.read(progress_path)", "更新安装主线程未读取子进程进度")
need(up, 'SHARED.services.feedback.showInfo(self, { title = _("更新失败"), msg = msg })', "更新失败卡未给可读原因")
need(jobs, "D.guard(on_progress, pct, d, cnt, name)", "更新进度未回传主线程刷新进度卡")
need(ob, "local function startCloudProgressFetch(plugin, scope)", "开书云同步缺子进程拉取入口")
need(ob, "local function awaitCloudChapterIndex(plugin, book, cb, wait_ms, scope)",
     "开书云同步缺少界异步等待")
need(ob, "CLOUD_WAIT_MS = 1500", "开书云同步等待未设上限")
need(ob, "awaitCloudChapterIndex(self, book, function(cloud)", "openBook 未接异步云同步结果")
fbs = read("feature/feature_book_settings")
assert "function XRead:fetchCloudChapterIndex" not in fbs, \
    "feature_book_settings 仍保留同步 fetchCloudChapterIndex（已迁 open_book 异步化）"
print("OK 183 contracts")
PY
RC=$?
if [ "$RC" != "0" ]; then fail "0.7.19 契约断言失败"; fi

case_finish
