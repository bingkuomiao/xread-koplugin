-- xread.koplugin/xread/home/home_ticker.lua
local Safe = require("xread.core.err").scope("hometicker")
local Timer = require("xread.core.timer")
local ActivityStatus = require("xread.core.activity_status")
local HomeDate = require("xread.home.home_date")
local M = {}
function M.setup(env)
    local SHARED = env.SHARED; local api = SHARED.services.home_ticker or {}; SHARED.services.home_ticker = api
    local BackendProbe = env.BackendProbe
    api.startHomeTicker = function(self, view)
        api.stopHomeTicker(self)
        if not view then return end
        local LC = SHARED.services.lifecycle
        local hscope = LC and LC.acquire("home", "home")
        local rounds = 0
        local overlay_retry = 0   -- 被遮罩挡住的探活最多重试 6 次（约 30s），之后回正常节奏
        local last_minute, last_date
        local last_battery = tostring(view.opts and view.opts.battery_text or "")
        -- 对齐到下一个整分钟再触发，分钟一到就换字。
        local function next_tick_delay()
            local sec = os.time() % 60
            return math.max(0.6, 60 - sec + 0.15)
        end
        local tick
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
        tick = function()
            if live_home() ~= view or view._miu_closed then
                self._home_timer = nil
                return   -- 首页实例已替换/已关闭：心跳彻底停止（唯一终止条件）
            end
            -- 会让 ticker 在第一拍就自杀、且没有任何自愈路径 —— 首页时钟从此永久停摆
            -- （用户只能靠重建首页才恢复）。书开着说明首页被阅读器盖住，此时不刷屏即可，
            -- 但心跳必须保留：等真的回到首页，下一拍就能自动恢复走字。
            if SHARED.session:get("open_path") or self._opening_book then
                self._home_timer = tick
                Timer.after(Timer.key_for(self, "tick"), next_tick_delay(), tick, hscope)
                return
            end
            rounds = rounds + 1
            -- 只在「分钟真的变了」时重绘：e-ink 上每一帧都是可见的闪动 + 耗电，
            -- 原来的 30s 一拍即使时间没变也会刷一次首页头部。
            Safe.safe(function()
                local now_str = os.date("%H:%M")
                local date_str = HomeDate.format()
                local minute_changed = now_str ~= last_minute
                local date_changed = date_str ~= last_date
                -- 时间区域。弹层会把首页压成灰色遮罩，而这两个区域每分钟都会被单独
                -- 标脏重绘 —— 重绘出来的白底与周围被压暗的底色不一致，用户看到的就是
                -- 「时间区域颜色和其他区域不一样」（顶部 15:05 和右侧大钟各一块灰）。
                -- 这里只记下「该刷了」，等弹层消失后的下一拍再一起刷（last_minute 不动，
                -- 下一拍仍然会判定为 changed）。
                if SHARED.services.feedback.uiHasOverlay(self) then
                    self._home_time_deferred = true
                else
                    if minute_changed then
                        last_minute = now_str
                        view:updateHeader{ time_text = now_str }
                    end
                    -- 于是卡片时钟只在进首页后的首 tick 更新一次，之后整天卡住，而顶部
                    -- 时间照常走（用户看到「顶部 08:20 / 卡片 08:17」）。分钟变化必须同时
                    -- 驱动大钟。两个条件合并成一次 updateDashboard，让 region 自然合并、
                    -- 一帧只刷一次（跨天时也不会连刷两次）。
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
                            if (tonumber(self._conn_seq) or 0) ~= probe_seq then return end
                            if SHARED.services.backend.backendAddress(self) ~= probe_addr then return end
                            if self._conn_pending then return end
                            self._health_ok = ok and true or false
                            local local_down = (not ok) and BackendProbe.is_local_net_error
                                and BackendProbe.is_local_net_error(why) == true or false
                            self._local_net_down = local_down
                            Safe.safe(function()
                                local text = local_down and ActivityStatus.statusLocalOff
                                    and ActivityStatus.statusLocalOff() or ActivityStatus.statusText(self._health_ok)
                                ActivityStatus.setBase(text, self._health_ok)
                            end)
                            -- 之前连通过、这次却连不上：给一次不遮挡的软提示。
                            -- 本机链路不可达（唤醒 Wi-Fi 未就绪等）不提示「服务异常」，
                            -- 顶栏显示「未联网」，并按更短间隔自动重探。
                            if not ok and not local_down then
                                SHARED.services.backend.notifyBackendSoftDownOnce(self)
                            end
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
                        Timer.after(Timer.key_for(self, "tick"), 5, tick, hscope)
                        return
                    end
                end
            end
            local delay = (self._health_ok == false) and ((self._local_net_down and 8) or 25) or next_tick_delay()
            Timer.after(Timer.key_for(self, "tick"), delay, tick, hscope)
        end
        self._home_timer = tick
        -- 先立刻测一次连接
        Timer.after(Timer.key_for(self, "tick"), 0.5, tick, hscope)
    end
    api.stopHomeTicker = function(self)
        if self._home_timer then
            Timer.cancel(Timer.key_for(self, "tick"))
            self._home_timer = nil
        end
    end
end
return M
