-- xread.koplugin/xread/feature/feature_quick_actions.lua 快捷面板（屏幕中间呼出）里的各个动作：换章、换书、目录、缓存、夜间、排版等。
--
-- 0.6.283：本文件由 2609 行压到装配层，各 install 段迁到 xread/quick/：
--   local_books    本地书架与本地书打开
--   reading_ops    字号行距/跳章/换源/进度同步
--   reader_page    页事件监听、chrome 刷新、相邻章预取、onReaderReady
--   landing        换章桥与章首/章末落点（由 reader_page 在原位置安装）
--   comic_landing  章内页码生成器与漫画落点校准
--   footer         页脚恢复/应用/守护与目录注入
--   close          关书、读到章末、进度提交
-- 共用件：common（guard/xlog/comicDocPages/prefetchPageNo）、turn（换章闭环状态机）、
--         tail_plan（章末三级决策）、local_index（本机导出目录扫描）。
-- 方法仍挂在同一个 XRead 类上，装配顺序与原 install_* 调用顺序一致。
local M = {}
function M.setup(env)
    -- 0.8.21（架构第十二批）：先初始化 local_index，注入组合根的 BookExport。
    require("xread.quick.local_index").init(env)
    require("xread.quick.local_books").setup(env)
    require("xread.quick.reading_ops").setup(env)
    require("xread.quick.reader_page").setup(env)
    require("xread.quick.comic_landing").setup(env)
    require("xread.quick.footer").setup(env)
    require("xread.quick.close").setup(env)
end
-- 0.6.250 起 autotest 直接调模块导出的纯函数，这里继续转发，保持旧入口可用。
M.endOfBookTailPlan = require("xread.quick.tail_plan").endOfBookTailPlan
M.listExportedBooks = require("xread.quick.local_index").listExportedBooks
return M
