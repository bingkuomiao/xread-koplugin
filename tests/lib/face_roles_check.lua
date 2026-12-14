-- tests/lib/face_roles_check.lua
-- -font 角色守卫（0.6.202）：把「字号只有一处来源」变成可执行的断言。
--
-- 三件事：
--   1) 视图层不许再出现字面量 face("cfont", 10.8, 15.5) 这类调用；
--   2) 每个角色的最终像素字号必须与基线一致（3 种屏幕 × 3 档显示模式）；
--   3) Tokens.tf("...") 里写的角色名必须在 tokens.M.type 里存在，且没有死角色。
--
-- 纯桩件运行，不需要 KOReader 本体：
--   luajit tests/lib/face_roles_check.lua <plugin_src> <baseline.txt>

local src_root = arg[1]
local baseline_path = arg[2]
assert(src_root and baseline_path, "usage: face_roles_check.lua <src> <baseline>")
package.path = src_root .. "/?.lua;" .. src_root .. "/?/init.lua;" .. package.path

local screen_w, screen_h, screen_dpi = 1072, 1448, 300
local fake_screen = {}
function fake_screen:getWidth() return screen_w end
function fake_screen:getHeight() return screen_h end
function fake_screen:scaleBySize(v) return v * screen_dpi / 100 end

package.preload["device"] = function()
    return { screen = fake_screen, hasEinkScreen = function() return false end }
end
package.preload["ui/font"] = function()
    return { getFace = function(_, name, size) return { name = name, size = size } end }
end
-- 0.6.259：ui_scale 起 require("xread.core.err")，而 err.lua 顶部 require("logger")。
-- 桩件里没有 logger，整个检查在 require 阶段就崩（34_font_roles 假失败），补一个空实现。
package.preload["logger"] = function()
    local L = {}
    for _, lv in ipairs({ "dbg", "info", "warn", "err" }) do
        L[lv] = function() end
    end
    return L
end
package.preload["xread.logger"] = package.preload["logger"]

package.preload["ffi/blitbuffer"] = function()
    return {
        COLOR_BLACK = 0, COLOR_WHITE = 1,
        Color8 = function(v) return v end,
        colorFromRGBA = function() return 0 end,
    }
end

local UiScale = require("xread.xreadui.ui_scale")
local Tokens = require("xread.xreadui.tokens")

local fails, checks = 0, 0
local function ok(cond, msg)
    checks = checks + 1
    if not cond then
        fails = fails + 1
        print("  FAIL: " .. msg)
    end
end

-- ---------- 1. 视图层不得再有字面量 face(...) ----------
-- 允许：tokens.lua（唯一来源）、ui_scale.lua（实现）、thought_face_factory.lua（字体工厂）
local ALLOW = {
    ["xread/xreadui/tokens.lua"] = true,
    ["xread/xreadui/ui_scale.lua"] = true,
    ["xread/xreadui/thought_face_factory.lua"] = true,
}
local literal_calls, scanned = 0, 0
local p = io.popen('cd "' .. src_root .. '" && find . -name "*.lua" | sort')
for rel in p:lines() do
    local path = rel:gsub("^%./", "")
    if not ALLOW[path] then
        scanned = scanned + 1
        local f = io.open(src_root .. "/" .. path, "r")
        if f then
            local lineno = 0
            for line in f:lines() do
                lineno = lineno + 1
                -- face("font", 12.5   /   face('font', 9)
                if line:find("face%s*%(%s*[\"'][%w_]+[\"']%s*,%s*%d") then
                    literal_calls = literal_calls + 1
                    print(("  LITERAL %s:%d  %s"):format(path, lineno, line:gsub("^%s+", ""):sub(1, 80)))
                end
            end
            f:close()
        end
    end
end
p:close()
ok(literal_calls == 0, ("视图层还有 %d 处字面量 face() 调用"):format(literal_calls))
print(("  [1] 扫描 %d 个 lua 文件，字面量 face() = %d"):format(scanned, literal_calls))

-- ---------- 2. 角色 → 像素字号 与基线一致 ----------
local golden = {}
for line in io.lines(baseline_path) do
    local role, geom, mode, size = line:match("^(.-)|(.-)|(.-)|(.*)$")
    if role then golden[role .. "|" .. geom .. "|" .. mode] = tonumber(size) end
end

local GEOMS = {
    { "1072x1448@300", 1072, 1448, 300 },
    { "600x800@167", 600, 800, 167 },
    { "1264x1680@300", 1264, 1680, 300 },
}
local MODES = { "compact", "standard", "large" }

local function invalidate(mode_name)
    local other = mode_name == "compact" and "standard" or "compact"
    UiScale.setDisplayMode(other)
    UiScale.setDisplayMode(mode_name)
end

local compared, drifted = 0, 0
local roles = {}
for role in pairs(Tokens.type) do roles[#roles + 1] = role end
table.sort(roles)
for _, g in ipairs(GEOMS) do
    screen_w, screen_h, screen_dpi = g[2], g[3], g[4]
    for _, m in ipairs(MODES) do
        invalidate(m)
        for _, role in ipairs(roles) do
            local want = golden[role .. "|" .. g[1] .. "|" .. m]
            if want then
                compared = compared + 1
                local face = Tokens.tf(role)
                local got = face and face.size
                if got ~= want then
                    drifted = drifted + 1
                    if drifted <= 10 then
                        print(("  DRIFT %s %s %s: 基线 %s → 现在 %s"):format(role, g[1], m, tostring(want), tostring(got)))
                    end
                end
            end
        end
    end
end
ok(drifted == 0, ("%d 处字号偏离基线"):format(drifted))
ok(compared > 0, "基线文件为空或角色表为空")
print(("  [2] 比对 %d 组（角色 × 屏幕 × 模式），偏离 %d 组"):format(compared, drifted))

-- ---------- 3. 角色名引用双向闭合 ----------
local referenced = {}
local p2 = io.popen('cd "' .. src_root .. '" && find . -name "*.lua" | sort')
for rel in p2:lines() do
    local f = io.open(src_root .. "/" .. rel:gsub("^%./", ""), "r")
    if f then
        -- 整文件读入：Tokens.tf( ... ) 可能跨行（mini/compact 分支），逐行扫会漏
        local body = f:read("*a") or ""
        for args in body:gmatch("Tokens%.tf%s*(%b())") do
            for role in args:gmatch("[\"']([%w_%.]+)[\"']") do
                referenced[role] = true
            end
        end
        f:close()
    end
end
p2:close()

local unknown = {}
for role in pairs(referenced) do
    if not Tokens.type[role] then unknown[#unknown + 1] = role end
end
table.sort(unknown)
ok(#unknown == 0, "引用了不存在的角色：" .. table.concat(unknown, ", "))

local dead = {}
for role in pairs(Tokens.type) do
    if not referenced[role] then dead[#dead + 1] = role end
end
table.sort(dead)
ok(#dead == 0, "角色表里有没人用的角色：" .. table.concat(dead, ", "))
print(("  [3] 角色 %d 个，引用 %d 个，未知 %d，未用 %d")
    :format(#roles, (function() local n = 0 for _ in pairs(referenced) do n = n + 1 end return n end)(),
            #unknown, #dead))

print(("FACE_ROLES checked=%d fails=%d verdict=%s"):format(checks, fails, fails == 0 and "PASS" or "FAIL"))
os.exit(fails == 0 and 0 or 1)
