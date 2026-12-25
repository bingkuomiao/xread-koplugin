#!/bin/bash
# TC-135 漫画按页过半预取契约（0.6.269）
# 验收：漫画翻到本话 1/2 也触发相邻话整包预取（不是只写 comic 标记）；
#      向下预取下一话、向上预取上一话、每话每方向只一次；
#      开书自动补当前话之前的 1 话（0.7.12 起与保护窗口对齐，不再补 2 话）。
CASE_ID="135_comic_page_prefetch_contract"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-135 漫画按页过半预取契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
# 0.7.2：cache 域已拆成 feature/cache/*，统一合并读取（见 tests/lib/plugin_text.py）
sys.path.insert(0, str(root.parent / "tests" / "lib"))
from plugin_text import cache_domain
# 0.6.287：按页预取族已从 main.lua 搬进 xread/session/prefetch.lua
main = (__import__("xread_contract").resolve_path("session/prefetch", root)).read_text(encoding="utf-8")
cache = cache_domain(root)

seg = main[main.find("function api._maybePrefetchAdjacentByPage(self"):]
seg = seg[:seg.find("function api._prefetchCurrentContent(self")]
assert 'Plog.dlogd("comic_page_prefetch"' in seg, "漫画过半触发缺少日志点"
assert 'SHARED.services.comic_open.prefetchChapters(self, book, chapters, ctarget, 1)' in seg, "漫画过半未走整包预取"
assert 'if dir > 0 and pageno >= cmid and not self._page_prefetch_next then' in seg, "漫画向下未过半触发"
assert 'elseif dir < 0 and pageno <= cmid and not self._page_prefetch_prev then' in seg, "漫画向上未过半触发"
assert 'SHARED.session:get("is_comic") or type(SHARED.session:get("comic_layout")) == "table"' in seg, "漫画分支缺少识别条件"
assert 'return' in seg, "漫画分支未与小说链路分流"
assert 'local cmid = math.floor((cs + ce) / 2)' in seg, "漫画未按包内页范围算中点"
assert "function api.prefetchChapters(self, book, chapters, from_index, count)" in cache, "整包预取入口缺失"
assert 'prev_to' in cache and 'start_index - 1' in cache, "开书未补当前话之前的相邻话"
# 0.7.12 方案 A：往前只补 1 话，与 reading_window 的 reading-1 对齐。
# 补 2 话会让 start_index-2 作为窗口外散落包落盘，目录灰底多亮一格且先灰。
assert 'math.min(1, start_index - 1)' in cache, "开书往前预取未按 1 话对齐保护窗口"
assert 'math.min(2, start_index - 1)' not in cache, "开书往前又回退成 2 话（窗口外散落包）"
# 0.6.271（#5）：按页预取只许补在「配置的前后窗口」里，不能顶掉按配置的预缓存
assert 'getSetting(self, "comic_chapters", "2")' in seg, "按页预取未读 comic_chapters 配置"
assert 'ctarget > index + c_batch' in seg, "按页预取下界未受配置约束"
assert 'ctarget < index - c_back' in seg, "按页预取上界未受配置约束"
assert 'c_batch < 1 then' in seg, "配置关闭预取时按页预取未被禁用"
assert 'local c_back = 1' in seg, "按页预取往前边界未按 1 话对齐保护窗口"
assert 'math.min(2, math.max(1, c_batch))' not in seg, "按页预取往前边界仍是旧 2 话口径"
print("comic_page_prefetch=1 comic_prev_on_open=1 front_window=1 config_window=1")
PY
[ "$?" -eq 0 ] || fail "漫画按页预取契约未通过"

case_finish
