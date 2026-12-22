local ltn12 = require("ltn12")
local json = require("xread.core.json")   -- 0.6.259：统一出口（内置 json 缺 decode 时回退 dkjson）
local md5lib = require("ffi/MD5")     -- md5.sumFile(filename) -> hex string
local lfs = require("libs/libkoreader-lfs")
local Device = require("device")
local _ = require("gettext")
local XUtil = require("xread.core.util")
local logger = require("logger")
local DataStorage = require("datastorage")
local Paths = require("xread.core.paths")
local Err = require("xread.core.err")
local guard = Err.scope("updater", "updater.guard").safe
local guardText = Err.scope("updater", "updater.guard").text
local function probe(fn, ...) return Err.probe("updater", "updater.probe", fn, ...) end
local Updater = {}
Updater.defaultChannel = "stable"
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
local function httpGetRaw(net, url, timeout)
    if type(net) ~= "table" or type(net.request) ~= "function" then return nil, "网络错误" end
    local chunks = {}
    local ok, code = net.request({
        url = url,
        sink = ltn12.sink.table(chunks),
    }, timeout or 30)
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
        .. "&accessToken=" .. tostring(token)
        .. "&v=" .. tostring(cache_bust)
end
function Updater:httpFetchVia(builder, timeout)
    local body, err = httpGetRaw(self.net, builder(), timeout)
    if not body and (err == "HTTP 401" or err == "HTTP 403") and self.client
            and self.client.username then
        local ok = guard(function()
            self.client:login(self.client.username, self.client.password)
        end)
        if ok then
            return httpGetRaw(self.net, builder(), timeout)
        end
    end
    return body, err
end
function Updater:httpFetch(rel, timeout)
    return self:httpFetchVia(function()
        return self:fetchUrl(rel, os.time())
    end, timeout)
end
function Updater:fetchListUrl(cache_bust)
    local root = self:getRawUrlRoot()
    if root then
        return root .. "filelist.json?v=" .. tostring(cache_bust)
    end
    local base = self.client and self.client.address or "http://127.0.0.1:7777"
    local token = (self.client and self.client.accessToken) or ""
    return base .. "/reader3/getWebdavFileList?path=/plugin&accessToken="
        .. tostring(token) .. "&v=" .. tostring(cache_bust)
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
local function safeRelPath(path)
    if type(path) ~= "string" or path == "" then return nil end
    if path:sub(1, 1) == "/" or path:find("\\", 1, true) then return nil end
    if path:find("%.%.") then return nil end     -- 禁 .. 任意段
    if path:sub(1, 1) == "." then return nil end -- 禁隐藏文件
    return path
end
local function ensureDir(path)
    if not path or path == "" then return true end
    if lfs.attributes(path, "mode") == "directory" then return true end
    local util = require("util")
    local ok = guard(util.makePath, path)
    if ok and lfs.attributes(path, "mode") == "directory" then return true end
    local sep = path:sub(1, 1) == "/" and "/" or ""
    local cur = sep
    for seg in path:gmatch("[^/\\]+") do
        cur = (cur == "" or cur == "/") and (cur .. seg) or (cur .. "/" .. seg)
        if not lfs.attributes(cur, "mode") then probe(lfs.mkdir, cur) end
    end
    return lfs.attributes(path, "mode") == "directory"
end
Updater.ensureDirForTest = ensureDir
local function localMd5(path)
    if not lfs.attributes(path, "mode") then return nil end
    local ok, sum = probe(md5lib.sumFile, path)
    if ok then return sum end
    return nil
end
local KEEP_PACKAGES = 3          -- 只保留最近 N 次更新的包与解压目录
local function updatePkgRoot()
    return Paths.updateDir()
end
local function packageBaseName(name)
    local p = tostring(name or ""):gsub("\\", "/")
    p = p:match("[^/]+$") or ""
    local lower = p:lower()
    if lower:match("%.tar%.gz$") then p = p:sub(1, -8)
    elseif lower:match("%.tgz$") or lower:match("%.zip$") then p = p:sub(1, -5) end
    p = p:gsub("[^%w%._%-]", "_")          -- 禁路径分隔与特殊字符
    p = p:gsub("^%.+", "")                 -- 禁隐藏名
    if p == "" then return nil end
    return p
end
local function removeTree(path)
    local mode = lfs.attributes(path, "mode")
    if not mode then return end
    if mode == "directory" then
        local ok, util = probe(require, "ffi/util")
        if ok and util and util.purgeDir then
            probe(util.purgeDir, path)
            return
        end
    end
    probe(os.remove, path)
end
function Updater:cleanBetaLeftovers(plugin_root)
    local root = plugin_root or self.plugin_root or Updater.getPluginRoot()
    if not root then return 0 end
    root = root:gsub("/+$", "")
    local removed = 0
    local ok, iter, obj = Err.safe("misc", "cleanup.beta.list", { root = root }, lfs.dir, root)
    if not ok then return 0 end
    for name in iter, obj do
        if name ~= "." and name ~= ".." then
            local lower = name:lower()
            local hit = lower:find("beta", 1, true) or lower:find("alpha", 1, true)
                or lower:match("%-rc%d") or lower:find("%-test", 1, true)
                or lower:find("%-dev", 1, true)
            if hit then
                local mode = lfs.attributes(root .. "/" .. name, "mode")
                if mode == "directory" or mode == "file" then
                    removeTree(root .. "/" .. name)
                    removed = removed + 1
                end
            end
        end
    end
    if removed > 0 then
        logger.info("xread beta leftovers cleaned:", removed)
    end
    return removed
end
local function noteAppliedPackage(root, base, keep)
    local names = {}
    local f = io.open(root .. "/packages.txt", "r")
    if f then
        for line in f:lines() do
            local n = line:match("^%s*(.-)%s*$")
            if n ~= "" and n ~= base then names[#names + 1] = n end
        end
        f:close()
    end
    names[#names + 1] = base
    local over = #names - keep
    for i = 1, over do
        removeTree(root .. "/" .. names[i])
        removeTree(root .. "/" .. names[i] .. ".bak")   -- 安装失败回滚副本
        for _, e in ipairs({ ".zip", ".tar.gz", ".tgz" }) do
            probe(os.remove, root .. "/" .. names[i] .. e)
        end
    end
    local kept = {}
    for i = math.max(1, over + 1), #names do kept[#kept + 1] = names[i] end
    local w = io.open(root .. "/packages.txt", "w")
    if w then
        w:write(table.concat(kept, "\n") .. "\n")
        w:close()
    end
end
local function packageRelPath(path)
    local p = tostring(path or ""):gsub("\\", "/")
    if p:sub(1, 2) == "./" then p = p:sub(3) end
    local inner = p:match("^xread%.koplugin/(.+)$")
    if inner then p = inner end
    return safeRelPath(p)
end
local function copyFile(src, dst)
    local rf = io.open(src, "rb")
    if not rf then return false end
    local data = rf:read("*a")
    rf:close()
    if not data then return false end
    local dir = dst:match("^(.*)/[^/]+$")
    if dir then ensureDir(dir) end
    local wf = io.open(dst, "wb")
    if not wf then return false end
    local okw = wf:write(data)
    wf:close()
    return okw ~= nil
end
local function atomicReplace(tmp, target)
    if os.rename(tmp, target) then return true end
    local bak = target .. ".xup_bak"
    os.remove(bak)
    local had_old = lfs.attributes(target, "mode") ~= nil
    if had_old then
        if not os.rename(target, bak) then
            os.remove(tmp)
            return false, "无法备份原文件"
        end
    end
    if os.rename(tmp, target) then
        if had_old then os.remove(bak) end
        return true
    end
    if had_old then os.rename(bak, target) end   -- 回滚
    os.remove(tmp)
    return false, "替换失败"
end
function Updater:installArchive(archive_path, expected_name_version, on_progress)
    local local_version = self:getLocalVersion()
    local base = packageBaseName(archive_path)
    if not base then error("更新包名不合法：" .. tostring(archive_path), 0) end
    if not archiveExt(archive_path) then
        error("不支持的更新包格式（仅 zip/tar.gz/tgz）：" .. tostring(archive_path), 0)
    end
    local root = updatePkgRoot()
    ensureDir(root)
    local extract_dir = root .. "/" .. base     -- 与压缩包同名（去扩展名）、同级
    local backup_dir = root .. "/" .. base .. ".bak"   -- 被替换文件的原始副本，失败回滚用
    self._last_package_file = archive_path
    self._last_package_dir = extract_dir
    local arc                     -- 提到 pcall 外，保证任何分支都能 close
    local applied = {}            -- { { target=, bak=路径|"absent" }, ... } 按替换顺序
    local okall, changed, skipped = guardText(function()
        removeTree(extract_dir)
        ensureDir(extract_dir)
        removeTree(backup_dir)
        ensureDir(backup_dir)
        local okreq, Archiver = probe(require, "ffi/archiver")
        if not okreq then error("当前固件不支持压缩包解压：" .. tostring(Archiver), 0) end
        arc = Archiver.Reader:new()
        if not arc:open(archive_path) then error("无法打开更新包", 0) end
        local entries = {}
        for e in arc:iterate() do
            if e.mode == "file" then
                local rel = packageRelPath(e.path)
                if rel then entries[#entries + 1] = { key = e.path, rel = rel } end
            end
        end
        local has_meta = false
        for _, e in ipairs(entries) do
            if e.rel == "_meta.lua" then has_meta = true end
        end
        if not has_meta then error("更新包缺少 _meta.lua", 0) end
        local function backupOnce(rel)
            local target = self.plugin_root .. rel
            if not lfs.attributes(target, "mode") then return "absent" end
            local bak = backup_dir .. "/" .. rel
            if copyFile(target, bak) then return bak end
            return nil
        end
        local changed_n, skipped_n, failed = 0, 0, nil
        for i, e in ipairs(entries) do
            if on_progress then probe(on_progress, i, #entries, e.rel, 0) end
            local content = arc:extractToMemory(e.key)
            if not content then
                failed = failed or {}
                failed[#failed + 1] = e.rel .. "（解压失败）"
            else
                if e.rel == "_meta.lua" then
                    local pv = parseVersionFromFile(content)
                    if not pv then error("更新包缺少版本号", 0) end
                    if local_version and not Updater.isUpgrade(self.channel, pv, local_version) then
                        error("包内版本 " .. tostring(pv)
                            .. " 不高于本地 " .. tostring(local_version) .. "，跳过", 0)
                    end
                    if expected_name_version and tostring(expected_name_version) ~= pv then
                        error("包名版本 " .. tostring(expected_name_version)
                            .. " 与包内版本 " .. tostring(pv) .. " 不符", 0)
                    end
                end
                local epath = extract_dir .. "/" .. e.rel
                local edir = epath:match("^(.*)/[^/]+$")
                if edir then ensureDir(edir) end
                local ef = io.open(epath, "wb")
                if ef then
                    ef:write(content)
                    ef:close()
                end
                local target = self.plugin_root .. e.rel
                local dir = target:match("^(.*)/[^/]+$")
                local dir_ok = true
                if dir then dir_ok = ensureDir(dir) end
                if not dir_ok then
                    failed = failed or {}
                    failed[#failed + 1] = e.rel .. "（无法创建目录：" .. tostring(dir) .. "）"
                end
                local tmp = target .. ".xup_tmp"
                local tf = dir_ok and io.open(tmp, "wb") or nil
                if dir_ok and not tf then
                    failed = failed or {}
                    failed[#failed + 1] = e.rel .. "（无法写入）"
                elseif tf then
                    local wrote = tf:write(content)
                    tf:close()
                    if not wrote then
                        os.remove(tmp)
                        failed = failed or {}
                        failed[#failed + 1] = e.rel .. "（写入不完整，可能是磁盘已满）"
                    elseif e.rel:match("%.lua$") and not probe(loadfile, tmp) then
                        os.remove(tmp)
                        failed = failed or {}
                        failed[#failed + 1] = e.rel .. "（语法校验失败，已跳过）"
                    else
                        local new_md5, old_md5 = localMd5(tmp), localMd5(target)
                        if new_md5 and old_md5 and new_md5 == old_md5 then
                            os.remove(tmp)
                            skipped_n = skipped_n + 1
                        else
                            local bak = backupOnce(e.rel)
                            if not bak then
                                os.remove(tmp)
                                failed = failed or {}
                                failed[#failed + 1] = e.rel .. "（无法备份原文件，已跳过）"
                            else
                                local ok_rep, rep_err = atomicReplace(tmp, target)
                                if ok_rep then
                                    applied[#applied + 1] = { target = target, bak = bak }
                                    changed_n = changed_n + 1
                                else
                                    failed = failed or {}
                                    failed[#failed + 1] = e.rel .. "（" .. tostring(rep_err) .. "）"
                                end
                            end
                        end
                    end
                end
            end
        end
        if failed and #failed > 0 then
            error("以下文件更新失败：\n" .. table.concat(failed, "\n"), 0)
        end
        return changed_n, skipped_n
    end)
    if arc then probe(arc.close, arc) end
    if not okall then
        for i = #applied, 1, -1 do
            local rec = applied[i]
            if rec.bak == "absent" then
                os.remove(rec.target)
            else
                local rb = rec.target .. ".xup_rb"
                if copyFile(rec.bak, rb) then atomicReplace(rb, rec.target) end
            end
        end
        probe(removeTree, extract_dir)
        removeTree(backup_dir)
        error(changed, 0)
    end
    removeTree(backup_dir)       -- 成功：不再需要回滚副本
    noteAppliedPackage(root, base, KEEP_PACKAGES)
    logger.info("xread updater: applied package", tostring(expected_name_version),
        "changed", tostring(changed), "skipped", tostring(skipped),
        "package", archive_path, "extract", extract_dir)
    return changed, skipped
end
function Updater:applyPackage(manifest, on_progress)
    local zip_name = manifest.package
    if not zip_name or zip_name == "" then error("更新清单缺少包名", 0) end
    local ext = archiveExt(zip_name)
    if not ext then error("不支持的更新包格式（仅 zip/tar.gz/tgz）：" .. tostring(zip_name), 0) end
    local base = packageBaseName(zip_name)
    if not base then error("更新包名不合法：" .. tostring(zip_name), 0) end
    local root = updatePkgRoot()
    ensureDir(root)
    local archive_path = root .. "/" .. base .. ext
    local body, err = self:httpFetch(zip_name)
    if not body then error("下载更新包失败：" .. tostring(err), 0) end
    local want_md5 = manifest.package_md5
    if not want_md5 then
        local ok_side, side = guard(function()
            local b = self:httpFetch(zip_name .. ".md5")
            return type(b) == "string" and b:match("^%s*(%x+)%s*$") or nil
        end)
        if ok_side and side then want_md5 = side end
    end
    local f = io.open(archive_path, "wb")
    if not f then error("无法写入更新包：" .. archive_path, 0) end
    local wrote = f:write(body)
    f:close()
    if not wrote then
        os.remove(archive_path)
        error("写入更新包失败（可能磁盘已满）：" .. archive_path, 0)
    end
    local okall, changed, skipped = guardText(function()
        if manifest.package_size and #body ~= tonumber(manifest.package_size) then
            error("更新包大小不符", 0)
        end
        if want_md5 and localMd5(archive_path) ~= want_md5 then
            error("更新包校验不符", 0)
        end
        return self:installArchive(archive_path, manifest.version, on_progress)
    end)
    if not okall then error(changed, 0) end
    return changed, skipped
end
function Updater:findLocalPackages()
    local dir = (self.plugin_root or Updater.getPluginRoot()):gsub("/+$", "") .. "/"
    local out = {}
    local ok, iter, obj = probe(lfs.dir, dir)
    if ok then
        for name in iter, obj do
            local ext = archiveExt(name)
            local path = dir .. name
            if ext and lfs.attributes(path, "mode") == "file" then
                local version = parseVersionFromName(name)
                if version and Updater.channelAllows(self.channel, version) then
                    out[#out + 1] = {
                        name = name,
                        path = path,
                        version = version,
                        size = tonumber(lfs.attributes(path, "size")) or 0,
                        lastModified = tonumber(lfs.attributes(path, "modification")) or 0,
                    }
                end
            end
        end
    end
    return out
end
function Updater:checkLocal()
    local local_version = self:getLocalVersion()
    local best = self:pickLatest(self:findLocalPackages())
    if not best or not Updater.isUpgrade(self.channel, best.version, local_version) then
        return nil
    end
    return {
        package = best.path,
        version = best.version,
        package_size = best.size,
        notes = "",
        local_file = true,
    }, {
        newer = true,
        local_version = local_version,
        remote_version = best.version,
        via = "local",
    }
end
function Updater:applyLocalPackage(manifest, on_progress)
    local src = manifest.package
    if not src or lfs.attributes(src, "mode") ~= "file" then
        error("本地更新包不存在：" .. tostring(src), 0)
    end
    local changed, skipped = self:installArchive(src, manifest.version, on_progress)
    local base = packageBaseName(src)
    local ext = archiveExt(src) or ".zip"
    local dst = updatePkgRoot() .. "/" .. base .. ext
    if src ~= dst then
        local rf = io.open(src, "rb")
        if rf then
            local blob = rf:read("*a")
            rf:close()
            local wf = io.open(dst, "wb")
            if wf then
                wf:write(blob)
                wf:close()
                os.remove(src)
            end
        end
    end
    self._last_package_file = dst
    return changed, skipped
end
function Updater:getLastPackage()
    return self._last_package_file, self._last_package_dir
end
function Updater:apply(manifest, on_progress)
    if type(manifest.package) ~= "string" or manifest.package == "" then
        error("更新清单缺少包名", 0)
    end
    return self:applyPackage(manifest, on_progress)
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
    local fw = is_kindle and kindleFirmware() or _("非 Kindle")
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
