#!/bin/bash
# TC-229 0.7.92：真机刷新黑帧/夜模式目录残页修复契约
# ① 目录打开/翻页/缓存行刷新不再直接请求 full：白天/夜间 e-ink 均用非闪 [partial] 强清底（夜间按设备映射 GC16 或 GL16_INV）；
# ② 墨水屏停用 partial→full 自动晋升与章节边界全刷，正文跨章后不再黑一帧；
# ③ 「更多」面板 0.8.98 起白天贴边/半屏取消全屏压暗（dim_backdrop=not flush），
#    [partial] 上屏仍不整屏反相；居中弹窗保持压暗；
# ④ 版本号推进到 0.7.92。
CASE_ID="229_0792_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-229 0.7.92 真机刷新黑帧/夜模式目录残页修复契约"

python3 - "$PLUGIN_SRC" <<'PY'
import subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta 不一致"

rp = read("uikit/repaint")
for token in (
    "function M.catalog_mode(dark)",
    "function M.night_panel_mode()",
    "function M.disable_auto_full_refresh()",
    "M.disable_auto_full_refresh()",
    "UIManager.FULL_REFRESH_COUNT = 0",
    'saveSetting("refresh_on_chapter_boundaries", false)',
):
    assert token in rp, "repaint 缺少 0.7.92 无黑闪契约: %s" % token

cv = read("book/catalog_view")
assert 'return "full", region' not in cv, "目录缓存行刷新仍直接请求 full"
assert 'return "full", list_region' not in cv, "目录翻页仍直接请求 full"
assert cv.count("Repaint.catalog_mode()") >= 2, "目录刷新未全部走 Repaint.catalog_mode"

cat = read("host/catalog")
assert "local mode = Repaint.catalog_mode(dark)" in cat, "目录打开未走 Repaint.catalog_mode"

mp = read("panels/more_panel")
assert "dim_backdrop = not flush" in mp, "贴边/半屏更多面板未按 flush 关闭压暗"
assert "dim_backdrop = true" not in mp, "更多面板仍固定全屏压暗"

for rel in ("uikit/repaint", "book/catalog_view",
            "host/catalog", "panels/more_panel"):
    p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                        "assert(loadfile([[%s]]))" % __import__("xread_contract").resolve_path(rel, root)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0792_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.92 静态契约未通过"

LUA_TEST="/tmp/xread_0792_catalog_mode_test.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local fake_eink, fake_night = false, false
package.preload["ui/uimanager"] = function() return { setDirty = function() end, _repaint = function() end } end
package.preload["xread.core.timer"] = function() return { after = function() return "t" end, cancel = function() end } end
package.preload["logger"] = function() return { info = function() end, dbg = function() end, warn = function() end } end
package.preload["ui/geometry"] = function() return { new = function(self, t) return t end } end
package.preload["xread.uikit.modal_geometry"] = function() return {} end
local function scoped_safe(fn, ...)
    if type(fn) ~= "function" then return false end
    local ok, a = pcall(fn, ...)
    if ok then return true, a end
    return false
end
package.preload["xread.core.err"] = function()
    return {
        scope = function() return { safe = scoped_safe, probe = function(fn, ...) return pcall(fn, ...) end } end,
        probe = function(m, o, fn, ...) return pcall(fn, ...) end,
        safe = function(fn, ...) return pcall(fn, ...) end,
    }
end
package.preload["device"] = function()
    return {
        hasEinkScreen = function() return fake_eink end,
        screen = setmetatable({}, { __index = function(_, k) if k == "night_mode" then return fake_night end end }),
    }
end
package.path = plugin_root .. "/?.lua;" .. package.path
local R = require("xread.uikit.repaint")
assert(R.catalog_mode() == "ui", "非墨水屏目录模式应为 ui")
fake_eink = true
fake_night = false
assert(R.catalog_mode() == "[partial]", "墨水屏白天目录模式应为 [partial]")
fake_night = true
assert(R.catalog_mode() == "[partial]", "墨水屏夜间目录模式应为非闪 [partial] 清底")
print("catalog_mode_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "目录刷新模式纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish