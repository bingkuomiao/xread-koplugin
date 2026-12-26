local Safe = require("xread.core.err").scope("iconregistry")
local Blitbuffer = require("ffi/blitbuffer")
local ImageWidget = require("ui/widget/imagewidget")
local TextWidget = require("ui/widget/textwidget")
local lfs = require("libs/libkoreader-lfs")
local bit = require("bit")
local ffi = require("ffi")
local Paths = require("xread.core.paths")
local logger = require("logger")
local Registry = {}
local source = debug.getinfo(1, "S").source or ""
if source:sub(1, 1) == "@" then source = source:sub(2) end
local module_dir = source:match("^(.*[/\\])") or ""
-- 本模块位于 xread.koplugin/xread/uikit/，
-- 向上两级回到插件根，再拼 icons 目录。
local plugin_root = module_dir:gsub("xread[/\\]uikit[/\\]$", "")
local icon_root = plugin_root .. "resources/icons/xread/"
-- Lucide 1.34.0 outlines, remapped to local filenames. Glyph aliases keep
-- older menus working; missing names fall through to the same-named SVG.
local MAP = {
    ["‹"] = "back", ["←"] = "back", back = "back",
    ["⌂"] = "home", home = "home",
    ["×"] = "close", close = "close",
    ["›"] = "chevron-right", [">"] = "chevron-right", ["chevron-right"] = "chevron-right",
    ["+"] = "plus", plus = "plus", ["−"] = "minus", ["-"] = "minus", minus = "minus",
    ["☰"] = "toc", toc = "toc", catalog = "toc",
    ["◴"] = "progress", progress = "progress",
    ["Aa"] = "font", ["T"] = "font", font = "font",
    ["☼"] = "frontlight", frontlight = "frontlight",
    ["⇅"] = "sync", sync = "sync",
    ["▦"] = "grid", grid = "grid", all = "grid",
    ["↻"] = "refresh", refresh = "refresh",
    ["⌕"] = "search", search = "search",
    ["⇩"] = "download", download = "download",
    ["⇧"] = "upload", upload = "upload",
    ["⚙"] = "settings", settings = "settings", ["koreader-settings"] = "settings",
    ["◷"] = "history", history = "history",
    ["▤"] = "file-manager", ["file-manager"] = "file-manager", file = "file-manager",
    ["▣"] = "screenshot", screenshot = "screenshot",
    ["▧"] = "image", image = "image",
    ["□"] = "current-book", ["current-book"] = "current-book",
    ["▯"] = "bookmark", bookmark = "bookmark",
    comment = "comment", highlight = "highlight", thought = "thought", ["line-spacing"] = "line-spacing",
    ["edge-guard"] = "edge-guard", ["edge-guard-off"] = "edge-guard-off",
    ["◐"] = "sleep", ["☾"] = "sleep", sleep = "sleep",
    ["→"] = "page-jump", ["page-jump"] = "page-jump",
    ["↶"] = "undo", undo = "undo",
    ["≡"] = "menu", menu = "menu",
    ["◉"] = "diagnostics", diagnostics = "diagnostics",
    ["✚"] = "repair", repair = "repair",
    ["⋯"] = "more", more = "more",
    ["i"] = "info", info = "info",
    ["!"] = "warning", warning = "warning",
    ["▶"] = "play", play = "play",
    ["⏻"] = "power", power = "power", quit = "power",
    ["↺"] = "restart", restart = "restart", reboot = "restart",
    rotate = "rotate", ["旋转"] = "rotate",
    ["orientation-lock"] = "orientation-lock", ["orientation-auto"] = "orientation-auto", ["方向"] = "orientation-auto",
    night = "night", sun = "sun", warmth = "warmth", battery = "battery",
    ["full-refresh"] = "full-refresh",
    ["return"] = "return",
    ["ko-reader"] = "ko-reader", koreader = "ko-reader",
    display = "display", tools = "repair", device = "device", book = "book", folder = "folder", ["📁"] = "folder",
    wifi = "wifi", ["⌁"] = "wifi", ["Wi-Fi"] = "wifi",
    bluetooth = "bluetooth", bt = "bluetooth",
    ["⌫"] = "trash", trash = "trash", delete = "trash",
    ["✎"] = "pencil", ["✏"] = "pencil", ["✐"] = "pencil",
    pencil = "pencil", edit = "pencil",
    ["↔"] = "swap", swap = "swap",
    ["☁"] = "cloud", cloud = "cloud",
    ["◎"] = "newspaper", newspaper = "newspaper", mp = "newspaper",
    ["■"] = "power-off", ["power-off"] = "power-off", poweroff = "power-off",
    ["⇥"] = "cache", cache = "cache",
    ["✓"] = "check", check = "check",
    ["•"] = "dot", dot = "dot",
    library = "library", collections = "library",
}
function Registry.key(value)
    value = tostring(value or "")
    return MAP[value] or value
end
function Registry.path(value)
    local key = Registry.key(value)
    if key == "" then return nil end
    return icon_root .. key .. ".svg"
end
-- 0.8.16：电池图标按实际电量分 5 档（4/3/2/1/0 条竖线，每格 25%）；0% 空框，
-- 未知（"--%" 或非数字）用 battery.svg（四格）兜底。
function Registry.batteryLevel(value)
    local pct
    if type(value) == "number" then pct = value end
    if type(value) == "string" then
        pct = tonumber(value:match("(%d+%.?%d*)%%")) or tonumber(value)
    end
    if not pct or pct ~= pct then return nil end
    if pct < 0 then pct = 0 elseif pct > 100 then pct = 100 end
    if pct <= 0 then return 0 end
    if pct <= 25 then return 1 end
    if pct <= 50 then return 2 end
    if pct <= 75 then return 3 end
    return 4
end
function Registry.batteryKey(value)
    local level = Registry.batteryLevel(value)
    if not level then return "battery" end
    return "battery-" .. tostring(level)
end
-- 0.6.302：非 SVG 资源（如后端品牌 logo 的 PNG）按文件名直接取，存在才返回路径。
local missing_once, file_ok = {}, {}
local function is_file(path) local v = file_ok[path]; if v == nil then v = lfs.attributes(path, "mode") == "file"; file_ok[path] = v end; return v end
function Registry.asset(name)
    name = tostring(name or ""); if name == "" then return nil end
    local path = icon_root .. name
    local ok = file_ok[path]
    if ok == nil then ok = lfs.attributes(path, "mode") == "file"; file_ok[path] = ok end
    return ok and path or nil
end
-- 0.8.99：图标位图旁路缓存。SVG 光栅化在冷进程里每个图标约 0.7~1.3ms；
-- 首页头部/动作排一次建 10 个图标，把 flatten 后的 24/32 档 BB8 落盘到
-- <data>/xread/icons/，下次启动直接读字节。
-- 0.8.100：发布包内源文件 mtime 固定（tar=0），不能再用 cache mtime 比较失效；
-- 缓存头改为记录 插件版本|源文件大小|源文件 mtime，版本升级或源文件变化自动重渲。
local icon_mem = {}
local icon_dir_ready
local icon_plugin_ver
local icon_sig_cache = {}
local function icon_plugin_version()
    if icon_plugin_ver ~= nil then return icon_plugin_ver end
    local f = io.open(plugin_root .. "_meta.lua", "r")
    local text = ""
    if f then text = f:read("*a") or ""; f:close() end
    icon_plugin_ver = text:match('version%s*=%s*"([^"]+)"') or "unknown"
    return icon_plugin_ver
end
local function icon_source_sig(path)
    local a = lfs.attributes(path)
    if not a or a.mode ~= "file" then
        icon_sig_cache[path] = nil
        return nil
    end
    local size, mtime = tonumber(a.size or 0), tostring(a.modification or 0)
    local cached = icon_sig_cache[path]
    if cached and cached.size == size and cached.mtime == mtime then return cached.sig end
    local f = io.open(path, "rb")
    local data = f and f:read("*a") or nil
    if f then f:close() end
    if not data then return nil end
    local h = 0
    for i = 1, #data do
        h = bit.band(h + data:byte(i), 0xffffffff)
        h = bit.band(h + bit.lshift(h, 10), 0xffffffff)
        h = bit.bxor(h, bit.rshift(h, 6))
    end
    h = bit.band(h + bit.lshift(h, 3), 0xffffffff)
    h = bit.bxor(h, bit.rshift(h, 11))
    h = bit.band(h + bit.lshift(h, 15), 0xffffffff)
    local sig = icon_plugin_version() .. "|" .. size .. "|" .. mtime .. "|" .. bit.tohex(h)
    icon_sig_cache[path] = { size = size, mtime = mtime, sig = sig }
    return sig
end
local function icon_cache_header(sig, btype, stride, total)
    return "XREAD_ICON_CACHE_V2|" .. sig .. "|" .. tostring(btype) .. "|" .. tostring(stride) .. "|" .. tostring(total)
end
local ICON_BPP = { [0] = 0.5, [1] = 1, [2] = 2, [3] = 2, [4] = 3, [5] = 4 }
local function icon_cache_dir()
    if icon_dir_ready ~= nil then return icon_dir_ready end
    local root = Paths.root()
    if type(root) ~= "string" or not (root:match("^/") or root:match("^%a:[/\\]")) then
        icon_dir_ready = false
        return false
    end
    local function ensure(dir)
        if lfs.attributes(dir, "mode") == "directory" then return true end
        lfs.mkdir(dir)
        return lfs.attributes(dir, "mode") == "directory"
    end
    local dir = root .. "/icons"
    icon_dir_ready = (ensure(root) and ensure(dir)) and dir or false
    return icon_dir_ready
end
local function icon_screen_layout(size)
    local dev = package.loaded["device"]
    local sbb = dev and dev.screen and dev.screen.bb
    if not sbb then return nil end
    local btype = sbb:getType()
    local bpp = ICON_BPP[btype]
    if not bpp then return nil end
    local stride = btype == 0 and math.floor((size + 1) / 2) or math.floor(size * bpp)
    return btype, stride
end
local function icon_cache_path(path, size)
    local dir = icon_cache_dir()
    if not dir then return nil end
    local btype, stride = icon_screen_layout(size)
    if not btype then return nil end
    local base = path:gsub("^.*[/\\]", ""):gsub("%.[^%.]+$", ""):gsub("[^%w_%-]", "_")
    local h = 5381
    for i = 1, #path do h = (h * 33 + path:byte(i)) % 2147483647 end
    local name = base .. "_" .. string.format("%08x", h) .. "_" .. size
        .. "_" .. btype .. "_" .. stride .. ".raw"
    return dir .. "/" .. name, btype, stride, stride * size
end
local function icon_wrap(bb, size)
    local image
    local ok = Safe.safe(function()
        image = ImageWidget:new{
            image = bb,
            image_disposable = false,
            width = size,
            height = size,
            is_icon = true,
        }
        image:getSize()
    end)
    if ok and image then return image end
    return nil
end
local function icon_cache_load(path, size)
    local sig = icon_source_sig(path)
    if not sig then return nil end
    local key = path .. "|" .. size .. "|" .. sig
    local bb = icon_mem[key]
    if bb then
        local image = icon_wrap(bb, size)
        if image then return image end
        icon_mem[key] = nil
    end
    local cp, btype, stride, total = icon_cache_path(path, size)
    if not cp then return nil end
    local ca = lfs.attributes(cp)
    if not ca then return nil end
    local f = io.open(cp, "rb")
    if not f then return nil end
    local data = f:read("*a"); f:close()
    if not data then return nil end
    local nl = data:find("\n", 1, true)
    if not nl then return nil end
    local header = data:sub(1, nl - 1)
    local raw = data:sub(nl + 1)
    if header ~= icon_cache_header(sig, btype, stride, total) or #raw ~= total then return nil end
    local ok, loaded = Safe.safe(function()
        return Blitbuffer.fromstring(size, size, btype, raw, stride)
    end)
    if not ok or not loaded then return nil end
    icon_mem[key] = loaded
    return icon_wrap(loaded, size)
end
local icon_pending, icon_flush_scheduled = {}, false
local function icon_flush_pending()
    icon_flush_scheduled = false
    local pending = icon_pending
    icon_pending = {}
    for cp, data in pairs(pending) do
        local f = io.open(cp, "wb")
        if f then f:write(data); f:close() end
    end
end
local function icon_cache_save(path, size, bb)
    if not bb or bb:getWidth() ~= size or bb:getHeight() ~= size then return end
    local sig = icon_source_sig(path)
    if not sig then return end
    local cp, btype, stride, total = icon_cache_path(path, size)
    if not cp or bb:getType() ~= btype or bb.stride ~= stride then return end
    local raw = ffi.string(bb.data, total)
    -- 首次冷启动不在首页构建关键路径上写盘：先攒着，等 UI 空闲后由 Timer 一次性落盘。
    icon_pending[cp] = icon_cache_header(sig, btype, stride, total) .. "\n" .. raw
    if icon_flush_scheduled then return end
    local Timer = package.loaded["xread.core.timer"]
    if Timer and type(Timer.after_global) == "function" then
        icon_flush_scheduled = true
        local ok = Safe.safe(function()
            Timer.after_global("xread.icon_cache_flush", 0.3, function()
                Safe.safe(icon_flush_pending)
            end)
        end)
        if not ok then
            icon_flush_scheduled = false
            icon_flush_pending()
        end
    else
        icon_flush_pending()
    end
end
local function image_widget(path, size)
    if not (path and path ~= "" and is_file(path)) then return nil end
    local cached = icon_cache_load(path, size)
    if cached then return cached end
    local image
    local ok = Safe.safe(function()
        image = ImageWidget:new{
            file = path,
            width = size,
            height = size,
            file_do_cache = true,
            is_icon = true,
        }
        image:getSize()
    end)
    if ok and image then
        icon_cache_save(path, size, image._bb)
        return image
    end
    if image and type(image.free) == "function" then Safe.safe(image.free, image) end
    return nil
end
function Registry.widget(value, size, opts)
    opts = opts or {}
    size = math.max(1, math.floor(tonumber(size) or 20))
    local key = Registry.key(opts.icon_key or value)
    local path = opts.path or Registry.path(key)
    local image = image_widget(path, size)
    if image then return image end
    -- A missing official icon must never degrade to an unexplained bullet in
    -- the user interface. Log once, then use the bundled neutral more.svg.
    local miss=tostring(key or value or "")
    if not missing_once[miss] then
        missing_once[miss]=true
        logger.warn("[XRead][IconRegistry] missing icon","key=",miss,"path=",tostring(path or ""),"fallback=more")
    end
    image=image_widget(icon_root .. "more.svg", size)
    if image then return image end
    -- 连 more.svg 都读不到时只能退回字形：调用方往往不传 face，
    -- 这里补一个默认字体，避免 TextWidget 拿着 nil face 在 paintTo 里直接崩掉
    -- （0.7.0 目录改名后图标根算错，首页就是这么整屏崩的）。
    local face = opts.face
    if not face then
        local Font = require("ui/font")
        local ok, f = Safe.safe(Font.getFace, Font, "cfont", 14)
        face = ok and f or nil
    end
    if not face then return nil end
    return TextWidget:new{
        text = tostring(opts.fallback_text or "⋯"),
        face = face,
        bold = opts.bold ~= false,
        fgcolor = opts.fgcolor or Blitbuffer.COLOR_BLACK,
    }
end
-- 图标是 SVG 光栅化成位图，任意尺寸都会发虚；统一吸到 24/32 两档，
-- 与 Lucide 原始画布对齐（24 为默认线性图标基准，32 用于工具栏/空态）。
Registry.SIZES = { sm = 24, md = 32 }
function Registry.snap(size)
    local n = tonumber(size) or Registry.SIZES.sm
    return n <= 28 and Registry.SIZES.sm or Registry.SIZES.md
end
--- 图标状态色：normal/selected/pressed/disabled 分别给前景色；
--- e-ink 上 selected 与 normal 同为黑色（灰度屏靠形状/描边区分，不靠颜色）。
function Registry.state_fg(state, mode)
    local ok, Tokens = Safe.probe(require, "xread.uikit.tokens")
    local role = "text"
    if state == "selected" then
        role = (mode == "eink") and "text" or "accent"
    elseif state == "pressed" then
        role = "text"
    elseif state == "disabled" then
        role = "disabled"
    end
    if ok and Tokens then return Tokens.color(role, mode) end
    return Blitbuffer.COLOR_BLACK
end
return Registry
