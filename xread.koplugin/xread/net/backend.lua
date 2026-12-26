local Safe = require("xread.core.err").scope("backend")
local logger = require("logger")
local Plog = require("xread.core.plog")
local _ = require("gettext")
local T = require("ffi/util").template
local UIManager = require("ui/uimanager")
local Trapper = require("ui/trapper")
local Autotest = require("xread.core.autotest")
local M, Repaint, ProgressToast = {}
function M.set_ui(d) Repaint, ProgressToast = (d and d.repaint) or Repaint, (d and d.progress_toast) or ProgressToast end
function M.setup(env)
    local XRead = env.XRead; local api = {}
    local BackendProbe = env.BackendProbe
    local SHARED = env.SHARED; SHARED.services.backend = api
    local MessageBox = env.MessageBox
    local readable_error = env.readable_error
    local readable_error_parts = env.readable_error_parts
    local ActivityStatus = env.ActivityStatus
    local now_ms = env.now_ms
-- ---------- 后端可用性守卫 ---------- 背景：地址填错 / 后端没起时，插件里所有 HTTP 都是 UI 线程上的同步调用。
-- 以前点「我的首页 / 我的书架 / 测试连接 / 更新」会整机冻结十几秒到半分钟， 画面停在原处、点击毫无反应，也**不报任何错**——用户只能以为插件坏了。 
-- 现在：真要发网络请求之前，先用子进程做一次 2.5s 的 TCP 探活（UI 不冻结）， 失败立刻弹一条「连不上哪台机器 + 去地址管理改」的提示，并在 25s 内不再重试，
-- 避免用户每点一次都白等一次超时。探活通过后才在主线程发正式请求。
local BackendProbe = require("xread.net.backend_probe")
local Timer = require("xread.core.timer")
-- 后端不可达后的冷却窗口（秒）
local BACKEND_DOWN_COOLDOWN = 25
--- 当前配置的后端地址（空串表示还没填）
--- 设置里可能残留 http://host:7777/#/ 这种 Web UI 链接（用户直接粘贴的），
--- 拼 "/reader3/..." 之前不清理，# 之后整段都会被 HTTP 当成 fragment 丢掉。
function api.backendAddress(self)
    local s = tostring(SHARED.services.settings_log.getSetting(self, "address", "") or ""):gsub("%s", "")
    s = s:gsub("#.*$", ""):gsub("/+$", "")
    return s
end
--- 把 http://1.2.3.4:7777/ 缩成 1.2.3.4:7777，提示里更短更好认
local function display_address(addr)
    local s = tostring(addr or ""):gsub("^%s+", ""):gsub("%s+$", "")
    s = s:gsub("#.*$", "")                    -- 0.7.13：#/ 是前端路由，别拿来当地址显示
    s = s:gsub("^%a[%w+.-]*://", ""):gsub("/+$", "")
    return s ~= "" and s or _("未设置")
end
M.display_address = display_address
--- 冷却期内返回上次失败原因，否则 nil
local function backendDownReason(self)
    local down = self._backend_down
    if type(down) ~= "table" then return nil end
    if os.time() - (tonumber(down.at) or 0) >= BACKEND_DOWN_COOLDOWN then
        self._backend_down = nil
        return nil
    end
    return tostring(down.reason or "")
end
--- 地址改动 / 手动重试后解除冷却
function api.clearBackendDown(self)
    self._backend_down = nil
    self._local_net_down = false
end
--- 记录一次后端不可达（后台任务用：静默记录，不弹窗）
function api.markBackendDown(self, reason)
    self._backend_down = { at = os.time(), reason = tostring(reason or "") }
end
--- 顶部「已连接 / 已断开」此前只有三处改：首页心跳（4 分钟才探一次）、正文工具栏
--- （呼出时补一次 health）、测试连接。于是「后端已经恢复，顶部还挂着已断开，
--- 进书才变」——真机反馈就是这条。统一成 pushConnStatus 后，任何一次已知结论
--- （探活通过/失败、地址保存）都会立刻纠正顶部，并且顺手同步首页重建用的 _health_ok，
--- 回首页重建时不会再从旧值画一遍。
--- @param ready boolean|nil true=已连接，false=已断开，nil=连接中（结论未知）
--- @param text string|nil 可选覆盖文案（本机未联网时用「未联网」代替「已断开」）
function api.pushConnStatus(self, ready, text)
    if ready == nil then
        self._health_ok = nil
    else
        self._health_ok = ready and true or false
    end
    Safe.safe(function()
        if ready == nil then
            ActivityStatus.setConnecting()
        elseif text and text ~= "" then
            ActivityStatus.setBase(text, ready)
        else
            ActivityStatus.setBase(ActivityStatus.statusText(ready), ready)
        end
    end)
end
--- 链路类失败（主机/网络不可达）：Kindle 唤醒后 Wi-Fi 未就绪、空闲断网时
--- 常见 EHOSTUNREACH。不能按「后端服务异常」冷却 25s 或弹改地址提示。
local function is_local_network_down(reason)
    return BackendProbe and BackendProbe.is_local_net_error
        and BackendProbe.is_local_net_error(reason) == true
end
local function local_off_text()
    if ActivityStatus and ActivityStatus.statusLocalOff then
        return ActivityStatus.statusLocalOff()
    end
    return _("未联网")
end
--- 用在「用户刚改完地址/端口/账号，页面正在关掉」这种时刻：不等首页心跳那一拍，
--- 也不等进书时正文工具栏那次 health。同刻只认最后一次探活（seq 丢弃过期回调），
--- 连改两次地址时，旧地址的失败结论不会盖住新地址的成功结论。
--- @param reason string 诊断日志用的触发来源（server_page / account_page / login_fail …）
--- @param on_done function|nil 可选回调 (ok, why)：需要就地回执的调用方（地址保存）用
function api.refreshConnStatus(self, reason, on_done, keep_connecting)
    local addr = api.backendAddress(self)
    local seq = (self._conn_seq or 0) + 1
    self._conn_seq = seq
    if addr == "" then
        self._conn_pending = nil
        return
    end
    self._conn_pending = seq
    -- 先亮「连接中」：旧地址时期的「已断开」不能留在顶栏上继续误导。
    api.pushConnStatus(self, nil)
    BackendProbe.check(addr, 2.5, function(ok, why)
        -- 有更新的探活发出：这次结论对现在已经没意义，直接丢弃。
        if self._conn_seq ~= seq then return end
        -- 当前代次已结束，无论地址是否变化都要清 pending；否则 flushConnStatus 会永久跳过重探。
        self._conn_pending = nil
        if api.backendAddress(self) ~= addr then return end
        local local_down = (not ok) and is_local_network_down(why) or false
        self._local_net_down = local_down
        if ok then
            api.clearBackendDown(self)
            api.pushConnStatus(self, true)
        elseif not keep_connecting then
            if local_down then
                api.pushConnStatus(self, false, local_off_text())
            else
                api.pushConnStatus(self, false)
            end
        end
        Safe.safe(function()
            require("xread.core.plog").dlog("conn_status",
                "refresh reason=%s addr=%s ok=%s%s", tostring(reason), addr, tostring(ok),
                local_down and " local=1" or "")
        end)
        if type(on_done) == "function" then Safe.safe(on_done, ok, why) end
    end, Timer.app_scope())
end
--- 场景：探活结论在设置页/地址页还开着时就到了，控件当时被弹层压着；
--- 页面关掉时补推一次，保证回到首页看到的就是最新结论，而不是等下一拍心跳。
--- 顶栏还没确认「已连接」且没有探活在飞：顺手真探一次——这正是用户说的
--- 「关掉地址页就把顶栏刷新掉，别等定时检测」。
function api.flushConnStatus(self, reason)
    if ActivityStatus and ActivityStatus.refresh then
        Safe.safe(ActivityStatus.refresh)
    end
    if self._health_ok ~= true and not self._conn_pending then
        api.refreshConnStatus(self, reason or "page_close")
    end
end
--- 后端类问题的统一弹窗：居中等宽卡片，一句话说明现状，
--- 底部「忽略」在左继续用缓存、「修改」在右直达地址管理；右上角另有 ✕。
--- 文案按 Dialog Kit 三槽位分层：msg 主信息浓墨加粗、note 说明弱化。
--- 兼容老的 title+text 调用：text 按换行拆段，单行整段作主信息。
function api.showBackendIssue(self, opts)
    opts = opts or {}
    local msg, note = opts.msg, opts.note
    if not msg then
        local text = tostring(opts.text or "")
        local first, rest = text:match("^([^\n]*)\n(.*)$")
        msg = first or text
        if not note and rest and rest ~= "" then note = rest end
    end
    -- note 兜底洗白：有调用点直接把底层异常 tostring 塞进 note，
    -- 会把 client.lua:317: HTTP GET 失败: 400 这类源码位置/路径露给用户。
    if note then note = readable_error(note) end
    MessageBox.confirm{
        -- 的卡片都叫服务异常；具体动作失败如「获取书架失败」仍保留各自标题）
        title = opts.title or _("服务异常"),
        msg = msg,
        note = note,
        sticky = true,
        ok_text = opts.ok_text or _("修改"),
        callback = function(ok)
            if ok and not opts.no_settings then SHARED.services.server.showServerManage(self) end
        end,
    }
end
--- 本机网络/链路不可达：不写后端冷却、不提示改地址，明确告诉用户后端可能正常。
local function notifyLocalNetDown(self, reason, silent)
    api.clearBackendDown(self)
    self._local_net_down = true
    api.pushConnStatus(self, false, local_off_text())
    logger.warn("xread local network unreachable:", api.backendAddress(self), tostring(reason))
    if Autotest.enabled() then
        Autotest.log("local_net_down " .. tostring(reason))
    end
    if not silent then
        api.showBackendIssue(self, {
            title = _("本机网络不可达"),
            msg = _("当前无法访问局域网"),
            note = _("Wi-Fi 可能尚未就绪或已断开，稍后会自动重试；后端服务可能正常。"),
            ok_text = _("知道了"),
            no_settings = true,
        })
    end
end
--- 统一的后端不可达提示：说清楚「连的是哪台、为什么」，并给可操作的按钮
local function notifyBackendDown(self, reason, silent)
    api.markBackendDown(self, reason)
    self._local_net_down = false
    api.pushConnStatus(self, false)
    local msg = T(_("连不上 %1"), display_address(api.backendAddress(self)))
    local note = T(_("%1，点「修改」改地址。"), readable_error(reason))
    logger.warn("xread backend unreachable:", api.backendAddress(self), tostring(reason))
    if Autotest.enabled() then
        Autotest.log("backend_down " .. tostring(reason))
    end
    if not silent then
        api.showBackendIssue(self, { title = _("服务异常"), msg = msg, note = note })
    end
end
--- 探活期间的等待提示。
-- 失败由失败卡接替），所以它不算「会自己消失的通知」——它是过程态。 文案按 Dialog Kit 分层：横线上方是主信息（服务器 IP:port），下方横线分隔出
-- 状态行「连接中」——即「正在跟谁连 / 现在什么状态」一眼分清。
local function showConnectingToast(self, addr)
    if Autotest.enabled() then
        Autotest.log("connecting_toast addr=" .. display_address(addr))
    end
    self._connecting_box = MessageBox.show{
        msg = display_address(addr),
        status_line = _("连接中"),
        dismissable = false,
    }
end
--- 收起探活等待卡（探活结束、无论成败都调）
local function hideConnectingToast(self)
    local box = self._connecting_box
    self._connecting_box = nil
    if not box then return end
    Safe.safe(function() box:close() end)
    -- 连接卡是探活过程卡：收起后紧接着业务 UI（同步进度卡 / 失败卡 / 内容页） 就会画上来。Box:close 默认走 120ms 延迟合并的局部刷新，残影还没清掉，
    -- 新卡已经叠上去（真机表现为「正在同步」和「正在连接」两张卡上下叠着）。 这里立即整屏刷新一次，保证过程卡先彻底消失。
    Safe.safe(function() Repaint.commit() end)
end
--- 首页秒开后的「软失败」提示：与 notifyBackendDown 的模态卡片同一套样式，
--- 一句话说现状 + 给出路，本次启动只提示一次（手动关闭后才算看完）。
-- 只对「本地有缓存、之前连通过」的首页生效：无缓存时 withBackend 已经弹过模态引导。
function api.notifyBackendSoftDownOnce(self)
    if self._home_soft_down_notified then return end
    -- 不依赖 openHome 是否走过（从书里返回首页走 showHome），直接看本地缓存：
    -- 有缓存 = 之前连通过，这次连不上才提示；无缓存时 withBackend 会弹窗。
    local cached = self.meta_cache:getShelf(nil)
    if not cached or #cached == 0 then return end
    self._home_soft_down_notified = true
    -- 与「移除书籍」确认框同一张居中卡片：一句话说现状 + 给出路，
    -- 点「修改」直达地址管理，点「忽略」或 ✕ 则继续看缓存书架。
    api.showBackendIssue(self, {
        title = _("服务异常"),
        text = _("当前显示的是缓存书架，请检查后端服务是否正常。"),
    })
    if Autotest.enabled() then Autotest.log("soft_backend_down") end
end
--- 网络入口统一守卫：先探活，再执行 fn。
-- @param fn     function() 探活通过后在主线程执行
-- @param opts   { force=忽略冷却, timeout=探活秒数, connecting=显示「正在连接…」 }
-- 连不上时仍然照旧弹失败卡片（那才是需要用户处理的信息）。 @return boolean 是否已受理（false = 直接失败并已提示）
function api.withBackend(self, fn, opts)
    opts = opts or {}
    local addr = api.backendAddress(self)
    if addr == "" or addr:match("^%s*$") then
        if not opts.quiet then
            api.showBackendIssue(self, {
                title = _("还没有设置后端地址"),
                text = _("现在显示的是本地缓存，点「修改」填写 IP 和端口。"),
            })
        end
        return false
    end
    local cooling = backendDownReason(self)
    if cooling and not opts.force then
        -- 冷却期内直接给结论，不再让用户白等一次超时
        notifyBackendDown(self, cooling)
        return false
    end
    if opts.connecting then showConnectingToast(self, addr) end
    BackendProbe.check(addr, opts.timeout, function(ok, reason)
        -- 探活有结论：先收起「正在连接…」过程卡，后续提示（失败卡 / 业务 UI）才不会被它盖住
        hideConnectingToast(self)
        if not ok then
            -- quiet：调用方自己回显（测试管理页就地写一行），不弹全屏失败卡
            if is_local_network_down(reason) then
                if not opts.quiet then
                    notifyLocalNetDown(self, reason)
                else
                    api.clearBackendDown(self)
                    self._local_net_down = true
                    api.pushConnStatus(self, false, local_off_text())
                end
            else
                if not opts.quiet then notifyBackendDown(self, reason) end
                self._local_net_down = false
                api.pushConnStatus(self, false)
            end
            if type(opts.on_fail) == "function" then
                Safe.safe(opts.on_fail, reason)
            end
            return
        end
        api.clearBackendDown(self)
        api.pushConnStatus(self, true)
        local ok_fn, err_id, err_text = Safe.safe(fn)
        if not ok_fn then
            logger.warn("xread guarded task failed:", tostring(err_id), tostring(err_text))
            local body, hint = readable_error_parts(tostring(err_text or err_id))
            SHARED.services.feedback.showInfo(self, { title = _("失败"), msg = body, note = hint })
            if type(opts.on_fail) == "function" then
                -- on_fail 仍传 E 号：调用方（如 open_book）用它区分「探活失败」与「任务内抛错」
                Safe.safe(opts.on_fail, err_id)
            end
        end
    end, Timer.app_scope())
    return true
end
--- 后台任务用：后端已知不可达就直接跳过（不弹窗、不卡 UI）
function api._backendUsable(self)
    return backendDownReason(self) == nil
end
function api.runQuiet(self, fn)
    Trapper:wrap(function()
        local ok, err, err_text = Safe.safe(fn)
        Trapper:clear()   -- 清掉任务中可能弹出的进度框，避免残留遮挡
        if not ok then
            -- 任务中途抛错时调用方来不及走到自己的 finish_progress，
            -- 无按钮的进度卡会一直压在屏幕上；这里统一兜一次。
            Safe.safe(function() ProgressToast.close() end)
            logger.warn("xread quiet task error:", tostring(err), tostring(err_text))
            -- 给用户看的是原文，E 号只进日志（否则弹窗只剩「EN0007」）
            local msg = tostring(err_text or err)
            if msg:find("后端返回", 1, true) then
                msg = msg:match("(后端返回[^|]+)") or msg
            end
            local body, hint = readable_error_parts(msg)
            SHARED.services.feedback.showInfo(self, { title = _("失败"), msg = body, note = hint })
        end
    end)
end
-- 启动时只有地址和账号都相符才恢复：换后端地址或换账号，都不会拿旧 token 去打新服务器。 这样第二次启动省掉一次 net_login（实测 0.86~2.66s，后端波动时更久）。
local AUTH_STATE_KEY = "auth_state"
function api._persistAuthState(self)
    local c = self.client
    if not c or not c.accessToken then return end
    local rec = {
        token = c.accessToken,
        secureKey = c.secureKey,
        userNS = c.userNS,
        address = tostring(c.address or ""),
        username = tostring(c.username or SHARED.services.settings_log.getSetting(self, "username", "") or ""),
    }
    SHARED.services.settings_log.saveSetting(self, AUTH_STATE_KEY, rec)
end
function api._restoreAuthState(self)
    local rec = SHARED.services.settings_log.getSetting(self, AUTH_STATE_KEY)
    if type(rec) ~= "table" or not rec.token or rec.token == "" then return false end
    local address = tostring(SHARED.services.settings_log.getSetting(self, "address", "") or "")
    local user = tostring(SHARED.services.settings_log.getSetting(self, "username", "") or "")
    -- 归属校验：地址或账号任一不符，旧 token 一律作废，避免带着它打新服务器
    if tostring(rec.address or "") ~= address or tostring(rec.username or "") ~= user then
        return false
    end
    local c = self.client
    if not c then return false end
    c.accessToken = rec.token
    c.secureKey = rec.secureKey
    c.userNS = rec.userNS
    -- 恢复账号密码：token 万一失效，_reauthorize 要用它们静默重登
    c.username = user
    c.password = tostring(SHARED.services.settings_log.getSetting(self, "password", "") or "")
    self._token_addr = address
    self._token_user = user
    return true
end
function api._clearAuthState(self)
    -- 用官方 delSetting 显式删除（saveSetting(key, nil) 虽等价于删除，但语义不清）
    self.settings:delSetting(AUTH_STATE_KEY)
    self.settings:flush()
end
-- ---------- 登录 ----------
function api.ensureLogin(self)
    local user = SHARED.services.settings_log.getSetting(self, "username", "")
    local pass = SHARED.services.settings_log.getSetting(self, "password", "")
    local address = tostring(SHARED.services.settings_log.getSetting(self, "address", "") or "")
    -- token 必须属于「当前地址 + 当前账号」。原来只判 token 非空： 换后端地址后仍带着旧服务器的 token → 全部接口 401 → 插件看起来"书架为空/目录为空"，
    local token_valid = self.client.accessToken ~= nil
        and self._token_addr == address
        and self._token_user == tostring(user)
    self.client.username = tostring(user)
    self.client.password = tostring(pass)
    if token_valid then return true end
    if self.client.accessToken ~= nil then
        self.client.accessToken = nil
        self.client.secureKey = nil
        self.client.userNS = nil
        Safe.safe(function() api._clearAuthState(self) end)
    end
    if user == "" or pass == "" then
        SHARED.services.feedback.showInfo(self, _("请先在菜单中填写后端地址与账号密码"))
        return false
    end
    self.client.address = address
    local ok, err_id, err_text = Safe.safe(function() self.client:login(user, pass) end)
    if not ok then
        local body, hint = readable_error_parts(tostring(err_text or err_id))
        SHARED.services.feedback.showInfo(self, { title = _("登录失败"), msg = body, note = hint })
        return false
    end
    self._token_addr = address
    self._token_user = tostring(user)
    return true
end
function api._syncCredentials(self, old_username, old_password, old_address, defer_login)
    local username = tostring(SHARED.services.settings_log.getSetting(self, "username", "") or "")
    local password = tostring(SHARED.services.settings_log.getSetting(self, "password", "") or "")
    local address = tostring(SHARED.services.settings_log.getSetting(self, "address", "") or "")
    local changed = username ~= tostring(old_username or "")
        or password ~= tostring(old_password or "")
        or address ~= tostring(old_address or "")
    if not changed then return end
    local seq = (tonumber(self._auth_seq) or 0) + 1
    self._auth_seq = seq
    self._conn_seq = (tonumber(self._conn_seq) or 0) + 1
    self._conn_pending = nil
    self._auth_switching = true
    self.client.address = address
    self.client.username = username
    self.client.password = password
    self.client.accessToken = nil
    self.client.secureKey = nil
    self.client.userNS = nil
    self._token_addr = nil
    self._token_user = nil
    Safe.safe(function() api._clearAuthState(self) end)
    if username ~= tostring(old_username or "") or address ~= tostring(old_address or "") then
        Safe.safe(function() self.meta_cache:clearShelf() end)
    end
    local function still_current()
        if self._auth_seq ~= seq then return false end
        if tostring(self.client.address or "") ~= address then return false end
        if tostring(SHARED.services.settings_log.getSetting(self, "address", "") or "") ~= address then return false end
        if tostring(SHARED.services.settings_log.getSetting(self, "username", "") or "") ~= username then return false end
        if tostring(SHARED.services.settings_log.getSetting(self, "password", "") or "") ~= password then return false end
        return true
    end
    local function clearSwitching()
        if self._auth_seq == seq then self._auth_switching = nil end
    end
    local function doLogin()
        if not still_current() then return end
        local login_async = SHARED and SHARED.hooks:get("loginAsync")
        local function on_login(ok, data_or_err)
            if not still_current() then return end
            if not ok then
                local body, hint = readable_error_parts(tostring(data_or_err or ""))
                body = strip_error_prefix(body)
                SHARED.services.feedback.showInfo(self, {
                    msg = _("账号已保存，登录失败，请检查用户名或密码"),
                    note = (body ~= "" and body) or hint or nil,
                })
                clearSwitching()
                api.refreshConnStatus(self, "login_fail")
                return
            end
            local data = type(data_or_err) == "table" and data_or_err or {}
            self.client.accessToken = data.token
            self.client.secureKey = data.secureKey
            self.client.userNS = data.userNS
            self._token_addr = address
            self._token_user = username
            Safe.safe(function() api._persistAuthState(self) end)
            self._conn_seq = (tonumber(self._conn_seq) or 0) + 1
            self._conn_pending = nil
            api.pushConnStatus(self, true)
            Timer.fire("net", 0.35, function()
                if not still_current() then return end
                local fetch = SHARED and SHARED.hooks:get("fetchShelfAsync")
                if type(fetch) ~= "function" then clearSwitching() return end
                fetch(self, function(ok_shelf, books)
                    if not still_current() then return end
                    if ok_shelf and type(books) == "table" and #books > 0 then
                        self.meta_cache:putShelf(books)
                        SHARED.services.home.refreshHomeIfOpen(self)
                    end
                    clearSwitching()
                end)
            end, Timer.app_scope())
        end
        if type(login_async) ~= "function" then
            Timer.next_tick(function() on_login(false, "无法启动登录进程") end, Timer.app_scope())
            return
        end
        local LC = SHARED.services and SHARED.services.lifecycle; local hscope = LC and LC.current and LC.current("home")
        if hscope and type(LC.add_cleanup) == "function" then LC.add_cleanup(hscope, clearSwitching) end
        login_async(self, address, username, password, on_login)
    end
    if defer_login then
        Timer.fire("net", 0.3, function() Safe.safe(doLogin) end, Timer.app_scope())
    else
        doLogin()
    end
end
function api.testConnection(self, opts)
    opts = opts or {}
    local on_result = opts.on_result
    local quiet = opts.quiet == true
    local addr = display_address(api.backendAddress(self))
    local t0 = now_ms()
    local function report(ok, short, full, note)
        if type(on_result) == "function" then
            Safe.safe(on_result, ok, short, full, note)
        end
        if quiet then return end
        if note then
            SHARED.services.feedback.showInfo(self, { msg = full, note = note })
        else
            SHARED.services.feedback.showInfo(self, full)
        end
    end
    local started = api.withBackend(self, function()
        local ok, res, res_text = Safe.safe(function() return self.client:health({ timeout = 3 }) end)
        local ms = math.floor(now_ms() - t0 + 0.5)
        local good = ok and type(res) == "table" and res.isSuccess ~= false
        if good then
            logger.info("xread health ok", ms, "ms")
            Plog.dlog("test_conn", "OK addr=%s ms=%s", tostring(addr), tostring(ms))
            self._health_ok = true
            api.clearBackendDown(self)
            Safe.safe(function() ActivityStatus.setBase(ActivityStatus.statusText(true), true) end)
            report(true,
                T(_("已连接 · %1 ms"), tostring(ms)),
                T(_("已连接：%1（%2 ms）"), addr, tostring(ms)))
            if Autotest.enabled() then Autotest.log("health_ok") end
            return
        end
        local reason
        if not ok then
            reason = tostring(res_text or res)
        elseif type(res) == "table" then
            reason = tostring(res.errorMsg or "")
        else
            reason = ""
        end
        if reason == "" then reason = _("后端无响应") end
        reason = readable_error(reason)
        logger.warn("xread health failed:", reason)
        Plog.dlogw("test_conn", "FAIL addr=%s reason=%s", tostring(addr), tostring(reason))
        api.markBackendDown(self, reason)
        api.pushConnStatus(self, false)
        report(false,
            T(_("连接失败：%1"), reason),
            T(_("连接失败：%1"), addr), reason)
    end, { force = true, timeout = 2.5, connecting = not quiet, quiet = quiet,
           on_fail = function(reason)
               local why = readable_error(tostring(reason))
               report(false,
                   T(_("连接失败：%1"), why),
                   T(_("连接失败：%1"), addr), why)
           end })
    if started == false then
        report(false, T(_("连接失败：%1"), _("未设置后端地址")),
            _("还没有设置后端地址"))
    end
end
end
return M
