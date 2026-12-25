#!/bin/bash
# TC-88 相邻章预取契约（0.6.215 rev2）
# 验收：预取由阅读进度触发，不再有 2s/6s 定时器；
#      向下翻到当前章 1/2 预取下一章，向上翻到 1/2 预取上一章；
#      每章每方向只触发一次；开书/换章/文档切换/已缓存时跳过。
CASE_ID="88_adjacent_prefetch_contract"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-88 相邻章预取契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
# 0.6.287：相邻章预取族已搬进 xread/session/prefetch.lua
main = (__import__("xread_contract").resolve_path("session/prefetch", root)).read_text(encoding="utf-8")
quick = ((__import__("xread_contract").resolve_path("feature/feature_quick_actions", root)).read_text(encoding="utf-8")
         + "\n" + "\n".join(p.read_text(encoding="utf-8")
                            for p in sorted((__import__("xread_contract").resolve_path("xread/quick", root)).glob("*.lua"))))

assert "function api._prefetchAdjacentChapter(self, book, chapters, index, target, reason)" in main, "缺少相邻章预取入口"
assert "function api._maybePrefetchAdjacentByPage(self, ui, pageno, index)" in main, "缺少按页进度触发入口"
assert "prefetchSvc._maybePrefetchAdjacentByPage(self, ui, docp, idxp)" in quick, "翻页监听未接入进度触发"
assert "scheduleIn(2.0" not in main and "scheduleIn(6.0" not in main, "旧的 2s/6s 预取定时器仍在"
assert "local mid = math.floor((start_page + end_page) / 2)" in main, "未按章节页范围计算 1/2 中点"
assert "dir > 0 and pageno >= mid" in main, "向下翻页未在过半时预取下一章"
assert "dir < 0 and pageno <= mid" in main, "向上翻页未在半程内预取上一章"
assert "self._page_prefetch_next = true" in main and "self._page_prefetch_prev = true" in main, "每章每方向未去重"
for guard in ("self._chapter_switch_token", "self._opening_book", 'SHARED.tasks:get("doc_switching")'):
    assert guard in main, f"预取缺少互斥校验: {guard}"
assert "self.chapter_cache:has(book, target, ch.url or ch.chapterUrl)" in main, "已缓存章节未跳过"
assert "api._prefetchCurrentContent(self, book, chapters, target, true)" in main, "相邻章未复用正文预取链路"
# 0.6.217：开章 2.5s 的上一章预热不再独立 fork，而是并入相邻预取队列。
# 0.7.19：不再走 _scheduleNetJob —— 它的「有弹层让路」在阅读器里恒真，实测让路
# 60s 后用户已切书（left_book），上一章永远补不上。改成与漫画一致的开书即入队。
seg = main[main.find("function api._precachePrevChapter(self"):]
seg = seg[:seg.find("function api._prefetchAdjacentChapter(self")]
assert "_scheduleNetJob" not in seg, "上一章预热仍走会让路的同步任务调度器"
assert "Poll.every(0.5" in seg, "上一章预热未改成开书即入队的轮询（first=0.2）"
assert 'Plog.dlog("precache_prev", "enqueue index=%d target=%d", index, prev)' in seg, "缺少入队日志"
assert 'api._prefetchAdjacentChapter(self, book, chapters, index, prev, "open_prev")' in seg, "上一章预热未复用相邻预取入口"
assert "runInSubProcess" not in seg, "上一章预热仍在独立 fork"
assert 'tonumber(SHARED.session:get("index")) ~= tonumber(index)' in seg, "预热延迟任务缺少当前章校验"
assert 'SHARED.tasks:get("doc_switching") and tries <= 6' in seg, "换文档不应直接放弃（应短等后无条件入队）"
print("adjacent_prefetch_page_based=1 prev_precache_merged=1 prev_precache_no_yield=1")
PY
[ "$?" -eq 0 ] || fail "相邻章预取契约未通过"

case_finish
