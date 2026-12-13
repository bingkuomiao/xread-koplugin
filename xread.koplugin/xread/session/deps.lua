-- xread/session/deps.lua
-- 0.6.287（287-E）：session/ 下 4 个模块（bg_cache / prefetch / open_chapter / open_book）
-- 都是从 main.lua 整段搬出来的，公共 require 面高度重叠。若各自写一遍，
-- 光重复的 8 行窗口就会把 TC-121 的重复度预算顶穿，所以收口到这里一份。
-- 约定：本模块只做「取模块」与「取 LocalUtil 派生函数」，不含任何状态。
local LocalUtil = require("xread.core.local_util")

local D = { LocalUtil = LocalUtil }
D.Err = require("xread.err")
D.Autotest = require("xread.autotest")
D.Plog = require("xread.core.plog")
D.Perf = require("xread.perf")
D.Poll = require("xread.core.poll")
D.UIManager = require("ui/uimanager")
D.Trapper = require("ui/trapper")
D.logger = require("logger")
D._ = require("gettext")
D.T = require("ffi/util").template
D.ffiutil = require("ffi/util")
D.lfs = require("libs/libkoreader-lfs")
D.XUtil = require("xread.util")
D.Paths = require("xread.core.paths")
D.MetaCache = require("xread.meta_cache")
D.ComicLayout = require("xread.comic_layout")
D.ComicPlate = require("xread.comic_plate")
D.MiuiUtil = require("xread.miui.util")
D.Repaint = require("xread.miui.repaint")
D.ProgressToast = require("xread.progress_toast")
D.ActivityStatus = require("xread.activity_status")
D.BackendProbe = require("xread.backend_probe")
D.Context = require("xread.context")
D.SHARED = require("xread.shared")
D.BG = require("xread.bg_state")

D.pageChapterIndex = LocalUtil.pageChapterIndex
D.chapterTitleAgrees = LocalUtil.chapterTitleAgrees
D.xreadTocEntries = LocalUtil.xreadTocEntries
D.looksLikeComic = LocalUtil.looksLikeComic
D.chapterHtmlHead = LocalUtil.chapterHtmlHead
D.chapterBlock = LocalUtil.chapterBlock
D.bookCacheStem = LocalUtil.bookCacheStem
D.cleanupOldBatches = LocalUtil.cleanupOldBatches
D.migrateLegacyBookFiles = LocalUtil.migrateLegacyBookFiles
D.comicMarkPath = LocalUtil.comicMarkPath
D.writeComicMark = LocalUtil.writeComicMark
D.isComicBook = LocalUtil.isComicBook
D.fileSize = LocalUtil.fileSize
D.hotReload = LocalUtil.hotReload
D.disableEndPopup = LocalUtil.disableEndPopup
D.restoreEndPopup = LocalUtil.restoreEndPopup
D.autotest_now = LocalUtil.autotest_now
D.now_ms = LocalUtil.now_ms
D.readable_error = LocalUtil.readable_error
D.readable_error_parts = LocalUtil.readable_error_parts
D.reapSubProcess = LocalUtil.reapSubProcess
D.reapSubProcessAsync = LocalUtil.reapSubProcessAsync
D.wallClock = require("xread.wall_clock").now

return D
