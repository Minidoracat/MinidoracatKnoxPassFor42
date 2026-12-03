-- 讀頭帳本：伺服器私有、隨世界存檔。用沒有任何物件的 GOS 系統存（家族 VehicleManager 帳本同做法）。
-- 不用 GlobalModData：任何已登入的 client 都能整表索取（GlobalModDataRequestPacket.java:15,32）；
-- 不用一般 GOS 物件：座標會在連線時送給所有 client（SGlobalObjects.java:103-130），等於公開所有基地位置。
-- media/lua/server 的檔 MP client 也會載入，這裡只在 server／SP 執行。
if isClient() then return end
require "Map/SGlobalObjectSystem"
require "MinidoracatKnoxPass/Core"
local KP = MinidoracatKnoxPass

local L = {}
KP.Ledger = L

local byTag = {}     -- 感應盒物品 ID → { [gateKey] = true }
local byMod = {}     -- 地圖手錶模組序號（Watch.lua KP.SERIAL_KEY）→ { [gateKey] = true }
local openKeys = {}  -- Knox Pass 開著、等著關的門
local version = 0    -- 哪顆感應盒或模組能開哪些門有變動就加一（Sensor.lua 據此重推已授權大門給本人）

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
    if type(self.state) ~= "table" then self.state = { version = 1, gates = {} } end
    if type(self.state.gates) ~= "table" then self.state.gates = {} end
    if type(self.state.users) ~= "table" then self.state.users = {} end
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
    -- 原版在 new() 回傳後才設 instance（SGlobalObjectSystem.lua:246），先設免得 rebuild 讀不到
    System.instance = self
    L.rebuild()
    -- 更新前就裝了讀頭的人還沒被記過：擁有者先放進認得的玩家（共同管理者搜得到、加得進來）
    for _, rec in pairs(self.state.gates) do
        if type(rec.owner) == "string" and rec.owner ~= "" then L.seen(rec.owner, rec.sid) end
    end
    KP.log("ledger loaded gates=" .. L.count())
end

function System:getInitialStateForClient() return nil end
function System:isValidIsoObject() return false end
function System:newLuaObject() error("Knox Pass ledger owns no global objects") end
function System:OnChunkLoaded() end
function System:OnClientCommand() end

SGlobalObjectSystem.RegisterSystemClass(System)

function L.gates()
    local inst = System.instance
    return inst and inst.state and inst.state.gates or nil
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
    L.gates()[key] = rec
    index(key, rec)
    version = version + 1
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
    if m then m.by, m.last = player:getUsername(), getGameTime():getWorldAgeHours() end
end

-- 這扇門登記了幾項（車與模組合計，上限 Server.lua MAX_PASSES）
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
-- 共同管理者只能從這裡選（原版帳號資料庫 Lua 讀不到；家族 Safehouse 同樣自己記）：帳號 → SteamID 數值
-- （非 Steam 伺服器是 true）。上線就記（Sensor.lua 每 5 秒），名字記過就不改 SteamID：冒名者蓋不掉
-- （家族 conventions「玩家身分」）。只增不減，一個帳號約 40 bytes
local function users()
    local inst = System.instance
    return inst and inst.state and inst.state.users or nil
end

function L.seen(name, sid)
    local u = users()
    if u and (u[name] == nil or (u[name] == true and sid ~= nil)) then u[name] = sid or true end
end

-- 線上玩家記進來（KP.principal：分割畫面第 2-4 位回 nil、不記）
function L.seenPlayer(player)
    local name, sid = KP.principal(player)
    if name then L.seen(name, sid) end
end

function L.known(name)
    local u = users()
    return u ~= nil and u[name] ~= nil
end

-- 記下的 SteamID（數值）或 true；不認得回 nil
function L.userSid(name)
    local u = users()
    return u and u[name]
end

-- owner 在自己每扇門加過的共同管理者（名單視窗的候選）：{ [帳號] = true }
function L.managersOf(owner)
    local out = {}
    for _, rec in pairs(L.gates() or {}) do
        if rec.owner == owner and type(rec.co) == "table" then
            for name in pairs(rec.co) do out[name] = true end
        end
    end
    return out
end
