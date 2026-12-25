-- 抬升閘門：entity 建造（scripts/entities/entity_knoxpass_barrier.txt）的 OnCreate 把三格車道換成 IsoDoor 車庫門鏈，
-- 建好後自動登記內建讀頭（建造者是擁有者）；右鍵 Knox Pass 拆除（Server.lua H.dismantle）、機箱被打壞、大錘敲任一格、車道被打壞時整座移除。
-- 形態：機箱格是 entity 建出的 IsoThumpable（sprite 帶 solid，永遠擋車）；車道 1-3 是 GarageDoor 1-3 的 IsoDoor，
-- 第 1 片是錨點，只綁帳本與標記；臂的 3D 模型掛在中間那片（車道 2，KP.hostLane；common/media/spriteModels.txt，原點平移到機箱格），
-- 車道 1 掛路面停止線與字。
-- 四個方向：N／W 向機箱緊鄰第 1 片；S／E 向是 N／W 轉 180°（編號＋80），機箱在第 3 片那端，車道門片建在下一列／下一行。
-- 車庫捲門（KP.RollDoor）走同一段換門程式：原版捲門 sprite 換成 IsoDoor，不內建讀頭。
-- 建造放的是沒有 GarageDoor 屬性的替代 tile（Core.lua）：改寫 ISBuildIsoEntity:setInfo、看到這個屬性就自己建門的
-- 其他 MOD 攔不到，OnCreate 才換成真的門片。
-- media/lua/server 的檔 MP client 也會載入：函式照常定義（entity 腳本以名稱找 OnCreate），事件只在 server／SP 掛。
require "MinidoracatKnoxPass/Core"
require "MinidoracatKnoxPass/Gates"
require "MinidoracatKnoxPass/SaveAs"
require "BuildingObjects/ISBuildIsoEntity"   -- 下面包裝它的 isValidPerSquare；client 檔先 require 本檔時原版那個還沒載入
local KP = MinidoracatKnoxPass
local G = KP.Gates

local B = {}
KP.Barrier = B

-- 建好的車道 1（錨點）等下一個 tick 再登記讀頭：OnCreate 逐格呼叫（ISBuildIsoEntity.lua:749-757），
-- 同一次 create 會把四格放完（:510-602），下一個 tick 整條鏈才齊
local pending = {}

-- 車道 1（含開啟 sprite）→ 機箱的相對位置與機箱編號：鏈的第 1 片在 N 向最小 x、W 向最大 y（IsoDoor.java:3064-3165）。
-- N／W 向機箱再往外一格；S 向機箱在第 3 片東邊、上一列（門片在下一列），E 向在第 3 片北邊、左一行
local M = KP.BARRIER_MIRROR
local CABINET_OF = {
    [0] = { -1, 0, 6 }, [8] = { -1, 0, 6 }, [3] = { 0, 1, 7 }, [11] = { 0, 1, 7 },
    [M] = { 3, -1, M + 6 }, [M + 8] = { 3, -1, M + 6 }, [M + 3] = { -1, -3, M + 7 }, [M + 11] = { -1, -3, M + 7 },
}
local LANE1_OF = {
    [6] = { 1, 0, { [0] = true, [8] = true } }, [7] = { 0, -1, { [3] = true, [11] = true } },
    [M + 6] = { -3, 1, { [M] = true, [M + 8] = true } }, [M + 7] = { 1, 3, { [M + 3] = true, [M + 11] = true } },
}

local function barrierAt(x, y, z, want)
    local sq = getCell():getGridSquare(x, y, z)
    if not sq then return nil end
    local objects = sq:getObjects()
    for i = 0, objects:size() - 1 do
        local o = objects:get(i)
        local idx = KP.barrierIndex(o)
        if idx and want[idx] then return o end
    end
    return nil
end

-- 單臂閘門整座的物件（機箱＋車道各片）與錨點的帳本 key；obj 不是單臂閘門回 nil。殘缺的閘門（少了機箱或車道）回剩下的部分
local function barrierParts(obj)
    local idx = KP.barrierIndex(obj)
    if not idx then return nil end
    local sq = obj:getSquare()
    if not sq then return nil end
    local cabinet, lane
    if LANE1_OF[idx] then   -- 機箱（6、7、86、87）
        cabinet = obj
        local o = LANE1_OF[idx]
        lane = barrierAt(sq:getX() + o[1], sq:getY() + o[2], sq:getZ(), o[3])
    else
        lane = obj
    end
    local out, key = {}, nil
    local adapter, anchor = nil, nil
    if lane then adapter, anchor = G.resolve(lane) end
    if anchor then
        if not cabinet then
            local asq, o = anchor:getSquare(), CABINET_OF[KP.barrierIndex(anchor)]
            if o then cabinet = barrierAt(asq:getX() + o[1], asq:getY() + o[2], asq:getZ(), { [o[3]] = true }) end
        end
        for _, p in ipairs(G.pieces(adapter, anchor)) do out[#out + 1] = p end
        key = G.key(anchor)
    end
    if cabinet then out[#out + 1] = cabinet end
    return out, key
end

-- ── 模型門（Core.lua KP.MODEL_GATES：雙桿閘門、兩層樓捲門、兩層樓大門、滑動大門）────────────────
local SLOT = KP.GATE_SLOT

local function spriteAt(x, y, z, want)
    local sq = getCell():getGridSquare(x, y, z)
    if not sq then return nil end
    local objects = sq:getObjects()
    for i = 0, objects:size() - 1 do
        local o = objects:get(i)
        local spr = o:getSprite()
        if spr and want[spr:getName()] then return o end
    end
    return nil
end

-- 有兩端的模型門整座的物件與錨點的帳本 key；沒有兩端的（兩層樓捲門）回 nil，照一般車庫門由 ReaderPost 收帳本。
-- 滑動門連收納段的標記物件（MG.onCreate）一起算：拆除時跟著收；它不是 IsoThumpable，耐久與打不壞都略過它（Sensor.lua hasHealth）
local function modelParts(obj)
    local mg = KP.modelGate(obj)
    if not (mg and mg.def.ends) then return nil end
    local sq = obj:getSquare()
    if not sq then return nil end
    local z = sq:getZ()
    local function name(slot) return mg.tileset .. "_" .. (mg.index0 + slot) end
    local lane, ax, ay = obj, nil, nil
    if mg.slot == SLOT.END_A or mg.slot == SLOT.END_B then
        ax, ay = KP.gateAnchor(mg, sq:getX(), sq:getY())
        lane = spriteAt(ax, ay, z, { [name(0)] = true, [name(SLOT.OPEN)] = true })
    end
    local out, key = {}, nil
    local adapter, anchor = nil, nil
    if lane then adapter, anchor = G.resolve(lane) end
    if anchor then
        local asq = anchor:getSquare()
        ax, ay = asq:getX(), asq:getY()
        for _, p in ipairs(G.pieces(adapter, anchor)) do out[#out + 1] = p end
        key = G.key(anchor)
    end
    if ax then
        local x1, y1, x2, y2 = KP.gateEnds(mg, ax, ay)
        out[#out + 1] = spriteAt(x1, y1, z, { [name(SLOT.END_A)] = true })
        out[#out + 1] = spriteAt(x2, y2, z, { [name(SLOT.END_B)] = true })
        if mg.def.kind == "Slide" then
            local sx, sy = KP.stowSpot(mg, ax, ay, KP.stowHost(mg.width))
            out[#out + 1] = spriteAt(sx, sy, z, { [name(SLOT.STOW_HOST)] = true })
        end
    end
    return out, key
end

-- 整座閘門或有兩端的模型門的物件與帳本 key；都不是回 nil
function B.parts(obj)
    local list, key = barrierParts(obj)
    if list then return list, key end
    return modelParts(obj)
end

-- 右鍵 Knox Pass「拆除整座」（Server.lua H.dismantle）：整座的物件、帳本 key、退料表 { [物品] = 數量 }。
-- 有兩端的門 obj 是一端：退那一端的 buildMaterials（建造時每片都記著整座的材料，ISBuildingObject.lua:357-371，所以只退被拆的那一端）；
-- 兩層樓捲門沒有兩端，obj 是任一片門片，門片沒有 buildMaterials，照 KP.ROLL2F_REFUND（產生器照配方寫）。其他物件回 nil
function B.dismantle(obj)
    if KP.isGateEnd(obj) then
        local list, key = B.parts(obj)
        return list, key, obj:getBuildMaterials()
    end
    local mg = instanceof(obj, "IsoDoor") and KP.modelGate(obj)
    if not (mg and not mg.def.ends) then return nil end
    local adapter, anchor = G.resolve(obj)
    if not adapter then return nil end
    return G.pieces(adapter, anchor), G.key(anchor), KP.ROLL2F_REFUND[mg.width]
end

-- 移除整座閘門與帳本記錄。已經被移走的物件（getObjectIndex 為 -1）略過：
-- 大錘自己會移走被敲的那一格（ISDestroyStuffAction；IsoThumpable.java:1216-1218 也是先查 index）。
-- safelyRemove 要給 false：預設的 true 會把 entity 建的機箱當多格物件找齊整組，車道已換成 IsoDoor 找不齊，
-- 引擎回 -1、什麼都不移（IsoGridSquare.java:5933-5959、IsoObjectUtils.java:20-48；barrier-mp 1005f 實踩：原版拆除也因此留下機箱）
function B.remove(list, key)
    if not list then return end
    for _, o in ipairs(list) do
        local sq = o:getSquare()
        if sq and o:getObjectIndex() ~= -1 then sq:transmitRemoveItemFromSquare(o, false) end
    end
    local L = KP.Ledger
    if key and L and L.get(key) then
        L.remove(key)
        KP.Sensor.forget(key)
        KP.log("barrier removed key=" .. key)
    end
end

-- 建造放下的 IsoThumpable（替代 tile）換成 IsoDoor 車庫門片：sprite 是真的門片，dest 是門片的格子（S／E 向閘門在
-- 相鄰一列／一行）。照原版 windowGlass.OnCreate 換成 IsoWindow 的做法（buildRecipeCode.lua:542-552）。
-- 朝向由呼叫端從 tile 決定，不看 thump:getNorth()：entity 游標的 render 不呼叫 getSprite，self.north 停在建構時的
-- false（ISBuildingObject.lua:452、:486-514；ISBuildIsoEntity.lua:70-118），create 收到的 north 也就一律 false
-- （barrier-mp 2026-10-05 實踩：N 向閘門的門片變成 W 向）。
-- sprite 建構子會照沙盒 lockedHouses 隨機上鎖（IsoDoor.java:641-661）；車庫門的 locked 對玩家是看站位（:1382-1394），
-- 一律不鎖，門鎖只用 Knox Pass 的 CustomLock。耐久用 setHealth：maxHealth 留 500，getThumpCondition 夾在 1 以內
-- （IsoDoor.java:1057-1059），殭屍照 health 打（IsoDoor.java:99-106 預設 500）；滿格記在 modData（B.fullHealth，管理視窗的耐久）。
-- 移走替代 tile 一定要 RemoveTileObject(thump, false)：單參數版在 chunk 已載入時走 safelyRemove（IsoGridSquare.java:5700-5703），
-- entity 多格物件要整組找齊（IsoObjectUtils.java:32-41、83-113）——還沒放完時回 -1、什麼都不移（替代 tile 留在伺服器），
-- 放完最後一格時反而整組連機箱一起移掉（r3-mp 1007a 實踩：E 向閘門建好就被整座拆掉）。0.1.x 用真車道 sprite 當建造 tile，
-- 它有 GarageDoor，走車庫門那條只移自己，所以沒出事
local function toGarageDoor(thump, dest, sprite, north, health)
    local door = IsoDoor.new(getCell(), dest, sprite, north)
    door:setLocked(false)
    door:setLockedByKey(false)
    door:setHealth(health)
    door:getModData()[KP.FULL_HP_KEY] = health
    dest:AddSpecialObject(door)
    local sq = thump:getSquare()
    sq:RemoveTileObject(thump, false)
    if dest ~= sq then dest:RecalcAllWithNeighbours(true) end   -- 原格由 setInfo 重算（ISBuildIsoEntity.lua:755）
    KP.Fence.queueRefit(dest:getX(), dest:getY(), dest:getZ())   -- 鄰接的圍欄去掉門口端柱（Fence.lua）
    return door
end

-- 替代 tile 編號 → 真車道編號與它在 N／W 組裡的位置（0-2 N、3-5 W）；不是替代 tile 回 nil
local function laneOf(idx)
    local real = idx - KP.BARRIER_PLACEHOLDER
    if real < 0 or real % M > 5 then return nil end
    return real, real % M
end

-- SpriteConfig OnCreate（伺服器；SP 在本機）：params = { thumpable, craftRecipeData, character, facing }。
-- 車道格換成 IsoDoor；回傳 replaceObject 讓 setInfo 改送新物件（ISBuildIsoEntity.lua:761-769）。機箱格回 nil，照原版送 IsoThumpable
function B.onCreate(params)
    local thump = params and params.thumpable
    local idx = KP.barrierIndex(thump)
    local real, base = nil, nil
    if idx then real, base = laneOf(idx) end
    if not real then
        if idx then KP.SaveAs.keep(thump) end
        return nil
    end
    local north = base <= 2
    local sq = thump:getSquare()
    local x, y, z = sq:getX(), sq:getY(), sq:getZ()
    -- 轉 180° 的 S／E 向：門線在這一列的南邊／這一行的東邊，門只能在 N／W 邊，門片建在下一列／下一行
    if real >= M then
        if north then y = y + 1 else x = x + 1 end
    end
    local dest = getCell():getGridSquare(x, y, z) or getCell():createNewGridSquare(x, y, z, true)
    local door = toGarageDoor(thump, dest, getSprite(KP.BARRIER_TILESET .. "_" .. real), north, KP.BARRIER_HEALTH)
    KP.SaveAs.keep(door)
    if base == 0 or base == 3 then pending[#pending + 1] = { anchor = door, who = params.character } end
    -- SP 建造不觸發 OnObjectAdded（只有 MP client 收 AddItemToMapPacket 時，AddItemToMapPacket.java:94），
    -- 本機的模型掛載與動畫補播要直接收（每片都給：錨點與中間片哪片後放好都找得到）；專用伺服器沒有載 client 檔，KP.BarrierAnim 是 nil
    if KP.BarrierAnim then KP.BarrierAnim.track(door) end
    return { replaceObject = true, object = door }
end

-- ── 車庫捲門 ────────────────────────────────────────────────────────────
-- 替代 tile（KP.ROLLDOOR_TILESET）編號＝款式×64＋格位（build_barrier_tiles.py ROLLDOOR_SLOTS）：每種寬度一段格位，
-- 前半北向、後半西向，依門片順序（錨點第 1 片在前）。中間片重複：引擎沿鏈找門片號 ≥ 自己的下一片，鏈多長都行
-- （IsoDoor.java:3105-3144）。每個建造項目要自己的替代 tile：原版不允許同一張 sprite 出現在兩個 entity
-- （SpriteConfigManager）。原版門片 k 的 sprite＝第 1 片＋k−1
local R = {}
KP.RollDoor = R

local ROLL_STYLES = {
    { "industry_trucks_01", 35, 32 },   -- 工業白：北向第 1 片、西向第 1 片
    { "walls_garage_01", 19, 16 },      -- 綠色
    { "walls_garage_01", 51, 48 },      -- 白色
}
-- 寬度：第一個北向格位、各片的原版門片號、耐久（兩台車 1500、三台車 2000，2026-10-08 使用者決定照大小加）
local ROLL_WIDTHS = {
    { first = 0, pieces = { 1, 2, 3 }, health = 1000 },
    { first = 8, pieces = { 1, 2, 2, 3 }, health = 1000 },
    { first = 16, pieces = { 1, 2, 2, 2, 2, 3 }, health = 1500 },
    { first = 32, pieces = { 1, 2, 2, 2, 2, 2, 2, 2, 3 }, health = 2000 },
}

-- 替代 tile 編號 → 原版門片 sprite 名稱、是不是北向、耐久；不是捲門的替代 tile 回 nil
function R.sprite(idx)
    local st = ROLL_STYLES[math.floor(idx / 64) + 1]
    if not st then return nil end
    local slot = idx % 64
    for _, w in ipairs(ROLL_WIDTHS) do
        local n = #w.pieces
        local k = slot - w.first
        if k >= 0 and k < n * 2 then
            local north = k < n
            if not north then k = k - n end
            return st[1] .. "_" .. ((north and st[2] or st[3]) + w.pieces[k + 1] - 1), north, w.health
        end
    end
    return nil
end

function R.onCreate(params)
    local thump = params and params.thumpable
    local spr = thump and thump:getSprite()
    local name = spr and spr:getName()
    local idx = name and tonumber(string.match(name, "^" .. KP.ROLLDOOR_TILESET .. "_(%d+)$"))
    local real, north, health = nil, nil, nil
    if idx then real, north, health = R.sprite(idx) end
    if not real then return nil end
    local door = toGarageDoor(thump, thump:getSquare(), getSprite(real), north, health)
    return { replaceObject = true, object = door }
end

-- 一片的滿格耐久，只管 Knox Pass 蓋的車道（toGarageDoor 用 setHealth 設得比 maxHealth 高，IsoDoor 沒有 setMaxHealth）：
-- 這版起建造時記在 modData；之前蓋的照設計值找回來。捲門用原版車庫門的 sprite，3 格寬的跟地圖上的車庫門分不出來，
-- 耐久（hp，墊高的照墊之前的值）比 maxHealth 高才認得出是捲門。width＝整條鏈幾片。其他（機箱、門柱、原版門）回 nil
function B.fullHealth(o, width, hp)
    if not instanceof(o, "IsoDoor") then return nil end
    local full = o:hasModData() and tonumber(o:getModData()[KP.FULL_HP_KEY])
    if full then return full end
    local mg = KP.modelGate(o)
    if mg then return mg.def.health[mg.width] end
    if KP.barrierIndex(o) then return KP.BARRIER_HEALTH end
    if width < 4 and hp <= o:getMaxHealth() then return nil end
    local spr = o:getSprite()
    local name = spr and spr:getName() or ""
    for _, st in ipairs(ROLL_STYLES) do
        if string.sub(name, 1, #st[1] + 1) == st[1] .. "_" then
            for _, w in ipairs(ROLL_WIDTHS) do
                if #w.pieces == width then return w.health end
            end
        end
    end
    return nil
end

-- 二樓隱形牆：兩層樓的捲門、大門與滑動大門（KP.MODEL_GATES 的 upper）只有一樓有物件，上半截只是中間片（KP.hostLane）的 3D 模型，二樓不擋人、
-- 二樓的房間也圍不起來（2026-10-22 Workshop 玩家回報）。每片車道與每一端的門線格（擺放格＋KP.GATE_DOOR）上一層，
-- N／S 向放 N 邊、W／E 向放 W 邊一道看不見的牆（KP.UPPER_WALL_TILESET：擋人，IsoRegions 認它的 cut 旗標，二樓的房間
-- 才封閉；看得穿的外觀用視線穿過的那張；tile 帶 CarSlowFactor，物理不在那格放牆，比一層樓高的車照樣開得過開著的門，
-- 見 build_model_gates.py），門開著也留著。那條邊已經有牆、門框或窗框（cut 旗標）就不放，玩家自己蓋的照用。
-- 放：建造時（MG.onCreate）；更新前蓋的門在門片載入時補；門線二樓玩家自己的牆被拆時補。收：任何途徑移走一片或一端，
-- 下一個 tick 沒有別片還要它就移除；載入時沒有門的孤兒牆一樣移除（都在下方 server／SP 段）。
-- 回傳門片或一端 o 那道牆的 x, y, z、是不是北邊、視線穿不穿過；o 不是兩層樓的門片或一端回 nil
local function upperSpot(o)
    local f = KP.fence(o)
    if f then
        if f.story ~= 2 or f.placeholder then return nil end
        local sq = o:getSquare()
        if not sq then return nil end
        return sq:getX(), sq:getY(), sq:getZ() + 1, f.north, KP.FENCE_SEE_THROUGH[f.look] == true
    end
    local mg = KP.modelGate(o)
    local sq = mg and mg.def.upper and o:getSquare()
    if not sq then return nil end
    local s, dx, dy = mg.slot, 0, 0
    if mg.def.ends and (s == SLOT.END_A or s == SLOT.END_B) then
        local d = KP.GATE_DOOR[mg.face]   -- 一端在擺放格，S／E 向的門線在下一列／下一行
        dx, dy = d[1], d[2]
    elseif s >= SLOT.PLACEHOLDER or s % SLOT.OPEN > 2 then
        return nil
    end
    local see = KP.SEE_THROUGH[KP.GATE_SKIN[mg.tileset] or mg.tileset] == true
    return sq:getX() + dx, sq:getY() + dy, sq:getZ() + 1, mg.face == "N" or mg.face == "S", see
end

-- 拆除（Server.lua H.dismantle）前的安全屋預檢：整座每一片所在的格子，加上兩層樓的門下一個 tick 跟著收的二樓隱形牆
-- （S／E 向一端的牆在下一列／下一行，不在 list 的格子上）都要讓 player 互動才回 true。原版安全屋只看 x、y
-- （SafeHouse.java:144-155），傳 nil 格子一律放行（:245-247），所以牆那一格看它下面那層，沒載入當作不行
function B.allowDismantle(list, player)
    local cell = getCell()
    for _, o in ipairs(list) do
        local sq = o:getSquare()
        if not (sq and SafeHouse.isSafehouseAllowInteract(sq, player)) then return false end
        local x, y, z = upperSpot(o)
        local below = x and (cell:getGridSquare(x, y, z - 1) or cell:getGridSquare(x, y, 0))   -- 只看 x、y，下面那層沒建過就看地面
        if x and not (below and SafeHouse.isSafehouseAllowInteract(below, player)) then return false end
    end
    return true
end

-- 這一格建造驗證是哪個建造物件在問：ISBuildIsoEntity:isValidPerSquare 的包裝記下，下面的 OnIsValid 回呼（參數只有格子）
-- 從它讀施工者。包在逐格這一層：游標的地面格線（:62）不經過整座的 isValid，直接問這裡。這個包裝每一種 entity 建造
-- （原版與別的 MOD）每格每幀都經過，所以只記物件、參數原樣轉傳，別的都不做。
-- 建造物件的 player：客戶端是本機玩家序號（原版 :457 同用法）；伺服器是 BuildAction.parse 放進去的交易玩家（連線認證過
-- 的那位，BuildAction.java:161）。伺服器只有 create 扣料前那一次驗證（ISBuildIsoEntity.lua:543）會走到這裡，
-- BuildAction.isValid 在 42.22 沒有人呼叫，不要把 create 那一道當成多餘的
local building = nil
local vanillaPerSquare = ISBuildIsoEntity.isValidPerSquare
function ISBuildIsoEntity:isValidPerSquare(...)
    building = self
    local ok = vanillaPerSquare(self, ...)
    building = nil
    return ok
end
local warned = false

-- 這張替代 tile 建好後除了擺放格還佔哪一格：S／E 向的車道門片（B.onCreate、MG.onCreate）與兩層樓門兩端的二樓隱形牆
-- （upperSpot）在下一列／下一行，回 KP.GATE_DOOR 的 { dx, dy }。N／W 向、一層樓的兩端、機箱、收納段、車庫捲門只佔擺放格，回 nil
local function shifted(name, mg)
    local d = nil
    if mg then
        local s = mg.slot
        if s >= SLOT.PLACEHOLDER and s < SLOT.STOW or mg.def.upper and mg.def.ends and (s == SLOT.END_A or s == SLOT.END_B) then
            d = KP.GATE_DOOR[mg.face]
        end
    else
        local idx = name and tonumber(string.match(name, "^" .. KP.BARRIER_TILESET .. "_(%d+)$"))
        local real, base = nil, nil
        if idx then real, base = laneOf(idx) end
        if real and real >= M then d = base <= 2 and KP.GATE_DOOR.S or KP.GATE_DOOR.E end
    end
    return d and (d[1] ~= 0 or d[2] ~= 0) and d or nil
end

-- SpriteConfig OnIsValid（Knox Pass 每一種自建大門）：建造游標逐格問，伺服器 create 驗建造時也經過。補原版兩個缺口：
-- 一、安全屋只查游標原點那一格、而且只在客戶端查（:457）：一座門 3–19 格，其他格子與上面 shifted 的那一格都要查，
--     不然原點在外面就能把門蓋進別人的安全屋。客戶端與伺服器都查（改過的客戶端直接送建造也擋）；單人沒有安全屋。
--     不知道是誰在蓋（別的程式直接呼叫這個回呼）內建讀頭在伺服器上拒絕，其餘照原版放行
-- 二、有 sprite 的格子不查空不空（:215 的 not 先結合，整段 isFree 被跳過）：滑動門的收納段有實心物（家具、機箱）或樹
--     （樹不帶 solid，IsoGridSquare.java:3389 另外算）就不給蓋，不然門扇打開時穿過去。沿門線的牆與圍籬不是實心物，照樣能蓋
function B.onIsValid(params)
    local sq = params.square
    local name = params.tileInfo:getSpriteName()
    local mg = KP.modelGateOf(name)
    if mg and mg.slot >= SLOT.STOW and mg.slot < SLOT.POSE_OPEN
        and (sq:isSolid() or sq:isSolidTrans() or sq:has(IsoPropertyType.BLOCKS_PLACEMENT) or sq:has(IsoObjectType.tree)) then
        return false
    end
    local builtin = (mg and mg.def.builtin) or (name and name:find("^" .. KP.BARRIER_TILESET .. "_"))
    if builtin and not isClient() and not KP.Ledger.gates() then return false end
    if not (isClient() or isServer()) then return true end
    local who = building and (building.player or building.character)
    if type(who) == "number" then who = getSpecificPlayer(who) end
    if not who then
        -- 伺服器上不該發生：別的 MOD 整個換掉 isValidPerSquare 時才會，這道檢查就停了。只記一次
        if isServer() and not warned then
            warned = true
            KP.log("build check: no builder on the server, safehouse check skipped (is another mod replacing ISBuildIsoEntity.isValidPerSquare?)")
        end
        return not (builtin and isServer())
    end
    -- 內建讀頭要在扣料前確認建造者；其他建築仍走原本的安全屋判定。
    local user
    if builtin and isClient() and who:getPlayerNum() ~= 0 then return false end
    if builtin and isServer() then
        user = KP.principal(who)
        if not user then return false end
    else
        user = who:getUsername()
    end
    -- 能進別人安全屋的管理員不受限：客戶端的 isSafeHouse 自己放行，伺服器上那段不跑（SafeHouse.java:205-209），這裡對
    local role = isServer() and who:getRole() or nil
    if role and role:hasCapability(Capability.CanGoInsideSafehouses) then return true end
    local d = shifted(name, mg)
    local door = sq
    if d then
        -- 安全屋只看 x、y（SafeHouse.java:144-155）：那一層還沒有格子（樓上的邊緣，onCreate 會新建）就看地面那層，同 allowDismantle
        local x, y = sq:getX() + d[1], sq:getY() + d[2]
        door = getCell():getGridSquare(x, y, sq:getZ()) or getCell():getGridSquare(x, y, 0)
        if not door then return false end   -- 門片要落的地方沒載入，查不了就不給蓋
    end
    local bad = SafeHouse.isSafeHouse(sq, user, true) and sq or SafeHouse.isSafeHouse(door, user, true) and door
    if not bad then return true end
    -- 一般客戶端在游標那一步就擋下了；伺服器走到這裡是有人繞過自己那邊的檢查
    if isServer() then KP.log(string.format("build refused for %s: %d,%d is in someone else's safehouse", user, bad:getX(), bad:getY())) end
    return false
end

-- 放上一道隱形牆，回傳有沒有放。門線那格（下一層）不在就不放：S／E 向的一端跨 chunk 時那格還沒載入，之後這一端再載入時補。
-- 世界最高層（IsoWorld.java:3230-3231）上面建不出格子：那裡也沒有人走得到，不放。兩層樓圍欄（Fence.lua）共用
-- IsoObject(cell, square, spriteName) → AddTileObject（重算碰撞、尋路與室內判定，IsoGridSquare.java:5846-5882）→ 送給客戶端
local function placeUpper(x, y, z, north, trans)
    local cell = getCell()
    if not (x and cell:getGridSquare(x, y, z - 1)) then return false end
    local sq = cell:getGridSquare(x, y, z) or cell:createNewGridSquare(x, y, z, true)
    if not sq or sq:has(north and IsoFlagType.cutN or IsoFlagType.cutW) then return false end
    local o = IsoObject.new(cell, sq, KP.UPPER_WALL_TILESET .. "_" .. ((trans and 2 or 0) + (north and 1 or 0)))
    KP.SaveAs.keep(o)
    sq:AddTileObject(o)
    o:transmitCompleteItemToClients()
    return true
end
B.placeUpper = placeUpper

-- 模型門的 SpriteConfig OnCreate：替代 tile（格位 16＋k−1）換成車道 k 的門片（第 1 片 GarageDoor 1 是錨點，
-- 中間 GarageDoor 2，最後 GarageDoor 3；3D 模型由 client 的 BarrierAnim 掛在中間那片），耐久照 KP.MODEL_GATES；兩端（格位 3／4）回 nil，照原版送 IsoThumpable。
-- 滑動門的收納段替代 tile（格位 25 起）當場移除：回 replaceObject 但不帶 object，原版就不送它（ISBuildIsoEntity.lua setInfo）。
-- 第 KP.stowHost 格換成一個沒有屬性的一般物件（格位 STOW_HOST 的透明 tile）：不擋人車、不是 IsoThumpable，
-- 門開著時 client 的 BarrierAnim 用它畫收好的門扇（Core.lua KP.GATE_SLOT 的說明）。
-- 內建讀頭的（雙桿閘門）下一個 tick 登記，擁有者是建造者（B.settle）
local MG = {}
KP.ModelGate = MG

function MG.onCreate(params)
    local thump = params and params.thumpable
    local mg = KP.modelGate(thump)
    if mg and mg.slot >= SLOT.STOW and mg.slot < SLOT.POSE_OPEN then
        local sq = thump:getSquare()
        sq:RemoveTileObject(thump, false)   -- false：只移這一格（單參數版會連整座一起移）
        if mg.slot - SLOT.STOW + 1 ~= KP.stowHost(mg.width) then return { replaceObject = true } end
        local mark = IsoObject.new(getCell(), sq, mg.tileset .. "_" .. (mg.index0 + SLOT.STOW_HOST))
        KP.SaveAs.keep(mark)
        sq:AddTileObject(mark)
        return { replaceObject = true, object = mark }
    end
    local k = mg and mg.slot - SLOT.PLACEHOLDER + 1
    if not k or k < 1 or k > mg.width then
        if mg then KP.SaveAs.keep(thump) end
        placeUpper(upperSpot(thump))   -- 兩端
        return nil
    end
    local sq = thump:getSquare()
    local d = KP.GATE_DOOR[mg.face]
    local x, y, z = sq:getX() + d[1], sq:getY() + d[2], sq:getZ()
    local dest = getCell():getGridSquare(x, y, z) or getCell():createNewGridSquare(x, y, z, true)
    local real = mg.index0 + (k == 1 and 0 or k == mg.width and 2 or 1)
    local door = toGarageDoor(thump, dest, getSprite(mg.tileset .. "_" .. real), mg.face == "N" or mg.face == "S",
        mg.def.health[mg.width])
    KP.SaveAs.keep(door)
    placeUpper(upperSpot(door))
    if k == 1 and mg.def.builtin then pending[#pending + 1] = { anchor = door, who = params.character } end
    if KP.BarrierAnim then KP.BarrierAnim.track(door) end   -- SP 建造不觸發 OnObjectAdded（見 B.onCreate）
    return { replaceObject = true, object = door }
end

function B.settle()
    if #pending == 0 then return end
    local list = pending
    pending = {}
    for _, e in ipairs(list) do
        local adapter, anchor = G.resolve(e.anchor)
        if adapter and not KP.Ledger.get(G.key(anchor)) then
            local name = KP.principal(e.who)
            if not KP.registerReader(adapter, anchor, name, true, nil) then
                KP.log("built-in reader registration refused: ledger or identity unavailable")
            end
        end
    end
end

if not isClient() then
    require "MinidoracatKnoxPass/Server"
    require "TimedActions/ISDestroyStuffAction"
    require "TimedActions/ISDismantleAction"
    require "Moveables/ISMoveableSpriteProps"

    Events.OnTick.Add(B.settle)

    -- 機箱或門柱被打壞（IsoThumpable.java:1206，觸發在移走之前）
    Events.OnDestroyIsoThumpable.Add(function(thump)
        if KP.isGateEnd(thump) then B.remove(B.parts(thump)) end
    end)

    -- 大錘敲任一格：原版只移走那一格，閘門其餘部分跟著移除，不留殘缺的鏈
    local destroy = ISDestroyStuffAction.complete
    function ISDestroyStuffAction:complete()
        local list, key = B.parts(self.item)
        local done = destroy(self)
        if done and list then B.remove(list, key) end
        return done
    end

    -- 原版的兩條拆解路對閘門的一端一律拒絕：ISDismantleAction.complete 與傢俱模式的拆解（ISMoveablesAction mode="scrap" →
    -- ISThumpableSpriteProps:scrapObjectViaCursor，同一段程式搬過去的）都先照 buildMaterials 掉料、再用預設 safelyRemove 移除
    -- （ISDismantleAction.lua:55-91、ISMoveableSpriteProps.lua:4320-4357），entity 多格物件找不齊就不移（IsoGridSquare.java:5933-5959），
    -- 每跑一次白掉一份料、閘門還在，也不查擁有者。B42 原版的介面都不會對閘門送出（沒有介面建立 ISDismantleAction；拆解游標只列
    -- tile 有 Material 的物件），只有其他 MOD 或改過的客戶端會送；拆除走 Server.lua H.dismantle。只做拒絕，其餘照呼叫原函式
    local function refused(obj, character)
        if not KP.isGateEnd(obj) then return false end
        KP.log("vanilla dismantle refused on a gate end by=" .. tostring(character and character:getUsername()))
        return true
    end
    local dismantle = ISDismantleAction.complete
    function ISDismantleAction:complete()
        if refused(self.thumpable, self.character) then return false end
        return dismantle(self)
    end
    local scrap = ISThumpableSpriteProps.scrapObjectViaCursor
    function ISThumpableSpriteProps:scrapObjectViaCursor(character, square, origSpriteName, moveCursor)
        if refused(self.object, character) then return end
        return scrap(self, character, square, origSpriteName, moveCursor)
    end

    -- 任何途徑移走一片車道或一端：整座跟著移除，不退料。殭屍或武器打壞車道走 IsoDoor.destroyGarageDoor，只拆整條車道鏈、
    -- 不碰兩端，也不經任何 Lua 動作（IsoDoor.java:1036,1157,1190,3283-3322；車庫門的 destroy 不掉材料，:1199-1202）。
    -- 移除前伺服器（RemoveItemFromSquarePacket.java:151）與 SP（IsoGridSquare.java:5732）都觸發 OnObjectAboutToBeRemoved
    -- （原版 SGlobalObjectSystem.lua:275 同樣在伺服器掛）；handler 不能移走該物件本身（IsoGridSquare.java:5733-5735），
    -- 所以先記下整座（這時鏈還完整），下一個 tick 再收，B.remove 略過已移走的部分。
    -- 只看 IsoDoor 車道與兩端：建造時 OnCreate 移走的是車道格的 IsoThumpable（上方 onCreate），不能當成拆除。
    -- 沒有兩端的兩層樓捲門 B.parts 回 nil：照一般車庫門，帳本由 ReaderPost 收
    local doomed = {}
    Events.OnObjectAboutToBeRemoved.Add(function(obj)
        if not (instanceof(obj, "IsoDoor") or KP.isGateEnd(obj)) then return end
        local list, key = B.parts(obj)
        if list then doomed[#doomed + 1] = { list, key } end
    end)
    Events.OnTick.Add(function()
        if #doomed == 0 then return end
        local list = doomed
        doomed = {}
        for _, d in ipairs(list) do B.remove(d[1], d[2]) end
    end)

    -- 二樓隱形牆（上方 upperSpot）：一片或一端要被移走（handler 裡還在），下一個 tick 沒有別片還要那道牆就收。
    -- 那道牆是誰的：門線格本身（車道、N／W 向的一端）與 S／E 向一端的擺放格（上一列／左一行）有沒有對到它的；
    -- 那格沒載入（跨 chunk）當作還要，下次載入再對。留下的牆核對一次室內判定的位元（G.syncRegions，對不上才重算）：
    -- 原版第一次在沒認得的 chunk 改格子時拍下周圍 7x7 chunk 的快照，同一批存檔時快照最後寫（IsoRegionWorker.java:394-395、
    -- 243-259），同一個 tick 蓋好整座門時，牆的位元可能沒進存檔，重開服後二樓又不算室內（upperwall-mp 1022c 的夾具實踩）。
    -- 門線二樓玩家自己的牆、門框或窗框被拆（當初因為它才沒放）：下一個 tick 那條邊沒有別的牆就補上
    local upperAdd, upperCheck, upperFill = {}, {}, {}
    local NEAR = { [true] = { { 0, 0 }, { 0, -1 } }, [false] = { { 0, 0 }, { -1, 0 } } }
    -- 對到的回 true 與視線穿不穿過；那格沒載入回 true（不知道穿不穿過）；都沒有回 false
    local function upperOwner(x, y, z, north)
        for _, d in ipairs(NEAR[north]) do
            local sq = getCell():getGridSquare(x + d[1], y + d[2], z - 1)
            if not sq then return true end
            local objects = sq:getObjects()
            for i = 0, objects:size() - 1 do
                local ux, uy, uz, un, trans = upperSpot(objects:get(i))
                if ux == x and uy == y and uz == z and un == north then return true, trans end
            end
        end
        return false
    end
    local function upperWallsAt(x, y, z, north)
        local sq = getCell():getGridSquare(x, y, z)
        local objects, out = sq and sq:getObjects(), {}
        for i = 0, (objects and objects:size() or 0) - 1 do
            local o = objects:get(i)
            local n = KP.upperWall(o)
            if n and (n % 2 == 1) == north then out[#out + 1] = o end
        end
        return out
    end
    Events.OnObjectAboutToBeRemoved.Add(function(obj)
        local x, y, z, north = upperSpot(obj)
        if x then upperCheck[#upperCheck + 1] = { x, y, z, north } end
        local sq, props = obj:getSquare(), obj:getProperties()
        if sq and props and not KP.upperWall(obj) then   -- 地面那層也收：地下室蓋的兩層樓門與圍欄，上半截在 z = 0
            local sx, sy, sz = sq:getX(), sq:getY(), sq:getZ()
            if props:has(IsoFlagType.cutN) then upperFill[#upperFill + 1] = { sx, sy, sz, true } end
            if props:has(IsoFlagType.cutW) then upperFill[#upperFill + 1] = { sx, sy, sz, false } end
        end
    end)
    -- 一個 tick 有補放（載入補、玩家的牆被拆後補）或移除時記一行，正式機與玩家 console 看得到二樓的牆有沒有跟上
    Events.OnTick.Add(function()
        if #upperAdd == 0 and #upperCheck == 0 and #upperFill == 0 then return end
        local add, chk, fill = upperAdd, upperCheck, upperFill
        upperAdd, upperCheck, upperFill = {}, {}, {}
        local healed, refilled, removed = 0, 0, 0
        for _, q in ipairs(add) do
            if placeUpper(q[1], q[2], q[3], q[4], q[5]) then healed = healed + 1 end
        end
        for _, q in ipairs(fill) do
            local _, trans = upperOwner(q[1], q[2], q[3], q[4])
            if trans ~= nil and placeUpper(q[1], q[2], q[3], q[4], trans) then refilled = refilled + 1 end
        end
        for _, q in ipairs(chk) do
            local list = upperWallsAt(q[1], q[2], q[3], q[4])
            if upperOwner(q[1], q[2], q[3], q[4]) then
                G.syncRegions(list)
            else
                -- 普通 IsoObject 不是多格 entity：safelyRemove 照讀頭模型給 false（ReaderPost.lua）
                for _, o in ipairs(list) do
                    o:getSquare():transmitRemoveItemFromSquare(o, false)
                    removed = removed + 1
                end
            end
        end
        if healed + refilled + removed > 0 then
            KP.log(string.format("upper walls healed=%d refilled=%d removed=%d", healed, refilled, removed))
        end
    end)

    -- 載入時對齊（chunk 載入逐物件回呼，Lua/MapObjects.java:184-218，伺服器與 SP；ReaderPost.lua 同法）：兩層樓的門片
    -- 與兩端→補放（更新前蓋的門），隱形牆→檢查（孤兒）。同一張 sprite 同 priority 的回呼會被後來的取代（:141-153），
    -- 錨點與門片 1／9 client/BarrierAnim.lua 已經用 5，這裡用 6
    local pieces, walls = {}, {}
    for ts, def in pairs(KP.MODEL_GATES) do
        if def.upper then
            for b = 0, #def.widths * #def.faces - 1 do
                for _, s in ipairs(def.ends and { 0, 1, 2, 3, 4, 8, 9, 10 } or { 0, 1, 2, 8, 9, 10 }) do
                    pieces[#pieces + 1] = ts .. "_" .. (b * 64 + s)
                end
            end
        end
    end
    for g = 0, #KP.FENCE_LOOKS * 4 - 1 do
        if g % 2 == 1 then
            for s = 0, 9 do pieces[#pieces + 1] = KP.FENCE_TILESET .. "_" .. (g * 16 + s) end
        end
    end
    for i = 0, 3 do walls[#walls + 1] = KP.UPPER_WALL_TILESET .. "_" .. i end
    local function needUpper(obj)
        local x, y, z, north, trans = upperSpot(obj)
        if x then upperAdd[#upperAdd + 1] = { x, y, z, north, trans } end
    end
    MapObjects.OnLoadWithSprite(pieces, needUpper, 6)
    local function checkWall(obj)
        KP.SaveAs.keep(obj)
        local sq, n = obj:getSquare(), KP.upperWall(obj)
        if sq and n then upperCheck[#upperCheck + 1] = { sq:getX(), sq:getY(), sq:getZ(), n % 2 == 1 } end
    end
    MapObjects.OnLoadWithSprite(walls, checkWall, 6)

    -- 滑動門收納段的標記（MG.onCreate）：整座被移走時標記那格沒載入（跨 chunk）就收不到它（modelParts 找不到），留下一個
    -- 看不見、大錘游標也點不到的物件。標記載入時對一次：錨點那格載入了卻沒有這座門的車道 1 就是孤兒，移除；
    -- 錨點那格沒載入先留著，每 STOW_RETRY 個 tick 再對（標記還在就一直等到錨點載入）。記座標不記物件：一般 IsoObject
    -- 卸載後會被引擎配給別的物件
    local STOW_RETRY = 60
    local marks, stowCheck = {}, {}
    for ts, def in pairs(KP.MODEL_GATES) do
        if def.kind == "Slide" then
            for b = 0, #def.widths * #def.faces - 1 do marks[#marks + 1] = ts .. "_" .. (b * 64 + SLOT.STOW_HOST) end
        end
    end
    local function checkMark(obj)
        local sq = obj:getSquare()
        if sq then stowCheck[#stowCheck + 1] = { sq:getX(), sq:getY(), sq:getZ(), obj:getSprite():getName() } end
    end
    MapObjects.OnLoadWithSprite(marks, checkMark, 6)
    -- SaveAs.lua 把物件換回本 MOD 的圖：引擎照載入時的圖名呼叫回呼，不會補叫，這裡替這一個物件接上
    function B.restored(obj)
        local mg = KP.modelGate(obj)
        needUpper(obj)
        if KP.upperWall(obj) then checkWall(obj) end
        if mg and mg.slot == SLOT.STOW_HOST then checkMark(obj) end
        if KP.readerCode(obj) then KP.ReaderPost.loaded(obj) end
        KP.BarrierAnim.track(obj)
    end
    local stowTick = 0
    Events.OnTick.Add(function()
        if #stowCheck == 0 then return end
        stowTick = stowTick + 1
        local list = stowCheck
        stowCheck = {}
        for _, q in ipairs(list) do
            local mark = (q[5] or 0) <= stowTick and spriteAt(q[1], q[2], q[3], { [q[4]] = true })
            local mg = mark and KP.modelGate(mark)
            if mark == false then
                stowCheck[#stowCheck + 1] = q   -- 還沒輪到
            elseif mg then
                local ax, ay = KP.stowAnchor(mg, q[1], q[2])
                local lane1 = { [mg.tileset .. "_" .. mg.index0] = true, [mg.tileset .. "_" .. (mg.index0 + SLOT.OPEN)] = true }
                if not getCell():getGridSquare(ax, ay, q[3]) then
                    q[5] = stowTick + STOW_RETRY
                    stowCheck[#stowCheck + 1] = q
                elseif not spriteAt(ax, ay, q[3], lane1) then
                    mark:getSquare():transmitRemoveItemFromSquare(mark, false)
                    KP.log(string.format("stow marker orphan removed at %d,%d,%d", q[1], q[2], q[3]))
                end
            end
        end
    end)
end
