#!/bin/bash
# TC-215 0.7.76 契约：从后端 WebDAV /wallpaper 同步屏保壁纸 + 插件管理页手动入口
# ① 壁纸同步模块 wallpaper_sync.lua：列 /wallpaper / 下 /wallpaper/<name>，图片筛选、
#    增量跳过、二进制写盘、md5 校验、带重登；落盘到 <data>/xread/wallpaper/。
# ② 插件管理页 showBootManage 有「后端壁纸文件」行与「同步」按钮，先关面板再触发 syncWallpapers。
# ③ 版本号推进到 0.7.79。
CASE_ID="215_0776_contracts"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-215 0.7.76 屏保壁纸同步与版本号契约"

python3 - "$PLUGIN_SRC" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])

def read(rel): return __import__("xread_contract").read_text(rel, root)

sync = read("menus/wallpaper_sync")
update = read("menus/update")
bootm = read("menus/boot_manage")
wallpaper = read("menus/update_wallpaper")
meta = read("_meta")

# 1) wallpaper_sync：WebDAV 通道指向 /wallpaper（不是 /plugin）
assert "getWebdavFileList?path=/wallpaper" in sync, "列目录未指向 /wallpaper"
assert "getWebdavFile?path=/wallpaper/" in sync, "下载未指向 /wallpaper/<文件>"
assert "accessToken" in sync, "未带 accessToken"
assert "self.client:login" in sync, "401/403 未自动重登"
# 图片筛选
assert "local IMAGE_EXT" in sync and "png = true" in sync and "webp = true" in sync, "图片扩展名筛选缺失"
# 落盘到统一根下的 wallpaper 目录
assert "Paths.wallpaperDir()" in sync, "未落盘到统一目录 wallpaper/"
assert 'io.open(tmp, "wb")' in sync, "二进制未以 wb 写盘"
# 增量与 md5
assert "本地同名" in sync and "item.size" in sync, "增量跳过判定缺失"
assert "localMd5" in sync and ".md5" in sync, "md5 校验缺失"
# 文件名清洗防穿越
assert "function safeName" in sync and '"[^/\\\\]+$"' in sync, "文件名未清洗（路径穿越风险）"
# 子进程只回传纯文本摘要：模块不 require 任何 UI 模块
for ui in ("ui/uimanager", "ui/widget/", "xread.panels."):
    assert ui not in sync, "同步模块不应依赖 UI: %s" % ui

# 2) 维护管理页入口：showTestManage 内有按钮，先关面板再触发 syncWallpapers
assert "function api.showBootManage(self)" in update, "showBootManage 入口不存在"
assert "function M.show(self)" in bootm, "boot_manage 面板不存在"
maint = read("menus/test")
maint = maint[maint.index("function MenuEntries.showTestManage(self)"):]
assert 'local wall_label = _("后端壁纸文件")' in maint, "维护管理页缺少「后端壁纸文件」标签"
assert 'text = _("同步")' in maint and "SegButton:new" in maint, "维护管理页缺少右侧「同步」按钮"
assert "本机 %d 张" not in maint, "壁纸标签仍残留括号数量内容"
assert "SHARED.services.menu_entries.syncWallpapers(self)" in maint, "按钮未触发 syncWallpapers"
assert "Repaint.close(dialog)" in maint and "lifecycle.next_tick(function()" in maint, "未先关面板再触发（弹层叠加风险）"
# 同步流程：子进程 + 进度 + 结果提示
assert "function api.syncWallpapers(self)" in wallpaper, "syncWallpapers 流程缺失"
flow = wallpaper[wallpaper.index("function api.syncWallpapers(self)"):]
assert "childSyncWallpapers" in flow and "Subproc.start" in flow, "未走子进程下载"
assert "ProgressToast.show" in flow and "finish(" in flow, "缺少进度/结果提示"
assert "xread.menus.wallpaper_sync" in flow, "流程未调用同步模块"

# 3) 版本号
assert __import__("os").environ["XREAD_VERSION_LINE"] in meta, "版本号与 _meta.lua 不一致"

print("0776_contracts=1")
PY
[ "$?" -eq 0 ] || fail "0.7.76 契约未通过"

case_finish
