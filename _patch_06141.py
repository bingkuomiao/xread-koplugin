# -*- coding: utf-8 -*-
import io, sys, re

ROOT = "/home/user/xread-src/xread.koplugin"

def read(p):
    with io.open(p, "r", encoding="utf-8") as f:
        return f.read()

def write(p, s):
    with io.open(p, "w", encoding="utf-8", newline="\n") as f:
        f.write(s)

# ---------- 1. feature_menus.lua：文案 ----------
p = ROOT + "/xread/feature_menus.lua"
s = read(p)
n = s.count("服务端联通性测试")
s = s.replace("服务端联通性测试", "后端连通测试")
write(p, s)
print("feature_menus.lua 文案替换:", n)

# ---------- 2. main.lua：记录子项表 ----------
p = ROOT + "/main.lua"
s = read(p)
anchor = """            {
                text = _("关于本机"),
                callback = function() self:showAboutPanel() end,
            },
        },
    }
end"""
repl = """            {
                text = _("关于本机"),
                callback = function() self:showAboutPanel() end,
            },
        },
    }
    -- 0.6.141：记下这份子项表，首页点标题时用它把菜单直接落进「阅读X」这一层
    -- （feature_home.lua 的 _enterXReadMenuLevel 按这张表和文本定位那一行）。
    self._xreadMenuSub = menu_items.xread.sub_item_table
    self._xreadMenuText = menu_items.xread.text
end"""
assert s.count(anchor) == 1, "main.lua anchor count=%d" % s.count(anchor)
s = s.replace(anchor, repl)
write(p, s)
print("main.lua 已插入子项表记录")

# ---------- 3. feature_home.lua ----------
p = ROOT + "/xread/feature_home.lua"
s = read(p)

old_head = """    -- 首页点左上角标题：呼出 KOReader 菜单（阅读X 入口所在）
    function XRead:openReaderMenuFromHome()"""
new_head = """    -- 首页点左上角标题：呼出 KOReader 原生菜单，并直接落进「阅读X」这一层
    -- 0.6.141（用户要求）：点标题后的画面 =「先顶出 KOReader 原生菜单工具栏，再点列表里的
    -- 阅读X」——即直接看到那六条功能项（我的首页/我的书架/地址管理/账号管理/测试管理/关于本机），
    -- 而不是工具页那列插件清单。菜单本体仍是 KOReader 原生的（页签、返回、分页都在）。
    -- 做法就是替用户点一下那一行：调 TouchMenu:onMenuSelect，它内部 push item_table_stack
    -- 并 updateItems，和手指点下去走的是同一条路径。
    function XRead:_enterXReadMenuLevel(menu)
        local container = menu and menu.menu_container
        local mm = container and container[1]
        if not mm then return false end
        local want_sub, want_text = self._xreadMenuSub, self._xreadMenuText

        local function is_target(item)
            if type(item) ~= "table" then return false end
            local st = item.sub_item_table
            if want_sub and st == want_sub then return true end
            return st ~= nil and #st > 0 and want_text ~= nil
                and tostring(item.text or "") == tostring(want_text)
        end
        local function find_in(tbl)
            for _i, item in ipairs(tbl or {}) do
                if is_target(item) then return item end
            end
            return nil
        end

        -- 当前页签里就有（正常情况：工具页签）——等价于点它一下
        local item = find_in(mm.item_table)
        if item and type(mm.onMenuSelect) == "function" then
            pcall(function() mm:onMenuSelect(item) end)
            return true
        end
        -- 落在别的页签：先切过去，再点
        for ti, tab in ipairs(mm.tab_item_table or {}) do
            if find_in(tab) then
                if pcall(function() mm:switchMenuTab(ti) end) then
                    local item2 = find_in(mm.item_table)
                    if item2 then
                        pcall(function() mm:onMenuSelect(item2) end)
                        return true
                    end
                end
                break
            end
        end
        return false
    end
    function XRead:openReaderMenuFromHome()"""
assert s.count(old_head) == 1, "feature_home old_head count=%d" % s.count(old_head)
s = s.replace(old_head, new_head)

old_hook = """                if after and after ~= before then
                    if Autotest.enabled() then Autotest.log("header_title menu_ok") end
                    return
                end"""
new_hook = """                if after and after ~= before then
                    if Autotest.enabled() then Autotest.log("header_title menu_ok") end
                    -- 菜单画出来之后再进一层，落到「阅读X」的六条功能项上。
                    UIManager:nextTick(function()
                        pcall(function() self:_enterXReadMenuLevel(menu) end)
                    end)
                    return
                end"""
assert s.count(old_hook) == 1, "feature_home old_hook count=%d" % s.count(old_hook)
s = s.replace(old_hook, new_hook)
write(p, s)
print("feature_home.lua 已插入 _enterXReadMenuLevel 与钩子")

# ---------- 4. 版本号 ----------
p = ROOT + "/_meta.lua"
s = read(p)
assert 'version = "0.6.139"' in s
s = s.replace('version = "0.6.139"', 'version = "0.6.141"')
write(p, s)
print("版本 -> 0.6.141")
