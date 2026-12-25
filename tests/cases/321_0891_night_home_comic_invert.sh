#!/bin/bash
# TC-321 0.8.91：夜间正文返回首页残缺/残影 + 夜间漫画图片反色
CASE_ID="321_0891_night_home_comic_invert"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-321 0.8.91 夜间回首页清残影与漫画夜间不反色"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(rel): return C.read_text(rel, plugin)

assert os.environ["XREAD_VERSION_LINE"] in read("_meta"), "版本号与 _meta 不一致"

# 1) 夜间回首页：e-ink 稳态夜间也走 full，避免整屏 partial 残留正文旧字
rp = read("uikit/repaint")
assert "if night or changed then return M.full_mode() end" in rp, "夜间回首页未强制 full 清残影"
assert "if night or changed then return M.full_mode() end" not in rp or "return M.transition_mode()" in rp, "日间非切换刷新模式丢失"

# 2) 漫画（CBZ/mupdf）夜间预反色一次，让屏幕级反色翻回原图；正文不受影响
night = read("reader/reader_night")
for token in (
    "function M.applyComicNightMode(self)",
    'local file = tostring(doc.file or ""):lower()',
    'if file:sub(-4) ~= ".cbz" then return false end',
    "local target = M.globalNightOn() and 1 or 0",
    "if doc.configurable.nightmode_document ~= target then",
    "doc.configurable.nightmode_document = target",
    "if doc.resetCallCache then doc:resetCallCache() end",
    "M.applyComicNightMode(self)",
):
    assert token in night, "漫画夜间文档反色契约缺失: %s" % token

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("uikit/repaint", "reader/reader_night"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % C.resolve_path(rel, plugin)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0891_night_home_comic_static=1")
PY
[ "$?" -eq 0 ] || fail "0.8.91 夜间回首页/漫画反色静态契约未通过"

LUA_TEST="/tmp/xread_0891_comic_night.lua"
cat > "$LUA_TEST" <<'LUA'
local plugin_root = assert(arg[1])
local ui_state = { night = false, doc = nil, ui = nil }
package.preload["xread.core.context"] = function()
    return { current = function() return ui_state.ui end }
end
package.preload["xread.core.autotest"] = function()
    return { enabled = function() return false end, log = function() end }
end
package.preload["xread.uikit.repaint"] = function() return {} end
package.preload["ui/uimanager"] = function() return { setDirty = function() end } end
package.preload["device"] = function()
    return { screen = { night_mode = false } }
end
package.preload["xread.core.err"] = function()
    return { scope = function() return { safe = function(fn, ...)
        local ok, a = pcall(fn, ...)
        if ok then return true, a end
        return false
    end } end }
end
package.preload["xread.reader.reader_footer"] = function() return {} end
package.preload["xread.core.shared"] = function() return { session = { get = function() end } } end
package.preload["ffi/blitbuffer"] = function() return { COLOR_BLACK = 0, COLOR_WHITE = 1 } end
package.preload["gettext"] = function() return function(s) return s end end
package.path = plugin_root .. "/?.lua;" .. package.path

local Night = require("xread.reader.reader_night")
local calls = 0
local doc = {
    file = "/root/xread_books/book_1.cbz",
    configurable = { nightmode_document = 0 },
    resetCallCache = function() calls = calls + 1 end,
}
ui_state.ui = { document = doc }

-- 夜晚：CBZ 文档必须预反色一次，抵消全局反色 => 漫画保持原图
ui_state.night = true
Night.globalNightOn = function() return true end
assert(Night.applyComicNightMode({}) == true, "CBZ 未进入漫画夜间文档反色分支")
assert(doc.configurable.nightmode_document == 1, "夜间漫画 nightmode_document 应为 1")
assert(calls >= 1, "切换文档反色后应清调用缓存")
-- 白天：恢复回 0
Night.globalNightOn = function() return false end
assert(Night.applyComicNightMode({}) == true, "白天 CBZ 应正常复位")
assert(doc.configurable.nightmode_document == 0, "白天漫画 nightmode_document 应复位为 0")
-- 非 CBZ（正文 HTML）不得修改文档反色配置
local text_doc = { file = "/root/xread_books/book_1.html", configurable = { nightmode_document = 0 } }
ui_state.ui = { document = text_doc }
Night.globalNightOn = function() return true end
assert(Night.applyComicNightMode({}) == false, "正文文档不应进入漫画反色分支")
assert(text_doc.configurable.nightmode_document == 0, "正文文档配置被误改")
print("comic_night_unit=1")
LUA
/opt/koreader/lib/koreader/luajit "$LUA_TEST" "$PLUGIN_SRC" || fail "漫画夜间文档反色纯 Lua 单测未通过"
[ -f "$LUA_TEST" ] && rm -f "$LUA_TEST"

case_finish