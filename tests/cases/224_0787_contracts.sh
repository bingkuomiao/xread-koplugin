#!/bin/bash
# TC-224 0.7.88：
# ① 首页「夜晚」按钮全局生效并压过既有书级覆盖；正文内「夜晚」只改当前书。
# ② 从正文返回首页后补回常驻 FileManager.instance，屏保入口能拿到 UI（不再 skipped）。
# ③ 版本号推进到 0.7.88。
CASE_ID="224_0787_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-224 0.7.88 首页夜晚全局生效 + 回首页补回屏保底座"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

night = read("xread/reader/reader_night.lua")
assert "GLOBAL_NIGHT_EPOCH" in night, "缺少全局夜晚 epoch"
assert "xread_book_night_epoch" in night, "书级夜晚未记录 epoch"
assert 'G_reader_settings:saveSetting(BOOK_NIGHT_MAP, {})' in night, "全局夜晚切换未清理书级覆盖"
assert "epoch_now" in night and "me == epoch_now" in night, "bookNightOn 未按 epoch 过滤陈旧书级覆盖"

close = read("xread/quick/close.lua")
assert "local function ensureFileManagerBase(ui, file)" in close, "缺少 FileManager 底座补齐函数"
assert "ensureFileManagerBase(ui, doc_file)" in close, "closeBookToHome 未调用底座补齐"
assert 'base_ui fm=%s fm_shown=%s action=%s reader=%s' in close, "缺少底座补齐日志"
assert "close_mode = \"onClose\"" in close, "仍应保持 onClose 直返不闪原生书架"
print("0787_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.88 静态契约未通过"

emu_start "open" "night_global_base"
emu_wait_mark "flow=night_global_base done" 200
assert_no_fatal
emu_stop
grep -q 'flow=night_global_base home fm=true fm_shown=true reader_nil=true home=true screensaver_ui=true pre=false/false' "$EMU_LOG" || fail "回首页后缺失 FileManager 底座或 Screensaver 拿不到 UI"
grep -q 'flow=night_global_base toggled global=true' "$EMU_LOG" || fail "首页夜晚未切换为全局开启"
grep -q 'flow=night_global_base done verdict=PASS base=true home_scope=true local_scope=true g=true b0=true b1=false' "$EMU_LOG" || fail "首页全局夜晚或正文书级夜晚语义不正确"
grep -q 'home_return.*base_ui fm=true fm_shown=true action=showFileManager reader=false' "$EMU_LOG" || fail "缺少 home_return 底座补齐诊断日志"
grep -E 'night_global_base|base_ui ' "$EMU_LOG" | tail -12 | while read -r l; do log "  $l"; done

case_finish