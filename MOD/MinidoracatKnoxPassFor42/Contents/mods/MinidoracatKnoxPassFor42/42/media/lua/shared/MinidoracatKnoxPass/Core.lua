-- Minidoracat Knox Pass 共用核心：常數、沙盒、感應盒、供電、玩家走訪、幾何、身分。
-- client 與 server（含 SP）都載入；這裡不改世界狀態。
MinidoracatKnoxPass = MinidoracatKnoxPass or {}
local KP = MinidoracatKnoxPass

KP.MODULE = "MinidoracatKnoxPass"                 -- sendClientCommand 模組、沙盒頁、物品 module
KP.TAG_TYPE = "MinidoracatKnoxPass.VehicleTag"
KP.READER_TYPE = "MinidoracatKnoxPass.GateReader"
KP.PART_ID = "KnoxPassTag"
KP.MARKER_OWNER = "KnoxPassReader"                -- 大門錨點 modData：讀頭擁有者名稱（只給右鍵選單用，伺服器不信它）
KP.MARKER_LOCK = "KnoxPassLock"                   -- 大門錨點 modData：Knox Pass 門鎖是否開啟（同上）
KP.MARKER_COLOR = "KnoxPassColor"                 -- 大門錨點 modData：讀頭顏色索引（同上；沒有＝米白）
KP.MARKER_SPEED = "KnoxPassSpeed"                 -- 大門錨點 modData：開關速度 "fast"（沒有＝正常；client 據此選動畫）
KP.MARKER_TRIGGER = "KnoxPassTrigger"             -- 大門錨點 modData：開門方式 "flash"＝閃一下大燈才開（沒有＝靠近就開；KnoxPassAPI.willOpenFor 用）
KP.MARKER_CO = "KnoxPassCo"                       -- 大門錨點 modData：共同管理者 { [帳號] = true }（右鍵選單用，伺服器不信它）
KP.MARKER_COFACTION = "KnoxPassCoFaction"         -- 大門錨點 modData：擁有者陣營的成員也是共同管理者（同上）
KP.MARKER_COHOUSES = "KnoxPassCoHouses"           -- 大門錨點 modData：勾選的安全屋也是共同管理者 { [原生 owner 字串] = true }（同上）
KP.MARKER_BATTERY = "KnoxPassBattery"             -- 大門錨點 modData：讀頭裝著汽車電瓶，true＝夠開一次、false＝不夠（沒有＝沒裝；右鍵選單與 willOpenFor 用，伺服器不信它）
KP.MAX_MANAGERS = 8                               -- 每扇門最多幾位個別的共同管理者（陣營另外算）
KP.MAX_HOUSES = 12                                -- 名單視窗最多列幾間安全屋（擁有者所在的；勾選的排前面，Server.lua ownerHouses）
KP.NAME_MAX = 32                                  -- 帳號最長幾個字（42.21 起 32，ServerWorldDatabase.isValidUserName）
KP.MANAGE_RANGE = 3                               -- 操作讀頭要站在大門幾格內（同樓層）
KP.REGISTER_RANGE = 15                            -- 登記時車要在大門幾格內
KP.CHARGE_PER_HOUR = 0.2                          -- 裝在車上、車在跑、電瓶高於 10% 時每遊戲小時充電量
KP.CHARGE_MIN_BATTERY = 0.1
KP.DRAIN_PER_OPEN = 0.01                          -- 每次開門耗電（再乘沙盒耗電倍率）
KP.BATTERY_PER_OPEN = 0.005                       -- 讀頭的汽車電瓶每次開門耗電：滿電 200 次（使用者 2026-11-12；再乘沙盒 BatteryDrainPercent）

-- 抬升閘門（scripts/build_barrier_tiles.py 產生 tile 與 spriteModels；索引表見該檔 docstring）：
-- 0-2／3-5＝N／W 向車道 1-3（關，GarageDoor 1-3），8-13＝開（關＋8，IsoDoor.java:614-626），6／7＝N／W 向機箱；
-- 16-24／32-40＝N／W 向臂的靜態姿勢（只在 spriteModels，SP 動畫步進用）。
-- S／E 向＝N／W 向轉 180°（機箱在另一端），編號一律＋80：車道 80-85、開 88-93、機箱 86／87、姿勢 96-152。
-- 轉過來門線落在這一列的南邊／這一行的東邊，門只能在 N／W 邊，所以 S／E 的車道門片建在下一列／下一行（Barrier.lua）。
-- 建造用的替代 tile＝真車道編號＋160（160-165、240-245）：沒有 GarageDoor 屬性，改寫 ISBuildIsoEntity:setInfo、
-- 只看這個屬性接手建造的其他 MOD 攔不到；OnCreate 再換成真的車道門片
KP.BARRIER_TILESET = "MinidoracatKnoxPass_barrier"
KP.BARRIER_KIT = "MinidoracatKnoxPass.BoomBarrierKit"
KP.BARRIER_MIRROR = 80
KP.BARRIER_PLACEHOLDER = 160
KP.BARRIER_HEALTH = 1000                          -- 新蓋閘門：機箱（entity health）與每片車道（setHealth）。IsoDoor 預設 500
KP.FULL_HP_KEY = "KnoxPassFullHp"                 -- Knox Pass 蓋的車道建造時記下滿格耐久（Barrier.lua toGarageDoor、B.fullHealth）
KP.BARRIER_ANIM_MS = 4000                         -- 臂的 clip 6 s ÷ speedDelta 1.5（IsoObjectAnimations.java:~281）
KP.BARRIER_ANIM_FAST_MS = 2500                    -- 「加速」：*_fast 模型的 clip 3.75 s ÷ 1.5（build_barrier_tiles.py FAST_TILESET）
KP.BARRIER_POSES = 8                              -- 靜態姿勢 0..8（animationTime k/8）
KP.BARRIER_CLOSE_POSES = 32                       -- 放下用（紅燈）姿勢＝抬起用（綠燈）＋32（build_barrier_tiles.py CLOSE_OFFSET）

-- 車庫捲門的建造替代 tile（build_barrier_tiles.py 的第 3 個 tileset）：編號＝款式×64＋格位，OnCreate 換成原版車庫門片，
-- 耐久依寬度（Barrier.lua KP.RollDoor；IsoDoor 預設 500，地圖車庫門也是 500）
KP.ROLLDOOR_TILESET = "MinidoracatKnoxPass_rolldoor"

-- 物件是閘門的哪一張 tile：回傳索引，不是閘門回 nil
function KP.barrierIndex(obj)
    local spr = obj and obj.getSprite and obj:getSprite()
    local name = spr and spr:getName()
    if not name then return nil end
    local n = string.match(name, "^" .. KP.BARRIER_TILESET .. "_(%d+)$")
    return n and tonumber(n) or nil
end

-- 每扇門可選的開關速度：要有加速版 spriteModel，登錄在掛模型的格位（虛擬 tileset：單臂閘門車道 2 的關／開，
-- build_barrier_tiles.py FAST_TILESET；模型門 HOST 兩格，build_model_gates.py fast_tileset）。模型掛中間片（KP.hostLane），錨點只綁帳本與標記。一層樓車庫捲門與原版的門是 2D 門片或原版模型，沒有加速版
function KP.speedSupported(anchor)
    return KP.barrierIndex(anchor) ~= nil or KP.modelGate(anchor) ~= nil
end

-- 閃燈提示裡「按兩下 %1」的 %1：管理視窗「開門方式」與 NeedFlash 提示用，只在客戶端呼叫。原版用鍵盤切大燈，
-- 要同一個鍵也是「光源」鍵：放開光源鍵才轉給 toggleLight，那裡再比車輛頭燈鍵（ISLightSourceRadialMenu.lua:279-282、
-- :349-350 → ItemBindingHandler.lua:21-28；兩個原版預設都是 F，keyBinding.lua:115、:281）。玩家只改了其中一個時
-- 鍵盤切不了大燈，改寫儀表板的大燈鈕（ISVehicleDashboard.lua:516）。鍵名寫法同原版 ISEntityBuildMenu.lua:208
function KP.headlightKeyName()
    local core = getCore()
    local k = core:getKey(KeybindId.TOGGLE_VEHICLE_HEADLIGHTS)
    if k ~= 0 and core:isKey(KeybindId.LIGHT_SOURCE, k) then return Keyboard.getKeyName(k) end
    return getText("IGUI_KnoxPass_HeadlightButton")
end

-- 加速版 spriteModel 的名稱：同一個索引，tileset 前綴換成 MinidoracatKnoxPassFast_
function KP.fastTwin(spriteName)
    local rest = spriteName and string.match(spriteName, "^MinidoracatKnoxPass_(.+)$")
    return rest and ("MinidoracatKnoxPassFast_" .. rest) or nil
end

-- 模型門（scripts/build_model_gates.py 產生）：雙桿閘門、兩層樓捲門（16 色）、兩層樓大門（五種外觀＋鐵網上色款）。MOD 的 tiledef
-- 每個 tileset 最多 512 格（IsoWorld.java:651-652），所以每個款式一個 tileset。編號＝區塊×64＋格位，區塊＝寬度序×方向數＋方向序。
-- 格位：0／1／2＝車道（關，GarageDoor 1、中間片、最後一片；第 1 片是錨點：帳本、讀頭、標記都綁它），8-10＝開（關＋8，
-- IsoDoor.java:614-626），3／4＝兩端 A／B（A 在車道 1 那頭；機箱或門柱，實心 IsoThumpable），16 起＝建造替代 tile
-- （車道 k＝16＋k−1，沒有 GarageDoor），32-40／48-56＝抬起／放下姿勢（只在 spriteModels，SP 動畫步進用），
-- 5／13＝中間片（KP.hostLane）靜止時的關／開模型（只在 spriteModels，client 的 BarrierAnim 指名給那一片）。
-- 3D 模型掛中間片、不掛錨點：半透明層只畫格子在畫面上的物件（FBORenderCell.java:3541），掛錨點時錨點那格出畫面整座不見。
-- 擺放：N／S 一列西→東 [A] 車道 1..L [B]；W／E 一行北→南 [B] 車道 L..1 [A]。門只能在 N／W 邊，S／E 的車道門片
-- 建在下一列／下一行（同轉 180° 的單臂閘門）。耐久照大小（2026-10-08 使用者決定）：一車 1000、兩車 1500、三車 2000，兩層樓 +500。
-- upper＝兩層樓：二樓門線另放看不見的牆（server/Barrier.lua 的二樓隱形牆）
-- 滑動門（kind Slide，scripts/blender/slide/spec.py）：單扇沿門線滑過一端門柱，收進和門一樣長的收納段。tileset 名尾 l／r＝
-- 從門柱那側看往左／右收。25 起＝收納段的建造替代 tile（從收的那端算起第 k 格＝格位 25＋k−1）：建造時那幾格不能有
-- 實心物（server/Barrier.lua B.onIsValid；原版對有 sprite 的格子不查空不空），OnCreate 當場移除
-- （server/Barrier.lua），收納段不擋人車。門扇從車道滑進收納段，離掛模型那片最遠 L＋1 格，那片一出畫面就不畫
-- （slide-sp 1123a：站在收納段旁、鏡頭拉近時門扇不見）：收納段第 KP.stowHost 格留一個看不見、沒有屬性的一般物件（格位 6），
-- 中間片那格不在畫面上（或離畫面邊緣不到兩格）時改由它畫門扇（client 的 BarrierAnim 指名）：靜止 7／15（關／開），
-- 滑動中 41-47／57-63（打開／關上的姿勢通道）；都只在 spriteModels，和中間片那幾格是同一個模型、原點換成這一格。
-- 收的那一端的門柱後面帶機箱（模型的一部分，在門柱自己那格內），讀頭掛另一端（KP.stowAtA、server/ReaderPost.lua）。
-- pillar＝柱面讀頭的外觀序（接在 KP.GATE_LOOKS 後面；門柱比兩層樓大門更靠格內，build_model_gates.py pillar_tiles；
-- 七款外觀的門柱一樣粗，共用一款），body＝右鍵點得到的門身高度（樓層，client/Client.lua），story、group＝tileset 名裡的樓層與寬組
KP.GATE_SLOT = { END_A = 3, END_B = 4, HOST = 5, STOW_HOST = 6, STOW_REST = 7, OPEN = 8, PLACEHOLDER = 16, STOW = 25, POSE_OPEN = 32, STOW_POSE = 41, POSE_CLOSE = 48 }

-- 掛 3D 模型的那一片（第幾片，1 起）：正中間，偶數寬取過中線那片（3→2、4→3、6→4、9→5；單臂閘門 3 格是車道 2）。
-- build_model_gates.py host_lane 同一條規則；伺服器開關門也從這一片同步（Gates.lua setGarageOpen）
function KP.hostLane(width)
    return math.floor(width / 2) + 1
end

-- 滑動門收納段留標記物件的那一格（第幾格，1 貼著收的那一端）：開著的門扇中心底下。build_model_gates.py stow_host 同一條規則
function KP.stowHost(width)
    return math.floor(width / 2)
end

local BARRIER2 = { kind = "Barrier", builtin = true, ends = true, widths = { 6, 9 }, faces = { "N", "W" },
    health = { [6] = 1500, [9] = 2000 } }
local ROLL2F = { kind = "Garage", ends = false, upper = true, widths = { 3, 4, 6, 9 }, faces = { "N", "W" },
    health = { [3] = 1500, [4] = 1500, [6] = 2000, [9] = 2500 } }
local GATE = { kind = "Gate", ends = true, upper = true, widths = { 6, 9 }, faces = { "N", "W", "S", "E" },
    health = { [6] = 2000, [9] = 2500 } }
local SLIDE1_34 = { kind = "Slide", ends = true, pillar = 5, body = 1.0, story = 1, group = "34", widths = { 3, 4 },
    faces = { "N", "W", "S", "E" }, health = { [3] = 1000, [4] = 1000 } }
local SLIDE1_6 = { kind = "Slide", ends = true, pillar = 5, body = 1.0, story = 1, group = "6", widths = { 6 },
    faces = { "N", "W", "S", "E" }, health = { [6] = 1500 } }
local SLIDE2_34 = { kind = "Slide", ends = true, upper = true, pillar = 5, body = 2.0, story = 2, group = "34", widths = { 3, 4 },
    faces = { "N", "W", "S", "E" }, health = { [3] = 1500, [4] = 1500 } }
local SLIDE2_6 = { kind = "Slide", ends = true, upper = true, pillar = 5, body = 2.0, story = 2, group = "6", widths = { 6 },
    faces = { "N", "W", "S", "E" }, health = { [6] = 2000 } }
KP.MODEL_GATES = {
    MinidoracatKnoxPass_barrier2 = BARRIER2,
    MinidoracatKnoxPass_roll2f_industry = ROLL2F,
    MinidoracatKnoxPass_roll2f_green = ROLL2F,
    MinidoracatKnoxPass_roll2f_white = ROLL2F,
    MinidoracatKnoxPass_gate_a = GATE,
    MinidoracatKnoxPass_gate_b = GATE,
    MinidoracatKnoxPass_gate_c = GATE,
    MinidoracatKnoxPass_gate_d = GATE,
    MinidoracatKnoxPass_gate_e = GATE,
    -- 2026-11-01 上色款（原版油漆色，配方多一罐該色油漆）
    MinidoracatKnoxPass_roll2f_black = ROLL2F,
    MinidoracatKnoxPass_roll2f_grey = ROLL2F,
    MinidoracatKnoxPass_roll2f_brown = ROLL2F,
    MinidoracatKnoxPass_roll2f_red = ROLL2F,
    MinidoracatKnoxPass_roll2f_orange = ROLL2F,
    MinidoracatKnoxPass_roll2f_yellow = ROLL2F,
    MinidoracatKnoxPass_roll2f_lightbrown = ROLL2F,
    MinidoracatKnoxPass_roll2f_pink = ROLL2F,
    MinidoracatKnoxPass_roll2f_purple = ROLL2F,
    MinidoracatKnoxPass_roll2f_blue = ROLL2F,
    MinidoracatKnoxPass_roll2f_lightblue = ROLL2F,
    MinidoracatKnoxPass_roll2f_cyan = ROLL2F,
    MinidoracatKnoxPass_roll2f_turquoise = ROLL2F,
    MinidoracatKnoxPass_gate_ablack = GATE,
    MinidoracatKnoxPass_gate_agrey = GATE,
    MinidoracatKnoxPass_gate_agreen = GATE,
    MinidoracatKnoxPass_gate_awhite = GATE,
    MinidoracatKnoxPass_gate_ared = GATE,
    MinidoracatKnoxPass_gate_aorange = GATE,
    MinidoracatKnoxPass_gate_ayellow = GATE,
    MinidoracatKnoxPass_gate_abrown = GATE,
    MinidoracatKnoxPass_gate_alightbrown = GATE,
    MinidoracatKnoxPass_gate_apink = GATE,
    MinidoracatKnoxPass_gate_apurple = GATE,
    MinidoracatKnoxPass_gate_ablue = GATE,
    MinidoracatKnoxPass_gate_alightblue = GATE,
    MinidoracatKnoxPass_gate_acyan = GATE,
    MinidoracatKnoxPass_gate_aturquoise = GATE,
}

-- 鐵網 A 的上色款（scripts/blender/gate/spec.py SKINS，tileset gate_a<顏色>）：用 A 的模型（spriteModels 換貼圖），所以柱面讀頭
-- （server/ReaderPost.lua）與二樓隱形牆看不看得穿（server/Barrier.lua）都照 A。外觀 → 照哪個外觀。只有兩層樓大門用；
-- 滑動門的柱面讀頭照 def.pillar，看不看得穿直接登在 KP.SEE_THROUGH
KP.GATE_SKIN = {}
for ts in pairs(KP.MODEL_GATES) do
    if string.match(ts, "^MinidoracatKnoxPass_gate_a%l") then KP.GATE_SKIN[ts] = "MinidoracatKnoxPass_gate_a" end
end

-- 看得穿的外觀（車道 tile 帶 doorTrans，build_model_gates.py see_through）：二樓隱形牆也讓視線穿過；上色款查 KP.GATE_SKIN
KP.SEE_THROUGH = { MinidoracatKnoxPass_gate_a = true, MinidoracatKnoxPass_gate_c = true }

-- 木頭外觀：拆除用鐵鎚（KP.dismantleTool）
KP.WOOD_LOOKS = { MinidoracatKnoxPass_gate_d = true, MinidoracatKnoxPass_gate_e = true }

-- 滑動門的 tileset：樓層 × 寬組 × 外觀 × 左右收，MinidoracatKnoxPass_slide<樓層>_<外觀><寬組><l|r>，共 56 個
-- （build_model_gates.py --check 核對）。外觀：a 鐵網、b 鋼板、c 鐵欄杆、d 木板、f 工業黃、g 刺絲、ablack 黑色鐵網；
-- 值 see＝看得穿，wood＝木頭
local SLIDE_LOOKS = { a = "see", b = "", c = "see", d = "wood", f = "see", g = "see", ablack = "see" }
for _, def in ipairs({ SLIDE1_34, SLIDE1_6, SLIDE2_34, SLIDE2_6 }) do
    for look, trait in pairs(SLIDE_LOOKS) do
        for _, side in ipairs({ "l", "r" }) do
            local ts = "MinidoracatKnoxPass_slide" .. def.story .. "_" .. look .. def.group .. side
            KP.MODEL_GATES[ts] = def
            if trait == "see" then KP.SEE_THROUGH[ts] = true end
            if trait == "wood" then KP.WOOD_LOOKS[ts] = true end
        end
    end
end

-- 兩層樓捲門拆除的退料（server/Barrier.lua B.dismantle）：沒有兩端，門片是 IsoDoor、沒有 buildMaterials，改照配方裡建造會記下的
-- 材料（ISBuildingObject.lua:357-371 getAllRecordedConsumedItems：不含 mode:keep 的工具與 DontRecordInput）。寬度 → { [物品] = 數量 }，
-- 拆除時每項退 1..數量。BEGIN／END 之間由 scripts/build_model_gates.py 照兩層樓捲門的配方產生（build_barrier_tiles.py --check 核對），不要手改
-- BEGIN build_model_gates.py ROLL2F_REFUND
KP.ROLL2F_REFUND = {
    [3] = { ["Base.SheetMetal"] = 8, ["Base.MetalPipe"] = 8, ["Base.Hinge"] = 8 },
    [4] = { ["Base.SheetMetal"] = 10, ["Base.MetalPipe"] = 10, ["Base.Hinge"] = 10 },
    [6] = { ["Base.SheetMetal"] = 16, ["Base.MetalPipe"] = 16, ["Base.Hinge"] = 16 },
    [9] = { ["Base.SheetMetal"] = 24, ["Base.MetalPipe"] = 24, ["Base.Hinge"] = 24 },
}
-- END build_model_gates.py ROLL2F_REFUND

-- 二樓隱形牆（build_model_gates.py UPPER_TILESET）：索引＝2×看得穿＋北邊（0 W 邊、1 N 邊、2／3 視線穿過）；不是回 nil
KP.UPPER_WALL_TILESET = "MinidoracatKnoxPass_upperwall"
function KP.upperWall(obj)
    local spr = obj and obj.getSprite and obj:getSprite()
    local name = spr and spr:getName()
    return name and tonumber(string.match(name, "^" .. KP.UPPER_WALL_TILESET .. "_(%d)$")) or nil
end

-- 圍欄（scripts/build_fences.py 產生；32 組＝8 外觀×2 帶刺×2 樓層，組＝外觀序×4＋帶刺×2＋(樓層−1)；
-- 索引＝組×16＋槽；槽 0-4 N 面變體 v0-v4、5-9 W 面變體 v0-v4、10 N 佔位、11 W 佔位、12-15 空）
KP.FENCE_TILESET = "MinidoracatKnoxPass_fence"
KP.FENCE_LOOKS = { "A", "B", "C", "D", "E", "F", "G", "ABlack" }
KP.FENCE_SEE_THROUGH = { A = true, C = true, F = true, G = true, ABlack = true }
KP.FENCE_HEALTH = {
    A = { [1] = 500, [2] = 800 },
    B = { [1] = 700, [2] = 1000 },
    C = { [1] = 600, [2] = 900 },
    D = { [1] = 600, [2] = 900 },
    E = { [1] = 800, [2] = 1100 },
    F = { [1] = 500, [2] = 800 },
    G = { [1] = 500, [2] = 800 },
    ABlack = { [1] = 500, [2] = 800 },
}

-- 物件或 sprite 名稱是不是圍欄：不是回 nil；是回 { look, razor, story, north, variant, placeholder, group }
function KP.fence(objOrName)
    local name = objOrName
    if type(name) ~= "string" then
        local spr = objOrName and objOrName.getSprite and objOrName:getSprite()
        name = spr and spr:getName()
    end
    local n = name and string.match(name, "^" .. KP.FENCE_TILESET .. "_(%d+)$")
    local idx = n and tonumber(n)
    if not idx then return nil end
    local group = math.floor(idx / 16)
    local slot = idx % 16
    local look = KP.FENCE_LOOKS[math.floor(group / 4) + 1]
    if not look or slot > 11 then return nil end
    local rem = group % 4
    local razor = rem >= 2
    local story = (rem % 2) + 1
    if slot <= 9 then
        return { look = look, razor = razor, story = story, north = slot < 5, variant = slot % 5, placeholder = false, group = group }
    end
    return { look = look, razor = razor, story = story, north = slot == 10, variant = nil, placeholder = true, group = group }
end

function KP.fenceSprite(group, north, variant)
    local slot = variant ~= nil and ((north and 0 or 5) + variant) or (north and 10 or 11)
    return KP.FENCE_TILESET .. "_" .. (group * 16 + slot)
end

-- sprite 名稱是哪一扇模型門的哪一格：{ def, tileset, index0（區塊起點）, slot, width, face, fi（方向序，0 起） }；不是模型門回 nil
function KP.modelGateOf(name)
    local ts, n = nil, nil
    if name then ts, n = string.match(name, "^(.+)_(%d+)$") end
    local def = ts and KP.MODEL_GATES[ts]
    if not def then return nil end
    local idx = tonumber(n)
    local block = math.floor(idx / 64)
    local nf = #def.faces
    local width = def.widths[math.floor(block / nf) + 1]
    if not width then return nil end
    local fi = block % nf
    return { def = def, tileset = ts, index0 = block * 64, slot = idx % 64, width = width, face = def.faces[fi + 1], fi = fi }
end

-- 物件是哪一扇模型門的哪一格（同 KP.modelGateOf）；不是模型門回 nil
function KP.modelGate(obj)
    local spr = obj and obj.getSprite and obj:getSprite()
    return KP.modelGateOf(spr and spr:getName())
end

-- 方向 → 車道 1 往車道 L 的方向、真門片相對擺放格的偏移（S／E 的門線在擺放那一列的南邊／那一行的東邊）
local ALONG = { N = { 1, 0 }, S = { 1, 0 }, W = { 0, -1 }, E = { 0, -1 } }
KP.GATE_DOOR = { N = { 0, 0 }, W = { 0, 0 }, S = { 0, 1 }, E = { 1, 0 } }

-- 車道 1 真門片的格 → 兩端的格：A 在車道 1 擺放格往外一格，B 再沿車道方向 L＋1 格
function KP.gateEnds(mg, ax, ay)
    local a, d = ALONG[mg.face], KP.GATE_DOOR[mg.face]
    local x, y = ax - d[1] - a[1], ay - d[2] - a[2]
    return x, y, x + a[1] * (mg.width + 1), y + a[2] * (mg.width + 1)
end

-- 一端（mg.slot 是 A 或 B）的格 → 車道 1 真門片的格
function KP.gateAnchor(mg, x, y)
    local a, d = ALONG[mg.face], KP.GATE_DOOR[mg.face]
    if mg.slot == KP.GATE_SLOT.END_B then x, y = x - a[1] * (mg.width + 1), y - a[2] * (mg.width + 1) end
    return x + a[1] + d[1], y + a[2] + d[2]
end

-- 滑動門收在 A 端那一側（否則 B 端）：往左收的在 N／W 向收過 A 端、S／E 向收過 B 端，往右收的相反
-- （scripts/blender/slide/spec.py stow_at_a）。收的那一端門柱帶機箱，讀頭掛另一端
function KP.stowAtA(mg)
    return (string.sub(mg.tileset, -1) == "l") == (mg.face == "N" or mg.face == "W")
end

-- 車道 1 真門片的格 → 滑動門讀頭掛的那一端的格（門扇關上去的那根門柱）。管理距離除了錨點也量這一端：
-- 人會走到看得見的讀頭旁邊操作，錨點在另一端（server/Server.lua nearGate、client/Window.lua）
function KP.readerEnd(mg, ax, ay)
    local x1, y1, x2, y2 = KP.gateEnds(mg, ax, ay)
    if KP.stowAtA(mg) then return x2, y2 end
    return x1, y1
end

-- 車道 1 真門片的格 → 滑動門收納段第 k 格（k＝1 貼著收的那一端；在擺放的那一列／行）
function KP.stowSpot(mg, ax, ay, k)
    local a = ALONG[mg.face]
    local x1, y1, x2, y2 = KP.gateEnds(mg, ax, ay)
    if KP.stowAtA(mg) then return x1 - a[1] * k, y1 - a[2] * k end
    return x2 + a[1] * k, y2 + a[2] * k
end

-- 滑動門收納段標記物件的格 → 車道 1 真門片的格（KP.stowSpot 第 KP.stowHost 格反推；server/Barrier.lua 載入時認孤兒）
function KP.stowAnchor(mg, x, y)
    local a, d = ALONG[mg.face], KP.GATE_DOOR[mg.face]
    local n = KP.stowAtA(mg) and KP.stowHost(mg.width) + 1 or -(KP.stowHost(mg.width) + mg.width)
    return x + a[1] * n + d[1], y + a[2] * n + d[2]
end

-- 車道 tile 的 DoorWallN／W（關著時車輛的 WallN／WallW 物理形狀 IsoChunk.java:2070-2090、AutoDrive 的 closedDoor）
-- 不寫在 .tiles：從 .tiles 載入會連帶設 sprite.cutN／cutW（IsoWorld.java:940-953），車道變成 cutaway 的外牆，
-- 玩家在閘線附近時車庫門只畫 2D sprite、不畫 3D 臂（IsoGridSquare.java:1304-1305、2286-2294、2377-2379），
-- 開著與動畫中的臂整支看不到（barrier-mp 2026-10-05 實踩）。這裡只補旗標與鍵，不設 cutN／cutW。
-- NeverCutaway：B42 的 FBO 不看 cut 旗標、任何車庫門鏈都算牆（FBORenderCutaways.java:1259,1303），門線貼著建築的房間時
-- 照樣被切；帶這個旗標的物件被切時改走一般門的路，畫 0.4 半透明模型（FBORenderCell.java:2577-2580；issue #4）
local function doorWall(name, edge)
    local spr = getSprite(name)
    if not spr then return end
    local props = spr:getProperties()
    props:set(IsoFlagType["DoorWall" .. edge])
    props:set("DoorWall" .. edge, "", false)
    props:set(IsoFlagType.NeverCutaway)
end
Events.OnLoadedTileDefinitions.Add(function()
    for _, base in ipairs({ 0, 8, KP.BARRIER_MIRROR, KP.BARRIER_MIRROR + 8 }) do   -- N／W 與轉 180° 的 S／E，關與開
        for i = 0, 5 do doorWall(KP.BARRIER_TILESET .. "_" .. (base + i), i < 3 and "N" or "W") end
    end
    for ts, def in pairs(KP.MODEL_GATES) do
        local nf = #def.faces
        for b = 0, #def.widths * nf - 1 do
            local face = def.faces[b % nf + 1]
            for _, slot in ipairs({ 0, 1, 2, 8, 9, 10 }) do
                doorWall(ts .. "_" .. (b * 64 + slot), (face == "N" or face == "S") and "N" or "W")
            end
        end
    end
end)

-- 種類：單臂與雙桿閘門是 "Barrier"，其他模型門照定義；都不是回 nil（Gates.lua 的 kind，管理視窗的種類名稱）
function KP.gateKind(obj)
    if KP.barrierIndex(obj) then return "Barrier" end
    local mg = KP.modelGate(obj)
    return mg and mg.def.kind
end

function KP.isBarrier(obj)
    return KP.gateKind(obj) == "Barrier"
end

-- 整座一起移除的兩端：單臂閘門的機箱、模型門兩端的機箱或門柱
function KP.isGateEnd(obj)
    local i = KP.barrierIndex(obj)
    if i then return i == 6 or i == 7 or i == KP.BARRIER_MIRROR + 6 or i == KP.BARRIER_MIRROR + 7 end
    local mg = KP.modelGate(obj)
    return mg ~= nil and mg.def.ends and (mg.slot == KP.GATE_SLOT.END_A or mg.slot == KP.GATE_SLOT.END_B)
end

-- 門柱上的讀頭模型（scripts/build_barrier_tiles.py 的第 2 個 tileset）：索引＝顏色×8＋變體（變體 0-3 見 server/ReaderPost.lua R.spot）
KP.READER_POST_TILESET = "MinidoracatKnoxPass_reader"
KP.READER_POST_STRIDE = 8

-- 物件是哪張讀頭模型 tile：回傳 tile 索引（顏色×8＋變體），不是回 nil
function KP.readerPostIndex(obj)
    local spr = obj and obj.getSprite and obj:getSprite()
    local name = spr and spr:getName()
    if not name then return nil end
    local n = string.match(name, "^" .. KP.READER_POST_TILESET .. "_(%d+)$")
    return n and tonumber(n) or nil
end

-- 兩層樓大門與滑動門的讀頭掛在門柱的柱面（門柱 0.34-0.60 格厚，門柱讀頭會埋進去；scripts/build_model_gates.py）：
-- 索引＝顏色×32＋外觀×4＋方向序（外觀照 KP.GATE_LOOKS，後面接滑動門那一款，共 READER_PILLAR_LOOKS 款；方向 N W S E）
KP.READER_PILLAR_TILESET = "MinidoracatKnoxPass_readerpillar"
KP.READER_PILLAR_STRIDE = 32
KP.READER_PILLAR_LOOKS = 6
KP.GATE_LOOKS = { "MinidoracatKnoxPass_gate_a", "MinidoracatKnoxPass_gate_b", "MinidoracatKnoxPass_gate_c", "MinidoracatKnoxPass_gate_d", "MinidoracatKnoxPass_gate_e" }

-- 讀頭模型的代碼＝顏色×64＋變體：變體 0-3 門柱讀頭（READER_POST），8 起柱面讀頭（8＋外觀×4＋方向序）；不是讀頭模型回 nil
function KP.readerCode(obj)
    local spr = obj and obj.getSprite and obj:getSprite()
    local name = spr and spr:getName()
    if not name then return nil end
    local n = tonumber(string.match(name, "^" .. KP.READER_POST_TILESET .. "_(%d+)$"))
    if n then return math.floor(n / KP.READER_POST_STRIDE) * 64 + n % KP.READER_POST_STRIDE end
    n = tonumber(string.match(name, "^" .. KP.READER_PILLAR_TILESET .. "_(%d+)$"))
    if n then return math.floor(n / KP.READER_PILLAR_STRIDE) * 64 + 8 + n % KP.READER_PILLAR_STRIDE end
    return nil
end

function KP.readerTileName(code)
    local c, v = math.floor(code / 64), code % 64
    if v < 8 then return KP.READER_POST_TILESET .. "_" .. (c * KP.READER_POST_STRIDE + v) end
    return KP.READER_PILLAR_TILESET .. "_" .. (c * KP.READER_PILLAR_STRIDE + v - 8)
end

function KP.log(msg)
    print("[MinidoracatKnoxPassFor42] " .. tostring(msg))
end

-- CloseDelay 預設 2 秒（2026-10-07 使用者決定，原本 5）：現在從整台車通過門口那一刻起算，見 Sensor.lua
local DEFAULTS = {
    ReadRange = 8, ReadRangeMin = 2, ReadRangeMax = 30, LeadSeconds = 2.0, AutoDriveAhead = 150,
    CloseDelay = 2, CloseDelayMin = 0, CloseDelayMax = 30, RequirePower = true,
    TagDrainPercent = 100, BatteryDrainPercent = 100, AllowCraft = true, SpawnLoot = true, OutsideSafehouse = 1, Indestructible = false, FenceIndestructible = false,
    WatchSensing = true, WatchRange = 3,
}

function KP.sandbox(key)
    local page = SandboxVars and SandboxVars[KP.MODULE]
    local value = page and page[key]
    if value == nil then return DEFAULTS[key] end
    return value
end

-- ── 每扇門的設定（擁有者在管理視窗改，伺服器 Server.lua H.settings）─────────────
-- name＝"ReadRange" 或 "CloseDelay"：沙盒的 <name>Min～<name>Max（服主填反也照樣用）
function KP.settingBounds(name)
    local lo, hi = tonumber(KP.sandbox(name .. "Min")) or 0, tonumber(KP.sandbox(name .. "Max")) or 0
    if lo > hi then lo, hi = hi, lo end
    return lo, hi
end

function KP.clampSetting(name, v)
    local lo, hi = KP.settingBounds(name)
    return math.max(lo, math.min(hi, v))
end

-- 這扇門的生效值：擁有者設的值，沒設就用沙盒預設，一律再夾一次（服主之後縮小範圍，舊值照新範圍用）
function KP.gateRange(rec)
    return KP.clampSetting("ReadRange", tonumber(rec.range) or tonumber(KP.sandbox("ReadRange")) or 8)
end

function KP.gateDelay(rec)
    return KP.clampSetting("CloseDelay", tonumber(rec.closeDelay) or tonumber(KP.sandbox("CloseDelay")) or 2)
end

-- 這扇門打不壞：沙盒對所有大門開，或管理員替這扇門開（rec.indestructible，Server.lua H.settings）。
-- 做法與範圍在 Sensor.lua「不會被破壞」段
function KP.gateIndestructible(rec)
    return KP.sandbox("Indestructible") == true or rec.indestructible == true
end

-- 配方 OnTest（recipes_knoxpass.txt）：引擎對每個候選輸入呼叫，全部 false 時配方無法執行
function KP.canCraft()
    return KP.sandbox("AllowCraft") == true
end

-- 同一批配方的 OnAddToMenu：服主關掉製作時不列出。只靠 OnTest 的話，合成視窗連材料都不放進輸入，
-- 每格顯示 0、只寫「缺少必需物品」，玩家以為缺材料（2026-10-19 玩家回報；家族 pitfalls.md「CraftRecipe」）。
-- 引擎經 callLuaBool 只用全域名稱查（LuaManager.java:5772-5773），所以是全域函式；
-- 原版清單與圖示兩種排法都問它（ISRecipeScrollingListBox.lua:344-348、ISTiledIconPanel.lua:193-197）
function MinidoracatKnoxPass_recipeShown()
    return KP.canCraft()
end

-- Neat Crafting（Workshop 3502080466）自己畫清單、不問 OnAddToMenu，每條清單路徑都經 NC_FilterBar:shouldIncludeRecipe
-- （1.7.7 的 NC_FilterBar.lua:351、562、608、630）：本 MOD 的配方（OnAddToMenu 是 MinidoracatKnoxPass_ 開頭的全域函式，
-- 感應模組的在 Watch.lua）由這裡代問。它是 client 檔、比本檔晚載入，所以遊戲開始才包（同 PackThrow Recipes.lua）
function KP.wrapNeatCrafting()
    local F = NC_FilterBar
    if type(F) ~= "table" or type(F.shouldIncludeRecipe) ~= "function" or F.knoxPassFilter then return false end
    local orig = F.shouldIncludeRecipe
    F.shouldIncludeRecipe = function(self, recipe)
        local hook = recipe ~= nil and recipe:getOnAddToMenu()
        local shown = type(hook) == "string" and string.find(hook, "MinidoracatKnoxPass_", 1, true) == 1 and _G[hook]
        if type(shown) == "function" and not shown() then return false end
        return orig(self, recipe)
    end
    F.knoxPassFilter = true
    return true
end
Events.OnGameStart.Add(KP.wrapNeatCrafting)

function KP.isInt(v)
    return type(v) == "number" and v == v and v == math.floor(v) and v > -2147483649 and v < 2147483648
end

-- ── 外殼顏色 ────────────────────────────────────────────────────────────
-- 順序就是顏色索引 0-6（帳本 rec.color、門柱 tile 顏色×8＋變體）；米白是原本的物品，type 不帶後綴。
-- 換色用原版油漆一格＋油漆刷（Server.lua H.recolor／recolorReader）；各色配方用同一罐油漆（scripts/gen_colors.py 照這張表產生）；
-- 搜刮生成後隨機換色（server/Items/MinidoracatKnoxPass_Distributions.lua）
KP.COLORS = {
    { id = "Cream", suffix = "", paint = "Base.PaintWhite" },
    { id = "Black", suffix = "_Black", paint = "Base.PaintBlack" },
    { id = "Graphite", suffix = "_Graphite", paint = "Base.PaintGrey" },
    { id = "Olive", suffix = "_Olive", paint = "Base.PaintGreen" },
    { id = "Navy", suffix = "_Navy", paint = "Base.PaintBlue" },
    { id = "Orange", suffix = "_Orange", paint = "Base.PaintOrange" },
    { id = "Red", suffix = "_Red", paint = "Base.PaintRed" },
}
local TAG_COLOR, READER_COLOR = {}, {}   -- 物品 fullType → 顏色索引
for i, c in ipairs(KP.COLORS) do
    TAG_COLOR[KP.TAG_TYPE .. c.suffix] = i - 1
    READER_COLOR[KP.READER_TYPE .. c.suffix] = i - 1
end

-- 感應盒或讀頭的顏色索引；其他物品回 nil
function KP.colorOf(item)
    if not item then return nil end
    local t = item:getFullType()
    return TAG_COLOR[t] or READER_COLOR[t]
end

-- 合法顏色索引（client 送來的值也用這個驗）
function KP.isColor(c)
    return KP.isInt(c) and c >= 0 and c < #KP.COLORS
end

-- 同一種物品換成顏色 c 的 fullType（base＝KP.TAG_TYPE 或 KP.READER_TYPE）
function KP.colorType(base, c)
    return base .. KP.COLORS[c + 1].suffix
end

-- 換成顏色 c 要用的原版油漆（身上含背包、至少一格）與油漆刷（tag base:paintbrush）：原版刷油漆同款查法
-- （ISPaintCursor.lua:227 getFirstTagRecurse(ItemTag.PAINTBRUSH)、getFirstTypeRecurse(paintType)），多跳過 0 格的罐子
-- （getFirstTypeEvalRecurse，ItemContainer.java:1617）。回傳油漆；缺什麼回 nil, 原因代碼（NoBrush／NoPaint）。
-- 伺服器重驗與 client 選單共用
local function hasUse(item) return item:getCurrentUses() >= 1 end
function KP.paintFor(player, c)
    local inv = player:getInventory()
    if not inv:getFirstTagRecurse(ItemTag.PAINTBRUSH) then return nil, "NoBrush" end
    local paint = inv:getFirstTypeEvalRecurse(KP.COLORS[c + 1].paint, hasUse)
    if not paint then return nil, "NoPaint" end
    return paint
end

-- ── 感應盒 ──────────────────────────────────────────────────────────────

function KP.isTag(item)
    return item ~= nil and TAG_COLOR[item:getFullType()] ~= nil
end

function KP.isReader(item)
    return item ~= nil and READER_COLOR[item:getFullType()] ~= nil
end

-- 顯示用序號：由伺服器分配的物品 ID 換算。憑證本身是物品 ID，不是這個字串
function KP.serial(id)
    local n = math.floor(math.abs(id)) % 1000000
    return string.format("KP %04d-%02d", math.floor(n / 100), n % 100)
end

-- DrainableComboItem：getCurrentUsesFloat／setCurrentUsesFloat（DrainableComboItem.java:83-90），
-- 設定值會量化到 UseDelta 一格（0.001，items_knoxpass.txt），所以每次變動至少要一格
function KP.charge(item)
    return item:getCurrentUsesFloat()
end

function KP.setCharge(item, value)
    item:setCurrentUsesFloat(math.max(0, math.min(1, value)))
end

function KP.drainScale()
    return (tonumber(KP.sandbox("TagDrainPercent")) or 100) / 100
end

-- 車上裝著的感應盒（物品類型正確才算），回傳 item, part
function KP.vehicleTag(vehicle)
    local part = vehicle and vehicle:getPartById(KP.PART_ID)
    local item = part and part:getInventoryItem()
    if KP.isTag(item) then return item, part end
    return nil, part
end

-- ── 供電 ────────────────────────────────────────────────────────────────

-- 發電機（haveElectricity，IsoGridSquare.java:9654）或電網（hasGridPower，:11756）都算。
-- 刻意不照原版室外電器要求 getRoom()（ISWorldObjectContextMenu.lua:460-461）：大門在室外，照原版就永遠吃不到電網
function KP.squarePowered(sq)
    return sq ~= nil and (sq:haveElectricity() or sq:hasGridPower())
end

-- 讀頭的汽車電瓶（使用者 2026-11-12，B站玩家：大門離房子遠，要專門開一台發電機）：能管理這扇門的人把原版汽車電瓶裝進讀頭
-- （Server.lua H.battery），帳本記 rec.battery = { type, uses（0..1，同 getCurrentUsesFloat）, cond }，物品本身不留。
-- 門沒有電網、發電機時每開一次扣 KP.batteryCost()（Sensor.lua S.open）；放著不耗電、在讀頭上不充電，取下來用原版方法充。
-- 沒有計時器：只在開門那一刻算
local BATTERIES = { ["Base.CarBattery1"] = true, ["Base.CarBattery2"] = true, ["Base.CarBattery3"] = true }   -- drainable.txt:2349-2404

function KP.isCarBattery(item)
    return item ~= nil and BATTERIES[item:getFullType()] == true
end

-- 電瓶物品的電量（0..1），對齊到它自己的一格（UseDelta 0.00001）：getCurrentUsesFloat 是 float 相乘（DrainableComboItem.java:90-92），
-- 10% 讀到 0.0999999…，不對齊的話「還能開幾次」算成 19；0.5% 的整數倍裡有 119 個這樣少一次
function KP.batteryUses(item)
    return math.floor(item:getCurrentUsesFloat() * 100000 + 0.5) / 100000
end

function KP.batteryCost()
    return KP.BATTERY_PER_OPEN * (tonumber(KP.sandbox("BatteryDrainPercent")) or 100) / 100
end

-- 夠開一次門（耗電倍率 0 時有電就算）；1e-6 吸收連扣 200 次的浮點誤差
function KP.batteryReady(rec)
    local b = rec.battery
    return b ~= nil and b.uses > 1e-6 and b.uses + 1e-6 >= KP.batteryCost()
end

-- 錨點標記 KP.MARKER_BATTERY 該有的值
function KP.batteryMark(rec)
    if rec and rec.battery then return KP.batteryReady(rec) end
    return nil
end

-- 照帳本做回一顆電瓶（取下、拆讀頭、門沒了時用；原版收音機拆電池也是重建：DeviceData.java:303-316）
function KP.makeBattery(b)
    local item = instanceItem(b.type)   -- LuaManager.java:5636-5638
    if not item then return nil end
    item:setCurrentUsesFloat(b.uses)
    item:setCondition(b.cond)
    return item
end

-- ── 玩家 ────────────────────────────────────────────────────────────────

-- server 走在線清單；SP 的 getOnlinePlayers 回空清單（LuaManager.java:4470-4480），改走本機玩家
function KP.eachPlayer(fn)
    if isServer() then
        local list = getOnlinePlayers()
        for i = 0, list:size() - 1 do fn(list:get(i)) end
    else
        for i = 0, getNumActivePlayers() - 1 do
            local p = getSpecificPlayer(i)
            if p then fn(p) end
        end
    end
end

-- 站在 (x,y,z) 那格的 range 格內、同一層
function KP.near(player, x, y, z, range)
    return player ~= nil and math.floor(player:getZ()) == z
        and math.abs(player:getX() - (x + 0.5)) <= range + 0.5
        and math.abs(player:getY() - (y + 0.5)) <= range + 0.5
end

-- 伺服器端身分（家族 conventions「玩家身分」的最小版）：分割畫面第 2–4 位和主玩家共用 SteamID、無從驗證→nil；
-- Steam 伺服器另回 SteamID 數值，只拿來和安裝讀頭時記下的值比對（數值會捨入到 16 的倍數，仍足以擋冒名）。
-- SP 沒有擁有權問題，回本機名字
function KP.principal(player)
    if not player then return nil end
    local name = player:getUsername()
    if type(name) ~= "string" or name == "" then return nil end
    if not isServer() then return name, nil end
    if player:getPlayerNum() ~= 0 then return nil end
    local sid = nil
    if getSteamModeActive and getSteamModeActive() then sid = player:getSteamID() end
    return name, sid
end

-- 能管理別人讀頭的角色：能管理安全屋（CanSetupSafehouses；42.21 預設 moderator、admin，Roles.java:446-475），
-- 同原版安全屋加人介面的判斷（ISSafehouseAddPlayerUI.lua:150）。伺服器 canManage 與客戶端右鍵選單共用；
-- SP 沒有擁有權，由呼叫端處理（Capability 已曝露，LuaManager.java:2468；IsoPlayer.getRole 可能為 nil）
function KP.hasAdminRole(player)
    if not player or not Capability then return false end
    local ok, yes = pcall(function()
        local role = player:getRole()
        return role ~= nil and role:hasCapability(Capability.CanSetupSafehouses)
    end)
    return ok and yes == true
end

-- name 是 owner 現在所在陣營的領袖或成員（Faction.getPlayerFaction(String)、isOwner／isMember，Faction.java:123-138、:150-160）。
-- 原版陣營以名字判定；伺服器的共同管理者、分享給陣營與客戶端選單共用
function KP.inFactionOf(owner, name)
    local f = owner and name and Faction.getPlayerFaction(owner)
    return f ~= nil and (f:isOwner(name) or f:isMember(name))
end

-- 安全屋 key＝原生 SafeHouse:getOwner()（SafeHouse.java:656）：原版是屋主帳號，家族 Safehouse 是服務帳號 @MSH:<編號>，
-- 同一個 owner 的每一塊範圍算同一間（家族 Safehouse 的多塊共用標記與名單）。a、b 都在同一塊的名單上才算
-- （屋主或成員，playerAllowed(String)：SafeHouse.java:288-290，不含能進安全屋的角色例外）。伺服器的共同管理者與客戶端選單共用；
-- 原生清單（SafeHouse.java:652）客戶端也有，登入時整份送來
function KP.sharesHouse(key, a, b)
    if type(key) ~= "string" or type(a) ~= "string" or type(b) ~= "string" then return false end
    local list = SafeHouse.getSafehouseList()
    for i = 0, list:size() - 1 do
        local sh = list:get(i)
        if sh:getOwner() == key and sh:playerAllowed(a) and sh:playerAllowed(b) then return true end
    end
    return false
end

-- sq 在 name 自己的安全屋裡（屋主或成員）：SafeHouse.getSafeHouse(square)（SafeHouse.java:157→:201-222）、
-- playerAllowed(String)（:288-290，只看名字，不含「能進安全屋」的角色例外）。沙盒「安全屋外的讀頭」用
function KP.inOwnSafehouse(sq, name)
    local sh = sq and name and SafeHouse.getSafeHouse(sq)
    return sh ~= nil and sh:playerAllowed(name)
end

-- 沙盒「安全屋外的讀頭」：1 不限制、2 不能上鎖、3 不能安裝（也不能上鎖）。門要在讀頭擁有者的安全屋裡才不受限。
-- 只在多人模式有作用（SP 沒有安全屋可申請，也沒有別人的門）
local function outsideRule()
    if not (isServer() or isClient()) then return 1 end
    return tonumber(KP.sandbox("OutsideSafehouse")) or 1
end

function KP.lockAllowedAt(sq, owner)
    return outsideRule() < 2 or KP.inOwnSafehouse(sq, owner)
end

function KP.installAllowedAt(sq, name)
    return outsideRule() < 3 or KP.inOwnSafehouse(sq, name)
end

-- 身上（含背包）沒壞的螺絲起子（ISWorldObjectContextMenu.lua:1368 同款）：裝拆讀頭的伺服器重驗與客戶端選單共用
local function notBroken(item) return not item:isBroken() end
function KP.screwdriverOf(player)
    return player:getInventory():getFirstTagEvalRecurse(ItemTag.SCREWDRIVER, notBroken)
end

-- 拆除整座本 MOD 蓋的門要的工具（Server.lua H.dismantle 重驗，Client.lua 選單與計時動作共用；使用者 2026-11-09 核准的計畫）：
-- 閘門（單臂、雙桿）螺絲起子；牧場木門 D、中世紀厚木門 E 沒壞的鐵鎚（tag base:hammer）；其他（金屬大門、兩層樓捲門）焊槍
-- （至少一格，ISMoveableSpriteProps.lua:4-6 同款）＋焊接面罩（tag base:weldingmask），同原版金屬拆解（ISMoveableDefinitions.lua:446
-- MetalPlates），拆完扣焊槍一格（ISMoveableSpriteProps.lua:3787-3789）。obj＝那一端或門片。回傳工具（焊槍時第二個是面罩），缺工具回 nil, 原因代碼
-- 木頭外觀（KP.WOOD_LOOKS：兩層樓大門 D、E 與滑動門木板款）
function KP.dismantleTool(player, obj)
    local inv = player:getInventory()
    if KP.isBarrier(obj) then
        local t = KP.screwdriverOf(player)
        if t then return t end
        return nil, "NeedScrewdriver"
    end
    local mg = KP.modelGate(obj)
    if mg and KP.WOOD_LOOKS[mg.tileset] then
        local t = inv:getFirstTagEvalRecurse(ItemTag.HAMMER, notBroken)
        if t then return t end
        return nil, "NeedHammer"
    end
    local torch, mask = inv:getFirstTypeEvalRecurse("Base.BlowTorch", hasUse), inv:getFirstTagRecurse(ItemTag.WELDING_MASK)
    if torch and mask then return torch, mask end
    return nil, "NeedTorch"
end

-- ── 幾何 ────────────────────────────────────────────────────────────────

-- 點 (px,py) 到線段 (ax,ay)-(bx,by) 的距離平方，和點指向最近點的向量（手錶感應用來看是不是走向門線）
function KP.segDistSq(px, py, ax, ay, bx, by)
    local dx, dy = bx - ax, by - ay
    local len2 = dx * dx + dy * dy
    local t = 0
    if len2 > 0 then
        t = ((px - ax) * dx + (py - ay) * dy) / len2
        if t < 0 then t = 0 elseif t > 1 then t = 1 end
    end
    local ex, ey = ax + t * dx - px, ay + t * dy - py
    return ex * ex + ey * ey, ex, ey
end
