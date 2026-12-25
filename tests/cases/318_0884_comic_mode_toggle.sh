#!/bin/bash
# TC-318 0.8.86：正文设置「书籍类型」分段可逆切换（小说/漫画），页尾页码后置；段落缩进自动纠正并移除开关。
CASE_ID="318_0884_comic_mode_toggle"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-318 正文设置书籍类型与自动段落缩进"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert os.environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta 不一致"
bsp = read("panels/book_settings_panel")
for token in (
    'ctlRow(_("页面类型")',
    'local zh_row = ctlRow(_("简繁转换"), segmented(ZH_OPTIONS, zhMode(self), function(key, setActive)',
    'zh_pending = true\n            if setActive then setActive(key) end\n        end, true))',
    'key = "novel", label = _("小说")',
    'key = "comic", label = _("漫画")',
    "SHARED.services.bg_cache.setComicMode(self, SHARED.session:get(\"book\"), on)",
    'card({ footer_row, type_row })',
):
    assert token in bsp, "书籍类型可逆切换契约缺失: %s" % token
for gone in ("打开方式", "按漫画打开", "按小说打开", "清除漫画标记", "comic_rows", "clearComicMark",
             "段落缩进", "para_indent", "paraIndent", "applyParaIndent"):
    assert gone not in bsp, "正文设置页仍残留旧入口: %s" % gone
mb = read("panels/menu_builder")
assert "invert = opts.invert == true" in mb, "分段控件缺少反色选中能力"
assert "background = invert and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE" in mb \
    and "fgcolor = invert and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK" in mb, "选中项未实现黑底白字"
fbs = read("feature/feature_book_settings")
for gone in ("para_indent", "paraIndentEnabled", "text-indent: 0 !important"):
    assert gone not in fbs, "段落缩进开关逻辑未彻底移除: %s" % gone
lu = read("core/local_util")
for token in ("local function trimUnicodeSpaces(s)", "line = trimUnicodeSpaces(line)",
              "p { text-indent: 2em; margin: 0; }"):
    assert token in lu, "段落缩进自动纠正契约缺失: %s" % token
bg = read("session/bg_cache")
assert "function api.setComicMode(" in bg and 'writeComicMark(book, "manual")' in bg, "缺少可逆写回漫画标记能力"
assert "function api.clearComicMark(self, book) return api.setComicMode(self, book, false) end" in bg, \
    "clearComicMark 未复用 setComicMode"
flows = __import__("xread_contract").read_text("dev/autotest_flows.lua", plugin)
assert 'flow == "comic_mode_toggle"' in flows, "缺少打开方式切换验证流程"
for rel in ("panels/book_settings_panel", "session/bg_cache"):
    p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                        "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0884_comic_mode_toggle_static=1")
PY
[ "$?" -eq 0 ] || fail "打开方式可逆切换静态契约未通过"

emu_start "open" "comic_mode_toggle"
emu_wait_mark "flow=comic_mode_toggle done" 120
sleep 1
assert_no_fatal
grep -q 'comic_mode_toggle before=true off=false mark_off=true on=true mark_on=true' "$EMU_LOG" \
    || fail "打开方式切换运行结果异常: $(grep -m1 'comic_mode_toggle ' "$EMU_LOG" 2>/dev/null)"
emu_stop

emu_start "open" "book_settings"
emu_wait_mark "flow=book_settings done" 120
sleep 1
assert_no_fatal
grep -q 'more_row text=页尾页码' "$EMU_LOG" || fail "小说设置页缺少页尾页码行"
if grep -q 'more_row text=段落缩进' "$EMU_LOG"; then fail "小说设置页仍出现段落缩进开关"; fi
emu_stop

case_finish