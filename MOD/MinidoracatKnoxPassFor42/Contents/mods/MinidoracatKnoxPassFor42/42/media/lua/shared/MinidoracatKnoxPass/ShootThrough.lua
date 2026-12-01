-- 隔著關著、看得穿的 Knox Pass 門開槍（issue #2）。引擎對關著的 IsoDoor 視線一律回 ClearThroughClosedDoor（只看 IsOpen，
-- IsoGridSquare.java:7611-7614），槍的命中名單排除它（CombatManager.java:2125-2137）；原版建造的鐵網門是 IsoThumpable，關著也
-- 算開著（:7613-7614），所以打得穿。這裡在開槍那一刻（OnWeaponSwingHitPoint，CombatManager.java:987，早於算命中的 :1007）把
-- 射程內關著、帶 doorTrans 的 Knox Pass 門片當成開著（IsoDoor.setOpen 只改欄位，IsoDoor.java:165：不換圖、不同步），下一次 OnTick
-- 關回。只在開槍的本機玩家那邊做：命中由開槍的那台算。鋼板、木板、捲門沒有 doorTrans，照樣擋；地圖門與其他 MOD 的門不動
-- （2026-12-01 使用者裁定：只套 Knox Pass 自建、看得穿的門）。
-- 關回：這一槍打到第一個角色時（OnWeaponHitCharacter，在 Hit 裡，IsoGameCharacter.java:6120；命中名單早已算完，CombatManager.java:1007，
-- 之後不再看視線）就關回，其他角色這一幀還沒動。多人的擊退終點在 Hit 之後才算（CombatManager.java:1225），直線檢查看門開不開
-- （HitReactionNetworkAI.java:224-228、IsoDoor.java:169-175），門開著會把門另一邊的終點送給伺服器，所以要在那之前關回。
-- 沒打到角色的槍等到下一次 OnTick（或下一次出手、存檔）才關回；這段時間排在開槍者後面做碰撞的角色（每幀照 cell 物件清單排，
-- MovingObjectUpdateScheduler.java:42-57）過門線不會被擋（IsoDoor.TestCollide 只看 isOpen，IsoDoor.java:883-886），推門的殭屍會趁這一幀
-- 穿過去（shootgate-sp 鎖 30 FPS 實機 1201y）。Lua 在這之間沒有掛點，所以開槍時記下門線兩側的角色，關回時把跨過暫開門線的放回
-- 開槍那一刻的位置，等於被門擋下。
-- 放 shared：同一事件照註冊順序呼叫（Event.java:31），shared 比 client、server 先載入（LuaManager.java:1248-1249，各 MOD 依序），
-- 關回才排在 BarrierAnim、DriveWarn、Sensor 與之後載入的 MOD 讀門狀態的 OnTick 之前。專用伺服器沒有 BarrierAnim，也沒有本機玩家
require "MinidoracatKnoxPass/Core"
local KP = MinidoracatKnoxPass

local REACH = 5     -- 中間片到門端最多幾格（最寬 9 格）
local flipped = {}  -- 這一槍暫開的門片
local guard = {}    -- 暫開時門線兩側的角色：{ c＝角色, x, y, z＝當下的位置, lanes＝牠旁邊暫開的門片 }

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
    local gone = {}   -- 暫開後被拆掉的門片：移出格子後 getSquare 照舊回原格（IsoObject.java:4580-4585），不能當成還在
    for _, p in ipairs(flipped) do gone[p] = p:getObjectIndex() == -1 end
    for i = #guard, 1, -1 do
        local g = guard[i]
        local c = g.c
        -- 關著的門本來就擋不住的不放回：NoClip 玩家（IsoGridSquare.java:7448）、不碰撞的（上車、倒地，IsoMovingObject.java:901）、
        -- 換了樓層的。這一幀被打死、還沒變屍體的照樣放回（屍體才躺在門外）；已變屍體移出世界的 getCurrentSquare 是 nil
        -- （IsoDeadBody.java:394-395、IsoMovingObject.java:743），不碰：放回會把牠加回格子
        local x1, y1 = c:getX(), c:getY()
        if (x1 ~= g.x or y1 ~= g.y) and c:getCurrentSquare() and c:isCollidable() and c:getZ() == g.z
                and not (instanceof(c, "IsoPlayer") and c:isNoClip()) then
            for _, p in ipairs(g.lanes) do
                if not gone[p] and crossed(p, g.x, g.y, x1, y1) then
                    c:setForceX(g.x)
                    c:setForceY(g.y)
                    c:setCurrentSquareFromPosition()
                    c:setSquare(c:getCurrentSquare())   -- postupdate 結尾另記的格子（IsoMovingObject.java:1018），isExistInTheWorld 看它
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

-- 門線兩側各一列、左右各多一格裡的角色（一幀最多走 1 格，IsoMovingObject.java:852-857，跨得過這片門線的都在裡面；
-- 別人的玩家角色由網路同步，不記）。只跟這片比對，樓上樓下、遠處的門片不算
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
                if instanceof(c, "IsoGameCharacter") and not (instanceof(c, "IsoPlayer") and not c:isLocalPlayer()) then
                    local g = seen[c]
                    if not g then
                        g = { c = c, x = c:getX(), y = c:getY(), z = c:getZ(), lanes = {} }
                        seen[c] = g
                        guard[#guard + 1] = g
                    end
                    g.lanes[#g.lanes + 1] = p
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
    local seen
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
                    seen = seen or {}
                    watch(p, seen)
                end
                p = nextLane
            end
        end
    end
end

Events.OnWeaponSwingHitPoint.Add(onSwing)
Events.OnWeaponHitCharacter.Add(function() if flipped[1] then restore() end end)
Events.OnTick.Add(restore)
Events.OnSave.Add(restore)   -- 暫開到 OnTick 之間存檔（例外進救援存檔、別的 MOD 要求存檔）也不會把開著寫進存檔
