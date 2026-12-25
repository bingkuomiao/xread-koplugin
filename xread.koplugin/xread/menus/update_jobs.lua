-- xread.koplugin/xread/menus/update_jobs.lua
local _ = require("gettext")
local T = require("ffi/util").template
local M = {}; local UPDATE_PROGRESS_INTERVAL_MS = 1000
function M.setup(deps)
    local D = deps
    local seq = 0
    local api = {}
    local function result_path()
        seq = seq + 1
        local dir = os.getenv("TMPDIR")
        if not dir or dir == "" then dir = "/tmp" end
        return string.format("%s/xread_update_check_%d_%d.json", dir, os.time(), seq)
    end
    function api.resultPath() return result_path() end
    function api.cancelAboutFetch(self)
        self._about_fetch_token = (tonumber(self._about_fetch_token) or 0) + 1
        D.Timer.cancel("menu.update.about_fetch"); D.Timer.cancel("menu.update.about_slow_hint")
        local req = self._about_fetch_req; self._about_fetch_req = nil
        if req and D.AsyncHttp and type(D.AsyncHttp.cancel) == "function" then D.guard(function() D.AsyncHttp.cancel(req) end) end
        self._about_server_fetching = nil
    end
    function api.childUpdateCheck(self, path, Shared, checkBest)
        local function writeResult(tbl)
            local ok_enc, text = D.guard(function() return D.json.encode(tbl) end)
            if ok_enc and type(text) == "string" then D.Subproc.writeAtomic(path, text) end
        end
        local ok, res, res_err = D.guard(function()
            local client = self.client
            client:syncSettings(function(k, d) return Shared.services.settings_log.getSetting(self, k, d) end, { detach = true })
            local manifest, info = checkBest(D.makeUpdater(client, D.Net))
            return { ok = true, manifest = manifest, info = info }
        end)
        if ok and type(res) == "table" then
            writeResult(res)
        else
            writeResult({ ok = false, err = tostring(res_err or res) })
        end
    end
    function api.runUpdateCheckAsync(plugin, on_done, timeout_s, Shared, checkBest, scope)
        scope = scope or D.Timer.app_scope()
        local function finish(...)
            local ok_cb, e = D.guard(on_done, ...)
            if not ok_cb then D.logger.warn("xread update check callback error:", tostring(e)) end
        end
        if D.Subproc.available() then
            local path = result_path()
            local pid = D.Subproc.start{
                path = path, log_tag = "update_check",
                child = function() api.childUpdateCheck(plugin, path, Shared, checkBest) end,
            }
            if pid then
                D.Subproc.watch(pid, {
                    scope = scope,
                    path = path, interval = .15, first = .1, timeout = timeout_s or 25,
                    exit_reason = "检查进程无响应", timeout_reason = "连接超时",
                    on_result = function(text)
                        local ok_dec, data = D.guard(function() return D.json.decode(text) end)
                        if ok_dec and type(data) == "table" and data.ok and data.manifest and data.info then
                            finish(true, data.manifest, data.info)
                        else
                            local why = ok_dec and type(data) == "table" and data.err or nil
                            if why == nil or why == "" then
                                why = ok_dec and "检查进程未返回结果" or "检查结果无法解析"
                            end
                            finish(false, nil, nil, tostring(why))
                        end
                    end,
                    on_fail = function(reason) finish(false, nil, nil, reason) end,
                })
                return true
            end
        end
        local ok, manifest, info = D.guard(function()
            local updater = D.makeUpdater(plugin.client, D.Net)
            plugin.client:syncSettings(function(k, d) return Shared.services.settings_log.getSetting(plugin, k, d) end)
            return checkBest(updater)
        end)
        if ok and manifest and info then
            finish(true, manifest, info)
        elseif ok then
            finish(false, nil, nil, "本地和远端均没有检查可用的最新版本")
        else
            finish(false, nil, nil, tostring(info or manifest or ""))
        end
        return true
    end
    function api.failureText(reason)
        local text = tostring(reason or "")
        if text == "" then return _("连不上更新服务") end
        local low = text:lower()
        local denied = low:find("401", 1, true) or low:find("403", 1, true)
            or low:find("forbidden", 1, true) or low:find("unauthorized", 1, true)
            or low:find("permission", 1, true)
            or text:find("权限", 1, true) or text:find("无权", 1, true)
            or text:find("拒绝访问", 1, true)
        if not denied then
            return T(_("原因：%1"), text)
        end
        return T(_("后端拒绝了这次检查更新：当前账号没有读取更新目录的权限。\n\n服务器返回：%1\n\n可以这样处理：\n· 在 NAS 的后端管理页，把这个账号加进 /plugin 目录的可读名单；\n· 或先用有权限的账号登录再检查；\n· 也可以把本地安装包放到 xread/update/local 目录后，在「关于本机 → 检查更新」重试。"), text)
    end
    function api.childApplyUpdate(plugin, manifest, progress_path, result_path, Shared)
        local last_t = 0
        local function on_progress(done, total, path)
            local d, cnt = tonumber(done) or 0, tonumber(total) or 0
            local now = D.now_ms()
            if now - last_t < UPDATE_PROGRESS_INTERVAL_MS and d < cnt then return end
            last_t = now
            local name = tostring(path or ""):match("[^/]+$") or tostring(path or "")
            D.Subproc.writeAtomic(progress_path, tostring(d) .. "\t" .. tostring(cnt) .. "\t" .. name)
        end
        local ok, res, res_err = D.guard(function()
            local client = plugin.client
            client:syncSettings(function(k, d) return Shared.services.settings_log.getSetting(plugin, k, d) end, { detach = true })
            local updater = D.makeUpdater(client, D.Net)
            local changed, skipped
            if manifest.local_file then
                changed, skipped = updater:applyLocalPackage(manifest, on_progress)
            else
                changed, skipped = updater:apply(manifest, on_progress)
            end
            return { ok = true, changed = changed, skipped = skipped }
        end)
        local payload
        if ok and type(res) == "table" then
            payload = res
        else
            payload = { ok = false, err = tostring(res_err or res) }
        end
        local ok_enc, text = D.guard(function() return D.json.encode(payload) end)
        D.Subproc.writeAtomic(result_path, (ok_enc and type(text) == "string")
            and text or '{"ok":false,"err":"结果编码失败"}')
    end
    function api.runUpdateInstallAsync(plugin, manifest, on_progress, on_done, timeout_s, Shared, scope)
        if not D.Subproc.available() then return false end
        scope = scope or D.Timer.app_scope()
        local path = result_path()
        local progress_path = path .. ".progress"
        local pid = D.Subproc.start{
            path = path, log_tag = "update_install",
            child = function() api.childApplyUpdate(plugin, manifest, progress_path, path, Shared) end,
        }
        if not pid then return false end
        local last_paint = 0
        local last_sig
        D.Subproc.watch(pid, {
            scope = scope,
            path = path, interval = .15, first = .1, timeout = timeout_s or 600,
            exit_reason = "更新进程异常退出", timeout_reason = "更新超时",
            on_poll = function()
                local text = D.Subproc.read(progress_path)
                if not text then return true end
                local done_n, total_n, name = text:match("^(%d+)\t(%d+)\t(.-)\r?\n?$")
                local now = D.now_ms()
                local sig = done_n and (done_n .. "\t" .. total_n .. "\t" .. tostring(name or "")) or nil
                if sig and sig ~= last_sig and now - last_paint >= UPDATE_PROGRESS_INTERVAL_MS then
                    last_paint = now
                    last_sig = sig
                    local d, cnt = tonumber(done_n) or 0, tonumber(total_n) or 0
                    local pct = cnt > 0 and math.floor(d * 100 / cnt) or 0
                    D.guard(on_progress, pct, d, cnt, name)
                end
                return true
            end,
            on_result = function(text)
                D.guard(os.remove, progress_path)
                local ok_dec, data = D.guard(function() return D.json.decode(text) end)
                if ok_dec and type(data) == "table" and data.ok then
                    D.guard(on_done, true, data.changed, data.skipped)
                else
                    local why = ok_dec and type(data) == "table" and data.err or nil
                    if why == nil or why == "" then why = "安装结果无法解析" end
                    D.guard(on_done, false, nil, nil, tostring(why))
                end
            end,
            on_fail = function(reason)
                D.guard(os.remove, progress_path)
                D.guard(on_done, false, nil, nil, reason)
            end,
        })
        return true
    end
    return api
end
return M