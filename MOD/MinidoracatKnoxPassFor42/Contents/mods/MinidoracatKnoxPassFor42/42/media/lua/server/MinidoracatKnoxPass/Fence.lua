-- 圍欄執行邏輯：建造佔位替換與變體柱位計算（2 格板、偶數格線或端點／轉角補柱，接 Knox Pass 車道片不補柱）、
-- 固定耐久（不吃技能與沙盒加成）、兩層樓圍欄的二樓隱形牆、以及沙盒「圍欄不會被破壞」（FenceIndestructible）。
-- media/lua/server 的檔 MP client 也會載入：沙盒 setIsThumpable 在兩端都套用（isThumpable 不在同步封包裡，
-- 客戶端殭屍尋的目標在本機選；IsoThumpable.java:1832-1870），其餘改動（OnCreate、移除重算、墊高／還原 health）只在伺服器與 SP。
require "MinidoracatKnoxPass/Core"
local KP = MinidoracatKnoxPass

local F = {}
KP.Fence = F

F.SHIELD_HP = 1000000000   -- 10 億：擋 Bandits（ZADestroy.lua 直接扣 health 再 destroy，不看 isThumpable）
local HALF = F.SHIELD_HP / 2
local HP_KEY = "KnoxPassHp"

-- 6 個鄰格加自己（任何一面圍欄或門片改變後，最多只會影響這 7 格內的圍欄變體）
local REFIT_OFFSETS = { { 0, 0 }, { -1, 0 }, { 1, 0 }, { 0, -1 }, { 0, 1 }, { 1, -1 }, { -1, 1 } }

local function isEven(n)
    return n - math.floor(n / 2) * 2 == 0
end

-- 變體純函式：
--   0 單格有 a 柱無 b 柱、1 單格兩端柱、2 兩格板左半有 a 柱、3 兩格板右半無柱、4 兩格板右半有 b 柱
-- N 面格 (x, y)：a 是西端、b 是東端；W 面把 x、y 與 N／W 對調（a 是北端、b 是南端）。
function F.variant(x, y, north, hasN, hasW)
    local a, b, nextSame
    if north then
        a = isEven(x) or not hasN(x - 1, y) or hasW(x, y) or hasW(x, y - 1)
        b = isEven(x + 1) or not hasN(x + 1, y) or hasW(x + 1, y) or hasW(x + 1, y - 1)
        nextSame = hasN(x + 1, y)
    else
        a = isEven(y) or not hasW(x, y - 1) or hasN(x, y) or hasN(x - 1, y)
        b = isEven(y + 1) or not hasW(x, y + 1) or hasN(x, y + 1) or hasN(x - 1, y + 1)
        nextSame = hasW(x, y + 1)
    end
    if a and b then
        return nextSame and 0 or 1
    elseif a then
        return 2
    end
    return nextSame and 3 or 4
end

local function isKnoxGatePiece(obj, north)
    if not (instanceof(obj, "IsoDoor") and obj:getNorth() == north) then return false end
    local spr = obj:getSprite()
    local name = spr and spr:getName()
    return name ~= nil and string.find(name, "MinidoracatKnoxPass", 1, true) == 1
end

-- 格子 (x, y, z) 的 N 或 W 邊：Knox Pass 圍欄回傳解碼結果、Knox Pass 車道片回 true、都沒有回 nil
local function edgeAt(x, y, z, north)
    local sq = getCell():getGridSquare(x, y, z)
    -- shortcut: 跨載入邊界時未載入的鄰格視為無圍欄，會誤判成端點；鄰格之後增刪或載入周邊再異動時會重算
    if not sq then return nil end
    local objects = sq:getObjects()
    for i = 0, objects:size() - 1 do
        local o = objects:get(i)
        local f = KP.fence(o)
        if f and f.north == north then return f end
        if isKnoxGatePiece(o, north) then return true end
    end
    return nil
end

-- 照 (x, y, z) 的鄰邊把圍欄 o 換成該有的變體，回傳有沒有換。
-- 同向鄰格是別組（外觀、樓層或刺網不同）時不接成同一塊板、接縫要有柱：那根柱由東／南那片的 a 端畫，
-- 西／北這片比較高時自己也畫 b 柱（矮柱藏在高柱裡），兩層樓的上半截才不會懸空
local function fitSprite(o, f, x, y, z)
    local function link(nx, ny, north)
        local e = edgeAt(nx, ny, z, north)
        if north ~= f.north then return e ~= nil end
        return e == true or (e ~= nil and e.group == f.group)
    end
    local v = F.variant(x, y, f.north,
        function(nx, ny) return link(nx, ny, true) end,
        function(nx, ny) return link(nx, ny, false) end)
    if v == 1 or v == 4 then
        local e
        if f.north then e = edgeAt(x + 1, y, z, true) else e = edgeAt(x, y + 1, z, false) end
        if type(e) == "table" and e.story >= f.story then v = v - 1 end   -- v1→v0、v4→v3：拿掉 b 柱
    end
    local want = KP.fenceSprite(f.group, f.north, v)
    local spr = o:getSprite()
    if spr and spr:getName() == want then return false end
    o:setSpriteFromName(want)
    return true
end

-- 重算 (x, y, z) 及周圍 6 個鄰格的圍欄變體，換了的送給客戶端
function F.refit(x, y, z)
    local cell = getCell()
    for _, off in ipairs(REFIT_OFFSETS) do
        local ox, oy = x + off[1], y + off[2]
        local sq = cell:getGridSquare(ox, oy, z)
        if sq then
            local objects = sq:getObjects()
            for i = 0, objects:size() - 1 do
                local o = objects:get(i)
                local f = KP.fence(o)
                if f and fitSprite(o, f, ox, oy, z) then o:transmitUpdatedSpriteToClients() end   -- ISPaintAction.lua:75-76
            end
        end
    end
end

-- ── 沙盒「圍欄不會被破壞」────────────────────────────────────────────────
-- isThumpable 在伺服器與客戶端都設（不在 SyncIsoObject 封包裡，存檔有）；health 只在伺服器與單人墊／還原
local tracked = {}

function F.apply(obj)
    if not (obj and instanceof(obj, "IsoThumpable")) then return end
    local on = KP.sandbox("FenceIndestructible") == true
    obj:setIsThumpable(not on)
    if isClient() then return end
    local hp = obj:getHealth()
    if on then
        if hp < HALF then
            -- 沒墊高過：舊記錄（上次留下、或客戶端整表同步帶回）不算數，以當下耐久為準
            obj:getModData()[HP_KEY] = hp
            obj:setHealth(F.SHIELD_HP)
        end
        return
    end
    -- 只在真的墊高過時還原；KnoxPassHp 在客戶端改得到的 modData 裡（ObjectModDataPacket.java:50-72），超出該款範圍的不採用
    local md = obj:hasModData() and obj:getModData()
    local saved = md and tonumber(md[HP_KEY])
    if md and md[HP_KEY] ~= nil then md[HP_KEY] = nil end
    if hp < HALF then return end
    local f = KP.fence(obj)
    local full = f and KP.FENCE_HEALTH[f.look][f.story] or obj:getMaxHealth()
    obj:setHealth((saved and saved >= 1 and saved <= full) and saved or full)
end

local function track(obj)
    if not (obj and KP.fence(obj) and instanceof(obj, "IsoThumpable")) then return end
    tracked[obj] = true
    F.apply(obj)
end

-- 載入時套用：全部 32 組的變體與佔位 tile（priority 7，避開 BarrierAnim 5 與二樓隱形牆 6）
local ALL_FENCE_SPRITES = {}
for g = 0, #KP.FENCE_LOOKS * 4 - 1 do
    for s = 0, 11 do ALL_FENCE_SPRITES[#ALL_FENCE_SPRITES + 1] = KP.FENCE_TILESET .. "_" .. (g * 16 + s) end
end
MapObjects.OnLoadWithSprite(ALL_FENCE_SPRITES, track, 7)

if isClient() then
    -- MP 客戶端收到新建圍欄（AddItemToMapPacket.java:94）時補設 isThumpable（該欄位不走物件網路同步）
    Events.OnObjectAdded.Add(track)
end

-- 掃追蹤表：剔除已不在格上的（chunk 卸載時 IsoGridSquare.discard 清空 objects，索引變 -1），apply 為真時套用其餘
local function sweep(apply)
    local drop = nil
    for obj in pairs(tracked) do
        if not obj:getSquare() or obj:getObjectIndex() == -1 or not KP.fence(obj) then
            drop = drop or {}
            drop[#drop + 1] = obj
        elseif apply then
            F.apply(obj)
        end
    end
    if drop then
        for i = 1, #drop do tracked[drop[i]] = nil end
    end
end

-- 遊戲中切換沙盒：引擎沒有沙盒變更事件，每遊戲分鐘比對上次的值
local lastShield = nil
Events.EveryOneMinute.Add(function()
    local on = KP.sandbox("FenceIndestructible") == true
    if on == lastShield then return end
    lastShield = on
    sweep(true)
end)
-- 每次 chunk 載入都會登記新的物件，不剔除的話長時間開著的伺服器追蹤表會一直長
Events.EveryHours.Add(function() sweep(false) end)

-- ── 建造與移除（伺服器與 SP）─────────────────────────────────────────────
local reordering = false
-- 下一個 tick 才做：剛建好的圍欄（built）設固定耐久、套沙盒、重算鄰格；有圍欄或車道片增減的格子（pendingRefit）重算。
-- OnCreate 當下不送任何以物件索引定位的封包：ISBuildIsoEntity:setInfo 先跑 OnCreate、之後才把新物件送給客戶端
-- （ISBuildIsoEntity.lua:742-771），這時 setHealth 的 SyncIsoObject（IsoThumpable.java:286-293）與同格的換圖封包
-- 都照伺服器的索引送，客戶端那個索引還是別的物件（GameClient.java:1056-1058）
local built, pendingRefit = {}, {}

-- 車道片換好之後由 Barrier.lua 呼叫：鄰接的圍欄下一個 tick 跟著去掉門口的端柱
function F.queueRefit(x, y, z)
    pendingRefit[#pendingRefit + 1] = { x, y, z }
end

-- 照原版 BuildRecipeCode.fenceOrWall.OnCreate（buildRecipeCode.lua:625-639）把圍欄移到地板正後方
-- （地面物件與大門端柱的前後順序才對）；原版接著送的完整物件帶著調整後的索引（IsoObject.java:4868），兩端一致
local function reorderAfterFloor(thump, sq)
    local objs = sq:getObjects()
    for i = objs:size(), 1, -1 do
        local o = objs:get(i - 1)
        local props = o and o.getProperties and o:getProperties()
        if props and props:has(IsoFlagType.solidfloor) then
            -- 地板在 i - 1，圍欄該在 i；圍欄原本在地板前面時，拿掉它之後地板前移一格
            local cur = thump:getObjectIndex()
            if cur ~= i then
                reordering = true
                sq:RemoveTileObject(thump, false)
                sq:AddSpecialObject(thump, cur < i and i - 1 or i)
                reordering = false
            end
            return
        end
    end
end

function F.onCreate(params)
    local thump = params and params.thumpable
    local f = KP.fence(thump)
    local sq = thump and thump:getSquare()
    if not (f and sq) then return nil end
    -- 變體 sprite 不在 entity 的 face 清單裡，留著 SpriteConfig 每次載入都記 WARN「Invalid SpriteConfig object」
    -- （SpriteConfig.java:51-71）。圍欄是單格物件，引擎只拿它找多格的主物件（IsoObject.java:5897-5900、IsoObjectUtils.java:26、:100），
    -- 拿掉後 getMasterObject 回自己，和原版圍欄一樣；UiConfig 是 uiEnabled = false，右鍵不多選項
    GameEntityFactory.RemoveComponentType(thump, ComponentType.SpriteConfig)   -- 原版用法：ClientCommands.lua:417
    reorderAfterFloor(thump, sq)
    local x, y, z = sq:getX(), sq:getY(), sq:getZ()
    fitSprite(thump, f, x, y, z)   -- 自己的變體當場換：原版接著送的完整物件就帶新 sprite
    if f.story == 2 then
        KP.Barrier.placeUpper(x, y, z + 1, f.north, KP.FENCE_SEE_THROUGH[f.look] == true)
    end
    built[#built + 1] = thump
    return nil
end

if not isClient() then
    Events.OnObjectAboutToBeRemoved.Add(function(obj)
        if reordering then return end
        local f = KP.fence(obj)
        if not f and not isKnoxGatePiece(obj, true) and not isKnoxGatePiece(obj, false) then return end
        if f then tracked[obj] = nil end
        local sq = obj:getSquare()
        if sq then F.queueRefit(sq:getX(), sq:getY(), sq:getZ()) end
    end)
    Events.OnTick.Add(function()
        if #built == 0 and #pendingRefit == 0 then return end
        local made, list = built, pendingRefit
        built, pendingRefit = {}, {}
        for _, thump in ipairs(made) do
            local f, sq = KP.fence(thump), thump:getSquare()
            if f and sq and thump:getObjectIndex() ~= -1 then
                local hp = KP.FENCE_HEALTH[f.look][f.story]
                thump:setMaxHealth(hp)
                thump:setHealth(hp)
                track(thump)
                list[#list + 1] = { sq:getX(), sq:getY(), sq:getZ() }
            end
        end
        for _, q in ipairs(list) do F.refit(q[1], q[2], q[3]) end
    end)
end
