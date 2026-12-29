-- xread.koplugin/xread/menus/account.lua
--
-- 0.6.230：卡片骨架（字段行 / 编辑弹窗 / 标题行 ✕ / 分割线 / Modal）抽到
-- xread.panels.form_panel，这里只留「账号这三个字段 + 保存时同步登录态」。
local _ = require("gettext")
local MU = require("xread.uikit.util")
local M = {}
function M.setup(env)
    local XRead, Shared = env.XRead, env.SHARED
    local api = Shared.services.menu_entries or {}; Shared.services.menu_entries = api
    function api.showAccountManage(self)
        local FormPanel = require("xread.panels.form_panel")
        local draft = self._account_draft
        if not draft then
            draft = {
                nickname = tostring(Shared.services.settings_log.getSetting(self, "nickname", "") or ""),
                username = tostring(Shared.services.settings_log.getSetting(self, "username", "") or ""),
                password = tostring(Shared.services.settings_log.getSetting(self, "password", "") or ""),
            }
            self._account_draft = draft
        end
        -- 空值显示「(未设置)」，密码非空只显示 ******
        local function shown(key, is_password)
            local v = tostring(draft[key] or "")
            if v == "" then return _("(未设置)") end
            if is_password then return "******" end
            return v
        end
        self._form_panel_dialog = FormPanel.show{
            title = _("账号管理"),
            draft = draft,
            fields = {
                {
                    key = "nickname", label = _("昵称"),
                    format = function() return shown("nickname") end,
                    validate = MU.nickname_width_ok,
                    invalid_text = MU.nickname_limit_text(),
                },
                {
                    key = "username", label = _("账号"),
                    format = function() return shown("username") end,
                },
                {
                    key = "password", label = _("密码"), password = true,
                    format = function() return shown("password", true) end,
                },
            },
            reopen = function() api.showAccountManage(self) end,
            on_save = function(d)
                local old_username = Shared.services.settings_log.getSetting(self, "username", "")
                local old_password = Shared.services.settings_log.getSetting(self, "password", "")
                local old_address = Shared.services.settings_log.getSetting(self, "address", "")
                Shared.services.settings_log.saveSetting(self, "nickname", d.nickname)
                Shared.services.settings_log.saveSetting(self, "username", d.username)
                Shared.services.settings_log.saveSetting(self, "password", d.password)
                -- 用户名/密码改了：登录态与所有用到用户名的地方一起切过去
                -- 延迟登录：让设置页/账号页先关掉，再在后台走登录（最长 12s，不能卡住关闭动作）
                Shared.services.backend._syncCredentials(self, old_username, old_password, old_address, true)
                self._account_draft = nil
            end,
            on_after_close = function(changed)
                -- 0.7.48：内容没改就别重建首页；草稿无论如何在关页后清掉，
                -- 避免未触发 on_save 时下次打开还拿着旧值。
                if changed then
                    local refreshed = Shared.services.home.refreshHomeAccountName
                        and Shared.services.home.refreshHomeAccountName(self)
                    if not refreshed then Shared.services.home.refreshHomeIfOpen(self) end
                end   -- 昵称/账号名改动实时反映到首页顶栏
                self._account_draft = nil
                -- 0.7.14：账号/密码可能刚改过，关页时把连接状态补推一次顶栏
                -- （重登结果是「已连接」的直接证据，不必等首页心跳或进书）。
                Shared.services.backend.flushConnStatus(self, "account_page")
            end,
        }
    end
end
return M
