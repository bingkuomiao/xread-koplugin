-- xread.koplugin/xread/cache/cover_index.lua
-- 0.7.33：封面目录指纹索引。任意尺寸封面兜底查询原来每本书都 lfs.dir 全扫一遍；
-- 这里按目录 mtime 缓存「8 位指纹 -> 文件名」，一次扫描复用整批首页/书架查询。
-- 文件新增、删除、裁剪后由 CoverCache 显式 invalidate()，不把过期路径留在索引里。
local Safe = require("xread.core.err").scope("coverindex")
local lfs = require("libs/libkoreader-lfs")

local CoverIndex = {}
CoverIndex.__index = CoverIndex

function CoverIndex.new(dir)
    return setmetatable({ dir = dir, map = nil, sig = nil }, CoverIndex)
end

function CoverIndex:invalidate()
    self.map = nil
    self.sig = nil
end

function CoverIndex:_ensure()
    local sig = 0
    local ok_m, mtime = Safe.probe(lfs.attributes, self.dir, "modification")
    if ok_m then sig = tonumber(mtime) or 0 end
    if self.map and self.sig == sig then return self.map end
    local map = {}
    local ok, iter, obj = Safe.probe(lfs.dir, self.dir)
    if ok then
        for name in iter, obj do
            if type(name) == "string" then
                local fp = name:match("^(%x%x%x%x%x%x%x%x)%-%x+%.png$")
                if fp and not map[fp] then map[fp] = name end
            end
        end
    end
    self.map, self.sig = map, sig
    return map
end

function CoverIndex:path_for(fp)
    if not fp or fp == "" then return nil end
    local name = self:_ensure()[fp]
    if not name then return nil end
    local path = self.dir .. "/" .. name
    local f = io.open(path, "rb")
    if f then f:close() return path end
    -- 文件被外部清掉：丢弃旧索引重扫一次
    self:invalidate()
    name = self:_ensure()[fp]
    if not name then return nil end
    path = self.dir .. "/" .. name
    f = io.open(path, "rb")
    if not f then return nil end
    f:close()
    return path
end

return CoverIndex
