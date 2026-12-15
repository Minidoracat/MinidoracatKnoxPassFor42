-- 讀頭帳本：伺服器私有、隨世界存檔。用沒有任何物件的 GOS 系統存（家族 VehicleManager 帳本同做法）。
-- 不用 GlobalModData：任何已登入的 client 都能整表索取（GlobalModDataRequestPacket.java:15,32）；
-- 不用一般 GOS 物件：座標會在連線時送給所有 client（SGlobalObjects.java:103-130），等於公開所有基地位置。
-- media/lua/server 的檔 MP client 也會載入，這裡只在 server／SP 執行。
if isClient() then return end
require "Map/SGlobalObjectSystem"
require "MinidoracatKnoxPass/Core"
local KP = MinidoracatKnoxPass
local ledger

local L = {}
KP.Ledger = L

local byTag = {}     -- 感應盒物品 ID → { [gateKey] = true }
local byMod = {}     -- 地圖手錶模組序號（Watch.lua KP.SERIAL_KEY）→ { [gateKey] = true }
local openKeys = {}  -- Knox Pass 開著、等著關的門
local version = 0    -- 哪顆感應盒或模組能開哪些門有變動就加一（Sensor.lua 據此重推已授權大門給本人）

-- 舊名冊與個別共管記的是 true 或 17 位數值；只辨識記錄格式，不拿數值認人。
function L.validEntry(value)
    return value == true or (type(value) == "number" and value >= 1e16 and value < 1e17)
end

local function validName(name)
    return type(name) == "string" and name:find("%S") ~= nil
end

-- 不明格式原樣留在 GOS，不能當作沒有裝讀頭的空世界。舊版附帶的綁定與收據不參與判定。
local function validLedger(s)
    if type(s) ~= "table" or type(s.gates) ~= "table" or (s.users ~= nil and type(s.users) ~= "table")
        or (s.version ~= nil and s.version ~= 1 and s.version ~= 2 and s.version ~= 3) then return false end
    for key, rec in pairs(s.gates) do
        if type(key) ~= "string" or type(rec) ~= "table" or type(rec.tags) ~= "table"
            or (rec.mods ~= nil and type(rec.mods) ~= "table") or (rec.co ~= nil and type(rec.co) ~= "table")
            or (rec.coHouses ~= nil and type(rec.coHouses) ~= "table")
            or (rec.owner ~= nil and type(rec.owner) ~= "string") then return false end
    end
    return true
end

local System = SGlobalObjectSystem:derive("MinidoracatKnoxPassLedger")

function System:new()
    return SGlobalObjectSystem.new(self, "MinidoracatKnoxPass")
end

function System:initSystem()
    SGlobalObjectSystem.initSystem(self)
    -- 只存白名單鍵：漏掉就是本場正常、重啟後整本消失（SGlobalObjectSystem.java:220）
    self.system:setModDataKeys({ "state" })
    self.system:setObjectModDataKeys({})
    self.system:setObjectSyncKeys({})
    ledger = nil
    if self.state == nil then self.state = { version = 1, gates = {} } end
    if not validLedger(self.state) then
        L.rebuild()
        KP.log("ledger unavailable: BAD_LEDGER")
        return
    end
    ledger = self.state
    ledger.users = ledger.users or {}
    -- 早期沒有名冊，只補已記載的擁有者；不從共管名單推回持有權。
    for _, rec in pairs(ledger.gates) do L.seen(rec.owner) end
    -- version 2：上 Knox 門鎖前原本的鎖別改記帳本（rec.was）。舊記錄的還在門片 modData，標起來等門載入時搬（Sensor.lua wasOf）
    if (tonumber(self.state.version) or 1) < 2 then
        for _, rec in pairs(self.state.gates) do
            if rec.lock or rec.unlockOnClose then
                rec.oldLock = true
                -- 玩家建造的門：舊版開門時把 Knox 門鎖當成原本的鑰匙鎖記成 keyed=2，關好後別照它鎖回（Gates.lua thumpAdapter.unlock）
                if rec.adapter == "vanilla.IsoThumpable" and rec.keyed == 2 then rec.keyed = nil end
            end
        end
        self.state.version = 2
    end
    L.rebuild()
    KP.log("ledger loaded gates=" .. L.count())
end

function System:getInitialStateForClient() return nil end
function System:isValidIsoObject() return false end
function System:newLuaObject() error("Knox Pass ledger owns no global objects") end
function System:OnChunkLoaded() end
function System:OnClientCommand() end

SGlobalObjectSystem.RegisterSystemClass(System)

function L.gates()
    return ledger and ledger.gates
end

function L.get(key)
    local gates = L.gates()
    return gates and gates[key] or nil
end

-- 舊記錄沒有 rec.mods（模組 2026-10-12 起），沒有就是沒登記模組
local function index(key, rec)
    for id in pairs(rec.tags) do
        byTag[id] = byTag[id] or {}
        byTag[id][key] = true
    end
    for serial in pairs(rec.mods or {}) do
        byMod[serial] = byMod[serial] or {}
        byMod[serial][key] = true
    end
    if rec.open then openKeys[key] = true end
end

function L.rebuild()
    byTag, byMod, openKeys = {}, {}, {}
    version = version + 1
    local gates = L.gates()
    if not gates then return end
    for key, rec in pairs(gates) do index(key, rec) end
end

function L.version()
    return version
end

function L.put(key, rec)
    if not ledger or (isServer() and not L.seen(rec.owner)) then return false end
    ledger.gates[key] = rec
    index(key, rec)
    version = version + 1
    return true
end

-- 讀頭上的汽車電瓶不跟著記錄消失：丟在錨點那格的地上（拆讀頭時 H.uninstall 已先退給拆的人，走不到這裡）。
-- 四條刪除路徑呼叫時那格都載入著（門剛被移走或正要移走）；真的沒有格子就只能記一行
local function spillBattery(key, rec)
    local sq = getCell():getGridSquare(rec.x, rec.y, rec.z)
    local item = sq and KP.makeBattery(rec.battery)
    if item then sq:AddWorldInventoryItem(item, 0.5, 0.5, 0) end   -- 伺服器上自己送給客戶端（IsoGridSquare.java:6062-6140）
    KP.log("battery " .. (item and "dropped" or "lost") .. " key=" .. key .. " type=" .. tostring(rec.battery.type)
        .. " uses=" .. tostring(rec.battery.uses))
    rec.battery = nil
end

-- 所有刪除路徑（拆讀頭、門不見了、閘門移除）都經過這裡：門柱上的讀頭模型一起拿掉（ReaderPost.lua）、讀頭上的汽車電瓶丟在地上
function L.remove(key)
    local rec = L.get(key)
    if not rec then return end
    if rec.battery then spillBattery(key, rec) end
    if KP.ReaderPost then KP.ReaderPost.detach(key, rec) end
    for id in pairs(rec.tags) do
        if byTag[id] then byTag[id][key] = nil end
    end
    for serial in pairs(rec.mods or {}) do
        if byMod[serial] then byMod[serial][key] = nil end
    end
    openKeys[key] = nil
    L.gates()[key] = nil
    version = version + 1
end

function L.addTag(key, rec, id, info)
    rec.tags[id] = info
    byTag[id] = byTag[id] or {}
    byTag[id][key] = true
    version = version + 1
end

function L.removeTag(key, rec, id)
    rec.tags[id] = nil
    if byTag[id] then byTag[id][key] = nil end
    version = version + 1
end

-- 感應盒重新上色＝換成另一個物品（新 ID）：它登記的每一扇門改記新 ID（序號跟著 ID 換），重建索引。
-- version 加一，Sensor.lua 下一輪掃描就重推已授權大門。回傳改了幾扇門
function L.renameTag(oldId, newId)
    local n = 0
    for key in pairs(byTag[oldId] or {}) do
        local rec = L.get(key)
        local info = rec and rec.tags[oldId]
        if info then
            info.serial = KP.serial(newId)
            rec.tags[newId], rec.tags[oldId] = info, nil
            n = n + 1
        end
    end
    L.rebuild()
    return n
end

function L.gatesForTag(id)
    return byTag[id]
end

-- 模組（info＝{ by, last, at }：上次通過的人、時間，登記時間）
function L.addModule(key, rec, serial, info)
    rec.mods = rec.mods or {}
    rec.mods[serial] = info
    byMod[serial] = byMod[serial] or {}
    byMod[serial][key] = true
    version = version + 1
end

function L.removeModule(key, rec, serial)
    if rec.mods then rec.mods[serial] = nil end
    if byMod[serial] then byMod[serial][key] = nil end
    version = version + 1
end

function L.gatesForModule(serial)
    return byMod[serial]
end

-- 這顆模組剛從這扇門通過：記下是誰、何時（管理視窗的「上次通過」）
function L.touchModule(rec, serial, player)
    local m = rec.mods and rec.mods[serial]
    if m then m.by, m.last = KP.principal(player), getGameTime():getWorldAgeHours() end
end

-- 這扇門登記了幾項（車與模組合計，上限 Server.lua MAX_TAGS）
function L.passCount(rec)
    local n = 0
    for _ in pairs(rec.tags) do n = n + 1 end
    for _ in pairs(rec.mods or {}) do n = n + 1 end
    return n
end

function L.setOpen(key, rec, open)
    rec.open = open or nil
    openKeys[key] = open or nil
end

function L.openKeys()
    return openKeys
end

function L.count()
    local n = 0
    for _ in pairs(L.gates() or {}) do n = n + 1 end
    return n
end

-- ── 伺服器認得的玩家 ─────────────────────────────────────────────────────

function L.known(name)
    return ledger ~= nil and validName(name) and L.validEntry(ledger.users[name])
end

function L.seen(name)
    if not ledger or not validName(name) then return false end
    if ledger.users[name] == nil then ledger.users[name] = true end
    return L.validEntry(ledger.users[name])
end

-- 只記這次連線的玩家物件，不能用座位或 onlineID 讓重生、重連者繼承身分。false 表示此物件曾改名。
local logins = {}
function KP.principal(player)
    if not player then return nil end
    if not isServer() then
        local name = player:getUsername()
        if type(name) == "string" and name ~= "" then return name end
        return nil
    end
    if not ledger or not instanceof(player, "IsoPlayer") or instanceof(player, "IsoAnimal") or player:getPlayerNum() ~= 0 then return nil end
    local name = player:getUsername()
    local first = logins[player]
    if first ~= nil and first ~= name then
        logins[player] = false
        return nil
    end
    if not validName(name) then return nil end
    if first == nil then logins[player] = name end
    if ledger.users[name] ~= nil and not L.validEntry(ledger.users[name]) then return nil end
    return name
end

-- 每五秒只保留在線物件，連同已停用的物件一起保留到離線。
function L.refreshPlayers()
    local online = {}
    KP.eachPlayer(function(p)
        local name = KP.principal(p)
        online[p] = logins[p]
        if name then L.seen(name) end
    end)
    logins = online
end

-- owner 在自己每扇門加過的共同管理者（名單視窗的候選）：{ [帳號] = true }
function L.managersOf(owner)
    local out = {}
    if not validName(owner) then return out end
    for _, rec in pairs(L.gates() or {}) do
        if rec.owner == owner and type(rec.co) == "table" then
            for name, value in pairs(rec.co) do
                if validName(name) and L.validEntry(value) then out[name] = true end
            end
        end
    end
    return out
end
