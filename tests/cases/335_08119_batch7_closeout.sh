#!/bin/bash
# TC-335 Batch7 收尾：C5/C6/C7/C9/G5/G6/E8/E10/E11/E12 契约与生命周期恢复
CASE_ID="335_08119_batch7_closeout"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-335 Batch7 收尾契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C
plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

bs = read("panels/book_settings_panel")
assert "flushZh()" in bs and "book_settings.sub" in bs and "replace = false" in bs, "C6 子列表栈式保留父面板/简繁即时提交缺失"
assert 'label = _("系统默认")' in bs and "rememberFontFace" in bs, "C6 系统默认字体项/持久化缺失"
assert "zh_pending" in bs and "flushZh" in bs, "C6 zh_pending 收口缺失"

ff = read("feature/feature_font")
assert "function api.fontFacePref" in ff and "function api.rememberFontFace" in ff and "function api.applyFontFacePref" in ff, "C6 字体偏好持久化接口缺失"
assert "font_face" in ff and "setFontFace" in ff, "C6 新文档恢复字体缺失"
rp = read("quick/reader_page")
assert "applyFontFacePref(self)" in rp, "C6 onReaderReady 未恢复字体偏好"

mc = read("menus/cache")
assert "triggerQuotaTrim" in mc and "gcSoon(mb_v" in mc and "scheduleTrim" in mc, "C7 调低额度未触发回收"
assert "MessageBox.confirm{" in mc and "确认清除" in mc, "C7 清空缓存缺少二次确认"
assert 'stepperRow(_("前端缓存预加载话数"), "comic_chapters", 1, 0, 5' in mc, "G5 预加载话数不能设 0"

co = read("feature/cache/comic_open")
assert 'getSetting(self, "comic_chapters", "1")) or 1' in co and "if batch < 0 then batch = 0 end" in co, "G5 漫画开书默认/关闭逻辑未生效"
assert "Poll.every(0.8" in read("feature/cache/comic_open_prefetch"), "G5 漫画预取轮询未降频"
pk = read("feature/cache/pack")
assert "LOW_PARALLEL, NORMAL_PARALLEL = 1, 2" in pk, "G5 漫画图片并发未下调"

pl = read("menus/pinlock")
assert "if notify_cancel then\n        release_bg()" in pl, "C9 取消密码配置未释放背景快照"

auto = read("menus/autosleep")
assert "hide_bar_done" in auto and "hide_kindle_statusbar(false)" in auto, "G6 resume 仍强制重复执行状态栏 shell"
assert "quiet_check\", delay or 120" in read("menus/update"), "G6 静默更新检查未延迟合并"
lc = read("core/lifecycle")
assert "suspend_snapshot" in lc and 'it.kind == "home" or it.kind == "book"' in lc and 'or it.kind == "chapter"' in lc, "G6 resume 未重建 home/book/chapter scope"

ro = read("quick/reading_ops")
assert "_switch_inflight_key" in ro and "_switch_source_at" not in ro, "E8 切源仍使用全局 2 秒锁"
assert "total_try = math.min(5, #list)" in ro and "while tried < total_try do" in ro, "C5 切源循环次数未按源数收敛"

cards = read("home/cards")
assert "debounce = .20" not in cards and "tonumber(debounce) or 0" in cards, "E10 首页 TapBox 仍全量 0.2 秒防抖"
hero = read("home/cards_hero")
assert "last_refresh_at" in hero and "last_open_at" in hero and "once(\"refresh\"" in hero, "E10 刷新与开书仍共用锁"

up = read("uikit/ui_primitives")
assert "_hold_handled_at" in up and "onFocusLost" in up and "resetTransient" in up, "E12 长按吞下一次点击未收口"
print("batch7_contracts=PASS")
PY
[ "$?" -eq 0 ] || fail "Batch7 契约未通过"

LTMP="$(mktemp /tmp/xread_batch7.XXXXXX.lua)"
trap 'rm -f "$LTMP"' EXIT
cat >"$LTMP" <<'LUA'
package.path = "./?.lua;" .. package.path
package.loaded["logger"] = { info=function() end, warn=function() end, dbg=function() end, err=function() end }
local L = require("xread.core.lifecycle")
L.acquire("app", "app")
local home = L.acquire("home", "home")
local book = L.acquire("book", "book")
local chapter = L.open("chapter", "chapter", book)
L.suspend("sleep")
assert(not L.alive(home) and not L.alive(book) and not L.alive(chapter))
L.resume()
assert(L.current("app") ~= nil, "resume app")
assert(L.current("home") ~= nil and L.alive(L.current("home")), "resume 未重建 home scope")
assert(L.current("book") ~= nil and L.alive(L.current("book")), "resume 未重建 book scope")
assert(L.current("chapter") ~= nil and L.alive(L.current("chapter")), "resume 未重建 chapter scope")
L.close_all("done")
print("batch7_lifecycle=PASS")
LUA
( cd "$PLUGIN_SRC" && /opt/koreader/lib/koreader/luajit "$LTMP" ) || fail "生命周期恢复单测未通过"

case_finish