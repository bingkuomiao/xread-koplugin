#!/bin/bash
# TC-57 默认正文字号（0.6.210 起）
# 断言：没有 font_size 设置项时，fontSizePref 返回 23（0.7.70 起默认字号 23）。
# 0.8.47 夹具修正：feature_font.setup 需要注入 SHARED（生产由 plugin_host 注入），
# 旧 autotest flow 未传 SHARED 已过期；改为与生产同口径的纯 Lua 单测。
CASE_ID="57_font_default_18"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-57 默认正文字号"

out=$(/opt/koreader/lib/koreader/luajit - "$PLUGIN_SRC" <<'LUA' 2>&1
local plugin = arg[1]
package.path = plugin .. "/?.lua;" .. package.path
package.loaded["device"] = { screen = { scaleBySize = function(_, v) return v end } }
package.loaded["ui/event"] = {}
package.loaded["ui/uimanager"] = {}
package.loaded["xread.core.plog"] = { dlog = function() end, dlogw = function() end }
package.loaded["xread.core.timer"] = { fire = function() end }
local function safe(fn, ...)
  local ok, res = pcall(fn, ...)
  if ok then return res end
  return false
end
local function probe(fn, ...)
  local ok, res = pcall(fn, ...)
  return ok, res
end
package.loaded["xread.core.err"] = { scope = function() return { safe = safe, probe = probe } end }
local FF = require("xread.feature.feature_font")
local fake = {}
local settings = {}
function fake:getSetting(k, d) local v = settings[k]; if v == nil then return d end return v end
function fake:saveSetting(k, v) settings[k] = v end
function fake:dlog() end
local shared = { services = { settings_log = {
  getSetting = function(_, k, d) local v = settings[k]; if v == nil then return d end return v end,
  saveSetting = function(_, k, v) settings[k] = v end,
} } }
FF.setup({ XRead = fake, SHARED = shared })
local ok, v = pcall(function() return shared.services.font.fontSizePref(fake) end)
print("font_default_unit ok=" .. tostring(ok) .. " value=" .. tostring(v))
settings.font_size = "30"
print("font_custom=" .. tostring(shared.services.font.fontSizePref(fake)))
settings.font_size = "5"
print("font_low=" .. tostring(shared.services.font.fontSizePref(fake)))
LUA
)
echo "$out"
echo "$out" | grep -q 'font_default_unit ok=true value=23' || fail "默认字号不是 23：$out"
echo "$out" | grep -q 'font_custom=30' || fail "已有字号设置未生效：$out"
echo "$out" | grep -q 'font_low=12' || fail "字号下限夹紧错误：$out"

log "  $(echo "$out" | head -1)"
case_finish
