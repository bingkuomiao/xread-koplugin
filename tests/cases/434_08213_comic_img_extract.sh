#!/bin/bash
# TC-434 0.8.213 漫画图片地址提取：单标签只取一个地址 + srcset + HTML 实体
# 缺陷：
# 1) net/api.extractImageUrls 的 scan_tag 遍历所有属性并全部 push，懒加载标签
#    <img src="loading.gif" data-original="/pages/1.jpg"> 会输出真实图和占位图两个地址，
#    漫画页数翻倍；
# 2) srcset 判定用 name:lower():find("srcset")，而 name 是 "[Ss][Rr]..." 模式串，
#    lower 后永远不含 "srcset"，srcset 分支是死代码，带倍率/宽度描述或逗号候选的
#    srcset 被整段当成一个 URL；
# 3) 属性值里的 HTML 实体未解码，src="/proxy?a=1&amp;url=2" 原样带入 HTTP 请求。
# 契约：单标签按 data-original..srcset..src 优先级命中一个可用地址即停；
#    srcset 取第一个候选并去掉描述；属性实体解码；无效 data:/javascript: 回退下一属性。
CASE_ID="434_08213_comic_img_extract"
source "$(dirname "$0")/../lib/common.sh"

case_begin "TC-434 漫画图片地址提取单标签单地址、srcset 与实体解码"

PLUGIN_SRC="$PLUGIN_SRC" python3 - <<'PY'
import os, subprocess
from pathlib import Path
import xread_contract as C

plugin = Path(os.environ["PLUGIN_SRC"])
api = C.read_text("net/api", plugin)
assert 'if name:lower():find("srcset", 1, true)' not in api, "srcset 死代码判定仍存在"
assert 'if item[2] == "srcset"' in api, "srcset 分支未按实际属性名判定"
assert 'if push(u) then break end' in api, "单标签命中可用地址后未停止收集"
assert 'if seen[u] then return true end' in api, "重复地址未按已命中处理，可能回落占位 src"
assert 'u = u:match("^%s*([^%s,]+)")' in api, "srcset 候选未去描述与逗号"
assert 'local function decode_attr(u)' in api and 'decode_attr(u):gsub' in api, "属性值未解码 HTML 实体"
p = subprocess.run(["/opt/koreader/lib/koreader/luajit", "-e",
                    "assert(loadfile([[%s]]))" % C.resolve_path("net/api", plugin)],
                   capture_output=True, text=True)
assert p.returncode == 0, f"语法错误 net/api: {p.stderr}"
print("img_extract_static=PASS")
PY
[ "$?" -eq 0 ] || fail "图片地址提取静态契约未通过"

TMPLUA=$(mktemp /tmp/xread_img_extract_434_XXXX.lua)
cat >"$TMPLUA" <<'LUA'
local plugin = assert(os.getenv("PLUGIN_SRC"))
package.path = plugin .. "/?.lua;" .. plugin .. "/?/init.lua;/opt/koreader/lib/koreader/?.lua;/opt/koreader/lib/koreader/?/init.lua;/opt/koreader/lib/koreader/common/?.lua;" .. package.path
local Api = require("xread.net.api")
local helpers = Api.setupClientHelpers({
    Safe = { probe = function(fn, ...) local ok, v = pcall(fn, ...); return ok, v end },
    json = { decode = function() return nil end },
})
local function expect(label, html, want)
    local got = helpers.extractImageUrls(html)
    assert(#got == #want, label .. " 数量不符: got=" .. tostring(#got) .. " [" .. table.concat(got, " | ") .. "]")
    for i = 1, #want do
        assert(got[i] == want[i], label .. " 第" .. i .. "项不符: " .. tostring(got[i]))
    end
end
-- 1) 懒加载：data-original 真实地址优先，不能再把占位 src 也收进来
expect("lazy data-original",
    '<img src="loading.gif" data-original="/pages/1.jpg">',
    { "/pages/1.jpg" })
-- 2) data-src 与占位 src；同一真实地址重复出现时也不能回落把占位 src 收进来
expect("lazy data-src dup",
    '<img data-src="/pages/2.jpg" src="/placeholder.gif"><img data-src="/pages/2.jpg" src="/placeholder.gif">',
    { "/pages/2.jpg" })
-- 3) srcset 取首个候选并去掉 1x/宽度描述；小写与大写属性名一致
expect("srcset lower",
    '<img srcset="https://x/a.jpg 1x, https://x/b.jpg 2x" src="fallback.jpg">',
    { "https://x/a.jpg" })
expect("srcset upper",
    '<IMG SRCSET="/p/a.jpg 480w, /p/b.jpg 960w">',
    { "/p/a.jpg" })
-- 4) data: 无效地址跳过并回退到可用 src；javascript: 占位同理
expect("invalid fallback",
    '<img data-src="data:image/gif;base64,R0lGOD" src="/real.jpg">',
    { "/real.jpg" })
expect("javascript fallback",
    '<img data-original="javascript:void(0)" src="/fallback.jpg">',
    { "/fallback.jpg" })
-- 5) HTML 实体解码：&amp; 不得原样进入 HTTP 查询串
expect("entity decode",
    '<img src="/reader3/bookSourceProxy?bookSourceUrl=https%3A%2F%2Fcomic.mkzcdn.com&amp;url=https%3A%2F%2Foss.mkzcdn.com%2Fpage.jpg">',
    { "/reader3/bookSourceProxy?bookSourceUrl=https%3A%2F%2Fcomic.mkzcdn.com&url=https%3A%2F%2Foss.mkzcdn.com%2Fpage.jpg" })
expect("entity numeric",
    '<img data-original="/p.jpg?a=1&#38;b=2&amp;c=3">',
    { "/p.jpg?a=1&b=2&c=3" })
-- 6) 普通多图与全局去重回归
expect("normal",
    '<img src="/a.jpg"><img src="/a.jpg"><img src="/b.jpg">',
    { "/a.jpg", "/b.jpg" })
io.write("OK\n")
LUA

out=$(cd "$KOREADER_DIR" && PLUGIN_SRC="$PLUGIN_SRC" XREAD_LUA_PATH="$PLUGIN_SRC" ./lib/koreader/luajit "$TMPLUA" 2>&1)
rc=$?
rm -f "$TMPLUA"
if [ "$rc" -ne 0 ] || [ "$out" != "OK" ]; then
    fail "图片地址提取运行校验失败：$(echo "$out" | tail -4)"
fi
log "  单标签单地址 + srcset + 实体解码 PASS"

case_finish
