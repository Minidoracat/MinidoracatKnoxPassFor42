[h1]Minidoracat Knox Pass for B42 42.22.2-0.13.5[/h1]
[i]2026-12-04[/i]

[b]English summary[/b]
[list]
[*] Fix: on a locked door someone had opened with its key, turning the Knox Pass lock off or removing the reader could lose its original key lock. It now goes back to the lock it had before.
[*] Fix: turning the lock off while the door was open could leave the door locked after it closed. Once closed, it now goes back to how it was before the Knox Pass lock was turned on.
[*] Fix: barriers and roll-up doors set to Indestructible sometimes came back at half durability when the setting was turned off. They no longer do.
[*] Fix: when the reader side of a double door or garage door was removed or destroyed, the pieces left behind stayed locked. They now go back to how they were before the Knox Pass lock was turned on.
[*] Fix: doors still locked after their reader was removed in an earlier version unlock within a few seconds once a reader is installed on them again (except doors you built yourself from the vanilla build menu).
[*] Fix: after a server crash or a game that did not close normally, a door's lock could disagree with its Knox Pass lock setting. They now match again after restarting (except doors you built yourself from the vanilla build menu).
[*] Fix: very wide gates that were only partly loaded opened, closed or locked just the loaded pieces. They now wait until the whole gate is loaded.
[*] Fix: after a gate added by another mod failed while its lock was being changed, its lock could disagree with the setting. It now retries with the original lock.
[*] Stronger server-side checks for gate locks, readers and durability.
[*] Change: on player-built doors with the Knox Pass lock on, turning it off or removing the reader while Knox Pass holds the door open no longer brings the key lock back. Lock it again with your own key.
[*] Change: if a gate that was locked can't close because its doorway is blocked, clear the doorway before removing the reader. Before, the reader came off and the original lock was never put back.
[/list]

[h3]🔧 修正[/h3]
[list]
[*] [b]用鑰匙開過的上鎖門，關掉 Knox Pass 門鎖或拆讀頭後，原本的鑰匙鎖不見[/b]：現在會照開 Knox Pass 門鎖前的鎖還原。
[*] [b]門開著時關掉門鎖，門關上後仍然鎖著[/b]：現在關上後會回到開 Knox Pass 門鎖前的樣子。
[*] [b]開了「不會被破壞」的閘門與捲門，關掉後耐久有時只剩一半[/b]：現在不會了。
[*] [b]雙開門或車庫門拆掉、打壞有讀頭的那一側後，留下的門片仍然鎖著[/b]：現在會解開，回到開 Knox Pass 門鎖前的樣子。
[*] [b]之前的版本拆掉讀頭後仍然鎖著的門[/b]：在同一扇門上再裝一次讀頭，幾秒內就會解開（用原版建造選單自己蓋的門除外）。
[*] [b]伺服器當機或遊戲沒有正常結束後，門上的鎖和 Knox Pass 門鎖的開關對不上[/b]：重開後會自動對上（用原版建造選單自己蓋的門除外）。
[*] [b]很寬的大門只有一部分在載入範圍內時，只開關或鎖上載入的那幾片[/b]：現在等整扇門載入後才動作。
[*] [b]其他 MOD 接入的門在改鎖時出錯後，門鎖可能和設定對不上[/b]：現在會照原本的鎖重試。
[*] 強化了伺服器判斷門鎖、讀頭與耐久時的驗證。
[/list]

[h3]🔄 變更[/h3]
[list]
[*] [b]自己蓋的門（原版建造選單的門）開了 Knox Pass 門鎖時，關掉門鎖或拆讀頭後不再鎖回鑰匙鎖[/b]：以前 Knox Pass 正開著門時這樣做，關好後會鎖回原本的鑰匙鎖，門關著時做卻不會；現在兩種都不鎖回，要上鎖請用自己的鑰匙再鎖一次。
[*] [b]門口被擋住、門關不上時，原本有上鎖的門要先清開門口才能拆讀頭[/b]：以前會照拆，門留在開著、原本的鎖不會再鎖回。
[/list]
