-- 隔著關著、看得穿的 Knox Pass 門開槍（issue #2）。引擎對關著的 IsoDoor 視線一律回 ClearThroughClosedDoor（只看 IsOpen，
-- IsoGridSquare.java:7611-7614），槍的命中名單排除它（CombatManager.java:2125-2137）；原版建造的鐵網門是 IsoThumpable，關著也
-- 算開著（:7613-7614），所以打得穿。這裡在開槍那一刻（OnWeaponSwingHitPoint，CombatManager.java:987，早於算命中的 :1007）把
-- 射程內關著、帶 doorTrans 的 Knox Pass 門片當成開著（IsoDoor.setOpen 只改欄位，IsoDoor.java:165：不換圖、不同步），下一次 OnTick
-- 關回。只在開槍的本機玩家那邊做：命中由開槍的那台算。鋼板、木板、捲門沒有 doorTrans，照樣擋；地圖門與其他 MOD 的門不動
-- （2026-12-01 使用者裁定：只套 Knox Pass 自建、看得穿的門）。暫開到關回之間殭屍沒有穿門（shootgate-sp：12 隻推門、隔門開槍；hole=2 最壞情況）。
-- 放 shared：同一事件照註冊順序呼叫（Event.java:31），shared 比 client、server 先載入（LuaManager.java:1248-1249，各 MOD 依序），
-- 關回才排在 BarrierAnim、DriveWarn、Sensor 與之後載入的 MOD 讀門狀態的 OnTick 之前。專用伺服器沒有 BarrierAnim，也沒有本機玩家
require "MinidoracatKnoxPass/Core"
local KP = MinidoracatKnoxPass

local REACH = 5     -- 中間片到門端最多幾格（最寬 9 格）
local flipped = {}  -- 這一槍暫開的門片

local function restore()
    for i = #flipped, 1, -1 do
        local p = flipped[i]
        p:setOpen(false)
        -- 暫開那一幀若有角色重建這個 chunk 的碰撞形狀快取，門會當成開著漏掉、留到下一次重算（CollideWithObstaclesPoly.java:838-852,
        -- 894-929），推門的殭屍就能貼到門線上：關回後重算這一格清掉快取（IsoGridSquare.java:7381），下一次照關著的門重建
        local sq = p:getSquare()
        if sq then sq:RecalcProperties() end
        flipped[i] = nil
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
                end
                p = nextLane
            end
        end
    end
end

Events.OnWeaponSwingHitPoint.Add(onSwing)
Events.OnTick.Add(restore)
Events.OnSave.Add(restore)   -- 暫開到 OnTick 之間存檔（例外進救援存檔、別的 MOD 要求存檔）也不會把開著寫進存檔
