#!/bin/bash
# TC-92 漫画首开旧书弹窗/切回防护（0.6.217）
# 背景：漫画首开异步轮询 90s，用户此时已打开下一本书或返回首页，
#       旧的 fallbackSync 仍弹「漫画下载失败」并可能 openIt 把旧书切回来。
# 验收：下载/打开链路带 open_ctx 令牌；所有异步回调先校验仍在原书/原代次；
#       文案改为「漫画加载失败」；离开阅读器即失效。
CASE_ID="92_comic_open_stale_guard"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-92 漫画首开旧书防护"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
# 0.7.2：cache 域已拆成 feature/cache/*，统一合并读取（见 tests/lib/plugin_text.py）
sys.path.insert(0, str(root.parent / "tests" / "lib"))
from plugin_text import cache_domain
cache = cache_domain(root)
quick = ((__import__("xread_contract").resolve_path("feature/feature_quick_actions", root)).read_text(encoding="utf-8")
         + "\n" + "\n".join(p.read_text(encoding="utf-8")
                            for p in sorted((__import__("xread_contract").resolve_path("xread/quick", root)).glob("*.lua"))))

seg = cache[cache.find("function api.downloadAndOpen(self, book, chapters, start_index, after_open)"):]
assert "local open_ctx = {" in seg, "缺少漫画打开上下文令牌"
assert "self._comic_open_ctx = open_ctx" in seg, "上下文令牌未登记"
assert "local function still_current()" in seg, "缺少仍在原书校验"
assert "tonumber(self._open_generation) or 0) == open_ctx.gen" in seg, "校验未带 _open_generation"
for where in ("open", "fallback", "poll_prefetch", "poll_join", "poll_pack"):
    assert 'drop_stale("%s"' % where in seg, f"{where} 缺少 stale 分支"
assert seg.find("if not still_current() then") < seg.find("local layout = buildLayout(path, start_index)"), "openIt 未在任何打开动作前校验"
fb = seg[seg.find("local function fallbackSync"):seg.find("quickPackOpts = function")]
assert "if not still_current() then" in fb and "Timer.next_tick(function()" in fb and "startAsyncPack(qo, true)" in fb, "fallbackSync 未先校验再异步重试"
assert "packComicRange" not in fb, "fallbackSync 仍可能主线程同步打包"
assert seg.find("if not still_current() then") < seg.find("packComicRange(self, book, chapters"), "异步打包前未校验仍在原书"
assert "if not still_current() then\n                    drop_stale" in seg, "同步兜底结果未二次校验"
assert '_("漫画加载失败")' in seg, "文案未改为漫画加载失败"
assert '_("漫画下载失败")' not in seg, "旧文案漫画下载失败仍在使用"
assert "self._comic_open_ctx = nil" in quick, "离开阅读器未失效漫画上下文"

print("comic_stale_guard=1")
PY
[ "$?" -eq 0 ] || fail "漫画旧书防护契约未通过"

for f in feature/feature_book_cache $(cd "$PLUGIN_SRC" && ls -1 xread/feature/cache/*.lua) feature/feature_quick_actions; do
    out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$(xread_src "$f")]]); print(fn and 'OK' or e)" 2>&1)
    [ "$out" = "OK" ] || fail "$f: $out"
done

case_finish
