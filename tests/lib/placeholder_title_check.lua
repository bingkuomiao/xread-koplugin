-- TC-37 守卫：正文取不到时的占位页不许出现「双标题」
-- 背景：占位分支把章节标题写进正文（cached_first = "　　" .. 章节标题），
--       而 chapterBlock 已经把标题画成 <h2>，屏上就是
--       「第 313 章 …」（h2）+「第 313 章 …」（正文）两遍（用户截图 3）。
-- 本守卫同时查「源码不许再拼标题」与「拼出来的 HTML 里标题只出现一次」。
-- 用法：luajit placeholder_title_check.lua <main.lua 路径>
-- 0.6.288：占位分支 287 期已从 main.lua 搬到 xread/session/open_chapter.lua，
-- 所以这里允许传多个源文件，合并后再校验（调用方传 main.lua + open_chapter.lua）。
if #arg == 0 then
    print("verdict=FAIL reason=缺少源文件路径")
    os.exit(1)
end
local src = ""
for _, path in ipairs(arg) do
    local f = assert(io.open(path, "r"))
    src = src .. "\n" .. f:read("*a")
    f:close()
end

local bad = {}
local function chk(cond, msg)
    if not cond then bad[#bad + 1] = msg end
end

-- 1) 占位正文不许再把标题变量拼进去（两类写法都要挡住）
chk(not src:find('cached_first = "　　" .. fallback_title', 1, true),
    "占位正文仍在拼 fallback_title")
chk(not src:find('cached_first = "　　" .. title ..', 1, true),
    "占位正文仍在拼章节 title")

-- 2) 提示行不许再单独拼一次（原来 hint + cached_first 会把提示写两遍）
chk(not src:find('hint = "　　（正文没取到', 1, true),
    "提示仍走 hint 变量拼一次，会重复")
chk(not src:find('hint .. tostring(first_text)', 1, true),
    "chapterBlock 仍在拼 hint + first_text")

-- 3) 占位正文本身必须还在（占位为空会让 contig_end 不推进、退回「正文获取失败」）
local ph = src:match('cached_first = "([^"]*正文没取到[^"]*)"')
chk(ph ~= nil, "找不到占位正文（正文没取到…）")
local intro_ph = src:match('cached_first = "([^"]*本章暂无内容[^"]*)"')
chk(intro_ph ~= nil, "找不到序章类占位正文（本章暂无内容）")

-- 4) 语义复算：h2 标题 + 占位正文拼起来，标题只能出现一次
local n_h2, n_body = 0, 0
if ph then
    local title = "第 313 章 还有穿越者"
    local html = "<h2>" .. title .. "</h2>\n" .. ph
    local _, cnt = html:gsub(title, title)
    n_h2, n_body = cnt, #ph
    chk(cnt == 1, string.format("拼出的正文里标题出现 %d 次（应为 1）", cnt))
end
if intro_ph then
    local _, cnt = intro_ph:gsub("本章暂无内容", "本章暂无内容")
    chk(cnt >= 1, "序章占位正文缺少提示语")
end

if #bad > 0 then
    for _, m in ipairs(bad) do print("FAIL " .. m) end
    print("verdict=FAIL")
    os.exit(1)
end
print(string.format("[1] 占位正文长度=%d，标题出现次数=%d", n_body, n_h2))
print("[2] 占位/序章占位文案均在，且正文不再拼标题")
print("verdict=PASS")
