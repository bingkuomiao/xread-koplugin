#!/bin/bash
# TC-354 审查问题 4/5：测试连接异步 health + 章节 url/chapterUrl 统一解析
CASE_ID="354_review_p45_fixes"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-354 审查问题 4/5 修复契约"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<"PY"
import os
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

be = read("net/backend")
i = be.index("function api.testConnection(self, opts)")
body = be[i:]
body = body[:body.index("\nend", body.index("if started == false then")) + 4]
assert 'api.clientTask(self, "backend.health", function(c)' in body, "测试连接未把 health 放进子进程"
assert 'local r = c:health({ timeout = 3 })' in body, "子进程健康检查超时契约丢失"
assert "self.client:health(" not in be, "测试连接仍在主线程同步 health"
assert "self._test_conn_seq" in body and "prev.cancel()" in body, "测试连接缺少旧任务取消/序号丢弃"
assert "quiet = true" in body, "withBackend 未静默，测试连接失败会重复弹窗"
assert "api.markBackendDown(self, reason)" in body and "api.pushConnStatus(self, false)" in body, "失败未记录冷却/纠正顶部"

u = read("core/util")
assert "function M.chapterUrl(c)" in u and 'if type(u) ~= "string" or u == "" then u = c.chapterUrl end' in u
assert "local has_url = M.chapterUrl(c) ~= nil" in u

oc = read("session/open_chapter")
assert oc.count("XUtil.chapterUrl(") >= 10, "open_chapter 仍有未统一解析的章节 url"
for old in ("ch_i and ch_i.url", "cur_ch and cur_ch.url", "type(ch.url) == \"string\""):
    assert old not in oc, f"open_chapter 残留旧 url 兼容: {old}"
for rel in ("session/prefetch", "feature/cache/download"):
    src = read(rel)
    assert "XUtil.chapterUrl(" in src, f"{rel} 未统一解析章节 url"
for rel in ("session/bg_cache", "session/open_book"):
    assert "D.XUtil.chapterUrl(" in read(rel), f"{rel} 未统一解析章节 url"
assert "self.chapter_cache:get(book, i, chapterUrl(ch))" in read("feature/feature_book_settings")
assert "local url = chapterUrl(ch)" in read("cache/chapter_state")
assert "chapterUrl = XUtil.chapterUrl(chapter)" in read("net/client")
PY

if [ $? -ne 0 ]; then fail "问题 4/5 修复契约不满足"; fi
log "  测试连接子进程化 / 章节 url 统一解析 PASS"

case_finish