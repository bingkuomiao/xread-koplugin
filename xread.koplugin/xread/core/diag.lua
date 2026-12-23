--
-- 一次点击生成 xread-diag-<时间>.zip（0.7.19 起落在 <data>/xread-diag/ 目录，只留最近 3 份），内含：
--   info.txt            版本、设备、屏幕、KOReader 版本、trace、时间
--   settings/xread.lua  设置快照（token/password 已脱敏）
--   log/xread_debug.log 最近 2MB 诊断日志（含 .1 轮转文件尾部）
--   log/crash.log       KOReader 自身崩溃日志副本（0.7.78：从安装目录复制到
--                       <data>/xread/diag/crash.log 后一并入包；找不到写占位说明）
--   meta/_meta.lua      插件元信息
-- zip 用 store（不压缩），纯 Lua 实现，不依赖设备上有 zip 命令。
-- 清理：Diag.cleanup() 按文件名时间戳保留 <data>/xread-diag/ 下最近 KEEP_ZIPS 份。
--
-- 上传：设置 diag_upload_url 指向 WebDAV 目录（如 …/reader3/webdav/plugin/），
-- 可选 diag_upload_auth 填 Basic 认证串；上传失败不影响本地文件。
local Safe = require("xread.core.err").scope("diag")
local SHARED = require("xread.core.shared")
local Trace = require("xread.core.trace")
local Diag = {}
local Paths = require("xread.core.paths")
-- 0.6.259：这里原来直接用全局 logger。诊断包在菜单里导出时全局 logger 可能是 nil，
-- 于是「导出成功」这一行自己抛异常（[ERR] diag.lua:236 attempt to index global 'logger'）。
-- 模块内只用一次，直接本地 require，不依赖全局是否就绪。
local logger = require("logger")
local MAX_LOG = 2 * 1024 * 1024
local MAX_LOG1 = 1024 * 1024
local MAX_CRASH = 2 * 1024 * 1024  -- 0.7.78：crash.log 副本上限，避免把超大文件塞进包
local KEEP_ZIPS = 3
-- 依赖惰性加载：单测可直接 require 本模块测 zip，不必拉起整个 KOReader 栈。
local function dep(name) return require(name) end
-- ---------------- zip（store） ----------------
local bit = require("bit")
local band, bxor, rshift, lshift = bit.band, bit.bxor, bit.rshift, bit.lshift
-- ---------------- Base64（Basic 认证用，不依赖外部模块） ----------------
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
    for _, e in ipairs(entries) do
        local name, data = e[1], e[2] or ""
        local crc = crc32(data)
        local hdr = "PK\3\4" .. u16(20) .. u16(0) .. u16(0) .. u16(tm) .. u16(dt)
            .. u32(crc) .. u32(#data) .. u32(#data) .. u16(#name) .. u16(0) .. name
        f:write(hdr, data)
        cd[#cd + 1] = "PK\1\2" .. u16(20) .. u16(20) .. u16(0) .. u16(0)
            .. u16(tm) .. u16(dt) .. u32(crc) .. u32(#data) .. u32(#data)
            .. u16(#name) .. u16(0) .. u16(0) .. u16(0) .. u16(0)
            .. u32(0) .. u32(offset) .. name
        offset = offset + #hdr + #data
    end
    local cd_start = offset
    for _, c in ipairs(cd) do
        f:write(c)
        offset = offset + #c
    end
    f:write("PK\5\6" .. u16(0) .. u16(0) .. u16(#cd) .. u16(#cd)
        .. u32(offset - cd_start) .. u32(cd_start) .. u16(0))
    f:close()
    return true
end
-- ---------------- 采集 ----------------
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
    -- 0.6.223：优先使用调用方传进来的插件对象。PluginLoader 给每个插件挂了
    -- `plugin.path`；旧实现只看 SHARED.plugin.path，而 SHARED.plugin 在部分
    -- 时序下是空的，于是 info/meta 全落到 "."（真机诊断包 version=?、meta 0 字节）。
    local p
    if plugin and plugin.path and tostring(plugin.path) ~= "" then
        p = tostring(plugin.path)
    else
        local ok, v = Safe.safe(function()
            return tostring(SHARED and SHARED.plugin and SHARED.plugin.path or "")
        end)
        p = ok and v or ""
    end
    if p == "" then return "." end
    -- PluginLoader 在模拟器/部分设备上传的是相对路径（plugins/xread.koplugin）。
    -- 诊断包里写绝对路径，收包人才能确认 meta 到底读的是哪一份。
    if p:sub(1, 1) ~= "/" and not p:match("^%a:[/\\]") then
        -- 0.6.259：裸 require("lfs") 在 KOReader 里没有这个模块名（真实模块是
        -- libs/libkoreader-lfs），真机表现为 info.txt 路径退化成相对路径，并在
        -- 日志里留一条 [ERR] module 'lfs' not found。
        local ok, cwd = Safe.safe(function() return require("libs/libkoreader-lfs").currentdir() end)
        if ok and cwd and cwd ~= "" then return cwd .. "/" .. p end
    end
    return p
end
-- ---------------- KOReader crash.log 副本（0.7.78） ----------------
-- KOReader 的 crash.log 由启动脚本把 stdout/stderr 重定向生成，落在 KOReader
-- 安装目录（Kindle: koreader/；Kobo: .adds/koreader/；Cervantes: /mnt/private/koreader）。
-- 诊断导出跑在子进程里，DataStorage:getDataDir() 会退化成 "."（见 info.txt），
-- 因此不能只靠 DataStorage：优先从 pluginRoot 上溯推导，再逐层兜底。
local function koreaderDirFromPlugin(root)
    if type(root) ~= "string" or root == "" or root == "." then return nil end
    local r = root:gsub("/+$", "")
    -- <koreader>/plugins/xread.koplugin -> <koreader>
    local base = r:match("^(.*)/plugins/[^/]+$")
    if base and base ~= "" then return base end
    -- 兜底：上溯两级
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
    -- 1) 从插件根上溯（子进程里最可靠：plugin.path 是绝对路径）
    local kr = koreaderDirFromPlugin(pluginRoot(plugin))
    if kr then add(kr) end
    -- 2) DataStorage dataDir（主进程可靠）
    Safe.safe(function()
        local ds = dep("datastorage")
        if ds and ds.getDataDir then add(ds:getDataDir()) end
    end)
    -- 3) Paths.root() 的上一级即 <data>，crash.log 就在 <data>/crash.log
    Safe.safe(function()
        local parent = Paths.root():gsub("/+$", ""):match("^(.*)/[^/]+$")
        if parent and parent ~= "" then add(parent) end
    end)
    -- 4) cwd（子进程常以 KOReader 根目录为工作目录）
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
--- 把 KOReader 的 crash.log 复制一份到诊断日志文件夹 <data>/xread/diag/crash.log。
--- 只保留尾部 MAX_CRASH（崩溃信息在末尾），不影响原文件。
--- @return dest_path, size 或 nil, err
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
    local fout = io.open(dst, "wb")
    if not fout then fin:close(); return nil, "open dest failed" end
    local total = 0
    while true do
        local chunk = fin:read(64 * 1024)
        if not chunk or chunk == "" then break end
        fout:write(chunk)
        total = total + #chunk
    end
    fout:close()
    fin:close()
    return dst, total
end
local SECRET_PATTERNS = {
    { '(%["?token"?%]%s*=%s*")[^"]*"', '%1***"' },
    { '(%["?password"?%]%s*=%s*")[^"]*"', '%1***"' },
    { '(%["?access_token"?%]%s*=%s*")[^"]*"', '%1***"' },
}
local function maskSettings(text)
    if type(text) ~= "string" then return "" end
    for _, p in ipairs(SECRET_PATTERNS) do
        text = text:gsub(p[1], p[2])
    end
    return text
end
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
        -- 模块上下文里没有全局 Screen；优先用 device.screen，测试桩再兼容全局 Screen。
        local device = require("device")
        local scr = device.screen or Screen
        if scr and scr.getWidth then sw, sh = scr:getWidth(), scr:getHeight() end
    end)
    local trace = "-"
    Safe.safe(function() trace = tostring(SHARED and Trace.open_trace or "-") end)
    return table.concat({
        "阅读X 诊断包",
        "format=2",
        "time=" .. os.date("%Y-%m-%d %H:%M:%S"),
        "version=" .. tostring(meta.version or "?"),
        "fullname=" .. tostring(meta.fullname or "?"),
        "model=" .. model,
        "koreader=" .. kver,
        "screen=" .. sw .. "x" .. sh,
        "trace=" .. trace,
        "dataDir=" .. tostring(dep("datastorage"):getDataDir()),
        "pluginRoot=" .. root,
    }, "\n") .. "\n"
end
--- 生成诊断包，返回 path 或 nil, err
function Diag.export(plugin)
    -- 0.7.19：诊断包统一放进 <data>/xread-diag/（与日志同目录），不再散在数据目录根下
    local dir = Paths.diagDir()
    Safe.safe(function() require("util").makePath(dir) end)
    local stamp = os.date("%Y%m%d-%H%M%S")
    local out = string.format("%s/xread-diag-%s.zip", dir, stamp)
    local log_path = Paths.debugLogPath()
    local root = pluginRoot(plugin)
    local log1 = readTail(log_path .. ".1", MAX_LOG1)
    -- 0.7.78：导出前先把 KOReader 的 crash.log 复制一份到诊断日志文件夹，
    -- 再把副本内容纳入包。native 层崩溃时 xread_debug.log 来不及写，crash.log
    -- 是唯一线索；找不到就写占位说明，不影响导出。
    local crash_copy, crash_size = Diag.copyCrashLog(plugin)
    local crash_data
    if crash_copy then crash_data = readHead(crash_copy, MAX_CRASH) end
    local entries = {
        { "info.txt", Diag.buildInfo(plugin) },
        { "settings/xread.lua", settingsText() },
        { "meta/_meta.lua", readHead(root .. "/_meta.lua", 4096) or "(missing _meta.lua)\n" },
        { "log/xread_debug.log", readTail(log_path, MAX_LOG) or "(no log)\n" },
        -- 0.6.223：设备上通常没有轮转文件。写占位说明，而不是 0 字节条目，
        -- 否则收包的人无法区分「文件存在但内容丢了」和「本来就没有轮转日志」。
        { "log/xread_debug.log.1", log1 or "(no rotated log)\n" },
        -- 0.7.78：KOReader crash.log 副本（找不到原文件时写占位）
        { "log/crash.log", crash_data or "(no KOReader crash.log found)\n" },
    }
    Safe.safe(function()
        logger.info("xread diag crash.log " .. (crash_copy or "not found") ..
            (crash_size and (" size=" .. tostring(crash_size)) or ""))
    end)
    local ok, err = zipStore(out, entries)
    if not ok then return nil, err end
    Safe.safe(function() logger.info("xread diag export " .. out) end)
    -- 只留最近几份：导出即清理（启动时 initLogTap 也会调一次）
    Safe.safe(function() Diag.cleanup() end)
    return out
end
-- ---------------- 清理 ----------------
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
--- 清理诊断包：仅 <data>/xread-diag/ 下的 xread-diag-YYYYMMDD-HHMMSS.zip，
--- 按名倒序只保留最近 keep 份。
--- @return 删除的文件数
function Diag.cleanup(keep)
    keep = tonumber(keep) or KEEP_ZIPS
    if keep < 1 then keep = 1 end
    local all = listDiagZips(Paths.diagDir())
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
    -- 0.7.13：兜底地址跟着当前后端走（原来写死 192.168.31.51，换机器后诊断包传错地方）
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
    -- 0.6.224：失败时也把后端目标路径带回去，设置页不再只能显示前端本地文件。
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
            -- 0.7.19：网络层失败带上原因（原来是「HTTP nil」，用户完全看不懂）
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
