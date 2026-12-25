-- 0.6.283：从 install_reading_ops 抽出，供 reader_page / chapter_bridge / close 共用。
local Autotest = require("xread.core.autotest")
local Timer = require("xread.core.timer")
local M = {}
M.DEDUPE_SEC = 4
    function M.begin(SHARED, reason)
        local gen = (SHARED.tasks:get("_chapter_turning_gen") or 0) + 1
        SHARED.tasks:set("chapter_turn", "_chapter_turning_gen", gen)
        SHARED.tasks:set("chapter_turn", "_chapter_turning", true)
        SHARED.tasks:set("chapter_turn", "_chapter_turn_reason", reason)
        if Autotest.enabled() then
            Autotest.logf("chapter_turn begin reason=%s gen=%s", tostring(reason), tostring(gen))
        end
        Timer.fire("turn", 8, function()
            if SHARED.tasks:get("_chapter_turning_gen") == gen then
                SHARED.tasks:set("chapter_turn", "_chapter_turning", nil)
                SHARED.tasks:set("chapter_turn", "_chapter_turn_reason", nil)
                -- 「已在排队」，用户再点下一页只会看到等待提示，实际没有任何任务在跑。
SHARED.tasks:set("chapter_turn", "_end_turn_path", nil); SHARED.tasks:set("chapter_turn", "_end_turn_target", nil); SHARED.tasks:set("chapter_turn", "_end_turn_at", nil)
                if Autotest.enabled() then Autotest.log("chapter_turn timeout_unlock") end
            end
        end, Timer.book_scope())
        return gen
    end
    function M.finish(SHARED)
SHARED.tasks:set("chapter_turn", "_end_turn_path", nil); SHARED.tasks:set("chapter_turn", "_end_turn_target", nil); SHARED.tasks:set("chapter_turn", "_end_turn_at", nil)
        if not SHARED.tasks:get("_chapter_turning") then return end
        if Autotest.enabled() then
            Autotest.logf("chapter_turn end reason=%s", tostring(SHARED.tasks:get("_chapter_turn_reason")))
        end
        SHARED.tasks:set("chapter_turn", "_chapter_turning", nil)
        SHARED.tasks:set("chapter_turn", "_chapter_turn_reason", nil)
        -- 让 _beginChapterTurn 挂起的 8s 兜底定时器自动失效
        SHARED.tasks:set("chapter_turn", "_chapter_turning_gen", (SHARED.tasks:get("_chapter_turning_gen") or 0) + 1)
    end
return M
