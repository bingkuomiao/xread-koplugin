#!/bin/bash
# TC-376 0.8.156 审查建议修复第四轮：缓存/标记原子写、更新下载大小上限、journal 合法性校验、缓存关闭后状态收口
CASE_ID="376_08156_review_fixes_round4"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-376 0.8.156 审查建议修复第四轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

# 1) 封面缓存：PNG 与 .bb8 均先写同目录临时文件再原子替换，失败清理临时文件
cv = read("cache/cover_cache")
seg = cv[cv.index("function CoverCache:storeFromData"):]
seg = seg[:seg.index("function ", 20)]
for token in (
    "local dst = self.dir .. \"/\" .. self:fileNameFor(book, max_w, max_h)",
    "local png_tmp = dst .. \".tmp\"",
    "out:writePNG(png_tmp)",
    "if os.rename(png_tmp, dst) == nil then",
    "local bb8_tmp = bb8_path .. \".tmp\"",
    "if not (bb8_ok and os.rename(bb8_tmp, bb8_path)) then",
    "Safe.probe(os.remove, dst .. \".tmp\")",
):
    assert token in seg, "封面缓存原子写缺少: " + token
assert "out:writePNG(dst)" not in seg and "out:writePNG(path)" not in seg, "封面仍直接写最终 PNG"
assert 'io.open(bb8_path, "wb")' not in seg, "bb8 仍直接写最终文件"

# 2) 漫画标记：使用 writeAtomicFile 原子写
lu = read("core/local_util")
mark = lu[lu.index("local function writeComicMark"):]
mark = mark[:mark.index("\nlocal function ", 10)]
assert "writeAtomicFile(path, string.format(" in mark, "漫画标记未使用原子写"
assert 'io.open(path, "w")' not in mark, "漫画标记仍直接写最终路径"
assert "local writeAtomicFile\nlocal function writeComicMark" in lu, "writeAtomicFile 未前置声明"
assert "writeAtomicFile = function(path, text)" in lu, "writeAtomicFile 定义未改为前置赋值"

# 3) 更新下载：流式 sink 限制响应大小；整包按 manifest.package_size 上限；md5 小上限
upd = read("menus/updater")
assert "local DEFAULT_HTTP_MAX_BYTES = 8 * 1024 * 1024" in upd
assert "local function httpGetRaw(net, url, timeout, max_bytes)" in upd
assert "if total > limit then" in upd and "overflow = true" in upd
assert "function Updater:httpFetchVia(builder, timeout, max_bytes)" in upd
assert "function Updater:httpFetch(rel, timeout, max_bytes)" in upd
assert "ltn12.sink.table" not in upd, "更新下载仍无上限缓存整包"

up = read("menus/updater_package")
assert "local MAX_PKG_BYTES = 64 * 1024 * 1024" in up
assert "local max_bytes = (size_hint and size_hint > 0) and size_hint or MAX_PKG_BYTES" in up
assert "self:httpFetch(zip_name, nil, max_bytes)" in up, "整包下载未传入大小上限"
assert 'self:httpFetch(zip_name .. ".md5", nil, 4096)' in up, "md5 下载未设置小上限"

# 4) 中断安装 journal：校验 plugin_root 与 backup_dir 归属，非法 journal 丢弃不执行恢复写删
rec = up[up.index("function Updater:recoverInterruptedInstall"):]
rec = rec[:rec.index("\nfunction Updater:installArchive")]
assert "local expected_root = tostring(self.plugin_root or \"\"):gsub(\"/+$\", \"\")" in rec
assert "journal_root ~= expected_root" in rec, "未校验 journal plugin_root"
assert "journal_backup ~= expected_backup" in rec, "未校验 journal backup_dir"
assert "safe_base = base:match(\"^[%w%._%-]+$\")" in rec, "未校验 journal 文件名"
assert 'logger.warn("xread updater: drop invalid interrupted install journal", name)' in rec
assert "if invalid_journal then\n                probe(os.remove, jpath)" in rec, "非法 journal 未丢弃"

# 5) 缓存管理：applyUsage 在面板关闭后直接返回
ca = read("menus/cache")
assert "local function applyUsage(snap)\n            if panel_closed then return end" in ca, "applyUsage 关闭后仍写状态"

print("review_fixes_round4=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.156 审查建议修复第四轮契约未通过"

case_finish
