[h1]Minidoracat Knox Pass for B42 42.22.2-0.13.5[/h1]
[i]2026-12-04[/i]

[b]English summary[/b]
[list]
[*] Fix: on a locked door someone had opened with its key, turning the Knox Pass lock off or removing the reader could lose its original key lock. It now goes back to the lock it had before.
[*] Fix: turning the lock off while the door was open could leave the door locked after it closed. Once closed, it now goes back to how it was before the Knox Pass lock was turned on.
[*] Fix: barriers and roll-up doors set to Indestructible sometimes came back at half durability when the setting was turned off. They no longer do.
[*] Stronger server-side checks for gate locks, readers and durability.
[*] Change: on player-built doors with the Knox Pass lock on, turning it off or removing the reader while Knox Pass holds the door open no longer brings the key lock back. Lock it again with your own key.
[/list]

[h3]🔧 修正[/h3]
[list]
[*] [b]用鑰匙開過的上鎖門，關掉 Knox Pass 門鎖或拆讀頭後，原本的鑰匙鎖不見[/b]：現在會照開 Knox Pass 門鎖前的鎖還原。
[*] [b]門開著時關掉門鎖，門關上後仍然鎖著[/b]：現在關上後會回到開 Knox Pass 門鎖前的樣子。
[*] [b]開了「不會被破壞」的閘門與捲門，關掉後耐久有時只剩一半[/b]：現在不會了。
[*] 強化了伺服器判斷門鎖、讀頭與耐久時的驗證。
[/list]

[h3]🔄 變更[/h3]
[list]
[*] [b]自己蓋的門（原版建造選單的門）開了 Knox Pass 門鎖時，關掉門鎖或拆讀頭後不再鎖回鑰匙鎖[/b]：以前 Knox Pass 正開著門時這樣做，關好後會鎖回原本的鑰匙鎖，門關著時做卻不會；現在兩種都不鎖回，要上鎖請用自己的鑰匙再鎖一次。
[/list]
