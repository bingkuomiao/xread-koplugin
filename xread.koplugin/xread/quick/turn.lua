-- xread/quick/turn.lua —— 换章闭环状态机（0.6.132 起收敛的唯一入口）。
-- 0.6.283：从 install_reading_ops 抽出，供 reader_page / chapter_bridge / close 共用。

local Autotest = require("xread.core.autotest")
local UIManager = require("ui/uimanager")
local Timer = require("xread.core.timer")

local M = {}

M.DEDUPE_SEC = 4

    function M.begin(SHARED, reason)
        local gen = (SHARED._chapter_turning_gen or 0) + 1
        SHARED._chapter_turning_gen = gen
        SHARED._chapter_turning = true
        SHARED._chapter_turn_reason = reason
        if Autotest.enabled() then
            Autotest.logf("chapter_turn begin reason=%s gen=%s", tostring(reason), tostring(gen))
        end
        Timer.fire("turn", 8, function()
            if SHARED._chapter_turning_gen == gen then
                SHARED._chapter_turning = nil
                SHARED._chapter_turn_reason = nil
                -- 0.6.164（P-01）：超时解锁必须把「末尾续章」的排队标记一起清掉。 只清 _chapter_turning 的话，同一目标章在去重窗口内仍会被判成
                -- 「已在排队」，用户再点下一页只会看到等待提示，实际没有任何任务在跑。
                SHARED._end_turn_path, SHARED._end_turn_target, SHARED._end_turn_at = nil, nil, nil
                if Autotest.enabled() then Autotest.log("chapter_turn timeout_unlock") end
            end
        end)
        return gen
    end


    function M.finish(SHARED)
        -- 0.6.158：换章闭环结束，清掉「末尾续章」的排队标记
        SHARED._end_turn_path, SHARED._end_turn_target, SHARED._end_turn_at = nil, nil, nil
        if not SHARED._chapter_turning then return end
        if Autotest.enabled() then
            Autotest.logf("chapter_turn end reason=%s", tostring(SHARED._chapter_turn_reason))
        end
        SHARED._chapter_turning = nil
        SHARED._chapter_turn_reason = nil
        -- 让 _beginChapterTurn 挂起的 8s 兜底定时器自动失效
        SHARED._chapter_turning_gen = (SHARED._chapter_turning_gen or 0) + 1
    end

return M
