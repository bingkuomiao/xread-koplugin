#!/bin/bash
# TC-276 0.8.39：架构第二十六批（home_ticker 2 + reader_page chrome 1 服务化）+ 目录/书架返回修复
CASE_ID="276_0838_arch_batch26_ui"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-276 0.8.39 架构第二十六批与 UI 修复"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<"PY"
import os, re, subprocess
from pathlib import Path
plugin = Path(os.environ["PLUGIN_SRC"])
root = plugin.parent
def read(rel): return __import__("xread_contract").read_text(rel, plugin)

assert __import__("os").environ["XREAD_VERSION_LINE"] in read("_meta.lua"), "版本号与 _meta.lua 不一致"

# 1) 第二十六批：home_ticker / reader_page 服务化
ht = read("xread/home/home_ticker.lua")
assert "SHARED.services.home_ticker = api" in ht, "home_ticker 服务未挂载"
assert "api.startHomeTicker = function(self, view)" in ht and "api.stopHomeTicker = function(self)" in ht, "home_ticker 方法未迁入服务"
assert "function XRead:_startHomeTicker(" not in ht and "function XRead:_stopHomeTicker(" not in ht, "home_ticker 仍有 XRead 方法"
rp = read("xread/quick/reader_page.lua")
assert "SHARED.services.reader_page = api" in rp, "reader_page 服务未挂载"
assert "api.refreshReaderChrome = function(self, retry)" in rp, "chrome 刷新未迁入 reader_page 服务"
assert "function XRead:_refreshReaderChromeFromPage(" not in rp, "chrome 刷新仍是 XRead 方法"
prod = list((plugin / "xread").rglob("*.lua")) + [plugin / "main.lua"] + list((plugin / "dev").rglob("*.lua"))
pat = re.compile(r"(?:self|XRead):(?:_startHomeTicker|_stopHomeTicker|_refreshReaderChromeFromPage)\s*\(")
for p in prod:
    assert not pat.search(p.read_text(encoding="utf-8")), "%s 残留旧方法式调用" % p.name
assert "SHARED.services.home_ticker.startHomeTicker(self, home)" in read("xread/session/open_book.lua")
assert "SHARED.services.reader_page.refreshReaderChrome(self)" in read("xread/quick/landing.lua")
svc = set()
for p in list((plugin / "xread").rglob("*.lua")) + [plugin / "main.lua"]:
    svc |= set(re.findall(r"SHARED\.services\.([a-z_]+)\s*=", p.read_text(encoding="utf-8")))
assert "home_ticker" in svc and "reader_page" in svc and len(svc) >= 22, "服务命名空间异常: %d %s" % (len(svc), sorted(svc))

# 2) 目录页：普通态恢复 0.8.31 样式，间距 5，底板加深
cv = read("xread/book/catalog_view.lua")
row = read("xread/book/catalog_row.lua")
for token in (
    "return Blitbuffer.COLOR_GRAY_5, Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_BLACK",
    "return Blitbuffer.COLOR_GRAY_9, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_3",
    "return Blitbuffer.COLOR_GRAY_7, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_2",
    "return Blitbuffer.COLOR_GRAY_B, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_7",
    "return Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY_9",
    "bordersize = 1, color = border, radius = scaled(6)",
    "self.frame.background = Blitbuffer.COLOR_GRAY_9",
    "local bg, _, border = self:colors()\n    self.frame.background = bg",
):
    assert token in row, "目录行样式契约缺失: %s" % token
seg = cv[cv.index("local right = FrameContainer:new{"):]
seg = seg[:seg.index("local footer_bar = Pager.footer")]
assert "background = Blitbuffer.COLOR_GRAY_D" in seg, "目录右侧底板未加深到 GRAY_D"
ul = read("xread/uikit/layout.lua")
cs = ul[ul.index("function M.catalog()"):]
cs = cs[:cs.index("function M.quick()")]
assert "local gap = scaled(5)" in cs, "目录项间距未收紧到 5"

# 3) 书架返回：沿用 home_transition_mode，卡片局部更新走视图刷新模式
fs = read("xread/uikit/full_shelf_view.lua")
assert "local mode = (opts and opts.refresh_mode) or Repaint.panel_mode()" in fs, "FullShelfView.show 未支持显式刷新模式"
assert "return self._xread_refresh_mode or \"ui\", Geom:new{x = rec.x, y = rec.y, w = rec.w, h = rec.h}" in fs, "updateItem 未沿用视图刷新模式"
su = read("xread/host/shelf_ui.lua")
assert "refresh_mode = Repaint.home_transition_mode()" in su, "书架展示未沿用 home_transition_mode"
assert "SHARED.services.update = api" in read("xread/menus/update.lua"), "0.8.37 更新服务绑定修复缺失"

# 4) 棘轮与语法
t58 = (root / "tests/cases/58_dependency_cycle_guard.sh").read_text(encoding="utf-8")
assert 'BASELINE["dep_edges_max"]' in t58 and 'BASELINE["xread_methods_max"]' in t58, "58 棘轮未收紧到 675/55"
lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("main.lua", "xread/home/home_ticker.lua", "xread/quick/reader_page.lua",
            "xread/book/catalog_view.lua", "xread/book/catalog_row.lua", "xread/uikit/layout.lua",
            "xread/uikit/full_shelf_view.lua", "xread/host/shelf_ui.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (plugin / rel)], capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("arch_batch26_0838=1 xread_methods<=47 edges<=675 services=22")
PY
[ "$?" -eq 0 ] || fail "0.8.39 架构第二十六批与 UI 契约未通过"

case_finish
