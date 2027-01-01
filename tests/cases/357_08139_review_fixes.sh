#!/bin/bash
# TC-357 0.8.139 审查问题 1→2→3→4→5→6→9→7→8 回归契约
CASE_ID="357_08139_review_fixes"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-357 0.8.139 审查九项修复契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

# 1) 小说/漫画切换可逆，旧 .cbz 不再抢回漫画；切换后提示重开
lu = read("core/local_util")
assert "local function isNovelMode(book)" in lu and "M.isNovelMode = isNovelMode" in lu
assert 'if old_src == "manual_novel" and h == "open_cbz" then return end' in lu, "open_cbz 会覆盖手动小说标记"
assert 'if content:match("src=([^%s]+)") == "manual_novel" then return false end' in lu, "isComicBook 未尊重 manual_novel"
bg = read("session/bg_cache")
mode = bg[bg.index("function api.setComicMode"):bg.index("if SHARED.session:get(\"book\") then", bg.index("function api.setComicMode"))]
assert 'writeComicMark(book, "manual_novel")' in mode, "切回小说未写 manual_novel"
assert 'SHARED.hooks:call("cancelComicPrefetch", "mode_switch")' in mode, "切回小说未取消预取"
assert "ComicCache.issueFiles(BOOK_DIR, stem)" in mode and "ComicCache.removePack(it.path)" in mode and "ComicCache.cleanParts(BOOK_DIR, stem, SHARED)" in mode, "切回小说未清理旧漫画包"
oc = read("session/open_chapter")
assert "local novel_forced = D.LocalUtil.isNovelMode and D.LocalUtil.isNovelMode(book)" in oc
assert "if (has_cbz and not novel_forced) or (isComic(book) and not book._xread_empty_catalog) then" in oc, "手动小说模式仍走旧 cbz 漫画快速路径"
bsp = read("panels/book_settings_panel")
assert 'MBtoast.toast(_("已切换页面类型，重新打开本书生效"), 2.5)' in bsp, "切换页面类型后缺少重开提示"

# 2) 刷新当前章节回调带 scope，不再被 Lifecycle 丢弃
ops = read("quick/reading_ops")
reload = ops[ops.index("function api.reloadCurrent"):ops.index("function api.refreshCurrentChapter")]
assert "WallClock.next_tick(function() hotReload(ui, path) end, WallClock.app_scope())" in reload, "reloadCurrent 定时回调缺少 scope"

# 3) 漫画打开失败走统一 _abortOpenAttempt 回滚
co = read("feature/cache/comic_open")
fa = co[co.index("local function finish_attempt(abort)"):co.index("local function identityGood")]
assert "abort and type(ob._abortOpenAttempt) == \"function\"" in fa and "ob._finishOpenAttempt" in fa, "finish_attempt 未按 abort 选择 _abortOpenAttempt/_finishOpenAttempt"
assert 'self._open_chapter_inflight == key' in fa and 'self._opening_book and tostring(self._opening_book_key or "") == book_key' in fa

# 4) 书架管理删除后先关旧弹窗再刷新，避免叠栈
sv = read("menus/server")
show = sv[sv.index("function api._showShelfManageDialog"):sv.index("function api.serverAddressParts")]
assert "Safe.safe(function() Repaint.close(self._shelf_manage_dialog) end)" in show, "重开管理弹窗前未关闭旧弹窗"
assert "if not dialog_alive() then return end\n                        closeDialog()\n                        api.showShelfManage(self)" in show, "删除完成未在存活校验后关闭当前管理弹窗"
assert "self._shelf_manage_dialog = dialog" in show, "管理弹窗引用未登记"
assert show.count("owner._shelf_manage_dialog = nil") >= 2, "关闭/返回/点击外部未清 owner 引用"
assert "local function markClosed()" in show and "local function closeDialog()" in show and "local function dialog_alive()" in show, "管理弹窗关闭存活收口缺失"

# 5) 首页最近阅读刷新在账号代次变化/旧回调后不会永久锁死
fh = read("feature/feature_home")
seg = fh[fh.index("api.refreshRecentBook = function"):]
seg = seg[:seg.index("api.buildHomeActions")]
assert "local refresh_token = {}" in seg and "self._hero_refresh_token = refresh_token" in seg
assert "if self._hero_refresh_token == refresh_token then" in seg
assert seg.index("self._hero_refresh_pending = nil") < seg.index("isAuthEpoch(self, auth_epoch)"), "pending 清理晚于代次提前返回"

# 6) 切换文档失败/超时恢复旧会话状态
assert "local snap_keys = {" in oc and '"txt_size", "open_path", "is_comic", "comic_layout" }' in oc
assert "had_book = snap_values.open_path ~= nil and snap_values.txt_path ~= nil" in oc
assert "self._open_session_snapshot.target = path" in oc, "会话快照未绑定目标路径"
oh = read("feature/feature_open_html")
assert "local function rollback_doc_switch()" in oh
assert "for k, v in pairs(snap.values or {}) do SHARED.session:set(k, v) end" in oh
assert "SHARED.services.open_book._cancelOpenBook(self)" in oh and "if not snap.had_book" in oh
assert oh.count("guard(rollback_doc_switch)") == 2, "超时/切换抛错失败分支未全部回滚"
assert "if cur_snap and cur_snap.target == path then self._open_session_snapshot = nil end" in oh, "打开成功未清理快照"

# 9) 首页更新 action 缺少账号代次校验
bh = fh[fh.index("api.buildHomeActions"):]
assert "local auth_epoch = SHARED.services.backend.currentAuthEpoch(self)" in bh
assert "if not ok_login or not SHARED.services.backend.isAuthEpoch(self, auth_epoch) then done() return end" in bh
assert "if not SHARED.services.backend.isAuthEpoch(self, auth_epoch) then done() return end" in bh, "更新回调未校验代次"

# 7) 0.8.191 恢复按下即时刷屏；异步/未关闭按钮仍保留 0.3s 防连点冷却
uc = read("uikit/ui_common")
pressed = uc[uc.index("function CardButton:setPressed"):uc.index("function CardButton:onTap")]
assert "Repaint.setDirty(host, \"ui\", rect)" in pressed and "if pressed and runtime and runtime.UIManager then" in pressed and "runtime.UIManager:forceRePaint()" in pressed, "按压态未同步画出黑底白字按压帧"
tap = uc[uc.index("function CardButton:onTap"):]
tap = tap[:tap.index("return M")]
assert 'Timer.after("cardbtn.release." .. tostring(self), 0.3, release, Timer.app_scope())' in tap, "按钮缺少冷却释放"
assert "if host and host._xread_card_closed then host._button_pressed = false return true end" in tap
dc = read("uikit/dialog_card")
assert "if btn.immediate then UIManager:forceRePaint() end" not in dc, "弹窗关闭仍额外 forceRePaint"

# 8) 异常路径不再主线程同步联网/下载
up = read("menus/update")
legacy = up[up.index("local function runUpdateCheckSyncLegacy"):up.index("runUpdateCheck = function")]
assert 'Perf.finish("update_check", "skip_no_subproc")' in legacy
assert "Trapper:wrap" not in legacy and "checkUpdateBest" not in legacy and "syncSettings" not in legacy, "legacy 仍主线程同步联网"
uj = read("menus/update_jobs")
ujs = uj[uj.index("function api.runUpdateCheckAsync"):]
assert "当前环境不支持后台任务" in ujs and "D.makeUpdater(plugin.client, D.Net)" not in ujs[:ujs.index("return true")], "无 Subproc 时仍同步 checkBest"
asc = co[co.index("local startAsyncPack, quickPackOpts"):co.index("quickPackOpts = function")]
assert "packComicRange" not in asc, "fallbackSync 仍在主线程打包"
assert "self._comic_async_retry" in asc and "Timer.next_tick(function()" in asc and "startAsyncPack(qo, true)" in asc
assert "self._comic_async_retry = nil" in co, "新 open_ctx 未重置异步重试标记"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("core/local_util", "session/bg_cache", "session/open_chapter", "panels/book_settings_panel",
            "quick/reading_ops", "feature/cache/comic_open", "menus/server", "feature/feature_home",
            "feature/feature_open_html", "uikit/ui_common", "uikit/dialog_card", "menus/update", "menus/update_jobs"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("review_08139_fixes=9")
PY
[ "$?" -eq 0 ] || fail "0.8.139 审查九项修复契约未通过"

case_finish