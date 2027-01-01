-- xread.koplugin/xread/menus/update_wallpaper.lua
local Net; local M = {}
function M.setup(XRead, env, deps)
    local Subproc = deps.Subproc; Net = env.Net
    local SHARED = env.SHARED; local api = SHARED.services.menu_entries or {}; SHARED.services.menu_entries = api
    local json_update = deps.json_update
    local ProgressToast = deps.ProgressToast
    local Trapper = deps.Trapper
    local guard = deps.guard
    local logger = deps.logger
    local T = deps.T
    local _ = deps._
    local function wallpaperResultPath()
        return Subproc.tmpPath("wallpaper_sync", "json")
    end
    local function writeAtomicFixed(path, text)
        local tmp = path .. ".tmp"
        local f = io.open(tmp, "w")
        local okw = f and f:write(tostring(text or ""))
        local okc = f and f:close()
        if okw and okc and os.rename(tmp, path) then return true end
        guard(os.remove, tmp)
        return false
    end
    local function childSyncWallpapers(plugin, progress_path, result_path)
        local function on_progress(done, total, name)
            local n = tostring(name or ""):match("[^/\\]+$") or tostring(name or "")
            writeAtomicFixed(progress_path,
                tostring(done) .. "\t" .. tostring(total) .. "\t" .. n)
        end
        local ok, res, res_err = guard(function()
            local client = plugin.client
            if client and client.syncSettings then
                client:syncSettings(function(k, d) return SHARED.services.settings_log.getSetting(plugin, k, d) end,
                    { detach = true })
            end
            local Sync = require("xread.menus.wallpaper_sync"):new{ client = client, net = Net }
            return Sync:sync{ on_progress = on_progress, timeout = 30 }
        end)
        local payload
        if ok and type(res) == "table" then
            payload = res
        else
            payload = { ok = false, err = tostring(res_err or res or "同步失败") }
        end
        local ok_enc, text = guard(function() return json_update.encode(payload) end)
        writeAtomicFixed(result_path, (ok_enc and type(text) == "string")
            and text or '{"ok":false,"err":"结果编码失败"}')
    end
    function api.syncWallpapers(self)
        if self._wallpaper_syncing then
            logger.info("xread wallpaper sync ignored: already running")
            return
        end
        self._wallpaper_syncing = true
        local LC = SHARED.services.lifecycle
        local task_scope = LC and LC.task("wallpaper_sync", LC.app())
        local task_closed = false
        local function close_task()
            if task_scope and not task_closed then
                task_closed = true
                LC.close(task_scope, "done")
            end
        end
        if LC and not task_scope then
            self._wallpaper_syncing = false
            SHARED.services.feedback.showInfo(self, { title = _("同步失败"), msg = _("当前环境不支持后台任务") })
            return
        end
        ProgressToast.show(_("正在同步屏保壁纸…"), {
            title = _("屏保壁纸"), activity = _("同步中"), ack = true,
        })
        local function finish(ok, result)
            self._wallpaper_syncing = false
            close_task()
            ProgressToast.close()
            Trapper:clear()
            if ok then
                local msg = T(_("同步完成：新增 %1 张，跳过 %2 张，删除 %3 张，失败 %4 张。"),
                    tostring(result.downloaded or 0), tostring(result.skipped or 0),
                    tostring(result.removed or 0), tostring(result.failed or 0))
                SHARED.services.feedback.showInfo(self, { msg = msg })
            else
                SHARED.services.feedback.showInfo(self, { title = _("同步失败"), msg = tostring(result.err or "未知错误") })
            end
        end
        local function on_progress(pct, done, cnt, name)
            ProgressToast.update(T(_("正在同步壁纸 %1%（%2/%3） %4"),
                tostring(pct), tostring(done), tostring(cnt), tostring(name or "")))
        end
        if Subproc.available() then
            local result_path = wallpaperResultPath()
            local progress_path = result_path .. ".progress"
            local pid = Subproc.start{
                path = result_path, log_tag = "wallpaper_sync",
                child = function() childSyncWallpapers(self, progress_path, result_path) end,
            }
            if pid then
                local last_paint = 0
                local function cleanTemp()
                    guard(os.remove, progress_path)
                    guard(os.remove, progress_path .. ".tmp")
                    guard(os.remove, result_path .. ".tmp")
                end
                if task_scope and LC then
                    LC.add_cleanup(task_scope, function()
                        cleanTemp()
                        if self._wallpaper_syncing then
                            self._wallpaper_syncing = false
                            guard(function() ProgressToast.close() end)
                            guard(function() Trapper:clear() end)
                        end
                    end)
                end
                Subproc.watch(pid, {
                    scope = task_scope,
                    path = result_path, interval = .15, first = .1, timeout = 300,
                    extra_paths = { progress_path, progress_path .. ".tmp", result_path .. ".tmp" },
                    exit_reason = "同步进程异常退出", timeout_reason = "同步超时",
                    on_poll = function()
                        local text = Subproc.read(progress_path)
                        if not text then return true end
                        local done_n, total_n, name = text:match("^(%d+)\t(%d+)\t(.-)\r?\n?$")
                        local t = (env.now_ms or os.time)()
                        if done_n and t - last_paint >= 150 then
                            last_paint = t
                            local d, cnt = tonumber(done_n) or 0, tonumber(total_n) or 0
                            on_progress(cnt > 0 and math.floor(d * 100 / cnt) or 0, d, cnt, name)
                        end
                        return true
                    end,
                    on_result = function(text)
                        cleanTemp()
                        local ok_dec, data = guard(function() return json_update.decode(text) end)
                        if ok_dec and type(data) == "table" and data.ok then
                            finish(true, data)
                        else
                            local why = ok_dec and type(data) == "table" and data.err or nil
                            finish(false, { err = (why and why ~= "") and tostring(why) or "同步结果无法解析" })
                        end
                    end,
                    on_fail = function(reason)
                        cleanTemp()
                        finish(false, { err = reason })
                    end,
                })
                return
            end
        end
        env.SHARED.services.backend.runQuiet(self, function()
            local ok, res, raw_err = guard(function()
                local client = self.client
                if client and client.syncSettings then
                    client:syncSettings(function(k, d) return SHARED.services.settings_log.getSetting(self, k, d) end, { detach = true })
                end
                local Sync = require("xread.menus.wallpaper_sync"):new{ client = client, net = Net }
                return Sync:sync{ timeout = 20 }
            end)
            if ok and type(res) == "table" and res.ok then
                finish(true, res)
            elseif ok and type(res) == "table" then
                finish(false, res)
            else
                finish(false, { err = tostring(raw_err or res or "同步失败") })
            end
        end)
    end
end
return M
