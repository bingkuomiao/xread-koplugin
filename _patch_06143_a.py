# -*- coding: utf-8 -*-
"""0.6.143：漫画包原子写 + 完整标记 + 额度回收"""
import io, os, sys

ROOT = r"D:\xread-dev\work-06142\xread-src\xread.koplugin"

def read(p):
    return io.open(p, "r", encoding="utf-8", newline="").read()

def write(p, s):
    # 保持原换行风格：按原文件探测
    nl = "\r\n" if "\r\n" in s else "\n"
    io.open(p, "w", encoding="utf-8", newline="").write(s.replace("\r\n", "\n").replace("\n", nl))

def sub(path, old, new, expect=1):
    p = os.path.join(ROOT, path.lstrip("/").lstrip("\\"))
    s = read(p)
    n = s.replace("\r\n", "\n").count(old.replace("\r\n", "\n"))
    assert n == expect, "%s: 期望 %d 处，实际 %d 处\n%s" % (path, expect, n, old[:160])
    s = s.replace("\r\n", "\n").replace(old, new)
    write(p, s)
    print("OK", path)

# ---------------- 1. feature_book_cache.lua ----------------
sub("/xread/feature_book_cache.lua",
'''local ComicLayout = require("xread.comic_layout")''',
'''local ComicLayout = require("xread.comic_layout")
-- 0.6.143：漫画包的完整性与额度（残包判定 / 留最近几话 / 总额回收）
local ComicCache = require("xread.comic_cache")''')

# 写包改 .part
sub("/xread/feature_book_cache.lua",
'''        local path = opts.path
        local deadline = os.time() + math.max(5, tonumber(opts.budget) or 30)''',
'''        local path = opts.path
        -- 0.6.143：绝不直接写最终路径。写到 <path>.part，全部写完再 rename，
        -- 中途异常/被杀只会留下 .part（下次 junk 清理），不会留下「半个包被当成好包」。
        local tmp = path .. ".part"
        pcall(os.remove, tmp)
        local deadline = os.time() + math.max(5, tonumber(opts.budget) or 30)''')

sub("/xread/feature_book_cache.lua",
'''        if not arc:open(path, "zip") then
            return 0, 0, "无法创建漫画文件"
        end''',
'''        if not arc:open(tmp, "zip") then
            return 0, 0, "无法创建漫画文件"
        end''')

sub("/xread/feature_book_cache.lua",
'''        local total_img, total_ch = 0, 0''',
'''        local total_img, total_ch = 0, 0
        -- 是否有截断（超时预算 / 页数上限 / 有图下载失败）：只有全下齐才算「完整」
        local truncated = false''')

sub("/xread/feature_book_cache.lua",
'''                if os.time() > deadline then
                    self:dlogd("comic_pack", "budget_stop i=%d images=%d", i, total_img)
                    break
                end''',
'''                if os.time() > deadline then
                    self:dlogd("comic_pack", "budget_stop i=%d images=%d", i, total_img)
                    truncated = true
                    break
                end''')

sub("/xread/feature_book_cache.lua",
'''                            if pages_limit > 0 and n >= pages_limit then
                                self:dlogd("comic_pack", "pages_limit i=%d n=%d limit=%d", i, n, pages_limit)
                                break
                            end''',
'''                            if pages_limit > 0 and n >= pages_limit then
                                self:dlogd("comic_pack", "pages_limit i=%d n=%d limit=%d", i, n, pages_limit)
                                truncated = true
                                break
                            end''')

sub("/xread/feature_book_cache.lua",
'''                        if n > 0 then total_ch = total_ch + 1 end''',
'''                        if n > 0 then total_ch = total_ch + 1 end
                        if failed > 0 or (pages_limit > 0 and n < #urls) then truncated = true end''')

sub("/xread/feature_book_cache.lua",
'''        pcall(arc.close, arc)
        if not ok_loop then
            pcall(os.remove, path)
            return 0, 0, loop_err
        end
        if total_img == 0 then
            pcall(os.remove, path)      -- 不留 0 图片的坏 cbz
            return 0, 0, "没有下载到任何图片"
        end
        return total_img, total_ch, nil
    end''',
'''        pcall(arc.close, arc)
        if not ok_loop then
            pcall(os.remove, tmp)
            return 0, 0, loop_err
        end
        if total_img == 0 then
            pcall(os.remove, tmp)      -- 不留 0 图片的坏 cbz
            return 0, 0, "没有下载到任何图片"
        end
        if opts.last > #chapters then truncated = true end
        -- 落最终路径：先腾出旧文件（Windows 上 rename 不覆盖已存在目标）
        if lfs.attributes(path, "mode") == "file" then pcall(os.remove, path) end
        local renamed = os.rename(tmp, path)
        if not renamed then
            pcall(os.remove, tmp)
            return 0, 0, "无法写入漫画文件"
        end
        -- 完整包才写 .done：预算截断的包照样能读，但下次进书会被后台补全
        if truncated then
            ComicCache.clearDone(path)
        else
            ComicCache.markDone(path, total_img)
        end
        return total_img, total_ch, nil, not truncated
    end''')

# 预取命中判定：必须「包有效 + 已完整」
sub("/xread/feature_book_cache.lua",
'''            local have = lfs.attributes(path, "mode") == "file"
            if have and lfs.attributes(path, "size") and lfs.attributes(path, "size") > 1024 then
                self:dlogd("comic_prefetch", "skip i=%d reason=cached", target)''',
'''            -- 0.6.143：只认「有效 zip + 完整标记」。旧代码只看体积 > 1024，
            -- 半个包也算命中，于是缺页的那一话永远不会被补下。
            if ComicCache.packOk(path) and ComicCache.hasDone(path) then
                self:dlogd("comic_prefetch", "skip i=%d reason=cached", target)''')

# 预取子进程：写 part + 统计 ok/fail
sub("/xread/feature_book_cache.lua",
'''                local Archiver = require("ffi/archiver")
                local arc = Archiver.Writer:new{}
                if not arc:open(path, "zip") then return end
                arc:setZipCompression("store")''',
'''                local Archiver = require("ffi/archiver")
                local tmp = path .. ".part"
                pcall(os.remove, tmp)
                local arc = Archiver.Writer:new{}
                if not arc:open(tmp, "zip") then return end
                arc:setZipCompression("store")''')

sub("/xread/feature_book_cache.lua",
'''                local mtime = os.time()
                for j, url in ipairs(urls) do
                    local data = client:downloadImage(url, nil, book.origin, 10)
                    if data then
                        arc:addFileFromMemory(string.format("%04d_%04d.jpg", target, j), data, mtime)
                    end
                end
                arc:close()''',
'''                local mtime = os.time()
                local okn, fail = 0, 0
                for j, url in ipairs(urls) do
                    local data = client:downloadImage(url, nil, book.origin, 10)
                    if data then
                        okn = okn + 1
                        arc:addFileFromMemory(string.format("%04d_%04d.jpg", target, j), data, mtime)
                    else
                        fail = fail + 1
                    end
                end
                arc:close()
                -- 子进程不能直接决定「完整」：把下载结果写给父进程，由它落 .done
                local f = io.open(path .. ".part.txt", "w")
                if f then f:write(string.format("ok=%d fail=%d", okn, fail)); f:close() end''')

# 预取收尾：校验 part 再 rename
sub("/xread/feature_book_cache.lua",
'''                local size = lfs.attributes(path, "size") or 0
                self:dlog("comic_prefetch", "chunk i=%d bytes=%d", target, size)
                if size < 1024 then pcall(os.remove, path) end''',
'''                local tmp = path .. ".part"
                local okn, fail = 0, 0
                local f = io.open(path .. ".part.txt", "r")
                if f then
                    local s = f:read("*a") or ""
                    f:close()
                    okn = tonumber(s:match("ok=(%d+)") or 0) or 0
                    fail = tonumber(s:match("fail=(%d+)") or 0) or 0
                end
                pcall(os.remove, path .. ".part.txt")
                if ComicCache.packOk(tmp) then
                    if lfs.attributes(path, "mode") == "file" then pcall(os.remove, path) end
                    if os.rename(tmp, path) then
                        if fail == 0 then
                            ComicCache.markDone(path, okn)
                        else
                            ComicCache.clearDone(path)
                        end
                        self:dlog("comic_prefetch", "chunk i=%d bytes=%d ok=%d fail=%d",
                            target, lfs.attributes(path, "size") or 0, okn, fail)
                    else
                        pcall(os.remove, tmp)
                        self:dlogw("comic_prefetch", "rename_failed i=%d", target)
                    end
                else
                    pcall(os.remove, tmp)
                    self:dlogw("comic_prefetch", "part_invalid i=%d", target)
                end''')

# 打开时命中判定
sub("/xread/feature_book_cache.lua",
'''        if lfs.attributes(path, "mode") == "file" then
            self:dlog("comic_open", "hit=local skip_download")
            openIt()
            return
        end''',
'''        if ComicCache.packOk(path) then
            self:dlog("comic_open", "hit=local skip_download")
            openIt()
            return
        end
        -- 老版本直接写最终路径留下的残包：必须清掉，否则这次打包 rename 会撞上它
        if lfs.attributes(path, "mode") == "file" then
            pcall(os.remove, path)
            ComicCache.clearDone(path)
            self:dlogw("comic_open", "drop_broken_pack path=%s", tostring(path))
        end''')

# 新增额度回收 + 清除方法
sub("/xread/feature_book_cache.lua",
'''    --- 打开漫画：本地已有包就直接开，没有就下一个（必要时先只下一话）。''',
'''    --- 0.6.143：漫画包额度回收（关书时调）。
    --- 规则：本书留「当前话 + 最近 comic_keep_issues 话」（默认 3），
    --- 再把所有书加起来压到 comic_cache_mb（默认 64MB）以内，只删包不动 _.comic。
    function XRead:trimComicCache(book, around)
        if type(book) ~= "table" then return 0, 0 end
        local ok, del, freed = pcall(function()
            local stem = bookCacheStem(book)
            ComicCache.cleanParts(BOOK_DIR, stem)
            local keep = tonumber(self:getSetting("comic_keep_issues", 3)) or 3
            local mb = tonumber(self:getSetting("comic_cache_mb", 64)) or 64
            local d1, f1 = ComicCache.trimBook(BOOK_DIR, stem, tonumber(around), keep, mb)
            local protect = around and comicPathOf(book, around) or nil
            local d2, f2 = ComicCache.trimGlobal(BOOK_DIR, mb, protect)
            return (d1 or 0) + (d2 or 0), (f1 or 0) + (f2 or 0)
        end)
        if not ok then return 0, 0 end
        if (del or 0) > 0 then
            self:dlog("comic_trim", "book=%s around=%s del=%d freed=%d",
                tostring(book.name), tostring(around), del, freed)
        end
        return del, freed
    end

    --- 清空全部漫画包（设置页「清除」用），返回释放字节
    function XRead:clearComicCache()
        local freed = 0
        pcall(function() freed = ComicCache.clearAll(BOOK_DIR) end)
        return freed
    end

    --- 打开漫画：本地已有包就直接开，没有就下一个（必要时先只下一话）。''')

print("book_cache done")
