-- xread.koplugin/xread/menus/json.lua
-- 菜单规格组共用的 JSON 选择器：优先 json，缺失时回落 dkjson。
-- 0.6.218 拆分后只在这里做一次探测，避免每个规格文件各复制一份 pcall。
local Safe = require("xread.core.err").scope("json")
local ok, json_update = Safe.probe(require, "json")
if not ok then
    ok, json_update = Safe.probe(require, "dkjson")
end
return json_update
