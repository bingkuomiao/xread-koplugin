-- xread.koplugin/xread/feature/cache/remove.lua
-- 书架侧删除一本：确认框（防重入看框是否在屏上）→ 清后端记录 → 清本地缓存 → 刷新书架。
-- 0.7.2：从 feature_book_cache.lua 的 install_remove 整块搬出，方法仍挂在 XRead 上，行为不变。
local Autotest = require("xread.core.autotest")
local UIManager = require("ui/uimanager")
local util = require("util")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")
local T = require("ffi/util").template
local MessageBox = require("xread.ui.message_box")
local guard = require("xread.feature.cache.guard")

local M = {}

function M.setup(env)
    local XRead = env.XRead
    local SHARED = env.SHARED
    local removeBookCacheFiles = env.removeBookCacheFiles
    function XRead:_confirmRemoveBook(book)
        -- 0.6.179：防重入看「确认框还在屏上」，而不是 os.clock 去重（CPU 时间在空闲界面几乎不走，
        -- 点过「忽略」后长按会被误判连点而静默 return）。不依赖关闭回调，框一消失即恢复。
        local prev = self._remove_confirm_box
        if prev and UIManager:isWidgetShown(prev) then return end
        local box
        box = MessageBox.confirm{
            title = _("删除书籍"),
            msg = T(_("移除「%1」？"), book.name or ""),
            note = _("服务器书架与本地缓存都会删除，无法撤销。"),
            ok_text = _("移除"),
            -- 0.6.169：长按封面在「抬起」时还会再发一次 tap，默认 confirm 可被
            -- 点外部关闭，对话框会自己消失。这里锁成只能点按钮关闭。
            dismissable = false,
            sticky = true,
            callback = function(ok)
                if not ok then return end
                self:_doRemoveBook(book)
            end,
        }
        self._remove_confirm_box = box
    end
    -- 删除的实际执行体（确认框之后走这里；自动用例也直接调它）
    function XRead:_doRemoveBook(book)
                self:runQuiet(function()
                    local del_ok = self.client:deleteBook(book)
                    if Autotest.enabled() then
                        Autotest.logf("shelf_book_removed name=%s ok=%s",
                            tostring(book.name or ""), tostring(del_ok == true))
                        Autotest.flush()
                    end
                    if del_ok then
                        -- 清本地：章节分片目录 + 目录缓存 + 整本缓存文件 + 封面缓存
                        guard(function()
                            local util = require("util")
                            local dir = self.chapter_cache:dirFor(book)
                            if lfs.attributes(dir, "mode") == "directory" then util.purgeDir(dir) end
                            self.meta_cache:removeChapters(book)
                            removeBookCacheFiles(book)
                            if self.cover_cache and self.cover_cache.removeBook then
                                self.cover_cache:removeBook(book)
                            end
                        end)
                        -- 先本地摘掉：即使随后拉书架失败（离线/超时），
                        -- 首页和书架也不会继续残留这本书
                        guard(function() self.meta_cache:removeShelfBook(book) end)
                        -- 再拉一次最新书架，确认服务端状态
                        local fresh
                        local ok_fresh, res = guard(function() return self.client:getBookshelf() end)
                        if ok_fresh and type(res) == "table" and #res > 0 then
                            -- 0.6.192：merge 而不是覆盖，保住本地顺序（removeShelfBook 已摘掉这本书）
                            local local_books = self.meta_cache:getShelf(nil)
                            fresh = self.meta_cache:mergeShelf(res, local_books) or res
                            guard(function() self.meta_cache:putShelf(fresh) end)
                        end
                        -- 最后重建当前可见的界面：原来只写了缓存文件，
                        -- 屏幕上的图层还是旧的，用户看到「删了书还在」。
                        guard(function() self:_refreshShelvesAfterRemove(book, fresh) end)
                    else
                        self:showInfo(_("移除失败"))
                    end
                end)
    end
    --- 删除一本书后重建当前可见的书架 / 首页。
    -- @param book        被删的书（用于兜底过滤）
    -- @param fresh_books 删除后重新拉到的书架（可能为 nil：网络失败时用本地缓存）
    function XRead:_refreshShelvesAfterRemove(book, fresh_books)
        local books = fresh_books
        if type(books) ~= "table" then
            books = self.meta_cache:getShelf(nil) or {}
        end
        -- 兜底再过滤一次：缓存里万一还留着同一本，也别画出来
        local want = tostring(book and book.bookUrl or "")
        local kept = {}
        for _i, b in ipairs(books) do
            if want == "" or tostring(b.bookUrl or "") ~= want then kept[#kept + 1] = b end
        end
        books = kept
        if Autotest.enabled() then
            Autotest.logf("shelf_refresh_after_remove name=%s left=%d",
                tostring(book and book.name or ""), #books)
            Autotest.flush()
        end
        local shelf = self._shelf_view
        if shelf and not shelf._miu_closed then
            -- 全屏书架在栈里且盖着首页：只重建书架，首页等返回时再重建
            if #books > 0 then
                self:showBookshelf(self._shelf_page or 1, books)
            else
                guard(function() UIManager:close(shelf) end)
                self._shelf_view, SHARED.shelf_view = nil, nil
                self:showHome(self._home_shelf_page or 1)
            end
            return
        end
        if self._home_view and not self._home_view._miu_closed then
            self._home_refresh_at = 0
            if type(self._rebuildHomeNow) == "function" then
                guard(function() self:_rebuildHomeNow() end)
            else
                guard(function() self:_refreshHomeIfOpen() end)
            end
        end
    end
    -- 正文「下载」：把整本书导出为 EPUB 到 Kindle/KOReader 本地文档目录。
    -- 后端无整本下载接口，按目录逐章 getBookContent；优先用本地章节缓存， networked 拉取带重试。
end

return M
