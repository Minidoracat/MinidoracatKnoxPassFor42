-- 單人：沒先拆閘門就移除本 MOD，地圖照樣存得了檔；裝回來閘門變回原樣。
-- 問題：IsoDoor 讀檔照編號查開、關兩張圖（IsoDoor.java:752-753），MOD 不在就是 null，存檔直接讀 closedSprite.id 丟例外
-- （:774-775）：那個區塊從此寫不進去，離開遊戲時排在它後面的區塊、時間與玩家也沒存（gate-uninstall-sp 修前實測）。
-- 一、門片的圖在存檔裡改報原版白色車庫門同一片的編號（下面的 OnLoadedTileDefinitions）。沒有本 MOD 時讀到的是看得見、開得了、存得了檔的
--     白色車庫門。
-- 二、物件的 modData 記下自己的圖塊名（S.keep）；載入時帶記名的白門原位換回本 MOD 的門片（putBack）。
-- 三、機箱、門柱、收納段標記、二樓牆、讀頭不是 IsoDoor，沒有圖也存得了檔，編號不改（改了會讓多格建築元件在載入時認不出自己，
--     SpriteConfig.java:51-71）。沒有本 MOD 時存過一次，它們就變成沒有圖名的物件，引擎的載入回呼叫不到
--     （Lua/MapObjects.java:195-197）；所以另外在世界的 ModData 記下它們在哪幾格，區塊載入時只看那幾格，照記名換回（visit）。
--     不能替引擎給它們的預設編號 20000000 登一張圖：別的物件也用那個編號，存的是自己的圖名（IsoObject.java:1370-1373），
--     登了它們就拿不到自己的圖。
-- 只在單人：伺服器開過的存檔本來就不能移除 MOD，圖塊編號又會進多人封包（IsoObject.java:4484、4587、4695）。
-- MP client 也會載入本檔：S.keep 什麼都不做，其餘不掛。
require "MinidoracatKnoxPass/Core"
local KP = MinidoracatKnoxPass

local S = {}
KP.SaveAs = S

local KEY = "KnoxPassTile"                       -- modData：這個物件的圖塊名（門片記關著的那張）
local WHITE = "walls_garage_01_"                 -- 西向第 1 片 48、北向第 1 片 51，開著＋8（同 Barrier.lua ROLL_STYLES）
local PLACES = "MinidoracatKnoxPassTiles"        -- 世界的 ModData："chunkX,chunkY" → { "x,y,z" → { x, y, z } }，不是門片的物件在哪幾格
local SLOT = KP.GATE_SLOT
local active = not isClient() and not isServer()

-- 圖塊名 → 第幾片（1 第一片、2 中間、3 最後）、是不是北向、是不是開著、關著那張的名稱；不是閘門的門片回 nil
local function lane(name)
    local mg = KP.modelGateOf(name)
    if mg then
        local k = mg.slot % SLOT.OPEN
        if k > 2 or mg.slot >= SLOT.PLACEHOLDER then return nil end
        return k + 1, mg.face == "N" or mg.face == "S", mg.slot >= SLOT.OPEN, mg.tileset .. "_" .. (mg.index0 + k)
    end
    local i = name and tonumber(string.match(name, "^" .. KP.BARRIER_TILESET .. "_(%d+)$"))
    if not i or i >= KP.BARRIER_PLACEHOLDER then return nil end
    local rel = i % KP.BARRIER_MIRROR
    local k = rel % 8
    if rel > 13 or k > 5 then return nil end
    return k % 3 + 1, k < 3, rel >= 8, KP.BARRIER_TILESET .. "_" .. (i - rel + k)
end

local function chunkOf(sq) return math.floor(sq:getX() / 8) .. "," .. math.floor(sq:getY() / 8) end

local function remember(obj)
    local sq = obj:getSquare()
    local x, y, z, c = sq:getX(), sq:getY(), sq:getZ(), chunkOf(sq)
    local places = ModData.getOrCreate(PLACES)
    places[c] = places[c] or {}
    places[c][x .. "," .. y .. "," .. z] = { x, y, z }
end

-- 記下物件自己的圖塊名。建造時與載入時（更新前蓋的）都要記：沒記到的門片下次讀檔就是一扇白色車庫門
function S.keep(obj)
    if not active then return end
    local name = obj:getSprite():getName()
    local _, _, _, closed = lane(name)
    obj:getModData()[KEY] = closed or name
    if not closed then remember(obj) end
end

-- 白門本來是閘門的哪一片：看記名；Builder 用門片圖直接放的，圖塊名在它自己的 builderEntry。回傳第幾片、是不是北向、關著那張的名稱
local function laneOf(obj)
    local md = obj:hasModData() and obj:getModData()
    local k, north, _, closed = lane(md and (md[KEY] or md.builderEntry))
    return k, north, closed
end

-- 單人載入途中，這片還沒換回來（client/BarrierAnim.lua 先不掛模型）
function S.waiting(obj)
    return active and laneOf(obj) ~= nil and not lane(obj:getSprite():getName())
end
if not active then return end

local ready = {}   -- 關著那張的圖塊名 → true：開、關兩張圖都在，換得回來（OnLoadedTileDefinitions 填）

-- 圖變了：格子屬性、碰撞重算，畫面重畫（64＋128＝物件增減，連切牆資料一起，FBORenderChunk.java:42-43）
local function redraw(obj)
    local sq = obj:getSquare()
    sq:RecalcProperties()
    sq:RecalcAllWithNeighbours(true)
    obj:invalidateRenderChunkLevel(192)
end

-- 載入時的白門：有記名、方向與第幾片都對得上，就原位換成本 MOD 的門片。closedSprite 沒有設定的方法，只能換一個新的物件；
-- 其餘狀態照搬（setLockedByKey 會連帶改 locked，所以 locked 最後設，IsoDoor.java:1830-1834）。在 chunk 登記碰撞與尋路之前
-- 換好（IsoChunk.java:3869、3899-3906），不經移除事件（那會把整座閘門當成被拆）。字串版的 IsoDoor 建構子不會隨機上鎖
-- （IsoDoor.java:664-709）
-- 帶著容器、元件或窗簾的（別的 MOD、沒有本 MOD 時改過的）留著白門：那些搬不過去，換掉就掉東西
local function putBack(old)
    local k, north, closed = laneOf(old)
    if not k or not ready[closed] or not instanceof(old, "IsoDoor") or old:getNorth() ~= north
        or IsoDoor.getGarageDoorIndex(old) ~= k then return end
    local sq, i, j, md = old:getSquare(), old:getObjectIndex(), old:getSpecialObjectIndex(), old:getModData()
    if i == -1 or j == -1 then return end
    if old:getContainerCount() > 0 or old:hasComponents() or old:HasCurtains() then
        KP.log(string.format("gate piece left as a white garage door at %d,%d,%d: something is attached to it", sq:getX(), sq:getY(), sq:getZ()))
        return
    end
    md[KEY] = closed
    local new = IsoDoor.new(getCell(), sq, closed, north)
    new:setOpen(old:IsOpen())
    new:changeSprite(new)
    new:setKeyId(old:getKeyId())
    new:setLockedByKey(old:isLockedByKey(), false)
    new:setLocked(old:isLocked())
    new:setHealth(old:getHealth())
    new:setModData(md)
    new:setName(old:getName())
    new:setAttachedAnimSprite(old:getAttachedAnimSprite())   -- 掛在門上的圖（別的 MOD）
    new:setCustomColor(old:getCustomColor())
    old:removeFromWorld()
    sq:getObjects():set(i, new)
    sq:getSpecialObjects():set(j, new)
    new:addToWorld()
    redraw(new)
    KP.Barrier.restored(new)
end

-- 記過位置的一格：有記名卻沒有圖名的物件換回來，補上它載入時該跑的回呼（Barrier.lua B.restored）；還有要記的物件就回 true。
-- 多格建築元件的腳本在沒有本 MOD 時也遺失了，留著每次載入都記錯誤（SpriteConfig.java:295-310），拿掉；閘門的一端本來就不靠它
-- （整座的物件由 Barrier.lua B.parts 找）。這時區塊已經登記過尋路與室內判定，要通知它們（Gates.lua setGarageOpen 同一套）。
-- shortcut: 遠處殭屍群用的地圖碰撞資料（MapCollisionData）Lua 通知不到，這一格要到下次載入才擋牠們；真有影響再找別的時機換
local function visit(x, y, z)
    local sq = getCell():getGridSquare(x, y, z)
    if not sq then return false end
    local objects, lost, any = sq:getObjects(), {}, false
    for i = 0, objects:size() - 1 do
        local o = objects:get(i)
        local tile = o:hasModData() and o:getModData()[KEY]
        if tile and not lane(tile) then
            any = true
            -- 退回舊版時可能沒有這張圖：不動它，升回來再換（查不到的 getSprite 給沒有圖名的空圖，IsoSpriteManager.java:75-81）
            if not o:getSprite():getName() and getSprite(tile):getName() then lost[#lost + 1] = o end
        end
    end
    if #lost == 0 then return any end
    IsoRegions.setPreviousFlags(sq)
    for _, o in ipairs(lost) do
        o:setSpriteFromName(o:getModData()[KEY])
        GameEntityFactory.RemoveComponentType(o, ComponentType.SpriteConfig)
        redraw(o)
    end
    sq:setSquareChanged()
    for _, o in ipairs(lost) do KP.Barrier.restored(o) end
    return true
end

-- 一個區塊的格子每次載入重看一遍，已經拆掉的就不再記。全部看完才換掉舊清單：中途出錯時清單還在，下次載入再試
Events.LoadChunk.Add(function(chunk)
    local places = ModData.get(PLACES)
    local sq = places and KP.ReaderPost.anySquare(chunk)
    if not sq then return end
    local c = chunkOf(sq)
    local list = places[c]
    if not list then return end
    local left
    for k, p in pairs(list) do
        if visit(p[1], p[2], p[3]) then
            left = left or {}
            left[k] = p
        end
    end
    places[c] = left
end)

-- 閘門自己的圖塊：門片（關與開）、兩端、收納段標記。二樓牆與讀頭由它們自己的載入回呼記名（Barrier.lua、ReaderPost.lua）
local tiles = {}
for i = 0, KP.BARRIER_PLACEHOLDER - 1 do
    local name = KP.BARRIER_TILESET .. "_" .. i
    if lane(name) or i % KP.BARRIER_MIRROR == 6 or i % KP.BARRIER_MIRROR == 7 then tiles[#tiles + 1] = name end
end
for ts, def in pairs(KP.MODEL_GATES) do
    local slots = { 0, 1, 2, SLOT.OPEN, SLOT.OPEN + 1, SLOT.OPEN + 2 }
    if def.ends then
        slots[#slots + 1] = SLOT.END_A
        slots[#slots + 1] = SLOT.END_B
    end
    if def.kind == "Slide" then slots[#slots + 1] = SLOT.STOW_HOST end
    for b = 0, #def.widths * #def.faces - 1 do
        for _, s in ipairs(slots) do tiles[#tiles + 1] = ts .. "_" .. (b * 64 + s) end
    end
end

-- 每次進世界圖塊表都重建（IsoWorld.java:1932、1997-2004），所以每次都改；區塊還沒開始載入。
-- setSpriteID 會連帶改「編號→圖」表（IsoSprite.java:187-193）：在自己的管理員上做，遊戲那份不動，更新前存的門照舊編號讀得到。
-- 開、關兩張一起改：存檔兩張都讀，只改到一張照樣存不了。白門不是同一片（遊戲改版動了圖塊）就不改報，那款照舊用自己的編號
Events.OnLoadedTileDefinitions.Add(function()
    local t0, n, lanes, own = getTimestampMs(), 0, 0, IsoSpriteManager.new()
    -- 這張圖在、而且是車庫門的第 d 片才回（查不到的 getSprite 給沒有圖名的空圖，IsoSpriteManager.java:75-81）
    local function door(name, d)
        local spr = getSprite(name)
        return spr:getName() and tonumber(spr:getProperties():get("GarageDoor")) == d and spr or nil
    end
    local function report(spr, white)
        own:AddSprite(spr:getName(), spr:getID())
        IsoSprite.setSpriteID(own, white:getID(), spr)
    end
    for _, name in ipairs(tiles) do
        local k, north, open = lane(name)
        if k and not open then
            local base, i = string.match(name, "^(.*_)(%d+)$")
            local shut, opened = door(name, k), door(base .. (tonumber(i) + 8), k + 3)
            local w = (north and 50 or 47) + k
            local whiteShut, whiteOpened = door(WHITE .. w, k), door(WHITE .. (w + 8), k + 3)
            lanes = lanes + 1
            ready[name] = shut and opened and true or nil
            if ready[name] and whiteShut and whiteOpened then
                report(shut, whiteShut)
                report(opened, whiteOpened)
                n = n + 1
            end
        end
    end
    KP.log(string.format("single player: %d of %d gate pieces saved as the white garage door (%d ms)", n, lanes, getTimestampMs() - t0))
end)

-- 同一張 sprite 同 priority 的回呼後來的會取代先來的（Lua/MapObjects.java:141-153）：5 BarrierAnim 與讀頭、6 Barrier、7 Fence
local whites = {}
for i = 48, 53 do
    whites[#whites + 1] = WHITE .. i
    whites[#whites + 1] = WHITE .. (i + 8)
end
MapObjects.OnLoadWithSprite(whites, putBack, 9)   -- 先於別的 MOD 對白色車庫門的處理（預設 5）；換掉後引擎就不再往下叫（:206-211）
MapObjects.OnLoadWithSprite(tiles, S.keep, 4)
