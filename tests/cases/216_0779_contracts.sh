#!/bin/bash
# TC-216 0.7.79 契约：诊断包附带 KOReader crash.log、壁纸行样式、网络弹窗关闭统一
# ① diag.lua 导出前复制 crash.log（多候选路径、尾部截断、找不到写占位）并纳入 log/crash.log。
# ② 插件管理页屏保壁纸行：左「后端壁纸文件」(无括号) + 右「同步」按钮。
# ③ InfoPanel on_close(dialog) 业务自关，组件层兜底已移除；wifi_info 传入自关 on_close。
# ④ 版本号推进到 0.7.79。
CASE_ID="216_0779_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-216 0.7.79 crash日志入诊断包与交互统一契约"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

diag = read("xread/core/diag.lua")
assert "function Diag.copyCrashLog(plugin)" in diag, "缺少 crash.log 复制函数"
assert "crashLogCandidates(plugin)" in diag and "koreaderDirFromPlugin" in diag, "缺少多候选 crash.log 路径探测"
assert 'log/crash.log' in diag and "MAX_CRASH" in diag, "crash.log 未纳入诊断包或缺少大小上限"
assert "(no KOReader crash.log found)" in diag, "找不到 crash.log 时缺少占位说明"
assert "Diag.copyCrashLog(plugin)" in diag, "Diag.export 未调用 crash.log 复制"

update = read("xread/menus/update.lua")
bootm = read("xread/menus/boot_manage.lua")
boot = bootm[bootm.index("function M.show(self)"):]
assert 'local wall_label = _("后端壁纸文件")' in boot, "壁纸标签不是纯文本「后端壁纸文件」"
assert "本机 %d 张" not in boot and "从服务器同步壁纸" not in boot, "壁纸行残留旧文案/括号数量"
assert "Button:new" in boot and 'text = _("同步")' in boot, "壁纸行缺少右侧「同步」按钮"
assert "SHARED.services.menu_entries.syncWallpapers(self)" in boot, "同步按钮未触发 syncWallpapers"

info = read("xread/panels/info_panel.lua")
show = info[info.index("function InfoPanel:show()"):info.index("function InfoPanel:row(")]
assert "if on_close then on_close(dialog) end" in show, "on_close 未以 dialog 参数调用"
assert "UIManager:isWidgetShown(dialog)" not in show, "InfoPanel 组件层兜底未移除"
assert 'local UIManager = require("ui/uimanager")' not in info, "InfoPanel 残留无用的 UIManager require"

wifi = read("xread/panels/wifi_info.lua")
assert "on_close = function(d)" in wifi and "Repaint.close(d)" in wifi, "我的网络弹窗未走业务自关"

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/core/diag.lua", "xread/menus/update.lua", "xread/menus/boot_manage.lua", "xread/panels/info_panel.lua",
            "xread/panels/wifi_info.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)

print("0779_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.79 契约未通过"

case_finish
