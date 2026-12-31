#!/bin/bash
# TC-377 0.8.157 审查建议修复第五轮：响应大小上限/诊断包原子导出与脱敏/壁纸原子替换/漫画标记与打包回收
CASE_ID="377_08157_review_fixes_round5"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-377 0.8.157 审查建议修复第五轮"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
def read(key): return C.read_text(key, plugin)

# 1) 网络响应大小上限：封面/异步 HTTP/客户端传输/Net/壁纸同步不再无上限缓存整包
cv = read("cache/cover_cache")
assert "local MAX_COVER_BYTES = 12 * 1024 * 1024" in cv
assert "local sink = function(chunk)" in cv and "if not chunk then return 1 end" in cv
assert "if overflow then return nil, \"image too large\" end" in cv, "封面响应超限被网络错误覆盖"
assert "s:find(\"image too large\", 1, true) ~= nil" in cv, "封面超限未进入确定性失败冷却"
assert "ltn12.sink.table" not in cv and "local ltn12" not in cv
assert "function CoverCache:rawTempPath(book, max_w, max_h)" in cv, "封面子进程结果路径不能删"
assert "function CoverCache:writeRawFile" not in cv and "function CoverCache:storeFromRawFile" not in cv

ah = read("net/async_http")
assert "local MAX_RESP_BYTES = 16 * 1024 * 1024" in ah
assert "local function capped_sink(chunks)" in ah
assert "if over() then\n            Subproc.write(path, \"ERR 响应超过上限\")" in ah
assert "if over() then ok_req, code_or_err = false, \"响应超过上限\"" in ah
assert "ltn12.sink.table" not in ah and "local ltn12" not in ah
for token in (
    "local ok, err_id, err_text = Safe.safe(",
    "tostring(err_text or err_id):gsub",
    "local ok_req, code, _, req_err = Net.request(",
    'tostring(req_err or "网络错误")',
):
    assert token in ah, "破坏既有 async_http 契约: " + token

ch = read("net/client_http")
assert "local MAX_RESP_BYTES = 16 * 1024 * 1024" in ch
assert "local sink, over = capped_sink(chunks)" in ch
assert ch.count('if over() then return false, nil, nil, "响应超过上限" end') >= 2
assert "ltn12.sink.table" not in ch, "client_http 仍无上限缓存响应"

na = read("net/api")
assert "local MAX_RESP_BYTES = 16 * 1024 * 1024" in na
assert 'if over() then return false, nil, body, "响应超过上限" end' in na
assert 'if over() then return false, nil, out, "响应超过上限" end' in na
assert "ltn12.sink.table" not in na
assert "if total > 32 * 1024 * 1024 then" in na and 'error("预缓存响应超过上限", 0)' in na
assert "if #buffer > 1024 * 1024 and not buffer:find(\"\\r?\\n\\r?\\n\") then" in na
img = na[na.index("local function downloadImage"):na.index("local function cacheBookSSE")]
assert img.index("if overflow then return nil, \"图片超过") < img.index("if not ok then return nil, \"网络错误\""), \
    "downloadImage 超限错误仍被网络错误覆盖"

ws = read("menus/wallpaper_sync")
for token in (
    "local MAX_LIST_BYTES = 4 * 1024 * 1024",
    "local MAX_IMAGE_BYTES = 32 * 1024 * 1024",
    "local MAX_MD5_BYTES = 4096",
    'if overflow then return nil, "响应超过上限" end',
    "local function httpGetRaw(net, url, timeout, max_bytes)",
    "function M:fetchVia(builder, timeout, max_bytes)",
    'self:fetchVia(function() return self:listUrl(os.time()) end, 6, MAX_LIST_BYTES)',
    "end, timeout, MAX_IMAGE_BYTES)",
    "end, 8, MAX_MD5_BYTES)",
    "local tmp = target .. \".xwp_tmp.\"",
    "if os.rename(tmp, target) then",
):
    assert token in ws, "壁纸同步修复缺少: " + token
assert "ltn12.sink.table" not in ws and "local ltn12" not in ws
assert 'probe("wallpaper", "wallpaper.rmold", os.remove, target)' not in ws, "壁纸仍先删旧文件再改名"
assert 'probe("wallpaper", "wallpaper.rmtmp2", os.remove, tmp)' in ws, "改名失败未清理临时文件"

# 2) 诊断包：写失败清理/临时文件原子改名、崩溃日志副本原子写、PIN 脱敏
dg = read("core/diag")
for token in (
    "if not f:write(hdr, data) then okw = false break end",
    "if not okw or not closed then",
    "Safe.probe(os.remove, path)",
    "local tmp = dst .. \".\" .. tostring({}):match(\"0x%x+\") .. \".tmp\"",
    "if not okw or not closed or not os.rename(tmp, dst) then",
    "local tmp = out .. \".\" .. tostring({}):match(\"0x%x+\") .. \".tmp\"",
    "if not os.rename(tmp, out) then",
    'name:match("^xread%-diag%-[%d%-]+%.zip%.")',
    "pinlockhash = true, pinlocksalt = true",
):
    assert token in dg, "诊断包修复缺少: " + token
assert "maskSettings" in dg and "is_secret_key" in dg

# 3) 设置日志：更多敏感键脱敏
sl = read("core/settings_log")
for token in (
    "pinlock_hash = true", "pinlock_salt = true", "address = true", "username = true",
    "diag_upload_auth = true", 'low_key:find("token", 1, true)',
    'low_key:find("auth", 1, true)', "if is_secret then",
):
    assert token in sl, "设置日志脱敏缺少: " + token

# 4) 原子写/子进程回收：漫画 .done、meta hdr、打包 rename、壁纸/封面旁路
cc = read("cache/comic_cache")
assert 'JC.atomic_write(path .. ".done"' in cc, "漫画 done 标记未原子写"
assert 'io.open(path .. ".done"' not in cc, "漫画 done 标记仍直接写最终路径"

jc = read("data/json_cache")
seg = jc[jc.index("function M.write_hdr"):jc.index("--- 遍历 root")]
assert "return M.atomic_write(M.hdr_path(path)," in seg and "~= nil" in seg, "write_hdr 仍吞写失败"

pk = read("feature/cache/pack")
assert 'if lfs.attributes(path, "mode") == "file" then guard(os.remove, path) end' not in pk, "漫画 pack 仍先删旧包再改名"
assert "if not os.rename(tmp, path) then" in pk and "guard(os.remove, tmp)" in pk
assert pk.count("guard(ffiutil.isSubProcessDone, job.pid, true)") >= 2, "漫画下载子进程未回收"
assert pk.count("guard(ffiutil.isSubProcessDone, job.pid, false)") == 1, "漫画下载超时/停止仍只做非阻塞退出检查（只应保留轮询处）"

lb = read("quick/local_books")
for token in (
    "local tmp = dest .. \".tmp.\" .. tostring({}):match(\"0x%x+\")",
    "local wrote = fout:write(data)",
    "if not wrote or not closed or not os.rename(tmp, dest) then",
    'Err.safe("misc", "quick.rm.tmp", nil, os.remove, tmp)',
):
    assert token in lb, "本地封面原子写缺少: " + token

print("review_fixes_round5=PASS")
PY
[ "$?" -eq 0 ] || fail "0.8.157 审查建议修复第五轮静态契约未通过"

# 网络入口：超限响应返回明确错误而不是整包进内存
cd "$KOREADER_DIR/lib/koreader" || fail "无法进入 KOReader 目录"
./luajit - "$PLUGIN_SRC" <<'LUA'
local root = arg[1]
package.path = root .. "/?.lua;" .. root .. "/?/init.lua;" .. "/opt/koreader/lib/koreader/common/?.lua;" .. package.path
package.loaded["xread.net.http_client"] = {
    request = function(req)
        req.sink(string.rep("x", 9 * 1024 * 1024))
        req.sink(string.rep("x", 9 * 1024 * 1024))
        return true, 200, {}, nil
    end,
}
local Net = require("xread.net.api")
local ok, code, body, err = Net.get("http://example.test/big")
assert(ok == false and err == "响应超过上限", "Net.get 超限响应未报错: " .. tostring(err))
print("net_size_cap_runtime=1")
LUA
[ "$?" -eq 0 ] || fail "Net 响应大小上限运行时单测未通过"

# json_cache.write_hdr：写入失败必须返回 false 供调用方感知
cd "$KOREADER_DIR/lib/koreader" || fail "无法进入 KOReader 目录"
./luajit - "$PLUGIN_SRC" <<'LUA' || fail "write_hdr 失败返回值单测未通过"
local root = arg[1]
package.path = root .. "/?.lua;" .. root .. "/?/init.lua;" .. "/opt/koreader/lib/koreader/common/?.lua;" .. package.path
package.loaded["logger"] = { info = function() end, warn = function() end, dbg = function() end, err = function() end }
package.loaded["gettext"] = function(s) return s end
local JC = require("xread.data.json_cache")
local orig = JC.atomic_write
JC.atomic_write = function() return nil end
assert(JC.write_hdr("/tmp/xread_should_not_exist", 1, 2, 3) == false, "write_hdr 写入失败仍返回 true")
JC.atomic_write = function() return "/tmp/fake" end
assert(JC.write_hdr("/tmp/xread_should_not_exist", 1, 2, 3) == true, "write_hdr 写入成功返回值异常")
JC.atomic_write = orig
print("write_hdr_contract=1")
LUA

case_finish
