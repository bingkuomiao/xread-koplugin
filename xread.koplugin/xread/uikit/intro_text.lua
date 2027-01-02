-- xread/uikit/intro_text.lua — 0.8.60：hero 简介清洗纯函数子模块，trim 由 util 注入。
local trim
local M = {}; function M.setup(deps) trim = deps and deps.trim or trim; return M end
local function starts_with(s, prefix)
    return s:sub(1, #prefix) == prefix
end
local function labelled(line, label)
    if not starts_with(line, label) then return false end
    local rest = line:sub(#label + 1):gsub("^%s+", "")
    return rest:sub(1, 1) == ":" or starts_with(rest, "：")
end
local INTRO_LABELS = {
    "作者", "来源", "书名", "分类", "类别", "字数", "状态",
    "最新章节", "更新时间", "章节", "目录", "标签", "出版社",
}
local INTRO_PREFIXES = {
    "http://", "https://", "www.", "QQ", "微信", "手打", "请收藏",
    "本书由", "整理", "全文完", "未完待续", "Chapter",
}
-- 只剩标点/省略号的行（「……」「···」「——」）没有信息量（书源常用来分隔【标签】），一并丢弃。
local PUNCT_ONLY = { "…", "·", "—", "－", "。", "、", "，", "．", "．", ".", "-", "*", "~", "～", "：", ":", ";", "／", "/", "|" }
local function is_punct_only(line)
    local rest = line
    for _, p in ipairs(PUNCT_ONLY) do rest = rest:gsub(p:gsub("%p", "%%%0"), "") end
    rest = rest:gsub("%s+", "")
    return rest == ""
end
local function is_intro_noise(line)
    for _, label in ipairs(INTRO_LABELS) do
        if labelled(line, label) then return true end
    end
    if is_punct_only(line) then return true end
    -- 纯章节标题行（「第五章 归途」），正文句子里带句号/问号的不误伤。
    if starts_with(line, "第")
        and (line:find("章", 1, true) or line:find("节", 1, true)
            or line:find("话", 1, true) or line:find("回", 1, true))
        and not (line:find("。", 1, true) or line:find("？", 1, true)
            or line:find("！", 1, true) or line:find("；", 1, true)) then
        return true
    end
    for _, prefix in ipairs(INTRO_PREFIXES) do
        if starts_with(line, prefix) then return true end
    end
    return false
end
local function strip_intro_prefix(line)
    -- 长前缀先判，否则「内容简介」会被「简介」规则截掉前半截。
    for _, prefix in ipairs({ "内容简介", "内容介绍", "简介" }) do
        if starts_with(line, prefix) then
            local rest = line:sub(#prefix + 1):gsub("^%s+", "")
            if rest == "" then return "" end
            if rest:sub(1, 1) == ":" then return trim(rest:sub(2)) end
            if starts_with(rest, "：") then return trim(rest:sub(4)) end
        end
    end
    return line
end
-- 书源简介里常塞「【高订八千】【日更万字】」「（已完结）」这类标签式营销词，
-- 混在正文里非常扎眼，用户要求连括号带内容一起过滤。
-- 方括号类（【】〖〗〔〕［］[]）无条件删；圆括号只删短内容（≤ 12 字且不带句读），
-- 避免把正文里正常的补充说明也误删。
local BRACKET_RULES = {
    { "【(.-)】", false }, { "〖(.-)〗", false }, { "〔(.-)〕", false },
    { "［(.-)］", false }, { "%[(.-)%]", false },
    { "（(.-)）", true }, { "%((.-)%)", true },
}
-- 注意：Lua 的字符类 [。！？] 是**按字节**匹配的，全角标点会被拆成 3 个字节塞进
-- 集合里，于是「完」(E5 AE 8C) 的第 3 个字节 0x8C 命中「，」的字节，误判成有标点。
-- 所以这里逐个用 plain find 判断，绝不用字符类。
local INTRO_STOP_PUNCT = { "。", "！", "？", "；", "，", ",", ";" }
local function has_stop_punct(s)
    for _, p in ipairs(INTRO_STOP_PUNCT) do
        if s:find(p, 1, true) then return true end
    end
    return false
end
local function strip_intro_brackets(text)
    local removed = 0
    for _, rule in ipairs(BRACKET_RULES) do
        local pat, short_only = rule[1], rule[2]
        -- 反复删，处理「【a】【b】」连排与嵌套；8 轮足够，防死循环
        for _ = 1, 8 do
            local hit = false
            text = text:gsub(pat, function(inner)
                if short_only then
                    local plain = trim(inner)
                    if #plain > 24 or has_stop_punct(plain) then
                        return nil      -- 返回 nil = 保留原样
                    end
                end
                hit = true
                removed = removed + 1
                return ""
            end)
            if not hit then break end
        end
    end
    return text, removed
end
local function utf8_prefix(s, max_bytes)
    if #s <= max_bytes then return s end
    local cut = max_bytes
    while cut > 0 do
        local b = s:byte(cut + 1)
        if not b or b < 0x80 or b > 0xBF then break end
        cut = cut - 1
    end
    return s:sub(1, cut)
end

function M.intro_text(s)
    local v = tostring(s or "")
    if v == "" then return "", 0 end
    -- 清零宽字符，否则 "& ;" 这类残缺实体和段落切分都会失手。
    v = v:gsub("\226\128\139", ""):gsub("\226\128\140", "")
        :gsub("\226\128\141", ""):gsub("\226\129\160", "")
        :gsub("\239\187\191", "")
    -- 先把块级标签换成换行，再清掉其余标签，段落边界才不会丢。
    v = v:gsub("<%s*[bB][rR]%s*/?%s*>", "\n")
        :gsub("<%s*/%s*[pP]%s*>", "\n"):gsub("<%s*[pP]%s*>", "\n")
        :gsub("<%s*[dD][iI][vV]%s*>", "\n"):gsub("<%s*/%s*[dD][iI][vV]%s*>", "\n")
        :gsub("<[^>]+>", " ")
    -- 单次解码 HTML 实体，避免 &amp;lt; 先解 &amp; 再解 &lt; 造成二次解码；
    -- 数字/未识别实体仍按原行为变空格（含 &#8203; 零宽等），结果不再参与匹配。
    local entities = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " " }
    v = v:gsub("&(#?%w+);", function(e) return entities[e] or " " end)
        :gsub("&%s*;", " ")
        :gsub("&%s*$", " ")
    v = v:gsub("%s*[\r\n]+%s*", "\n")
    local out, dropped = {}, 0
    for line in v:gmatch("[^\n]+") do
        local t = strip_intro_prefix(trim(line))
        local brackets
        t, brackets = strip_intro_brackets(t)
        dropped = dropped + (brackets or 0)
        t = trim(t):gsub("%s+", " ")
        if t == "" or is_intro_noise(t) then
            dropped = dropped + 1
        else
            if not t:match("^　　") then t = "　　" .. t end
            out[#out + 1] = t
        end
    end
    local joined = table.concat(out, "\n")
    if joined == "" and v ~= "" then
        -- 0.6.265（#16）：整段被判成噪声时退回收窄原文，别再落到「暂无简介」。
        joined = utf8_prefix(trim((v:gsub("<[^>]+>", " "):gsub("%s+", " "))), 120)
    end
    return joined, dropped
end
return M
