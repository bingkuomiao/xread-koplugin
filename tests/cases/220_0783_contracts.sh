#!/bin/bash
# TC-220 0.7.86：
# ① 插件管理「同步」按钮严格镜像：下载后删除本地 wallpaper 目录中不在远端图片
#    清单里的旧图片/文件/子目录，结果回传 removed 数量并在完成提示中展示。
# ② 顶栏电池图标按实际电量分 5 档（4/3/2/1/0 条竖线，对应 >75% / 51~75% / 26~50% / 1~25% / 0%），
#    首页与正文顶栏同源；电量跨档时首页 header 与正文工具栏原地换图标。
# ③ 模拟器实跑：100% / 75% / 50% / 25% / 0% 首页电池图标档位正确，updateHeader 100→75 即时切档。
# ④ 版本号推进到 0.7.88。
CASE_ID="220_0783_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-220 0.7.86 壁纸严格镜像与电池分档图标回归"

python3 - "$PLUGIN_SRC" <<'PY'
import re, subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

meta = read("_meta.lua")
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

# 1) 壁纸同步严格镜像
sync = read("xread/menus/wallpaper_sync.lua")
assert "local function removePath(p)" in sync, "缺少递归删除函数 removePath"
assert "removePath(path)" in sync, "同步清理未调用 removePath"
assert "result.removed = result.removed + 1" in sync, "未统计删除数量 removed"
assert "result.removed_names" in sync, "未记录被删除条目 removed_names"
assert "not keep[name]" in sync, "未按远端清单筛选本地多余条目"
assert "for name in lfs.dir(dir)" in sync, "未遍历本地壁纸目录执行镜像清理"
assert "removePath(p .. \"/\" .. name)" in sync, "子目录未递归清理"

update = read("xread/menus/update.lua")
panel = update + read("xread/menus/boot_manage.lua")
wallpaper = read("xread/menus/update_wallpaper.lua")
assert "删除 %3 张" in wallpaper and "删除多余 %3 个" not in wallpaper, "同步完成提示未改为删除 N 张"
assert "tostring(result.removed or 0)" in wallpaper, "完成提示未读取 removed"
assert "并删除本机多余文件" in panel, "插件管理页说明未同步严格镜像语义"

# 2) 电池分档图标资源
for level in range(5):
    svg = read(f"resources/icons/xread/battery-{level}.svg")
    bars = len(re.findall(r'd="M[\d.]+ 10v4"', svg))
    assert bars == level, f"battery-{level}.svg 竖线数量 {bars} != {level}"
b0 = read("resources/icons/xread/battery.svg")
assert len(re.findall(r'd="M[\d.]+ 10v4"', b0)) == 4, "battery.svg 兜底应改为四条竖线"

# 3) 图标档位映射与三处接入
icon = read("xread/uikit/icon_registry.lua")
assert "function Registry.batteryLevel(value)" in icon, "缺少 batteryLevel"
assert "function Registry.batteryKey(value)" in icon, "缺少 batteryKey"
assert "pct <= 25" in icon and "pct <= 50" in icon and "pct <= 75" in icon, "25%/50%/75% 分档阈值缺失"
assert "battery-0" in icon or '"battery-" .. tostring(level)' in icon, "未映射到 battery-N 图标"

layout = read("xread/home/layout.lua")
assert "IconRegistry.batteryKey(battery)" in layout, "首页 header 未按电量选图标"
assert "Ui.icon(battery_icon_key" in layout, "首页 header 未使用 battery_icon_key"
assert "_header_battery_icon_key=battery_icon_key" in layout, "首页未记录电池图标档位"

hv = read("xread/home/home_view.lua") + read("xread/home/home_view_refresh.lua")
assert "battery_icon_changed" in hv, "首页电量跨档未触发布局重建"
assert "IconRegistry.batteryKey(value)" in hv, "updateHeader 未计算新档位"

tb = read("xread/uikit/reader_toolbar.lua") + read("xread/uikit/reader_toolbar_content.lua")
assert "IconRegistry.batteryKey(header.battery_label or \"\")" in tb, "正文顶栏未按电量选图标"
assert tb.count('icon_ref_key = "battery"') == 2, "正文两条状态栏分支未都挂电池图标引用"
assert "Ui.set_icon(battery_ref.widget,key,battery_ref.size" in tb, "正文电量跨档未原地替换图标"

ui = read("xread/uikit/ui_components.lua")
assert "function Ui.set_icon(align_widget, value, size, opts)" in ui, "缺少 Ui.set_icon 原地替换图标"

lj = "/opt/koreader/lib/koreader/luajit"
for rel in ("xread/menus/wallpaper_sync.lua", "xread/menus/update.lua",
            "xread/uikit/icon_registry.lua", "xread/uikit/ui_components.lua",
            "xread/home/layout.lua", "xread/home/home_view.lua",
            "xread/uikit/reader_toolbar.lua", "dev/autotest_home_flow.lua", "_meta.lua"):
    p = subprocess.run([lj, "-e", "assert(loadfile([[%s]]))" % (root / rel)],
                       capture_output=True, text=True)
    assert p.returncode == 0, "语法错误 %s: %s" % (rel, p.stderr)
print("0783_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.86 静态契约未通过"

# 运行时单测：壁纸严格镜像清理 + 电池档位映射 + Ui.set_icon
TMPDIR_WP=$(mktemp -d /tmp/xread_wp_mirror_XXXXXX)
mkdir -p "$TMPDIR_WP/xread/wallpaper/nested"
printf 'KEEP' > "$TMPDIR_WP/xread/wallpaper/keep.png"
printf 'OLD' > "$TMPDIR_WP/xread/wallpaper/stale.jpg"
printf 'TXT' > "$TMPDIR_WP/xread/wallpaper/note.txt"
printf 'NEST' > "$TMPDIR_WP/xread/wallpaper/nested/old.png"
TMP_LUA=$(mktemp /tmp/xread_0783_unit_XXXXXX.lua)
cat >"$TMP_LUA" <<'LUA'
package.cpath = "/opt/koreader/lib/koreader/?.so;" .. package.cpath
package.path = os.getenv("XREAD_LUA_PATH") .. "/?.lua;/opt/koreader/lib/koreader/?.lua;/opt/koreader/lib/koreader/common/?.lua;" .. package.path
package.loaded["logger"] = { warn = function() end, info = function() end, dbg = function() end }

-- A. 壁纸严格镜像（stub Net 为本地远端目录）
local tmp = os.getenv("XR_WP_TMP")
package.loaded["datastorage"] = { getDataDir = function() return tmp end }
local remote = { ["keep.png"] = "KEEP", ["fresh.png"] = "FRESH12345" }
local list = { data = { list = {
    { name = "keep.png", size = #remote["keep.png"] },
    { name = "fresh.png", size = #remote["fresh.png"] },
    { name = "font.txt", size = 3 },
} } }
local json = require("xread.core.json")
local list_body = json.encode(list)
package.loaded["xread.net.api"] = {
    request = function(opts, timeout)
        local url = opts.url or ""
        if url:find("wallpaper_list.json", 1, true) then
            opts.sink(list_body); opts.sink(""); return true, 200
        end
        if url:find("%.md5", 1) then return true, 404 end
        local name = url:match("/wallpaper/([^?]+)")
        local body = name and remote[name]
        if body then opts.sink(body); opts.sink(""); return true, 200 end
        return true, 404
    end,
}
package.loaded["ffi/MD5"] = { sumFile = function() return "0" end }
local Sync = require("xread.menus.wallpaper_sync")
local r = Sync:new{ net = package.loaded["xread.net.api"] }:sync{ timeout = 1 }
assert(r.ok == true, "壁纸同步返回失败: " .. tostring(r.err))
assert(r.downloaded == 1 and r.skipped == 1 and r.failed == 0, "同步计数错误")
assert(r.removed == 3, "本地多余条目删除数错误: " .. tostring(r.removed))
local lfs = require("libs/libkoreader-lfs")
local found = {}
for n in lfs.dir(tmp .. "/xread/wallpaper") do
    if n ~= "." and n ~= ".." then found[#found + 1] = n end
end
table.sort(found)
assert(#found == 2 and found[1] == "fresh.png" and found[2] == "keep.png",
    "镜像后本地目录与远端不一致: " .. table.concat(found, ","))
local f = io.open(tmp .. "/xread/wallpaper/fresh.png", "rb")
assert(f and f:read("*a") == "FRESH12345", "新壁纸内容不正确")
if f then f:close() end
print("unit_wallpaper_mirror downloaded=" .. r.downloaded .. " skipped=" .. r.skipped
    .. " removed=" .. r.removed .. " left=" .. table.concat(found, ","))

-- B. 电池档位映射 + Ui.set_icon
package.loaded["ffi/blitbuffer"] = { COLOR_BLACK = 0, COLOR_GRAY = 1, COLOR_WHITE = 2 }
package.loaded["ui/widget/imagewidget"] = { new = function(self, o) return o end }
package.loaded["ui/widget/textwidget"] = { new = function(self, o) return o end }
package.loaded["ui/widget/textboxwidget"] = { new = function(self, o) return o end }
package.loaded["ui/geometry"] = { new = function(self, o) return o end }
package.loaded["ui/widget/container/widgetcontainer"] = {
    extend = function() return { new = function(self, o) return o end } end,
}
local I = require("xread.uikit.icon_registry")
local cases = { {"100%",4}, {"99%",4}, {"76%",4}, {"75%",3}, {"51%",3},
                {"50%",2}, {"26%",2}, {"25%",1}, {"1%",1}, {"0%",0}, {"--%",nil} }
for _, c in ipairs(cases) do
    local got = I.batteryLevel(c[1])
    assert(got == c[2], tostring(c[1]) .. " got " .. tostring(got) .. " want " .. tostring(c[2]))
end
assert(I.batteryKey("100%") == "battery-4")
assert(I.batteryKey("75%") == "battery-3")
assert(I.batteryKey("50%") == "battery-2")
assert(I.batteryKey("25%") == "battery-1")
assert(I.batteryKey("0%") == "battery-0")
assert(I.batteryKey("--%") == "battery")
local oldwidget = I.widget
I.widget = function(key, size) return { key = key, size = size } end
local Ui = require("xread.uikit.ui_components")
local holder = { [1] = { key = "old" } }
assert(Ui.set_icon(holder, "battery-2", 20, {}))
assert(holder[1].key == "battery-2" and holder[1].size == 20)
I.widget = oldwidget
print("BATTERY_MAP_OK")
LUA
unit_out=$(cd "$KOREADER_DIR" && XREAD_LUA_PATH="$PLUGIN_SRC" XR_WP_TMP="$TMPDIR_WP" \
    XREAD_WALLPAPER_URL="http://mirror.test/wallpaper/" ./lib/koreader/luajit "$TMP_LUA" 2>&1)
unit_rc=$?
rm -f "$TMP_LUA"; rm -rf "$TMPDIR_WP"
echo "$unit_out"
[ "$unit_rc" -eq 0 ] || fail "运行时单测失败：$unit_out"
echo "$unit_out" | grep -q 'unit_wallpaper_mirror downloaded=1 skipped=1 removed=3 left=fresh.png,keep.png' \
    || fail "壁纸严格镜像单测未通过：$unit_out"
echo "$unit_out" | grep -q 'BATTERY_MAP_OK' || fail "电池档位映射单测未通过：$unit_out"

# 模拟器实跑：首页电池图标 100/66/33/0 四档 + updateHeader 跨档切换
export XREAD_SHOT_PATH="$EMU_LOG_DIR/220_battery.png"
emu_start "home" "battery_icon_levels"
emu_wait_mark "flow=battery_icon_levels done" 180
assert_no_fatal
emu_stop

grep -q 'battery_icon_level pct=100% got=battery-4 want=battery-4' "$EMU_LOG" || fail "100% 应为四格图标"
grep -q 'battery_icon_level pct=75% got=battery-3 want=battery-3' "$EMU_LOG" || fail "75% 应为三格图标"
grep -q 'battery_icon_level pct=50% got=battery-2 want=battery-2' "$EMU_LOG" || fail "50% 应为两格图标"
grep -q 'battery_icon_level pct=25% got=battery-1 want=battery-1' "$EMU_LOG" || fail "25% 应为一格图标"
grep -q 'battery_icon_level pct=0% got=battery-0 want=battery-0' "$EMU_LOG" || fail "0% 应为空格图标"
grep -q 'battery_icon_update from=100% to=75% got=battery-3 want=battery-3' "$EMU_LOG" \
    || fail "updateHeader 100%→75% 未即时切换到三格图标"
grep -q 'flow=battery_icon_levels done .*verdict=PASS' "$EMU_LOG" || fail "电池图标流程未通过"
for pct in 100 75 50 25 0; do
    shot="$EMU_LOG_DIR/220_battery_${pct}.png"
    [ -s "$shot" ] || fail "缺少电池档位截图 $shot"
    sz=$(stat -c %s "$shot")
    [ "$sz" -gt 5000 ] || fail "电池档位截图无效 $shot size=$sz"
done
grep -E 'battery_icon_(level|update)|flow=battery_icon_levels done' "$EMU_LOG" | tail -8 | while read -r l; do log "  $l"; done

case_finish