#!/bin/bash
# TC-147 0.6.276：首页=书架第 0 页、末页右键不环回、漫画「话」、关书进度收口
CASE_ID="147_276_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-147 0.6.276 翻页语义与漫画单位契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel):
    if rel.endswith("feature_quick_actions.lua"):
        qdir = __import__("xread_contract").resolve_path("xread/quick", root)
        return (__import__("xread_contract").read_text(rel, root) + "\n"
                + "\n".join(p.read_text(encoding="utf-8") for p in sorted(qdir.glob("*.lua"))))
    return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
ver = meta.split('version = "')[1].split('"')[0]
assert tuple(int(x) for x in ver.split(".")) >= (0, 6, 276), f"版本号低于 0.6.276：{ver}"

# ---------- ① 首页 = 第 0 页：左灰右亮，左滑不做事，PgBack 不动作 ----------
# 0.6.282：首页拆成 cards/layout/events 三层，页脚与手势分别落在 layout/events
view = (read("xread/home/home_view.lua") + read("xread/home/layout.lua")
        + read("xread/home/events.lua"))
assert view.count("can_prev = false, can_next = true") == 2, \
    "首页两处页脚没有都按「第 0 页」配置（左灰右亮）"
assert "wrap = true" not in view, "首页页脚仍在用环形全亮"
# 0.6.279：显式覆盖逻辑已收口到 pager.lua（首页 page_footer 只是转发）
pager = read("xread/uikit/pager.lua")
assert "opts.can_prev ~= nil" in pager and "opts.can_next ~= nil" in pager, \
    "分页条不支持显式覆盖左右可用性"
assert "Pager.footer(" in view, "首页 page_footer 没有走 pager.lua"
i = view.index('if ges.direction=="east" then return true end')
assert 'self.opts.on_shelf_page(-1)' not in view[i - 200:i + 200], \
    "首页向左滑仍在跳书架末页"

home = read("xread/home/home_screen.lua")
assert 'self:showBookshelf("last"' not in home, "首页左箭头仍在跳书架末页"
assert '"no_prev_page"' in home, "首页没有上一页时未走静默分支"

# ---------- ② 书架：末页右键不环回，只能左键退回第 0 页 ----------
shelf = read("xread/uikit/full_shelf_view.lua")
assert "已经是末页，右键/向左滑都没有下一页" in shelf, "末页右键仍会环回首页"
seg = shelf.split("function GridShelfWidget:_next()")[1][:260]
assert "_go_home()" not in seg, "_next 末页仍在调 _go_home"
assert "return true" in seg, "_next 末页未做成静默吞掉"
assert "(self.page < self.pages or self.opts.on_swipe_back)" not in shelf, \
    "末页右箭头仍在按 on_swipe_back 点亮"
assert "if self.page > 1 then return self:_change_page(-1) end" in shelf, \
    "书架上一页逻辑被改动"
# 本地书架与我的书架同源，回调都必须回首页（第 0 页）
qa = read("xread/feature/feature_quick_actions.lua")
assert qa.count("on_swipe_back = function()") >= 1 and "self._local_back" in qa, \
    "本地书架退回首页回调丢失"
# 0.6.279：旧版书架（shelf_grid.lua / showShelfGrid）已删除，只剩 miui 整页书架一条路
assert not __import__("xread_contract").resolve_path("xread/shelf_grid.lua", root).exists(), "旧版书架文件仍在包里"
cp = read("xread/cache/cover_pipeline.lua")
assert "function XRead:showShelfGrid" not in cp, "showShelfGrid 入口未删除"
assert "XREAD_SHELF_LEGACY" not in read("xread/book/bookshelf_view.lua"), "旧版回退开关仍在"

# ---------- ③ 漫画单位「话」----------
cat = read("xread/book/catalog_view.lua")
assert "function CatalogView.countLabel(total, is_comic)" in cat, "缺少统一的章节计数文案"
assert "共 %1 话" in cat and "共 %1 章" in cat, "计数文案没有话/章两套"
assert "LocalUtil.isComic(self.book)" in cat, "目录页头未按漫画判定取单位"
# 0.6.281：hero 数据组装已从 main.lua 抽到 miui/hero_info.lua
hero_info = read("xread/home/hero_info.lua")
assert "local hero_comic = LocalUtil.isComic(hero_book)" in hero_info, "首页卡片未判定漫画"
assert 'T(hero_comic and _("第 %1 话") or _("第 %1 章")' in hero_info, "首页卡片仍在写死「章」"
# 0.6.297 起总数走 CatalogView.totalNo 归一（排除无编号条目），再交给 countLabel
assert "CatalogView.countLabel(chap_total, hero_comic)" in hero_info, "首页卡片共 N 章未走统一文案"

# ---------- ④ 关书进度收口：写缓存必须早于重建首页/书架 ----------
assert "api._commitReadProgress = function(self)" in qa, "缺少统一的进度落盘入口"
i_shelf = qa.index("api.closeBookToShelf = function(self)")
i_commit_shelf = qa.index("api._commitReadProgress(self)", i_shelf)
i_tick = qa.index("UIManager:nextTick(function()", i_shelf)
assert i_commit_shelf < i_tick, "回书架时进度落盘晚于重建书架"
i_home = qa.index("local function do_return_home()")
i_commit_home = qa.index("api._commitReadProgress(self)", i_home)
i_show = qa.index("SHARED.services.home.showHome(self, self._home_shelf_page or 1)", i_home)
assert i_commit_home < i_show, "回首页时进度落盘晚于 showHome（卡片会落后一章）"
i_close = qa.index("function XRead:onCloseDocument()")
assert "api._commitReadProgress(self)" in qa[i_close:i_close + 6000], \
    "onCloseDocument 没有兜底落盘"
# 0.7.58：qa 会拼接 quick/*.lua；reading_ops.lua 的手动「同步进度」是独立用户动作，
# 由 51/188 单独守护。这里只约束关书/回首页收口文件 close.lua 内不得再出现第二条落盘路径。
close_qa = read("xread/quick/close.lua")
assert close_qa.count("updateShelfProgress(") == 1, "关书进度写入仍有第二条路径（应收口到 _commitReadProgress）"

print("contracts_276=1")
PY
[ "$?" -eq 0 ] || fail "0.6.276 静态契约未通过"

# 运行时：书架末页右键停在本页（115 的翻页单元已覆盖同一条链路，这里再单独确认一次）
EMU_TIMEOUT=340 emu_start "home" "shelf_swipe_back_unit"
emu_wait_mark "mode=home done" 180
emu_wait_mark "flow=shelf_swipe_back_unit done" 120 || true
emu_settle 3
assert_no_fatal
line=$(grep -m1 'shelf_swipe_back_unit' "$EMU_LOG" 2>/dev/null)
[ -n "$line" ] || fail "没有 shelf_swipe_back_unit 标记"
log "  $line"
echo "$line" | grep -q 'verdict=PASS' || fail "书架翻页单元自判不是 PASS"
echo "$line" | grep -q 'backsN=2' || fail "末页左滑仍在回首页"
echo "$line" | grep -q 'backsPrev=3' || fail "第 1 页左箭头未回首页"

case_finish
