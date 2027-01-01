-- xread.koplugin/xread/home/hero_info.lua
-- 0.6.281：从 main.lua 抽出的「首页 hero 数据组装」（原 XRead:_makeHeroInfo，112 行）。
-- 只读书对象 + 封面路径，读写回调仍挂在传进来的 XRead 实例上，行为与原实现一致。
local BookMap = require("xread.uikit.book_map")
local MiuiUtil = require("xread.uikit.util")
local BookIntro = require("xread.book.book_intro")
local CatalogView = require("xread.book.catalog_view")
local LocalUtil = require("xread.core.local_util")
local Autotest = require("xread.core.autotest")
local Err = require("xread.core.err")
local _ = require("gettext")
local T = require("ffi/util").template
local guard = Err.scope("home", "home.hero").safe
local M = {}
local Perf = require("xread.core.perf")
local Timer = require("xread.core.timer")
-- 作者字段归一化：部分书源直接返回「作者：张军」「作者 · 张军」，前端再拼「作者 · 」会重复。
local function clean_author(raw)
    local a = tostring(raw or ""):gsub("^%s+", ""):gsub("%s+$", "")
    a = a:gsub("^作者%s*:%s*", "")
    a = a:gsub("^作者%s*：%s*", "")
    a = a:gsub("^作者%s*·%s*", "")
    a = a:gsub("^作者%s+", "")
    return (a:gsub("^%s+", ""):gsub("%s+$", ""))
end
local function hero_still_valid(self, hero_key)
    if hero_key == "" then return false end
    -- 本地书架已移除该书：迟到的简介补全不得把已删除的书刷回 hero。
    local ok_shelf, shelf = Err.safe("misc", "home.hero.shelf", nil, function()
        return self.meta_cache:getShelf(nil)
    end)
    if not ok_shelf or type(shelf) ~= "table" then return false end
    local on_shelf = false
    for _i, b in ipairs(shelf) do
        if type(b) == "table" and tostring(b.bookUrl or "") == hero_key then on_shelf = true break end
    end
    if not on_shelf then return false end
    local ok_view, hv = Err.safe("misc", "home.hero.view", nil, function()
        return require("xread.home.home_view").current()
    end)
    if not ok_view or type(hv) ~= "table" or hv._miu_closed then return false end
    local cur = type(hv.opts) == "table" and hv.opts.hero or nil
    return type(cur) == "table" and tostring(cur.bookId or "") == hero_key
end
function M.build(self, hero_book, cover_paths, SHARED)
    local sp = Perf.seg("hero_parts")
    local hero = BookMap.toShelfBooks({ hero_book }, cover_paths)[1]
    sp("bookmap")
    hero.subtitle = _("继续阅读")
    local total = tonumber(hero_book.totalChapterNum) or 0
    local dur = tonumber(hero_book.durChapterIndex) or 0
    -- 0.6.276：漫画的单位是「话」，首页卡片与目录页头统一走同一个口径。
    local hero_comic = LocalUtil.isComic(hero_book)
    local read_time = tonumber(hero_book.durChapterTime) or 0
    -- 时间戳秒/毫秒归一化与展示统一由 LocalUtil.formatReadingTime 处理。
    local when_text = LocalUtil.formatReadingTime(read_time, os.time(), _("今天 "))
    -- 章节规模与「上次读到」合并成一行：原来 source_line 是「阅读X · 共 N 章」，
    -- last_read_text 又是「上次读到第 X 章 · 共 N 章」，「共 N 章」出现两遍。
    -- 现在信息行只有三行（作者/阅读至/章节），一眼看完不重复。
    hero.last_read_text = ""
    -- 简介只来自后端书架数据（书源抓取时带回来的字段），前端不生成内容。
    -- 不同书源/后端版本用的字段名不一样，这里按常见别名依次取；
    -- 有的书写简介、有的书（如家父汉高祖）后端本身就是空串，前端只能显示「暂无简介」。
    local intro_text = ""
    local intro_dropped = 0
    for _, key in ipairs({ "intro", "description", "desc", "summary",
            "bookIntro", "introduction", "brief", "introText" }) do
        local v = tostring(hero_book[key] or "")
        if v ~= "" then
            -- 后端简介常带 HTML 标签、残缺实体，以及书源把章节列表/作者来源
            -- 塞进简介的噪声。intro_text 保留段落并过滤非简介内容。
            local clean, dropped = MiuiUtil.intro_text(v)
            intro_dropped = intro_dropped + (dropped or 0)
            if clean ~= "" then intro_text = clean break end
        end
    end
    if Autotest.enabled() then
        Autotest.logf("hero_intro_filtered dropped=%d empty=%s",
            intro_dropped, tostring(intro_text == ""))
    end
    hero.description = intro_text
    sp("intro")
    -- 0.6.272（#3）：后端 intro 为空（有的书源根本不写简介）时后台补一次；
    -- 补到后只刷「最近阅读」这一张卡，不重建整页、不挡阅读。
    if intro_text == "" then
        -- 0.6.289：补简介这条路原来同步走，实测首次建首页时它自己占 60ms
        -- （要查缓存文件、判断要不要发请求）。简介只是卡片里的一段文字，
        -- 晚 0.2s 到完全看不出来，所以挪到上屏之后；补到后仍只刷这一张卡。
        local LC = package.loaded["xread.core.lifecycle"]
        local home_scope = LC and (LC.current("home") or LC.app())
        local hero_key = tostring(hero_book.bookUrl or "")
        Timer.after(Timer.key_for(self, "home.intro_ensure"), 0.2, function()
            -- 绑定在 home scope：离开首页/关闭首页后本轮补全自动取消。
            local ok_ensure = BookIntro.ensure(self, hero_book, function(text)
                if type(text) ~= "string" or text == "" then return end
                if not hero_still_valid(self, hero_key) then
                    if Autotest.enabled() then
                        Autotest.logf("hero_intro_drop stale key=%s", hero_key)
                    end
                    return
                end
                if Autotest.enabled() then
                    Autotest.logf("hero_intro_filled len=%d", #text)
                end
                local ok_hero, hero2 = Err.safe("misc", "home.hero.intro", nil,
                    function() return M.build(self, hero_book, cover_paths, SHARED) end)
                if ok_hero and type(hero2) == "table" and hero_still_valid(self, hero_key) then
                    -- 0.6.287：这里原本直呼 MiuiHome 却没 require（home_view 反向 require 本模块，
                    -- 直接写在文件头会成环），改成按下即取。
                    guard(function()
                        require("xread.home.home_view").update_hero(hero2)
                    end)
                end
            end, home_scope)
            if Autotest.enabled() then
                Autotest.logf("hero_intro_ensure started=%s", tostring(ok_ensure))
            end
        end, home_scope)
    end
    sp("ensure")
    -- 参考图的排法：作者、来源各占一行（来源换行，不和作者挤同一行），
    -- 然后是「最新 · 最新章节名」，再是进度，最后是章节规模。
    local author = clean_author(hero_book.author)
    local origin = tostring(hero_book.originName or ""):gsub("^%s+", ""):gsub("%s+$", "")
    -- 作者行带前缀「作者 · 」：和下面「最新 · 」「阅读至 」保持同一种写法，
    -- 否则一行光溜溜的人名读者还得自己猜是作者还是书源。
    hero.author_line = author ~= "" and (_("作者 · ") .. author) or ""
    hero.origin_line = origin
    local meta_bits = {}
    if author ~= "" then meta_bits[#meta_bits + 1] = author end
    if origin ~= "" then meta_bits[#meta_bits + 1] = origin end
    hero.meta_line = table.concat(meta_bits, " · ")
    -- 「最新 · 最新章节名」：后端书架接口直接带 latestChapterTitle（如「第453话」），
    -- 不需要为首页再拉一次目录。个别老后端没有这个字段时退回目录缓存的最后一章。
    local latest_title = tostring(hero_book.latestChapterTitle or ""):gsub("^%s+", ""):gsub("%s+$", "")
    -- 0.6.297：章号口径与目录/页尾统一（标题编号优先、取不到回退下标）。只取内存快照，
    -- 不触发读盘（0.6.289 已把「为补一行去解整份目录 JSON」这条路堵掉）。快照还没到就
    -- 先用下标，首页下次重建自然换成编号。
    local hero_chapters = nil
    guard(function()
        local cs = self.meta_cache and self.meta_cache.peekChapters
            and self.meta_cache:peekChapters(hero_book) or nil
        if type(cs) == "table" then hero_chapters = cs end
    end)
    -- 0.7.19：冷启动/本会话未解码该书目录时 peekChapters 为 nil，旧逻辑回退 dur+1 下标
    -- 与后端 total（图1「第454话/共458话」），而目录/页尾是标题口径（图2「第449/453话」），
    -- 差在无编号条目数。改从书架条目读取进度落盘时算好的标题口径章号；必须校验
    -- durChapterNoAt == dur（章号确实属于当前进度，防云同步改章后错配），异常则回退。
    local landed_no, landed_total
    guard(function()
        if tonumber(hero_book.durChapterNoAt) == dur then
            local no = tonumber(hero_book.durChapterNo)
            local tot = tonumber(hero_book.chapterTotalNo)
            if no and no > 0 then landed_no = no end
            if tot and tot > 0 then landed_total = tot end
        end
    end)
    if latest_title == "" then
        guard(function()
            local chapters = hero_chapters
            if type(chapters) ~= "table" then return end
            for i = #chapters, 1, -1 do
                local c = chapters[i]
                if type(c) == "table" and c.isVolume ~= true then
                    local t = tostring(c.title or ""):gsub("^%s+", ""):gsub("%s+$", "")
                    if t ~= "" then latest_title = t break end
                end
            end
        end)
    end
    --「第一百二十一章」这类中文数字，比阿拉伯数字宽一倍会挤占详情行。
    latest_title = MiuiUtil.arabicChapterNo(latest_title)
    sp("latest")
    hero.latest_line = latest_title ~= "" and (_("最新 · ") .. latest_title) or ""
    -- 阅读进度行（用户指定）：从「阅读至 N% · 今天 22:37」改成
    -- 「已读 · 第 107 章 · 今天 22:37」——章节号比百分比更有信息量，
    -- 百分比仍由卡片底部进度条表达。
    if when_text ~= "" then
        hero.when_text = when_text
        local bits = { _("已读") }
        if dur > 0 then
            local chap_no = landed_no or CatalogView.chapterPos(hero_chapters, dur + 1, total)
            bits[#bits + 1] = T(hero_comic and _("第 %1 话") or _("第 %1 章"), tostring(chap_no))
        end
        bits[#bits + 1] = hero.when_text
        hero.progress_line = table.concat(bits, " · ")
    else
        hero.progress_line = _("阅读至 ") .. tostring(hero.progress or 0) .. "%"
    end
    local chap_total = landed_total or CatalogView.totalNo(hero_chapters, total)
    hero.last_chap_line = chap_total > 0 and CatalogView.countLabel(chap_total, hero_comic) or ""
    sp("chap")
    hero.source_line = hero.last_chap_line
    hero.last_read_text = ""
    hero.on_tap = function() SHARED.services.open_book.openBook(self, hero_book) end
    hero.on_refresh = function() SHARED.services.home.refreshRecentBook(self) end
    sp("tail")
    Perf.flush_parts("hero_parts.")
    return hero
end
return M
