#!/bin/bash
# TC-104 漫画开书后页脚补画（0.6.223 引入，0.6.259 改到新模块）
# 现场日志：漫画 19 话打开 footer_page 已生成 "12 / 12"，但整段没有 footer_paint；
#          CBZ 图片文档开书落在最后一页，不触发 PageUpdate，页脚像素没落地。
# 0.6.257 起页脚五方法下沉到 xread/reader/reader_footer.lua，本用例随之改到新落点。
# 验收：openIt 调度补画；补画走 updateFooterText(true) + footer 区域 dirty；尊重页尾开关。
CASE_ID="104_comic_footer_paint"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-104 漫画开书页脚补画"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
# 0.7.2：cache 域已拆成 feature/cache/*，统一合并读取（见 tests/lib/plugin_text.py）
sys.path.insert(0, str(root.parent / "tests" / "lib"))
from plugin_text import cache_domain

footer = (__import__("xread_contract").resolve_path("xread/reader/reader_footer.lua", root)).read_text(encoding="utf-8")
assert "function M.forceComicFooterPaint(self, reason)" in footer, "缺少漫画页脚补画方法"
force = footer[footer.find("function M.forceComicFooterPaint"):]
force = force[:force.find("function M.scheduleComicFooterPaint")]
assert "footer:updateFooterText(true)" in force, "补画没有 force 重绘页脚"
assert 'Repaint.setDirty(footer, "ui", footer_region(footer))' in force, "补画缺少 footer 区域 dirty"
assert "is_comic" in force, "补画未限定漫画文档"
assert 'getSetting(self, "reader_footer", "1") == "0"' in force, "补画没有尊重页尾页码关闭设置"

sched = footer[footer.find("function M.scheduleComicFooterPaint"):]
assert "self._comic_footer_paint_gen" in sched, "补画调度没有代次保护"
assert "{ 1.3, 2.6 }" in sched, "补画两拍时点不对"
# 0.7.21（P1）：页脚签名去重——同内容同签名的后续拍跳过重画
assert "_comic_footer_paint_sig" in force, "forceComicFooterPaint 缺少页脚内容签名"
assert "why=unchanged" in force, "forceComicFooterPaint 缺少签名未变跳过日志"
assert "_comic_footer_paint_sig" in sched, "scheduleComicFooterPaint 未清空签名"

cache = cache_domain(root)
assert 'Footer.scheduleComicFooterPaint(self, "comic_open")' in cache, "openIt 没有触发漫画页脚补画"
print("comic_footer_paint=1")
PY
[ "$?" -eq 0 ] || fail "漫画页脚补画契约未通过"

out=$(/opt/koreader/lib/koreader/luajit -e "local fn,e=loadfile([[$PLUGIN_SRC/xread/reader/reader_footer.lua]]); print(fn and 'OK' or e)" 2>&1)
[ "$out" = "OK" ] || fail "reader_footer.lua: $out"

case_finish
