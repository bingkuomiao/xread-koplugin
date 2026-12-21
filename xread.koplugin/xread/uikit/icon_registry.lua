local Safe = require("xread.core.err").scope("iconregistry")
local Blitbuffer = require("ffi/blitbuffer")
local ImageWidget = require("ui/widget/imagewidget")
local TextWidget = require("ui/widget/textwidget")
local lfs = require("libs/libkoreader-lfs")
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
-- 0.7.83：电池图标按实际电量分 4 档（三格竖线）。
-- 33% / 66% / 100% 分别对应 1 / 2 / 3 条竖线；0% 为只有外框的 0 档；
-- 未知（"--%" 或非数字）返回 nil，用原 battery.svg（三格）兜底。
function Registry.batteryLevel(value)
    local pct
    if type(value) == "number" then pct = value end
    if type(value) == "string" then
        pct = tonumber(value:match("(%d+%.?%d*)%%")) or tonumber(value)
    end
    if not pct or pct ~= pct then return nil end
    if pct < 0 then pct = 0 elseif pct > 100 then pct = 100 end
    if pct <= 0 then return 0 end
    if pct <= 33 then return 1 end
    if pct <= 66 then return 2 end
    return 3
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
local function image_widget(path, size)
    if not (path and path ~= "" and is_file(path)) then return nil end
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
    if ok and image then return image end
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
