#!/bin/bash
# TC-395 0.8.175：删除书籍文案统一为“删除”，白天删书后原地刷新书架避免整页闪烁
CASE_ID="395_08175_delete_wording_and_shelf_flash"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-395 删除书籍文案与书架原地刷新"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
rm = C.read_text("feature/cache/remove", plugin)
for token in (
    'msg = T(_("删除「%1」？"), book.name or "")',
    'ok_text = _("删除")',
    'title = _("删除失败")',
    'SHARED.services.feedback.showInfo(self, _("删除失败"))',
):
    assert token in rm, "删除书籍主流程缺少统一文案: " + token
for bad in ('移除「%1」？', 'ok_text = _("移除")', "移除失败"):
    assert bad not in rm, "删除书籍主流程仍残留旧文案: " + bad

local_books = C.read_text("quick/local_books", plugin)
for token in (
    'msg = T(_("删除本机的「%1」？"), name)',
    'ok_text = _("删除")',
    "view:updateBooks(miui_books)",
):
    assert token in local_books, "本地书架删除弹窗或原地刷新缺失: " + token
for bad in ('移除本机的「%1」？', 'ok_text = _("移除")'):
    assert bad not in local_books, "本地书架弹窗仍残留“移除”: " + bad

cache_ops = C.read_text("feature/cache/cache_ops", plugin)
assert 'title = _("选择要删除的书")' in cache_ops, "选择删除书籍菜单标题未改为删除"
assert "选择要移除的书" not in cache_ops, "选择删除书籍菜单仍为旧文案"
server = C.read_text("menus/server", plugin)
assert 'note = _("服务器上的书、缓存和进度都会删除，无法撤销。")' in server, "批量删除说明未统一为删除"
assert "服务器上的书、缓存和进度都会移除" not in server, "批量删除说明仍残留移除"

assert "SHARED.services.shelf.refreshMiuiShelfGrid(self, books, self._shelf_page or 1)" in rm, "删书后仍重建整页书架"
assert "SHARED.services.shelf.showBookshelf(self, self._shelf_page or 1, books)" not in rm, "删书后仍调用 showBookshelf 关闭重建书架"

shelf_ui = C.read_text("host/shelf_ui", plugin)
assert "function api.refreshMiuiShelfGrid(self, books, page, cover_paths)" in shelf_ui, "缺少书架原地刷新入口"
assert "local ok = view:updateBooks(miui_books, pg)" in shelf_ui, "书架原地刷新未更新现有视图"
assert "state.books, state.miui_books, state.mode, state.last_page" in shelf_ui, "书架原地刷新未同步分页/封面状态"

view = C.read_text("uikit/full_shelf_view", plugin)
assert "function GridShelfWidget:updateBooks(books, page)" in view, "书架视图缺少 updateBooks 原地更新能力"
assert "Repaint.setDirty(self, \"ui\", self.dimen)" in view, "删书原地刷新未使用普通 ui 波形"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("feature/cache/remove", "feature/cache/cache_ops", "menus/server", "quick/local_books", "host/shelf_ui", "uikit/full_shelf_view"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, plugin)], capture_output=True, text=True)
    assert p.returncode == 0, f"语法错误 {rel}: {p.stderr}"

print("delete_wording_and_shelf_flash=PASS")
PY
[ "$?" -eq 0 ] || fail "删除书籍文案与书架原地刷新静态契约未通过"

echo "PASS: TC-395 delete wording and in-place shelf refresh"
