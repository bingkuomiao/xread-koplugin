#!/bin/bash
# TC-87 切章等待反馈（0.6.215 P1）
# 验收：换文档超过 150ms 才显示等待卡；小说用「正在加载第 N 章 · 标题」，
#      漫画/标题已带「第N话」时只显示标题，不能再拼出「第9章 · 第9话」；
#      不提供假取消；after_open 时按 key 收卡，不能误关下载/缓存进度卡。
CASE_ID="87_chapter_switch_progress"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-87 切章等待反馈"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
# 0.6.287：切章链路已搬进 xread/session/open_chapter.lua
main = (__import__("xread_contract").resolve_path("xread/session/open_chapter.lua", root)).read_text(encoding="utf-8")
toast = __import__("xread_contract").resolve_path("xread/panels/progress_toast.lua", root).read_text(encoding="utf-8")

assert "api._beginChapterSwitch = function(self, book, chapters, index)" in main, "缺少切章进度入口"
assert "local toast_delay = is_comic and 1.2 or 0.15" in main, "漫画/小说延迟分支缺失（漫画 1.2s 才提示，小说 0.15s）"
# 0.6.287：新文件不许裸 scheduleIn，改成 Timer.after 具名键（语义不变：仍是 toast_delay 后出现）
assert 'Timer.after(Timer.key_for(self, "open_chapter.switch_toast"), toast_delay' in main, \
    "进度卡未按 toast_delay 延迟出现"
assert '"chapter_switch"' in main, "切章进度卡缺少独立 key"
assert 'ProgressToast.close_if(key)' in main, "after_open 未按 key 收卡"
assert "function switch_message()" in main, "缺少切章文案分支"
assert "local is_comic = isComic(book)" in main, "漫画判定未按当前书"
assert 'T(_("正在加载 %1"), title_text)' in main, "漫画/带编号标题未走只显示标题分支"
assert 'T(_("正在加载第 %1 章"), tostring(index))' in main, "小说章节兜底文案缺失"
assert 'title_text:match("^第[0-9一二三四五六七八九十百千万零〇两]+[话章节回卷]")' in main, "未识别标题自带第N话"
assert "正在加载第 %1 章" in main, "缺少切章等待文案"
assert "_finish_switch()" in main, "openAtChapter 的 after_open 未收进度卡"
assert "ack = true" in main.split("api._beginChapterSwitch = function(self, book, chapters, index)", 1)[1].split("api.openAtChapter = function(self, book, chapters, index, after_open, land)", 1)[0], "切章卡底部未统一为「知道了」"
assert "function M.close_if(key)" in toast, "ProgressToast 缺少 close_if"
assert "live.key == key" in toast, "close_if 未校验 key"
assert "取消" not in main.split("api._beginChapterSwitch = function(self, book, chapters, index)", 1)[1].split("function", 1)[0], "切章卡不应提供假取消按钮"
assert "chapter_switch_finish" in main, "缺少切章完成锚点"
assert "chapter_switch_text=%s" in main, "缺少切章文案验收锚点"
print("chapter_switch_progress=1")
PY
[ "$?" -eq 0 ] || fail "切章等待反馈契约未通过"

case_finish
