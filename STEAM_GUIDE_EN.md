<!-- 指南網址：https://steamcommunity.com/sharedfiles/filedetails/?id=3817842691 -->
<!-- Steam guide source (English): the full reference for this mod; the Workshop description only summarizes. Format and sync: pz-family-docs/release.md「完整說明：Steam 指南」 -->
<!-- 標題：📖 Knox Pass Mod Guide: Tags, Readers & Hands-free Gates -->
<!-- 摘要：Illustrated guide to the Minidoracat Knox Pass mod: the Vehicle Tag, the Gate Reader, co-managers, the Map Watch sensor module, shell colors, boom barriers and gates you build, fences, hands-free opening and closing, the gate lock and opening on foot, how to get them, plus server settings and FAQ. -->
=== 🚀 Quick start
[b]繁體中文版：[/b][url=https://steamcommunity.com/sharedfiles/filedetails/?id=3817842603]感應大門 MOD 完整說明[/url]

The mod on Steam Workshop:
https://steamcommunity.com/sharedfiles/filedetails/?id=3814684002

Knox Pass lets you drive home without getting out: put a tag in the car and a reader on the gate, and registered cars open the gate as they drive up, then it closes behind them.
[olist]
[*] [b]Get them[/b]: a Vehicle Tag and a Gate Reader, crafted or looted (see "Getting them").
[*] [b]Install the tag[/b]: open the vehicle mechanics panel and install the tag under "Knox Pass"; you need the car key or an unlocked door.
[*] [b]Install the reader[/b]: with the reader and a screwdriver, right-click the gate → Knox Pass → "Install Knox Pass reader".
[*] [b]Register the car[/b]: park next to the gate, right-click → Knox Pass → "Manage reader", click the car's row on the "Nearby" tab and press "Register".
[/olist]
=== 🧰 Vehicle Tag
{{img:07-mechanics-tag-en.jpg}}
[list]
[*] [b]A real vehicle part[/b]: every car with a battery has the slot, vanilla and modded alike; bicycles and vanilla trailers don't. Modded trailers with a battery have it too, but only the tag in the car you drive opens gates.
[*] [b]Installing[/b]: install or remove it from the "Knox Pass" category of the mechanics panel. No tools or skills needed.
[*] [b]Theft-proof[/b]: you need the car key or an unlocked door, so nobody can steal it from a locked car.
[/list]
[h3]Battery[/h3]
[list]
[*] [b]Built-in battery[/b]: recharges slowly while installed when the car battery is above 10% and someone is in the driver's seat, the engine is running, or the mechanics panel is open.
[*] [b]Drain[/b]: each gate opening uses a little charge.
[*] [b]Empty[/b]: an empty tag opens nothing.
[/list]
[h3]Moves with the tag[/h3]
[list]
[*] The gate registers this tag, not the car. Move the tag to another car and it still opens the same gate.
[*] When you remove or install it in the mechanics panel, the car name in the management window updates right away; a removed tag shows as "Not in a vehicle".
[/list]
[h3]You can see it[/h3]
{{img:10-windshield-tag-en.jpg}}
[list]
[*] Once installed, the tag shows at the top of the windshield on vanilla cars and on the listed modded vehicles.
[*] List and requests: [url=https://steamcommunity.com/workshop/filedetails/discussion/3814684002/586187800874015388/]🚗 Supported Modded Vehicles & Requests[/url].
[*] On other modded vehicles it may not be visible, but it works the same.
[/list]
=== 🧰 Gate Reader
[list]
[*] [b]Where it fits[/b]: map doors, fence gates, double doors, garage doors, player-built doors and gates, and Knox Pass's own roll-up garage doors, two-story roll-up doors and gates, and sliding gates (see "Build your own gates").
[*] [b]Installing[/b]: right-click the gate with the reader and a screwdriver. Whoever installs it owns it. The server can limit readers to your own safehouse (see "Server settings").
[*] [b]Where it shows[/b]: on the gate post; on the face of the pillar for two-story gates and sliding gates (the post the leaf closes against), and on top of the cabinet for single and double boom barriers. It doesn't block people or cars.
[*] [b]Removing[/b]: the owner or an admin with a screwdriver can remove the reader from the gate's right-click menu or the "Access" tab of the management window; a confirmation dialog appears first showing how many registrations will be cleared along with co-managers and settings. If Knox Pass has the gate open, it closes it and restores the original lock; clear a blocked doorway first. Co-managers can't remove it.
[/list]
[h3]Management window[/h3]
{{img:05-manage-window-en.jpg}}
[list]
[*] [b]Who can open it[/b]: the owner, co-managers and server admins. For anyone else the window closes right away and says why.
[*] [b]Layout[/b]:
[list]
[*] Top status bar: line 1 shows gate type, open/closed state, Knox Pass Lock status and an "Open Gate" / "Close Gate" button on the right; line 2 shows power, durability and your role (owner, co-manager or server admin)
[*] Durability: how much the weakest part of the gate has left, out of its full value; the gate breaks open when that part breaks. It says "Indestructible" when that is on. For regular players, hovering over durability tells how an admin can turn it on. The number is from when you opened the window; reopen it to update
[*] "Nearby" tab: unregistered cars with a tag and people wearing a sensor module within 15 tiles, nearest first, with a "Refresh" button. When empty, it explains why (cars within 15 tiles have no tag, everything nearby is already registered, or nothing is within 15 tiles). If nothing is registered yet and something nearby can be registered, the window opens on this tab automatically
[*] "Registered" tab: registered cars and watch modules (charge, last triggered), most recently triggered first; 64 entries at most, cars and modules together
[*] "Gate Settings" tab: read range, close delay, opening trigger, watch module approach opening, speed, counts as indoors, and "Indestructible" (admins only)
[*] "Access" tab: Knox Pass Lock, opening on foot sharing, co-managers (multiplayer), and "Remove reader" at the bottom (owner and admins only, not on built-in readers)
[/list]
[*] [b]Read range[/b]: while the window is open, an amber circle on the ground shows this gate's read range (the range for a car standing still; faster cars open it sooner).
[*] [b]Several at once[/b]: click anywhere on a row to select it (marked with a side bar and a checkmark on the right), or press "Select all" for the whole tab. The footer shows how many are selected and how many more can be registered; "Register (N)" or "Unregister (N)" handles them in one go, and unregistering asks first.
[/list]
{{img:15-range-circle-en.jpg}}
=== 🧰 Per-gate settings and co-managers
[h3]Per-gate settings[/h3]
[list]
[*] [b]Read range and close delay[/b]: the owner, a co-manager or an admin picks them from two dropdowns on the "Gate Settings" tab, limited to what the server allows (2–30 tiles and 0–30 seconds by default; min and max options are labeled in the dropdown).
[*] [b]Server default[/b]: follows the sandbox setting.
[*] [b]If the server narrows the limits[/b]: gates that were set follow the new limits and keep their value.
[*] [b]Opens on[/b]: [b]Approach[/b] by default. With [b]Headlight flash[/b], a registered car first flashes its headlights at the gate (toggle them twice within 1.5 seconds: press the headlight key twice, F by default, or click the dashboard light button twice), then the gate opens if the car gets within the read range in the next 5 seconds. No extra key to learn, and unlike the horn it doesn't draw zombies. Cars on AutoDrive still get the gate opened for them. When you drive toward such a gate yourself, a one-time hint tells you to flash your headlights. The keyboard only toggles the headlights when "Toggle Vehicle Headlights" and "Equip/Turn On/Off Light Source" share the same key (that's how vanilla works; both are F by default); if you changed only one of them, the hint points you to the dashboard button instead.
[*] [b]Speed[/b]: boom and double boom barriers, two-story roll-up doors and gates, and sliding gates can be set to [b]Normal (4 s)[/b] or [b]Fast (2.5 s)[/b] under "Speed", and every player sees the same speed.
[*] [b]Fixed speed[/b]: one-story roll-up doors and vanilla doors hide the speed dropdown and show a note on the "Gate Settings" tab saying the gate's speed can't be changed.
[*] [b]Share with[/b]: under "Opening on foot" on the "Access" tab, pick [b]Faction[/b], [b]Safehouse[/b] or [b]Faction or safehouse[/b] to let teammates open and close this gate on foot without a tag (see "Opening and closing on foot"). Not shared by default.
[*] [b]Counts as indoors[/b]: on garage-style gates (vanilla garage doors, and the roll-up doors, barriers and gates Knox Pass builds), the owner, a co-manager or an admin can tick "Counts as indoors (even when open)" on the "Gate Settings" tab. Off by default. Ticked, the gate always counts as a wall, even when open: a ground floor walled in by a barrier or two-story door counts as indoors once the walls and roof are finished, and cars and people still get through the open gate. On boom barriers, double boom barriers, two-story roll-up doors, two-story gates and sliding gates, the gate is also cut away like a wall when it blocks your view of your character. Fence gates and other doors show a note saying they can't count as indoors; doors in frames show "Counts as indoors (doors in frames already do)".
[*] [b]Indestructible[/b]: only a server admin's window has this switch at the bottom of the "Gate Settings" tab; ticked, neither zombies nor weapons can break the gate. Everyone else sees whether it is on in the status bar at the top. When the server turns it on for every gate in the sandbox, the box is ticked and grayed out.
[/list]
[h3]Server login names and gate access in multiplayer[/h3]
[list]
[*] Use the same server login name, including upper and lower case. Switching Steam accounts does not affect access, and changing your character's display name does not transfer it. Reconnect if your login name changes during play.
[*] Existing saves keep each gate's owner, co-managers, sharing settings, registered tags and watch modules. No need to register them again. Co-managers do not become owners. Only server admins can manage gates with no owner.
[*] Server admins: do not reassign old login names. The new player could inherit access to the previous player's gates.
[*] In split-screen multiplayer, only the primary player can operate readers or trigger automatic opening. Single-player is unchanged.
[/list]
[h3]Co-managers[/h3]
[list]
[*] [b]Where to find it[/b]: open the "Access" tab in the management window and scroll to "Co-managers" (built right into the window, no separate button or popup).
[*] [b]Adding someone[/b]: type the player's server login name in the search box, pick them from the dropdown and press "Add"; up to 8 people. Pressing "Add" without picking someone from the dropdown turns the box red and tells you to pick first.
[*] [b]Who you can find[/b]: a partial login name works for online players. For offline players, enter the full login name with matching capitalization. Players must have logged in to this server at least once.
[*] [b]Your faction[/b]: turn on "Members of faction "…"" and everyone in the owner's faction counts as a co-manager; people who join later count too, and leaving the faction ends it.
[*] [b]Your safehouses[/b]: "Safehouses" lists every safehouse the owner is in (name, owner and head count). Turn one on and everyone in it counts as a co-manager; you can turn on several, and people who join later count too. When the owner leaves one, it stops counting and the row says "Inactive"; it comes back when the owner returns, and you turn it off to remove it. Co-managers only see the safehouses that are turned on.
[*] [b]What they can do[/b]: open the management window, change settings, register and unregister, lock, open and close on foot, and repaint the reader.
[*] [b]What they can't[/b]: remove the reader or change the co-manager list; only the owner and server admins can.
[*] Works in multiplayer only.
[/list]
=== 🧰 Power and car batteries
[list]
[*] [b]Normal power[/b]: while the server keeps "Gate readers need power" on (default), a gate only opens with grid power or inside the range of a running generator.
[*] [b]With neither[/b]: put a car battery in the reader. Carry a vanilla car battery, right-click the gate → Knox Pass → "Install car battery"; no tool needed. If you carry several, the one with the most charge goes in.
[*] [b]Who can install or remove it[/b]: the owner, co-managers and server admins.
[*] [b]Drain[/b]: each opening uses 0.5% of a full charge, so a full battery opens the gate about 200 times; a closed gate uses nothing. Grid power and generators come first and leave the battery untouched.
[*] [b]Checking the charge[/b]: "Power" in the status bar at the top of the management window shows the charge and how many openings are left. When there isn't enough for one opening, the gate stays shut and tells you it has no power.
[*] [b]Recharging[/b]: the battery does not recharge in the reader. Right-click → Knox Pass → "Remove car battery", then charge it in a car or with the vanilla battery charger and put it back.
[*] [b]It never vanishes[/b]: removing the reader gives the battery to whoever removes it; dismantling the whole gate or having it broken drops the battery on the ground at the gate.
[/list]
=== 🧰 Shell colors and repainting
{{img:11-shell-colors-en.jpg}}
[list]
[*] [b]7 colors[/b]: tags and readers come in Cream, Black, Graphite, Olive, Navy, Safety Orange and Red.
[*] [b]Looted ones[/b]: random color.
[*] [b]Painting needs[/b]: a paintbrush plus one use of the matching vanilla paint.
[/list]
[table]
[tr][th]Shell color[/th][th]Paint[/th][/tr]
[tr][td]Cream[/td][td]White paint[/td][/tr]
[tr][td]Graphite[/td][td]Gray paint[/td][/tr]
[tr][td]Olive[/td][td]Green paint[/td][/tr]
[tr][td]Navy[/td][td]Blue paint[/td][/tr]
[tr][td]Black, Safety Orange, Red[/td][td]The same-named paint[/td][/tr]
[/table]
[h3]Craft it in color[/h3]
[list]
[*] The crafting list has one entry per color (for example "Craft Knox Pass Vehicle Tag (Black)").
[*] It takes the usual materials plus one use of that paint, and you need a paintbrush (it isn't used up).
[*] Without paint you craft a Cream one.
[/list]
[h3]Repainting[/h3]
[list]
[*] [b]In your inventory[/b]: right-click a tag or reader you carry (bags count) → "Repaint" → pick a color. Colors you lack paint or a paintbrush for are grayed out; hover to see what's missing.
[*] [b]A repainted tag[/b]: keeps its charge and its registration at every gate, so it opens the same gates.
[*] [b]A reader on a gate[/b]: the owner, a co-manager or an admin right-clicks the gate → Knox Pass → "Repaint"; your character walks to the gate and paints it, and registrations stay as they are.
[*] [b]A tag in a car[/b]: the windshield shows its color. To repaint it, remove it in the mechanics panel first, then install it again.
[*] [b]Can't be repainted[/b]: the built-in reader of a boom barrier or double boom barrier.
[/list]
=== 🧰 Boom barrier
{{img:02-barrier-opens-en.jpg}}
[list]
[*] [b]Building[/b]: craft a "Knox Pass Boom Barrier Kit" and place it on the road from the "Knox Pass Gates" category in the build menu (searching still works).
[*] [b]Size[/b]: 4 tiles, 1 for the cabinet and 3 for the lane.
[*] [b]Direction[/b]: rotate it while building to face any of four directions, with the cabinet at either end of the lane.
[*] [b]Built-in reader[/b]: whoever builds it owns it, and registration, the lock, power and the management window all work like a gate. The reader can't be removed on its own.
[/list]
{{img:13-barrier-directions-en.jpg}}
[h3]Easy to read[/h3]
[list]
[*] [b]Closed[/b]: the pivot lamp is red and a STOP sign hangs from the arm.
[*] [b]Opening for a registered car[/b]: the arm lifts over about 4 seconds, easing in and out, and the lamp turns green.
[*] [b]Lane[/b]: stop lines and KNOX PASS lettering are painted on both sides. To hide the lettering, untick "KNOX PASS text on barrier roads" under Options → MODS → Minidoracat Knox Pass and press Apply; it works for the double boom barrier too, and the white stop lines stay. The option only changes your own screen.
[/list]
[h3]Removing and damage[/h3]
[list]
[*] [b]Dismantling[/b]: the owner or a server admin with a screwdriver right-clicks the barrier → Knox Pass → "Dismantle the whole barrier". After confirming in the dialog (which shows how many registrations will be cleared), they walk to the cabinet, remove the whole barrier and get the kit back. Co-managers can't.
[*] [b]Damage[/b]: if the cabinet or the lane gets broken, or the cabinet is hit with a sledgehammer, the whole barrier is destroyed with no refund.
[*] [b]Durability[/b]: new barriers have 1000 on the cabinet and lane; barriers built before this update keep their old durability.
[/list]
=== 🧰 Build your own gates
{{img:12-roll-doors-en.jpg}}
All buildable gates (203 entries: boom barriers, double boom barriers, roll-up garage doors, two-story roll-up doors, two-story gates and sliding gates) are grouped under the [b]Knox Pass Gates[/b] category in the build menu (searching still works). Names put the gate type, width and opening side first, with the look in parentheses, e.g. "Roll-up Garage Door, 3 wide (Industrial White)" or "Two-Story Sliding Gate, 6 wide, opens left (Black Chain-link)".
[h3]Roll-up garage doors[/h3]
[list]
[*] [b]Find it[/b]: under the "Knox Pass Gates" category in the build menu (searching for "Roll-up Garage Door" still works), named e.g. "Roll-up Garage Door, 3 wide (Industrial White)".
[*] [b]Styles[/b]: vanilla look in Industrial White, Green and White, each 3, 4, 6 or 9 tiles wide (6 fits two cars side by side, 9 fits three).
[*] [b]Needs[/b]: Welding 3 plus a welding torch, welding rods, steel sheets, iron pipes and door hinges; wider doors take more.
[*] [b]Reader[/b]: none built in; install one like on any gate.
[/list]
[h3]Two-story roll-up doors[/h3]
{{img:19-painted-roll-doors-en.jpg}}
[list]
[*] [b]Styles[/b]: 16 colors: Industrial White, Green and White, plus Black, Dark Gray, Dark Brown, Red, Orange, Yellow, Light Brown, Pink, Purple, Blue, Light Blue, Cyan and Turquoise, each 3, 4, 6 or 9 wide.
[*] [b]What's different[/b]: the curtain rolls all the way up into the box on top, so vans fit through.
[*] [b]Needs[/b]: Welding 4 and twice the materials of the one-story door of the same width; colors other than Industrial White, Green and White also take a full can of that vanilla paint (you keep the empty can; Dark Gray takes Gray paint, Dark Brown takes Brown).
[*] [b]Reader[/b]: none built in.
[/list]
{{img:17-wide-doors-en.jpg}}
[h3]Double boom barrier[/h3]
[list]
[*] [b]Size[/b]: 6 or 9 tiles wide, with a cabinet at each end and two arms that meet in the middle.
[*] [b]Materials[/b]: 1 boom barrier kit plus iron pipes, steel sheets and wire (6 wide: 4, 2 and 2; 9 wide: 6, 3 and 2).
[*] [b]Needs[/b]: a screwdriver; no skill needed.
[*] [b]Reader[/b]: built in, and the builder owns it.
[/list]
[h3]Two-story gates[/h3]
{{img:16-two-story-gates-en.jpg}}
6 or 9 tiles wide double gates in five looks:
[table]
[tr][th]Look[/th][th]Needs[/th][/tr]
[tr][td]Chain-link, Steel Plate, Iron Bars[/td][td]Welding 5[/td][/tr]
[tr][td]Ranch Wood[/td][td]Carpentry 5[/td][/tr]
[tr][td]Medieval Oak[/td][td]Carpentry 5, plus Welding 2 for its iron bands[/td][/tr]
[/table]
Chain-link also comes in 15 paint colors: Black, Dark Gray, Dark Green, White, Red, Orange, Yellow, Brown, Light Brown, Pink, Purple, Blue, Light Blue, Cyan and Turquoise. They take the chain-link materials plus a full can of that vanilla paint (Dark Gray takes Gray paint, Dark Green takes Green). Black, Dark Gray and Dark Green are darker than the vanilla paint, so a two-story gate still stands out.
{{img:18-painted-gates-en.jpg}}
[list]
[*] [b]Swing side[/b]: rotating while building picks which side the leaves swing to.
[*] [b]Placement preview[/b]: painted chain-link gates show the plain gray chain-link while you place them; the paint color appears once built.
[*] [b]Reader[/b]: none built in; once installed, the reader hangs on the face of the post.
[/list]
[h3]Sliding gates[/h3]
{{img:20-sliding-gates-en.jpg}}
One leaf slides along the fence line and stows to one side, so nothing swings out in front of or behind the gate. 3, 4 or 6 tiles wide, one or two stories tall (vans and trucks fit under the tall one), in seven looks:
[table]
[tr][th]Look[/th][th]Needs (one story / two stories)[/th][th]Materials[/th][/tr]
[tr][td]Chain-link, Industrial Yellow[/td][td]Welding 4 / 5[/td][td]Welding torch, welding rods, metal pipes, metal bars, wire[/td][/tr]
[tr][td]Steel Plate[/td][td]Welding 4 / 5[/td][td]Welding torch, welding rods, metal pipes, metal bars, sheet metal[/td][/tr]
[tr][td]Iron Bars[/td][td]Welding 4 / 5[/td][td]Welding torch, welding rods, metal pipes, metal bars[/td][/tr]
[tr][td]Barbed Wire[/td][td]Welding 4 / 5[/td][td]Welding torch, welding rods, metal pipes, metal bars, wire, barbed wire[/td][/tr]
[tr][td]Black Chain-link[/td][td]Welding 4 / 5[/td][td]Same as Chain-link, plus a full can of black paint[/td][/tr]
[tr][td]Wooden Planks[/td][td]Carpentry 4 / 5[/td][td]Hammer, planks, nails, metal bars[/td][/tr]
[/table]
[list]
[*] [b]Finding them[/b]: under the "Knox Pass Gates" category in the build menu (searching for "Sliding Gate" still works), named e.g. "Two-Story Sliding Gate, 6 wide, opens left (Black Chain-link)".
[*] [b]Amounts[/b]: two stories take twice the one-story materials, and 6 wide takes twice what 3 or 4 wide does.
[*] [b]Opens left or right[/b]: every look has two build entries, "opens left" and "opens right". The placement preview also shows the row the leaf stows into; if it points the wrong way, rotate, or pick the other entry.
[*] [b]Leave a clear row[/b]: the stow row is as long as the gate, and you can't build while furniture, crates, trees or other solid objects stand on those tiles. Once built, you can still walk there and build a fence along it.
[*] [b]Motor cabinet[/b]: a drive cabinet sits behind the post at the stow end.
[*] [b]Reader[/b]: none built in; once installed, it hangs on the face of the other post, the one the leaf closes against.
[/list]
[h3]Durability, removing and animation[/h3]
[table]
[tr][th]Width[/th][th]Durability[/th][/tr]
[tr][td]One car (3 or 4 wide)[/td][td]1000[/td][/tr]
[tr][td]Two cars (6 wide)[/td][td]1500[/td][/tr]
[tr][td]Three cars (9 wide)[/td][td]2000[/td][/tr]
[/table]
[list]
[*] [b]Two-story ones[/b]: 500 more.
[*] [b]Dismantling[/b]: right-click a double boom barrier, two-story roll-up door, two-story gate or sliding gate → Knox Pass → "Dismantle the whole barrier" or "Dismantle the whole gate". A confirmation dialog appears first (showing how many registrations will be cleared if a reader is installed); once confirmed, you walk to the nearer end (cabinet or post; on a two-story roll-up door, the piece you clicked) and remove the whole thing. Each building material comes back as 1 up to its original amount, and a reader you installed comes back too, all on the ground. One-story roll-up doors use the vanilla "Disassemble".
[*] [b]Tools for dismantling[/b]: a screwdriver for barriers; a claw hammer for Ranch Wood, Medieval Oak and Wooden Planks sliding gates; a welding torch with fuel plus a welder mask for Chain-link, Steel Plate and Iron Bars gates, the other sliding gate looks and two-story roll-up doors (it uses one unit of fuel).
[*] [b]Who can dismantle[/b]: on a gate with a reader, only the owner and server admins, not co-managers; a gate without a reader, anyone. Either way, a gate that reaches into someone else's safehouse can't be dismantled. A sledgehammer on a cabinet or post still removes the whole thing the vanilla way, with no refund.
[*] [b]Damage[/b]: if any door piece gets broken, the whole thing is destroyed with no refund.
[*] [b]Animation[/b]: arms, roll-up curtains and gate leaves ease in and out as they move, taking about 4 seconds each way (about 2.5 with "Fast" in the window).
[*] [b]Several at once[/b]: several gates moving at once each run on their own.
[/list]
=== 🧰 Fences
{{img:21-fences-en.jpg}}
Fences that match the gates, built one tile at a time and removable one tile at a time. 8 looks, one or two stories tall, each with a version topped with razor wire:
[table]
[tr][th]Look[/th][th]Needs (one / two stories)[/th][th]Materials[/th][th]Durability (one / two stories)[/th][/tr]
[tr][td]Chain-link, Industrial Yellow[/td][td]Welding 3 / 4[/td][td]Welding torch, welding rods, iron pipes, wire[/td][td]500 / 800[/td][/tr]
[tr][td]Black Chain-link[/td][td]Welding 3 / 4[/td][td]Same as Chain-link, plus a full can of black paint[/td][td]500 / 800[/td][/tr]
[tr][td]Barbed Wire[/td][td]Welding 3 / 4[/td][td]Welding torch, welding rods, iron pipes, wire, barbed wire[/td][td]500 / 800[/td][/tr]
[tr][td]Steel Plate[/td][td]Welding 4 / 5[/td][td]Welding torch, welding rods, iron pipes, steel sheets[/td][td]700 / 1000[/td][/tr]
[tr][td]Iron Bars[/td][td]Welding 4 / 5[/td][td]Welding torch, welding rods, iron pipes, steel rods[/td][td]600 / 900[/td][/tr]
[tr][td]Wooden Planks[/td][td]Carpentry 3 / 4[/td][td]Hammer, planks, nails[/td][td]600 / 900[/td][/tr]
[tr][td]Medieval Oak[/td][td]Carpentry 4 / 5[/td][td]Hammer, planks, nails, iron bands, stones[/td][td]800 / 1100[/td][/tr]
[/table]
[list]
[*] [b]Where[/b]: under the "Knox Pass Fences" category in the build menu (32 entries; searching for "Fence" still works).
[*] [b]Razor wire versions[/b]: take 2 extra barbed wire and 1 extra wire per tile (double for two stories), same durability.
[*] [b]Posts[/b]: one every two tiles, plus posts added by themselves at ends, corners, T junctions, where a fence meets a gate and where it meets a different fence; remove a tile and its neighbors get their posts back.
[*] [b]Climbing[/b]: players can climb a plain one-story fence, zombies can't; nobody climbs razor-wire or two-story fences, and two-story fences block the second floor too. Tested: Project A-Life NPCs can't climb them either (plain one-story fences included). Where a razor-wire or two-story fence meets a plain one at a corner on the same tile, the plain fence on that tile can't be climbed either.
[*] [b]Seeing behind[/b]: Steel Plate, Wooden Planks and Medieval Oak block the view; when you stand behind one, it cuts away like a vanilla wall.
[*] [b]Safehouses[/b]: you can't build inside someone else's safehouse.
[*] [b]Removing[/b]: the vanilla furniture "Disassemble": metal looks need a welding torch and a welder mask, wooden looks a hammer, and the materials you get back are random as in vanilla. Sledgehammers follow the server settings.
[*] [b]Can't be broken[/b]: the server option "Knox Pass fences can't be broken" (off by default), separate from the gates' option; see "Server settings".
[/list]
=== 🧰 Hands-free opening and closing
{{img:01-gate-opens-ahead-en.jpg}}
[list]
[*] [b]Who opens it[/b]: the driver of a car carrying a registered, charged tag.
[*] [b]Opens nothing[/b]: passengers, unregistered cars and empty tags.
[*] [b]Opens early[/b]: the server predicts where the car is heading from its actual movement, so the faster you drive the earlier it opens; driving past in another direction doesn't.
[*] [b]Towing[/b]: a trailer you tow counts too. When you back a trailer in, the gate opens before the trailer reaches it.
[/list]
[h3]Closes by itself[/h3]
{{img:14-trailer-pass-en.jpg}}
[list]
[*] [b]Only its own[/b]: it only closes gates Knox Pass opened.
[*] [b]Countdown after passing[/b]: once a registered car, including any trailer it tows, has fully passed through the gateway, the close countdown starts; it doesn't wait for the car to leave the read range.
[*] [b]Parked inside[/b]: a car parked inside doesn't hold it open.
[*] [b]Turning back[/b]: turning back toward the gate opens it again.
[*] [b]Never closes on anything[/b]: it waits while a car or a person is in the doorway and tries again two seconds later.
[*] [b]Zombies don't hold it[/b]: zombies alone don't hold it open, so zombies following a car in can't keep the gate open.
[/list]
[h3]Warning before you reach it[/h3]
{{img:03-barrier-warning-en.jpg}}
[list]
[*] When you drive toward a Knox Pass gate or barrier that won't open for you, a notification appears above your head and in the top-right corner about 20 tiles before it so you don't drive straight into it. Notifications use the result as their title and color-code the border (gray for general notices, orange for prompts like flashing headlights, red for blocked or missing items).
[*] [b]Reasons it gives[/b]: no tag installed, the tag isn't registered at that gate, an empty tag, an unpowered reader, or needing a headlight flash first.
[/list]
[h3]With Minidoracat AutoDrive[/h3]
{{img:04-autodrive-through-gate-en.jpg}}
[list]
[*] [b]Opens out of sight[/b]: when a self-driving car heads for the gate, the gate opens while it is still out of the car's sight.
[*] [b]Newer AutoDrive versions[/b]: know in advance that the gate will open for them, so they never slow down or detour for it.
[*] For the distance, see "Self-driving early open distance" under "Server settings".
[/list]
=== 🧰 Gate lock and opening on foot
{{img:06-gate-menu-en.jpg}}
[h3]Gate lock[/h3]
[list]
[*] [b]Turning it on[/b]: the owner, a co-manager or an admin can choose "Enable Knox Pass Lock" / "Disable Knox Pass Lock" in the right-click menu, or toggle "Knox Pass Lock" on the "Access" tab of the management window (with a note underneath that the gate's original key still opens it). When the server doesn't allow locking outside safehouses, the option is grayed out for gates outside one and says why; a gate that is already locked can still have its lock turned off.
[*] [b]Once locked[/b]: it can't be opened bare-handed, and zombies that open doors can't open it either.
[*] [b]Crowbars[/b]: a gate with a reader has no "Force" option and can't be forced open, locked or not, by anyone, owners and admins included. To force your own door, remove the reader first; boom barriers have a built-in reader that can't come off, so always open them with Knox Pass.
[*] [b]Opening and closing[/b]: boom barriers, garage roll-up doors, two-story gates and garage doors stay locked while open, so without the key use "Close with Knox Pass" to shut them; other gates are unlocked to open and locked again once closed.
[*] [b]Original keys[/b]: a house door's original key keeps working, so whoever holds that key can still open it.
[*] [b]Your old locks stay intact[/b]: a map door that was locked goes back to exactly the same kind of lock after closing, so its original key still works.
[*] [b]Player-built doors[/b]: doors from the vanilla build menu have only one kind of lock, so once the Knox Pass lock is on, turning it off or removing the reader leaves them without a key lock; lock them again with your own key.
[*] [b]Double doors or garage doors missing a side[/b]: once the side with the reader is removed or destroyed, the pieces left behind go back to how they were before the Knox Pass lock was turned on.
[*] [b]After a server crash[/b]: after restarting, a door's lock goes back to matching its Knox Pass lock setting (except player-built doors).
[*] [b]Gates locked before this update[/b]: they get the new lock automatically; there's nothing to set again. A door that stayed locked after its reader was removed in an earlier version unlocks once you install a reader on it again (except player-built doors).
[/list]
[h3]Opening and closing on foot[/h3]
[list]
[*] [b]Open with Knox Pass[/b]: right-click → Knox Pass → "Open with Knox Pass".
[*] [b]Who can use it[/b]: the owner, co-managers, admins, teammates the owner shares the gate with, anyone carrying a registered, charged tag, and anyone wearing a registered watch sensor module.
[*] [b]Sharing with teammates[/b]: once the owner picks a faction or safehouse under "Share with" on the "Access" tab of the management window, the leader and members of the owner's faction, or anyone in a safehouse with the owner, can use it; it stops when the owner leaves that faction or safehouse. Teammates can only open and close the gate; they can't register cars or change settings. Multiplayer only.
[*] [b]At least 5 seconds[/b]: a gate opened on foot stays open at least 5 seconds, so you can walk through even with a very short close delay.
[*] [b]Close with Knox Pass[/b]: while the gate stands open (for example after someone opened it with the original key), right-click → Knox Pass → "Close with Knox Pass"; it closes and locks again. The same people who can open it on foot can use it.
[/list]
=== 🧰 Map Watch sensor module
Needs [url=https://steamcommunity.com/sharedfiles/filedetails/?id=3816406671]Minidoracat MiniMap - Map Watch[/url] (42.21.0-0.3.0 or later); without the Map Watch nothing changes.
[list]
[*] [b]Crafting[/b]: "Craft Knox Pass Sensor Module (for the Map Watch)"; see "Getting them".
[*] [b]Into the watch[/b]: it goes in a standard slot of the Map Watch and adds 10% power use.
[*] [b]Registering[/b]: with the wearer within 15 tiles of the gate, click "Watch module (name)" on the "Nearby" tab of the management window and press "Register".
[*] [b]Walk up and it opens[/b]: walk toward the gate wearing a registered module and it opens within 3 tiles; after you pass it closes with the gate's close delay. Standing still or walking along the gate doesn't open it.
[*] [b]Driving counts too[/b]: if the driver wears a registered module, the gate opens for any car.
[*] [b]Right-click knows it[/b]: "Open with Knox Pass" and "Close with Knox Pass" accept the module you wear.
[*] [b]When it does nothing[/b]: the watch isn't worn, has no power, or the module's slot is disabled.
[*] [b]When the gate can't open[/b]: if the reader has no power or the doorway is blocked, a note above your head and at the top right says why, once per gate every 30 seconds.
[*] [b]Registered list[/b]: shows who is wearing it; when nobody is, who last triggered the gate and when. It never shows where the module is.
[*] [b]Per gate[/b]: turn off "Registered watch modules open it on approach" on the "Gate Settings" tab of the management window and walking no longer opens that gate; driving and right-click still accept the module.
[/list]
[h3]Map markers[/h3]
[list]
[*] The minimap and the world map mark the gates your module opens.
[*] In the map settings, the "Knox Pass" section under "Add-ons" turns the markers off, sets their size, and chooses whether to show gate types.
[/list]
=== 🧰 Getting them
{{img:08-craft-recipes-en.jpg}}
All crafted with a screwdriver:
[table]
[tr][th]Item[/th][th]Skill[/th][th]Materials[/th][th]Where to loot[/th][/tr]
[tr][td]Vehicle Tag[/td][td]Electrical 2[/td][td]A pager or TV remote, 2 electronics scrap, 1 battery[/td][td]Gas station storage, car supply stores, mechanic electrical shelves, electronics stores[/td][/tr]
[tr][td]Gate Reader[/td][td]Electrical 4[/td][td]A radio receiver, 3 electronics scrap, 2 electrical wires[/td][td]Electrician tool boxes, electronics crates, hardware stores, mechanics[/td][/tr]
[tr][td]Boom Barrier Kit[/td][td]Electrical 4[/td][td]1 Gate Reader (any color), 2 iron pipes, 1 steel sheet, 2 electrical wires[/td][td]Crafting only; it isn't found as loot[/td][/tr]
[tr][td]Knox Pass Sensor Module[/td][td]Electrical 3[/td][td]1 Vehicle Tag (any color), 2 electronics scrap[/td][td]Crafting only, with the Map Watch installed[/td][/tr]
[/table]
[list]
[*] [b]Looted color[/b]: random.
[*] [b]Craft in color[/b]: add one use of paint and a paintbrush to craft a tag or reader in that color (see "Shell colors and repainting").
[*] [b]Gates and fences you build[/b]: boom barriers, double boom barriers, roll-up garage doors, two-story roll-up doors, two-story gates and sliding gates are under "Knox Pass Gates" in the build menu, and fences are under "Knox Pass Fences"; see the previous two chapters for materials and skills.
[*] [b]Sensor module[/b]: the recipe only shows in the crafting list with the Map Watch installed, and not when the server turns off "Registered watch modules open gates on approach".
[*] [b]Crafting turned off[/b]: when the sandbox option "Allow crafting Knox Pass items" is off, no Knox Pass recipe shows in the crafting list.
[/list]
=== ⚙️ Server settings
{{img:09-sandbox-options-en.jpg}}
Sandbox page "Minidoracat Knox Pass":
[table]
[tr][th]Option[/th][th]Default[/th][th]Range[/th][/tr]
[tr][td]Default reader range (tiles)[/td][td]8[/td][td]2–50[/td][/tr]
[tr][td]Reader range minimum / maximum (tiles)[/td][td]2 / 30[/td][td]2–50[/td][/tr]
[tr][td]Look-ahead time (seconds)[/td][td]2[/td][td]0–5[/td][/tr]
[tr][td]Self-driving early open distance (tiles)[/td][td]150[/td][td]0–250[/td][/tr]
[tr][td]Default auto-close delay (seconds)[/td][td]2[/td][td]0–120[/td][/tr]
[tr][td]Auto-close delay minimum / maximum (seconds)[/td][td]0 / 30[/td][td]0–120[/td][/tr]
[tr][td]Gate readers need power[/td][td]On[/td][td][/td][/tr]
[tr][td]Vehicle tag drain multiplier (percent)[/td][td]100%[/td][td]0–500%[/td][/tr]
[tr][td]Reader battery drain multiplier (percent)[/td][td]100%[/td][td]0–500%[/td][/tr]
[tr][td]Allow crafting Knox Pass items[/td][td]On[/td][td][/td][/tr]
[tr][td]Spawn Knox Pass items in world loot[/td][td]On[/td][td][/td][/tr]
[tr][td]Readers outside safehouses[/td][td]No limit[/td][td]No limit / No locking / No installing[/td][/tr]
[tr][td]Gates with a reader can't be broken[/td][td]Off[/td][td][/td][/tr]
[tr][td]Knox Pass fences can't be broken[/td][td]Off[/td][td][/td][/tr]
[tr][td]Registered watch modules open gates on approach[/td][td]On[/td][td][/td][/tr]
[tr][td]Watch module range (tiles)[/td][td]3[/td][td]1–8[/td][/tr]
[/table]
[list]
[*] [b]Reader range[/b]: the range around the gate while the car stands still; owners can set each gate to a value within the limits.
[*] [b]Minimum / maximum[/b]: the window's dropdown only lists this range, and each gate's effective value is kept inside it. The close delay limits work the same way.
[*] [b]Look-ahead time[/b]: how far ahead along the car's movement to look; 0 uses the plain range only.
[*] [b]Self-driving early open distance[/b]: when a car under Minidoracat AutoDrive heads for the gate (the gate within about 12 degrees of its direction of travel), the gate opens once the car is this close. The server must have the gate's area loaded first, so in practice it opens about 70–130 tiles out. 0 treats it like any other car.
[*] [b]Gate readers need power[/b]: grid power or a generator both count, and outdoor gates do get grid power; with neither, a car battery in the reader works (see "Power and car batteries").
[*] [b]Tag drain multiplier[/b]: 0 means it never runs out.
[*] [b]Reader battery drain multiplier[/b]: what a car battery in a reader uses per opening; 100% is 0.5% of a full charge, 0 means it never drains.
[*] [b]Readers outside safehouses[/b]: applies when a gate isn't in the reader owner's safehouse, multiplayer only. "No locking" = the Knox Pass lock can't be turned on, opening works as usual; "No installing" = readers only go in your own safehouse. Gates already locked stay locked, and the owner, a co-manager or an admin can turn the lock off. This stops people from putting a reader on someone else's door and locking it.
[*] [b]Gates with a reader can't be broken[/b]: when on, zombies and weapons can't break gates with a reader, and neither can the cabinets of boom barriers and double boom barriers or the posts of two-story gates and sliding gates. Zombies still bang on them, and the noise still draws nearby zombies. Only the gate itself is covered: walls follow the vanilla "Damage Construction" sandbox option, sledgehammers follow the server settings, and fire works as usual. When it is turned off or the reader is removed, the gate gets back the durability it had before. While it is off, admins can still turn it on for single gates in the manage window.
[*] [b]Knox Pass fences can't be broken[/b]: when on, zombies, weapons and NPCs can't break Knox Pass fences, and zombies leave them alone. Sledgehammers follow the server settings, and the fences don't burn. When it is turned off, fences get back the durability they had before. Takes effect within about 1 in-game minute after an admin clicks Apply.
[*] [b]Watch modules[/b]: need the Map Watch. When off, walking doesn't open gates and the module can't be crafted; driving and right-click opening still accept the module. The range is how close to the gate line it opens.
[*] [b]Server admins[/b]: roles that can manage safehouses (moderator and admin by default) can manage every reader; if the server owner changed role permissions, the actual permissions apply.
[/list]
=== ⚠️ Known limitations
[list]
[*] [b]Modded gates built another way[/b]: not supported automatically (for example ones that fake opening by swapping textures in code). Mod authors can hook them in through the public interface, and players can ask for support in the feedback section.
[*] [b]Vanilla build-menu garage doors[/b]: not supported (the game itself doesn't open them as a group); for a garage door that opens by itself, build a Knox Pass roll-up garage door instead.
[*] [b]No barricading[/b]: the door pieces of the barriers, roll-up doors, two-story gates and sliding gates you build are garage doors, which the game doesn't let you barricade.
[*] [b]Does your house count as indoors[/b]: green and white roll-up doors and vanilla garage doors count as wall when closed and as a gap when open (that's how the vanilla door pieces work); the industrial white roll-up door counts as wall even when open, and so does any gate with "Counts as indoors" ticked in the management window. On a gate with a reader, the game's indoor check catches up within about 5 seconds however it was opened or closed: by Knox Pass, by right-click or by a zombie. Doors without a reader work as in vanilla, so after a right-click open or close the check may stay as it was.
[*] [b]Barriers, sliding gates and two-story doors aren't walls on the ground floor by default[/b]: boom barriers, double boom barriers, two-story roll-up doors, two-story gates and sliding gates don't count as wall even when closed, so a ground floor walled in by one isn't indoors; to make it indoors, tick "Counts as indoors" in the management window, or use a one-story roll-up door. Upstairs, the upper half of a two-story roll-up door, gate or sliding gate is an invisible wall: you can't walk through it, and a second-floor room closed in by it counts as indoors. The wall doesn't stop vehicles, so trucks taller than one floor still drive through the open door. Where you already built your own wall on that line upstairs, your wall stays in use; take it down and the invisible wall fills the gap. Like any vanilla wall, your own wall stops trucks that are too tall.
[*] [b]Parked cars don't charge[/b]: a parked car with nobody in the driver's seat, the engine off and the mechanics panel closed doesn't recharge its tag (a passenger alone doesn't recharge it either).
[*] [b]Parallel roads[/b]: when a self-driving car passes along another road heading almost straight at the gate (for example a parallel road a few dozen tiles away), the gate may open early and close again a few seconds later.
[*] [b]Map must be loaded[/b]: the server can only open a gate once it has loaded that part of the map (roughly 60–130 tiles ahead of the car).
[*] [b]With AutoDrive[/b]:
[list]
[*] With older AutoDrive versions a self-driving car may now and then see the gate closed a moment before it opens and slow down or drive around; newer versions are not affected.
[*] If the gate never opens, the self-driving car stops in front of it and waits or hands control back, just like at any closed gate.
[*] When the reason is something like an unpowered reader or a tag that isn't registered at that gate, newer AutoDrive versions tell you why in the top-right corner and with a voice line.
[/list]
[*] [b]Low fence gates[/b]: can always be climbed over; the lock doesn't stop climbing.
[*] [b]Barrier lamps[/b]: just a color; they don't glow at night.
[/list]
=== ❓ FAQ
[h3]I drove up and nothing opened?[/h3]
Check that:
[list]
[*] you're in the driver's seat, the tag is in the car you drive (not in a trailer), and it has charge
[*] this tag is registered at this gate
[*] if the gate opens on [b]Headlight flash[/b], you flashed your headlights at it first
[*] the reader has power (the window shows it): grid power, a generator, or a charged car battery in the reader
[/list]
[h3]The gate won't close?[/h3]
[list]
[*] It waits while a car or a person is in the doorway (zombies don't count).
[*] It also stays open until a registered car has fully passed through, then closes after the close delay.
[/list]
[h3]Can other players open my gate?[/h3]
[list]
[*] Only the tags you registered can; if you share the gate with your faction or safehouse in the management window, those teammates can open and close it on foot too.
[*] Co-managers you add can open and close it, and change its settings and registrations.
[*] Anyone wearing a watch sensor module registered at this gate opens it by walking up.
[*] Once locked, neither bare hands nor zombies can open it, except someone holding that door's original key.
[*] An unlocked gate can still be opened by hand as usual.
[/list]
[h3]Can zombies open or break my gate?[/h3]
[list]
[*] They can't open a gate with the Knox Pass lock on.
[*] An unlocked gate can be opened by zombies when the server lets zombies open doors, as in vanilla.
[*] To stop them from breaking it at all: ask the server owner to turn on the sandbox option "Gates with a reader can't be broken", or ask a server admin to tick "Indestructible" for that gate in the manage window.
[/list]
[h3]Can I shoot through a gate?[/h3]
[list]
[*] Through the ones you can see through: the Chain-link and Iron Bars two-story gates; the Chain-link, Black Chain-link, Iron Bars, Industrial Yellow and Barbed Wire sliding gates; and the Boom Barrier and Double Boom Barrier. Your shots hit the zombies behind it, and the gate stays closed and takes no damage from them.
[*] Steel Plate, Wooden Planks and the garage roll-up doors can't be seen through, so they still stop bullets.
[*] Closed chain-link gates that come with the map also stop bullets; that is the game's own rule.
[/list]
[h3]My teammate can't open the management window?[/h3]
[list]
[*] Only the owner, co-managers and server admins can; sharing with a faction or safehouse only covers opening and closing on foot.
[*] To manage the gate together, open the "Access" tab in the management window and add them under "Co-managers", or hand it to your faction or safehouse there.
[/list]
[h3]A co-manager right-clicks the gate and sees no Knox Pass?[/h3]
[list]
[*] When the gate is inside a safehouse, the base game doesn't let anyone outside that safehouse right-click things in it, so no mod options show up.
[*] Add them to the safehouse the gate is in; you can then also hand that safehouse over under "Co-managers" on the "Access" tab.
[/list]
[h3]Can't find a teammate's account?[/h3]
[list]
[*] Use the player's server login name, not their character's display name. For offline players, enter the full name with matching capitalization.
[*] An account that has never been online on this server can't be found; wait until they log in once.
[/list]
[h3]Is it safe in multiplayer?[/h3]
[list]
[*] Opening, closing, locking, registering and the co-manager list are all checked by the server, and that data lives only on the server.
[/list]
[h3]Removing this mod?[/h3]
[list]
[*] [b]Not from a multiplayer world the server has run with it[/b]: taking it out still lets the server start, but every player (a Host's own player too) gets an error when joining and can't load the world.
[*] [b]This is vanilla B42 behavior[/b]: the game records the names of build-menu objects (here, the Knox Pass barriers, roll-up doors, gates and fences) in the world's dictionary and from then on requires every player's game to have them. Every mod that adds furniture or structures through the vanilla build menu works the same way; it isn't caused by this mod's code, and this mod can't clear that record from the save.
[*] [b]Building one doesn't matter[/b]: it happens even if none was ever built; dismantling them doesn't help either, because the dictionary stores names, not placed objects.
[*] [b]What the error looks like[/b]: the player's console.txt has Missing dictionary script on client: followed by a name starting with Base.MinidoracatKnoxPass.
[*] [b]To recover[/b]: put the mod back on the server (in both Mods= and WorkshopItems=) and players can join again; to remove it for good, start a new world.
[*] [b]Don't delete the save's WorldDictionary file[/b]: items in the save are stored by its ID numbers, so every item in the world would stop matching.
[*] [b]Single-player worlds can drop it[/b]; before removing:
[list]
[*] Turn off "Knox Pass Lock" on every locked gate, or take its reader back; otherwise the gate stays locked after removal and can only be broken down unless someone has its original key. Take the reader back from gates set to Indestructible too, so they get their normal durability back; otherwise they stay unbreakable after removal. Untick "Counts as indoors" or take the reader back as well; otherwise a vanilla garage door may keep counting as wall while open after removal.
[*] Also dismantle Knox Pass barriers, roll-up doors and gates, as they may not display or work after removal. Fences simply disappear after removal: they can't be seen and no longer block anyone; dismantle them first if you want the materials back.
[*] Take sensor modules out of Map Watches too; after removal they can't be taken out and keep the slot taken.
[*] Tags in cars and all other Knox Pass items disappear.
[/list]
[/list]
=== 💬 Feedback
[list]
[*] [b][url=https://github.com/Minidoracat/MinidoracatKnoxPassFor42/issues]GitHub Issues[/url][/b]
[*] [b][url=https://discord.gg/Gur2V67]Discord[/url][/b]
[*] [b]Please include[/b]:
[list]
[*] your game version
[*] your mod list
[*] what happened (which kind of gate, single player or multiplayer)
[/list]
[/list]
=== 📜 Where the name comes from
"Knox Pass" combines the game's Knox County, Kentucky, with the way American toll tags were named (E-ZPass, TollTag).
[list]
[*] [b]August 2, 1993[/b]: the game starts on July 9, 1993. 24 days later, the New York State Thruway opened electronic tolling at Spring Valley, the start of E-ZPass ([url=https://rosap.ntl.bts.gov/view/dot/3157/dot_3157_DS1.pdf]E-ZPass evaluation report, 2000[/url]).
[*] [b]Even earlier[/b]: electronic tolling was already running in Norway in 1987, Dallas in 1989 and Oklahoma in 1991, and in the 1990s the same TollTag could open gated communities ([url=https://transcore.com/wp-content/uploads/2017/01/History-of-RFID-White-Paper.pdf]TransCore's RFID history white paper[/url]).
[*] [b]The tag's shape[/b]: the first TollTag in 1989 was a credit-card-sized plastic box about 6 mm thick that hung on the windshield and could move to another car ([url=https://www.dallasnews.com/news/transportation/2014/08/07/as-tolltags-turn-25-originals-hang-on-for-dallas-area-motorists/]Dallas News, 2014[/url]). The Knox Pass tag is modelled on it.
[*] [b]Sources[/b]: the original quotes with screenshots of the source pages, page numbers and archived links are collected on [url=https://github.com/Minidoracat/MinidoracatKnoxPassFor42/blob/main/docs/name-origin.md]GitHub (in Chinese, quotes in the original English)[/url].
[/list]
