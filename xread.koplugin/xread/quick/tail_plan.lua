-- xread/quick/tail_plan.lua —— 章末「续章」三级决策纯函数（incremental / reload / skip）。
-- 0.6.283：原散在 feature_quick_actions 中部，单独成模块，feature_quick_actions 继续对外转发。

local XUtil = require("xread.core.util")

local M = {}

local function endOfBookTailPlan(doc_end, file_end, total, chapters)
        doc_end = tonumber(doc_end) or 0
        file_end = tonumber(file_end) or 0
        total = tonumber(total) or 0
        if file_end <= doc_end then return "skip" end
        if total > doc_end and type(chapters) == "table"
            and XUtil.resolveReadableIndex(chapters, doc_end + 1, 1) then
            return "incremental"
        end
        return "reload"
    end
    

M.endOfBookTailPlan = endOfBookTailPlan

return M
