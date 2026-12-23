#!/bin/bash
# TC-248 0.8.21：目录直达不闪、目录页码放大、首页/更多子页/正文工具栏字号放大
CASE_ID="248_0811_catalog_direct_fonts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-248 0.8.21 目录直达与字号放大"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

ui = read("xread/reader/reader_toolbar_ui.lua")
assert '{ icon = "toc", label = _("目录"), direct = true' in ui, "目录入口未走 direct 直达"

tokens = read("xread/uikit/tokens.lua")
for needle in (
    '["catalog.pager"] = {"cfont", 14.2, 19.2, 11.4}',
    '["tip.title"] = {"cfont", 18.4, 23, nil}',
    '["tip.label"] = {"smallinfofont", 12.2, 16.8, nil}',
    '["toolbar.tab"] = {"cfont", 12.2, 16.2, 10.4}',
    '["toolbar.section"] = {"cfont", 15.8, 20.5, 13}',
    '["toolbar.menu_item"] = {"cfont", 12.8, 17, 11}',
):
    assert needle in tokens, "字号角色未放大: %s" % needle

pager = read("xread/uikit/pager.lua")
assert 'opts.page_big and Tokens.tf("catalog.pager")' in pager, "目录页码未接入放大字体"
cat = read("xread/book/catalog_view.lua")
assert "page_big = true" in cat, "目录页脚未启用大号页码"

pm = read("xread/panels/panel_metrics.lua")
for needle in ('Font:getFace("cfont", 24)', 'Font:getFace("cfont", 17)',
               'Font:getFace("cfont", 19)', 'Font:getFace("cfont", 18)'):
    assert needle in pm, "更多子页度量字号未放大: %s" % needle

for rel in ("xread/menus/cache.lua", "xread/menus/test.lua"):
    src = read(rel)
    assert 'SettingRows.segButton(Font:getFace("cfont", 17))' in src or \
        'face_seg = Font:getFace("cfont", 17)' in src, "分段按钮字号未放大: " + rel
upd_seg = read("xread/menus/update.lua") + read("xread/menus/update_about.lua") + read("xread/menus/boot_manage.lua")
assert 'SettingRows.segButton(Font:getFace("cfont", 17))' in upd_seg, "更新/开机管理分段按钮字号未放大"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/uikit/tokens.lua", "xread/uikit/pager.lua", "xread/book/catalog_view.lua",
            "xread/reader/reader_toolbar_ui.lua", "xread/panels/panel_metrics.lua",
            "xread/menus/cache.lua", "xread/menus/test.lua", "xread/menus/update.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0811_catalog_direct_fonts=1")
PY
[ "$?" -eq 0 ] || fail "0.8.21 目录直达与字号放大契约未通过"

case_finish