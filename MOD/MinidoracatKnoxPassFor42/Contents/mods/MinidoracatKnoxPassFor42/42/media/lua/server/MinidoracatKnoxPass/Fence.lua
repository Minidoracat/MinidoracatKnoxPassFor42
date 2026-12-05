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

-- 格子 (x, y, z) 的 N 或 W 邊有沒有任何款 Knox Pass 圍欄或 Knox Pass 車道片
local function hasEdge(x, y, z, north)
    local sq = getCell():getGridSquare(x, y, z)
    -- shortcut: 跨載入邊界時未載入的鄰格視為無圍欄，會誤判成端點；鄰格之後增刪或載入周邊再異動時會重算
    if not sq then return false end
    local objects = sq:getObjects()
    for i = 0, objects:size() - 1 do
        local o = objects:get(i)
        local f = KP.fence(o)
        if f and f.north == north then return true end
        if isKnoxGatePiece(o, north) then return true end
    end
    return false
end

-- 重算 (x, y, z) 及周圍 6 個鄰格的圍欄變體；skipTxObj 不送更新封包（建造當下 OnCreate 之後由原版送完整物件）
function F.refit(x, y, z, skipTxObj)
    local cell = getCell()
    local function hasN(nx, ny) return hasEdge(nx, ny, z, true) end
    local function hasW(nx, ny) return hasEdge(nx, ny, z, false) end
    for _, off in ipairs(REFIT_OFFSETS) do
        local ox, oy = x + off[1], y + off[2]
        local sq = cell:getGridSquare(ox, oy, z)
        if sq then
            local objects = sq:getObjects()
            for i = 0, objects:size() - 1 do
                local o = objects:get(i)
                local f = KP.fence(o)
                if f then
                    local v = F.variant(ox, oy, f.north, hasN, hasW)
                    local want = KP.fenceSprite(f.group, f.north, v)
                    local spr = o:getSprite()
                    if not spr or spr:getName() ~= want then
                        o:setSpriteFromName(want)
                        if o ~= skipTxObj then o:transmitUpdatedSpriteToClients() end   -- ISPaintAction.lua:75-76
                    end
                end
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
            local md = obj:getModData()
            if md[HP_KEY] == nil then md[HP_KEY] = hp end
            obj:setHealth(F.SHIELD_HP)
        end
        return
    end
    local md = obj:hasModData() and obj:getModData()
    local to = md and tonumber(md[HP_KEY])
    if not to and hp >= HALF then
        local f = KP.fence(obj)
        to = f and KP.FENCE_HEALTH[f.look][f.story] or obj:getMaxHealth()
    end
    if to and to ~= hp then obj:setHealth(to) end
    if md and md[HP_KEY] ~= nil then md[HP_KEY] = nil end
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
-- 兩層樓圍欄建造時放二樓隱形牆（載入補放與移除清理由 Barrier.lua 的 upperSpot 與 pieces 接管）
local function placeUpper(x, y, z, north, trans)
    local cell = getCell()
    if not (x and cell:getGridSquare(x, y, z - 1)) then return false end
    local sq = cell:getGridSquare(x, y, z) or cell:createNewGridSquare(x, y, z, true)
    if sq:has(north and IsoFlagType.cutN or IsoFlagType.cutW) then return false end
    local o = IsoObject.new(cell, sq, KP.UPPER_WALL_TILESET .. "_" .. ((trans and 2 or 0) + (north and 1 or 0)))
    sq:AddTileObject(o)
    o:transmitCompleteItemToClients()
    return true
end

local reordering = false

-- 照原版 BuildRecipeCode.fenceOrWall.OnCreate（buildRecipeCode.lua:625-639）調整物件索引到地板正後方，
-- 讓圍欄位於地面物件與大門端柱之後／前正確順序；ISBuildIsoEntity:setInfo 隨後 transmitCompleteItemToClients
-- 會帶出調整後的索引（IsoObject.java:4868），兩端一致
local function reorderAfterFloor(thump, sq)
    local objs = sq:getObjects()
    for i = objs:size(), 1, -1 do
        local o = objs:get(i - 1)
        local props = o and o.getProperties and o:getProperties()
        if props and props:has(IsoFlagType.solidfloor) then
            if i ~= thump:getObjectIndex() + 1 then
                reordering = true
                sq:RemoveTileObject(thump, false)
                sq:AddSpecialObject(thump, i)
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
    KP.log(string.format("fence onCreate sprite=%s north=%s getNorth=%s at %d,%d,%d",
        thump:getSprite():getName(), tostring(f.north), tostring(thump:getNorth()), sq:getX(), sq:getY(), sq:getZ()))
    reorderAfterFloor(thump, sq)
    local hp = KP.FENCE_HEALTH[f.look][f.story]
    thump:setMaxHealth(hp)
    thump:setHealth(hp)
    local x, y, z = sq:getX(), sq:getY(), sq:getZ()
    F.refit(x, y, z, thump)
    if f.story == 2 then
        placeUpper(x, y, z + 1, f.north, KP.FENCE_SEE_THROUGH[f.look] == true)
    end
    track(thump)
    return nil
end

if not isClient() then
    local pendingRefit = {}
    Events.OnObjectAboutToBeRemoved.Add(function(obj)
        if reordering then return end
        local f = KP.fence(obj)
        if not f and not isKnoxGatePiece(obj, true) and not isKnoxGatePiece(obj, false) then return end
        if f then tracked[obj] = nil end
        local sq = obj:getSquare()
        if sq then pendingRefit[#pendingRefit + 1] = { sq:getX(), sq:getY(), sq:getZ() } end
    end)
    Events.OnTick.Add(function()
        if #pendingRefit == 0 then return end
        local list = pendingRefit
        pendingRefit = {}
        for _, q in ipairs(list) do F.refit(q[1], q[2], q[3], nil) end
    end)
end
