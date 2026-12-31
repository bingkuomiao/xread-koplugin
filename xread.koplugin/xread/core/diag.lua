local Safe = require("xread.core.err").scope("diag")
local SHARED = require("xread.core.shared")
local Trace = require("xread.core.trace")
local Diag = {}
local Paths = require("xread.core.paths")
local logger = require("logger")
local MAX_LOG = 2 * 1024 * 1024
local MAX_LOG1 = 1024 * 1024
local MAX_CRASH = 2 * 1024 * 1024  -- 0.7.78：crash.log 副本上限，避免把超大文件塞进包
local KEEP_ZIPS = 3
local function dep(name) return require(name) end
local bit = require("bit")
local band, bxor, rshift, lshift = bit.band, bit.bxor, bit.rshift, bit.lshift
local B64CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function b64(s)
    local out = {}
    local i = 1
    while i <= #s do
        local a = s:byte(i) or 0
        local b = s:byte(i + 1)
        local c = s:byte(i + 2)
        local n = lshift(a, 16) + lshift(b or 0, 8) + (c or 0)
        local c1 = band(rshift(n, 18), 0x3F)
        local c2 = band(rshift(n, 12), 0x3F)
        local c3 = band(rshift(n, 6), 0x3F)
        local c4 = band(n, 0x3F)
        local o = B64CHARS:sub(c1 + 1, c1 + 1) .. B64CHARS:sub(c2 + 1, c2 + 1)
        o = o .. (b and B64CHARS:sub(c3 + 1, c3 + 1) or "=")
        o = o .. (c and B64CHARS:sub(c4 + 1, c4 + 1) or "=")
        out[#out + 1] = o
        i = i + 3
    end
    return table.concat(out)
end
local crc_table
local function makeCrcTable()
    crc_table = {}
    for i = 0, 255 do
        local c = i
        for _ = 1, 8 do
            if band(c, 1) ~= 0 then c = bxor(0xEDB88320, rshift(c, 1)) else c = rshift(c, 1) end
        end
        crc_table[i] = c
    end
end
local function crc32(s)
    if not crc_table then makeCrcTable() end
    local c = 0xFFFFFFFF
    for i = 1, #s do
        c = bxor(crc_table[band(bxor(c, s:byte(i)), 0xFF)], rshift(c, 8))
    end
    return bxor(c, 0xFFFFFFFF)
end
local function u16(n) return string.char(band(n, 0xFF), band(rshift(n, 8), 0xFF)) end
local function u32(n)
    return string.char(band(n, 0xFF), band(rshift(n, 8), 0xFF),
        band(rshift(n, 16), 0xFF), band(rshift(n, 24), 0xFF))
end
local function dosTime(t)
    local d = os.date("*t", t or os.time())
    local tm = band(d.hour, 0x1F) * 2048 + band(d.min, 0x3F) * 32 + math.floor(d.sec / 2)
    local dt = band(d.year - 1980, 0x7F) * 512 + band(d.month, 0x0F) * 32 + band(d.day, 0x1F)
    return tm, dt
end
local function zipStore(path, entries)
    local f = io.open(path, "wb")
    if not f then return nil, "无法写入 " .. path end
    local cd = {}
    local offset = 0
    local tm, dt = dosTime()
    local okw = true
    for _, e in ipairs(entries) do
        local name, data = e[1], e[2] or ""
        local crc = crc32(data)
        local hdr = "PK\3\4" .. u16(20) .. u16(0) .. u16(0) .. u16(tm) .. u16(dt)
            .. u32(crc) .. u32(#data) .. u32(#data) .. u16(#name) .. u16(0) .. name
        if not f:write(hdr, data) then okw = false break end
        cd[#cd + 1] = "PK\1\2" .. u16(20) .. u16(20) .. u16(0) .. u16(0)
            .. u16(tm) .. u16(dt) .. u32(crc) .. u32(#data) .. u32(#data)
            .. u16(#name) .. u16(0) .. u16(0) .. u16(0) .. u16(0)
            .. u32(0) .. u32(offset) .. name
        offset = offset + #hdr + #data
    end
    local cd_start = offset
    for _, c in ipairs(cd) do
        if okw then
            if not f:write(c) then okw = false break end
            offset = offset + #c
        end
    end
    if okw then
        if not f:write("PK\5\6" .. u16(0) .. u16(0) .. u16(#cd) .. u16(#cd)
            .. u32(offset - cd_start) .. u32(cd_start) .. u16(0)) then
            okw = false
        end
    end
    local closed = f:close()
    if not okw or not closed then
        Safe.probe(os.remove, path)
        return nil, "无法写入 " .. path
    end
    return true
end
local function readHead(path, max)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read(max)
    f:close()
    return data
end
local function readTail(path, max)
    local f = io.open(path, "rb")
    if not f then return nil end
    local size = f:seek("end")
    local start = size > max and (size - max) or 0
    f:seek("set", start)
    local data = f:read(max)
    f:close()
    return data
end
local function pluginRoot(plugin)
    local p
    if plugin and plugin.path and tostring(plugin.path) ~= "" then
        p = tostring(plugin.path)
    else
        local ok, v = Safe.safe(function()
            return tostring(SHARED and SHARED.runtime:get("plugin") and SHARED.runtime:get("plugin").path or "")
        end)
        p = ok and v or ""
    end
    if p == "" then return "." end
    if p:sub(1, 1) ~= "/" and not p:match("^%a:[/\\]") then
        local ok, cwd = Safe.safe(function() return require("libs/libkoreader-lfs").currentdir() end)
        if ok and cwd and cwd ~= "" then return cwd .. "/" .. p end
    end
    return p
end
local function koreaderDirFromPlugin(root)
    if type(root) ~= "string" or root == "" or root == "." then return nil end
    local r = root:gsub("/+$", "")
    local base = r:match("^(.*)/plugins/[^/]+$")
    if base and base ~= "" then return base end
    local up = r:match("^(.*)/[^/]+/[^/]+$")
    if up and up ~= "" then return up end
    return nil
end
local function crashLogCandidates(plugin)
    local list = {}
    local function add(dir)
        if type(dir) == "string" and dir ~= "" and dir ~= "." then
            list[#list + 1] = dir .. "/crash.log"
        end
    end
    local kr = koreaderDirFromPlugin(pluginRoot(plugin))
    if kr then add(kr) end
    Safe.safe(function()
        local ds = dep("datastorage")
        if ds and ds.getDataDir then add(ds:getDataDir()) end
    end)
    Safe.safe(function()
        local parent = Paths.root():gsub("/+$", ""):match("^(.*)/[^/]+$")
        if parent and parent ~= "" then add(parent) end
    end)
    list[#list + 1] = "crash.log"
    return list
end
local function crashLogSource(plugin)
    for _, p in ipairs(crashLogCandidates(plugin)) do
        local f = io.open(p, "rb")
        if f then
            local size = f:seek("end")
            f:close()
            if size and size > 0 then return p, size end
        end
    end
    return nil
end
function Diag.copyCrashLog(plugin)
    local src, size = crashLogSource(plugin)
    if not src then return nil, "no crash.log" end
    local dir = Paths.diagDir()
    Safe.safe(function() require("util").makePath(dir) end)
    local dst = dir .. "/crash.log"
    if src == dst then return dst, size end  -- 源即目标，已是副本
    local fin = io.open(src, "rb")
    if not fin then return nil, "open source failed" end
    if size > MAX_CRASH then fin:seek("set", size - MAX_CRASH) end
    local tmp = dst .. "." .. tostring({}):match("0x%x+") .. ".tmp"
    local fout = io.open(tmp, "wb")
    if not fout then fin:close(); return nil, "open dest failed" end
    local total, okw = 0, true
    while true do
        local chunk = fin:read(64 * 1024)
        if not chunk or chunk == "" then break end
        if not fout:write(chunk) then okw = false break end
        total = total + #chunk
    end
    local closed = fout:close()
    fin:close()
    if not okw or not closed or not os.rename(tmp, dst) then
        Safe.probe(os.remove, tmp)
        return nil, "write dest failed"
    end
    return dst, total
end
local SECRET_KEYS = {
    password = true, passwd = true, token = true, accesstoken = true, refreshtoken = true,
    securekey = true, userns = true, diaguploadauth = true, authorization = true,
    cookie = true, cookies = true, secret = true, address = true, backendaddress = true,
    diaguploadurl = true, pinlockhash = true, pinlocksalt = true,
}
local function is_secret_key(key)
    local k = tostring(key or ""):lower():gsub("[^%w]", "")
    if SECRET_KEYS[k] then return true end
    return k:find("token", 1, true) ~= nil or k:find("password", 1, true) ~= nil
        or k:find("securekey", 1, true) ~= nil or k:find("authorization", 1, true) ~= nil
        or k:find("cookie", 1, true) ~= nil or k:find("uploadauth", 1, true) ~= nil
end
local function maskSettings(text)
    if type(text) ~= "string" then return "" end
    local function mask_pair(prefix, key, value)
        if is_secret_key(key) then return prefix .. '***"' end
        return prefix .. value .. '"'
    end
    text = text:gsub('(%[%s*"([^"]+)"%s*%]%s*=%s*")([^"]*)"', mask_pair)
    text = text:gsub('(%[%s*([%a_][%w_]*)%s*%]%s*=%s*")([^"]*)"', mask_pair)
    text = text:gsub('(%f[%w_]([%a_][%w_]*)%s*=%s*")([^"]*)"', mask_pair)
    return text
end
Diag._maskSettings = maskSettings
local function settingsText()
    local dir = dep("datastorage"):getSettingsDir()
    local p = dir .. "/xread.lua"
    local raw = readHead(p, 256 * 1024) or ""
    return maskSettings(raw)
end
function Diag.buildInfo(plugin)
    local root = pluginRoot(plugin)
    local meta = {}
    Safe.safe(function() meta = dofile(root .. "/_meta.lua") or {} end)
    local model, kver = "?", "?"
    Safe.safe(function()
        local device = require("device")
        model = tostring(device.model or "?")
    end)
    Safe.safe(function()
        local version = require("version")
        if version and version.getShortVersion then
            kver = tostring(version:getShortVersion() or "?")
        end
    end)
    local sw, sh = 0, 0
    Safe.safe(function()
        local device = require("device")
        local scr = device.screen or Screen
        if scr and scr.getWidth then sw, sh = scr:getWidth(), scr:getHeight() end
    end)
    local trace = "-"
    Safe.safe(function() trace = tostring(SHARED and Trace.open_trace or "-") end)
    local runtime_ver = "?"
    Safe.safe(function()
        if logger and logger.xreadRuntimeVersion then runtime_ver = tostring(logger.xreadRuntimeVersion()) end
    end)
    return table.concat({
        "阅读X 诊断包",
        "format=2",
        "time=" .. os.date("%Y-%m-%d %H:%M:%S"),
        "version=" .. tostring(meta.version or "?"),
        "runtime_version=" .. runtime_ver,
        "fullname=" .. tostring(meta.fullname or "?"),
        "model=" .. model,
        "koreader=" .. kver,
        "screen=" .. sw .. "x" .. sh,
        "trace=" .. trace,
        "dataDir=" .. tostring(dep("datastorage"):getDataDir()),
        "pluginRoot=" .. root,
    }, "\n") .. "\n"
end
function Diag.export(plugin)
    local dir = Paths.diagDir()
    Safe.safe(function() require("util").makePath(dir) end)
    local stamp = os.date("%Y%m%d-%H%M%S")
    local out = string.format("%s/xread-diag-%s.zip", dir, stamp)
    local log_path = Paths.debugLogPath()
    local root = pluginRoot(plugin)
    local log1 = readTail(log_path .. ".1", MAX_LOG1)
    local crash_copy, crash_size = Diag.copyCrashLog(plugin)
    local crash_data
    if crash_copy then crash_data = readHead(crash_copy, MAX_CRASH) end
    local entries = {
        { "info.txt", Diag.buildInfo(plugin) },
        { "settings/xread.lua", settingsText() },
        { "meta/_meta.lua", readHead(root .. "/_meta.lua", 4096) or "(missing _meta.lua)\n" },
        { "log/xread_debug.log", readTail(log_path, MAX_LOG) or "(no log)\n" },
        { "log/xread_debug.log.1", log1 or "(no rotated log)\n" },
        { "log/crash.log", crash_data or "(no KOReader crash.log found)\n" },
    }
    Safe.safe(function()
        logger.info("xread diag crash.log " .. (crash_copy or "not found") ..
            (crash_size and (" size=" .. tostring(crash_size)) or ""))
    end)
    local tmp = out .. "." .. tostring({}):match("0x%x+") .. ".tmp"
    local ok, err = zipStore(tmp, entries)
    if ok then
        if not os.rename(tmp, out) then
            ok, err = nil, "无法写入 " .. out
            Safe.probe(os.remove, tmp)
        end
    else
        Safe.probe(os.remove, tmp)
    end
    if not ok then return nil, err end
    Safe.safe(function() logger.info("xread diag export " .. out) end)
    Safe.safe(function() Diag.cleanup() end)
    return out
end
local function listDiagZips(dir)
    local out = {}
    local ok, lfs = Safe.probe(require, "libs/libkoreader-lfs")
    if not ok or type(lfs) ~= "table" or type(lfs.dir) ~= "function" then
        ok, lfs = Safe.probe(require, "lfs")
    end
    if not ok or type(lfs) ~= "table" or type(lfs.dir) ~= "function" then return out end
    Safe.probe(function()
        for name in lfs.dir(dir) do
            if type(name) == "string" and name:match("^xread%-diag%-[%d%-]+%.zip$") then
                out[#out + 1] = { name = name, path = dir .. "/" .. name }
            end
        end
    end)
    return out
end
--- 按名倒序只保留最近 keep 份。
--- @return 删除的文件数
function Diag.cleanup(keep)
    keep = tonumber(keep) or KEEP_ZIPS
    if keep < 1 then keep = 1 end
    local dir = Paths.diagDir()
    local all = listDiagZips(dir)
    local ok_lfs, lfs = Safe.probe(require, "libs/libkoreader-lfs")
    if ok_lfs and type(lfs) == "table" and type(lfs.dir) == "function" then
        Safe.probe(function()
            for name in lfs.dir(dir) do
                if type(name) == "string" and name:match("^xread%-diag%-[%d%-]+%.zip%.") and name:sub(-4) == ".tmp" then
                    Safe.probe(os.remove, dir .. "/" .. name)
                end
            end
        end)
    end
    table.sort(all, function(a, b) return a.name > b.name end)
    local removed = 0
    for i = keep + 1, #all do
        if Safe.probe(os.remove, all[i].path) then removed = removed + 1 end
    end
    if removed > 0 then
        Safe.safe(function() logger.info("xread diag cleanup removed=" .. tostring(removed)) end)
    end
    return removed
end
-- 解析上传配置：返回 url（带尾斜杠）、target（完整目标地址）、auth、cfg_err
local function uploadTargetOf(path, plugin)
    -- 后端地址/账号/密码与插件主设置同源：默认 address + 同一组 username/password，
    -- 避免日志上传和正文请求各用一套凭据。可用 diag_upload_url/diag_upload_auth 覆盖。
    local addr = plugin and SHARED.services.settings_log.getSetting(plugin, "address", "http://192.168.31.65:7777")
        or "http://192.168.31.65:7777"
    local user = plugin and SHARED.services.settings_log.getSetting(plugin, "username", "bingkuomiao") or "bingkuomiao"
    local pass = plugin and SHARED.services.settings_log.getSetting(plugin, "password", "12345678") or "12345678"
    local url = plugin and SHARED.services.settings_log.getSetting(plugin, "diag_upload_url", tostring(addr) .. "/reader3/webdav/diag/") or nil
    if not url or tostring(url) == "" then return nil, nil, nil, "diag_upload_url 未配置" end
    local auth = plugin and SHARED.services.settings_log.getSetting(plugin, "diag_upload_auth", b64(tostring(user) .. ":" .. tostring(pass))) or nil
    local name = tostring(path):match("[^/\\]+$") or "xread-diag.zip"
    if url:sub(-1) ~= "/" then url = url .. "/" end
    return url, url .. name, auth
end
-- 网络层失败原因洗成人话（socket 原文多为英文/带地址）
local function net_reason(msg)
    local s = tostring(msg or "")
    local low = s:lower()
    if low:find("refused", 1, true) or low:find("not connected", 1, true) then
        return "连接被拒绝（后端没启动或端口不对）"
    end
    if low:find("timeout", 1, true) or low:find("timed out", 1, true) then
        return "连接超时（后端无响应）"
    end
    if low:find("unreachable", 1, true) then return "网络不可达" end
    if low:find("network", 1, true) then return "网络错误" end
    return s
end
--- 只算上传目标地址（不发请求）：离线只打包不上传时，界面仍要能显示「本该传到哪」。
function Diag.uploadTarget(path, plugin)
    local _url, target = uploadTargetOf(path, plugin)
    return target
end
--- 上传诊断包到 WebDAV 目录（PUT）。未配置时返回 false, "未配置"。
--- request：网络请求函数（由调用方注入 xread.net.api.request），core 不反向依赖 net 层。
function Diag.upload(path, plugin, request)
    if not path then return false, "no file" end
    local url, target, auth, cfg_err = uploadTargetOf(path, plugin)
    local function fail(msg) return false, msg, target end
    if not url then return fail(cfg_err or "diag_upload_url 未配置") end
    local f = io.open(path, "rb")
    if not f then return fail("open failed") end
    local data = f:read("*a") or ""
    f:close()
    if type(request) ~= "function" then return fail("网络模块未就绪") end
    local ltn12 = require("ltn12")
    local Err = dep("xread.core.err")
    -- 统一发请求：PUT 带 zip 正文，MKCOL 发空正文。
    -- @return ok, code, err_text（网络层错误时 code 为 nil，err_text 是原因）
    local function send(method, req_url, body)
        local headers = { ["Content-Type"] = "application/zip" }
        if auth and tostring(auth) ~= "" then
            headers["Authorization"] = "Basic " .. tostring(auth)
        end
        local source
        if method == "MKCOL" then
            headers["Content-Type"] = nil
            headers["Content-Length"] = "0"
            source = ltn12.source.empty()
        else
            headers["Content-Length"] = tostring(#body)
            source = ltn12.source.string(body)
        end
        local ok_req, res, res_err = Err.safe("misc", "diag.upload", { url = req_url }, function()
            return { request({
                url = req_url, method = method,
                headers = headers,
                source = source,
            }, 30) }
        end)
        if ok_req and type(res) == "table" then
            local ok, code, _headers, err = res[1], res[2], res[3], res[4]
            if ok == true then return true, tonumber(code) end
            return false, tonumber(code), tostring(err or "")
        end
        return false, nil, tostring(res_err or res or "")
    end
    local ok, code, neterr = send("PUT", target, data)
    if ok and code and code >= 200 and code < 300 then return true, target end
    -- HTTP 409 是 WebDAV 最常见的「父目录不存在」：后端只建了 plugin/，
    -- 诊断默认的 diag/ 还没建。连通性测试只读根路径所以正常，导出才暴露。
    -- 先 MKCOL 建目录再重试一次；405 表示目录已存在（RFC 4918），同样重试。
    if code == 409 or code == 404 then
        local mk_ok, mk_code, mk_err = send("MKCOL", url, "")
        local dir_ready = mk_ok and mk_code
            and (mk_code == 201 or mk_code == 200 or mk_code == 204 or mk_code == 405)
        if dir_ready then
            local ok2, code2, err2 = send("PUT", target, data)
            if ok2 and code2 and code2 >= 200 and code2 < 300 then
                return true, target
            end
            if code2 == nil and err2 and err2 ~= "" then
                return fail(net_reason(err2))
            end
            return fail(string.format("HTTP %s（诊断目录已创建，但文件不可写）",
                tostring(code2 or "nil")))
        end
        return fail(string.format("HTTP %s（诊断目录不存在且创建失败：%s）",
            tostring(code), tostring(mk_code or mk_err or "请求失败")))
    end
    if code == nil and neterr and neterr ~= "" then
        -- 网络层失败（无网/超时/连接被拒）：直接给原因，不再显示「HTTP nil」
        return fail(net_reason(neterr))
    end
    return fail(string.format("HTTP %s", tostring(code or "nil")))
end
Diag.zipStore = zipStore
return Diag
