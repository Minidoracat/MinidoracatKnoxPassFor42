-- 門轉接器：判斷物件是不是 Knox Pass 能開的門、整組門有哪些片、怎麼開關與上鎖。
-- 原版兩種：IsoDoor（地圖上所有門、柵欄門、雙開門、車庫門）、IsoThumpable 且 isDoor()（玩家與多數 MOD 建造的門）。
-- 其他做法的 MOD 門由該 MOD 呼叫 KnoxPassAPI.registerGateAdapter 註冊，比對時排在原版之前。
-- 開關與上鎖只在伺服器（含 SP）呼叫；判斷與找錨點 client 也會用（右鍵選單）。
require "MinidoracatKnoxPass/Core"
require "MinidoracatKnoxPass/Watch"
local KP = MinidoracatKnoxPass

local G = {}
KP.Gates = G

local custom = {}

local function each(pieces, fn)
    for i = 1, #pieces do fn(pieces[i]) end
end

-- 雙開門第 2、3 片每次開關都會被刪掉、在別格重建（IsoDoor.java:2678-2745），整組資料一律綁第 1 片（沒有就第 4 片）
local function doubleAnchor(obj)
    return IsoDoor.getDoubleDoorObject(obj, 1) or IsoDoor.getDoubleDoorObject(obj, 4) or obj
end

local function doublePieces(anchor)
    local out = {}
    for i = 1, 4 do
        local p = IsoDoor.getDoubleDoorObject(anchor, i)
        if p then out[#out + 1] = p end
    end
    return out
end

-- 車庫門：第 1 片 → 中間片（index 2，可能多片）→ 最後一片（index 3），開關時不重建（IsoDoor.java:3035-3161）
local function garagePieces(anchor)
    local out = {}
    local p = IsoDoor.getGarageDoorFirst(anchor) or anchor
    while p and #out < 32 do
        out[#out + 1] = p
        p = IsoDoor.getGarageDoorNext(p)
    end
    return out
end

-- 車庫門關門前的擋車檢查：引擎的 isGarageDoorObstructed 是私有的（IsoDoor.java:3219-3280），照它的判斷重寫：
-- 任一片的格子上有車、而且同一台車也壓到門線另一側那格（N 向 y-1、W 向 x-1）才算擋住。
-- 不先查的話 ToggleDoor 會拒關，並對開關者播 Blocked 音、顯示 HaloNote（:1397-1400），Sensor 每次重試都洗一次畫面。
-- getVehicleContainer 只回該格第一台相交的車（IsoGridSquare.java:9830-9851），同格兩台車的情況不管
local function garageBlocked(anchor)
    local north = anchor:getNorth()
    for _, p in ipairs(garagePieces(anchor)) do
        local sq = p:getSquare()
        local v = sq and sq:getVehicleContainer()
        if v and v:isIntersectingSquare(sq:getX() - (north and 0 or 1), sq:getY() - (north and 1 or 0), sq:getZ()) then
            return true
        end
    end
    return false
end

local function isGarage(obj) return IsoDoor.getGarageDoorIndex(obj) ~= -1 end
local function isDouble(obj) return IsoDoor.getDoubleDoorIndex(obj) ~= -1 end

-- 空白鑰匙的 keyId 是 -1，會配到 keyId 為 -1 的上鎖門（ItemContainer.haveThisKeyId，ItemContainer.java:3290-3303；
-- Key.java:23）。上 Knox Pass 門鎖前替整組配一把沒人有的 keyId；已有 keyId 的門不動，玩家原本的鑰匙照用
local function ensureKeyId(pieces, setter)
    for i = 1, #pieces do
        if pieces[i]:getKeyId() ~= -1 then return end
    end
    local id = ZombRand(1, 100000000)
    each(pieces, function(p) setter(p, id) end)
end

-- ── IsoDoor ─────────────────────────────────────────────────────────────
-- 伺服器上 setLockedByKey 不會自動同步（IsoDoor.java:1832-1847），照 ISLockDoor.lua:50-72 手動 syncIsoObject。
-- Knox Pass 門鎖＝原版預留的 modData.CustomLock（IsoDoor.java:1305,1367：關著時沒有鑰匙的玩家打不開）＋鑰匙鎖。
-- CustomLock 只擋玩家。會開門的殭屍（認知 1）歸擁有牠的客戶端模擬，拍門與開門都在客戶端跑、只看客戶端那份 locked
-- （IsoDoor.java:1000-1004、1391-1394），開了再送 SyncIsoObject，伺服器照單全收。只設 CustomLock 的門被殭屍打開後，
-- 玩家又因 CustomLock 用手關不了（couldBeOpen，ISWorldObjectContextMenuLogic.java:2375-2380；2026-10-08 玩家回報：
-- 閘門被殭屍升起後放不下來）。鎖要用 lockedByKey：車庫門的 SyncIsoObject 在客戶端逐片 setLockedByKey(bLockedByKey)，
-- 連帶把 locked 蓋成同一個值（IsoDoor.java:1625-1636、1836-1839），只設 locked 的話客戶端看到的是沒鎖
-- （zombielock-mp 1008a 實踩）。
-- 上 Knox Pass 門鎖之前這扇門原本的鎖別記在帳本（rec.was，Sensor.lua S.lockKnox），伺服器平常只看帳本：門片 modData
-- 客戶端改得到（ObjectModDataPacket.java:50-72）。lock 把傳進來的 was 寫進每片的 KNOX_LOCKED（補哪種鎖看 keyed／knoxLock），
-- unlock／unlockKnox 照 was 還原，引擎清掉的鎖（有鑰匙的人開關）與有人試開時把 locked 補成的鑰匙鎖（IsoDoor.java:1343-1346）
-- 就不會被當成原本的鎖。
-- KNOX_LOCKED：上 Knox 門鎖時每片也記一份原本鎖別（true＝沒鎖、1＝只有 locked、2＝鑰匙鎖；帳本 version 1 只有前兩種），
-- 和 CustomLock 同一包送、跟門片同一個 chunk 存。只在帳本沒有記錄時讀（legacyWas：升級前的記錄、伺服器不正常結束時
-- 帳本還沒存、0.13.4 拆讀頭留下的門；Sensor.lua wasOf），解鎖時順手清掉。
-- 車庫門在 MP 回不到「只有 locked」：客戶端收到後鏈上其他片的鑰匙鎖由 true 變 false，setLockedByKey 會把 locked=false
-- 回送伺服器（IsoDoor.java:1840-1845），原版地圖車庫門解鑰匙鎖也一樣（zombielock-mp Z6）；一般門與 SP 照常還原
-- 引擎會在別的路徑清掉鎖（柵欄門有人試開、有鑰匙的人開關，IsoDoor.java:1331-1334、1376-1379），Sensor 每 5 秒補回（S.relock）；
-- 車庫門鏈要等鏈靜下來才補（Sensor.lua lockBack）
local KNOX_LOCKED = "KnoxPassLocked"

local function syncDoor(p) p:syncIsoObject(false, 0, nil, nil) end

-- 開關時同步的那一片（客戶端只有被同步的那片播 clip，IsoDoor.java:1612-1649）：掛 3D 模型的門（單臂閘門、模型門）是
-- 掛模型那片（KP.hostLane），原版車庫門與捲門照原版同步錨點。寬度用門的固定寬度，不用鏈的長度：伺服器那邊鏈可能因
-- chunk 沒載入被截短，兩邊會算出不同片；那片沒載入就退回錨點（沒有原生動畫，客戶端 BarrierAnim 補播）
local function syncPiece(pieces)
    local a = pieces[1]
    local mg = KP.modelGate(a)
    local width = mg and mg.width or (KP.barrierIndex(a) and 3)
    return width and pieces[KP.hostLane(width)] or a
end

-- 逐片同步鎖時，開關要同步的那一片排第一：客戶端收到第一包時照片段清單改其他片的鎖，值變了就把那片回送伺服器
-- （IsoDoor.java:1836-1846、IsoObject.java:887-889），伺服器把回送者記成那片的 lastPlayerOnlineId（:1572），之後
-- 開關同步那片都帶著這個 ID，所有客戶端對他 setNoCollision、在他身上播門聲（:1591-1620）。第一包的那片自己不會被回送
local function syncOrder(pieces)
    local first = syncPiece(pieces)
    local out = { first }
    for i = 1, #pieces do
        if pieces[i] ~= first then out[#out + 1] = pieces[i] end
    end
    return out
end

-- 車庫門鏈的開關：逐片做原版 toggleGarageDoorObject 除了清鎖以外的事（IsoDoor.java:3167-3189），鎖不動，
-- 再由一片同步一次（同 :3207-3209；客戶端照片段清單更新整條鏈、只有被同步的那片播 clip，:1612-1649）。
-- 同步哪一片見 syncPiece：模型掛在中間片的門同步那片，否則同步錨點。
-- 原版 toggle 逐片清鑰匙鎖（:3175），上鎖的門開一次、關好鎖回一次，鏈上的鎖就各翻一次；客戶端改到鏈上其他片的鎖時，
-- 會把那片當下的開關回送伺服器（:1625-1636、:1836-1846），伺服器照單全收、轉給其他附近客戶端（:1659-1670）。
-- 客戶端一卡，晚到的回送就把門翻回去，附近兩人以上時互相觸發（正式服 2026-10-11，0.3.0：九格閘門附近 4–5 條連線
-- 各 200–1914 包/秒，多數人斷線）。鎖不變，客戶端沒有片要改，就不回送。
-- 有人用手（E 鍵不查門鎖，IsoPlayer.java:4719-4724）關上開著的鏈時清鎖送 false，這時 Knox 再送 true（補鎖，或關門那包帶的鎖），
-- 兩個值同時在路上，附近兩個客戶端互相回送、各自翻轉不收斂（正式服 2026-11-27 兩層樓捲門）：鏈被清過鎖就等靜下來才補、
-- Knox 自動關門前門口要淨空（Sensor.lua lockBack、closeNow）。
-- 尋路用 setSquareChanged（IsoGridSquare.java:4719-4724，內含 toggle 呼叫的 PolygonalMap2.squareChanged，後者沒曝露給 Lua），
-- 它也通知室內判定（IsoRegions.squareChanged）：照原版放、拆東西（IsoGridSquare.java:5801、5837）先記下翻之前的位元，
-- 位元變了才重算這格。不先記的話，比的是上一個呼叫者留下的靜態值（IsoRegions.java:301-320），剛好相同就漏掉；
-- 位元沒變（模型門、閘門的車道片沒有牆屬性）也不會每片都重算、存檔並廣播給所有客戶端（IsoRegionWorker.java:242-262）。
-- 開關聲在錨點那格播（playServerSound 送給約 10 格內的人，LuaManager.java:3909-3911、GameServer.java:2158-2176）：
-- 原版靠封包裡的開關者 ID 在他身上播（IsoDoor.java:1590-1620）；這個 ID 由 ToggleDoorActual（:1316-1319）或客戶端回送
-- 那片時（:1572）寫入，所以逐片同步鎖要照 syncOrder 的順序，開關同步的那片才不會帶著某位玩家的 ID。
-- 不查擋車：呼叫端關門前先看 isBlocked（同 toggleGarageDoor，AGENTS.md 踩坑錄）
-- indoor＝這扇門勾了「算室內」（rec.indoor）：翻完才記位元，引擎看到位元沒變就不重算，紀錄留著勾選時寫的牆（G.syncRegions）
local function setGarageOpen(anchor, open, indoor)
    local pieces = garagePieces(anchor)
    for _, p in ipairs(pieces) do
        if p:IsOpen() ~= open then
            local sq = p:getSquare()
            if not indoor then IsoRegions.setPreviousFlags(sq) end
            p:ToggleDoorSilent()
            sq:RecalcAllWithNeighbours(true)
            if indoor then IsoRegions.setPreviousFlags(sq) end
            sq:setSquareChanged()
            p:invalidateRenderChunkLevel(256)
        end
    end
    local sound = anchor:getSoundPrefix() .. (open and "Open" or "Close")
    if isServer() then
        syncDoor(syncPiece(pieces))
        playServerSound(sound, anchor:getSquare())
    else
        anchor:getSquare():playSound(sound)
    end
end

-- ── 室內判定（IsoRegions）────────────────────────────────────────────────
-- 自建屋算不算室內看引擎的 IsoRegions（封閉且每格有屋頂才是 isPlayerRoom，IsoWorldRegion.java:146-158；MP 體溫在伺服器算）。
-- 每格的牆位元只在有人呼叫 IsoRegions.squareChanged 時重算，原版開關門都不呼叫：右鍵選單（ISOpenCloseDoor:complete →
-- ToggleDoor → toggleGarageDoor，IsoDoor.java:1396-1404、3167-3189）、客戶端送來的 SyncIsoObject（會開門的殭屍，:1646-1648）。
-- 原版車庫門片（walls_garage_01）關著有牆屬性、開著沒有，這些路徑開關後判定就停在舊狀態，重開服也不會更正
-- （區塊只在第一次載入時讀，IsoRegionWorker.readSurroundingChunks）。
-- 位元照 IsoRegions.calculateSquareFlags（IsoRegions.java:322-349；它是 protected，Lua 叫不到）
local function regionFlags(sq)
    local f = sq:has(IsoFlagType.solidfloor) and 16 or 0
    if sq:has(IsoFlagType.cutN) or sq:has(IsoObjectType.doorFrN) then
        f = f + ((sq:has(IsoFlagType.WindowN) or sq:has(IsoFlagType.windowN) or sq:has(IsoFlagType.DoorWallN)) and 5 or 1)
    end
    if not sq:has(IsoFlagType.WallSE) and (sq:has(IsoFlagType.cutW) or sq:has(IsoObjectType.doorFrW)) then
        f = f + ((sq:has(IsoFlagType.WindowW) or sq:has(IsoFlagType.windowW) or sq:has(IsoFlagType.DoorWallW)) and 10 or 2)
    end
    if sq:HasStairsNorth() or sq:HasStairsWest() then f = f + 32 end
    return f
end

-- 伺服器：一格現在該有的位元和引擎記著的（getSquareFlags，沒有資料回 -1）不同，才重算那一格。
-- 重算一格會存檔並把整塊區域資料廣播給所有客戶端（IsoRegionWorker.java:242-262），所以只在對不上時呼叫。
-- squareChanged 只在位元和靜態 previousFlags 不同時排工作，setPreviousFlags(nil) 把它歸 0（calculateSquareFlags(null)＝0）
-- ponytail: 位元 0 的格（沒地板、門片開著）排不進去、維持原狀；真遇到再找別的方法讓 previousFlags 不等於 0
-- 地下室（z < 0）不在室內判定裡：getSquareFlags 拿 z 當陣列索引，負數丟 ArrayIndexOutOfBoundsException（DataRoot.java:400、
-- DataChunk.java:124-126），引擎自己的 squareChanged 也略過（IsoRegionWorker.java:379）。不擋的話每 5 秒的巡檢替每一片門
-- 記一大段錯誤（例外不中斷 Lua：MethodCaller.java:34-49 接住、記錯誤、回 nil，巡檢的其他工作照做）
local function syncSquare(sq)
    if sq:getZ() < 0 then return end
    local stored = IsoRegions.getSquareFlags(sq:getX(), sq:getY(), sq:getZ())
    if stored ~= -1 and stored ~= regionFlags(sq) then
        IsoRegions.setPreviousFlags(nil)
        IsoRegions.squareChanged(sq)
    end
end

-- 「算室內」的門片：先替那一格補上門線的牆旗標（cutN／cutW，calculateSquareFlags 認它），核對完拿掉。squareChanged 當下就算好
-- 位元交給背景工作（IsoRegions.java:309-317），拿掉後紀錄照樣是牆。只動這一格合併後的屬性（IsoGridSquare.getProperties），
-- 碰撞與尋路不看室內紀錄、這段期間也不重算；原本就有的旗標（關著的原版車庫門、玩家在門線蓋的牆）不拿
local function syncSquareAsWall(piece, sq)
    local props = sq:getProperties()
    local flag = piece:getNorth() and IsoFlagType.cutN or IsoFlagType.cutW
    local had = props:has(flag)
    if not had then props:set(flag) end
    syncSquare(sq)
    if not had then props:unset(flag) end
end

-- indoor＝這扇門勾了「算室內」（rec.indoor）：門開著也照牆核對
function G.syncRegions(pieces, indoor)
    for i = 1, #pieces do
        local p = pieces[i]
        local sq = p:getSquare()
        if sq then
            if indoor then syncSquareAsWall(p, sq) else syncSquare(sq) end
        end
    end
end

-- 現在整扇門最高的鎖別（2 鑰匙鎖、1 只有 locked、0 沒鎖）：上 Knox 門鎖前先記進帳本（Sensor.lua S.lockKnox）
local function lockState(anchor, pieces)
    local st = 0
    each(pieces, function(p)
        if p:isLockedByKey() then st = 2 elseif p:isLocked() and st == 0 then st = 1 end
    end)
    return st
end

local doorAdapter = {
    id = "vanilla.IsoDoor",
    match = function(obj) return instanceof(obj, "IsoDoor") end,
    anchor = function(obj)
        if isGarage(obj) then return IsoDoor.getGarageDoorFirst(obj) or obj end
        if isDouble(obj) then return doubleAnchor(obj) end
        return obj
    end,
    pieces = function(anchor)
        if isGarage(anchor) then return garagePieces(anchor) end
        if isDouble(anchor) then return doublePieces(anchor) end
        return { anchor }
    end,
    kind = function(anchor)
        if isGarage(anchor) then return KP.gateKind(anchor) or "Garage" end
        if isDouble(anchor) then return "Double" end
        return "Door"
    end,
    isOpen = function(anchor) return anchor:IsOpen() end,
    -- ToggleDoor 必須傳真的 IsoPlayer：IsoDoor 傳 nil 什麼都不做（IsoDoor.java:1315）。車庫門鏈不經 ToggleDoor（setGarageOpen）
    setOpen = function(anchor, open, player, indoor)
        if anchor:IsOpen() ~= open then
            if isGarage(anchor) then setGarageOpen(anchor, open, indoor) else anchor:ToggleDoor(player) end
        end
        return anchor:IsOpen() == open
    end,
    isBlocked = function(anchor)
        if isDouble(anchor) then return IsoDoor.isDoubleDoorObstructed(anchor) end
        if isGarage(anchor) then return garageBlocked(anchor) end
        return anchor:isObstructed()
    end,
    -- 開門前解除整組的鑰匙鎖與 Knox Pass 門鎖，回傳原本的鎖別（關好後照原樣鎖回）：
    -- 2＝鑰匙鎖；1＝只有 locked。locked 也要清：ToggleDoorActual 會把「locked 且有 keyId」補成 lockedByKey
    -- （IsoDoor.java:1343-1346）。was＝帳本記的原本鎖別（上了 Knox 門鎖才有）：有就照它回，門片上的鑰匙鎖是 Knox 補的。
    -- 車庫門鏈不解：開關不經 ToggleDoor（setGarageOpen），鎖整段保持原樣，客戶端才不回送
    unlock = function(anchor, pieces, was)
        if isGarage(anchor) then return nil end
        local had = nil
        each(pieces, function(p)
            if p:isLockedByKey() then had = 2 elseif p:isLocked() and had == nil then had = 1 end
            p:setLocked(false)
            p:setLockedByKey(false)
            syncDoor(p)
            local md = p:getModData()
            if md.CustomLock ~= nil or md[KNOX_LOCKED] ~= nil then
                md.CustomLock, md[KNOX_LOCKED] = nil, nil
                p:transmitModData()
            end
        end)
        if was == nil then return had end   -- 沒上 Knox 門鎖：門片上的就是原本的鎖
        return was ~= 0 and was or nil, true   -- 第二個值＝Knox 門鎖也解了，帳本的 was 要清（Sensor.lua S.open）
    end,
    -- 先還原原本的鎖（keyed），再上 Knox Pass 門鎖：不是鑰匙鎖的片補上鑰匙鎖，CustomLock 與 KNOX_LOCKED（was，帳本記的原本鎖別）
    -- 同一包送。只在狀態真的變了才傳送與同步：Sensor 每 5 秒對關著的上鎖門呼叫一次（S.relock）
    lock = function(anchor, pieces, knoxLock, keyed, was)
        if knoxLock then
            -- 先沿用建築的 keyId（IsoDoor.java:2195-2221），房屋門上原本的鑰匙才不會失效
            each(pieces, function(p) p:checkKeyId() end)
            ensureKeyId(pieces, function(p, id) p:setKeyId(id) end)
        end
        local own = was == 0 and true or was
        each(syncOrder(pieces), function(p)
            local md, changed, tx = p:getModData(), false, false
            if keyed == 2 and not p:isLockedByKey() then
                p:setLockedByKey(true)
                changed = true
            elseif keyed == 1 and not p:isLocked() then
                p:setLocked(true)
                changed = true
            end
            if knoxLock then
                if md.CustomLock ~= true or md[KNOX_LOCKED] ~= own then md.CustomLock, md[KNOX_LOCKED], tx = true, own, true end
                if not p:isLockedByKey() then
                    p:setLockedByKey(true)
                    changed = true
                end
            end
            if tx then p:transmitModData() end
            if changed then syncDoor(p) end
        end)
    end,
    -- 只拿掉 Knox Pass 門鎖（擁有者關閉門鎖、拆讀頭）：照帳本記的原本鎖別（was）還原。原本是鑰匙鎖：Knox 補的就是它，留著；
    -- 被有鑰匙的人開關清掉的（IsoDoor.java:1376-1379）關著的片鎖回。車庫門鏈不補：被人按 E 關門清掉鎖時，清鎖那包還在
    -- 客戶端之間回送，這時送 true 會互相翻轉（Sensor.lua lockBack）。門片已是還原後的鎖別就不同步：九格捲門每片一包，又帶整條鏈
    unlockKnox = function(anchor, pieces, was)
        local relock = was == 2 and not isGarage(anchor)
        each(syncOrder(pieces), function(p)
            if (was == 0 or was == 1) and (p:isLockedByKey() or p:isLocked() ~= (was == 1)) then
                p:setLockedByKey(false)   -- 連帶清 locked（IsoDoor.java:1836-1839）
                if was == 1 then p:setLocked(true) end
                syncDoor(p)
            elseif relock and not p:isLockedByKey() and not p:IsOpen() then
                p:setLockedByKey(true)
                syncDoor(p)
            end
            local md = p:getModData()
            if md.CustomLock ~= nil or md[KNOX_LOCKED] ~= nil then
                md.CustomLock, md[KNOX_LOCKED] = nil, nil
                p:transmitModData()
            end
        end)
    end,
    -- 帳本 version 1 的記錄：原本的鎖別還在每片的 modData（沒記的片照門片上的鎖）。只在搬進帳本時讀一次（Sensor.lua wasOf）。
    -- 門上現在沒有 Knox 門鎖（Knox 開著的非車庫門：開門時已清掉，原本的鎖在 rec.keyed）回 nil，關好後 lock 重新記
    legacyWas = function(anchor, pieces)
        local was = nil
        each(pieces, function(p)
            local md = p:getModData()
            if md.CustomLock == true or md[KNOX_LOCKED] ~= nil then was = 0 end
        end)
        if was == nil then return nil end
        each(pieces, function(p)
            local own = p:getModData()[KNOX_LOCKED]
            if own == nil then own = p:isLockedByKey() and 2 or p:isLocked() and 1 or 0 elseif own ~= 1 and own ~= 2 then own = 0 end
            if own > was then was = own end
        end)
        return was
    end,
    -- 車庫門鏈每片一個字元：開著＋1、鑰匙鎖＋2、Knox Pass 門鎖（CustomLock）＋4（整條關著、上了 Knox 門鎖＝全 "6"）；
    -- 不是車庫門鏈回 nil（Sensor.lua lockBack）
    chainState = function(anchor, pieces)
        if not isGarage(anchor) then return nil end
        local out = {}
        for i = 1, #pieces do
            local p = pieces[i]
            out[i] = tostring((p:IsOpen() and 1 or 0) + (p:isLockedByKey() and 2 or 0)
                + (p:getModData().CustomLock == true and 4 or 0))
        end
        return table.concat(out)
    end,
    lockState = lockState,
}

-- ── IsoThumpable（玩家建造的門）─────────────────────────────────────────
-- 鎖只在開門者站在室外格、身上沒有鑰匙時生效（IsoThumpable.java:1273-1289），Knox Pass 門鎖就用 lockedByKey；
-- 擁有對應鑰匙的人照樣能用手開。引擎不支援 IsoThumpable 車庫門（IsoDoor.java:3192-3203），不接手

local thumpAdapter = {
    id = "vanilla.IsoThumpable",
    match = function(obj)
        return instanceof(obj, "IsoThumpable") and obj:isDoor() and not isGarage(obj)
    end,
    anchor = function(obj)
        if isDouble(obj) then return doubleAnchor(obj) end
        return obj
    end,
    pieces = function(anchor)
        if isDouble(anchor) then return doublePieces(anchor) end
        return { anchor }
    end,
    kind = function(anchor)
        if isDouble(anchor) then return "Double" end
        return "Door"
    end,
    isOpen = function(anchor) return anchor:IsOpen() end,
    -- chr 為 nil 會在狀態翻轉後、同步前 NPE（IsoThumpable.java:1312,1325,1328）
    setOpen = function(anchor, open, player)
        if anchor:IsOpen() ~= open then anchor:ToggleDoor(player) end
        return anchor:IsOpen() == open
    end,
    isBlocked = function(anchor)
        if isDouble(anchor) then return IsoDoor.isDoubleDoorObstructed(anchor) end
        return anchor:isObstructed()
    end,
    -- 鎖要用 SyncIsoObject 送：syncIsoThumpable 的封包只帶 lockedByCode、掛鎖與 keyId（SyncThumpablePacket.java:22-62），客戶端
    -- 收不到 locked／lockedByKey（IsoThumpable.java:1832-1848、:1851-1871），照自己那份沒鎖的狀態用手就開得了、再同步給伺服器。
    -- 原版鎖門對兩種門都用 syncIsoObject（ISLockDoor.lua:50-63）
    -- was＝帳本記的上 Knox 門鎖前鎖別（Sensor.lua wasOf）：不是 nil 時門上的鑰匙鎖含 Knox 門鎖，只傳回原本只有 locked（1）。
    -- 原本的鑰匙鎖不傳回：拿掉 Knox 門鎖（關門鎖、拆讀頭）一律解鎖，開著或關著時拿都一樣（unlockKnox）
    unlock = function(anchor, pieces, was)
        local had = nil
        each(pieces, function(p)
            if p:isLockedByKey() then had = 2 elseif p:isLocked() and had == nil then had = 1 end
            p:setIsLocked(false)
            p:setLockedByKey(false)
            p:syncIsoObject(false, 0, nil, nil)
        end)
        if was == nil then return had end
        return was == 1 and 1 or nil, true
    end,
    -- 已經是該鎖別就不動（Sensor 每 5 秒對關著的上鎖門呼叫一次，S.relock）
    lock = function(anchor, pieces, knoxLock, keyed)
        if knoxLock then
            ensureKeyId(pieces, function(p, id) p:setKeyId(id, true) end)
        end
        each(pieces, function(p)
            if knoxLock or keyed == 2 then
                if p:isLockedByKey() then return end
                p:setLockedByKey(true)
            elseif keyed == 1 then
                if p:isLocked() then return end
                p:setIsLocked(true)
            else
                return
            end
            p:syncIsoObject(false, 0, nil, nil)
        end)
    end,
    -- 玩家建造的門只有一種鎖，Knox Pass 門鎖就是鑰匙鎖：關閉門鎖就拿掉鑰匙鎖，原本是鑰匙鎖也拿（同 0.13.4；
    -- 舊版留下的鑰匙鎖也靠這樣拿掉，留著的話 keyId 是 Knox 配的、沒人有鑰匙）。原本只有 locked 的照 was 鎖回 locked
    unlockKnox = function(anchor, pieces, was)
        local lock1 = was == 1
        each(pieces, function(p)
            if not p:isLockedByKey() and p:isLocked() == lock1 then return end
            p:setLockedByKey(false)
            p:setIsLocked(lock1)
            p:syncIsoObject(false, 0, nil, nil)
        end)
    end,
    -- 帳本 version 1 的記錄：舊版關門鎖一律解鎖，門上有鑰匙鎖（舊版的 Knox 門鎖）就當成原本沒鎖；沒有就是現在沒套
    -- Knox 門鎖（門開著時才開門鎖、被人用手開過），回 nil 讓 lock 重新記。套著 Knox 門鎖時不能回 nil：unlock 會把它當成原本的鎖
    legacyWas = function(anchor, pieces)
        local on = false
        each(pieces, function(p) if p:isLockedByKey() then on = true end end)
        return on and 0 or nil
    end,
    lockState = lockState,
}

-- ── 查詢 ────────────────────────────────────────────────────────────────

-- 其他 MOD 的 callback 出錯時每個 callback 只記一次 log：Sensor 每 5 秒會再呼叫
local failed = {}
local function call(adapter, name, ...)
    local fn = adapter[name]
    if not fn then return false, nil end
    local ok, a, b = pcall(fn, ...)
    if not ok and not failed[fn] then
        failed[fn] = true
        KP.log("adapter " .. tostring(adapter.id) .. " " .. name .. " failed: " .. tostring(a))
    end
    return ok, a, b
end

function G.adapterFor(obj)
    if not obj then return nil end
    for i = 1, #custom do
        local ok, yes = pcall(custom[i].match, obj)
        if ok and yes then return custom[i] end
    end
    if doorAdapter.match(obj) then return doorAdapter end
    if thumpAdapter.match(obj) then return thumpAdapter end
    return nil
end

-- 回傳 adapter, anchor；不是門回 nil
function G.resolve(obj)
    local adapter = G.adapterFor(obj)
    if not adapter then return nil end
    local ok, anchor = pcall(adapter.anchor, obj)
    if not ok or not anchor or not anchor:getSquare() then return nil end
    return adapter, anchor
end

function G.byId(id)
    if id == doorAdapter.id then return doorAdapter end
    if id == thumpAdapter.id then return thumpAdapter end
    for i = 1, #custom do
        if custom[i].id == id then return custom[i] end
    end
    return nil
end

-- 帳本的鍵：錨點格座標＋朝向（同一格可能同時有北側與西側兩扇門）
function G.key(anchor)
    local sq = anchor:getSquare()
    local side = ""
    if anchor.getNorth then side = anchor:getNorth() and "N" or "W" end
    return sq:getX() .. "," .. sq:getY() .. "," .. sq:getZ() .. side
end

function G.pieces(adapter, anchor)
    local ok, pieces = call(adapter, "pieces", anchor)
    if ok and type(pieces) == "table" and #pieces > 0 then return pieces end
    return { anchor }
end

function G.kind(adapter, anchor)
    local ok, kind = call(adapter, "kind", anchor)
    if ok and type(kind) == "string" then return kind end
    return "Mod"
end

function G.isOpen(adapter, anchor)
    local ok, open = call(adapter, "isOpen", anchor)
    return ok and open == true
end

-- indoor＝這扇門勾了「算室內」（rec.indoor，4 版起傳給 adapter）：原版車庫門鏈開關時紀錄留著牆；
-- 其他 MOD 的 adapter 不理也沒關係，Sensor 每 5 秒的核對會補回
function G.setOpen(adapter, anchor, open, player, indoor)
    local ok, done = call(adapter, "setOpen", anchor, open, player, indoor)
    return ok and done == true
end

function G.isBlocked(adapter, anchor)
    local ok, blocked = call(adapter, "isBlocked", anchor)
    return ok and blocked == true
end

function G.supportsLock(adapter)
    return adapter.unlock ~= nil and adapter.lock ~= nil and adapter.unlockKnox ~= nil
end

-- Knox Pass 自己的 adapter（原版門、玩家建造的門）：門片怎麼排是知道的（Sensor.lua whole）
function G.builtin(adapter)
    return adapter == doorAdapter or adapter == thumpAdapter
end

-- 「算室內」（rec.indoor）：原版車庫門鏈（地圖車庫門、捲門、模型門、閘門）開著也記成牆，回 "yes"。
-- 每片都在門框裡的門開著也算牆（doorFrN／doorFrW，IsoRegions.java:329-341），回 "framed"；其他門（柵欄門、MOD 的門）回 "no"。
-- 地下室的門也回 "no"：引擎不記負樓層的室內判定，核對整個略過（syncSquare），勾了也沒作用
function G.indoorSupport(adapter, anchor)
    local at = anchor:getSquare()
    if at and at:getZ() < 0 then return "no" end
    if adapter == doorAdapter and isGarage(anchor) then return "yes" end
    for _, p in ipairs(G.pieces(adapter, anchor)) do
        local sq = p:getSquare()
        local north = p.getNorth and p:getNorth()
        if not (sq and sq:has(north and IsoObjectType.doorFrN or IsoObjectType.doorFrW)) then return "no" end
    end
    return "framed"
end

-- 回傳原本的鎖別（關好後原封不動傳回 lock；會存進帳本，只收純量）, Knox 門鎖也解了沒有。
-- was＝帳本記的上 Knox 門鎖前的鎖別（Sensor.lua wasOf）；其他 MOD 的 adapter 不理它、不回第二個值
function G.unlock(adapter, anchor, pieces, was)
    local ok, got, cleared = call(adapter, "unlock", anchor, pieces, was)
    if not ok then return nil end
    if type(got) == "number" or type(got) == "string" or got == true then return got, cleared == true end
    return nil, cleared == true
end

-- 補鎖：keyed＝原本的鎖別（unlock 當初的回傳值），knoxLock＝也上 Knox 門鎖，was＝帳本記的原本鎖別（Sensor.lua S.lockKnox）。
-- 回傳有沒有成功（其他 MOD 的 adapter 出錯回 false）
function G.lock(adapter, anchor, pieces, knoxLock, keyed, was)
    return (call(adapter, "lock", anchor, pieces, knoxLock == true, keyed, was))
end

-- 現在整扇門最高的鎖別（2 鑰匙鎖、1 只有 locked、0 沒鎖），上 Knox 門鎖前先記（Sensor.lua S.lockKnox）。
-- 其他 MOD 的 adapter 沒提供回 0，出錯回 nil
function G.lockState(adapter, anchor, pieces)
    if not adapter.lockState then return 0 end
    local ok, st = call(adapter, "lockState", anchor, pieces)
    if not ok then return nil end
    return (st == 1 or st == 2) and st or 0
end

-- 門片帶著 Knox 門鎖與原本鎖別的記號（doorAdapter.lock 寫的）。帳本沒有記錄時才用（Sensor.lua wasOf）；
-- 只有 CustomLock、沒有記號的是原版管理員選單鎖的（AdminContextMenu.lua:225-232），不算
function G.stale(adapter, pieces)
    if adapter ~= doorAdapter then return false end
    for i = 1, #pieces do
        local md = pieces[i]:getModData()
        if md.CustomLock == true and md[KNOX_LOCKED] ~= nil then return true end
    end
    return false
end

-- 回傳有沒有成功（其他 MOD 的 adapter 出錯回 false）
function G.unlockKnox(adapter, anchor, pieces, was)
    return (call(adapter, "unlockKnox", anchor, pieces, was))
end

-- 帳本 version 1 記錄搬進帳本時用（doorAdapter.legacyWas）。其他 MOD 的 adapter 沒有這個 callback：會搬的記錄門上都有
-- Knox 門鎖（Ledger.lua 只標門鎖開著或待拿的），回 0（原本的鎖別不明，舊契約的 unlockKnox 不看 was），S.unlockKnox 才會去拿
function G.legacyWas(adapter, anchor, pieces)
    if not adapter.legacyWas then return 0 end
    local ok, was = call(adapter, "legacyWas", anchor, pieces)
    return ok and (was == 0 or was == 1 or was == 2) and was or nil
end

-- 車庫門鏈的狀態簽章（doorAdapter.chainState）；其他門與其他 MOD 的 adapter 回 nil
function G.chainState(adapter, anchor, pieces)
    local ok, sig = call(adapter, "chainState", anchor, pieces)
    if ok and type(sig) == "string" then return sig end
    return nil
end

-- 整組門的中心（算感應距離用）
function G.center(pieces)
    local x, y = 0, 0
    for i = 1, #pieces do
        local sq = pieces[i]:getSquare()
        x = x + sq:getX() + 0.5
        y = y + sq:getY() + 0.5
    end
    return x / #pieces, y / #pieces
end

function G.powered(pieces)
    for i = 1, #pieces do
        if KP.squarePowered(pieces[i]:getSquare()) then return true end
    end
    return false
end

-- 伺服器：依帳本記錄找回錨點。回傳 adapter, anchor, square；
-- 格子沒載入回 nil；格子載入了但門不在（被拆、被搬走）回 false
function G.findAt(rec)
    local sq = getCell():getGridSquare(rec.x, rec.y, rec.z)
    if not sq then return nil end
    local objects = sq:getObjects()
    for i = 0, objects:size() - 1 do
        local obj = objects:get(i)
        local adapter, anchor = G.resolve(obj)
        if adapter and anchor == obj and G.key(obj) == rec.key then return adapter, obj, sq end
    end
    return false, nil, sq
end

-- 公開給其他 MOD：註冊自己的門。必填 id、match、anchor、isOpen、setOpen(anchor, open, player, indoor)
-- （indoor 是 4 版加的，可以不理）；選填 pieces、kind、isBlocked；門鎖三個都提供才算支援：
--   unlock(anchor, pieces, was)→原本的鎖別（純量，沒鎖回 nil）[, cleared]：開門前解鎖。was＝帳本記的上 Knox 門鎖前鎖別
--     （2／1／0；nil＝沒上 Knox 門鎖）；願意接手的 adapter 回 was 當原本的鎖別，並回第二個值 true（Knox 門鎖也解了，帳本清掉 was）
--   lock(anchor, pieces, knoxLock, keyed, was)：keyed 是 unlock 當初的回傳值；was 是帳本記的原本鎖別，可以不理
--   unlockKnox(anchor, pieces, was)：只拿掉 Knox 門鎖，照 was 還原
-- 選填 lockState(anchor, pieces)→現在的鎖別 2／1／0：上 Knox 門鎖前先問一次記進帳本，沒提供當 0（原本沒鎖）。
-- 選填 legacyWas(anchor, pieces)→2／1／0：帳本 version 1 時 Knox 門鎖開著的門，上 Knox 門鎖前的鎖別（升級時搬進帳本），沒提供當 0。
-- 舊的 adapter 不理 was、沒有 lockState、legacyWas 也照舊能用
-- VERSION 4：讀頭的「算室內」開關（家族 Safehouse 的室內檢查看這個版本決定提不提）
KnoxPassAPI = KnoxPassAPI or {}
KnoxPassAPI.VERSION = 4

function KnoxPassAPI.registerGateAdapter(adapter)
    if type(adapter) ~= "table" or type(adapter.id) ~= "string" then return false, "id" end
    for _, name in ipairs({ "match", "anchor", "isOpen", "setOpen" }) do
        if type(adapter[name]) ~= "function" then return false, name end
    end
    for i = 1, #custom do
        if custom[i].id == adapter.id then
            custom[i] = adapter
            return true
        end
    end
    custom[#custom + 1] = adapter
    KP.log("gate adapter registered: " .. adapter.id)
    return true
end

-- 家族 AutoDrive 正在替這位本機玩家開車（MinidoracatAutoDriveFor42 client/MDAD_Driver.lua `Drive.isActive(playerNum)`
-- ＝有自駕 session 或行程準備中）。沒裝 AutoDrive、在伺服器上（MDAD.Drive 只在客戶端）或對方出錯就當自己開
function KP.autoDriveActive(playerNum)
    local drive = type(MDAD) == "table" and MDAD.Drive
    local fn = type(drive) == "table" and drive.isActive
    if type(fn) ~= "function" then return false end
    local ok, yes = pcall(fn, playerNum)
    return ok and yes == true
end

-- 公開給其他 MOD（家族 AutoDrive 用）：obj 是一扇 Knox Pass 大門的任一片、而且 Knox Pass 會替這台車開它時回 true。
-- 條件：車上裝著有電的感應盒、這顆感應盒登記在這扇門（伺服器推送的清單，Sensor.lua pushPasses），或駕駛是本機玩家、
-- 戴著有作用的地圖手錶模組、這顆模組登記在這扇門（任何一台車都算，Sensor.lua scanDriver 同一份規則）；
-- 門需要供電時有電或讀頭的汽車電瓶夠開一次（KP.squarePowered 在客戶端可用：發電機看區塊資料、電網看沙盒，IsoGridSquare.java:9654,11756）。
-- 是預告不是保證：伺服器仍可能開不了（門片擺動範圍被擋、剛斷電、延遲），呼叫端要能在門前停住。
-- 裝了讀頭的門不會開時，第二個回傳值是原因代碼（whyText 轉成玩家語言）：NoTag、NotRegistered、TagEmpty、NoPower，
-- 模組登記了這扇門但手錶沒作用（沒戴、沒電、槽位失效）時是 WatchOff，開門方式是「閃一下大燈才開」、而且不是 AutoDrive
-- 在開時是 NeedFlash（伺服器替 AutoDrive 自駕照開；自己開的閃了燈也開，這裡不追蹤閃燈）。
-- 一般門、或還沒收到這顆感應盒的推送（剛上車、剛換感應盒）時不帶原因，免得把「還不知道」說成「沒登記」。
-- 在 MP 客戶端與單機有效；專用伺服器沒有推送清單，一律 false。每次呼叫配置一個短字串與一個小 table
function KnoxPassAPI.willOpenFor(vehicle, obj)
    if not vehicle or not obj then return false end
    local adapter, anchor = G.resolve(obj)
    if not adapter then return false end
    local reader = anchor:hasModData() and anchor:getModData()[KP.MARKER_OWNER] ~= nil
    local passes, key = KP.passes, G.key(anchor)
    local driver = vehicle:getDriver()
    if isClient() and driver and driver:isLocalPlayer() and driver:getPlayerNum() ~= 0 then return false end
    local mine = passes and passes.modKeys and passes.modKeys[key] and driver and driver:isLocalPlayer()
    if not (mine and KP.watchActive(driver)) then
        local tag = KP.vehicleTag(vehicle)
        if not tag then return false, mine and "WatchOff" or (reader and "NoTag" or nil) end
        if not passes or tag:getID() ~= passes.tag then return false end
        if not (passes.keys and passes.keys[key]) then
            return false, mine and "WatchOff" or (reader and "NotRegistered" or nil)
        end
        if KP.charge(tag) <= 0 then return false, "TagEmpty" end
    end
    -- 讀頭的汽車電瓶夠開一次（錨點標記，Server.lua mark／Sensor.lua markBattery）也算有電
    if KP.sandbox("RequirePower") == true and not (reader and anchor:getModData()[KP.MARKER_BATTERY] == true)
        and not G.powered(G.pieces(adapter, anchor)) then
        return false, "NoPower"
    end
    if reader and anchor:getModData()[KP.MARKER_TRIGGER] == "flash"
        and not (driver and driver:isLocalPlayer() and KP.autoDriveActive(driver:getPlayerNum())) then
        return false, "NeedFlash"
    end
    return true
end

-- 原因代碼 → 玩家語言的一句說明（willOpenFor 的第二個回傳值、伺服器拒絕的 why 共用）；不認得的代碼回通用說法。
-- NeedFlash 帶入切大燈的鍵（KP.headlightKeyName：客戶端才有按鍵設定）
function KnoxPassAPI.whyText(why)
    local key = "IGUI_KnoxPass_Why_" .. tostring(why)
    local text = why == "NeedFlash" and getText(key, KP.headlightKeyName()) or getText(key)
    if text == key then text = getText("IGUI_KnoxPass_Why_Error") end -- getText 找不到鍵回鍵本身
    return text
end
