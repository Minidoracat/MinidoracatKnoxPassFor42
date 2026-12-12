-- Knox Pass 讀頭管理視窗（MinidoracatUIFor42 API rev 18：Window／Button／Checkbox／Tabs／VirtualList／
-- Dropdown／Autocomplete／ScrollPanel／TextWrap／opaque／warning；Dialog、Toast 選用）。
-- 單層四分頁（附近／已登記／開關設定／權限），共同管理者名單併入權限分頁；視窗固定高度不隨分頁跳動。
-- 只有能管理這扇門的人（擁有者、共同管理者、管理員）拿得到 state；伺服器回 NotOwner 時視窗關掉。
-- 畫面只顯示伺服器 state（門的開關狀態例外：照這台客戶端看到的門寫，Win:readDoor）；所有變更送指令後等新的 state，
-- 不做樂觀更新。視窗開著時地上畫出這扇門的感應範圍。
-- 框架不足時整檔在這裡結束：KP.Window 不存在，右鍵「管理讀頭」改成停用並提示（Client.lua）。
require "MinidoracatKnoxPass/Client"
require "MinidoracatKnoxPass/Watch"
local KP = MinidoracatKnoxPass
local C = KP.Client
local G = KP.Gates

-- widget 檔不由 V1 載入，也不保證排在本檔之前（MinidoracatKnoxPass < MinidoracatUI），自己 pcall require
if not (MinidoracatUI and MinidoracatUI.v1) then pcall(require, "MinidoracatUI/V1") end
pcall(require, "MinidoracatUI/TextWrap")
pcall(require, "MinidoracatUI/VirtualList")
pcall(require, "MinidoracatUI/Widgets/Controls")
pcall(require, "MinidoracatUI/Widgets/Window")
pcall(require, "MinidoracatUI/Widgets/Dropdown")
pcall(require, "MinidoracatUI/Widgets/Autocomplete")
pcall(require, "MinidoracatUI/Widgets/ScrollPanel")
pcall(require, "MinidoracatUI/Widgets/Toast")
local UI = MinidoracatUI and MinidoracatUI.v1
local CAPS = UI and UI.CAPABILITIES
if not (UI and UI.API_MAJOR == 1 and type(UI.API_REVISION) == "number" and UI.API_REVISION >= 18
    and CAPS and CAPS.window and CAPS.controls and CAPS.virtualList
    and CAPS.dropdown and CAPS.autocomplete and CAPS.scrollPanel and CAPS.textWrap) then
    if UI then KP.log("manage window needs MinidoracatUIFor42 API rev 18, found rev " .. tostring(UI.API_REVISION)) end
    return
end

local theme = UI.Theme.create({ colors = { surface = { r = 0.04, g = 0.045, b = 0.05, a = 0.95 } } })
local COL = theme.colors
local FS = UIFont.Small
local PAD, GAP, SGAP = 10, 8, 4
local SECTION_GAP, SUB_GAP = 12, 8
local CLOSE_RANGE = 6
local AMBER = { 0.91, 0.64, 0.24 }                -- 地上範圍圈＝Knox Pass 琥珀色 #e8a33d
local LAYOUT = "MinidoracatKnoxPassWindow2"       -- 改名讓帶舊 layout 的存檔改用靠右預設位置
local RETRY_MS = 2000                             -- 讀取失敗後，站進大門 3 格內每隔多久重讀一次
local DOOR_MS = 250                               -- 多久看一次門現在開著沒
local QUERY_TIMEOUT_MS = 3000                     -- 候選查詢送出後這麼久沒回覆就當作掉了，可以再送
local TOGGLE_W = 44                               -- 勾選框的開關圖樣（36）＋間距（8）（Controls.lua:683-684）
local SCROLL_GUTTER = 12                          -- ScrollPanel 右側捲軸保留槽（ScrollPanel.lua:39）
local TIP_W = 300                                 -- 提示框折行寬（同原版 ISToolTip 自動換行寬度）
local SEP = " \194\183 "                          -- U+00B7 中點（UTF-8 十進位跳脫，符合 Kahlua 純 ASCII 規則）

-- 分享對象（伺服器 rec.share，沒分享是 "none"）的選項文字；順序就是下拉選單的順序
local SHARES = {
    { id = "none", key = "IGUI_KnoxPass_ShareNone" },
    { id = "faction", key = "IGUI_KnoxPass_ShareFaction" },
    { id = "safehouse", key = "IGUI_KnoxPass_ShareSafehouse" },
    { id = "both", key = "IGUI_KnoxPass_ShareBoth" },
}

local function text(el, s, x, y, token)
    local c = COL[token]
    el:drawText(s, x, y, c.r, c.g, c.b, c.a, FS)
end

local function textRight(el, s, x, y, token)
    local c = COL[token]
    el:drawTextRight(s, x, y, c.r, c.g, c.b, c.a, FS)
end

local function fit(s, w)
    return UI.Text.fit(s, w, FS)
end

local function wrap(s, w)
    return UI.Text.wrap(s, w, FS)
end

-- 提示框的文字：先照提示框字型折好並用 \n 接起來，避免原版 ISToolTip 斷開中日文禁則標點（ISButton.lua:326-327）
local function tipText(s, w)
    return table.concat(UI.Text.wrap(s, w, ISToolTip.GetFont()), "\n")
end

local function drawLines(el, lines, x, y, lineH, token)
    for i = 1, #lines do text(el, lines[i], x, y + (i - 1) * lineH, token) end
end

local function drawList(el, draws, cw)
    for i = 1, #draws do
        local d = draws[i]
        if d.right then
            textRight(el, d.text, cw, d.y, d.token)
        else
            text(el, d.text, d.x, d.y, d.token)
        end
    end
end

local function pushLines(draws, lines, x, y, lineH, token)
    for i = 1, #lines do
        draws[#draws + 1] = { text = lines[i], x = x, y = y + (i - 1) * lineH, token = token }
    end
    return y + #lines * lineH
end

-- 原版車名鍵（ISVehicleMechanics.lua:1155）；找不到鍵 getText 回鍵本身，退回短名。
-- 沒有車型＝感應盒拆下來了（Server.lua onTagUninstalled）
local function vehicleName(script)
    if script == nil then return getText("IGUI_KnoxPass_TagNotInstalled") end
    local short = tostring(script or "?"):gsub("^.-%.", "")
    local key = "IGUI_VehicleName" .. short
    local t = getText(key)
    if t == key then return short end
    return t
end

local function chargeText(charge)
    if charge == nil then return getText("IGUI_KnoxPass_ChargeAway") end
    return getText("IGUI_KnoxPass_Charge", tostring(charge))
end

local function agoText(hours)
    if type(hours) ~= "number" then return getText("IGUI_KnoxPass_LastNever") end
    if hours < 1 then return getText("IGUI_KnoxPass_AgoMinutes", tostring(math.max(1, math.floor(hours * 60)))) end
    if hours < 24 then return getText("IGUI_KnoxPass_AgoHours", tostring(math.floor(hours))) end
    return getText("IGUI_KnoxPass_AgoDays", tostring(math.floor(hours / 24)))
end

-- 專案禁用 table.sort（verify_mod.py）；清單最多約一百列，用插入排序（穩定：同值照伺服器給的順序）
local function sortRows(rows, before)
    for i = 2, #rows do
        local r, j = rows[i], i - 1
        while j >= 1 and before(r, rows[j]) do
            rows[j + 1] = rows[j]
            j = j - 1
        end
        rows[j + 1] = r
    end
    return rows
end

-- 已登記：最近觸發的在前，從未觸發（lastHours＝nil）在最後；附近：由近到遠。車與手錶模組同一份清單
local function tagBefore(a, b) return (a.lastHours or 1e9) < (b.lastHours or 1e9) end
local function nearBefore(a, b) return a.dist < b.dist end

-- 勾選鍵：手錶模組用 "m"＋序號；附近車用感應盒物品 ID（row.tag，舊伺服器無此欄時退回車輛 ID）；已登記車用 row.id。
-- 記 ID 不記列號：清單重排或更新後勾的還是同一顆感應盒；換盒時鍵跟著變，不會誤登記新盒
local function rowId(row) return row.pick or row.tag or row.id or row.vid end

-- ── 清單列：整列點選（selected 底＋左側 3px accent 條＋右側勾號；不畫方形勾選框）──
local Cell = ISPanel:derive("KnoxPassCell")
function Cell:render()
    if not self.title then return end
    local list, F = self.list, UI.Focus
    if self.picked then
        theme:fill(self, 0, 0, self.width, self.height, "selected", "rect")
        theme:fill(self, 0, 0, 3, self.height, "accent", "rect")
    elseif (list:isMouseOver() and list:indexAt(list:getMouseX(), list:getMouseY()) == self.index)
        or (list:isSelected(self.index) and F and F.isKeyboardFocused and F.isKeyboardFocused(list)) then
        theme:fill(self, 0, 0, self.width, self.height, "hover", "rect")
    end
    local mid = math.floor(self.height / 2)
    UI.Icons.draw(self, self.icon, 10, mid - 8, 16, COL.text)
    text(self, self.title, 34, mid - self.fh - 1, "text")
    text(self, self.sub, 34, mid + 1, "textMuted")
    if self.picked then
        UI.Icons.draw(self, "check", self.width - 26, mid - 8, 16, COL.accent)
    end
end

local function far(p, x, y)
    return math.abs(p:getX() - x) > CLOSE_RANGE or math.abs(p:getY() - y) > CLOSE_RANGE
end

-- ── 透明滑鼠提示區（耐久列與超長狀態列用；借原版 ISButton.updateTooltip）──
local Tip = ISPanel:derive("KnoxPassTip")
function Tip:prerender() end
function Tip:update()
    ISPanel.update(self)
    ISButton.updateTooltip(self)
end

-- ── 捲動區文字畫布（不攔滑鼠／滾輪，放第一個子元件讓後續控制項與 Autocomplete 下拉蓋在上面）──
local SettingsContent = ISPanel:derive("KnoxPassSettingsContent")
function SettingsContent:prerender()
    local w = self.kp
    if w and w.settingsDraws then drawList(self, w.settingsDraws, self.width) end
end
function SettingsContent:onMouseWheel() return false end

local PermsContent = ISPanel:derive("KnoxPassPermsContent")
function PermsContent:prerender()
    local w = self.kp
    if not w then return end
    if w.ac then
        local now = w.ac:getText()
        if w.coPicked and now ~= w.coPicked then w.coPicked = nil end   -- 選了候選又改字就不算選過
        if now ~= w.coTyped then                                        -- 改了字：收掉「要從候選選」的紅框
            w.coTyped = now
            w.ac.field:setInvalid(false, nil)
        end
        w.btnAdd:setEnabled(w.canEdit and w.coTyped ~= "" and w.coCount < w.coMax)
    end
    if w.permsDraws then drawList(self, w.permsDraws, self.width) end
end
function PermsContent:onMouseWheel() return false end

-- ── 主內容區：prerender 檢查距離、跟上門的開關、失敗自動重讀、畫清單框與分隔線；render 畫狀態列與清單提示 ──
local Body = ISPanel:derive("KnoxPassBody")
function Body:prerender()
    local w = self.kp
    local p = w.player
    -- 只做數值比較，不配置。滑動門另量讀頭那一端（w.rx、w.ry）：離兩邊都遠才關
    if not p or p:isDead() or math.floor(p:getZ()) ~= w.gz
        or (far(p, w.gx, w.gy) and (not w.rx or far(p, w.rx + 0.5, w.ry + 0.5))) then
        w.win:close()
        return
    end
    local now = getTimestampMs()
    if now >= w.doorAt then
        w.doorAt = now + DOOR_MS
        w:readDoor()
        w:refreshRemoveTool()
    end
    if w.failed and now >= w.retryAt and (KP.near(p, w.ax, w.ay, w.gz, KP.MANAGE_RANGE)
        or (w.rx and KP.near(p, w.rx, w.ry, w.gz, KP.MANAGE_RANGE))) then
        w.retryAt = now + RETRY_MS
        C.send(p, "query", { key = w.key })
    end
    if w.state then
        if w.page == "near" or w.page == "tags" then
            theme:fill(self, PAD, w.listY, w.innerW, w.listH, "well")
            theme:border(self, PAD, w.listY, w.innerW, w.listH, "border")
        elseif w.page == "perms" and w.canRemove then
            theme:fill(self, PAD, w.removeSepY, w.innerW, 1, "border", "rect")
        end
    end
end
function Body:render() self.kp:draw(self) end

local Win = {}
Win.__index = Win
KP.Window = Win

-- 通知避開區（Toast.lua:244-246）：零配置，視窗隱藏時回 nil
local function toastAvoid()
    local w = Win.instance
    if not (w and w.win and w.win:getIsVisible()) then return nil end
    return w.win:getX(), w.win:getY(), w.win:getWidth(), w.win:getHeight()
end
if UI.Toast and UI.Toast.setAvoid then
    UI.Toast.setAvoid("MinidoracatKnoxPassWindow", toastAvoid)
end

-- 地上的感應範圍圈（ISSpawnHordeUI.lua:403-408；setScaleCircleTexture 讓 size＝半徑格數）
local function showRange(w, s)
    if w.marker then
        w.marker:setSize(s.range)
        return
    end
    local sq = getCell():getGridSquare(math.floor(s.cx or w.gx), math.floor(s.cy or w.gy), w.gz)
    if not sq then return end
    w.marker = getWorldMarkers():addGridSquareMarker(sq, AMBER[1], AMBER[2], AMBER[3], true, s.range)
    if w.marker then w.marker:setScaleCircleTexture(true) end
end

local function hideRange(w)
    if w.marker then w.marker:remove() end
    w.marker = nil
end

-- 「不會被破壞」只有管理員能改（伺服器 H.settings 的 adminOf；SP 只有一位玩家，一律算）。
-- 一般玩家的視窗不建這個開關；身分變了（升降權）下次打開時重建（ensure）
local function canShield(player) return not isClient() or KP.hasAdminRole(player) end

-- 安全屋那一列：框架 Checkbox 畫開關與屋名，這裡在右邊補「屋主 · 人數」或「已失效」
local function houseRowRender(box)
    if not box.info then return end
    local c = box._enabled and COL[box.infoToken] or COL.textDisabled or COL.textFaint
    box:drawTextRight(box.info, box.width - 6, box.infoY, c.r, c.g, c.b, c.a, FS)
end

-- 家族 Safehouse 的安全屋：原生 owner 是 @MSH:<編號>，屋主帳號問它的公開 API（沒裝就不寫屋主）
local function houseOwner(h)
    if h.owner then return h.owner end
    local api = MinidoracatSafehouse and MinidoracatSafehouse.v1
    if not (api and api.CAPABILITIES and api.CAPABILITIES.ownerName and api.ownerName) then return nil end
    local ok, name = pcall(api.ownerName, h.key)
    return ok and type(name) == "string" and name ~= "" and name or nil
end

-- 設定下拉選項：第一個「伺服器預設（值）」，最小與最大各包 OptionMin／OptionMax
local function settingOptions(lo, hi, default, unit)
    local opts = { { id = "default", label = getText("IGUI_KnoxPass_ServerDefault", getText(unit, tostring(default))) } }
    for v = lo, hi do
        local lbl = getText(unit, tostring(v))
        if lo < hi then
            if v == lo then lbl = getText("IGUI_KnoxPass_OptionMin", lbl)
            elseif v == hi then lbl = getText("IGUI_KnoxPass_OptionMax", lbl) end
        end
        opts[#opts + 1] = { id = v, label = lbl }
    end
    return opts
end

-- 設定列與分享列排版：同列放得下就「標籤在左、下拉靠右對齊」；放不下時標籤放上方、下拉放下一行（DESIGN.md）
local function placeDropdownRow(draws, label, dd, y, cw, fh, ch, lineH)
    local lw = getTextManager():MeasureStringX(FS, label)
    if dd.width > cw then dd:setWidth(cw) end
    if lw + GAP + dd.width <= cw then
        draws[#draws + 1] = { text = label, x = 0, y = y + math.floor((ch - fh) / 2), token = "text" }
        dd:setX(cw - dd.width)
        dd:setY(y)
        return y + ch
    end
    draws[#draws + 1] = { text = label, x = 0, y = y, token = "text" }
    dd:setX(math.max(0, cw - dd.width))
    dd:setY(y + lineH + 2)
    return y + lineH + 2 + ch
end

-- Checkbox 標籤保護：超寬時截字並掛上全文提示（保留原本更詳細的 tooltip 時不蓋掉）
local function setCheckboxLabel(box, raw, maxW, extraTip)
    local shown = fit(raw, maxW)
    box:setLabel(shown)
    if extraTip then
        box:setTooltip(shown ~= raw and tipText(raw .. "\n" .. extraTip, TIP_W) or tipText(extraTip, TIP_W))
    else
        box:setTooltip(shown ~= raw and tipText(raw, TIP_W) or nil)
    end
end

-- ── 建構輔助（拆出讓每個函式遠低於 190 local 上限）──────────────────────

local function measureMetrics(admin, mp, fh, ch, tabH)
    local tm = getTextManager()
    local core = getCore()
    local sw, sh = core:getScreenWidth(), core:getScreenHeight()
    local lineH = fh + 4
    -- 四分頁自然寬（Controls.lua:815-845：每頁 labelW + 24，間隔 2，兩端 2）
    local tabsW = 10
        + tm:MeasureStringX(FS, getText("IGUI_KnoxPass_TabNearby", "99")) + 24
        + tm:MeasureStringX(FS, getText("IGUI_KnoxPass_TabRegistered", "64", "64")) + 24
        + tm:MeasureStringX(FS, getText("IGUI_KnoxPass_TabSettings")) + 24
        + tm:MeasureStringX(FS, getText("IGUI_KnoxPass_TabPerms")) + 24
    local doorW = math.max(
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_GateOpen")),
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_GateClose"))
    ) + 20
    local refreshW = tm:MeasureStringX(FS, getText("IGUI_KnoxPass_Refresh")) + 20 + 16 + 6
    local allW = math.max(
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_SelectAll")),
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_SelectNone"))
    ) + 20
    local actW = math.max(
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_RegisterN", "99")),
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_UnregisterN", "64")),
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_Register")),
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_Unregister"))
    ) + 20
    local selW = math.max(
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_SelectedCanAdd", "99", "64")),
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_SelectedCount", "64"))
    )
    local toggleKeys = {
        "IGUI_KnoxPass_Lock", "IGUI_KnoxPass_LockUnsupported", "IGUI_KnoxPass_LockSafehouseOnly",
        "IGUI_KnoxPass_Indoor", "IGUI_KnoxPass_Walk", "IGUI_KnoxPass_WalkOff",
    }
    if admin then
        toggleKeys[#toggleKeys + 1] = "IGUI_KnoxPass_Indestructible"
        toggleKeys[#toggleKeys + 1] = "IGUI_KnoxPass_IndestructibleAll"
    end
    local toggleW = 0
    for _, k in ipairs(toggleKeys) do
        toggleW = math.max(toggleW, tm:MeasureStringX(FS, getText(k)))
    end
    if mp then
        toggleW = math.max(toggleW,
            tm:MeasureStringX(FS, getText("IGUI_KnoxPass_ManagersFactionNone")),
            tm:MeasureStringX(FS, getText("IGUI_KnoxPass_ManagersFactionOn", "")))
    end
    local maxOptW = math.max(
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_ServerDefault", getText("IGUI_KnoxPass_Cells", "30"))),
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_ServerDefault", getText("IGUI_KnoxPass_Seconds", "30"))),
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_OptionMax", getText("IGUI_KnoxPass_Cells", "30"))),
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_OptionMax", getText("IGUI_KnoxPass_Seconds", "30"))),
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_TriggerNear")),
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_TriggerFlash")),
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_SpeedNormal")),
        tm:MeasureStringX(FS, getText("IGUI_KnoxPass_SpeedFast"))
    )
    if mp then
        for _, o in ipairs(SHARES) do
            maxOptW = math.max(maxOptW, tm:MeasureStringX(FS, getText(o.key)))
        end
    end
    local maxLblW = 0
    for _, k in ipairs({ "IGUI_KnoxPass_Range", "IGUI_KnoxPass_Delay", "IGUI_KnoxPass_Trigger",
        "IGUI_KnoxPass_Speed", "IGUI_KnoxPass_Share" }) do
        maxLblW = math.max(maxLblW, tm:MeasureStringX(FS, getText(k)))
    end
    local statusW = tm:MeasureStringX(FS,
        getText("IGUI_KnoxPass_StatusPower", getText("IGUI_KnoxPass_PowerBattery", "100", "200"))
        .. SEP .. getText("IGUI_KnoxPass_StatusDurability", getText("IGUI_KnoxPass_DurabilityValue", "2500", "2500"))
        .. SEP .. getText("IGUI_KnoxPass_RoleOwner"))
    local w = math.max(520, PAD * 2 + tabsW, PAD * 2 + allW + GAP + selW + GAP + actW,
        PAD * 2 + TOGGLE_W + toggleW + SCROLL_GUTTER, PAD * 2 + maxLblW + GAP + maxOptW + 33 + SCROLL_GUTTER,
        PAD * 2 + statusW)
    w = math.min(w, math.max(320, sw - 32))

    local innerW = w - PAD * 2
    local cw = math.max(120, innerW - SCROLL_GUTTER)
    local titleH = math.max(24, fh + 10)
    local headerH = PAD + ch + SGAP + lineH + GAP + tabH + GAP
    local footerH = GAP + ch + PAD
    local removeW = tm:MeasureStringX(FS, getText("IGUI_KnoxPass_RemoveReader")) + 20
    local removeHintLines = wrap(getText("IGUI_KnoxPass_RemoveReaderHint"), math.max(80, innerW - removeW - GAP))
    local removeBarH = GAP + 1 + GAP + math.max(ch, #removeHintLines * lineH)

    -- 權限頁理想內容高（多人估 1 間安全屋＋2 列個別帳號）與清單頁理想高取較大，再夾在螢幕高 85%
    local lockH = ch + SGAP + #wrap(getText("IGUI_KnoxPass_LockHint"), cw) * lineH
    local permsScrollIdeal = lockH + PAD
    if mp then
        local shareH = SECTION_GAP + lineH + SGAP + ch + SGAP + #wrap(getText("IGUI_KnoxPass_ShareHint"), cw) * lineH
        local mgrH = SECTION_GAP + lineH + SGAP + #wrap(getText("IGUI_KnoxPass_ManagersNote"), cw) * lineH + SUB_GAP
            + ch + SUB_GAP + lineH + SGAP + ch + SUB_GAP + lineH + SGAP + ch + GAP + 2 * (ch + 2)
        permsScrollIdeal = lockH + shareH + mgrH + PAD
    end
    local nearHintLines = wrap(getText("IGUI_KnoxPass_NearHint"), math.max(80, innerW - refreshW - GAP))
    local nearTopH = math.max(ch, #nearHintLines * lineH)
    local rowH = fh * 2 + 12
    local listIdeal = nearTopH + GAP + (rowH + 2) * 5 + 4 + GAP + ch
    local idealPageH = math.max(listIdeal, permsScrollIdeal + removeBarH)
    local totalH = math.min(math.floor(sh * 0.85), titleH + headerH + idealPageH + footerH)
    local bodyH = math.max(headerH + footerH + ch * 3, totalH - titleH)
    local pageH = bodyH - headerH - footerH
    return {
        w = w, innerW = innerW, sw = sw, sh = sh, lineH = lineH,
        titleH = titleH, headerH = headerH, footerH = footerH, bodyH = bodyH, totalH = titleH + bodyH,
        pageY = headerH, pageH = pageH,
        doorW = doorW, refreshW = refreshW, allW = allW, actW = actW,
        removeW = removeW, removeHintLines = removeHintLines, removeBarH = removeBarH,
        nearHintLines = nearHintLines, nearTopH = nearTopH, rowH = rowH,
    }
end

local function buildHeader(self, body, m, fh, ch, tabH)
    self.headY1 = PAD
    self.headY2 = PAD + ch + SGAP
    self.btnDoor = UI.Button.new({
        x = m.w - PAD - m.doorW, y = self.headY1, width = m.doorW, height = ch,
        title = getText("IGUI_KnoxPass_GateOpen"), theme = theme, font = FS,
        target = self, onClick = Win.onDoorToggle,
    })
    self.btnDoor:setVisible(false)
    body:addChild(self.btnDoor)

    -- 狀態列第 2 行截字時的全文提示；非管理員另在耐久那段掛管理員開關說明
    local hTip = Tip:new(PAD, self.headY2, m.innerW, m.lineH)
    hTip:initialise()
    hTip.background = false
    hTip:setVisible(false)
    body:addChild(hTip)
    self.headerTip = hTip
    if not self.admin then
        local dTip = Tip:new(PAD, self.headY2, m.innerW, m.lineH)
        dTip:initialise()
        dTip.background = false
        dTip.tooltip = tipText(getText("IGUI_KnoxPass_DurabilityTip"), TIP_W)
        dTip:setVisible(false)
        body:addChild(dTip)
        self.durabilityTip = dTip
    end

    self.tabs = UI.Tabs.new({
        x = PAD, y = self.headY2 + m.lineH + GAP, width = m.innerW, height = tabH,
        font = FS, theme = theme, target = self, onSelect = Win.onTab,
        items = {
            { id = "near", label = getText("IGUI_KnoxPass_TabNearby", "0") },
            { id = "tags", label = getText("IGUI_KnoxPass_TabRegistered", "0", "64") },
            { id = "settings", label = getText("IGUI_KnoxPass_TabSettings") },
            { id = "perms", label = getText("IGUI_KnoxPass_TabPerms") },
        },
        selected = "tags",
    })
    self.tabs:setVisible(false)
    body:addChild(self.tabs)
end

local function buildListPage(self, body, m, fh, ch)
    self.nearHintLines = m.nearHintLines
    self.nearTopH = m.nearTopH
    self.btnRefresh = UI.Button.new({
        x = m.w - PAD - m.refreshW, y = m.pageY + math.floor((m.nearTopH - ch) / 2),
        width = m.refreshW, height = ch, title = getText("IGUI_KnoxPass_Refresh"), icon = "reload",
        theme = theme, font = FS, target = self, onClick = Win.onRefresh,
    })
    self.btnRefresh:setVisible(false)
    body:addChild(self.btnRefresh)

    self.listFootY = m.pageY + m.pageH - ch
    self.listY = m.pageY
    self.listH = math.max(m.rowH, self.listFootY - GAP - m.pageY)
    self.list = UI.VirtualList.new({
        x = PAD + 1, y = self.listY + 1, width = m.innerW - 2, height = math.max(1, self.listH - 2),
        rowHeight = m.rowH, padding = 2,
        createCell = function(l)
            local c = Cell:new(0, 0, 0, 0)
            c.background = false
            c.list, c.fh = l, fh
            return c
        end,
        bindCell = function(_, c, row, index) self:bindRow(c, row, index) end,
        unbindCell = function(_, c) c.title = nil end,
        onSelect = function(_, row) self:onPick(row) end,
        colors = { thumb = COL.textFaint, thumbHover = COL.textMuted, track = COL.hover },
    })
    self.list:initialise()
    self.list:setVisible(false)
    body:addChild(self.list)

    self.btnAll = UI.Button.new({
        x = PAD, y = self.listFootY, width = m.allW, height = ch, title = "",
        theme = theme, font = FS, target = self, onClick = Win.onPickAll,
    })
    self.btnAct = UI.Button.new({
        x = m.w - PAD - m.actW, y = self.listFootY, width = m.actW, height = ch, title = "",
        theme = theme, font = FS, target = self, onClick = Win.onAct,
    })
    self.btnAll:setVisible(false)
    self.btnAct:setVisible(false)
    body:addChild(self.btnAll)
    body:addChild(self.btnAct)
end

local function buildSettingsPage(self, body, m, fh, ch, admin)
    local box = UI.ScrollPanel.new({
        x = PAD, y = m.pageY, width = m.innerW, height = m.pageH, theme = theme, font = FS,
    })
    box:setVisible(false)
    body:addChild(box)
    self.settingsBox = box

    local cw = box:contentWidth()
    local content = SettingsContent:new(0, 0, cw, 1)
    content.background = false
    content.wantMouseEvents = false
    content.kp = self
    content:initialise()
    box:addChild(content)
    self.settingsContent = content
    self.settingsDraws = {}

    self.lblRange = getText("IGUI_KnoxPass_Range")
    self.lblDelay = getText("IGUI_KnoxPass_Delay")
    self.lblTrigger = getText("IGUI_KnoxPass_Trigger")
    self.lblSpeed = getText("IGUI_KnoxPass_Speed")
    self.rangeHintLines = wrap(getText("IGUI_KnoxPass_RangeHint"), cw)
    self.delayHintLines = wrap(getText("IGUI_KnoxPass_DelayHint"), cw)
    self.indoorFramedLines = wrap(getText("IGUI_KnoxPass_IndoorFramed"), cw)
    self.noSpeedLines = wrap(getText("IGUI_KnoxPass_SettingsNoSpeed"), cw)
    self.noIndoorLines = wrap(getText("IGUI_KnoxPass_SettingsNoIndoor"), cw)
    self.noSpeedIndoorLines = wrap(getText("IGUI_KnoxPass_SettingsNoSpeedIndoor"), cw)

    -- 下拉一律不傳 width（框架自動取最長選項寬，Dropdown.lua:519-530）
    self.rangeDD = UI.Dropdown.new({
        x = 0, y = 0, height = ch, font = FS, theme = theme, target = self, onChange = Win.onRange, opaque = true,
    })
    self.delayDD = UI.Dropdown.new({
        x = 0, y = 0, height = ch, font = FS, theme = theme, target = self, onChange = Win.onDelay, opaque = true,
    })
    self.triggerDD = UI.Dropdown.new({
        x = 0, y = 0, height = ch, font = FS, theme = theme, target = self, onChange = Win.onTrigger, opaque = true,
        options = {
            { id = "default", label = getText("IGUI_KnoxPass_TriggerNear") },
            { id = "flash", label = getText("IGUI_KnoxPass_TriggerFlash") },
        },
    })
    self.speedDD = UI.Dropdown.new({
        x = 0, y = 0, height = ch, font = FS, theme = theme, target = self, onChange = Win.onSpeed, opaque = true,
        options = {
            { id = "default", label = getText("IGUI_KnoxPass_SpeedNormal") },
            { id = "fast", label = getText("IGUI_KnoxPass_SpeedFast") },
        },
    })
    self.speedDD:setVisible(false)
    box:addChild(self.rangeDD)
    box:addChild(self.delayDD)
    box:addChild(self.triggerDD)
    box:addChild(self.speedDD)

    if KP.watchRegistered() then
        self.walk = UI.Checkbox.new({
            x = 0, y = 0, width = cw, height = ch, label = getText("IGUI_KnoxPass_Walk"),
            theme = theme, font = FS, target = self, onChange = Win.onWalk,
        })
        box:addChild(self.walk)
    end
    self.indoor = UI.Checkbox.new({
        x = 0, y = 0, width = cw, height = ch, label = getText("IGUI_KnoxPass_Indoor"),
        theme = theme, font = FS, target = self, onChange = Win.onIndoor,
    })
    self.indoor:setVisible(false)
    box:addChild(self.indoor)

    if admin then
        self.indestructible = UI.Checkbox.new({
            x = 0, y = 0, width = cw, height = ch, label = getText("IGUI_KnoxPass_Indestructible"),
            theme = theme, font = FS, target = self, onChange = Win.onIndestructible,
        })
        self.indestructible:setVisible(false)
        box:addChild(self.indestructible)
    end
end

local function buildPermsPage(self, body, m, fh, ch, mp)
    self.permsScrollH = math.max(ch, m.pageH - m.removeBarH)
    local box = UI.ScrollPanel.new({
        x = PAD, y = m.pageY, width = m.innerW, height = self.permsScrollH, theme = theme, font = FS,
    })
    box:setVisible(false)
    body:addChild(box)
    self.permsBox = box

    local cw = box:contentWidth()
    local content = PermsContent:new(0, 0, cw, 1)
    content.background = false
    content.wantMouseEvents = false
    content.kp = self
    content:initialise()
    box:addChild(content)
    self.permsContent = content
    self.permsDraws = {}

    self.lock = UI.Checkbox.new({
        x = 0, y = 0, width = cw, height = ch, label = getText("IGUI_KnoxPass_Lock"),
        theme = theme, font = FS, target = self, onChange = Win.onLock,
    })
    box:addChild(self.lock)
    self.lockHintLines = wrap(getText("IGUI_KnoxPass_LockHint"), cw)

    if mp then
        local tm = getTextManager()
        self.lblShareHead = getText("IGUI_KnoxPass_ShareHead")
        self.lblShare = getText("IGUI_KnoxPass_Share")
        self.shareHintLines = wrap(getText("IGUI_KnoxPass_ShareHint"), cw)
        self.lblManagersTitle = getText("IGUI_KnoxPass_ManagersTitle")
        self.managersNoteLines = wrap(getText("IGUI_KnoxPass_ManagersNote"), cw)
        self.factionHintText = getText("IGUI_KnoxPass_ManagersFactionHint")
        self.lblHousesHead = getText("IGUI_KnoxPass_ManagersHousesHead")
        self.housesNoneLines = wrap(getText("IGUI_KnoxPass_ManagersHousesNone"), cw)
        self.housesOffLines = wrap(getText("IGUI_KnoxPass_ManagersHousesOff"), cw)
        self.lblPeopleHead = getText("IGUI_KnoxPass_ManagersPeopleHead")
        self.coEmptyText = fit(getText("IGUI_KnoxPass_ManagersEmpty"), cw)
        self.readOnlyLines = wrap(getText("IGUI_KnoxPass_ManagersReadOnly"), cw)
        self.onlineTag = getText("IGUI_KnoxPass_Online")

        local shareOpts = {}
        for i, o in ipairs(SHARES) do shareOpts[i] = { id = o.id, label = getText(o.key) } end
        self.shareDD = UI.Dropdown.new({
            x = 0, y = 0, height = ch, font = FS, theme = theme, target = self, onChange = Win.onShare,
            options = shareOpts, opaque = true,
        })
        box:addChild(self.shareDD)

        self.faction = UI.Checkbox.new({
            x = 0, y = 0, width = cw, height = ch, label = "", theme = theme, font = FS,
            target = self, onChange = Win.onFaction,
        })
        box:addChild(self.faction)

        -- 安全屋直接攤開在同一個 ScrollPanel（不巢狀）
        self.houseRows = {}
        for i = 1, KP.MAX_HOUSES do
            local hbox = UI.Checkbox.new({
                x = 0, y = 0, width = cw, height = ch, label = "", theme = theme, font = FS,
                target = self, onChange = Win.onHouse,
            })
            hbox.render, hbox.infoY, hbox.infoToken = houseRowRender, math.floor((ch - fh) / 2), "textMuted"
            hbox:setVisible(false)
            box:addChild(hbox)
            self.houseRows[i] = hbox
        end

        local addTitle, removeTitle = getText("IGUI_KnoxPass_Add"), getText("IGUI_KnoxPass_Remove")
        self.addW = tm:MeasureStringX(FS, addTitle) + 20
        self.removeW = tm:MeasureStringX(FS, removeTitle) + 20
        self.rowButtons, self.nameTips = {}, {}
        for i = 1, KP.MAX_MANAGERS do
            local tip = Tip:new(0, 0, cw, ch)
            tip:initialise()
            tip.background = false
            tip:setVisible(false)
            box:addChild(tip)
            self.nameTips[i] = tip
            local rb = UI.Button.new({
                x = cw - self.removeW, y = 0, width = self.removeW, height = ch, title = removeTitle,
                theme = theme, font = FS, target = self, onClick = Win.onRemoveManager,
            })
            rb:setVisible(false)
            box:addChild(rb)
            self.rowButtons[i] = rb
        end

        self.btnAdd = UI.Button.new({
            x = cw - self.addW, y = 0, width = self.addW, height = ch, title = addTitle,
            style = "primary", theme = theme, font = FS, target = self, onClick = Win.onAdd,
        })
        self.btnAdd:setVisible(false)
        box:addChild(self.btnAdd)

        -- Autocomplete 最後加入 ScrollPanel，下拉展開時蓋在名單列上方、自然撐高捲動區
        self.ac = UI.Autocomplete.new({
            x = 0, y = 0, width = math.max(80, cw - self.addW - GAP), theme = theme, font = FS,
            placeholder = getText("IGUI_KnoxPass_PlayerHint"), maxLength = KP.NAME_MAX, target = self, opaque = true,
            onQuery = Win.onQueryPlayers, onPick = Win.onPickPlayer,
            labelOf = function(row) return row.name end,
            tagOf = function(row) return row.online and self.onlineTag or nil end,
        })
        self.ac:addTo(box)
        self.ac:setVisible(false)
    end

    -- 拆下讀頭固定列（捲動區外、僅權限頁且擁有者／管理員且非內建讀頭才顯示）
    self.removeSepY = m.pageY + self.permsScrollH + GAP
    self.removeRowY = self.removeSepY + 1 + GAP
    self.removeHintLines = m.removeHintLines
    self.btnRemoveReader = UI.Button.new({
        x = PAD, y = self.removeRowY, width = m.removeW, height = ch, title = getText("IGUI_KnoxPass_RemoveReader"),
        style = "danger", theme = theme, font = FS, target = self, onClick = Win.onRemoveReader,
    })
    self.btnRemoveReader:setVisible(false)
    self.btnRemoveReader:setEnabled(false)
    body:addChild(self.btnRemoveReader)
end

function Win.new(admin)
    local mp = isClient()
    local self = setmetatable({
        rows = {}, state = nil, page = "tags", picked = {}, tagRows = {}, nearRows = {},
        admin = admin, mp = mp, canEdit = false, canRemove = false,
        coNames = {}, coRowText = {}, coCount = 0, coMax = KP.MAX_MANAGERS, houses = {},
        countText = "", selText = "", headKind = "", headState = "", headPower = "", headRest = "",
        powerToken = "textMuted", emptyNearLines = {}, emptyTagsLines = {},
    }, Win)
    local fh = getTextManager():getFontHeight(FS)
    local ch, tabH = fh + 10, fh + 12
    local m = measureMetrics(admin, mp, fh, ch, tabH)
    self.fh, self.ch, self.lineH = fh, ch, m.lineH
    self.w, self.innerW, self.pageY, self.pageH = m.w, m.innerW, m.pageY, m.pageH

    local x = math.max(0, m.sw - m.w - 16)
    local y = math.max(0, math.floor((m.sh - m.totalH) / 2))
    self.win = UI.Window.new({
        x = x, y = y, width = m.w, height = m.totalH,
        title = getText("IGUI_KnoxPass_Title"), theme = theme, font = FS, opaque = true,
        onClose = function()
            hideRange(self)
            C.cancelPendingRemove(true)
            UI.Dropdown.close(self.win)
            if self.ac then
                self.ac:close()
                self.ac:blur()
            end
        end,
    })
    local top = self.win:contentTop()
    self.win:setHeight(top + m.bodyH)
    local body = Body:new(0, top, m.w, m.bodyH)
    body.background = false
    body.kp = self
    body:initialise()
    self.win:addChild(body)
    self.body = body

    buildHeader(self, body, m, fh, ch, tabH)
    buildListPage(self, body, m, fh, ch)
    buildSettingsPage(self, body, m, fh, ch, admin)
    buildPermsPage(self, body, m, fh, ch, mp)

    local footY = body.height - PAD - ch
    local close = UI.Button.new({
        x = 0, y = footY, height = ch, title = getText("IGUI_KnoxPass_Close"), theme = theme, font = FS,
        onClick = function() self.win:close() end,
    })
    close:setX(m.w - PAD - close.width)
    body:addChild(close)
    return self
end

-- ── 狀態列與清單綁定 ────────────────────────────────────────────────────

function Win:refreshHeader()
    local s = self.state
    if not s then return end
    local tm = getTextManager()
    local doorText = self.doorOpen and self.doorOpenText or self.doorClosedText
    local lockText = s.lock == true and self.lockedText or self.unlockedText
    local avail1 = math.max(40, self.btnDoor.x - GAP - PAD)
    local kind = self.rows[1] or ""
    local suffix = SEP .. doorText .. SEP .. lockText
    local kindW = tm:MeasureStringX(FS, kind)
    if kindW + tm:MeasureStringX(FS, suffix) <= avail1 then
        self.headKind, self.headState, self.headStateX = kind, suffix, PAD + kindW
    else
        self.headKind = fit(kind, math.floor(avail1 * 0.45))
        local kw = tm:MeasureStringX(FS, self.headKind)
        self.headState = fit(suffix, math.max(0, avail1 - kw))
        self.headStateX = PAD + kw
    end
    self.btnDoor:setTitle(self.doorOpen and self.gateCloseText or self.gateOpenText)

    local powerFull = getText("IGUI_KnoxPass_StatusPower", self.rows[3] or "?")
    local durFull = getText("IGUI_KnoxPass_StatusDurability", self.rows[5] or "?")
    local me = self.player and self.player:getUsername()
    local roleFull
    if me ~= nil and me == s.owner then
        roleFull = getText("IGUI_KnoxPass_RoleOwner")
    elseif s.isAdmin then
        roleFull = getText("IGUI_KnoxPass_RoleAdmin", tostring(s.owner or "?"))
    else
        roleFull = getText("IGUI_KnoxPass_RoleCo", tostring(s.owner or "?"))
    end
    local restFull = SEP .. durFull .. SEP .. roleFull
    local pw = tm:MeasureStringX(FS, powerFull)
    local rw = tm:MeasureStringX(FS, restFull)
    if pw + rw <= self.innerW then
        self.headPower, self.headRest, self.headRestX = powerFull, restFull, PAD + pw
        self.headerTip:setVisible(false)
        if self.durabilityTip then
            local sepW = tm:MeasureStringX(FS, SEP)
            self.durabilityTip:setX(PAD + pw + sepW)
            self.durabilityTip:setWidth(tm:MeasureStringX(FS, durFull))
            self.durabilityTip:setVisible(true)
        end
    else
        local fullLine = powerFull .. restFull
        local pCap = math.max(math.floor(self.innerW * 0.45), self.innerW - rw)
        self.headPower = fit(powerFull, math.min(pw, pCap))
        local fpw = tm:MeasureStringX(FS, self.headPower)
        self.headRest = fit(restFull, math.max(0, self.innerW - fpw))
        self.headRestX = PAD + fpw
        local tip = fullLine
        if not self.admin then tip = tip .. "\n" .. getText("IGUI_KnoxPass_DurabilityTip") end
        self.headerTip.tooltip = tipText(tip, TIP_W)
        self.headerTip:setVisible(true)
        if self.durabilityTip then self.durabilityTip:setVisible(false) end
    end
end

-- 列的字串與選取在綁定時算好（選取改了就 setItems 重綁）；左側 16px 圖示、右側 16px 勾號
function Win:bindRow(c, row, index)
    local w = math.max(40, c.width - 68)
    c.index, c.picked = index, self.picked[rowId(row)] == true
    c.icon = row.kind and "watch" or "carSedan"
    if row.kind == "mod" then
        c.title = fit(row.wearer and getText("IGUI_KnoxPass_ModWearing", row.wearer) or getText("IGUI_KnoxPass_ModNobody"), w)
        local last = row.lastHours
            and getText("IGUI_KnoxPass_LastTriggeredBy", tostring(row.lastBy or "?"), agoText(row.lastHours))
            or getText("IGUI_KnoxPass_LastTriggered", agoText(nil))
        c.sub = fit(tostring(row.serial) .. SEP .. last, w)
    elseif row.kind == "nearMod" then
        c.title = fit(getText("IGUI_KnoxPass_ModNear", tostring(row.name)), w)
        c.sub = fit(tostring(row.serial) .. SEP .. getText("IGUI_KnoxPass_Distance", tostring(row.dist)) .. SEP
            .. getText(row.active and "IGUI_KnoxPass_ModReady" or "IGUI_KnoxPass_ModIdle"), w)
    elseif self.page == "near" then
        c.title = fit(vehicleName(row.script), w)
        c.sub = fit(getText("IGUI_KnoxPass_RowTag", tostring(row.serial)) .. SEP
            .. getText("IGUI_KnoxPass_Distance", tostring(row.dist)) .. SEP .. chargeText(row.charge), w)
    else
        c.title = fit(vehicleName(row.script), w)
        c.sub = fit(getText("IGUI_KnoxPass_RowTag", tostring(row.serial)) .. SEP .. chargeText(row.charge) .. SEP
            .. getText("IGUI_KnoxPass_LastTriggered", agoText(row.lastHours)), w)
    end
end

-- ── 設定頁套用與排版 ────────────────────────────────────────────────────

function Win:layoutSettings(s)
    local cw, fh, ch, lineH = self.settingsBox:contentWidth(), self.fh, self.ch, self.lineH
    local draws, y = {}, 0
    y = placeDropdownRow(draws, self.lblRange, self.rangeDD, y, cw, fh, ch, lineH) + SGAP
    y = pushLines(draws, self.rangeHintLines, 0, y, lineH, "textFaint") + GAP
    y = placeDropdownRow(draws, self.lblDelay, self.delayDD, y, cw, fh, ch, lineH) + SGAP
    y = pushLines(draws, self.delayHintLines, 0, y, lineH, "textFaint") + GAP
    y = placeDropdownRow(draws, self.lblTrigger, self.triggerDD, y, cw, fh, ch, lineH)
    if s.trigger == "flash" then
        y = y + SGAP
        y = pushLines(draws, wrap(getText("IGUI_KnoxPass_TriggerHint", KP.headlightKeyName()), cw), 0, y, lineH, "textFaint")
    end
    y = y + GAP
    if self.walk then
        self.walk:setY(y)
        y = y + ch + GAP
    end
    local speedOk = s.speedSupported == true
    self.speedDD:setVisible(speedOk)
    if speedOk then
        y = placeDropdownRow(draws, self.lblSpeed, self.speedDD, y, cw, fh, ch, lineH) + GAP
    end
    local support = s.indoorSupport
    local indoorOk = support == "yes"
    self.indoor:setVisible(indoorOk)
    if indoorOk then
        self.indoor:setY(y)
        y = y + ch + GAP
    elseif support == "framed" then
        y = pushLines(draws, self.indoorFramedLines, 0, y, lineH, "textFaint") + GAP
    end
    local noIndoor = not indoorOk and support ~= "framed"
    if not speedOk and noIndoor then
        y = pushLines(draws, self.noSpeedIndoorLines, 0, y, lineH, "textFaint") + GAP
    elseif not speedOk then
        y = pushLines(draws, self.noSpeedLines, 0, y, lineH, "textFaint") + GAP
    elseif noIndoor then
        y = pushLines(draws, self.noIndoorLines, 0, y, lineH, "textFaint") + GAP
    end
    if self.indestructible then
        local showShield = s.isAdmin == true
        self.indestructible:setVisible(showShield)
        if showShield then
            self.indestructible:setY(y)
            y = y + ch + GAP
        end
    end
    self.settingsDraws = draws
    self.settingsContent:setHeight(math.max(1, y))
end

function Win:applySettings(s)
    local cw = self.settingsBox:contentWidth()
    local maxLbl = math.max(40, cw - TOGGLE_W)
    self.rangeDD:setOptions(settingOptions(s.rangeMin, s.rangeMax, s.rangeDefault, "IGUI_KnoxPass_Cells"))
    self.rangeDD:setSelected(s.rangeSet ~= nil and s.range or "default", true)
    self.rangeDD:setEnabled(true)
    self.delayDD:setOptions(settingOptions(s.delayMin, s.delayMax, s.delayDefault, "IGUI_KnoxPass_Seconds"))
    self.delayDD:setSelected(s.delaySet ~= nil and s.delay or "default", true)
    self.delayDD:setEnabled(true)
    self.triggerDD:setSelected(s.trigger == "flash" and "flash" or "default", true)
    self.triggerDD:setEnabled(true)
    self.speedDD:setSelected(s.speed == "fast" and "fast" or "default", true)
    self.speedDD:setEnabled(s.speedSupported == true)
    if self.walk then
        self.walk:setChecked(s.walk ~= false, true)
        self.walk:setEnabled(s.walkSupported == true)
        setCheckboxLabel(self.walk, getText(s.walkSupported and "IGUI_KnoxPass_Walk" or "IGUI_KnoxPass_WalkOff"), maxLbl, nil)
    end
    local indoorOk = s.indoorSupport == "yes"
    self.indoor:setChecked(s.indoor == true, true)
    self.indoor:setEnabled(indoorOk)
    setCheckboxLabel(self.indoor, getText("IGUI_KnoxPass_Indoor"), maxLbl,
        indoorOk and getText(s.indoorCut and "IGUI_KnoxPass_IndoorTipCut" or "IGUI_KnoxPass_IndoorTip") or nil)
    if self.indestructible then
        self.indestructible:setChecked(s.indestructible == true, true)
        self.indestructible:setEnabled(s.isAdmin == true and s.indestructibleAll ~= true)
        setCheckboxLabel(self.indestructible,
            getText(s.indestructibleAll and "IGUI_KnoxPass_IndestructibleAll" or "IGUI_KnoxPass_Indestructible"),
            maxLbl, nil)
    end
    self:layoutSettings(s)
end

-- ── 權限頁套用與排版（含共同管理者名單）──────────────────────────────────

function Win:applyHouses(list)
    self.houses = list
    local tm = getTextManager()
    local cw = self.permsBox:contentWidth()
    for i, box in ipairs(self.houseRows) do
        local h = list[i]
        box:setVisible(h ~= nil)
        if h then
            local owner, n = houseOwner(h), tostring(h.members or 0)
            local title = h.title ~= nil and h.title ~= "" and h.title or "?"
            local info = h.gone and getText("IGUI_KnoxPass_ManagersHouseGone")
                or owner and getText("IGUI_KnoxPass_ManagersHouseInfo", owner, n)
                or getText("IGUI_KnoxPass_ManagersHouseCount", n)
            box.internal, box.info = h.key, info
            box.infoToken = h.gone and "warning" or "textMuted"
            box:setLabel(fit(title, math.max(20, cw - TOGGLE_W - tm:MeasureStringX(FS, info) - 18)))
            box:setChecked(h.on == true, true)
            box:setEnabled(self.canEdit)
            box:setTooltip(tipText(h.gone and getText("IGUI_KnoxPass_ManagersHouseGoneTip", title)
                or getText("IGUI_KnoxPass_ManagersHouseTip", title, owner or "?", n), TIP_W))
        end
    end
end

function Win:layoutPerms()
    local cw, fh, ch, lineH = self.permsBox:contentWidth(), self.fh, self.ch, self.lineH
    local draws, y = {}, 0
    self.lock:setY(y)
    y = y + ch + SGAP
    y = pushLines(draws, self.lockHintLines, 0, y, lineH, "textFaint")
    if not self.mp then
        self.permsDraws = draws
        self.permsContent:setHeight(math.max(1, y + GAP))
        return
    end
    y = y + SECTION_GAP
    draws[#draws + 1] = { text = self.lblShareHead, x = 0, y = y, token = "textMuted" }
    y = y + lineH + SGAP
    y = placeDropdownRow(draws, self.lblShare, self.shareDD, y, cw, fh, ch, lineH) + SGAP
    y = pushLines(draws, self.shareHintLines, 0, y, lineH, "textFaint")

    y = y + SECTION_GAP
    draws[#draws + 1] = { text = self.lblManagersTitle, x = 0, y = y, token = "textMuted" }
    y = y + lineH + SGAP
    y = pushLines(draws, self.managersNoteLines, 0, y, lineH, "textFaint") + SUB_GAP

    self.faction:setY(y)
    y = y + ch + SUB_GAP

    draws[#draws + 1] = { text = self.lblHousesHead, x = 0, y = y, token = "textMuted" }
    y = y + lineH + SGAP
    local nHouses = math.min(#self.houses, #self.houseRows)
    if nHouses == 0 then
        y = pushLines(draws, self.canEdit and self.housesNoneLines or self.housesOffLines, 0, y, lineH, "textFaint") + SUB_GAP
    else
        for i = 1, nHouses do
            self.houseRows[i]:setY(y)
            y = y + ch + 2
        end
        y = y - 2 + SUB_GAP
    end

    draws[#draws + 1] = { text = self.lblPeopleHead, x = 0, y = y, token = "textMuted" }
    draws[#draws + 1] = { text = self.countText, x = 0, y = y, token = "textMuted", right = true }
    y = y + lineH + SGAP
    if self.canEdit then
        self.ac:layout(0, y, math.max(80, cw - self.addW - GAP), 8 * (fh + 12) + 4)
        self.btnAdd:setX(cw - self.addW)
        self.btnAdd:setY(y)
        y = y + ch + GAP
    end
    if self.coCount == 0 then
        draws[#draws + 1] = { text = self.coEmptyText, x = 0, y = y, token = "textFaint" }
        y = y + lineH
    else
        local dy = math.floor((ch - fh) / 2)
        for i = 1, self.coCount do
            draws[#draws + 1] = { text = self.coRowText[i], x = 0, y = y + dy, token = "text" }
            self.nameTips[i]:setY(y)
            self.rowButtons[i]:setY(y)
            y = y + ch + 2
        end
    end
    if not self.canEdit then
        y = y + GAP
        y = pushLines(draws, self.readOnlyLines, 0, y, lineH, "textMuted")
    end
    self.permsDraws = draws
    self.permsContent:setHeight(math.max(1, y + GAP))
end

function Win:applyManagers(s)
    if not self.mp then return end
    local cw = self.permsBox:contentWidth()
    local maxLbl = math.max(40, cw - TOGGLE_W)
    self.canEdit = s.ownerOrAdmin == true
    self.coNames = s.co or {}
    self.coCount, self.coMax = #self.coNames, s.maxManagers or KP.MAX_MANAGERS

    self.shareDD:setSelected(s.share or "none", true)
    self.shareDD:setEnabled(true)

    local factionText = s.ownerFaction and getText("IGUI_KnoxPass_ManagersFactionOn", s.ownerFaction)
        or getText("IGUI_KnoxPass_ManagersFactionNone")
    setCheckboxLabel(self.faction, factionText, maxLbl, self.factionHintText)
    self.faction:setChecked(s.coFaction == true, true)
    -- 擁有者不在陣營時不能打開；已經開著（擁有者後來離開陣營）照樣能關
    self.faction:setEnabled(self.canEdit and (s.ownerFaction ~= nil or s.coFaction == true))

    self:applyHouses(s.houses or {})

    local textW = cw - (self.canEdit and (self.removeW + GAP) or 0)
    for i, rb in ipairs(self.rowButtons) do
        local name = self.coNames[i]
        local shown = name and fit(name, textW) or nil
        self.coRowText[i] = shown
        rb.internal = name
        rb:setVisible(name ~= nil and self.canEdit)
        if name then rb:setTooltip(getText("IGUI_KnoxPass_RemoveName", name)) end
        local tip = self.nameTips[i]
        tip.tooltip = shown ~= name and name or nil
        tip:setWidth(textW)
        tip:setVisible(tip.tooltip ~= nil)
    end
    self.ac:setVisible(self.canEdit)
    self.ac:setEnabled(self.canEdit and self.coCount < self.coMax)
    self.btnAdd:setVisible(self.canEdit)
    self.btnAdd:setEnabled(self.canEdit and (self.coTyped or "") ~= "" and self.coCount < self.coMax)
    self.countText = getText("IGUI_KnoxPass_ManagersCount", tostring(self.coCount), tostring(self.coMax))
end

function Win:applyPerms(s)
    local cw = self.permsBox:contentWidth()
    local maxLbl = math.max(40, cw - TOGGLE_W)
    -- 門鎖：不支援的門停用並寫明；沙盒「安全屋外的讀頭」不准上鎖時，沒上鎖的停用並寫原因，已上鎖的照樣能關掉
    local blocked = s.lock ~= true and s.lockAllowed == false
    self.lock:setChecked(s.lock == true, true)
    self.lock:setEnabled(s.lockSupported ~= false and not blocked)
    setCheckboxLabel(self.lock, getText(s.lockSupported == false and "IGUI_KnoxPass_LockUnsupported"
        or blocked and "IGUI_KnoxPass_LockSafehouseOnly" or "IGUI_KnoxPass_Lock"), maxLbl, nil)
    self:applyManagers(s)
    self:layoutPerms()
end

-- ── 狀態套用、切頁與重設 ────────────────────────────────────────────────

-- 門的開關照這台客戶端看到的門寫（伺服器 state 不帶）：每 DOOR_MS 看一次，變了才更新文字與按鈕
function Win:readDoor()
    local open = self.adapter ~= nil and G.isOpen(self.adapter, self.anchor)
    if open == self.doorOpen then return end
    self.doorOpen = open
    self.rows[4] = open and self.doorOpenText or self.doorClosedText
    if self.state then self:refreshHeader() end
end

-- 「拆下讀頭」按鈕的螺絲起子狀態：停在權限頁且按鈕可見時照 DOOR_MS 節流重查，有變才更新（不配置 table）
function Win:refreshRemoveTool()
    if not (self.state and self.page == "perms" and self.canRemove and self.btnRemoveReader:getIsVisible()) then return end
    local has = self.player ~= nil and KP.screwdriverOf(self.player) ~= nil
    if has == self.removeBtnHasTool then return end
    self.removeBtnHasTool = has
    self.btnRemoveReader:setEnabled(has)
    self.btnRemoveReader:setTooltip(not has and self.needScrewdriverTip or nil)
end

function Win:apply(s)
    self.state, self.failed = s, nil
    local rows = self.rows
    rows[1] = getText("IGUI_KnoxPass_Kind_" .. tostring(s.kind))
    if not s.needPower then
        rows[3], self.powerToken = getText("IGUI_KnoxPass_PowerNotNeeded"), "textMuted"
    elseif s.powered then
        rows[3], self.powerToken = getText("IGUI_KnoxPass_Powered"), "textMuted"
    elseif s.battery and s.batteryReady then
        rows[3] = s.batteryOpens and getText("IGUI_KnoxPass_PowerBattery", tostring(s.battery), tostring(s.batteryOpens))
            or getText("IGUI_KnoxPass_PowerBatteryOnly", tostring(s.battery))
        self.powerToken = "textMuted"
    elseif s.battery then
        rows[3], self.powerToken = getText("IGUI_KnoxPass_PowerBatteryEmpty"), "errorText"
    else
        rows[3], self.powerToken = getText("IGUI_KnoxPass_NoPower"), "errorText"
    end
    rows[5] = s.indestructible and getText("IGUI_KnoxPass_DurabilityShielded")
        or s.hp and getText("IGUI_KnoxPass_DurabilityValue", tostring(s.hp), tostring(s.hpFull)) or "?"
    self:readDoor()
    self:refreshHeader()

    -- 已登記＝車＋手錶模組；附近＝還沒登記的車＋15 格內戴著模組的人
    local tags = {}
    for _, row in ipairs(s.tags or {}) do tags[#tags + 1] = row end
    for _, row in ipairs(s.mods or {}) do
        row.kind, row.pick = "mod", "m" .. tostring(row.id)
        tags[#tags + 1] = row
    end
    self.tagRows = sortRows(tags, tagBefore)

    local near, anyRegisteredNear = {}, (s.nearDoneMods or 0) > 0
    for _, row in ipairs(s.nearby or {}) do
        if row.registered then anyRegisteredNear = true else near[#near + 1] = row end
    end
    for _, row in ipairs(s.nearMods or {}) do
        row.kind, row.pick = "nearMod", "m" .. tostring(row.id)
        near[#near + 1] = row
    end
    self.nearRows = sortRows(near, nearBefore)

    -- 附近頁空狀態三選一：有沒裝感應盒的車 → 都已登記 → 15 格內沒車沒模組
    local emptyNear
    if (s.nearNoTag or 0) > 0 then
        emptyNear = getText("IGUI_KnoxPass_NearEmptyNoTag", tostring(s.nearNoTag))
    elseif anyRegisteredNear then
        emptyNear = getText("IGUI_KnoxPass_NearEmptyAllDone")
    else
        emptyNear = getText("IGUI_KnoxPass_NearEmptyNone")
    end
    self.emptyNearLines = wrap(emptyNear, math.max(60, self.innerW - 20))

    self.tabs:setItemLabel("near", getText("IGUI_KnoxPass_TabNearby", tostring(#self.nearRows)))
    self.tabs:setItemLabel("tags", getText("IGUI_KnoxPass_TabRegistered", tostring(#self.tagRows), tostring(s.maxTags)))

    -- 第一次收到 state：已登記 0 且附近有可登記項目時自動切到「附近」（只做一次）
    if not self.autoSwitched then
        self.autoSwitched = true
        if #self.tagRows == 0 and #self.nearRows > 0 then
            self.page = "near"
            self.tabs:setSelected("near", true)
        end
    end

    self:applySettings(s)
    self:applyPerms(s)
    showRange(self, s)
    self:showPage()
end

function Win:showPage()
    local s = self.state
    local has = s ~= nil
    local isNear = has and self.page == "near"
    local isTags = has and self.page == "tags"
    local isList = isNear or isTags
    local isSettings = has and self.page == "settings"
    local isPerms = has and self.page == "perms"
    local canRemove = has and s.ownerOrAdmin == true and s.kind ~= "Barrier"
    self.canRemove = canRemove

    self.btnDoor:setVisible(has)
    self.btnDoor:setEnabled(has)
    self.tabs:setVisible(has)
    self.btnRefresh:setVisible(isNear)
    self.btnRefresh:setEnabled(isNear)
    self.list:setVisible(isList)
    self.btnAll:setVisible(isList)
    self.btnAct:setVisible(isList)
    self.settingsBox:setVisible(isSettings)
    self.permsBox:setVisible(isPerms)
    local permsH = canRemove and self.permsScrollH or self.pageH
    if self.permsBox.height ~= permsH then
        self.permsBox:setHeight(permsH)
        self.permsBox:setYScroll(0)
    end
    local showRemove = isPerms and canRemove
    self.btnRemoveReader:setVisible(showRemove)
    if showRemove then
        self:refreshRemoveTool()
    else
        C.cancelPendingRemove(true)
        self.removeBtnHasTool = nil
        self.btnRemoveReader:setEnabled(false)
        self.btnRemoveReader:setTooltip(nil)
    end

    if isList then
        local topY = isNear and (self.pageY + self.nearTopH + GAP) or self.pageY
        local h = math.max(self.fh * 2 + 12, self.listFootY - GAP - topY)
        self.listY, self.listH = topY, h
        self.list:setY(topY + 1)
        if self.list.height ~= h - 2 then self.list:resize(self.list.width, h - 2) end
        local rows, keep = isNear and self.nearRows or self.tagRows, {}
        for _, row in ipairs(rows) do
            local id = rowId(row)
            if self.picked[id] then keep[id] = true end
        end
        self.picked = keep
        self.list:setItems(rows)
    end
    self:refreshButtons()
end

function Win:reset()
    C.cancelPendingRemove(true)
    self.state, self.tagRows, self.nearRows, self.picked = nil, {}, {}, {}
    self.canEdit, self.canRemove, self.removeBtnHasTool = false, false, nil
    self.list:setItems({})
    self.lock:setChecked(false, true)
    self.lock:setEnabled(false)
    self.indoor:setChecked(false, true)
    self.indoor:setEnabled(false)
    self.indoor:setVisible(false)
    if self.indestructible then
        self.indestructible:setChecked(false, true)
        self.indestructible:setEnabled(false)
        self.indestructible:setVisible(false)
    end
    if self.walk then self.walk:setEnabled(false) end
    self.rangeDD:setEnabled(false)
    self.delayDD:setEnabled(false)
    self.triggerDD:setEnabled(false)
    self.speedDD:setEnabled(false)
    self.speedDD:setVisible(false)
    if self.mp then
        self.shareDD:setEnabled(false)
        self.faction:setChecked(false, true)
        self.faction:setEnabled(false)
        self.coPicked, self.coPending, self.coTyped = nil, nil, nil
        self.ac:setText("")
        self.ac.field:setInvalid(false, nil)
        self.ac:close()
        self.ac:blur()
        self.ac:setVisible(false)
        self.btnAdd:setVisible(false)
    end
    self.headerTip:setVisible(false)
    if self.durabilityTip then self.durabilityTip:setVisible(false) end
    UI.Dropdown.close(self.win)
    hideRange(self)
    self:showPage()
end

function Win:refreshButtons()
    local s = self.state
    local has = s ~= nil
    local near = self.page == "near"
    local rows, n = self.list:getItems(), 0
    for _, row in ipairs(rows) do
        if self.picked[rowId(row)] then n = n + 1 end
    end
    self.btnAll:setTitle(getText(n > 0 and n == #rows and "IGUI_KnoxPass_SelectNone" or "IGUI_KnoxPass_SelectAll"))
    self.btnAll:setEnabled(has and #rows > 0)
    if n == 0 then
        self.btnAct:setTitle(getText(near and "IGUI_KnoxPass_Register" or "IGUI_KnoxPass_Unregister"))
    else
        self.btnAct:setTitle(getText(near and "IGUI_KnoxPass_RegisterN" or "IGUI_KnoxPass_UnregisterN", tostring(n)))
    end
    self.btnAct:setStyle(near and "primary" or "danger")
    self.btnAct:setEnabled(has and n > 0)

    if has and (near or self.page == "tags") then
        local avail = math.max(20, self.btnAct.x - (self.btnAll.x + self.btnAll.width) - GAP * 2)
        local raw = near
            and getText("IGUI_KnoxPass_SelectedCanAdd", tostring(n), tostring(math.max(0, (s.maxTags or 64) - #self.tagRows)))
            or getText("IGUI_KnoxPass_SelectedCount", tostring(n))
        self.selText = fit(raw, avail)
        self.selX = math.floor(self.btnAll.x + self.btnAll.width + (self.btnAct.x - self.btnAll.x - self.btnAll.width
            - getTextManager():MeasureStringX(FS, self.selText)) / 2)
    else
        self.selText = ""
    end
end

function Win:draw(el)
    local s = self.state
    if not s then
        if self.failed then
            drawLines(el, self.failed, PAD, PAD, self.lineH, "errorText")
            text(el, self.retryHint, PAD, PAD + #self.failed * self.lineH, "textMuted")
        else
            text(el, self.loading, PAD, PAD, "textMuted")
        end
        return
    end
    -- 上方狀態兩行
    local y1 = self.headY1 + math.floor((self.ch - self.fh) / 2)
    text(el, self.headKind, PAD, y1, "text")
    text(el, self.headState, self.headStateX, y1, "textMuted")
    text(el, self.headPower, PAD, self.headY2, self.powerToken)
    text(el, self.headRest, self.headRestX, self.headY2, "textMuted")

    if self.page == "near" then
        local ny = self.pageY + math.floor((self.nearTopH - #self.nearHintLines * self.lineH) / 2)
        drawLines(el, self.nearHintLines, PAD, ny, self.lineH, "textMuted")
    end
    if self.page == "near" or self.page == "tags" then
        if self.selText ~= "" then
            text(el, self.selText, self.selX, self.listFootY + math.floor((self.ch - self.fh) / 2), "textMuted")
        end
        if #self.list:getItems() == 0 then
            drawLines(el, self.page == "near" and self.emptyNearLines or self.emptyTagsLines,
                PAD + 10, self.listY + 10, self.lineH, "textFaint")
        end
    elseif self.page == "perms" and self.canRemove then
        local hx = PAD + self.btnRemoveReader.width + GAP
        local hy = self.removeRowY + math.max(0, math.floor((self.ch - #self.removeHintLines * self.lineH) / 2))
        drawLines(el, self.removeHintLines, hx, hy, self.lineH, "textFaint")
    end
end

-- ── 按鈕與事件回呼 ──────────────────────────────────────────────────────

function Win:onDoorToggle()
    if not self.state then return end
    C.send(self.player, self.doorOpen and "close" or "open", { key = self.key })
end

function Win:onRefresh()
    if self.key then C.send(self.player, "query", { key = self.key }) end
end

function Win:onLock(checked)
    C.send(self.player, "lock", { key = self.key, on = checked == true })
end

function Win:onRange(id)
    C.send(self.player, "settings", { key = self.key, range = id })
end

function Win:onDelay(id)
    C.send(self.player, "settings", { key = self.key, delay = id })
end

function Win:onTrigger(id)
    C.send(self.player, "settings", { key = self.key, trigger = id })
end

function Win:onSpeed(id)
    C.send(self.player, "settings", { key = self.key, speed = id })
end

function Win:onShare(id)
    C.send(self.player, "settings", { key = self.key, share = id })
end

function Win:onWalk(checked)
    C.send(self.player, "settings", { key = self.key, walk = checked == true })
end

function Win:onIndoor(checked)
    C.send(self.player, "settings", { key = self.key, indoor = checked == true })
end

function Win:onIndestructible(checked)
    C.send(self.player, "settings", { key = self.key, indestructible = checked == true })
end

function Win:onFaction(checked)
    C.send(self.player, "managers", { key = self.key, faction = checked == true })
end

function Win:onHouse(checked, box)
    if box.internal then
        C.send(self.player, "managers", { key = self.key, house = box.internal, on = checked == true })
    end
end

function Win:onRemoveManager(button)
    if button.internal then
        C.send(self.player, "managers", { key = self.key, remove = { button.internal } })
    end
end

-- 只能加伺服器認得的玩家：要從候選選；沒選就按時標紅輸入框並提示（送出時才檢查，鍵盤／手把才停得到）
function Win:onAdd()
    local name = self.coPicked
    if not name then
        local msg = getText("IGUI_KnoxPass_PickCandidate")
        if self.ac then self.ac.field:setInvalid(true, msg) end
        C.say(self.player, msg, true, nil, nil)
        return
    end
    self.coPicked = nil
    if self.ac then self.ac:setText("") end
    C.send(self.player, "managers", { key = self.key, add = name })
end

-- 一次只送一筆，回覆在 Win.onPlayers 交給 setResults；回 false＝框架下一幀再問
function Win:onQueryPlayers(textNow)
    local now = getTimestampMs()
    if not self.key or (self.coPending and now - self.coPendingAt < QUERY_TIMEOUT_MS) then return false end
    self.coPending, self.coPendingAt = textNow, now
    C.send(self.player, "findPlayers", { key = self.key, query = textNow })
    return true
end

function Win:onPickPlayer(row)
    self.coPicked = row.name
end

function Win:onTab(id)
    if id ~= "perms" then C.cancelPendingRemove(true) end
    self.page = id
    UI.Dropdown.close(self.win)
    if self.ac then
        self.ac:close()
        self.ac:blur()
    end
    if id == "near" or id == "tags" then
        self.picked = {}
        self.list:setSelectedIndex(nil)
        self.list:setScrollOffset(0)
    elseif id == "settings" then
        self.settingsBox:setYScroll(0)
    elseif id == "perms" then
        self.permsBox:setYScroll(0)
    end
    self:showPage()
    if id == "near" and self.key then C.send(self.player, "query", { key = self.key }) end
end

function Win:onPick(row)
    local id = rowId(row)
    self.picked[id] = not self.picked[id] or nil
    self.list:setItems(self.list:getItems())
    self:refreshButtons()
end

function Win:onPickAll()
    local rows, all = self.list:getItems(), true
    for _, row in ipairs(rows) do
        if not self.picked[rowId(row)] then all = false end
    end
    self.picked = {}
    if not all then
        for _, row in ipairs(rows) do self.picked[rowId(row)] = true end
    end
    self.list:setItems(rows)
    self:refreshButtons()
end

-- 登記或取消登記選取的車與手錶模組：登記組參數走 C.registerArgs（純函式，方便 harness 單測）
function Win:onAct()
    local near = self.page == "near"
    local pickedRows = {}
    for _, row in ipairs(self.list:getItems()) do
        if self.picked[rowId(row)] then pickedRows[#pickedRows + 1] = row end
    end
    local n = #pickedRows
    if n == 0 then return end
    local player, key = self.player, self.key
    if near then
        local args = C.registerArgs(pickedRows)
        args.key = key
        return C.send(player, "register", args)
    end
    local ids, mods = {}, {}
    for _, row in ipairs(pickedRows) do
        if row.kind then mods[#mods + 1] = row.id else ids[#ids + 1] = row.id end
    end
    local vehicles, modules = ids[1] and ids or nil, mods[1] and mods or nil
    local function go() C.send(player, "unregister", { key = key, tagIds = vehicles, modIds = modules }) end
    C.cancelPendingRemove(true)
    UI.Dialog.show({
        title = getText("IGUI_KnoxPass_Unregister"),
        text = getText("IGUI_KnoxPass_ConfirmUnregister", tostring(n)),
        theme = theme, opaque = true,
        confirmText = getText("IGUI_KnoxPass_UnregisterN", tostring(n)),
        cancelText = getText("IGUI_KnoxPass_Back"), danger = true,
        onResult = function(ok) if ok then go() end end,
    })
end

function Win:onRemoveReader()
    if not self.state then return end
    local player, anchor, key = self.player, self.anchor, self.key
    -- 一律送 summary 取最新登記數，不用 state 快照；確認後帶 expect 給伺服器核對，並標記 fromWindow 綁定視窗生命週期
    C.confirmRemove(player, "reader", key, function(expect)
        C.queueUninstall(player, anchor, key, expect)
    end, nil, true)
end

-- ── 入口（Client.lua 呼叫）──────────────────────────────────────────────

local function ensure(admin)
    local w = Win.instance
    if w and w.admin == admin then return w end
    if w then
        w.win:close()
        w.win:removeFromUIManager()
    end
    w = Win.new(admin)
    -- 固定字串建立時取一次，draw 不查譯文
    w.loading = getText("IGUI_KnoxPass_Loading")
    w.retryHint = getText("IGUI_KnoxPass_RetryHint")
    w.doorOpenText, w.doorClosedText = getText("IGUI_KnoxPass_DoorOpen"), getText("IGUI_KnoxPass_DoorClosed")
    w.gateOpenText, w.gateCloseText = getText("IGUI_KnoxPass_GateOpen"), getText("IGUI_KnoxPass_GateClose")
    w.lockedText, w.unlockedText = getText("IGUI_KnoxPass_KpLockOn"), getText("IGUI_KnoxPass_KpLockOff")
    w.needScrewdriverTip = tipText(getText("IGUI_KnoxPass_NeedScrewdriver"), TIP_W)
    w.emptyTagsLines = wrap(getText("IGUI_KnoxPass_NoTags"), math.max(60, w.innerW - 20))
    w.win:addToUIManager()
    w.win:setVisible(false)
    ISLayoutManager.RegisterWindow(LAYOUT, w.win, w.win) -- Window 自帶 SaveLayout／RestoreLayout
    Win.instance = w
    return w
end

function Win.open(player, anchor, key)
    C.cancelPendingRemove(true)
    if C.pendingRemove and C.pendingRemove.key ~= key then C.cancelPendingRemove(false) end
    local w = ensure(canShield(player))
    local sq = anchor:getSquare()
    w.player, w.anchor, w.key = player, anchor, key
    w.ax, w.ay, w.gz = sq:getX(), sq:getY(), sq:getZ()
    w.gx, w.gy = w.ax + 0.5, w.ay + 0.5
    local mg = KP.modelGate(anchor)
    w.rx, w.ry = nil, nil
    if mg and mg.def.kind == "Slide" then w.rx, w.ry = KP.readerEnd(mg, w.ax, w.ay) end
    w.adapter = G.resolve(anchor)
    w.doorOpen, w.doorAt = nil, 0
    w.page, w.autoSwitched, w.failed, w.retryAt = "tags", false, nil, 0
    w.tabs:setSelected("tags", true)
    w.list:setScrollOffset(0)
    w.settingsBox:setYScroll(0)
    w.permsBox:setYScroll(0)
    w:reset()
    w.win:setVisible(true)
    w.win:bringToTop()
    C.send(player, "query", { key = key })
end

local function shown(key)
    local w = Win.instance
    if w and w.win:getIsVisible() and key == w.key then return w end
    return nil
end

function Win.onState(s)
    local w = shown(s.key)
    if w then w:apply(s) end
end

function Win.onResult(r)
    local w = shown(r.key)
    if not w then return end
    if not r.ok and r.cmd == "query" and (r.why == "NotOwner" or r.why == "NoReader" or r.why == "NoGate") then
        w.win:close()
        C.sayWhy(w.player, r.why, nil, nil)
    elseif not r.ok and r.cmd == "query" then
        if w.state then
            C.sayWhy(w.player, r.why, nil, nil)
        else
            w:reset()
            w.failed = wrap(getText("IGUI_KnoxPass_LoadFailed", KnoxPassAPI.whyText(r.why)), w.innerW)
        end
    elseif r.ok and (r.cmd == "open" or r.cmd == "close") and w.state then
        if w.state.battery ~= nil then
            C.send(w.player, "query", { key = w.key })
        end
    elseif r.cmd == "register" or r.cmd == "unregister" then
        w.picked = {}
        w.list:setItems(w.list:getItems())
        w:refreshButtons()
    elseif r.ok and (r.cmd == "uninstall" or r.cmd == "dismantle") then
        w.win:close()
    elseif not r.ok and r.why == "PassesChanged" and w.state then
        C.send(w.player, "query", { key = w.key })   -- 登記數變了：刷新清單，下次確認框拿到新數字
    elseif not r.ok and r.cmd == "lock" and w.state then
        w.lock:setChecked(w.state.lock == true, true)
    elseif not r.ok and r.cmd == "settings" and w.state then
        w:applySettings(w.state)
        if w.shareDD then w.shareDD:setSelected(w.state.share or "none", true) end
    elseif not r.ok and r.cmd == "managers" and w.state and w.mp then
        w:applyPerms(w.state)
    elseif not r.ok and r.cmd == "findPlayers" and w.ac then
        w.coPending = nil
        w.ac:queryFailed(false)
    end
end

-- 共同管理者候選（Server.lua H.findPlayers）：交給權限頁的輸入框；不是最後送出的查詢時框架自己丟掉
function Win.onPlayers(args)
    local w = shown(args.key)
    if not (w and w.ac) then return end
    if args.query == w.coPending then w.coPending = nil end
    if type(args.query) == "string" then w.ac:setResults(args.query, args.rows) end
end
