-- xread.koplugin/xread/home/home_ticker.lua
local Safe = require("xread.core.err").scope("hometicker")
local Timer = require("xread.core.timer")
local ActivityStatus = require("xread.core.activity_status")
local HomeDate = require("xread.home.home_date")
local _ = require("gettext")
local M = {}
function M.setup(env)
    local SHARED = env.SHARED; local api = SHARED.services.home_ticker or {}; SHARED.services.home_ticker = api
    local BackendProbe = env.BackendProbe
    api.startHomeTicker = function(self, view)
        api.stopHomeTicker(self)
        if not view then return end
        local ticker_gen = (tonumber(self._home_ticker_gen) or 0) + 1
        self._home_ticker_gen = ticker_gen
        local LC = SHARED.services.lifecycle
        local hscope = LC and LC.acquire("home", "home")
        if view and type(view.ensureLifecycleScope) == "function" then view:ensureLifecycleScope() end
        local rounds = 0
        local overlay_retry = 0   -- 被遮罩挡住的探活最多重试 6 次（约 30s），之后回正常节奏
        local last_minute, last_date
        local last_battery = tostring(view.opts and view.opts.battery_text or "")
        local BACKOFF = {16, 30, 60, 120, 300}
        local fail_streak = 0
        local function fail_delay() return BACKOFF[math.min(math.max(fail_streak, 1), #BACKOFF)] end
        -- 对齐到下一个整分钟再触发，分钟一到就换字。
        local function next_tick_delay()
            local sec = os.time() % 60
            return math.max(0.6, 60 - sec + 0.15)
        end
        local tick, arm
        local function live_home()
            local fn = SHARED.services.home and SHARED.services.home.liveView
            if fn then
                local hv = fn(self)
                if hv and not hv._miu_closed then return hv end
            end
            local hv = self._home_view
            if hv and not hv._miu_closed then return hv end
            return nil
        end
        arm = function(delay)
            if self._home_ticker_gen ~= ticker_gen then return end
            if live_home() ~= view then self._home_timer, self._home_timer_key = nil, nil; return end
            self._home_timer = tick
            self._home_timer_key = Timer.after(Timer.key_for(self, "tick"), delay, tick, hscope)
        end
        tick = function()
            if self._home_ticker_gen ~= ticker_gen then return end
            if live_home() ~= view then self._home_timer, self._home_timer_key = nil, nil; return end
            if SHARED.session:get("open_path") or self._opening_book then arm(next_tick_delay()); return end
            rounds = rounds + 1
            -- 只在「分钟真的变了」时重绘：e-ink 上每一帧都是可见的闪动 + 耗电，
            -- 原来的 30s 一拍即使时间没变也会刷一次首页头部。
            Safe.safe(function()
                local now_str = os.date("%H:%M")
                local date_str = HomeDate.format()
                local minute_changed = now_str ~= last_minute
                local date_changed = date_str ~= last_date
                if SHARED.services.feedback.uiHasOverlay(self) then
                    self._home_time_deferred = true
                else
                    if minute_changed then
                        last_minute = now_str
                        view:updateHeader{ time_text = now_str }
                    end
                    if minute_changed or date_changed then
                        last_date = date_str
                        view:updateDashboard{
                            clock_text = minute_changed and now_str or nil,
                            date_text = date_changed and date_str or nil,
                        }
                    end
                    local dev_status = ActivityStatus.device_status()
                    local patch = {}
                    if dev_status.battery_text ~= last_battery then
                        last_battery = dev_status.battery_text
                        patch.battery_text = dev_status.battery_text
                    end
                    if next(patch) then view:updateHeader(patch) end
                    self._home_time_deferred = nil
                end
            end)
            -- 后端探活：正常情况下每 4 轮（约 4 分钟）一次——首页只是显示
            -- 「已连接/已断开」，没必要每分钟都开一次 TCP 连接。
            if rounds % 4 == 1 or self._health_ok ~= true then
                if not SHARED.services.backend._backendUsable(self) then
                    -- 已知连不上：不再发请求，直接按「已断开」显示，等冷却窗口过去再自动重试。
                    self._health_ok = false
                    Safe.safe(function() ActivityStatus.setBase(ActivityStatus.statusText(false), false) end)
                elseif not SHARED.services.feedback.uiHasOverlay(self) then
                    overlay_retry = 0
                    if self._conn_pending or self._auth_switching then
                        -- 已有统一探活/切换登录在飞：等那一份结论，禁止两条探活互相覆盖。
                    else
                        -- 非阻塞 TCP 探活；回调必须核对地址与代次，旧地址的迟到结果直接丢弃。
                        local probe_addr = SHARED.services.backend.backendAddress(self)
                        local probe_seq = tonumber(self._conn_seq) or 0
                        local function on_probe(ok, why)
                            if self._home_ticker_gen ~= ticker_gen then return end
                            if (tonumber(self._conn_seq) or 0) ~= probe_seq then return end
                            if SHARED.services.backend.backendAddress(self) ~= probe_addr then return end
                            if self._conn_pending then return end
                            self._health_ok = ok and true or false
                            local local_down = (not ok) and BackendProbe.is_local_net_error
                                and BackendProbe.is_local_net_error(why) == true or false
                            self._local_net_down = local_down
                            if ok then fail_streak = 0; SHARED.services.backend.clearBackendDown(self)
                            else fail_streak = math.min(fail_streak + 1, #BACKOFF); if not local_down then SHARED.services.backend.markBackendDown(self, why) end end
                            Safe.safe(function()
                                local text = local_down and ActivityStatus.statusLocalOff
                                    and ActivityStatus.statusLocalOff() or ActivityStatus.statusText(self._health_ok)
                                local ready = self._health_ok
                                if ok and self._auth_invalid then
                                    text, ready = _("未登录"), false
                                end
                                ActivityStatus.setBase(text, ready)
                            end)
                            if not ok and not local_down then
                                SHARED.services.backend.notifyBackendSoftDownOnce(self)
                            end
                            if live_home() == view then arm(ok and next_tick_delay() or fail_delay()) end
                        end
                        if LC and LC.bind then on_probe = LC.bind(hscope, on_probe) end; BackendProbe.check(probe_addr, 2.5, on_probe, hscope)
                    end
                else
                    -- 首页刚起来时顶栏可能还挂着转场/遮罩，这一轮先跳过。
                    -- 但不能等满 60s：用户会盯着「连接中」好几十秒，看起来像卡住了。
                    -- 把这一轮退回去，5s 后再试，弹层一消失就立刻探活。
                    -- 最多重试 6 次，避免遮罩一直不消失时每 5s 空转。
                    if overlay_retry < 6 then
                        overlay_retry = overlay_retry + 1
                        rounds = rounds - 1
                        arm(5)
                        return
                    end
                end
            end
            local delay = (self._health_ok == false) and fail_delay() or next_tick_delay()
            arm(delay)
        end
        self._home_timer = tick
        -- 先立刻测一次连接
        arm(0.5)
    end
    api.stopHomeTicker = function(self)
        self._home_ticker_gen = (tonumber(self._home_ticker_gen) or 0) + 1
        if self._home_timer_key then Timer.cancel(self._home_timer_key); self._home_timer_key = nil end
        self._home_timer = nil
    end
end
return M
