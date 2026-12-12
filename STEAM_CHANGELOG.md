[h1]Minidoracat Knox Pass for B42 42.22.2-0.15.0[/h1]
[i]2026-12-12[/i]

[b]English summary[/b]
[list]
[*] Redesigned management window with four tabs (Nearby, Registered, Gate Settings, Access), full-row selection, a top Open/Close Gate button, and co-managers built into Access.
[*] Buildable gates and fences moved to "Knox Pass Gates" (203) and "Knox Pass Fences" (32) in the build menu; gate names now put width and opening side first.
[*] Removing a reader or dismantling a gate now asks for confirmation with the registration count and aborts if registrations change before completion.
[*] Reordered the gate right-click menu (Open/Close and Manage first, Remove/Dismantle last), renamed the lock to "Knox Pass Lock", and color-coded notifications with result titles.
[*] Fixes: blocks registering a swapped tag, shows messages when you can't reach a gate, stops counting trailers/wrecks as untagged cars, keeps gates next to buildings from vanishing (now see-through), and corrects the tag charging description.
[/list]

[h3]✨ 新增[/h3]
[list]
[*] [b]拆除前先確認[/b]：拆下讀頭、拆除整座閘門或大門前跳出確認框，寫明會清除幾項登記、共同管理者與設定；確認到完成之間若登記數變動（或無讀頭大門期間裝了讀頭），會中止並請重新確認。
[*] [b]附近清單說明原因[/b]：管理視窗「附近」頁空著時會說明原因（有沒裝感應盒的車、都已登記，或 15 格內沒車沒模組），並加上「重新整理」按鈕。
[*] [b]安裝與物品說明補下一步[/b]：裝好讀頭的通知與感應盒、讀頭物品說明，現在都直接寫出下一步怎麼做。
[/list]

[h3]🔄 變更[/h3]
[list]
[*] [b]管理視窗改為四分頁[/b]：分為「附近」「已登記」「開關設定」「權限」，預設靠右且固定高度；上方兩行顯示狀態與身分，右側可直接按「開門／關門」。
[list]
[*] 共同管理者併入「權限」頁，不再另開視窗；共同管理者在此頁看得到唯讀版。
[*] 清單改整列點選（不再畫勾選框）；尚未登記且附近有可登記項目時，開窗自動切到「附近」頁。
[/list]
[*] [b]建造選單新增專屬分類[/b]：自建大門（203 項）移到「Knox Pass 大門」、圍欄（32 項）移到「Knox Pass 圍欄」，搜尋照樣可用；門名改為先寫種類、寬度與收向，括號只留外觀（例「車庫捲門 3 格寬（工業白）」）。
[*] [b]右鍵選單重排與門鎖改稱[/b]：開關門與管理讀頭排最前、拆除排最後；門鎖改稱「啟用／停用 Knox Pass 門鎖」，管理視窗「權限」頁旁註這扇門原本的鑰匙仍然能開。
[*] [b]用詞微調[/b]：「上次通過」改稱「上次觸發」；關門延遲改說明整台車通過門口（或離開範圍）後開始計時；不支援開關速度或算室內的門改用文字說明。
[*] [b]通知改用顏色與結果標題[/b]：改以結果當標題，並用邊框區分一般（灰）、提醒（橘）與失敗（紅）；登記到閃燈門時通知也會提醒閃大燈按鍵。
[/list]

[h3]🔧 修正[/h3]
[list]
[*] [b]換盒不再誤登記[/b]：選取車輛到按下登記之間，車上的感應盒若被換掉，不再登記到新盒，會提示重新整理後再登記。
[*] [b]走不到門邊或條件不足會提示[/b]：裝拆讀頭、裝取電瓶、重新上色或拆除大門時，走不到門邊、門不在或缺少工具不再沒反應，改提示原因；管理視窗「拆下讀頭」按鈕缺螺絲起子時會停用並提示。
[*] [b]附近頁不再把拖車與殘骸算成沒裝感應盒[/b]：只計算裝得了感應盒、且車心在 15 格內的車，腳踏車、拖車與殘骸不再計入。
[*] [b]大門靠著建築時不再整扇消失[/b]：走到建築旁或站在房間裡時，遊戲會切開擋住角色的牆；貼著房間的兩層樓捲門、兩層樓大門、閘門與滑動門以前會跟著整扇不見（門其實關著），現在改成和原版車庫門一樣畫成半透明。
[*] [b]更正感應盒充電說明[/b]：物品說明與沙盒提示改為正確條件：裝在車上、車用電瓶高於 10%，且有人坐駕駛座、引擎運轉或打開維修面板時會充電（只有乘客不算）。
[/list]
