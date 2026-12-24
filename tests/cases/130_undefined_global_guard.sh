#!/bin/bash
# TC-130 0.6.258：未定义全局静态守卫
# 背景：0.6.257-258 把 pcall 换成 Err.safe 后，连续暴露两处「模块从未 require、一直是 nil」
# 的真实 bug（reader_toolbar_ui 的 ActivityStatus、backend 的 ProgressToast/Repaint）。
# 这类写法以前被 pcall 静默吞掉，现在 guard 会记 [ERR]，但更该在静态阶段就拦住：
# 凡是「X.y / X:y」形式使用、X 在本文件既非 local、也非 require 别名、也不是 KOReader
# 真全局的名字，一律判失败。
CASE_ID="130_undefined_global_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-130 未定义全局静态守卫"

ROOT="$(cd "$(dirname "$0")/../../xread204r2/xread.koplugin" && pwd)"
export ROOT

OUT=$(python3 - <<'PY'
import io, re, glob, os
import xread_contract as C

BASE = os.environ["ROOT"]
REAL_GLOBALS = set("""UIManager Device Screen Event G_reader_settings DataStorage NetworkMgr
Trapper SocketUtil ltn12 ffi C G D LuaJITTable Image Font FontList Widget FrameContainer
CenterContainer TextWidget InputDialog Button ButtonDialog PathChooser Menu InputContainer
ScrollTextWidget Size LineWidget HorizontalGroup VerticalGroup MovableContainer Blitbuffer
Geom Cache BookList ReaderDictionary Overlay Effect Brightness PluginLoader PowerD
ProgressWidget VirtualKeyboard Keyboard ImageWidget HtmlBoxWidget TextBoxWidget TitleBar
SpinWidget SortWidget TouchZone MultiConfirmBox ForeignKey ItemList LuaIndex Spy TimeVal
PathChooser DocSet FileManager ReaderUI InfoMessage QuietMenu _ T N json lfs util logger
math os string table ipairs pairs tostring tonumber type require print error assert select
unpack next rawget rawset setmetatable getmetatable coroutine debug loadfile dofile
self M XRead Safe""".split())

def strip_strings(code):
    code = re.sub(r'"[^"\n]*"', '""', code)
    code = re.sub(r"'[^'\n]*'", "''", code)
    return code

def collect_bindings(code):
    b = set()
    for m in re.finditer(r"(?m)^\s*local\s+(?:function\s+)?([A-Za-z_]\w*)", code):
        b.add(m.group(1))
    for m in re.finditer(r"(?m)^\s*local\s+([A-Za-z_]\w*(?:\s*,\s*[A-Za-z_]\w*)+)\s*(?:=|$)", code):
        b |= {x.strip() for x in m.group(1).split(",")}
    for m in re.finditer(r"function\s+[A-Za-z_][\w.:]*\s*\(([^)]*)\)", code):
        for a in m.group(1).split(","):
            a = a.strip()
            if re.fullmatch(r"[A-Za-z_]\w*", a or ""):
                b.add(a)
    for m in re.finditer(r"(?m)^\s*for\s+([A-Za-z_]\w*)\s*(?:,|in)", code):
        b.add(m.group(1))
    return b

bad = []
main_path = os.path.join(BASE, C.resolve_rel("main")) if BASE else ""
for path in sorted(glob.glob(BASE + "/xread/**/*.lua", recursive=True)) + ([main_path] if main_path else []):
    rel = os.path.relpath(path, BASE).replace("\\", "/")
    if C.normalize_key(rel) == "core/err":
        continue
    raw = io.open(path, encoding="utf-8").read().splitlines()
    code = strip_strings("\n".join(l for l in raw if not l.lstrip().startswith("--")))
    bound = collect_bindings(code)
    used = set(re.findall(r"(?<![\w.:])([A-Z]\w*)\s*[.:]", code))
    miss = sorted(used - bound - REAL_GLOBALS)
    if miss:
        bad.append("%s: %s" % (rel, ",".join(miss)))
print("; ".join(bad))
PY
)

if [ -n "$OUT" ]; then
    fail "存在「从未定义/require 却被当表使用」的名字: $OUT"
fi
log "  未定义全局 0 处"
case_finish
