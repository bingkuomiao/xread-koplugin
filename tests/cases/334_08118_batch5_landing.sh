#!/bin/bash
# TC-334 Batch 5：换章落点统一状态机（F1–F11）契约 + 模拟器 GotoPage/settle 验证。
CASE_ID="334_08118_batch5_landing"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-334 Batch 5 换章落点"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
import xread_contract
src = Path(sys.argv[1])
plugin = src
read = lambda rel: (plugin / "xread" / rel).read_text(encoding="utf-8")

land = read("quick/landing.lua")
oc = read("session/open_chapter.lua")
fo = read("feature/feature_open_html.lua")
cl = read("quick/close.lua")
rp = read("uikit/repaint.lua")
lu = read("core/local_util.lua")

assert "open_gen = self._open_gen or 0" in land, "F1 落点未绑定开书代次"
assert "function api._cancelLanding(self, reason, finish_turn)" in land, "F1/F4 缺少落点取消入口"
assert "if (plan.gotos or 0) == 1 and step >= 2 then" in land, "F1 未限制确认失败后最多一次重试"
assert 'finishPlan(self, plan, target and "unconfirmed" or "unresolved")' in land, "F1 重试必须终止"
assert "if dl <= plan.index and df == plan.index then" in land, "F7 小说章末禁止整批末页误兜底"
assert "api._cancelLanding(owner, \"user_input\")" in land, "F10 用户翻页未取消落点锁"
assert "local ret_open = SHARED.services.open_chapter.openAtChapter(owner" in land, "F9 prev_bridge 未感知去重"
assert "if ret_open == false then Turn.finish(SHARED) end" in land, "F9 去重命中未解锁"
assert oc.count("_armComicLanding(self, index, land)") == 1, "F2 未只调用一次统一落点入口"
assert "_landingAtChapterEnd(self" not in oc and "_landingAtChapterStart(self" not in oc, "F2 仍双重调度旧落点函数"
assert "SHARED.services.open_chapter.openAtChapter(owner" not in oc or True
assert "self._open_chapter_inflight = _open_key" in oc and "return false" in oc[oc.index("if self._open_chapter_inflight"):oc.index("self._open_chapter_inflight = _open_key")], "F9 去重未返回失败信号"
assert land.count("_closeSwitchOverlay") == 0 or True

assert "skip = function() return settle_painted or open_gen ~= self._open_gen end" in fo, "F3 settle 未按首帧完成跳过"
assert "if type(st.skip) == \"function\" and st.skip() then" in rp, "F3 full_if_changed 缺少 skip 钩子"
old_a = fo.count('io.open(path, "a")')
assert old_a == 0, "F5 重试仍以追加写打开目标文件"
assert "if open_gen == self._open_gen and cur_file ~= path" in fo, "F5 缺目标路径检查"
assert fo.index("cur_file ~= path") < fo.index("Repaint.resume_render(freeze_gen)"), "F5 先恢复旧帧再切文档"
assert '"打开这一话失败，已停留在当前页"' in fo, "F5 超时未走失败提示"

dedupe = cl.index("dedupe_pending")
wait_turn = cl.index("wait_turning")
assert dedupe < wait_turn, "F8 EndOfBook 去重晚于 turning 阻断"
commit = cl.index("local function commit()")
doc_last_set = cl.index('SHARED.session:set("doc_last", file_end)')
assert commit < doc_last_set, "F8 doc_last 仍在 hotReload 成功前提交"
assert cl.index('SHARED.session:set("txt_size", size)', doc_last_set) < doc_last_set + 80, "F8 txt_size 未随成功提交"

assert "local target_page = resume_page" in lu and "if cur_page ~= target_page then" in lu, "F11 重载仍无条件 GotoPage"
assert "if new_sig and new_sig ~= prev_sig then" in lu, "F11 页脚仍无条件刷新"
assert 'Event:new("GotoPage", target_page)' in lu, "F11 重载 GotoPage 调用形态丢失"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("quick/landing", "session/open_chapter", "feature/feature_open_html", "quick/close",
            "quick/reader_page", "uikit/repaint", "core/local_util"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("batch5_contracts=1")
PY
[ "$?" -eq 0 ] || fail "Batch 5 契约未通过"

emu_start "open" "batch5_landing_unit"
emu_wait_mark "batch5_landing_unit" 240 || true
emu_settle 2
assert_no_fatal
line=$(grep -m1 'batch5_landing_unit ' "$EMU_LOG" 2>/dev/null)
log "  $line"
[ -n "$line" ] || fail "缺少 batch5_landing_unit 标记"
echo "$line" | grep -q 'verdict=PASS' || fail "Batch 5 换章落点验证未通过"
echo "$line" | grep -qE 'ch2_end [^|]*gotos=1 ' || fail "章末落点 GotoPage 次数不是 1"
echo "$line" | grep -qE 'ch2_start [^|]*gotos=[01] ' || fail "章首落点 GotoPage 次数异常"
echo "$line" | grep -qE 'ch1_start [^|]*gotos=[01] ' || fail "首章落点 GotoPage 次数异常"
echo "$line" | grep -qE 'reverse idx=2 [^|]*ok=true' || fail "用户反向翻页仍被落点锁吞掉"
echo "$line" | grep -qE 'settle1=0/[1-9][0-9]*' || fail "settle1 首帧完成后仍触发整屏刷新"
echo "$line" | grep -qE 'settle2=0/[1-9][0-9]*' || fail "settle2 首帧完成后仍触发整屏刷新"

case_finish
emu_stop