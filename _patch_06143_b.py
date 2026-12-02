# -*- coding: utf-8 -*-
"""0.6.143 B：缓存设置从「测试管理」搬到「设置 → 缓存管理」，并按用户要求改文案"""
import io, os

ROOT = r"D:\xread-dev\work-06142\xread-src\xread.koplugin"

def read(p):
    return io.open(p, "r", encoding="utf-8", newline="").read()

def write(p, s):
    nl = "\r\n" if "\r\n" in s else "\n"
    io.open(p, "w", encoding="utf-8", newline="").write(s.replace("\r\n", "\n").replace("\n", nl))

def sub(path, old, new, expect=1):
    p = os.path.join(ROOT, path.lstrip(chr(47)))
    s = read(p).replace("\r\n", "\n")
    n = s.count(old)
    assert n == expect, "%s: 期望 %d 实际 %d\n%s" % (path, expect, n, old[:160])
    write(p, s.replace(old, new))
    print("OK", path)

M = "/xread/feature_menus.lua"

# ---------- 1. 测试管理里删掉整块「章节缓存」 ----------
start = '''        -- ---------- 章节缓存（0.6.142） ----------
        -- 额度四档循环：16 / 32 / 64 / 128 MB（KPW3 默认 32）；'''
end_marker = '''        local cache_row = ctlRow(_("章节缓存"), cache_group)
'''
p = os.path.join(ROOT, M.lstrip("/"))
s = read(p).replace("\r\n", "\n")
i = s.find(start)
if i < 0:
    print("SKIP 已删过")
j = s.find(end_marker, i)
if j < 0:
    pass
else:
    s = s[:i] + s[j + len(end_marker):]
    write(p, s)
    print("OK 删除测试管理里的章节缓存行")

sub(M,
'''            VerticalGroup:new{ align = "left", test_row, rowLine(), level_row,
                rowLine(), open_row, rowLine(), cache_row },''',
'''            VerticalGroup:new{ align = "left", test_row, rowLine(), level_row,
                rowLine(), open_row },''')

# 测试管理不再暴露这些控件（避免 autotest 找不到东西时误点）
sub(M,
'''                cache_mb = cache_mb_btn, cache_clear = cache_clear_btn,
                cycle_cache_mb = cycleCacheMb, clear_cache = clearChapterCache,
''', '')

# ---------- 2. 文案：前端/后端 ----------
sub(M, '_("浏览器缓存预加载章节数")', '_("前端缓存预加载章节")')
sub(M, '_("服务器缓存预加载章节数")', '_("后端缓存预加载章节")')

# ---------- 3. 缓存管理里加额度行 ----------
sub(M,
'''        ''',
'''        local depth_row = ctlRow(_("后端缓存预加载章节"), seg_group)
        -- ---------- 前端章节缓存额度（0.6.143：从「测试管理」搬到这里） ----------
        -- 32M / 64M 单选（写 chapter_cache_mb），「清除」立即清空并回执释放量。
        local quota_gap = Screen:scaleBySize(8)
        local quota_btn_w = math.floor((ctl_w - quota_gap * 2) / 3)
        local quota_now = tonumber(self:getSetting("chapter_cache_mb", 32)) or 32
        local quota_group = HorizontalGroup:new{ align = "center" }
        for _i, mb in ipairs({ 32, 64 }) do
            local active = (quota_now == mb)
            local mb_v = mb
            quota_group[#quota_group + 1] = SegButton:new{
                text = T(_("%1M"), tostring(mb_v)),
                width = quota_btn_w, height = step_btn_h, active = active,
                callback = function()
                    self:saveSetting("chapter_cache_mb", mb_v)
                    refreshDialog()
                end,
            }
            quota_group[#quota_group + 1] = HorizontalSpan:new{ width = quota_gap }
        end
        quota_group[#quota_group + 1] = SegButton:new{
            text = _("清除"), width = quota_btn_w, height = step_btn_h, active = false,
            callback = function()
                local freed = 0
                pcall(function()
                    if self.chapter_cache and self.chapter_cache.clearAll then
                        freed = self.chapter_cache:clearAll()
                    end
                end)
                self:toast(T(_("已清除章节缓存：%1"),
                    string.format("%.1f MB", (tonumber(freed) or 0) / 1048576)), 3)
            end,
        }
        local quota_row = ctlRow(_("前端章节缓存额度"), quota_group)

        -- ---------- 漫画缓存额度（0.6.143） ----------
        -- 一话一包，容易被翻成几百 MB：这里给四档总额 + 清除，
        -- 具体保留几话由 comic_keep_issues（默认 3）决定，关书时回收。
        local comic_now = tonumber(self:getSetting("comic_cache_mb", 64)) or 64
        local COMIC_CHOICES = { 32, 64, 128 }
        local comic_mb_btn, comic_clear_btn
        local comic_btn_w = math.floor((ctl_w - quota_gap) / 2)
        comic_mb_btn = SegButton:new{
            text = T(_("%1 MB"), tostring(comic_now)),
            width = comic_btn_w, height = step_btn_h, active = false,
            callback = function()
                local idx = 1
                for _i, v in ipairs(COMIC_CHOICES) do
                    if v == comic_now then idx = _i break end
                end
                comic_now = COMIC_CHOICES[(idx % #COMIC_CHOICES) + 1]
                self:saveSetting("comic_cache_mb", comic_now)
                refreshDialog()
            end,
        }
        comic_clear_btn = SegButton:new{
            text = _("清除"), width = comic_btn_w, height = step_btn_h, active = false,
            callback = function()
                local freed = 0
                pcall(function()
                    if self.clearComicCache then freed = self:clearComicCache() end
                end)
                self:toast(T(_("已清除漫画缓存：%1"),
                    string.format("%.1f MB", (tonumber(freed) or 0) / 1048576)), 3)
            end,
        }
        local comic_group = HorizontalGroup:new{ align = "center",
            comic_mb_btn, HorizontalSpan:new{ width = quota_gap }, comic_clear_btn }
        local comic_row = ctlRow(_("漫画缓存额度"), comic_group)''')

sub(M,
'''        rows[#rows + 1] = card({ stepper_row, depth_row })''',
'''        rows[#rows + 1] = card({ stepper_row, depth_row, quota_row, comic_row })''')

print("menus done")
