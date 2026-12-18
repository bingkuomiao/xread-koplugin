local Safe = require("xread.core.err").scope("util")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")
local U = {}
-- 墙上时钟（秒，带小数）。
-- 绝不能拿 os.clock() 做「双击防抖 / 刷新节流」：那是**进程 CPU 时间**，
-- UI 卡在同步网络请求上的那几十秒它几乎不走。用它做 0.2s 防抖的后果是
-- 点一次按钮后，接下来几十秒内的每次点击都被判成「还在防抖期」直接丢掉，
-- 用户看到的就是「首页按钮点了没反应」。
local socket_ok, socket_lib = Safe.probe(require, "socket")
function U.now()
    if socket_ok and socket_lib and socket_lib.gettime then
        return socket_lib.gettime()
    end
    local ok, ffiutil = Safe.probe(require, "ffi/util")
    if ok and ffiutil and ffiutil.gettime then
        return ffiutil.gettime()
    end
    return os.time()
end
function U.copy(v, seen)
    if type(v) ~= "table" then return v end
    seen=seen or {}; if seen[v] then return seen[v] end
    local o={}; seen[v]=o; for k,x in pairs(v) do o[U.copy(k,seen)]=U.copy(x,seen) end; return o
end
function U.merge(a,b)
    local o=U.copy(a or {}); for k,v in pairs(b or {}) do if type(v)=="table" and type(o[k])=="table" then o[k]=U.merge(o[k],v) else o[k]=U.copy(v) end end; return o
end
function U.trim(s) return (tostring(s or ""):gsub("^%s+",""):gsub("%s+$","")) end
local function utf8_sequence_length(first)
    if not first then return 0 end
    if first < 0x80 then return 1 end
    if first >= 0xC2 and first <= 0xDF then return 2 end
    if first >= 0xE0 and first <= 0xEF then return 3 end
    if first >= 0xF0 and first <= 0xF4 then return 4 end
    return 0
end
local function utf8_char_end(value,index)
    local first=value:byte(index)
    local length=utf8_sequence_length(first)
    if length==0 then return index,false end
    if length==1 then return index,true end
    if index+length-1>#value then return index,false end
    local second=value:byte(index+1)
    if not second or second<0x80 or second>0xBF then return index,false end
    if length>=3 then
        if first==0xE0 and second<0xA0 then return index,false end
        if first==0xED and second>0x9F then return index,false end
        local third=value:byte(index+2)
        if not third or third<0x80 or third>0xBF then return index,false end
    end
    if length==4 then
        if first==0xF0 and second<0x90 then return index,false end
        if first==0xF4 and second>0x8F then return index,false end
        local fourth=value:byte(index+3)
        if not fourth or fourth<0x80 or fourth>0xBF then return index,false end
    end
    return index+length-1,true
end
function U.is_valid_utf8(value)
    value=tostring(value or "")
    local index=1
    while index<=#value do
        local ending,valid=utf8_char_end(value,index)
        if not valid then return false,index end
        index=ending+1
    end
    return true
end
function U.utf8_len(value)
    value=tostring(value or "")
    local index,count=1,0
    while index<=#value do
        local ending=utf8_char_end(value,index)
        index=ending+1
        count=count+1
    end
    return count
end
function U.utf8_sub(value,first,last)
    value=tostring(value or "")
    first=math.floor(tonumber(first) or 1)
    last=last==nil and math.huge or math.floor(tonumber(last) or 0)
    if first<1 then first=1 end
    if last<first or value=="" then return "" end
    local index,count,start_byte,end_byte=1,0,nil,nil
    while index<=#value do
        count=count+1
        local ending=utf8_char_end(value,index)
        if count==first then start_byte=index end
        if count<=last then end_byte=ending end
        if count>=last then break end
        index=ending+1
    end
    if not start_byte then return "" end
    return value:sub(start_byte,end_byte or #value)
end
function U.utf8_truncate(value,max_chars,ellipsis)
    value=tostring(value or "")
    max_chars=math.max(0,math.floor(tonumber(max_chars) or 0))
    ellipsis=ellipsis==nil and "…" or tostring(ellipsis)
    if max_chars==0 then return value=="" and "" or ellipsis end
    local index,count,last_end=1,0,0
    while index<=#value and count<max_chars do
        local ending=utf8_char_end(value,index)
        count=count+1
        last_end=ending
        index=ending+1
    end
    if index>#value then return value end
    return value:sub(1,last_end)..ellipsis
end
function U.contains_replacement_char(value)
    return tostring(value or ""):find("\239\191\189",1,true)~=nil
end
-- 0.6.301：昵称宽度口径。汉字/全角按 2 个单位、英文数字按 1 个。
-- 0.7.66：上限从 20 单位（10 汉字）收到 6 单位（3 汉字），与顶栏固定显示宽度一致。
U.NICKNAME_MAX_WIDTH = 6
function U.display_width(value)
    value = tostring(value or "")
    local index, width = 1, 0
    while index <= #value do
        local ending, valid = utf8_char_end(value, index)
        if not valid then break end
        local bytes = ending - index + 1
        width = width + (bytes >= 3 and 2 or 1)
        index = ending + 1
    end
    return width
end
function U.nickname_width_ok(value)
    return U.display_width(value) <= U.NICKNAME_MAX_WIDTH
end
function U.nickname_limit_text()
    return _("昵称最多 3 个汉字（英文/数字最多 6 个字符）")
end
-- 0.7.4：顶栏昵称的显示规格，首页与正文顶栏共用这一份。
-- 之前两边各写一套：首页单行、正文把昵称当「可以折两行」处理（multiline + 宽度按
-- 62% 折算），结果 3 个汉字的昵称在正文里也会折成两行，两行整体居中又与同一行的
-- 「首页」错开基线；同一个昵称在两个页面长得不一样。
-- 现在统一成：同一个字号（tip.label，与首页 header 其余格一致）、单行、最宽占内容区 32%
-- （10 个汉字在 1072 宽上正好单行），超出由 TextWidget 截断加省略号，不再折行。
U.NICKNAME_HEADER_FACE = "tip.label"
U.NICKNAME_HEADER_RATIO = .32
function U.nickname_cell_width(natural, area_width)
    natural = math.max(1, math.floor(tonumber(natural) or 1))
    area_width = math.max(1, math.floor(tonumber(area_width) or 1))
    return math.min(natural, math.max(1, math.floor(area_width * U.NICKNAME_HEADER_RATIO)))
end
-- 0.7.66：顶栏昵称固定为三个中文字符的宽度（中文 3 字，英文/数字 6 字符），
-- 首页与正文顶栏共用同一份截断与占位口径，避免昵称长短把左右间距挤得不一致。
U.NICKNAME_HEADER_CHARS = 3
U.NICKNAME_HEADER_WIDTH = U.NICKNAME_HEADER_CHARS * 2
U.NICKNAME_HEADER_SAMPLE = "阅阅阅"
function U.nickname_header_text(value)
    value = tostring(value or ""):gsub("[\r\n]+", " "):match("^%s*(.-)%s*$")
    local index, out, width = 1, {}, 0
    while index <= #value do
        local ending, valid = utf8_char_end(value, index)
        if not valid then break end
        local bytes = ending - index + 1
        local char_width = bytes >= 3 and 2 or 1
        if width + char_width > U.NICKNAME_HEADER_WIDTH then break end
        out[#out + 1] = value:sub(index, ending)
        width = width + char_width
        index = ending + 1
    end
    return table.concat(out)
end
function U.replacement_char_count(value)
    local text=tostring(value or "")
    local _,count=text:gsub("\239\191\189","")
    return count
end
function U.clean_utf8(value)
    value=tostring(value or "")
    local out,index={},1
    while index<=#value do
        local ending,valid=utf8_char_end(value,index)
        if valid then
            local chunk=value:sub(index,ending)
            if chunk~="\239\191\189" then out[#out+1]=chunk end
            index=ending+1
        else
            index=index+1
        end
    end
    return table.concat(out)
end
function U.first_line(s,n) local v=tostring(s or ""):match("^[^\r\n]*") or ""; return U.utf8_truncate(v,n or 240) end
function U.safe_name(s,f) local v=U.trim(tostring(s or ""):gsub("[%z%c/\\:%*%?\"<>|]","_")):gsub("%s+"," "); return v~="" and v or (f or "item") end
function U.id_name(s) local v=tostring(s or ""):gsub("[^%w%._%-]","_"); return v~="" and v or "unknown" end
function U.xml(s) return (tostring(s or ""):gsub("&","&amp;"):gsub("<","&lt;"):gsub(">","&gt;"):gsub('"',"&quot;"):gsub("'","&apos;")) end
function U.url_decode(s) return (tostring(s or ""):gsub("+"," "):gsub("%%(%x%x)",function(h) return string.char(tonumber(h,16)) end)) end
-- 把后端返回的富文本简介压成纯文本：去标签、解实体、折空白。
-- 实际数据里踩到过的坑（都会原样画到首页上）：
--   · "& ; & ; ..."  —— '&' 与 ';' 之间夹了空格，残缺实体；
--   · "&lrm;\n正文"  —— 命名实体 + 换行；
--   · "<p>…</p>", "&nbsp;", "&#8203;"（零宽空格，直接写成 UTF-8）。
function U.plain_text(s)
    local v = tostring(s or "")
    if v == "" then return "" end
    -- 先清零宽字符：它们肉眼不可见，但会让后面所有实体匹配失手。
    -- U+200B/200C/200D/2060/FEFF，按 UTF-8 字节序列匹配。
    v = v:gsub("\226\128\139", ""):gsub("\226\128\140", "")
        :gsub("\226\128\141", ""):gsub("\226\129\160", "")
        :gsub("\239\187\191", "")
    v = v:gsub("<[^>]+>", " ")
        :gsub("&nbsp;", " "):gsub("&amp;", "&"):gsub("&lt;", "<")
        :gsub("&gt;", ">"):gsub("&quot;", '"'):gsub("&apos;", "'")
        :gsub("&#%d+;", " "):gsub("&#[xX]%x+;", " ")
        :gsub("&[#%w]+;", " ")
        -- 后端数据里实际出现过 "& ;"（'&' 与 ';' 之间夹空格）这种残缺实体，
        -- 只按 "&;" 匹配是清不掉的，这里连空格一起吞；末尾还可能只剩一个裸 '&'。
        :gsub("&%s*;", " ")
        :gsub("&%s*$", " ")
        :gsub("%s+", " ")
    return (v:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- 英雄卡简介：plain_text 会把换行全压成空格，画出来是一整坨，也没有段落缩进。
-- 这里单独保留段落，并把书源常见的「非简介内容」挡掉：
--   · 字面量「简介：/内容简介：」只剥前缀，不丢正文；
--   · 作者/来源/字数/最新章节等元信息行、纯章节标题行、站点水印行直接丢弃；
--   · 每段补两个全角空格做中文段落缩进（TextBoxWidget 没有 indent 参数）。
-- 返回 (text, dropped_lines)，调用方可打日志验收过滤是否生效。
-- Lua 的 pattern 是字节级的，[%s:] 里的全角「：」会被拆成三个字节，
-- 所以标签判定一律用字符串前缀 + 显式冒号，不用字符类匹配中文标点。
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
-- 只剩标点/省略号的行（「……」「···」「——」）没有信息量，
-- 书源简介里常用来分隔那堆【标签】，一起当噪声丢掉。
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
            if rest:sub(1, 1) == ":" then return U.trim(rest:sub(2)) end
            if starts_with(rest, "：") then return U.trim(rest:sub(4)) end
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
                    local plain = U.trim(inner)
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
function U.intro_text(s)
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
    v = v:gsub("&nbsp;", " "):gsub("&amp;", "&"):gsub("&lt;", "<")
        :gsub("&gt;", ">"):gsub("&quot;", '"'):gsub("&apos;", "'")
        :gsub("&#%d+;", " "):gsub("&#[xX]%x+;", " ")
        :gsub("&[#%w]+;", " "):gsub("&%s*;", " "):gsub("&%s*$", " ")
    v = v:gsub("%s*[\r\n]+%s*", "\n")
    local out, dropped = {}, 0
    for line in v:gmatch("[^\n]+") do
        local t = strip_intro_prefix(U.trim(line))
        local brackets
        t, brackets = strip_intro_brackets(t)
        dropped = dropped + (brackets or 0)
        t = U.trim(t):gsub("%s+", " ")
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
        joined = U.trim((v:gsub("<[^>]+>", " "):gsub("%s+", " "))):sub(1, 120)
    end
    return joined, dropped
end
local function raw_file_exists(p)
    local f=io.open(p,"rb")
    if not f then return false end
    f:close()
    return true
end
local function recover_previous_file(p)
    p=tostring(p or "")
    if p=="" or raw_file_exists(p) then return raw_file_exists(p) end
    local dir,name=p:match("^(.*)/([^/]+)$")
    if not dir or dir=="" then dir="."; name=p end
    if lfs.attributes(dir,"mode")~="directory" then return false end
    local best,best_time=nil,-1
    local escaped=name:gsub("([^%w])","%%%1")
    local listed,iter,state=Safe.probe(lfs.dir,dir)
    if not listed or type(iter)~="function" then return false end
    for item in iter,state do
        if item==name..".previous" or item:match("^"..escaped.."%.previous%-%d+%-%d+$") then
            local candidate=dir.."/"..item
            local modified=tonumber(lfs.attributes(candidate,"modification") or 0) or 0
            if raw_file_exists(candidate) and modified>=best_time then best,best_time=candidate,modified end
        end
    end
    if not best then return false end
    local restored=os.rename(best,p)
    if not restored then
        local input=io.open(best,"rb")
        local output=input and io.open(p,"wb") or nil
        local copied=input~=nil and output~=nil
        if input and output then
            while copied do
                local chunk=input:read(256*1024)
                if not chunk then break end
                if not output:write(chunk) then copied=false end
            end
            if copied and output:flush()==nil then copied=false end
            output:close(); input:close()
            local source_size=raw_file_exists(best) and lfs.attributes(best,"size") or nil
            local target_size=raw_file_exists(p) and lfs.attributes(p,"size") or nil
            restored=copied and source_size~=nil and target_size==source_size
            if restored then os.remove(best) else os.remove(p) end
        else
            if input then input:close() end
            if output then output:close() end
            os.remove(p)
        end
    end
    return restored==true or raw_file_exists(p)
end
local function cleanup_previous_files(p)
    local dir,name=tostring(p or ""):match("^(.*)/([^/]+)$")
    if not dir or dir=="" then dir="."; name=tostring(p or "") end
    if lfs.attributes(dir,"mode")~="directory" then return end
    local listed,iter,state=Safe.probe(lfs.dir,dir)
    if not listed or type(iter)~="function" then return end
    local escaped=name:gsub("([^%w])","%%%1")
    for item in iter,state do
        if item==name..".previous" or item:match("^"..escaped.."%.previous%-%d+%-%d+$") then
            os.remove(dir.."/"..item)
        end
    end
end
function U.file_exists(p) return raw_file_exists(p) or recover_previous_file(p) end
function U.read_file(p,b)
    if not raw_file_exists(p) then recover_previous_file(p) end
    local f,e=io.open(p,b and "rb" or "r")
    if not f then return nil,e end
    local d=f:read("*a")
    f:close()
    return d
end
function U.file_size(p) local f=io.open(p,"rb"); if not f then return nil end local n=f:seek("end"); f:close(); return n end
function U.mkdir(p)
    if not p or p=="" then return false end
    if lfs.attributes(p,"mode")=="directory" then return true end
    local parent=p:match("^(.*)/[^/]+$"); if parent and parent~="" and parent~=p then U.mkdir(parent) end
    local ok=lfs.mkdir(p); return ok or lfs.attributes(p,"mode")=="directory"
end
function U.atomic_write(p,d,b)
    local parent=p:match("^(.*)/[^/]+$"); if parent then U.mkdir(parent) end
    local payload=d or ""
    local t=p..".tmp-"..tostring(os.time()).."-"..tostring(math.random(1000,9999))
    local f,e=io.open(t,b and "wb" or "w"); if not f then return nil,e end
    local ok,er=f:write(payload)
    local flushed,flush_error=f:flush()
    f:close()
    if not ok or flushed==nil then os.remove(t); return nil,er or flush_error end
    if U.file_size(t)~=#payload then os.remove(t); return nil,"temporary file size mismatch" end

    -- POSIX rename replaces the old file atomically. Some platforms refuse to
    -- replace an existing target, so keep a recoverable previous generation for
    -- that fallback instead of deleting the last valid file first.
    local r,re=os.rename(t,p)
    if r then cleanup_previous_files(p); return true end
    local previous=p..".previous-"..tostring(os.time()).."-"..tostring(math.random(1000,9999))
    local had_previous=U.file_exists(p)
    if had_previous then
        local backed_up,backup_error=os.rename(p,previous)
        if not backed_up then os.remove(t); return nil,backup_error or re end
    end
    r,re=os.rename(t,p)
    if not r then
        if had_previous then os.rename(previous,p) end
        os.remove(t)
        return nil,re
    end
    if had_previous then os.remove(previous) end
    cleanup_previous_files(p)
    return true
end
function U.remove_tree(p)
    p=tostring(p or "")
    if p=="" then return true end
    local mode
    if type(lfs.symlinkattributes)=="function" then mode=lfs.symlinkattributes(p,"mode") end
    if not mode then mode=lfs.attributes(p,"mode") end
    if mode=="file" or mode=="link" then
        local ok,err=os.remove(p)
        if ok or not lfs.attributes(p,"mode") then return true end
        return nil,err
    end
    if mode~="directory" then return true end
    local ok,iter,state=Safe.probe(lfs.dir,p)
    if not ok or type(iter)~="function" then return nil,tostring(iter or state or "无法读取目录") end
    for x in iter,state do
        if x~="." and x~=".." then
            local removed,err=U.remove_tree(p.."/"..x)
            if not removed then return nil,err end
        end
    end
    local removed,err=lfs.rmdir(p)
    if removed or lfs.attributes(p,"mode")~="directory" then return true end
    return nil,err
end
function U.list(p)
    local o={}; if lfs.attributes(p,"mode")~="directory" then return o end
    for x in lfs.dir(p) do if x~="." and x~=".." then o[#o+1]=p.."/"..x end end; table.sort(o); return o
end
function U.copy_file_stream(a,b,chunk_size)
    local input,open_error=io.open(a,"rb")
    if not input then return nil,open_error end
    local output,write_open_error=io.open(b,"wb")
    if not output then input:close(); return nil,write_open_error end
    local ok,err=true,nil
    local chunk=math.max(64*1024,tonumber(chunk_size) or 256*1024)
    while true do
        local data=input:read(chunk)
        if not data then break end
        local written,write_error=output:write(data)
        if not written then ok=false; err=write_error; break end
    end
    if ok then
        local flushed,flush_error=output:flush()
        if flushed==nil then ok=false; err=flush_error end
    end
    input:close(); output:close()
    if not ok then os.remove(b); return nil,err or "copy failed" end
    local source_size,target_size=U.file_size(a),U.file_size(b)
    if source_size and target_size~=source_size then
        os.remove(b)
        return nil,"copied file size mismatch"
    end
    return true
end
function U.move_file_safe(source,target,validator)
    source=tostring(source or "")
    target=tostring(target or "")
    if source=="" or target=="" then return nil,"invalid path" end
    if not U.file_exists(source) then return nil,"source missing" end
    if validator then
        local called,valid,validation_error=Safe.safe(validator,source)
        if not called or valid~=true then
            return nil,"source validation failed: "..tostring(called and validation_error or valid)
        end
    end

    local target_exists=U.file_exists(target)
    local old_backup=target..".xread-old-"..tostring(os.time()).."-"..tostring(math.random(1000,9999))
    if target_exists then
        local backed_up,backup_error=os.rename(target,old_backup)
        if not backed_up then return nil,"existing target backup failed: "..tostring(backup_error) end
    end

    local moved,move_error=os.rename(source,target)
    local mode="rename"
    if not moved then
        local stage=target..".xread-copying-"..tostring(os.time()).."-"..tostring(math.random(1000,9999))
        os.remove(stage)
        local copied,copy_error=U.copy_file_stream(source,stage)
        if not copied then
            if target_exists then os.rename(old_backup,target) end
            return nil,"rename failed: "..tostring(move_error).."; copy failed: "..tostring(copy_error)
        end
        if validator then
            local called,valid,validation_error=Safe.safe(validator,stage)
            if not called or valid~=true then
                os.remove(stage)
                if target_exists then os.rename(old_backup,target) end
                return nil,"copied file validation failed: "..tostring(called and validation_error or valid)
            end
        end
        moved,move_error=os.rename(stage,target)
        if not moved then
            os.remove(stage)
            if target_exists then os.rename(old_backup,target) end
            return nil,"copied file install failed: "..tostring(move_error)
        end
        os.remove(source)
        mode="copy"
    end

    if validator then
        local called,valid,validation_error=Safe.safe(validator,target)
        if not called or valid~=true then
            os.remove(target)
            if target_exists then os.rename(old_backup,target) end
            return nil,"installed file validation failed: "..tostring(called and validation_error or valid)
        end
    end
    if target_exists then os.remove(old_backup) end
    return true,mode
end
function U.copy_file(a,b) local d,e=U.read_file(a,true); if not d then return nil,e end return U.atomic_write(b,d,true) end
function U.copy_tree(a,b)
    local m=lfs.attributes(a,"mode"); if m=="file" then return U.copy_file(a,b) end; if m~="directory" then return nil,"source missing" end
    U.mkdir(b); for x in lfs.dir(a) do if x~="." and x~=".." then local ok,e=U.copy_tree(a.."/"..x,b.."/"..x); if not ok then return nil,e end end end; return true
end
function U.extract_balanced_json(text,marker)
    local p=text:find(marker,1,true); if not p then return nil end; p=text:find("{",p,true); if not p then return nil end
    local depth,quote,esc=0,false,false; for i=p,#text do local c=text:sub(i,i); if quote then if esc then esc=false elseif c=="\\" then esc=true elseif c=='"' then quote=false end else if c=='"' then quote=true elseif c=="{" then depth=depth+1 elseif c=="}" then depth=depth-1; if depth==0 then return text:sub(p,i) end end end end
end
function U.clamp(v,a,b) return require("xread.ui.metrics").clamp(v,a,b) end   -- 0.6.243：实现在 metrics 叶子
function U.percent(n,d) d=tonumber(d) or 0; if d<=0 then return 0 end return math.floor(U.clamp((tonumber(n) or 0)*100/d,0,100)+.5) end
function U.now_text(t) t=tonumber(t) or 0; return t>0 and os.date("%Y-%m-%d %H:%M:%S",t) or "—" end
function U.shell_quote(s) return "'"..tostring(s):gsub("'","'\\''").."'" end

function U.redact_url(value)
    local text=tostring(value or "")
    local sensitive={uid=true,otp=true,token=true,ticket=true,session=true,skey=true,
        wr_skey=true,wr_ticket=true,wr_wrpa=true,wr_rt=true,access_token=true,refresh_token=true,
        uuid=true,signature=true,wx_code=true,code=true,accesstoken=true,refreshtoken=true}
    text=text:gsub("([?&])([^=&#%s]+)=([^&#%s]*)",function(prefix,name,content)
        if sensitive[tostring(name):lower()] then return prefix..name.."=***" end
        return prefix..name.."="..content
    end)
    return text
end
-- 说明：原来的 U.free_space() 已删除。它靠 io.popen("df -Pk ...") 取剩余空间，
-- 在 KOReader 的受限环境里不可靠（io.popen 常被禁用），而且全项目无人调用。
local function semver_parse(value)
    local major, minor, patch, pre = tostring(value or ""):match("^v?(%d+)%.(%d+)%.(%d+)(.*)$")
    if not major then return nil end
    local out={major=tonumber(major),minor=tonumber(minor),patch=tonumber(patch),pre={}}
    pre=tostring(pre or ""):gsub("^[%-+]","")
    if pre~="" then
        pre=pre:match("^[^+]+") or pre
        for part in pre:gmatch("[^%.]+") do
            local number=part:match("^%d+$") and tonumber(part) or nil
            out.pre[#out.pre+1]=number or tostring(part):lower()
        end
    end
    return out
end
function U.semver_compare(a,b)
    local x,y=semver_parse(a),semver_parse(b)
    if not x or not y then return tostring(a)==tostring(b) and 0 or (tostring(a)>tostring(b) and 1 or -1) end
    for _,key in ipairs({"major","minor","patch"}) do
        if x[key]~=y[key] then return x[key]>y[key] and 1 or -1 end
    end
    if #x.pre==0 and #y.pre==0 then return 0 end
    if #x.pre==0 then return 1 end
    if #y.pre==0 then return -1 end
    for index=1,math.max(#x.pre,#y.pre) do
        local p,q=x.pre[index],y.pre[index]
        if p==nil then return -1 end
        if q==nil then return 1 end
        if p~=q then
            if type(p)=="number" and type(q)=="number" then return p>q and 1 or -1 end
            if type(p)=="number" then return -1 end
            if type(q)=="number" then return 1 end
            return tostring(p)>tostring(q) and 1 or -1
        end
    end
    return 0
end
function U.semver_newer(a,b) return U.semver_compare(a,b)>0 end

-- 章节号中文数字 → 阿拉伯数字（首页 hero 详情「最新章节」用）。
-- 后端 latestChapterTitle 常返回「第一百二十一章」「第十二话」这类中文数字，
-- 比「第121章」宽一倍，会挤占详情行。按 UTF-8 字符逐位累加，避开 Lua 字节类
-- 把「四/五/九」首字节误判成全角数字的问题。只规范化开头的「第<数字><单位>」
-- 前缀，标题正文（如「归途」）原样保留。
local CH_CN_DIGITS = {
    ["零"]=0, ["〇"]=0, ["一"]=1, ["二"]=2, ["两"]=2, ["三"]=3, ["四"]=4,
    ["五"]=5, ["六"]=6, ["七"]=7, ["八"]=8, ["九"]=9,
}
local CH_CN_UNITS = { ["十"]=10, ["百"]=100, ["千"]=1000 }
local CH_FULLWIDTH = { "０","１","２","３","４","５","６","７","８","９" }
local function ch_halfwidth(s)
    for i, c in ipairs(CH_FULLWIDTH) do s = s:gsub(c, tostring(i - 1)) end
    return s
end
local function ch_cn_to_number(s)
    local total, section, digit = 0, 0, 0
    local i = 1
    while i <= #s do
        local b = s:byte(i)
        local len = (b < 0x80) and 1 or ((b < 0xE0) and 2 or ((b < 0xF0) and 3 or 4))
        local ch = s:sub(i, i + len - 1)
        i = i + len
        local d = CH_CN_DIGITS[ch]
        if d then
            digit = d
        else
            local u = CH_CN_UNITS[ch]
            if u then
                section = section + (digit == 0 and 1 or digit) * u
                digit = 0
            elseif ch == "万" then
                total = total + (section + digit) * 10000
                section, digit = 0, 0
            end
        end
    end
    return total + section + digit
end
local CH_UNITS_SET = { ["章"]=true, ["話"]=true, ["话"]=true, ["卷"]=true,
    ["回"]=true, ["节"]=true, ["節"]=true, ["篇"]=true, ["部"]=true }
local function ch_is_digit_char(c)
    if c >= "0" and c <= "9" then return true end      -- 半角
    if CH_CN_DIGITS[c] or CH_CN_UNITS[c] or c == "万" then return true end
    for _, fw in ipairs(CH_FULLWIDTH) do if c == fw then return true end end
    return false
end
local function ch_utf8_chars(s)
    local t, i = {}, 1
    while i <= #s do
        local b = s:byte(i)
        local len = (b < 0x80) and 1 or ((b < 0xE0) and 2 or ((b < 0xF0) and 3 or 4))
        t[#t + 1] = s:sub(i, i + len - 1)
        i = i + len
    end
    return t
end
function U.arabicChapterNo(s)
    s = tostring(s or "")
    local chars = ch_utf8_chars(s)
    if chars[1] ~= "第" then return s end
    local i = 2
    while chars[i] and chars[i]:match("^%s$") do i = i + 1 end  -- 跳过「第」后空白
    local start = i
    while chars[i] and ch_is_digit_char(chars[i]) do i = i + 1 end
    if i - 1 < start then return s end  -- 「第」后没有数字串，原样返回
    local no = ch_halfwidth(table.concat(chars, "", start, i - 1))
    while chars[i] and chars[i]:match("^%s$") do i = i + 1 end  -- 跳过数字后空白
    local unit = chars[i]
    if not unit or not CH_UNITS_SET[unit] then return s end  -- 单位不在白名单，原样返回
    local n = tonumber(no) or ch_cn_to_number(no)
    if not n or n <= 0 then return s end
    return "第" .. tostring(n) .. unit .. table.concat(chars, "", i + 1)
end
return U
