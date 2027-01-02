local json = require("xread.core.json")   -- 0.6.259：统一出口（内置 json 缺 decode 时回退 dkjson）
local md5lib = require("ffi/MD5")     -- md5.sumFile(filename) -> hex string
local lfs = require("libs/libkoreader-lfs")
local Device = require("device")
local _ = require("gettext")
local XUtil = require("xread.core.util")
local logger = require("logger")
local Paths
local Err = require("xread.core.err")
local guard = Err.scope("updater", "updater.guard").safe
local guardText = Err.scope("updater", "updater.guard").text
local function probe(fn, ...) return Err.probe("updater", "updater.probe", fn, ...) end
local Updater = { defaultChannel = "stable" }
function Updater.setup(deps) Paths = (deps and deps.paths) or Paths; return Updater end
function Updater.channelOf(v)
    local s = tostring(v or ""):lower()
    if s:match("%-%s*beta") or s:match("%-%s*alpha") or s:match("%-%s*rc")
            or s:match("%-%s*test") or s:match("%-%s*dev") then
        return "beta"
    end
    return "stable"
end
function Updater.channelAllows(channel, v)
    if tostring(channel or "stable") == "beta" then return true end
    return Updater.channelOf(v) == "stable"
end
function Updater.isBetaUpgrade(remote, local_v)
    local a = tostring(remote or ""):match("^(%d+%.%d+%.%d+)")
    local b = tostring(local_v or ""):match("^(%d+%.%d+%.%d+)")
    return a ~= nil and a == b
        and Updater.channelOf(remote) == "beta"
        and Updater.channelOf(local_v) == "stable"
end
function Updater.isUpgrade(channel, remote, local_v)
    if Updater.versionNewer(remote, local_v) then return true end
    return tostring(channel or "stable") == "beta"
        and Updater.isBetaUpgrade(remote, local_v)
end
local sanitizeJson = XUtil.sanitizeJson
local function encode_token(s)
    return (tostring(s or ""):gsub("[^%w%._%-]", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end
local function parseVersionFromFile(text)
    return text and text:match("version%s*=%s*[\"']([^\"']+)[\"']") or nil
end
local function parseVersionFromName(name)
    if type(name) ~= "string" then return nil end
    return name:match("[vV](%d+%.%d+%.%d+[%w%-]*)[_%.]")
        or name:match("(%d+%.%d+%.%d+[%w%-]*)")
end
local function versionParts(v)
    local base = tostring(v or ""):match("%d+%.%d+%.%d+") or tostring(v or "")
    local parts = {}
    for num in base:gmatch("%d+") do
        parts[#parts + 1] = tonumber(num) or 0
    end
    return parts
end
function Updater.versionNewer(remote, local_v)
    local a, b = versionParts(remote), versionParts(local_v)
    for i = 1, math.max(#a, #b) do
        local x, y = a[i] or 0, b[i] or 0
        if x ~= y then return x > y end
    end
    return false
end
function Updater.getPluginRoot()
    local source = debug.getinfo(1, "S").source or ""
    if source:sub(1, 1) == "@" then source = source:sub(2) end
    local module_dir = source:match("^(.*[/\\])") or ""
    return (module_dir:gsub("xread[/\\][^/\\]+[/\\]$", ""))
end
function Updater:getLocalVersion(plugin_root)
    plugin_root = plugin_root or (self and self.plugin_root) or Updater.getPluginRoot()
    plugin_root = plugin_root or Updater.getPluginRoot()
    local f = io.open(plugin_root .. "_meta.lua", "r")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    return parseVersionFromFile(text)
end
function Updater:new(opts)
    opts = opts or {}
    local o = {}
    o.plugin_root = opts.plugin_root or Updater.getPluginRoot()
    o.client = opts.client; o.net = opts.net -- 网络能力由调用方注入，core 不反向依赖 net
    o.url_root = opts.url_root            -- raw 模式更新根目录（带尾斜杠）
    o.channel = opts.channel or Updater.defaultChannel or "stable"
    setmetatable(o, { __index = Updater })
    return o
end
local DEFAULT_HTTP_MAX_BYTES = 8 * 1024 * 1024
local function httpGetRaw(net, url, timeout, max_bytes)
    if type(net) ~= "table" or type(net.request) ~= "function" then return nil, "网络错误" end
    local limit = tonumber(max_bytes) or DEFAULT_HTTP_MAX_BYTES
    local chunks, total, overflow = {}, 0, false
    local sink = function(chunk, err)
        if not chunk then return 1 end
        total = total + #chunk
        if total > limit then
            overflow = true
            return nil, "response too large"
        end
        chunks[#chunks + 1] = chunk
        return 1
    end
    local ok, code = net.request({
        url = url,
        sink = sink,
    }, timeout or 30)
    if overflow then return nil, "响应超过 " .. tostring(math.floor(limit / 1024)) .. "KB 上限" end
    if not ok then return nil, "网络错误" end
    if tonumber(code) ~= 200 then return nil, "HTTP " .. tostring(code) end
    return table.concat(chunks)
end
local function archiveExt(name)
    local n = tostring(name or ""):lower()
    if n:match("%.tar%.gz$") then return ".tar.gz" end
    if n:match("%.tgz$") then return ".tgz" end
    if n:match("%.zip$") then return ".zip" end
    return nil
end
require("xread.menus.updater_package").setup{ Updater = Updater, Err = Err, guard = guard, guardText = guardText,
    probe = probe, lfs = lfs, md5lib = md5lib, logger = logger, archiveExt = archiveExt,
    parseVersionFromFile = parseVersionFromFile, parseVersionFromName = parseVersionFromName, paths_update = function() return Paths.updateDir() end, paths_update_local = function() return Paths.updateLocalDir() end }
function Updater:getRawUrlRoot()
    if self.url_root then return self.url_root end
    local env_url = os.getenv("XREAD_UPDATER_URL")
    if env_url and env_url ~= "" then
        self.url_root = env_url
        return self.url_root
    end
    return nil
end
function Updater:fetchUrl(rel, cache_bust)
    local root = self:getRawUrlRoot()
    if root then
        return root .. rel .. "?v=" .. tostring(cache_bust)
    end
    local base = self.client and self.client.address or "http://127.0.0.1:7777"
    local enc = tostring(rel):gsub("[^%w%._%-/]", function(c)
        return string.format("%%%02X", string.byte(c))
    end)
    local token = (self.client and self.client.accessToken) or ""
    return base .. "/reader3/getWebdavFile?path=/plugin/" .. enc
        .. "&accessToken=" .. encode_token(token)
        .. "&v=" .. tostring(cache_bust)
end
function Updater:httpFetchVia(builder, timeout, max_bytes)
    local body, err = httpGetRaw(self.net, builder(), timeout, max_bytes)
    if not body and (err == "HTTP 401" or err == "HTTP 403") and self.client
            and self.client.username then
        local ok = guard(function()
            self.client:login(self.client.username, self.client.password)
        end)
        if ok then
            return httpGetRaw(self.net, builder(), timeout, max_bytes)
        end
    end
    return body, err
end
function Updater:httpFetch(rel, timeout, max_bytes)
    return self:httpFetchVia(function()
        return self:fetchUrl(rel, os.time())
    end, timeout, max_bytes)
end
function Updater:fetchListUrl(cache_bust)
    local root = self:getRawUrlRoot()
    if root then
        return root .. "filelist.json?v=" .. tostring(cache_bust)
    end
    local base = self.client and self.client.address or "http://127.0.0.1:7777"
    local token = (self.client and self.client.accessToken) or ""
    return base .. "/reader3/getWebdavFileList?path=/plugin&accessToken="
        .. encode_token(token) .. "&v=" .. tostring(cache_bust)
end
function Updater:fetchFileList()
    local body, err = self:httpFetchVia(function()
        return self:fetchListUrl(os.time())
    end, 6)
    if not body then return nil, err end
    local ok, decoded = guard(json.decode, body)
    if not ok or type(decoded) ~= "table" then return nil, "目录清单格式无效" end
    sanitizeJson(decoded)
    local arr = decoded
    if type(decoded.data) == "table" then
        arr = decoded.data
        if type(arr.list) == "table" then arr = arr.list end
        if type(arr.files) == "table" then arr = arr.files end
    end
    if type(arr) ~= "table" then return nil, "目录清单格式无效" end
    local out = {}
    for _, e in pairs(arr) do
        if type(e) == "table" and e.isDirectory ~= true then
            local name = e.name or tostring(e.path or ""):match("[^/]+$")
            if type(name) == "string" and archiveExt(name) then
                local version = parseVersionFromName(name)
                if version and Updater.channelAllows(self.channel, version) then
                    out[#out + 1] = {
                        name = name,
                        path = e.path or ("/plugin/" .. name),
                        size = tonumber(e.size),
                        lastModified = tonumber(e.lastModified) or 0,
                        version = version,
                        md5 = type(e.md5) == "string" and e.md5 or nil,
                    }
                end
            end
        end
    end
    return out
end
function Updater:pickLatest(candidates)
    if type(candidates) ~= "table" or #candidates == 0 then return nil end
    local best = candidates[1]
    for i = 2, #candidates do
        local c = candidates[i]
        local take = false
        if c.version and best.version then
            if Updater.versionNewer(c.version, best.version) then
                take = true
            elseif not Updater.versionNewer(best.version, c.version) then
                if self.channel == "beta"
                        and Updater.channelOf(c.version) == "beta"
                        and Updater.channelOf(best.version) == "stable"
                        and Updater.isBetaUpgrade(c.version, best.version) then
                    take = true
                else
                    take = (c.lastModified or 0) > (best.lastModified or 0)
                end
            end
        elseif c.version and not best.version then
            take = true
        elseif not c.version and not best.version then
            take = (c.lastModified or 0) > (best.lastModified or 0)
        end
        if take then best = c end
    end
    return best
end
local function packageInfoFromCandidate(c)
    return {
        version = c.version,
        package = c.name,
        package_size = c.size,
        package_md5 = c.md5,
        notes = "",
    }
end

function Updater:check()
    local local_version = self:getLocalVersion()
    local candidates, err = self:fetchFileList()
    if not candidates then
        error("无法列出更新目录：" .. tostring(err), 0)
    end
    local best = self:pickLatest(candidates)
    if not best then
        error("本地和远端均没有检查可用的最新版本", 0)
    end
    local manifest = packageInfoFromCandidate(best)
    local newer = Updater.isUpgrade(self.channel, best.version, local_version)
    return manifest, {
        newer = newer,
        local_version = local_version,
        remote_version = best.version,
        total = 0,
        skipped = 0,
        via = "list",
    }
end
local function kindleModel(raw, is_kindle)
    raw = tostring(raw or "")
    if raw == "" then return _("未知") end
    if not is_kindle then return raw end
    local s = raw:gsub("^Kindle", "")
    s = s:gsub("PaperWhite", "Paperwhite "):gsub("Oasis", "Oasis ")
        :gsub("Scribe", "Scribe "):gsub("Basic", "入门版 ")
        :gsub("ColorSoft", "Colorsoft "):gsub("Voyage", "Voyage ")
        :gsub("DXG", "DX Graphite"):gsub("Touch", "Touch"):gsub("(%d)SE$", "%1 SE")
    s = s:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
    return s ~= "" and ("Kindle " .. s) or "Kindle"
end
local function kindleFirmware()
    for _, path in ipairs({ "/etc/prettyversion.txt", "/etc/version.txt", "/etc/pretty-version", "/etc/version" }) do
        local line
        guard(function()
            local f = io.open(path, "r")
            if not f then return end
            line = f:read("*l")
            f:close()
        end)
        if type(line) == "string" and line ~= "" then
            line = line:gsub("^Kindle%s+", ""):gsub("^System Software Version:%s*", "")
                :gsub("^%s+", ""):gsub("%s+$", "")
            if line ~= "" then return line end
        end
    end
    return _("未知")
end
function Updater:getDeviceInfo()
    local raw, is_kindle = "", false
    guard(function()
        raw = tostring(Device:info() or Device.model or "")
        if type(Device.isKindle) == "function" then is_kindle = Device:isKindle() == true
        else is_kindle = Device.isKindle == true end
    end)
    if raw == "" then raw = _("未知") end
    local fw = is_kindle and kindleFirmware() or _("其他设备")
    local sw, sh, dpi = 0, 0, nil
    guard(function()
        sw, sh = Device.screen:getWidth(), Device.screen:getHeight()
        if type(Device.screen.getDPI) == "function" then dpi = Device.screen:getDPI() end
    end)
    local res = (sw > 0 and sh > 0) and (tostring(sw) .. " × " .. tostring(sh)) or _("未知")
    local d = tonumber(dpi)
    if d and d > 0 then res = res .. string.format(" · %d PPI", math.floor(d + .5)) end
    return kindleModel(raw, is_kindle), fw, res
end
return Updater
