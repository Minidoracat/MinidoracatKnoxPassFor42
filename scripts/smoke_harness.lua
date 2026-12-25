--[[
煙霧測試：用假的 PZ 全域載入**真正的** MOD Lua（shared Core/Gates/Parts/ShootThrough、server Ledger/Sensor/Server；不載 client），
跑行為情境並斷言結果。

    lua scripts/smoke_harness.lua        （repo 根目錄執行；標準 Lua 5.3 以上：drainable mock 用 string.pack）

為什麼需要（兩類 luac -p 抓不到的錯誤，皆為正式服實際事故）：
- 改函式簽章漏改呼叫點：語法完全合法，要等該路徑真的執行才炸
- 邏輯回歸：安全把關（範圍／阻隔／保護規則）被改壞時，「執行到並斷言」是唯一防線

限制（必須誠實面對）：這是標準 Lua，不是遊戲的 Kahlua。
- 標準 Lua 有 next/xpcall，Kahlua 沒有——本 harness **測不出**誤用，
  那由 scripts/verify_mod.py 的靜態掃描負責（發版前兩者都要跑）
- Kahlua 專屬行為（table.sort 遞迴深度、Java instance field 不暴露、rawget 呼叫形式、
  每個 table 都是 LinkedHashMap 的記憶體成本）只能靠反編譯查證與實機測試

假引擎的語意出處（42.22.2 反編譯，D=IsoDoor.java、T=IsoThumpable.java）：
- IsoDoor.ToggleDoor(nil) 什麼都不做（D:1315）；IsoThumpable.ToggleDoor(nil) 翻轉後 NPE、不 sync（T:1312,1325）
- 關著且 lockedByKey 或 modData.CustomLock==true、身上沒有對應 keyId 的鑰匙 → 拒開（D:1366-1374）；
  locked 但沒鑰匙也拒開（D:1392）；成功開關清 locked/lockedByKey（D:1414-1417、T:1322-1323）；
  可跨越的柵欄門強制解 locked/lockedByKey、不碰 CustomLock（D:1331-1334）
- 被擋（isObstructed／isDoubleDoorObstructed）就不翻（D:1411,1446、T:1303,1315）
- 雙開門第 2、3 片每次開關都刪掉重建：IsoDoor 新物件沒 modData、只帶 keyId；IsoThumpable 共用同一份 modData（D:2681-2749）
- setLockedByKey 在 server 不自動 sync（D:1832-1847、T:2445-2460）——用 client 視角 _view 證明 MOD 有手動同步
- IsoThumpable.setKeyId(id, doNetwork=false) 根本不改值（T:2427-2437）
- DrainableComboItem.setCurrentUsesFloat 量化到 UseDelta 一格（DrainableComboItem.java:83-87）
- SP：getOnlinePlayers 回空清單（LuaManager.java:4470-4480）、sendServerCommand 是 no-op（:8888-8906）
- SGlobalObjectSystem：derive／new／initSystem／RegisterSystemClass 照原版 server/Map/SGlobalObjectSystem.lua；
  存檔只留 setModDataKeys 白名單鍵（SGlobalObjectSystem.java:210-220）
- instanceof 走假類別登錄表（以物件為鍵查表，不經過 __index）
- 抬升閘門：entity 建造逐格 IsoThumpable → buildUtil.setInfo 每格都拷一份 need: 材料 → SpriteConfig OnCreate
  （ISBuildIsoEntity.lua:604-773、ISBuildingObject.lua:357-371）；IsoDoor sprite 建構子可能隨機上鎖（D:641-661）；
  車庫門開關換 sprite 為 index+8（D:614-626），整條鏈一起翻、不重建（D:3167-3217）；
  關車庫門時車身同時壓到門線兩側才算擋（D:3219-3280，只有關門時查）；右鍵 Knox Pass 拆除（Server.lua H.dismantle）照
  buildMaterials 退料 ZombRand(v)+1（原版 ISDismantleAction.lua:69-72），大錘只移走被敲的那一個（ISDestroyStuffAction.lua:111-…）；殭屍／武器打壞車庫門走
  destroyGarageDoor，逐片 destroy（D:3283-3322），不掉材料（D:1199-1202）；每次移走物件前觸發 OnObjectAboutToBeRemoved
  （IsoGridSquare.java:5732、RemoveItemFromSquarePacket.java:151）
- IsoObject.setSpriteModelName／setAnimating／isAnimating（IsoObject.java:6252-6276、6377-6383）只記錄呼叫；
  client 檔只載 BarrierAnim（不碰 UI），MODE 不是 server 時才載
- 零件模型：template 讀真正的 vehicle_knoxpass_parts.txt；VehicleScript.Load 只覆寫出現的欄位、沒有的 model id 新增一個
  file 是 nil 的 model（VehicleScript.java:693-722）；setModelVisible 冪等、變了才標記同步（BaseVehicle.java:1719-1766），
  顯示 file 是 nil 的 model 記成客戶端 NPE（BaseVehicle.java:11951-11960）

寫情境的原則：
- 情境要「執行到會炸的路徑」——刪除後的收尾、跨 tick 的第二輪、聚合輸出，都是重災區
- 安全邊界要有**反面**斷言（範圍外／被阻隔／受保護的對象必須存活），不是只測 happy path
- 新防線寫完先「植入違規證明它會抓」再信任它——測不出來的測試等於沒有測試
]]

-- 家族佈局固定，直接填死最省事；scaffold 時由模板替換佔位符
-- KP_MEDIA：植入破壞時指向 MOD Lua 的暫存複本，不必動到 MOD 樹。複本要照原本的相對位置帶著 42/media/scripts 與
-- common/media/spriteModels.txt（下面兩處從 MEDIA 往上找）；少了後者不會報錯，加速門的斷言會悄悄失敗
local MEDIA = os.getenv("KP_MEDIA") or "MOD/MinidoracatKnoxPassFor42/Contents/mods/MinidoracatKnoxPassFor42/42/media/lua"

-- MOD 的 KP.log 走 print：收進 logLines 供斷言，harness 自己的輸出走 out
local out = print
local logLines = {}
print = function(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
    logLines[#logLines + 1] = table.concat(parts, " ")
end
local function logHas(pattern, from)
    for i = from or 1, #logLines do
        if string.find(logLines[i], pattern) then return true end
    end
    return false
end

-- ===== 假的 PZ 全域 =====
-- 起始時間要夠大：週期類邏輯常寫成 now - lastAt >= interval 而 lastAt 初值 0，
-- 從 0 起跳會讓第一輪永遠不觸發（遊戲的 getTimestampMs 本來就是大數）
local nowMs = 5000000
local MODE = "server"   -- "server"（專用伺服器）｜"sp"｜"client"（MP client）

function getTimestampMs() return nowMs end
function isServer() return MODE == "server" end
function isClient() return MODE == "client" end
function getDebug() return false end
function writeLog(_, text) logLines[#logLines + 1] = text end
function getText(key) return key end
function getTextOrNull() return nil end

local handlers = {}
Events = setmetatable({}, {
    __index = function(_, name)
        return {
            Add = function(fn)
                handlers[name] = handlers[name] or {}
                table.insert(handlers[name], fn)
            end,
        }
    end,
})
local function fire(name, ...)
    local list = handlers[name]
    if not list then return end
    for i = 1, #list do list[i](...) end
end

-- java 風格清單（size()/get(i)，0-based）——PZ 回傳的容器幾乎都是這個形狀
local function javaList(items)
    return {
        size = function() return #items end,
        get = function(_, i) return items[i + 1] end,
        set = function(_, i, o) items[i + 1] = o end,
        _raw = items,
    }
end

-- 假類別登錄表：instanceof 以物件為鍵查表，不碰物件的 __index（Java 物件沒有 Lua 欄位可讀）
local classOf = setmetatable({}, { __mode = "k" })
local SUPER = {
    IsoDoor = "IsoObject", IsoThumpable = "IsoObject", IsoMovingObject = "IsoObject",
    IsoGameCharacter = "IsoMovingObject", IsoAnimal = "IsoPlayer", IsoPlayer = "IsoGameCharacter", IsoZombie = "IsoGameCharacter",
    BaseVehicle = "IsoMovingObject", DrainableComboItem = "InventoryItem", Key = "InventoryItem",
}
local function new(class, meta, o)
    setmetatable(o, meta)
    classOf[o] = class
    return o
end
function instanceof(o, name)
    if type(o) ~= "table" then return false end
    local c = classOf[o]
    while c do
        if c == name then return true end
        c = SUPER[c]
    end
    return false
end

Capability = { CanOpenLockedDoors = "CanOpenLockedDoors", CanSetupSafehouses = "CanSetupSafehouses",
    CanGoInsideSafehouses = "CanGoInsideSafehouses" }

-- ===== 假世界 =====
local W
local function newWorld()
    return {
        squares = {}, unloaded = {}, players = {}, locals = {}, zombies = {}, vehicles = {}, debugOpts = {},
        scripts = {}, template = nil, safehouse = {}, houseAt = {}, factions = {}, houses = {}, hours = 1000, rand = 12345,
        nextItemId = 1233423, nextVid = 1,
        sent = {}, sendServerCalls = 0, itemStats = 0, removeSent = 0, addSent = 0, handsRemoved = 0,
        partDeltas = 0, nilToggles = 0, refused = 0, recreated = 0, obstructChecks = 0, copyCalls = 0,
        customLockTx = 0, garageBlocked = 0, removedObjs = 0, invalidated = 0, dropped = {}, onLoadSprite = {},
        vehicleQueries = 0, postTx = 0, paintUses = 0, modelFlags = 0, npe = {}, echoClosed = 0,
        echoQueued = 0, echoLagMs = 250, sounds = {},
        regions = {}, prevFlags = 0, regionJobs = 0,   -- 引擎記著的室內判定位元（格子 key → 位元）、IsoRegions 的 previousFlags、排了幾次重算
        engineErrors = 0,   -- Lua 呼叫的 Java 方法丟了幾次例外（引擎記錯誤、回 nil，Lua 照樣往下跑：MethodCaller.java:34-49）
        thumpSyncs = 0, modDataTx = 0,   -- IsoThumpable 在伺服器上改耐久時送出的同步（T:286-293）
        spriteTx = 0, spriteTxLog = {},   -- IsoObject:transmitUpdatedSpriteToClients（ISPaintAction.lua:76）
        spriteIds = {},     -- 圖塊名 → 被 IsoSprite.setSpriteID 改過的編號（沒有＝"id:圖塊名"）；存檔寫的是編號
    }
end
-- 除錯選項：沒有這個名字回 false（DebugOptions.getBoolean，DebugOptions.java:363-365）
function getDebugOptions() return { getBoolean = function(_, name) return W.debugOpts[name] == true end } end
-- MapObjects.OnLoadWithSprite（Lua/MapObjects.java:134-176）：每張 sprite 依 priority 各記一個回呼，同 priority 後來的
-- 取代先來的（:141-153）。W.onLoadSprite[名稱][priority]；onLoad(名稱, priority) 取一個，loadSprite(物件) 模擬區塊載入時
-- 引擎照 priority 由高到低逐一呼叫（:184-218）
MapObjects = {
    OnLoadWithSprite = function(names, fn, priority)
        if type(names) ~= "table" then names = { names } end
        for _, n in ipairs(names) do
            W.onLoadSprite[n] = W.onLoadSprite[n] or {}
            W.onLoadSprite[n][priority] = fn
        end
    end,
}
-- 世界的 ModData（world/moddata/ModData.java）：隨存檔走，本 MOD 不在時遊戲照樣存著
ModData = {
    get = function(tag) return (W.modData or {})[tag] end,
    getOrCreate = function(tag)
        W.modData = W.modData or {}
        W.modData[tag] = W.modData[tag] or {}
        return W.modData[tag]
    end,
}
local function onLoad(name, priority) return (W.onLoadSprite[name] or {})[priority or 5] end
local function loadSprite(o)   -- 物件被換掉或圖名變了就停（:206-211）
    local name = o:getSprite():getName()
    if not name then return end
    local cbs, ps = W.onLoadSprite[name] or {}, {}
    for p in pairs(cbs) do ps[#ps + 1] = p end
    table.sort(ps, function(a, b) return a > b end)
    for _, p in ipairs(ps) do
        cbs[p](o)
        if o:getObjectIndex() == -1 or o:getSprite():getName() ~= name then break end
    end
end

local Square = {}
Square.__index = Square
local function square(x, y, z)
    z = z or 0
    local k = x .. "," .. y .. "," .. z
    local sq = W.squares[k]
    if not sq then
        sq = new("IsoGridSquare", Square, { _x = x, _y = y, _z = z, _objects = {}, _exterior = true })
        W.squares[k] = sq
    end
    return sq
end
function Square:getX() return self._x end
function Square:getY() return self._y end
function Square:getZ() return self._z end
function Square:IsOnScreen() return self._off ~= true end   -- IsoGridSquare.java:7835-7868；情境用 _off 把一格移出畫面
function Square:getObjects() return javaList(self._objects) end
function Square:getSpecialObjects()   -- 門屬於 special objects（IsoGridSquare.java:9251；雙開門重建時也加進這裡 IsoDoor.java:2738-2741）
    if self._special then return javaList(self._special) end   -- saveLoad 讀回來的格子：和 getObjects 各自一份的清單，照引擎
    local list = {}
    for _, o in ipairs(self._objects) do
        if instanceof(o, "IsoDoor") or instanceof(o, "IsoThumpable") then list[#list + 1] = o end
    end
    return javaList(list)
end
function Square:haveElectricity() return self._gen == true end
function Square:hasGridPower() return self._grid == true end
local function onSquare(o, sq)
    return math.floor(o:getX()) == sq._x and math.floor(o:getY()) == sq._y and math.floor(o:getZ()) == sq._z
end
function Square:getMovingObjects()
    local list = {}
    for _, p in ipairs(W.players) do if onSquare(p, self) then list[#list + 1] = p end end
    for _, zb in ipairs(W.zombies) do if onSquare(zb, self) then list[#list + 1] = zb end end
    return javaList(list)
end
-- 車身壓到哪些格：預設是車中心那格；_cover 指定多格（例如跨在門線兩側）
local function vehicleCovers(v, x, y, z)
    if v._cover then return v._cover[x .. "," .. y .. "," .. z] == true end
    return math.floor(v._x) == x and math.floor(v._y) == y and math.floor(v._z) == z
end
function Square:getVehicleContainer()   -- 回第一台與這格相交的車（IsoGridSquare.java:9830-9851）
    W.vehicleQueries = W.vehicleQueries + 1
    for _, v in ipairs(W.vehicles) do if vehicleCovers(v, self._x, self._y, self._z) then return v end end
    return nil
end

local cell = {
    getGridSquare = function(_, x, y, z)
        if W.unloaded[x .. "," .. y .. "," .. z] then return nil end
        return square(x, y, z)
    end,
    createNewGridSquare = function(_, x, y, z) return square(x, y, z) end,   -- IsoCell.java（ISBuildIsoEntity.lua 同用法）
    -- 那一格標成沒載入就當那個 chunk 沒載入（Sensor.lua whole）
    getChunkForGridSquare = function(_, x, y, z)
        if W.unloaded[x .. "," .. y .. "," .. z] then return nil end
        return {}
    end,
}
-- 載入 (x, y) 所在的 chunk：LoadChunk(chunk)（IsoChunk.java:3968）。Lua 拿得到的只有 chunk 內座標的 getGridSquare 與樓層範圍
local function loadChunk(x, y)
    local ox, oy = math.floor(x / 8) * 8, math.floor(y / 8) * 8
    fire("LoadChunk", {
        getGridSquare = function(_, lx, ly, z) return cell:getGridSquare(ox + lx, oy + ly, z) end,
        getMinLevel = function() return 0 end,
        getMaxLevel = function() return 0 end,
    })
end
function getCell() return cell end
function getGameTime() return { getWorldAgeHours = function() return W.hours end } end
function getSteamModeActive() error("unexpected platform lookup") end
function ZombRand(a, b)   -- ZombRand(n)＝0..n-1；ZombRand(a, b)＝a..b-1
    if b == nil then a, b = 0, a end
    W.rand = (W.rand * 1103515245 + 12345) % 2147483648
    return a + W.rand % (b - a)
end
function ZombRandBetween(a, b) return ZombRand(a, b) end   -- Rand.Next(min, max)：a..b-1

-- 原版陣營與安全屋名單（以名字判定）：W.factions／W.houses＝{ { owner = 名字, members = { [名字] = true } } }。
-- Faction.getPlayerFaction(String)＝領袖或成員是這個名字的陣營（Faction.java:123-138），isOwner／isMember（:150-160）；
-- SafeHouse.isInSameSafehouse(a, b)＝有一間兩人都是屋主或成員（SafeHouse.java:288-290、:795-803）。
-- 只收字串：傳 IsoPlayer 會走另一個多載（:106-121），那條拿的是玩家物件上的名字，不是驗證過的身分
local function inGroup(g, name) return g.owner == name or g.members[name] == true end
SafeHouse = {
    isSafehouseAllowInteract = function(sq, player)
        local allowed = W.safehouse[sq]
        return allowed == nil or allowed[player:getUsername()] == true
    end,
    -- 格子在一間 name 不是屋主也不是成員的安全屋裡就回那間（SafeHouse.java:201-222；原版建造游標查原點那格用的）
    isSafeHouse = function(sq, name)
        local h = W.houseAt[sq]
        if h and not inGroup(h, name) then return h end
        return nil
    end,
    isInSameSafehouse = function(a, b)
        assert(type(a) == "string" and type(b) == "string", "SafeHouse.isInSameSafehouse(String, String)")
        for _, h in ipairs(W.houses) do
            if inGroup(h, a) and inGroup(h, b) then return true end
        end
        return false
    end,
    -- 格子所在的安全屋（SafeHouse.java:157→:201-222，不看玩家）：W.houseAt[格]＝W.houses 的一筆；playerAllowed(String)＝屋主或成員（:288-290）
    getSafeHouse = function(sq)
        local h = W.houseAt[sq]
        if not h then return nil end
        return { playerAllowed = function(_, name)
            assert(type(name) == "string", "SafeHouse:playerAllowed(String)")
            return inGroup(h, name)
        end }
    end,
    -- 原生清單（SafeHouse.java:652）：W.houses 每一筆是一塊範圍；owner 可以是家族 Safehouse 的服務帳號 @MSH:<編號>（真正的屋主
    -- 放 members，同一間的每一塊共用標記與名單）。每塊有 getOwner、getTitle、getPlayers（不含 owner，SafeHouse.java:640-642）、
    -- playerAllowed(String)＝屋主或成員（:288-290）
    getSafehouseList = function()
        local out = {}
        for _, h in ipairs(W.houses) do
            local players = {}
            for name in pairs(h.members) do players[#players + 1] = name end
            table.sort(players)
            out[#out + 1] = {
                getOwner = function() return h.owner end,
                getTitle = function() return h.title or "Safehouse" end,
                getPlayers = function() return javaList(players) end,
                playerAllowed = function(_, name)
                    assert(type(name) == "string", "SafeHouse:playerAllowed(String)")
                    return inGroup(h, name)
                end,
            }
        end
        return javaList(out)
    end,
}
local FactionObj = {}
FactionObj.__index = FactionObj
function FactionObj:isOwner(name) return self._g.owner == name end
function FactionObj:isMember(name) return self._g.members[name] == true end
function FactionObj:getName() return self._g.name or "faction" end
Faction = {
    getPlayerFaction = function(name)
        assert(type(name) == "string", "Faction.getPlayerFaction(String)")
        for _, f in ipairs(W.factions) do
            if inGroup(f, name) then return setmetatable({ _g = f }, FactionObj) end
        end
        return nil
    end,
}

-- 網路：只有 server 真的送（LuaManager.java:8888-8906、12352-12412；GameServer.java:3172）
function sendServerCommand(player, module, command, args)
    W.sendServerCalls = W.sendServerCalls + 1
    if isServer() then W.sent[#W.sent + 1] = { via = "mp", player = player, module = module, cmd = command, args = args } end
end
function sendItemStats() if isServer() then W.itemStats = W.itemStats + 1 end end
function sendRemoveItemFromContainer() if isServer() then W.removeSent = W.removeSent + 1 end end
function sendAddItemToContainer() if isServer() then W.addSent = W.addSent + 1 end end

-- ===== 物品與容器 =====
local TAG, READER = "MinidoracatKnoxPass.VehicleTag", "MinidoracatKnoxPass.GateReader"
local COLOR_IDS = { "Black", "Graphite", "Olive", "Navy", "Orange", "Red" }   -- 索引 1-6（米白 0 不帶後綴）
local PAINTS = { "Base.PaintWhite", "Base.PaintBlack", "Base.PaintGrey", "Base.PaintGreen", "Base.PaintBlue", "Base.PaintOrange", "Base.PaintRed" }
local USE_DELTA = { [TAG] = 0.001, ["Base.CarBattery1"] = 0.00001, ["Base.CarBattery2"] = 0.00001, ["Base.CarBattery3"] = 0.00001,
    ["Base.BlowTorch"] = 0.1 }   -- 焊槍 drainable.txt:1584
for _, id in ipairs(COLOR_IDS) do USE_DELTA[TAG .. "_" .. id] = 0.001 end
for _, p in ipairs(PAINTS) do USE_DELTA[p] = 0.1 end   -- 原版油漆 UseDelta 0.1（generated/items/drainable.txt:1816-1830）
local TAGS = { ["Base.Paintbrush"] = "base:paintbrush", ["Base.Screwdriver"] = "base:screwdriver", ["Base.Hammer"] = "base:hammer",
    ["Base.WeldingMask"] = "base:weldingmask" }
ItemTag = { PAINTBRUSH = "base:paintbrush", SCREWDRIVER = "base:screwdriver", HAMMER = "base:hammer", WELDING_MASK = "base:weldingmask" }

local Item = {}
Item.__index = Item
function Item:getID() return self._id end
function Item:getFullType() return self._type end
function Item:getContainer() return self._container end
function Item:getCondition() return self._condition or 100 end
function Item:setCondition(c) self._condition = c end
function Item:isBroken() return self._broken == true end
function Item:getModData()
    self._md = self._md or {}
    return self._md
end
local Drain = setmetatable({}, { __index = Item })
Drain.__index = Drain
function Drain:getUseDelta() return self._useDelta end
-- uses（int）× useDelta（float）是 float 相乘（DrainableComboItem.java:90-92）：62000 格讀到 0.61999998，不是 0.62
local function f32(x) return (string.unpack("f", string.pack("f", x))) end
function Drain:getCurrentUsesFloat() return f32(self._uses * f32(self._useDelta)) end
function Drain:setCurrentUsesFloat(v)   -- 量化到一格（Math.round）
    v = math.max(0, math.min(1, v))
    self._uses = math.floor(v / self._useDelta + 0.5)
end
function Drain:getCurrentUses() return self._uses end
-- 油漆：用一格，用完換成空桶（DrainableComboItem.java:322-383）；伺服器上同步計數
function Drain:UseAndSync()
    W.paintUses = W.paintUses + 1
    self._uses = self._uses - 1
    if self._uses <= 0 and self._container then
        local c = self._container
        c:DoRemoveItem(self)
        c:AddItem("Base.PaintbucketEmpty")
    end
end

local function newItem(fullType, charge)
    local id = W.nextItemId
    W.nextItemId = W.nextItemId + 7919
    local delta = USE_DELTA[fullType]
    if delta then
        local it = new("DrainableComboItem", Drain, { _id = id, _type = fullType, _useDelta = delta, _uses = 0 })
        it:setCurrentUsesFloat(charge or 1)
        return it
    end
    return new("InventoryItem", Item, { _id = id, _type = fullType, _tag = TAGS[fullType] })
end
function instanceItem(fullType) return newItem(fullType) end   -- LuaManager.java:5636-5638（InventoryItemFactory.CreateItem）
local function newKey(keyId)
    local k = newItem("Base.Key1")
    k._keyId = keyId
    classOf[k] = "Key"
    return k
end

local Container = {}
Container.__index = Container
local function newContainer() return new("ItemContainer", Container, { _items = {} }) end
function Container:AddItem(x)
    if type(x) == "string" then x = newItem(x) end
    if x._container then x._container:DoRemoveItem(x) end   -- 物品同時只在一個容器
    self._items[#self._items + 1] = x
    x._container = self
    return x
end
function Container:DoRemoveItem(item)
    for i, it in ipairs(self._items) do
        if it == item then
            table.remove(self._items, i)
            item._container = nil
            return
        end
    end
end
function Container:getItems() return javaList(self._items) end   -- 活的清單（ItemContainer.getItems 回內部 ArrayList）
function Container:getItemWithIDRecursiv(id)
    for _, it in ipairs(self._items) do if it._id == id then return it end end
    return nil
end
function Container:haveThisKeyId(id)   -- ItemContainer.java:3290-3303
    for _, it in ipairs(self._items) do if it._keyId == id then return it end end
    return nil
end
local function evalAll(inv, fn)
    local list = {}
    for _, it in ipairs(inv._items) do if fn(it) then list[#list + 1] = it end end
    return list
end
function Container:getAllTypeRecurse(t) return javaList(evalAll(self, function(it) return it._type == t end)) end
function Container:getAllEvalRecurse(fn) return javaList(evalAll(self, fn)) end   -- ItemContainer.java:1984
function Container:getFirstEvalRecurse(fn) return evalAll(self, fn)[1] end          -- :1539
function Container:containsEvalRecurse(fn) return evalAll(self, fn)[1] ~= nil end    -- :1194
function Container:getFirstTypeRecurse(t) return evalAll(self, function(it) return it._type == t end)[1] end
function Container:getFirstTypeEvalRecurse(t, fn) return evalAll(self, function(it) return it._type == t and fn(it) end)[1] end   -- :1617
function Container:getFirstTagRecurse(tag) return evalAll(self, function(it) return it._tag == tag end)[1] end
function Container:getFirstTagEvalRecurse(tag, fn) return evalAll(self, function(it) return it._tag == tag and fn(it) end)[1] end   -- :1574
local function countType(inv, t) return inv:getAllTypeRecurse(t):size() end

-- ===== 角色 =====
local Role = {}
Role.__index = Role
function Role:hasCapability(c) return self._caps[c] == true end

local Player = {}
Player.__index = Player
function Player:getUsername() return self._name end
function Player:getPlayerNum() return self._num end
function Player:getSteamID() error("unexpected account binding") end
function Player:getRole() return self._role end
function Player:getX() return self._x end
function Player:getY() return self._y end
function Player:getZ() return self._z end
function Player:getVehicle() return self._vehicle end
function Player:getInventory() return self._inv end
function Player:removeFromHands() W.handsRemoved = W.handsRemoved + 1 end
function Player:getCurrentSquare() return square(math.floor(self._x), math.floor(self._y), math.floor(self._z)) end
function Player:getOnlineID() return 1 end
function Player:isLocalPlayer() return self._local == true end
-- 暫開那一幀跨過門線時，ShootThrough 把角色放回開槍那一刻的位置（IsoMovingObject.java:501-522、2040-2063、1936-1938）；
-- 關著的門擋不住的（NoClip、不碰撞）不放回（IsoGridSquare.java:7448、IsoMovingObject.java:901）
function Player:isDead() return self._dead == true end
function Player:isCollidable() return self._noCollide ~= true end
function Player:isNoClip() return self._noclip == true end
function Player:setForceX(x) self._x = x end
function Player:setForceY(y) self._y = y end
function Player:setCurrentSquareFromPosition() end
function Player:setSquare(sq) self._sq = sq end   -- IsoObject.java:1063-1065；isExistInTheWorld 看它（IsoMovingObject.java:2348-2350）
function Player:setMovingSquareNow() end

-- 預設身上帶一把螺絲起子（裝拆讀頭伺服器會重驗）；opts.screwdriver＝false 時不帶
local function newPlayer(name, x, y, opts)
    opts = opts or {}
    local p = new("IsoPlayer", Player, {
        _name = name, _num = opts.num or 0, _x = x + 0.5, _y = y + 0.5, _z = opts.z or 0,
        _inv = newContainer(), _role = setmetatable({ _caps = opts.caps or {} }, Role),
    })
    if opts.screwdriver ~= false then p._inv:AddItem("Base.Screwdriver") end
    W.players[#W.players + 1] = p
    return p
end
local function newZombie(x, y)
    local zb = new("IsoZombie", {
        __index = {
            getX = function(s) return s._x end, getY = function(s) return s._y end, getZ = function(s) return s._z or 0 end,
            getInventory = function(s) return s._inv end,   -- 殭屍沒有鑰匙（ToggleDoorActual 照樣查，IsoDoor.java:1382）
            getCurrentSquare = function(s) return not s._gone and square(math.floor(s._x), math.floor(s._y), s._z or 0) or nil end,   -- _gone：變屍體移出世界
            isDead = Player.isDead, isCollidable = Player.isCollidable, setForceX = Player.setForceX,
            setForceY = Player.setForceY, setCurrentSquareFromPosition = Player.setCurrentSquareFromPosition,
            setSquare = Player.setSquare, setMovingSquareNow = Player.setMovingSquareNow,
        },
    }, { _x = x + 0.5, _y = y + 0.5, _inv = newContainer() })
    W.zombies[#W.zombies + 1] = zb
    return zb
end
-- 會開門的殭屍（認知 1）歸擁有牠的客戶端模擬，拍門（IsoDoor.Thump，D:1000-1004）與 ToggleDoorActual 都在 client 跑，
-- 看的是 client 那份 locked：locked 時沒鑰匙一律開不了（D:1391-1394），殭屍在室內也一樣。client 開了門再送
-- SyncIsoObject，伺服器照單全收（GameServer.java:2991-3010）：伺服器這邊鎖被清掉、門開了
local function zombieThump(door, zb)
    if door._open or door._view.locked then return end
    door._locked, door._lockedByKey = false, false
    door:ToggleDoor(zb)
end

-- ===== 門 =====
local function syncView(o)   -- client 看到的狀態只在明確 sync 時更新；SyncIsoObject 也帶著 health（D:1507、1589；T:1839、1868）
    local v = o._view
    v.open, v.locked, v.lockedByKey, v.keyId, v.health = o._open, o._locked, o._lockedByKey, o._keyId, o._health
end
local function hasKey(chr, o) return chr:getInventory():haveThisKeyId(o._keyId) ~= nil end

local Base = {}
function Base:getSquare() return self._square end
function Base:getNorth() return self._north end
function Base:IsOpen() return self._open end
function Base:isLocked() return self._locked end
function Base:isLockedByKey() return self._lockedByKey end
function Base:getKeyId() return self._keyId end
function Base:getModData() return self._modData end
function Base:hasModData()   -- table 存在且非空（IsoObject.java:1054-1056、IsoThumpable.java:175-177）
    for _ in pairs(self._modData) do return true end
    return false
end
function Base:transmitModData()   -- IsoObject.java:4846-4855：整表送給附近 client
    local copy = {}
    for k, v in pairs(self._modData) do copy[k] = v end
    self._view.modData = copy
    W.modDataTx = W.modDataTx + 1
    if copy.CustomLock == true then W.customLockTx = W.customLockTx + 1 end
end
function Base:isObstructed()
    W.obstructChecks = W.obstructChecks + 1
    return self._obstructed
end
function Base:getObjectIndex()
    local sq = self._square
    if not sq then return -1 end
    for i, o in ipairs(sq._objects) do if o == self then return i - 1 end end
    return -1
end
function Base:getSpecialObjectIndex()
    for i, o in ipairs(self._square and self._square:getSpecialObjects()._raw or {}) do if o == self then return i - 1 end end
    return -1
end
function Base:sync() if self.syncIsoObject then self:syncIsoObject(false) else syncView(self) end end   -- IsoObject.java:887-889
function Base:setLockedByKey(b, doSync)   -- server 上不 sync（D:1832-1847、T:2445-2460）
    local changed = b ~= self._lockedByKey
    self._lockedByKey, self._locked = b, b
    if changed and doSync ~= false and not isServer() then syncView(self) end
end
function Base:setModData(t) self._modData = t end
function Base:getName() return self._name end
function Base:setName(n) self._name = n end
function Base:getAttachedAnimSprite() return self._attached end
function Base:setAttachedAnimSprite(list) self._attached = list end
function Base:getContainerCount() return self._containers or 0 end
function Base:hasComponents() return self._components == true end   -- GameEntity.java:249-251
function Base:HasCurtains() return nil end
function Base:getCustomColor() return self._color end
function Base:setCustomColor(c) self._color = c end
function Base:addToWorld() self._inWorld = true end
function Base:removeFromWorld() self._inWorld = false end
function Base:getSprite() return self._spriteObj end
function Base:isAnimating() return self._animating == true end
function Base:setAnimating(b) self._animating = b end
function Base:setSpriteModelName(n) self._smName = n end
function Base:invalidateRenderChunkLevel() W.invalidated = W.invalidated + 1 end
function Base:setSpriteFromName(name) self._spriteObj = getSprite(name) end
function Base:transmitUpdatedSpriteToClients()
    if isServer() then W.spriteTx = W.spriteTx + 1; W.spriteTxLog[#W.spriteTxLog + 1] = self end
end

local Door = setmetatable({}, { __index = Base })
Door.__index = Door
local Thump = setmetatable({}, { __index = Base })
Thump.__index = Thump

local function makePiece(cls, x, y, north, z)
    local o = new(cls, cls == "IsoThumpable" and Thump or Door, {
        _open = false, _locked = false, _lockedByKey = false, _keyId = -1, _modData = {}, _north = north,
        _obstructed = false, _view = { modData = {} },
    })
    local sq = square(x, y, z or 0)
    o._square = sq
    sq._objects[#sq._objects + 1] = o
    syncView(o)
    return o
end
local function removeObj(o)
    fire("OnObjectAboutToBeRemoved", o)
    local sq = o._square
    for _, list in ipairs({ sq._objects, sq._special or {} }) do
        for i, x in ipairs(list) do
            if x == o then
                table.remove(list, i)
                break
            end
        end
    end
    o._square = nil
end
function Square:AddSpecialObject(o, idx)
    if idx ~= nil and idx >= 0 and idx <= #self._objects then
        table.insert(self._objects, idx + 1, o)
    else
        self._objects[#self._objects + 1] = o
    end
    if self._special then self._special[#self._special + 1] = o end
    o._square = self
end
-- 單參數＝safelyRemove（chunk 已載入時，IsoGridSquare.java:5700-5703）：sprite 有 GarageDoor 的走車庫門鏈（這裡的用法只有自己）；
-- entity 多格物件（_entity＝同一次建造放下的各格，size＝整組格數）要整組都在才整組移除，少一格就回 -1、什麼都不移
-- （IsoObjectUtils.java:32-41、83-113）。第二參數 false 只移自己
function Square:RemoveTileObject(o, safely)
    if o._square ~= self then return -1 end
    local prefix, i = string.match(o:getSprite():getName(), "^(.-)_(%d+)$")
    if safely ~= false and o._entity and not (prefix and garageProps(prefix, tonumber(i))) then
        if #o._entity < o._entity.size then return -1 end
        for _, p in ipairs(o._entity) do if p._square == nil then return -1 end end
        for _, p in ipairs(o._entity) do removeObj(p) end
        return 0
    end
    removeObj(o)
    return 0
end
-- safelyRemove 預設 true：entity 建出的多格物件要先找齊整組（IsoObjectUtils.safelyRemoveTileObjectFromSquare，
-- IsoGridSquare.java:5933-5959），閘門的車道已換成 IsoDoor、找不齊，引擎回 -1、什麼都不移（barrier-mp 1005f 實踩）
function Square:transmitRemoveItemFromSquare(o, safelyRemove)
    if o._entityMulti and safelyRemove ~= false then return -1 end
    if o._square == self then
        removeObj(o)
        W.removedObjs = W.removedObjs + 1
    end
end
function Square:RecalcAllWithNeighbours() end
function Square:RecalcProperties() end
function Square:setSquareChanged()   -- IsoGridSquare.java:4719-4724（這裡只模擬室內判定那段；尋路通知記在 W.pathChanged）
    W.pathChanged = W.pathChanged or {}
    W.pathChanged[self] = true
    IsoRegions.squareChanged(self)
end
function Square:playSound(name) W.sounds[#W.sounds + 1] = { name = name, sq = self } end   -- IsoGridSquare.java:9696-9699（本機播）
function playServerSound(name, sq) W.sounds[#W.sounds + 1] = { name = name, sq = sq, server = true } end   -- LuaManager.java:3909-3911
function Square:AddTileObject(o)   -- IsoGridSquare.java:5842-5871（門柱讀頭模型用）
    self._objects[#self._objects + 1] = o
    o._square = self
end
-- 原版拆解退料落地（IsoGridSquare.java:6019-6048，伺服器自己送給客戶端）：W.dropped[物品] 累計、W.dropSq 記最後一次的格子
-- 也收物品物件（:6050-6140，讀頭的汽車電瓶）：W.dropItem 記最後落地的那個物件
function Square:AddWorldInventoryItem(t)
    local item = type(t) == "string" and newItem(t) or t
    W.dropped[item._type] = (W.dropped[item._type] or 0) + 1
    W.dropSq, W.dropItem = self, item
    return item
end

-- tile 的 sprite（只要 getName）；getSprite(name) 對任何名稱都回一張（MOD 只拿它當建構子參數）
local Sprite = {}
Sprite.__index = Sprite
function Sprite:getName() return self._name end
function Sprite:getID() return self._id or W.spriteIds[self._name] or "id:" .. self._name end
function Sprite:getProperties()   -- 圖塊屬性：只有 GarageDoor（關著 1-3、開著 4-6），其餘設了不記
    local prefix, i = string.match(self._name or "", "^(.-)_(%d+)$")
    local k, open = garageProps(prefix, tonumber(i))
    return {
        get = function(_, key) return key == "GarageDoor" and k and tostring(open and k + 3 or k) or nil end,
        set = function() end,
    }
end
-- 圖塊管理員（IsoSpriteManager.java:78-94）：instance 是遊戲那份，在它上面登圖或改編號會影響別的物件（登圖就報錯）。
-- setSpriteID 只在傳進來的那份登過這張圖的編號時才改，連帶改那份的「編號→圖」表（IsoSprite.java:187-193）：對 instance 做會讓
-- 舊編號查不到，記進 W.brokenTable
IsoSpriteManager = {
    new = function() return { _ids = {}, AddSprite = function(self, _, id) self._ids[id] = true end } end,
    instance = {},
}
IsoSprite = { setSpriteID = function(manager, id, spr)
    if manager == IsoSpriteManager.instance then W.brokenTable = true end
    if not (manager._ids and manager._ids[spr:getID()]) then return end
    manager._ids[spr:getID()], manager._ids[id] = nil, true
    W.spriteIds[spr._name] = id
end }
local function namedSprite(name) return setmetatable({ _name = name }, Sprite) end
local function barrierSprite(i) return namedSprite("MinidoracatKnoxPass_barrier_" .. i) end
function getSprite(name) return namedSprite(name) end

-- 門柱讀頭模型：IsoObject(cell, square, spriteName)（IsoObject.java:333-338）是普通物件；
-- transmitCompleteItemToClients 只在伺服器送 AddItemToMap（:4593-4600）
local Prop = setmetatable({}, { __index = Base })
Prop.__index = Prop
function Prop:transmitCompleteItemToClients() if isServer() then W.postTx = W.postTx + 1 end end
IsoObject = {
    new = function(_, sq, name)
        return new("IsoObject", Prop, { _square = sq, _spriteObj = setmetatable({ _name = name }, Sprite), _modData = {} })
    end,
}

-- 雙開門：第 1-4 片在 (x..x+3, y)；開著時第 2、3 片搬到 y-1 那排重建。W 向（_north=false）的四片在 (x, y..y+3)，搬到 x+1
local function toggleDouble(o)
    local g = o._group
    local open = (g.pieces[1] or g.pieces[4])._open
    for i = 1, 4 do
        local p = g.pieces[i]
        if p then
            p._open = not open
            p:setLockedByKey(false)
            local keyId = instanceof(p, "IsoDoor") and p:checkKeyId() or p:getKeyId()
            if i == 2 or i == 3 then
                removeObj(p)
                local n = p._north == false and makePiece(g.cls, g.x + (open and 0 or 1), g.y + i - 1, false)
                    or makePiece(g.cls, g.x + i - 1, g.y + (open and 0 or -1), p._north)
                n._open, n._keyId, n._group, n._index = not open, keyId, g, i
                if g.cls == "IsoThumpable" then n._modData = p._modData end
                g.pieces[i] = n
                W.recreated = W.recreated + 1
            end
        end
    end
    -- sync 第 1（或 4）片；client 端 toggleDoubleDoor 翻整組並清鎖（D:1602-1611）
    for i = 1, 4 do
        local p = g.pieces[i]
        if p then
            p._view.open, p._view.locked, p._view.lockedByKey = p._open, false, false
        end
    end
end

function Door:setLocked(b) self._locked = b end
function Door:setIsLocked(b) self._locked = b end
function Door:setKeyId(id) self._keyId = id end
function Door:checkKeyId()   -- D:2195-2221
    if self._keyId ~= -1 then return self._keyId end
    if self._buildingKeyId then
        self._keyId = self._buildingKeyId
        if self._locked and not self._lockedByKey then self._lockedByKey = true end
    end
    return self._keyId
end
-- 車庫門：整條鏈一起翻，物件不重建；server 只 sync 被點的那片，client 依片段清單更新整組（D:3167-3216、1625-1648）。
-- 鏈照引擎的 First／Next 走（D:3105-3165）；開關時換成 index±8 的 sprite（D:614-626）
local function garageChain(o)
    local out = {}
    local p = IsoDoor.getGarageDoorFirst(o) or o
    while p do
        out[#out + 1] = p
        p = IsoDoor.getGarageDoorNext(p)
    end
    return out
end
-- client 收到 SyncIsoObject（D:1586-1588）：車庫門另外逐片 setOpen＋setLockedByKey(bLockedByKey)（D:1625-1636），
-- setLockedByKey 會連帶設 locked（D:1836-1839）。所以車庫門只有鑰匙鎖送得到 client，只有 locked 的會被蓋成 false。
-- 鏈上其他片在 client 的鑰匙鎖因此改變時，client 的 setLockedByKey 會 sync，把那片當下的狀態（含開關）送回伺服器
-- （D:1840-1845、1495-1508）；回送 lag 毫秒之後才到（step 套用；預設下一個 tick，卡住的客戶端更晚）。
-- 客戶端：預設只有第一個（視角 _view、延遲 W.echoLagMs）；addClient 加第二個（視角 _viewB），伺服器把回送轉給
-- 來源以外的客戶端（D:1659-1670），兩個客戶端才互相觸發
local CLIENT_A = { field = "_view" }
local function clientList() return W.clients or { CLIENT_A } end
local function lagOf(c) return c.lag or W.echoLagMs end
local function viewOf(c, p)   -- 第二個客戶端第一次看到這片：照伺服器當下的狀態（加入時已同步）
    local v = p[c.field]
    if not v then
        v = { modData = {}, open = p._open, locked = p._lockedByKey, lockedByKey = p._lockedByKey }
        p[c.field] = v
    end
    return v
end
local function addClient(lagMs)
    local c = { field = "_viewB", lag = lagMs }
    W.clients = { CLIENT_A, c }
    return c
end
-- 客戶端 c 收到片 o 的 (open, byKey)：鏈上其他片的鑰匙鎖變了就排回送，再把整條鏈設成收到的值
local function deliver(c, o, open, byKey)
    for _, p in ipairs(garageChain(o)) do
        local v = viewOf(c, p)
        if p ~= o and v.lockedByKey ~= byKey then
            W.echo = W.echo or {}
            W.echo[#W.echo + 1] = { p, byKey, open, due = nowMs + lagOf(c), from = c }
            W.echoQueued = W.echoQueued + 1
        end
        v.open, v.locked, v.lockedByKey = open, byKey, byKey
    end
end
local function broadcastChain(o, open, byKey)
    if isServer() then
        for _, c in ipairs(clientList()) do deliver(c, o, open, byKey) end
        return
    end
    for _, p in ipairs(garageChain(o)) do
        p._view.open, p._view.locked, p._view.lockedByKey = open, byKey, byKey
    end
end
-- 客戶端 c 的玩家按 E（IsoPlayer.performContextualAction → ToggleDoor，不查 couldBeOpen，D:3167-3209）：
-- 只改 c 自己那份（整條翻開關、清鎖，setLockedByKey(false, false) 不回送），再送一包被按那片給伺服器，lag 後到
local function clientToggle(c, o)
    local open = not viewOf(c, o).open
    for _, p in ipairs(garageChain(o)) do
        local v = viewOf(c, p)
        v.open, v.locked, v.lockedByKey = open, false, false
    end
    W.echo = W.echo or {}
    W.echo[#W.echo + 1] = { o, false, open, due = nowMs + lagOf(c), from = c }
end
function Door:syncIsoObject(bRemote)
    if bRemote then return end
    W.syncLog = W.syncLog or {}
    W.syncLog[#W.syncLog + 1] = self   -- 哪一片送出（client 只有被同步的那片播 clip，D:1612-1622）
    W.syncIds = W.syncIds or {}
    W.syncIds[#W.syncIds + 1] = self._lastPlayerId or -1   -- 封包帶的開關者 ID（D:1590-1620 在他身上播門聲、setNoCollision）
    syncView(self)
    if self._garage then broadcastChain(self, self._open, self._lockedByKey) end
end
local function garageStraddled(o)   -- D:3219-3280：任一片的格子與門線另一側那格被同一台車壓到
    for _, p in ipairs(garageChain(o)) do
        local sq = p._square
        for _, v in ipairs(W.vehicles) do
            if vehicleCovers(v, sq._x, sq._y, sq._z)
                and vehicleCovers(v, sq._x - (p._north and 0 or 1), sq._y - (p._north and 1 or 0), sq._z) then
                return true
            end
        end
    end
    return false
end
-- 引擎逐片翻開關並清鎖（D:3167-3189），再 sync 被點的那片（D:3207-3209）：client 照上面的語意更新整條鏈並回送
local function toggleGarage(o)
    local chain = garageChain(o)
    for _, p in ipairs(chain) do
        p._open = not p._open
        p:setLockedByKey(false)
        if p._closedName then p._spriteObj = namedSprite(p._open and p._openName or p._closedName) end
    end
    broadcastChain(o, o._open, false)
end
-- D:1694-1709：只翻這一片的開關與 sprite，不動鎖、不 sync
function Door:ToggleDoorSilent()
    self._open = not self._open
    if self._closedName then self._spriteObj = namedSprite(self._open and self._openName or self._closedName) end
end
function Door:setOpen(b) self._open, self._rawOpen = b, true end   -- D:165-167：只設欄位，不換圖、不 sync
function Door:changeSprite(d)                  -- D:3163-3165：照開關換 sprite，不 sync
    if d._closedName then d._spriteObj = namedSprite(d._open and d._openName or d._closedName) end
end
function Door:getSoundPrefix() return "WoodDoor" end   -- D:3416-3423：tile 沒有 DoorSound 屬性時

function Door:ToggleDoor(chr)
    if chr == nil then
        W.nilToggles = W.nilToggles + 1
        return                                                   -- D:1315
    end
    local isPlayer = instanceof(chr, "IsoPlayer")
    if isServer() and isPlayer and chr:getRole():hasCapability(Capability.CanOpenLockedDoors) then
        self._locked = false
        self:setLockedByKey(false)                               -- D:1321-1324
    end
    if self._hoppable and not self._open then
        self._locked = false
        self:setLockedByKey(false)                               -- D:1331-1334
    end
    self:checkKeyId()
    if self._locked and not self._lockedByKey and self._keyId ~= -1 then self._lockedByKey = true end
    if isPlayer and (self._lockedByKey or self._modData.CustomLock == true) and not self._open then
        if not hasKey(chr, self) then                            -- D:1366-1374
            W.refused = W.refused + 1
            self:sync()
            return
        end
        self._locked = false
        self:setLockedByKey(false)
    end
    local bUnlock = hasKey(chr, self)
    if isPlayer and self._garage then   -- 車庫門改用站的位置決定（D:1383-1389，沒有 InteriorSide 屬性）
        if self._north then bUnlock = chr:getY() < self._square._y else bUnlock = chr:getX() < self._square._x end
    end
    if self._locked and not bUnlock and not self._open then   -- D:1392
        W.refused = W.refused + 1
        return
    end
    if self._garage then
        if self._open and garageStraddled(self) then              -- 只在關門時檢查擋車（D:1397、3219-3231）
            W.garageBlocked = W.garageBlocked + 1
            return
        end
        toggleGarage(self)
    elseif self._group then
        if self._group.obstructed then return end                -- D:1446
        toggleDouble(self)
    elseif self:isObstructed() then
        return                                                   -- D:1411
    else
        self._locked = false
        self:setLockedByKey(false)
        self._open = not self._open
        self:sync()                                              -- D:1414-1436
    end
end

function Thump:isDoor() return self._isDoor ~= false end
function Thump:getBuildMaterials() return self._buildMaterials or {} end
function Thump:setIsLocked(b) self._locked = b end
function Thump:setKeyId(id, doNetwork)   -- T:2427-2437：doNetwork=false 時不改值
    if doNetwork == nil then doNetwork = true end
    if doNetwork and self._keyId ~= id then
        self._keyId = id
        self:syncIsoThumpable()
    end
end
-- SyncThumpable 封包只帶 lockedByCode、lockedByPadlock、keyId（SyncThumpablePacket.java:22-62），不帶 locked／lockedByKey；
-- 鎖與開關要 SyncIsoObject 才到 client（T:1832-1848、1851-1871；原版 ISLockDoor.lua:50-63 對兩種門都用 syncIsoObject）
function Thump:syncIsoThumpable() self._view.keyId = self._keyId end
function Thump:syncIsoObject(bRemote) if not bRemote then syncView(self) end end
function Thump:ToggleDoor(chr)
    if chr == nil then W.nilToggles = W.nilToggles + 1 end
    local isPlayer = chr ~= nil and instanceof(chr, "IsoPlayer")
    local outside = isPlayer and chr:getCurrentSquare()._exterior
    if self._lockedByKey and isPlayer and outside and not hasKey(chr, self) then   -- T:1273-1277
        W.refused = W.refused + 1
        self:sync()
        return
    end
    if self._lockedByKey and isPlayer and hasKey(chr, self) then
        self:setIsLocked(false)
        self:setLockedByKey(false)
    end
    if self._locked and isPlayer and outside and not self._open then             -- T:1289
        W.refused = W.refused + 1
        return
    end
    if self._group then
        if self._group.obstructed then return end
        toggleDouble(self)
        if chr == nil then error("NullPointerException IsoThumpable.java:1297") end
    elseif self:isObstructed() then
        return
    else
        self._open = not self._open
        self:setLockedByKey(false)
        if chr == nil then error("NullPointerException IsoThumpable.java:1310") end   -- 已翻轉、未 sync
        self:sync()
    end
end

-- 引擎門片的耐久（health、maxHealth 都是 int）：IsoDoor 預設 500（D:99、629-630），setHealth 只改 health（maxHealth 沒有
-- setter，D:2224；getThumpCondition 夾住，D:1057-1059）；IsoThumpable 在伺服器上 setHealth 值變了就同步（T:286-293）
function Base:getHealth() return self._health or 500 end
function Base:getMaxHealth() return self._maxHealth or 500 end
function Base:setHealth(h) self._health = h end
function Thump:setMaxHealth(h) self._maxHealth = h end
function Thump:isThumpable() return self._isThumpable ~= false end
function Thump:setIsThumpable(b) self._isThumpable = b == true end
function Thump:setHealth(h)
    if h == self:getHealth() then return end
    self._health = h
    if isServer() and self:getObjectIndex() ~= -1 then W.thumpSyncs = W.thumpSyncs + 1; syncView(self) end
end

-- sprite 的 GarageDoor 屬性（第幾片）與是不是開著的那張（.tiles 的事實，D:614-626 開關差 8）：
-- 閘門照 build_barrier_tiles.py（車道 0-5、80-85 關，＋8 開；機箱、姿勢、替代 tile 160 起都沒有）；
-- 模型門照 build_model_gates.py（每 64 格一個區塊：格位 0-2 關、8-10 開）；
-- 原版捲門每款北向、西向的第 1 片起連續三張（同 Barrier.lua ROLL_STYLES）
local VANILLA_GARAGE = { industry_trucks_01 = { 35, 32 }, walls_garage_01 = { 19, 16, 51, 48 } }
local MODEL_SETS = {}
for _, s in ipairs({ "barrier2", "roll2f_industry", "roll2f_green", "roll2f_white", "gate_a", "gate_b", "gate_c", "gate_d", "gate_e" }) do
    MODEL_SETS["MinidoracatKnoxPass_" .. s] = true
end
for _, look in ipairs({ "a", "b", "c", "d", "f", "g", "ablack" }) do   -- 滑動門：2 樓層 × 寬組 34／6 × 7 外觀 × 左右收
    for _, mid in ipairs({ "1_%s34", "1_%s6", "2_%s34", "2_%s6" }) do
        for _, side in ipairs({ "l", "r" }) do MODEL_SETS["MinidoracatKnoxPass_slide" .. string.format(mid, look) .. side] = true end
    end
end
for _, c in ipairs({ "black", "grey", "brown", "red", "orange", "yellow", "lightbrown", "pink", "purple", "blue", "lightblue", "cyan", "turquoise" }) do
    MODEL_SETS["MinidoracatKnoxPass_roll2f_" .. c] = true   -- 上色款（2026-11-01）：捲門 13 色，鐵網大門再加綠、白共 15 色
    MODEL_SETS["MinidoracatKnoxPass_gate_a" .. c] = true
end
MODEL_SETS.MinidoracatKnoxPass_gate_agreen, MODEL_SETS.MinidoracatKnoxPass_gate_awhite = true, true
function garageProps(prefix, i)
    if prefix == "MinidoracatKnoxPass_barrier" then
        local rel = i % 80
        if i >= 160 or rel == 6 or rel == 7 or rel > 13 then return nil, false end
        local open = rel >= 8
        return (open and rel - 8 or rel) % 3 + 1, open
    end
    if MODEL_SETS[prefix] then
        local slot = i % 64
        if slot <= 2 then return slot + 1, false end
        if slot >= 8 and slot <= 10 then return slot - 7, true end
        return nil, false
    end
    for _, first in ipairs(VANILLA_GARAGE[prefix] or {}) do
        for k = 0, 2 do
            if i == first + k then return k + 1, false end
            if i == first + k + 8 then return k + 1, true end
        end
    end
    return nil, false
end

IsoDoor = {
    getDoubleDoorIndex = function(o)
        if o and o._group and o._square then return o._index end
        return -1
    end,
    getDoubleDoorObject = function(o, i)
        if IsoDoor.getDoubleDoorIndex(o) == -1 then return nil end
        return o._group.pieces[i]
    end,
    isDoubleDoorObstructed = function(o) return o._group.obstructed == true end,
    -- 車庫門 index：看目前 sprite 的 GarageDoor 值（關門圖 1–3、開門圖 4–6）與 open 欄位，開著配關門圖回 -1（D:3035-3061）。
    -- 只對被 setOpen 改過的片照這條算（_rawOpen）：其他測試直接設 _open 當成已同步，沒換圖。Prev 往 x-1／y+1、Next 往 x+1／y-1（D:3064-3144）
    getGarageDoorIndex = function(o)
        if not (o and o._garage and o._square) then return -1 end
        if not (o._rawOpen and o._openName) then return o._garage end
        local v = o._garage + (o:getSprite():getName() == o._openName and 3 or 0)
        if not o._open then return v end
        return v >= 4 and v - 3 or -1
    end,
    getGarageDoorPrev = function(o)
        local idx = IsoDoor.getGarageDoorIndex(o)
        if idx == -1 or idx == 1 then return nil end
        local sq = o._square
        local n = getCell():getGridSquare(sq._x - (o._north and 1 or 0), sq._y + (o._north and 0 or 1), sq._z)
        if not n then return nil end
        for _, x in ipairs(n._objects) do
            if instanceof(x, "IsoDoor") and x._north == o._north and IsoDoor.getGarageDoorIndex(x) <= idx then return x end
        end
        return nil
    end,
    getGarageDoorNext = function(o)
        local idx = IsoDoor.getGarageDoorIndex(o)
        if idx == -1 or idx == 3 then return nil end
        local sq = o._square
        local n = getCell():getGridSquare(sq._x + (o._north and 1 or 0), sq._y - (o._north and 0 or 1), sq._z)
        if not n then return nil end
        for _, x in ipairs(n._objects) do
            if instanceof(x, "IsoDoor") and x._north == o._north and IsoDoor.getGarageDoorIndex(x) >= idx then return x end
        end
        return nil
    end,
    getGarageDoorFirst = function(o)   -- D:3146-3161
        local idx = IsoDoor.getGarageDoorIndex(o)
        if idx == -1 then return nil end
        if idx == 1 then return o end
        local prev = IsoDoor.getGarageDoorPrev(o)
        while prev do
            if IsoDoor.getGarageDoorIndex(prev) == 1 then return prev end
            prev = IsoDoor.getGarageDoorPrev(prev)
        end
        return o
    end,
    -- IsoDoor(cell, sq, IsoSprite, north)（D:610-626）：不加進格子（呼叫端 AddSpecialObject）；GarageDoor 的開關 sprite 差 8。
    -- 建構子照沙盒 lockedHouses 可能上鎖（D:641-661），這裡一律鎖上，證明 MOD 有解；health 預設 500（D:629-630）。
    -- 給圖塊名的那一版（D:664-709）不上鎖
    new = function(_, sq, sprite, north)
        local named = type(sprite) == "string"
        if named then sprite = getSprite(sprite) end
        local prefix, i = string.match(sprite:getName(), "^(.-)_(%d+)$")
        i = tonumber(i)
        local gd, open = garageProps(prefix, i)
        local closed = open and i - 8 or i
        local d = new("IsoDoor", Door, {
            _open = open, _locked = not named, _lockedByKey = not named, _keyId = -1, _modData = {}, _north = north, _square = sq,
            _obstructed = false, _view = { modData = {} }, _spriteObj = sprite, _garage = gd, _health = 500,
            _closedName = prefix .. "_" .. closed, _openName = prefix .. "_" .. (closed + 8),
        })
        syncView(d)
        return d
    end,
}

-- 室內判定（IsoRegions）用到的 tile 屬性：地板一律有；原版車庫門片關著有 WallN／W，載入時補上 cutN／W（IsoWorld.java:913-918）；
-- walls_garage_01 開著只有 doorN／W，industry_trucks_01 開著是 DoorWallN／W（連帶設 cut，IsoWorld.java:940-957）
IsoFlagType = setmetatable({}, { __index = function(_, k) return k end })
ComponentType = setmetatable({}, { __index = function(_, k) return k end })
GameEntityFactory = {
    RemoveComponentType = function(o, t)
        o._removedComponents = o._removedComponents or {}
        o._removedComponents[t] = true
    end,
}
IsoPropertyType = setmetatable({}, { __index = function(_, k) return k end })
IsoObjectType = setmetatable({}, { __index = function(_, k) return "type." .. k end })
-- 看得穿的車道 tile 帶 doorTrans（build_barrier_tiles.py lane_props；build_model_gates.py slot_props 的 see_through：
-- 單臂與雙桿閘門、鐵網大門 A 與上色款、鐵欄杆 C、滑動門 a／c／f／g／ablack）。鋼板、木板、捲門沒有
local function seeThroughLane(prefix)
    if prefix == "MinidoracatKnoxPass_barrier" or prefix == "MinidoracatKnoxPass_barrier2" or prefix == "MinidoracatKnoxPass_gate_c"
        or string.match(prefix, "^MinidoracatKnoxPass_gate_a") then return true end
    local look = string.match(prefix, "^MinidoracatKnoxPass_slide%d_(%l+)%d+[lr]$")
    return look == "a" or look == "c" or look == "f" or look == "g" or look == "ablack"
end
-- 單一物件的 tile 屬性：Square:has 逐件看，IsoObject:getProperties（sprite 的屬性，IsoObject.java:3284-3286）看自己
local function objHas(o, flag)
    local sp = o.getSprite and o:getSprite()
    local prefix, i = string.match(sp and sp:getName() or "", "^(.-)_(%d+)$")
    local gd, open = garageProps(prefix, tonumber(i))
    if gd and VANILLA_GARAGE[prefix] then
        local side, industry = o._north and "N" or "W", prefix == "industry_trucks_01"
        if flag == "cut" .. side and (industry or not open) then return true end
        if flag == "DoorWall" .. side and industry and open then return true end
    end
    -- 二樓隱形牆（WallN／W 載入時連帶設 cut，IsoWorld.java:894-918；索引單數是 N 邊）；_flags＝測試放的牆或門框
    if prefix == "MinidoracatKnoxPass_upperwall" and flag == (tonumber(i) % 2 == 1 and "cutN" or "cutW") then return true end
    if flag == "doorTrans" and gd and seeThroughLane(prefix) then return true end
    return o._flags ~= nil and o._flags[flag] == true
end
function Square:has(flag)
    if flag == "solidfloor" then return true end
    if self._props and self._props[flag] then return true end
    for _, o in ipairs(self._objects) do
        if objHas(o, flag) then return true end
    end
    return false
end
function Square:isSolid() return self:has("solid") end
function Square:isSolidTrans() return self:has("solidtrans") end
-- 格子合併後的屬性（IsoGridSquare.getProperties，IsoGridSquare.java:9216-9218）：has 照 Square:has；set／unset 只動這格自己的那份
-- （「算室內」核對時暫時補的牆旗標，Gates.lua syncSquareAsWall）。原版照物件重建格子屬性（RecalcProperties）這裡不模擬
function Square:getProperties()
    local sq = self
    sq._props = sq._props or {}
    return {
        has = function(_, flag) return sq:has(flag) end,
        set = function(_, flag) sq._props[flag] = true end,
        unset = function(_, flag) sq._props[flag] = nil end,
    }
end
function Base:getProperties()
    local o = self
    return { has = function(_, flag) return objHas(o, flag) end }
end
function Square:HasStairsNorth() return false end
function Square:HasStairsWest() return false end
-- 引擎那一側（IsoRegions.java:241-349）：getSquareFlags 回記著的位元（沒有資料 -1）；squareChanged 位元和 previousFlags 不同才排
-- 工作（這裡直接寫入、W.regionJobs 加一），排了就把 previousFlags 歸 0；setPreviousFlags(nil) 是 0；MP client 什麼都不做。
-- 地下室（z < 0）不在室內判定裡：getSquareFlags 拿 z 當陣列索引，負數丟例外（DataRoot.java:400、DataChunk.java:124-126；
-- 引擎只在有那個 chunk 的資料時才丟，沒資料回 -1，DataRoot.java:394-408，mock 一律當有資料）。例外不會中斷 Lua：
-- MethodCaller.call 接住、記一大段錯誤、不回傳值（MethodCaller.java:34-49），Lua 拿到 nil 照樣往下跑；mock 照這樣記進
-- W.engineErrors、回 nil。squareChanged 的背景工作只收 z >= 0（IsoRegionWorker.java:379），previousFlags 照樣歸 0
local function engineRegionFlags(sq)
    if sq == nil then return 0 end
    local f = 16
    if sq:has("cutN") then f = f + (sq:has("DoorWallN") and 5 or 1) end
    if sq:has("cutW") then f = f + (sq:has("DoorWallW") and 10 or 2) end
    return f
end
IsoRegions = {
    getSquareFlags = function(x, y, z)
        if z < 0 then W.engineErrors = W.engineErrors + 1; return nil end
        return W.regions[x .. "," .. y .. "," .. z] or -1
    end,
    setPreviousFlags = function(sq) W.prevFlags = engineRegionFlags(sq) end,
    squareChanged = function(sq)
        if isClient() then return end
        local f = engineRegionFlags(sq)
        if f == W.prevFlags then return end
        if sq._z >= 0 then
            W.regions[sq._x .. "," .. sq._y .. "," .. sq._z] = f
            W.regionJobs = W.regionJobs + 1
        end
        W.prevFlags = 0
    end,
}

local function makeDoor(cls, x, y, opts)
    opts = opts or {}
    local d = makePiece(cls, x, y, true, opts.z)
    d._hoppable, d._buildingKeyId = opts.hoppable, opts.buildingKeyId
    if opts.keyId then d._keyId = opts.keyId end
    if opts.lockedByKey then d._lockedByKey, d._locked = true, true end
    if opts.locked then d._locked = true end
    syncView(d)
    return d
end
local function makeDouble(cls, x, y)
    local g = { pieces = {}, cls = cls, x = x, y = y }
    for i = 1, 4 do
        local p = makePiece(cls, x + i - 1, y, true)
        p._group, p._index = g, i
        g.pieces[i] = p
    end
    return g
end
-- 車庫門三片 (x..x+2, y, z)：第 1 片、中間片、最後一片；地圖上的車庫門關著就是 locked（CellLoader.java:101-104）
local function makeGarage(x, y, z)
    local gg = { pieces = {} }
    for i = 1, 3 do
        local p = makePiece("IsoDoor", x + i - 1, y, true, z)
        p._garage, p._gg, p._locked = i, gg, true
        syncView(p)
        gg.pieces[i] = p
    end
    return gg
end

-- ===== 車輛 =====
local Part = {}
Part.__index = Part
function Part:getInventoryItem() return self._item end
function Part:setCondition(c) self._condition = c end
function Part:getId() return self._id end
function Part:getIndex() return self._index or 30 end
-- VehiclePart.setModelVisible → BaseVehicle.setModelVisible（VehiclePart.java:467-470、BaseVehicle.java:1719-1766）：
-- 零件腳本沒有這個 model id 就不動；已顯示再開、沒顯示再關直接返回、不標記同步；真的變了才標記 updateFlags 64（W.modelFlags）。
-- 顯示一個 file 是 nil 的 model＝客戶端畫車時 NPE 踢回主選單：零件沒有 parent 時 ModelInfo.getAnimationPlayer
-- 用 scriptModel.file（BaseVehicle.java:11951-11960）→ getModelScript(null)（ScriptBucketCollection.java:73），記進 W.npe
function Part:setModelVisible(id, visible)
    local m = self._scriptPart and self._scriptPart.models and self._scriptPart.models[id]
    if not m then return end
    self._shown = self._shown or {}
    if (self._shown[id] == true) == visible then return end
    if visible and m.file == nil then W.npe[#W.npe + 1] = id end
    self._shown[id] = visible or nil
    W.modelFlags = W.modelFlags + 1
end

local Vehicle = {}
Vehicle.__index = Vehicle
function Vehicle:getX() return self._x end
function Vehicle:getY() return self._y end
function Vehicle:getZ() return self._z end
function Vehicle:getId() return self._id end
function Vehicle:getDriver() return self._seats[0] end
function Vehicle:getPartById(id) return self._parts[id] end
function Vehicle:getScriptName() return self._script end
function Vehicle:getScript() return self._vscript end
function Vehicle:getBatteryCharge() return self._battery end
function Vehicle:transmitPartUsedDelta() if isServer() then W.partDeltas = W.partDeltas + 1 end end   -- BaseVehicle.java:8284-8293
function Vehicle:isIntersectingSquare(x, y, z) return vehicleCovers(self, x, y, z) end
-- 拖著的車（BaseVehicle.java vehicleTowing；原版掛拖車在伺服器上 addPointConstraint 建立，server/Vehicles/VehicleCommands.lua:341）
function Vehicle:getVehicleTowing() return self._towing end
-- 車頭朝向：getForwardVector(out) 寫入出參數，Vector3f 的 x、z 是世界 x、y（BaseVehicle.java:4320；
-- 家族 MDAD_Driver.lua 同寫法）。假車預設朝北（y 減少），大門都在車的北邊
function Vehicle:getForwardVector(out)
    out._x, out._y, out._z = self._fx, 0, self._fy
    return out
end
local Vector3f = {}
Vector3f.__index = Vector3f
function Vector3f:x() return self._x end
function Vector3f:y() return self._y end
function Vector3f:z() return self._z end
local vecOut = 0
BaseVehicle = {   -- 物件池（BaseVehicle.java:517、529）；計數證明有借有還
    allocVector3f = function()
        vecOut = vecOut + 1
        return setmetatable({ _x = 0, _y = 0, _z = 0 }, Vector3f)
    end,
    releaseVector3f = function() vecOut = vecOut - 1 end,
}

local function makeVehicle(x, y, opts)
    opts = opts or {}
    local v = new("BaseVehicle", Vehicle, {
        _x = x, _y = y, _z = 0, _id = W.nextVid, _seats = {}, _script = opts.script or "Base.CarNormal", _battery = opts.battery or 0.8,
        _fx = 0, _fy = -1,
        _parts = {
            KnoxPassTag = setmetatable({ _id = "KnoxPassTag" }, Part),
            Battery = setmetatable({ _id = "Battery" }, Part),
        },
    })
    W.nextVid = W.nextVid + 1
    if opts.tag then v._parts.KnoxPassTag._item = newItem(opts.tagType or TAG, opts.tag) end
    -- opts.vscript：注入過的車型腳本，零件帶它的 KnoxPassTag 零件腳本（7 個 Dock model）與在腳本裡的索引
    local vs, tagPart = opts.vscript, v._parts.KnoxPassTag
    v._vscript = vs
    for i, p in ipairs(vs and vs._parts or {}) do
        if p.id == "KnoxPassTag" then tagPart._scriptPart, tagPart._index = p, i - 1 end
    end
    tagPart._index = opts.index or tagPart._index
    W.vehicles[#W.vehicles + 1] = v
    return v
end
function getVehicleById(id)
    for _, v in ipairs(W.vehicles) do if v._id == id then return v end end
    return nil
end
local function seat(p, v, idx)
    v._seats[idx or 0] = p
    p._vehicle = v
    p._x, p._y = v._x, v._y
end
local function unseat(p)
    local v = p._vehicle
    for k, x in pairs(v._seats) do if x == p then v._seats[k] = nil end end
    p._vehicle = nil
end
local function moveCar(v, x, y)
    v._x, v._y = x, y
    for _, p in pairs(v._seats) do p._x, p._y = x, y end
end

-- ===== 本機／線上玩家 =====
function getOnlinePlayers()
    if not isServer() then return javaList({}) end   -- SP 回空清單
    return javaList(W.players)
end
function getNumActivePlayers() return #W.locals end
function getSpecificPlayer(i) return W.locals[i + 1] end

-- ===== 載具腳本（零件注入）=====
local VScript = {}
VScript.__index = VScript
local function vec(x, y, z)
    return { x = function() return x end, y = function() return y end, z = function() return z end }
end
-- geo（選用）：加載後的公尺值 { scale, mo = {x,y,z}, ext = {...}, com = {...}, seat = {...} }；seat=nil 表示沒有 inside 位置
local function newScript(name, areas, parts, filler, geo)
    local s = setmetatable({ _name = name, _areas = areas, _parts = {}, _geo = geo }, VScript)
    for _, p in ipairs(parts) do s._parts[#s._parts + 1] = { id = p[1], area = p[2] } end
    for i = 1, filler or 0 do s._parts[#s._parts + 1] = { id = "Filler" .. i, area = "Engine" } end
    return s
end
local GEO_CAR = { scale = 1.82, mo = { 0, 0.4899, 0 }, ext = { 1.62, 1.1801, 4.74 }, com = { 0, 0.55, 0 }, seat = { 0.32, -0.2501, 0.16 } }
function VScript:getModelScale() return self._geo and self._geo.scale or 1 end
function VScript:getModelOffset() local g = self._geo; return g and vec(g.mo[1], g.mo[2], g.mo[3]) end
function VScript:getModel() local g = self._geo; return g and { getFile = function() return g.file end } end
function VScript:getExtents() local g = self._geo; return vec(g.ext[1], g.ext[2], g.ext[3]) end
function VScript:getCenterOfMassOffset() local g = self._geo; return vec(g.com[1], g.com[2], g.com[3]) end
function VScript:getPassengerCount() return self._geo and 1 or 0 end
function VScript:getPassenger(_)
    local seat = self._geo.seat
    return { getPositionById = function(_, id)
        if id ~= "inside" or not seat then return nil end
        return { getOffset = function() return vec(seat[1], seat[2], seat[3]) end }
    end }
end
function VScript:getFullName() return self._name end
function VScript:getPartCount() return #self._parts end
function VScript:getPartById(id)
    for _, p in ipairs(self._parts) do if p.id == id then return p end end
    return nil
end
function VScript:getAreaById(id)
    for _, a in ipairs(self._areas) do if a == id then return a end end
    return nil
end
function VScript:getAreaCount() return #self._areas end
function VScript:getArea(i)
    local id = self._areas[i + 1]
    return { getId = function() return id end }
end
function VScript:copyPartsFrom(tmpl, id)   -- 同 id 整個換成 copy、新 id 就 add（VehicleScript.java:~1270、makeCopy :2381-2388）
    W.copyCalls = W.copyCalls + 1
    local src = tmpl:getPartById(id)
    local copy = { id = src.id, area = src.area, visible = src.visible, models = {} }
    for mid, m in pairs(src.models or {}) do
        copy.models[mid] = { file = m.file, offset = m.offset, rotate = m.rotate, scale = m.scale }
    end
    for i, p in ipairs(self._parts) do
        if p.id == id then
            self._parts[i] = copy
            return
        end
    end
    self._parts[#self._parts + 1] = copy
end
-- 對既有 part／model 只覆寫出現的欄位（VehicleScript.java:909-951、:693-722）；area 不是識別字就像 ScriptParser 一樣炸。
-- model 區塊的 id 不存在就新增一個 file 是 nil 的 model（LoadModel :693-699）
local function scriptFields(text, fn)
    for k, v in string.gmatch(text, "([%w_]+)%s*=%s*([^,\n]+),") do fn(k, v) end
end
local function vec3(v)
    local x, y, z = string.match(v, "^(%S+) (%S+) (%S+)$")
    return { tonumber(x), tonumber(y), tonumber(z) }
end
function VScript:Load(_, body)
    local id = string.match(body, "part%s+([%w_]+)")
    local part = self:getPartById(id)
    local top = string.gsub(body, "model%s+([%w_]+)%s*{(.-)}", function(mid, inner)
        part.models = part.models or {}
        local m = part.models[mid] or {}
        part.models[mid] = m
        scriptFields(inner, function(k, v)
            if k == "file" then m.file = v
            elseif k == "offset" then m.offset = vec3(v)
            elseif k == "rotate" then m.rotate = vec3(v)
            elseif k == "scale" then m.scale = tonumber(v) end
        end)
        return ""
    end)
    scriptFields(top, function(k, v)
        if k == "area" or k == "mechanicArea" then
            if not string.find(v, "^%a[%w_]*$") then error("ScriptParser: bad value " .. v) end
            if k == "area" then part.area = v end
        elseif k == "setAllModelsVisible" then
            part.visible = v == "true"
        end
    end)
end
-- 真正的 template（vehicle_knoxpass_parts.txt）：植入破壞時 KP_MEDIA 的暫存複本要連 ../scripts/vehicles 一起複製
local TEMPLATE_SRC = (function()
    local f = assert(io.open(MEDIA .. "/../scripts/vehicles/vehicle_knoxpass_parts.txt", "r"))
    local src = f:read("*a")
    f:close()
    return (string.gsub(src, "/%*.-%*/", ""))
end)()
local function templateScript()
    local t = setmetatable({ _name = "Base.KnoxPassParts", _areas = { "Engine" }, _parts = { { id = "KnoxPassTag" } } }, VScript)
    t:Load("KnoxPassParts", TEMPLATE_SRC)
    return t
end
-- template 的 lua／complete 欄位（例 "init"）指到的全域函式；找不到回 nil
local function templateHook(key)
    local f = _G
    for seg in string.gmatch(string.match(TEMPLATE_SRC, key .. " = ([%w_.]+),") or "", "[^.]+") do f = f and f[seg] end
    return f ~= _G and f or nil
end
-- spriteModels.txt 每一格（名稱＝tileset_索引，SpriteModels.java:81-96）的模型腳本名稱；加速版（虛擬 tileset
-- MinidoracatKnoxPassFast_*，build_barrier_tiles.py FAST_TILESET）只認真正登錄在檔案裡的名稱。
-- 檔案不在（植入破壞的暫存複本）就一個都沒有
local SM_MODEL, FAST_SM = (function()
    local models, fast = {}, {}
    local f = io.open(MEDIA .. "/../../../common/media/spriteModels.txt", "r")
    if not f then return models, fast end
    local src = f:read("*a")
    f:close()
    for block in string.gmatch(src, "tileset%s*{(.-)\n    }") do
        local name = string.match(block, "name = ([%w_]+),")
        for c, r, m in string.gmatch(block, "xy = (%d+) (%d+),%s*modelScript = ([%w_.]+),") do
            local key = name .. "_" .. (tonumber(c) + 8 * tonumber(r))
            models[key] = m
            if string.match(name, "^MinidoracatKnoxPassFast_") then fast[key] = true end
        end
    end
    return models, fast
end)()
local function mockSpriteModel(model)
    return { _time = 0, _model = model,
        setAnimationTime = function(s, t) s._time = t; W.smSets = (W.smSets or 0) + 1 end,
        getAnimationTime = function(s) return s._time end,
        getModelScriptName = function(s) return s._model end,
        setModelScriptName = function(s, m) s._model = m end }
end
function getScriptManager()
    return {
        getVehicleTemplate = function(_, name)
            if name == "Base.KnoxPassParts" and W.template then return { getScript = function() return W.template end } end
            return nil
        end,
        getAllVehicleScripts = function() return javaList(W.scripts) end,
        -- 模型腳本 → mesh（W.modelScripts[名稱]＝mesh 字串；true＝有腳本但沒寫 mesh）
        getModelScript = function(_, name)
            local m = W.modelScripts and W.modelScripts[name]
            if not m then return nil end
            return { getMeshName = function() if m ~= true then return m end end }
        end,
        -- spriteModels.txt 的每個 tile 都登錄成名稱「tileset_索引」的 SpriteModel 腳本物件（SpriteModels.java:81-96）；
        -- 同名回同一個物件。setAnimationTime 改的就是畫面用的那個（IsoObject.getSpriteModel 照名稱取，IsoObject.java:6258-6264）；
        -- 模型名稱照檔案（SpriteModel.java:39），setModelScriptName 改了之後畫面照新名稱取模型（IsoObjectModelDrawer.java:101）
        getSpriteModel = function(_, name)
            if not string.match(name, "^MinidoracatKnoxPass_") and not FAST_SM[name] then return nil end
            W.spriteModels = W.spriteModels or {}
            local sm = W.spriteModels[name]
            if not sm then
                sm = mockSpriteModel(SM_MODEL[name])
                W.spriteModels[name] = sm
            end
            return sm
        end,
    }
end
-- 同一格的 tile 那份（SpriteModelsFile.Tile.spriteModel，IsoSprite.spriteModel 指的就是它，門靜止時畫它：
-- IsoObject.java:6266-6272）：載入時腳本那份從它複製（SpriteModels.java:85-88），之後兩份互不相干，
-- 只有 SpriteModelManager 拿得到（LuaManager.java:2404）。模組 ID 照引擎：原版 "game" 加各 MOD
local SM_MOD_ID, SM_TILESETS = "MinidoracatKnoxPassFor42", {}
for name in pairs(SM_MODEL) do SM_TILESETS[string.match(name, "^(.+)_%d+$")] = true end
SpriteModelManager = { getInstance = function()
    local function known(id, ts) return id == SM_MOD_ID and SM_TILESETS[ts] == true end
    return {
        getModIDs = function() return javaList({ "game", SM_MOD_ID }) end,
        findTileset = function(_, id, ts) return known(id, ts) and { name = ts } or nil end,
        getTileProperties = function(_, id, ts, col, row)
            local name = ts .. "_" .. math.floor(col + 8 * row)
            if not known(id, ts) or not SM_MODEL[name] then return nil end
            W.tileModels = W.tileModels or {}
            W.tileModels[name] = W.tileModels[name] or mockSpriteModel(SM_MODEL[name])
            return W.tileModels[name]
        end,
    }
end }

-- ===== GOS（零物件系統）與存檔 =====
local SAVE = {}       -- 模擬 gos_<name>.bin
local systems = {}
local function persist(v)
    if type(v) ~= "table" then
        assert(type(v) ~= "function", "GOS 存檔不能存函式")
        return v
    end
    assert(classOf[v] == nil, "GOS 存檔不能存 Java 物件")
    local t = {}
    for k, x in pairs(v) do t[k] = persist(x) end
    return t
end
local JSystem = {}
JSystem.__index = JSystem
function JSystem:getModData() return self._md end
function JSystem:setModDataKeys(list)
    self._keys = {}
    for _, k in ipairs(list) do self._keys[k] = true end
end
function JSystem:setObjectModDataKeys() end
function JSystem:setObjectSyncKeys() end
function JSystem:getObjectCount() return 0 end
SGlobalObjects = {
    registerSystem = function(name)   -- 讀入 gos_<name>.bin（SGlobalObjectSystem.java:240）
        local sys = setmetatable({ _name = name, _keys = {}, _md = SAVE[name] and persist(SAVE[name]) or {} }, JSystem)
        systems[#systems + 1] = sys
        return sys
    end,
    getSystemCount = function() return #systems end,
    getSystemByIndex = function(i) return systems[i + 1] end,
}
local function saveWorld()   -- 只存白名單鍵（SGlobalObjectSystem.java:210-220）
    for _, sys in ipairs(systems) do
        local data = {}
        for k in pairs(sys._keys) do data[k] = persist(sys._md[k]) end
        SAVE[sys._name] = data
    end
end

-- 原版 server/Map/SGlobalObjectSystem.lua 與 shared/ISBaseObject.lua 的最小複本（MOD 用到的路徑）
local FAKE_MODULES = {
    ["Map/SGlobalObjectSystem"] = function()
        ISBaseObject = { Type = "ISBaseObject" }
        function ISBaseObject:derive(t)
            local o = {}
            setmetatable(o, self)
            self.__index = self
            o.Type = t
            o.SuperType = self
            return o
        end
        SGlobalObjectSystem = ISBaseObject:derive("SGlobalObjectSystem")
        function SGlobalObjectSystem:new(name)
            local system = SGlobalObjects.registerSystem(name)
            local o = system:getModData()
            setmetatable(o, self)
            self.__index = self
            o.system = system
            o.systemName = name
            o.wantNoise = getDebug()
            o:initSystem()
            o:initLuaObjects()
            return o
        end
        function SGlobalObjectSystem:initSystem() end
        function SGlobalObjectSystem:initLuaObjects()
            for i = 1, self.system:getObjectCount() do self:newLuaObject(nil) end
        end
        function SGlobalObjectSystem.RegisterSystemClass(luaClass)
            for i = 1, SGlobalObjects.getSystemCount() do
                local system = SGlobalObjects.getSystemByIndex(i - 1)
                if system:getModData().Type == luaClass.Type then
                    luaClass.instance = system:getModData()
                    return
                end
            end
            Events.OnSGlobalObjectSystemInit.Add(function() luaClass.instance = luaClass:new() end)
        end
    end,
    ["TimedActions/ISDestroyStuffAction"] = function()
        ISDestroyStuffAction = {}
        function ISDestroyStuffAction:complete()   -- ISDestroyStuffAction.lua:111-…：只移走被敲的那一個
            if self.item == nil then return false end
            self.item:getSquare():transmitRemoveItemFromSquare(self.item)
            return true
        end
    end,
    -- 原版拆解（ISDismantleAction.lua:47-96）：先照 buildMaterials 掉料，再移走物件。這裡記呼叫次數，看 Barrier.lua 的包裝擋下還是放行
    ["TimedActions/ISDismantleAction"] = function()
        ISDismantleAction = { calls = 0 }
        function ISDismantleAction:complete()
            ISDismantleAction.calls = ISDismantleAction.calls + 1
            for t in pairs(self.thumpable:getBuildMaterials()) do self.thumpable:getSquare():AddWorldInventoryItem(t, 0, 0, 0) end
            self.thumpable:getSquare():transmitRemoveItemFromSquare(self.thumpable)
            return true
        end
    end,
    -- 原版建造驗證只留本 MOD 接的那一段（ISBuildIsoEntity.lua:177-197）：對一格呼叫 SpriteConfig 的 OnIsValid。整座的 isValid
    -- （:444-485）與游標的地面格線（:62）都逐格呼叫它。
    -- 建造物件 { player＝客戶端的玩家序號／伺服器 BuildAction.parse 放的交易玩家（BuildAction.java:161） }
    ["BuildingObjects/ISBuildIsoEntity"] = function()
        ISBuildIsoEntity = {}
        function ISBuildIsoEntity:isValidPerSquare(square, tileInfo)
            return MinidoracatKnoxPass.Barrier.onIsValid({ square = square, tileInfo = tileInfo })
        end
    end,
    ["BuildingObjects/ISDestroyCursor"] = function()
        ISDestroyCursor = {}
        function ISDestroyCursor:canDestroy() return true end   -- 原版判斷（ISDestroyCursor.lua:293-362）此處一律放行
    end,
    ["Moveables/ISMoveableSpriteProps"] = function()
        ISMoveableSpriteProps = {}
        -- 搬起玩家建造的物件：耐久與 modData 記進物品，放下時照它設回（ISMoveableSpriteProps.lua:1306-1333、:1339-1355；這裡只抄這兩項）
        function ISMoveableSpriteProps:saveThumpableParameters(t, obj)
            t.health, t.maxHealth = obj:getHealth(), obj:getMaxHealth()
            if obj:hasModData() then
                t.modData = {}
                for k, v in pairs(obj:getModData()) do t.modData[k] = v end
            end
        end
        -- 傢俱模式的拆解（ISMoveableSpriteProps.lua:4320-4357）：同 ISDismantleAction，先掉料再移走。記呼叫次數
        ISThumpableSpriteProps = { calls = 0 }
        function ISThumpableSpriteProps:scrapObjectViaCursor()
            ISThumpableSpriteProps.calls = ISThumpableSpriteProps.calls + 1
            for t in pairs(self.object:getBuildMaterials()) do self.object:getSquare():AddWorldInventoryItem(t, 0, 0, 0) end
            self.object:getSquare():transmitRemoveItemFromSquare(self.object)
        end
    end,
}

-- ===== 載入受測程式碼 =====
local loaded = {}
function require(name)
    if loaded[name] then return true end
    loaded[name] = true
    if FAKE_MODULES[name] then
        FAKE_MODULES[name]()
        return true
    end
    for _, dir in ipairs({ "shared", "server" }) do   -- 刻意不載 client
        local chunk = loadfile(MEDIA .. "/" .. dir .. "/" .. name .. ".lua")
        if chunk then
            chunk()
            return true
        end
    end
    error("require 找不到: " .. name)
end

local KP
local MOD_FILES = {
    "MinidoracatKnoxPass/Core", "MinidoracatKnoxPass/Gates", "MinidoracatKnoxPass/Parts", "MinidoracatKnoxPass/ShootThrough",
    "MinidoracatKnoxPass/Ledger", "MinidoracatKnoxPass/Sensor", "MinidoracatKnoxPass/Server",
    "MinidoracatKnoxPass/Barrier", "MinidoracatKnoxPass/Fence", "MinidoracatKnoxPass/ReaderPost", "Items/MinidoracatKnoxPass_Distributions",
}
local CLIENT_FILES = { "MinidoracatKnoxPass/BarrierAnim" }   -- 只載不碰 UI 的 client 檔
-- 開機：Lua 全部重載（各檔 local 狀態歸零）→ OnGameBoot → 世界載入時 OnSGlobalObjectSystemInit
local function bootMod()
    for k in pairs(loaded) do loaded[k] = nil end
    for k in pairs(handlers) do handlers[k] = nil end
    for k in pairs(systems) do systems[k] = nil end
    MinidoracatKnoxPass, KnoxPassAPI, SGlobalObjectSystem, ISBaseObject = nil, nil, nil, nil
    ISDestroyStuffAction, ISDismantleAction, ISDestroyCursor, ISMoveableSpriteProps = nil, nil, nil, nil
    ISBuildIsoEntity = nil
    -- 原版撬開判定（ISForceOpen.lua:48-77）這裡只記呼叫次數、回標記，看 Server.lua 的包裝放行（呼叫原函式）還是擋下（不呼叫）
    ISForceOpen = { calls = 0, attempt = function() ISForceOpen.calls = ISForceOpen.calls + 1; return "orig" end }
    for _, name in ipairs(MOD_FILES) do require(name) end
    if MODE ~= "server" then
        for _, name in ipairs(CLIENT_FILES) do assert(loadfile(MEDIA .. "/client/" .. name .. ".lua"))() end
    end
    KP = MinidoracatKnoxPass
    fire("OnGameBoot")
    fire("OnSGlobalObjectSystemInit")
end
local function restart()
    saveWorld()
    bootMod()
end
local function freshWorld(mode)
    MODE = mode or "server"
    W = newWorld()
    for k in pairs(SAVE) do SAVE[k] = nil end
    SandboxVars = { MinidoracatKnoxPass = {} }
    bootMod()
end

-- ===== 測試工具 =====
local failures = 0
local function check(ok, label)
    if ok then out("  PASS  " .. label)
    else failures = failures + 1; out("  FAIL  " .. label) end
end

local function step(fn)
    nowMs = nowMs + 250
    -- 車庫門 client 回送的狀態到伺服器：伺服器照單全收，整條鏈照回送的開關與鑰匙鎖改（GameServer.java:2991-3010、
    -- D:1586-1588、1612-1636），再轉給來源以外的客戶端（D:1659-1670；沒有 from 的手工回送算第一個客戶端）。
    -- 回送把開著的門關上的次數記在 W.echoClosed；還沒到時間的留著，套用途中新排的接在後面
    local echo, later = W.echo, {}
    W.echo = nil
    for _, e in ipairs(echo or {}) do
        if e.due > nowMs then
            later[#later + 1] = e
        else
            local chain = garageChain(e[1])
            e[1]._lastPlayerId = 7   -- 伺服器把回送者記成那片的 lastPlayerOnlineId（D:1572），之後同步那片都帶著
            if chain[1]._open and not e[3] then W.echoClosed = W.echoClosed + 1 end
            for _, p in ipairs(chain) do
                p._locked, p._lockedByKey, p._open = e[2], e[2], e[3]
                if p._closedName then p._spriteObj = namedSprite(p._open and p._openName or p._closedName) end
            end
            for _, c in ipairs(clientList()) do
                if c ~= (e.from or CLIENT_A) then deliver(c, e[1], e[3], e[2]) end
            end
        end
    end
    for _, e in ipairs(W.echo or {}) do later[#later + 1] = e end
    W.echo = #later > 0 and later or nil
    if fn then fn() end
    fire("OnTick")
end
local function runMs(ms, fn)
    for _ = 1, math.floor(ms / 250) do step(fn) end
end

-- 送 client 指令；回傳最後一則 result 與 state
local function cmd(player, command, args)
    local from = #W.sent + 1
    fire("OnClientCommand", "MinidoracatKnoxPass", command, player, args)
    local res, st
    for i = from, #W.sent do
        local s = W.sent[i]
        if s.cmd == "result" then res = s.args elseif s.cmd == "state" then st = s.args end
    end
    return res or {}, st
end

-- 在 (x, 100) 放門（或雙開門），擁有者站旁邊安裝讀頭
local function gate(x, opts)
    opts = opts or {}
    local door, clicked
    if opts.garage then
        local gg = makeGarage(x, 100)
        door, clicked = gg.pieces[1], gg.pieces[opts.click or 1]
    elseif opts.double then
        local g = makeDouble(opts.cls or "IsoDoor", x, 100)
        door, clicked = g.pieces[1], g.pieces[opts.click or 1]
    else
        door = makeDoor(opts.cls or "IsoDoor", x, 100, opts)
        clicked = door
    end
    if opts.power ~= false then square(x, 100, 0)._grid = true end
    local owner = opts.owner or newPlayer(opts.name or ("owner" .. x), x, 102)
    local reader = owner._inv:AddItem(opts.reader or READER)
    local res = cmd(owner, "install", { x = clicked._square._x, y = 100, z = 0, index = clicked:getObjectIndex(), itemId = reader:getID() })
    local g = { door = door, key = res.key, owner = owner, res = res, group = door._group or door._gg }
    local rec = KP.Ledger.get(res.key)
    if rec then g.cx, g.cy = rec.cx, rec.cy end
    return g
end
local function rec(g) return KP.Ledger.get(g.key) end
local function car(g, d, opts) return makeVehicle(g.cx, g.cy + d, opts) end
local function register(g, v) return cmd(g.owner, "register", { key = g.key, vehicleIds = { v:getId() } }) end
local function driver(v, name)
    local p = newPlayer(name or ("driver" .. v._id), 0, 0)
    seat(p, v, 0)
    return p
end
local function charge(v) return v._parts.KnoxPassTag._item:getCurrentUsesFloat() end
local function near(a, b) return math.abs(a - b) < 1e-6 end
local function pieces(g)
    if g.group then return g.group.pieces end
    return { g.door }
end
local function allPieces(g, fn)
    for _, p in ipairs(pieces(g)) do if not fn(p) then return false end end
    return true
end
local function clean(from, label)
    check(W.nilToggles == 0 and not logHas("failed", from), label .. "：沒有 ToggleDoor(nil)、沒有被吞掉的例外")
end

-- ===== 情境 =====
local function scenarioParts()
    out("情境：感應盒零件槽注入")
    freshWorld()
    local car1 = newScript("Base.CarNormal", { "Engine", "SeatFrontLeft" }, { { "Battery", "Engine" } }, nil, GEO_CAR)
    W.scripts = { car1 }
    local from = #logLines + 1
    fire("OnGameBoot")
    check(car1:getPartById("KnoxPassTag") == nil and logHas("ABORT", from), "沒有 template 時不注入並記 ABORT")

    W.template = templateScript()
    local van = newScript("Base.Van", { "TruckBed", "Engine" }, { { "Battery", "Engine" } }, nil,
        { scale = 1.82, mo = { 0, 0.6699, 0 }, ext = { 1.7001, 1.32, 4.2401 }, com = { 0, 0.6599, 0 }, seat = { 0.35, -0.18, 0.77 } })
    local weird = newScript("Mod.Weird", { "Bad-Area", "Rear_Seat" }, { { "Battery", "Engine" } })
    local bike = newScript("Base.Bicycle", { "SeatFrontLeft" }, {})
    local foreign = newScript("Mod.Foreign", { "SeatFrontLeft" }, { { "Battery", "Engine" }, { "KnoxPassTag", "Trunk" } })
    local foreignPart = foreign:getPartById("KnoxPassTag")
    local big = newScript("Mod.Big", { "Engine" }, { { "Battery", "Engine" } }, 253, GEO_CAR)    -- 254 → 255
    local huge = newScript("Mod.Huge", { "Engine" }, { { "Battery", "Engine" } }, 254)  -- 255 → 256
    local noArea = newScript("Mod.NoArea", {}, { { "Battery", "Engine" } })
    local noSeat = newScript("Mod.NoSeat", { "Engine" }, { { "Battery", "Engine" } }, nil,
        { scale = 1.82, mo = { 0, 0.5, 0 }, ext = { 1.6, 1.2, 4.7 }, com = { 0, 0.55, 0 }, seat = nil })
    local edge127 = newScript("Mod.Edge127", { "Engine" }, { { "Battery", "Engine" } }, 126, GEO_CAR)  -- 新槽索引 127
    local edge128 = newScript("Mod.Edge128", { "Engine" }, { { "Battery", "Engine" } }, 127, GEO_CAR)  -- 新槽索引 128
    local nose = newScript("Mod.Nose", { "Engine" }, { { "Battery", "Engine" } }, nil,
        { scale = 1.82, mo = { 0, 0.4899, 0 }, ext = { 1.62, 1.1801, 4.74 }, com = { 0, 0.55, 0 }, seat = { 0.32, -0.25, 3.0 } })
    local function geoFile(file)
        local g = {}
        for k, v in pairs(GEO_CAR) do g[k] = v end
        g.file = file
        return g
    end
    local sedan = newScript("Base.CarNormal", { "SeatFrontLeft" }, { { "Battery", "Engine" } }, nil, geoFile("Vehicles_CarNormal"))
    local modCar = newScript("Mod.Car", { "SeatFrontLeft" }, { { "Battery", "Engine" } }, nil, geoFile("ModCar_Body"))
    -- MOD 車：93fordF350 的模型腳本 93fordF350Base → mesh（E2E 範本伺服器有載入，實機可對照）
    local F350_MESH = "vehicles/Vehicles_93fordF350_Body|f350_crewcab_body"
    local f350 = newScript("Base.93fordF350", { "SeatFrontLeft" }, { { "Battery", "Engine" } }, nil, geoFile("93fordF350Base"))
    W.modelScripts = { ["93fordF350Base"] = F350_MESH }
    W.scripts = { car1, noSeat, van, weird, bike, foreign, big, huge, noArea, edge127, edge128, nose, sedan, modCar, f350 }
    from = #logLines + 1
    fire("OnGameBoot")
    local function area(s)
        local p = s:getPartById("KnoxPassTag")
        return p and p.area
    end
    check(area(car1) == "SeatFrontLeft", "有電瓶的車注入，area 優先 SeatFrontLeft")
    check(area(van) == "Engine", "沒有 SeatFrontLeft 時用 Engine")
    check(area(weird) == "Rear_Seat", "都沒有時取第一個識別字形狀的 area（跳過 Bad-Area）")
    check(bike:getPartById("KnoxPassTag") == nil, "沒有電瓶的腳本不注入")
    check(foreign:getPartById("KnoxPassTag") == foreignPart and foreignPart.area == "Trunk" and logHas("CONFLICT", from),
        "已有別人的 KnoxPassTag：記 CONFLICT、原零件不動")
    check(big:getPartCount() == 255 and area(big) == "Engine", "注入後剛好 255 個零件仍可注入")
    check(huge:getPartById("KnoxPassTag") == nil and huge:getPartCount() == 255, "超過 255 個零件上限的腳本跳過")
    check(noArea:getPartById("KnoxPassTag") == nil, "沒有任何合法 area 的腳本跳過")

    -- 擋風玻璃上的固定座模型：offset＝(目標點－模型 offset)/車輛 scale、scale＝1/車輛 scale（Parts.lua KP.dockPlacement）。
    -- 第 1 個回傳值：這個車型裝上黑色感應盒後 KP.syncDock 有沒有顯示 Dock_Black（掛不掛模型）；位置取米白 Dock
    local function dock(s)
        local p = s:getPartById("KnoxPassTag")
        if not p then return nil end
        local v = makeVehicle(0, 0, { vscript = s, tag = 0.5, tagType = TAG .. "_Black" })
        local part = v._parts.KnoxPassTag
        KP.syncDock(v, part)
        local m = p.models.Dock
        return part._shown ~= nil and part._shown.Dock_Black == true, m.offset, m.scale, m.rotate
    end
    local function close(a, b) return a ~= nil and math.abs(a - b) < 0.0002 end
    local vis, off, sc, rot = dock(car1)
    -- CarNormal：高 0.55+1.1801/2-0.15=0.99005、前後 0.16+0.2*1.1801+0.043=0.43902（42.21 實測腳本值）
    check(vis == true and close(off[1], 0) and close(off[2], (0.99005 - 0.4899) / 1.82) and close(off[3], 0.43902 / 1.82)
        and close(sc, 1 / 1.82) and close(rot[1], -20), "轎車（model 沒寫 file）：offset／scale 由駕駛座、extents、車輛 scale 推算，傾角 -20")
    -- 查表：DockSpots.lua 的 Vehicles_CarNormal = { 0.2738, 0.2556, 49.2 }（重跑 dock_spots.py 換了值就同步改這裡）
    vis, off, sc, rot = dock(sedan)
    check(vis == true and close(off[1], 0) and close(off[2], 0.2738) and close(off[3], 0.2556) and close(sc, 1 / 1.82)
        and close(rot[1], -49.2) and rot[2] == 0 and rot[3] == 0, "原版車：查 DockSpots 表（offset 直接用表值、rotate.x＝負的玻璃後傾角）")
    local _, off2 = dock(car1)
    vis, off, sc, rot = dock(modCar)
    check(vis == true and close(off[2], off2[2]) and close(off[3], off2[3]) and close(rot[1], -20),
        "表裡沒有的 model file（MOD 車）退回腳本幾何公式")
    -- MOD 車查表：鍵＝模型腳本的 mesh（Parts.lua KP.dockPlacement → KP.DOCK_SPOTS_MOD）
    local want = KP.DOCK_SPOTS_MOD[F350_MESH]
    vis, off, sc, rot = dock(f350)
    check(want ~= nil and vis == true and close(off[1], 0) and close(off[2], want[1]) and close(off[3], want[2])
        and close(sc, 1 / 1.82) and close(rot[1], -want[3]), "MOD 車：model file → 模型腳本 mesh 查 DOCK_SPOTS_MOD（93fordF350）")
    local function formula(s)   -- 同一份幾何走公式的結果（modCar 的 file 沒有模型腳本）
        local _, y, z, _, rx = KP.dockPlacement(s)
        return close(y, off2[2]) and close(z, off2[3]) and close(rx, -20)
    end
    W.modelScripts = { ["93fordF350Base"] = "vehicles/SomeOtherMod_Body|body" }
    check(formula(f350), "同名不同 MOD：model 名一樣但 mesh 不同 → 不用表、退回公式")
    W.modelScripts = {}
    check(formula(f350), "MOD 車的 model 名查不到模型腳本 → 退回公式")
    W.modelScripts = { ["93fordF350Base"] = true }
    check(formula(f350), "模型腳本沒有 mesh（getMeshName 回 nil）→ 退回公式、不炸")
    W.modelScripts = { ["93fordF350Base"] = F350_MESH }
    vis, off = dock(van)
    check(vis == true and close(off[2], (0.6599 + 0.66 - 0.15 - 0.6699) / 1.82) and close(off[3], (0.77 + 0.264 + 0.043) / 1.82),
        "廂型車：每個車型有自己的 offset（template 改寫後各自複製）")
    check(dock(noSeat) == false, "推算不出位置（駕駛座沒有 inside）→ 有槽但不掛模型，不沿用上一台的設定")
    check(noSeat:getPartById("KnoxPassTag") ~= nil and dock(weird) == false, "沒有幾何的車型照樣有槽、不掛模型")
    check(dock(edge127) == true, "新槽索引 127：仍掛模型（有號 byte 上限，VehiclePartModels.java:31）")
    check(edge128:getPartById("KnoxPassTag") ~= nil and dock(edge128) == false and dock(big) == false,
        "新槽索引 ≥128：有槽但不掛模型，避免零件模型封包索引溢位")
    vis, off = dock(nose)
    check(vis == true and close(off[3], (4.74 / 2 - 0.3) / 1.82), "駕駛座推算超過車頭時夾在 extents 前緣後 0.3 m")
    check(logHas("nomodel=4", from), "log 記錄有槽但不掛模型的車型數")
    -- 7 色的 model 都寫到同一組位置、各自指向該色的模型腳本；setAllModelsVisible 一律 false（引擎不自動全開）
    local seven = true
    for _, s in ipairs({ car1, van, sedan, modCar, f350, nose, edge127, noSeat }) do
        local p = s:getPartById("KnoxPassTag")
        local base, n = p.models.Dock, 0
        for _ in pairs(p.models) do n = n + 1 end
        seven = seven and p.visible == false and n == #KP.COLORS
        for c = 0, #KP.COLORS - 1 do
            local m = p.models[KP.dockModelId(c)]
            seven = seven and m ~= nil and m.file == "MinidoracatKnoxPass.KnoxPassTagDock" .. KP.COLORS[c + 1].suffix
                and m.offset[1] == base.offset[1] and m.offset[2] == base.offset[2] and m.offset[3] == base.offset[3]
                and m.rotate[1] == base.rotate[1] and m.scale == base.scale
        end
    end
    check(seven and car1:getPartById("KnoxPassTag").models.Dock_Red.offset[2] ~= 0,
        "注入：7 個 Dock model 都寫到同一組 offset／rotate／scale、file 指向該色模型、setAllModelsVisible=false")
    check(#W.npe == 0, "沒有顯示過 file 是 nil 的零件模型")

    local copies, counts = W.copyCalls, {}
    for i, s in ipairs(W.scripts) do counts[i] = s:getPartCount() end
    fire("OnGameBoot")
    local same = W.copyCalls == copies
    for i, s in ipairs(W.scripts) do same = same and s:getPartCount() == counts[i] end
    check(same and area(car1) == "SeatFrontLeft", "第二次 OnGameBoot 冪等：不再複製、零件數不變")

    local part = setmetatable({}, Part)
    KP.onPartCreate(nil, part)
    check(part._condition == 100 and part._item == nil, "新零件槽是空的、condition 100")
end

-- 車上 Dock 模型跟著感應盒顏色（Parts.lua KP.syncDock）：7 個 model 只顯示裝著的那一色。
-- 呼叫點照引擎：template lua.init（addToWorld 與 repair 換了物品之後）、安裝／拆下 complete、零件 update
local function scenarioDock()
    out("情境：車上 Dock 模型跟著感應盒顏色")
    freshWorld()
    local from = #logLines + 1
    local tmpl = templateScript()
    local tp, files = tmpl:getPartById("KnoxPassTag"), true
    for c = 0, #KP.COLORS - 1 do
        local m = tp.models and tp.models[KP.dockModelId(c)]
        files = files and m ~= nil and m.file == "MinidoracatKnoxPass.KnoxPassTagDock" .. KP.COLORS[c + 1].suffix
    end
    check(files and tp.visible == false, "template：7 個 Dock<後綴> model 都寫了 file（該色模型腳本）、setAllModelsVisible=false")
    local init = templateHook("init")
    check(init == KP.syncDock and templateHook("create") == KP.onPartCreate and templateHook("update") == KP.onPartUpdate,
        "template 的 lua.init／create／update 指到 MOD 的函式")
    init = init or function() end   -- 沒接上時後面的載入／repair 斷言照樣跑、照樣 FAIL
    W.template = tmpl
    local sedan = newScript("Base.CarNormal", { "SeatFrontLeft" }, { { "Battery", "Engine" } }, nil, GEO_CAR)
    local noSeat = newScript("Mod.NoSeat", { "Engine" }, { { "Battery", "Engine" } }, nil,
        { scale = 1.82, mo = { 0, 0.5, 0 }, ext = { 1.6, 1.2, 4.7 }, com = { 0, 0.55, 0 }, seat = nil })
    W.scripts = { sedan, noSeat }
    fire("OnGameBoot")
    local function shown(part)
        local ids = {}
        for id in pairs(part._shown or {}) do ids[#ids + 1] = id end
        table.sort(ids)
        return table.concat(ids, ",")
    end

    -- 安裝黑色 → 只有 Dock_Black；拆下 → 全關；換裝橘色 → 只有 Dock_Orange（原版先換物品再呼叫 complete）
    local v = makeVehicle(0, 0, { vscript = sedan })
    local part = v._parts.KnoxPassTag
    local black = newItem(TAG .. "_Black", 0.5)
    part._item = black
    KP.onTagInstalled(v, part)
    check(shown(part) == "Dock_Black", "裝上黑色感應盒：只顯示 Dock_Black")
    part._item = nil
    KP.onTagUninstalled(v, part, black)
    check(shown(part) == "", "拆下：7 個 Dock 全關")
    part._item = newItem(TAG .. "_Orange", 0.5)
    KP.onTagInstalled(v, part)
    check(shown(part) == "Dock_Orange", "換裝橘色：只顯示 Dock_Orange")
    local flags = W.modelFlags
    KP.onPartUpdate(v, part, 1)
    init(v, part)
    check(shown(part) == "Dock_Orange" and W.modelFlags == flags, "顏色沒變：update／init 不改顯示、不標記模型同步")

    -- 管理員修車：VehiclePart.repair 直接 setInventoryItem 再呼叫 lua.init（VehiclePart.java:956-971），不走 complete
    part._item = newItem(TAG .. "_Red", 1)
    check(shown(part) == "Dock_Orange", "（前提）只換物品、沒有掛勾時顯示還是舊色")
    init(v, part)
    check(shown(part) == "Dock_Red" and W.modelFlags == flags + 2, "repair 後的 init：改成 Dock_Red（關舊色、開新色各一次同步）")
    part._item = newItem(TAG .. "_Navy", 1)
    KP.onPartUpdate(v, part, 1)
    check(shown(part) == "Dock_Navy", "其他 MOD 直接換物品：下一次零件 update 改成 Dock_Navy")
    part._item = newItem(READER)
    init(v, part)
    check(shown(part) == "", "槽裡不是感應盒（讀頭也有顏色）：全關")

    -- 載入既有車輛：存檔的物品已在槽裡、模型清單是空的（顯示狀態不存檔），addToWorld → init
    local loaded = makeVehicle(10, 0, { vscript = sedan, tag = 0.4, tagType = TAG .. "_Graphite" })
    init(loaded, loaded._parts.KnoxPassTag)
    check(shown(loaded._parts.KnoxPassTag) == "Dock_Graphite", "載入：init 顯示存檔裡那顆的顏色")
    local cream = makeVehicle(20, 0, { vscript = sedan, tag = 0.4 })
    init(cream, cream._parts.KnoxPassTag)
    check(shown(cream._parts.KnoxPassTag) == "Dock", "米白：model id 就是 Dock（KP.DOCK_MODEL_ID）")

    -- 零件模型封包索引是有號 byte（VehiclePartModels.java:31、:59）：索引 >127 全關；推算不出位置的車型也全關
    local i127 = makeVehicle(30, 0, { vscript = sedan, tag = 0.4, tagType = TAG .. "_Black", index = 127 })
    local i128 = makeVehicle(40, 0, { vscript = sedan, tag = 0.4, tagType = TAG .. "_Black", index = 128 })
    init(i127, i127._parts.KnoxPassTag)
    init(i128, i128._parts.KnoxPassTag)
    check(shown(i127._parts.KnoxPassTag) == "Dock_Black" and shown(i128._parts.KnoxPassTag) == "",
        "零件索引 127 顯示、128 全關")
    local ns = makeVehicle(50, 0, { vscript = noSeat, tag = 0.4, tagType = TAG .. "_Black" })
    init(ns, ns._parts.KnoxPassTag)
    check(shown(ns._parts.KnoxPassTag) == "", "推算不出位置的車型：有槽但全關")

    -- MP 客戶端：整車封包不含已顯示的零件模型，init 在客戶端也要自己算；update 只在伺服器
    MODE = "client"
    local remote = makeVehicle(60, 0, { vscript = sedan, tag = 0.4, tagType = TAG .. "_Olive" })
    init(remote, remote._parts.KnoxPassTag)
    remote._parts.KnoxPassTag._item = newItem(TAG .. "_Red", 1)
    KP.onPartUpdate(remote, remote._parts.KnoxPassTag, 1)
    MODE = "server"
    check(shown(remote._parts.KnoxPassTag) == "Dock_Olive", "MP 客戶端：init 自己顯示該色、update 不動（等伺服器封包）")
    check(#W.npe == 0, "沒有顯示過 file 是 nil 的零件模型（客戶端不會 NPE）")
    clean(from, "車上 Dock 模型")
end

local function scenarioDetection()
    out("情境：偵測開門")
    freshWorld()
    local from = #logLines + 1

    -- 範圍內開門＋扣電
    local a = gate(100)
    local va = car(a, 7, { tag = 0.5 })
    check(register(a, va).ok == true, "擁有者登記範圍內的車")
    check(not a.door:IsOpen(), "沒人駕駛時不開")
    driver(va)
    local deltas = W.partDeltas
    step()
    check(a.door:IsOpen() and rec(a).open == true, "駕駛在 ReadRange 內 → 開門並記入帳本")
    check(near(charge(va), 0.49) and W.partDeltas == deltas + 1, "開一次扣 1%×TagDrainPercent 並 transmitPartUsedDelta")
    runMs(2000)
    check(near(charge(va), 0.49), "門開著時不重複扣電")

    -- 範圍外停著
    local b = gate(200)
    local vb = car(b, 9, { tag = 0.5 })
    register(b, vb)
    driver(vb)
    runMs(3000)
    check(not b.door:IsOpen() and near(charge(vb), 0.5), "停在 ReadRange 外不開、不扣電")

    -- 行進預測：LeadSeconds=2 時提早開
    local c = gate(300)
    local vc = car(c, 10, { tag = 0.5 })
    register(c, vc)
    moveCar(vc, c.cx, c.cy + 30)
    driver(vc)
    local openAt
    for _ = 1, 20 do
        step(function() moveCar(vc, vc._x, vc._y - 2.5) end)   -- 每秒 10 格朝大門
        if c.door:IsOpen() then
            openAt = vc._y - c.cy
            break
        end
    end
    check(openAt ~= nil and openAt > 8, "朝大門行進時提早開門（開門時距離 " .. tostring(openAt) .. " > ReadRange 8）")

    -- LeadSeconds=0：同樣速度要進到 ReadRange 才開
    SandboxVars.MinidoracatKnoxPass.LeadSeconds = 0
    local d = gate(400)
    local vd = car(d, 10, { tag = 0.5 })
    register(d, vd)
    moveCar(vd, d.cx, d.cy + 30)
    driver(vd)
    openAt = nil
    for _ = 1, 20 do
        step(function() moveCar(vd, vd._x, vd._y - 2.5) end)
        if d.door:IsOpen() then
            openAt = vd._y - d.cy
            break
        end
    end
    check(openAt ~= nil and openAt <= 8, "LeadSeconds=0 時進到 ReadRange 才開（距離 " .. tostring(openAt) .. "）")
    SandboxVars.MinidoracatKnoxPass.LeadSeconds = nil

    -- 遠離大門不延伸
    local e = gate(500)
    local ve = car(e, 9, { tag = 0.5 })
    register(e, ve)
    driver(ve)
    runMs(3000, function() moveCar(ve, ve._x, ve._y + 2.5) end)
    check(not e.door:IsOpen(), "從 ReadRange 外往遠離方向開，預測不延伸、不開門")

    -- 只有乘客
    local f = gate(600)
    local vf = car(f, 3, { tag = 0.5 })
    register(f, vf)
    seat(newPlayer("passenger", 0, 0), vf, 1)
    runMs(3000)
    check(not f.door:IsOpen(), "只有乘客沒有駕駛 → 不開")

    -- 未登記的感應盒
    local g = gate(700)
    local vg = car(g, 3, { tag = 0.5 })
    driver(vg)
    runMs(3000)
    check(not g.door:IsOpen(), "感應盒沒登記 → 不開")

    -- 物品類型不對（同一個 ID 的別種物品）
    local h = gate(800)
    local vh = car(h, 3, { tag = 0.5 })
    register(h, vh)
    local fake = newItem("Base.CarBattery1", 1)
    fake._id = vh._parts.KnoxPassTag._item._id
    vh._parts.KnoxPassTag._item = fake
    driver(vh)
    runMs(3000)
    check(not h.door:IsOpen(), "零件裡的物品類型不是感應盒（即使 ID 相同）→ 不開")

    -- 沒電
    local i = gate(900)
    local vi = car(i, 3, { tag = 0 })
    register(i, vi)
    driver(vi)
    runMs(3000)
    check(not i.door:IsOpen(), "感應盒沒電 → 不開")

    -- RequirePower
    local j = gate(1000, { power = false })
    local vj = car(j, 3, { tag = 0.5 })
    register(j, vj)
    driver(vj)
    runMs(6000)
    check(not j.door:IsOpen() and near(charge(vj), 0.5), "RequirePower=true 且沒電網／發電機 → 不開、不扣電")
    SandboxVars.MinidoracatKnoxPass.RequirePower = false
    runMs(3500)
    check(j.door:IsOpen(), "RequirePower=false → 沒供電也開")
    SandboxVars.MinidoracatKnoxPass.RequirePower = nil

    -- 耗電倍率
    SandboxVars.MinidoracatKnoxPass.TagDrainPercent = 50
    local k = gate(1100)
    local vk = car(k, 3, { tag = 0.5 })
    register(k, vk)
    driver(vk)
    step()
    check(k.door:IsOpen() and near(charge(vk), 0.495), "TagDrainPercent=50 → 每次扣 0.5%")
    SandboxVars.MinidoracatKnoxPass.TagDrainPercent = 5
    local l = gate(1200)
    local vl = car(l, 3, { tag = 0.5 })
    register(l, vl)
    driver(vl)
    step()
    check(l.door:IsOpen() and charge(vl) < 0.5, "TagDrainPercent=5（小於一格 UseDelta）仍至少扣一格，不會變成免費")
    SandboxVars.MinidoracatKnoxPass.TagDrainPercent = 0
    local m = gate(1300)
    local vm = car(m, 3, { tag = 0.5 })
    register(m, vm)
    driver(vm)
    step()
    check(m.door:IsOpen() and near(charge(vm), 0.5), "TagDrainPercent=0 → 不扣電")
    clean(from, "偵測")
end

local function scenarioAutoClose()
    out("情境：自動關門")
    freshWorld()
    local from = #logLines + 1

    -- 延遲關門；範圍內一直有登記的駕駛就不關；沒登記的車不算
    local a = gate(100)
    local va = car(a, 3, { tag = 0.5 })
    register(a, va)
    local pa = driver(va)
    step()
    check(a.door:IsOpen(), "開門")
    runMs(10000)
    check(a.door:IsOpen(), "登記車還在範圍內 → 10 秒後仍開著")
    moveCar(va, va._x, va._y + 40)
    local stranger = car(a, 3, { tag = 0.5 })
    driver(stranger)
    runMs(1750)
    check(a.door:IsOpen(), "登記車離開未滿 CloseDelay（預設 2 秒）不關")
    runMs(500)
    check(not a.door:IsOpen() and rec(a).open == nil, "滿 CloseDelay 關門（範圍內沒登記的車不算）")
    check(not KP.Ledger.openKeys()[a.key], "關好後移出待關清單")

    -- 駕駛下車也算離開
    moveCar(va, a.cx, a.cy + 3)
    step()
    check(a.door:IsOpen(), "登記車回來重開")
    unseat(pa)
    runMs(5500)
    check(not a.door:IsOpen(), "駕駛下車後滿 CloseDelay 關門")

    -- 門口有玩家就不關；殭屍不擋（跟著車進門的殭屍不能讓門一直開著，2026-10-07 使用者決定）
    local b = gate(200)
    local vb = car(b, 3, { tag = 0.5 })
    register(b, vb)
    driver(vb)
    step()
    moveCar(vb, vb._x, vb._y + 40)
    local walker = newPlayer("walker", 200, 99)
    runMs(8000)
    check(b.door:IsOpen(), "門另一側那格有玩家 → 不關")
    walker._x, walker._y = 200.5, 100.5
    runMs(3000)
    check(b.door:IsOpen(), "門框格有玩家 → 不關")
    walker._x = 210.5
    runMs(2250)
    check(not b.door:IsOpen(), "門口淨空後 2 秒內重試關上")
    local bz = gate(250)
    local vbz = car(bz, 3, { tag = 0.5 })
    register(bz, vbz)
    driver(vbz)
    step()
    moveCar(vbz, vbz._x, vbz._y + 40)
    newZombie(250, 100)
    newZombie(250, 99)
    runMs(2250)
    check(not bz.door:IsOpen() and rec(bz).open == nil, "門框格與另一側有殭屍 → 照延遲關上")
    W.zombies = {}

    -- 引擎判定擋住：2 秒後重試
    local c = gate(300)
    local vc = car(c, 3, { tag = 0.5 })
    register(c, vc)
    driver(vc)
    step()
    moveCar(vc, vc._x, vc._y + 40)
    c.door._obstructed = true
    local checks = W.obstructChecks
    for _ = 1, 40 do
        step()
        if W.obstructChecks > checks then break end
    end
    check(W.obstructChecks > checks and c.door:IsOpen(), "引擎判定擋住 → 不關")
    c.door._obstructed = false
    runMs(1750)
    check(c.door:IsOpen(), "擋住後 1.75 秒內不重試")
    step()
    check(not c.door:IsOpen(), "擋住解除後第 2 秒重試關上")

    -- 有人用手開著的門不接手、不關
    local d = gate(400)
    d.door:ToggleDoor(newPlayer("hand", 400, 101))
    check(d.door:IsOpen(), "玩家用手開門")
    local vd = car(d, 3, { tag = 0.5 })
    register(d, vd)
    driver(vd)
    step()
    moveCar(vd, vd._x, vd._y + 40)
    runMs(10000)
    check(d.door:IsOpen() and rec(d).open == nil, "Knox Pass 只關自己開的門：手開的門保持開著")

    -- 開著時被人手動關上 → 收尾鎖回
    local e = gate(500, { keyId = 777, lockedByKey = true })
    local ve = car(e, 3, { tag = 0.5 })
    register(e, ve)
    driver(ve)
    step()
    check(e.door:IsOpen() and not e.door:isLockedByKey(), "鑰匙鎖的門：解鎖後開門")
    e.door:ToggleDoor(newPlayer("closer", 500, 101))
    check(not e.door:IsOpen() and not e.door:isLockedByKey(), "玩家手動關上（還沒上鎖）")
    moveCar(ve, ve._x, ve._y + 40)
    runMs(5500)
    check(e.door:isLockedByKey() and e.door._view.lockedByKey and rec(e).open == nil, "手動關上的門也收尾：鑰匙鎖鎖回並同步")

    -- 伺服器重啟後仍會關
    local f = gate(600)
    local vf = car(f, 3, { tag = 0.5 })
    register(f, vf)
    cmd(f.owner, "lock", { key = f.key, on = true })
    driver(vf)
    step()
    check(f.door:IsOpen(), "重啟前開門")
    moveCar(vf, vf._x, vf._y + 40)
    restart()
    check(rec(f) and rec(f).open == true, "重啟後帳本仍記得門開著")
    runMs(6000)
    check(not f.door:IsOpen() and f.door._modData.CustomLock == true and rec(f).open == nil, "重啟後照樣關門並鎖回")
    clean(from, "自動關門")
end

local function scenarioLocks()
    out("情境：門鎖")
    freshWorld()
    local from = #logLines + 1

    -- IsoDoor 鑰匙鎖：開前解、關後鎖回、keyId 不換
    local a = gate(100, { keyId = 4242, lockedByKey = true })
    local va = car(a, 3, { tag = 0.5 })
    register(a, va)
    local stranger = newPlayer("stranger", 100, 101)
    a.door:ToggleDoor(stranger)
    check(not a.door:IsOpen(), "（引擎）沒鑰匙的人打不開鑰匙鎖")
    driver(va)
    step()
    check(a.door:IsOpen() and not a.door:isLockedByKey(), "Knox Pass 開門前解除鑰匙鎖")
    moveCar(va, va._x, va._y + 40)
    runMs(5500)
    check(not a.door:IsOpen() and a.door:isLockedByKey() and a.door._view.lockedByKey == true and a.door:getKeyId() == 4242,
        "關好後鑰匙鎖鎖回、明確同步給 client、keyId 不變")

    -- Knox 門鎖（雙開 IsoDoor）
    local b = gate(200, { double = true, click = 3 })
    check(b.key == "200,100,0N" and rec(b).kind == "Double", "點第 3 片安裝，錨點是第 1 片")
    check(cmd(b.owner, "lock", { key = b.key, on = true }).ok == true, "擁有者開啟門鎖")
    local keyId = b.door:getKeyId()
    check(allPieces(b, function(p) return p._modData.CustomLock == true and p._view.modData.CustomLock == true end),
        "四片都設 CustomLock 並 transmitModData")
    check(keyId ~= -1 and allPieces(b, function(p) return p:getKeyId() == keyId end), "整組配同一把非 -1 的 keyId")
    check(b.door._modData.KnoxPassLock == true, "錨點標記門鎖開啟")
    local blank = newPlayer("blank", 202, 101)
    blank._inv:AddItem(newKey(-1))
    b.group.pieces[2]:ToggleDoor(blank)
    check(not b.door:IsOpen(), "（引擎）空白鑰匙打不開 Knox 門鎖")
    local vb = car(b, 3, { tag = 0.5 })
    register(b, vb)
    local old2, old3 = b.group.pieces[2], b.group.pieces[3]
    driver(vb)
    step()
    check(b.door:IsOpen() and b.group.pieces[2] ~= old2 and b.group.pieces[3] ~= old3, "開門（第 2、3 片被重建）")
    moveCar(vb, vb._x, vb._y + 40)
    runMs(5500)
    check(not b.door:IsOpen(), "關門")
    check(allPieces(b, function(p) return p._modData.CustomLock == true and p:getKeyId() == keyId end),
        "關好後連重建的第 2、3 片都有 CustomLock、keyId 不變")
    b.group.pieces[3]:ToggleDoor(blank)
    check(not b.door:IsOpen(), "（引擎）關好後沒鑰匙的人仍打不開")
    check(cmd(b.owner, "lock", { key = b.key, on = false }).ok == true
        and allPieces(b, function(p) return p._modData.CustomLock == nil and p._view.modData.CustomLock == nil end),
        "關閉門鎖拿掉所有 CustomLock 並同步")
    check(b.door._modData.KnoxPassLock == nil, "錨點標記門鎖關閉")

    -- 鑰匙鎖＋Knox 門鎖：關閉門鎖只拿掉 CustomLock
    local c = gate(300, { keyId = 5151, lockedByKey = true })
    cmd(c.owner, "lock", { key = c.key, on = true })
    check(c.door:getKeyId() == 5151 and c.door._modData.CustomLock == true, "已有 keyId 的門沿用原本 keyId")
    local vc = car(c, 3, { tag = 0.5 })
    register(c, vc)
    driver(vc)
    step()
    check(c.door:IsOpen(), "開門")
    moveCar(vc, vc._x, vc._y + 40)
    runMs(5500)
    check(c.door:isLockedByKey() and c.door._modData.CustomLock == true, "關好後鑰匙鎖與 Knox 門鎖都回來")
    cmd(c.owner, "lock", { key = c.key, on = false })
    check(c.door:isLockedByKey() and c.door._modData.CustomLock == nil, "關閉門鎖只拿掉 CustomLock，鑰匙鎖還在")

    -- 可跨越的柵欄門：強制解鎖不影響 CustomLock
    local d = gate(400, { hoppable = true })
    cmd(d.owner, "lock", { key = d.key, on = true })
    d.door:ToggleDoor(newPlayer("hopper", 400, 101))
    check(not d.door:IsOpen(), "柵欄門的 Knox 門鎖擋得住沒鑰匙的人")

    -- 門開著時切換門鎖：先記下，關好後才套用
    local e = gate(500)
    local ve = car(e, 3, { tag = 0.5 })
    register(e, ve)
    driver(ve)
    step()
    cmd(e.owner, "lock", { key = e.key, on = true })
    check(e.door:IsOpen() and e.door._modData.CustomLock == nil and rec(e).lock == true, "門開著時開啟門鎖：只記下")
    moveCar(ve, ve._x, ve._y + 40)
    runMs(5500)
    check(not e.door:IsOpen() and e.door._modData.CustomLock == true, "關好後套用門鎖")

    -- IsoThumpable：門鎖用 lockedByKey
    local f = gate(600, { cls = "IsoThumpable" })
    check(f.key ~= nil, "玩家建造的門可安裝")
    cmd(f.owner, "lock", { key = f.key, on = true })
    check(f.door:isLockedByKey() and f.door._view.lockedByKey == true and f.door:getKeyId() ~= -1
        and f.door._view.keyId == f.door:getKeyId(), "IsoThumpable 門鎖：lockedByKey＋配 keyId 並同步")
    f.door:ToggleDoor(newPlayer("outsider", 600, 101))
    check(not f.door:IsOpen(), "（引擎）室外沒鑰匙的人打不開")
    local vf = car(f, 3, { tag = 0.5 })
    register(f, vf)
    driver(vf)
    step()
    check(f.door:IsOpen(), "Knox Pass 開 IsoThumpable 門")
    moveCar(vf, vf._x, vf._y + 40)
    runMs(5500)
    check(not f.door:IsOpen() and f.door:isLockedByKey() and f.door._view.lockedByKey == true, "關好後鎖回並同步")
    cmd(f.owner, "lock", { key = f.key, on = false })
    check(not f.door:isLockedByKey() and f.door._view.lockedByKey == false, "關閉門鎖 → unlockKnox 解鎖並同步")

    -- IsoThumpable 雙開門
    local g = gate(700, { cls = "IsoThumpable", double = true })
    cmd(g.owner, "lock", { key = g.key, on = true })
    check(allPieces(g, function(p) return p._view.lockedByKey == true end), "IsoThumpable 雙開門：上鎖同步到客戶端的四片")
    -- 開門前要先把每一片的解鎖同步出去：客戶端收到開門那包時翻整組、逐片 setLockedByKey(false)，自己那份還鎖著的片
    -- 值一變就回送伺服器（IsoDoor.java:2650-2666、IsoThumpable.java:2449-2458）
    local toggle, unlockedView = g.door.ToggleDoor, nil
    g.door.ToggleDoor = function(self, chr)
        unlockedView = allPieces(g, function(p) return p._view.lockedByKey == false end)
        return toggle(self, chr)
    end
    local vg = car(g, 3, { tag = 0.5 })
    register(g, vg)
    driver(vg)
    step()
    g.door.ToggleDoor = nil
    check(g.door:IsOpen(), "Knox Pass 開 IsoThumpable 雙開門")
    check(unlockedView == true, "開門的那一刻，四片的解鎖都已經同步到客戶端（客戶端翻門時不回送）")
    moveCar(vg, vg._x, vg._y + 40)
    runMs(5500)
    check(not g.door:IsOpen() and allPieces(g, function(p) return p:isLockedByKey() and p._view.lockedByKey end),
        "關好後四片（含重建片）都鎖回並同步")
    clean(from, "門鎖")
end

local function scenarioCommands()
    out("情境：指令")
    freshWorld()
    local from = #logLines + 1

    -- 安裝
    local door = makeDoor("IsoDoor", 100, 100)
    square(100, 100, 0)._grid = true
    local owner = newPlayer("owner", 100, 102)
    local reader = owner._inv:AddItem(READER)
    local junk = owner._inv:AddItem("Base.Hammer")
    local function install(p, item, x)
        return cmd(p, "install", { x = x or 100, y = 100, z = 0, index = door:getObjectIndex(), itemId = item:getID() })
    end
    check(install(owner, junk).why == "NoReader", "安裝要用讀頭（別的物品回 NoReader）")
    local far = newPlayer("far", 100, 105)
    far._inv:AddItem(reader)
    check(install(far, reader).why == "TooFar", "離門 4 格以上回 TooFar")
    owner._inv:AddItem(reader)
    check(install(owner, reader, 101).why == "NoGate", "格子上沒有門回 NoGate")
    local v0 = makeVehicle(100.5, 102.5)
    seat(owner, v0, 0)
    check(install(owner, reader).why == "InVehicle", "在車上不能安裝")
    unseat(owner)
    owner._x, owner._y = 100.5, 102.5
    local sd = owner._inv:getFirstTagRecurse(ItemTag.SCREWDRIVER)
    owner._inv:DoRemoveItem(sd)
    check(install(owner, reader).why == "NeedScrewdriver" and countType(owner._inv, READER) == 1,
        "沒帶螺絲起子：伺服器回 NeedScrewdriver（不只選單擋），讀頭不扣")
    sd._broken = true
    owner._inv:AddItem(sd)
    check(install(owner, reader).why == "NeedScrewdriver", "壞掉的螺絲起子不算")
    sd._broken = nil
    W.safehouse[square(100, 100, 0)] = { someoneElse = true }
    check(install(owner, reader).why == "Safehouse", "別人的安全屋內不能安裝")
    W.safehouse[square(100, 100, 0)] = nil
    local res = install(owner, reader)
    local key = res.key
    local r = KP.Ledger.get(key)
    check(res.ok == true and r ~= nil and r.owner == "owner", "安裝成功並建立帳本記錄")
    check(countType(owner._inv, READER) == 0 and W.removeSent == 1, "讀頭被消耗並同步移除")
    check(door._modData.KnoxPassReader == "owner" and door._view.modData.KnoxPassReader == "owner", "錨點標記擁有者並同步")
    local other = newPlayer("other", 100, 101)
    local reader2 = other._inv:AddItem(READER)
    check(install(other, reader2).why == "AlreadyInstalled" and countType(other._inv, READER) == 1, "重複安裝被拒、讀頭不扣")

    -- 身分
    check(cmd(other, "lock", { key = key, on = true }).why == "NotOwner", "非擁有者不能管理")
    local admin = newPlayer("admin", 100, 101, { caps = { CanSetupSafehouses = true } })
    check(cmd(admin, "lock", { key = key, on = true }).ok == true, "管理員（能管理安全屋的角色）可以管理")
    cmd(admin, "lock", { key = key, on = false })
    local gm = newPlayer("gm", 100, 101, { caps = { CanOpenLockedDoors = true } })
    check(cmd(gm, "lock", { key = key, on = true }).why == "NotOwner" and cmd(gm, "query", { key = key }).why == "NotOwner",
        "只會開上鎖門的角色（42.21 預設 gm、observer）不算管理員")
    local split = newPlayer("owner", 100, 101, { num = 1 })
    check(cmd(split, "lock", { key = key, on = true }).why == "Unverified", "分割畫面第 2 位（同名）不能冒充擁有者")
    local splitReader = split._inv:AddItem(READER)
    local door2 = makeDoor("IsoDoor", 103, 100)
    check(cmd(split, "install", { x = 103, y = 100, z = 0, index = 0, itemId = splitReader:getID() }).why == "Unverified",
        "分割畫面玩家無法驗證身分，不能安裝")
    local qres, st = cmd(other, "query", { key = key })
    check(qres.why == "NotOwner" and qres.key == key and st == nil, "非擁有者查詢：回 NotOwner，拿不到這扇門的任何設定")
    _, st = cmd(owner, "query", { key = key })
    check(st and st.ownerOrAdmin == true and type(st.tags) == "table" and st.manager == nil, "擁有者查詢拿到完整狀態")

    -- 距離（同時驗 C1／C2：H.lock 與 H.register 的 gateFor 失敗帶回 key）
    owner._y = 104.5
    check(cmd(owner, "query", { key = key }).why == "TooFar", "擁有者離門太遠回 TooFar")
    local rRegFar = cmd(owner, "register", { key = key, vehicleIds = { 1 } })
    check(rRegFar.why == "TooFar" and rRegFar.key == key, "H.register gateFor 失敗（TooFar）帶回 args.key")
    owner._y, owner._z = 102.5, 1
    local rLockFar = cmd(owner, "lock", { key = key, on = true })
    check(rLockFar.why == "TooFar" and rLockFar.key == key, "H.lock gateFor 失敗（TooFar）帶回 args.key")
    owner._z = 0
    local rRegMiss = cmd(owner, "register", { key = "999,999,0N", vehicleIds = { 1 } })
    check(rRegMiss.why == "NoReader" and rRegMiss.key == "999,999,0N", "H.register NoReader 帶回 args.key")
    local rLockMiss = cmd(owner, "lock", { key = "999,999,0N", on = true })
    check(rLockMiss.why == "NoReader" and rLockMiss.key == "999,999,0N", "H.lock NoReader 帶回 args.key")

    -- 登記：一個指令整批（Server.lua H.register），逐台檢查距離、感應盒與上限；回覆帶成功／沒成功台數與第一個原因。
    -- 擁有者接著連送十幾個指令：先讓頻率限制（10 秒 20 個）開新視窗，免得後面的步行開門被 RateLimited 擋掉
    nowMs = nowMs + 10001
    local cx, cy = r.cx, r.cy
    local vNear = makeVehicle(cx, cy + 10, { tag = 0.5 })
    local vFar = makeVehicle(cx, cy + 20, { tag = 0.5 })
    local vBare = makeVehicle(cx + 3, cy + 5)
    local vNoSlot = makeVehicle(cx + 4, cy + 5)   -- 拖車、殘骸：車型沒有感應盒零件槽
    vNoSlot._parts.KnoxPassTag = nil
    local function reg(p, ids) return cmd(p, "register", { key = key, vehicleIds = ids }) end
    res, st = reg(owner, { vNear:getId() })
    check(res.ok == true and res.done == 1 and res.failed == 0 and r.tags[vNear._parts.KnoxPassTag._item:getID()] ~= nil
        and st and st.maxTags == 64, "登記 15 格內裝著感應盒的車（state 帶上限 64）")
    do   -- state.nearby[].tag、state.nearNoTag 與 register.tagIds 核對（換盒防呆）
        local wantNearTag = vNear._parts.KnoxPassTag._item:getID()
        local foundNear = nil
        for _, row in ipairs(st and st.nearby or {}) do
            if row.vid == vNear:getId() then foundNear = row end
        end
        check(foundNear ~= nil and foundNear.tag == wantNearTag and foundNear.id == nil,
            "state.nearby 列帶 tag＝感應盒物品 ID（且不叫 id）")
        check(st and st.nearNoTag == 2,
            "state.nearNoTag＝15 格內有零件槽但沒裝感應盒的車數（v0 與 vBare 共 2 台；沒有零件槽的 vNoSlot 不算）")
        for i, v in ipairs(W.vehicles) do
            if v == vNoSlot then table.remove(W.vehicles, i) break end
        end

        nowMs = nowMs + 10001
        local vTagOk = makeVehicle(cx + 2, cy + 6, { tag = 0.5 })
        local okTagId = vTagOk._parts.KnoxPassTag._item:getID()
        local rOk = cmd(owner, "register", { key = key, vehicleIds = { vTagOk:getId() }, tagIds = { okTagId } })
        check(rOk.ok == true and rOk.done == 1 and rOk.failed == 0 and r.tags[okTagId] ~= nil,
            "帶正確 tagIds 成功登記")
        KP.Ledger.removeTag(key, r, okTagId)

        -- 換盒被拒：記下原本盒 ID，換進另一顆後送舊 ID，要回 TagChanged 且新盒不在帳本
        local vSwap = makeVehicle(cx - 2, cy + 6, { tag = 0.5 })
        local vAlt = makeVehicle(cx - 2, cy + 25, { tag = 0.5 })
        local oldId = vSwap._parts.KnoxPassTag._item:getID()
        vSwap._parts.KnoxPassTag._item = vAlt._parts.KnoxPassTag._item
        vAlt._parts.KnoxPassTag._item = nil
        local newId = vSwap._parts.KnoxPassTag._item:getID()
        local rSwap = cmd(owner, "register", { key = key, vehicleIds = { vSwap:getId() }, tagIds = { oldId } })
        check(rSwap.ok == false and rSwap.done == 0 and rSwap.failed == 1 and rSwap.why == "TagChanged"
            and r.tags[newId] == nil and r.tags[oldId] == nil,
            "換盒後送舊 tagIds 回 TagChanged，新舊感應盒皆不入帳本")

        -- A8：車頭壓在 15 格邊界內、車心在 15.5 格外（不計入 nearby 也不計入 nearNoTag）
        local bx, by = math.floor(cx), math.floor(cy) + 15
        local vNoseTag = makeVehicle(cx, cy + 17, { tag = 0.5 })
        vNoseTag._cover = { [bx .. "," .. by .. ",0"] = true }
        local vNoseBare = makeVehicle(cx + 1, cy + 17)
        vNoseBare._cover = { [(bx + 1) .. "," .. by .. ",0"] = true }
        local _, stEdge = cmd(owner, "query", { key = key })
        local noseListed = false
        for _, row in ipairs(stEdge and stEdge.nearby or {}) do
            if row.vid == vNoseTag:getId() then noseListed = true end
        end
        check(not noseListed and stEdge and stEdge.nearNoTag == 2,
            "A8：車頭壓在 15 格內、車心在外的車不列進 nearby 也不計入 nearNoTag")
        vNoseTag._cover, vNoseBare._cover = nil, nil
        moveCar(vNoseTag, cx, cy + 40)
        moveCar(vNoseBare, cx + 1, cy + 40)

        -- D1：兩台車同批，第一台換過盒、第二台沒換：只有第二台入帳、第一台新舊兩顆都不入帳
        local vKeep = makeVehicle(cx + 4, cy + 6, { tag = 0.5 })
        local keepId = vKeep._parts.KnoxPassTag._item:getID()
        local rBatch = cmd(owner, "register", {
            key = key,
            vehicleIds = { vSwap:getId(), vKeep:getId() },
            tagIds = { oldId, keepId },
        })
        check(rBatch.ok == true and rBatch.done == 1 and rBatch.failed == 1 and rBatch.why == "TagChanged"
            and r.tags[keepId] ~= nil and r.tags[newId] == nil and r.tags[oldId] == nil,
            "D1 兩台同批：第一台換盒拒收（新舊皆不入帳）、第二台正常入帳、done/failed/why 正確")
        check(rBatch.trigger == nil, "B2 一般門登記回覆 trigger 為 nil")
        KP.Ledger.removeTag(key, r, keepId)
        -- B2：閃燈門登記回覆帶 trigger == "flash"
        r.trigger = "flash"
        local rFlash = cmd(owner, "register", { key = key, vehicleIds = { vKeep:getId() }, tagIds = { keepId } })
        check(rFlash.ok == true and rFlash.done == 1 and rFlash.trigger == "flash",
            "B2 閃燈門登記回覆帶 trigger == 'flash'")
        KP.Ledger.removeTag(key, r, keepId)
        r.trigger = nil
        moveCar(vKeep, cx + 4, cy + 40)

        -- tagIds 參數邊界
        check(cmd(owner, "register", { key = key, vehicleIds = { vNear:getId(), vTagOk:getId() }, tagIds = { wantNearTag } }).why == "BadArgs",
            "tagIds 長度與 vehicleIds 不符回 BadArgs")
        check(cmd(owner, "register", { key = key, vehicleIds = { vNear:getId() }, tagIds = { tostring(wantNearTag) } }).why == "BadArgs",
            "tagIds 含字串回 BadArgs")
        check(cmd(owner, "register", { key = key, vehicleIds = { vNear:getId() }, tagIds = { 1.5 } }).why == "BadArgs",
            "tagIds 含非整數回 BadArgs")
        check(cmd(owner, "register", { key = key, vehicleIds = { vNear:getId() }, tagIds = {} }).why == "BadArgs",
            "tagIds 空表回 BadArgs")
        moveCar(vTagOk, cx + 2, cy + 40)
        moveCar(vSwap, cx - 2, cy + 40)
        nowMs = nowMs + 10001
    end
    res = reg(owner, { vFar:getId(), vBare:getId() })
    check(res.ok == false and res.done == 0 and res.failed == 2 and res.why == "VehicleTooFar",
        "整批都沒登記：ok＝false，why＝第一台的原因（車太遠在前）")
    check(reg(owner, { vBare:getId() }).why == "NoTag", "車上沒有感應盒回 NoTag")
    check(reg(owner, { vNear:getId(), "1" }).why == "BadArgs", "清單裡有一個不是整數就整批回 BadArgs")
    check(reg(owner, {}).why == "BadArgs" and cmd(owner, "register", { key = key, vehicleIds = vNear:getId() }).why == "BadArgs",
        "空清單、vehicleIds 不是 table 回 BadArgs")
    local many = {}
    for i = 1, 101 do many[i] = vNear:getId() end
    check(reg(owner, many).why == "BadArgs", "一次超過 100 台回 BadArgs")
    check(reg(other, { vNear:getId() }).why == "NotOwner", "非擁有者不能登記")
    for id = 1, 62 do KP.Ledger.addTag(key, r, id, { serial = "x" }) end
    local vMore = makeVehicle(cx - 3, cy + 5, { tag = 0.5 })
    local vMore2 = makeVehicle(cx + 6, cy + 8, { tag = 0.5 })
    res = reg(owner, { vMore:getId(), vNear:getId(), vMore2:getId() })
    check(res.ok == true and res.done == 2 and res.failed == 1 and res.why == "TooMany"
        and r.tags[vMore._parts.KnoxPassTag._item:getID()] ~= nil and r.tags[vMore2._parts.KnoxPassTag._item:getID()] == nil,
        "整批中途滿 64 台：前面的登記、後面的回 TooMany；已登記的再登記一次不佔名額")
    for id = 1, 62 do KP.Ledger.removeTag(key, r, id) end

    -- 取消登記：整批；不在這扇門的 ID 略過
    local tagId = vMore._parts.KnoxPassTag._item:getID()
    res = cmd(owner, "unregister", { key = key, tagIds = { tagId, 987654 } })
    check(res.ok == true and res.done == 1 and r.tags[tagId] == nil, "取消登記：拿掉登記的那台，不在這扇門的 ID 略過")
    check(cmd(owner, "unregister", { key = key, tagIds = { 1.5 } }).why == "BadArgs", "tagIds 有非整數回 BadArgs")
    local nearId = vNear._parts.KnoxPassTag._item:getID()
    check(cmd(other, "unregister", { key = key, tagIds = { nearId } }).why == "NotOwner" and r.tags[nearId] ~= nil,
        "非擁有者不能取消登記")
    moveCar(vMore, cx, cy + 3)
    driver(vMore)
    runMs(2000)
    check(not door:IsOpen(), "註銷後的感應盒不能開門")
    unseat(vMore._seats[0])

    -- 步行開門
    local walker = newPlayer("walker", 100, 101)
    check(cmd(walker, "open", { key = key }).why == "NotAllowed", "非擁有者沒帶感應盒不能開")
    local empty = walker._inv:AddItem(newItem(TAG, 0))
    KP.Ledger.addTag(key, r, empty:getID(), { serial = "e" })
    check(cmd(walker, "open", { key = key }).why == "NotAllowed", "帶著已登記但沒電的感應盒不能開")
    local tag = vNear._parts.KnoxPassTag._item
    vNear._parts.KnoxPassTag._item = nil
    walker._inv:AddItem(tag)
    local stats = W.itemStats
    check(cmd(walker, "open", { key = key }).ok == true and door:IsOpen(), "帶著已登記且有電的感應盒可以開")
    check(near(tag:getCurrentUsesFloat(), 0.49) and W.itemStats == stats + 1, "步行開門扣電並 sendItemStats")
    runMs(6000)
    check(not door:IsOpen(), "步行開的門也會自動關")
    check(cmd(owner, "open", { key = key }).ok == true and door:IsOpen(), "擁有者不用感應盒也能開")
    runMs(6000)

    -- 拆除
    cmd(owner, "lock", { key = key, on = true })
    check(cmd(other, "uninstall", { key = key }).why == "NotOwner", "非擁有者不能拆")
    local sd2 = owner._inv:getFirstTagRecurse(ItemTag.SCREWDRIVER)
    owner._inv:DoRemoveItem(sd2)
    check(cmd(owner, "uninstall", { key = key }).why == "NeedScrewdriver" and KP.Ledger.get(key) ~= nil,
        "擁有者沒帶螺絲起子：NeedScrewdriver，讀頭還在")
    owner._inv:AddItem(sd2)
    check(cmd(owner, "uninstall", { key = key }).ok == true and KP.Ledger.get(key) == nil, "擁有者拆除，帳本記錄刪除")
    check(countType(owner._inv, READER) == 1 and W.addSent == 1, "讀頭還給擁有者並同步")
    check(door._modData.KnoxPassReader == nil and door._modData.CustomLock == nil and door._view.modData.CustomLock == nil,
        "拆除後清掉標記與 Knox 門鎖")

    local account = gate(200, { name = "Login" })
    local again = newPlayer("Login", 200, 101)
    local different = newPlayer("login", 200, 101)
    check(rec(account).owner == "Login" and rec(account).sid == nil and cmd(again, "lock", { key = account.key, on = true }).ok,
        "只記原登入名，重連同名可管理")
    check(cmd(different, "lock", { key = account.key, on = false, name = "Login" }).why == "NotOwner" and rec(account).lock,
        "登入名分大小寫，不用指令傳來的名稱")

    -- 速率限制（和權限無關：沒有管理權的查詢也算次數）
    local spam = newPlayer("spam", 100, 101)
    local d4 = makeDoor("IsoDoor", 300, 100)
    local o4 = newPlayer("o4", 300, 102)
    local k4 = cmd(o4, "install", { x = 300, y = 100, z = 0, index = d4:getObjectIndex(), itemId = o4._inv:AddItem(READER):getID() }).key
    spam._x = 300.5
    local okCount = 0
    for _ = 1, 20 do
        if cmd(spam, "query", { key = k4 }).why == "NotOwner" then okCount = okCount + 1 end
    end
    check(okCount == 20, "10 秒內前 20 個指令正常處理（沒有管理權：NotOwner）")
    check(cmd(spam, "query", { key = k4 }).why == "RateLimited", "第 21 個指令回 RateLimited")
    nowMs = nowMs + 10001
    check(cmd(spam, "query", { key = k4 }).why == "NotOwner", "過了 10 秒視窗恢復")
    check(W.sendServerCalls > 0 and #W.sent > 0, "MP 回覆走 sendServerCommand")
    clean(from, "指令")
end

local function scenarioSinglePlayer()
    out("情境：單機（SP）")
    freshWorld("sp")
    local from = #logLines + 1
    local got = {}
    KP.clientReceive = function(command, args) got[#got + 1] = { cmd = command, args = args } end
    local door = makeDoor("IsoDoor", 100, 100)
    square(100, 100, 0)._grid = true
    local me = newPlayer("me", 100, 102)
    W.locals = { me }
    local reader = me._inv:AddItem(READER)
    fire("OnClientCommand", "MinidoracatKnoxPass", "install", me, { x = 100, y = 100, z = 0, index = 0, itemId = reader:getID() })
    local result
    for _, g in ipairs(got) do if g.cmd == "result" then result = g.args end end
    check(result and result.ok == true and result.key ~= nil, "SP 回覆直接呼叫 MinidoracatKnoxPass.clientReceive")
    check(W.sendServerCalls == 0 and #W.sent == 0, "SP 不依賴 sendServerCommand（它在 SP 是 no-op）")
    check(getOnlinePlayers():size() == 0, "（假引擎）SP 的 getOnlinePlayers 是空的")
    local rec1 = KP.Ledger.get(result.key)
    local v = makeVehicle(rec1.cx, rec1.cy + 10, { tag = 0.5 })
    fire("OnClientCommand", "MinidoracatKnoxPass", "register", me, { key = result.key, vehicleIds = { v:getId() } })
    moveCar(v, rec1.cx, rec1.cy + 3)
    seat(me, v, 0)
    step()
    check(door:IsOpen(), "SP 走本機玩家清單偵測，駕駛靠近會開門")
    moveCar(v, v._x, v._y + 40)
    runMs(5500)
    check(not door:IsOpen(), "SP 自動關門")
    clean(from, "SP")
end

local function scenarioLedger()
    out("情境：帳本")
    freshWorld()
    local from = #logLines + 1

    local a = gate(100)
    local va = car(a, 3, { tag = 0.5 })
    register(a, va)
    cmd(a.owner, "lock", { key = a.key, on = true })
    local tagId = va._parts.KnoxPassTag._item:getID()
    local inst = SGlobalObjects.getSystemByIndex(0):getModData()
    inst.junk = "not whitelisted"
    restart()
    inst = SGlobalObjects.getSystemByIndex(0):getModData()
    local r = rec(a)
    check(r and r.owner == a.owner:getUsername() and r.lock == true and r.tags[tagId] ~= nil, "重啟後記錄（擁有者、門鎖、感應盒）都還在")
    check(inst.junk == nil, "白名單以外的鍵重啟後消失（證明假存檔只存白名單）")
    driver(va)
    step()
    check(a.door:IsOpen(), "重啟後 byTag 索引重建，登記的車照樣開門")
    moveCar(va, va._x, va._y + 40)
    runMs(5500)
    check(not a.door:IsOpen() and a.door._modData.CustomLock == true, "重啟後關門並鎖回")

    -- 門沒經過移除事件就不見（例：地圖重置、存檔不同步）：格子載入時滿 30 秒才刪記錄。
    -- 經過移除事件的拆門／打壞下一個 tick 就刪（ReaderPost.lua，scenarioReaderPost）
    local b = gate(200)
    local vb = car(b, 3, { tag = 0.5 })
    register(b, vb)
    driver(vb)
    step()
    check(b.door:IsOpen(), "開門")
    moveCar(vb, vb._x, vb._y + 40)
    local bsq = b.door._square._objects
    for i, o in ipairs(bsq) do if o == b.door then table.remove(bsq, i) break end end
    runMs(2000 + 29500)   -- 關門延遲（預設 2 秒）到了才去找門，找不到起算 30 秒
    check(rec(b) ~= nil, "門不見未滿 30 秒不刪記錄")
    runMs(1000)
    check(rec(b) == nil and logHas("gate missing", from), "門不見滿 30 秒刪除記錄")
    check(KP.Ledger.gatesForTag(vb._parts.KnoxPassTag._item:getID())[b.key] == nil, "刪除記錄時同步清掉 byTag 索引")

    -- 格子沒載入不算不見
    local c = gate(300)
    local vc = car(c, 3, { tag = 0.5 })
    register(c, vc)
    driver(vc)
    step()
    moveCar(vc, vc._x, vc._y + 40)
    W.unloaded["300,100,0"] = true
    runMs(60000)
    check(rec(c) ~= nil and rec(c).open == true, "格子沒載入 60 秒：記錄保留、仍等著關")
    W.unloaded["300,100,0"] = nil
    runMs(2500)
    check(not c.door:IsOpen() and rec(c).open == nil, "格子重新載入後關門")
    clean(from, "帳本")
end

local function scenarioReopen()
    out("情境：Knox Pass 開的門被手動關上")
    freshWorld()
    local from = #logLines + 1
    local a = gate(100, { double = true })
    cmd(a.owner, "lock", { key = a.key, on = true })
    local va = car(a, 3, { tag = 0.5 })
    register(a, va)
    driver(va)
    step()
    check(a.door:IsOpen() and near(charge(va), 0.49), "開門扣一次電")
    a.door:ToggleDoor(newPlayer("closer", 99, 101))
    check(not a.door:IsOpen() and rec(a).open == true, "玩家手動關上（帳本仍記開著）")
    local deltas = W.partDeltas
    step()
    check(a.door:IsOpen() and rec(a).open == true, "下一次掃描重新開門，帳本仍記開著")
    check(near(charge(va), 0.48) and W.partDeltas == deltas + 1, "重開扣電一次並同步")
    runMs(2000)
    check(near(charge(va), 0.48) and a.door:IsOpen(), "之後的掃描不再扣電")

    -- 重開不成（沒供電）：照關好的規則鎖回，帳本不再記開著
    local c = gate(300)
    cmd(c.owner, "lock", { key = c.key, on = true })
    local vc = car(c, 3, { tag = 0.5 })
    register(c, vc)
    driver(vc)
    step()
    c.door:ToggleDoor(newPlayer("closer2", 299, 101))
    square(300, 100, 0)._grid = false
    step()
    check(not c.door:IsOpen() and c.door:isLockedByKey() and c.door._modData.CustomLock == true and rec(c).open == nil,
        "重開不成（沒供電）：照關好的規則鎖回，帳本不再記開著")

    local b = gate(200)
    b.door:ToggleDoor(newPlayer("hand", 200, 101))
    local vb = car(b, 3, { tag = 0.5 })
    register(b, vb)
    driver(vb)
    runMs(2000)
    check(b.door:IsOpen() and rec(b).open == nil and near(charge(vb), 0.5), "反面：別人手動開著的門不接手、不扣電")
    clean(from, "手動關上後重開")
end

local function scenarioUninstallOpen()
    out("情境：門開著時拆讀頭")
    freshWorld()
    local from = #logLines + 1
    local function openBy(g)
        local v = car(g, 3, { tag = 0.5 })
        register(g, v)
        driver(v)
        step()
        return v
    end
    local function uninstall(g) return cmd(g.owner, "uninstall", { key = g.key }).ok == true and KP.Ledger.get(g.key) == nil end

    local a = gate(100, { keyId = 888, lockedByKey = true })
    cmd(a.owner, "lock", { key = a.key, on = true })
    openBy(a)
    check(a.door:IsOpen() and rec(a).keyed == 2, "Knox Pass 開著（原本是鑰匙鎖，記成 2）")
    check(uninstall(a), "拆讀頭成功")
    check(not a.door:IsOpen(), "沒被擋 → 關門")
    check(a.door:isLockedByKey() and a.door._view.lockedByKey == true and a.door:getKeyId() == 888, "關好後鎖回原本的鑰匙鎖並同步")
    check(a.door._modData.CustomLock == nil and a.door._view.modData.CustomLock == nil, "門鎖模式的 CustomLock 移除並同步")

    local b = gate(200)
    cmd(b.owner, "lock", { key = b.key, on = true })
    openBy(b)
    check(uninstall(b) and not b.door:IsOpen() and not b.door:isLockedByKey() and b.door._modData.CustomLock == nil,
        "原本沒鑰匙鎖：關門、不加鑰匙鎖、CustomLock 移除")

    local c = gate(300, { keyId = 889, lockedByKey = true })
    cmd(c.owner, "lock", { key = c.key, on = true })
    local cv = openBy(c)
    c.door._obstructed = true
    local res = cmd(c.owner, "uninstall", { key = c.key })
    check(res.ok == false and res.why == "Blocked" and rec(c) ~= nil and c.door:IsOpen() and rec(c).keyed == 2,
        "被擋住、原本有鑰匙鎖：先不拆（Blocked），帳本與原本的鎖別都還在、門留著開")
    c.door._obstructed = false
    moveCar(cv, cv._x, cv._y + 40)
    runMs(10000)
    check(not c.door:IsOpen() and c.door:isLockedByKey() and rec(c).keyed == nil, "清開後 Knox Pass 照常關門、鎖回")
    check(uninstall(c) and c.door:isLockedByKey() and c.door:getKeyId() == 889 and c.door._modData.CustomLock == nil,
        "清開後拆讀頭：原本的鑰匙鎖還在、CustomLock 移除")
    local u = gate(800)
    cmd(u.owner, "lock", { key = u.key, on = true })
    openBy(u)
    u.door._obstructed = true
    check(uninstall(u) and u.door:IsOpen() and not u.door:isLockedByKey() and u.door._modData.CustomLock == nil,
        "被擋住、原本沒鎖：照舊可拆，門留著開、不鎖")

    -- 玩家建造的門只有一種鎖（Knox 門鎖就是鑰匙鎖）：拿掉 Knox 門鎖一律解鎖，開著時拆和關著時拆一樣（Gates.lua thumpAdapter）
    local d = gate(400, { cls = "IsoThumpable", keyId = 990, lockedByKey = true })
    cmd(d.owner, "lock", { key = d.key, on = true })
    openBy(d)
    check(d.door:IsOpen() and not d.door:isLockedByKey(), "Knox Pass 開著玩家建造的門（原本有鑰匙鎖）")
    check(uninstall(d) and not d.door:IsOpen(), "拆讀頭並關門")
    check(not d.door:isLockedByKey() and not d.door:isLocked() and d.door._view.lockedByKey ~= true and d.door._view.locked ~= true,
        "IsoThumpable：拆讀頭後沒鎖（伺服器與客戶端），和關著時拆一樣")

    -- 雙開門：關門時第 2、3 片重建，鎖要還原在關好後的那四片上（不是關門前取的舊門片）
    -- 玩家建造的門不還原鑰匙鎖，用原本只有 locked 驗
    for i, cls in ipairs({ "IsoDoor", "IsoThumpable" }) do
        local keyed = cls == "IsoDoor"
        local e = gate(400 + i * 100, { double = true, cls = cls })
        for _, p in ipairs(e.group.pieces) do
            p._keyId, p._lockedByKey, p._locked = 991, keyed, true
            syncView(p)
        end
        cmd(e.owner, "lock", { key = e.key, on = true })
        openBy(e)
        check(e.door:IsOpen() and rec(e).keyed == (keyed and 2 or 1), cls .. " 雙開門：Knox Pass 開著（記下原本的鎖）")
        check(uninstall(e) and not e.door:IsOpen(), cls .. " 雙開門：拆讀頭並關門")
        check(allPieces(e, function(p)
            return p:isLocked() and p:isLockedByKey() == keyed and (p._view.lockedByKey == true) == keyed and p._view.locked == true
                and p._modData.CustomLock == nil
        end), cls .. " 雙開門：關好後四片（含重建片）都還原原本的鎖並同步，沒有 CustomLock")
    end
    clean(from, "門開著時拆讀頭")
end

local function scenarioGarage()
    out("情境：車庫門")
    freshWorld()
    local from = #logLines + 1
    local a = gate(100, { garage = true, click = 2 })
    local r = rec(a)
    check(a.key == "100,100,0N" and r and r.kind == "Garage", "點中間片安裝，錨點是第 1 片、類型 Garage")
    local adapter = KP.Gates.byId(r.adapter)
    local ps = KP.Gates.pieces(adapter, a.door)
    local orig = { a.group.pieces[1], a.group.pieces[2], a.group.pieces[3] }
    check(#ps == 3 and ps[1] == orig[1] and ps[2] == orig[2] and ps[3] == orig[3], "整組三片（第 1 片 → 中間片 → 最後一片）")
    orig[2]:ToggleDoor(newPlayer("outside", 101, 103))
    check(not a.door:IsOpen(), "（引擎）地圖車庫門關著是鎖的，外側的人打不開")
    check(cmd(a.owner, "lock", { key = a.key, on = true }).ok == true, "擁有者開啟門鎖")
    local keyId = a.door:getKeyId()
    check(keyId ~= -1 and allPieces(a, function(p) return p._modData.CustomLock == true and p:getKeyId() == keyId end),
        "門鎖套到整組三片、同一把非 -1 keyId")
    local va = car(a, 3, { tag = 0.5 })
    register(a, va)
    local echoes = W.echoQueued
    driver(va)
    step()
    check(allPieces(a, function(p)
        return p:IsOpen() and p._view.open and p:isLockedByKey() and p._view.lockedByKey == true and p._modData.CustomLock == true
    end) and W.echoQueued == echoes, "三片一起開，開著時整組仍是 Knox 門鎖：開關不改鎖，client 沒有回送")
    -- 另一台車跨在門線上（中間片的格子＋北側那格）：Knox Pass 關門前自己查到擋車、不呼叫 ToggleDoor。
    -- 交給引擎的話，引擎拒關時會對開關者播 Blocked 音＋顯示 HaloNote（D:1397-1400），每次重試洗一次畫面
    local blocker = makeVehicle(101.5, 100.0)
    blocker._cover = { ["101,100,0"] = true, ["101,99,0"] = true }
    check(KP.Gates.isBlocked(adapter, a.door) == true, "isBlocked：車身同時壓到門格與門線另一側 → 擋住（同引擎 D:3396-3457）")
    moveCar(va, va._x, va._y + 40)
    local blocked, q = W.garageBlocked, W.vehicleQueries
    for _ = 1, 40 do
        step()
        if W.vehicleQueries > q then break end
    end
    check(W.vehicleQueries > q and a.door:IsOpen() and W.garageBlocked == blocked,
        "延遲到了先查擋車 → 不呼叫 ToggleDoor（引擎沒有拒關、沒有擋住提示），門留著開")
    blocker._cover = { ["101,100,0"] = true }
    check(KP.Gates.isBlocked(adapter, a.door) == false, "車只壓到門內側那格、沒跨線 → 不算擋")
    runMs(1750)
    check(a.door:IsOpen(), "擋車後 1.75 秒內不重試")
    step()
    check(not a.door:IsOpen() and W.garageBlocked == blocked, "第 2 秒重試關上")
    check(allPieces(a, function(p)
        return not p:IsOpen() and p:isLockedByKey() and p._view.locked == true and p._view.lockedByKey == true
            and p._modData.KnoxPassLocked == 1 and p._modData.CustomLock == true and p._view.modData.CustomLock == true
    end) and rec(a).was == 1, "關好後整組鎖回：Knox 門鎖是鑰匙鎖（車庫門 client 只收得到鑰匙鎖），原本的 locked 在帳本記成 1（門片也記一份），並同步")
    step()   -- 關門時 client 回送的鑰匙鎖到伺服器（Door:syncIsoObject），之後才有人動手
    local holder = newPlayer("holder", 101, 103)
    holder._inv:AddItem(newKey(keyId))
    orig[2]:ToggleDoor(holder)
    step()   -- 開與關之間至少隔一個 tick：開門的回送先到
    orig[2]:ToggleDoor(holder)
    check(not a.door:IsOpen() and not a.door:isLockedByKey() and not a.door:isLocked(), "（引擎）有鑰匙的人用手開關：鎖被清掉")
    runMs(KP.Sensor.RELOCK_MS + KP.Sensor.QUIET_MS + 500)   -- 車庫門鏈被清過鎖：鏈靜下來 QUIET_MS 才補（Sensor.lua lockBack）
    check(allPieces(a, function(p) return p:isLockedByKey() and p._view.locked == true end) and rec(a).was == 1,
        "鏈靜下來後補回鑰匙鎖並同步，帳本裡原本的鎖仍是 1")
    check(cmd(a.owner, "lock", { key = a.key, on = false }).ok == true and allPieces(a, function(p)
        return p._modData.KnoxPassLocked == nil and p._modData.CustomLock == nil
    end), "關閉門鎖：拿掉 CustomLock 與標記")
    step()
    check(allPieces(a, function(p) return not p:isLocked() and not p:isLockedByKey() and p._view.locked == false end),
        "MP 車庫門回不到只有 locked：client 把 locked=false 回送伺服器，整組沒鎖（引擎同步語意，zombielock-mp Z6）")
    check(a.group.pieces[1] == orig[1] and a.group.pieces[2] == orig[2] and a.group.pieces[3] == orig[3]
        and W.recreated == 0, "開關不重建物件")
    clean(from, "車庫門")
end

-- 實機 E2E 回歸：雙開門打開時第 2、3 片移到別格重建，門口要看「關著時」各片的格子（rec.doorway）
local function scenarioDoubleDoorway()
    out("情境：雙開門門口（關著時的格子）")
    freshWorld()
    local from = #logLines + 1
    local function openDouble(x, cls)
        local g = gate(x, { double = true, cls = cls })
        cmd(g.owner, "lock", { key = g.key, on = true })
        local v = car(g, 3, { tag = 0.5 })
        register(g, v)
        driver(v)
        step()
        moveCar(v, v._x, v._y + 40)
        return g
    end
    local function locked(g)
        return allPieces(g, function(p)
            if instanceof(p, "IsoThumpable") then return p:isLockedByKey() and p._view.lockedByKey == true end
            return p._modData.CustomLock == true
        end)
    end

    -- IsoDoor：玩家站在第 2 片關著時的格子
    local a = openDouble(100, "IsoDoor")
    local d = rec(a).doorway
    check(a.door:IsOpen() and type(d) == "table" and #d == 4 and d[2].x == 101 and d[2].y == 100 and d[2].n == true,
        "IsoDoor 雙開門：開門前記下四片關著時的格子（含 north）")
    check(a.group.pieces[2]._square._y == 99, "（假引擎）開著時第 2 片已移到別格")
    local stander = newPlayer("stander", 101, 100)
    runMs(5500)
    check(a.door:IsOpen(), "第 2 片關著時的格子有人 → 過了關門延遲也不關")
    runMs(2000)
    check(a.door:IsOpen(), "2 秒後重試仍不關")
    stander._x = 130.5
    runMs(2250)
    check(not a.door:IsOpen() and locked(a), "人走開後關上並鎖回（四片 CustomLock）")
    check(rec(a).doorway == nil and rec(a).open == nil, "關好後清掉 rec.doorway")

    -- IsoThumpable：玩家站在第 2 片關著時的格子另一側（殭屍不擋，見 scenarioAutoClose）
    local b = openDouble(200, "IsoThumpable")
    check(b.door:IsOpen() and rec(b).doorway and rec(b).doorway[2].x == 201, "IsoThumpable 雙開門：開門並記下門口格")
    local stander2 = newPlayer("stander2", 201, 99)
    runMs(5500)
    check(b.door:IsOpen(), "第 2 片門線另一側那格有人 → 過了關門延遲也不關")
    runMs(2000)
    check(b.door:IsOpen(), "2 秒後重試仍不關")
    stander2._x = 230.5
    runMs(2250)
    check(not b.door:IsOpen() and locked(b), "人走開後關上並鎖回（四片 lockedByKey 並同步）")
    check(rec(b).doorway == nil, "關好後清掉 rec.doorway")

    -- 重啟：rec.doorway 存在帳本白名單內
    local c = openDouble(300, "IsoDoor")
    restart()
    d = rec(c).doorway
    check(c.door:IsOpen() and type(d) == "table" and #d == 4 and d[3].x == 302 and d[3].y == 100,
        "重啟後 rec.doorway 仍在")
    local stander3 = newPlayer("stander3", 302, 100)
    runMs(7500)
    check(c.door:IsOpen(), "重啟後第 3 片關著時的格子有人 → 不關")
    stander3._x = 330.5
    runMs(2250)
    check(not c.door:IsOpen() and locked(c) and rec(c).doorway == nil, "人走開後關上、鎖回、清掉 rec.doorway")
    clean(from, "雙開門門口")
end

-- 家族 AutoDrive 自駕車：伺服器以全域 MDAD.isAutoUsageActive(vehicle) 認車；大門中心在 AutoDriveAhead 格內、
-- 與車頭朝向（getForwardVector）夾角 ≤12° 就開，停著也算。一般車仍用平滑速度的線段預判：
-- v = (舊 v + 本次位置差速度)/2，間隔 ≥2 秒或第一次見到時歸零
local function scenarioAutoDrive()
    out("情境：AutoDrive 自駕車提早開門")
    freshWorld()
    local from = #logLines + 1
    local auto, calls = {}, 0
    MDAD = { isAutoUsageActive = function(v)
        calls = calls + 1
        return auto[v] == true
    end }
    local SPEED = 20 / 3.6   -- 20 km/h ≈ 5.56 格/秒（1 格 = 1 公尺）
    -- 登記一台車並讓人坐上駕駛座，停在大門南方 dist 格、往東偏 dx 格
    local function ready(g, dist, isAuto, dx)
        local v = car(g, 3, { tag = 0.5 })
        register(g, v)
        auto[v] = isAuto or nil
        driver(v)
        moveCar(v, g.cx + (dx or 0), g.cy + dist)
        return v
    end
    local function dist(g, v) return math.sqrt((v._x - g.cx) ^ 2 + (v._y - g.cy) ^ 2) end
    -- 等速行駛 seconds 秒，車頭朝行進方向。deg：相對「正北」（朝大門）偏幾度，180 = 遠離。
    -- batch：伺服器位置一批一批到，每兩次掃描才前進一次（一次走兩步），平均速度不變。
    -- 回傳開門時與大門的距離（沒開回 nil）與 OnTick 拋出的錯誤
    local function drive(g, v, seconds, deg, batch)
        local rad = math.rad(deg or 0)
        local ux, uy = math.sin(rad), -math.cos(rad)
        v._fx, v._fy = ux, uy
        for i = 1, math.floor(seconds * 4) do
            local k = SPEED / 4
            if batch then k = (i % 2 == 0) and SPEED / 2 or 0 end
            local ok, err = pcall(step, function() moveCar(v, v._x + ux * k, v._y + uy * k) end)
            if not ok then return nil, err end
            if g.door:IsOpen() then return dist(g, v) end
        end
        return nil
    end
    local function fmt(d) return d and string.format("%.1f", d) or "nil" end

    -- 1. 直行：自駕車在 AutoDriveAhead（預設 150）內就開，一般車要靠近才開
    local a = gate(100)
    local va = ready(a, 200, true)
    local openAt = drive(a, va, 30)
    check(openAt ~= nil and openAt <= 150 and openAt > 120, "自駕車 20 km/h 從 200 格外直行：在 120–150 格間開門（" .. fmt(openAt) .. "）")
    check(calls > 0, "有向 MDAD.isAutoUsageActive 詢問")
    unseat(va._seats[0])
    runMs(6000)
    check(not a.door:IsOpen(), "自駕車離開駕駛座後關門")
    local vn = ready(a, 200, false)
    openAt = drive(a, vn, 40)
    check(openAt ~= nil and openAt < 25, "一般車同樣速度：約 LeadSeconds×速度＋8 格才開（" .. fmt(openAt) .. "）")
    unseat(vn._seats[0])

    -- 2. 夾角（車頭朝向）：偏 8° 開；偏 20°、或平行路上大門一直在 20° 以外 → 不開
    local b = gate(300)
    local vb = ready(b, 200, true)
    openAt = drive(b, vb, 30, 8)
    check(openAt ~= nil and openAt <= 150 and openAt > 120, "自駕車行進方向偏 8°：在 150 格內開（" .. fmt(openAt) .. "）")
    local c = gate(500)
    local vc = ready(c, 200, true)
    openAt = drive(c, vc, 50, 20)
    check(openAt == nil and not c.door:IsOpen(), "自駕車行進方向偏 20°（最近距離約 68 格）：整段都不開")
    local c2 = gate(700)
    local vc2 = ready(c2, 200, true, 51)
    openAt = drive(c2, vc2, 50, 0)
    check(openAt == nil and not c2.door:IsOpen(), "平行路（橫向 51 格，150 格處夾角約 20°）直行經過：不開")

    -- 反方向、停著（看車頭朝向，不要求在動）
    local d = gate(900)
    local vd = ready(d, 20, true)
    drive(d, vd, 5, 180)
    check(not d.door:IsOpen(), "自駕車朝反方向開（從 20 格外，車頭背對大門）：不開")
    local e = gate(1100)
    local ve = ready(e, 9, true)
    ve._fx, ve._fy = 0, 1
    runMs(3000)
    check(not e.door:IsOpen(), "自駕車停在 ReadRange 外 1 格、車頭背對大門：不開")
    moveCar(ve, ve._x, e.cy + 7.5)
    runMs(1000)
    check(e.door:IsOpen(), "自駕車停著（車頭背對）進到 ReadRange：圓形範圍照開")
    local e2 = gate(1200)
    ready(e2, 100, true)
    runMs(500)
    check(e2.door:IsOpen(), "自駕車停在 100 格外（ReadRange 外、150 格內）、車頭對著大門：開")

    -- 3. AutoDriveAhead 調整
    SandboxVars.MinidoracatKnoxPass.AutoDriveAhead = 60
    local f = gate(1300)
    local vf = ready(f, 200, true)
    openAt = drive(f, vf, 40)
    check(openAt ~= nil and openAt <= 60 and openAt > 25, "AutoDriveAhead=60：在 60 格內開（" .. fmt(openAt) .. "）")
    SandboxVars.MinidoracatKnoxPass.AutoDriveAhead = 0
    local f0 = gate(1500)
    local vf0 = ready(f0, 200, true)
    openAt = drive(f0, vf0, 40)
    check(openAt ~= nil and openAt < 25, "AutoDriveAhead=0：自駕車和一般車一樣（" .. fmt(openAt) .. "）")
    SandboxVars.MinidoracatKnoxPass.AutoDriveAhead = nil

    -- 4. 平滑：位置一批一批到（每兩次掃描前進一次）。自駕車看車頭朝向、不受速度抖動影響；
    --    平滑本身由一般車的線段預判把關（不平滑時速度忽然翻倍，2 秒預判會延伸太遠）
    local h = gate(1700)
    local vh = ready(h, 200, true)
    openAt = drive(h, vh, 30, 0, true)
    check(openAt ~= nil and openAt <= 150 and openAt > 100, "位置一批一批到：自駕車照車頭朝向在 100–150 格間開（" .. fmt(openAt) .. "）")
    local h2 = gate(1900)
    local vh2 = ready(h2, 200, false)
    openAt = drive(h2, vh2, 40, 0, true)
    check(openAt ~= nil and openAt < 25, "位置一批一批到：一般車照樣開（" .. fmt(openAt) .. "）")

    -- 5. MDAD 缺席或壞掉：當一般車，OnTick 不崩
    MDAD = nil
    local m1 = gate(2100)
    openAt = drive(m1, ready(m1, 200, true), 40)
    check(openAt ~= nil and openAt < 25, "沒裝 AutoDrive（MDAD 不存在）：當一般車（" .. fmt(openAt) .. "）")
    MDAD = { isAutoUsageActive = true }
    local m2 = gate(2300)
    openAt = drive(m2, ready(m2, 200, true), 40)
    check(openAt ~= nil and openAt < 25, "MDAD.isAutoUsageActive 不是函式：當一般車（" .. fmt(openAt) .. "）")
    MDAD = 42
    local m3 = gate(2500)
    local err
    openAt, err = drive(m3, ready(m3, 200, true), 40)
    check(err == nil and openAt ~= nil and openAt < 25, "MDAD 不是 table：OnTick 不崩、當一般車（" .. fmt(openAt) .. "）")
    local throws = 0
    MDAD = { isAutoUsageActive = function()
        throws = throws + 1
        error("boom")
    end }
    local m4 = gate(2700)
    local v4 = ready(m4, 200, true)
    local m5 = gate(2900)
    local v5 = ready(m5, 40, true)   -- 同一輪掃描裡的另一台車（排在 v4 之後掃），也會讓 MDAD 丟錯
    openAt, err = drive(m4, v4, 40)
    check(err == nil and throws > 0, "MDAD.isAutoUsageActive 丟錯（" .. throws .. " 次）：OnTick 不崩")
    check(openAt ~= nil and openAt < 25, "MDAD.isAutoUsageActive 丟錯：當一般車（" .. fmt(openAt) .. "）")
    local at5
    at5, err = drive(m5, v5, 10)
    check(err == nil and at5 ~= nil and at5 < 25, "同一輪掃描的其他車照開（" .. fmt(at5) .. "）")
    MDAD = nil
    check(vecOut == 0, "BaseVehicle.allocVector3f／releaseVector3f 有借有還")
    clean(from, "AutoDrive")
end

-- 伺服器剛載入有讀頭大門的 chunk（LoadChunk，IsoChunk.java:3968）：節流歸零，下一個 tick 就掃描
local function scenarioLoadChunk()
    out("情境：載入有讀頭大門的 chunk 立刻掃描")
    freshWorld()
    local from = #logLines + 1
    local auto = {}
    MDAD = { isAutoUsageActive = function(v) return auto[v] == true end }
    local SPEED = 20 / 3.6
    local TICK = 33   -- 一個遊戲 tick（約 30 fps），遠小於 250 ms 掃描間隔
    local plain = makeDoor("IsoDoor", 900, 100)   -- 沒有讀頭標記的一般門
    -- 自駕車以 20 km/h 朝門直行，最後一次完整掃描時剛好在 150.1 格（AutoDriveAhead 外）
    local function approach(g)
        local v = car(g, 3, { tag = 0.5 })
        register(g, v)
        auto[v] = true
        driver(v)
        moveCar(v, g.cx, g.cy + 150.1 + 12 * SPEED / 4)
        for _ = 1, 12 do step(function() moveCar(v, v._x, v._y - SPEED / 4) end) end
        return v
    end
    -- 時間只前進 ms，期間載入 sq 所在的 chunk，再跑一次 OnTick
    local function tickAfter(v, ms, sq)
        nowMs = nowMs + ms
        moveCar(v, v._x, v._y - SPEED * ms / 1000)
        if sq then loadChunk(sq:getX(), sq:getY()) end
        fire("OnTick")
    end

    local a = gate(100)
    check(a.door:hasModData() and a.door._modData.KnoxPassReader ~= nil, "錨點有讀頭標記")
    local va = approach(a)
    check(not a.door:IsOpen() and va._y - a.cy > 150, "最後一次掃描時在 150 格外，門關著")
    tickAfter(va, TICK, a.door:getSquare())
    check(a.door:IsOpen() and va._y - a.cy < 150,
        "載入錨點所在的 chunk 後下一個 tick（33 ms）就掃描並開門（" .. string.format("%.1f", va._y - a.cy) .. " 格）")

    local b = gate(300)
    local vb = approach(b)
    tickAfter(vb, TICK, plain:getSquare())
    check(not b.door:IsOpen(), "反面：載入的 chunk 只有沒裝讀頭的門 → 33 ms 後不掃描、不開")
    tickAfter(vb, TICK, square(1000, 1000, 0))
    check(not b.door:IsOpen(), "反面：載入空的 chunk → 66 ms 後仍不掃描")
    tickAfter(vb, 250 - 2 * TICK)
    check(b.door:IsOpen(), "滿 250 ms 照常掃描並開門")

    local c = gate(500)
    local vc = approach(c)
    W.unloaded["496,96,0"] = true   -- 這個 chunk 的 (0, 0, 0) 格不存在
    tickAfter(vc, TICK, c.door:getSquare())
    W.unloaded["496,96,0"] = nil
    check(c.door:IsOpen(), "chunk 的 (0, 0, 0) 格不存在：用其他格算出 chunk，照樣下一個 tick 就掃描")
    MDAD = nil
    clean(from, "LoadChunk")
end

-- 感應盒換車：登記清單顯示「最後一次看到這顆感應盒時所在的車」（Server.lua buildState、Sensor.lua S.open 兩個更新點）
local function scenarioTagScript()
    out("情境：感應盒換車後更新車型")
    freshWorld()
    local from = #logLines + 1
    local CAR, TRUCK, SPORT = "Base.CarNormal", "Base.PickUpTruck", "Base.SportsCar"
    local function moveTag(src, dst)
        dst._parts.KnoxPassTag._item = src._parts.KnoxPassTag._item
        src._parts.KnoxPassTag._item = nil
        return dst._parts.KnoxPassTag._item:getID()
    end
    local function nearbyOf(st, vid)
        for _, n in ipairs(st.nearby or {}) do if n.vid == vid then return n end end
        return nil
    end

    -- A. 換到 B 車、停在 15 格內 → 擁有者 query 更新
    local a = gate(100)
    local va = car(a, 3, { tag = 0.5 })
    register(a, va)
    local vb = makeVehicle(a.cx, a.cy + 10, { script = TRUCK })
    local id = moveTag(va, vb)
    moveCar(va, va._x, va._y + 40)
    local stranger = makeVehicle(a.cx + 4, a.cy + 6, { tag = 0.5, script = SPORT })   -- 沒登記的感應盒
    local strangerId = stranger._parts.KnoxPassTag._item:getID()
    check(rec(a).tags[id].script == CAR, "登記時記下 A 車車型")
    local other = newPlayer("other", 100, 101)
    local ores, st = cmd(other, "query", { key = a.key })
    check(ores.why == "NotOwner" and st == nil and rec(a).tags[id].script == CAR, "反面：非擁有者 query 被拒、不改帳本車型")
    _, st = cmd(a.owner, "query", { key = a.key })
    check(st and st.tags and #st.tags == 1 and st.tags[1].script == TRUCK, "擁有者 query：已登記清單顯示 B 車車型")
    local nb = nearbyOf(st, vb:getId())
    check(nb ~= nil and nb.registered == true and nb.script == TRUCK, "附近車輛有 B 車且標記已登記")
    check(rec(a).tags[id].script == TRUCK, "帳本 rec.tags[id].script 已改成 B 車")
    local ns = nearbyOf(st, stranger:getId())
    check(ns ~= nil and ns.registered == false and rec(a).tags[strangerId] == nil, "反面：沒登記的感應盒在附近不新增帳本項目")

    -- B1. 門已經開著，B 車緊跟著開過去 → 更新
    local b = gate(300)
    local lead = car(b, 3, { tag = 0.5 })
    register(b, lead)
    local vOld = car(b, 5, { tag = 0.5 })
    register(b, vOld)
    local truck = makeVehicle(b.cx, b.cy + 60, { script = TRUCK })
    local idB = moveTag(vOld, truck)
    moveCar(vOld, vOld._x, vOld._y + 80)
    driver(lead)
    step()
    check(b.door:IsOpen() and rec(b).tags[idB].script == CAR, "另一台登記車先開門（B 車的感應盒還記著舊車型）")
    driver(truck)
    moveCar(truck, b.cx, b.cy + 5)
    runMs(500)
    check(b.door:IsOpen() and rec(b).tags[idB].script == TRUCK, "門已開著，B 車開過大門 → 帳本車型改成 B 車")

    -- B2. 門關著，B 車開過去開門 → 更新
    local c = gate(500)
    local vOld2 = car(c, 3, { tag = 0.5 })
    register(c, vOld2)
    local sport = makeVehicle(c.cx, c.cy + 60, { script = SPORT })
    local idC = moveTag(vOld2, sport)
    moveCar(vOld2, vOld2._x, vOld2._y + 80)
    driver(sport)
    moveCar(sport, c.cx, c.cy + 5)
    step()
    check(c.door:IsOpen() and rec(c).tags[idC].script == SPORT, "門關著，B 車開過去開門 → 帳本車型改成 B 車")

    -- C. 步行開門不改車型
    local d = gate(700)
    local vd = car(d, 3, { tag = 0.5 })
    register(d, vd)
    local walker = newPlayer("walker", 700, 101)
    local tagD = vd._parts.KnoxPassTag._item
    vd._parts.KnoxPassTag._item = nil
    walker._inv:AddItem(tagD)
    rec(d).tags[tagD:getID()].script = SPORT
    check(cmd(walker, "open", { key = d.key }).ok == true and d.door:IsOpen(), "非擁有者帶著感應盒步行開門")
    check(rec(d).tags[tagD:getID()].script == SPORT, "反面：步行開門（沒有車）不改帳本車型")

    -- D. 重啟後仍是 B 車
    restart()
    check(rec(a).tags[id].script == TRUCK and rec(b).tags[idB].script == TRUCK and rec(c).tags[idC].script == SPORT,
        "重啟後帳本車型仍是 B 車")
    clean(from, "感應盒換車")
end

-- 零件安裝／拆下完成的掛勾（vehicle_knoxpass_parts.txt 的 complete → KP.onTagInstalled／onTagUninstalled）
local function scenarioTagHooks()
    out("情境：感應盒裝上／拆下掛勾")
    freshWorld()
    local from = #logLines + 1
    local TRUCK, SPORT = "Base.PickUpTruck", "Base.SportsCar"
    local a, a2 = gate(100), gate(110)
    local vA = makeVehicle(105.5, 112.5, { tag = 0.5 })
    register(a, vA)
    register(a2, vA)
    local item = vA._parts.KnoxPassTag._item
    local id = item:getID()
    local function scripts() return rec(a).tags[id] and rec(a).tags[id].script, rec(a2).tags[id] and rec(a2).tags[id].script end
    local function tagCount(g)
        local n = 0
        for _ in pairs(rec(g).tags) do n = n + 1 end
        return n
    end
    local s1, s2 = scripts()
    check(s1 == "Base.CarNormal" and s2 == "Base.CarNormal", "同一顆感應盒登記在兩扇門，記著 A 車車型")

    -- 裝進 B 車（遠離大門，被動更新碰不到）
    local vB = makeVehicle(300.5, 300.5, { script = TRUCK })
    vA._parts.KnoxPassTag._item = nil
    vB._parts.KnoxPassTag._item = item
    KP.onTagInstalled(vB, vB._parts.KnoxPassTag)
    s1, s2 = scripts()
    check(s1 == TRUCK and s2 == TRUCK, "onTagInstalled：登記的每扇門車型都改成 B 車")
    local vX = makeVehicle(320.5, 300.5, { tag = 0.5, script = SPORT })
    local n1, n2 = tagCount(a), tagCount(a2)
    KP.onTagInstalled(vX, vX._parts.KnoxPassTag)
    check(rec(a).tags[vX._parts.KnoxPassTag._item:getID()] == nil and tagCount(a) == n1 and tagCount(a2) == n2,
        "反面：沒登記的感應盒裝上車不新增帳本項目")

    -- 拆下（原版先清空零件再呼叫 complete）
    vB._parts.KnoxPassTag._item = nil
    KP.onTagUninstalled(vB, vB._parts.KnoxPassTag, item)
    s1, s2 = scripts()
    check(s1 == nil and s2 == nil and rec(a).tags[id] ~= nil and rec(a2).tags[id] ~= nil,
        "onTagUninstalled：每扇門車型清空、登記保留")
    local _, st = cmd(a.owner, "query", { key = a.key })
    check(st and st.tags and #st.tags == 1 and st.tags[1].id == id and st.tags[1].script == nil, "擁有者查詢：已登記清單車型為 nil（未裝在車上）")

    -- 掛勾漏掉時的保險：感應盒回到 B 車、B 停到門邊，擁有者查詢就改回來
    vB._parts.KnoxPassTag._item = item
    moveCar(vB, a.cx, a.cy + 10)
    _, st = cmd(a.owner, "query", { key = a.key })
    check(st and st.tags[1].script == TRUCK and rec(a).tags[id].script == TRUCK, "被動更新：B 車停到門邊、擁有者查詢後變回 B 車")
    check(rec(a2).tags[id].script == nil, "沒查詢的另一扇門維持 nil")

    restart()
    s1, s2 = scripts()
    check(s1 == TRUCK and s2 == nil and rec(a2).tags[id] ~= nil, "重啟後車型狀態保留（B 車／nil）")
    clean(from, "掛勾")
end

-- 推送已授權大門（Sensor.lua pushPasses）與客戶端 API KnoxPassAPI.willOpenFor（Gates.lua）
local function passesSince(p, mark)
    local list = {}
    for i = mark + 1, #W.sent do
        local s = W.sent[i]
        if s.cmd == "passes" and s.player == p then list[#list + 1] = s.args end
    end
    return list
end
local function keySet(args)   -- 照 Client.lua:101-106 把推送轉成 KP.passes 的形狀
    local keys, n = {}, 0
    for _, key in pairs(args.keys) do
        keys[key] = true
        n = n + 1
    end
    return keys, n
end
local function sameKeys(args, want)
    local keys, n = keySet(args)
    if n ~= #want then return false end
    for _, k in ipairs(want) do if not keys[k] then return false end end
    return true
end

local function scenarioPasses()
    out("情境：推送已授權大門")
    freshWorld()
    local from = #logLines + 1
    local a, b = gate(100), gate(110)
    local v = makeVehicle(105.5, 112.5, { tag = 0.5 })
    register(a, v)
    local item = v._parts.KnoxPassTag._item
    local id = item:getID()
    local p = driver(v)
    local plain = makeVehicle(300.5, 300.5)
    local q = driver(plain)
    local mark = #W.sent
    step()
    local got = passesSince(p, mark)
    check(#got == 1 and got[1].tag == id and sameKeys(got[1], { a.key }), "駕駛上了有登記感應盒的車：推送 tag 與登記的大門")
    check(#passesSince(q, mark) == 0, "反面：一般車（沒有感應盒）不推送")

    mark = #W.sent
    runMs(4500)
    check(#passesSince(p, mark) == 0, "沒變動時 5 秒內不重推")
    runMs(500)
    check(#passesSince(p, mark) == 1, "滿 5 秒補推")

    mark = #W.sent
    register(b, v)
    step()
    got = passesSince(p, mark)
    check(#got == 1 and sameKeys(got[1], { a.key, b.key }), "擁有者登記另一扇門：下一輪掃描就重推（不等 5 秒）")

    local other = newItem(TAG, 0.5)
    v._parts.KnoxPassTag._item = other
    mark = #W.sent
    step()
    got = passesSince(p, mark)
    check(#got == 1 and got[1].tag == other:getID() and sameKeys(got[1], {}), "換一顆感應盒：立刻推新的 tag（沒登記任何門）")
    v._parts.KnoxPassTag._item = item
    step()

    cmd(a.owner, "unregister", { key = a.key, tagIds = { id } })
    mark = #W.sent
    step()
    got = passesSince(p, mark)
    check(#got == 1 and got[1].tag == id and sameKeys(got[1], { b.key }), "取消登記：重推的 keys 不含那扇門")
    clean(from, "推送")
end

local function scenarioWillOpenFor()
    out("情境：KnoxPassAPI.willOpenFor")
    freshWorld()
    local from = #logLines + 1
    local api = KnoxPassAPI.willOpenFor
    check(KnoxPassAPI.VERSION >= 3 and type(api) == "function" and type(KnoxPassAPI.whyText) == "function",
        "KnoxPassAPI.VERSION 3 起提供 willOpenFor 與 whyText（AutoDrive 照這個條件判斷）")
    local a = gate(100)
    local c = gate(104, { power = false })
    local d = gate(108, { double = true })
    local n = gate(114)                        -- 有讀頭但沒登記這顆感應盒
    local plainDoor = makeDoor("IsoDoor", 120, 100)
    local v = makeVehicle(106.5, 110.5, { tag = 0.5 })
    local function both(o) -- willOpenFor 的兩個回傳值合成一個字串，方便比對
        local r, why = api(v, o)
        return tostring(r) .. "/" .. tostring(why)
    end
    register(a, v)
    register(c, v)
    register(d, v)
    local p = driver(v)
    local mark = #W.sent
    step()
    local got = passesSince(p, mark)
    check(#got == 1 and sameKeys(got[1], { a.key, c.key, d.key }), "推送三扇登記的門")
    KP.passes = { tag = got[1].tag, keys = (keySet(got[1])) }
    check(not d.door:IsOpen(), "（前提）雙開門關著")

    check(both(a.door) == "true/nil", "登記、有電、有供電 → true，不帶原因")
    MODE, p._num, p._local = "client", 1, true
    check(both(a.door) == "false/nil", "多人副玩家駕駛同一台車，不能沿用主玩家的通行預告")
    MODE = "sp"
    check(both(a.door) == "true/nil", "單機分割照舊預告")
    MODE, p._num, p._local = "server", 0, false
    check(both(n.door) == "false/NotRegistered", "有讀頭但沒登記這顆感應盒 → false, NotRegistered")
    check(both(plainDoor) == "false/nil", "沒有讀頭的一般門 → false，不帶原因")
    local item = v._parts.KnoxPassTag._item
    item:setCurrentUsesFloat(0)
    check(both(a.door) == "false/TagEmpty", "感應盒沒電 → false, TagEmpty")
    item:setCurrentUsesFloat(0.5)
    v._parts.KnoxPassTag._item = newItem(TAG, 0.5)
    check(both(a.door) == "false/nil", "換了別顆感應盒、還沒收到它的推送 → false，不帶原因")
    v._parts.KnoxPassTag._item = nil
    check(both(a.door) == "false/NoTag" and both(plainDoor) == "false/nil",
        "車上沒有感應盒：有讀頭的門 NoTag、一般門不帶原因")
    v._parts.KnoxPassTag._item = item
    check(both(c.door) == "false/NoPower", "RequirePower 且門沒供電 → false, NoPower")
    SandboxVars.MinidoracatKnoxPass.RequirePower = false
    check(both(c.door) == "true/nil", "RequirePower=false 時沒供電也 true")
    SandboxVars.MinidoracatKnoxPass.RequirePower = nil
    check(both(v) == "false/nil", "非門物件（車輛）→ false，不帶原因")
    check(api(v, d.group.pieces[2]) == true and api(v, d.group.pieces[3]) == true and api(v, d.group.pieces[4]) == true,
        "雙開門第 2、3、4 片解析到同一扇門 → true")
    KP.passes = nil
    check(both(a.door) == "false/nil", "KP.passes 為 nil → false，不帶原因")
    local realGetText = getText
    getText = function(key)
        if key == "IGUI_KnoxPass_Why_NoPower" then return "no power" end
        if key == "IGUI_KnoxPass_Why_Error" then return "error" end
        return key
    end
    check(KnoxPassAPI.whyText("NoPower") == "no power" and KnoxPassAPI.whyText("Bogus") == "error"
        and KnoxPassAPI.whyText(nil) == "error", "whyText：認得的代碼回翻譯、不認得的回通用說法")
    getText = realGetText
    clean(from, "willOpenFor")
end

local function scenarioCharging()
    out("情境：充電")
    freshWorld()
    local v = makeVehicle(0, 0, { tag = 0.5, battery = 0.5 })
    local part = v._parts.KnoxPassTag
    local deltas = W.partDeltas
    KP.onPartUpdate(v, part, 1)
    check(near(charge(v), 0.503) and W.partDeltas == deltas + 1, "電瓶 >10%：每遊戲分鐘充 20%/60 並 transmitPartUsedDelta")
    part._item:setCurrentUsesFloat(0.5)
    KP.onPartUpdate(v, part, 600)
    check(near(charge(v), 0.517), "離線補償單次最多算 5 分鐘")
    part._item:setCurrentUsesFloat(0.5)
    v._battery = 0.1
    deltas = W.partDeltas
    KP.onPartUpdate(v, part, 5)
    check(near(charge(v), 0.5) and W.partDeltas == deltas, "電瓶 ≤10% 不充電、不同步")
    v._battery = 0.11
    KP.onPartUpdate(v, part, 5)
    check(charge(v) > 0.5, "電瓶 11% 會充")
    part._item:setCurrentUsesFloat(0.5)
    v._battery = 0.8
    MODE = "client"
    KP.onPartUpdate(v, part, 5)
    MODE = "server"
    check(near(charge(v), 0.5), "MP client 端不充電")
    part._item:setCurrentUsesFloat(1)
    deltas = W.partDeltas
    KP.onPartUpdate(v, part, 5)
    check(near(charge(v), 1) and W.partDeltas == deltas, "滿電不再同步")
    part._item = newItem("Base.CarBattery1", 0.5)
    KP.onPartUpdate(v, part, 5)
    check(near(part._item:getCurrentUsesFloat(), 0.5), "槽裡不是感應盒就不碰")
end

-- ===== 抬升閘門 =====
local KIT = "MinidoracatKnoxPass.BoomBarrierKit"
-- entity 建造：照 ISBuildIsoEntity.setInfo 逐格 IsoThumpable.new → AddSpecialObject → 每格拷一份 need: 材料 → OnCreate。
-- 車道放的是替代 tile（真車道＋160），格子排法同 entity_knoxpass_barrier.txt：N 一列沿 +x（機箱、車道 1-3）；
-- W 四列沿 +y（車道 3、2、1、機箱）；S 一列沿 +x（車道 1-3、機箱）；E 四列沿 +y（機箱、車道 3、2、1）。
-- 回傳表以真 tile 編號為鍵：車道 0-5／80-85（OnCreate 換成的 IsoDoor）、機箱 6、7、86、87
local BARRIER_FACES = {
    N = { { 0, 0, 6 }, { 1, 0, 160 }, { 2, 0, 161 }, { 3, 0, 162 } },
    W = { { 0, 0, 165 }, { 0, 1, 164 }, { 0, 2, 163 }, { 0, 3, 7 } },
    S = { { 0, 0, 240 }, { 1, 0, 241 }, { 2, 0, 242 }, { 3, 0, 86 } },
    E = { { 0, 0, 87 }, { 0, 1, 245 }, { 0, 2, 244 }, { 0, 3, 243 } },
}
local function buildBarrier(x, y, face, builder)
    local made, ent = {}, { size = #BARRIER_FACES[face] }
    for _, t in ipairs(BARRIER_FACES[face]) do
        local lane = t[3] >= 160
        -- _north 一律 false：entity 游標不更新 self.north，create 收到的 north 永遠是 false（barrier-mp 2026-10-05 實踩）
        local th = new("IsoThumpable", Thump, {
            _open = false, _locked = false, _lockedByKey = false, _keyId = -1, _modData = {}, _north = false,
            _obstructed = false, _view = { modData = {} }, _spriteObj = barrierSprite(t[3]),
            _isDoor = lane, _buildMaterials = { [KIT] = 1 }, _entityMulti = true, _entity = ent,
        })
        ent[#ent + 1] = th
        syncView(th)
        square(x + t[1], y + t[2], 0):AddSpecialObject(th)
        local res = KP.Barrier.onCreate({ thumpable = th, character = builder, facing = face })
        made[lane and t[3] - 160 or t[3]] = res and res.replaceObject and res.object or th
    end
    return made
end
local function present(o) return o._square ~= nil end
-- 右鍵 Knox Pass「拆除整座」（Server.lua H.dismantle）：玩家站到 obj 那格（at＝false 時站在原地）送指令，送完站回原位；選用 expect＝確認框登記數
local function dismantle(player, obj, at, expect, bare)
    local x, y, sq = player._x, player._y, obj._square
    if at ~= false then player._x, player._y = sq._x + 0.5, sq._y + 0.5 end
    local res = cmd(player, "dismantle", { x = sq._x, y = sq._y, z = sq._z, index = obj:getObjectIndex(), expect = expect, bare = bare })
    player._x, player._y = x, y
    return res
end

local function scenarioBarrier()
    out("情境：抬升閘門（建造、內建讀頭、開關、擋車、拆除）")
    freshWorld()
    local from = #logLines + 1
    local builder = newPlayer("builder", 201, 103)
    local n = buildBarrier(200, 100, "N", builder)
    check(instanceof(n[0], "IsoDoor") and instanceof(n[1], "IsoDoor") and instanceof(n[2], "IsoDoor")
        and n[0]._square == square(201, 100, 0) and n[2]._square == square(203, 100, 0), "N 向：三格車道換成 IsoDoor（x+1..x+3）")
    check(instanceof(n[6], "IsoThumpable") and n[6]._square == square(200, 100, 0) and #square(201, 100, 0)._objects == 1,
        "機箱留著 IsoThumpable；車道格的 thumpable 已移走")
    check(not n[0]:isLocked() and not n[0]:isLockedByKey() and not n[2]:isLocked(), "IsoDoor 建構子上的鎖已解（車庫門的 locked 看站位）")
    check(n[6]:getBuildMaterials()[KIT] == 1 and n[0].getBuildMaterials == nil, "只有機箱帶一份組件（車道的 thumpable 連材料一起換掉）")
    check(KP.Ledger.get("201,100,0N") == nil, "建造當下還不登記（等整條鏈到齊）")
    step()
    local r = KP.Ledger.get("201,100,0N")
    check(r ~= nil and r.owner == "builder" and r.sid == nil and r.builtin == true and r.kind == "Barrier"
        and near(r.cx, 202.5) and near(r.cy, 100.5), "下一個 tick 自動登記：擁有者是建造者、內建讀頭、類型 Barrier、中心在中間車道")
    check(n[0]._modData[KP.MARKER_OWNER] == "builder" and n[0]._view.modData[KP.MARKER_OWNER] == "builder", "錨點（車道 1）標記擁有者並同步")
    local ad, an = KP.Gates.resolve(n[2])
    local ps = KP.Gates.pieces(ad, an)
    check(an == n[0] and #ps == 3 and ps[1] == n[0] and ps[2] == n[1] and ps[3] == n[2], "點車道 3 也找得到錨點車道 1，整組三片")
    check(KP.Gates.resolve(n[6]) == nil, "機箱不是門")

    local w = buildBarrier(300, 100, "W", builder)
    step()
    local rw = KP.Ledger.get("300,102,0W")
    local wad, wan = KP.Gates.resolve(w[5])
    check(rw ~= nil and rw.builtin == true and wan == w[3] and #KP.Gates.pieces(wad, wan) == 3 and w[7]._square == square(300, 103, 0),
        "W 向：錨點是車道 1（y+2，鏈的最大 y），機箱在 y+3，整組三片")

    local g = { key = "201,100,0N", owner = builder }
    square(201, 100, 0)._grid = true
    local v = makeVehicle(202.5, 103.5, { tag = 0.5 })
    check(register(g, v).ok == true, "擁有者登記車輛")
    driver(v)
    nowMs = nowMs + 33
    fire("OnTick")
    local early = n[0]:IsOpen()
    loadChunk(201, 100)
    fire("OnTick")
    check(not early and n[0]:IsOpen() and n[1]:IsOpen() and n[2]:IsOpen() and KP.barrierIndex(n[0]) == 8 and KP.barrierIndex(n[2]) == 10,
        "已登記的車接近：閘門所在的 chunk 載入後下一個 tick 就掃描（不等 250 ms），三片一起開，換成開啟 sprite（＋8）")
    local blocker = makeVehicle(202.5, 100.0)
    blocker._cover = { ["202,100,0"] = true, ["202,99,0"] = true }
    moveCar(v, v._x, v._y + 40)
    local blocked = W.garageBlocked
    runMs(9000)
    check(n[0]:IsOpen() and W.garageBlocked == blocked, "車停在桿下、跨過門線：不關，也不呼叫 ToggleDoor（不洗擋住提示）")
    blocker._cover = { ["250,250,0"] = true }
    runMs(2250)
    check(not n[0]:IsOpen() and not n[2]:IsOpen() and KP.barrierIndex(n[0]) == 0, "車開走後關上，換回關閉 sprite")
    moveCar(v, 202.5, 100.5)
    step()
    check(n[0]:IsOpen(), "車停在門格上（沒跨線）照樣開：車庫門開門不查擋車（D:1583 只在關門時查）")

    local res = cmd(builder, "uninstall", { key = g.key })
    check(res.ok == false and res.why == "BuiltIn" and KP.Ledger.get(g.key) ~= nil and countType(builder._inv, READER) == 0,
        "內建讀頭不能單獨拆：BuiltIn、帳本還在、沒有多出讀頭")

    -- 程式自己建立的原版拆解（其他 MOD、改過的客戶端；ISDismantleAction 與傢俱模式的 scrap 兩條路）對閘門一端：拒絕，
    -- 不掉料、不移除（Barrier.lua）；其他物件照原樣
    local drops = W.dropped[KIT]
    check(ISDismantleAction.complete({ thumpable = n[6], character = builder }) == false and ISDismantleAction.calls == 0
        and W.dropped[KIT] == drops and present(n[6]) and present(n[0]) and KP.Ledger.get(g.key) ~= nil,
        "原版拆解動作對閘門機箱：拒絕、不呼叫原函式、不掉料，閘門與帳本都在")
    ISThumpableSpriteProps.scrapObjectViaCursor({ object = n[6] }, builder)
    check(ISThumpableSpriteProps.calls == 0 and W.dropped[KIT] == drops and present(n[6]) and present(n[0])
        and KP.Ledger.get(g.key) ~= nil, "傢俱模式的拆解對閘門機箱：不呼叫原函式、不掉料，閘門與帳本都在")
    local crate, crate2 = makePiece("IsoThumpable", 260, 100, true), makePiece("IsoThumpable", 262, 100, true)
    ISThumpableSpriteProps.scrapObjectViaCursor({ object = crate2 }, builder)
    check(ISDismantleAction.complete({ thumpable = crate, character = builder }) == true and ISDismantleAction.calls == 1
        and not present(crate) and ISThumpableSpriteProps.calls == 1 and not present(crate2),
        "兩條原版拆解路對不是閘門的物件：各照呼叫原函式一次")

    res = dismantle(builder, n[6])
    check(res.ok == true and not present(n[6]) and not present(n[0]) and not present(n[1]) and not present(n[2]),
        "右鍵拆除整座閘門（擁有者、螺絲起子）：機箱與三片車道一起移除")
    check(W.dropped[KIT] == 1 and W.dropSq == square(200, 100, 0), "只退一個組件，落在機箱那格")
    check(KP.Ledger.get(g.key) == nil, "帳本記錄一起刪")
    step()

    ISDestroyStuffAction.complete({ item = w[5] })
    check(not present(w[5]) and not present(w[4]) and not present(w[3]) and not present(w[7])
        and KP.Ledger.get("300,102,0W") == nil and W.dropped[KIT] == 1, "大錘敲車道 3：整座移除、帳本刪除、不退組件")

    local d = buildBarrier(400, 100, "N", builder)
    step()
    fire("OnDestroyIsoThumpable", d[6], nil)
    check(not present(d[0]) and not present(d[2]) and not present(d[6]) and KP.Ledger.get("401,100,0N") == nil,
        "機箱被打壞：整座移除、帳本刪除")
    -- 另外兩個方向的查找：N 向從車道找機箱（x-1）、W 向從機箱找車道 1（y-1）
    local nb = buildBarrier(700, 100, "N", builder)
    local wb = buildBarrier(800, 100, "W", builder)
    step()
    ISDestroyStuffAction.complete({ item = nb[1] })
    fire("OnDestroyIsoThumpable", wb[7], nil)
    check(not present(nb[6]) and not present(nb[0]) and not present(nb[2]) and KP.Ledger.get("701,100,0N") == nil
        and not present(wb[3]) and not present(wb[5]) and KP.Ledger.get("800,102,0W") == nil,
        "N 向大錘敲車道 2 連機箱一起移除；W 向機箱被打壞連車道一起移除")
    -- 殭屍／武器打壞車道：IsoDoor.destroyGarageDoor 逐片 destroy → transmitRemoveItemFromSquare（D:3283-3322、1199-1202），
    -- 原版只拆車道鏈；機箱、帳本、Sensor 狀態靠 OnObjectAboutToBeRemoved 記下、下一個 tick 收掉
    local z = buildBarrier(900, 100, "N", builder)
    step()
    local forgot, forget = {}, KP.Sensor.forget
    KP.Sensor.forget = function(key) forgot[#forgot + 1] = key; return forget(key) end
    local kits = W.dropped[KIT]
    for i = 0, 2 do z[i]._square:transmitRemoveItemFromSquare(z[i]) end
    step()
    KP.Sensor.forget = forget
    check(not present(z[6]) and KP.Ledger.get("901,100,0N") == nil and forgot[1] == "901,100,0N" and W.dropped[KIT] == kits,
        "車道被打壞：下一個 tick 機箱一起移除、帳本與 Sensor 狀態清掉、不退組件")

    -- 反面：一般門與原版車庫門照原版行為，不會被當成閘門整組移除
    local plain = makeDoor("IsoThumpable", 500, 100)
    plain._buildMaterials = { ["Base.Plank"] = 2 }
    local gg = makeGarage(510, 100)
    local gone0 = W.removedObjs
    check(dismantle(builder, plain).why == "NoGate" and dismantle(builder, gg.pieces[1]).why == "NoGate"
        and present(plain) and W.removedObjs == gone0, "反面：一般門、原版車庫門不給 Knox Pass 拆除（NoGate），什麼都不移")
    local before = W.removedObjs
    ISDestroyStuffAction.complete({ item = gg.pieces[2] })
    check(present(gg.pieces[1]) and present(gg.pieces[3]) and W.removedObjs == before + 1 and W.dropped["Base.Plank"] == nil,
        "原版車庫門大錘只少一片")
    check(KP.Gates.kind(KP.Gates.byId("vanilla.IsoDoor"), gg.pieces[1]) == "Garage", "原版車庫門類型仍是 Garage")

    local couch = newPlayer("couch", 601, 103, { num = 1 })
    local s = buildBarrier(600, 100, "N", couch)
    step()
    local rs = KP.Ledger.get("601,100,0N")
    check(not rs and s[0]._modData[KP.MARKER_OWNER] == nil, "分割畫面副玩家不會登記新讀頭或留下無主標記")
    clean(from, "抬升閘門")
end

local function scenarioBarrierAnim()
    out("情境：抬升閘門動畫補播（SP 與 MP client）")
    freshWorld("sp")
    local from = #logLines + 1
    local me = newPlayer("me", 201, 103)
    W.locals = { me }
    local built = buildBarrier(200, 100, "N", me)
    local a = built[1]   -- 桿子掛車道 2（build_barrier_tiles.py；錨點車道 1 掛路面）
    step()
    check(KP.Ledger.get("201,100,0N").owner == "me", "SP：建造者就是擁有者")
    local function smTime(o) return W.spriteModels[o._smName]._time end   -- 掛桿子那片目前通道的 animationTime
    a:ToggleDoor(me)   -- 車庫門本機 toggle 不播動畫（D:1396-1410）；假引擎同樣不設 animating
    step()
    check(a:isAnimating() and a._smName == "MinidoracatKnoxPass_barrier_16" and smTime(a) < 0.02
        and built[0]._smName == nil and not built[0]:isAnimating(),
        "SP 開門：車道 2 設 animating，用抬起組（綠燈）第一個通道 16，從關的姿勢起步；錨點（車道 1）不動")
    local times, sets = { smTime(a) }, W.smSets
    for _ = 1, 7 do
        step()
        times[#times + 1] = smTime(a)
    end
    local inc = true
    for i = 2, #times do inc = inc and times[i] > times[i - 1] end
    check(inc and W.smSets - sets == 7 and a._smName == "MinidoracatKnoxPass_barrier_16",
        "每個 tick 都往前推一格（同一個通道，只改時間）：不是每半秒跳一個姿勢")
    check(math.abs(smTime(a) - 0.4375) < 0.011, "1.75 秒：時間 0.4375（1.75／4）")
    a:ToggleDoor(me)
    step()
    check(a._smName == "MinidoracatKnoxPass_barrier_48" and math.abs(smTime(a) - 0.5) < 0.011
        and W.spriteModels["MinidoracatKnoxPass_barrier_16"]._time >= 0.4375,
        "2 秒時改成放下：換放下組（紅燈）通道 48，從目前姿勢（0.5）接著往回走，不跳回端點")
    local inv = W.invalidated
    runMs(2000)
    check(a._smName == nil and not a:isAnimating() and W.invalidated > inv, "走完：清掉姿勢（車道 2 的 tile 自己帶桿子）、停止 animating、重畫 chunk")
    local sa = buildBarrier(300, 100, "S", me)[81]
    local ea = buildBarrier(220, 110, "E", me)[84]   -- 離本機玩家 120 格內才追（BarrierAnim FAR）
    local na = buildBarrier(240, 120, "N", me)[1]
    step()
    sa:ToggleDoor(me)
    ea:ToggleDoor(me)
    a:ToggleDoor(me)
    na:ToggleDoor(me)
    step()
    check(sa._smName == "MinidoracatKnoxPass_barrier_96" and ea._smName == "MinidoracatKnoxPass_barrier_112",
        "S／E 向（轉 180°）的車道 2：通道從 96／112 起（N／W 的＋80）")
    local chans = { [a._smName or ""] = true, [na._smName or ""] = true }
    check(chans["MinidoracatKnoxPass_barrier_16"] and chans["MinidoracatKnoxPass_barrier_17"],
        "兩座同款同方向的閘門同時抬起：各用一個通道（16、17），不會互相蓋掉時間")
    runMs(4250)
    sa:ToggleDoor(me)
    step()
    check(sa._smName == "MinidoracatKnoxPass_barrier_128" and smTime(sa) > 0.95, "S 向放下：紅燈那組（96＋32＝128）從開的姿勢起步")
    local sets = W.smSets
    for _ = 1, 5 do   -- 不對齊 1/96 的時間點：每幀 7 ms，一格是 41.7 ms
        nowMs = nowMs + 7
        fire("OnTick")
    end
    local q = smTime(sa) * 96
    check(math.abs(q - math.floor(q + 0.5)) < 1e-9 and W.smSets - sets <= 1,
        "時間量化成 1/96（引擎的骨架矩陣快取每個模型最多 97 筆），同一格的幾幀不重複設定")

    -- 每扇門的開關速度（加速）：靜止時車道 2 換成加速版 spriteModel，補播照 2.5 秒走（正常 4 秒）；標記在錨點
    local fb = buildBarrier(260, 100, "N", me)
    local fa = fb[1]
    step()
    me._x, me._y = 261.5, 102.5
    cmd(me, "settings", { key = "261,100,0N", speed = "fast" })   -- SP 的回覆直接呼叫 client（不經 sendServerCommand），驗帳本
    check(KP.Ledger.get("261,100,0N").speed == "fast" and fb[0]._modData[KP.MARKER_SPEED] == "fast",
        "擁有者設加速：帳本記 fast、錨點標記")
    runMs(1000)   -- BarrierAnim 每秒對一次標記
    check(fa._smName == "MinidoracatKnoxPassFast_barrier_1" and fb[0]._smName == nil,
        "靜止的加速門：車道 2 換成加速版 spriteModel（關的那張），錨點不覆寫")
    fa:ToggleDoor(me)
    step()
    check(fa._smName == "MinidoracatKnoxPass_barrier_16" and fa:isAnimating(), "補播期間用共用的通道（比例時間，兩種速度同一組姿勢）")
    runMs(2250)
    local mid = fa:isAnimating()
    runMs(250)
    check(mid and not fa:isAnimating() and fa._smName == "MinidoracatKnoxPassFast_barrier_9",
        "2.25 秒還在動、2.5 秒走完（正常要 4 秒）：換回加速版（開的那張）")
    cmd(me, "settings", { key = "261,100,0N", speed = "default" })
    check(KP.Ledger.get("261,100,0N").speed == nil and fb[0]._modData[KP.MARKER_SPEED] == nil, "改回正常：帳本不存值、拿掉標記")
    runMs(1000)
    check(fa._smName == nil, "正常的門不覆寫 spriteModel")
    clean(from, "閘門動畫（SP）")

    freshWorld("client")
    from = #logLines + 1
    local p = newPlayer("viewer", 201, 103)
    W.locals = { p }
    local function mpLanes(x)
        local out = {}
        for i = 0, 2 do
            local d = IsoDoor.new(nil, nil, barrierSprite(i), true)
            d._locked, d._lockedByKey = false, false
            square(x + i, 100, 0):AddSpecialObject(d)
            out[i] = d
        end
        return out
    end
    local lanes = mpLanes(201)
    local cb = onLoad("MinidoracatKnoxPass_barrier_0")
    local spritesOk = cb ~= nil
    for _, i in ipairs({ 8, 3, 11, 80, 88, 83, 91, 1, 9, 4, 12, 81, 89, 84, 92 }) do
        spritesOk = spritesOk and onLoad("MinidoracatKnoxPass_barrier_" .. i) == cb
    end
    check(spritesOk and onLoad("MinidoracatKnoxPass_barrier_2") == nil and onLoad("MinidoracatKnoxPass_barrier_82") == nil,
        "區塊載入收錨點與車道 2（N／W／S／E × 關／開），車道 3 不收")
    lanes[0]._smName = "MinidoracatKnoxPass_barrier_20"   -- 舊版 SP 存檔：錨點帶著補播到一半的通道（IsoObject.java:1568-1570）
    cb(lanes[0])
    check(lanes[0]._smName == nil and lanes[1]._smName == nil, "載入錨點：清掉舊版留在錨點的覆寫；車道 2 正常速度不覆寫")
    lanes[0]:ToggleDoor(p)
    lanes[1]:setAnimating(true)   -- 伺服器從車道 2 同步：引擎在它身上 PlayAnimation（D:1471-1478、1612-1622）
    step()
    check(lanes[1]._smName == nil, "引擎已在播（車道 2 被同步）：不插手")
    lanes[1]:setAnimating(false)
    lanes[2]:ToggleDoor(p)       -- 有人點車道 3：車道 2 只在片段迴圈裡換 sprite、不播（D:1625-1648）
    step()
    check(lanes[1]:isAnimating() and lanes[1]._smName == "MinidoracatKnoxPass_barrier_48"
        and W.spriteModels[lanes[1]._smName]._time > 0.95 and lanes[0]._smName == nil and lanes[2]._smName == nil,
        "別片被同步、車道 2 沒播：補播（放下組紅燈通道 48，從開的姿勢往下放），其他片不動")
    square(202, 100, 0):transmitRemoveItemFromSquare(lanes[1])
    runMs(1000)
    check(lanes[1]._smName == nil and not lanes[1]:isAnimating(), "車道 2 被移走：1 秒內（每秒掃一次）停止追蹤並還原")
    local ch = W.spriteModels["MinidoracatKnoxPass_barrier_48"]
    local l2 = mpLanes(301)
    cb(l2[1])   -- 車道 2 先到、錨點也在：從車道 2 往回找到錨點
    l2[0]:ToggleDoor(p)
    step()
    runMs(4250)
    l2[0]:ToggleDoor(p)
    step()
    check(l2[1]._smName == "MinidoracatKnoxPass_barrier_48" and ch._time > 0.95, "移走時放掉的通道可以給下一座用（放下組 48）")
    runMs(5000)
    local idle = W.smSets
    runMs(2000)
    check(l2[1]._smName == nil and W.smSets == idle, "動畫走完：閒置時不再設定時間")

    -- 加速的門（錨點標記由伺服器 transmitModData 送到）：同步開門時引擎照車道 2 當下的覆寫播加速版 clip，之後換成開的那張
    local fl = mpLanes(261)
    fl[0]._modData[KP.MARKER_SPEED] = "fast"
    cb(fl[0])
    check(fl[1]._smName == "MinidoracatKnoxPassFast_barrier_1", "載入加速的門：車道 2 先換成加速版（關），之後的同步就播加速 clip")
    fl[0]:ToggleDoor(p)
    fl[1]:setAnimating(true)   -- 引擎照覆寫播（IsoDoor.PlayAnimation → getSpriteModel，IsoObject.java:6258-6265）
    step()
    check(fl[1]._smName == "MinidoracatKnoxPassFast_barrier_9" and fl[1]:isAnimating(),
        "原生 clip 播放中不插手補播，只把覆寫換成開的那張加速版（播完的靜態姿勢）")
    fl[1]:setAnimating(false)
    runMs(1000)
    check(fl[1]._smName == "MinidoracatKnoxPassFast_barrier_9", "播完：維持開的加速版")
    clean(from, "閘門動畫（MP client）")
end

-- 駕駛預警（client/DriveWarn.lua）：自己開車、前方 20 格內有關著且 willOpenFor 回 false+原因的大門，提示一次。
-- 用伺服器模式建門（cmd 讀 W.sent），再手動載入這個 client 檔；KP.passes 照推送內容自己設
local function scenarioDriveWarn()
    out("情境：駕駛預警")
    freshWorld()
    local from = #logLines + 1
    local a = gate(100)                         -- 登記了這顆感應盒：會開
    local n = gate(110)                         -- 有讀頭、沒登記：不會開（NotRegistered）
    local plainDoor = makeDoor("IsoDoor", 120, 100)
    local behind = gate(140)
    local ad = gate(160)
    local unknown = gate(180)
    local pairL, pairR = gate(200), gate(202)   -- 並排、都沒登記：一次開過去只該跳一則
    assert(loadfile(MEDIA .. "/client/MinidoracatKnoxPass/DriveWarn.lua"))()
    local said = {}
    KP.Client = { sayWhy = function(_, why, title, haloKey)
        said[#said + 1] = { why = why, title = title, halo = haloKey }
    end }
    local realGetText = getText
    getText = function(key, arg)
        if arg then return key .. "|" .. arg end
        if key:find("_Why_", 1, true) then return "why:" .. key end
        return key
    end
    local v = makeVehicle(100.5, 112.5, { tag = 0.5 })   -- 登記要在大門 15 格內
    check(register(a, v).ok == true, "（前提）登記 a")
    local p = driver(v)
    W.locals = { p }
    local mark = #W.sent
    step()
    local got = passesSince(p, mark)
    KP.passes = { tag = got[1].tag, keys = (keySet(got[1])) }
    -- 沿 x 北行（y 減少）每 250 ms 走 2.5 格（36 km/h）到 toY；回傳第一次提示時與門線 y=100 的距離
    local function drive(x, fromY, toY)
        moveCar(v, x, fromY)
        local n0, at = #said, nil
        step()
        local y = fromY
        while y > toY do
            y = math.max(toY, y - 2.5)
            moveCar(v, x, y)
            step()
            if not at and #said > n0 then at = y - 100 end
        end
        return at, #said - n0
    end

    -- 伺服器預判會在 20 格前就開門；這段讓它到門口才開，驗的是 willOpenFor 回 true 這條路
    SandboxVars.MinidoracatKnoxPass.ReadRange, SandboxVars.MinidoracatKnoxPass.LeadSeconds = 1, 0
    local _, cnt = drive(100.5, 130.5, 103.5)
    check(not a.door:IsOpen() and cnt == 0, "會開的門（登記、有電）關著也不提示")
    SandboxVars.MinidoracatKnoxPass.ReadRange, SandboxVars.MinidoracatKnoxPass.LeadSeconds = nil, nil
    local at
    at, cnt = drive(110.5, 130.5, 101.5)
    check(cnt == 1, "不會開的門：一次接近只提示一次（" .. cnt .. " 次）")
    check(at ~= nil and at > 17 and at <= 21, "約 20 格前提示（" .. tostring(at) .. "）")
    local s = said[#said]
    check(s and s.why == "NotRegistered" and s.halo == "IGUI_KnoxPass_AheadWarn" and s.title == "IGUI_KnoxPass_AheadTitle",
        "提示走 sayWhy（why=NotRegistered、AheadTitle、AheadWarn halo）：" .. tostring(s and s.why))
    runMs(3000)
    check(#said == 1, "停在門前不重複提示")
    moveCar(v, 110.5, 145.5)                    -- 開到 30 格外（往南，門在後方）
    step()
    step()
    _, cnt = drive(110.5, 130.5, 101.5)
    check(cnt == 1, "離開 30 格外再接近：重新提示一次")

    _, cnt = drive(140.5, 95.5, 70.5)
    check(cnt == 0, "門在後方（已開過門線往北走）不提示")

    local asked
    MDAD = { Drive = { isActive = function(pn) asked = pn; return true end } }
    _, cnt = drive(160.5, 130.5, 110.5)
    check(cnt == 0 and asked == 0, "AutoDrive 正在替這位玩家開（MDAD.Drive.isActive(playerNum)）不提示")
    MDAD = { Drive = { isActive = function() error("boom") end } }
    _, cnt = drive(160.5, 110.5, 101.5)
    check(cnt == 1, "MDAD.Drive.isActive 出錯：當自己開，照常提示")
    MDAD = nil

    _, cnt = drive(120.5, 130.5, 101.5)
    check(cnt == 0, "沒有讀頭的一般門（不帶原因）不提示")
    KP.passes = nil
    _, cnt = drive(180.5, 130.5, 101.5)
    check(cnt == 0 and unknown.key ~= nil, "還沒收到這顆感應盒的推送（不帶原因）不提示")
    KP.passes = { tag = got[1].tag, keys = (keySet(got[1])) }

    _, cnt = drive(201.5, 130.5, 101.5)
    check(cnt == 1 and pairL.key ~= pairR.key, "並排兩座不會開的門：同一次接近只提示一則（" .. cnt .. " 則）")
    -- 並排的門分在兩輪掃描進到前方範圍（車頭偏、換到另一扇前面）：同一個原因、離已提示的門 10 格內不再提示
    local sideL, sideR = gate(220), gate(226)
    local _, c1 = drive(220.5, 130.5, 112.5)
    local _, c2 = drive(226.5, 112.5, 101.5)
    check(c1 == 1 and c2 == 0 and sideL.key ~= sideR.key,
        "並排的門分兩輪掃到：同一個原因只提示一則（" .. tostring(c1) .. "＋" .. tostring(c2) .. " 則）")

    local nOpen = #said
    n.door:ToggleDoor(n.owner)
    moveCar(v, 110.5, 145.5)
    step()
    step()
    _, cnt = drive(110.5, 130.5, 101.5)
    check(n.door:IsOpen() and cnt == 0 and #said == nOpen, "門開著時不提示")
    getText = realGetText
    clean(from, "駕駛預警")
end

-- 門柱上的讀頭模型（server/ReaderPost.lua）：宿主格＝西北角是那根門柱的格子；變體 0 N 西端、1 N 東端、2 W 北端、3 W 南端
local function scenarioReaderPost()
    out("情境：門柱上的讀頭模型（位置與變體、移除、自我修復）")
    freshWorld()
    local from = #logLines + 1
    local function postsAt(x, y)
        local list = {}
        for _, o in ipairs(square(x, y, 0)._objects) do
            local v = KP.readerPostIndex(o)
            if v then list[#list + 1] = v end
        end
        return table.concat(list, ",")
    end
    local function postObj(x, y)
        for _, o in ipairs(square(x, y, 0)._objects) do if KP.readerPostIndex(o) then return o end end
        return nil
    end
    local function install(obj, name)
        local sq = obj._square
        local p = newPlayer(name, sq._x, sq._y + 2)
        local res = cmd(p, "install", { x = sq._x, y = sq._y, z = 0, index = obj:getObjectIndex(), itemId = p._inv:AddItem(READER):getID() })
        return res.key, p
    end
    local function post(key) local r = KP.Ledger.get(key); return r and r.post end

    -- 1. 各類門：放在錨點那片的外端門柱（宿主格、變體），伺服器送給客戶端
    local single = gate(100)
    local p0 = post(single.key)
    check(postsAt(100, 100) == "0" and p0 and p0.x == 100 and p0.y == 100 and p0.i == 0 and W.postTx == 1,
        "N 單門：鉸鏈（西端）門柱，宿主＝門格、變體 0，transmitCompleteItemToClients")
    gate(110, { cls = "IsoThumpable" })
    check(postsAt(110, 100) == "0", "玩家建造的門（IsoThumpable）：同單門")
    local dbl = gate(120, { double = true, click = 3 })
    check(postsAt(120, 100) == "0" and postsAt(123, 100) == "" and postsAt(124, 100) == "", "N 雙開門（點第 3 片）：錨點第 1 片西端")
    local gar = gate(130, { garage = true, click = 3 })
    check(postsAt(130, 100) == "0" and postsAt(132, 100) == "", "N 車庫門（點第 3 片）：第 1 片西端")
    local half = makeDouble("IsoDoor", 140, 100)
    removeObj(half.pieces[1])
    half.pieces[1] = nil
    local kHalf = install(half.pieces[4], "half")
    check(post(kHalf) and postsAt(144, 100) == "1" and postsAt(143, 100) == "",
        "N 雙開門只剩第 4 片：錨點第 4 片東端，宿主＝東邊那格、變體 1")
    local w1 = makePiece("IsoDoor", 150, 100, false)
    local kW1 = install(w1, "w1")
    check(postsAt(150, 100) == "2", "W 單門：鉸鏈（北端）門柱、變體 2")
    local wd = { pieces = {}, cls = "IsoDoor" }   -- W 雙開門第 1 片在最大 y（IsoDoor.java:147）
    for i = 1, 4 do
        local p = makePiece("IsoDoor", 160, 103 - (i - 1), false)
        p._group, p._index = wd, i
        wd.pieces[i] = p
    end
    local kWd = install(wd.pieces[2], "wd")
    check(postsAt(160, 104) == "3" and postsAt(160, 103) == "" and postsAt(160, 100) == "",
        "W 雙開門：錨點第 1 片（最大 y）南端，宿主＝南邊那格、變體 3")
    local wg = {}
    for i = 1, 3 do   -- W 車庫門第 1 片在最大 y（getGarageDoorPrev 往 y+1，IsoDoor.java:3075-3076）
        local p = makePiece("IsoDoor", 170, 102 - (i - 1), false)
        p._garage = i
        wg[i] = p
    end
    install(wg[3], "wg")
    check(postsAt(170, 103) == "3" and postsAt(170, 102) == "", "W 車庫門（點第 3 片）：第 1 片南端、變體 3")
    local builder = newPlayer("builder", 301, 103)
    buildBarrier(300, 100, "N", builder)
    step()
    local nb = 0
    for x = 299, 305 do for y = 99, 101 do if postsAt(x, y) ~= "" then nb = nb + 1 end end end
    local rb = KP.Ledger.get("301,100,0N")
    check(rb and rb.post == nil and nb == 0, "抬升閘門（機箱頂已有讀頭）不放")
    check(KP.Ledger.get(single.key).post ~= nil and #square(100, 100, 0)._objects == 2, "反面：一般門一扇只放一個")

    -- 2. 雙開門開關：第 2、3 片搬格重建，錨點與讀頭模型不動、帳本不受影響
    local dprop = postObj(120, 100)
    local recreated = W.recreated
    dbl.door:ToggleDoor(dbl.owner)
    step()
    dbl.door:ToggleDoor(dbl.owner)
    step()
    check(W.recreated == recreated + 4 and postObj(120, 100) == dprop and present(dprop) and KP.Ledger.get(dbl.key) ~= nil,
        "雙開門開關兩次：第 2、3 片重建 4 次，讀頭模型同一個物件、帳本還在")

    -- 3. 拆讀頭：帳本刪除，模型一起移除（MP 送移除）
    local removed = W.removedObjs
    local res = cmd(single.owner, "uninstall", { key = single.key })
    check(res.ok == true and postsAt(100, 100) == "" and W.removedObjs == removed + 1 and present(single.door),
        "拆讀頭：模型以 transmitRemoveItemFromSquare 移除，門還在")

    -- 4. 門被打壞（車庫門整條鏈 destroy）、被拆（玩家建造的門）：下一個 tick 帳本與模型一起刪
    local forgot, forget = {}, KP.Sensor.forget
    KP.Sensor.forget = function(key) forgot[#forgot + 1] = key; return forget(key) end
    for i = 3, 1, -1 do local p = gar.group.pieces[i]; p._square:transmitRemoveItemFromSquare(p) end
    check(KP.Ledger.get(gar.key) ~= nil, "移除事件當下不刪（handler 裡不能移物件，等下一個 tick 確認）")
    step()
    KP.Sensor.forget = forget
    check(KP.Ledger.get(gar.key) == nil and postsAt(130, 100) == "" and forgot[1] == gar.key and logHas("gate removed", from),
        "車庫門被打壞：下一個 tick 帳本、Sensor 狀態、門柱模型一起刪")
    local thumpGate = KP.Ledger.get("110,100,0N")
    local thumpObj = square(110, 100, 0)._objects[1]
    thumpObj._square:transmitRemoveItemFromSquare(thumpObj)   -- 原版拆解、搬走都是移走這個物件
    step()
    check(thumpGate and KP.Ledger.get("110,100,0N") == nil and postsAt(110, 100) == "", "玩家建造的門被移走：帳本與模型一起刪")
    check(KP.Ledger.get(kWd) ~= nil and postsAt(160, 104) == "3", "反面：其他門的記錄與模型不受影響")
    local w1b = makePiece("IsoDoor", 150, 100, false)   -- 同一 tick 換成新物件（同格同向、標記帶過去）
    w1b._modData = w1._modData
    removeObj(w1)
    step()
    check(KP.Ledger.get(kW1) ~= nil and postsAt(150, 100) == "2", "反面：移除後錨點位置上還有這扇門（G.findAt 找得到）就不刪")

    -- 5. 自我修復
    local w1prop = postObj(150, 100)
    removeObj(w1prop)   -- 例：舊版本被大錘敲掉
    step()
    check(KP.Ledger.get(kW1) ~= nil and postsAt(150, 100) == "", "模型被移走不影響帳本（不是門）")
    loadChunk(150, 100)
    check(postsAt(150, 100) == "", "LoadChunk 當下不改（等下一個 tick）")
    step()
    check(postsAt(150, 100) == "2", "宿主格載入：帳本有、格上沒有 → 補上")
    local orphan = IsoObject.new(nil, nil, "MinidoracatKnoxPass_reader_0")
    square(500, 500, 0):AddTileObject(orphan)
    onLoad("MinidoracatKnoxPass_reader_0")(orphan)
    step()
    check(not present(orphan) and logHas("not in ledger", from), "孤兒模型（帳本沒有）：區塊載入時移除")
    local extra, dup = IsoObject.new(nil, nil, "MinidoracatKnoxPass_reader_2"), IsoObject.new(nil, nil, "MinidoracatKnoxPass_reader_0")
    square(120, 100, 0):AddTileObject(extra)
    square(120, 100, 0):AddTileObject(dup)
    loadChunk(120, 100)
    step()
    check(postsAt(120, 100) == "0" and present(dprop), "宿主格上變體不對、重複的移除，帳本那一個留著")
    local lonely = postObj(144, 100)
    KP.Ledger.get(kHalf).post = nil   -- 更新前裝的讀頭：帳本沒有 post、格上沒有模型
    removeObj(lonely)
    removeObj(postObj(150, 100))      -- 帳本有 post、模型不見：重開後不等 LoadChunk，開機對齊就補
    restart()
    W.unloaded["140,100,0"], W.unloaded["143,100,0"], W.unloaded["144,100,0"] = true, true, true
    step()
    check(KP.Ledger.get(kHalf).post == nil and postsAt(144, 100) == "", "重開：錨點格還沒載入的舊記錄先不動")
    check(postsAt(120, 100) == "0" and postsAt(160, 104) == "3" and postsAt(150, 100) == "2" and KP.Ledger.get(kWd).post.i == 3,
        "重開：已載入的格在帳本載入後第一個 tick 對齊（缺的補上），post 隨存檔保留、模型不重複")
    W.unloaded["140,100,0"], W.unloaded["143,100,0"], W.unloaded["144,100,0"] = nil, nil, nil
    loadChunk(143, 100)
    step()
    check(KP.Ledger.get(kHalf).post and KP.Ledger.get(kHalf).post.i == 1 and postsAt(144, 100) == "1",
        "舊記錄：錨點格載入時補算門柱位置並放上模型")
    loadChunk(999, 999)
    step()
    check(postsAt(999, 999) == "", "反面：載入無關的格不放")

    -- 6. 大錘游標不列出讀頭模型（client UI）；其他物件照原版
    check(ISDestroyCursor.canDestroy({}, postObj(120, 100)) == false and ISDestroyCursor.canDestroy({}, dbl.door) == true,
        "大錘游標：讀頭模型不能選，門照原版")
    clean(from, "門柱讀頭模型")

    -- 7. SP：同樣放上，不送網路
    freshWorld("sp")
    from = #logLines + 1
    local me = newPlayer("me", 100, 102)
    W.locals = { me }
    KP.clientReceive = function() end
    makeDoor("IsoDoor", 100, 100)
    fire("OnClientCommand", "MinidoracatKnoxPass", "install", me, { x = 100, y = 100, z = 0, index = 0, itemId = me._inv:AddItem(READER):getID() })
    check(postsAt(100, 100) == "0" and W.postTx == 0, "SP：放上模型、沒有網路傳送")
    clean(from, "門柱讀頭模型（SP）")

    -- 8. MP client 也載入 server 資料夾：只掛大錘過濾，不掛伺服器事件
    freshWorld("client")
    check(KP.ReaderPost == nil and ISDestroyCursor.canDestroy({}, IsoObject.new(nil, nil, "MinidoracatKnoxPass_reader_3")) == false,
        "MP client：沒有伺服器邏輯，大錘過濾照樣生效")
end

-- 外殼顏色（KP.COLORS）與重新上色（Server.lua H.recolor／H.recolorReader、Ledger.lua L.renameTag、ReaderPost.lua 顏色×8＋變體）
local function scenarioColors()
    out("情境：外殼顏色與重新上色")
    freshWorld()
    local from = #logLines + 1
    local function postsAt(x, y)
        local list = {}
        for _, o in ipairs(square(x, y, 0)._objects) do
            local n = KP.readerPostIndex(o)
            if n then list[#list + 1] = n end
        end
        return table.concat(list, ",")
    end
    local function painter(p, paints, brush)   -- 身上放油漆（滿桶 10 格）與刷子
        for _, c in ipairs(paints) do p._inv:AddItem(PAINTS[c + 1]) end
        if brush ~= false then p._inv:AddItem("Base.Paintbrush") end
    end
    local function paintLeft(p, c)   -- 身上這色油漆剩幾格（所有罐子合計）
        local n = 0
        for _, it in ipairs(p._inv._items) do if it._type == PAINTS[c + 1] then n = n + it._uses end end
        return n
    end

    -- 1. 7 色都認得；其他物品不算
    local all = true
    for i, c in ipairs(KP.COLORS) do
        local t, r = newItem(TAG .. c.suffix), newItem(READER .. c.suffix)
        all = all and KP.isTag(t) and not KP.isReader(t) and KP.isReader(r) and not KP.isTag(r)
            and KP.colorOf(t) == i - 1 and KP.colorOf(r) == i - 1 and KP.colorType(TAG, i - 1) == t._type
            and c.paint == PAINTS[i] and (i == 1 or c.suffix == "_" .. COLOR_IDS[i - 1])
    end
    check(#KP.COLORS == 7 and all, "7 色感應盒與讀頭都認得、顏色索引與油漆照順序")
    check(KP.colorOf(newItem("Base.Hammer")) == nil and not KP.isTag(nil) and not KP.isReader(newItem("Base.Hammer"))
        and KP.isColor(6) and not KP.isColor(7) and not KP.isColor(-1) and not KP.isColor(1.5), "反面：其他物品、nil、越界索引都不算")

    -- 2. 黑色讀頭：帳本記黑色、門柱用黑色 tile、錨點標記顏色；黑色感應盒登記後開車與步行都開
    local g = gate(100, { reader = READER .. "_Black" })
    check(g.res.ok == true and rec(g).color == 1 and postsAt(100, 100) == "8", "黑色讀頭安裝：rec.color=1、門柱 tile 1×8＋0")
    check(g.door._modData.KnoxPassColor == 1 and g.door._view.modData.KnoxPassColor == 1, "錨點標記顏色並同步（選單列其他顏色用）")
    local v = car(g, 7, { tag = 0.5, tagType = TAG .. "_Black" })
    check(register(g, v).ok == true, "黑色感應盒可登記")
    driver(v)
    step()
    check(g.door:IsOpen(), "黑色感應盒開車到門前 → 開門")
    local res = cmd(g.owner, "lock", { key = g.key, on = true })
    check(res.ok == true and g.door._modData.KnoxPassColor == 1, "上鎖重寫標記時顏色保留")
    res = cmd(g.owner, "uninstall", { key = g.key })
    check(res.ok == true and countType(g.owner._inv, READER .. "_Black") == 1 and countType(g.owner._inv, READER) == 0
        and postsAt(100, 100) == "" and g.door._modData.KnoxPassColor == nil, "拆下退回黑色讀頭、門柱模型與標記一起拿掉")
    local old = gate(150)
    rec(old).color = nil   -- 更新前裝的讀頭：帳本沒有 color
    cmd(old.owner, "uninstall", { key = old.key })
    check(countType(old.owner._inv, READER) == 1, "舊記錄（沒有 color）拆下退回米白")

    -- 3. 物品欄的感應盒換色：電量、狀態、容器、登記跟著走，舊 ID 失效
    local gt = gate(200)
    local vt = car(gt, 7, { tag = 0.37 })
    register(gt, vt)
    local tag = vt._parts.KnoxPassTag._item
    local oldId = tag:getID()
    tag:setCondition(64)
    vt._parts.KnoxPassTag._item = nil   -- 用維修面板拆下來放進物品欄
    local owner = gt.owner
    owner._inv:AddItem(tag)
    painter(owner, { 5 })
    local ver, adds, removes = KP.Ledger.version(), W.addSent, W.removeSent
    res = cmd(owner, "recolor", { itemId = oldId, color = 5 })
    local fresh = owner._inv:getFirstTypeRecurse(TAG .. "_Orange")
    check(res.ok == true and fresh ~= nil and countType(owner._inv, TAG) == 0 and fresh._container == owner._inv,
        "感應盒換成安全橘：換 type、留在同一個容器")
    check(fresh and near(fresh:getCurrentUsesFloat(), 0.37) and fresh:getCondition() == 64, "電量與狀態保留")
    local r = rec(gt)
    check(fresh and r.tags[fresh:getID()] ~= nil and r.tags[oldId] == nil and r.tags[fresh:getID()].serial == KP.serial(fresh:getID())
        and KP.Ledger.gatesForTag(fresh:getID())[gt.key] == true and next(KP.Ledger.gatesForTag(oldId) or {}) == nil,
        "登記改記新 ID（序號跟著換）、索引重建、舊 ID 查不到")
    check(KP.Ledger.version() > ver and W.addSent == adds + 1 and W.removeSent == removes + 1, "帳本版本加一（重推 passes）、MP 同步增刪")
    check(paintLeft(owner, 5) == 9 and W.paintUses == 1, "用掉一格油漆")
    local walker = newPlayer("walker", 200, 102)
    local forged = walker._inv:AddItem(newItem(TAG, 1))
    forged._id = oldId   -- 舊 ID 的感應盒（不該再有效）
    check(cmd(walker, "open", { key = gt.key }).why == "NotAllowed", "舊 ID 不再能開門")
    walker._inv:DoRemoveItem(forged)
    walker._inv:AddItem(fresh)
    check(cmd(walker, "open", { key = gt.key }).ok == true, "新 ID（換色後的感應盒）可以開門")
    restart()
    check(rec(gt).tags[fresh:getID()] ~= nil and KP.Ledger.gatesForTag(fresh:getID()) ~= nil, "重開後登記仍是新 ID")

    -- 4. 物品欄的讀頭換色（沒有登記可改）
    local rd = owner._inv:AddItem(READER)
    painter(owner, { 1 }, false)   -- 刷子已有
    res = cmd(owner, "recolor", { itemId = rd:getID(), color = 1 })
    check(res.ok == true and countType(owner._inv, READER) == 0 and countType(owner._inv, READER .. "_Black") == 1 and paintLeft(owner, 1) == 9,
        "讀頭換成黑色、用掉一格")

    -- 5. 拒絕：缺油漆、缺刷子、不在身上、裝在車上、顏色不合法；被拒時物品與油漆都不動
    local bare = newPlayer("bare", 200, 102)
    local t2 = bare._inv:AddItem(newItem(TAG, 0.8))
    painter(bare, {}, true)
    check(cmd(bare, "recolor", { itemId = t2:getID(), color = 2 }).why == "NoPaint" and bare._inv:getFirstTypeRecurse(TAG) == t2, "缺油漆 → NoPaint")
    local empty = bare._inv:AddItem(PAINTS[3])
    empty._uses = 0
    check(cmd(bare, "recolor", { itemId = t2:getID(), color = 2 }).why == "NoPaint", "油漆用完（0 格）→ NoPaint")
    local nobrush = newPlayer("nobrush", 200, 102)
    local t3 = nobrush._inv:AddItem(newItem(TAG, 0.8))
    painter(nobrush, { 2 }, false)
    check(cmd(nobrush, "recolor", { itemId = t3:getID(), color = 2 }).why == "NoBrush" and paintLeft(nobrush, 2) == 10, "缺刷子 → NoBrush，油漆不扣")
    painter(bare, { 2 }, false)
    check(cmd(bare, "recolor", { itemId = t3:getID(), color = 2 }).why == "NotCarried", "別人身上的物品 → NotCarried")
    local vi = car(gt, 9, { tag = 0.5 })
    check(cmd(bare, "recolor", { itemId = vi._parts.KnoxPassTag._item:getID(), color = 2 }).why == "NotCarried"
        and vi._parts.KnoxPassTag._item._type == TAG, "裝在車上的感應盒 → NotCarried（要先拆下）")
    local hammer = bare._inv:AddItem("Base.Hammer")
    check(cmd(bare, "recolor", { itemId = hammer:getID(), color = 2 }).why == "NotCarried", "不是感應盒或讀頭 → NotCarried")
    check(cmd(bare, "recolor", { itemId = t2:getID(), color = 0 }).why == "BadColor"
        and cmd(bare, "recolor", { itemId = t2:getID(), color = 7 }).why == "BadColor"
        and cmd(bare, "recolor", { itemId = t2:getID(), color = "2" }).why == "BadColor", "同色、越界、非整數 → BadColor")
    check(W.paintUses == 2 and bare._inv:getFirstTypeRecurse(TAG) == t2 and paintLeft(bare, 2) == 10, "反面：被拒的都沒扣油漆、沒換物品")

    -- 6. 已裝在門上的讀頭改色：登記保留、模型換色；非擁有者、缺料、閘門被拒
    local gd = gate(300)
    local vd = car(gd, 7, { tag = 0.5 })
    register(gd, vd)
    local tagId = vd._parts.KnoxPassTag._item:getID()
    local stranger = newPlayer("stranger", 300, 102)
    painter(stranger, { 1 })
    check(cmd(stranger, "recolorReader", { key = gd.key, color = 1 }).why == "NotOwner" and paintLeft(stranger, 1) == 10, "非擁有者 → NotOwner")
    check(cmd(gd.owner, "recolorReader", { key = gd.key, color = 1 }).why == "NoBrush", "擁有者缺刷子 → NoBrush")
    gd.owner._inv:AddItem("Base.Paintbrush")
    check(cmd(gd.owner, "recolorReader", { key = gd.key, color = 1 }).why == "NoPaint", "擁有者缺油漆 → NoPaint")
    painter(gd.owner, { 1 }, false)
    check(cmd(gd.owner, "recolorReader", { key = gd.key, color = 0 }).why == "BadColor"
        and cmd(gd.owner, "recolorReader", { key = gd.key, color = 9 }).why == "BadColor", "同色、越界 → BadColor")
    local far = newPlayer("far", 300, 110)
    painter(far, { 1 })
    check(cmd(far, "recolorReader", { key = gd.key, color = 1 }).why == "TooFar", "離門太遠 → TooFar")
    local post0 = postsAt(300, 100)
    res = cmd(gd.owner, "recolorReader", { key = gd.key, color = 1 })
    check(res.ok == true and rec(gd).color == 1 and post0 == "0" and postsAt(300, 100) == "8", "改成黑色：rec.color=1、門柱 tile 0 → 8（只有一個）")
    check(rec(gd).tags[tagId] ~= nil and gd.door._modData.KnoxPassColor == 1 and paintLeft(gd.owner, 1) == 9, "登記保留、標記改色、用掉一格")
    driver(vd)
    step()
    check(gd.door:IsOpen(), "改色後登記的車照樣開門")
    local builder = newPlayer("builder", 401, 102)
    buildBarrier(400, 100, "N", builder)
    step()
    painter(builder, { 1 })
    check(cmd(builder, "recolorReader", { key = "401,100,0N", color = 1 }).why == "BarrierColor"
        and paintLeft(builder, 1) == 10, "抬升閘門內建讀頭 → BarrierColor")

    -- 7. 對齊（heal）把顏色不對的模型換掉；孤兒的彩色 tile 也認得
    rec(gd).color = 3   -- 例：存檔不同步，帳本是軍綠、格上是黑色
    loadChunk(300, 100)
    step()
    check(postsAt(300, 100) == "24" and logHas("not in ledger", from), "宿主格載入：黑色換成帳本的軍綠（3×8＋0）")
    local orphan = IsoObject.new(nil, nil, "MinidoracatKnoxPass_reader_49")   -- 紅色（6）變體 1
    square(600, 600, 0):AddTileObject(orphan)
    local cb = onLoad("MinidoracatKnoxPass_reader_49")
    if cb then cb(orphan) end
    step()
    check(cb ~= nil and not present(orphan), "孤兒的彩色讀頭模型：區塊載入時移除")
    restart()
    step()
    check(rec(gd).color == 3 and postsAt(300, 100) == "24", "重開：顏色隨帳本保留、模型不重複")
    clean(from, "外殼顏色與重新上色")

    -- 8. SP：同樣換色，不送網路
    freshWorld("sp")
    from = #logLines + 1
    local me = newPlayer("me", 100, 102)
    W.locals = { me }
    local got
    KP.clientReceive = function(command, args) if command == "result" then got = args end end
    local st = me._inv:AddItem(newItem(TAG, 0.6))
    painter(me, { 6 })
    fire("OnClientCommand", "MinidoracatKnoxPass", "recolor", me, { itemId = st:getID(), color = 6 })
    local red = me._inv:getFirstTypeRecurse(TAG .. "_Red")
    check(got and got.ok == true and red and near(red:getCurrentUsesFloat(), 0.6) and W.addSent == 0 and paintLeft(me, 6) == 9,
        "SP：換成紅色、電量保留、沒有網路傳送")
    clean(from, "外殼顏色與重新上色（SP）")
end

-- 搜刮（server/Items/MinidoracatKnoxPass_Distributions.lua）：表裡只放米白一筆、權重不拆；生成後米白隨機換成 7 色之一，
-- 電量與狀態照抄；搜刮關掉時任何顏色都移除；MP client 與壞掉的 event 參數不動
local function scenarioLoot()
    out("情境：搜刮表與生成後隨機換色")
    freshWorld()
    local from = #logLines + 1
    local LISTS = { "GasStorageMechanics", "GasStorageCombo", "CarSupplyTools", "MechanicShelfElectric", "ElectronicStoreMisc",
        "ElectricianTools", "CrateElectronics", "ToolStoreMisc" }
    ProceduralDistributions = { list = {} }
    for _, n in ipairs(LISTS) do ProceduralDistributions.list[n] = { items = { "Base.Wrench", 4 } } end
    fire("OnPostDistributionMerge")
    fire("OnPostDistributionMerge")   -- 回主選單換存檔再合併一次：不疊加
    local seen, colored, wrench = {}, 0, 0
    for _, n in ipairs(LISTS) do
        local items = ProceduralDistributions.list[n].items
        for i = 1, #items, 2 do
            local t = items[i]
            if t == TAG or t == READER then seen[n .. "|" .. t] = (seen[n .. "|" .. t] or 0) + 1
            elseif t == "Base.Wrench" then wrench = wrench + 1
            elseif string.find(t, "MinidoracatKnoxPass", 1, true) then colored = colored + 1 end
        end
    end
    local mse = ProceduralDistributions.list.MechanicShelfElectric.items
    check(colored == 0 and wrench == #LISTS and seen["GasStorageMechanics|" .. TAG] == 1 and seen["ElectricianTools|" .. READER] == 1
        and seen["MechanicShelfElectric|" .. TAG] == 1 and seen["MechanicShelfElectric|" .. READER] == 1
        and mse[4] == 2 and mse[6] == 0.5, "搜刮表只放米白各一筆、權重照原值（不拆成 7 色）、重複合併不疊加")

    -- 1. 生成後隨機換色：數量不變、7 色都出現、米白約 1/7；電量與狀態照抄；已經是彩色的與其他物品不動
    SandboxVars.MinidoracatKnoxPass.SpawnLoot = true
    local crate = newContainer()
    local hammer = crate:AddItem("Base.Hammer")
    local preBlack = crate:AddItem(newItem(TAG .. "_Black", 0.9))
    for _ = 1, 350 do
        crate:AddItem(newItem(TAG, 0.37)):setCondition(64)
        crate:AddItem(READER)
    end
    fire("OnFillContainer", "garagestorage", "crate", crate)
    local tags, readers, kept, n = {}, {}, true, 0
    for _, it in ipairs(crate._items) do
        local c = KP.colorOf(it)
        if KP.isTag(it) then
            tags[c] = (tags[c] or 0) + 1
            n = n + 1
            if it ~= preBlack then kept = kept and near(it:getCurrentUsesFloat(), 0.37) and it:getCondition() == 64 end
        elseif KP.isReader(it) then
            readers[c] = (readers[c] or 0) + 1
            n = n + 1
        end
    end
    local every = true
    for c = 0, 6 do every = every and (tags[c] or 0) > 0 and (readers[c] or 0) > 0 end
    check(n == 701 and every and hammer._container == crate and preBlack._container == crate and preBlack._type == TAG .. "_Black",
        "生成的感應盒與讀頭數量不變、7 色都出現；鐵鎚與原本就是黑色的不動")
    check((tags[0] or 0) >= 20 and (tags[0] or 0) <= 90 and (readers[0] or 0) >= 20 and (readers[0] or 0) <= 90,
        "米白也是 7 選 1（350 個裡約 50 個）")
    check(kept, "換色後電量與狀態照抄")

    -- 2. 巢狀背包一起處理
    local shelf = newContainer()
    local bag = new("InventoryContainer", Item, { _id = 9, _type = "Base.Bag_Schoolbag", _inv = newContainer() })
    bag.getInventory = function(self) return self._inv end
    shelf:AddItem(bag)
    for _ = 1, 70 do bag._inv:AddItem(READER) end
    fire("OnFillContainer", "garagestorage", "shelf", shelf)
    local bagColors, bagCount = {}, 0
    for _, it in ipairs(bag._inv._items) do
        if KP.isReader(it) then bagColors[KP.colorOf(it)] = true; bagCount = bagCount + 1 end
    end
    local distinct = 0
    for _ in pairs(bagColors) do distinct = distinct + 1 end
    check(bagCount == 70 and distinct >= 4, "巢狀背包裡的讀頭也隨機換色")

    -- 3. 搜刮關掉：任何顏色都移除（含巢狀背包），其他物品留著
    SandboxVars.MinidoracatKnoxPass.SpawnLoot = false
    local off = newContainer()
    local wrenchItem = off:AddItem("Base.Wrench")
    off:AddItem(newItem(TAG, 1))
    off:AddItem(READER .. "_Navy")
    local bag2 = new("InventoryContainer", Item, { _id = 10, _type = "Base.Bag_Schoolbag", _inv = newContainer() })
    bag2.getInventory = function(self) return self._inv end
    off:AddItem(bag2)
    bag2._inv:AddItem(newItem(TAG .. "_Orange", 1))
    fire("OnFillContainer", "garagestorage", "crate", off)
    check(#off._items == 2 and wrenchItem._container == off and bag2._container == off and #bag2._inv._items == 0,
        "搜刮關掉：任何顏色的感應盒與讀頭都移除（含背包裡的），其他物品留著")

    -- 4. 反面：MP client 不處理（伺服器才生成）；背包分支傳來的不是 ItemContainer 時直接略過
    SandboxVars.MinidoracatKnoxPass.SpawnLoot = true
    local raw = newContainer()
    local cream = raw:AddItem(READER)
    local ok = pcall(fire, "OnFillContainer", "garagestorage", "bag", {})
    MODE = "client"
    fire("OnFillContainer", "garagestorage", "crate", raw)
    MODE = "server"
    check(ok and cream._container == raw and cream._type == READER, "MP client 不換色、壞掉的 event 參數不出錯")
    clean(from, "搜刮與隨機換色")
end

-- 轉 180° 的抬升閘門（Barrier.lua）：S／E 向的門線在這一列南邊／這一行東邊，門只能在 N／W 邊，車道門片建在下一列／下一行；
-- 機箱在車道 3 那端。建造放的是替代 tile（真車道＋160），OnCreate 換成真車道
local function scenarioBarrierMirror()
    out("情境：轉 180° 的抬升閘門（S／E 向）")
    freshWorld()
    local from = #logLines + 1
    local builder = newPlayer("builder", 1001, 103)
    local s = buildBarrier(1000, 100, "S", builder)
    check(instanceof(s[80], "IsoDoor") and instanceof(s[82], "IsoDoor") and s[80]._square == square(1000, 101, 0)
        and s[82]._square == square(1002, 101, 0) and s[80]._north == true
        and #square(1000, 100, 0)._objects == 0 and #square(1002, 100, 0)._objects == 0,
        "S 向：車道門片建在下一列（北向門），原列的替代 tile 移走")
    check(KP.barrierIndex(s[80]) == 80 and KP.barrierIndex(s[82]) == 82 and s[80]._health == 1000 and s[82]._health == 1000
        and not s[80]:isLocked() and not s[82]:isLockedByKey() and instanceof(s[86], "IsoThumpable")
        and s[86]._square == square(1003, 100, 0), "S 向：真車道 80-82、耐久 1000、不上鎖；機箱 86 留在原列東端")
    check(KP.Barrier.onCreate({ thumpable = s[86] }) == nil
        and KP.Barrier.onCreate({ thumpable = { getSprite = function() return barrierSprite(166) end } }) == nil,
        "機箱與不是車道的替代編號不換門")
    step()
    local r = KP.Ledger.get("1000,101,0N")
    check(r ~= nil and r.builtin == true and r.kind == "Barrier" and r.owner == "builder" and near(r.cx, 1001.5) and near(r.cy, 101.5),
        "S 向：下一個 tick 登記內建讀頭，錨點是西端的車道 1")
    square(1000, 101, 0)._grid = true
    local v = makeVehicle(1001.5, 105.5, { tag = 0.5 })
    check(register({ key = r.key, owner = builder }, v).ok == true, "擁有者登記車輛")
    driver(v)
    step()
    check(s[80]:IsOpen() and s[82]:IsOpen() and KP.barrierIndex(s[80]) == 88 and KP.barrierIndex(s[82]) == 90,
        "S 向：登記的車接近，三片一起開（開啟 sprite 88-90）")
    check(dismantle(builder, s[86]).ok == true and not present(s[86]) and not present(s[80]) and not present(s[81])
        and not present(s[82]) and KP.Ledger.get(r.key) == nil and W.dropped[KIT] == 1, "S 向：右鍵拆除整座移除、退一個組件、刪帳本")
    step()

    local e = buildBarrier(1100, 100, "E", builder)
    step()
    local re = KP.Ledger.get("1101,103,0W")
    local ead, ean = KP.Gates.resolve(e[85])
    check(e[83]._square == square(1101, 103, 0) and e[85]._square == square(1101, 101, 0) and e[83]._north == false
        and e[87]._square == square(1100, 100, 0) and #square(1100, 103, 0)._objects == 0
        and re ~= nil and ean == e[83] and #KP.Gates.pieces(ead, ean) == 3,
        "E 向：車道門片建在東邊一行（西向門）、錨點是南端的車道 1（鏈的最大 y），機箱 87 留在北端")
    local function leftovers(x0, y0)
        local n = 0
        for x = x0 - 1, x0 + 4 do
            for y = y0 - 1, y0 + 4 do
                for _, o in ipairs(square(x, y, 0)._objects) do
                    if (KP.barrierIndex(o) or 0) >= KP.BARRIER_PLACEHOLDER then n = n + 1 end
                end
            end
        end
        return n
    end
    local sw = buildBarrier(1400, 100, "W", builder)
    local sn = buildBarrier(1500, 100, "N", builder)
    check(leftovers(1100, 100) == 0 and leftovers(1400, 100) == 0 and leftovers(1500, 100) == 0
        and present(sw[7]) and present(sn[6]) and present(e[87]),
        "四個方向都不留替代 tile、機箱都在（替代 tile 只移自己：整組 safelyRemove 會在最後一格連機箱一起移掉）")
    for i = 83, 85 do e[i]._square:transmitRemoveItemFromSquare(e[i]) end
    step()
    check(not present(e[87]) and KP.Ledger.get("1101,103,0W") == nil and W.dropped[KIT] == 1,
        "E 向：車道被打壞，下一個 tick 機箱一起移除（從車道找到機箱）、不退組件")

    local s2 = buildBarrier(1200, 100, "S", builder)
    local e2 = buildBarrier(1300, 100, "E", builder)
    step()
    ISDestroyStuffAction.complete({ item = s2[81] })
    fire("OnDestroyIsoThumpable", e2[87], nil)
    check(not present(s2[86]) and not present(s2[80]) and KP.Ledger.get("1200,101,0N") == nil
        and not present(e2[83]) and not present(e2[85]) and KP.Ledger.get("1301,103,0W") == nil,
        "S 向大錘敲車道 2 連機箱一起移除；E 向機箱被打壞連車道一起移除")
    clean(from, "轉 180° 的抬升閘門")
end

-- 車庫捲門（Barrier.lua KP.RollDoor）：替代 tile 編號＝款式×16＋格位，OnCreate 換成原版捲門片（IsoDoor），不內建讀頭
local function scenarioRollDoor()
    out("情境：車庫捲門（替代 tile 換成原版車庫門片）")
    freshWorld()
    local from = #logLines + 1
    local R = KP.RollDoor
    local function name(i)
        local n, north = R.sprite(i)
        return tostring(n) .. (north == true and "N" or north == false and "W" or "")
    end
    check(name(0) == "industry_trucks_01_35N" and name(2) == "industry_trucks_01_37N" and name(3) == "industry_trucks_01_32W"
        and name(5) == "industry_trucks_01_34W", "3 格寬：北向 0-2＝第 1-3 片、西向 3-5＝第 1-3 片")
    check(name(8) == "industry_trucks_01_35N" and name(9) == "industry_trucks_01_36N" and name(10) == "industry_trucks_01_36N"
        and name(11) == "industry_trucks_01_37N" and name(12) == "industry_trucks_01_32W" and name(15) == "industry_trucks_01_34W",
        "4 格寬：門片 1、2、2、3（中間片重複）")
    local six = {}
    for i = 16, 27 do six[#six + 1] = name(i) end
    check(table.concat(six, ",") == "industry_trucks_01_35N,industry_trucks_01_36N,industry_trucks_01_36N,industry_trucks_01_36N,"
        .. "industry_trucks_01_36N,industry_trucks_01_37N,industry_trucks_01_32W,industry_trucks_01_33W,industry_trucks_01_33W,"
        .. "industry_trucks_01_33W,industry_trucks_01_33W,industry_trucks_01_34W", "6 格寬：門片 1、2×4、3")
    check(name(32) == "industry_trucks_01_35N" and name(36) == "industry_trucks_01_36N" and name(40) == "industry_trucks_01_37N"
        and name(41) == "industry_trucks_01_32W" and name(49) == "industry_trucks_01_34W", "9 格寬：門片 1、2×7、3")
    check(name(64) == "walls_garage_01_19N" and name(67) == "walls_garage_01_16W" and name(128) == "walls_garage_01_51N"
        and name(131) == "walls_garage_01_48W", "綠色、白色兩款各自的第 1 片（款式×64）")
    check(R.sprite(6) == nil and R.sprite(7) == nil and R.sprite(28) == nil and R.sprite(50) == nil and R.sprite(63) == nil
        and R.sprite(192) == nil, "空格與不存在的款式回 nil")

    -- 照 ISBuildIsoEntity 逐格放替代 tile 再呼叫 OnCreate；rows＝{ dx, dy, 替代 tile 編號 }
    local function build(x, y, rows, builder)
        local made, ent = {}, { size = #rows }
        for _, t in ipairs(rows) do
            local th = new("IsoThumpable", Thump, {
                _open = false, _locked = false, _lockedByKey = false, _keyId = -1, _modData = {}, _north = false,
                _obstructed = false, _view = { modData = {} }, _isDoor = true, _entityMulti = true, _entity = ent,
                _spriteObj = namedSprite(KP.ROLLDOOR_TILESET .. "_" .. t[3]), _buildMaterials = { ["Base.SheetMetal"] = 4 },
            })
            ent[#ent + 1] = th
            syncView(th)
            square(x + t[1], y + t[2], 0):AddSpecialObject(th)
            local res = R.onCreate({ thumpable = th, character = builder, facing = "N" })
            made[#made + 1] = res and res.replaceObject and res.object or th
        end
        return made
    end
    local owner = newPlayer("owner", 301, 102)
    local n = build(200, 100, { { 0, 0, 64 }, { 1, 0, 65 }, { 2, 0, 66 } }, owner)   -- 綠色 3 格寬、北向
    check(instanceof(n[1], "IsoDoor") and n[1]._north == true and n[1]:getSprite():getName() == "walls_garage_01_19"
        and n[3]:getSprite():getName() == "walls_garage_01_21" and n[1]._square == square(200, 100, 0)
        and #square(200, 100, 0)._objects == 1, "北向：每格換成原版門片（同一格，替代 tile 移走）")
    check(not n[1]:isLocked() and not n[1]:isLockedByKey() and n[1]._health == 1000 and n[3]._health == 1000,
        "不上鎖、耐久 1000")
    local ad, an = KP.Gates.resolve(n[3])
    check(an == n[1] and #KP.Gates.pieces(ad, an) == 3 and KP.Gates.kind(ad, an) == "Garage",
        "整組三片、錨點是第 1 片（最小 x）、類型 Garage")
    local w = build(300, 100, { { 0, 0, 143 }, { 0, 1, 142 }, { 0, 2, 141 }, { 0, 3, 140 } }, owner)   -- 白色 4 格寬、西向
    local wad, wan = KP.Gates.resolve(w[1])
    check(w[4]._north == false and w[1]:getSprite():getName() == "walls_garage_01_50"
        and w[2]:getSprite():getName() == "walls_garage_01_49" and w[3]:getSprite():getName() == "walls_garage_01_49"
        and w[4]:getSprite():getName() == "walls_garage_01_48" and wan == w[4] and #KP.Gates.pieces(wad, wan) == 4,
        "西向 4 格寬：北到南門片 3、2、2、1，整組四片、錨點在最南（鏈的最大 y）")
    local odd = build(400, 100, { { 0, 0, 6 } }, owner)
    check(instanceof(odd[1], "IsoThumpable") and KP.Barrier.onCreate({ thumpable = n[1] }) == nil,
        "不是門片的編號不換；閘門的 OnCreate 不碰捲門")
    local rows9 = {}
    for k = 1, 9 do rows9[k] = { k - 1, 0, 31 + k } end
    local nine = build(500, 100, rows9, owner)   -- 工業白 9 格寬、北向
    local nad, nan = KP.Gates.resolve(nine[9])
    check(nan == nine[1] and #KP.Gates.pieces(nad, nan) == 9 and nine[1]._health == 2000 and nine[9]._health == 2000,
        "9 格寬（三台車）：整條鏈九片、錨點第 1 片、耐久 2000")
    local rows6 = {}
    for k = 1, 6 do rows6[k] = { k - 1, 0, 79 + k } end
    local sixDoor = build(600, 100, rows6, owner)   -- 綠色 6 格寬、北向
    check(#KP.Gates.pieces(KP.Gates.resolve(sixDoor[6])) == 6 and sixDoor[1]._health == 1500, "6 格寬（兩台車）：六片、耐久 1500")

    for y = 100, 103 do square(300, y, 0)._grid = true end
    local reader = owner._inv:AddItem(READER)
    local res = cmd(owner, "install", { x = 300, y = 101, z = 0, index = w[2]:getObjectIndex(), itemId = reader:getID() })
    check(res.ok == true and res.key == "300,103,0W" and KP.Ledger.get(res.key).kind == "Garage"
        and KP.Ledger.get(res.key).builtin == nil, "捲門照一般車庫門裝讀頭（不內建）")
    local v = makeVehicle(305.5, 101.5, { tag = 0.5 })
    register({ key = res.key, owner = owner }, v)
    -- 室內判定（Gates.lua setGarageOpen、G.syncRegions；Sensor 每 5 秒巡一次）：建好時引擎算過這四格＝地板 16＋西牆 2
    local function regions()
        local t = {}
        for y = 100, 103 do t[#t + 1] = IsoRegions.getSquareFlags(300, y, 0) end
        return table.concat(t, ",")
    end
    for y = 100, 103 do W.regions["300," .. y .. ",0"] = 18 end
    step()   -- 這一輪有巡檢
    check(W.regionJobs == 0, "巡檢：引擎記著的位元和門的狀態一致時不重算（不存檔、不廣播區域資料）")
    W.prevFlags = 16   -- 上一個呼叫者（別格放家具、位元沒變）留下的值，剛好等於門開著的位元
    driver(v)
    local synced0 = #(W.syncLog or {})
    step()
    local _, wAnchor = KP.Gates.resolve(w[2])
    check((W.syncLog or {})[synced0 + 1] == wAnchor and #(W.syncLog or {}) == synced0 + 1,
        "捲門（沒有模型）開門照原版同步錨點一片，不換成中間片（Gates.lua syncPiece）")
    check(w[1]:IsOpen() and w[4]:IsOpen() and w[4]:getSprite():getName() == "walls_garage_01_56",
        "登記的車接近：四片一起開（原版開啟 sprite＋8）")
    check(regions() == "16,16,16,16" and W.regionJobs == 4,
        "Knox Pass 開門：每片翻之前先記位元，四格馬上變成缺口（不受別人留下的 previousFlags 影響）")
    moveCar(v, v._x + 60, v._y)
    step()   -- 開門的回送先到（客戶端收到建造時的鎖別變了）
    local hand = newPlayer("hand", 300, 101)
    w[4]:ToggleDoor(hand)
    check(not w[1]:IsOpen() and regions() == "16,16,16,16", "（引擎）原版右鍵關門不通知室內判定：門關了，判定還是缺口")
    runMs(5000)
    check(regions() == "18,18,18,18" and W.regionJobs == 8, "5 秒內的巡檢補上：四格回到牆")
    runMs(10000)
    check(W.regionJobs == 8, "位元對得上之後，巡檢不再重算")
    w[4]:ToggleDoor(hand)
    runMs(5000)
    check(w[1]:IsOpen() and regions() == "16,16,16,16", "原版右鍵開門：巡檢補成缺口")
    -- 客戶端送來的 SyncIsoObject（會開門的殭屍在客戶端開關，伺服器照單全收）也不通知
    W.echo = { { w[4], false, false, due = nowMs } }
    runMs(5000)
    check(not w[1]:IsOpen() and regions() == "18,18,18,18", "客戶端送來的關門（會開門的殭屍）：巡檢補成牆")
    -- 管理視窗的耐久（Sensor.lua S.durability、Barrier.lua B.fullHealth）：捲門片是原版車庫門片，maxHealth 500
    local function dur() local _, st = cmd(owner, "query", { key = res.key }); return st.hp, st.hpFull end
    local hp, full = dur()
    check(hp == 1000 and full == 1000, "管理視窗的耐久：捲門照建造時記下的滿格 1000（原版門片的 maxHealth 是 500）")
    w[2]:setHealth(400)
    for _, p in ipairs(w) do p._modData[KP.FULL_HP_KEY] = nil end   -- 這版之前蓋的：建造時沒記滿格
    hp, full = dur()
    check(hp == 400 and full == 1000, "剩下耐久最少的那一片 400；之前蓋的 4 格捲門照寬度找回滿格 1000")
    local B = KP.Barrier
    check(B.fullHealth(n[1], 3, 400) == 1000, "3 格捲門：建造時記下滿格，打到 400 也照 1000")
    n[1]._modData[KP.FULL_HP_KEY] = nil
    check(B.fullHealth(n[1], 3, 1000) == 1000 and B.fullHealth(n[1], 3, 500) == nil,
        "之前蓋的 3 格捲門比 maxHealth 高才認得出；不超過 maxHealth 的跟原版車庫門（同一套 sprite、3 片）一樣照 maxHealth")
    -- 算室內（rec.indoor；Gates.lua G.syncRegions／setGarageOpen、Server.lua H.settings／H.uninstall）：車庫門鏈開著也記成牆
    local _, s0 = cmd(owner, "query", { key = res.key })
    check(s0.indoor == false and s0.indoorSupport == "yes" and s0.indoorCut == false,
        "算室內：預設沒勾；捲門是車庫門鏈能勾；不是模型門或閘門，說明不多那一句")
    check(cmd(owner, "settings", { key = res.key, indoor = "yes" }).why == "BadArgs", "indoor 只收布林")
    local jobs = W.regionJobs
    local r1, s1 = cmd(owner, "settings", { key = res.key, indoor = true })
    check(r1.ok == true and KP.Ledger.get(res.key).indoor == true and s1.indoor == true and regions() == "18,18,18,18"
        and W.regionJobs == jobs, "勾了：帳本記 indoor；門關著本來就是牆，不重算")
    moveCar(v, 305.5, 101.5)
    step()
    check(w[1]:IsOpen() and w[4]:IsOpen() and regions() == "18,18,18,18" and W.regionJobs == jobs,
        "勾了的門 Knox Pass 開門：四片開了，紀錄留著牆（不重算、不廣播）")
    runMs(5000)
    check(regions() == "18,18,18,18" and W.regionJobs == jobs, "巡檢把勾了的門開著也當牆：對得上，不重算")
    IsoRegions.setPreviousFlags(nil)
    IsoRegions.squareChanged(square(300, 101, 0))   -- 有人在門那格蓋或拆東西：引擎照門現在的樣子重算
    check(regions() == "18,16,18,18", "（引擎）門那格被別的動作重算：照開著記成缺口")
    runMs(5000)
    check(regions() == "18,18,18,18" and W.regionJobs == jobs + 2 and not square(300, 101, 0):has(IsoFlagType.cutW),
        "5 秒內的巡檢補回牆；補的旗標只在核對當下，格子上沒有留下 cutW")
    local r2, s2 = cmd(owner, "settings", { key = res.key, indoor = false })
    check(r2.ok == true and KP.Ledger.get(res.key).indoor == nil and s2.indoor == false and regions() == "16,16,16,16",
        "取消：帳本不存；門開著，馬上照開著改回缺口")
    cmd(owner, "settings", { key = res.key, indoor = true })
    check(regions() == "18,18,18,18", "門開著時勾：馬上記成牆")
    jobs = W.regionJobs
    hand._x, hand._y = 320.5, 120.5   -- 站在門線上的人先走開（門口有人不關）
    moveCar(v, v._x + 60, v._y)
    runMs(5000)
    check(not w[1]:IsOpen() and regions() == "18,18,18,18" and W.regionJobs == jobs,
        "車開走、Knox Pass 關門：紀錄還是牆，不重算")
    w[4]:ToggleDoor(hand)
    runMs(5000)
    check(w[1]:IsOpen() and regions() == "18,18,18,18", "原版右鍵開門：勾了的門巡檢照樣當牆")
    check(cmd(owner, "uninstall", { key = res.key }).ok == true and w[1]:IsOpen() and regions() == "16,16,16,16",
        "拆讀頭：不是 Knox Pass 開的門不關，照門現在的樣子改回缺口，不留下記成牆的紀錄")
    -- 其他門：每片都在門框裡的開著也算牆（停用、寫「本來就算」），柵欄門這類不支援；勾不了，取消一律可以
    local plain = gate(720)
    local _, ps = cmd(plain.owner, "query", { key = plain.key })
    local fr = IsoObject.new(nil, nil, "walls_exterior_wooden_01_9")
    fr._flags = { ["type.doorFrN"] = true }
    square(720, 100, 0):AddTileObject(fr)
    local _, fs = cmd(plain.owner, "query", { key = plain.key })
    check(ps.indoorSupport == "no" and fs.indoorSupport == "framed"
        and cmd(plain.owner, "settings", { key = plain.key, indoor = true }).why == "BadArgs"
        and cmd(plain.owner, "settings", { key = plain.key, indoor = false }).ok == true and rec(plain).indoor == nil,
        "一般門：沒門框不支援、有門框寫本來就算；勾不了（BadArgs），取消一律可以")
    clean(from, "車庫捲門")
end

-- 每扇門的設定（Server.lua H.settings、Core.lua KP.gateRange／gateDelay）：擁有者或管理員、站在門邊；
-- 值夾在沙盒上下限內，"default" 改回跟著沙盒預設；生效值每次用時再夾一次（服主之後縮小範圍也照新範圍）
local function scenarioSettings()
    out("情境：每扇門的感應距離與關門延遲")
    freshWorld()
    local from = #logLines + 1
    local a = gate(100)
    local res, st = cmd(a.owner, "settings", { key = a.key, range = 12, delay = 0 })
    check(res.ok == true and rec(a).range == 12 and rec(a).closeDelay == 0 and st and st.range == 12 and st.rangeSet == 12
        and st.delay == 0 and st.delaySet == 0, "擁有者設 12 格、0 秒：寫進帳本，state 帶生效值與設定值")
    check(st.rangeMin == 2 and st.rangeMax == 30 and st.rangeDefault == 8 and st.delayMin == 0 and st.delayMax == 30
        and st.delayDefault == 2 and near(st.cx, a.cx) and near(st.cy, a.cy), "state 帶沙盒上下限、預設值與範圍圈的圓心")
    res = cmd(a.owner, "settings", { key = a.key, range = 99 })
    check(res.ok == true and rec(a).range == 30 and rec(a).closeDelay == 0, "超過上限夾到 30；沒送的延遲不動")
    cmd(a.owner, "settings", { key = a.key, range = 1 })
    check(rec(a).range == 2, "低於下限夾到 2")
    local bad = 0
    for _, v in ipairs({ 3.5, "12", true, {} }) do
        local r = cmd(a.owner, "settings", { key = a.key, range = v })
        if r.ok ~= false or r.why ~= "BadArgs" or r.key ~= a.key then bad = bad + 1 end
    end
    check(bad == 0 and rec(a).range == 2 and cmd(a.owner, "settings", { key = a.key, delay = 0 / 0 }).why == "BadArgs",
        "小數、字串、布林、表、NaN → BadArgs（帶 key），帳本不動")
    res, st = cmd(a.owner, "settings", { key = a.key, range = "default", delay = "default" })
    check(res.ok == true and rec(a).range == nil and rec(a).closeDelay == nil and st.range == 8 and st.rangeSet == nil
        and st.delay == 2 and st.delaySet == nil, "\"default\"：改回跟著沙盒預設（帳本不存值）")
    local other = newPlayer("other", 100, 101)
    res = cmd(other, "settings", { key = a.key, range = 20 })
    check(res.ok == false and res.why == "NotOwner" and rec(a).range == nil, "非擁有者不能改")
    local admin = newPlayer("admin", 100, 101, { caps = { CanSetupSafehouses = true } })
    check(cmd(admin, "settings", { key = a.key, range = 20 }).ok == true and rec(a).range == 20, "管理員可以改")
    a.owner._y = 110.5
    res = cmd(a.owner, "settings", { key = a.key, range = 5 })
    check(res.ok == false and res.why == "TooFar" and res.key == a.key and rec(a).range == 20, "離門太遠：TooFar（帶 key），帳本不動")
    a.owner._y = 102.5
    local sb = SandboxVars.MinidoracatKnoxPass
    sb.ReadRangeMax = 10
    check(KP.gateRange(rec(a)) == 10 and rec(a).range == 20, "服主把上限縮到 10：生效值照新上限，帳本原值保留")
    sb.ReadRangeMin, sb.ReadRangeMax = 25, 15
    local lo, hi = KP.settingBounds("ReadRange")
    check(lo == 15 and hi == 25 and KP.gateRange(rec(a)) == 20, "上下限填反：自動對調")
    sb.ReadRangeMin, sb.ReadRangeMax = nil, nil

    -- 生效：範圍 3 的門停在 5 格不開；範圍 12 的門停在 10 格就開（沙盒預設 8）
    local b = gate(200)
    cmd(b.owner, "settings", { key = b.key, range = 3 })
    local vb = car(b, 5, { tag = 0.5 })
    register(b, vb)
    driver(vb)
    runMs(1000)
    check(not b.door:IsOpen(), "感應距離 3 格：停在 5 格不開")
    local c = gate(300)
    cmd(c.owner, "settings", { key = c.key, range = 12, delay = 6 })
    local vc = car(c, 10, { tag = 0.5 })
    register(c, vc)
    driver(vc)
    step()
    check(c.door:IsOpen(), "感應距離 12 格：停在 10 格就開")
    moveCar(vc, vc._x, vc._y + 40)
    runMs(5750)
    check(c.door:IsOpen(), "關門延遲 6 秒：離開範圍 5.75 秒還開著")
    runMs(500)
    check(not c.door:IsOpen(), "滿 6 秒關門")

    -- 步行開門：延遲再短也先開 5 秒（S.WALK_MS），人才走得到門口
    sb.CloseDelay = 0
    local d = gate(400)
    check(cmd(d.owner, "open", { key = d.key }).ok == true and d.door:IsOpen(), "步行開門（關門延遲 0）")
    runMs(4750)
    check(d.door:IsOpen(), "步行開的門至少開 5 秒")
    runMs(500)
    check(not d.door:IsOpen(), "滿 5 秒關上")
    sb.CloseDelay = nil

    -- 延遲 0：撐著門的車還在範圍內就一直開著（同一個 tick 剛撐住的門不判關門），一離開範圍下一輪就關
    local e = gate(500)
    cmd(e.owner, "settings", { key = e.key, delay = 0 })
    local ve = car(e, 5, { tag = 0.5 })
    register(e, ve)
    driver(ve)
    local shut = 0
    for _ = 1, 8 do
        step()
        if not e.door:IsOpen() then shut = shut + 1 end
    end
    check(shut == 0, "關門延遲 0：登記車停在範圍內，每一輪掃描門都開著（關過 " .. shut .. " 次）")
    moveCar(ve, ve._x, ve._y + 40)
    step()
    check(not e.door:IsOpen(), "關門延遲 0：車一離開範圍，下一輪就關")

    -- 開關速度（2026-10-08 先只開放單臂閘門）：存帳本，也標在錨點給 client 選動畫；門鎖、重新上色重寫標記時保留
    local nd = gate(600)
    res = cmd(nd.owner, "settings", { key = nd.key, speed = "fast" })
    check(res.ok == false and res.why == "NoSpeedSupport" and rec(nd).speed == nil and nd.door._modData[KP.MARKER_SPEED] == nil,
        "一般門不能加速：NoSpeedSupport，帳本與標記不動")
    res, st = cmd(nd.owner, "settings", { key = nd.key, range = 9 })
    check(st.speed == "default" and st.speedSupported == false, "state 帶速度與能不能調（一般門不能）")
    local bo = newPlayer("bowner", 701, 103)
    local bl = buildBarrier(700, 100, "N", bo)
    step()
    res, st = cmd(bo, "settings", { key = "701,100,0N", speed = "fast" })
    check(res.ok == true and KP.Ledger.get("701,100,0N").speed == "fast" and bl[0]._modData[KP.MARKER_SPEED] == "fast"
        and bl[0]._view.modData[KP.MARKER_SPEED] == "fast" and st.speed == "fast" and st.speedSupported == true,
        "閘門設加速：帳本、錨點標記（同步給 client）、state")
    check(cmd(bo, "settings", { key = "701,100,0N", speed = "turbo" }).why == "BadArgs"
        and KP.Ledger.get("701,100,0N").speed == "fast", "不認得的值：BadArgs，帳本不動")
    cmd(bo, "lock", { key = "701,100,0N", on = true })
    check(bl[0]._modData[KP.MARKER_SPEED] == "fast", "開門鎖重寫標記時保留速度")
    res, st = cmd(bo, "settings", { key = "701,100,0N", speed = "default" })
    check(res.ok == true and KP.Ledger.get("701,100,0N").speed == nil and bl[0]._modData[KP.MARKER_SPEED] == nil
        and st.speed == "default", "\"default\"：改回正常，帳本不存值、拿掉標記")
    clean(from, "每扇門設定")
end

-- 開門方式「閃一下大燈才開」（Server.lua H.settings 的 trigger、Sensor.lua S.noteHeadlights／scanKeys、Gates.lua willOpenFor）：
-- 原版切大燈送 module vehicle、command setHeadlightsOn（VehicleCommands.lua:73-79），伺服器看到的駕駛 1.5 秒內切兩次＝閃燈，
-- 閃燈後 5 秒內在感應距離內才開；開了以後撐門、關門照舊；AutoDrive 自駕照開
local function scenarioFlash()
    out("情境：閃一下大燈才開")
    freshWorld()
    local from = #logLines + 1
    local function lights(p) fire("OnClientCommand", "vehicle", "setHeadlightsOn", p, { on = true }) end
    local function flash(p) lights(p); step(); lights(p) end   -- 相隔 250 ms
    local function parked(g, d)   -- 登記一台車、停在門南 d 格、有人坐駕駛座
        local v = car(g, 3, { tag = 0.5 })
        register(g, v)
        local p = driver(v)
        moveCar(v, g.cx, g.cy + d)
        return v, p
    end

    -- 設定：存帳本、標在錨點給 client、state 帶回；權限同其他設定
    local a = gate(100)
    local res, st = cmd(a.owner, "settings", { key = a.key, trigger = "flash" })
    check(res.ok == true and rec(a).trigger == "flash" and a.door._modData[KP.MARKER_TRIGGER] == "flash"
        and a.door._view.modData[KP.MARKER_TRIGGER] == "flash" and st.trigger == "flash",
        "擁有者設閃一下大燈才開：帳本、錨點標記（同步給 client）、state")
    check(cmd(a.owner, "settings", { key = a.key, trigger = "horn" }).why == "BadArgs" and rec(a).trigger == "flash",
        "不認得的值：BadArgs，帳本不動")
    local other = newPlayer("other", 100, 101)
    res = cmd(other, "settings", { key = a.key, trigger = "default" })
    check(res.ok == false and res.why == "NotOwner" and rec(a).trigger == "flash", "非擁有者改不了開門方式")
    cmd(a.owner, "lock", { key = a.key, on = true })
    check(a.door._modData[KP.MARKER_TRIGGER] == "flash", "開門鎖重寫標記時保留開門方式")
    cmd(a.owner, "lock", { key = a.key, on = false })

    -- 沒閃不開、只切一次不算、相隔超過 1.5 秒不算、1.5 秒內兩次算
    local va, pa = parked(a, 5)
    runMs(2000)
    check(not a.door:IsOpen(), "登記車停在感應距離內、沒閃燈：不開")
    lights(pa)
    runMs(1000)
    check(not a.door:IsOpen(), "只切一次大燈：不開")
    runMs(1000)
    lights(pa)
    runMs(1750)
    lights(pa)
    step()
    check(not a.door:IsOpen(), "兩次切大燈相隔 1.75 秒：不算閃燈")
    runMs(2000)
    flash(pa)
    step()
    check(a.door:IsOpen(), "1.5 秒內切兩次：下一輪掃描就開")
    runMs(8000)
    check(a.door:IsOpen(), "開了以後車還停在範圍內：閃燈 5 秒＋關門延遲過了照樣撐門")
    moveCar(va, a.cx, a.cy + 40)
    runMs(3000)
    check(not a.door:IsOpen(), "車離開範圍：照關門延遲關上")

    -- 閃燈 5 秒後失效
    moveCar(va, a.cx, a.cy + 20)
    runMs(2000)
    flash(pa)
    runMs(5250)
    moveCar(va, a.cx, a.cy + 5)
    runMs(1000)
    check(not a.door:IsOpen(), "閃燈 5 秒後才開進感應距離：不開")
    flash(pa)
    step()
    check(a.door:IsOpen(), "在範圍內再閃一次：開")
    unseat(pa)
    moveCar(va, a.cx, a.cy + 40)
    runMs(3000)

    -- 乘客切大燈不算；別台車閃燈不替你開；不在車上的人送這個指令不出錯
    local b = gate(200)
    cmd(b.owner, "settings", { key = b.key, trigger = "flash" })
    local vb = parked(b, 5)
    local rider = newPlayer("rider", 0, 0)
    seat(rider, vb, 1)
    flash(rider)
    step()
    check(not b.door:IsOpen(), "乘客切大燈兩次：不算閃燈")
    local vo, po = parked(b, 20)
    flash(po)
    step()
    check(not b.door:IsOpen() and vo._id ~= vb._id, "別台登記車在範圍外閃燈：不替範圍內沒閃的車開")
    flash(newPlayer("walker", 200, 110))
    step()
    check(not b.door:IsOpen(), "不在車上的人送切大燈：忽略")
    local first = vb:getDriver()
    lights(first)
    unseat(first)
    local nextDriver = driver(vb, "newDriver")
    lights(nextDriver)
    step()
    check(not b.door:IsOpen(), "同一台車換駕駛，前後各切一次不算閃燈")
    lights(nextDriver)
    step()
    check(b.door:IsOpen(), "新駕駛自己切兩次才開門")

    -- AutoDrive 自駕（伺服器的自駕租約 MDAD.isAutoUsageActive）照開
    local c = gate(300)
    cmd(c.owner, "settings", { key = c.key, trigger = "flash" })
    local vc = parked(c, 5)
    MDAD = { isAutoUsageActive = function(v) return v == vc end }
    step()
    check(c.door:IsOpen(), "AutoDrive 自駕的車：不必閃燈照開")
    MDAD = nil

    -- 預設（靠近就開）的門行為不變；改回 "default" 拿掉帳本值與標記
    local d = gate(400)
    res, st = cmd(d.owner, "settings", { key = d.key, range = 8 })
    check(rec(d).trigger == nil and st.trigger == "default" and d.door._modData[KP.MARKER_TRIGGER] == nil,
        "沒設過的門：靠近就開（state default、沒有標記）")
    parked(d, 5)
    step()
    check(d.door:IsOpen(), "靠近就開的門：登記車停進範圍就開，不必閃燈")
    res, st = cmd(c.owner, "settings", { key = c.key, trigger = "default" })
    check(res.ok == true and rec(c).trigger == nil and c.door._modData[KP.MARKER_TRIGGER] == nil and st.trigger == "default",
        "\"default\"：改回靠近就開，帳本不存值、拿掉標記")

    -- 客戶端 willOpenFor：閃燈的門不是 AutoDrive 在開時回 NeedFlash；whyText 帶切大燈的鍵
    local e = gate(500)
    cmd(e.owner, "settings", { key = e.key, trigger = "flash" })
    local ve = car(e, 3, { tag = 0.5 })
    register(e, ve)
    local pe = driver(ve)
    pe._local = true
    local mark = #W.sent
    step()
    local got = passesSince(pe, mark)
    KP.passes = { tag = got[1].tag, keys = (keySet(got[1])) }
    local ok, why = KnoxPassAPI.willOpenFor(ve, e.door)
    check(ok == false and why == "NeedFlash", "willOpenFor：閃燈的門、自己開 → false, NeedFlash")
    local asked
    MDAD = { Drive = { isActive = function(pn) asked = pn; return true end } }
    check(KnoxPassAPI.willOpenFor(ve, e.door) == true and asked == 0, "willOpenFor：AutoDrive 在替本機駕駛開（Drive.isActive）→ true")
    MDAD = nil
    cmd(e.owner, "settings", { key = e.key, trigger = "default" })
    check(KnoxPassAPI.willOpenFor(ve, e.door) == true, "willOpenFor：改回靠近就開 → true")
    KP.passes = nil
    local realGetText = getText
    -- 假按鍵設定：車輛頭燈固定 F（33）；光源鍵依 light 換。isKey 同原版：主鍵或替代鍵相同就算（Core.java:2405-2408）
    local light = 33
    Keyboard = { getKeyName = function(k) return k == 33 and "F" or "?" end }
    KeybindId = { TOGGLE_VEHICLE_HEADLIGHTS = "ToggleVehicleHeadlights", LIGHT_SOURCE = "Equip/Turn On/Off Light Source" }
    local keys = function(id) return id == "ToggleVehicleHeadlights" and 33 or id == KeybindId.LIGHT_SOURCE and light or 0 end
    getCore = function()
        return { getKey = function(_, id) return keys(id) end, isKey = function(_, id, k) return keys(id) == k end }
    end
    getText = function(key, arg) return arg and (key .. "|" .. arg) or key end
    check(KnoxPassAPI.whyText("NeedFlash") == "IGUI_KnoxPass_Why_NeedFlash|F", "whyText：NeedFlash 帶按鍵設定裡切大燈的鍵")
    light = 38
    check(KnoxPassAPI.whyText("NeedFlash") == "IGUI_KnoxPass_Why_NeedFlash|IGUI_KnoxPass_HeadlightButton",
        "光源鍵和車輛頭燈鍵不同（鍵盤切不了大燈）：改提示儀表板的大燈鈕")
    getText, Keyboard, KeybindId, getCore = realGetText, nil, nil, nil
    clean(from, "閃一下大燈才開")
end

-- 分享給陣營／安全屋（Server.lua canPass、H.settings 的 share）：擁有者或管理員設定；成員不用感應盒就能用右鍵開關門
-- （不扣電），但不能管理。名單跟著擁有者現在的陣營與安全屋走；多人分割畫面的副玩家不算
local function scenarioShare()
    out("情境：分享給陣營／安全屋")
    freshWorld()
    local from = #logLines + 1
    local a = gate(100)
    local owner = a.owner:getUsername()
    W.factions[1] = { owner = "boss", members = { [owner] = true, mate = true } }   -- 擁有者是成員、boss 是領袖
    W.factions[2] = { owner = "stranger", members = {} }
    W.houses[1] = { owner = "roomie", members = { [owner] = true } }
    local mate, boss = newPlayer("mate", 100, 101), newPlayer("boss", 101, 101)
    local roomie, stranger = newPlayer("roomie", 99, 101), newPlayer("stranger", 100, 103)
    local function open(p) return cmd(p, "open", { key = a.key }) end
    local function close(p) return cmd(p, "close", { key = a.key }) end
    local function share(p, v) return cmd(p, "settings", { key = a.key, share = v }) end

    local _, st = cmd(a.owner, "query", { key = a.key })
    check(st and st.share == "none" and rec(a).share == nil, "預設不分享：state.share＝none、帳本沒有值")
    check(open(mate).why == "NotAllowed" and not a.door:IsOpen(), "沒分享：陣營成員不能開")
    local res = share(mate, "faction")
    check(res.why == "NotOwner" and rec(a).share == nil, "成員不能改分享對象")

    res, st = share(a.owner, "faction")
    check(res.ok == true and rec(a).share == "faction" and st.share == "faction", "擁有者分享給陣營：寫進帳本、state 帶 share")
    check(open(stranger).why == "NotAllowed" and open(roomie).why == "NotAllowed" and not a.door:IsOpen(),
        "只分享陣營：別的陣營、同安全屋的人都不能開")
    local stats = W.itemStats
    check(open(mate).ok == true and a.door:IsOpen() and W.itemStats == stats, "陣營成員不用感應盒就能開（不扣電）")
    check(close(boss).ok == true and not a.door:IsOpen(), "陣營領袖（擁有者是成員）能用 Knox Pass 關門")
    check(cmd(mate, "lock", { key = a.key, on = true }).why == "NotOwner"
        and cmd(mate, "uninstall", { key = a.key }).why == "NotOwner", "分享不給管理權：門鎖、拆讀頭都被拒")
    local mres, mst = cmd(mate, "query", { key = a.key })
    check(mres.why == "NotOwner" and mst == nil, "分享成員查詢：回 NotOwner，拿不到設定（分享只給開關門）")
    check(open(newPlayer("mate", 100, 101, { num = 1 })).why == "Unverified", "分割畫面第 2 位用成員的名字：不算")

    -- 上鎖的門：成員開的門關好照樣鎖回
    cmd(a.owner, "lock", { key = a.key, on = true })
    check(open(mate).ok == true and a.door:IsOpen(), "上鎖的門：成員照樣能開")
    check(close(mate).ok == true and not a.door:IsOpen() and a.door:isLockedByKey() and a.door._modData.CustomLock == true,
        "成員用 Knox Pass 關門：關好鎖回")

    -- 名單跟著擁有者現在的陣營走
    W.factions[1].members[owner] = nil
    check(open(mate).why == "NotAllowed" and open(boss).why == "NotAllowed", "擁有者離開陣營：原本的成員與領袖都不能開")
    W.factions[1].members[owner] = true

    res, st = share(a.owner, "safehouse")
    check(res.ok == true and rec(a).share == "safehouse" and st.share == "safehouse", "改成分享給安全屋")
    check(open(mate).why == "NotAllowed", "只分享安全屋：陣營成員不能開")
    check(open(roomie).ok == true and a.door:IsOpen(), "同安全屋（屋主）能開")
    check(close(roomie).ok == true and not a.door:IsOpen(), "同安全屋能關")
    share(a.owner, "both")
    check(rec(a).share == "both" and open(mate).ok == true and close(roomie).ok == true and not a.door:IsOpen(),
        "兩者都分享：陣營成員與安全屋的人都能用")
    check(open(stranger).why == "NotAllowed", "兩者都分享：陌生人照樣不能開")

    local bad = 0
    for _, v in ipairs({ "everyone", true, 1, {} }) do
        local r = share(a.owner, v)
        if r.ok ~= false or r.why ~= "BadArgs" or r.key ~= a.key then bad = bad + 1 end
    end
    check(bad == 0 and rec(a).share == "both", "不認得的值：BadArgs（帶 key），帳本不動")
    local admin = newPlayer("admin", 100, 101, { caps = { CanSetupSafehouses = true } })
    check(share(admin, "safehouse").ok == true and rec(a).share == "safehouse", "管理員可以改")
    res, st = share(a.owner, "none")
    check(res.ok == true and rec(a).share == nil and st.share == "none" and open(roomie).why == "NotAllowed",
        "\"none\"：不分享，帳本不存值，安全屋的人不能再開")

    local s = gate(300, { name = "Leader" })
    W.factions[3] = { owner = "Leader", members = { buddy = true } }
    check(cmd(s.owner, "settings", { key = s.key, share = "faction" }).ok == true, "擁有者分享給陣營")
    check(cmd(newPlayer("Buddy", 300, 101), "open", { key = s.key }).why == "NotAllowed" and not s.door:IsOpen(),
        "陣營分享也分大小寫")
    check(cmd(newPlayer("buddy", 301, 101), "open", { key = s.key }).ok and s.door:IsOpen(), "陣營成員能開")
    clean(from, "分享給陣營／安全屋")
end

-- 整台通過就不再撐門（Sensor.lua holds）：車和拖車的中心都到門線另一側、而且都沒壓到門口格，就照延遲關，
-- 即使車還停在範圍內；掉頭朝門開回來才重新算一趟
local function scenarioPassThrough()
    out("情境：車和拖車整台通過後關門")
    freshWorld()
    local from = #logLines + 1
    -- 往北開 0.5 格／步，到 stopY 停下（門線 y = 100）
    local function driveNorth(v, stopY, trailer, gap, onStep)
        while v._y > stopY do
            step(function()
                moveCar(v, v._x, math.max(stopY, v._y - 0.5))
                if trailer then moveCar(trailer, trailer._x, v._y + gap) end
            end)
            if onStep then onStep() end
        end
    end

    local a = gate(100)
    local va = car(a, 4, { tag = 0.5 })
    register(a, va)
    driver(va)
    step()
    check(a.door:IsOpen(), "登記的車從南邊接近：開門")
    local closedWhile = nil
    driveNorth(va, 95.5, nil, nil, function()
        if not a.door:IsOpen() and va._y >= 98.5 then closedWhile = va._y end
    end)
    check(closedWhile == nil and a.door:IsOpen(), "通過門口途中（車身還壓在門口格）一直開著")
    runMs(1750)
    check(not a.door:IsOpen() and rec(a).open == nil, "整台通過、停在範圍內（5 格）：照延遲 2 秒關門")
    runMs(5000)
    check(not a.door:IsOpen(), "停在門內不會讓門重開")

    -- 掉頭朝門開回來：重新算一趟
    local reopenedAt = nil
    for _ = 1, 12 do
        step(function() moveCar(va, va._x, va._y + 0.5) end)
        if a.door:IsOpen() then
            reopenedAt = va._y
            break
        end
    end
    check(reopenedAt ~= nil and reopenedAt < 99, "掉頭往門開：車到門口前就重開（y=" .. tostring(reopenedAt) .. "）")

    -- 拖車：車頭通過但拖車還壓在門口格就撐著
    local b = gate(200)
    local vb = car(b, 4, { tag = 0.5 })
    local tr = makeVehicle(vb._x, vb._y + 3)
    vb._towing = tr
    register(b, vb)
    driver(vb)
    step()
    driveNorth(vb, 96.5, tr, 3)
    check(tr._y == 99.5, "（前提）車停在 96.5，拖車壓在門線另一側那格")
    runMs(4000)
    check(b.door:IsOpen(), "拖車還壓在門口：過了延遲也不關")
    moveCar(tr, tr._x, 97.5)
    runMs(1750)
    check(b.door:IsOpen(), "拖車剛離開門口：延遲還沒到")
    runMs(500)
    check(not b.door:IsOpen(), "拖車也通過：滿延遲關門")

    -- 倒車回門：拖車在前、車心離門線還遠（實機 r3-mp 1007d：車心 6.6 格、拖車尾 1.5 格），
    -- 車或拖車往前看會回到原側就重開；只看車心時拖車會先頂到關著的門
    moveCar(vb, vb._x, 93.5)
    moveCar(tr, tr._x, 97.0)
    runMs(2500)   -- 停穩，平滑速度歸零
    check(not b.door:IsOpen(), "（前提）車與拖車停在門內（範圍內）：門關著")
    local backAt = nil
    for _ = 1, 10 do
        step(function()
            moveCar(vb, vb._x, vb._y + 0.5)
            moveCar(tr, tr._x, tr._y + 0.5)
        end)
        if b.door:IsOpen() then
            backAt = tr._y
            break
        end
    end
    check(backAt ~= nil and backAt < 99, "倒車回門（拖車在前）：拖車到門口前就重開（拖車 y=" .. tostring(backAt) .. "）")

    -- 長掛車倒車（2026-10-19 Workshop 回報：W900 拖貨櫃掛車倒車時門不開）：拖車在前，實機 semirev-mp 量到車頭中心到
    -- 拖車中心 9.95 格、到拖車尾 12.37 格。只看車頭時拖車尾先到門線；頂到門停住後速度 0、車頭還在範圍外，門就永遠不開
    local d = gate(400)
    local vd = car(d, 10, { tag = 0.5 })
    check(register(d, vd).ok == true, "（前提）登記時車在 15 格內")
    moveCar(vd, vd._x, d.cy + 24)
    local td = makeVehicle(vd._x, vd._y - 9.95)
    vd._towing = td
    driver(vd)
    step()
    check(not d.door:IsOpen(), "（前提）長掛車停在遠處：門關著")
    local gapAt = nil
    while td._y - 2.42 > 100 do
        step(function()
            moveCar(vd, vd._x, vd._y - 0.28)   -- 約 4 km/h 倒車北行
            moveCar(td, td._x, td._y - 0.28)
        end)
        if d.door:IsOpen() then
            gapAt = td._y - 2.42 - 100
            break
        end
    end
    check(gapAt ~= nil and gapAt > 0, "長掛車倒車（車頭在範圍外、拖車在前）：拖車尾到門線前就開（離門線 "
        .. (gapAt and string.format("%.2f", gapAt) or "沒開") .. " 格）")
    local e = gate(500)
    local ve = car(e, 11.96, { tag = 0.5 })
    local te = makeVehicle(ve._x, ve._y - 9.95)   -- 拖車尾離門線約 0.1 格（實機頂到門時車頭中心離門中心 11.96 格）
    ve._towing = te
    register(e, ve)
    driver(ve)
    runMs(1000)
    check(e.door:IsOpen(), "長掛車頂在門前停住（速度 0、車頭在範圍外）：開門")

    -- 反面：沒通過（停在原本那一側）就照舊撐著
    local c = gate(300)
    local vc = car(c, 2, { tag = 0.5 })
    register(c, vc)
    driver(vc)
    runMs(10000)
    check(c.door:IsOpen(), "停在門前（原本那一側）：一直開著")
    clean(from, "整台通過後關門")
end

-- 會開門的殭屍與 Knox Pass 門鎖（2026-10-08 玩家回報：閘門被殭屍升起後放不下來）。Gates.lua IsoDoor 段：
-- 門鎖＝CustomLock＋locked（殭屍只看 locked）；Sensor.lua S.relock 每 5 秒替關著的上鎖門補回 locked；
-- Server.lua H.close＋右鍵「用 Knox Pass 關門」：門被有鑰匙的人打開時，CustomLock 讓原版「關門」灰掉，這是關回去的路
local function scenarioZombieLock()
    out("情境：會開門的殭屍與 Knox Pass 門鎖")
    freshWorld()
    local from = #logLines + 1
    local zb = newZombie(100, 99)
    local stranger = newPlayer("stranger", 100, 101)

    local a = gate(100)
    zombieThump(a.door, zb)
    check(a.door:IsOpen(), "（引擎基準）沒上鎖的門，會開門的殭屍打得開")
    a.door:ToggleDoor(a.owner)
    check(cmd(a.owner, "lock", { key = a.key, on = true }).ok == true and a.door._lockedByKey and a.door._view.locked == true
        and a.door._modData.CustomLock == true and a.door._modData.KnoxPassLocked == true and rec(a).was == 0,
        "開啟門鎖：CustomLock＋鑰匙鎖並同步給 client，帳本記下原本沒鎖（門片也記一份 true）")
    zombieThump(a.door, zb)
    check(not a.door:IsOpen(), "上了 Knox 門鎖：client 上的殭屍打不開")

    -- 回報的情境：抬升閘門上鎖後，殭屍拍任一片車道都升不起來
    local builder = newPlayer("builder", 201, 103)
    local n = buildBarrier(200, 100, "N", builder)
    step()
    check(cmd(builder, "lock", { key = "201,100,0N", on = true }).ok == true
        and n[0]._view.locked and n[1]._view.locked and n[2]._view.locked, "閘門開啟門鎖：client 看到三片車道都上鎖")
    zombieThump(n[1], zb)
    check(not n[0]:IsOpen() and not n[2]:IsOpen(), "上鎖的閘門：殭屍拍車道升不起來")

    -- 舊存檔只有 CustomLock、沒有鎖：5 秒內補上
    local c = gate(300)
    cmd(c.owner, "lock", { key = c.key, on = true })
    c.door._locked, c.door._lockedByKey, c.door._modData.KnoxPassLocked = false, false, nil
    syncView(c.door)
    runMs(5250)
    check(c.door._lockedByKey and c.door._view.locked == true and rec(c).was == 0,
        "舊存檔只有 CustomLock 的門：5 秒內補上鑰匙鎖並同步")
    local syncs = 0
    local realSync = c.door.syncIsoObject
    c.door.syncIsoObject = function(self, ...) syncs = syncs + 1; return realSync(self, ...) end
    runMs(10250)
    c.door.syncIsoObject = nil
    check(syncs == 0, "已經鎖好的門不重複同步（" .. syncs .. " 次）")
    -- Knox Pass 開過再關上：補的鎖照樣記成 Knox Pass 的（不當成原本的鎖），關閉門鎖後門回到沒上鎖
    local vc = car(c, 3, { tag = 0.5 })
    register(c, vc)
    driver(vc)
    step()
    check(c.door:IsOpen(), "Knox Pass 開門")
    moveCar(vc, vc._x, vc._y + 40)
    runMs(2250)
    check(not c.door:IsOpen() and c.door._locked and rec(c).was == 0,
        "關好後鎖回，帳本仍記原本沒鎖（補的鎖不當成原本的）")
    cmd(c.owner, "lock", { key = c.key, on = false })
    c.door:ToggleDoor(stranger)
    check(c.door:IsOpen(), "Knox Pass 開關過的門，關閉門鎖後誰都能開")

    -- 可跨越的柵欄門：有人試開時引擎清掉 locked，5 秒內補回
    local d = gate(400, { hoppable = true })
    cmd(d.owner, "lock", { key = d.key, on = true })
    d.door:ToggleDoor(newPlayer("climber", 400, 101))
    check(not d.door:IsOpen() and not d.door._locked, "（引擎）柵欄門有人試開：門關著，但 locked 被清掉")
    runMs(5250)
    zombieThump(d.door, zb)
    check(d.door._locked and not d.door:IsOpen(), "5 秒內補回 locked，殭屍又打不開")

    -- 有鑰匙的人用手打開：原版「關門」對其他人灰掉，用 Knox Pass 關門
    local holder = newPlayer("holder", 100, 101)
    holder._inv:AddItem(newKey(a.door:getKeyId()))
    a.door:ToggleDoor(holder)
    check(a.door:IsOpen() and rec(a).open == nil, "（引擎）有鑰匙的人打開上鎖的門（不是 Knox Pass 開的）")
    local res = cmd(stranger, "close", { key = a.key })
    check(res.ok == false and res.why == "NotAllowed" and a.door:IsOpen(), "沒帶登記感應盒的人不能用 Knox Pass 關門")
    a.owner._x, a.owner._y = 100.5, 100.5
    res = cmd(a.owner, "close", { key = a.key })
    check(res.ok == false and res.why == "Blocked" and a.door:IsOpen(), "站在門口：Blocked，門不關")
    a.owner._x, a.owner._y = 101.5, 102.5
    res = cmd(a.owner, "close", { key = a.key })
    check(res.ok == true and not a.door:IsOpen() and a.door._locked and a.door._modData.CustomLock == true,
        "擁有者用 Knox Pass 關門：關上並鎖回")
    local va = car(a, 3, { tag = 0.5 })
    register(a, va)
    a.door:ToggleDoor(holder)
    local tagHolder = newPlayer("tagger", 101, 101)
    tagHolder._inv:AddItem(va._parts.KnoxPassTag._item)
    check(cmd(tagHolder, "close", { key = a.key }).ok == true and not a.door:IsOpen(), "身上帶登記感應盒的人也能用 Knox Pass 關門")
    local driverP = driver(va)
    driverP._x, driverP._y = 100.5, 103.5
    check(cmd(driverP, "close", { key = a.key }).why == "InVehicle", "坐在車上：InVehicle")
    unseat(driverP)
    moveCar(va, va._x, va._y + 40)

    -- 關閉門鎖：Knox Pass 補的鑰匙鎖拿掉，門回到誰都能開
    a.door:ToggleDoor(stranger)
    check(not a.door:IsOpen() and a.door._lockedByKey, "（引擎）沒鑰匙的人試開：門不開，鑰匙鎖還在")
    cmd(a.owner, "lock", { key = a.key, on = false })
    check(not a.door._locked and not a.door._lockedByKey and a.door._view.lockedByKey == false
        and a.door._modData.CustomLock == nil and a.door._modData.KnoxPassLocked == nil,
        "關閉門鎖：Knox Pass 補的鑰匙鎖拿掉並同步")
    a.door:ToggleDoor(stranger)
    check(a.door:IsOpen(), "關閉門鎖後誰都能開")

    -- 玩家建造的門（Knox 門鎖＝鑰匙鎖）：有鑰匙的人用手開關後，5 秒內鎖回
    local t = gate(500, { cls = "IsoThumpable" })
    cmd(t.owner, "lock", { key = t.key, on = true })
    local th = newPlayer("thholder", 500, 101)
    th._inv:AddItem(newKey(t.door:getKeyId()))
    t.door:ToggleDoor(th)
    t.door:ToggleDoor(th)
    check(not t.door:IsOpen() and not t.door._lockedByKey, "（引擎）有鑰匙的人開關玩家建造的門：鎖被清掉")
    runMs(5250)
    check(t.door._lockedByKey and t.door._view.lockedByKey == true, "5 秒內鎖回 lockedByKey 並同步")

    -- 原本只有 locked 的一般門（非車庫門，client 直接套用欄位、不回送）：Knox 門鎖補成鑰匙鎖，關閉門鎖後回到只有 locked
    local m = gate(700, { locked = true })
    cmd(m.owner, "lock", { key = m.key, on = true })
    check(m.door._lockedByKey and m.door._modData.KnoxPassLocked == 1 and rec(m).was == 1, "原本只有 locked 的門：補上鑰匙鎖，帳本記成 1（門片也記一份）")
    cmd(m.owner, "lock", { key = m.key, on = false })
    step()
    check(m.door._locked and not m.door._lockedByKey and m.door._view.locked == true and m.door._modData.KnoxPassLocked == nil,
        "關閉門鎖：一般門回到原本只有 locked 並同步")
    clean(from, "會開門的殭屍與 Knox Pass 門鎖")
end

-- 實機回報（2026-10-08）：上鎖的閘門被登記車撐著時連續重開、感應盒電量瞬間用完，AutoDrive 卡在門前。
-- 車庫門鏈的鎖一同步，client 就把鏈上其他片當下的開關回送伺服器（echoChain、step）：開門前先同步解鎖，回送的是「關著」，
-- 伺服器把剛開的門關上，Sensor 下一輪又開、又扣電。被人用手關上後先鎖回再重開也一樣
local function scenarioLockHold()
    out("情境：上鎖的閘門被登記車撐著")
    freshWorld()
    local from = #logLines + 1
    local builder = newPlayer("builder", 201, 103)
    local n = buildBarrier(200, 100, "N", builder)
    step()
    local key = "201,100,0N"
    check(cmd(builder, "lock", { key = key, on = true }).ok == true and n[2]._view.lockedByKey == true, "閘門開啟門鎖")
    local r = KP.Ledger.get(key)
    square(201, 100, 0)._grid = true
    local v = makeVehicle(r.cx, r.cy + 6, { tag = 1 })
    check(cmd(builder, "register", { key = key, vehicleIds = { v:getId() } }).ok == true, "登記停在 6 格外的車")
    step()   -- 上鎖時 client 回送的鑰匙鎖先到（門關著，回送的也是關著）
    driver(v)
    runMs(10000)
    check(W.echoClosed == 0 and n[0]:IsOpen() and n[0]._view.open,
        "駕駛坐在範圍內 10 秒：門一直開著，client 的回送沒有把它關上（" .. W.echoClosed .. " 次）")
    check(math.abs(charge(v) - 0.99) < 1e-4, string.format("只開一次、只扣一次電（%.3f）", charge(v)))
    n[1]:ToggleDoor(newPlayer("passer", 202, 101))
    check(not n[0]:IsOpen(), "（引擎）有人用手把門關上")
    runMs(2000)
    check(W.echoClosed == 0 and n[0]:IsOpen() and n[0]._view.open,
        "下一輪直接重開、不先鎖回：之後門一直開著（回送關門 " .. W.echoClosed .. " 次）")
    check(math.abs(charge(v) - 0.98) < 1e-4, string.format("重開再扣一次電（%.3f）", charge(v)))
    moveCar(v, v._x, v._y + 40)
    runMs(5000)
    check(not n[0]:IsOpen() and W.echoClosed == 0, "開走後照延遲關上")
    runMs(KP.Sensor.QUIET_MS + 500)   -- 鏈被手關清過鎖：靜下來才補（Sensor.lua lockBack）
    check(not n[0]:IsOpen() and n[0]:isLockedByKey() and n[2]:isLockedByKey() and n[2]._view.lockedByKey == true
        and W.echoClosed == 0, "鏈靜下來後鎖回，client 也看到鎖")
    clean(from, "上鎖的閘門被登記車撐著")
end

-- 模型門（Core.lua KP.MODEL_GATES、Barrier.lua KP.ModelGate）：entity 建造照 build_model_gates.py faces_rows——
-- N／S 一列沿 +x [A] 車道 1..L [B]，W／E 沿 +y [B] 車道 L..1 [A]；車道放替代 tile（格位 16＋k−1），兩端是格位 3／4。
-- side（滑動門 "L"／"R"）：收納段替代 tile（格位 25＋k−1，k＝1 貼著收的那一端）接在這一列的前面或後面。
-- 回傳 { lanes = { [k] = 物件 }, A = 端 A, B = 端 B, stow = { [k] = { res = OnCreate 回傳, sq = 那格 } } }
local function buildModelGate(tileset, block, width, face, ends, x, y, builder, side)
    local slots = {}
    for k = 1, width do slots[k] = 15 + k end
    if ends then
        table.insert(slots, 1, 3)
        slots[#slots + 1] = 4
    end
    local row = face == "N" or face == "S"
    if not row then
        local r = {}
        for i = #slots, 1, -1 do r[#r + 1] = slots[i] end
        slots = r
    end
    if side then
        local head = (face == "N" or face == "E") == (side == "L")
        for k = 1, width do table.insert(slots, head and 1 or #slots + 1, 24 + k) end
    end
    local made, ent = { lanes = {}, stow = {} }, { size = #slots }
    for j, slot in ipairs(slots) do
        local th = new("IsoThumpable", Thump, {
            _open = false, _locked = false, _lockedByKey = false, _keyId = -1, _modData = {}, _north = false,
            _obstructed = false, _view = { modData = {} }, _spriteObj = namedSprite(tileset .. "_" .. (block * 64 + slot)),
            _isDoor = slot >= 16, _buildMaterials = { ["Base.MetalPipe"] = 4 }, _entityMulti = true, _entity = ent,
        })
        ent[#ent + 1] = th
        syncView(th)
        local sq = square(x + (row and j - 1 or 0), y + (row and 0 or j - 1), 0)
        sq:AddSpecialObject(th)
        local res = KP.ModelGate.onCreate({ thumpable = th, character = builder, facing = face })
        local o = res and res.replaceObject and res.object or th
        if slot >= 25 then made.stow[slot - 24] = { res = res, sq = sq }
        elseif slot >= 16 then made.lanes[slot - 15] = o elseif slot == 3 then made.A = o else made.B = o end
    end
    return made
end

local function scenarioModelGates()
    out("情境：模型門（雙桿閘門、兩層樓捲門、兩層樓大門）")
    freshWorld()
    local from = #logLines + 1
    local G = KP.Gates
    local builder = newPlayer("builder", 104, 103)
    local function all(g, fn)
        for k = 1, #g.lanes do if not fn(g.lanes[k], k) then return false end end
        return true
    end
    local function gone(g) return not present(g.A) and not present(g.B) and all(g, function(p) return not present(p) end) end

    local b6 = buildModelGate("MinidoracatKnoxPass_barrier2", 0, 6, "N", true, 100, 100, builder)
    check(all(b6, function(p, k)
        return instanceof(p, "IsoDoor") and p._north and p._square == square(100 + k, 100, 0) and p._health == 1500
            and p:getSprite():getName() == "MinidoracatKnoxPass_barrier2_" .. (k == 1 and 0 or k == 6 and 2 or 1)
    end) and instanceof(b6.A, "IsoThumpable") and b6.A._square == square(100, 100, 0) and b6.B._square == square(107, 100, 0)
        and #square(101, 100, 0)._objects == 1, "雙桿閘門 6 格 N：六片換成門片 1、2×4、3（耐久 1500），兩端留著機箱")
    local ad, an = G.resolve(b6.lanes[6])
    check(an == b6.lanes[1] and #G.pieces(ad, an) == 6 and G.kind(ad, an) == "Barrier" and KP.Ledger.get("101,100,0N") == nil,
        "點第 6 片找得到錨點第 1 片，整組六片、類型 Barrier；建造當下還不登記")
    step()
    local r = KP.Ledger.get("101,100,0N")
    check(r and r.builtin == true and r.owner == "builder" and near(r.cx, 104.0) and near(r.cy, 100.5),
        "下一個 tick 登記內建讀頭：擁有者是建造者、中心在六片中間")
    check(KP.Barrier.parts(b6.A) and #KP.Barrier.parts(b6.A) == 8 and KP.isGateEnd(b6.B) and not KP.isGateEnd(b6.lanes[1]),
        "從 A 端找得到整座（六片＋兩端）；兩端算整座一起移除的端點，車道不算")

    local b9 = buildModelGate("MinidoracatKnoxPass_barrier2", 3, 9, "W", true, 200, 100, builder)
    step()
    check(b9.B._square == square(200, 100, 0) and b9.lanes[9]._square == square(200, 101, 0)
        and b9.lanes[1]._square == square(200, 109, 0) and b9.A._square == square(200, 110, 0) and not b9.lanes[1]._north
        and b9.lanes[1]:getSprite():getName() == "MinidoracatKnoxPass_barrier2_192" and KP.Ledger.get("200,109,0W") ~= nil
        and b9.lanes[1]._health == 2000, "雙桿閘門 9 格 W：北到南 B、車道 9..1、A，錨點在最南、耐久 2000、登記在錨點")

    local rf = buildModelGate("MinidoracatKnoxPass_roll2f_green", 2, 4, "N", false, 300, 100, builder)
    step()
    local rad, ran = G.resolve(rf.lanes[3])
    check(ran == rf.lanes[1] and #G.pieces(rad, ran) == 4 and G.kind(rad, ran) == "Garage" and rf.A == nil
        and rf.lanes[1]._health == 1500 and rf.lanes[1]:getSprite():getName() == "MinidoracatKnoxPass_roll2f_green_128"
        and KP.Ledger.get("300,100,0N") == nil and KP.Barrier.parts(rf.lanes[2]) == nil,
        "兩層樓捲門 4 格：四片、類型 Garage、耐久 1500、不自動登記，也不歸 Barrier 整座移除（照一般車庫門）")

    local gc = buildModelGate("MinidoracatKnoxPass_gate_c", 2, 6, "S", true, 400, 100, builder)
    step()
    local gad, gan = G.resolve(gc.lanes[4])
    check(all(gc, function(p, k) return p._square == square(400 + k, 101, 0) and p._north end)
        and gc.A._square == square(400, 100, 0) and gc.B._square == square(407, 100, 0) and gan == gc.lanes[1]
        and G.kind(gad, gan) == "Gate" and gc.lanes[1]._health == 2000 and KP.Ledger.get("401,101,0N") == nil,
        "兩層樓大門 6 格 S：門片在擺放列的下一列（北邊門），錨點最西、類型 Gate、耐久 2000、不自動登記")

    local ge = buildModelGate("MinidoracatKnoxPass_gate_e", 7, 9, "E", true, 500, 100, builder)
    check(ge.B._square == square(500, 100, 0) and ge.A._square == square(500, 110, 0) and ge.lanes[1]._square == square(501, 109, 0)
        and ge.lanes[9]._square == square(501, 101, 0) and not ge.lanes[1]._north and ge.lanes[1]._health == 2500,
        "兩層樓大門 9 格 E：門片在擺放行的東邊一行（西邊門），錨點最南、耐久 2500")

    -- 柱面讀頭：大門裝讀頭 → A 端門柱那格放 readerpillar（顏色×32＋外觀×4＋方向序），不放門柱讀頭；改色換 tile
    local function readersAt(x, y)
        local list = {}
        for _, o in ipairs(square(x, y, 0)._objects) do
            local n = string.match(o:getSprite():getName(), "^MinidoracatKnoxPass_reader(%a*_%d+)$")
            if n then list[#list + 1] = n end
        end
        return table.concat(list, ",")
    end
    square(401, 101, 0)._grid = true
    local owner = newPlayer("gateowner", 403, 103)
    local reader = owner._inv:AddItem(READER)
    local res = cmd(owner, "install", { x = 403, y = 101, z = 0, index = gc.lanes[3]:getObjectIndex(), itemId = reader:getID() })
    local key = res.key
    check(res.ok == true and key == "401,101,0N" and KP.Ledger.get(key).post.i == 8 + 2 * 4 + 2 and readersAt(400, 100) == "pillar_10"
        and readersAt(401, 101) == "" and readersAt(401, 102) == "", "大門裝讀頭：柱面讀頭放在 A 端門柱那格（外觀 C、S 向＝10），不放門柱讀頭")
    owner._inv:AddItem(PAINTS[4])
    owner._inv:AddItem("Base.Paintbrush")
    check(cmd(owner, "recolorReader", { key = key, color = 3 }).ok == true and readersAt(400, 100) == "pillar_106",
        "改成橄欖綠：柱面讀頭換成 3×32＋10")
    local st
    res, st = cmd(owner, "settings", { key = key, speed = "fast" })
    check(res.ok == true and st.speedSupported == true and st.speed == "fast" and KP.Ledger.get(key).speed == "fast"
        and gc.lanes[1]._modData[KP.MARKER_SPEED] == "fast", "大門可以設加速：帳本、錨點標記，state 寫可以調")

    -- 感應：登記的車接近，六片一起開；開走後關上
    local v = makeVehicle(404.0, 104.5, { tag = 0.5 })
    check(cmd(owner, "register", { key = key, vehicleIds = { v:getId() } }).ok == true, "登記車輛")
    driver(v)
    local synced = #(W.syncLog or {})
    step()
    local sentBy = {}
    for i = synced + 1, #(W.syncLog or {}) do sentBy[W.syncLog[i]] = true end
    check(all(gc, function(p) return p:IsOpen() end) and gc.lanes[1]:getSprite():getName() == "MinidoracatKnoxPass_gate_c_136",
        "登記的車接近：六片一起開，錨點換成開啟 sprite（＋8）")
    check(sentBy[gc.lanes[4]] and not sentBy[gc.lanes[1]],
        "開門由掛模型的第 4 片（6 格的中間片）同步，不是錨點：MP 只有被同步的那片播 clip（D:1798-1808）")
    moveCar(v, v._x, v._y + 40)
    runMs(3000)
    check(not gc.lanes[1]:IsOpen() and not gc.lanes[6]:IsOpen(), "車開走後關上")
    check(W.regionJobs == 0, "模型門開關：門片沒有牆屬性、位元不變，不重算室內判定（不存檔、不廣播區域資料）")
    -- 門鎖切換：逐片同步時掛模型那片排第一（Gates.lua syncOrder），客戶端回送的是其他片，伺服器記的回送者 ID
    -- （D:1572）不會落在掛模型那片；之後自動開門同步那片時帶 -1，不會在某位玩家身上播門聲、setNoCollision（D:1591-1620）
    check(cmd(owner, "lock", { key = key, on = true }).ok == true, "大門開 Knox 門鎖")
    runMs(1000)   -- 客戶端回送到伺服器
    check(cmd(owner, "lock", { key = key, on = false }).ok == true, "大門關 Knox 門鎖")
    runMs(1000)
    local ids0 = #(W.syncIds or {})
    moveCar(v, 404.0, 104.5)
    step()
    local hostIds = {}
    for i = ids0 + 1, #W.syncIds do
        if W.syncLog[i] == gc.lanes[4] then hostIds[#hostIds + 1] = W.syncIds[i] end
    end
    check(gc.lanes[4]:IsOpen() and #hostIds == 1 and hostIds[1] == -1,
        "鎖切換後自動開門：同步掛模型的第 4 片，封包的開關者 ID 是 -1（" .. table.concat(hostIds, ",") .. "）")
    moveCar(v, v._x, v._y + 40)
    runMs(3000)

    -- 鐵網上色款（KP.GATE_SKIN）：用 A 的模型與門柱，柱面讀頭也照 A（外觀 0）
    local gk = buildModelGate("MinidoracatKnoxPass_gate_ablack", 0, 6, "N", true, 600, 100, builder)
    square(601, 100, 0)._grid = true
    local painter = newPlayer("skinowner", 603, 102)
    res = cmd(painter, "install", { x = 603, y = 100, z = 0, index = gk.lanes[3]:getObjectIndex(), itemId = painter._inv:AddItem(READER):getID() })
    local post = res.ok and KP.Ledger.get(res.key).post
    check(res.key == "601,100,0N" and post and post.i == 8 and readersAt(600, 100) == "pillar_0",
        "上色款（黑色鐵網）裝讀頭：柱面讀頭照 A，掛在 A 端門柱那格（外觀 A、N 向＝0）")

    -- 滑動門：收納段只在建造時佔位，替代 tile 當場移除、不回物件，只有第 KP.stowHost 格換成沒有屬性的
    -- 標記物件（格位 6，client 用它畫開著的門扇）；其餘同大門（車庫門鏈、兩端門柱、柱面讀頭）
    local function stowed(g, at, markName)
        local w = #g.lanes
        for k = 1, w do
            local s = g.stow[k]
            local mark = s.res.object
            if not (s.res.replaceObject == true and s.sq == at(k)) then return false end
            if k == KP.stowHost(w) then
                if not (mark and not instanceof(mark, "IsoThumpable") and mark:getSprite():getName() == markName
                    and #s.sq._objects == 1 and s.sq._objects[1] == mark) then return false end
            elseif mark ~= nil or #s.sq._objects ~= 0 then
                return false
            end
        end
        return #g.stow == w
    end
    local sl = buildModelGate("MinidoracatKnoxPass_slide1_a6l", 0, 6, "N", true, 900, 100, builder, "L")
    step()
    local sad, san = G.resolve(sl.lanes[5])
    check(stowed(sl, function(k) return square(906 - k, 100, 0) end, "MinidoracatKnoxPass_slide1_a6l_6") and sl.A._square == square(906, 100, 0)
        and sl.B._square == square(913, 100, 0), "滑動門 6 格 N 左收：收納段 6 格在 A 端西邊，替代 tile 當場移除、回 replaceObject 不帶 object；第 3 格留標記物件（不是 IsoThumpable）")
    check(all(sl, function(p, k) return instanceof(p, "IsoDoor") and p._north and p._square == square(906 + k, 100, 0) and p._health == 1500 end)
        and san == sl.lanes[1] and #G.pieces(sad, san) == 6 and G.kind(sad, san) == "Slide" and KP.Ledger.get("907,100,0N") == nil
        and #KP.Barrier.parts(sl.B) == 9 and sl.lanes[1]:getSprite():getName() == "MinidoracatKnoxPass_slide1_a6l_0",
        "滑動門：六片車庫門鏈、錨點第 1 片、類型 Slide、耐久 1500、不自動登記，整座＝六片＋兩端＋收納段標記")
    -- 大錘游標不列出收納段標記（原版 canDestroy 對沒有屬性的一般物件回 true，ISDestroyCursor.lua:310-362）：它平常看不到，
    -- 被敲掉只會讓鏡頭拉近時收好的門扇不畫；車道片照舊敲得到（整座一起收）
    check(ISDestroyCursor.canDestroy({}, sl.stow[3].res.object) == false and ISDestroyCursor.canDestroy({}, sl.lanes[1]) == true,
        "大錘游標不列收納段標記，車道片照列")
    local sr = buildModelGate("MinidoracatKnoxPass_slide1_a6r", 1, 6, "W", true, 1000, 100, builder, "R")
    check(stowed(sr, function(k) return square(1000, 106 - k, 0) end, "MinidoracatKnoxPass_slide1_a6r_70") and sr.B._square == square(1000, 106, 0)
        and sr.A._square == square(1000, 113, 0) and sr.lanes[1]._square == square(1000, 112, 0) and not sr.lanes[1]._north
        and sr.lanes[1]:getSprite():getName() == "MinidoracatKnoxPass_slide1_a6r_64",
        "滑動門 6 格 W 右收：收納段在 B 端北邊（從門柱那側看的右手邊），錨點在最南")
    local ss = buildModelGate("MinidoracatKnoxPass_slide1_a6l", 2, 6, "S", true, 1100, 100, builder, "L")
    check(stowed(ss, function(k) return square(1107 + k, 100, 0) end, "MinidoracatKnoxPass_slide1_a6l_134") and ss.A._square == square(1100, 100, 0)
        and ss.lanes[1]._square == square(1101, 101, 0), "滑動門 6 格 S 左收：收納段在 B 端東邊，門片在擺放列的下一列")
    local function anchorOf(g)
        local mark = g.stow[KP.stowHost(#g.lanes)].res.object
        local x, y = KP.stowAnchor(KP.modelGate(mark), mark._square._x, mark._square._y)
        return square(x, y, 0) == g.lanes[1]._square
    end
    check(anchorOf(sl) and anchorOf(sr) and anchorOf(ss), "收納段標記的格反推錨點（N 左收、W 右收、S 左收）：都是車道 1 真門片那格")
    local rex, rey = KP.readerEnd(KP.modelGate(ss.lanes[1]), 1101, 101)
    check(rex == 1100 and rey == 100 and not KP.stowAtA(KP.modelGate(ss.lanes[1])),
        "S 向往左收：收在 B 端，讀頭端是 A 端門柱（擺放列，不是門片落的下一列）")
    square(907, 100, 0)._grid = true
    local slider = newPlayer("slideowner", 909, 102)
    res = cmd(slider, "install", { x = 909, y = 100, z = 0, index = sl.lanes[3]:getObjectIndex(), itemId = slider._inv:AddItem(READER):getID() })
    post = res.ok and KP.Ledger.get(res.key).post
    check(res.key == "907,100,0N" and post and post.i == 8 + 5 * 4 and readersAt(913, 100) == "pillar_20" and readersAt(906, 100) == "",
        "滑動門裝讀頭：柱面讀頭用滑動門的外觀序 5，掛在門扇關上去的 B 端門柱（往左收的 N 向收在 A 端，那根門柱後面是機箱）")
    res, st = cmd(slider, "settings", { key = res.key, speed = "fast" })
    check(res.ok == true and st.speedSupported == true and st.speed == "fast", "滑動門可以設加速")
    -- 管理距離：錨點在 A 端旁（907），讀頭掛在 B 端（913）。站在讀頭那一端也算在門旁；其他的門照舊只量錨點
    slider._x, slider._y = 913.5, 102.5
    res, st = cmd(slider, "query", { key = "907,100,0N" })
    check(res.why == nil and st ~= nil, "滑動門：站在讀頭那一端（離錨點 6 格）也查得到")
    slider._x = 917.6
    check(cmd(slider, "query", { key = "907,100,0N" }).why == "TooFar", "滑動門：離讀頭那一端 4 格以上回 TooFar")
    slider._x, slider._z = 913.5, 1
    check(cmd(slider, "query", { key = "907,100,0N" }).why == "TooFar", "滑動門：站在讀頭那一端但不同樓層回 TooFar")
    slider._x, slider._y, slider._z = 909.5, 102.5, 0
    painter._x, painter._y = 607.5, 102.5
    check(cmd(painter, "query", { key = "601,100,0N" }).why == "TooFar", "兩層樓大門（不是滑動門）：站在另一端照舊回 TooFar，只量錨點")
    painter._x = 597.5
    check(cmd(painter, "query", { key = "601,100,0N" }).why == "TooFar", "兩層樓大門：站在 A 端門柱外側（離錨點 4 格）照舊回 TooFar，不多量門柱那一格")
    painter._x = 603.5
    square(1000, 112, 0)._grid = true
    local slider2 = newPlayer("slideowner2", 1002, 109)
    res = cmd(slider2, "install", { x = 1000, y = 109, z = 0, index = sr.lanes[3]:getObjectIndex(), itemId = slider2._inv:AddItem(READER):getID() })
    check(res.ok and KP.Ledger.get(res.key).post.i == 8 + 5 * 4 + 1 and readersAt(1000, 113) == "pillar_21" and readersAt(1000, 106) == "",
        "往右收的 W 向收在 B 端：讀頭掛 A 端門柱（方向序 1）")
    slider._inv:AddItem("Base.BlowTorch")
    slider._inv:AddItem("Base.WeldingMask")
    check(dismantle(slider, sl.B).ok == true and gone(sl) and KP.Ledger.get("907,100,0N") == nil and readersAt(913, 100) == ""
        and #square(903, 100, 0)._objects == 0, "右鍵拆除滑動門 B 端門柱：整座移除（連收納段標記）、帳本刪除、柱面讀頭拿掉")
    -- 量產款：寬組 34 的 4 格（區塊 4 起）耐久 1000、木板款拆除要鐵鎚
    local s4 = buildModelGate("MinidoracatKnoxPass_slide1_d34l", 4, 4, "N", true, 1200, 100, builder, "L")
    step()
    check(stowed(s4, function(k) return square(1204 - k, 100, 0) end, "MinidoracatKnoxPass_slide1_d34l_262")
        and all(s4, function(p, k) return p._square == square(1204 + k, 100, 0) and p._health == 1000 end)
        and s4.lanes[1]:getSprite():getName() == "MinidoracatKnoxPass_slide1_d34l_256" and #KP.Barrier.parts(s4.A) == 7,
        "滑動門 4 格 N 左收（木板）：收納段 4 格、標記在第 2 格，四片耐久 1000，整座＝四片＋兩端＋標記")
    check(dismantle(slider, s4.B).why == "NeedHammer" and present(s4.A), "木板滑動門帶著焊槍也不行：NeedHammer")
    slider._inv:AddItem("Base.Hammer")
    check(dismantle(slider, s4.B).ok == true and gone(s4) and #square(1202, 100, 0)._objects == 0, "帶鎚子拆木板滑動門")
    -- 建造逐格檢查（SpriteConfig OnIsValid，游標、地面格線與伺服器驗建造都經過 ISBuildIsoEntity:isValidPerSquare）：收納段那格
    -- 有實心物或樹不給蓋；伺服器照交易的玩家逐格查安全屋（原版 entity 建造只在客戶端查，改過的客戶端直接送建造就繞過）
    local function valid(name, sq, who)
        return ISBuildIsoEntity.isValidPerSquare({ player = who }, sq, { getSpriteName = function() return name end })
    end
    -- 模型門 tileset 第一種寬度、face 向那一區塊的格位
    local function at(tileset, face, slot)
        for i, f in ipairs(KP.MODEL_GATES[tileset].faces) do
            if f == face then return tileset .. "_" .. ((i - 1) * 64 + slot) end
        end
    end
    local SL1, spot = "MinidoracatKnoxPass_slide1_a6l_", square(1300, 100, 0)
    check(valid(SL1 .. "25", spot) == true, "收納段空著：可以蓋")
    spot._props = { solidtrans = true }
    check(valid(SL1 .. "25", spot) == false and valid(SL1 .. "30", spot) == false and valid(SL1 .. "16", spot) == true
        and valid("MinidoracatKnoxPass_gate_a_16", spot) == true,
        "收納段那格有實心物（家具）：不給蓋（原版對有 sprite 的格子不查）；車道的替代 tile 與別種門不歸這條管")
    spot._props = { [IsoPropertyType.BLOCKS_PLACEMENT] = true }
    check(valid(SL1 .. "27", spot) == false, "收納段那格帶 BlocksPlacement：不給蓋")
    spot._props = { [IsoObjectType.tree] = true }
    check(valid(SL1 .. "26", spot) == false and valid(SL1 .. "16", spot) == true,
        "收納段那格有樹（樹不帶 solid，IsoGridSquare.java:3389）：不給蓋")
    spot._props = { WallN = true, HoppableN = true }
    check(valid(SL1 .. "25", spot) == true, "沿門線的牆與圍籬不是實心物：收納段照樣能蓋")
    local house = { owner = "neighbor", members = {} }
    W.houses[#W.houses + 1] = house
    W.houseAt[spot] = house
    check(valid(SL1 .. "16", spot, builder) == false and valid(SL1 .. "3", spot, builder) == false
        and valid(SL1 .. "25", spot, builder) == false and valid("MinidoracatKnoxPass_barrier_160", spot, builder) == false,
        "伺服器驗建造：交易的玩家不是成員，別人的安全屋裡每一格（車道、兩端、收納段、單臂閘門）都不給蓋")
    local nobody = 0
    check(KP.Barrier.onIsValid({ square = spot, tileInfo = { getSpriteName = function() return SL1 .. "16" end } }) == true
        and valid(SL1 .. "16", spot) == true,
        "驗完就放掉建造物件；不知道是誰在蓋（別的程式直接問）照原版放行")
    for i = from, #logLines do
        if string.find(logLines[i], "no builder on the server", 1, true) then nobody = nobody + 1 end
    end
    check(nobody == 1, "伺服器上問不到施工者（安全屋檢查停了）：log 記一次，不洗版")
    check(valid(at("MinidoracatKnoxPass_slide1_a6l", "S", 16), square(1300, 99, 0), builder) == false
        and valid(at("MinidoracatKnoxPass_slide1_a6l", "E", 16), square(1299, 100, 0), builder) == false
        and valid("MinidoracatKnoxPass_barrier_240", square(1300, 99, 0), builder) == false
        and valid("MinidoracatKnoxPass_barrier_243", square(1299, 100, 0), builder) == false
        and valid(SL1 .. "16", square(1300, 99, 0), builder) == true,
        "伺服器 S／E 向：車道擺放格在外面、門片落的下一列／下一行在別人的安全屋裡 → 不給蓋（滑動門與單臂閘門）")
    house.members.builder = true
    check(valid(SL1 .. "16", spot, builder) == true, "伺服器：成員可以蓋")
    house.members.builder = nil
    builder._role._caps.CanGoInsideSafehouses = true
    check(valid(SL1 .. "16", spot, builder) == true, "伺服器：能進別人安全屋的管理員不受限（客戶端的 isSafeHouse 自己放行，伺服器要自己對）")
    builder._role._caps.CanGoInsideSafehouses = nil
    local role, klog, lines = builder._role, KP.log, {}
    builder._role = nil
    check(valid(SL1 .. "16", spot, builder) == false and valid(SL1 .. "16", square(1300, 98, 0), builder) == true,
        "伺服器：玩家沒有 role（IsoPlayer.getRole 可能為 nil）照一般玩家查，不出錯")
    builder._role = role
    KP.log = function(m) lines[#lines + 1] = m end
    valid(SL1 .. "16", spot, builder)
    valid(at("MinidoracatKnoxPass_slide1_a6l", "S", 16), square(1300, 99, 0), builder)
    W.unloaded["1300,97,0"] = true
    local unloaded = valid(at("MinidoracatKnoxPass_slide1_a6l", "S", 16), square(1300, 96, 0), builder)
    W.unloaded["1300,97,0"] = nil
    KP.log = klog
    check(unloaded == false and #lines == 2 and string.find(lines[1], "builder: 1300,100 ", 1, true) ~= nil
        and string.find(lines[2], "builder: 1300,100 ", 1, true) ~= nil,
        "伺服器拒絕的 log 寫真正在安全屋裡的那一格（門片落的格，不是擺放格）；門片要落的格沒載入也不給蓋，但不記成安全屋")
    W.houseAt[spot] = nil
    -- 孤兒標記：整座被移走時標記那格沒載入（跨 chunk）收不到它；那格載入時錨點已經沒有這座門就移除，錨點沒載入先留著
    local so = buildModelGate("MinidoracatKnoxPass_slide1_a6r", 0, 6, "N", true, 1300, 110, builder, "R")
    step()
    local omark = so.stow[3].res.object
    local osq, oanchor = omark._square, so.lanes[1]._square
    local okey, akey = osq._x .. "," .. osq._y .. ",0", oanchor._x .. "," .. oanchor._y .. ",0"
    loadSprite(omark)
    step()
    check(present(omark), "標記載入時門還在：留著")
    so.lanes[1]:ToggleDoor(builder)
    loadSprite(omark)
    step()
    check(so.lanes[1]:IsOpen() and present(omark), "標記載入時門開著（車道 1 是開的 sprite）：一樣留著")
    so.lanes[1]:ToggleDoor(builder)
    W.unloaded[okey] = true
    ISDestroyStuffAction.complete({ item = so.lanes[2] })
    step()
    W.unloaded[okey] = nil
    check(gone(so) and present(omark), "大錘敲掉滑動門時標記那格沒載入：門收掉，標記還留在那格")
    W.unloaded[akey] = true
    loadSprite(omark)
    step()
    check(present(omark), "標記載入時錨點那格沒載入：先留著，不誤刪")
    runMs(20000)
    check(present(omark), "錨點那格一直沒載入：隔一陣子重對也不刪")
    W.unloaded[akey] = nil
    runMs(15250)
    check(not present(omark) and #osq._objects == 0,
        "錨點那格後來才載入、已經沒有這座門：不必等標記重新載入，重對時移除孤兒標記")

    -- 拆除與打壞：整座一起移除、帳本刪除、柱面讀頭拿掉；拆除只退被拆那一端的材料
    local pipes = W.dropped["Base.MetalPipe"] or 0
    owner._inv:AddItem("Base.BlowTorch")
    owner._inv:AddItem("Base.WeldingMask")
    res = dismantle(owner, gc.A)
    local got = (W.dropped["Base.MetalPipe"] or 0) - pipes
    check(res.ok == true and gone(gc) and KP.Ledger.get(key) == nil and readersAt(400, 100) == "" and got >= 1 and got <= 4,
        "右鍵拆除大門 A 端門柱：整座移除、帳本刪除、柱面讀頭拿掉，只退一端的材料（每項 1..v）")
    ISDestroyStuffAction.complete({ item = b9.lanes[5] })
    check(gone(b9) and KP.Ledger.get("200,109,0W") == nil, "大錘敲雙桿閘門第 5 片：整座移除、內建讀頭的帳本刪除")
    fire("OnDestroyIsoThumpable", b6.B, nil)
    check(gone(b6) and KP.Ledger.get("101,100,0N") == nil, "雙桿閘門 B 端機箱被打壞：整座移除")
    for k = 1, 9 do ge.lanes[k]._square:transmitRemoveItemFromSquare(ge.lanes[k]) end
    check(present(ge.A) and present(ge.B), "（引擎）門片被打壞只拆門片鏈")
    step()
    check(not present(ge.A) and not present(ge.B) and W.dropped["Base.MetalPipe"] == pipes + got,
        "大門的門片被打壞：下一個 tick 兩端門柱一起移除、不退料")
    clean(from, "模型門")

    -- 動畫補播（SP）：模型掛中間片（KP.hostLane：4 格是第 3 片），靜止時覆寫成區塊起點＋5（關）／＋13（開），
    -- 姿勢是區塊起點＋32（打開）、＋48（關上）
    freshWorld("sp")
    from = #logLines + 1
    local me = newPlayer("me", 301, 103)
    W.locals = { me }
    local rl = buildModelGate("MinidoracatKnoxPass_roll2f_white", 2, 4, "N", false, 300, 100, me).lanes
    local a = rl[3]
    step()
    check(a._smName == "MinidoracatKnoxPass_roll2f_white_133" and rl[1]._smName == nil and rl[2]._smName == nil
        and rl[4]._smName == nil, "SP 建好：只有第 3 片（4 格的中間片）指名靜止模型 128＋5，錨點與其他片不掛")
    check(onLoad("MinidoracatKnoxPass_gate_e_448") ~= nil and onLoad("MinidoracatKnoxPass_gate_e_456") ~= nil
        and onLoad("MinidoracatKnoxPass_gate_e_449") ~= nil and onLoad("MinidoracatKnoxPass_gate_e_457") ~= nil
        and onLoad("MinidoracatKnoxPass_gate_e_450") == nil, "區塊載入收模型門的錨點與中間片（關、開），最後一片不收")
    check(onLoad("MinidoracatKnoxPass_gate_e_448", 6) ~= nil and onLoad("MinidoracatKnoxPass_gate_e_449", 6) ~= nil,
        "SP 兩邊都在：二樓隱形牆的載入對齊（priority 6）不會取代模型掛載與動畫追蹤（priority 5）")
    a:ToggleDoor(me)
    step()
    local function smTime(o) return W.spriteModels[o._smName]._time end
    check(a:isAnimating() and a._smName == "MinidoracatKnoxPass_roll2f_white_160" and smTime(a) < 0.1 and rl[1]._smName == nil,
        "SP 開兩層樓捲門：中間片換成區塊起點＋32 的通道，從關的姿勢起步")
    runMs(1750)
    check(a._smName == "MinidoracatKnoxPass_roll2f_white_160" and math.abs(smTime(a) - 0.4375) < 0.011,
        "1.75 秒：同一個通道、時間 0.4375（1.75／4）")
    a:ToggleDoor(me)
    step()
    check(a._smName == "MinidoracatKnoxPass_roll2f_white_176" and math.abs(smTime(a) - 0.5) < 0.011,
        "2 秒時改成關：放下那組（＋48）的通道，從目前姿勢（0.5）接著往回走")
    runMs(2250)
    check(a._smName == "MinidoracatKnoxPass_roll2f_white_133" and not a:isAnimating(), "走完：換回關的靜止模型、停止 animating")
    a:ToggleDoor(me)
    runMs(4250)
    check(a._smName == "MinidoracatKnoxPass_roll2f_white_141", "開著走完：開的靜止模型（＋13）")
    a:ToggleDoor(me)
    runMs(4250)
    -- 加速（Server.lua mark 在錨點的標記）：靜止時換成同索引的加速版（MinidoracatKnoxPassFast_roll2f_white），補播 2.5 秒
    rl[1]._modData[KP.MARKER_SPEED] = "fast"
    runMs(1000)   -- BarrierAnim 每秒對一次標記
    check(a._smName == "MinidoracatKnoxPassFast_roll2f_white_133", "加速的兩層樓捲門：靜止時換成加速版（關的那張）")
    a:ToggleDoor(me)
    step()
    runMs(1250)
    check(a._smName == "MinidoracatKnoxPass_roll2f_white_160" and math.abs(smTime(a) - 0.5) < 0.011,
        "加速補播 1.25 秒：同一組通道、時間 0.5（1.25／2.5）")
    runMs(1350)
    check(a._smName == "MinidoracatKnoxPassFast_roll2f_white_141" and not a:isAnimating(),
        "2.5 秒走完（正常要 4 秒）：換成加速版（開的那張）")
    -- 滑動門：中間片那格離畫面邊緣兩格以上由中間片畫；否則標記那格在畫面上就由標記畫同一個模型（靜止 ＋7／＋15，滑動中
    -- ＋41 起／＋57 起的通道，自己照時間走），中間片的覆寫清成 nil；標記不在時照舊由中間片畫。
    -- 標記是一般物件，靜止時烤進 chunk 貼圖、改覆寫也不重畫（knoxslide-sp-1123b：一般鏡頭下開著的門扇整片不見）：
    -- 在畫的期間要標成 animating 才每幀畫（FBORenderCell.java:1762、:1928），接手與交回都把那個 chunk 標髒
    me._x, me._y = 505, 103
    local sg = buildModelGate("MinidoracatKnoxPass_slide1_a6l", 0, 6, "N", true, 500, 100, me, "L")
    local host, mark, SL = sg.lanes[4], sg.stow[3].res.object, "MinidoracatKnoxPass_slide1_a6l_"
    local hsq, msq = host._square, mark._square
    step()
    check(host._smName == SL .. "5" and mark._smName == nil and not mark:isAnimating(), "滑動門關著、整座在畫面上：中間片（第 4 片）畫，標記不畫")
    local inv = W.invalidated
    hsq._off = true
    step()
    check(host._smName == nil and mark._smName == SL .. "7" and mark:isAnimating() and W.invalidated > inv,
        "中間片那格出畫面：標記畫關的靜止模型（＋7）、標成 animating 並重畫它的 chunk，中間片不畫")
    host:ToggleDoor(me)
    step()
    check(host._smName == nil and mark._smName == SL .. "41" and smTime(mark) < 0.1, "這時打開：標記走自己的通道（＋41），從關的姿勢起步")
    runMs(2000)
    check(mark._smName == SL .. "41" and math.abs(smTime(mark) - 0.5) < 0.011, "2 秒：標記的通道走到 0.5")
    hsq._off = nil
    step()
    check(host._smName == SL .. "32" and math.abs(smTime(host) - 0.5625) < 0.011 and mark._smName == nil and not mark:isAnimating(),
        "滑到一半中間片回到畫面：交回中間片的通道（同一個進度），標記不畫、清掉 animating")
    square(hsq._x + 2, hsq._y - 2, 0)._off = true
    step()
    check(host._smName == nil and mark._smName == SL .. "41" and math.abs(smTime(mark) - 0.625) < 0.011,
        "中間片離畫面邊緣不到兩格：先換給標記（等它真的出畫面才換會空一幀）")
    runMs(2250)
    check(host._smName == nil and mark._smName == SL .. "15" and not host:isAnimating() and mark:isAnimating(),
        "開著走完：標記畫開的靜止模型（＋15）")
    msq._off = true
    step()
    check(host._smName == SL .. "13" and mark._smName == nil, "兩格都不在畫面上：留給中間片")
    msq._off = nil
    host:ToggleDoor(me)
    step()
    runMs(1000)
    check(host._smName == nil and mark._smName == SL .. "57" and math.abs(smTime(mark) - 0.75) < 0.011,
        "關上：標記走關上那組通道（＋57），1 秒時 0.75")
    runMs(3250)
    check(host._smName == nil and mark._smName == SL .. "7" and not host:isAnimating(), "關好：標記畫關的靜止模型")
    sg.lanes[1]._modData[KP.MARKER_SPEED] = "fast"
    runMs(1000)
    host:ToggleDoor(me)
    step()
    runMs(1250)
    check(mark._smName == SL .. "41" and math.abs(smTime(mark) - 0.5) < 0.011, "加速的滑動門：標記的通道 1.25 秒走到 0.5（2.5 秒走完）")
    runMs(1350)
    check(mark._smName == SL .. "15", "加速的門走完：標記的靜止模型不分速度（它不播 clip）")
    mark._square:transmitRemoveItemFromSquare(mark)
    runMs(1000)
    check(host._smName == "MinidoracatKnoxPassFast_slide1_a6l_13", "標記被移走：每秒巡到，交回中間片畫（它那格不在畫面上也一樣）")
    -- MP：中間片有模型時收到開關同步，引擎在它身上播原生 clip（沒有 s.start）；標記照自己的時間走，隨時可以接手
    sg = buildModelGate("MinidoracatKnoxPass_slide1_a6l", 0, 6, "N", true, 500, 110, me, "L")
    host, mark = sg.lanes[4], sg.stow[3].res.object
    step()
    host:ToggleDoor(me)
    host:setAnimating(true)
    step()
    check(host._smName == SL .. "13" and mark._smName == nil, "MP 收到開門同步、中間片在畫面上：引擎播原生 clip，中間片換成開的靜止模型，不走通道")
    runMs(1000)
    host._square._off = true
    step()
    check(host._smName == nil and mark._smName == SL .. "41" and math.abs(smTime(mark) - 0.3125) < 0.011,
        "原生 clip 播到一半中間片出畫面：標記照自己的時間接著畫（1.25 秒 0.3125）")
    host._square._off = nil
    step()
    check(host._smName == SL .. "13" and mark._smName == nil, "回到畫面：中間片換回覆寫（引擎的 clip 還在它身上）")
    host:setAnimating(false)   -- 引擎播完（IsoObjectAnimations.java:76-78）
    runMs(3250)
    -- MP 收到關門同步時標記正在畫、中間片沒有模型：引擎的 PlayAnimation 取不到模型，clip 沒播、只 setAnimating(true)
    -- （IsoDoor.java:1471-1478；knoxslide-mp-1123b 實測門扇直接跳到關好、animating 卡住）。不能當成引擎在播：由通道補播
    host._square._off = true
    step()
    host:ToggleDoor(me)
    host:setAnimating(true)
    step()
    check(host._smName == nil and mark._smName == SL .. "57", "標記在畫時收到關門同步（中間片沒有模型、引擎沒播）：標記走關上的通道")
    host._square._off = nil
    step()
    check(host._smName == SL .. "48" and mark._smName == nil, "這時中間片回到畫面：由中間片的通道補播，不直接跳到關好")
    runMs(4250)
    check(host._smName == SL .. "5" and not host:isAnimating(), "補播走完：關的靜止模型，清掉引擎留下的 animating")
    -- 動畫途中擁有者改成加速：這一次照開關當下的時長走完，下一次開關才換（不然中間片與標記各照各的時長，換手時門扇會跳）
    host:ToggleDoor(me)
    step()
    runMs(1000)
    sg.lanes[1]._modData[KP.MARKER_SPEED] = "fast"
    runMs(1000)
    check(host._smName == SL .. "32" and math.abs(smTime(host) - 0.5) < 0.011, "打開 1 秒時改成加速：2 秒時還是 0.5（照原本的 4 秒），不跳到 0.8")
    host._square._off = true
    step()
    check(mark._smName == SL .. "41" and math.abs(smTime(mark) - 0.5625) < 0.011, "這時換給標記畫：同一個進度（再過一個 tick 0.5625）")
    host._square._off = nil
    runMs(2250)
    check(host._smName == "MinidoracatKnoxPassFast_slide1_a6l_13" and not host:isAnimating(), "走完：開的靜止模型換成加速版")
    host:ToggleDoor(me)
    step()
    runMs(1250)
    check(host._smName == SL .. "48" and math.abs(smTime(host) - 0.5) < 0.011, "下一次開關才用新的速度：1.25 秒走到一半")
    runMs(1350)
    -- MP：開關同步與擁有者改速落在同一個每秒巡檢的 tick：引擎的原生 clip 是用改速前掛著的模型起播的，這一次照原本的
    -- 4 秒鎖（先改速再鎖的話標記照 2.5 秒追一個 4 秒的 clip，換手時門扇會跳）。巡檢落在哪個 tick 從外面看不到，四個相位都跑
    sg.lanes[1]._modData[KP.MARKER_SPEED] = nil   -- 上一段留著加速
    runMs(1000)
    for _ = 1, 4 do
        sg.lanes[1]._modData[KP.MARKER_SPEED] = "fast"
        host:ToggleDoor(me)
        host:setAnimating(true)
        step()
        runMs(750)
        host._square._off = true
        step()
        check(math.abs(smTime(mark) - 0.25) < 0.011, "開門同步與改速同一個 tick：1 秒時標記在 0.25（照 4 秒），不是 0.4")
        host._square._off = nil
        host:setAnimating(false)
        runMs(3250)
        sg.lanes[1]._modData[KP.MARKER_SPEED] = nil
        runMs(1000)
        host:ToggleDoor(me)
        host:setAnimating(true)
        step()
        host:setAnimating(false)
        runMs(4500)   -- 一輪 41 個 tick：下一輪的相位往後一格
    end
    -- 標記那個 chunk 卸載後，引擎把同一個 Java 物件配給別的地圖物件（換了格子與 sprite，getObjectIndex 又有效）：
    -- 快取的參照不是我們的標記了，不能在它身上設模型或 animating，也不能拿它的格子決定誰畫（中間片不在畫面上、那個
    -- 物件的新格子在畫面上時，會把中間片藏起來，門扇整片不見）。重用後第一個 tick 就要對；四個相位都跑（同上）
    local stray, home, markSprite = square(900, 900, 0), mark._square, mark._spriteObj
    local hostDraws = true
    for k = 1, 4 do
        local busy = k % 2 == 0   -- 新主人自己在不在播動畫都不關我們的事
        home:transmitRemoveItemFromSquare(mark)
        mark._spriteObj, mark._smName, mark._animating = getSprite("vegetation_foliage_01_0"), nil, busy
        stray:AddTileObject(mark)
        host._square._off = true
        step()
        hostDraws = hostDraws and mark:getObjectIndex() == 0 and mark._smName == nil and mark:isAnimating() == busy
            and host._smName == SL .. "5"
        host._square._off = nil
        stray:transmitRemoveItemFromSquare(mark)
        mark._spriteObj = markSprite
        home:AddTileObject(mark)
        runMs(1000)   -- 巡檢重新找到標記；一輪 5 個 tick，相位往後一格
    end
    check(hostDraws, "標記的物件被引擎重用到別格：當下那個 tick 就不碰它（不設模型、不動它的 animating），門扇留給中間片畫")
    -- 標記正在畫的時候那個 chunk 被卸載：物件離開格子進回收池，引擎不清 animating（IsoObject.reset），要趁丟掉參照時清
    host._square._off = true
    step()
    local drawing = mark:isAnimating()
    home:transmitRemoveItemFromSquare(mark)
    step()
    check(drawing and mark._square == nil and not mark:isAnimating(),
        "標記正在畫時被引擎收走（不在任何格上）：丟掉參照前把它的 animating 清掉，不帶進回收池")
    host._square._off = nil
    home:AddTileObject(mark)
    runMs(1000)
    clean(from, "模型門動畫（SP）")

    -- MP client：寬門跨 chunk、片的載入順序不定；舊版存檔的門（錨點帶覆寫、中間片沒有）
    freshWorld("client")
    from = #logLines + 1
    local viewer = newPlayer("viewer", 205, 103)
    W.locals = { viewer }
    local ts, base = "MinidoracatKnoxPass_barrier2", 2 * 64   -- 雙桿閘門 9 格 N（區塊 2）
    -- 建造逐格檢查在客戶端每一格都查安全屋（原版只查游標原點那格）：別人的安全屋裡的格子不給蓋；S／E 向的車道門片與
    -- 兩層樓門兩端的二樓牆落在下一列／下一行，那一格也查；自己是成員放行；分割畫面只看正在蓋的那位
    W.houses[1] = { owner = "neighbor", members = {} }
    local theirs, SLT, SLT2 = square(250, 100, 0), "MinidoracatKnoxPass_slide1_a6l", "MinidoracatKnoxPass_slide2_a6l"
    W.houseAt[theirs] = W.houses[1]
    check(valid(ts .. "_16", theirs, 0) == false and valid(ts .. "_3", theirs, 0) == false
        and valid("MinidoracatKnoxPass_barrier_160", theirs, 0) == false and valid(SL .. "25", theirs, 0) == false
        and valid(ts .. "_16", square(251, 100, 0), 0) == true,
        "MP 客戶端：別人的安全屋裡的每一格（車道、兩端、收納段、單臂閘門）都不給蓋，隔壁格可以")
    check(valid(at(SLT, "S", 16), square(250, 99, 0), 0) == false and valid(at(SLT, "E", 16), square(249, 100, 0), 0) == false
        and valid(at(SLT, "N", 16), square(250, 99, 0), 0) == true,
        "S／E 向：車道擺放格在外面、門片落的下一列／下一行在別人的安全屋裡 → 不給蓋")
    check(valid(at(SLT, "S", 25), square(250, 99, 0), 0) == true and valid(at(SLT, "S", 3), square(250, 99, 0), 0) == true
        and valid("MinidoracatKnoxPass_barrier_86", square(250, 99, 0), 0) == true,
        "S 向一層樓的兩端、收納段、單臂閘門的機箱只佔擺放格：下一列是別人的安全屋照樣能蓋")
    check(valid(at(SLT2, "S", 3), square(250, 99, 0), 0) == false and valid(at(SLT2, "S", 25), square(250, 99, 0), 0) == true,
        "S 向兩層樓門的一端：二樓隱形牆落在下一列，那一格在別人的安全屋裡 → 不給蓋；收納段不放牆，可以")
    check(valid(at(SLT, "S", 16), theirs, 0) == false,
        "S 向車道的擺放格在別人的安全屋裡、門片落的下一列在外面：照樣不給蓋（兩格都查）")
    W.unloaded["250,100,1"], W.unloaded["251,100,1"], W.unloaded["252,100,1"], W.unloaded["252,100,0"] = true, true, true, true
    check(valid(at(SLT, "S", 16), square(250, 99, 1), 0) == false and valid(at(SLT, "S", 16), square(251, 99, 1), 0) == true
        and valid(at(SLT, "S", 16), square(252, 99, 1), 0) == false,
        "樓上的 S 向車道：門片落的那格在那一層還沒有格子 → 看地面那層（安全屋只看 x、y）：在別人的安全屋裡不給蓋，不在就可以；"
        .. "連地面那層都沒載入，查不了就不給蓋")
    W.unloaded["250,100,1"], W.unloaded["251,100,1"], W.unloaded["252,100,1"], W.unloaded["252,100,0"] = nil, nil, nil, nil
    local guest = setmetatable({ _name = "guest", _num = 1 }, getmetatable(viewer))
    W.houses[1].members.viewer = true
    W.locals = { viewer, guest }
    check(not valid(ts .. "_16", square(251, 100, 0), 1) and valid(SL .. "25", square(251, 100, 0), 1),
        "MP 副玩家在安全屋外不能蓋內建讀頭，但能蓋一般門")
    check(valid(ts .. "_16", theirs, 0) and valid(SL .. "25", theirs, 0) and not valid(SL .. "25", theirs, 1),
        "一般門按施工玩家的安全屋資格判定：主玩家是成員能蓋，副玩家不是成員不能蓋")
    W.houses[1].members.viewer = nil
    W.locals = { viewer }
    W.houseAt[theirs] = nil
    local function piece(k, x)
        local d = IsoDoor.new(nil, nil, getSprite(ts .. "_" .. (base + (k == 1 and 0 or k == 9 and 2 or 1))), true)
        d._locked, d._lockedByKey = false, false
        square(x + k - 1, 100, 0):AddSpecialObject(d)
        return d
    end
    local cb = onLoad(ts .. "_" .. base)
    local g = {}
    for k = 1, 4 do g[k] = piece(k, 201) end   -- 第 5 片起在下一個 chunk，還沒載入
    g[1]._smName = "MinidoracatKnoxPassFast_barrier2_128"   -- 0.10.0 的 SP 存檔：加速版覆寫留在錨點
    cb(g[1])
    check(g[1]._smName == nil, "錨點先載入：清掉舊版留在錨點的覆寫（現在錨點沒有模型）")
    for k = 5, 9 do g[k] = piece(k, 201) end
    check(g[5]._smName == nil, "中間片的格子剛載入、還沒收到回呼：還沒指名")
    runMs(1000)
    check(g[5]._smName == ts .. "_" .. (base + 5) and g[4]._smName == nil and g[6]._smName == nil,
        "每秒重找：第 5 片（9 格的中間片）指名靜止模型 128＋5，其他中間片不掛")
    -- 中間片那個 chunk 卸載後重新載入（新的物件、沒有覆寫；客戶端收到的區塊資料不帶本機覆寫）
    square(205, 100, 0):transmitRemoveItemFromSquare(g[5])
    runMs(1000)
    local g5 = piece(5, 201)
    loadSprite(g5)
    check(g5._smName == ts .. "_" .. (base + 5), "中間片重新載入：載入回呼直接找回錨點、重新指名")
    -- 反過來：中間片先載入、錨點後到
    local h = {}
    for k = 2, 9 do h[k] = piece(k, 301) end
    loadSprite(h[5])
    check(h[5]._smName == nil, "中間片先載入、錨點那格還沒到：找不到錨點就先不掛")
    h[1] = piece(1, 301)
    loadSprite(h[1])
    check(h[5]._smName == ts .. "_" .. (base + 5), "錨點載入：沿鏈找到第 5 片並指名")
    h[1]:ToggleDoor(viewer)
    h[5]:setAnimating(true)   -- 伺服器從第 5 片同步：引擎照它當下的覆寫播原生 clip
    step()
    check(h[5]._smName == ts .. "_" .. (base + 13) and h[5]:isAnimating(),
        "原生 clip 播放中不插手補播，只把覆寫換成開的靜止模型（＋13，綠燈貼圖）")
    -- 跨 chunk 漏掉的同步：中間片（封包對象）已開，錨點側的片停在舊的關；鏈上一片載入時對齊，只改本機、不送封包
    -- 中間片還沒指名覆寫時收到同步：PlayAnimation 取不到模型只 setAnimating(true)（D:1471-1478），第一次追蹤時清掉
    viewer._x, viewer._y = 405, 103   -- 站到這座門邊（FAR 範圍內），前兩座就出了範圍
    local k = {}
    for i = 2, 9 do k[i] = piece(i, 401) end
    for i = 5, 9 do k[i]._open = true end
    k[5]:setAnimating(true)
    k[1] = piece(1, 401)
    local syncs = #(W.syncLog or {})
    W.pathChanged = {}
    loadSprite(k[1])
    local aligned = true
    for i = 1, 9 do aligned = aligned and k[i]:IsOpen() end
    check(aligned and #(W.syncLog or {}) == syncs, "錨點側停在舊的關、中間片已開：載入時整條對齊成開，沒有送任何同步")
    local notified = true
    for i = 1, 4 do notified = notified and W.pathChanged[k[i]._square] == true end
    check(notified and not W.pathChanged[k[5]._square],
        "對齊改到的片（第 1–4 片）都呼叫 setSquareChanged 通知尋路（PolygonalMap2.squareChanged），沒改的中間片不呼叫")
    check(not k[5]:isAnimating() and k[5]._smName == ts .. "_" .. (base + 13),
        "中間片沒模型時收到同步留下的 animating 旗標：第一次追蹤時清掉，掛開的靜止模型")
    k[9]._open = false   -- 尾端那片在第三個 chunk，晚到又漏了同步
    runMs(1000)
    check(k[9]:IsOpen() and #(W.syncLog or {}) == syncs, "每秒對齊：晚載入的尾端片也對齊成開，沒有送同步")
    -- 分割畫面：第一位玩家在 120 格外、第二位在門邊，照樣追蹤（手關時中間片換成補播通道，不停在開的靜止模型）
    local far = newPlayer("far", 401 + 200, 103)
    W.locals = { far, viewer }
    runMs(1000)
    k[1]:ToggleDoor(viewer)
    step()
    check(not k[5]:IsOpen() and k[5]._smName ~= ts .. "_" .. (base + 13) and k[5]._smName ~= ts .. "_" .. (base + 5),
        "分割畫面第二位玩家在門邊：追蹤不被清掉，手關時中間片走補播通道（" .. tostring(k[5]._smName) .. "）")
    W.locals = { viewer }
    clean(from, "模型門掛載（MP client）")
end

-- 右鍵 Knox Pass「拆除整座閘門／大門」（Server.lua H.dismantle、Barrier.lua B.dismantle、Core.lua KP.dismantleTool；2026-11-09 計畫）：
-- 裝了讀頭只限擁有者與管理員、沒裝的不在別人的安全屋即可；工具照種類（閘門螺絲起子、木門鎚子、其他焊槍＋面罩，焊槍扣一格）；
-- 站在那一端 2 格內、不在車上；整座連讀頭模型、帳本一起清；有兩端的退那一端的 buildMaterials、兩層樓捲門照 KP.ROLL2F_REFUND，每項 1..v
local function scenarioDismantle()
    out("情境：右鍵拆除整座閘門與大門")
    freshWorld()
    local from = #logLines + 1
    local owner = newPlayer("owner", 201, 103)
    local function between(t, lo, hi) local k = W.dropped[t] or 0; return k >= lo and k <= hi end
    local function noDrops() return next(W.dropped) == nil end
    local function readersIn(x1, y1, x2, y2)
        local k = 0
        for x = x1, x2 do for y = y1, y2 do
            for _, o in ipairs(square(x, y, 0)._objects) do if KP.readerCode(o) then k = k + 1 end end
        end end
        return k
    end
    check(KP.ROLL2F_REFUND[3]["Base.SheetMetal"] == 8 and KP.ROLL2F_REFUND[4]["Base.Hinge"] == 10
        and KP.ROLL2F_REFUND[9]["Base.MetalPipe"] == 24, "兩層樓捲門退料表＝同寬一層樓捲門配方 ×2（產生器寫）")

    -- 1. 單臂閘門（內建讀頭）：只有擁有者與管理員；被拒的什麼都不動、不退料
    local n = buildBarrier(200, 100, "N", owner)
    step()
    local key = "201,100,0N"
    KP.Ledger.get(key).co = { comgr = true }
    local comgr, stranger = newPlayer("comgr", 201, 103), newPlayer("stranger", 201, 103)
    check(dismantle(comgr, n[6]).why == "OwnerOnly" and dismantle(stranger, n[6]).why == "OwnerOnly",
        "裝了讀頭：共同管理者、陌生人都回 OwnerOnly")
    local sd = owner._inv:getFirstTypeRecurse("Base.Screwdriver")
    owner._inv:DoRemoveItem(sd)
    check(dismantle(owner, n[6]).why == "NeedScrewdriver", "擁有者沒帶螺絲起子：NeedScrewdriver")
    owner._inv:AddItem(sd)
    check(dismantle(owner, n[6], false).why == "DismantleTooFar", "站在 3 格外：DismantleTooFar")
    seat(owner, makeVehicle(50.5, 50.5))
    check(dismantle(owner, n[6]).why == "InVehicle", "坐在車上：InVehicle")
    unseat(owner)
    check(dismantle(owner, n[1]).why == "NoGate", "點車道送來的不是一端：NoGate（客戶端一律送那一端）")
    check(cmd(owner, "dismantle", { x = "200", y = 100, z = 0 }).why == "BadArgs", "座標不是整數：BadArgs")
    check(present(n[6]) and present(n[0]) and present(n[2]) and KP.Ledger.get(key) ~= nil and noDrops(),
        "上面被拒的：閘門、帳本都在，沒有退料")
    local admin = newPlayer("admin", 201, 103, { caps = { CanSetupSafehouses = true } })
    check(dismantle(admin, n[6]).ok == true and not present(n[6]) and not present(n[0]) and not present(n[2])
        and KP.Ledger.get(key) == nil and W.dropped[KIT] == 1 and logHas("gate dismantled key=" .. key, from),
        "管理員可以拆：整座移除、帳本刪除、退一個組件")

    -- 2. 雙桿閘門（內建讀頭，螺絲起子）：拆 B 端，退 B 端的 buildMaterials（每項 1..v）
    W.dropped = {}
    local b6 = buildModelGate("MinidoracatKnoxPass_barrier2", 0, 6, "N", true, 100, 200, owner)
    step()
    -- 原版的兩條拆解路對模型門的兩端也拒絕（門柱記著整座的材料）：不呼叫原函式、不掉料
    local c1, c2 = ISDismantleAction.calls, ISThumpableSpriteProps.calls
    ISThumpableSpriteProps.scrapObjectViaCursor({ object = b6.A }, stranger)
    check(ISDismantleAction.complete({ thumpable = b6.B, character = stranger }) == false and ISDismantleAction.calls == c1
        and ISThumpableSpriteProps.calls == c2 and next(W.dropped) == nil and present(b6.A) and present(b6.B),
        "原版的兩條拆解路對雙桿閘門兩端：拒絕、不掉料，門還在")
    check(dismantle(owner, b6.B).ok == true and not present(b6.A) and not present(b6.lanes[1]) and not present(b6.lanes[6])
        and KP.Ledger.get("101,200,0N") == nil and between("Base.MetalPipe", 1, 4) and W.dropSq == square(107, 200, 0),
        "雙桿閘門拆 B 端：整座移除、內建讀頭帳本刪除，鐵管退 1..4 落在 B 端那格")

    -- 3. 兩層樓大門（鐵欄杆，沒裝讀頭）：不在別人的安全屋就能拆；焊槍要有一格、要有面罩，拆完扣一格
    W.dropped = {}
    local gc = buildModelGate("MinidoracatKnoxPass_gate_c", 2, 6, "S", true, 400, 100, owner)
    step()
    local torch = stranger._inv:AddItem("Base.BlowTorch")
    check(dismantle(stranger, gc.A).why == "NeedTorch", "金屬大門只有焊槍沒有面罩：NeedTorch")
    stranger._inv:AddItem("Base.WeldingMask")
    torch:setCurrentUsesFloat(0)
    check(dismantle(stranger, gc.A).why == "NeedTorch", "焊槍沒燃料：NeedTorch")
    torch:setCurrentUsesFloat(1)
    W.safehouse[square(400, 100, 0)] = { someoneElse = true }
    check(dismantle(stranger, gc.A).why == "Safehouse" and present(gc.A) and noDrops(), "沒裝讀頭但在別人的安全屋裡：Safehouse")
    W.safehouse[square(400, 100, 0)] = nil
    W.safehouse[gc.lanes[3]:getSquare()] = { someoneElse = true }
    check(dismantle(stranger, gc.A).why == "Safehouse" and present(gc.A) and present(gc.lanes[3]) and noDrops()
        and torch:getCurrentUses() == 10, "沒裝讀頭、點的那一端能互動，但門跨進別人的安全屋：Safehouse，焊槍不扣")
    W.safehouse[gc.lanes[3]:getSquare()] = nil
    -- S 向 A 端的二樓隱形牆在門線那一列（擺放格＋GATE_DOOR.S），不在任何一片的格子上；拆除下一個 tick 會跟著收它
    local d = KP.GATE_DOOR.S
    local wallSq = square(400 + d[1], 100 + d[2], 0)
    W.safehouse[wallSq] = { someoneElse = true }
    check(wallSq ~= gc.A:getSquare() and wallSq ~= gc.lanes[1]:getSquare()
        and dismantle(stranger, gc.A).why == "Safehouse" and present(gc.A) and noDrops() and torch:getCurrentUses() == 10,
        "只有 A 端的二樓隱形牆那格在別人的安全屋：Safehouse，門與焊槍都不動")
    W.safehouse[wallSq] = nil
    check(dismantle(stranger, gc.A).ok == true and not present(gc.A) and not present(gc.B) and not present(gc.lanes[3])
        and torch:getCurrentUses() == 9 and between("Base.MetalPipe", 1, 4),
        "沒裝讀頭：誰都能拆（焊槍＋面罩），整座移除、焊槍扣一格、退 1..4")

    -- 4. 牧場木門要鎚子（並測 E3：沒有讀頭時帶 bare=true 照拆）
    local gd = buildModelGate("MinidoracatKnoxPass_gate_d", 0, 6, "N", true, 500, 100, owner)
    step()
    check(dismantle(stranger, gd.B).why == "NeedHammer", "木門帶著焊槍也不行：NeedHammer")
    stranger._inv:AddItem("Base.Hammer")
    check(dismantle(stranger, gd.B).ok == true and not present(gd.A) and torch:getCurrentUses() == 9, "帶鎚子拆木門：不扣焊槍")
    local gdBare = buildModelGate("MinidoracatKnoxPass_gate_d", 0, 6, "N", true, 520, 100, owner)
    step()
    check(dismantle(stranger, gdBare.B, true, nil, true).ok == true and not present(gdBare.A),
        "E3 H.dismantle：沒有讀頭時帶 bare=true 照拆")

    -- 5. 兩層樓捲門（裝了讀頭）：點任一片整條鏈移除、門柱讀頭與帳本一起清，照 KP.ROLL2F_REFUND[4] 每項 1..10
    W.dropped = {}
    local rf = buildModelGate("MinidoracatKnoxPass_roll2f_green", 2, 4, "N", false, 300, 100, owner)
    step()
    -- E3：先查 summary 回 NoReader，之後裝上讀頭並登記，bare=true 拆除須回 PassesChanged 且帳本與門保留
    local preKey = KP.Gates.key(rf.lanes[1])
    check(cmd(owner, "summary", { key = preKey }).why == "NoReader", "E3（前置）裝讀頭前 summary 回 NoReader")
    owner._x, owner._y = 302.5, 101.5
    local res = cmd(owner, "install", { x = 302, y = 100, z = 0, index = rf.lanes[3]:getObjectIndex(),
        itemId = owner._inv:AddItem(READER):getID() })
    local rkey = res.key
    check(res.ok == true and readersIn(298, 98, 306, 102) == 1, "兩層樓捲門裝讀頭：門柱上有讀頭模型")
    check(dismantle(stranger, rf.lanes[3]).why == "OwnerOnly" and present(rf.lanes[1]), "裝了讀頭的捲門：陌生人 OwnerOnly")
    owner._inv:AddItem("Base.BlowTorch")
    owner._inv:AddItem("Base.WeldingMask")
    W.safehouse[rf.lanes[2]:getSquare()] = { someoneElse = true }
    check(dismantle(owner, rf.lanes[3]).why == "Safehouse" and present(rf.lanes[2]) and KP.Ledger.get(rkey) ~= nil,
        "裝了讀頭也照查：擁有者拆跨進別人安全屋的捲門 → Safehouse（裝讀頭只查點到的那一格）")
    W.safehouse[rf.lanes[2]:getSquare()] = nil
    -- A4／E3／E11：expect 與 bare 核對（非擁有者與共同管理者先回 OwnerOnly 不洩漏登記數；不符時中止、不扣焊槍、帳本保留；相符時照拆）
    local rfRec = KP.Ledger.get(rkey)
    KP.Ledger.addTag(rkey, rfRec, 991001, { serial = "a" })
    rfRec.co = { comgr = true }
    comgr._inv:AddItem("Base.BlowTorch")
    comgr._inv:AddItem("Base.WeldingMask")
    local comgrTorch = comgr._inv:getFirstTypeRecurse("Base.BlowTorch")
    local comgrTorchUses = comgrTorch:getCurrentUses()
    local strangerTorchUses = torch:getCurrentUses()
    check(dismantle(comgr, rf.lanes[3], true, 999).why == "OwnerOnly"
        and dismantle(comgr, rf.lanes[3], true, 1).why == "OwnerOnly"
        and dismantle(comgr, rf.lanes[3], true, nil, true).why == "OwnerOnly"
        and comgrTorch:getCurrentUses() == comgrTorchUses,
        "E11 H.dismantle：共同管理者帶 expect／bare 仍回 OwnerOnly，不回 PassesChanged 洩漏登記數")
    check(dismantle(stranger, rf.lanes[3], true, 999).why == "OwnerOnly"
        and dismantle(stranger, rf.lanes[3], true, 1).why == "OwnerOnly"
        and dismantle(stranger, rf.lanes[3], true, nil, true).why == "OwnerOnly"
        and torch:getCurrentUses() == strangerTorchUses and present(rf.lanes[1]) and KP.Ledger.get(rkey) ~= nil,
        "E11 H.dismantle：非擁有者帶 expect／bare 仍回 OwnerOnly，不回 PassesChanged 洩漏登記數")
    local rfTorch = owner._inv:getFirstTypeRecurse("Base.BlowTorch")
    local rfTorchUses = rfTorch:getCurrentUses()
    check(dismantle(owner, rf.lanes[3], true, nil, "yes").why == "BadArgs" and KP.Ledger.get(rkey) ~= nil,
        "E3 H.dismantle：bare 非布林回 BadArgs、帳本保留")
    check(dismantle(owner, rf.lanes[3], true, nil, true).why == "PassesChanged"
        and present(rf.lanes[1]) and KP.Ledger.get(rkey) ~= nil and rfTorch:getCurrentUses() == rfTorchUses and noDrops(),
        "E3 H.dismantle：summary 回 NoReader 後裝讀頭並登記，bare=true 拆除回 PassesChanged、門與帳本保留、焊槍不扣")
    check(dismantle(owner, rf.lanes[3], true, -1).why == "BadArgs" and KP.Ledger.get(rkey) ~= nil,
        "A4 H.dismantle：expect 為負數回 BadArgs、帳本保留")
    check(dismantle(owner, rf.lanes[3], true, 0).why == "PassesChanged"
        and present(rf.lanes[1]) and KP.Ledger.get(rkey) ~= nil and rfTorch:getCurrentUses() == rfTorchUses and noDrops(),
        "A4 H.dismantle：expect 不符回 PassesChanged、門與帳本保留、焊槍不扣")
    check(dismantle(owner, rf.lanes[3], true, 1).ok == true and not present(rf.lanes[1]) and not present(rf.lanes[2])
        and not present(rf.lanes[4]) and KP.Ledger.get(rkey) == nil and readersIn(298, 98, 306, 102) == 0
        and W.dropSq == square(302, 100, 0), "擁有者拆兩層樓捲門第 3 片（expect 相符）：整條鏈移除、讀頭模型與帳本一起清、退料落在那一片")
    check(between("Base.SheetMetal", 1, 10) and between("Base.MetalPipe", 1, 10) and between("Base.Hinge", 1, 10)
        and W.dropped[KIT] == nil and W.dropped[READER] == 1,
        "兩層樓捲門照表退料：金屬片、鐵管、門鉸鏈各 1..10，另外裝上去的讀頭退回 1 個")
    clean(from, "右鍵拆除")
end

-- 二樓隱形牆（Barrier.lua upperSpot／placeUpper）：兩層樓捲門與兩層樓大門每片車道與每一端的門線格（擺放格＋GATE_DOOR）
-- 上一層一道看不見的牆，N／S 向 N 邊、W／E 向 W 邊，索引＝2×看得穿＋北邊；雙桿閘門沒有。那條邊已經有牆就不放。
-- 拆門下一個 tick 收；chunk 載入時補放更新前蓋的門、收孤兒
local function scenarioUpperWall()
    out("情境：兩層樓的門的二樓隱形牆")
    freshWorld()
    local from = #logLines + 1
    local builder = newPlayer("builder", 104, 103)
    local function walls(x1, y1, x2, y2)   -- 範圍內 z=1 的隱形牆："x,y:索引"，x 外層、y 內層
        local list = {}
        for x = x1, x2 do
            for y = y1, y2 do
                for _, o in ipairs(square(x, y, 1)._objects) do
                    local n = KP.upperWall(o)
                    if n then list[#list + 1] = x .. "," .. y .. ":" .. n end
                end
            end
        end
        return table.concat(list, " ")
    end
    local function line(x1, y1, x2, y2, n)   -- 範圍內每格一道索引 n
        local list = {}
        for x = x1, x2 do for y = y1, y2 do list[#list + 1] = x .. "," .. y .. ":" .. n end end
        return table.concat(list, " ")
    end
    local function pieces(g)
        local list = { g.A, g.B }
        for _, p in pairs(g.lanes) do list[#list + 1] = p end
        return list
    end

    -- 1. 建造時放：位置、邊、看不看得穿
    local rf = buildModelGate("MinidoracatKnoxPass_roll2f_green", 2, 4, "N", false, 300, 100, builder)
    check(walls(298, 98, 306, 102) == line(300, 100, 303, 100, 1), "兩層樓捲門 4 格 N：四片車道上一層各一道 N 邊、擋視線（索引 1）")
    local gc = buildModelGate("MinidoracatKnoxPass_gate_c", 2, 6, "S", true, 400, 100, builder)
    check(walls(398, 98, 409, 103) == line(400, 101, 407, 101, 3),
        "兩層樓大門 6 格 S、鐵欄杆：兩端與六片都在門線那列（擺放列的下一列），N 邊、視線穿過（索引 3）")
    local ge = buildModelGate("MinidoracatKnoxPass_gate_e", 7, 9, "E", true, 500, 100, builder)
    check(walls(498, 98, 503, 112) == line(501, 100, 501, 110, 0), "兩層樓大門 9 格 E：門線那行（擺放行的東邊一行）11 道 W 邊（索引 0）")
    buildModelGate("MinidoracatKnoxPass_barrier2", 0, 6, "N", true, 600, 100, builder)
    check(walls(598, 98, 609, 102) == "", "雙桿閘門不是兩層樓：不放")
    buildModelGate("MinidoracatKnoxPass_slide2_c6r", 2, 6, "S", true, 1300, 100, builder, "R")
    check(walls(1298, 98, 1315, 103) == line(1306, 101, 1313, 101, 3),
        "兩層樓滑動門 6 格 S 右收、鐵欄杆：兩端與六片各一道（視線穿過，索引 3），收納段那六格不放")
    buildModelGate("MinidoracatKnoxPass_slide2_b34l", 5, 4, "W", true, 1400, 100, builder, "L")
    check(walls(1398, 98, 1402, 112) == line(1400, 100, 1400, 105, 0), "兩層樓滑動門 4 格 W 左收、鋼板：兩端與四片共六道 W 邊、擋視線（索引 0）")
    buildModelGate("MinidoracatKnoxPass_slide1_a6l", 0, 6, "N", true, 1500, 100, builder, "L")
    check(walls(1498, 98, 1515, 102) == "", "一層樓滑動門不是兩層樓：不放")
    local mine = IsoObject.new(nil, nil, "walls_exterior_wooden_01_24")
    mine._flags = { cutW = true }
    square(700, 103, 1):AddTileObject(mine)
    local ga = buildModelGate("MinidoracatKnoxPass_gate_a", 1, 6, "W", true, 700, 100, builder)
    check(walls(698, 98, 702, 109) == line(700, 100, 700, 102, 2) .. " " .. line(700, 104, 700, 107, 2) and present(mine),
        "那條邊已經有牆（玩家自己蓋的）：那格不放、牆照留；其他格照放（鐵網看得穿，索引 2）")
    buildModelGate("MinidoracatKnoxPass_gate_agreen", 0, 6, "N", true, 1200, 100, builder)
    check(walls(1198, 98, 1209, 102) == line(1200, 100, 1207, 100, 3), "上色款（墨綠鐵網）照 A 看得穿：N 向八道、視線穿過（索引 3）")
    step()
    check(walls(298, 98, 306, 102) == line(300, 100, 303, 100, 1), "建好之後的 tick：門片都在，一道都不收")
    -- 玩家拆掉門線二樓自己的牆（當初因為它才沒放）：下一個 tick 那格補上；門線外的牆、隱形牆自己被移走都不補
    square(700, 103, 1):transmitRemoveItemFromSquare(mine)
    local stray = IsoObject.new(nil, nil, "walls_exterior_wooden_01_24")
    stray._flags = { cutW = true }
    square(699, 103, 1):AddTileObject(stray)
    square(699, 103, 1):transmitRemoveItemFromSquare(stray)
    step()
    check(walls(698, 98, 702, 109) == line(700, 100, 700, 107, 2),
        "門線二樓玩家自己的牆被拆：下一個 tick 那格補上（索引 2）；門線外那格的牆被拆不放")
    local w101
    for _, o in ipairs(square(700, 101, 1)._objects) do if KP.upperWall(o) then w101 = o end end
    square(700, 101, 1):transmitRemoveItemFromSquare(w101)
    step()
    check(walls(700, 101, 700, 101) == "", "隱形牆自己被移走（門還在）：不馬上補，等門片下次載入")
    -- 同一格另一條邊（N）有玩家的牆，給下面「大錘整排收」看它不被誤收
    mine = IsoObject.new(nil, nil, "walls_exterior_wooden_01_25")
    mine._flags = { cutN = true }
    square(700, 103, 1):AddTileObject(mine)

    -- 2. 拆除與打壞：下一個 tick 跟著收
    builder._inv:AddItem("Base.BlowTorch")
    builder._inv:AddItem("Base.WeldingMask")
    check(dismantle(builder, gc.A).ok == true, "右鍵拆除兩層樓大門（沒裝讀頭）")
    step()
    step()
    check(walls(398, 98, 409, 103) == "", "拆兩層樓大門的一端：整座移除，二樓那排一起收")
    for k = 1, 4 do rf.lanes[k]._square:transmitRemoveItemFromSquare(rf.lanes[k]) end
    step()
    check(walls(298, 98, 306, 102) == "", "兩層樓捲門被打壞（引擎逐片移除）：二樓那排一起收")
    for k = 1, 9 do ge.lanes[k]._square:transmitRemoveItemFromSquare(ge.lanes[k]) end
    step()
    step()
    check(walls(498, 98, 503, 112) == "", "大門門片被打壞：兩端下一個 tick 跟著移除，二樓整排都收")
    ISDestroyStuffAction.complete({ item = ga.lanes[2] })
    step()
    step()
    check(walls(698, 98, 702, 109) == "" and present(mine), "大錘敲大門一片：整排收，玩家自己蓋的牆不動")

    -- 3. chunk 載入：更新前蓋的門補上（重複載入不會多放），沒有門的牆移除，有門的留著
    local gb = buildModelGate("MinidoracatKnoxPass_gate_b", 0, 6, "N", true, 800, 100, builder)
    for x = 800, 807 do
        local keep = {}
        for _, o in ipairs(square(x, 100, 1)._objects) do if not KP.upperWall(o) then keep[#keep + 1] = o end end
        square(x, 100, 1)._objects = keep
    end
    check(walls(798, 98, 809, 102) == "", "（模擬更新前蓋的門：二樓沒有牆）")
    for _, p in ipairs(pieces(gb)) do loadSprite(p) end
    step()
    for _, p in ipairs(pieces(gb)) do loadSprite(p) end
    step()
    check(walls(798, 98, 809, 102) == line(800, 100, 807, 100, 1), "門片與兩端載入：補上八道（鋼板擋視線，索引 1），再載入一次也不重複")
    local orphan = IsoObject.new(nil, nil, "MinidoracatKnoxPass_upperwall_1")
    square(900, 100, 1):AddTileObject(orphan)
    loadSprite(orphan)
    for _, o in ipairs(square(803, 100, 1)._objects) do loadSprite(o) end
    step()
    check(not present(orphan) and walls(798, 98, 809, 102) == line(800, 100, 807, 100, 1),
        "隱形牆載入：底下沒有門的移除，有門的留著")
    -- 存檔裡的室內判定是舊的（同一個 tick 建好整座門時，原版的區塊快照最後寫進存檔）：牆載入時對不上就重算那一格
    W.regions["803,100,1"], W.regionJobs = 16, 0
    for _, o in ipairs(square(803, 100, 1)._objects) do loadSprite(o) end
    step()
    check(W.regions["803,100,1"] == 17 and W.regionJobs == 1, "隱形牆載入時室內判定的位元是舊的：重算那一格，補上 N 牆位元")
    for _, o in ipairs(square(803, 100, 1)._objects) do loadSprite(o) end
    step()
    check(W.regionJobs == 1, "位元對得上：不再重算")

    -- 4. S 向的一端跨 chunk：門線那格還沒載入就先不放，那一端再載入時補；檢查時那格沒載入當作還要
    W.unloaded["1000,112,0"] = true
    local gs = buildModelGate("MinidoracatKnoxPass_gate_d", 2, 6, "S", true, 1000, 111, builder)
    check(walls(998, 110, 1009, 114) == line(1001, 112, 1007, 112, 1), "A 端門線那格（下一個 chunk）沒載入：先不放，其他七道照放")
    W.unloaded["1000,112,0"] = nil
    loadSprite(gs.A)
    step()
    check(walls(998, 110, 1009, 114) == line(1000, 112, 1007, 112, 1), "那一端再載入：補上")
    W.unloaded["1000,111,0"] = true
    for _, o in ipairs(square(1000, 112, 1)._objects) do loadSprite(o) end
    step()
    check(walls(998, 110, 1009, 114) == line(1000, 112, 1007, 112, 1), "A 端擺放格沒載入時檢查那道牆：當作還要，不收")
    W.unloaded["1000,111,0"] = nil
    clean(from, "二樓隱形牆")

    -- 5. SP 走同一套；MP client 只有大錘過濾
    freshWorld("sp")
    buildModelGate("MinidoracatKnoxPass_roll2f_white", 7, 9, "W", false, 300, 100, newPlayer("me", 301, 103))
    check(walls(298, 98, 302, 110) == line(300, 100, 300, 108, 0) and W.postTx == 0, "SP：兩層樓捲門 9 格 W 照放九道、沒有網路傳送")
    freshWorld("client")
    check(ISDestroyCursor.canDestroy({}, IsoObject.new(nil, nil, "MinidoracatKnoxPass_upperwall_3")) == false,
        "大錘游標不列出隱形牆（MP client 也生效）")
end

-- 正式服（2026-10-11，0.3.0）：上鎖的九格雙桿閘門附近有 4–5 個客戶端，Knox Pass 開門後各連線每秒送 200–1914 個
-- SyncIsoObject、多數人斷線。原版 toggle 一律清鑰匙鎖、Knox Pass 關好再鎖回，每次開關鏈上的鎖都翻一次，每個客戶端
-- 就把其他片當下的開關回送（echoChain）；卡住的客戶端回送晚到，把伺服器上已經改過的門翻回去。
-- 這裡讓回送晚 2 秒（卡頓的客戶端）：步行開門、等它關上、剛關上就再開
local function scenarioLaggyEcho()
    out("情境：上鎖的九格閘門與卡頓客戶端的回送")
    freshWorld()
    local from = #logLines + 1
    local builder = newPlayer("builder", 198, 109)   -- 錨點 (200,109) 3 格內、不在門口格（W 向看 x=199、200）
    local g = buildModelGate("MinidoracatKnoxPass_barrier2", 3, 9, "W", true, 200, 100, builder)
    step()
    local key = "200,109,0W"
    square(200, 109, 0)._grid = true
    local function all(fn)
        for k = 1, 9 do if not fn(g.lanes[k]) then return false end end
        return true
    end
    local res = cmd(builder, "lock", { key = key, on = true })
    check(res.ok == true and all(function(p) return p._view.lockedByKey == true end),
        "九格閘門開啟門鎖，client 看到九片都是鑰匙鎖（" .. tostring(res.why) .. "）")
    step()   -- 上鎖那次的回送（關著、上鎖）下一個 tick 到
    W.echoLagMs = 2000
    local queued = W.echoQueued
    res = cmd(builder, "open", { key = key })
    check(res.ok == true and all(function(p) return p:IsOpen() and p._view.open end),
        "步行用 Knox Pass 開門（" .. tostring(res.why) .. "）")
    check(all(function(p) return p:isLockedByKey() and p._view.lockedByKey == true end),
        "開著時整組照樣是鑰匙鎖：開關不改鎖，client 沒有片要改")
    runMs(6000)   -- 步行開門撐 5 秒就關；關門上鎖的回送 2 秒後才到
    check(all(function(p) return not p:IsOpen() and not p._view.open and p:isLockedByKey() end), "5 秒後照延遲關上、仍上鎖")
    check(cmd(builder, "open", { key = key }).ok == true and g.lanes[1]:IsOpen(), "關上 1 秒就再開（前一次的回送還在路上）")
    runMs(3000)
    check(W.echoQueued == queued and W.echoClosed == 0, string.format(
        "開、關、再開都沒有客戶端回送（%d 個），門沒有被晚到的回送翻回去（%d 次）", W.echoQueued - queued, W.echoClosed))
    check(all(function(p) return p:IsOpen() and p._view.open end), "第二次開門照常開著")
    runMs(5000)
    check(all(function(p) return not p:IsOpen() and p:isLockedByKey() and p._view.lockedByKey == true end)
        and W.echoQueued == queued, "再關上：整組鑰匙鎖，仍沒有回送")
    local names = {}
    for _, s in ipairs(W.sounds) do names[#names + 1] = s.name end
    check(#W.sounds == 4 and W.sounds[1].server and W.sounds[1].sq == g.lanes[1]._square
        and table.concat(names, ",") == "WoodDoorOpen,WoodDoorClose,WoodDoorOpen,WoodDoorClose",
        "開關門音效在錨點那格播給附近的人（" .. table.concat(names, ",") .. "）")
    -- 門開著時擁有者拿掉門鎖：開著仍上鎖（開著改鎖，晚到的回送會把剛關上的門打開），關好才拿
    W.echoLagMs = 250
    cmd(builder, "open", { key = key })
    check(cmd(builder, "lock", { key = key, on = false }).ok == true
        and all(function(p) return p:IsOpen() and p:isLockedByKey() end), "門開著時拿掉門鎖：先記下，開著照樣上鎖")
    runMs(6000)
    check(all(function(p)
        return not p:IsOpen() and not p:isLockedByKey() and p._view.lockedByKey == false and p._modData.CustomLock == nil
    end) and KP.Ledger.get(key).unlockOnClose == nil, "關好才拿掉門鎖，client 也看到沒鎖")
    clean(from, "上鎖的九格閘門與卡頓客戶端的回送")
end

-- 正式服（2026-11-27，0.13.2）：上鎖的九格兩層樓捲門，右鍵開門後約 7 秒起 SyncIsoObject 洪流、近 5 分鐘。
-- 開著的門任何人按 E 都關得了（IsoPlayer.performContextualAction 不查 couldBeOpen），整條鏈清鎖送出 false；
-- 同時 Knox 送出 true（關好就補鎖，或關門那包帶著鎖），兩個值同時在路上，兩個客戶端互相回送、各自翻轉，不會收斂。
-- 這裡有第二個客戶端（回送晚 2 秒）：A 站上門口按 E、下一步離開。順序 a＝手關先到伺服器、Knox 才看到門關了；
-- 順序 b＝A 回送晚 500 ms，Knox 撐門到期那一刻門還開著。修好後鎖只翻兩次（手關清掉、靜候後補回），回送停下。
-- 常數照服主核准的值寫死（靜候 5000、淨空 2000），不讀實作：改了常數這裡要跟著紅
local QUIET, CLEAR = 5000, 2000
local function scenarioRollFlood()
    out("情境：上鎖的九格捲門被人按 E 關上（兩個客戶端）")
    -- hook(t, owner, lanes)：每個 tick 額外做的事；lo～hi：補鎖該落在哪段時間（ms，從開門起算；nil＝不查）
    local function case(label, lagA, pressAt, hook, lo, hi)
        freshWorld()
        local from = #logLines + 1
        local owner = newPlayer("owner", 301, 101)   -- 錨點 (300,100) 旁；門線 y=100 北向，門口格是 y=100 與 y=99
        local rf = buildModelGate("MinidoracatKnoxPass_roll2f_industry", 6, 9, "N", false, 300, 100, owner)
        step()
        square(300, 100, 0)._grid = true
        local lanes = rf.lanes
        local inst = cmd(owner, "install", { x = 301, y = 100, z = 0, index = lanes[2]:getObjectIndex(),
            itemId = owner._inv:AddItem(READER):getID() })
        local key = inst.key
        local lk = cmd(owner, "lock", { key = key, on = true })
        check(inst.ok == true and lk.ok == true, label .. "：裝讀頭、開門鎖（" .. tostring(inst.why) .. "／" .. tostring(lk.why) .. "）")
        step()
        W.echoLagMs = lagA
        local B = addClient(2000)
        local function sig()
            local t = {}
            for k = 1, 9 do t[k] = lanes[k]:isLockedByKey() and "1" or "0" end
            return table.concat(t)
        end
        local function all(fn)
            for k = 1, 9 do if not fn(lanes[k]) then return false end end
            return true
        end
        local sounds = #W.sounds
        check(cmd(owner, "open", { key = key }).ok == true and lanes[1]:IsOpen() and sig() == "111111111",
            label .. "：右鍵用 Knox Pass 開門，開著照樣上鎖")
        local t0, last, flips, at, echoAt30 = nowMs, sig(), 0, {}, nil
        runMs(60000, function()
            local t = nowMs - t0
            local s = sig()
            if s ~= last then flips, last = flips + 1, s; at[#at + 1] = t end
            if t == pressAt - 250 then owner._x, owner._y = 301.5, 100.5 end    -- 站上第 2 片那格
            if t == pressAt then clientToggle(CLIENT_A, lanes[2]) end
            if t == pressAt + 250 then owner._x, owner._y = 301.5, 101.5 end    -- 離開門口
            if hook then hook(t, owner, lanes) end
            if t == 55000 then echoAt30 = W.echoQueued end
        end)
        if sig() ~= last then flips = flips + 1; at[#at + 1] = nowMs - t0 end
        local closes = 0
        for i = sounds + 1, #W.sounds do
            if string.find(W.sounds[i].name, "Close", 1, true) then closes = closes + 1 end
        end
        out(string.format("    %s：鎖翻轉 %d 次（%s ms），回送 %d 筆（55 秒時 %s），Knox 關門 %d 次", label, flips,
            table.concat(at, ","), W.echoQueued, tostring(echoAt30), closes))
        check(flips == 2 and W.echoQueued == echoAt30,
            label .. "：鎖只翻兩次（手關清掉、Knox 補回），55 秒後不再有回送")
        check(flips == 2 and at[2] - at[1] >= QUIET, label .. "：鏈靜下來 " .. QUIET .. " ms 後才補鎖")
        if lo then
            check(flips == 2 and at[2] >= lo and at[2] <= hi,
                label .. "：補鎖落在 " .. lo .. "～" .. hi .. " ms（實際 " .. tostring(at[2]) .. " ms）")
        end
        check(all(function(p)
            return not p:IsOpen() and p:isLockedByKey() and p._view.lockedByKey == true and p._viewB.lockedByKey == true
                and not p._view.open and not p._viewB.open
        end) and KP.Ledger.get(key).open == nil, label .. "：最後關著，伺服器與兩個客戶端九片都上鎖")
        check(closes == 0, label .. "：門由按 E 的人關上，Knox 沒有再關一次")
        clean(from, "上鎖的九格捲門被人按 E 關上：" .. label)
    end
    case("順序 a（手關先到）", 250, 4500, nil, nil, nil)
    case("順序 b（Knox 撐門到期時門還開著）", 500, 4750, nil, nil, nil)
    -- 靜候途中 A 回到門口 1 秒（7500～8500）：從他離開起重算
    case("靜候途中又站回門口", 250, 4500, function(t, owner)
        if t == 7500 then owner._x, owner._y = 301.5, 100.5 end
        if t == 8500 then owner._x, owner._y = 301.5, 101.5 end
    end, 8500 + QUIET, 8500 + QUIET + 500)
    -- 跨區塊的鏈只載入一部分：錨點關著、中間第 5 片開著（8500～44000：回送都到了之後，超過 30 秒上限＋QUIET；只改伺服器欄位）
    -- 時一直不補（補那片會連它的「開著」一起同步，客戶端整條打開），關上後重算
    case("靜候途中有一片開著", 250, 4500, function(t, owner, lanes)
        if t == 8500 then lanes[5]._open = true end   -- 直接設欄位：當成已換圖的開著（setOpen 會走 _rawOpen 的引擎規則）
        if t == 44000 then lanes[5]._open = false end
    end, 44000 + QUIET, 44000 + QUIET + 1000)
    -- A 回到門口就不走：靜候最多等 30 秒（從撐門到期、登記靜候起算），之後不看門口，鏈靜滿 QUIET 就補
    case("有人一直站在門口", 250, 4500, function(t, owner)
        if t == 6000 then owner._x, owner._y = 301.5, 100.5 end
    end, 5000 + 30000, 5500 + 30000 + QUIET + 500)
    -- 靜候途中鏈狀態變了（第 5 片的 Knox 門鎖標記不見）：從變的那一刻重算，鏈還在變時不補
    case("靜候途中鏈狀態變了", 250, 4500, function(t, owner, lanes)
        if t == 8500 then lanes[5]._modData.CustomLock = nil end
    end, 8500 + QUIET, 8500 + QUIET + 750)
end

-- 髒鏈靜候的另外兩個邊界：沒人按 E 時，走路的人離開門口後 Knox 等淨空 CLEAR 才自動關；
-- 門開著時才第一次開 Knox 門鎖（鏈上還沒有 CustomLock），關好馬上鎖，不等靜候
local function scenarioRollFloodEdges()
    out("情境：上鎖捲門的淨空等待與第一次上鎖")
    freshWorld()
    local from = #logLines + 1
    local owner = newPlayer("owner", 301, 102)
    local rf = buildModelGate("MinidoracatKnoxPass_roll2f_industry", 6, 9, "N", false, 300, 100, owner)
    step()
    square(300, 100, 0)._grid = true
    local lanes = rf.lanes
    local key = cmd(owner, "install", { x = 301, y = 100, z = 0, index = lanes[2]:getObjectIndex(),
        itemId = owner._inv:AddItem(READER):getID() }).key
    step()
    W.echoLagMs = 250
    addClient(2000)
    local function all(fn)
        for k = 1, 9 do if not fn(lanes[k]) then return false end end
        return true
    end
    -- 第一次上鎖：門開著時開門鎖，Knox 撐門到期關上的那一刻就上鎖
    check(cmd(owner, "open", { key = key }).ok == true and lanes[1]:IsOpen(), "沒上鎖的捲門：右鍵開門")
    check(cmd(owner, "lock", { key = key, on = true }).ok == true, "門開著時開 Knox 門鎖")
    local t0, closedAt, lockedAt = nowMs, nil, nil
    runMs(12000, function()
        if not closedAt and not lanes[1]:IsOpen() then closedAt = nowMs - t0 end
        if not lockedAt and all(function(p) return p:isLockedByKey() and p._modData.CustomLock == true end) then
            lockedAt = nowMs - t0
        end
    end)
    check(closedAt ~= nil and lockedAt ~= nil and lockedAt == closedAt,
        "第一次上鎖不等靜候：關好那一刻九片上鎖（關 " .. tostring(closedAt) .. "、鎖 " .. tostring(lockedAt) .. " ms）")
    -- 淨空：A 在撐門到期前站進門口、到期後 1 秒離開；Knox 等他離開滿 CLEAR 才關，鎖沒動過
    runMs(QUIET + 1000)
    local sounds = #W.sounds
    check(cmd(owner, "open", { key = key }).ok == true and lanes[1]:IsOpen(), "上鎖的捲門：右鍵開門")
    t0, closedAt = nowMs, nil
    local unlocked = false
    runMs(15000, function()
        local t = nowMs - t0
        if t == 4000 then owner._x, owner._y = 301.5, 100.5 end
        if t == 6000 then owner._x, owner._y = 301.5, 102.5 end
        if not closedAt and not lanes[1]:IsOpen() then closedAt = t end
        if not all(function(p) return p:isLockedByKey() end) then unlocked = true end
    end)
    check(closedAt ~= nil and closedAt >= 6000 + CLEAR and closedAt <= 6000 + CLEAR + 500,
        "走路的人離開門口滿 " .. CLEAR .. " ms 後 Knox 才自動關（離開 6000、關 " .. tostring(closedAt) .. " ms）")
    local closes = 0
    for i = sounds + 1, #W.sounds do
        if string.find(W.sounds[i].name, "Close", 1, true) then closes = closes + 1 end
    end
    check(closes == 1 and not unlocked and all(function(p)
        return not p:IsOpen() and p._view.lockedByKey == true and p._viewB.lockedByKey == true
    end), "Knox 自己關一次，鑰匙鎖全程沒動，兩個客戶端都看到上鎖")
    -- 右鍵「用 Knox Pass 關門」不等淨空：剛離開門口 250 ms 就關得了
    runMs(QUIET + 1000)
    check(cmd(owner, "open", { key = key }).ok == true and lanes[1]:IsOpen(), "上鎖的捲門：再右鍵開門")
    owner._x, owner._y = 301.5, 100.5
    runMs(500)
    owner._x, owner._y = 301.5, 102.5
    runMs(250)
    check(cmd(owner, "close", { key = key }).ok == true and not lanes[1]:IsOpen(),
        "右鍵用 Knox Pass 關門不等門口淨空 " .. CLEAR .. " ms")
    clean(from, "上鎖捲門的淨空等待與第一次上鎖")
end

-- 共同管理者（Server.lua H.managers／H.findPlayers、coManager；Ledger.lua 伺服器認得的玩家）：擁有者或管理員從伺服器認得的玩家
-- 加人（搜尋列上線的、自己在別扇門加過的，離線的要打完整帳號），也能交給擁有者的陣營；共同管理者能管理、不能拆讀頭也不能改名單
local function scenarioCoManagers()
    out("情境：共同管理者（搜尋、加入、陣營、權限）")
    freshWorld()
    local from = #logLines + 1
    local function find(p, key, q)
        local first = #W.sent + 1
        local res = cmd(p, "findPlayers", { key = key, query = q })
        for i = first, #W.sent do
            if W.sent[i].cmd == "players" then return W.sent[i].args.rows, res end
        end
        return nil, res
    end
    local function names(rows)
        local list = {}
        for _, r in ipairs(rows or {}) do list[#list + 1] = r.name .. (r.online and "+" or "") end
        return table.concat(list, ",")
    end
    local function logout(p)
        for i, q in ipairs(W.players) do
            if q == p then table.remove(W.players, i) return end
        end
    end
    local function managers(p, key, args)
        args.key = key
        return cmd(p, "managers", args)
    end

    -- 1. 搜尋：上線玩家照關鍵字（不分大小寫）、照字母序；離線的只在打完整帳號（分大小寫）時列出
    local a = gate(100)
    local friend = newPlayer("friend", 100, 101)
    local alpha = newPlayer("Alpha", 300, 300)
    newPlayer("alpine", 301, 300)
    check(names(find(a.owner, a.key, "AL")) == "Alpha+,alpine+", "關鍵字（不分大小寫）找得到上線玩家，照字母序")
    check(names(find(a.owner, a.key, "owner100")) == "", "不列擁有者自己")
    check(#find(a.owner, a.key, "ghost") == 0, "沒上線過的帳號搜不到")
    logout(alpha)
    check(names(find(a.owner, a.key, "al")) == "alpine+", "下線的人用關鍵字搜不到（不能列出全服玩家）")
    check(names(find(a.owner, a.key, "Alpha")) == "Alpha", "下線的人打完整帳號列得出來（不是上線中）")
    check(names(find(a.owner, a.key, "alpha")) == "", "完整帳號分大小寫")

    -- 2. 加入：只收伺服器認得的玩家；錨點標記只帶名字
    nowMs = nowMs + 10001
    check(managers(a.owner, a.key, { add = "ghost" }).why == "UnknownPlayer" and rec(a).co == nil, "沒上線過的帳號加不進來")
    check(managers(a.owner, a.key, { add = "owner100" }).why == "UnknownPlayer", "不能把擁有者自己加進名單")
    local res, st = managers(a.owner, a.key, { add = "friend" })
    check(res.ok == true and rec(a).co.friend == true and st and #st.co == 1 and st.co[1] == "friend",
        "擁有者加入 friend（記 true），state 帶名單")
    check(a.door._modData[KP.MARKER_CO].friend == true and a.door._view.modData[KP.MARKER_CO].friend == true,
        "錨點標記帶名單並同步給 client")
    check(managers(a.owner, a.key, { add = "Alpha" }).ok == true, "下線但上線過的人也加得進來")
    check(names(find(a.owner, a.key, "a")) == "alpine+", "已經在名單上的人不再列入候選")

    -- 3. 共同管理者能管理，不能拆讀頭、改名單、搜尋
    local _, fst = cmd(friend, "query", { key = a.key })
    check(fst and fst.ownerOrAdmin == false and type(fst.tags) == "table", "共同管理者打得開管理視窗（ownerOrAdmin＝false）")
    check(cmd(friend, "lock", { key = a.key, on = true }).ok == true and cmd(friend, "lock", { key = a.key, on = false }).ok == true,
        "共同管理者能上鎖、解鎖")
    check(cmd(friend, "settings", { key = a.key, range = 10 }).ok == true and rec(a).range == 10, "共同管理者能改設定")
    check(cmd(friend, "open", { key = a.key }).ok == true and a.door:IsOpen(), "共同管理者不用感應盒也能右鍵開門")
    check(cmd(friend, "uninstall", { key = a.key }).why == "OwnerOnly" and KP.Ledger.get(a.key) ~= nil, "共同管理者不能拆讀頭（OwnerOnly）")
    check(managers(friend, a.key, { remove = { "Alpha" } }).why == "OwnerOnly" and rec(a).co.Alpha ~= nil, "共同管理者不能改名單")
    local _, fres = find(friend, a.key, "al")
    check(fres.why == "OwnerOnly", "共同管理者不能搜尋候選")
    check(managers(newPlayer("friend", 100, 101, { num = 1 }), a.key, { add = "alpine" }).why == "Unverified",
        "分割畫面第 2 位用共同管理者的名字：不算")

    -- 4. 移除：名單清空時帳本與標記都不留空表
    nowMs = nowMs + 10001
    res = managers(a.owner, a.key, { remove = { "friend" } })
    check(res.ok == true and rec(a).co.friend == nil and a.door._modData[KP.MARKER_CO].friend == nil, "擁有者移除 friend：帳本與標記都拿掉")
    check(cmd(friend, "query", { key = a.key }).why == "NotOwner", "移除後就打不開管理視窗")
    managers(a.owner, a.key, { remove = { "Alpha" } })
    check(rec(a).co == nil and a.door._modData[KP.MARKER_CO] == nil, "名單清空")

    -- 5. 最多 8 人；已經在名單上的再加一次不算超過
    for i = 1, 9 do KP.Ledger.seen("p" .. i) end
    local okN = 0
    for i = 1, 8 do
        if managers(a.owner, a.key, { add = "p" .. i }).ok then okN = okN + 1 end
    end
    check(okN == 8 and managers(a.owner, a.key, { add = "p9" }).why == "TooManyManagers", "最多 8 人：第 9 人回 TooManyManagers")
    check(managers(a.owner, a.key, { add = "p3" }).ok == true, "已經在名單上的再加一次不算超過")
    managers(a.owner, a.key, { remove = { "p1", "p2", "p3", "p4", "p5", "p6", "p7", "p8" } })
    check(rec(a).co == nil, "整批移除")

    -- 6. 擁有者在別扇門加過的人：照樣列進候選（下線也算）
    local b = gate(103, { owner = a.owner })
    managers(a.owner, b.key, { add = "Alpha" })
    check(names(find(a.owner, a.key, "alp")) == "Alpha,alpine+", "自己在別扇門加過的人先列（下線也列），再列上線玩家")

    -- 7. 陣營：擁有者不在陣營時打不開；打開後陣營成員是共同管理者，離開陣營就不是
    nowMs = nowMs + 10001
    check(managers(a.owner, a.key, { faction = true }).why == "NoFaction" and rec(a).coFaction == nil, "擁有者不在陣營：NoFaction")
    W.factions[1] = { name = "Wolves", owner = "boss", members = { owner100 = true, mate = true } }
    local mate = newPlayer("mate", 100, 101)
    check(cmd(mate, "query", { key = a.key }).why == "NotOwner", "還沒交給陣營：陣營成員打不開")
    res, st = managers(a.owner, a.key, { faction = true })
    check(res.ok == true and rec(a).coFaction == true and st.coFaction == true and st.ownerFaction == "Wolves"
        and a.door._modData[KP.MARKER_COFACTION] == true, "交給陣營：帳本、state（陣營名）與標記")
    local _, mst = cmd(mate, "query", { key = a.key })
    check(mst and mst.ownerOrAdmin == false and cmd(mate, "uninstall", { key = a.key }).why == "OwnerOnly",
        "陣營成員打得開管理視窗，但不能拆讀頭")
    W.factions[1].members.mate = nil
    check(cmd(mate, "query", { key = a.key }).why == "NotOwner", "離開陣營就不算")
    managers(a.owner, a.key, { faction = false })
    check(rec(a).coFaction == nil and a.door._modData[KP.MARKER_COFACTION] == nil, "關掉陣營：帳本與標記都拿掉")

    -- 8. 格式不對；管理員也能改
    nowMs = nowMs + 10001
    local bad = 0
    for _, args in ipairs({ { add = 123 }, { add = "" }, { add = string.rep("x", 33) }, { remove = {} }, { remove = { 1 } },
        { faction = "yes" } }) do
        if managers(a.owner, a.key, args).why ~= "BadArgs" then bad = bad + 1 end
    end
    check(bad == 0 and cmd(a.owner, "findPlayers", { key = a.key, query = 5 }).why == "BadArgs",
        "add 不是 1-32 字的字串、remove 空或有非字串、faction 不是布林、查詢不是字串 → BadArgs")
    local admin = newPlayer("admin", 100, 101, { caps = { CanSetupSafehouses = true } })
    check(managers(admin, a.key, { add = "alpine" }).ok == true and rec(a).co.alpine == true, "管理員能改名單")

    -- 9. 伺服器的名冊與逐門共管分開，重連後按原登入名判定。
    local s = gate(500, { name = "Leader" })
    local buddy = newPlayer("buddy", 500, 101)
    runMs(5000)
    check(KP.Ledger.known("buddy") and cmd(buddy, "query", { key = s.key }).why == "NotOwner", "上線列入候選，不自動加門")
    logout(buddy)
    check(managers(s.owner, s.key, { add = "buddy" }).ok and rec(s).co.buddy == true, "新增已離線共管者只寫 true")
    local _, bst = cmd(newPlayer("buddy", 501, 101), "query", { key = s.key })
    check(bst and not bst.ownerOrAdmin, "共同管理者重連不升格為擁有者")
    rec(s).co.Hidden = false
    for i = 1, KP.MAX_MANAGERS do rec(s).co["bad" .. i] = "?" end
    KP.Ledger.seen("Hidden")
    local hidden = find(s.owner, s.key, "Hidden")
    check(hidden and #hidden == 0 and managers(s.owner, s.key, { add = "Hidden" }).why == "UnknownPlayer"
        and rec(s).co.Hidden == false, "舊共管值不明：不列候選，不回報加入成功或改寫")
    check(managers(s.owner, s.key, { add = "alpine" }).ok and rec(s).co.alpine, "無效共管記錄不占用名額")

    -- 10. 安全屋：列出擁有者所在的每一間（同一個原生 owner 的多塊算一間），勾選那間的成員是共同管理者；擁有者離開那間就停止，
    --     勾選留著（標 gone）、回去就恢復；共同管理者只看得到勾選的；不能勾擁有者不在的那間（使用者 2026-10-20）
    nowMs = nowMs + 10001
    local function house(st, key)
        for _, h in ipairs(st and st.houses or {}) do
            if h.key == key then return h end
        end
        return nil
    end
    W.houses[1] = { owner = "@MSH:7", title = "Base", members = { owner100 = true, roomie = true } }
    W.houses[2] = { owner = "@MSH:7", title = "Base", members = { owner100 = true, roomie = true } }   -- 同一間的第二塊
    W.houses[3] = { owner = "zed", title = "Zed", members = { owner100 = true } }
    W.houses[4] = { owner = "other", title = "Other", members = { roomie = true } }
    local roomie = newPlayer("roomie", 100, 101)
    rec(a).coHouses = { ["@MSH:7"] = false, stale = {}, broken = 1 }
    local _, badHouses = cmd(a.owner, "query", { key = a.key })
    check(badHouses and #badHouses.houses == 2 and not house(badHouses, "@MSH:7").on
        and rec(a).coHouses["@MSH:7"] == false and type(rec(a).coHouses.stale) == "table"
        and cmd(roomie, "query", { key = a.key }).why == "NotOwner", "查詢不把安全屋的異常值變成授權，也不列出異常舊屋名")
    rec(a).coHouses = nil
    local _, hst = cmd(a.owner, "query", { key = a.key })
    local base, zed = house(hst, "@MSH:7"), house(hst, "zed")
    check(hst and #hst.houses == 2 and base and base.members == 2 and base.owner == nil and base.on == false
        and zed and zed.owner == "zed" and zed.members == 2 and house(hst, "other") == nil,
        "列出擁有者所在的安全屋：同一個 owner 的兩塊算一間、服務帳號不算人、擁有者不在的那間不列")
    check(KP.sharesHouse("@MSH:7", "owner100", "roomie") and not KP.sharesHouse("@MSH:7", "owner100", "stranger")
        and not KP.sharesHouse("other", "owner100", "roomie") and not KP.sharesHouse(nil, "owner100", "roomie"),
        "KP.sharesHouse：兩人都在同一個 owner 的名單上才算")
    check(cmd(roomie, "query", { key = a.key }).why == "NotOwner", "還沒勾選：同屋的人打不開管理視窗")
    res, st = managers(a.owner, a.key, { house = "@MSH:7", on = true })
    check(res.ok == true and rec(a).coHouses["@MSH:7"] == "Base" and house(st, "@MSH:7").on == true
        and a.door._modData[KP.MARKER_COHOUSES]["@MSH:7"] == true
        and a.door._view.modData[KP.MARKER_COHOUSES]["@MSH:7"] == true, "勾選：帳本記屋名、state 打勾、錨點標記同步給 client")
    local _, rst = cmd(roomie, "query", { key = a.key })
    check(rst and rst.ownerOrAdmin == false and #rst.houses == 1 and rst.houses[1].key == "@MSH:7",
        "同屋的人是共同管理者，state 只帶勾選的那一間（看不到擁有者還在哪些安全屋）")
    check(cmd(roomie, "lock", { key = a.key, on = true }).ok == true and cmd(roomie, "lock", { key = a.key, on = false }).ok == true,
        "安全屋的共同管理者能上鎖、解鎖")
    check(managers(roomie, a.key, { house = "@MSH:7", on = false }).why == "OwnerOnly" and rec(a).coHouses["@MSH:7"] ~= nil,
        "共同管理者不能改勾選")
    check(managers(a.owner, a.key, { house = "other", on = true }).why == "NoHouse" and rec(a).coHouses.other == nil,
        "不能勾擁有者不在的那間（NoHouse）")
    local badH = 0
    for _, args in ipairs({ { house = 5, on = true }, { house = "zed" }, { house = "", on = true },
        { house = string.rep("x", 65), on = true }, { house = "zed", on = "yes" } }) do
        if managers(a.owner, a.key, args).why ~= "BadArgs" then badH = badH + 1 end
    end
    check(badH == 0 and rec(a).coHouses.zed == nil, "house 不是 1-64 字的字串、on 不是布林 → BadArgs")
    nowMs = nowMs + 10001
    W.houses[1].title, W.houses[2].title = "Base 2", "Base 2"
    cmd(a.owner, "query", { key = a.key })
    check(rec(a).coHouses["@MSH:7"] == "Base 2", "屋名改了：帳本跟著記最新的")
    -- 擁有者離開那間（兩塊都移出）：成員不再是共同管理者；勾選留著、標成已失效；回去就恢復
    W.houses[1].members.owner100, W.houses[2].members.owner100 = nil, nil
    check(cmd(roomie, "query", { key = a.key }).why == "NotOwner", "擁有者離開那間：成員不能管理")
    local _, gst = cmd(a.owner, "query", { key = a.key })
    local gone = house(gst, "@MSH:7")
    check(gone and gone.gone == true and gone.on == true and gone.title == "Base 2" and gst.houses[1].key == "@MSH:7"
        and rec(a).coHouses["@MSH:7"] ~= nil, "勾選留著：state 標 gone、照帳本的屋名、排在最前面")
    check(managers(a.owner, a.key, { house = "@MSH:7", on = true }).why == "NoHouse", "已失效的那間不能再勾一次")
    W.houses[1].members.owner100, W.houses[2].members.owner100 = true, true
    local _, back = cmd(roomie, "query", { key = a.key })
    check(back ~= nil and back.ownerOrAdmin == false, "擁有者回到那間：成員又能管理")
    -- 最多列 KP.MAX_HOUSES 間，勾選的排最前面
    for i = 1, 13 do W.houses[4 + i] = { owner = "h" .. i, title = string.format("H%02d", i), members = { owner100 = true } } end
    local _, cst = cmd(a.owner, "query", { key = a.key })
    check(#cst.houses == KP.MAX_HOUSES and cst.houses[1].key == "@MSH:7", "最多列 12 間，勾選的排最前面")
    for i = 17, 5, -1 do W.houses[i] = nil end

    -- 11. 重開：名單、勾選的安全屋與認得的玩家都還在；之後取消勾選，帳本與標記都不留空表
    restart()
    nowMs = nowMs + 10001
    check(rec(a).co.alpine == true and KP.Ledger.known("Alpha") and KP.Ledger.known("buddy")
        and rec(a).coHouses["@MSH:7"] == "Base 2", "重開後名單、勾選的安全屋與認得的玩家都還在")
    W.houses[1].members.owner100, W.houses[2].members.owner100 = nil, nil
    res = managers(a.owner, a.key, { house = "@MSH:7", on = false })
    check(res.ok == true and rec(a).coHouses == nil and a.door._modData[KP.MARKER_COHOUSES] == nil,
        "已失效的那間也關得掉：帳本與標記都拿掉")
    clean(from, "共同管理者")
end

-- 沙盒「安全屋外的讀頭」（Core.lua KP.lockAllowedAt／installAllowedAt）：1 不限制、2 不能上鎖、3 不能安裝。
-- 門在讀頭擁有者（安裝時是安裝者）的安全屋裡才不受限；已上鎖的門照樣能關掉門鎖；只在多人模式有作用
local function scenarioOutsideSafehouse()
    out("情境：沙盒「安全屋外的讀頭」")
    freshWorld()
    local from = #logLines + 1
    local sb = SandboxVars.MinidoracatKnoxPass
    local a = gate(100)
    local res, st = cmd(a.owner, "lock", { key = a.key, on = true })
    check(res.ok == true and st.lockAllowed == true, "預設不限制：安全屋外照樣能上鎖")
    sb.OutsideSafehouse = 2
    res, st = cmd(a.owner, "lock", { key = a.key, on = false })
    check(res.ok == true and st.lockAllowed == false and rec(a).lock == nil, "不能上鎖：已上鎖的門照樣能關掉，state 帶 lockAllowed＝false")
    res = cmd(a.owner, "lock", { key = a.key, on = true })
    check(res.why == "LockSafehouseOnly" and rec(a).lock == nil and not a.door:isLockedByKey(), "不能上鎖：安全屋外的門開不了門鎖")
    local admin = newPlayer("admin", 100, 101, { caps = { CanSetupSafehouses = true } })
    check(cmd(admin, "lock", { key = a.key, on = true }).why == "LockSafehouseOnly", "管理員也照這條（看門在不在擁有者的安全屋）")
    W.houses[1] = { owner = "owner100", members = {} }
    W.houseAt[square(100, 100, 0)] = W.houses[1]
    res, st = cmd(a.owner, "lock", { key = a.key, on = true })
    check(res.ok == true and st.lockAllowed == true and rec(a).lock == true, "門在擁有者的安全屋裡：能上鎖")

    sb.OutsideSafehouse = 3
    local b = gate(200)
    check(b.res.why == "InstallSafehouseOnly" and b.key == nil and countType(b.owner._inv, READER) == 1,
        "不能安裝：安全屋外裝不了，讀頭不扣")
    W.houses[2] = { owner = "boss", members = { owner300 = true } }
    W.houseAt[square(300, 100, 0)] = W.houses[2]
    check(gate(300).res.ok == true, "不能安裝：在自己是成員的安全屋裡能裝")
    W.houses[3] = { owner = "boss2", members = {} }
    W.houseAt[square(400, 100, 0)] = W.houses[3]
    check(gate(400).res.why == "InstallSafehouseOnly", "不能安裝：別人的安全屋（原版允許互動時）也不行")
    clean(from, "安全屋外的讀頭")

    -- SP 沒有這條限制
    freshWorld("sp")
    SandboxVars.MinidoracatKnoxPass.OutsideSafehouse = 3
    local got = {}
    KP.clientReceive = function(command, args) got[#got + 1] = { cmd = command, args = args } end
    makeDoor("IsoDoor", 100, 100)
    local me = newPlayer("me", 100, 102)
    W.locals = { me }
    fire("OnClientCommand", "MinidoracatKnoxPass", "install", me, { x = 100, y = 100, z = 0, index = 0, itemId = me._inv:AddItem(READER):getID() })
    local ok = false
    for _, g in ipairs(got) do if g.cmd == "result" and g.args.ok then ok = true end end
    check(ok, "SP：選「不能安裝」也照樣能裝（沒有安全屋可申請）")
end

-- ===== 地圖手錶的 Knox Pass 感應模組（Watch.lua、Sensor.lua scanWalker、Server.lua 模組登記）=====
-- 假的 MinidoracatWatchAPI（地圖手錶 MinidoracatWatch_Modules.lua）：玩家的 _watch＝{ state, md }，2 版起有 getWatchModuleData。
-- 狀態照地圖手錶：只有 active（裝在戴著、有電的錶的有效槽位）算；unpowered、paused、notRequired、missing 都不算
local function fakeWatchAPI(version)
    local api = { watchApiVersion = version, defs = {} }
    function api.registerWatchModule(def)
        api.defs[#api.defs + 1] = def
        return true
    end
    function api.getWatchModuleState(p) return p._watch and p._watch.state or "missing" end
    function api.getWatchModuleData(p) return p._watch and p._watch.md or nil end
    return api
end
local function wear(p, serial, state) p._watch = { state = state or "active", md = { KnoxPassSerial = serial } } end
-- 每 250 ms 走 (dx, dy) 格，共 n 步（伺服器照位置差算速度）
local function walk(p, dx, dy, n)
    for _ = 1, n do step(function() p._x, p._y = p._x + dx, p._y + dy end) end
end
local function sentTo(p, mark, command, sub)
    local list = {}
    for i = mark + 1, #W.sent do
        local s = W.sent[i]
        if s.player == p and s.cmd == command and (sub == nil or s.args.cmd == sub) then list[#list + 1] = s.args end
    end
    return list
end

-- 步行：走向門線、在 WatchRange（預設 3）格內才開；站著、沿著門走、沒登記、手錶沒作用、這扇門或沙盒關掉都不開
local function scenarioWatchWalk()
    out("情境：手錶模組走近就開（步行感應）")
    MinidoracatWatchAPI = fakeWatchAPI(2)
    freshWorld()
    local from = #logLines + 1
    local api = MinidoracatWatchAPI
    check(#api.defs == 1 and api.defs[1].id == "knoxpass" and api.defs[1].item == "MinidoracatKnoxPass.WatchModule"
        and api.defs[1].desc == "IGUI_KnoxPass_WatchModule_Desc" and KP.watchRegistered(),
        "地圖手錶 2 版：登記 knoxpass 模組一次（載入時；OnGameBoot 不重複）")
    local g = gate(100, { double = true })   -- 門線 y=100、x=100..104
    local me = newPlayer("walker", 101, 107)
    wear(me, 777)
    local res = cmd(g.owner, "register", { key = g.key, modIds = { 777 } })
    check(res.ok == true and res.done == 1 and rec(g).mods[777] ~= nil, "擁有者登記 15 格內戴著的模組")
    walk(me, 0, -0.4, 8)                       -- y 107.5 → 104.3
    check(not g.door:IsOpen(), "走向門線、還在 3 格外：還不開")
    walk(me, 0, -0.4, 4)                       -- → 102.7
    check(g.door:IsOpen() and rec(g).open == true, "走向門線、3 格內：開")
    local m = rec(g).mods[777]
    check(m.by == "walker" and m.last == W.hours, "開了就記下這顆模組上次是誰、何時通過")
    walk(me, 0, -0.4, 8)                       -- → 99.5（門線另一側那格）
    runMs(4000)
    check(g.door:IsOpen(), "站在門口：關門延遲過了也不關")
    walk(me, 0, -0.5, 10)                      -- → 94.5
    runMs(3000)
    check(not g.door:IsOpen() and rec(g).open == nil, "走過門口、離開：照關門延遲關上")

    local idle = newPlayer("idle", 101, 102)
    wear(idle, 777)
    runMs(3000)
    check(not g.door:IsOpen(), "站在門前 2 格：不開")
    local side = newPlayer("side", 100, 102)
    wear(side, 777)
    walk(side, 0.4, 0, 7)                      -- x 100.5 → 103.3，在門線範圍內平行走
    check(not g.door:IsOpen(), "沿著門線走：不開")
    for _, c in ipairs({ { 888, "active", "沒登記的模組" }, { 777, "unpowered", "手錶沒電" }, { 777, "paused", "槽位停用" },
        { 777, "notRequired", "服主關掉地圖手錶系統（notRequired）" } }) do
        local p = newPlayer("w" .. c[2] .. c[1], 101, 107)
        wear(p, c[1], c[2])
        walk(p, 0, -0.4, 12)
        check(not g.door:IsOpen(), c[3] .. "：走近不開")
        p._x = 300
    end

    local _, st = cmd(g.owner, "settings", { key = g.key, walk = false })
    check(rec(g).walk == false and st.walk == false and st.walkSupported == true, "擁有者關掉這扇門的步行感應（state.walk＝false）")
    local p2 = newPlayer("walk2", 101, 107)
    wear(p2, 777)
    walk(p2, 0, -0.4, 12)
    check(not g.door:IsOpen(), "這扇門關掉步行感應：戴著已登記的模組走近也不開")
    p2._x = 300
    _, st = cmd(g.owner, "settings", { key = g.key, walk = true })
    check(rec(g).walk == nil and st.walk == true, "打開：帳本回到沒有 walk（預設開，舊存檔不用轉換）")
    check(cmd(g.owner, "settings", { key = g.key, walk = "yes" }).why == "BadArgs", "walk 不是布林：BadArgs")

    SandboxVars.MinidoracatKnoxPass.WatchSensing = false
    _, st = cmd(g.owner, "query", { key = g.key })
    local p3 = newPlayer("walk3", 101, 107)
    wear(p3, 777)
    walk(p3, 0, -0.4, 12)
    check(not g.door:IsOpen() and st.walkSupported == false and KP.canCraftModule() == false
        and MinidoracatKnoxPass_moduleRecipeShown() == false,
        "沙盒關掉步行感應：走近不開、state.walkSupported＝false、模組配方做不了也不列在合成清單")
    p3._x = 300
    SandboxVars.MinidoracatKnoxPass.WatchSensing = nil
    check(KP.canCraftModule() == true and MinidoracatKnoxPass_moduleRecipeShown() == true,
        "沙盒預設（開）：模組配方做得了、列在合成清單")
    SandboxVars.MinidoracatKnoxPass.AllowCraft = false
    check(KP.canCraftModule() == false and MinidoracatKnoxPass_moduleRecipeShown() == false
        and MinidoracatKnoxPass_recipeShown() == false,
        "沙盒關掉製作：模組配方和其他 Knox Pass 配方都做不了、不列在合成清單")
    SandboxVars.MinidoracatKnoxPass.AllowCraft = nil

    local d = gate(200, { power = false })
    local p4 = newPlayer("walk4", 201, 107)
    wear(p4, 999)
    cmd(d.owner, "register", { key = d.key, modIds = { 999 } })
    local mark = #W.sent
    walk(p4, 0, -0.4, 12)
    local hints = sentTo(p4, mark, "result", "walk")
    check(not d.door:IsOpen() and #hints == 1 and hints[1].why == "NoPower" and hints[1].key == d.key,
        "讀頭沒電：不開，只推給這個人一次 NoPower 提示")
    walk(p4, 0, 0.4, 10)
    walk(p4, 0, -0.4, 10)
    check(#sentTo(p4, mark, "result", "walk") == 1, "30 秒內再走近：不再提示")
    runMs(30000)
    walk(p4, 0, 0.4, 10)
    walk(p4, 0, -0.4, 10)
    check(#sentTo(p4, mark, "result", "walk") == 2, "過了 30 秒再走近：再提示一次")
    local changed = gate(300)
    local q = newPlayer("original", 300, 107)
    wear(q, 1001)
    check(cmd(changed.owner, "register", { key = changed.key, modIds = { 1001 } }).ok, "已登記原名玩家戴著的手錶")
    q._name = "changed"
    mark = #W.sent
    walk(q, 0, -0.4, 13)
    check(not changed.door:IsOpen() and #sentTo(q, mark, "passes") == 0
        and cmd(q, "open", { key = changed.key }).why == "Unverified"
        and cmd(q, "close", { key = changed.key }).why == "Unverified", "同物件改名：登記手錶不推播、不感應、不能手動開關")
    clean(from, "手錶步行感應")
    MinidoracatWatchAPI = nil
end

-- 沒裝地圖手錶、或地圖手錶只有 1 版（沒有 getWatchModuleData）：不登記模組、不感應、不報錯
local function scenarioWatchMissing()
    out("情境：沒裝地圖手錶、或地圖手錶只有 1 版")
    for _, version in ipairs({ false, 1 }) do
        MinidoracatWatchAPI = version and fakeWatchAPI(version) or nil
        freshWorld()
        local from = #logLines + 1
        local label = version and "地圖手錶 1 版" or "沒有地圖手錶"
        local g = gate(100)
        local p = newPlayer("walker", 100, 107)
        wear(p, 777)
        local res = cmd(g.owner, "register", { key = g.key, modIds = { 777 } })
        walk(p, 0, -0.4, 12)
        local _, st = cmd(g.owner, "query", { key = g.key })
        check(not KP.watchRegistered() and (not version or #MinidoracatWatchAPI.defs == 0), label .. "：不登記模組")
        check(res.why == "WearerTooFar" and not g.door:IsOpen() and KP.canCraftModule() == false
            and MinidoracatKnoxPass_moduleRecipeShown() == false,
            label .. "：模組登記不了、走近不開、配方做不了也不列在合成清單")
        check(st.walkSupported == false and #st.nearMods == 0 and #st.mods == 0, label .. "：state 沒有模組，步行感應不支援")
        clean(from, label)
    end
    MinidoracatWatchAPI = nil
end

-- Neat Crafting 自己畫配方清單、不問 OnAddToMenu：遊戲開始時包 NC_FilterBar:shouldIncludeRecipe，
-- 替本 MOD 的配方問它們自己的 OnAddToMenu，其他配方（包括別的 MOD 自己的 OnAddToMenu）照 Neat Crafting 的篩選
local function scenarioNeatCrafting()
    out("情境：Knox Pass 配方在 Neat Crafting 的清單")
    local function fake(name, hook) return { getName = function() return name end, getOnAddToMenu = function() return hook end } end
    local module = fake("CraftKnoxPassWatchModule", "MinidoracatKnoxPass_moduleRecipeShown")
    local tag = fake("CraftKnoxPassVehicleTag_Black", "MinidoracatKnoxPass_recipeShown")
    local plain = fake("MakeSomething", nil)
    OtherMod_recipeShown = function() return false end
    local foreign = fake("OtherModRecipe", "OtherMod_recipeShown")
    local answer = true   -- Neat Crafting 自己的篩選（只看能做、已知等）怎麼回答
    local function boot(version)
        answer = true
        NC_FilterBar = { shouldIncludeRecipe = function() return answer end }
        MinidoracatWatchAPI = version and fakeWatchAPI(version) or nil
        freshWorld("sp")
        fire("OnGameStart")
        return NC_FilterBar
    end
    local F = boot(nil)
    check(F:shouldIncludeRecipe(module) == false, "沒裝地圖手錶：Neat Crafting 的清單不列模組配方")
    check(F:shouldIncludeRecipe(tag) == true, "其他 Knox Pass 配方照常列出")
    check(F:shouldIncludeRecipe(plain) == true and F:shouldIncludeRecipe(foreign) == true,
        "沒有 OnAddToMenu 的配方、別的 MOD 自己的 OnAddToMenu：不代問，照 Neat Crafting 的篩選")
    answer = false
    check(F:shouldIncludeRecipe(tag) == false and F:shouldIncludeRecipe(plain) == false,
        "Neat Crafting 自己的篩選說不列：照樣不列")
    answer = true
    SandboxVars.MinidoracatKnoxPass.AllowCraft = false
    check(F:shouldIncludeRecipe(tag) == false and F:shouldIncludeRecipe(plain) == true,
        "沙盒關掉製作：Knox Pass 配方不列，其他配方不受影響")
    F = boot(2)
    check(F:shouldIncludeRecipe(module) == true, "地圖手錶 2 版：模組配方照 Neat Crafting 自己的篩選列出")
    SandboxVars.MinidoracatKnoxPass.WatchSensing = false
    check(F:shouldIncludeRecipe(module) == false and F:shouldIncludeRecipe(tag) == true,
        "沙盒關掉步行感應：只有模組配方不列")
    SandboxVars.MinidoracatKnoxPass.WatchSensing = nil
    SandboxVars.MinidoracatKnoxPass.AllowCraft = false
    check(F:shouldIncludeRecipe(module) == false, "地圖手錶在、但沙盒關掉製作：模組配方也不列")
    NC_FilterBar, MinidoracatWatchAPI, OtherMod_recipeShown = nil, nil, nil
end

-- 開車（駕駛的模組，任何一台車）、登記與取消登記、推送只給本人、右鍵開關門、上限、重啟、物品序號
local function scenarioWatchDrive()
    out("情境：手錶模組（開車、登記、推送、右鍵開門）")
    MinidoracatWatchAPI = fakeWatchAPI(2)
    freshWorld()
    local from = #logLines + 1
    local g = gate(100)
    local v = makeVehicle(g.cx, g.cy + 12)     -- 沒裝感應盒
    local p = driver(v, "drv")
    wear(p, 555)
    moveCar(v, g.cx, g.cy + 30)
    local res = cmd(g.owner, "register", { key = g.key, modIds = { 555 } })
    check(res.ok == false and res.why == "WearerTooFar" and rec(g).mods == nil, "戴著模組的人在 15 格外：WearerTooFar")
    check(cmd(g.owner, "register", { key = g.key, modIds = { 12345 } }).why == "WearerTooFar", "沒有人戴的序號：WearerTooFar")
    local bad = true
    for _, ids in ipairs({ { 0 }, { -3 }, { 1.5 }, { "555" }, {} }) do
        bad = bad and cmd(g.owner, "register", { key = g.key, modIds = ids }).why == "BadArgs"
    end
    check(bad and cmd(g.owner, "register", { key = g.key }).why == "BadArgs", "序號不是正整數、空清單、車與模組都沒送：BadArgs")
    moveCar(v, g.cx, g.cy + 12)
    local _, st = cmd(g.owner, "query", { key = g.key })
    local nm = st.nearMods[1]
    check(#st.nearMods == 1 and nm.id == 555 and nm.name == "drv" and nm.active == true and nm.dist == 12
        and nm.serial == KP.serial(555) and st.nearDoneMods == 0,
        "附近：15 格內戴著、還沒登記的模組（序號、戴的人、距離、能不能用；nearDoneMods=0）")
    res, st = cmd(g.owner, "register", { key = g.key, modIds = { 555 } })
    check(res.ok and res.done == 1 and rec(g).mods[555] ~= nil and #st.nearMods == 0 and #st.mods == 1
        and st.mods[1].wearer == "drv" and st.mods[1].lastHours == nil and st.nearDoneMods == 1,
        "登記後：已登記列出模組與正戴著的人，附近不再列，nearDoneMods=1（A7）")
    moveCar(v, g.cx, g.cy + 30)
    local _, stFarMod = cmd(g.owner, "query", { key = g.key })
    check(stFarMod and stFarMod.nearDoneMods == 0, "A7：戴著已登記模組的人離開 15 格後 nearDoneMods=0")
    moveCar(v, g.cx, g.cy + 12)
    check(KP.Ledger.gatesForModule(555)[g.key] == true, "模組索引（L.gatesForModule）")

    local bystander = newPlayer("bystander", 100, 130)
    moveCar(v, g.cx, g.cy + 30)
    local mark = #W.sent
    step()
    local got = passesSince(p, mark)
    check(#got == 1 and got[1].mod == 555 and #got[1].gates == 1 and got[1].gates[1].key == g.key
        and got[1].gates[1].x == g.cx and got[1].gates[1].kind == rec(g).kind, "開車時推送：模組序號與登記的門（座標、種類）")
    check(#passesSince(bystander, mark) == 0, "沒戴模組的人收不到別人的登記")
    p._local = true
    KP.passes = { tag = got[1].tag, keys = {}, mod = got[1].mod, modKeys = { [g.key] = true }, gates = got[1].gates }
    check(KnoxPassAPI.willOpenFor(v, g.door) == true, "willOpenFor：駕駛的模組登記了這扇門，沒裝感應盒的車也 true")
    MODE, p._num = "client", 1
    check(not KnoxPassAPI.willOpenFor(v, g.door), "多人副玩家不沿用主玩家的模組預告")
    MODE, p._num = "server", 0
    p._watch.state = "unpowered"
    local ok, why = KnoxPassAPI.willOpenFor(v, g.door)
    check(ok == false and why == "WatchOff", "willOpenFor：手錶沒作用 → false, WatchOff")
    for _ = 1, 12 do step(function() moveCar(v, v._x, v._y - 2.5) end) end
    check(not g.door:IsOpen(), "手錶沒電：開到門前也不開")
    p._watch.state = "active"
    moveCar(v, g.cx, g.cy + 30)
    runMs(4000)
    cmd(g.owner, "settings", { key = g.key, walk = false })   -- 這扇門關掉步行感應：開車照開
    local openAt = nil
    for _ = 1, 20 do
        step(function() moveCar(v, v._x, v._y - 2.5) end)
        if g.door:IsOpen() then
            openAt = v._y - g.cy
            break
        end
    end
    check(openAt ~= nil and openAt > 8, "沒裝感應盒的車、駕駛的模組登記過：照感應盒的規則提早開門（" .. tostring(openAt) .. " 格）")
    check(rec(g).mods[555].by == "drv", "開車通過也記下模組的上次通過")

    local h = gate(300)
    local vh = makeVehicle(h.cx, h.cy + 12)
    local pas = newPlayer("pas", 0, 0)
    seat(pas, vh, 1)
    wear(pas, 556)
    cmd(h.owner, "register", { key = h.key, modIds = { 556 } })
    driver(vh, "drv2")
    moveCar(vh, h.cx, h.cy + 5)
    runMs(2000)
    check(rec(h).mods[556] ~= nil and not h.door:IsOpen(), "乘客戴著不算（和感應盒「一台車一顆」一致）")

    local k = gate(400)
    local vk = makeVehicle(k.cx, k.cy + 12, { tag = 0.5 })
    local pk = driver(vk, "drv3")
    wear(pk, 557)
    register(k, vk)
    cmd(k.owner, "register", { key = k.key, modIds = { 557 } })
    moveCar(vk, k.cx, k.cy + 7)
    step()
    check(k.door:IsOpen() and near(charge(vk), 0.49) and rec(k).mods[557].last == nil,
        "感應盒與模組都登記：感應盒開一次、只扣它一次電，模組不重開")

    local mg = gate(500)
    local rk = newPlayer("rk", 500, 102)
    wear(rk, 558)
    check(cmd(rk, "open", { key = mg.key }).why == "NotAllowed", "沒登記的模組：右鍵開門被拒")
    cmd(mg.owner, "register", { key = mg.key, modIds = { 558 } })
    res = cmd(rk, "open", { key = mg.key })
    check(res.ok == true and mg.door:IsOpen() and rec(mg).mods[558].by == "rk", "戴著已登記的模組：右鍵開門並記下上次通過")
    check(cmd(rk, "close", { key = mg.key }).ok == true and not mg.door:IsOpen(), "右鍵關門也認模組")
    rk._watch.state = "paused"
    check(cmd(rk, "open", { key = mg.key }).why == "NotAllowed", "槽位停用：右鍵開門被拒")
    rk._watch.state = "active"
    res = cmd(mg.owner, "unregister", { key = mg.key, modIds = { 558, 9999 } })
    check(res.ok and res.done == 1 and rec(mg).mods[558] == nil and KP.Ledger.gatesForModule(558)[mg.key] == nil,
        "取消登記模組：帳本與索引都拿掉，done 只算真的拿掉的")
    check(cmd(mg.owner, "unregister", { key = mg.key, modIds = { "x" } }).why == "BadArgs", "取消登記的序號不合格：BadArgs")

    local full = gate(600)
    for i = 1, 64 do KP.Ledger.addTag(full.key, rec(full), 900000 + i, { serial = "x" }) end
    local pf = newPlayer("pf", 600, 105)
    wear(pf, 559)
    check(cmd(full.owner, "register", { key = full.key, modIds = { 559 } }).why == "TooMany", "車與模組合計 64 項：再登記模組 TooMany")

    cmd(mg.owner, "register", { key = mg.key, modIds = { 558 } })
    restart()
    check(rec(mg).mods[558] ~= nil and KP.Ledger.gatesForModule(558)[mg.key] == true and KP.watchRegistered(),
        "重啟：模組登記跟著帳本存檔，索引重建")
    local item = newItem("MinidoracatKnoxPass.WatchModule")
    KP.onModuleCreate(item)
    local s = item:getModData()[KP.SERIAL_KEY]
    check(KP.isInt(s) and s >= 1 and s < 2147483647, "模組物品建立時寫入序號（OnCreate，1..2^31-2 的整數）")
    clean(from, "手錶模組")
    MinidoracatWatchAPI = nil
end

-- ===== 不會被破壞（Sensor.lua「不會被破壞」段、Server.lua H.settings 的 indestructible）=====
-- 殭屍拍門與武器打門扣耐久（D:1018-1026、1101-1104；T:1042-1057、1176-1177），伺服器每扣一下都同步給 client（D:1719-1722、
-- T:1581-1584），扣到 0 就拆：雙開門外側那片連旁邊那片、中間片只拆自己（destroyDoubleDoor，D:3010-3028），
-- 車庫門整條鏈（destroyGarageDoor，D:1190），其他只拆自己
local function batter(o, dmg)
    if not present(o) then return end
    o._health = o:getHealth() - dmg
    if isServer() then syncView(o) end
    if o._health > 0 then return end
    local list = { o }
    if o._group then
        if o._index == 1 or o._index == 4 then list[2] = o._group.pieces[o._index == 1 and 2 or 3] end
    elseif o._garage then
        list = garageChain(o)
    end
    for _, p in ipairs(list) do
        if p._square then p._square:transmitRemoveItemFromSquare(p) end
    end
end
-- client 開關門、改鎖時把自己那份狀態（含 health）送回來，伺服器照收（D:1507、1571、1589；T:1839、1868）
local function clientSync(o) o._health = o._view.health end

-- 沙盒開著或管理員替這扇門開：每一片（閘門連兩端）的耐久墊到 SHIELD_HP，原本的耐久記在 modData，關掉或拆讀頭時還原成原本的值；
-- 雙開門第 2、3 片開關時重建、耐久回預設，下一個 tick 重墊；只有管理員能逐扇開關（SP 一律可以）；
-- 搬起墊高的玩家建造門時，物品記的是墊之前的耐久
local function scenarioIndestructible()
    out("情境：不會被破壞（沙盒與管理員逐扇開關）")
    freshWorld()
    local from = #logLines + 1
    local BIG = KP.Sensor.SHIELD_HP
    local sb = SandboxVars.MinidoracatKnoxPass
    local function shielded(o) return o:getHealth() == BIG end

    -- 1. 預設關：巡檢不動耐久，打到 0 照樣拆掉（也證明假引擎的傷害會拆門）
    local a = gate(100)
    runMs(5000)
    check(a.door:getHealth() == 500 and a.door._modData.KnoxPassHp == nil, "預設關：巡檢不動耐久，不寫 modData")
    batter(a.door, 500)
    check(not present(a.door), "預設關：拍到 0 就拆掉")

    -- 2. 沙盒開：5 秒內墊高，原本的耐久記下來；超人殭屍群拍上千下也不壞；關回去照原本的值還原（不是補滿）
    local b = gate(200)
    b.door:setHealth(321)
    local _, bst = cmd(b.owner, "query", { key = b.key })
    check(bst.hp == 321 and bst.hpFull == 500, "管理視窗的耐久：現在／滿格（原版門照 maxHealth）")
    sb.Indestructible = true
    runMs(5000)
    check(shielded(b.door) and b.door._modData.KnoxPassHp == 321, "沙盒開：5 秒內墊高，原本的 321 記在 modData")
    _, bst = cmd(b.owner, "query", { key = b.key })
    check(bst.hp == 321 and bst.hpFull == 500 and bst.indestructible == true,
        "墊高時耐久照墊之前的 321（不是 10 億），視窗另外寫不會被破壞")
    clientSync(b.door)
    check(shielded(b.door), "墊高時同步給客戶端：客戶端開關門送回的也是 10 億（IsoDoor 在伺服器上 setHealth 不會自己同步）")
    for _ = 1, 1000 do batter(b.door, 105) end   -- 50 隻超人殭屍圍著拍一下（5＋2×50，D:1022-1024）× 1000
    check(present(b.door) and b.door:getHealth() > BIG / 2, "沙盒開：超人殭屍群拍 1000 下也不壞")
    runMs(5000)
    check(b.door:getHealth() == BIG - 105000, "被打掉的不到一半：巡檢不重墊")
    local c = gate(300)
    check(shielded(c.door) and c.door._modData.KnoxPassHp == 500, "沙盒開著時新裝讀頭：裝好當下就墊高")
    local _, st = cmd(c.owner, "query", { key = c.key })
    check(st.indestructible == true and st.indestructibleAll == true and st.isAdmin == false,
        "state：生效值開、沙盒對所有大門開、擁有者不是管理員")

    -- 3. 雙開門：第 2、3 片開關時重建、耐久回預設，下一個 tick 重墊（Knox Pass 開門、玩家手關都一樣）。
    --    tick 不推進時間：掃描節流擋住後面的 5 秒巡檢，證明是重建那條路墊的
    local d = gate(400, { double = true })
    check(allPieces(d, shielded), "雙開門四片都墊高")
    check(cmd(d.owner, "open", { key = d.key }).ok == true and d.door:IsOpen(), "Knox Pass 開門")
    check(d.group.pieces[2]:getHealth() == 500 and d.group.pieces[3]:getHealth() == 500, "（引擎）重建的第 2、3 片耐久回預設")
    fire("OnTick")
    check(allPieces(d, shielded), "開門後下一個 tick 就重墊")
    d.door:ToggleDoor(d.owner)
    check(not d.door:IsOpen() and d.group.pieces[2]:getHealth() == 500, "（引擎）玩家手關：第 2、3 片又重建")
    fire("OnTick")
    check(allPieces(d, shielded), "手關後下一個 tick 就重墊")
    batter(d.group.pieces[2], 2000)
    check(allPieces(d, present), "關著的雙開門中間片被打也不壞")
    -- 雙開門不會整扇一起被移除：火燒移走錨點和同側那片（伺服器 RemoveItemFromSquarePacket.java:158-159、SP RemoveTileObject，
    -- 都經 IsoObjectUtils.java:83-96）。帳本下一個 tick 刪掉，留下的另一半在下一個 tick 還原（客戶端那份也是），之後沙盒開著也不再墊；
    -- 被移走的兩片不送同步：移除封包先送出，客戶端先移掉的話，同步照索引套到同格的別的物件（GameServer.java:3017-3018、GameClient.java:1511-1512）
    local h = gate(500, { double = true })
    local h1, h2, h3, h4 = h.group.pieces[1], h.group.pieces[2], h.group.pieces[3], h.group.pieces[4]
    for _, p in ipairs({ h1, h2 }) do p._square:transmitRemoveItemFromSquare(p) end
    step()
    runMs(5000)
    check(rec(h) == nil and h3:getHealth() == 500 and h4:getHealth() == 500 and h4._view.health == 500
        and h3._modData.KnoxPassHp == nil, "錨點那一半被燒掉：帳本刪掉，留下的一半還原、之後巡檢不再墊")
    check(h1._view.health == BIG and h2._view.health == BIG, "被移走的兩片沒有送同步（客戶端的索引可能已經對到別的物件）")
    -- 玩家建造的雙開門（IsoThumpable 重建帶著 modData、health 回預設，D:2722-2736）：中間兩片原本 200，Knox Pass 開著時拆讀頭，
    -- 關門重建的中間片也照記錄還原成 200（跟墊回去之後才拆一樣），記錄清掉
    sb.Indestructible = nil
    local m = gate(1100, { double = true, cls = "IsoThumpable" })
    local mp = m.group.pieces
    mp[2]:setHealth(200)
    mp[3]:setHealth(200)
    sb.Indestructible = true
    runMs(5000)
    check(mp[2]:getHealth() == BIG and mp[2]._modData.KnoxPassHp == 200, "玩家建造的雙開門：中間片墊高，記下原本的 200")
    check(cmd(m.owner, "open", { key = m.key }).ok == true and cmd(m.owner, "uninstall", { key = m.key }).ok == true
        and not m.door:IsOpen(), "Knox Pass 開著時拆讀頭，先關上")
    check(mp[1]:getHealth() == 500 and mp[2]:getHealth() == 200 and mp[3]:getHealth() == 200 and mp[4]:getHealth() == 500
        and allPieces(m, function(p) return p._modData.KnoxPassHp == nil end),
        "拆讀頭：外側兩片回 500、重建的中間片照記錄回 200，記錄都清掉")

    -- 4. 閘門：車道與兩端的機箱一起墊（機箱被打壞會整座移除）；IsoThumpable 改耐久會同步給客戶端
    local bo = newPlayer("bo", 601, 103)
    local syncs = W.thumpSyncs
    local bl = buildBarrier(600, 100, "N", bo)
    step()
    check(shielded(bl[0]) and shielded(bl[2]) and shielded(bl[6]) and bl[0]._modData.KnoxPassHp == 1000
        and W.thumpSyncs == syncs + 1, "單臂閘門：建好登記時三片車道（原本 1000）與機箱都墊高，機箱的耐久同步一次")
    batter(bl[6], 5000)
    batter(bl[1], 5000)
    step()
    check(present(bl[6]) and present(bl[0]) and KP.Ledger.get("601,100,0N") ~= nil, "機箱與車道被打都不壞，閘門與帳本都在")
    local b6 = buildModelGate("MinidoracatKnoxPass_barrier2", 0, 6, "N", true, 700, 100, bo)
    step()
    local all6 = shielded(b6.A) and shielded(b6.B)
    for k = 1, 6 do all6 = all6 and shielded(b6.lanes[k]) end
    check(all6, "雙桿閘門：六片車道與兩端機箱都墊高")
    for _, o in ipairs({ bl[0], b6.lanes[1] }) do o._modData[KP.FULL_HP_KEY] = nil end   -- 這版之前蓋的：建造時沒記滿格
    check(KP.Barrier.fullHealth(bl[0], 4, 1000) == 1000 and KP.Barrier.fullHealth(b6.lanes[1], 8, 1500) == 1500,
        "之前蓋的閘門、模型門車道：滿格照 KP.BARRIER_HEALTH、KP.MODEL_GATES（車道 IsoDoor 的 maxHealth 是 500）")

    -- 5. 沙盒關回去：5 秒內全部還原成墊之前的值
    sb.Indestructible = nil
    runMs(5000)
    check(c.door:getHealth() == 500 and c.door._modData.KnoxPassHp == nil and bl[0]:getHealth() == 1000
        and bl[6]:getHealth() == 500 and b6.lanes[1]:getHealth() == 1500 and allPieces(d, function(p) return p:getHealth() == 500 end),
        "沙盒關回去：門、雙開門、閘門車道與機箱都還原，modData 清掉")
    check(b.door:getHealth() == 321, "被打過的門也還原成墊之前的 321")

    -- 6. 管理員逐扇開關：擁有者不能改（AdminOnly）；管理員開了當下就墊高，關掉當下還原；不合格的值 BadArgs
    local e = gate(800)
    local res
    res, st = cmd(e.owner, "settings", { key = e.key, indestructible = true })
    check(res.ok == false and res.why == "AdminOnly" and res.key == e.key and rec(e).indestructible == nil
        and e.door:getHealth() == 500, "擁有者不能開：AdminOnly（帶 key），帳本與耐久不動")
    res = cmd(e.owner, "settings", { key = e.key, range = 12, indestructible = true })
    check(res.why == "AdminOnly" and rec(e).range == nil, "連同別的設定一起送：整批不收")
    local admin = newPlayer("admin", 800, 101, { caps = { CanSetupSafehouses = true } })
    res, st = cmd(admin, "settings", { key = e.key, indestructible = true })
    check(res.ok == true and rec(e).indestructible == true and shielded(e.door) and st.indestructible == true
        and st.indestructibleAll == false and st.isAdmin == true, "管理員替這扇門開：帳本、當下墊高、state")
    _, st = cmd(e.owner, "query", { key = e.key })
    check(st.indestructible == true and st.isAdmin == false, "擁有者看得到這扇門開著，但不是管理員")
    local f = gate(900)
    runMs(5000)
    check(shielded(e.door) and f.door:getHealth() == 500, "巡檢：管理員開的門維持墊高，旁邊沒開的門不動")
    check(cmd(admin, "settings", { key = e.key, indestructible = "yes" }).why == "BadArgs" and rec(e).indestructible == true,
        "不合格的值：BadArgs，帳本不動")
    res = cmd(admin, "settings", { key = e.key, indestructible = false })
    check(res.ok == true and rec(e).indestructible == nil and e.door:getHealth() == 500, "管理員關掉：帳本不留值、當下還原")

    -- 7. 重啟：帳本記著這扇門開著；拆讀頭時還原耐久，之後巡檢不再碰它
    cmd(admin, "settings", { key = e.key, indestructible = true })
    restart()
    runMs(5000)
    check(rec(e).indestructible == true and shielded(e.door), "重啟：帳本記著這扇門開著，照樣墊高")
    batter(e.door, 1)   -- 殭屍拍一下：伺服器每一下都同步（D:1719-1722），客戶端那份是 10 億
    res = cmd(e.owner, "uninstall", { key = e.key })
    check(res.ok == true and e.door:getHealth() == 500 and e.door._modData.KnoxPassHp == nil, "拆讀頭：還原耐久")
    clientSync(e.door)
    check(e.door:getHealth() == 500, "拆讀頭後客戶端開關門：送回的是還原後的 500，不會又打不壞")
    sb.Indestructible = true
    runMs(5000)
    check(e.door:getHealth() == 500, "拆掉讀頭的門：沙盒開著也不再墊高")

    -- 8. 搬起墊高的玩家建造門（原版搬家具把耐久記進物品）：物品記墊之前的值，modData 的記錄不跟過去
    local t = gate(1000, { cls = "IsoThumpable" })
    check(shielded(t.door), "玩家建造的門也墊高")
    local saved = {}
    ISMoveableSpriteProps:saveThumpableParameters(saved, t.door)
    check(saved.health == 500 and saved.modData and saved.modData.KnoxPassHp == nil and shielded(t.door),
        "搬起來：物品記墊之前的 500、不帶 modData 的記錄，門本身不變")
    clean(from, "不會被破壞")

    -- 9. SP：只有一位玩家，當成管理員
    freshWorld("sp")
    local got = {}
    KP.clientReceive = function(command, args) got[#got + 1] = { cmd = command, args = args } end
    local door = makeDoor("IsoDoor", 100, 100)
    local me = newPlayer("me", 100, 102)
    W.locals = { me }
    fire("OnClientCommand", "MinidoracatKnoxPass", "install", me, { x = 100, y = 100, z = 0, index = 0, itemId = me._inv:AddItem(READER):getID() })
    fire("OnClientCommand", "MinidoracatKnoxPass", "settings", me, { key = "100,100,0N", indestructible = true })
    local ok = false
    for _, g in ipairs(got) do if g.cmd == "result" and g.args.cmd == "settings" and g.args.ok then ok = true end end
    check(ok and door:getHealth() == KP.Sensor.SHIELD_HP, "SP：玩家自己就能替門開，當下墊高")
end

-- 路面 KNOX PASS 字的 MOD 選項（client/RoadText.lua，2026-11-08 Workshop 玩家要求）：spriteModel 帶真的 spriteModels.txt 的模型名稱。
-- 預設不換；關掉時路面（BarrierLines）與雙桿臂模型（Barrier2Boom*，含加速版與 BarrierAnim 的姿勢通道）每一格都換成同寬、
-- 同速的沒字版本，換上的名稱在模型腳本裡真的有（名稱錯了引擎畫不出來，整支閘門消失：IsoObjectModelDrawer.java:101-103），
-- 其他格不動；每格的腳本與 tile 兩份都換（只換腳本那份時靜止的門照樣有字：E2E knoxpass-roadtext-1108x1）；
-- 再套用一次不疊加；勾回來還原；進遊戲時已經關著也照換；Lua 重載後勾著進遊戲也換回來
local function scenarioRoadText()
    out("情境：路面 KNOX PASS 字的 MOD 選項")
    freshWorld("sp")
    local models = {}
    for _, f in ipairs({ "models_knoxpass_barrier.txt", "models_knoxpass_gates.txt" }) do
        local h = assert(io.open(MEDIA .. "/../scripts/" .. f, "r"))
        for name in string.gmatch(h:read("*a"), "\n%s*model ([%w_]+)") do models["Base." .. name] = true end
        h:close()
    end
    local page, opt = nil, nil
    PZAPI = { ModOptions = {
        create = function(_, id, title)
            page = { id = id, title = title }
            function page:addTickBox(oid, label, value)
                opt = { id = oid, label = label, value = value, getValue = function(s) return s.value end }
                return opt
            end
            function page:getOption(oid) return opt and opt.id == oid and opt or nil end
            return page
        end,
        load = function() end,
    } }
    assert(loadfile(MEDIA .. "/client/MinidoracatKnoxPass/RoadText.lua"))()
    check(page and page.id == "MinidoracatKnoxPass" and opt and opt.id == "RoadText" and opt.value == true,
        "選項頁 MinidoracatKnoxPass 有 RoadText 勾選框，預設勾著")
    local sms, mgr = getScriptManager(), SpriteModelManager.getInstance()
    -- 任一份和檔案不同就記下；兩份不一樣時記成 script=…/tile=…，一定對不上預期
    local function changed()
        local out = {}
        for name, orig in pairs(SM_MODEL) do
            local ts, i = string.match(name, "^(.+)_(%d+)$")
            i = tonumber(i)
            local a = sms:getSpriteModel(name):getModelScriptName()
            local b = mgr:getTileProperties(SM_MOD_ID, ts, i % 8, math.floor(i / 8)):getModelScriptName()
            if a ~= orig or b ~= orig then out[name] = a == b and a or ("script=" .. a .. " tile=" .. b) end
        end
        return out
    end
    fire("OnGameStart")
    check(next(changed()) == nil, "勾著進遊戲：一格都不換")

    opt.value = false
    page:apply()
    local got = changed()
    local textTiles, ok = 0, true
    for name, orig in pairs(SM_MODEL) do
        local want = nil
        local fast = string.match(orig, "Fast$") or ""
        local base = string.sub(orig, 1, #orig - #fast)
        if base == "Base.MinidoracatKnoxPass_BarrierLines" or string.match(base, "^Base%.MinidoracatKnoxPass_Barrier2Boom%d$") then
            want = base .. "Plain" .. fast
            textTiles = textTiles + 1
        end
        if got[name] ~= want or (want and not models[want]) then
            ok = false
            out("    " .. name .. " " .. orig .. " -> " .. tostring(got[name]) .. "（應為 " .. tostring(want) .. "）")
        end
    end
    check(ok and textTiles > 0, "取消勾選套用：有字的 " .. textTiles .. " 格換成同寬同速的沒字版本、模型腳本裡都有，其他格不動")
    check(got["MinidoracatKnoxPass_barrier2_33"] == "Base.MinidoracatKnoxPass_Barrier2Boom6Plain"
        and got["MinidoracatKnoxPass_barrier2_5"] == "Base.MinidoracatKnoxPass_Barrier2Boom6Plain"
        and got["MinidoracatKnoxPassFast_barrier2_5"] == "Base.MinidoracatKnoxPass_Barrier2Boom6PlainFast",
        "BarrierAnim 的姿勢通道與中間片指名的靜止模型（雙桿 6N 的 32＋1、HOST 5，含加速版）也換：補播與靜止時同樣沒字")
    page:apply()
    local again, same = changed(), true
    for name, m in pairs(got) do if again[name] ~= m then same = false end end
    check(same, "關著再套用一次：不疊加")

    opt.value = true
    page:apply()
    check(next(changed()) == nil, "勾回來套用：每一格回到原本的模型")

    opt.value = false
    fire("OnGameStart")
    check(changed()["MinidoracatKnoxPass_barrier_0"] == "Base.MinidoracatKnoxPass_BarrierLinesPlain",
        "進遊戲時已經關著：單臂閘門車道 1 的路面直接是沒字的版本")

    -- Lua 重載：SpriteModel 是 Java 物件、換過的名稱還在，新的 Lua 狀態不知道換過哪些
    handlers.OnGameStart = nil
    assert(loadfile(MEDIA .. "/client/MinidoracatKnoxPass/RoadText.lua"))()
    fire("OnGameStart")
    check(opt.value == true and next(changed()) == nil, "Lua 重載後勾著進遊戲：上一次換掉的每一格都換回有字的模型")
    PZAPI = nil
end

-- 地下室的門（Workshop 玩家 2026-11-08 回報：SP、原版地下室，console 每 5 秒一筆 ArrayIndexOutOfBoundsException）：
-- 引擎的室內判定不收負樓層（見上方 IsoRegions 的 mock）。修正前每 5 秒的巡檢（Sensor.lua syncRegions）替地下室門的每一片
-- 查一次，引擎每次記一大段錯誤；例外不中斷 Lua，同一輪的「不會被破壞」照樣墊高。裝了讀頭的地下室門：裝得上、Knox Pass
-- 開得了；巡檢不讓引擎記錯誤；中途打開「不會被破壞」照樣墊高；地下室那格不寫室內判定；地下室的車庫門「算室內」寫不支援、勾不了
local function scenarioBasement()
    out("情境：地下室的門")
    freshWorld()   -- 巡檢是伺服器那段程式（Sensor.lua），SP 跑的是同一段
    local sb = SandboxVars.MinidoracatKnoxPass
    local base = makeDoor("IsoDoor", 700, 100, { z = -1 })
    square(700, 100, -1)._grid = true
    local owner = newPlayer("owner700", 700, 102, { z = -1 })
    local reader = owner._inv:AddItem(READER)
    local res = cmd(owner, "install", { x = 700, y = 100, z = -1, index = base:getObjectIndex(), itemId = reader:getID() })
    check(res.ok == true and KP.Ledger.get(res.key) ~= nil, "地下室的門裝得上讀頭")
    check(cmd(owner, "open", { key = res.key }).ok == true and base:IsOpen(), "擁有者用 Knox Pass 開地下室的門")
    sb.Indestructible = true
    runMs(5250)
    sb.Indestructible = nil
    check(W.engineErrors == 0, "每 5 秒的巡檢不讓引擎記錯誤（地下室的門不查引擎的室內判定）：" .. W.engineErrors .. " 筆")
    check(base:getHealth() == KP.Sensor.SHIELD_HP, "中途打開「不會被破壞」：地下室的門照樣墊高")
    check(W.regions["700,100,-1"] == nil, "地下室那格不寫室內判定")
    local gg = makeGarage(740, 100, -1)
    local gowner = newPlayer("garage740", 741, 102, { z = -1 })
    local gres = cmd(gowner, "install", { x = 740, y = 100, z = -1, index = gg.pieces[1]:getObjectIndex(),
        itemId = gowner._inv:AddItem(READER):getID() })
    local _, gs = cmd(gowner, "query", { key = gres.key })
    check(gres.ok == true and gs ~= nil and gs.indoorSupport == "no"
        and cmd(gowner, "settings", { key = gres.key, indoor = true }).why == "BadArgs",
        "地下室的車庫門：裝得上讀頭，「算室內」寫不支援、勾不了（引擎不記地下室的室內判定）")
end

-- 42.22 撬棍強開：裝了讀頭的門 ISForceOpen.attempt 一律回 "fail"、不呼叫原函式（＝不扣血、不開鎖）；沒讀頭的門、
-- 不是門的物件、拆掉讀頭後照呼叫原函式一次（Server.lua）
local function scenarioForceOpen()
    out("情境：撬棍強開")
    freshWorld()
    local from = #logLines + 1
    local thief = newPlayer("thief", 101, 101)
    local function force(o)   -- 回 attempt 的結果、原函式被呼叫了幾次
        local before = ISForceOpen.calls
        local r = ISForceOpen.attempt({ object = o, character = thief })
        return r, ISForceOpen.calls - before
    end
    local function denied(o) local r, n = force(o); return r == "fail" and n == 0 end
    local function passed(o) local r, n = force(o); return r == "orig" and n == 1 end
    local a = gate(100, { double = true })
    cmd(a.owner, "lock", { key = a.key, on = true })
    check(denied(a.group.pieces[3]) and allPieces(a, function(p) return p._modData.CustomLock == true end),
        "Knox 上鎖的雙開門：撬哪一片都回 fail、不呼叫原函式，鎖不動")
    local b = gate(200, { cls = "IsoThumpable" })
    cmd(b.owner, "lock", { key = b.key, on = true })
    local c = gate(300, { garage = true, click = 2 })
    check(denied(b.door) and b.door:isLockedByKey() and denied(c.group.pieces[3]), "玩家建造的門、車庫門鏈同樣撬不開")
    check(denied(gate(400).door), "裝了讀頭、沒開門鎖：也不給撬")
    check(passed(makeDoor("IsoDoor", 500, 100, { lockedByKey = true })) and passed({}), "沒裝讀頭的門、不是門的物件交給原函式")
    check(cmd(b.owner, "uninstall", { key = b.key }).ok == true and passed(b.door), "拆掉讀頭後照原版")
    restart()
    check(denied(a.group.pieces[2]), "重開伺服器後照樣擋")
    clean(from, "撬棍強開")
end

-- 隔著關著、看得穿的 Knox Pass 門開槍（shared/ShootThrough.lua）：開槍那一刻暫開，下一次 OnTick 關回
local function scenarioShootThrough()
    out("情境：隔著看得穿的門開槍")
    freshWorld("sp")
    local from = #logLines + 1
    local me = newPlayer("me", 220, 104)
    me._local = true
    W.locals = { me }
    local function gun(aimed)   -- 射程 20：命中名單 20 格，加中間片到門端 5 格
        return { isAimedFirearm = function() return aimed ~= false end, getMaxRange = function() return 20 end,
            getRangeMod = function() return 1 end }
    end
    local arm = buildBarrier(200, 100, "N", me)   -- 單臂閘門：車道 0..2
    local mesh = buildModelGate("MinidoracatKnoxPass_gate_a", 0, 6, "N", true, 210, 100, me).lanes   -- 鐵網大門 A
    local steel = buildModelGate("MinidoracatKnoxPass_slide1_b34l", 0, 3, "N", true, 230, 100, me, "L").lanes   -- 鋼板滑動門
    local far = buildBarrier(300, 100, "N", me)   -- 有追蹤（120 格內），在射程外
    local map = makeDoor("IsoDoor", 240, 100)     -- 地圖上看得穿的門，沒有 Knox Pass
    map._flags = { doorTrans = true }
    step()
    local see = { arm[0], arm[1], arm[2] }
    for k = 1, 6 do see[#see + 1] = mesh[k] end
    local others = { steel[1], steel[2], steel[3], far[0], far[1], far[2], map }
    local function all(list, fn)
        for _, o in ipairs(list) do if not fn(o) then return false end end
        return true
    end
    local function isOpen(o) return o:IsOpen() end
    local function isClosed(o) return not o:IsOpen() end
    local names = {}
    for _, o in ipairs(see) do names[o] = o:getSprite():getName() end
    check(all(see, isClosed) and all(others, isClosed), "開槍前門都關著")

    fire("OnWeaponSwingHitPoint", me, gun())
    check(all(see, isOpen) and all(see, function(o) return o._view.open == false and o:getSprite():getName() == names[o] end),
        "開槍那一刻：射程內 Knox Pass 看得穿的門片（閘門、鐵網大門）當成開著；只改欄位，不同步、不換圖")
    check(all(others, isClosed), "鋼板滑動門、射程外的閘門、沒有 Knox Pass 的地圖門照樣關著")
    fire("OnWeaponSwingHitPoint", me, gun())   -- 同一槍觸發兩次（實機 shootgate-sp 1201d）
    check(all(see, isOpen), "同一槍第二次觸發：門片照樣開著")
    local host = mesh[KP.hostLane(6)]
    fire("OnTick")
    check(all(see, isClosed) and all(others, isClosed), "下一次 OnTick 全部關回")
    local lx, ly = arm[1]:getSquare():getX(), arm[1]:getSquare():getY()   -- 北向門線 y = ly
    local pushing, inside, along = newZombie(lx, ly - 1), newZombie(lx, ly), newZombie(lx + 1, ly - 1)
    local dying, corpse = newZombie(lx - 1, ly - 1), newZombie(lx + 1, ly)
    fire("OnWeaponSwingHitPoint", me, gun())
    pushing._y = ly + 0.2              -- 暫開這一幀從北邊穿過門線
    inside._y = ly - 0.3               -- 從南邊穿到北邊
    along._x = lx + 1.9                -- 沿門線走，沒過線
    dying._y, dying._dead = ly + 0.2, true                        -- 這一槍打死、還沒變屍體
    corpse._y, corpse._dead, corpse._gone = ly - 0.2, true, true  -- 這一幀已變屍體移出世界
    fire("OnTick")
    check(pushing._x == lx + 0.5 and pushing._y == ly - 0.5 and inside._y == ly + 0.5,
        "暫開那一幀跨過暫開門線的殭屍放回開槍那一刻的位置（兩個方向都擋）")
    check(dying._y == ly - 0.5, "這一幀被打死、還沒變屍體的也放回（屍體躺在門外）")
    check(along._x == lx + 1.9 and along._y == ly - 0.5 and corpse._y == ly - 0.2, "沒跨門線的照牠走；已移出世界的不碰")
    check(pushing._sq == pushing:getCurrentSquare() and pushing._sq:getY() == ly - 1,
        "放回時連角色記的格子一起改回（isExistInTheWorld 看它，不然找不到牠）")
    fire("OnWeaponSwingHitPoint", me, gun())
    fire("OnWeaponHitCharacter", me, pushing, gun(), 1)
    check(all(see, isClosed), "打到第一個角色就關回：多人的擊退終點在這之後才算，看得到門")
    -- 關著的門本來就擋不住的照牠走：NoClip 的本機玩家、不碰撞的（上車、倒地）；暫開後被拆掉的那片也不算門
    local ghost, lying, hole = newPlayer("ghost", lx - 1, ly - 1), newZombie(lx, ly - 1), newZombie(lx + 1, ly - 1)
    ghost._local, ghost._noclip, lying._noCollide = true, true, true
    fire("OnWeaponSwingHitPoint", me, gun())
    local sq2, idx2 = arm[2]:getSquare(), arm[2]:getObjectIndex() + 1
    table.remove(sq2._objects, idx2)   -- 引擎移出格子時不清 square（IsoObject.java:4580-4585）
    ghost._y, lying._y, hole._y = ly + 0.2, ly + 0.2, ly + 0.2
    fire("OnTick")
    table.insert(sq2._objects, idx2, arm[2])
    check(ghost._y == ly + 0.2 and lying._y == ly + 0.2 and hole._y == ly + 0.2,
        "NoClip 玩家、不碰撞的角色、走過剛被拆掉那片的：照牠走，不放回")
    check(not arm[1]:isAnimating() and not host:isAnimating() and arm[1]._smName == nil,
        "關回排在動畫補播之前：BarrierAnim 沒看到開關變化，不播開門動畫")

    local stranger = newPlayer("stranger", 221, 104)   -- 線上別人的角色（不是本機玩家）
    fire("OnWeaponSwingHitPoint", stranger, gun())
    fire("OnWeaponSwingHitPoint", me, gun(false))
    fire("OnWeaponSwingHitPoint", newZombie(220, 104), gun())
    check(all(see, isClosed), "別人開槍、近戰武器、殭屍：都不動門")

    local mate = newPlayer("mate", 222, 104)   -- 分割畫面的第二位本機玩家
    mate._local = true
    W.locals = { me, mate }
    fire("OnWeaponSwingHitPoint", me, gun())
    fire("OnWeaponSwingHitPoint", mate, gun(false))
    check(all(see, isClosed), "分割畫面：同一批更新裡另一位本機玩家近戰出手時，上一槍暫開的已關回")
    fire("OnWeaponSwingHitPoint", me, gun())
    fire("OnSave")
    check(all(see, isClosed), "暫開到 OnTick 之間存檔：先關回，存檔裡不會是開著")
    W.debugOpts["Threading.Animation"] = true
    fire("OnWeaponSwingHitPoint", me, gun())
    check(all(see, isClosed), "除錯選項背景動畫執行緒開著（命中先算完、事件晚到）：不暫開，照原版擋子彈")
    W.debugOpts["Threading.Animation"] = nil
    W.locals = { me }

    arm[1]:ToggleDoor(me)   -- 真的開著的門：開槍後照樣開著
    runMs(4250)
    fire("OnWeaponSwingHitPoint", me, gun())
    step()
    check(arm[0]:IsOpen() and arm[1]:IsOpen() and arm[2]:IsOpen() and all({ mesh[1], mesh[6] }, isClosed),
        "本來就開著的門不會被關上；暫開的照樣關回")
    -- 西向門（門線＝那一格的西緣）。只跟開槍那一刻在旁邊的門片比：從這座門邊瞬移過遠處那座門的門線（測試才走得出來，
    -- 等於樓上樓下的門片）不放回
    local west = buildBarrier(236, 90, "W", me)   -- 車道 5、4、3 在 y＝90、91、92，門柱在 93
    step()
    local diag, past, warp = newZombie(235, 91), newZombie(235, 93), newZombie(235, 90)
    fire("OnWeaponSwingHitPoint", me, gun())
    check(west[4]:IsOpen() and mesh[3]:IsOpen(), "西向閘門與鐵網大門都暫開")
    diag._x, diag._y = 236.3, 91.9   -- 斜著過 x＝236，在 y≈91.75（車道 4）
    past._x, past._y = 236.2, 93.8   -- 過 x＝236 的地方在 y≈93.7：門柱那格，不是車道
    warp._x, warp._y = 212.5, 100.3  -- 跨鐵網大門的門線（y＝100）在 x≈213.2
    fire("OnTick")
    check(diag._x == 235.5 and diag._y == 91.5, "西向門：斜著穿過門線，x、y 都放回")
    check(past._x == 236.2 and past._y == 93.8, "西向門：從門端外面過門線延長線的照牠走")
    check(warp._x == 212.5 and warp._y == 100.3, "只跟開槍那一刻在旁邊的門片比：遠處（樓上樓下）的門片不算")
    clean(from, "隔著看得穿的門開槍（SP）")

    freshWorld()   -- 專用伺服器：沒有 BarrierAnim，命中封包也會觸發這個事件（PlayerHitPacket.java:225）
    from = #logLines + 1
    local lanes = buildBarrier(200, 100, "N", newPlayer("builder", 201, 103))
    fire("OnWeaponSwingHitPoint", newPlayer("shooter", 201, 104), gun())
    step()
    check(not lanes[0]:IsOpen() and not lanes[1]:IsOpen(), "專用伺服器：不動門")
    clean(from, "隔著看得穿的門開槍（伺服器）")
end

-- 讀頭的汽車電瓶（使用者 2026-11-12）：能管理的人裝上／取下，伺服器重驗；沒有電網與發電機時每開一次扣 0.5%（滿電 200 次），
-- 有電網不扣；扣到不夠就不開；電瓶不會跟著讀頭或門消失
local function scenarioBattery()
    out("情境：讀頭的汽車電瓶")
    freshWorld()
    local from = #logLines + 1
    local sb = SandboxVars.MinidoracatKnoxPass
    local B2 = "Base.CarBattery2"
    local function uses(g) return rec(g).battery and rec(g).battery.uses end
    local function mark(g) return g.door._modData.KnoxPassBattery end
    local function reopen(g)   -- 關好再用 Knox Pass 開一次，回 open 的結果
        cmd(g.owner, "close", { key = g.key })
        return cmd(g.owner, "open", { key = g.key })
    end

    local a = gate(100, { power = false })
    check(cmd(a.owner, "open", { key = a.key }).why == "NoPower" and not a.door:IsOpen(), "（前提）沒電網、沒電瓶：不開，NoPower")
    local v = makeVehicle(a.cx, a.cy + 30, { tag = 0.5 })
    register(a, v)
    KP.passes = { tag = v._parts.KnoxPassTag._item:getID(), keys = { [a.key] = true } }
    check(select(2, KnoxPassAPI.willOpenFor(v, a.door)) == "NoPower", "（前提）willOpenFor：NoPower")

    -- 被拒的都不動物品、不動帳本
    local stranger = newPlayer("stranger", 100, 102)
    local sbat = stranger._inv:AddItem(newItem(B2, 1))
    local screw = a.owner._inv:AddItem("Base.Screwdriver")
    local bat = a.owner._inv:AddItem(newItem(B2, 0.62))
    bat:setCondition(87)
    a.owner._y = 120
    local farWhy = cmd(a.owner, "battery", { key = a.key, itemId = bat:getID() }).why
    a.owner._y = 102
    check(cmd(stranger, "battery", { key = a.key, itemId = sbat:getID() }).why == "NotOwner"
        and cmd(stranger, "battery", { key = a.key }).why == "NotOwner"
        and cmd(a.owner, "battery", { key = a.key, itemId = screw:getID() }).why == "NoBattery"
        and cmd(a.owner, "battery", { key = a.key, itemId = sbat:getID() }).why == "NoBattery"
        and cmd(a.owner, "battery", { key = a.key, itemId = "x" }).why == "BadArgs"
        and cmd(a.owner, "battery", { key = a.key }).why == "NoBattery" and farWhy == "TooFar"
        and countType(stranger._inv, B2) == 1 and countType(a.owner._inv, B2) == 1 and uses(a) == nil and mark(a) == nil,
        "陌生人、不是電瓶、別人身上的電瓶、亂填、沒裝就取下、站太遠：都被拒，物品與帳本不動")
    seat(a.owner, v, 1)
    check(cmd(a.owner, "battery", { key = a.key, itemId = bat:getID() }).why == "InVehicle", "坐在車上不能裝")
    unseat(a.owner)
    a.owner._x, a.owner._y = 100, 102
    local dsq, findAt, whys = a.door:getSquare(), KP.Gates.findAt, {}
    W.safehouse[dsq] = { someoneElse = true }
    whys[1] = cmd(a.owner, "battery", { key = a.key, itemId = bat:getID() }).why
    W.safehouse[dsq] = nil
    W.unloaded["100,100,0"] = true
    whys[2] = cmd(a.owner, "battery", { key = a.key, itemId = bat:getID() }).why
    W.unloaded["100,100,0"] = nil
    KP.Gates.findAt = function() return false end
    whys[3] = cmd(a.owner, "battery", { key = a.key, itemId = bat:getID() }).why
    KP.Gates.findAt = findAt
    check(whys[1] == "Safehouse" and whys[2] == "NotLoaded" and whys[3] == "NoGate"
        and countType(a.owner._inv, B2) == 1 and uses(a) == nil and mark(a) == nil,
        "門在別人的安全屋、門沒載入、門不見了：都被拒，物品與帳本不動")
    runMs(10250)

    local res, st = cmd(a.owner, "battery", { key = a.key, itemId = bat:getID() })
    check(res.ok == true and res.cmd == "batteryIn" and countType(a.owner._inv, B2) == 0 and near(uses(a), 0.62)
        and rec(a).battery.cond == 87 and rec(a).battery.type == B2 and mark(a) == true,
        "擁有者裝上：電瓶離開物品欄，帳本記型號、電量、耐久，錨點標記 true")
    check(st and st.battery == 62 and st.batteryReady == true and st.batteryOpens == 124 and st.powered == false,
        "管理視窗的 state：62%、夠開、還能開 124 次")
    check(KnoxPassAPI.willOpenFor(v, a.door) == true, "willOpenFor：電瓶夠開一次就回 true")
    local extra = a.owner._inv:AddItem(newItem("Base.CarBattery1", 1))
    check(cmd(a.owner, "battery", { key = a.key, itemId = extra:getID() }).why == "BatteryPresent"
        and countType(a.owner._inv, "Base.CarBattery1") == 1, "已經有電瓶：第二顆被拒、留在身上")

    runMs(10250)   -- 過了開不了的重試間隔（3 秒）與指令頻率視窗（10 秒 20 次）；下面每段前同理
    local tx = W.modDataTx
    check(cmd(a.owner, "open", { key = a.key }).ok == true and a.door:IsOpen() and near(uses(a), 0.615),
        "沒電網：用電瓶開門，扣 0.5%")
    check(reopen(a).ok == true and near(uses(a), 0.61) and W.modDataTx == tx, "再開一次再扣 0.5%；夠不夠沒變，不重送錨點標記")
    square(100, 100, 0)._grid = true
    check(reopen(a).ok == true and near(uses(a), 0.61), "有電網：照開、不扣電瓶")
    square(100, 100, 0)._grid = nil
    sb.RequirePower = false
    check(reopen(a).ok == true and near(uses(a), 0.61), "沙盒不需要供電：照開、不扣電瓶")
    sb.RequirePower = nil
    runMs(10250)
    sb.BatteryDrainPercent = 200
    check(reopen(a).ok == true and near(uses(a), 0.60), "耗電倍率 200：一次扣 1%")
    sb.BatteryDrainPercent = 0
    local _, st0 = cmd(a.owner, "query", { key = a.key })
    check(reopen(a).ok == true and near(uses(a), 0.60) and st0.batteryReady == true and st0.batteryOpens == nil,
        "耗電倍率 0：不扣，state 不給次數")
    sb.BatteryDrainPercent = nil

    -- 扣到不夠：最後一次照開，之後不開；標記只在跨過門檻時送一次
    runMs(10250)
    rec(a).battery.uses = 0.005
    tx = W.modDataTx
    check(reopen(a).ok == true and near(uses(a), 0) and mark(a) == false and W.modDataTx == tx + 1,
        "剩剛好一次的電：照開、扣到 0，錨點標記改 false、送一次")
    cmd(a.owner, "close", { key = a.key })
    runMs(10250)
    local r2 = cmd(a.owner, "open", { key = a.key })
    local _, st2 = cmd(a.owner, "query", { key = a.key })
    check(r2.why == "NoPower" and not a.door:IsOpen() and st2.battery == 0 and st2.batteryReady == false
        and select(2, KnoxPassAPI.willOpenFor(v, a.door)) == "NoPower", "沒電的電瓶：不開（NoPower），state 與 willOpenFor 跟著")

    -- 沙盒調高耗電讓標記過時：下一次開門失敗時跟著改
    rec(a).battery.uses = 0.008
    cmd(a.owner, "battery", { key = a.key })   -- 取下再裝，讓標記回到 true
    local back = a.owner._inv:getFirstTypeRecurse(B2)
    check(back ~= nil and near(back:getCurrentUsesFloat(), 0.008) and back:getCondition() == 87 and uses(a) == nil and mark(a) == nil
        and logHas("battery out key=" .. a.key .. " uses=0.008", from),
        "取下：做回同型號、電量、耐久的電瓶放進物品欄，帳本與標記清掉，log 寫出取下時的電量")
    cmd(a.owner, "battery", { key = a.key, itemId = back:getID() })
    sb.BatteryDrainPercent = 500
    runMs(10250)
    check(mark(a) == true and cmd(a.owner, "open", { key = a.key }).why == "NoPower" and mark(a) == false and near(uses(a), 0.008),
        "耗電倍率調高後不夠開一次：不開、不扣，過時的標記改成 false")
    sb.BatteryDrainPercent = nil

    runMs(10250)
    -- 登記的車開過去（感應掃描開的門）：車停在範圍內撐著門只扣一次，關門後再靠近才再扣
    local d = gate(300, { power = false })
    local full = d.owner._inv:AddItem(newItem(B2, 1))
    cmd(d.owner, "battery", { key = d.key, itemId = full:getID() })
    local vd = car(d, 3, { tag = 0.5 })
    register(d, vd)
    driver(vd)
    step()
    check(d.door:IsOpen() and near(uses(d), 0.995), "登記的車靠近：感應開門，扣一次")
    runMs(10000)
    check(d.door:IsOpen() and near(uses(d), 0.995), "車停在範圍內撐著門 10 秒：不再扣")
    moveCar(vd, vd._x, vd._y + 40)
    runMs(3000)
    moveCar(vd, d.cx, d.cy + 3)
    step()
    check(d.door:IsOpen() and near(uses(d), 0.99), "關門後再靠近：再扣一次")
    moveCar(vd, vd._x, vd._y + 40)

    runMs(10250)
    -- 共同管理者能裝，分享的成員不能
    local c = gate(200, { power = false })
    rec(c).co = { comgr = true }
    rec(c).share = "faction"
    W.factions[#W.factions + 1] = { owner = c.owner._name, members = { member = true } }
    local comgr, member = newPlayer("comgr", 200, 102), newPlayer("member", 200, 102)
    local cb, mb = comgr._inv:AddItem(newItem(B2, 0.1)), member._inv:AddItem(newItem(B2, 0.5))
    check(cmd(member, "battery", { key = c.key, itemId = mb:getID() }).why == "NotOwner"
        and cmd(comgr, "battery", { key = c.key, itemId = cb:getID() }).ok == true and uses(c) == 0.1,
        "分享的陣營成員不能裝；共同管理者能裝（電量對齊到電瓶的一格：float 讀到 0.100000001）")
    local _, stc = cmd(c.owner, "query", { key = c.key })
    check(stc.battery == 10 and stc.batteryOpens == 20, "10% 的電瓶：還能開 20 次（不對齊會算成 19）")
    check(cmd(member, "open", { key = c.key }).ok == true and near(uses(c), 0.095), "分享的成員照樣能開門，扣電瓶")

    -- 重開伺服器：電瓶還在
    restart()
    check(near(uses(c), 0.095) and near(uses(a), 0.008) and near(uses(d), 0.99), "重開伺服器後帳本的電瓶還在")

    -- 拆讀頭：電瓶退給拆的人；門被移走：電瓶落在錨點那格
    local n = countType(c.owner._inv, B2)
    c.owner._inv:AddItem("Base.Screwdriver")
    cmd(c.owner, "close", { key = c.key })
    check(cmd(c.owner, "uninstall", { key = c.key }).ok == true and countType(c.owner._inv, B2) == n + 1
        and near(c.owner._inv:getFirstTypeRecurse(B2):getCurrentUsesFloat(), 0.095) and W.dropped[B2] == nil,
        "拆讀頭：電瓶連同讀頭退給拆的人，不落地")
    check(logHas("reader removed key=" .. c.key, from) and logHas("battery=" .. B2, from), "拆讀頭的 log 寫出退回的電瓶")
    a.door._square:transmitRemoveItemFromSquare(a.door, false)
    step()
    check(rec(a) == nil and W.dropped[B2] == 1 and W.dropSq == square(100, 100, 0) and near(W.dropItem:getCurrentUsesFloat(), 0.008)
        and W.dropItem:getCondition() == 87 and logHas("battery dropped", from),
        "門被移走：帳本刪除，電瓶照原本的電量與耐久落在錨點那格")
    KP.passes = nil
    clean(from, "讀頭的汽車電瓶")
end

-- 伺服器不信門片 modData 裡 Knox Pass 自己的記錄（客戶端改得到，ObjectModDataPacket.java:50-72）：上 Knox 門鎖前的鎖別記帳本
-- （rec.was，Sensor.lua S.lockKnox）、錨點判斷看帳本（ReaderPost.lua R.anchorKey）、墊高耐久的記錄被洗掉時還原成滿格
-- （Sensor.lua shieldOne）。另含門開著時關門鎖的兩條路（X1 拆讀頭、X2 用手關）與帳本 version 1 存檔的搬移
local function scenarioModDataTrust()
    out("情境：門片 modData 不當依據")
    local from = #logLines + 1
    local function st(d) return "locked=" .. tostring(d._locked) .. " byKey=" .. tostring(d._lockedByKey) end
    local function version1()   -- 存檔、把帳本降回 version 1、重開（升級前的存檔）
        saveWorld()
        SAVE.MinidoracatKnoxPass.state.version = 1
        bootMod()
    end
    local function knoxOpen(g)
        local v = car(g, 3, { tag = 0.5 })
        register(g, v)
        driver(v)
        step()
        return v
    end
    local function knoxClose(v)
        moveCar(v, v._x, v._y + 40)
        runMs(3000)
    end

    -- 有鑰匙的人用手開關（引擎清鎖）→ 巡檢補鎖 → 關門鎖／拆讀頭：原本的鑰匙鎖要在（巡檢不重記原本的鎖）
    for _, how in ipairs({ "lockoff", "uninstall" }) do
        freshWorld()
        local g = gate(100, { lockedByKey = true, keyId = 4242 })
        cmd(g.owner, "lock", { key = g.key, on = true })
        local holder = newPlayer("holder", 100, 101)
        holder._inv:AddItem(newKey(4242))
        g.door:ToggleDoor(holder)
        g.door:ToggleDoor(holder)
        runMs(5250)
        if how == "lockoff" then
            cmd(g.owner, "lock", { key = g.key, on = false })
        else
            g.owner._inv:AddItem("Base.Screwdriver")
            cmd(g.owner, "uninstall", { key = g.key })
        end
        check(g.door._lockedByKey == true and g.door._modData.CustomLock == nil,
            "原本鑰匙鎖、有鑰匙的人手開手關過（" .. how .. "）：原本的鑰匙鎖還在，CustomLock 拿掉")
    end
    freshWorld()
    local m = gate(100, { locked = true })
    cmd(m.owner, "lock", { key = m.key, on = true })
    m.door._locked, m.door._lockedByKey = false, false   -- 引擎清鎖（柵欄門試開之類）
    runMs(5250)
    cmd(m.owner, "lock", { key = m.key, on = false })
    check(m.door._locked == true and m.door._lockedByKey == false, "原本只有 locked：引擎清鎖、補鎖後關門鎖，回到只有 locked")

    -- 門片 modData 的 KnoxPassLocked 和帳本不一致：照帳本還原
    freshWorld()
    local g = gate(100, { lockedByKey = true, keyId = 4242 })
    cmd(g.owner, "lock", { key = g.key, on = true })
    g.door._modData.KnoxPassLocked = true
    cmd(g.owner, "lock", { key = g.key, on = false })
    check(g.door._lockedByKey == true, "門片記錄和帳本不一致（上鎖後）：關門鎖照帳本，原本的鑰匙鎖還在")
    freshWorld()
    g = gate(100)
    cmd(g.owner, "lock", { key = g.key, on = true })
    g.door._modData.KnoxPassLocked = nil
    g.owner._inv:AddItem("Base.Screwdriver")
    cmd(g.owner, "uninstall", { key = g.key })
    check(g.door._lockedByKey == false and g.door._locked == false, "門片記錄和帳本不一致（上鎖後）：拆讀頭照帳本，Knox 補的鑰匙鎖拿掉")
    freshWorld()
    g = gate(100, { lockedByKey = true, keyId = 4242 })
    g.door._modData.KnoxPassLocked = true   -- 還沒上 Knox 門鎖時就不一致
    cmd(g.owner, "lock", { key = g.key, on = true })
    cmd(g.owner, "lock", { key = g.key, on = false })
    check(g.door._lockedByKey == true, "門片記錄和帳本不一致（上鎖前）：開關門鎖照帳本，原本的鑰匙鎖還在")
    freshWorld()
    g = gate(100, { lockedByKey = true, keyId = 4242 })
    g.door._modData.KnoxPassLocked = true   -- 沒開 Knox 門鎖的門
    local v = knoxOpen(g)
    check(g.door:IsOpen(), "（前置）Knox Pass 開門")
    knoxClose(v)
    check(not g.door:IsOpen() and g.door._lockedByKey == true, "沒開門鎖的門、門片記錄和帳本不一致：Knox 開關一次照原本的鑰匙鎖鎖回")

    -- 帳本 version 1 的存檔（原本的鎖別只在 modData）：門第一次被碰到時搬進帳本，之後再改 modData 沒影響
    for _, c in ipairs({
        { name = "原本沒鎖", kl = true, want = function(d) return not d._locked and not d._lockedByKey end },
        { name = "原本只有 locked", opts = { locked = true }, kl = 1, want = function(d) return d._locked and not d._lockedByKey end },
        { name = "原本鑰匙鎖", opts = { lockedByKey = true, keyId = 4242 }, want = function(d) return d._lockedByKey end },
    }) do
        freshWorld()
        g = gate(100, c.opts)
        cmd(g.owner, "lock", { key = g.key, on = true })
        rec(g).was = nil
        g.door._modData.KnoxPassLocked = c.kl
        version1()
        runMs(5250)
        g.door._modData.KnoxPassLocked = (c.kl == nil) and true or nil
        cmd(g.owner, "lock", { key = g.key, on = false })
        check(c.want(g.door) and g.door._modData.CustomLock == nil and rec(g).oldLock == nil,
            "帳本 version 1、" .. c.name .. "：巡檢搬進帳本，之後關門鎖照原本的鎖還原")
    end
    -- 升級當下門正被 Knox 開著（非車庫門：舊版開門時已清掉 modData 的記錄，原本的鎖在 rec.keyed）
    for _, c in ipairs({
        { name = "原本鑰匙鎖", opts = { lockedByKey = true, keyId = 4242 }, want = function(d) return d._lockedByKey end },
        { name = "原本只有 locked", opts = { locked = true }, want = function(d) return d._locked and not d._lockedByKey end },
        { name = "原本沒鎖", want = function(d) return not d._locked and not d._lockedByKey end },
    }) do
        freshWorld()
        g = gate(100, c.opts)
        cmd(g.owner, "lock", { key = g.key, on = true })
        v = knoxOpen(g)
        check(g.door:IsOpen(), "（前置）" .. c.name .. "：Knox 開門")
        rec(g).was = nil
        version1()
        knoxClose(v)
        check(not g.door:IsOpen() and g.door._lockedByKey and g.door._modData.CustomLock == true,
            "（前置）" .. c.name .. "：升級後關好、鎖回 Knox 門鎖")
        cmd(g.owner, "lock", { key = g.key, on = false })
        check(c.want(g.door), "帳本 version 1、升級當下 Knox 開著（" .. c.name .. "）：之後關門鎖照原本的鎖還原")
    end
    -- 車庫門鏈 Knox 開著、門鎖已關還沒等到關好（unlockOnClose），這時升級
    freshWorld()
    local a = gate(100, { garage = true })
    cmd(a.owner, "lock", { key = a.key, on = true })
    step()
    cmd(a.owner, "open", { key = a.key })
    cmd(a.owner, "lock", { key = a.key, on = false })
    check(a.door:IsOpen() and rec(a).unlockOnClose == true, "（前置）車庫門鏈 Knox 開著、門鎖待關")
    rec(a).was = nil
    for _, p in ipairs(a.group.pieces) do p._modData.KnoxPassLocked = 1 end   -- 舊版記在每片
    version1()
    runMs(15000)
    -- MP 車庫門回不到只有 locked（客戶端回送 locked=false，zombielock-mp Z6）：只看鑰匙鎖與 CustomLock
    check(allPieces(a, function(p) return not p:IsOpen() and not p._lockedByKey and p._modData.CustomLock == nil end),
        "帳本 version 1、車庫門鏈門鎖待關：升級後關好，Knox 補的鑰匙鎖與 CustomLock 拿掉（關好時 " .. st(a.door) .. "）")

    -- 錨點的讀頭標記被刪掉後錨點被移走：帳本照樣刪（同一格之後放上的門不會被當成登記的門）
    freshWorld()
    g = gate(100)
    g.door._modData.KnoxPassReader = nil
    g.door._square:transmitRemoveItemFromSquare(g.door, false)
    step(); step()
    check(rec(g) == nil, "錨點標記不見後移走錨點：帳本記錄刪除")
    freshWorld()
    SandboxVars.MinidoracatKnoxPass.Indestructible = true
    g = gate(100, { double = true })
    local ps = g.group.pieces
    ps[1]._modData.KnoxPassReader = nil
    for _, p in ipairs({ ps[1], ps[2] }) do p._square:transmitRemoveItemFromSquare(p, false) end
    step(); step()
    check(rec(g) == nil and ps[4]:getHealth() == 500 and ps[3]:getHealth() == 500,
        "不會被破壞的雙開門、錨點標記不見後移走錨點那側：留下的片還原耐久、帳本刪除")
    freshWorld()   -- 重啟前登記的、重啟後才裝的都要在錨點格索引裡
    a = gate(100)
    restart()
    local b = gate(300)
    a.door._modData.KnoxPassReader, b.door._modData.KnoxPassReader = nil, nil
    a.door._square:transmitRemoveItemFromSquare(a.door, false)
    b.door._square:transmitRemoveItemFromSquare(b.door, false)
    step(); step()
    check(rec(a) == nil and rec(b) == nil, "重啟前登記的與重啟後才裝的門，標記不見後移走：帳本都刪除")
    freshWorld()
    g = gate(100)
    local other = makeDoor("IsoThumpable", 100, 100)
    other._isDoor = false
    check(KP.ReaderPost.anchorKey(other) == nil and KP.ReaderPost.anchorKey(g.door) == g.key, "錨點格上別的物件不算錨點，錨點本身照帳本")
    other._square:transmitRemoveItemFromSquare(other, false)
    step(); step()
    check(rec(g) ~= nil, "錨點格上別的物件被移走：帳本不動")

    -- 墊高耐久的記錄（門片 modData）被整表蓋掉（原版管理員選單切 CustomLock）：關掉後閘門車道回滿格
    freshWorld()
    local sb = SandboxVars.MinidoracatKnoxPass
    local builder = newPlayer("builder", 401, 103)
    local n = buildBarrier(400, 100, "N", builder)
    step()
    sb.Indestructible = true
    runMs(5000)
    for i = 0, 2 do
        local copy = {}
        for k, val in pairs(n[i]._view.modData or {}) do copy[k] = val end
        n[i]._modData = copy
    end
    sb.Indestructible = false
    runMs(5000)
    check(n[0]:getHealth() == 1000 and n[1]:getHealth() == 1000 and n[2]:getHealth() == 1000,
        "墊高記錄被整表寫回洗掉後關掉不會被破壞：閘門車道回 1000（不是 maxHealth 500）")

    -- 門開著時關門鎖：X1 車庫門鏈 Knox 開著 → 關門鎖（等關好才套用）→ 拆讀頭
    freshWorld()
    a = gate(100, { garage = true })
    cmd(a.owner, "lock", { key = a.key, on = true })
    step()
    check(cmd(a.owner, "open", { key = a.key }).ok == true and a.door:IsOpen(), "（前置）Knox 開車庫門")
    cmd(a.owner, "lock", { key = a.key, on = false })
    a.owner._inv:AddItem("Base.Screwdriver")
    cmd(a.owner, "uninstall", { key = a.key })
    step()
    check(rec(a) == nil and allPieces(a, function(p)
        return p._modData.CustomLock == nil and not p._lockedByKey and not p._view.lockedByKey
    end), "Knox 開著時關門鎖再拆讀頭：CustomLock 與 Knox 補的鑰匙鎖都拿掉（伺服器與客戶端）")
    -- X2 一般門：有鑰匙的人用手打開 → 擁有者關門鎖 → 手關
    freshWorld()
    g = gate(100)
    cmd(g.owner, "lock", { key = g.key, on = true })
    local holder = newPlayer("holder", 100, 101)
    holder._inv:AddItem(newKey(g.door:getKeyId()))
    g.door:ToggleDoor(holder)
    check(g.door:IsOpen() and rec(g).open == nil, "（前置）有鑰匙的人用手打開")
    cmd(g.owner, "lock", { key = g.key, on = false })
    g.door:ToggleDoor(holder)
    local sy = #(W.syncLog or {})
    runMs(5250)
    check(#(W.syncLog or {}) == sy, "手關時引擎已清鎖：巡檢拿 Knox 門鎖不再送門的同步（" .. (#(W.syncLog or {}) - sy) .. " 次）")
    g.door:ToggleDoor(newPlayer("stranger", 100, 101))
    check(g.door:IsOpen() and rec(g).unlockOnClose == nil, "手開著時關門鎖、再手關：5 秒內拿掉 Knox 門鎖，沒鑰匙的人打得開")
    -- X2 的九格捲門版（兩個客戶端、B 卡 2 秒）：手開 → 關門鎖 → 手關 → 巡檢拿掉 Knox 門鎖，回送要收斂
    freshWorld()
    local owner = newPlayer("owner", 301, 101)
    local rf = buildModelGate("MinidoracatKnoxPass_roll2f_industry", 6, 9, "N", false, 300, 100, owner)
    step()
    square(300, 100, 0)._grid = true
    local lanes = rf.lanes
    local key = cmd(owner, "install", { x = 301, y = 100, z = 0, index = lanes[2]:getObjectIndex(),
        itemId = owner._inv:AddItem(READER):getID() }).key
    cmd(owner, "lock", { key = key, on = true })
    step()
    W.echoLagMs = 250
    addClient(2000)
    local t0, echo55 = nowMs, nil
    runMs(60000, function()
        local t = nowMs - t0
        if t == 750 then owner._x, owner._y = 301.5, 100.5 end
        if t == 1000 then clientToggle(CLIENT_A, lanes[2]) end   -- 站在車道格按 E：手開
        if t == 4000 then cmd(owner, "lock", { key = key, on = false }) end
        if t == 6000 then clientToggle(CLIENT_A, lanes[2]) end   -- 手關
        if t == 6250 then owner._x, owner._y = 301.5, 101.5 end
        if t == 55000 then echo55 = W.echoQueued end
    end)
    local settled = true
    for k = 1, 9 do
        local p = lanes[k]
        if p:IsOpen() or p:isLockedByKey() or p._modData.CustomLock ~= nil or p._view.open or p._viewB.open
            or p._view.lockedByKey or p._viewB.lockedByKey then settled = false end
    end
    check(settled and W.echoQueued == echo55, "九格捲門手開著時關門鎖、再手關：伺服器與兩個客戶端都關著、沒鎖，55 秒後不再有回送")

    -- 門開著時改門鎖：rec.keyed 與 rec.was 的交接
    freshWorld()
    g = gate(100)
    cmd(g.owner, "lock", { key = g.key, on = true })
    v = knoxOpen(g)
    cmd(g.owner, "lock", { key = g.key, on = false })
    knoxClose(v)
    check(not g.door:IsOpen() and not g.door._locked and not g.door._lockedByKey and g.door._modData.CustomLock == nil,
        "原本沒鎖：Knox 開著時關門鎖，關好後沒鎖")
    freshWorld()
    g = gate(100, { lockedByKey = true, keyId = 4242 })
    cmd(g.owner, "lock", { key = g.key, on = true })
    v = knoxOpen(g)
    cmd(g.owner, "lock", { key = g.key, on = false })
    knoxClose(v)
    check(not g.door:IsOpen() and g.door._lockedByKey and g.door._modData.CustomLock == nil,
        "原本鑰匙鎖：Knox 開著時關門鎖，關好後回到鑰匙鎖")
    freshWorld()
    g = gate(100)
    cmd(g.owner, "lock", { key = g.key, on = true })
    knoxClose(knoxOpen(g))
    check(not g.door:IsOpen() and g.door._lockedByKey and rec(g).keyed == nil, "（前置）Knox 開關一次，關好鎖回")
    cmd(g.owner, "lock", { key = g.key, on = false })
    check(not g.door._locked and not g.door._lockedByKey, "原本沒鎖：Knox 開關一次後關門鎖，補的鎖不當成原本的")
    freshWorld()
    g = gate(100, { locked = true })
    cmd(g.owner, "lock", { key = g.key, on = true })
    knoxOpen(g)
    g.door._obstructed = true
    g.owner._inv:AddItem("Base.Screwdriver")
    local syncs = #(W.syncLog or {})
    local res = cmd(g.owner, "uninstall", { key = g.key })
    check(res.ok == false and res.why == "Blocked" and rec(g) ~= nil and g.door:IsOpen() and not g.door._locked
        and not g.door._lockedByKey and #(W.syncLog or {}) == syncs,
        "Knox 開著、擋住、原本有鎖時拆讀頭：先不拆，開著的門不上鎖、不多送同步（" .. (#(W.syncLog or {}) - syncs) .. " 次）")
    freshWorld()
    g = gate(100, { lockedByKey = true, keyId = 4242 })
    v = knoxOpen(g)
    check(g.door:IsOpen(), "（前置）Knox 開門")
    cmd(g.owner, "lock", { key = g.key, on = true })
    knoxClose(v)
    check(not g.door:IsOpen() and g.door._lockedByKey and g.door._modData.CustomLock == true, "（前置）關好後套用 Knox 門鎖")
    cmd(g.owner, "lock", { key = g.key, on = false })
    check(g.door._lockedByKey == true, "Knox 開著時才開的門鎖：關門鎖後原本的鑰匙鎖還在")
    -- 關門鎖後原本的鎖別要清掉，下次開門鎖重新記
    freshWorld()
    g = gate(100)
    cmd(g.owner, "lock", { key = g.key, on = true })
    cmd(g.owner, "lock", { key = g.key, on = false })
    g.door._locked, g.door._lockedByKey = true, true   -- 有鑰匙的人鎖上
    cmd(g.owner, "lock", { key = g.key, on = true })
    cmd(g.owner, "lock", { key = g.key, on = false })
    check(g.door._lockedByKey == true, "第二次開關門鎖：照這次上鎖前的鑰匙鎖還原")

    -- 車庫門鏈的封包數不變（lockecho／rollflood 洪流對次數與順序敏感）：原本只有 locked 的三片
    freshWorld()
    g = gate(100, { garage = true })
    local tx, sy = W.modDataTx, #(W.syncLog or {})
    cmd(g.owner, "lock", { key = g.key, on = true })
    local tx1, sy1 = W.modDataTx - tx, #(W.syncLog or {}) - sy
    runMs(5250)
    tx, sy = W.modDataTx, #(W.syncLog or {})
    cmd(g.owner, "lock", { key = g.key, on = false })
    check(tx1 == 4 and sy1 == 3 and W.modDataTx - tx == 4 and #(W.syncLog or {}) - sy == 3,
        "車庫門鏈上鎖／關門鎖：每片各一次 transmitModData 與一次 SyncIsoObject（另加錨點標記一次）")
    -- 原本鑰匙鎖的車庫門鏈：有鑰匙的人手開手關 → 靜候後補鎖 → 關門鎖，三片原本的鑰匙鎖還在
    freshWorld()
    g = gate(100, { garage = true })
    for _, p in ipairs(g.group.pieces) do p._locked, p._lockedByKey = true, true; syncView(p) end
    cmd(g.owner, "lock", { key = g.key, on = true })
    step()
    holder = newPlayer("holder", 101, 103)
    holder._inv:AddItem(newKey(g.door:getKeyId()))
    g.group.pieces[2]:ToggleDoor(holder)
    step()
    g.group.pieces[2]:ToggleDoor(holder)
    runMs(KP.Sensor.RELOCK_MS + KP.Sensor.QUIET_MS + 500)
    cmd(g.owner, "lock", { key = g.key, on = false })
    check(allPieces(g, function(p) return p._lockedByKey == true and p._modData.CustomLock == nil end),
        "原本鑰匙鎖的車庫門鏈：手開手關、補鎖後關門鎖，三片原本的鑰匙鎖還在")

    -- X2 車庫門鏈：手關後還有片開著（跨區塊只載入一部分）先不拿 Knox 門鎖，那片關上後才拿
    freshWorld()
    g = gate(100, { garage = true })
    cmd(g.owner, "lock", { key = g.key, on = true })
    step()
    holder = newPlayer("holder", 101, 103)
    holder._inv:AddItem(newKey(g.door:getKeyId()))
    g.group.pieces[2]:ToggleDoor(holder)
    step()
    cmd(g.owner, "lock", { key = g.key, on = false })
    check(g.door:IsOpen() and rec(g).unlockOnClose == true, "（前置）車庫門鏈手開著時關門鎖")
    g.group.pieces[2]:ToggleDoor(holder)
    g.group.pieces[3]._open = true   -- 直接設欄位：當成晚載入、停在開著的片
    runMs(5250)
    check(rec(g).unlockOnClose == true and g.group.pieces[1]._modData.CustomLock == true,
        "車庫門鏈手關後還有片開著：先不拿 Knox 門鎖")
    g.group.pieces[3]._open = false
    runMs(5250)
    check(rec(g).unlockOnClose == nil and allPieces(g, function(p) return p._modData.CustomLock == nil and not p._lockedByKey end),
        "那片關上後才拿掉 Knox 門鎖")

    -- 玩家建造的門只有一種鎖（Knox 門鎖就是鑰匙鎖）：Knox 開著時關門鎖，關好後沒鎖
    freshWorld()
    g = gate(100, { cls = "IsoThumpable" })
    cmd(g.owner, "lock", { key = g.key, on = true })
    v = knoxOpen(g)
    check(g.door:IsOpen(), "（前置）玩家建造的門：Knox 開門")
    cmd(g.owner, "lock", { key = g.key, on = false })
    knoxClose(v)
    check(not g.door:IsOpen() and not g.door._lockedByKey and not g.door._locked, "玩家建造的門：Knox 開著時關門鎖，關好後沒鎖")
    -- 上 Knox 門鎖前已是鑰匙鎖（原本的，或舊版留下、keyId 是 Knox 配的）：關門鎖照樣拿掉，同 0.13.4
    freshWorld()
    g = gate(100, { cls = "IsoThumpable", keyId = 990, lockedByKey = true })
    cmd(g.owner, "lock", { key = g.key, on = true })
    cmd(g.owner, "lock", { key = g.key, on = false })
    check(not g.door._lockedByKey and not g.door._view.lockedByKey, "玩家建造的門上門鎖前已是鑰匙鎖：關門鎖後沒鎖（伺服器與客戶端）")
    -- 帳本 version 1 的玩家建造門：搬進帳本時當成原本沒鎖，Knox 補的鑰匙鎖不會被當成原本的鎖鎖回
    freshWorld()
    g = gate(100, { cls = "IsoThumpable" })
    cmd(g.owner, "lock", { key = g.key, on = true })
    rec(g).was = nil
    version1()
    v = knoxOpen(g)
    check(g.door:IsOpen(), "（前置）帳本 version 1 的玩家建造門：升級後 Knox 開門")
    cmd(g.owner, "lock", { key = g.key, on = false })
    knoxClose(v)
    check(rec(g).was == nil and not g.door:IsOpen() and not g.door._lockedByKey,
        "帳本 version 1 的玩家建造門：升級後 Knox 開著時關門鎖，關好後沒鎖")
    -- 升級當下 Knox 開著、門鎖待關（舊版把 Knox 門鎖記成 keyed=2）：關好後不照它鎖回
    freshWorld()
    g = gate(100, { cls = "IsoThumpable" })
    cmd(g.owner, "lock", { key = g.key, on = true })
    v = knoxOpen(g)
    cmd(g.owner, "lock", { key = g.key, on = false })
    rec(g).was, rec(g).keyed = nil, 2
    version1()
    knoxClose(v)
    check(not g.door:IsOpen() and not g.door._lockedByKey, "帳本 version 1、升級當下 Knox 開著且門鎖待關：關好後沒鎖")
    -- 升級當下 Knox 開著、門是開著時才開門鎖的：舊版記的 keyed=1 是門上原本只有 locked，照舊還原
    freshWorld()
    g = gate(100, { cls = "IsoThumpable", locked = true })
    v = knoxOpen(g)
    cmd(g.owner, "lock", { key = g.key, on = true })
    check(g.door:IsOpen() and rec(g).keyed == 1, "（前置）原本只有 locked 的玩家建造門，Knox 開著時才開門鎖")
    rec(g).was = nil
    version1()
    knoxClose(v)
    cmd(g.owner, "lock", { key = g.key, on = false })
    check(not g.door:IsOpen() and g.door._locked == true and not g.door._lockedByKey,
        "帳本 version 1、升級當下 Knox 開著、門開著時才開門鎖：關好、關門鎖後只有 locked")
    -- 原本只有 locked：關著或 Knox 開著時關門鎖，都回到只有 locked；再按一次關門鎖也不變
    for _, how in ipairs({ "closed", "open" }) do
        freshWorld()
        g = gate(100, { cls = "IsoThumpable", locked = true })
        cmd(g.owner, "lock", { key = g.key, on = true })
        if how == "open" then v = knoxOpen(g) end
        cmd(g.owner, "lock", { key = g.key, on = false })
        if how == "open" then knoxClose(v) end
        cmd(g.owner, "lock", { key = g.key, on = false })
        check(not g.door:IsOpen() and g.door._locked == true and not g.door._lockedByKey and g.door._view.locked == true,
            "玩家建造的門原本只有 locked（" .. how .. "）：關門鎖後只有 locked，再按一次也不變")
    end

    -- 帳本 version 1 的車庫門鏈被有鑰匙的人手開手關（要先靜候才補鎖）：第一次巡檢就把舊記錄搬進帳本，不等補鎖
    freshWorld()
    a = gate(100, { garage = true })
    cmd(a.owner, "lock", { key = a.key, on = true })
    step()
    rec(a).was = nil
    for _, p in ipairs(a.group.pieces) do p._modData.KnoxPassLocked = 1 end
    version1()
    holder = newPlayer("holder", 101, 103)
    holder._inv:AddItem(newKey(a.door:getKeyId()))
    a.group.pieces[2]:ToggleDoor(holder)
    step()
    a.group.pieces[2]:ToggleDoor(holder)
    check(not a.door:IsOpen() and not a.door._lockedByKey and a.door._modData.CustomLock == true and rec(a).oldLock == true,
        "（前置）升級後還沒巡檢，鏈被手開手關")
    runMs(KP.Sensor.RELOCK_MS + 250)
    check(rec(a).oldLock == nil and rec(a).was == 1 and not a.door._lockedByKey,
        "帳本 version 1、鏈在靜候補鎖：第一次巡檢就搬進帳本（原本只有 locked）")
    -- 帳本 version 1、門鎖待關、鏈上還有片開著（跨區塊只載入一部分）：第一次巡檢就搬進帳本，鎖等那片關上才拿
    freshWorld()
    a = gate(100, { garage = true })
    cmd(a.owner, "lock", { key = a.key, on = true })
    step()
    holder = newPlayer("holder", 101, 103)
    holder._inv:AddItem(newKey(a.door:getKeyId()))
    a.group.pieces[2]:ToggleDoor(holder)
    step()
    cmd(a.owner, "lock", { key = a.key, on = false })
    a.group.pieces[2]:ToggleDoor(holder)
    a.group.pieces[3]._open = true
    rec(a).was = nil
    for _, p in ipairs(a.group.pieces) do p._modData.KnoxPassLocked = 1 end
    version1()
    runMs(KP.Sensor.RELOCK_MS + 250)
    check(rec(a).oldLock == nil and rec(a).was == 1 and rec(a).unlockOnClose == true and a.door._modData.CustomLock == true,
        "帳本 version 1、門鎖待關、鏈上還有片開著：第一次巡檢就搬進帳本，鎖先不動")

    -- 伺服器不正常結束：帳本只在存世界時寫，門片跟 chunk 存（門片比帳本新）。開機後第一次巡檢照門片的記號還原
    do
        for _, c in ipairs({
            { name = "原本沒鎖", want = function(d) return not d._locked and not d._lockedByKey end },
            { name = "原本只有 locked", opts = { locked = true }, want = function(d) return d._locked and not d._lockedByKey end },
            { name = "原本鑰匙鎖", opts = { lockedByKey = true, keyId = 4242 }, want = function(d) return d._lockedByKey end },
        }) do
            freshWorld()
            local cg = gate(100, c.opts)
            saveWorld()
            cmd(cg.owner, "lock", { key = cg.key, on = true })
            check(cg.door._modData.CustomLock == true and cg.door._lockedByKey, "（前置）" .. c.name .. "：開門鎖後沒存世界")
            bootMod()
            check(rec(cg).lock == nil, "（前置）" .. c.name .. "：帳本回到開門鎖之前")
            runMs(KP.Sensor.RELOCK_MS + 250)
            check(c.want(cg.door) and cg.door._modData.CustomLock == nil and cg.door._modData.KnoxPassLocked == nil
                and rec(cg).was == nil and rec(cg).unlockOnClose == nil,
                "不正常結束後門片比帳本新（" .. c.name .. "）：開機後巡檢照原本的鎖還原、Knox 門鎖拿掉")
        end
        -- 門開著時開門鎖、存世界，之後手關、巡檢上 Knox 門鎖，沒存世界就結束：帳本沒有原本的鎖別，門片有
        freshWorld()
        local og = gate(100)
        og.door:ToggleDoor(og.owner)
        cmd(og.owner, "lock", { key = og.key, on = true })
        saveWorld()
        og.door:ToggleDoor(og.owner)
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(og.door._lockedByKey and rec(og).was == 0, "（前置）手關後巡檢上 Knox 門鎖，帳本記原本沒鎖")
        bootMod()
        runMs(KP.Sensor.RELOCK_MS + 250)
        cmd(og.owner, "lock", { key = og.key, on = false })
        check(not og.door._lockedByKey and not og.door._locked and og.door._modData.CustomLock == nil,
            "不正常結束、帳本沒有原本的鎖別：照門片的記號還原，Knox 補的鎖不當成原本的")
        -- 只有 CustomLock、沒有記號（原版管理員選單鎖的）：不當成 Knox 門鎖
        freshWorld()
        local ag = gate(100)
        ag.door._modData.CustomLock = true
        restart()
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(ag.door._modData.CustomLock == true and rec(ag).unlockOnClose == nil and rec(ag).was == nil,
            "登記的門只有 CustomLock、沒有 Knox 的記號：開機後不動")
        -- 對帳過後門片才帶記號（改過的客戶端）：照帳本，原本的鑰匙鎖還在
        freshWorld()
        local kg = gate(100, { lockedByKey = true, keyId = 4242 })
        runMs(KP.Sensor.RELOCK_MS + 250)
        kg.door._modData.CustomLock, kg.door._modData.KnoxPassLocked = true, true
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(kg.door._lockedByKey == true and rec(kg).unlockOnClose == nil, "對帳過後門片才帶記號：巡檢不照記號拿鎖")
        cmd(kg.owner, "lock", { key = kg.key, on = true })
        cmd(kg.owner, "lock", { key = kg.key, on = false })
        check(kg.door._lockedByKey == true and rec(kg).was == nil, "之後開關門鎖照門上原本的鑰匙鎖還原")

        -- 0.13.4 拆讀頭時留下的門（CustomLock＋鑰匙鎖＋記號、沒有帳本）：重裝讀頭後幾秒內解開。
        -- 先讓巡檢對過一次帳：同一扇門重裝讀頭（同一個 key）要重新對帳（S.forget）
        local function residual(g, kl)
            runMs(KP.Sensor.RELOCK_MS + 250)
            KP.Ledger.remove(g.key)
            KP.Sensor.forget(g.key)
            for _, p in ipairs(pieces(g)) do
                p._lockedByKey, p._locked = true, true
                p._modData.CustomLock, p._modData.KnoxPassLocked = true, kl
                syncView(p)
            end
            local reader = g.owner._inv:AddItem(READER)
            local res = cmd(g.owner, "install", { x = g.door._square._x, y = 100, z = 0, index = g.door:getObjectIndex(), itemId = reader:getID() })
            g.key = res.key
            return res.ok == true
        end
        freshWorld()
        local x1 = gate(100)
        check(residual(x1, true), "（前置）0.13.4 留下的門重裝讀頭")
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(not x1.door._lockedByKey and not x1.door._locked and x1.door._modData.CustomLock == nil
            and rec(x1).lock == nil and rec(x1).unlockOnClose == nil,
            "0.13.4 拆讀頭留下的門（原本沒鎖）：重裝讀頭後巡檢解開")
        freshWorld()
        local x2 = gate(100, { garage = true })
        check(residual(x2, 1), "（前置）0.13.4 留下的車庫門鏈重裝讀頭")
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(allPieces(x2, function(p) return not p._lockedByKey and p._modData.CustomLock == nil end) and rec(x2).unlockOnClose == nil,
            "0.13.4 拆讀頭留下的車庫門鏈：重裝讀頭後三片的 Knox 門鎖都拿掉")

        -- 雙開門錨點那半被移除：帳本跟著刪，留下的兩片拿掉 Knox 門鎖、回到原本的鎖
        for _, c in ipairs({ { name = "原本沒鎖" }, { name = "原本鑰匙鎖", keyed = true } }) do
            freshWorld()
            local dd = gate(100, { double = true })
            if c.keyed then
                for _, p in ipairs(dd.group.pieces) do p._keyId, p._lockedByKey, p._locked = 995, true, true; syncView(p) end
            end
            cmd(dd.owner, "lock", { key = dd.key, on = true })
            check(allPieces(dd, function(p) return p._modData.CustomLock == true and p._lockedByKey end), "（前置）雙開門上了 Knox 門鎖（" .. c.name .. "）")
            local p3, p4 = dd.group.pieces[3], dd.group.pieces[4]
            for i = 2, 1, -1 do local p = dd.group.pieces[i]; p._square:transmitRemoveItemFromSquare(p) end
            step()
            step()
            check(rec(dd) == nil and p3._modData.CustomLock == nil and p4._modData.CustomLock == nil
                and p3._lockedByKey == (c.keyed == true) and p4._lockedByKey == (c.keyed == true),
                "雙開門錨點那半被移除（" .. c.name .. "）：帳本刪掉，留下的兩片拿掉 Knox 門鎖、回到原本的鎖")
        end
        -- 原本鑰匙鎖的雙開門被有鑰匙的人用手開著（引擎清鎖）時錨點那半被移除：開著的片不鎖回
        do
            freshWorld()
            local od = gate(100, { double = true })
            for _, p in ipairs(od.group.pieces) do p._keyId, p._lockedByKey, p._locked = 995, true, true; syncView(p) end
            cmd(od.owner, "lock", { key = od.key, on = true })
            for _, p in ipairs(od.group.pieces) do p._open, p._lockedByKey, p._locked = true, false, false; syncView(p) end
            local o3, o4 = od.group.pieces[3], od.group.pieces[4]
            for i = 2, 1, -1 do local p = od.group.pieces[i]; p._square:transmitRemoveItemFromSquare(p) end
            step()
            step()
            check(rec(od) == nil and o3._modData.CustomLock == nil and not o3._lockedByKey and not o4._lockedByKey,
                "原本鑰匙鎖的雙開門用手開著時錨點那半被移除：Knox 門鎖拿掉，開著的片不鎖回")
        end

        -- 車庫門鏈有片開著（錨點關著）時開門鎖：照記，等整條關上才上，不送同步
        freshWorld()
        local ch = gate(100, { garage = true })
        ch.group.pieces[3]._open = true
        syncView(ch.group.pieces[3])
        local syncs = #(W.syncLog or {})
        cmd(ch.owner, "lock", { key = ch.key, on = true })
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(rec(ch).lock == true and #(W.syncLog or {}) == syncs and ch.group.pieces[1]._modData.CustomLock == nil,
            "車庫門鏈有片開著時開門鎖：照記，先不上鎖、不送同步（" .. (#(W.syncLog or {}) - syncs) .. " 次）")
        ch.group.pieces[3]._open = false
        syncView(ch.group.pieces[3])
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(allPieces(ch, function(p) return p._lockedByKey and p._modData.CustomLock == true end), "整條關上後巡檢補上 Knox 門鎖")
        ch.group.pieces[3]._open = true
        syncView(ch.group.pieces[3])
        syncs = #(W.syncLog or {})
        cmd(ch.owner, "lock", { key = ch.key, on = false })
        check(rec(ch).unlockOnClose == true and #(W.syncLog or {}) == syncs and ch.group.pieces[1]._modData.CustomLock == true,
            "車庫門鏈有片開著時關門鎖：記著待拿，先不拿、不送同步（" .. (#(W.syncLog or {}) - syncs) .. " 次）")
        ch.group.pieces[3]._open = false
        syncView(ch.group.pieces[3])
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(rec(ch).unlockOnClose == nil and allPieces(ch, function(p) return p._modData.CustomLock == nil end), "整條關上後巡檢拿掉 Knox 門鎖")

        -- 跨 chunk 的鏈只載入一部分（最後一片那格沒載入）：開關、改鎖、搬舊記錄都等整條載入
        local FAR = "102,100,0"
        freshWorld()
        local pa = gate(100, { garage = true })
        W.unloaded[FAR] = true
        local pav = knoxOpen(pa)
        runMs(1000)
        check(not pa.door:IsOpen(), "鏈的最後一片沒載入：車來了先不開")
        W.unloaded[FAR] = nil
        runMs(1000)
        check(allPieces(pa, function(p) return p._open end), "整條載入後照常打開三片")
        W.unloaded[FAR] = true
        knoxClose(pav)
        runMs(10000)
        check(allPieces(pa, function(p) return p._open end) and rec(pa).open == true, "鏈的最後一片沒載入：車走了先不關（不只關載入的片）")
        W.unloaded[FAR] = nil
        runMs(10000)
        check(allPieces(pa, function(p) return not p._open end) and rec(pa).open == nil, "整條載入後照常關上")

        freshWorld()
        local pu = gate(100, { garage = true })
        cmd(pu.owner, "lock", { key = pu.key, on = true })
        step()
        local ph = newPlayer("holder", 101, 103)
        ph._inv:AddItem(newKey(pu.door:getKeyId()))
        pu.group.pieces[2]:ToggleDoor(ph)
        step()
        cmd(pu.owner, "lock", { key = pu.key, on = false })
        check(rec(pu).unlockOnClose == true, "（前置）車庫門鏈用手開著時關門鎖：記著待拿")
        pu.group.pieces[2]:ToggleDoor(ph)
        W.unloaded[FAR] = true
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(rec(pu).unlockOnClose == true and pu.group.pieces[1]._modData.CustomLock == true, "鏈的最後一片沒載入：巡檢先不拿 Knox 門鎖")
        W.unloaded[FAR] = nil
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(rec(pu).unlockOnClose == nil and allPieces(pu, function(p) return p._modData.CustomLock == nil and not p._lockedByKey end),
            "整條載入後三片的 Knox 門鎖都拿掉")

        freshWorld()
        local pv1 = gate(100, { garage = true })
        cmd(pv1.owner, "lock", { key = pv1.key, on = true })
        step()
        rec(pv1).was = nil
        for i, p in ipairs(pv1.group.pieces) do p._modData.KnoxPassLocked = (i == 3) and 1 or true end
        version1()
        W.unloaded[FAR] = true
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(rec(pv1).oldLock == true, "帳本 version 1、鏈的最後一片沒載入：先不搬（記號讀不全）")
        W.unloaded[FAR] = nil
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(rec(pv1).oldLock == nil and rec(pv1).was == 1, "整條載入後照三片的記號搬進帳本（原本只有 locked）")

        -- 雙開門開關時第 2、3 片搬到門線 +1 那排（IsoDoor.java:141-148）：那格沒載入的話引擎移掉門片、重建不了，先不開
        freshWorld()
        local sw = gate(100, { double = true })
        W.unloaded["100,101,0"] = true
        knoxOpen(sw)
        runMs(1000)
        check(not sw.door:IsOpen() and rec(sw).open == nil, "雙開門開關時門片搬過去的那格沒載入：車來了先不開")
        W.unloaded["100,101,0"] = nil
        runMs(1000)
        check(allPieces(sw, function(p) return p._open end), "那格載入後照常打開")
        -- 遠端那片搬過去的那格、W 向雙開門（x+1）、玩家建造的雙開門也查；車庫門鏈開關不搬片，不查 +1
        do
            freshWorld()
            local fw = gate(100, { double = true })
            W.unloaded["103,101,0"] = true
            knoxOpen(fw)
            runMs(1000)
            check(not fw.door:IsOpen(), "雙開門遠端那片搬過去的那格沒載入：先不開")
            W.unloaded["103,101,0"] = nil

            freshWorld()
            local tw = gate(100, { double = true, cls = "IsoThumpable" })
            W.unloaded["100,101,0"] = true
            knoxOpen(tw)
            runMs(1000)
            check(not tw.door:IsOpen(), "玩家建造的雙開門：門片搬過去的那格沒載入也先不開")
            W.unloaded["100,101,0"] = nil

            freshWorld()
            local wg = { pieces = {}, cls = "IsoDoor", x = 100, y = 100 }
            for i = 1, 4 do
                local p = makePiece("IsoDoor", 100, 99 + i, false)
                p._group, p._index = wg, i
                wg.pieces[i] = p
            end
            square(100, 100, 0)._grid = true
            local wo = newPlayer("ownerW", 102, 101)
            local wres = cmd(wo, "install", { x = 100, y = 100, z = 0, index = wg.pieces[1]:getObjectIndex(), itemId = wo._inv:AddItem(READER):getID() })
            local ww = { door = wg.pieces[1], key = wres.key, owner = wo, group = wg }
            ww.cx, ww.cy = rec(ww).cx, rec(ww).cy
            W.unloaded["101,103,0"] = true
            knoxOpen(ww)
            runMs(1000)
            check(not ww.door:IsOpen(), "W 向雙開門：遠端那片搬過去的那格（x+1）沒載入，先不開")
            W.unloaded["101,103,0"] = nil
            runMs(1000)
            check(ww.door:IsOpen(), "W 向雙開門：那格載入後照常打開")

            freshWorld()
            local gw = gate(100, { garage = true })
            W.unloaded["100,101,0"] = true
            knoxOpen(gw)
            runMs(1000)
            check(gw.door:IsOpen(), "車庫門鏈開關不搬片：門線 +1 那排沒載入照樣開")
            W.unloaded["100,101,0"] = nil
        end

        -- 車庫門鏈有片開著（不是 Knox 開的）時拆讀頭：先不拆；鏈的最後一片沒載入時拆讀頭、關門鎖：NotLoaded，帳本不動
        freshWorld()
        local bu = gate(100, { garage = true })
        cmd(bu.owner, "lock", { key = bu.key, on = true })
        bu.owner._inv:AddItem("Base.Screwdriver")
        bu.group.pieces[3]._open = true
        syncView(bu.group.pieces[3])
        local ures = cmd(bu.owner, "uninstall", { key = bu.key })
        check(ures.ok == false and ures.why == "Busy" and rec(bu) ~= nil and bu.group.pieces[1]._modData.CustomLock == true,
            "車庫門鏈有片開著時拆讀頭：先不拆（Busy），Knox 門鎖還在（" .. tostring(ures.why) .. "）")
        bu.group.pieces[3]._open = false
        syncView(bu.group.pieces[3])
        W.unloaded[FAR] = true
        ures = cmd(bu.owner, "uninstall", { key = bu.key })
        local lres = cmd(bu.owner, "lock", { key = bu.key, on = false })
        check(ures.why == "NotLoaded" and lres.why == "NotLoaded" and rec(bu) ~= nil and rec(bu).lock == true
            and bu.group.pieces[1]._modData.CustomLock == true,
            "鏈的最後一片沒載入時拆讀頭、關門鎖：NotLoaded，帳本不動（" .. tostring(ures.why) .. "／" .. tostring(lres.why) .. "）")
        W.unloaded[FAR] = nil

        -- 原本鑰匙鎖、上了 Knox 門鎖後被有鑰匙的人開關清掉鎖（IsoDoor.java:1376-1379）：關門鎖時鎖回原本的鑰匙鎖
        freshWorld()
        local eg = gate(100, { lockedByKey = true, keyId = 4243 })
        cmd(eg.owner, "lock", { key = eg.key, on = true })
        eg.door._lockedByKey, eg.door._locked = false, false
        syncView(eg.door)
        cmd(eg.owner, "lock", { key = eg.key, on = false })
        check(eg.door._lockedByKey == true and eg.door._view.lockedByKey == true and eg.door._modData.CustomLock == nil and rec(eg).was == nil,
            "原本鑰匙鎖、Knox 門鎖被引擎清掉：關門鎖後鎖回原本的鑰匙鎖並同步（" .. st(eg.door) .. "）")

        -- 車庫門鏈不補（Gates.lua unlockKnox）：被人按 E 關門清掉的鑰匙鎖那包還在客戶端之間回送，這時送 true 會互相翻轉（rollflood）
        do
            freshWorld()
            local kg = gate(100, { garage = true })
            for _, p in ipairs(kg.group.pieces) do p._keyId, p._lockedByKey, p._locked = 996, true, true; syncView(p) end
            cmd(kg.owner, "lock", { key = kg.key, on = true })
            check(rec(kg).was == 2, "（前置）原本鑰匙鎖的車庫門鏈上了 Knox 門鎖")
            for i = 2, 3 do local p = kg.group.pieces[i]; p._lockedByKey, p._locked = false, false; syncView(p) end
            local syncs = #(W.syncLog or {})
            cmd(kg.owner, "lock", { key = kg.key, on = false })
            local ps = kg.group.pieces
            check(ps[1]._lockedByKey and not ps[2]._lockedByKey and not ps[3]._lockedByKey and #(W.syncLog or {}) == syncs
                and rec(kg).was == nil, "車庫門鏈被清掉鑰匙鎖時關門鎖：不補鑰匙鎖、不送同步")
        end

        -- 玩家建造的門開著時開了又關門鎖（門上沒有 Knox 門鎖），手關後有人上了 locked：巡檢不拿
        freshWorld()
        local tg = gate(100, { cls = "IsoThumpable" })
        tg.door:ToggleDoor(tg.owner)
        cmd(tg.owner, "lock", { key = tg.key, on = true })
        cmd(tg.owner, "lock", { key = tg.key, on = false })
        check(rec(tg).unlockOnClose == true and rec(tg).was == nil, "（前置）玩家建造的門開著時開了又關門鎖：記著待拿、沒有原本的鎖別")
        tg.door:ToggleDoor(tg.owner)
        tg.door._locked = true
        syncView(tg.door)
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(tg.door._locked == true and rec(tg).unlockOnClose == nil, "門上沒有 Knox 門鎖：巡檢不拿門上別人上的鎖，待辦清掉")
    end

    clean(from, "門片 modData 不當依據（adapter 出錯之前）")
    local errFrom = #logLines + 1
    -- 其他 MOD 的 adapter 出錯：原本的鎖別上鎖前先問（lockState），上到一半出錯不影響；拿 Knox 門鎖出錯時留著待辦
    freshWorld()
    local fails, seen = { lock = 1, unlockKnox = 1 }, {}
    local function flaky(name)
        if fails[name] > 0 then
            fails[name] = fails[name] - 1
            error("harness adapter " .. name)
        end
    end
    KnoxPassAPI.registerGateAdapter({ id = "harness.flaky",
        match = function(o) return instanceof(o, "IsoThumpable") and o:getSquare():getX() == 100 end,
        anchor = function(o) return o end,
        isOpen = function(o) return o:IsOpen() end,
        setOpen = function(o, open, player)
            if o:IsOpen() ~= open then o:ToggleDoor(player) end
            return o:IsOpen() == open
        end,
        unlock = function() return nil end,
        lockState = function() return 2 end,
        lock = function() flaky("lock") end,
        unlockKnox = function(o, ps, was) seen.n = (seen.n or 0) + 1; flaky("unlockKnox"); seen.was = was end })
    g = gate(100, { cls = "IsoThumpable" })
    check(rec(g) ~= nil and rec(g).adapter == "harness.flaky", "（前置）其他 MOD 的 adapter 接手這扇門")
    cmd(g.owner, "lock", { key = g.key, on = true })
    check(rec(g).lock == true and rec(g).was == 2, "adapter 上 Knox 門鎖出錯：原本的鎖別已先記（lockState）")
    runMs(5250)
    check(rec(g).was == 2, "下次巡檢再上：鎖別照先記的")
    cmd(g.owner, "lock", { key = g.key, on = false })
    check(rec(g).unlockOnClose == true and rec(g).was == 2, "adapter 拿 Knox 門鎖出錯：留著待辦、原本的鎖別還在")
    runMs(5250)
    check(seen.was == 2 and rec(g).unlockOnClose == nil and rec(g).was == nil, "下次巡檢再拿：照原本的鎖別還原，待辦清掉")
    -- 一直出錯：巡檢失敗後隔 UNLOCK_RETRY_MS 才再試（出錯時可能已送出部分門片）
    cmd(g.owner, "lock", { key = g.key, on = true })
    fails.unlockKnox, seen.n = 2, 0
    cmd(g.owner, "lock", { key = g.key, on = false })
    runMs(KP.Sensor.RELOCK_MS + 250)
    runMs(30000)
    check(seen.n == 2 and rec(g).unlockOnClose == true, "adapter 一直出錯：巡檢失敗後不再每 5 秒重試")
    runMs(KP.Sensor.UNLOCK_RETRY_MS)
    check(seen.n == 3 and rec(g).unlockOnClose == nil, "隔一段時間再試，成功後待辦清掉")
    -- Knox 門鎖就是鑰匙鎖的 adapter（門原本是鑰匙鎖）：Knox 開著時關門鎖、關好時出錯，原本的鑰匙鎖要等 Knox 門鎖拿掉後才鎖回。
    -- settle＝拿 Knox 門鎖出錯、巡檢再拿；lockoff＝巡檢前擁有者又按一次關門鎖；relockfail＝巡檢拿掉了、鎖回出錯；
    -- reopen＝鎖回也出錯，巡檢前 Knox 又開了一次門。數字是 unlockKnox、lock 各出錯幾次
    local keyedFails = { settle = { 1, 0 }, lockoff = { 1, 0 }, relockfail = { 1, 1 }, reopen = { 2, 1 } }
    for _, how in ipairs({ "settle", "lockoff", "relockfail", "reopen" }) do
        freshWorld()
        fails.unlockKnox, fails.lock = 0, 0
        KnoxPassAPI.registerGateAdapter({ id = "harness.keyed",
            match = function(o) return instanceof(o, "IsoThumpable") and o:getSquare():getX() == 100 end,
            anchor = function(o) return o end,
            isOpen = function(o) return o:IsOpen() end,
            setOpen = function(o, open, player)
                if o:IsOpen() ~= open then o:ToggleDoor(player) end
                return o:IsOpen() == open
            end,
            unlock = function(o)
                local had = o:isLockedByKey() and 2 or nil
                o:setLockedByKey(false)
                return had
            end,
            lock = function(o, ps, knoxLock, keyed)
                flaky("lock")
                if (knoxLock or keyed == 2) and not o:isLockedByKey() then o:setLockedByKey(true) end
            end,
            unlockKnox = function(o) flaky("unlockKnox"); o:setLockedByKey(false) end })
        g = gate(100, { cls = "IsoThumpable", keyId = 990, lockedByKey = true })
        cmd(g.owner, "lock", { key = g.key, on = true })
        v = knoxOpen(g)
        check(g.door:IsOpen() and rec(g).adapter == "harness.keyed" and rec(g).keyed == 2,
            "（前置）其他 MOD 的 adapter（" .. how .. "）：Knox 開著（原本是鑰匙鎖）")
        cmd(g.owner, "lock", { key = g.key, on = false })
        fails.unlockKnox, fails.lock = keyedFails[how][1], keyedFails[how][2]
        knoxClose(v)
        if how == "lockoff" then cmd(g.owner, "lock", { key = g.key, on = false }) end
        if how == "reopen" then
            moveCar(v, v._x, v._y - 40)
            step()
            check(g.door:IsOpen() and rec(g).keyed == 2, "（前置）reopen：Knox 門鎖還沒拿掉時 Knox 又開門，原本的鎖別沿用")
            knoxClose(v)
        end
        runMs(KP.Sensor.RELOCK_MS + KP.Sensor.UNLOCK_RETRY_MS + 250)
        check(not g.door:IsOpen() and rec(g).unlockOnClose == nil and rec(g).keyed == nil and g.door._lockedByKey == true,
            "其他 MOD 的 adapter 關好時出錯（" .. how .. "）：Knox 門鎖拿掉後鎖回原本的鑰匙鎖")
    end
    do
        local function adapterAt100(id, t)
            t.id = id
            t.match = function(o) return instanceof(o, "IsoThumpable") and o:getSquare():getX() == 100 end
            t.anchor = function(o) return o end
            t.isOpen = function(o) return o:IsOpen() end
            t.setOpen = function(o, open, player)
                if o:IsOpen() ~= open then o:ToggleDoor(player) end
                return o:IsOpen() == open
            end
            KnoxPassAPI.registerGateAdapter(t)
        end
        local function keyLock(o) return o:isLockedByKey() and 2 or o:isLocked() and 1 or 0 end
        -- 上 Knox 門鎖上到一半出錯（已補上鑰匙鎖）：原本的鎖別是上鎖前問的，關門鎖照它還原
        freshWorld()
        local halfFails = 1
        adapterAt100("harness.half", {
            unlock = function() return nil end,
            lockState = keyLock,
            lock = function(o, ps, knoxLock)   -- 照舊契約回補鎖前的鎖別（這版不再用回傳值）
                local had = keyLock(o)
                if knoxLock then o:setLockedByKey(true) end
                if halfFails > 0 then halfFails = halfFails - 1; error("harness adapter half") end
                return had
            end,
            unlockKnox = function(o, ps, was) if was == 0 then o:setLockedByKey(false) end end })
        local hg = gate(100, { cls = "IsoThumpable" })
        cmd(hg.owner, "lock", { key = hg.key, on = true })
        runMs(KP.Sensor.RELOCK_MS + 250)
        cmd(hg.owner, "lock", { key = hg.key, on = false })
        check(rec(hg).was == nil and not hg.door:isLockedByKey(), "其他 MOD 的 adapter 上鎖上到一半出錯：關門鎖照原本沒鎖還原")
        -- 鎖回只做到一半就出錯（rec.keyed 還在），巡檢前 Knox 又開門：原本的鎖別照帳本，不照門上半套的鎖
        freshWorld()
        local partFails = 0
        adapterAt100("harness.partial", {
            unlock = function(o)
                local had = keyLock(o)
                o:setLockedByKey(false)
                o:setIsLocked(false)
                return had ~= 0 and had or nil
            end,
            lockState = keyLock,
            lock = function(o, ps, knoxLock, keyed)
                if not knoxLock and keyed == 2 and partFails > 0 then
                    partFails = partFails - 1
                    o:setIsLocked(true)
                    error("harness adapter partial")
                end
                if knoxLock or keyed == 2 then o:setLockedByKey(true) end
            end,
            unlockKnox = function(o) o:setLockedByKey(false); o:setIsLocked(false) end })
        local pg = gate(100, { cls = "IsoThumpable", keyId = 996, lockedByKey = true })
        cmd(pg.owner, "lock", { key = pg.key, on = true })
        local pv = knoxOpen(pg)
        cmd(pg.owner, "lock", { key = pg.key, on = false })
        partFails = 99   -- 鎖回一直只做到一半，直到 Knox 又開門
        knoxClose(pv)
        check(rec(pg).keyed == 2 and rec(pg).unlockOnClose == true and pg.door:isLocked() and not pg.door:isLockedByKey(),
            "（前置）鎖回只做到 locked 就出錯，原本的鎖別還在帳本")
        moveCar(pv, pv._x, pv._y - 40)
        step()
        check(pg.door:IsOpen() and rec(pg).keyed == 2, "Knox 又開門：原本的鎖別照帳本（2），不照門上半套的鎖")
        partFails = 0
        knoxClose(pv)
        runMs(KP.Sensor.RELOCK_MS + KP.Sensor.UNLOCK_RETRY_MS + 250)
        check(not pg.door:IsOpen() and pg.door:isLockedByKey() and rec(pg).keyed == nil and rec(pg).unlockOnClose == nil,
            "關好後鎖回原本的鑰匙鎖")
        -- 拿掉 Knox 門鎖後鎖回出錯：重試只鎖回，不再對沒鎖的門拿一次 Knox 門鎖
        freshWorld()
        local relockFails, knoxCalls = 0, 0
        adapterAt100("harness.count", {
            unlock = function(o)
                local had = o:isLockedByKey() and 2 or nil
                o:setLockedByKey(false)
                return had
            end,
            lockState = keyLock,
            lock = function(o, ps, knoxLock, keyed)
                if not knoxLock and keyed == 2 and relockFails > 0 then relockFails = relockFails - 1; error("harness adapter count") end
                if knoxLock or keyed == 2 then o:setLockedByKey(true) end
            end,
            unlockKnox = function(o) knoxCalls = knoxCalls + 1; o:setLockedByKey(false) end })
        local cg = gate(100, { cls = "IsoThumpable", keyId = 997, lockedByKey = true })
        cmd(cg.owner, "lock", { key = cg.key, on = true })
        local cv = knoxOpen(cg)
        cmd(cg.owner, "lock", { key = cg.key, on = false })
        relockFails = 1
        knoxClose(cv)
        check(rec(cg).keyed == 2 and rec(cg).unlockOnClose == true and rec(cg).was == nil and not cg.door:isLockedByKey(),
            "（前置）拿掉 Knox 門鎖後鎖回出錯：原本的鎖別留在帳本，待辦還在")
        runMs(KP.Sensor.RELOCK_MS + KP.Sensor.UNLOCK_RETRY_MS + 250)
        check(knoxCalls == 1 and cg.door:isLockedByKey() and rec(cg).unlockOnClose == nil and rec(cg).keyed == nil,
            "拿掉 Knox 門鎖後鎖回出錯：重試只鎖回（拿 Knox 門鎖 " .. knoxCalls .. " 次）")
        -- 拆讀頭時拿不掉 Knox 門鎖：先不拆，帳本與讀頭都還在
        freshWorld()
        local uFails = 1
        adapterAt100("harness.uninstall", {
            unlock = function() return nil end,
            lock = function(o, ps, knoxLock) if knoxLock then o:setLockedByKey(true) end end,
            unlockKnox = function(o)
                if uFails > 0 then uFails = uFails - 1; error("harness adapter uninstall") end
                o:setLockedByKey(false)
            end })
        local ug = gate(100, { cls = "IsoThumpable" })
        cmd(ug.owner, "lock", { key = ug.key, on = true })
        ug.owner._inv:AddItem("Base.Screwdriver")
        local readers = countType(ug.owner._inv, READER)
        local res = cmd(ug.owner, "uninstall", { key = ug.key })
        check(res.ok == false and res.why == "Error" and rec(ug) ~= nil and countType(ug.owner._inv, READER) == readers,
            "拆讀頭時拿不掉 Knox 門鎖：先不拆（Error），帳本還在、沒退讀頭")
        res = cmd(ug.owner, "uninstall", { key = ug.key })
        check(res.ok == true and rec(ug) == nil and not ug.door:isLockedByKey(), "再拆一次：拿掉 Knox 門鎖後拆下")

        -- 原本的鎖別要等 Knox 門鎖上好才清：開門時 Knox 門鎖也解了（unlock 回第二個值），之後上 Knox 門鎖或鎖回出錯，
        -- 帳本留著原本的鎖別（rec.keyed），巡檢或擁有者再開門鎖時照它記，不照門上問到的（Knox 開門時已解開）
        freshWorld()
        local lsFails, openFails, backFails, keepKnox, stuckClose, oldKnox = 0, 0, 0, false, false, false
        KnoxPassAPI.registerGateAdapter({ id = "harness.state",
            match = function(o) return instanceof(o, "IsoThumpable") and o:getSquare():getX() == 100 end,
            anchor = function(o) return o end,
            isOpen = function(o) return o:IsOpen() end,
            setOpen = function(o, open, player)
                if open and openFails > 0 then openFails = openFails - 1; return false end
                if not open and stuckClose then return false end
                if o:IsOpen() ~= open then o:ToggleDoor(player) end
                return o:IsOpen() == open
            end,
            unlock = function(o)
                local had = keyLock(o)
                o:setLockedByKey(false)
                return had ~= 0 and had or nil, not keepKnox
            end,
            lockState = function(o)
                if lsFails > 0 then lsFails = lsFails - 1; error("harness adapter state") end
                return keyLock(o)
            end,
            lock = function(o, ps, knoxLock, keyed)
                if not knoxLock and backFails > 0 then backFails = backFails - 1; error("harness adapter back") end
                if knoxLock or keyed == 2 then o:setLockedByKey(true) end
            end,
            unlockKnox = function(o, ps, was) if oldKnox or was ~= 2 then o:setLockedByKey(false) end end })
        local sg = gate(100, { cls = "IsoThumpable", keyId = 998, lockedByKey = true })
        cmd(sg.owner, "lock", { key = sg.key, on = true })
        local sv = knoxOpen(sg)
        check(sg.door:IsOpen() and rec(sg).was == nil and rec(sg).keyed == 2, "（前置）Knox 開門時 Knox 門鎖也解了，原本的鎖別記在 keyed")
        lsFails = 1
        knoxClose(sv)
        check(not sg.door:IsOpen() and rec(sg).keyed == 2 and not sg.door:isLockedByKey(), "關好時上 Knox 門鎖出錯：原本的鎖別留在帳本")
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(rec(sg).was == 2 and rec(sg).keyed == nil and sg.door:isLockedByKey(), "巡檢補上 Knox 門鎖，原本的鎖別照帳本留著的（2）")
        openFails, lsFails = 1, 1
        moveCar(sv, sv._x, sv._y - 40)
        step()
        moveCar(sv, sv._x, sv._y + 40)
        check(not sg.door:IsOpen() and rec(sg).keyed == 2 and rec(sg).was == nil, "Knox 開不成、上 Knox 門鎖也出錯：原本的鎖別留在帳本")
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(rec(sg).was == 2 and rec(sg).keyed == nil and sg.door:isLockedByKey(), "開不成之後巡檢補上 Knox 門鎖，原本的鎖別照帳本留著的（2）")
        moveCar(sv, sv._x, sv._y - 40)
        step()
        cmd(sg.owner, "lock", { key = sg.key, on = false })
        check(sg.door:IsOpen() and rec(sg).unlockOnClose == true and rec(sg).keyed == 2, "（前置）Knox 開著時關門鎖")
        backFails = 1
        knoxClose(sv)
        check(rec(sg).unlockOnClose == true and rec(sg).keyed == 2 and not sg.door:isLockedByKey(), "（前置）關好時鎖回原本的鎖出錯")
        cmd(sg.owner, "lock", { key = sg.key, on = true })
        check(rec(sg).was == 2 and rec(sg).keyed == nil and rec(sg).unlockOnClose == nil, "待拿時又開門鎖：原本的鎖別照帳本留著的（2）")
        cmd(sg.owner, "lock", { key = sg.key, on = false })
        check(sg.door:isLockedByKey() and rec(sg).was == nil, "再關門鎖：原本的鑰匙鎖還在")
        -- 沒開門鎖的門，Knox 關好時鎖回原本的鑰匙鎖出錯：巡檢再鎖回
        moveCar(sv, sv._x, sv._y - 40)
        step()
        check(sg.door:IsOpen() and rec(sg).keyed == 2 and not rec(sg).lock, "（前置）沒開門鎖時 Knox 開門")
        backFails = 1
        knoxClose(sv)
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(backFails == 0 and rec(sg).keyed == nil and sg.door:isLockedByKey(), "沒開門鎖、關好時鎖回出錯：巡檢再鎖回原本的鑰匙鎖")
        -- 拆讀頭時 Knox 開著、關不上（原本的鎖還沒鎖回）：先不拆，Knox 門鎖也先不拿（開門時沒解的 Knox 門鎖、帳本的 was 都還在）
        cmd(sg.owner, "lock", { key = sg.key, on = true })
        keepKnox = true
        moveCar(sv, sv._x, sv._y - 40)
        step()
        check(sg.door:IsOpen() and rec(sg).was == 2 and rec(sg).keyed == 2, "（前置）Knox 開門，Knox 門鎖沒跟著解")
        stuckClose = true
        sg.owner._inv:AddItem("Base.Screwdriver")
        local sres = cmd(sg.owner, "uninstall", { key = sg.key })
        check(sres.why == "Blocked" and rec(sg) ~= nil and rec(sg).lock == true and rec(sg).was == 2 and rec(sg).keyed == 2,
            "拆讀頭時 Knox 開著關不上：先不拆（Blocked），Knox 門鎖與原本的鎖別都還在（" .. tostring(sres.why) .. "）")
        stuckClose, keepKnox = false, false
        moveCar(sv, sv._x, sv._y + 40)
        runMs(3000)
        -- 舊契約 adapter（Knox 門鎖就是鑰匙鎖）：Knox 門鎖待拿時車來、開不成，先不鎖回（巡檢拿 Knox 門鎖會連鎖回的一起拿掉），
        -- 原本的鎖別留著，巡檢拿掉 Knox 門鎖後再照它鎖回
        check(rec(sg).lock == true and rec(sg).was == 2 and sg.door:isLockedByKey(), "（前置）Knox 門鎖上好、原本鑰匙鎖")
        sg.door._open = true   -- 這個 adapter 的門用手開不清鎖
        cmd(sg.owner, "lock", { key = sg.key, on = false })
        sg.door._open = false
        check(rec(sg).unlockOnClose == true and sg.door:isLockedByKey(), "（前置）用手開著時關門鎖、手關：Knox 門鎖待拿")
        oldKnox, keepKnox, openFails = true, true, 1
        moveCar(sv, sv._x, sv._y - 40)
        step()
        moveCar(sv, sv._x, sv._y + 40)
        check(rec(sg).keyed == 2 and not sg.door:isLockedByKey(), "Knox 門鎖待拿時開不成：先不鎖回，原本的鎖別留在帳本")
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(rec(sg).unlockOnClose == nil and rec(sg).keyed == nil and sg.door:isLockedByKey(), "巡檢拿掉 Knox 門鎖後鎖回原本的鑰匙鎖")
        oldKnox, keepKnox = false, false

        -- 帳本 version 1 的記錄、其他 MOD 的 adapter 沒有 legacyWas：照樣搬，待拿的 Knox 門鎖拿掉
        local function v1Adapter()
            adapterAt100("harness.v1", {
                unlock = function(o) o:setLockedByKey(false) end,
                lock = function(o, ps, knoxLock) if knoxLock then o:setLockedByKey(true) end end,
                unlockKnox = function(o) o:setLockedByKey(false) end })
        end
        freshWorld()
        v1Adapter()
        local vg = gate(100, { cls = "IsoThumpable" })
        cmd(vg.owner, "lock", { key = vg.key, on = true })
        rec(vg).lock, rec(vg).was, rec(vg).unlockOnClose = nil, nil, true
        version1()
        v1Adapter()   -- bootMod 重載了 Gates.lua
        runMs(KP.Sensor.RELOCK_MS + 250)
        check(not vg.door:isLockedByKey() and rec(vg).unlockOnClose == nil and rec(vg).oldLock == nil,
            "帳本 version 1、其他 MOD 的 adapter 沒有 legacyWas：待拿的 Knox 門鎖照樣拿掉")

        -- 其他 MOD 的門不照原版門片的排法查載入（Sensor.lua whole）：中心對稱點那格沒載入照樣開
        freshWorld()
        adapterAt100("harness.far", {})
        local fg = gate(100, { cls = "IsoThumpable" })
        rec(fg).cx = rec(fg).cx + 2
        W.unloaded["104,100,0"] = true
        knoxOpen(fg)
        runMs(1000)
        check(fg.door:IsOpen(), "其他 MOD 的門：中心對稱點那格沒載入照樣開")
        W.unloaded["104,100,0"] = nil
    end
    local logged = 0
    for i = errFrom, #logLines do
        if logLines[i]:find("adapter harness.flaky unlockKnox failed", 1, true) then logged = logged + 1 end
    end
    check(logged == 1, "其他 MOD 的 adapter 一直出錯：同一個 callback 只記一次 log")
    from = #logLines + 1   -- 上面是故意出錯的 adapter
    -- 舊契約的 adapter（不收 was、不回值）：照舊能上鎖、拿鎖，帳本的 was 只是佔位
    freshWorld()
    local calls = {}
    KnoxPassAPI.registerGateAdapter({ id = "harness.legacy",
        match = function(o) return instanceof(o, "IsoThumpable") and o:getSquare():getX() == 100 end,
        anchor = function(o) return o end,
        isOpen = function(o) return o:IsOpen() end,
        setOpen = function(o, open, player)
            if o:IsOpen() ~= open then o:ToggleDoor(player) end
            return o:IsOpen() == open
        end,
        unlock = function(o) calls[#calls + 1] = "unlock" end,
        lock = function(o) calls[#calls + 1] = "lock" end,
        unlockKnox = function(o) calls[#calls + 1] = "unlockKnox" end })
    g = gate(100, { cls = "IsoThumpable" })
    cmd(g.owner, "lock", { key = g.key, on = true })
    check(rec(g).adapter == "harness.legacy" and rec(g).was == 0 and calls[#calls] == "lock", "舊契約 adapter：上 Knox 門鎖，was 記 0")
    cmd(g.owner, "lock", { key = g.key, on = false })
    check(calls[#calls] == "unlockKnox" and rec(g).was == nil and rec(g).unlockOnClose == nil, "舊契約 adapter：關門鎖，was 清掉")
    clean(from, "門片 modData 不當依據")
end

-- 圍欄（Core.lua KP.fence／KP.FENCE_HEALTH、Fence.lua、Barrier.lua upperSpot／pieces、沙盒 FenceIndestructible）
function scenarioFence()
    out("情境：圍欄（解碼、變體、建造、拆補柱、二樓牆、沙盒、安全屋）")
    freshWorld()
    local from = #logLines + 1
    local F = KP.Fence

    -- 1. 解碼與耐久表：32 組 × 12 槽來回一致（含字串與物件）；空槽 12-15、越界與非圍欄回 nil
    local decodeOk, groupsChecked = true, 0
    for li, look in ipairs(KP.FENCE_LOOKS) do
        for r = 0, 1 do
            for s = 1, 2 do
                local g = (li - 1) * 4 + r * 2 + (s - 1)
                groupsChecked = groupsChecked + 1
                for slot = 0, 11 do
                    local name = KP.FENCE_TILESET .. "_" .. (g * 16 + slot)
                    local d = KP.fence(name)
                    local obj = IsoObject.new(nil, nil, name)
                    local dobj = KP.fence(obj)
                    local north = slot <= 4 or slot == 10
                    local ph = slot >= 10
                    local v = (not ph) and (slot % 5) or nil
                    decodeOk = decodeOk and d ~= nil and d.look == look and d.razor == (r == 1)
                        and d.story == s and d.north == north and d.placeholder == ph
                        and d.variant == v and d.group == g and KP.fenceSprite(g, north, v) == name
                        and dobj ~= nil and dobj.look == look and dobj.razor == (r == 1)
                        and dobj.story == s and dobj.north == north and dobj.placeholder == ph
                        and dobj.variant == v and dobj.group == g
                end
                for slot = 12, 15 do
                    decodeOk = decodeOk and KP.fence(KP.FENCE_TILESET .. "_" .. (g * 16 + slot)) == nil
                end
            end
        end
    end
    check(groupsChecked == 32 and decodeOk, "全部 32 組 × 12 有效槽（字串＋物件）與空槽 12-15 解碼及 fenceSprite 來回一致")
    check(KP.fence(KP.FENCE_TILESET .. "_512") == nil and KP.fence("walls_exterior_wooden_01_24") == nil and KP.fence(nil) == nil,
        "越界索引、非圍欄與 nil 回 nil")
    local wantHp = {
        A = { 500, 800 }, B = { 700, 1000 }, C = { 600, 900 }, D = { 600, 900 },
        E = { 800, 1100 }, F = { 500, 800 }, G = { 500, 800 }, ABlack = { 500, 800 },
    }
    local hpOk = true
    for lk, pair in pairs(wantHp) do
        local row = KP.FENCE_HEALTH[lk]
        hpOk = hpOk and row ~= nil and row[1] == pair[1] and row[2] == pair[2]
    end
    local seeOk = KP.FENCE_SEE_THROUGH.A == true and KP.FENCE_SEE_THROUGH.C == true and KP.FENCE_SEE_THROUGH.F == true
        and KP.FENCE_SEE_THROUGH.G == true and KP.FENCE_SEE_THROUGH.ABlack == true
        and not KP.FENCE_SEE_THROUGH.B and not KP.FENCE_SEE_THROUGH.D and not KP.FENCE_SEE_THROUGH.E
    check(hpOk and seeOk, "KP.FENCE_HEALTH（8 外觀 × 2 樓層）與 KP.FENCE_SEE_THROUGH 符合設計值")

    -- 2. 變體純函式窮舉：長度 1-5、起點奇偶、L、T、十字、接 Knox Pass 車道片；每個柱節點恰好 1 根柱
    local function verifyLayout(nSet, wSet, doorsN, doorsW)
        local function hasN(x, y) return nSet[x .. "," .. y] == true or (doorsN and doorsN[x .. "," .. y] == true) end
        local function hasW(x, y) return wSet[x .. "," .. y] == true or (doorsW and doorsW[x .. "," .. y] == true) end
        -- 每根板變體配對與同向相鄰節點柱數統計
        local nPosts, wPosts = {}, {}
        local function addPost(tbl, px, py)
            local k = px .. "," .. py
            tbl[k] = (tbl[k] or 0) + 1
        end
        for k in pairs(nSet) do
            local x, y = string.match(k, "^(-?%d+),(-?%d+)$")
            x, y = tonumber(x), tonumber(y)
            local v = F.variant(x, y, true, hasN, hasW)
            local hasA = (v == 0 or v == 1 or v == 2)
            local hasB = (v == 1 or v == 4)
            if hasA then addPost(nPosts, x, y) end
            if hasB then addPost(nPosts, x + 1, y) end
            if v == 2 then
                if not hasN(x + 1, y) then return false, "N 左半右鄰缺少:" .. k end
                if nSet[(x + 1) .. "," .. y] then
                    local nv = F.variant(x + 1, y, true, hasN, hasW)
                    if nv ~= 3 and nv ~= 4 then return false, "N 左半未接右半:" .. k .. "->" .. nv end
                end
            elseif v == 3 or v == 4 then
                if not hasN(x - 1, y) then return false, "N 右半左鄰缺少:" .. k end
                if nSet[(x - 1) .. "," .. y] and F.variant(x - 1, y, true, hasN, hasW) ~= 2 then
                    return false, "N 右半未接左半:" .. k
                end
            end
        end
        for k in pairs(wSet) do
            local x, y = string.match(k, "^(-?%d+),(-?%d+)$")
            x, y = tonumber(x), tonumber(y)
            local v = F.variant(x, y, false, hasN, hasW)
            local hasA = (v == 0 or v == 1 or v == 2)
            local hasB = (v == 1 or v == 4)
            if hasA then addPost(wPosts, x, y) end
            if hasB then addPost(wPosts, x, y + 1) end
            if v == 2 then
                if not hasW(x, y + 1) then return false, "W 上半下鄰缺少:" .. k end
                if wSet[x .. "," .. (y + 1)] then
                    local nv = F.variant(x, y + 1, false, hasN, hasW)
                    if nv ~= 3 and nv ~= 4 then return false, "W 上半未接下半:" .. k .. "->" .. nv end
                end
            elseif v == 3 or v == 4 then
                if not hasW(x, y - 1) then return false, "W 下半上鄰缺少:" .. k end
                if wSet[x .. "," .. (y - 1)] and F.variant(x, y - 1, false, hasN, hasW) ~= 2 then
                    return false, "W 下半未接上半:" .. k
                end
            end
        end
        for _, tbl in ipairs({ nPosts, wPosts }) do
            for pk, cnt in pairs(tbl) do
                if cnt ~= 1 then return false, "柱子重疊或缺失:" .. pk .. "=" .. cnt end
            end
        end
        -- 同向每個該有柱的格點（偶數、端點、交叉口、非接門側）都有恰好 1 根柱
        for k in pairs(nSet) do
            local x, y = string.match(k, "^(-?%d+),(-?%d+)$")
            x, y = tonumber(x), tonumber(y)
            local crossA = hasW(x, y) or hasW(x, y - 1)
            local needA = (x % 2 == 0) or not hasN(x - 1, y) or crossA
            local needB = not hasN(x + 1, y)
            if needA and nPosts[x .. "," .. y] ~= 1 then return false, "N a端缺柱:" .. k end
            if not needA and nPosts[x .. "," .. y] ~= nil then return false, "N a端多柱:" .. k end
            if needB and nPosts[(x + 1) .. "," .. y] ~= 1 then return false, "N b端缺柱:" .. k end
        end
        for k in pairs(wSet) do
            local x, y = string.match(k, "^(-?%d+),(-?%d+)$")
            x, y = tonumber(x), tonumber(y)
            local crossA = hasN(x, y) or hasN(x - 1, y)
            local crossB = hasN(x, y + 1) or hasN(x - 1, y + 1)
            local needA = (y % 2 == 0) or not hasW(x, y - 1) or crossA
            local needB = not hasW(x, y + 1)
            if needA and wPosts[x .. "," .. y] ~= 1 then return false, "W a端缺柱:" .. k end
            if not needA and wPosts[x .. "," .. y] ~= nil then return false, "W a端多柱:" .. k end
            if needB and wPosts[x .. "," .. (y + 1)] ~= 1 then return false, "W b端缺柱:" .. k end
        end
        return true
    end

    local pureOk, pureMsg = true, nil
    for _, x0 in ipairs({ 10, 11 }) do
        for len = 1, 5 do
            local ns, ws = {}, {}
            for i = 0, len - 1 do ns[(x0 + i) .. ",20"] = true; ws["20," .. (x0 + i)] = true end
            local ok1, m1 = verifyLayout(ns, {})
            local ok2, m2 = verifyLayout({}, ws)
            if not ok1 then pureOk, pureMsg = false, "N len=" .. len .. " x0=" .. x0 .. ":" .. tostring(m1); break end
            if not ok2 then pureOk, pureMsg = false, "W len=" .. len .. " y0=" .. x0 .. ":" .. tostring(m2); break end
        end
    end
    -- 4 種 L、4 種 T、十字（涵蓋偶／奇轉角點）
    local shapes = {
        { { "10,10", "11,10" }, { "10,10", "10,11" } },   -- L NW
        { { "10,10", "11,10" }, { "12,10", "12,11" } },   -- L NE
        { { "10,11", "11,11" }, { "10,9", "10,10" } },    -- L SW
        { { "10,11", "11,11" }, { "12,9", "12,10" } },    -- L SE
        { { "10,10", "11,10", "12,10" }, { "11,10", "11,11" } },   -- T 奇數交點南
        { { "10,10", "11,10", "12,10" }, { "11,8", "11,9" } },     -- T 奇數交點北
        { { "10,10", "11,10" }, { "11,9", "11,10", "11,11" } },    -- T W 貫穿
        { { "10,10", "11,10", "12,10" }, { "11,9", "11,10", "11,11" } },   -- 十字（奇數）
        { { "10,10", "11,10", "12,10", "13,10" }, { "12,9", "12,10", "12,11" } },   -- 十字（偶數）
    }
    for si, sh in ipairs(shapes) do
        local ns, ws = {}, {}
        for _, k in ipairs(sh[1]) do ns[k] = true end
        for _, k in ipairs(sh[2]) do ws[k] = true end
        local ok, m = verifyLayout(ns, ws)
        if not ok then pureOk, pureMsg = false, "shape#" .. si .. ":" .. tostring(m); break end
    end
    -- 接 Knox Pass 車道片：奇數接偶數端不補柱（(100,20)N 接 (101,20)N 門 → x=100 應是 v0 無 b 柱；(101,20)N 接 (100,20)N 門 → x=101 應是 v4 無 a 柱）
    local okDoorL = verifyLayout({ ["100,20"] = true }, {}, { ["101,20"] = true }, nil)
    local okDoorR = verifyLayout({ ["101,20"] = true }, {}, { ["100,20"] = true }, nil)
    local okDoorW = verifyLayout({}, { ["20,100"] = true }, nil, { ["20,101"] = true })
    local okDoorCross = F.variant(100, 20, true,
        function(x, y) return (x == 100 or x == 101) and y == 20 end,
        function(x, y) return x == 101 and y == 20 end) == 0
    check(pureOk, "變體純函式窮舉：長度 1-5、起點奇偶、4 種 L、T、十字全部無漏柱無重疊" .. (pureMsg and (" (" .. pureMsg .. ")") or ""))
    check(okDoorL and okDoorR and okDoorW and okDoorCross
        and F.variant(100, 20, true, function(x) return x == 100 or x == 101 end, function() return false end) == 2
        and F.variant(101, 20, true, function(x) return x == 100 or x == 101 end, function() return false end) == 4,
        "接 Knox Pass 車道片：門口不補柱（偶數格不畫 b 柱＝v2，有交會 W 牆＝v0，奇數格不畫 a 柱＝v4）")

    -- 建造圍欄輔助：預設在格子先放地板，建 IsoThumpable（佔位 tile、預設給高 maxHealth 測試固定耐久覆蓋）並跑 F.onCreate，
    -- 再跑一個 tick（耐久、沙盒與鄰格重算在下一個 tick）；opts.noStep 停在 OnCreate 剛跑完
    local function ensureFloor(x, y, z)
        local sq = square(x, y, z or 0)
        for _, o in ipairs(sq._objects) do
            if o._flags and o._flags.solidfloor then return sq end
        end
        local fl = IsoObject.new(nil, nil, "floors_exterior_natural_01_8")
        fl._flags = { solidfloor = true }
        sq:AddTileObject(fl)
        return sq
    end
    local function buildFence(group, north, x, y, z, opts)
        opts = opts or {}
        z = z or 0
        local sq = ensureFloor(x, y, z)
        local thump = makePiece("IsoThumpable", x, y, north, z)
        thump._spriteObj = namedSprite(KP.fenceSprite(group, north, nil))
        thump._maxHealth, thump._health = opts.rawHp or 9999, opts.rawHp or 9999
        local f = KP.fence(thump)
        local hp = KP.FENCE_HEALTH[f.look][f.story]
        F.onCreate({ thumpable = thump, facing = north and "n" or "w" })
        if not opts.noStep then step() end
        return thump, hp
    end

    -- 3. 建造換變體、固定耐久、索引調至地板正後方；OnCreate 當下不送任何以索引定位的封包，鄰格下一個 tick 送同步
    local sq100 = ensureFloor(100, 100, 0)
    local furniture = IsoObject.new(nil, nil, "furniture_seating_outdoor_01_16")
    sq100:AddTileObject(furniture)
    -- 故意先讓地板後有家具，建造圍欄後圍欄應被移到 index 1（地板後、家具前）
    W.spriteTx, W.spriteTxLog = 0, {}
    local logAt = #logLines + 1
    local f100, hp100 = buildFence(0, true, 100, 100, 0)   -- A 1F 一般 N
    check(KP.fence(f100).variant == 1 and KP.fence(f100).placeholder == false, "建造單格偶數圍欄：佔位換成變體 v1")
    check(f100:getMaxHealth() == hp100 and f100:getHealth() == hp100 and hp100 == 500, "建造後覆蓋技能加成，固定耐久＝" .. hp100)
    check(f100:getObjectIndex() == 1 and furniture:getObjectIndex() == 2, "物件索引調到地板正後方（家具之前）")
    check(not logHas("fence onCreate", logAt), "建造不印除錯 log")
    check(f100._removedComponents and f100._removedComponents.SpriteConfig == true,
        "建造時拿掉 SpriteConfig（變體 sprite 不在 face 清單，留著每次載入都記 WARN）")
    check(W.spriteTx == 0, "新建片自己不呼叫 transmitUpdatedSpriteToClients")
    do   -- 已排好時不動（其他 MOD 不會收到 OnObjectAboutToBeRemoved）；圍欄原本在地板前時排到地板正後方
        local removes = 0
        Events.OnObjectAboutToBeRemoved.Add(function() removes = removes + 1 end)
        local fa = buildFence(0, true, 300, 140, 0, { noStep = true })
        check(removes == 0 and fa:getObjectIndex() == 1, "圍欄已在地板正後方：不移除再加入（removes=" .. removes .. "）")
        local fb = makePiece("IsoThumpable", 302, 140, true, 0)
        fb._spriteObj = namedSprite(KP.fenceSprite(0, true, nil))
        local sqb = ensureFloor(302, 140, 0)
        local chair = IsoObject.new(nil, nil, "furniture_seating_outdoor_01_16")
        sqb:AddTileObject(chair)
        F.onCreate({ thumpable = fb, facing = "n" })
        check(sqb._objects[1]._flags and sqb._objects[1]._flags.solidfloor and fb:getObjectIndex() == 1 and chair:getObjectIndex() == 2,
            "圍欄原本在地板前：排成地板、圍欄、家具")
        step()
    end

    -- 相鄰建 (101, 100) N 與 (102, 100) N
    local f101 = buildFence(0, true, 101, 100, 0, { noStep = true })
    check(KP.fence(f100).variant == 1 and KP.fence(f101).variant == 4 and W.spriteTx == 0 and f101:getHealth() == 9999,
        "OnCreate 當下只換自己的變體：鄰格 (100) 不換、不送同步，耐久也還沒設（客戶端這時還沒有新物件，GameClient.java:1056-1058）")
    step()
    check(KP.fence(f100).variant == 2 and KP.fence(f101).variant == 4 and f101:getHealth() == 500,
        "下一個 tick：100 變 v2（左半）、101 是 v4（右半），101 耐久設成 500")
    check(W.spriteTx == 1 and W.spriteTxLog[1] == f100, "鄰格 (100) 換變體時送出 transmitUpdatedSpriteToClients，新建片 (101) 不送")
    local f102 = buildFence(0, true, 102, 100, 0)
    check(KP.fence(f100).variant == 2 and KP.fence(f101).variant == 3 and KP.fence(f102).variant == 1,
        "連蓋三格 (100..102)：101 變 v3（無柱右半）、102 變 v1")
    check(W.spriteTx == 2 and W.spriteTxLog[2] == f101, "只有鄰格 (101) 再次送出 sprite 同步")

    -- 接 Knox Pass 車道片 vs 原版門（車道片是模擬的：toGarageDoor 換好門片後排 queueRefit；真的建門流程在下面）
    local kdoor = makePiece("IsoDoor", 103, 100, true, 0)
    kdoor._spriteObj = namedSprite("MinidoracatKnoxPass_barrier_0")
    F.queueRefit(103, 100, 0)
    step()
    check(KP.fence(f102).variant == 2, "右鄰接上 Knox Pass 車道片：102 從 v1 變 v2（門口不補 b 柱）")
    local vdoor = makePiece("IsoDoor", 105, 100, true, 0)
    vdoor._spriteObj = namedSprite("fixtures_doors_01_0")
    local f104 = buildFence(0, true, 104, 100, 0)
    check(KP.fence(f104).variant == 1, "右鄰是原版門而非 Knox Pass 車道片：照常補柱（v1）")
    do   -- 先蓋圍欄再蓋抬升閘門（真的 B.onCreate → toGarageDoor）：結果要和先蓋門再蓋圍欄一樣
        local fg = buildFence(0, true, 113, 100, 0)
        local before = KP.fence(fg).variant
        buildBarrier(109, 100, "N", newPlayer("gateBuilder", 110, 103))
        step()
        check(before ~= 4 and KP.fence(fg).variant == 4,
            "先蓋圍欄再蓋抬升閘門：下一個 tick 圍欄 (113) 去掉門口端柱（v" .. tostring(before) .. "→v" .. tostring(KP.fence(fg).variant) .. "，應為 v4）")
    end

    -- 4. 移除中間格、端格與車道片：下一個 tick 重算補柱並送同步
    W.spriteTx, W.spriteTxLog = 0, {}
    kdoor._square:transmitRemoveItemFromSquare(kdoor, false)
    step()
    check(KP.fence(f102).variant == 1 and W.spriteTx == 1 and W.spriteTxLog[1] == f102,
        "移除相鄰 Knox Pass 車道片：下一個 tick 端格 (102) 補回 b 柱並送同步")
    W.spriteTx, W.spriteTxLog = 0, {}
    f102._square:transmitRemoveItemFromSquare(f102, false)
    step()
    check(KP.fence(f101).variant == 4 and W.spriteTx == 1 and W.spriteTxLog[1] == f101,
        "移除端格 (102)：下一個 tick (101) 從 v3 變 v4（補 b 柱）並送同步")
    local r0 = buildFence(0, true, 200, 100, 0)
    local r1 = buildFence(0, true, 201, 100, 0)
    local r2 = buildFence(0, true, 202, 100, 0)
    local r3 = buildFence(0, true, 203, 100, 0)
    check(KP.fence(r0).variant == 2 and KP.fence(r1).variant == 3 and KP.fence(r2).variant == 2 and KP.fence(r3).variant == 4,
        "（前置）四格 200..203 就位：v2, v3, v2, v4")
    W.spriteTx, W.spriteTxLog = 0, {}
    r2._square:transmitRemoveItemFromSquare(r2, false)
    check(KP.fence(r1).variant == 3, "移除當下尚未重算（物件還在格上）")
    step()
    check(KP.fence(r1).variant == 4 and KP.fence(r3).variant == 1 and W.spriteTx == 2,
        "移除中間格 (202)：下一個 tick 兩側 (201→v4, 203→v1) 都補柱並各送同步")

    -- 4b. 同向鄰格是別組（外觀、樓層或刺網不同）：接縫要有柱；東／南那片畫，西／北那片比較高時兩片都畫
    do
        local function vOf(o) return KP.fence(o).variant end
        local m1 = buildFence(0, true, 700, 100, 0)   -- A 一層樓
        local m2 = buildFence(1, true, 701, 100, 0)   -- A 兩層樓（比較高）
        check(vOf(m1) == 0 and vOf(m2) == 1, "奇數格線：A 一層樓接東邊 A 兩層樓，西片 v0（不畫 b 柱）、東片 v1（接縫柱由高的畫）："
            .. vOf(m1) .. "," .. vOf(m2))
        local t1 = buildFence(1, true, 710, 100, 0)   -- A 兩層樓
        local t2 = buildFence(0, true, 711, 100, 0)   -- A 一層樓
        check(vOf(t1) == 1 and vOf(t2) == 1, "奇數格線：A 兩層樓接東邊 A 一層樓，兩片都 v1（高的自己畫 b 柱，上半截不懸空）："
            .. vOf(t1) .. "," .. vOf(t2))
        local o1 = buildFence(0, true, 721, 100, 0)   -- A 一層樓，奇數起點
        local o2 = buildFence(2, true, 722, 100, 0)   -- A 一層樓刀片刺網
        check(vOf(o1) == 0 and vOf(o2) == 1, "偶數格線：一般接刀片刺網（同高），西片 v0、東片 v1：" .. vOf(o1) .. "," .. vOf(o2))
        local w1 = buildFence(4, false, 730, 100, 0)  -- B 一層樓 W
        local w2 = buildFence(13, false, 730, 101, 0) -- D 兩層樓 W
        check(vOf(w1) == 0 and vOf(w2) == 1, "W 面：B 一層樓接南邊 D 兩層樓，北片 v0、南片 v1：" .. vOf(w1) .. "," .. vOf(w2))
        local s3 = buildFence(0, true, 702, 100, 0)   -- A 一層樓接在 701 兩層樓的東邊
        check(vOf(m2) == 1 and vOf(s3) == 1, "A 兩層樓 (701) 東邊再接 A 一層樓 (702)：701 保留 b 柱 v1、702 v1："
            .. vOf(m2) .. "," .. vOf(s3))
        m2._square:transmitRemoveItemFromSquare(m2, false)
        step()
        check(vOf(m1) == 1 and vOf(s3) == 1, "拆掉中間的兩層樓 (701)：兩邊 A 一層樓各自補回端柱（v1）：" .. vOf(m1) .. "," .. vOf(s3))
        local same = buildFence(0, true, 701, 100, 0)
        check(vOf(m1) == 2 and vOf(same) == 3 and vOf(s3) == 1,
            "同位置改蓋同組 A 一層樓：700..702 接回同一組（v2, v3, v1）：" .. vOf(m1) .. "," .. vOf(same) .. "," .. vOf(s3))
        -- N 面東鄰沒有圍欄時不能改查南邊的 W 面（and/or 在 nil 時會落到 or 那邊）：(740,101) 的 W 不碰 N 的東端
        local lone = buildFence(0, true, 740, 100, 0)
        local south = buildFence(0, false, 740, 101, 0)
        check(vOf(lone) == 1, "N 面東鄰空著、南邊 (740,101) 有 W 面：N 仍兩端有柱 v1：" .. vOf(lone))
        south._square:transmitRemoveItemFromSquare(south, false)
        step()
        check(vOf(lone) == 1, "拆掉南邊的 W 面後 N 仍 v1：" .. vOf(lone))
    end

    -- 5. 兩層樓圍欄放與收 upperwall（A 看得穿用 Trans 2/3；B 不透明用 0/1；一層樓不放）
    local function upperAt(x, y, z)
        local outList = {}
        for _, o in ipairs(square(x, y, z)._objects) do
            local n = KP.upperWall(o)
            if n ~= nil then outList[#outList + 1] = n end
        end
        return outList
    end
    local a2n = buildFence(3, true, 300, 100, 0)    -- A 兩層樓刺網 N（group 3）
    local a2w = buildFence(3, false, 300, 100, 0)   -- 同格 A 兩層樓刺網 W
    local b2n = buildFence(5, true, 302, 100, 0)    -- B 兩層樓一般 N（group 5）
    buildFence(0, true, 304, 100, 0)                -- A 一層樓一般 N（group 0）
    local u300 = upperAt(300, 100, 1)
    check(#u300 == 2 and ((u300[1] == 3 and u300[2] == 2) or (u300[1] == 2 and u300[2] == 3)),
        "兩層樓看得穿款（A）N／W 同格：二樓放 Trans 版隱形牆（索引 3 與 2）")
    local u302 = upperAt(302, 100, 1)
    check(#u302 == 1 and u302[1] == 1, "兩層樓不透明款（B）N：二樓放不透明隱形牆（索引 1）")
    check(#upperAt(304, 100, 1) == 0, "一層樓圍欄不放二樓隱形牆")
    a2n._square:transmitRemoveItemFromSquare(a2n, false)
    step()
    u300 = upperAt(300, 100, 1)
    check(#u300 == 1 and u300[1] == 2, "拆掉兩層樓 N 面圍欄：下一個 tick 只收 N 邊牆，同格 W 邊牆照留")
    -- 載入補放（更新前或移除牆後載入兩層樓圍欄）
    square(302, 100, 1)._objects = {}
    loadSprite(b2n)
    step()
    u302 = upperAt(302, 100, 1)
    check(#u302 == 1 and u302[1] == 1, "兩層樓圍欄載入（Barrier.lua pieces）：補放遺失的二樓隱形牆")
    -- 玩家拆掉二樓自己的牆後自動補放
    square(303, 100, 1):AddTileObject((function() local m = IsoObject.new(nil, nil, "walls_exterior_wooden_01_25"); m._flags = { cutN = true }; return m end)())
    local b2n2 = buildFence(5, true, 303, 100, 0)
    check(#upperAt(303, 100, 1) == 0, "二樓已有玩家自己的牆時不重複放")
    local pwall = square(303, 100, 1)._objects[1]
    square(303, 100, 1):transmitRemoveItemFromSquare(pwall, false)
    step()
    check(#upperAt(303, 100, 1) == 1 and upperAt(303, 100, 1)[1] == 1, "二樓玩家的牆被拆後下一個 tick 補放隱形牆")
    b2n2._square:transmitRemoveItemFromSquare(b2n2, false)
    step()
    do   -- 地下室（z = -1）蓋的兩層樓圍欄：上半截在 z = 0，地面那面牆被拆後一樣補
        square(600, 100, 0):AddTileObject((function() local m = IsoObject.new(nil, nil, "walls_exterior_wooden_01_25"); m._flags = { cutN = true }; return m end)())
        buildFence(5, true, 600, 100, -1)
        local had = #upperAt(600, 100, 0)
        square(600, 100, 0):transmitRemoveItemFromSquare(square(600, 100, 0)._objects[1], false)
        step()
        local u = upperAt(600, 100, 0)
        check(had == 0 and #u == 1 and u[1] == 1, "地下室的兩層樓圍欄：地面原有的牆被拆後下一個 tick 補放隱形牆")
    end

    -- 6. 沙盒「圍欄不會被破壞」（FenceIndestructible）
    local sb = SandboxVars.MinidoracatKnoxPass
    local BIG = F.SHIELD_HP
    local fz = buildFence(0, true, 400, 100, 0)   -- A 1F (500)
    check(fz:isThumpable() == true and fz:getHealth() == 500 and fz._modData.KnoxPassHp == nil,
        "沙盒預設關：isThumpable=true、耐久 500、無 modData")
    fz:setHealth(321)
    sb.FenceIndestructible = true
    fire("EveryOneMinute")
    check(fz:isThumpable() == false and fz:getHealth() == BIG and fz._modData.KnoxPassHp == 321,
        "遊戲中開啟沙盒：EveryOneMinute 後 isThumpable=false、health 墊到 10 億、記下原本 321")
    local fzNew = buildFence(7, true, 402, 100, 0)   -- B 2F (1000)
    check(fzNew:isThumpable() == false and fzNew:getHealth() == BIG and fzNew._modData.KnoxPassHp == 1000,
        "沙盒開著時新建圍欄：當下就設 isThumpable=false 與墊高耐久")
    fzNew._modData.KnoxPassHp = nil   -- 模擬記錄遺失時應退回設計耐久 1000（而非建構預設 maxHealth）
    fzNew._maxHealth = 500
    sb.FenceIndestructible = false
    fire("EveryOneMinute")
    check(fz:isThumpable() == true and fz:getHealth() == 321 and fz._modData.KnoxPassHp == nil,
        "關閉沙盒：isThumpable=true、還原成墊之前的 321、清掉 KnoxPassHp")
    check(fzNew:isThumpable() == true and fzNew:getHealth() == 1000,
        "關閉沙盒且遺失記錄：退回 KP.FENCE_HEALTH 設計耐久 1000")
    do   -- KnoxPassHp 在客戶端改得到的 modData 裡：沒墊高過的不採用，超出該款耐久的退回設計值
        fz._modData.KnoxPassHp = 99999
        F.apply(fz)
        local staleOk = fz:getHealth() == 321 and fz._modData.KnoxPassHp == nil
        fz:setHealth(BIG)
        fz._modData.KnoxPassHp = 99999
        F.apply(fz)
        check(staleOk and fz:getHealth() == 500 and fz._modData.KnoxPassHp == nil,
            "KnoxPassHp 不可信：沒墊高過的圍欄耐久不動（321），墊高過但記錄超出該款上限的退回 500")
    end
    do   -- 開啟時以當下耐久覆寫舊記錄：留下或整表同步帶回、還在範圍內的 500 不能蓋掉 321
        fz:setHealth(321)
        fz._modData.KnoxPassHp = 500
        sb.FenceIndestructible = true
        F.apply(fz)
        local recorded = fz._modData.KnoxPassHp
        sb.FenceIndestructible = false
        F.apply(fz)
        check(recorded == 321 and fz:getHealth() == 321, "開啟沙盒時舊記錄（範圍內的 500）改記當下耐久 321，關閉後回到 321")
    end
    -- 載入時（priority 7）套用並納入追蹤表
    local fzLoad = makePiece("IsoThumpable", 404, 100, true, 0)
    fzLoad._spriteObj = namedSprite(KP.fenceSprite(0, true, 1))
    fzLoad._health, fzLoad._maxHealth = 410, 500
    sb.FenceIndestructible = true
    fire("EveryOneMinute")
    loadSprite(fzLoad)
    check(fzLoad:isThumpable() == false and fzLoad:getHealth() == BIG and fzLoad._modData.KnoxPassHp == 410,
        "載入圍欄（OnLoadWithSprite priority 7）：沙盒開著即刻套用")
    sb.FenceIndestructible = false
    fire("EveryOneMinute")
    check(fzLoad:isThumpable() == true and fzLoad:getHealth() == 410, "載入的圍欄也有進追蹤表：切換沙盒跟上")

    -- 7. 安全屋驗證（Barrier.onIsValid）：他人安全屋內回 false
    local outsider = newPlayer("outsider", 500, 100)
    local houseOwner = newPlayer("houseOwner", 500, 100)
    local admin = newPlayer("admin", 500, 100, { caps = { CanGoInsideSafehouses = true } })
    local shSq = square(500, 100, 0)
    local freeSq = square(501, 100, 0)
    W.houses = { { owner = "houseOwner", members = {} } }
    W.houseAt[shSq] = W.houses[1]
    local ti = { getSpriteName = function() return KP.fenceSprite(0, true, nil) end }
    ISBuildIsoEntity.player = outsider
    check(ISBuildIsoEntity:isValidPerSquare(shSq, ti) == false, "非成員在他人安全屋內蓋圍欄：B.onIsValid 回 false")
    check(ISBuildIsoEntity:isValidPerSquare(freeSq, ti) == true, "安全屋外格：B.onIsValid 回 true")
    ISBuildIsoEntity.player = houseOwner
    check(ISBuildIsoEntity:isValidPerSquare(shSq, ti) == true, "安全屋擁有者自己格：B.onIsValid 回 true")
    ISBuildIsoEntity.player = admin
    check(ISBuildIsoEntity:isValidPerSquare(shSq, ti) == true, "管理員豁免：B.onIsValid 回 true")
    ISBuildIsoEntity.player = nil
    W.houseAt[shSq] = nil
    clean(from, "圍欄（server）")

    -- 8. MP 客戶端：載入與收到新建同步都要設 setIsThumpable(not on)，且不動 health
    freshWorld("client")
    local cFrom = #logLines + 1
    SandboxVars.MinidoracatKnoxPass.FenceIndestructible = true
    local cf1 = makePiece("IsoThumpable", 100, 100, true, 0)
    cf1._spriteObj = namedSprite(KP.fenceSprite(0, true, 1))
    cf1._health = 500
    loadSprite(cf1)
    check(cf1:isThumpable() == false and cf1:getHealth() == 500, "MP 客戶端載入：設 isThumpable=false 且不動 health")
    local cf2 = makePiece("IsoThumpable", 101, 100, true, 0)
    cf2._spriteObj = namedSprite(KP.fenceSprite(0, true, 1))
    cf2._health = 500
    fire("OnObjectAdded", cf2)
    check(cf2:isThumpable() == false and cf2:getHealth() == 500, "MP 客戶端 OnObjectAdded：設 isThumpable=false 且不動 health")
    SandboxVars.MinidoracatKnoxPass.FenceIndestructible = false
    fire("EveryOneMinute")
    check(cf1:isThumpable() == true and cf2:isThumpable() == true, "MP 客戶端遊戲中切換沙盒：兩個物件都改回 isThumpable=true")
    clean(cFrom, "圍欄（client）")

    -- 9. SP：建造、變體、二樓牆、沙盒全部正常，不送網路封包
    freshWorld("sp")
    local sFrom = #logLines + 1
    local spSq = square(200, 200, 0)
    local spFl = IsoObject.new(nil, nil, "floors_exterior_natural_01_8")
    spFl._flags = { solidfloor = true }
    spSq:AddTileObject(spFl)
    local spFence = makePiece("IsoThumpable", 200, 200, true, 0)
    spFence._spriteObj = namedSprite(KP.fenceSprite(3, true, nil))
    KP.Fence.onCreate({ thumpable = spFence, facing = "n" })
    step()
    SandboxVars.MinidoracatKnoxPass.FenceIndestructible = true
    fire("EveryOneMinute")
    check(KP.fence(spFence).variant == 1 and #square(200, 200, 1)._objects == 1
        and spFence:isThumpable() == false and spFence:getHealth() == KP.Fence.SHIELD_HP
        and W.spriteTx == 0 and W.thumpSyncs == 0,
        "SP：建造變體、二樓牆與沙盒皆正常，且沒有網路傳送")
    clean(sFrom, "圍欄（sp）")
end

-- 單人移除本 MOD 再裝回來（server/SaveAs.lua）。saveLoad＝存檔、離開、再讀：寫的是 sprite 的編號，讀回來照遊戲那份「編號→圖」表找
-- （IsoObject.save／load、IsoDoor.java:744-797）；withMod=false 時本 MOD 的圖塊與回呼都不在，找不到的圖變成沒有名稱、編號 20000000，
-- 之後再也查不到圖、也沒有載入回呼。門的關、開圖有一張是 null 就存不了檔，回 false。模型覆寫會跟著存檔（IsoObject.java:1361、
-- 1584-1586），讀回來一律當成過期的 "stale"
function scenarioSaveAs()
    out("情境：單人移除 MOD 再裝回來，門片存成原版車庫門")
    local whites   -- 讀回來時是原版白門的那些物件
    local function enter() fire("OnLoadedTileDefinitions", IsoSpriteManager.instance) end
    local function saveLoad(withMod)
        local files, all = {}, {}
        for _, sq in pairs(W.squares) do all[#all + 1] = sq end
        table.sort(all, function(a, b)
            if a._x ~= b._x then return a._x < b._x end
            if a._y ~= b._y then return a._y < b._y end
            return a._z < b._z
        end)
        for _, sq in ipairs(all) do
            local recs = {}
            for i, o in ipairs(sq._objects) do
                if instanceof(o, "IsoDoor") and not (o._closedName and o._openName) then return false end
                local rec = { o = o, id = o:getSprite():getID(), md = persist(o._modData) }
                if o._closedName then
                    rec.closed, rec.open = getSprite(o._closedName):getID(), getSprite(o._openName):getID()
                end
                recs[i] = rec
            end
            files[sq] = recs
        end
        W.modData = persist(W.modData or {})
        if withMod then
            restart()
            W.spriteIds = {}
            enter()
        end
        local function nameOf(id)
            local name = type(id) == "string" and string.match(id, "^id:(.+)$") or nil
            return name and (withMod or not string.find(name, "^MinidoracatKnoxPass")) and name or nil
        end
        whites = {}
        for sq, recs in pairs(files) do
            sq._objects, sq._special = {}, {}
            for i, rec in ipairs(recs) do
                local n, name = {}, nameOf(rec.id)
                for k, v in pairs(rec.o) do n[k] = v end
                rec.o._square = nil
                n._smName, n._animating, n._rawOpen, n._inWorld = n._smName and "stale", false, nil, true
                n._modData, n._square = rec.md, sq
                n._spriteObj = name and getSprite(name) or setmetatable({ _id = 20000000 }, Sprite)
                local class = instanceof(rec.o, "IsoDoor") and "IsoDoor" or instanceof(rec.o, "IsoThumpable") and "IsoThumpable" or "IsoObject"
                new(class, getmetatable(rec.o), n)
                if rec.closed then
                    n._closedName, n._openName = nameOf(rec.closed), nameOf(rec.open)
                    local prefix, idx = string.match(n._closedName or "", "^(.-)_(%d+)$")
                    n._garage = garageProps(prefix, tonumber(idx))
                    if string.find(name or "", "^walls_garage_01_") then whites[#whites + 1] = n end
                end
                sq._objects[i] = n
                if class ~= "IsoObject" then sq._special[#sq._special + 1] = n end
            end
        end
        if withMod then   -- 一個區塊先逐格回呼，再 LoadChunk（IsoChunk.java:3860、4007）
            local chunks = {}
            for _, sq in ipairs(all) do
                local c = math.floor(sq._x / 8) .. "," .. math.floor(sq._y / 8)
                if not chunks[c] then
                    chunks[c] = {}
                    chunks[#chunks + 1] = c
                end
                table.insert(chunks[c], sq)
            end
            for _, c in ipairs(chunks) do
                for _, sq in ipairs(chunks[c]) do
                    for _, o in ipairs({ table.unpack(sq._objects) }) do loadSprite(o) end
                end
                loadChunk(chunks[c][1]._x, chunks[c][1]._y)
            end
        end
        return true
    end
    -- 全世界的樣子：每格每個物件的圖塊名（依序），門再加狀態
    local function picture()
        local rows = {}
        for k, sq in pairs(W.squares) do
            for i, o in ipairs(sq._objects) do
                local row = k .. "#" .. i .. " " .. tostring(o:getSprite():getName() or o:getSprite()._id)
                if instanceof(o, "IsoDoor") then
                    row = row .. string.format(" open=%s locked=%s byKey=%s hp=%s key=%s name=%s idx=%d sp=%d hung=%s color=%s", tostring(o._open),
                        tostring(o._locked), tostring(o._lockedByKey), tostring(o._health), tostring(o._keyId), tostring(o._name),
                        IsoDoor.getGarageDoorIndex(o), o:getSpecialObjectIndex(), tostring(o._attached), tostring(o._color))
                end
                rows[#rows + 1] = row
            end
        end
        table.sort(rows)
        return table.concat(rows, "\n")
    end

    -- 伺服器與 MP 客戶端：圖塊編號會進封包，完全不動
    for _, mode in ipairs({ "server", "client" }) do
        freshWorld(mode)
        enter()
        local o = IsoDoor.new(nil, nil, "MinidoracatKnoxPass_barrier_0", true)
        KP.SaveAs.keep(o)
        KP.SaveAs.keep(IsoObject.new(nil, nil, "MinidoracatKnoxPass_upperwall_0"))
        check(next(W.spriteIds) == nil and next(W.modData or {}) == nil and W.onLoadSprite.walls_garage_01_51 == nil
            and onLoad("MinidoracatKnoxPass_barrier_0", 4) == nil
            and next(o._modData) == nil, mode .. "：不換圖塊編號、不掛載入回呼、不寫記名與位置")
    end

    freshWorld("sp")
    local from = #logLines + 1
    enter()
    -- 每一張門片圖：報的編號是原版白門同方向、同一片、同開關的那張；兩端與佔位圖不動；遊戲那份表沒被改（舊編號仍查得到圖）
    local lanes, bad = 0, 0
    local function tile(ts, i)
        local prefix, name = ts, ts .. "_" .. i
        local k, open = garageProps(prefix, i)
        local id = getSprite(name):getID()
        if not k then
            if id ~= "id:" .. name then bad = bad + 1 end
            return
        end
        lanes = lanes + 1
        local mg = KP.modelGateOf(name)
        local north
        if mg then north = mg.face == "N" or mg.face == "S" else north = i % 8 < 3 end
        if id ~= "id:walls_garage_01_" .. ((north and 51 or 48) + k - 1 + (open and 8 or 0)) then bad = bad + 1 end
    end
    for i = 0, 255 do tile("MinidoracatKnoxPass_barrier", i) end
    for ts, def in pairs(KP.MODEL_GATES) do
        for i = 0, #def.widths * #def.faces * 64 - 1 do tile(ts, i) end
    end
    check(bad == 0 and lanes > 3000 and not W.brokenTable, "單人：全部門片圖（" .. lanes .. " 張）存成原版白色車庫門同方向、同一片、同開關的編號；"
        .. "其他圖塊與遊戲的編號表不動")
    -- 開、關四張缺一張：兩張都不改報；缺的是本 MOD 的圖，帶那個記名的白門也不換
    local real = getSprite
    for _, miss in ipairs({ "MinidoracatKnoxPass_barrier_2", "MinidoracatKnoxPass_barrier_10", "walls_garage_01_53", "walls_garage_01_61" }) do
        local d = IsoDoor.new(nil, nil, "walls_garage_01_53", true)
        d._modData.KnoxPassTile = "MinidoracatKnoxPass_barrier_2"
        getSprite = function(name) return name == miss and setmetatable({ _id = 20000000 }, Sprite) or real(name) end
        W.spriteIds = {}
        enter()
        square(400, 100, 0):AddSpecialObject(d)
        loadSprite(d)
        check(not W.spriteIds.MinidoracatKnoxPass_barrier_2 and not W.spriteIds.MinidoracatKnoxPass_barrier_10
            and W.spriteIds.MinidoracatKnoxPass_barrier_1 ~= nil
            and (d:getObjectIndex() == 0) == (string.find(miss, "^Minidoracat") ~= nil), "少了 " .. miss .. "：那一片的開、關兩張都不改報")
        square(400, 100, 0)._objects, square(400, 100, 0)._special = {}, {}
        getSprite = real
    end
    W.spriteIds = {}
    enter()

    local me = newPlayer("me", 101, 103)
    W.locals = { me }
    local arm = buildBarrier(100, 100, "N", me)
    local armE = buildBarrier(110, 100, "E", me)
    local gw = buildModelGate("MinidoracatKnoxPass_gate_b", 0, 6, "N", true, 120, 100, me)
    local sl = buildModelGate("MinidoracatKnoxPass_slide2_a6r", 0, 6, "N", true, 140, 100, me, "R")
    step()
    local vanilla = makeGarage(160, 100)
    for _, p in ipairs(vanilla.pieces) do
        local o = IsoDoor.new(nil, nil, "walls_garage_01_" .. (50 + IsoDoor.getGarageDoorIndex(p)), true)
        local sq = p._square
        removeObj(p)
        sq:AddSpecialObject(o)
    end
    local byBuilder = IsoDoor.new(nil, nil, "MinidoracatKnoxPass_gate_c_1", true)   -- Builder 直接放的門片：只有它自己的記名
    byBuilder._modData.builderEntry = "MinidoracatKnoxPass_gate_c_9"
    square(170, 100, 0):AddSpecialObject(byBuilder)
    loadSprite(byBuilder)   -- 載入過一次：二樓牆照樣補上
    byBuilder._modData.KnoxPassTile = nil
    -- 狀態各不相同；同一格還有別的物件，換回來順序不能變
    square(101, 100, 0):AddTileObject(IsoObject.new(nil, nil, "floors_exterior_natural_01_8"))
    makePiece("IsoThumpable", 102, 100, true, 0)._spriteObj = getSprite("carpentry_01_16")
    local other = IsoObject.new(nil, nil, "x")   -- 別的 MOD 沒有圖名的物件，和機箱同一格
    other._spriteObj = setmetatable({ _id = 20000000 }, Sprite)
    square(100, 100, 0):AddTileObject(other)
    arm[1]._health, arm[1]._keyId, arm[1]._locked, arm[1]._lockedByKey, arm[1]._name = 777, 555, true, false, "side gate"
    arm[2]._health, arm[2]._locked, arm[2]._lockedByKey, arm[2]._attached, arm[2]._color = 99999, true, true, "wreath", "red"
    gw.lanes[3]:ToggleDoor(me)
    armE[84]._modData.other = { deep = "kept" }
    runMs(4500)
    local before = picture()
    check(gw.lanes[1]:IsOpen(), "預備：大門開著存檔")

    -- 裝著 MOD 存檔再讀
    check(saveLoad(true) == true and #whites == 22, "存檔再讀：四座門的 18 片、Builder 放的 1 片、原版車庫門 3 片讀進來都是原版白門")
    local leaked, swapped = 0, 0
    for _, w in ipairs(whites) do
        if w._smName and w._smName ~= "stale" then leaked = leaked + 1 end
        if w:getObjectIndex() == -1 then swapped = swapped + 1 end
    end
    check(picture() == before and swapped == #whites - 3, "載入時原位換回：圖、開關、鎖、鑰匙、耐久、名字、掛在門上的圖、同格順序都和存檔前一樣")
    check(leaked == 0, "逐片換回途中，模型沒有掛到還沒換回的白門上")
    local deep
    for _, sq in pairs(W.squares) do
        for _, o in ipairs(sq._objects) do if o._modData.other then deep = o._modData.other.deep end end
    end
    check(deep == "kept", "門片的 modData（含別的 MOD 寫的）照搬")
    step()
    runMs(1500)
    check(picture() == before, "換回後照常跑：沒有把閘門當成被拆，二樓牆與標記不增不減")
    local host, extra = 0, 0
    for x = 121, 126 do
        for _, o in ipairs(square(x, 100, 0)._objects) do
            if o._smName then if x == 124 and o._smName ~= "stale" then host = host + 1 else extra = extra + 1 end end
        end
    end
    check(host == 1 and extra == 0, "大門模型只掛在中間那一片（第 4 片），存檔帶著的舊覆寫不留")

    -- 拿掉 MOD：存檔讀檔兩次，中間把門關上、鎖打開
    check(saveLoad(false) == true, "拿掉 MOD：讀進來")
    local nameless, garage = 0, 0
    for _, sq in pairs(W.squares) do
        for _, o in ipairs(sq._objects) do
            if instanceof(o, "IsoDoor") then
                if string.find(o:getSprite():getName() or "", "^walls_garage_01_") and IsoDoor.getGarageDoorIndex(o) >= 1 then garage = garage + 1 end
            elseif o:getSprite():getName() == nil then nameless = nameless + 1 end
        end
    end
    check(garage == #whites and nameless > 0, "沒有 MOD：每一片都是有圖、編好號的原版白色車庫門；只有兩端、標記、二樓牆沒有圖")
    local g3
    for _, o in ipairs(square(123, 100, 0)._objects) do if instanceof(o, "IsoDoor") then g3 = o end end
    g3:ToggleDoor(me)
    check(not g3:IsOpen(), "沒有 MOD：白門關得起來")
    check(saveLoad(false) == true, "沒有 MOD：再存一次，不丟例外")
    -- 先裝回沒有這張門柱圖的舊版：不動它，升回來照樣換得回來
    local post = square(120, 100, 0)._objects[1]._modData.KnoxPassTile
    getSprite = function(name) return name == post and setmetatable({ _id = 20000000 }, Sprite) or real(name) end
    check(saveLoad(true) == true, "裝回較舊的版本：讀進來")
    getSprite = real
    local old1 = square(120, 100, 0)._objects[1]
    check(old1:getSprite():getName() == nil and not old1._removedComponents and old1._modData.KnoxPassTile == post, "這一版沒有的圖：物件原樣留著")
    check(saveLoad(true) == true, "裝回 MOD：讀進來")
    local after = picture()
    gw = {}
    for x = 121, 126 do
        for _, o in ipairs(square(x, 100, 0)._objects) do if instanceof(o, "IsoDoor") then gw[#gw + 1] = o end end
    end
    check(#gw == 6 and not gw[1]:IsOpen() and not gw[6]:IsOpen() and KP.modelGate(gw[1]) ~= nil, "沒有 MOD 時關上的門，裝回來是關著的閘門")
    gw[1]:ToggleDoor(me)
    check(picture() == before, "裝回 MOD：門片、機箱、門柱、標記、二樓牆全部變回原來的圖，其餘狀態不變")
    local kept = 0
    for _, sq in pairs(W.squares) do
        for _, o in ipairs(sq._objects) do
            local name = o:getSprite():getName()
            if instanceof(o, "IsoThumpable") and string.find(name or "", "^MinidoracatKnoxPass")
                and not (o._removedComponents and o._removedComponents.SpriteConfig) then kept = kept + 1 end
        end
    end
    check(kept == 0 and after ~= before, "兩端的圖遺失過：腳本已經不見的多格建築元件拿掉，不會每次載入都記錯誤")
    runMs(1500)
    check(picture() == before, "裝回後照常跑，不增不減")

    -- 沒有 MOD 時把滑動門的白門全部打掉：裝回來第一次載入就收掉沒有門的二樓牆與標記，兩端看得見
    -- 滑動門的物件：車道上方的二樓牆、收納段標記、兩端與它們的牆（記名認得，圖遺失的也算）
    local function slideParts()
        local over, marks, ends = 0, 0, 0
        for _, sq in pairs(W.squares) do
            for _, o in ipairs(sq._objects) do
                local tile, mg = o._modData.KnoxPassTile or "", KP.modelGate(o)
                if string.find(tile, "_upperwall_") and sq._x >= 141 and sq._x <= 146 then over = over + 1 end
                if string.find(tile, "_slide2_") and not instanceof(o, "IsoDoor") then
                    if instanceof(o, "IsoThumpable") then ends = ends + (mg and 1 or 0) else marks = marks + 1 end
                end
            end
        end
        return over .. "/" .. marks .. "/" .. ends
    end
    check(slideParts() == "6/1/2", "預備：兩層樓滑動門的車道上方 6 面牆、1 個標記、兩端")
    local post = IsoObject.new(nil, nil, KP.readerTileName(0))   -- 帳本沒有的讀頭
    square(200, 100, 0):AddTileObject(post)
    KP.SaveAs.keep(post)
    local under = IsoDoor.new(nil, nil, "MinidoracatKnoxPass_barrier_0", true)   -- 讀頭與門片同格（北向兩層樓捲門）
    square(200, 100, 0):AddSpecialObject(under)
    KP.SaveAs.keep(under)
    check(saveLoad(false) == true, "再拿掉 MOD")
    for x = 141, 146 do
        for _, o in ipairs({ table.unpack(square(x, 100, 0)._objects) }) do if instanceof(o, "IsoDoor") then removeObj(o) end end
    end
    check(saveLoad(true) == true, "再裝回 MOD")
    runMs(1500)
    check(slideParts() == "0/0/2" and #square(200, 100, 0)._objects == 1,
        "沒有 MOD 時門被打掉：裝回來第一次載入就收掉孤兒牆、標記與讀頭，兩端恢復看得見")
    saveLoad(true)
    local kept2 = {}
    for _, list in pairs(W.modData.MinidoracatKnoxPassTiles) do for k in pairs(list) do kept2[k] = true end end
    check(not kept2["141,100,1"] and kept2["140,100,0"] and not kept2["200,100,0"],
        "收掉的物件，下次載入就不再記它的位置；門片的格子不記")
    square(200, 100, 0)._objects, square(200, 100, 0)._special = {}, {}

    -- 更新前蓋的：存檔裡是舊編號、沒有記名
    for _, sq in pairs(W.squares) do for _, o in ipairs(sq._objects) do o._modData.KnoxPassTile = nil end end
    W.spriteIds = {}
    W.modData = nil
    local old = picture()
    check(saveLoad(true) == true and picture() == old, "更新前的存檔：照舊編號讀得到，圖不變")
    check(saveLoad(true) == true and #whites == 16 and picture() == old, "更新後第一次載入就補記名：下次存成原版編號，仍換得回來")
    check(saveLoad(false) == true and saveLoad(true) == true and picture() == old, "補記過的，拿掉 MOD 再裝回來照樣全部變回原樣")
    -- Builder 直接放的整座大門：錨點先換回來時，中間那片還是白門
    for x = 121, 126 do
        local md = square(x, 100, 0)._objects[1]._modData
        md.KnoxPassTile, md.builderEntry = nil, md.KnoxPassTile
    end
    check(saveLoad(true) == true and picture() == old, "Builder 放的整座大門照它自己的記名換回來")
    leaked = 0
    for _, w in ipairs(whites) do if w._smName and w._smName ~= "stale" then leaked = leaked + 1 end end
    check(leaked == 0, "Builder 放的整座大門逐片換回途中，模型沒有掛到還沒換回的白門上")
    removeObj(square(123, 100, 1)._objects[1])
    check(picture() ~= old and saveLoad(true) == true, "預備：大門車道上方少一面牆")
    runMs(1500)
    check(picture() == old, "門片讀進來是白門也照樣補二樓牆")

    -- 認錯門：方向或第幾片對不上、記名不是門片，留著原版白門
    local w1 = IsoDoor.new(nil, nil, "walls_garage_01_51", true)
    w1._modData.KnoxPassTile = "MinidoracatKnoxPass_barrier_3"    -- 西向的圖
    local w2 = IsoDoor.new(nil, nil, "walls_garage_01_51", true)
    w2._modData.KnoxPassTile = "MinidoracatKnoxPass_barrier_1"    -- 第 2 片
    local w3 = IsoDoor.new(nil, nil, "walls_garage_01_48", false)
    w3._modData.KnoxPassTile = "MinidoracatKnoxPass_barrier_6"    -- 機箱
    local function whole(field)   -- 記名對得上、但門上帶著搬不過去的東西
        local o = IsoDoor.new(nil, nil, "walls_garage_01_51", true)
        o._modData.KnoxPassTile = "MinidoracatKnoxPass_barrier_0"
        if field then o[field] = field == "_containers" and 1 or true end
        return o
    end
    local w4, w5, w6 = whole("_containers"), whole("_components"), whole()
    for i, o in ipairs({ w1, w2, w3, w4, w5, w6 }) do
        square(300 + i * 5, 100, 0):AddSpecialObject(o)
        loadSprite(o)
    end
    check(w1:getObjectIndex() == 0 and w2:getObjectIndex() == 0 and w3:getObjectIndex() == 0,
        "記名和門對不上（方向、第幾片、不是門片）：不換")
    check(w4:getObjectIndex() == 0 and w5:getObjectIndex() == 0 and w6:getObjectIndex() == -1, "門上帶著容器或元件：留著白門，不掉東西；沒帶的照換")

    -- 看位置清單途中出錯：清單還在，下次載入再試
    local o1, o2 = IsoObject.new(nil, nil, "MinidoracatKnoxPass_upperwall_0"), IsoObject.new(nil, nil, "MinidoracatKnoxPass_upperwall_0")
    for i, o in ipairs({ o1, o2 }) do
        square(403 + i, 100, 0):AddTileObject(o)
        KP.SaveAs.keep(o)
        o._spriteObj = setmetatable({ _id = 20000000 }, Sprite)
    end
    local restored = KP.Barrier.restored
    KP.Barrier.restored = function() error("boom") end
    local ok = pcall(loadChunk, 404, 100)
    KP.Barrier.restored = restored
    local list = W.modData.MinidoracatKnoxPassTiles["50,12"]
    check(not ok and list["404,100,0"] and list["405,100,0"], "換回途中出錯：同一個區塊的位置都還記著")
    loadChunk(404, 100)
    check(o1:getSprite():getName() ~= nil and o2:getSprite():getName() ~= nil, "下次載入接著換完")
    clean(from, "移除 MOD 的存檔")
end

-- 清單直接放進 for：主程式的 local 已到 Lua 的 200 個上限
for _, t in ipairs({
    scenarioParts, scenarioDock, scenarioDetection, scenarioAutoClose, scenarioLocks, scenarioCommands,
    scenarioSinglePlayer, scenarioLedger, scenarioCharging, scenarioReopen, scenarioUninstallOpen, scenarioGarage,
    scenarioDoubleDoorway, scenarioAutoDrive, scenarioLoadChunk, scenarioTagScript,
    scenarioTagHooks, scenarioPasses, scenarioWillOpenFor, scenarioBarrier, scenarioBarrierAnim, scenarioDriveWarn,
    scenarioReaderPost, scenarioColors, scenarioLoot, scenarioBarrierMirror, scenarioRollDoor, scenarioSettings,
    scenarioPassThrough, scenarioZombieLock, scenarioLockHold, scenarioModelGates, scenarioUpperWall, scenarioLaggyEcho, scenarioRollFlood, scenarioRollFloodEdges,
    scenarioShare,
    scenarioCoManagers, scenarioOutsideSafehouse, scenarioWatchWalk, scenarioWatchMissing, scenarioNeatCrafting, scenarioWatchDrive, scenarioIndestructible,
    scenarioRoadText, scenarioBasement, scenarioForceOpen, scenarioShootThrough,
    scenarioFlash,
    scenarioDismantle,
    scenarioBattery, scenarioModDataTrust,
    scenarioFence, scenarioSaveAs,
    function()
        out("情境：原登入名與逐門舊帳本")
        local function buildOK(p, tile)
            return ISBuildIsoEntity.isValidPerSquare({ player = p }, square(180, 100, 0),
                { getSpriteName = function() return "MinidoracatKnoxPass_" .. tile end })
        end
        freshWorld()
        local a, b = gate(100, { name = "Alice" }), gate(102, { name = "Bob" })
        local c, d = gate(104, { name = "Other" }), gate(106, { name = "Gone" })
        local v = car(a, 3, { tag = 0.5 })
        check(register(a, v).ok, "預備舊車登記")
        local id = v._parts.KnoxPassTag._item:getID()
        local old = 76561190000000000.0
        rec(a).sid, rec(a).mods = old, { [12345] = { at = 10 } }
        rec(b).co = { Alice = old + 128, Chris = true, Blank = false, Bad = "yes", Zero = 0, OtherBad = {} }
        rec(d).owner, rec(d).co, rec(d).coFaction, rec(d).share = nil, { Alice = true }, true, "both"
        saveWorld()
        local state = SAVE.MinidoracatKnoxPass.state
        state.version, state.users = 3, { Alice = old + 256, Chris = true, Stopped = false, Invalid = "yes" }
        state.confirmed, state.transfers = { Alice = "former" }, { history = "unchanged" }
        bootMod()
        local function query(p, g) return cmd(p, "query", { key = g.key }) end
        local alice = newPlayer("Alice", 101, 101)
        local _, owned = query(alice, a)
        local _, managed = query(alice, b)
        local _, plain = query(newPlayer("Chris", 102, 101), b)
        check(owned and owned.ownerOrAdmin and managed and not managed.ownerOrAdmin and plain and not plain.ownerOrAdmin,
            "舊數值與 true 沿用原門：持有、共管分開，綁定值不參與比對")
        check(#managed.co == 2 and managed.co[1] == "Alice" and managed.co[2] == "Chris"
            and cmd(alice, "managers", { key = b.key, add = "Other" }).why == "OwnerOnly"
            and cmd(alice, "uninstall", { key = b.key }).why == "OwnerOnly", "只列有效記錄，共管不能轉授或拆讀頭")
        alice._x = 105
        check(query(alice, c).why == "NotOwner" and query(alice, d).why == "NotOwner" and not rec(c).co,
            "同名在其他門沒有權限，無主舊門即使有共管名單也不開放管理")
        local admin = newPlayer("Admin", 106, 101, { caps = { CanSetupSafehouses = true } })
        local _, orphan = query(admin, d)
        check(orphan and orphan.ownerOrAdmin, "管理員仍可管理無主舊門")
        for _, bad in ipairs({ false, 0, -1, 1, 1e17, "76561190000000000", {} }) do
            rec(b).co.Stranger = bad
            check(query(newPlayer("Stranger", 102, 101), b).why == "NotOwner", "不把任意共管值當授權：" .. type(bad))
        end
        rec(b).co.Stranger = nil
        local blocked = newPlayer("Stopped", 102, 101)
        runMs(5250)
        check(not KP.Ledger.known("Stopped") and not KP.Ledger.known("Invalid") and query(blocked, b).why == "Unverified"
            and cmd(b.owner, "managers", { key = b.key, add = "Stopped" }).why == "UnknownPlayer", "無效名冊不因上線、搜尋而自動啟用")
        restart()
        state = SAVE.MinidoracatKnoxPass.state
        check(KP.Ledger.count() == 4 and rec(a).sid == old and rec(a).owner == "Alice" and rec(b).owner == "Bob"
            and rec(b).co.Alice == old + 128 and rec(b).co.Blank == false and state.users.Alice == old + 256
            and state.users.Stopped == false and state.confirmed.Alice == "former" and state.transfers.history == "unchanged"
            and KP.Ledger.gatesForTag(id)[a.key] and KP.Ledger.gatesForModule(12345)[a.key],
            "重開未增減門、未改寫舊欄位，車與手錶登記仍可查")
        state.users, state.version = nil, 1
        bootMod()
        check(KP.Ledger.known("Alice") and not KP.Ledger.known("Chris") and not rec(d).owner,
            "早期無名冊只補已知擁有者為候選，無主不補人")
        local _, oldCo = query(newPlayer("Chris", 102, 101), b)
        check(oldCo and not oldCo.ownerOrAdmin, "沒有名冊的現有共管仍可管理原門")

        local p = newPlayer("First", 100, 101)
        step()
        p._name = "Alice"
        local denied = cmd(p, "summary", { key = a.key, seq = 73 })
        check(denied.why == "Unverified" and denied.seq == 73 and not buildOK(p, "barrier_160"), "同物件改名停用，拆除拒絕保留序號，建造不扣料")
        p._name = "First"
        runMs(5250)
        check(query(p, a).why == "Unverified", "改回原名並跨過名冊刷新仍停用該物件")
        local fresh = newPlayer("Alice", 100, 101)
        local _, again = query(fresh, a)
        check(p:getOnlineID() == fresh:getOnlineID() and again and again.ownerOrAdmin and buildOK(fresh, "barrier2_16"),
            "重連或重生的新物件重用同一位置仍重新判定")
        local animal = newPlayer("Alice", 100, 101)
        classOf[animal] = "IsoAnimal"
        for _, invalid in ipairs({ newPlayer("  \t", 100, 101), animal, newPlayer("Alice", 100, 101, { num = 1 }) }) do
            check(query(invalid, a).why == "Unverified" and not buildOK(invalid, "barrier_160") and not buildOK(invalid, "barrier2_16"),
                "空白、動物、額外座位不參與門禁與內建讀頭建造")
        end
        seat(p, v, 0)
        local mark = #W.sent
        step()
        check(not a.door:IsOpen() and #sentTo(p, mark, "passes") == 0, "停用中的駕駛不感應、不推播")
        rec(a).trigger = "flash"
        for i = 1, 2 do
            fire("OnClientCommand", "vehicle", "setHeadlightsOn", p, { on = true })
            step()
        end
        check(not a.door:IsOpen(), "改名停用期間閃燈也不會開門")
        rec(a).trigger = nil
        unseat(p)
        seat(fresh, v, 0)
        step()
        check(a.door:IsOpen() and #sentTo(fresh, mark, "passes") == 1, "新物件駕駛舊登記車能感應通行")
        state.users = "unreadable"
        bootMod()
        check(not KP.Ledger.gates() and query(fresh, a).why == "Unverified" and not buildOK(fresh, "barrier_160"),
            "名冊結構不明時停用帳本，不視作空世界")
        saveWorld()
        check(SAVE.MinidoracatKnoxPass.state.gates[a.key].sid == old and SAVE.MinidoracatKnoxPass.state.users == "unreadable",
            "帳本無法讀取仍原樣保留")
        freshWorld("sp")
        saveWorld()
        SAVE.MinidoracatKnoxPass.state.version = 99
        bootMod()
        local me = newPlayer("me", 100, 102)
        W.locals = { me }
        local tool = me._inv:AddItem(READER)
        makeDoor("IsoDoor", 100, 100)
        fire("OnClientCommand", KP.MODULE, "install", me, { x = 100, y = 100, z = 0, index = 0, itemId = tool:getID() })
        check(tool:getContainer() == me._inv and not KP.Ledger.gates() and not buildOK(me, "barrier_160")
            and not KP.Ledger.put("test", { tags = {} }), "單人壞帳本：不扣讀頭，內建讀頭也不寫入")
    end,
    -- 拆除確認摘要（Server.lua H.summary）與 Client.lua（say／sayWhy／confirmRemove／onResult／onFillMenu）
    function()
        out("情境：summary 指令（MP 與 SP）")
        freshWorld()
        local from = #logLines + 1
        local g = gate(100)
        local r = rec(g)
        local v1 = car(g, 3, { tag = 0.5 })
        register(g, v1)
        KP.Ledger.addModule(g.key, r, 777001, { at = 0 })
        r.co = { co = true }
        local co = newPlayer("co", 100, 101)
        local other = newPlayer("other", 100, 101)
        local admin = newPlayer("admin", 100, 130, { caps = { CanSetupSafehouses = true } })
        local function askSummary(p, args)
            local mark = #W.sent + 1
            fire("OnClientCommand", "MinidoracatKnoxPass", "summary", p, args)
            local res, sum
            for i = mark, #W.sent do
                local m = W.sent[i]
                if m.cmd == "result" then res = m.args elseif m.cmd == "summary" then sum = m.args end
            end
            return res, sum
        end
        g.owner._y = 120   -- 遠超 MANAGE_RANGE（3 格）
        local rOwn, sOwn = askSummary(g.owner, { key = g.key, seq = 42 })
        check(rOwn == nil and sOwn ~= nil and sOwn.key == g.key and sOwn.passes == 2 and sOwn.seq == 42,
            "summary：擁有者站 3 格外仍拿到總登記數（1 車＋1 模組＝2）並原樣帶回 seq")
        local rAdm, sAdm = askSummary(admin, { key = g.key, seq = 7 })
        check(rAdm == nil and sAdm ~= nil and sAdm.key == g.key and sAdm.passes == 2 and sAdm.seq == 7,
            "summary：管理員站遠處也拿到總登記數並帶回 seq")
        local rCo, sCo = askSummary(co, { key = g.key, seq = 11 })
        check(sCo == nil and rCo ~= nil and rCo.ok == false and rCo.why == "OwnerOnly" and rCo.key == g.key and rCo.seq == 11,
            "summary：共同管理者回 OwnerOnly、帶回 seq、不回 summary")
        local rOth, sOth = askSummary(other, { key = g.key, seq = 12 })
        check(sOth == nil and rOth ~= nil and rOth.ok == false and rOth.why == "OwnerOnly" and rOth.key == g.key and rOth.seq == 12,
            "summary：非擁有者回 OwnerOnly、帶回 seq、不回 summary")
        local rMiss, sMiss = askSummary(g.owner, { key = "999,999,0N", seq = 13 })
        check(sMiss == nil and rMiss ~= nil and rMiss.ok == false and rMiss.why == "NoReader" and rMiss.key == "999,999,0N" and rMiss.seq == 13,
            "summary：不存在的 key 回 NoReader 並帶回 seq")
        local rBad, sBad = askSummary(g.owner, { key = 123, seq = 14 })
        check(sBad == nil and rBad ~= nil and rBad.ok == false and rBad.why == "BadArgs" and rBad.seq == 14,
            "summary：非字串 key 回 BadArgs 並帶回 seq")
        -- 觸發分派器頻率限制：summary 也帶回 seq
        local rRate
        for i = 1, 25 do rRate = askSummary(other, { key = g.key, seq = 100 + i }) end
        check(rRate and rRate.why == "RateLimited" and rRate.key == g.key and rRate.seq == 125,
            "summary 頻率限制出口也帶回 seq 與 key")
        -- A4／E11：H.uninstall 權限先於 expect 核對（共同管理者回 OwnerOnly、非擁有者回 NotOwner，不洩漏登記數）
        nowMs = nowMs + 10001
        co._inv:AddItem("Base.Screwdriver")
        other._inv:AddItem("Base.Screwdriver")
        check(cmd(co, "uninstall", { key = g.key, expect = 999 }).why == "OwnerOnly"
            and cmd(co, "uninstall", { key = g.key, expect = 2 }).why == "OwnerOnly"
            and KP.Ledger.get(g.key) ~= nil,
            "E11 H.uninstall：共同管理者帶 expect 仍回 OwnerOnly，不回 PassesChanged 洩漏登記數")
        check(cmd(other, "uninstall", { key = g.key, expect = 999 }).why == "NotOwner"
            and cmd(other, "uninstall", { key = g.key, expect = 2 }).why == "NotOwner"
            and KP.Ledger.get(g.key) ~= nil,
            "E11 H.uninstall：非擁有者帶 expect 仍回 NotOwner，不回 PassesChanged 洩漏登記數")
        g.owner._y = 101
        check(cmd(g.owner, "uninstall", { key = g.key, expect = "2" }).why == "BadArgs" and KP.Ledger.get(g.key) ~= nil,
            "A4 H.uninstall：expect 非整數回 BadArgs、帳本保留")
        check(cmd(g.owner, "uninstall", { key = g.key, expect = 1 }).why == "PassesChanged" and KP.Ledger.get(g.key) ~= nil,
            "A4 H.uninstall：expect 不符（實為 2、送 1）回 PassesChanged、帳本保留")
        check(cmd(g.owner, "uninstall", { key = g.key, expect = 2 }).ok == true and KP.Ledger.get(g.key) == nil,
            "A4 H.uninstall：expect 相符（2）正常拆下、帳本清除")
        clean(from, "summary（MP）")

        -- SP：回覆直接呼叫 KP.clientReceive
        freshWorld("sp")
        local spFrom = #logLines + 1
        local spGot = {}
        KP.clientReceive = function(command, args) spGot[#spGot + 1] = { cmd = command, args = args } end
        local d = makeDoor("IsoDoor", 100, 100)
        square(100, 100, 0)._grid = true
        local me = newPlayer("me", 100, 102)
        W.locals = { me }
        local rd = me._inv:AddItem(READER)
        fire("OnClientCommand", "MinidoracatKnoxPass", "install", me,
            { x = 100, y = 100, z = 0, index = d:getObjectIndex(), itemId = rd:getID() })
        local spKey = spGot[1] and spGot[1].args and spGot[1].args.key
        local sv = makeVehicle(100, 105, { tag = 0.5 })
        fire("OnClientCommand", "MinidoracatKnoxPass", "register", me, { key = spKey, vehicleIds = { sv:getId() } })
        spGot = {}
        me._y = 125
        fire("OnClientCommand", "MinidoracatKnoxPass", "summary", me, { key = spKey })
        check(#spGot == 1 and spGot[1].cmd == "summary" and spGot[1].args.key == spKey and spGot[1].args.passes == 1,
            "summary（SP）：擁有者遠離大門，回覆經 KP.clientReceive 帶 passes=1")
        clean(spFrom, "summary（SP）")

        out("情境：Client.lua（通知、確認框、右鍵選單順序）")
        freshWorld("client")
        local cFrom = #logLines + 1
        local savedGetText = getText
        local savedGetTextOrNull = getTextOrNull
        local savedSendCmd = sendClientCommand
        local savedTimed = ISBaseTimedAction
        local savedTimedQ = ISTimedActionQueue
        local savedLuautils = luautils
        local savedUI = MinidoracatUI
        local savedCtx = ISContextMenu
        local savedWorldMenu = ISWorldObjectContextMenu
        local savedInvMenu = ISInventoryPaneContextMenu
        local savedJoy = JoypadState
        local savedCore = getCore
        local savedKb = Keyboard
        local savedKeybind = KeybindId

        local toasts, dialogs, clientSent, queued = {}, {}, {}, {}
        local toastThrows = false
        local walkDoorOk, walkAdjOk = true, true
        local WARN_COL = { r = 1, g = 0.55, b = 0.2, a = 1 }
        local ERR_COL = { r = 0.9, g = 0.35, b = 0.3, a = 1 }
        local mockColors = { warning = WARN_COL, errorText = ERR_COL }
        MinidoracatUI = {
            v1 = {
                API_MAJOR = 1, API_REVISION = 30,
                CAPABILITIES = { toast = true, dialog = true },
                Theme = { create = function() return { colors = mockColors } end },
                Toast = { show = function(opts)
                    if toastThrows then error("toast boom") end
                    toasts[#toasts + 1] = opts
                    return true
                end },
                Dialog = { show = function(opts) dialogs[#dialogs + 1] = opts; return {} end },
            },
        }
        ISBaseTimedAction = {
            derive = function(self, _) local cls = {}; setmetatable(cls, { __index = self }); return cls end,
            new = function(cls, chr) return setmetatable({ character = chr }, cls) end,
            perform = function() end,
            stop = function() end,
        }
        ISTimedActionQueue = { add = function(act) queued[#queued + 1] = act end }
        luautils = {
            walkAdjWindowOrDoor = function() return walkDoorOk end,
            walkAdj = function() return walkAdjOk end,
        }
        sendClientCommand = function(p, mod, command, args)
            clientSent[#clientSent + 1] = { player = p, mod = mod, cmd = command, args = args }
        end
        local checkedCalls = 0
        local function newMenu()
            local m = { options = {}, subs = {} }
            function m:addOption(name, target, onSelect, p1, p2, p3)
                local o = { name = name, target = target, onSelect = onSelect, param1 = p1, param2 = p2, param3 = p3 }
                self.options[#self.options + 1] = o
                return o
            end
            function m:addSubMenu(opt, sub) self.subs[opt.name] = sub end
            function m:setOptionChecked() checkedCalls = checkedCalls + 1 end
            function m:removeOptionByName(name)
                for i = #self.options, 1, -1 do if self.options[i].name == name then table.remove(self.options, i) end end
            end
            return m
        end
        ISContextMenu = { getNew = function() return newMenu() end }
        ISWorldObjectContextMenu = { addToolTip = function() return {} end, equip = function() end }
        ISInventoryPaneContextMenu = { addToolTip = function() return {} end, wearItem = function() end }
        JoypadState = { players = {} }
        getCore = function() return { getKey = function() return 0 end, isKey = function() return false end } end
        Keyboard = { getKeyName = function() return "F" end }
        KeybindId = { TOGGLE_VEHICLE_HEADLIGHTS = 1, LIGHT_SOURCE = 2 }
        local knownTexts = {
            IGUI_KnoxPass_WhyTitle_NoPower = "NoPowerTitle",
            IGUI_KnoxPass_WhyTitle_NeedFlash = "NeedFlashTitle",
            IGUI_KnoxPass_WhyTitle_NoPath = "NoPathTitle",
            IGUI_KnoxPass_WhyTitle_EmptyCase = "",
            IGUI_KnoxPass_Fail = "FailTitle",
            IGUI_KnoxPass_Why_NoPower = "why:NoPower",
            IGUI_KnoxPass_Why_NeedFlash = "why:NeedFlash",
            IGUI_KnoxPass_Why_TagChanged = "why:TagChanged",
            IGUI_KnoxPass_Why_OwnerOnly = "why:OwnerOnly",
            IGUI_KnoxPass_Why_Unverified = "why:Unverified",
            IGUI_KnoxPass_Why_NoReader = "why:NoReader",
            IGUI_KnoxPass_Why_NoGate = "why:NoGate",
            IGUI_KnoxPass_Why_NoPath = "why:NoPath",
            IGUI_KnoxPass_Why_Blocked = "why:Blocked",
            IGUI_KnoxPass_Why_NeedScrewdriver = "why:NeedScrewdriver",
            IGUI_KnoxPass_Why_NeedTorch = "why:NeedTorch",
            IGUI_KnoxPass_Why_NeedHammer = "why:NeedHammer",
            IGUI_KnoxPass_Why_RateLimited = "why:RateLimited",
            IGUI_KnoxPass_Why_Error = "why:Error",
        }
        getText = function(k, a, b)
            local base = knownTexts[k] or k
            if b ~= nil then return base .. "|" .. tostring(a) .. "|" .. tostring(b) end
            if a ~= nil then return base .. "|" .. tostring(a) end
            return base
        end
        getTextOrNull = function(k, a, b)
            local base = knownTexts[k]
            if base == nil then return nil end
            if b ~= nil then return base .. "|" .. tostring(a) .. "|" .. tostring(b) end
            if a ~= nil then return base .. "|" .. tostring(a) end
            return base
        end

        loaded["TimedActions/ISBaseTimedAction"] = true
        assert(loadfile(MEDIA .. "/client/MinidoracatKnoxPass/Client.lua"))()
        local C = KP.Client
        local halos = {}
        local p = newPlayer("owner", 100, 102)
        p.setHaloNote = function(_, txt, r, g, b) halos[#halos + 1] = { text = txt, r = r, g = g, b = b } end
        p.isTimedActionInstant = function() return false end
        p.getPrimaryHandItem = function() return nil end
        p.isEquippedClothing = function() return false end
        W.locals = { p }

        -- 1. C.say：三色、無 holdMs、maxLines=5、halo 字串與相容 3 參數呼叫
        C.say(p, "plain ok", nil, nil, nil)
        local t1 = toasts[#toasts]
        check(t1 and t1.title == nil and t1.message == "plain ok" and t1.holdMs == nil and t1.maxLines == 5 and t1.colors == nil and #halos == 0,
            "C.say 一般：無 title、無 holdMs、無 colors、maxLines=5")
        C.say(p, "do flash", "warn", "halo warn", "WarnHead")
        local t2 = toasts[#toasts]
        check(t2 and t2.title == "WarnHead" and t2.message == "do flash" and t2.colors and t2.colors.border == WARN_COL
            and halos[#halos] and halos[#halos].text == "halo warn",
            "C.say warn：橘框（warning）＋字串 halo")
        C.say(p, "failed msg", true)   -- 舊 3 參數相容呼叫
        local t3 = toasts[#toasts]
        check(t3 and t3.title == nil and t3.message == "failed msg" and t3.colors and t3.colors.border == ERR_COL,
            "C.say 舊 3 參數紅框相容（errorText）")
        -- A10：無 Toast 或 Toast.show 拋錯且無專用 halo 時，頭頂提示要含 title
        MinidoracatUI.v1.CAPABILITIES.toast = false
        C.say(p, "detail body", nil, nil, "DoneHead")
        check(halos[#halos] and halos[#halos].text == "DoneHead detail body",
            "A10 無 Toast 且無專用 halo：頭頂提示包含 title 與 text")
        C.say(p, "detail body", "warn", "Dedicated halo", "WarnHead")
        check(halos[#halos] and halos[#halos].text == "Dedicated halo",
            "A10 無 Toast 但有專用字串 halo：頭頂顯示專用 halo、不重拼 title")
        MinidoracatUI.v1.CAPABILITIES.toast = true
        toastThrows = true
        C.say(p, "err body", true, nil, "ErrHead")
        check(halos[#halos] and halos[#halos].text == "ErrHead err body",
            "A10 Toast.show 拋錯且無專用 halo：頭頂提示包含 title 與 text")
        toastThrows = false

        -- 2. C.sayWhy：getTextOrNull（A9）有專屬 WhyTitle vs nil／空字串退回 Fail、NeedFlash 走 warn、haloKey
        local h0 = #halos
        C.sayWhy(p, "NoPower", nil, nil)
        local tw1 = toasts[#toasts]
        check(tw1.title == "NoPowerTitle" and tw1.message == "why:NoPower" and tw1.colors.border == ERR_COL and #halos == h0,
            "C.sayWhy：getTextOrNull 命中 WhyTitle_NoPower，紅框")
        C.sayWhy(p, "TagChanged", nil, nil)
        local tw2 = toasts[#toasts]
        check(tw2.title == "FailTitle" and tw2.message == "why:TagChanged" and tw2.colors.border == ERR_COL,
            "C.sayWhy：getTextOrNull 回 nil 時退回 IGUI_KnoxPass_Fail")
        C.sayWhy(p, "EmptyCase", nil, nil)
        local twEmpty = toasts[#toasts]
        check(twEmpty.title == "FailTitle",
            "C.sayWhy：getTextOrNull 回空字串時也退回 IGUI_KnoxPass_Fail（A9）")
        C.sayWhy(p, "NeedFlash", "AheadHead", "IGUI_KnoxPass_AheadWarn")
        local tw3 = toasts[#toasts]
        check(tw3.title == "AheadHead" and tw3.message == "why:NeedFlash|IGUI_KnoxPass_HeadlightButton"
            and tw3.colors.border == WARN_COL
            and halos[#halos].text == "IGUI_KnoxPass_AheadWarn|why:NeedFlash|IGUI_KnoxPass_HeadlightButton",
            "C.sayWhy NeedFlash：橘框＋自訂標題＋格式化 haloKey")

        -- 3. onResult：登記全成功（一般 vs 閃燈 B2）／部分成功／全失敗、安裝成功、單句成功、walk
        C.lastPlayer = p
        KP.clientReceive("result", { cmd = "register", ok = true, done = 3, failed = 0 })
        local tr1 = toasts[#toasts]
        check(tr1.title == "IGUI_KnoxPass_RegisterDone|3" and tr1.message == "IGUI_KnoxPass_RegisterDoneHint" and tr1.colors == nil,
            "onResult 登記全成功（一般門）：title=RegisterDone、message=RegisterDoneHint、灰框")
        KP.clientReceive("result", { cmd = "register", ok = true, done = 1, failed = 0, trigger = "flash" })
        local tr1f = toasts[#toasts]
        check(tr1f.title == "IGUI_KnoxPass_RegisterDone|1"
            and tr1f.message == "IGUI_KnoxPass_RegisterDoneFlashHint|IGUI_KnoxPass_HeadlightButton" and tr1f.colors == nil,
            "E9 onResult 登記全成功（閃燈門）：RegisterDoneFlashHint 帶 KP.headlightKeyName()")
        KP.clientReceive("result", { cmd = "register", ok = true, done = 2, failed = 1, why = "TagChanged" })
        local tr2 = toasts[#toasts]
        check(tr2.title == "IGUI_KnoxPass_RegisterDone|2"
            and tr2.message == "IGUI_KnoxPass_RegisterSkipped|1|why:TagChanged" and tr2.colors.border == WARN_COL,
            "onResult 登記部分成功（一般門）：title=RegisterDone、message=RegisterSkipped、橘框")
        KP.clientReceive("result", { cmd = "register", ok = true, done = 2, failed = 1, why = "TagChanged", trigger = "flash" })
        local tr2f = toasts[#toasts]
        check(tr2f.title == "IGUI_KnoxPass_RegisterDone|2"
            and tr2f.message == "IGUI_KnoxPass_RegisterSkipped|1|why:TagChanged IGUI_KnoxPass_RegisterDoneFlashHint|IGUI_KnoxPass_HeadlightButton"
            and tr2f.colors.border == WARN_COL,
            "E9 onResult 登記部分成功（閃燈門）：警告內文後面接 RegisterDoneFlashHint 帶按鍵")
        KP.clientReceive("result", { cmd = "register", ok = false, done = 0, failed = 1, why = "TagChanged" })
        local tr3 = toasts[#toasts]
        check(tr3.title == "FailTitle" and tr3.message == "why:TagChanged" and tr3.colors.border == ERR_COL,
            "onResult 登記全失敗：走 sayWhy（紅框）")
        KP.clientReceive("result", { cmd = "install", ok = true })
        local ti = toasts[#toasts]
        check(ti.title == "IGUI_KnoxPass_Installed" and ti.message == "IGUI_KnoxPass_InstalledHint" and ti.colors == nil,
            "onResult 安裝成功：title=Installed、message=InstalledHint")
        KP.clientReceive("result", { cmd = "uninstall", ok = true })
        local tu = toasts[#toasts]
        check(tu.title == nil and tu.message == "IGUI_KnoxPass_Uninstalled" and tu.colors == nil,
            "onResult 拆讀頭成功：無 title，結果句放 message")
        KP.clientReceive("result", { cmd = "walk", ok = false, why = "NoPower" })
        local twk = toasts[#toasts]
        check(twk.title == "IGUI_KnoxPass_WalkTitle" and twk.message == "why:NoPower"
            and halos[#halos].text == "IGUI_KnoxPass_WalkWarn|why:NoPower",
            "onResult walk 失敗：WalkTitle＋WalkWarn halo")

        -- 4. C.confirmRemove 與 summary seq 配對（A2／A3／A4／E3／E4）
        local ran, lastExpect, lastBare = 0, "unset", "unset"
        local function go(exp, bare) ran = ran + 1; lastExpect = exp; lastBare = bare end
        C.confirmRemove(p, "reader", "100,100,0N", go)
        local seq0 = clientSent[#clientSent].args.seq
        KP.clientReceive("summary", { key = "100,100,0N", passes = 5, seq = seq0 })
        local d1 = dialogs[#dialogs]
        check(d1 and d1.danger == true and d1.opaque == true and d1.title == "ContextMenu_KnoxPass_Remove"
            and d1.confirmText == "ContextMenu_KnoxPass_Remove" and d1.cancelText == "IGUI_KnoxPass_Back"
            and d1.text == "IGUI_KnoxPass_ConfirmRemove|5" and clientSent[#clientSent].cmd == "summary",
            "confirmRemove 拆下讀頭：summary 回 passes=5 才開框（danger/opaque/Back）")
        d1.onResult(false)
        check(ran == 0, "confirmRemove 按取消不執行 go()")
        d1.onResult(true)
        check(ran == 1 and lastExpect == 5 and lastBare == false, "confirmRemove 按確認執行 go(expect=5, bare=false)")

        local sent0 = #clientSent
        C.confirmRemove(p, "bare", nil, go)
        local d2 = dialogs[#dialogs]
        check(d2 and d2.text == "IGUI_KnoxPass_ConfirmDismantleBare" and #clientSent == sent0,
            "confirmRemove bare：不送 summary 直接開框")
        d2.onResult(true)
        check(ran == 2 and lastExpect == nil and lastBare == true, "A4／E3 confirmRemove bare 按確認傳 expect=nil、bare=true")

        local dBefore = #dialogs
        C.confirmRemove(p, "gate", "100,100,0N", go, "ContextMenu_KnoxPass_DismantleBarrier")
        local seqGate = clientSent[#clientSent].args.seq
        check(#dialogs == dBefore and C.pendingRemove ~= nil and clientSent[#clientSent].cmd == "summary"
            and clientSent[#clientSent].args.key == "100,100,0N" and type(seqGate) == "number",
            "confirmRemove 無 passes：記 pendingRemove 並送帶 seq 的 summary")
        KP.clientReceive("summary", { key = "other,key", passes = 9, seq = seqGate })
        check(#dialogs == dBefore and C.pendingRemove ~= nil, "不同 key 的 summary 回覆忽略、保留 pendingRemove")
        KP.clientReceive("summary", { key = "100,100,0N", passes = 9 })
        check(#dialogs == dBefore and C.pendingRemove ~= nil, "A2 缺 seq 的 summary 成功回覆忽略、保留 pendingRemove")
        KP.clientReceive("summary", { key = "100,100,0N", passes = 3, seq = seqGate })
        local d3 = dialogs[#dialogs]
        check(#dialogs == dBefore + 1 and C.pendingRemove == nil and d3.title == "ContextMenu_KnoxPass_DismantleBarrier"
            and d3.confirmText == "ContextMenu_KnoxPass_DismantleBarrier" and d3.text == "IGUI_KnoxPass_ConfirmDismantle|3",
            "匹配的 summary 回覆清 pendingRemove 並開確認框（帶 passes 與標題）")
        d3.onResult(true)
        check(ran == 3 and lastExpect == 3, "A4 summary 回 passes=3，確認時傳 expect=3")

        -- A2：同 key 連點兩次，只開一次框且用最後一次的動作；舊 seq 失敗不清新 pending
        local actA, actB = 0, 0
        dBefore = #dialogs
        local tBefore = #toasts
        C.confirmRemove(p, "reader", "150,100,0N", function() actA = actA + 1 end)
        local seq1 = clientSent[#clientSent].args.seq
        C.confirmRemove(p, "gate", "150,100,0N", function(e) actB = actB + 1; lastExpect = e end, "ContextMenu_KnoxPass_DismantleGate")
        local seq2 = clientSent[#clientSent].args.seq
        check(seq2 > seq1, "A2 seq 遞增")
        -- 舊 seq 失敗：不提示、不清 pending
        KP.clientReceive("result", { cmd = "summary", ok = false, why = "OwnerOnly", key = "150,100,0N", seq = seq1 })
        check(C.pendingRemove ~= nil and C.pendingRemove.seq == seq2 and #toasts == tBefore and #dialogs == dBefore,
            "A2 舊 seq 的 summary 失敗不提示、不清新 pending")
        -- 舊 seq 成功：忽略、不開框
        KP.clientReceive("summary", { key = "150,100,0N", passes = 9, seq = seq1 })
        check(C.pendingRemove ~= nil and C.pendingRemove.seq == seq2 and #dialogs == dBefore,
            "A2 舊 seq 的 summary 成功被忽略、不開框")
        -- 新 seq 成功：開一次框且執行第二次動作
        KP.clientReceive("summary", { key = "150,100,0N", passes = 4, seq = seq2 })
        local dLatest = dialogs[#dialogs]
        check(#dialogs == dBefore + 1 and C.pendingRemove == nil and dLatest.text == "IGUI_KnoxPass_ConfirmDismantle|4",
            "A2 同 key 連點兩次：只開一次框且為最後一次動作")
        dLatest.onResult(true)
        check(actA == 0 and actB == 1 and lastExpect == 4, "A2 執行的是第二次點擊的回呼")

        -- A2：A→B 切換後 A 的回覆（成功與失敗）被忽略
        dBefore, tBefore = #dialogs, #toasts
        C.confirmRemove(p, "reader", "160,100,0N", function() actA = actA + 1 end)
        local seqA = clientSent[#clientSent].args.seq
        C.confirmRemove(p, "reader", "170,100,0N", function() actB = actB + 1 end)
        local seqB = clientSent[#clientSent].args.seq
        KP.clientReceive("summary", { key = "160,100,0N", passes = 1, seq = seqA })
        KP.clientReceive("result", { cmd = "summary", ok = false, why = "OwnerOnly", key = "160,100,0N", seq = seqA })
        check(#dialogs == dBefore and #toasts == tBefore and C.pendingRemove and C.pendingRemove.seq == seqB,
            "A2 A→B 切換後 A 的成功與失敗回覆皆被忽略、保留 B 的 pending")
        KP.clientReceive("summary", { key = "170,100,0N", passes = 0, seq = seqB })
        check(#dialogs == dBefore + 1 and C.pendingRemove == nil, "A2 B 的回覆正常開框")

        -- A2：無 seq 失敗（分派器帶不回 seq 退路）：不同 key 忽略、同 key 才清 pending 並提示
        dBefore, tBefore = #dialogs, #toasts
        C.confirmRemove(p, "reader", "200,100,0N", go)
        local seqNoSeq = clientSent[#clientSent].args.seq
        KP.clientReceive("result", { cmd = "summary", ok = false, why = "RateLimited", key = "999,100,0N" })
        check(C.pendingRemove ~= nil and C.pendingRemove.seq == seqNoSeq and #toasts == tBefore,
            "A2 無 seq 的 summary 失敗且不同 key：忽略、保留 pending、不提示")
        KP.clientReceive("result", { cmd = "summary", ok = false, why = "RateLimited", key = "200,100,0N" })
        check(C.pendingRemove == nil and #dialogs == dBefore and toasts[#toasts].message == "why:RateLimited",
            "A2 無 seq 的 summary 失敗且同 key：清 pending 並顯示失敗提示")

        -- summary 失敗（帶正確 seq）清 pendingRemove、不開框、走失敗提示
        dBefore = #dialogs
        C.confirmRemove(p, "reader", "200,100,0N", go)
        local seqFail = clientSent[#clientSent].args.seq
        KP.clientReceive("result", { cmd = "summary", ok = false, why = "OwnerOnly", key = "200,100,0N", seq = seqFail })
        check(C.pendingRemove == nil and #dialogs == dBefore and toasts[#toasts].message == "why:OwnerOnly",
            "summary 失敗：清 pendingRemove、不開框、顯示失敗提示")

        -- A3／E3：summary 回 NoReader 而 pending.kind == "gate" 時改開 bare 確認框，按確認不送 expect 且帶 bare=true
        dBefore, tBefore = #dialogs, #toasts
        local bareRan, bareExp, bareFlag = 0, "unset", "unset"
        C.confirmRemove(p, "gate", "210,100,0N",
            function(e, b) bareRan = bareRan + 1; bareExp = e; bareFlag = b end, "ContextMenu_KnoxPass_DismantleGate")
        local seqStale = clientSent[#clientSent].args.seq
        KP.clientReceive("result", { cmd = "summary", ok = false, why = "NoReader", key = "210,100,0N", seq = seqStale })
        local dBare = dialogs[#dialogs]
        check(C.pendingRemove == nil and #dialogs == dBefore + 1 and #toasts == tBefore
            and dBare.text == "IGUI_KnoxPass_ConfirmDismantleBare" and dBare.title == "ContextMenu_KnoxPass_DismantleGate",
            "A3 gate 收到 NoReader：改開 bare 確認框、不彈失敗提示")
        dBare.onResult(true)
        check(bareRan == 1 and bareExp == nil and bareFlag == true, "A3／E3 bare 確認框按確認不傳 expect 且傳 bare=true")
        -- 對照：reader 收到 NoReader 仍報錯、不開框
        dBefore, tBefore = #dialogs, #toasts
        C.confirmRemove(p, "reader", "210,100,0N", go)
        local seqRmNo = clientSent[#clientSent].args.seq
        KP.clientReceive("result", { cmd = "summary", ok = false, why = "NoReader", key = "210,100,0N", seq = seqRmNo })
        check(C.pendingRemove == nil and #dialogs == dBefore and #toasts == tBefore + 1
            and toasts[#toasts].message == "why:NoReader",
            "A3 對照：reader 收到 NoReader 照舊提示錯誤、不開框")

        -- E4：管理視窗發起的拆讀頭 pending（fromWindow=true）由 C.cancelPendingRemove(true) 清除，右鍵選單發起的不受影響
        dBefore, tBefore = #dialogs, #toasts
        C.confirmRemove(p, "reader", "220,100,0N", go, nil, true)
        local seqWin = clientSent[#clientSent].args.seq
        check(C.pendingRemove ~= nil and C.pendingRemove.fromWindow == true, "E4 管理視窗發起的 pending 記 fromWindow=true")
        C.cancelPendingRemove(true)
        check(C.pendingRemove == nil, "E4 C.cancelPendingRemove(true) 清掉 fromWindow 的 pending")
        KP.clientReceive("summary", { key = "220,100,0N", passes = 2, seq = seqWin })
        KP.clientReceive("result", { cmd = "summary", ok = false, why = "OwnerOnly", key = "220,100,0N", seq = seqWin })
        check(#dialogs == dBefore and #toasts == tBefore, "E4 已清掉的 fromWindow pending 收到遲來 summary 不開框也不提示")
        -- 右鍵選單發起的 pending：fromWindowOnly=true 不清，summary 回來仍開框
        C.confirmRemove(p, "reader", "221,100,0N", go)
        local seqMenu = clientSent[#clientSent].args.seq
        check(C.pendingRemove ~= nil and C.pendingRemove.fromWindow == nil, "E4 右鍵選單發起的 pending 不帶 fromWindow")
        C.cancelPendingRemove(true)
        check(C.pendingRemove ~= nil and C.pendingRemove.seq == seqMenu, "E4 C.cancelPendingRemove(true) 不清右鍵選單發起的 pending")
        KP.clientReceive("summary", { key = "221,100,0N", passes = 1, seq = seqMenu })
        check(#dialogs == dBefore + 1 and C.pendingRemove == nil, "E4 右鍵選單 pending 不受影響，summary 回來照常開框")
        -- fromWindowOnly=false 或無參：右鍵選單發起的 pending 也會被清掉
        C.confirmRemove(p, "reader", "222,100,0N", go)
        C.cancelPendingRemove(false)
        check(C.pendingRemove == nil, "E4 C.cancelPendingRemove(false) 清除右鍵選單 pending")
        C.confirmRemove(p, "reader", "223,100,0N", go)
        C.cancelPendingRemove()
        check(C.pendingRemove == nil, "E4 C.cancelPendingRemove() 無參清除 pending")

        -- 無 dialog 能力直接 go(nil, isBare)，不送 summary
        local sentBefore = #clientSent
        local ranBefore = ran
        MinidoracatUI.v1.CAPABILITIES.dialog = false
        C.confirmRemove(p, "reader", "300,100,0N", go)
        check(ran == ranBefore + 1 and lastExpect == nil and lastBare == false and #clientSent == sentBefore,
            "框架無 dialog 能力：不送 summary 直接呼叫 go(nil, false)")
        MinidoracatUI.v1.CAPABILITIES.dialog = true

        -- A4／A5／E2／E3／E12：queueUninstall／queueDismantle 失敗提示（每次記通知數並斷言新增 1 筆）、expect 與 bare 傳遞
        local qDoor = makeDoor("IsoDoor", 105, 100)
        local qEnd = makePiece("IsoThumpable", 106, 100, true, 0)
        local q0 = #queued
        local tn
        -- 門已不在（1：getSquare 為 nil）
        local goneDoor = { getSquare = function() return nil end, getObjectIndex = function() return -1 end }
        tn = #toasts
        C.queueUninstall(p, goneDoor, "105,100,0N", 2)
        check(#queued == q0 and #toasts == tn + 1 and toasts[#toasts].message == "why:NoGate",
            "A5／E12 queueUninstall 門已不在（getSquare=nil）：新增 1 筆 NoGate")
        tn = #toasts
        C.queueDismantle(p, goneDoor, 2)
        check(#queued == q0 and #toasts == tn + 1 and toasts[#toasts].message == "why:NoGate",
            "A5／E12 queueDismantle 門已不在（getSquare=nil）：新增 1 筆 NoGate")
        -- 門已不在（2：getSquare 有效但 getObjectIndex == -1）
        local removedDoor = { getSquare = function() return square(105, 100, 0) end, getObjectIndex = function() return -1 end }
        tn = #toasts
        C.queueUninstall(p, removedDoor, "105,100,0N", 2)
        check(#queued == q0 and #toasts == tn + 1 and toasts[#toasts].message == "why:NoGate",
            "E12 queueUninstall 門已移出格子（getSquare 有效但 getObjectIndex=-1）：新增 1 筆 NoGate")
        tn = #toasts
        C.queueDismantle(p, removedDoor, 2)
        check(#queued == q0 and #toasts == tn + 1 and toasts[#toasts].message == "why:NoGate",
            "E12 queueDismantle 門已移出格子（getSquare 有效但 getObjectIndex=-1）：新增 1 筆 NoGate")
        -- 缺螺絲起子
        local sdItem = p._inv:getFirstTypeRecurse("Base.Screwdriver")
        if sdItem then p._inv:DoRemoveItem(sdItem) end
        tn = #toasts
        C.queueUninstall(p, qDoor, "105,100,0N", 2)
        check(#queued == q0 and #toasts == tn + 1 and toasts[#toasts].message == "why:NeedScrewdriver",
            "A5／E12 queueUninstall 沒螺絲起子：新增 1 筆 NeedScrewdriver")
        -- 缺拆除工具（非木門、非閘門 → NeedTorch）
        tn = #toasts
        C.queueDismantle(p, qDoor, 2)
        check(#queued == q0 and #toasts == tn + 1 and toasts[#toasts].message == "why:NeedTorch",
            "A5／E12 queueDismantle 沒焊槍／面罩：新增 1 筆 NeedTorch")
        -- 走不到（E2：改用 NoPath，不用 Blocked）
        p._inv:AddItem("Base.Screwdriver")
        walkDoorOk = false
        tn = #toasts
        C.queueUninstall(p, qDoor, "105,100,0N", 2)
        check(#queued == q0 and #toasts == tn + 1 and toasts[#toasts].message == "why:NoPath"
            and toasts[#toasts].title == "NoPathTitle",
            "E2／E12 queueUninstall 走不到：新增 1 筆 NoPath（標題 NoPathTitle）")
        p._inv:AddItem("Base.BlowTorch")
        p._inv:AddItem("Base.WeldingMask")
        tn = #toasts
        C.queueDismantle(p, qDoor, 2)
        check(#queued == q0 and #toasts == tn + 1 and toasts[#toasts].message == "why:NoPath"
            and toasts[#toasts].title == "NoPathTitle",
            "E2／E12 queueDismantle（IsoDoor）走不到：新增 1 筆 NoPath")
        walkDoorOk = true
        walkAdjOk = false
        tn = #toasts
        C.queueDismantle(p, qEnd, 2)
        check(#queued == q0 and #toasts == tn + 1 and toasts[#toasts].message == "why:NoPath"
            and toasts[#toasts].title == "NoPathTitle",
            "E2／E12 queueDismantle（IsoThumpable walkAdj）走不到：新增 1 筆 NoPath")
        walkAdjOk = true
        -- 正常排隊並 perform：確認 expect 與 bare 送到指令參數
        C.queueUninstall(p, qDoor, "105,100,0N", 7)
        check(#queued == q0 + 1 and queued[#queued].expect == 7, "A4 queueUninstall 帶 expect=7 排隊")
        queued[#queued]:perform()
        check(clientSent[#clientSent].cmd == "uninstall" and clientSent[#clientSent].args.expect == 7,
            "A4 Action:perform uninstall 送出 expect=7")
        C.queueDismantle(p, qDoor, 5)
        check(#queued == q0 + 2 and queued[#queued].expect == 5 and queued[#queued].bare == nil,
            "A4 queueDismantle 帶 expect=5 排隊且 bare=nil")
        queued[#queued]:perform()
        check(clientSent[#clientSent].cmd == "dismantle" and clientSent[#clientSent].args.expect == 5
            and clientSent[#clientSent].args.bare == nil,
            "A4 Action:perform dismantle 送出 expect=5、bare=nil")
        C.queueDismantle(p, qDoor, nil, true)
        check(#queued == q0 + 3 and queued[#queued].expect == nil and queued[#queued].bare == true,
            "E3 queueDismantle bare 排隊帶 bare=true")
        queued[#queued]:perform()
        check(clientSent[#clientSent].cmd == "dismantle" and clientSent[#clientSent].args.expect == nil
            and clientSent[#clientSent].args.bare == true,
            "E3 Action:perform dismantle（bare）送出 bare=true、expect=nil")
        C.queueDismantle(p, qDoor)
        queued[#queued]:perform()
        check(clientSent[#clientSent].cmd == "dismantle" and clientSent[#clientSent].args.expect == nil
            and clientSent[#clientSent].args.bare == nil,
            "A4／E3 queueDismantle 舊 2 參數呼叫：指令不含 expect 也不含 bare")

        -- D2：C.registerArgs 純函式（等長平行 tagIds、缺 tag 則整個不送 tagIds、手錶模組）
        local raFull = C.registerArgs({
            { vid = 10, tag = 1001 },
            { kind = "nearMod", id = 555 },
            { vid = 20, tag = 2002 },
        })
        check(raFull.vehicleIds and #raFull.vehicleIds == 2 and raFull.tagIds and #raFull.tagIds == 2
            and raFull.vehicleIds[1] == 10 and raFull.tagIds[1] == 1001
            and raFull.vehicleIds[2] == 20 and raFull.tagIds[2] == 2002
            and raFull.modIds and #raFull.modIds == 1 and raFull.modIds[1] == 555,
            "D2 C.registerArgs：tagIds 與 vehicleIds 等長且逐筆對應，modIds 分離")
        local raMissing = C.registerArgs({
            { vid = 10, tag = 1001 },
            { vid = 20 },
        })
        check(raMissing.vehicleIds and #raMissing.vehicleIds == 2 and raMissing.tagIds == nil and raMissing.modIds == nil,
            "D2 C.registerArgs：任一車列缺 tag 時整個不送 tagIds")
        local raModOnly = C.registerArgs({ { kind = "nearMod", id = 777 } })
        check(raModOnly.vehicleIds == nil and raModOnly.tagIds == nil
            and raModOnly.modIds and #raModOnly.modIds == 1 and raModOnly.modIds[1] == 777,
            "D2 C.registerArgs：只有手錶模組時 vehicleIds／tagIds 為 nil")

        -- 5. onFillMenu 順序、門鎖字樣與拆除確認回呼
        local door = makeDoor("IsoDoor", 100, 100)
        door._modData[KP.MARKER_OWNER] = "owner"
        door._modData[KP.MARKER_LOCK] = false
        door._modData[KP.MARKER_BATTERY] = true
        local origDismantle = KP.Barrier.dismantle
        KP.Barrier.dismantle = function(o) if o == door then return { door }, "100,100,0N", {} end end
        KP.Barrier.parts = function() return {} end
        local ctx = newMenu()
        fire("OnFillWorldObjectContextMenu", 0, ctx, { door }, false)
        local sub = ctx.subs["ContextMenu_KnoxPass"]
        local names = {}
        for i, o in ipairs(sub and sub.options or {}) do names[i] = o.name end
        check(table.concat(names, ",") == table.concat({
            "ContextMenu_KnoxPass_Open", "ContextMenu_KnoxPass_Manage", "ContextMenu_KnoxPass_LockOn",
            "ContextMenu_KnoxPass_BatteryOut", "ContextMenu_KnoxPass_Recolor", "ContextMenu_KnoxPass_Remove",
            "ContextMenu_KnoxPass_DismantleGate",
        }, ",") and checkedCalls == 0,
            "管理者右鍵選單順序正確且門鎖為 LockOn、不呼叫 setOptionChecked：" .. table.concat(names, ","))
        door._modData[KP.MARKER_LOCK] = true
        local ctx2 = newMenu()
        fire("OnFillWorldObjectContextMenu", 0, ctx2, { door }, false)
        local sub2 = ctx2.subs["ContextMenu_KnoxPass"]
        check(sub2.options[3].name == "ContextMenu_KnoxPass_LockOff" and checkedCalls == 0,
            "已上鎖時右鍵門鎖顯示 LockOff、不呼叫 setOptionChecked")
        -- 點「拆下讀頭」走 confirmRemove → summary
        local rmOpt = sub2.options[6]
        local sentN = #clientSent
        rmOpt.onSelect(rmOpt.target, rmOpt.param1, rmOpt.param2)
        check(#clientSent == sentN + 1 and clientSent[#clientSent].cmd == "summary"
            and C.pendingRemove and C.pendingRemove.kind == "reader",
            "右鍵點「拆下讀頭」經 confirmRemove 送 summary")
        C.pendingRemove = nil
        -- 非管理者順序：開門／關門 → OtherOwner → 拆除整座
        local stranger = newPlayer("stranger", 100, 102)
        W.locals = { stranger }
        local ctx3 = newMenu()
        fire("OnFillWorldObjectContextMenu", 0, ctx3, { door }, false)
        local sub3 = ctx3.subs["ContextMenu_KnoxPass"]
        local sNames = {}
        for i, o in ipairs(sub3 and sub3.options or {}) do sNames[i] = o.name end
        check(table.concat(sNames, ",") == table.concat({
            "ContextMenu_KnoxPass_Open", "ContextMenu_KnoxPass_OtherOwner", "ContextMenu_KnoxPass_DismantleGate",
        }, ","), "非管理者右鍵選單順序：開門 → OtherOwner → 拆除整座")
        do
            door._modData[KP.MARKER_OWNER] = ""
            door._modData[KP.MARKER_CO] = { stranger = true }
            local visitor, administrator = newMenu(), newMenu()
            fire("OnFillWorldObjectContextMenu", 0, visitor, { door }, false)
            W.locals = { newPlayer("mod", 100, 102, { caps = { CanSetupSafehouses = true } }) }
            fire("OnFillWorldObjectContextMenu", 0, administrator, { door }, false)
            check(visitor.subs.ContextMenu_KnoxPass.options[2].name == "ContextMenu_KnoxPass_OtherOwner"
                and administrator.subs.ContextMenu_KnoxPass.options[2].name == "ContextMenu_KnoxPass_Manage",
                "無主門選單即使留著共管標記，仍只有管理員看得到管理")
            door._modData[KP.MARKER_CO] = nil
        end
        -- 沒讀頭的門點拆除整座走 bare（不送 summary 直接開框）
        door._modData[KP.MARKER_OWNER] = nil
        W.locals = { p }
        local ctx4 = newMenu()
        fire("OnFillWorldObjectContextMenu", 0, ctx4, { door }, false)
        local sub4 = ctx4.subs["ContextMenu_KnoxPass"]
        local dmOpt = sub4 and sub4.options[#sub4.options]
        local sentN2, dlgN2 = #clientSent, #dialogs
        dmOpt.onSelect(dmOpt.target, dmOpt.param1, dmOpt.param2)
        check(#clientSent == sentN2 and #dialogs == dlgN2 + 1
            and dialogs[#dialogs].text == "IGUI_KnoxPass_ConfirmDismantleBare",
            "無讀頭門點「拆除整座」直接開 bare 確認框、不送 summary")

        do
            local secondary = newPlayer("second", 100, 102, { num = 1 })
            W.locals[2] = secondary
            local world, inv, main = newMenu(), newMenu(), newMenu()
            local savedPane = ISInventoryPane
            ISInventoryPane = { getActualItems = function(items) return items end }
            local item = secondary._inv:AddItem(READER)
            item.isInPlayerInventory = function() return true end
            fire("OnFillWorldObjectContextMenu", 1, world, { door }, false)
            fire("OnFillInventoryObjectContextMenu", 1, inv, { item })
            fire("OnFillInventoryObjectContextMenu", 0, main, { item })
            check(#world.options == 0 and #inv.options == 0 and #main.options == 1,
                "多人副玩家沒有門禁或重新上色選單，主玩家仍可上色")
            ISInventoryPane, W.locals[2] = savedPane, nil
        end
        local savedWindow, reset, closed = KP.Window, false, false
        KP.Window = { instance = { reset = function() reset = true end, win = { close = function() closed = true end } } }
        KP.passes, C.pendingRemove = { keys = { gate = true } }, { seq = 1 }
        KP.clientReceive("result", { cmd = "query", why = "Unverified" })
        check(toasts[#toasts].message == "why:Unverified" and not KP.passes and not C.pendingRemove,
            "登入身分無效：清通行快取及未結拆除，顯示原因")
        check(reset and closed, "登入身分無效：清空並關閉已開啟的管理視窗")
        KP.Window = savedWindow
        KP.Barrier.dismantle = origDismantle
        getText, getTextOrNull, sendClientCommand, ISBaseTimedAction = savedGetText, savedGetTextOrNull, savedSendCmd, savedTimed
        ISTimedActionQueue, luautils = savedTimedQ, savedLuautils
        MinidoracatUI, ISContextMenu, ISWorldObjectContextMenu = savedUI, savedCtx, savedWorldMenu
        ISInventoryPaneContextMenu, JoypadState = savedInvMenu, savedJoy
        getCore, Keyboard, KeybindId = savedCore, savedKb, savedKeybind
        clean(cFrom, "Client.lua")
    end,
}) do t() end

out("")
if failures > 0 then
    out(failures .. " 項失敗")
    os.exit(1)
end
out("全部通過")
