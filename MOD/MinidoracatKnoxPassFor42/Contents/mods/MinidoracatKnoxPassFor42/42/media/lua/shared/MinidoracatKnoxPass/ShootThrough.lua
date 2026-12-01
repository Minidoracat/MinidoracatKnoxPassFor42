-- 隔著關著、看得穿的 Knox Pass 門開槍（issue #2）。引擎對關著的 IsoDoor 視線一律回 ClearThroughClosedDoor（只看 IsOpen，
-- IsoGridSquare.java:7611-7614），槍的命中名單排除它（CombatManager.java:2125-2137）；原版建造的鐵網門是 IsoThumpable，關著也
-- 算開著（:7613-7614），所以打得穿。這裡在開槍那一刻（OnWeaponSwingHitPoint，CombatManager.java:987，早於算命中的 :1007）把
-- 射程內關著、帶 doorTrans 的 Knox Pass 門片當成開著（IsoDoor.setOpen 只改欄位，IsoDoor.java:165：不換圖、不同步），下一次 OnTick
-- 關回。只在開槍的本機玩家那邊做：命中由開槍的那台算。鋼板、木板、捲門沒有 doorTrans，照樣擋；地圖門與其他 MOD 的門不動
-- （2026-12-01 使用者裁定：只套 Knox Pass 自建、看得穿的門）。
-- 暫開這一幀，排在開槍者後面做碰撞的角色（每幀照 cell 物件清單排，MovingObjectUpdateScheduler.java:42-57）過門線不會被擋
-- （IsoDoor.TestCollide 只看 isOpen，IsoDoor.java:883-886），推門的殭屍會趁這一幀穿過去（shootgate-sp 鎖 30 FPS 實機 1201y）；
-- Lua 在這之間沒有掛點，所以開槍時記下門線兩側的角色，關回時把這一幀跨過暫開門線的放回開槍那一刻的位置，等於被門擋下。
-- 放 shared：同一事件照註冊順序呼叫（Event.java:31），shared 比 client、server 先載入（LuaManager.java:1248-1249，各 MOD 依序），
-- 關回才排在 BarrierAnim、DriveWarn、Sensor 與之後載入的 MOD 讀門狀態的 OnTick 之前。專用伺服器沒有 BarrierAnim，也沒有本機玩家
require "MinidoracatKnoxPass/Core"
local KP = MinidoracatKnoxPass

local REACH = 5     -- 中間片到門端最多幾格（最寬 9 格）
local flipped = {}  -- 這一槍暫開的門片
local guard = {}    -- 暫開時門線兩側的角色與當下的位置 { 角色, x, y }

-- 從 (x0,y0) 走到 (x1,y1) 有沒有穿過門片 p 的門線（北向＝那一格的北緣，西向＝西緣）
local function crossed(p, x0, y0, x1, y1)
    local sq = p:getSquare()
    local lx, ly = sq:getX(), sq:getY()
    if p:getNorth() then
        if (y0 < ly) == (y1 < ly) then return false end
        local x = x0 + (x1 - x0) * (ly - y0) / (y1 - y0)
        return x >= lx and x <= lx + 1
    end
    if (x0 < lx) == (x1 < lx) then return false end
    local y = y0 + (y1 - y0) * (lx - x0) / (x1 - x0)
    return y >= ly and y <= ly + 1
end

local function restore()
    for i = #guard, 1, -1 do
        local c, x0, y0 = guard[i][1], guard[i][2], guard[i][3]
        -- 這一幀被打死、還沒變屍體的照樣放回（屍體才躺在門外）；已變屍體移出世界的 getCurrentSquare 是 nil
        -- （IsoDeadBody.java:394-395、IsoMovingObject.java:743），不碰：放回會把牠加回格子
        if c:getCurrentSquare() then
            for _, p in ipairs(flipped) do
                if crossed(p, x0, y0, c:getX(), c:getY()) then
                    c:setForceX(x0)
                    c:setForceY(y0)
                    c:setCurrentSquareFromPosition()
                    c:setMovingSquareNow()
                    break
                end
            end
        end
        guard[i] = nil
    end
    for i = #flipped, 1, -1 do
        flipped[i]:setOpen(false)
        flipped[i] = nil
    end
end

-- 門線兩側各一列、左右各多一格裡的角色（別人的玩家角色由網路同步，不記）
local function watch(p, seen)
    local sq = p:getSquare()
    local x, y, z = sq:getX(), sq:getY(), sq:getZ()
    local x0, x1, y0, y1 = x - 1, x, y - 1, y + 1
    if p:getNorth() then x0, x1, y0, y1 = x - 1, x + 1, y - 1, y end
    local cell = getCell()
    for gx = x0, x1 do
        for gy = y0, y1 do
            local s = cell:getGridSquare(gx, gy, z)
            local list = s and s:getMovingObjects()
            for i = 0, (list and list:size() or 0) - 1 do
                local c = list:get(i)
                if not seen[c] and instanceof(c, "IsoGameCharacter") and not (instanceof(c, "IsoPlayer") and not c:isLocalPlayer()) then
                    seen[c] = true
                    guard[#guard + 1] = { c, c:getX(), c:getY() }
                end
            end
        end
    end
end

local function onSwing(owner, weapon)
    restore()   -- 分割畫面：另一位本機玩家在同一批更新裡出手時，先把上一槍暫開的關回
    local A = KP.BarrierAnim   -- 附近每扇 Knox Pass 閘門與模型門的中間片（client 檔，SP 與 MP client 才有）
    if not (A and weapon and weapon:isAimedFirearm() and instanceof(owner, "IsoPlayer") and owner:isLocalPlayer()) then return end
    -- 除錯選項 Threading.Animation（不是 debug 限定，一般啟動也從 debug-options.ini 讀，DebugOptions.java:192,378-388）開著時，
    -- 命中在動畫執行緒先算完、這個事件排到 OnTick 之後才跑（IsoWorld.java:2966-2971、LuaEventManager.java:292-299）：
    -- 暫開來不及，關回還會蓋掉剛收到的開門同步。這時照原版擋子彈
    if getDebugOptions():getBoolean("Threading.Animation") then return end
    local reach = weapon:getMaxRange(owner) * weapon:getRangeMod(owner) + REACH   -- 命中名單的距離（CombatManager.java:2040）
    local x, y = owner:getX(), owner:getY()
    local seen = {}
    for host in pairs(A.hosts) do
        local sq = host:getSquare()
        if sq and math.abs(sq:getX() - x) <= reach and math.abs(sq:getY() - y) <= reach then
            local p = IsoDoor.getGarageDoorFirst(host)
            while p do
                -- 先找下一片：開著配關門圖的片 getGarageDoorIndex 回 -1（IsoDoor.java:3046-3051），翻開後就找不到下一片
                local nextLane = IsoDoor.getGarageDoorNext(p)
                if not p:IsOpen() and p:getProperties():has("doorTrans") then
                    p:setOpen(true)
                    flipped[#flipped + 1] = p
                    watch(p, seen)
                end
                p = nextLane
            end
        end
    end
end

Events.OnWeaponSwingHitPoint.Add(onSwing)
Events.OnTick.Add(restore)
Events.OnSave.Add(restore)   -- 暫開到 OnTick 之間存檔（例外進救援存檔、別的 MOD 要求存檔）也不會把開著寫進存檔
