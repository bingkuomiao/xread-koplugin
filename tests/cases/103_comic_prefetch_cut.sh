#!/bin/bash
# TC-103 漫画跳章不再死等后台预取（0.6.223 → 0.7.19 P0-c）
# 现场日志：open 第20话 → wait_prefetch pid=1935 → 9s 后仍无包；旧逻辑最多干等 90s，
#          用户看到的就是「跳章失败 / 一直正在加载」。
# 验收（0.6.223）：等待有 8s 上限；到点必须先取消 worker（防双写），再用 quick 异步包打开。
# 验收（0.7.19 P0-c）：worker 正在下「别的话」时立即 prefetch_skip_wait，不再空等 8s；
#          8s 上限分支保留给「正在下的就是目标话但迟迟不出包」的兜底场景。
CASE_ID="103_comic_prefetch_cut"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-103 漫画预取等待上限"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
# 0.7.2：cache 域已拆成 feature/cache/*，统一合并读取（见 tests/lib/plugin_text.py）
sys.path.insert(0, str(root.parent / "tests" / "lib"))
from plugin_text import cache_domain
cache = cache_domain(root)
seg = cache[cache.find("function api.downloadAndOpen(self, book, chapters, start_index, after_open)"):]
assert "local wait_cap = math.min(8, math.max(4" in seg, "缺少 8s 预取等待上限"
assert "prefetch_cut index=" in seg, "超时没有可诊断的 prefetch_cut 日志"
assert "prefetch_skip_wait index=" in seg, "缺少 P0-c 立即跳过空等的 prefetch_skip_wait 日志"
assert 'SHARED.hooks:call("cancelComicPrefetch", "open_priority")' in seg, "超时未取消后台预取 worker"
assert "startAsyncPack(quickPackOpts(), true)" in seg, "超时后没有 quick 异步包兜底"
assert "prefetch_timeout" not in seg, "旧的 90s 干等分支仍在"
assert "local function startAsyncPack(pack_opts, fallback_quick)" in seg, "缺少统一异步下包入口"
assert "startAsyncPack(opts, false)" in seg, "冷开路径没有复用统一异步入口"
assert "fallbackSync(fallback_quick)" in seg, "fork 失败兜底未按 quick/normal 分流"
# P0-c：skip_wait 分支必须紧跟「正在下别的话」判定，且用 cancel + quick，而不是复用 8s 空等
assert "downloading_target ~= start_index" in seg, "缺少『正在下别的话』判定"
assert 'SHARED.session:get("comic_visual")' in seg, "缺少对 worker 正在下哪一话的读取（comic_visual）"
print("comic_prefetch_cut=1")
PY
[ "$?" -eq 0 ] || fail "漫画预取等待契约未通过"

# 0.7.2：漫画链路在 feature/cache/ 下，逐个做语法检查
for f in feature/feature_book_cache $(cd "$PLUGIN_SRC" && ls -1 xread/feature/cache/*.lua); do
    out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$(xread_src "$f")]]); print(fn and 'OK' or e)" 2>&1)
    [ "$out" = "OK" ] || fail "$f: $out"
done

case_finish
