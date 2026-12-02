# -*- coding: utf-8 -*-
import io, sys

ROOT = "/home/user/xread-src/xread.koplugin"

def read(p):
    return io.open(p, "r", encoding="utf-8").read()

def write(p, s):
    io.open(p, "w", encoding="utf-8", newline="\n").write(s)

def sub(path, old, new, expect=1):
    p = ROOT + path
    s = read(p)
    n = s.count(old)
    assert n == expect, "%s: 期望 %d 处，实际 %d 处\n---\n%s" % (path, expect, n, old[:200])
    s = s.replace(old, new)
    write(p, s)
    print("OK", path, ("x%d" % expect) if expect > 1 else "")

# ---------------- main.lua ----------------
# 1) 开书前置判断：用带 url 的 get 判定「本章是否已在本地」
sub("/main.lua",
"""    -- 这一章正文是否已在本地：决定「点了就能开」还是「必须联网取」
    local cached_first = self.chapter_cache:has(book, start)""",
"""    -- 这一章正文是否已在本地：决定「点了就能开」还是「必须联网取」
    -- 0.6.142：改用带 url 的 get 判定（不再只看文件在不在）——
    -- 序号命中的可能是目录刷新前的旧章，那种「已缓存」会让开书直接开错章。
    local _first_ch = type(chapters) == "table" and chapters[start] or nil
    local cached_first = self.chapter_cache:get(book, start, _first_ch and _first_ch.url) ~= nil""")

# 2) openAtChapter 里当前章正文
sub("/main.lua",
"""    local raw, raw_ok = nil, false
    local cached_first = self.chapter_cache:get(book, index)""",
"""    local raw, raw_ok = nil, false
    -- 0.6.142：缓存分片带章节身份，读的时候把本章 url 一起传进去做校验
    local cur_ch = type(chapters) == "table" and chapters[index] or nil
    local cached_first = self.chapter_cache:get(book, index, cur_ch and cur_ch.url)""")

# 3) 三处 put
sub("/main.lua",
"""                cached_first = pintro
                self.chapter_cache:put(book, index, pintro)""",
"""                cached_first = pintro
                self.chapter_cache:put(book, index, pintro, cur_ch and cur_ch.url)""")

sub("/main.lua",
"""        if cached_first and cached_first ~= "" then
            self.chapter_cache:put(book, index, cached_first)
        end""",
"""        if cached_first and cached_first ~= "" then
            self.chapter_cache:put(book, index, cached_first, cur_ch and cur_ch.url)
        end""")

sub("/main.lua",
"""                -- 只有真实简介才落盘缓存；纯占位不缓存，避免网络抖动时把占位写死
                self.chapter_cache:put(book, index, intro)""",
"""                -- 只有真实简介才落盘缓存；纯占位不缓存，避免网络抖动时把占位写死
                self.chapter_cache:put(book, index, intro, cur_ch and cur_ch.url)""")

# 4) 拼 HTML 时逐章读
sub("/main.lua",
"""    for i = index, last do
        local text = self.chapter_cache:get(book, i)
        if not text then break end""",
"""    for i = index, last do
        local ch_i = chapters[i]
        local text = self.chapter_cache:get(book, i, ch_i and ch_i.url)
        if not text then break end""")

# 5) 上一章预取写缓存
sub("/main.lua",
"""                pcall(function() cache:put(b, prev, content) end)""",
"""                pcall(function() cache:put(b, prev, content, ch and ch.url) end)""")

# 6) 当前章预取写缓存
sub("/main.lua",
"""            pcall(function() cache:put(b, index, content) end)""",
"""            pcall(function() cache:put(b, index, content, ch and ch.url) end)""")

# 7) 后台补章（fork 失败降级路径）
sub("/main.lua",
"""            job.cache:put(job.book, i, content)""",
"""            job.cache:put(job.book, i, content, ch and ch.url)""")

# ---------------- feature_book_cache.lua ----------------
sub("/xread/feature_book_cache.lua",
"""                    local cached = cache:get(book, i)
                    if cached and cached ~= "" then return cached end
                    local ok, text = pcall(function() return client:getBookContent(ch, book) end)
                    if ok and type(text) == "string" and text ~= "" then
                        pcall(function() cache:put(book, i, text) end)""",
"""                    local cached = cache:get(book, i, ch and ch.url)
                    if cached and cached ~= "" then return cached end
                    local ok, text = pcall(function() return client:getBookContent(ch, book) end)
                    if ok and type(text) == "string" and text ~= "" then
                        pcall(function() cache:put(book, i, text, ch and ch.url) end)""")

# ---------------- feature_book_settings.lua ----------------
sub("/xread/feature_book_settings.lua",
"""            for i = index, last do
                local text = self.chapter_cache:get(book, i)
                if not text then break end
                local ch = chapters[i]""",
"""            for i = index, last do
                local ch = chapters[i]
                local text = self.chapter_cache:get(book, i, ch and ch.url)
                if not text then break end""")

print("done")
