-- xread.koplugin/xread/home/home_ticker.lua
-- 首页时钟/连接状态心跳（0.6.209 从 feature_home.lua 拆出）。
local Safe = require("xread.core.err").scope("hometicker")
local Timer = require("xread.core.timer")
local _ = require("gettext")
local ActivityStatus = require("xread.core.activity_status")
local HomeDate = require("xread.home.home_date")

local M = {}

function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    local BackendProbe = env.BackendProbe

    function XRead:_startHomeTicker(view)
        self:_stopHomeTicker()
        if not view then return end
        local rounds = 0
        local overlay_retry = 0   -- 被遮罩挡住的探活最多重试 6 次（约 30s），之后回正常节奏
        local last_minute, last_date
        -- 0.7.65：设备状态（Wi-Fi 名称 / 电量）上一拍的值；变化才重绘顶栏。
        local last_battery = tostring(view.opts and view.opts.battery_text or "")
        local last_wifi = tostring(view.opts and view.opts.wifi_text or "")
        -- 0.6.134：固定 60s 间隔会让显示最多滞后 59 秒（用户观感就是「慢一分钟」）。
        -- 对齐到下一个整分钟再触发，分钟一到就换字。
        local function next_tick_delay()
            local sec = os.time() % 60
            return math.max(0.6, 60 - sec + 0.15)
        end
        local tick
        tick = function()
            if self._home_view ~= view or view._miu_closed then
                self._home_timer = nil
                return   -- 首页实例已替换/已关闭：心跳彻底停止（唯一终止条件）
            end
            -- 0.6.134：原来把 open_path 也写成终止条件，于是「启动那一刻书还开着」
            -- 会让 ticker 在第一拍就自杀、且没有任何自愈路径 —— 首页时钟从此永久停摆
            -- （用户只能靠重建首页才恢复）。书开着说明首页被阅读器盖住，此时不刷屏即可，
            -- 但心跳必须保留：等真的回到首页，下一拍就能自动恢复走字。
            -- 0.6.272（#2）：开书窗口（含漫画冷开那十几秒）里首页已经被加载牌盖住或
            -- 马上要被盖住，这时候重画头部/大钟只会把旧内容画到白牌上。
            if SHARED.open_path or self._opening_book then
                self._home_timer = tick
                Timer.after(Timer.key_for(self, "tick"), next_tick_delay(), tick)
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
                -- 0.6.179：弹层（关于本机/设置/更多/提示卡）打开时，不局部重刷这两个
                -- 时间区域。弹层会把首页压成灰色遮罩，而这两个区域每分钟都会被单独
                -- 标脏重绘 —— 重绘出来的白底与周围被压暗的底色不一致，用户看到的就是
                -- 「时间区域颜色和其他区域不一样」（顶部 15:05 和右侧大钟各一块灰）。
                -- 这里只记下「该刷了」，等弹层消失后的下一拍再一起刷（last_minute 不动，
                -- 下一拍仍然会判定为 changed）。
                if self:_uiHasOverlay() then
                    self._home_time_deferred = true
                else
                    if minute_changed then
                        last_minute = now_str
                        view:updateHeader{ time_text = now_str }
                    end
                    -- 0.6.134：首页大钟原来被 date_changed 门控 —— 日期一天才变一次，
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
                    -- 0.7.65：电池电量 / 当前 Wi-Fi 名称随整分钟心跳一起刷新。
                    local dev_status = ActivityStatus.device_status()
                    local patch = {}
                    if dev_status.battery_text ~= last_battery then
                        last_battery = dev_status.battery_text
                        patch.battery_text = dev_status.battery_text
                    end
                    if dev_status.wifi_text ~= last_wifi then
                        last_wifi = dev_status.wifi_text
                        patch.wifi_text = dev_status.wifi_text
                    end
                    if next(patch) then view:updateHeader(patch) end
                    self._home_time_deferred = nil
                end
            end)
            -- 后端探活：正常情况下每 4 轮（约 4 分钟）一次——首页只是显示
            -- 「已连接/已断开」，没必要每分钟都开一次 TCP 连接。
            -- 0.7.14：只要还没确认「已连接」（nil 或 false）就每轮都探。原来固定
            -- 4 分钟一轮，真机就出现「后端早恢复了，顶部还挂着已断开，进书才被
            -- 正文工具栏纠正」；断线期间每轮补一次，恢复最多滞后一拍（约 1 分钟）。
            if rounds % 4 == 1 or self._health_ok ~= true then
                if not self:_backendUsable() then
                    -- 已知连不上：不再发请求，直接按「已断开」显示，等冷却窗口过去再自动重试。
                    self._health_ok = false
                    Safe.safe(function() ActivityStatus.setBase(ActivityStatus.statusText(false), false) end)
                elseif not self:_uiHasOverlay() then
                    overlay_retry = 0
                    -- 非阻塞 TCP 探活：原来 client:health 是同步 HTTP（2.5s），
                    -- 后端一慢就把首页冻住、还误判「已断开」并污染冷却状态。
                    -- 这里只改头部「已连接/已断开」的语义 = 网络可达，探活结果异步回调。
                        BackendProbe.check(self:backendAddress(), 2.5, function(ok)
                            self._health_ok = ok
                            Safe.safe(function()
                                ActivityStatus.setBase(ActivityStatus.statusText(ok), ok)
                            end)
                            -- 之前连通过、这次却连不上：给一次不遮挡的软提示。
                            -- 首页本身已经渲染完，用户仍可点书、翻页、去地址管理。
                            if not ok then self:notifyBackendSoftDownOnce() end
                        end)
                else
                    -- 首页刚起来时顶栏可能还挂着转场/遮罩，这一轮先跳过。
                    -- 但不能等满 60s：用户会盯着「连接中」好几十秒，看起来像卡住了。
                    -- 把这一轮退回去，5s 后再试，弹层一消失就立刻探活。
                    -- 最多重试 6 次，避免遮罩一直不消失时每 5s 空转。
                    if overlay_retry < 6 then
                        overlay_retry = overlay_retry + 1
                        rounds = rounds - 1
                        Timer.after(Timer.key_for(self, "tick"), 5, tick)
                        return
                    end
                end
            end
            -- 0.7.14：断线期间不等整分钟——25s 一拍，后端一恢复顶部就跟着变，
            -- 不必等用户进书触发正文工具栏那次 health。连通时照旧对齐整分钟走字。
            local delay = (self._health_ok == false) and 25 or next_tick_delay()
            Timer.after(Timer.key_for(self, "tick"), delay, tick)
        end
        self._home_timer = tick
        -- 先立刻测一次连接
        Timer.after(Timer.key_for(self, "tick"), 0.5, tick)
    end

    function XRead:_stopHomeTicker()
        if self._home_timer then
            Timer.cancel(Timer.key_for(self, "tick"))
            self._home_timer = nil
        end
    end

    -- 0.6.206：整页书架构建拆到独立模块

end

return M
