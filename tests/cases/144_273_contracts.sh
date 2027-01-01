#!/bin/bash
# TC-144 0.6.273 四条整改契约
# #2 首屏白牌点中间要能拿到菜单（阅读器没起来时先记「待弹」，就绪后补弹）
# #3 目录三态：在读中灰、已缓存浅灰（夜间由整屏反色自动对应）
# #4 检查更新失败要说明原因（无权限单独解释，不再只显示 E 号）
CASE_ID="144_273_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-144 0.6.273 整改契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
# 0.7.2：cache 域已拆成 feature/cache/*，统一合并读取（见 tests/lib/plugin_text.py）
sys.path.insert(0, str(root.parent / "tests" / "lib"))
from plugin_text import cache_domain

def read(rel):
    if __import__("xread_contract").resolve_rel(rel).endswith("feature_quick_actions.lua"):
        qdir = __import__("xread_contract").resolve_path("xread/quick", root)
        return (__import__("xread_contract").read_text(rel, root) + "\n"
                + "\n".join(p.read_text(encoding="utf-8") for p in sorted(qdir.glob("*.lua"))))
    return __import__("xread_contract").read_text(rel, root)

meta = read("_meta")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 273), f"版本号低于 0.6.273：{ver}"

# ---- #1 进度条开关：只能有一份 set_mode，且真的装补丁 ----
ep = read("uikit/engine_progress")
assert ep.count("function M.set_mode(") == 1, "engine_progress 里 set_mode 仍有重复定义"
assert "ReaderRolling.showEngineProgress = patched" in ep, "补丁赋值丢失"
assert "return ensure_installed()" in ep, "set_mode 没有调用 install"

# ---- #2 白牌点中间 = 菜单 ----
tb = read("reader/reader_toolbar_ui")
assert "ui_api._plateTapOpenMenu = function(self)" in tb, "缺少 _plateTapOpenMenu"
assert "self._plate_tap_pending = true" in tb, "没有记「待弹」标记"
assert "ui_api._flushPlateTapPending = function(self)" in tb, "缺少 _flushPlateTapPending"
assert "菜单会在打开后自动显示" in tb, "牌上没有给点按回执"

main = read("main")
# 0.6.287：openBook 已搬进 xread/session/open_book.lua
ob_src = read("session/open_book")
ob = ob_src.index("api.openBook = function(self, book, opts)")
nxt = ob_src.find("\napi.", ob)
body = ob_src[ob:nxt if nxt > 0 else len(ob_src)]
assert "on_tap = function() SHARED.services.toolbar_ui._plateTapOpenMenu(self) end" in body, \
    "openBook 的加载牌没有走统一入口"

cache = cache_domain(root)
assert "on_tap = function() SHARED.services.toolbar_ui._plateTapOpenMenu(self) end" in cache, \
    "缓存分支的加载牌没有走统一入口"

quick = read("feature/feature_quick_actions")
assert "SHARED.services.toolbar_ui._flushPlateTapPending(self)" in quick, "onReaderReady 没有补弹工具栏"

plate = read("reader/comic_plate")
assert "function M.set_hint(text)" in plate, "加载牌没有 set_hint"

# ---- #3 目录三态 ----
row = read("book/catalog_row")
row = row[row.index("function ChapterRow:colors()"):]
row = row[:1400]
assert "return Blitbuffer.COLOR_GRAY_5, Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_BLACK" in row, \
    "在读项不是深灰底白字黑边"
assert "return Blitbuffer.COLOR_GRAY_7, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_2" in row, \
    "正在下项不是中灰底黑字"
assert "return Blitbuffer.COLOR_GRAY_B, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_7" in row, \
    "已缓存项不是浅灰底黑字带深边框"
assert "Blitbuffer.COLOR_GRAY_5, Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_BLACK" in row, "在读项边框未拉开"

# ---- #4 检查更新失败要解释 ----
up = read("menus/update")
jobs = read("menus/update_jobs")
assert "function api.runUpdateCheckAsync(plugin, on_done, timeout_s, Shared, checkBest, scope)" in jobs, \
    "检查更新未走子进程异步（0.7.19：主线程同步会冻 UI）"
assert "local app_scope = Timer.app_scope()" in up, "交互检查更新未捕获显式 app scope"
assert "UpdateJobs.runUpdateCheckAsync(self, on_result, 25, SHARED, checkUpdateBest, app_scope)" in up, \
    "交互检查更新未接异步结果回调"
about = read("menus/update_about")
assert "error(tostring(rinfo or rmanifest), 0)" in (up + about), \
    "checkUpdateBest 失败仍只抛错误号（用户只能看到 EX 号）"
assert "writeResult({ ok = false, err = tostring(res_err or res) })" in jobs, \
    "子进程检查失败未保留错误原文"
assert "function api.failureText(reason)" in jobs, "缺少失败原因整理函数"
assert "当前账号没有读取更新目录的权限" in jobs, "权限类失败没有明确解释"
assert "本地安装" in jobs, "权限类失败没有给出可选出路"

print("contracts OK: 1/2/3/4 均已落地")
PY

[ $? -eq 0 ] || fail "0.6.273 契约不满足"

case_finish
