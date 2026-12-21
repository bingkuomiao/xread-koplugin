#!/bin/bash
# TC-60 0.6.229 确认框按钮顺序与本地删除契约
# 1) MessageBox.confirm 统一「忽略/取消在左、功能按钮在右」；
# 2) 本地书架删除框 sticky、按钮「移除」、可立即重开；
# 3) 升级提醒这类自定义双按钮框也把「稍后」放左边。
CASE_ID="60_ui_229_dialog_order"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-60 确认框按钮顺序契约"

python3 - "$PLUGIN_SRC" <<'PY'
import os, sys
plugin = sys.argv[1]
def read(rel):
    if rel.endswith("feature_quick_actions.lua"):
        qdir = os.path.join(plugin, "xread", "quick")
        return (open(os.path.join(plugin, rel), encoding="utf-8").read() + "\n"
                + "\n".join(open(os.path.join(qdir, f), encoding="utf-8").read()
                              for f in sorted(os.listdir(qdir))))
    return open(os.path.join(plugin, rel), encoding="utf-8").read()

mb = read("xread/panels/message_box.lua")
i_cancel = mb.index('text = opts.cancel_text or _("忽略")')
i_ok = mb.index('text = opts.ok_text or "确定"')
assert i_cancel < i_ok, "MessageBox.confirm 按钮顺序不是「忽略在左、功能按钮在右」"
assert "主操作（确定/删除/修改）在右" in mb, "确认框顺序注释未更新"

quick = read("xread/feature/feature_quick_actions.lua")
start = quick.index("function XRead:confirmDeleteLocalBook")
end = quick.index("function XRead:showReadingStats")
seg = quick[start:end]
assert 'ok_text = _("移除")' in seg, "本地删除按钮未统一为「移除」"
assert 'ok_text = _("删除")' not in seg, "本地删除按钮仍使用「删除」"
assert "移除本机的「%1」" in seg, "本地删除正文未统一为「移除」"
assert "dismissable = false" in seg and "sticky = true" in seg, "本地删除框未锁定为不可点外关闭"
assert "self._local_delete_box" in seg and "UIManager:isWidgetShown(prev)" in seg, "本地删除未按「框在屏」防重入"
assert "_local_delete_key" not in seg, "本地删除仍在用 2s 时间去重"

update = read("xread/menus/update.lua")
start = update.index("notice = MessageBox.show")
end = update.index("function XRead:quietUpdateCheck")
seg = update[start:end]
assert 'text = _("稍后")' in seg and 'text = _("更新")' in seg, "升级提醒缺少稍后/更新按钮"
assert seg.index('text = _("稍后")') < seg.index('text = _("更新")'), "升级提醒不是「稍后在左、更新在右」"

print("ui_229_dialog_order=1")
PY
[ "$?" -eq 0 ] || fail "0.6.229 按钮顺序静态契约未通过"

case_finish
