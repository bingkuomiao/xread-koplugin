-- xread/menus/updater_package.lua — 0.8.60：更新包校验、安装与本地包管理子模块。
local M = {}; function M.setup(deps)
    local Updater, Err, guard, guardText, probe = deps.Updater, deps.Err, deps.guard, deps.guardText, deps.probe
    local lfs, md5lib, logger, archiveExt, paths_update, paths_update_local, pvf, pvn = deps.lfs, deps.md5lib, deps.logger, deps.archiveExt, deps.paths_update, deps.paths_update_local, deps.parseVersionFromFile, deps.parseVersionFromName
local function safeRelPath(path)
    if type(path) ~= "string" or path == "" then return nil end
    if path:sub(1, 1) == "/" or path:find("\\", 1, true) then return nil end
    if path:find("%.%.") then return nil end     -- 禁 .. 任意段
    if path:sub(1, 1) == "." then return nil end -- 禁隐藏文件
    if path:find("[%z\1-\31]") then return nil end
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
    return paths_update()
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
function Updater:recoverInterruptedInstall()
    local root = updatePkgRoot()
    local ok, iter, obj = probe(lfs.dir, root)
    if not ok then return 0 end
    local names = {}
    for name in iter, obj do
        if tostring(name):match("%.journal$") then names[#names + 1] = tostring(name) end
    end
    local recovered = 0
    for _, name in ipairs(names) do
        local jpath = root .. "/" .. name
        local f = io.open(jpath, "r")
        if f then
            local target_root, backup_dir, entries = nil, nil, {}
            for line in f:lines() do
                local cr = line:match("^plugin_root=(.+)$")
                local bd = line:match("^backup_dir=(.+)$")
                local kind, rel = line:match("^(%a+)\t(.+)$")
                if cr then target_root = cr
                elseif bd then backup_dir = bd
                elseif kind and rel and safeRelPath(rel) then
                    entries[#entries + 1] = { kind = kind, rel = rel }
                end
            end
            f:close()
            local recover_failed = false
            if target_root and target_root ~= "" and backup_dir then
                for i = #entries, 1, -1 do
                    local e = entries[i]
                    local target = target_root .. e.rel
                    if e.kind == "old" then
                        local bak = backup_dir .. "/" .. e.rel
                        if lfs.attributes(bak, "mode") == "file" then
                            local rb = target .. ".xup_rb"
                            if copyFile(bak, rb) then
                                local ok_rep = atomicReplace(rb, target)
                                if not ok_rep then
                                    recover_failed = true
                                    probe(os.remove, rb)
                                end
                            else
                                recover_failed = true
                            end
                        else
                            recover_failed = true
                        end
                    elseif e.kind == "new" then
                        if lfs.attributes(target, "mode") ~= nil then
                            local ok_rm = probe(os.remove, target)
                            if not ok_rm and lfs.attributes(target, "mode") ~= nil then
                                recover_failed = true
                            end
                        end
                    end
                end
            end
            if recover_failed then
                logger.warn("xread updater: keep interrupted install journal for retry", name)
            else
                probe(os.remove, jpath)
                local base = name:gsub("%.journal$", "")
                removeTree(root .. "/" .. base)
                removeTree(root .. "/" .. base .. ".bak")
                recovered = recovered + 1
                logger.info("xread updater: recovered interrupted install", name)
            end
        end
    end
    return recovered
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
    local journal_path = root .. "/" .. base .. ".journal"
    self._last_package_file = archive_path
    self._last_package_dir = extract_dir
    local arc                     -- 提到 pcall 外，保证任何分支都能 close
    local applied = {}            -- { { target=, bak=路径|"absent" }, ... } 按替换顺序
    local journal_entries = {}
    local okall, changed, skipped = guardText(function()
        removeTree(extract_dir)
        ensureDir(extract_dir)
        removeTree(backup_dir)
        ensureDir(backup_dir)
        probe(os.remove, journal_path)
        local okreq, Archiver = probe(require, "ffi/archiver")
        if not okreq then error("当前固件不支持压缩包解压：" .. tostring(Archiver), 0) end
        arc = Archiver.Reader:new()
        if not arc:open(archive_path) then error("无法打开更新包", 0) end
        local entries, seen = {}, {}
        for e in arc:iterate() do
            if e.mode == "file" then
                local rel = packageRelPath(e.path)
                if rel then
                    if seen[rel] then error("更新包存在重复路径：" .. tostring(rel), 0) end
                    seen[rel] = true
                    entries[#entries + 1] = { key = e.path, rel = rel }
                end
            end
        end
        local has_meta = false
        for _, e in ipairs(entries) do
            if e.rel == "_meta.lua" then has_meta = true end
        end
        if not has_meta then error("更新包缺少 _meta.lua", 0) end
        -- 阶段一：全部解压到暂存目录并校验，期间不触碰正在运行的插件文件。
        local failed = {}
        for i, e in ipairs(entries) do
            if on_progress then probe(on_progress, i, #entries, e.rel, 0) end
            local content = arc:extractToMemory(e.key)
            if not content then
                failed[#failed + 1] = e.rel .. "（解压失败）"
            else
                if e.rel == "_meta.lua" then
                    local pv = pvf(content)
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
                local wrote_staged = false
                if ef then wrote_staged = ef:write(content); ef:close() end
                if not wrote_staged then
                    failed[#failed + 1] = e.rel .. "（暂存写入失败，可能是磁盘已满）"
                elseif e.rel:match("%.lua$") and not probe(loadfile, epath) then
                    failed[#failed + 1] = e.rel .. "（语法校验失败，已跳过）"
                end
            end
        end
        if #failed > 0 then
            error("以下文件更新失败：\n" .. table.concat(failed, "\n"), 0)
        end
        -- 阶段二：备份所有将被替换的旧文件，并落盘恢复日志。
        for _, e in ipairs(entries) do
            local target = self.plugin_root .. e.rel
            local had_old = lfs.attributes(target, "mode") ~= nil
            if had_old then
                local bak = backup_dir .. "/" .. e.rel
                if not copyFile(target, bak) then
                    error("无法备份原文件：" .. tostring(e.rel), 0)
                end
            end
            journal_entries[#journal_entries + 1] = { rel = e.rel, had_old = had_old, target = target }
        end
        local jlines = { "plugin_root=" .. tostring(self.plugin_root), "backup_dir=" .. backup_dir }
        for _, e in ipairs(journal_entries) do
            jlines[#jlines + 1] = (e.had_old and "old\t" or "new\t") .. e.rel
        end
        local jtmp = journal_path .. ".tmp"
        local jf = io.open(jtmp, "w")
        local jw = jf and jf:write(table.concat(jlines, "\n") .. "\n")
        if jf then jf:close() end
        if not jw or not os.rename(jtmp, journal_path) then
            probe(os.remove, jtmp)
            error("无法写入更新恢复日志，已中止安装", 0)
        end
        -- 阶段三：提交。每文件先写临时文件再原子替换；中途失败/断电由恢复日志回滚。
        local changed_n, skipped_n = 0, 0
        local had_old_map = {}
        for _, je in ipairs(journal_entries) do had_old_map[je.rel] = je.had_old end
        for _, e in ipairs(entries) do
            local epath = extract_dir .. "/" .. e.rel
            local target = self.plugin_root .. e.rel
            local dir = target:match("^(.*)/[^/]+$")
            local dir_ok = true
            if dir then dir_ok = ensureDir(dir) end
            local tmp = target .. ".xup_tmp"
            if not dir_ok or not copyFile(epath, tmp) then
                probe(os.remove, tmp)
                error("无法写入目标文件：" .. tostring(e.rel), 0)
            end
            local new_md5, old_md5 = localMd5(tmp), localMd5(target)
            if new_md5 and old_md5 and new_md5 == old_md5 then
                probe(os.remove, tmp)
                skipped_n = skipped_n + 1
            else
                local ok_rep, rep_err = atomicReplace(tmp, target)
                if not ok_rep then
                    probe(os.remove, tmp)
                    error("无法替换文件：" .. tostring(e.rel) .. "（" .. tostring(rep_err) .. "）", 0)
                end
                local bak = had_old_map[e.rel] and (backup_dir .. "/" .. e.rel) or "absent"
                applied[#applied + 1] = { target = target, bak = bak }
                changed_n = changed_n + 1
            end
        end
        return changed_n, skipped_n
    end)
    if arc then probe(arc.close, arc) end
    if not okall then
        local failed_rb = {}
        for i = #applied, 1, -1 do
            local rec = applied[i]; local restored = false; local rb = rec.target .. ".xup_rb"
            if rec.bak == "absent" then os.remove(rec.target); restored = lfs.attributes(rec.target, "mode") == nil
            else restored = copyFile(rec.bak, rb) and atomicReplace(rb, rec.target) and true or false; if not restored then probe(os.remove, rb) end end
            if not restored then failed_rb[#failed_rb + 1] = rec.target end
        end
        probe(removeTree, extract_dir)
        if #failed_rb == 0 then probe(os.remove, journal_path); removeTree(backup_dir)
        else logger.warn("xread updater: rollback incomplete, keep journal", table.concat(failed_rb, ",")) end
        error(changed, 0)
    end
    probe(os.remove, journal_path)
    removeTree(backup_dir)       -- 成功：不再需要回滚副本
    noteAppliedPackage(root, base, KEEP_PACKAGES)
    logger.info("xread updater: applied package", tostring(expected_name_version),
        "changed", tostring(changed), "skipped", tostring(skipped),
        "package", archive_path, "extract", extract_dir)
    if logger.xreadLogBoundary then
        logger.xreadLogBoundary(string.format("upgrade applied package=%s runtime=%s restart_required=true",
            tostring(expected_name_version), tostring(logger.xreadRuntimeVersion and logger.xreadRuntimeVersion() or "?")))
    end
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
    if type(want_md5) ~= "string" or want_md5 == "" then
        error("更新包缺少 MD5 校验值，已拒绝安装", 0)
    end
    want_md5 = want_md5:lower()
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
        if want_md5 and tostring(localMd5(archive_path) or ""):lower() ~= want_md5 then
            error("更新包校验不符", 0)
        end
        return self:installArchive(archive_path, manifest.version, on_progress)
    end)
    if not okall then error(changed, 0) end
    return changed, skipped
end
function Updater:findLocalPackages()
    local dir = (paths_update_local and paths_update_local() or (paths_update() .. "/local")):gsub("/+$", "") .. "/"
    local out = {}
    local ok, iter, obj = probe(lfs.dir, dir)
    if ok then
        for name in iter, obj do
            local ext = archiveExt(name)
            local path = dir .. name
            if ext and lfs.attributes(path, "mode") == "file" then
                local version = pvn(name)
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
    return M
end
return M
