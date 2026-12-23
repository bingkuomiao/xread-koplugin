#!/bin/bash
# TC-237 0.7.110：设置/缓存/表单/插件管理/书架管理/书内设置按钮原地刷新，不再关闭重开整张面板
CASE_ID="237_0799_inplace_panel_refresh"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-237 0.7.110 六处面板按钮原地刷新"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

settings = read("xread/menus/settings.lua")
for token in ("address_row:setValue", "port_row:setValue", "nickname_row:setValue",
              "username_row:setValue", "password_row:setValue",
              "page_rows_by_key", "rr:setSelected(hit)", "repaintDialog()"):
    assert token in settings, "设置页缺少原地刷新契约: %s" % token
assert "self:showSettings()" not in settings, "设置页仍有刷新关闭重开路径"
assert 'Repaint.setDirty("all", Repaint.panel_mode())' not in settings, "设置页仍整屏标脏"

cache = read("xread/menus/cache.lua")
for token in ("setDepthActive", "depth_btns[key] = btn", "setQuotaActive",
              "opt_btns[mb_v] = btn", "setSegActive", "seg_btns[k] = btn"):
    assert token in cache, "缓存管理缺少原地刷新契约: %s" % token
assert "if dialog then Repaint.close(dialog) end" not in cache, "缓存管理仍关闭重开面板"
assert "UIManager:setDirty(dialog or \"all\", \"ui\")" not in cache, "缓存管理仍用 ui 标脏"
assert cache.count('Repaint.setDirty(dialog or "all", Repaint.panel_mode())') == 2, \
    "缓存管理原有两处原地改字契约被破坏"

form = read("xread/panels/form_panel.lua")
for token in ("function FieldRow:setValue(value)", "self.value_widget = value_w",
              "local rows_by_key = {}", "rows_by_key[f.key] = row",
              "row:setValue(shownFor(field))", "Repaint.setDirty(dialog or \"all\", Repaint.panel_mode())"):
    assert token in form, "表单面板缺少原地刷新契约: %s" % token
assert "if dialog then Repaint.close(dialog) end" not in form, "表单面板仍关闭重开"
assert "Repaint.setDirty(\"all\", Repaint.panel_mode())\n        if opts.reopen" not in form, \
    "表单面板刷新仍强制整屏标脏重开"

upd = read("xread/menus/update.lua") + "\n" + read("xread/menus/boot_manage.lua")
for token in ("local items, boot_rows, boot_labels = {}, {}, {}",
              "rr:setLabel((hit and \"● \" or \"○ \") .. boot_labels[k])",
              "local layout_items, layout_rows, layout_labels, layout_descs = {}, {}, {}, {}",
              "rr:setLabel((hit and \"● \" or \"○ \") .. layout_labels[k])",
              "cur_idle = next_idle", "idle_row:setValue(idle_text(cur_idle))",
              "cover_row:setValue(cover_on_now and _(\"开启\") or _(\"关闭\"))",
              "SHARED.services.boot.refreshHomeForShelfLayout(self)", "refreshBootManage()",
              "Repaint.setDirty(dialog, Repaint.panel_mode())"):
    assert token in upd, "插件管理缺少原地刷新契约: %s" % token
assert "self:showBootManage()" not in upd, "插件管理仍关闭重开面板"
assert "if dialog then Repaint.close(dialog) end" not in upd, "刷新回调仍关闭插件管理"

server = read("xread/menus/server.lua")
for token in ("function BookRow:setChecked(checked)", "self.mark_widget = mark",
              "self.mark_widget:setText(self.checked and _(\"☑\") or _(\"☐\"))",
              "local function fillPage(new_page)", "rows:clear()", "rows:resetLayout()",
              "row:setChecked(selected[url] == true)", "updateHint()",
              "Repaint.setDirty(dialog, Repaint.panel_mode())"):
    assert token in server, "书架管理缺少原地刷新契约: %s" % token
assert "api._showShelfManageDialog(self, books, selected, new_page or page)" not in server \
    and "self:_showShelfManageDialog(books, selected, new_page or page)" not in server, \
    "书架管理勾选/翻页仍整页重建"

bset = read("xread/panels/book_settings_panel.lua")
for token in ("local now = on_tap()", "r:setValue(now and _(\"开\") or _(\"关\"))",
              "font_face_row:setValue", "font_size_row:setValue",
              "local function repaintDialog()", "Repaint.setDirty(dialog or \"all\", Repaint.panel_mode())"):
    assert token in bset, "书内设置缺少原地刷新契约: %s" % token
assert "self:showBookSettingsPanel()" not in bset, "书内设置仍关闭重开"
assert "refreshDialog" not in bset, "书内设置仍残留关闭重开刷新函数"

mb = read("xread/panels/menu_builder.lua")
for token in ("self.label_widget = label_tw", "function ParamRow:setLabel(label)",
              "function ParamRow:setSelected(selected)",
              "frame.background = self.selected and Blitbuffer.COLOR_GRAY_D or Blitbuffer.COLOR_WHITE"):
    assert token in mb, "ParamRow 缺少原地更新标签/选中态能力: %s" % token

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/menus/settings.lua", "xread/menus/cache.lua", "xread/panels/form_panel.lua", "xread/menus/boot_manage.lua",
            "xread/menus/update.lua", "xread/menus/server.lua",
            "xread/panels/book_settings_panel.lua", "xread/panels/menu_builder.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0799_inplace_panels=1")
PY
[ "$?" -eq 0 ] || fail "0.7.110 六处面板原地刷新静态契约未通过"

log "  VERDICT: PASS"
case_finish