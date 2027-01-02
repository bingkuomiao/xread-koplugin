-- xread/menus/wallpaper_sync.lua
-- 0.7.76：把后端 WebDAV 的 /wallpaper 目录同步到本机 <data>/xread/wallpaper/。
--
-- 通道沿用 menus/updater.lua 的 getWebdavFileList / getWebdavFile（带 accessToken、
-- 401/403 自动重登），只换目录名（/plugin → /wallpaper）与筛选（更新包 → 图片）。
-- 纯逻辑模块，不碰 UI；壁纸二进制在调用方子进程内直接写盘，本模块只把
-- 图片字节交回（table.concat 的二进制安全字符串），由调用方落盘。
--
-- 增量：本地同名 + 同大小 且（远端无 md5 或本地 md5 一致）则跳过；
--       远端同名 .md5 sidecar 存在时用它做下载后强校验。
-- 0.7.83：严格镜像——列目录成功后，本地 wallpaper 目录里不在远端图片清单中的
--       旧图片/文件/子目录一律删除，保持本机与后端 WebDAV /wallpaper 完全一致。
-- raw 模式（本地测试）：XREAD_WALLPAPER_URL 指向列表根，列目录读 <root>wallpaper_list.json，
--       下载 <root><文件名>；未设置走 webdav。
local json = require("xread.core.json")
local md5lib = require("ffi/MD5")
local lfs = require("libs/libkoreader-lfs")
local XUtil = require("xread.core.util")
local Paths = require("xread.core.paths")
local Err = require("xread.core.err")
local logger = require("logger")
local guard = Err.scope("wallpaper", "wallpaper.guard").safe
local probe = Err.probe
local M = {}
local IMAGE_EXT = { png = true, jpg = true, jpeg = true, gif = true, bmp = true, webp = true }
local MAX_LIST_BYTES = 4 * 1024 * 1024
local MAX_IMAGE_BYTES = 32 * 1024 * 1024
local MAX_MD5_BYTES = 4096
--- 是否图片文件（按扩展名，忽略大小写）
function M.isImage(name)
    local ext = tostring(name or ""):lower():match("%.([%w]+)$")
    return ext ~= nil and IMAGE_EXT[ext] == true
end
--- 文件名清洗：只取最后一段，拒绝路径穿越
local function safeName(name)
    local s = tostring(name or ""):match("[^/\\]+$")
    if not s or s == "." or s == ".." then return nil end
    return s
end
--- URL 编码：保留字母数字与 ._-/，其余按字节百分号编码
local function enc(s)
    return (tostring(s):gsub("[^%w%._%-/]", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end
--- accessToken 查询参数编码：在 enc 基础上同时编码路径分隔符
local function enc_token(s)
    return (enc(s):gsub("/", "%%2F"))
end
--- 递归建目录（lfs，纯叶子，不依赖 KOReader util）
local function mkdirAll(p)
    if lfs.attributes(p, "mode") == "directory" then return true end
    local parent = p:match("^(.*)/[^/]+$")
    if parent and parent ~= p then mkdirAll(parent) end
    lfs.mkdir(p)
    return lfs.attributes(p, "mode") == "directory"
end
--- 递归删除文件或目录（用于镜像清理；返回 true 表示目标已不存在）
local function removePath(p)
    local mode = lfs.attributes(p, "mode")
    if not mode then return true end
    if mode == "directory" then
        local names = {}
        local ok = Err.safe("wallpaper", "remove.list", nil, function()
            for name in lfs.dir(p) do
                if name ~= "." and name ~= ".." then names[#names + 1] = name end
            end
        end)
        if not ok then return false end
        for _, name in ipairs(names) do
            removePath(p .. "/" .. name)
        end
    end
    return os.remove(p) and true or (lfs.attributes(p, "mode") == nil)
end
--- 下载到二进制字符串（不抛错，返回 nil, err）
local function httpGetRaw(net, url, timeout, max_bytes)
    if type(net) ~= "table" or type(net.request) ~= "function" then return nil, "网络错误" end
    local limit = tonumber(max_bytes) or MAX_IMAGE_BYTES
    local chunks, total, overflow = {}, 0, false
    local sink = function(chunk)
        if not chunk then return 1 end
        total = total + #chunk
        if total > limit then overflow = true; return nil, "response too large" end
        chunks[#chunks + 1] = chunk
        return 1
    end
    local ok, code, _, err = net.request({
        url = url, method = "GET",
        sink = sink,
    }, timeout or 30)
    if overflow then return nil, "响应超过上限" end
    if not ok then return nil, "网络错误：" .. tostring(err or "") end
    if tonumber(code) ~= 200 then return nil, "HTTP " .. tostring(code) end
    return table.concat(chunks)
end
local function localMd5(path)
    local ok, v = probe("wallpaper", "wallpaper.md5", function()
        return md5lib.sumFile(path)
    end)
    return ok and v or nil
end
function M:new(opts)
    opts = opts or {}
    local o = { client = opts.client, net = opts.net }
    setmetatable(o, { __index = M })
    return o
end
--- raw 模式根目录（带尾斜杠）；未设置返回 nil（webdav 模式）
function M:rawRoot()
    local env = os.getenv("XREAD_WALLPAPER_URL")
    if env and env ~= "" then
        if env:sub(-1) ~= "/" then env = env .. "/" end
        return env
    end
    return nil
end
--- 列目录 URL
function M:listUrl(cache_bust)
    local root = self:rawRoot()
    if root then return root .. "wallpaper_list.json?v=" .. tostring(cache_bust) end
    local base = (self.client and self.client.address) or "http://127.0.0.1:7777"
    local token = (self.client and self.client.accessToken) or ""
    return base .. "/reader3/getWebdavFileList?path=/wallpaper&accessToken="
        .. enc_token(token) .. "&v=" .. tostring(cache_bust)
end
--- 单文件下载 URL
function M:fileUrl(name, cache_bust)
    local root = self:rawRoot()
    if root then return root .. enc(name) .. "?v=" .. tostring(cache_bust) end
    local base = (self.client and self.client.address) or "http://127.0.0.1:7777"
    local token = (self.client and self.client.accessToken) or ""
    return base .. "/reader3/getWebdavFile?path=/wallpaper/" .. enc(name)
        .. "&accessToken=" .. enc_token(token) .. "&v=" .. tostring(cache_bust)
end
--- 带重登的 GET：builder 每次现取 URL（webdav token 重登后会变）
function M:fetchVia(builder, timeout, max_bytes)
    local body, err = httpGetRaw(self.net, builder(), timeout, max_bytes)
    if not body and (err == "HTTP 401" or err == "HTTP 403") and self.client
            and self.client.username then
        local ok = guard(function()
            self.client:login(self.client.username, self.client.password)
        end)
        if ok then return httpGetRaw(self.net, builder(), timeout, max_bytes) end
    end
    return body, err
end
--- 解析目录清单，返回图片候选数组 { name, size, lastModified, md5 }
local function extractList(body)
    local ok, decoded = guard(json.decode, body)
    if not ok or type(decoded) ~= "table" then return nil, "目录清单格式无效" end
    XUtil.sanitizeJson(decoded)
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
            local raw = e.name or tostring(e.path or ""):match("[^/]+$")
            local name = safeName(raw)
            if name and M.isImage(name) then
                out[#out + 1] = {
                    name = name,
                    size = tonumber(e.size),
                    lastModified = tonumber(e.lastModified) or 0,
                    md5 = type(e.md5) == "string" and e.md5:match("^%s*(%x+)%s*$") or nil,
                }
            end
        end
    end
    table.sort(out, function(a, b) return a.name < b.name end)
    return out
end
--- 同步主流程
--- @param opts table { on_progress = function(done, total, name), timeout = 秒 }
--- @return table { ok, downloaded, skipped, failed, err, names }
function M:sync(opts)
    opts = opts or {}
    local on_progress = opts.on_progress
    local timeout = tonumber(opts.timeout) or 30
    local result = { ok = false, downloaded = 0, skipped = 0, failed = 0,
        removed = 0, names = {}, removed_names = {} }
    local ok_list, body, err = guard(function()
        return self:fetchVia(function() return self:listUrl(os.time()) end, 6, MAX_LIST_BYTES)
    end)
    if not ok_list then
        result.err = "读取壁纸目录失败：" .. tostring(err or "未知错误")
        return result
    end
    if not body then
        result.err = "读取壁纸目录失败：" .. tostring(err or "网络错误")
        return result
    end
    local ok_ex, list, ex_err = guard(extractList, body)
    if not ok_ex or not list then
        result.err = tostring(ex_err or "目录清单格式无效")
        return result
    end
    local dir = Paths.wallpaperDir()
    if not mkdirAll(dir) then
        result.err = "无法创建壁纸目录：" .. tostring(dir)
        return result
    end
    local total = #list
    for i, item in ipairs(list) do
        local name = item.name
        local target = dir .. "/" .. name
        local tmp = target .. ".xwp_tmp." .. tostring({}):match("0x%x+") .. "." .. tostring(os.time())
        local skip = false
        -- 增量：本地同名 + 同大小 + md5 一致（或无 md5）则跳过
        local local_size = lfs.attributes(target, "size")
        if local_size and item.size and local_size == item.size then
            if not item.md5 then
                skip = true
            else
                local h = localMd5(target)
                if h and h:lower() == item.md5:lower() then skip = true end
            end
        end
        if skip then
            result.skipped = result.skipped + 1
        else
            local got, gerr = self:fetchVia(function()
                return self:fileUrl(name, os.time())
            end, timeout, MAX_IMAGE_BYTES)
            if not got then
                result.failed = result.failed + 1
                logger.warn("[XRead][wallpaper] download failed", name, tostring(gerr))
            else
                -- size 校验
                if item.size and #got ~= item.size then
                    result.failed = result.failed + 1
                    logger.warn("[XRead][wallpaper] size mismatch", name, #got, item.size)
                else
                    -- 写入临时文件
                    local f = io.open(tmp, "wb")
                    if not f then
                        result.failed = result.failed + 1
                    else
                        local wrote = f:write(got)
                        local closed = f:close()
                        if not wrote or not closed then
                            probe("wallpaper", "wallpaper.rmtmp", os.remove, tmp)
                            result.failed = result.failed + 1
                        else
                            -- md5 sidecar 强校验（远端列目录无 md5 时尝试同名 .md5）
                            local want = item.md5
                            if not want then
                                local ok_side, side = guard(function()
                                    local b = self:fetchVia(function()
                                        return self:fileUrl(name .. ".md5", os.time())
                                    end, 8, MAX_MD5_BYTES)
                                    return type(b) == "string" and b:match("^%s*(%x+)%s*$") or nil
                                end)
                                if ok_side and side then want = side end
                            end
                            local md5_ok = true
                            if want then
                                local h = localMd5(tmp)
                                md5_ok = (h and h:lower() == want:lower()) or false
                            end
                            if not md5_ok then
                                probe("wallpaper", "wallpaper.rmbad", os.remove, tmp)
                                result.failed = result.failed + 1
                                logger.warn("[XRead][wallpaper] md5 mismatch", name)
                            else
                                -- 原子替换：直接 rename 覆盖，失败时保留旧壁纸并清理临时文件
                                if os.rename(tmp, target) then
                                    result.downloaded = result.downloaded + 1
                                    result.names[#result.names + 1] = name
                                else
                                    probe("wallpaper", "wallpaper.rmtmp2", os.remove, tmp)
                                    result.failed = result.failed + 1
                                end
                            end
                        end
                    end
                end
            end
        end
        if on_progress then
            guard(on_progress, i, total, name)
        end
    end
    -- 0.7.83：镜像清理。仅在成功拿到远端清单后执行：本地目录中所有不在远端
    -- 图片清单里的条目（旧壁纸、其他文件、子目录、残留临时文件）都自动删除，
    -- 保证「本地文件夹内容 = 后端 WebDAV /wallpaper 图片清单」。
    local keep = {}
    for _, item in ipairs(list) do keep[item.name] = true end
    guard(function()
        local names = {}
        for name in lfs.dir(dir) do
            if name ~= "." and name ~= ".." and not keep[name] then
                names[#names + 1] = name
            end
        end
        table.sort(names)
        for _, name in ipairs(names) do
            local path = dir .. "/" .. name
            if removePath(path) then
                result.removed = result.removed + 1
                result.removed_names[#result.removed_names + 1] = name
                logger.info("[XRead][wallpaper] removed extra", name)
            else
                logger.warn("[XRead][wallpaper] remove extra failed", name)
            end
        end
    end)
    result.ok = true
    result.total = total
    return result
end
return M
