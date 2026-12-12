"""Knox Pass model gates (r4): double boom barrier, two-story roll doors, two-story double-leaf gates, sliding gates.

Imported by build_barrier_tiles.py, which owns the single .pack / .tiles / spriteModels.txt of the MOD. Sources are the
Blender deliverables under scripts/blender/<kind>/ (manifest.json; rebuild order in each folder's README.md).

Tilesets (tiledef file 7430). A mod tiledef holds at most 512 tiles per tileset (IsoWorld.java:651-652), so every
style / look gets its own tileset; the numbers are fixed in NUMBERS (a placed sprite is keyed by its tileset number,
IsoWorld.java:644-646, so a shipped number never moves):

    4      MinidoracatKnoxPass_barrier2                       blocks 6N 6W 9N 9W
    5-7    MinidoracatKnoxPass_roll2f_industry/green/white    blocks 3N 3W 4N 4W 6N 6W 9N 9W
    8-12   MinidoracatKnoxPass_gate_a .. _e                   blocks 6N 6W 6S 6E 9N 9W 9S 9E
    13     MinidoracatKnoxPass_readerpillar                   reader on a gate post (ReaderPost.lua)
    14     MinidoracatKnoxPass_upperwall                      upstairs wall of the two-story gates (Barrier.lua)
    15-29  MinidoracatKnoxPass_gate_ablack .. _aturquoise     painted chain-link skins of look A (2026-11-01)
    30-42  MinidoracatKnoxPass_roll2f_black .. _turquoise     painted roll door styles (2026-11-01)
    43-98  MinidoracatKnoxPass_slide<story>_<look><widths><l|r>   sliding gates (scripts/blender/slide/spec.py):
                                                              2 stories x widths 34 / 6 x 7 looks x stow side

Painted gate skins and roll door styles: look A's / the roll door's models with their own atlas (spriteModels
texture), the base recipe plus one can of the vanilla paint (scripts/blender/paint.py).

index = block * 64 + slot, block = widthIdx * len(faces) + faceIdx. Slots (Lua Core.lua KP.GATE_SLOT):

    0 1 2   lane closed: GarageDoor 1 (chain anchor: ledger, reader, markers) / every middle piece / last piece
    8 9 10  lane open: GarageDoor 4 / 5 / 6 (engine open sprite = closed + 8, IsoDoor.java:793-805)
    3 4     end A (lane-1 side) / end B: solid IsoThumpable (cabinet or post), static model; a sliding gate's stow end
            is the post with the drive cabinet
    5 13    spriteModels only: the animated model at rest, closed (Open t0) / open (Close t0), hosted on the middle piece
            (lane host_lane(width)); lanes carry no spriteModel of their own (see HOST below)
    16..    build placeholder of lane k = 16 + k - 1: doorN/W + CustomName only, NO GarageDoor (mods that take over
            ISBuildIsoEntity:setInfo for GarageDoor sprites leave the build alone); Lua OnCreate swaps it for the lane
    25..    sliding gates: stow placeholder k = 25 + k - 1 (the tiles the open leaf covers, past one end): CustomName
            only, in the entity so the build needs them free; Lua OnCreate removes it
    6       sliding gates: the invisible marker object Lua leaves on stow tile stow_host(width) (no properties, no 2D)
    7 15    sliding gates, spriteModels only: the leaf at rest closed / open, hosted on that marker (STOW_REST below)
    32..40  opening poses (Open clip at k/8), 48..56 closing poses: spriteModels only, SP stepper (BarrierAnim.lua)
    41..47  sliding gates: the opening poses hosted on the marker, 57..63 the closing ones (STOW_POSE below)

Entity faces: N / S one row west -> east [A] P1 .. PL [B]; W / E rows north -> south [B] PL .. P1 [A]; a sliding
gate's stow tiles continue the row past its stow end. Doors exist only
on N / W square edges, so the S / E real lanes sit one row south / column east of the placed row (Barrier.lua).
Lane tiles carry no DoorWall in the .tiles (Core.lua adds the flag at runtime, see build_barrier_tiles.py lane_props).

Speed (per gate, Lua KP.fastTwin): every animated model has a <name>Fast twin (Blender KNOXPASS_FAST=1 *_fast.glb, same
model, clips 3.75 s instead of 6.0 s -> 2.5 s / 4 s in game). Virtual tilesets MinidoracatKnoxPassFast_<style> (no
tiledef, spriteModels only) hold the rest models (slots 5 / 13) with the twin; BarrierAnim.lua names them as the middle
piece's spriteModel override, and the engine plays the clip of whatever getSpriteModel() returns.
"""
from __future__ import annotations

import importlib.util
import json
import re
from dataclasses import dataclass, field
from functools import cache
from itertools import product
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
SRC = REPO / "scripts" / "blender"
OUT = REPO / "MOD/MinidoracatKnoxPassFor42/Contents/mods/MinidoracatKnoxPassFor42"
MEDIA = OUT / "42" / "media"
MODELS_SCRIPT = MEDIA / "scripts" / "models_knoxpass_gates.txt"
CORE_LUA = MEDIA / "lua" / "shared" / "MinidoracatKnoxPass" / "Core.lua"

STRIDE = 64
OPEN = 8
END_A, END_B = 3, 4
PLACEHOLDER = 16
POSE_OPEN, POSE_CLOSE, POSES = 32, 48, 8
ONCREATE = "MinidoracatKnoxPass.ModelGate.onCreate"
ONISVALID = "MinidoracatKnoxPass.Barrier.onIsValid"   # per-square build check shared by every Knox Pass gate (server/Barrier.lua)
FIRE = "900000"
# the vanilla spelling: the lower-case one works too (IsoWorld.java:779-782) but logs "Property Name not found" at boot
# (IsoPropertyType.java:215, :280-291)
FIRE_PROP = "fireRequirement"
# DoorSound: the vanilla prefix whose <prefix>Open / Close / Locked / Unlock / Blocked / Break / Lock events the lanes
# play (IsoDoor.getSoundPrefix, IsoDoor.java:3416-3430; none = WoodDoor). It also picks the zombie thump sound
# (:3398-3413) and the melee hit surface (:1142), and a "Metal" prefix lowers the crowbar force-open chance by 30
# (:3491-3495). Picked by ear per look (issue #3, 2026-12-05): sliding gates roll like a garage door, hinged gates by
# material; the single-arm barrier (build_barrier_tiles.py) uses "barrier"
DOOR_SOUND = {"barrier": "MetalPoleGate", "barrier2": "MetalPoleGate", "roll2f": "GarageDoor", "slide": "GarageDoor",
              "A": "MetalGate", "B": "MetalPoleGate", "C": "MetalPoleGateDouble", "D": "WoodGate", "E": "WoodLogGate"}
# 加速版：中間片靜止時的關／開模型（HOST 兩格），clip 秒數（Blender CLIP_S；KNOXPASS_FAST=1）
# The animated model hangs on the middle piece, not on lane 1: the translucent pass draws an object only while its square
# IsOnScreen() (FBORenderCell.java:3558, IsoGridSquare.java:7839-7869), so a 9-wide gate hosted on lane 1 vanished
# whole when lane 1 left the screen (offscreen-sp). Lane 1 stays the chain anchor (ledger, reader, markers). Middle
# pieces share one sprite (slot 1 / 9), so the host is picked per object: the manifest's lane-1 models move to the
# spriteModels-only slots HOST / HOST + OPEN, re-based on lane host_lane(width) (hosted), and the client sets that name
# as the host's override (BarrierAnim.lua; old saves need nothing). Even widths take the lane past the centre line.
HOST = 5
# Sliding gates: the leaf travels width + 0.45 tiles from the host lane into the stow section, and a model is drawn
# only while its host's square is on screen (slide-sp 1123a: zoomed in beside the stow section the open leaf vanished).
# Stow tile stow_host(width), under the open leaf's centre, keeps a plain object with the transparent tile STOW_HOST;
# while the host lane's square is off screen (or within two tiles of the edge) the client draws the leaf from that
# marker instead (BarrierAnim.lua): STOW_REST / + OPEN at rest, a STOW_POSE channel while it slides (opening poses,
# then the closing ones at + POSE_CLOSE - POSE_OPEN; one channel per gate moving at once, as POSE_OPEN). Same models
# as the host lane's, re-based on the marker's square by the manifest's stow-host offset (hosted).
STOW_HOST = 6
STOW_REST = 7
STOW_POSE, STOW_POSES = 41, 7
FAST_SLOTS = (HOST, HOST + OPEN)
CLIP_S, FAST_CLIP_S = 6.0, 3.75
ALONG = {"N": (1, 0), "S": (1, 0), "W": (0, -1), "E": (0, -1)}   # lane 1 -> lane L, one square (Lua Core.lua ALONG)
GATE_DOOR = {"N": (0, 0), "W": (0, 0), "S": (0, 1), "E": (1, 0)}  # placed square -> real lane (Lua KP.GATE_DOOR)
# tiledef numbers of the model gate tilesets (the reader pillar and upstairs wall: PILLAR_NUMBER, UPPER_NUMBER)
NUMBERS = {
    "MinidoracatKnoxPass_barrier2": 4,
    "MinidoracatKnoxPass_roll2f_industry": 5, "MinidoracatKnoxPass_roll2f_green": 6, "MinidoracatKnoxPass_roll2f_white": 7,
    "MinidoracatKnoxPass_gate_a": 8, "MinidoracatKnoxPass_gate_b": 9, "MinidoracatKnoxPass_gate_c": 10,
    "MinidoracatKnoxPass_gate_d": 11, "MinidoracatKnoxPass_gate_e": 12,
    "MinidoracatKnoxPass_gate_ablack": 15, "MinidoracatKnoxPass_gate_agrey": 16, "MinidoracatKnoxPass_gate_agreen": 17,
    "MinidoracatKnoxPass_gate_awhite": 18, "MinidoracatKnoxPass_gate_ared": 19, "MinidoracatKnoxPass_gate_aorange": 20,
    "MinidoracatKnoxPass_gate_ayellow": 21, "MinidoracatKnoxPass_gate_abrown": 22,
    "MinidoracatKnoxPass_gate_alightbrown": 23, "MinidoracatKnoxPass_gate_apink": 24, "MinidoracatKnoxPass_gate_apurple": 25,
    "MinidoracatKnoxPass_gate_ablue": 26, "MinidoracatKnoxPass_gate_alightblue": 27, "MinidoracatKnoxPass_gate_acyan": 28,
    "MinidoracatKnoxPass_gate_aturquoise": 29,
    "MinidoracatKnoxPass_roll2f_black": 30, "MinidoracatKnoxPass_roll2f_grey": 31, "MinidoracatKnoxPass_roll2f_brown": 32,
    "MinidoracatKnoxPass_roll2f_red": 33, "MinidoracatKnoxPass_roll2f_orange": 34, "MinidoracatKnoxPass_roll2f_yellow": 35,
    "MinidoracatKnoxPass_roll2f_lightbrown": 36, "MinidoracatKnoxPass_roll2f_pink": 37,
    "MinidoracatKnoxPass_roll2f_purple": 38, "MinidoracatKnoxPass_roll2f_blue": 39,
    "MinidoracatKnoxPass_roll2f_lightblue": 40, "MinidoracatKnoxPass_roll2f_cyan": 41,
    "MinidoracatKnoxPass_roll2f_turquoise": 42,
}
# sliding gates 43-98: story, width group, look, side in this order. A shipped number never moves: a later look gets
# its own entries after these, not a place in this product
SLIDE_LOOKS = ("a", "b", "c", "d", "f", "g", "ablack")
NUMBERS |= {f"MinidoracatKnoxPass_slide{s}_{lk}{g}{side}": 43 + i
            for i, (s, g, lk, side) in enumerate(product((1, 2), ("34", "6"), SLIDE_LOOKS, "lr"))}


def fast_tileset(name: str) -> str:
    """Virtual tileset of the fast twins: same index, prefix MinidoracatKnoxPassFast_ (Lua KP.fastTwin)."""
    return name.replace("MinidoracatKnoxPass_", "MinidoracatKnoxPassFast_", 1)


def _fast_model(m: tuple) -> tuple:
    name, mesh, tex, animated, src, ship = m
    return (name + "Fast", mesh + "_fast", tex, animated, src.with_name(src.stem + "_fast.glb"),
            ship.removesuffix(".glb") + "_fast.glb")


def clip_seconds(glb: Path) -> set[float]:
    """Length of each animation clip in a .glb (seconds: last key - first key over its samplers)."""
    raw = glb.read_bytes()
    j = json.loads(raw[20:20 + int.from_bytes(raw[12:16], "little")])
    acc = j["accessors"]
    return {round(max(acc[s["input"]]["max"][0] for s in a["samplers"])
                  - min(acc[s["input"]]["min"][0] for s in a["samplers"]), 3) for a in j.get("animations", [])}


@dataclass
class Block:
    tileset: str
    block: int                  # block inside the tileset
    width: int
    face: str
    entity: str
    sm: dict[int, tuple]        # slot -> (model, translate, rotate, texture | None, animation | None, time | None)
    cells: dict[int, Path]      # slot -> 2D cell (ends and placeholders)
    stow: tuple = ()            # sliding gate: stow placeholder slots, k = 1.. from the stow end
    stow_head: bool = False     # ... placed before the gate in the entity row (west / north of it)


@dataclass
class Kind:
    key: str
    name: str                   # tile CustomName
    widths: tuple
    faces: tuple
    ends: bool
    tilesets: list              # (tileset, tileset number, variant)
    see_through: frozenset      # variants whose closed lanes pass sight (doorTrans, IsoDoor.java:1107)
    blocks: list = field(default_factory=list)
    models: list = field(default_factory=list)    # (name, mesh, texture, animated, source, ship under media/)
    textures: list = field(default_factory=list)  # (source, ship under media/)
    icons: dict = field(default_factory=dict)     # entity -> (source, ship under media/)
    entities: dict = field(default_factory=dict)  # entity -> (variant, width, health)
    base: dict = field(default_factory=dict)      # painted skin -> the look whose recipe and reader pillar it uses
    paint: dict = field(default_factory=dict)     # painted variant -> vanilla paint its recipe takes a can of
    story: int = 0              # sliding gates: 1 / 2 stories (recipe, display name)
    pillar: int | None = None   # sliding gates: reader pillar look index (Lua def pillar)


def _ship(p: str) -> str:
    return p[len("media/"):] if p.startswith("media/") else p


def _sm(model: str, d: dict) -> tuple:
    return (model.removeprefix("Base."), tuple(d["translate"]), tuple(d["rotate"]), d.get("texture"),
            d.get("animation"), d.get("animationTime"))


def _manifest(kind: str) -> dict:
    return json.loads((SRC / kind / "manifest.json").read_text(encoding="utf-8"))


def _barrier2() -> Kind:
    m = _manifest("barrier2")
    k = Kind("barrier2", "Knox Pass Double Boom Barrier", (6, 9), ("N", "W"), True,
             [("MinidoracatKnoxPass_barrier2", 4, None)], frozenset({None}))
    names = {v["width"]: n for n, v in m["entities"].items()}
    for b in m["blocks"]:
        k.blocks.append(Block("MinidoracatKnoxPass_barrier2", b["block"], b["width"], b["face"], names[b["width"]],
                              {e["slot"]: _sm(e["modelScript"], e) for e in b["spriteModels"].values()},
                              {int(c["slot"]): REPO / c["file"] for c in b["cells"].values()}))
    for name, v in m["models"].items():
        ms = v["model_script"]
        k.models.append((name, ms["mesh"], ms["texture"], not ms["static"], REPO / v["glb"], _ship(v["ship"])))
    for name, v in m["entities"].items():
        k.icons[name] = (REPO / v["icon"], _ship(v["icon_ship"]))
        k.entities[name] = (None, v["width"], v["health"])
    return k


def _roll2f() -> Kind:
    m = _manifest("roll2f")
    styles = m["styles"]
    k = Kind("roll2f", "Knox Pass Two-Story Roll Door", tuple(m["widths"]), tuple(m["faces"]), False,
             [(f"MinidoracatKnoxPass_roll2f_{s.lower()}", NUMBERS[f"MinidoracatKnoxPass_roll2f_{s.lower()}"], s)
              for s in styles], frozenset(), paint=m["paint"])
    for b in m["blocks"]:
        k.blocks.append(Block(b["style_tileset"], b["style_block"], b["width"], b["face"], b["entity"],
                              {int(s): _sm(e["modelScript"], e) for s, e in b["spriteModels"].items()},
                              {int(s): REPO / p for s, p in b["placeholder_cells"].items()}))
        k.entities[b["entity"]] = (b["style"], b["width"], m["health"][str(b["width"])])
    for v in m["models"].values():
        f = v["model_script_fields"]
        k.models.append((v["model_script"], f["mesh"], f["texture"], not f["static"], REPO / v["source"], _ship(v["ship"])))
    k.textures = [(REPO / v["source"], _ship(v["ship"])) for v in m["textures"].values()]
    k.icons = {n: (REPO / v["source"], _ship(v["ship"])) for n, v in m["icons"].items()}
    return k


GATE_LOOKS = ("A", "B", "C", "D", "E")   # geometry looks (own models and reader pillars); painted skins reuse A's


def _gate() -> Kind:
    m = _manifest("gate")
    k = Kind("gate", "Knox Pass Gate", (6, 9), ("N", "W", "S", "E"), True,
             [(v["name"], NUMBERS[v["name"]], lk) for lk, v in m["tilesets"].items()],
             frozenset(lk for lk in m["tilesets"] if m["skins"].get(lk, {}).get("base", lk) in ("A", "C")),
             base={s: v["base"] for s, v in m["skins"].items()}, paint={s: v["paint"] for s, v in m["skins"].items()})
    for b in m["blocks"]:
        slots = {int(s): v for s, v in b["slots"].items()}
        k.blocks.append(Block(b["tileset"], b["blockInTileset"], b["width"], b["face"], b["entity"],
                              {s: _sm(v["spriteModel"]["model"], v["spriteModel"]) for s, v in slots.items()
                               if v.get("spriteModel")},
                              {s: REPO / v["cell"] for s, v in slots.items() if v.get("cell")}))
    for v in m["models"].values():
        ms = v["modelScript"]
        k.models.append((ms["name"], ms["mesh"], ms["texture"], True, REPO / v["src"], _ship(v["ship"])))
    for v in m["posts"].values():
        ms = v["modelScript"]
        k.models.append((ms["name"], ms["mesh"], ms["texture"], False, REPO / v["src"], _ship(v["ship"])))
    for lk, v in m["reader_mount"].items():   # placed by ReaderPost.lua on end A (texture per reader colour)
        k.models.append((f"MinidoracatKnoxPass_ReaderPillar{lk}", v["modelScript"]["mesh"],
                         "WorldItems/MinidoracatKnoxPassReader", False, REPO / v["src"], _ship(v["ship"])))
    k.textures = [(REPO / v["src"], _ship(v["ship"])) for v in m["textures"].values()]
    for n, v in m["entities"].items():
        k.icons[n] = (REPO / v["icon"], _ship(v["ship"]))
        k.entities[n] = (v["look"], v["width"], v["health"])
    return k


def _slide() -> list[Kind]:
    """One kind per story x width group (scripts/blender/slide/spec.py); tileset variant = look + side (AL, ABlackR).
    A painted look (ABlack) = its base look's models with its own atlas, the base recipe plus one can of paint."""
    m = _manifest("slide")
    out = []
    for key, kv in m["kinds"].items():
        sets = {t: v for t, v in m["tilesets"].items() if v["kind"] == key}
        mounts = {v["readerMount"] for v in sets.values()}
        assert len(mounts) == 1, f"{key}: Lua carries one reader pillar look per def, got {mounts}"
        k = Kind(key, "Knox Pass Sliding Gate", tuple(kv["widths"]), ("N", "W", "S", "E"), True,
                 [(t, NUMBERS[t], v["variant"]) for t, v in sets.items()],
                 frozenset(v["variant"] for v in sets.values() if v["seeThrough"]),
                 base={v["variant"]: v["base"] for v in sets.values() if "base" in v},
                 paint={v["variant"]: v["paint"] for v in sets.values() if "paint" in v},
                 story=kv["story"], pillar=len(GATE_LOOKS) + mounts.pop())
        if not out:   # one atlas per look, shared by every kind
            k.textures = [(REPO / v["src"], _ship(v["ship"])) for v in m["textures"].values()]
        for b in (b for b in m["blocks"] if b["kind"] == key):
            slots = {int(s): v for s, v in b["slots"].items()}
            k.blocks.append(Block(b["tileset"], b["blockInTileset"], b["width"], b["face"], b["entity"],
                                  {s: _sm(v["spriteModel"]["model"], v["spriteModel"]) for s, v in slots.items()
                                   if v.get("spriteModel")},
                                  {s: REPO / v["cell"] for s, v in slots.items() if v.get("cell")},
                                  tuple(b["stow"]), b["stowHead"]))
        for animated, group in ((True, "models"), (False, "posts")):
            for v in (v for v in m[group].values() if v["kind"] == key):
                ms = v["modelScript"]
                k.models.append((ms["name"], ms["mesh"], ms["texture"], animated, REPO / v["src"], _ship(v["ship"])))
        for n, v in m["entities"].items():
            if v["kind"] == key:
                k.icons[n] = (REPO / v["icon"], _ship(v["ship"]))
                k.entities[n] = (v["variant"], v["width"], v["health"])
        out.append(k)
    return out


@cache
def kinds() -> tuple[Kind, ...]:
    out = _barrier2(), _roll2f(), _gate(), *_slide()
    for kind in out:
        kind.models += [_fast_model(m) for m in kind.models if m[3]]
    return out


def variant_of(kind: Kind, tileset: str):
    return next(v for t, _, v in kind.tilesets if t == tileset)


def host_lane(width: int) -> int:
    """Lane (1-based) that hosts the animated model: the middle, past the centre line on even widths (Lua KP.hostLane)."""
    return width // 2 + 1


def stow_host(width: int) -> int:
    """Stow tile (1 = next to the stow end) that keeps the marker drawing the open leaf (Lua KP.stowHost)."""
    return width // 2


def hosted(b: Block) -> dict[int, tuple]:
    """The block's spriteModels as shipped: the manifest hangs the animated model on lane 1 (slots 0 / OPEN, poses);
    move the rest models to HOST / HOST + OPEN and re-base them and the poses on the host lane: spriteModels translate
    is the world offset (x, -, y) from the hosting square to the model origin, so subtract (host - lane 1). A sliding
    gate's marker gets the same rest models and poses, moved by the manifest's stow-host offset (its open leaf on
    STOW_HOST + OPEN, not shipped itself)."""
    k = host_lane(b.width) - 1
    dx, dy = ALONG[b.face][0] * k, ALONG[b.face][1] * k

    def mv(v: tuple) -> tuple:
        return (v[0], (v[1][0] - dx, v[1][1], v[1][2] - dy), *v[2:])

    out = {s: v for s, v in b.sm.items() if s in (END_A, END_B)}
    out[HOST], out[HOST + OPEN] = mv(b.sm[0]), mv(b.sm[OPEN])
    out |= {s: mv(v) for s, v in b.sm.items() if s >= POSE_OPEN}
    if b.stow:
        d = [p - q for p, q in zip(b.sm[STOW_HOST + OPEN][1], b.sm[OPEN][1])]
        for s, o in mark_slots():
            v = b.sm[o]
            out[s] = (v[0], tuple(round(p + q, 4) for p, q in zip(v[1], d)), *v[2:])
    return out


def mark_slots() -> list[tuple[int, int]]:
    """(slot hosted on a sliding gate's marker, the manifest lane-1 slot it shows)."""
    return [(STOW_REST, 0), (STOW_REST + OPEN, OPEN)] + [
        (STOW_POSE + base - POSE_OPEN + k, base + k) for base in (POSE_OPEN, POSE_CLOSE) for k in range(STOW_POSES)]



# ---- recipes ----------------------------------------------------------------------------------------------------
# 2026-10-08 design (temp/design-knoxpass-r4): barrier2 = boom barrier kit + parts; roll2f = the one-story roll door of
# the same width x2 (build_barrier_tiles.py ROLLDOOR_RECIPE), time x1.5, MetalWelding 4; gate 9 wide = 6 wide x1.5,
# iron looks MetalWelding 5 (vanilla double wire gate is 5), wood looks Woodwork 5, E also welds its iron bands.
# 2026-11-23 sliding gates: two-story = the same look's gate per 3 tiles of width (3 and 4 wide = 1, 6 wide = 2) with
# MetalBar (the rail) for the hinges; one-story = half of everything, skill 4. F = C's pipes + A's wire, G = A +
# barbed wire.
ROLL_ONE_STORY = {3: (300, 6, 6, 4, 4, 4), 4: (400, 8, 8, 5, 5, 5), 6: (600, 12, 12, 8, 8, 8), 9: (900, 18, 18, 12, 12, 12)}
SCREWDRIVER = "item 1 tags[base:screwdriver] mode:keep flags[Prop1;MayDegradeVeryLight]"
HAMMER = "item 1 tags[base:hammer] mode:keep flags[Prop1;MayDegradeVeryLight]"
PAINT_USES = 10   # one full can: vanilla paint UseDelta 0.1 (drainable.txt); a drainable input counts uses


def _item(n: int, full: str, tool: bool = False) -> str:
    return f"item {n} [{full}]" + (" flags[DontRecordInput]" if tool else "")


def recipe(kind: Kind, variant, width: int) -> tuple[dict, list[str]]:
    """(header fields in order, input lines): the base look's recipe, plus one can of paint for a painted variant."""
    head, inputs = _recipe(kind, kind.base.get(variant, variant), width)
    if variant in kind.paint:
        inputs.append(_item(PAINT_USES, f"Base.Paint{kind.paint[variant]}", True))
    return head, inputs


def _recipe(kind: Kind, variant, width: int) -> tuple[dict, list[str]]:
    if kind.key == "barrier2":
        n = {6: 1, 9: 1.5}[width]
        return ({"timedAction": "BuildWoodenStructureMedium", "time": {6: 250, 9: 350}[width], "category": "KnoxPassGates",
                 "Tags": "Furniture"},
                [SCREWDRIVER, _item(1, "MinidoracatKnoxPass.BoomBarrierKit"), _item(round(4 * n), "Base.MetalPipe"),
                 _item(round(2 * n), "Base.SheetMetal"), _item(2, "Base.Wire")])
    if kind.key == "roll2f":
        time, torch, rods, sheet, pipe, hinge = ROLL_ONE_STORY[width]
        return ({"timedAction": "BuildWallMetal", "time": time * 3 // 2, "category": "KnoxPassGates",
                 "SkillRequired": "MetalWelding:4", "xpAward": f"MetalWelding:{time * 3 // 20}"},
                [_item(torch * 2, "Base.BlowTorch", True), _item(rods * 2, "Base.WeldingRods", True),
                 _item(sheet * 2, "Base.SheetMetal"), _item(pipe * 2, "Base.MetalPipe"), _item(hinge * 2, "Base.Hinge")])
    if kind.story:
        look, s, half = variant[:-1], max(1, round(width / 3)), kind.story == 1
        n = lambda q: q * s // (2 if half else 1)  # noqa: E731
        if look == "D":
            return ({"timedAction": "BuildWallHammer", "time": n(450), "category": "KnoxPassGates",
                     "SkillRequired": f"Woodwork:{4 if half else 5}", "xpAward": f"Woodwork:{n(450) // 10}"},
                    [HAMMER, _item(n(12), "Base.Plank"), _item(n(16), "Base.Nails"), _item(n(2), "Base.MetalBar")])
        wire = [_item(n(4), "Base.Wire")]
        extra = {"A": wire, "B": [_item(n(4), "Base.SheetMetal")], "C": [], "F": wire,
                 "G": wire + [_item(n(2), "Base.BarbedWire")]}[look]
        return ({"timedAction": "BuildWallMetal", "time": n(450), "category": "KnoxPassGates",
                 "SkillRequired": f"MetalWelding:{4 if half else 5}", "xpAward": f"MetalWelding:{n(450) // 10}"},
                [_item(n(10), "Base.BlowTorch", True), _item(n(10), "Base.WeldingRods", True),
                 _item(n(12 if look in "CF" else 8), "Base.MetalPipe"), _item(n(2), "Base.MetalBar")] + extra)
    s = {6: 2, 9: 3}[width]                  # halves: 6 wide = 2, 9 wide = 3
    time = {6: 900, 9: 1200}[width]
    xp = time // 10
    if variant in ("A", "B", "C"):
        extra = {"A": [_item(4 * s, "Base.Wire")], "B": [_item(4 * s, "Base.SheetMetal")], "C": []}[variant]
        return ({"timedAction": "BuildWallMetal", "time": time, "category": "KnoxPassGates",
                 "SkillRequired": "MetalWelding:5", "xpAward": f"MetalWelding:{xp}"},
                [_item(10 * s, "Base.BlowTorch", True), _item(10 * s, "Base.WeldingRods", True),
                 _item((12 if variant == "C" else 8) * s, "Base.MetalPipe"), _item(2 * s, "Base.Hinge")] + extra)
    if variant == "D":
        return ({"timedAction": "BuildWallHammer", "time": time, "category": "KnoxPassGates",
                 "SkillRequired": "Woodwork:5", "xpAward": f"Woodwork:{xp}"},
                [HAMMER, _item(12 * s, "Base.Plank"), _item(16 * s, "Base.Nails"), _item(2 * s, "Base.Hinge")])
    return ({"timedAction": "BuildWallHammer", "time": time, "category": "KnoxPassGates",
             "SkillRequired": "Woodwork:5;MetalWelding:2", "xpAward": f"Woodwork:{xp};MetalWelding:{5 * s * 2}"},
            [HAMMER, _item(2 * s, "Base.BlowTorch", True), _item(2 * s, "Base.WeldingRods", True),
             _item(16 * s, "Base.Plank"), _item(16 * s, "Base.Nails"), _item(2 * s, "Base.Hinge"),
             _item(3 * s, "Base.IronBand"), _item(4 * s, "Base.Stone2")])


def display_key(kind: Kind, variant, width: int) -> str:
    if kind.story:
        return f"IGUI_KnoxPass_Slide{kind.story}_{variant[:-1]}{width}{variant[-1]}"
    return {"barrier2": f"IGUI_KnoxPass_Barrier2_{width}", "roll2f": f"IGUI_KnoxPass_Roll2F_{variant}{width}",
            "gate": f"IGUI_KnoxPass_Gate_{variant}{width}"}[kind.key]


# ---- sliding gate names ---------------------------------------------------------------------------------------------
# 84 build-menu names x 16 languages are one sentence of four parts, so they are composed here (as gen_colors.py does
# for the recipe names). language -> (sentence, one / two story, stows left / right, looks in SLIDE_NAME_LOOKS order)
TRANSLATE = MEDIA / "lua" / "shared" / "Translate"
SLIDE_NAME_LOOKS = ("A", "B", "C", "D", "F", "G", "ABlack")
_ES = ("Portón corredizo de {story}, {width} de ancho, abre a la {side} ({look})", ("un piso", "dos pisos"),
       ("izquierda", "derecha"), ("malla metálica", "chapa de acero", "barrotes de hierro", "tablones de madera",
                                  "amarillo industrial", "malla con alambre de púas", "malla metálica negra"))
_PT = ("Portão de Correr de {story}, {width} de largura, abre para a {side} ({look})", ("Um Andar", "Dois Andares"),
       ("esquerda", "direita"), ("Tela de Arame", "Chapa de Aço", "Barras de Ferro", "Tábuas de Madeira",
                                 "Amarelo Industrial", "Tela com Arame Farpado", "Tela de Arame Preta"))
SLIDE_NAMES = {
    "AR": _ES, "ES": _ES, "ES_CL": _ES, "ES_MX": _ES, "PT": _PT, "PTBR": _PT,
    "CH": ("{story}滑動大門 {width} 格寬，往{side}收（{look}）", ("一層樓", "兩層樓"), ("左", "右"),
           ("鐵網", "鋼板", "鐵欄杆", "木板", "工業黃", "帶刺鐵絲網", "黑色鐵網")),
    "CN": ("{story}滑动大门 {width} 格宽，往{side}收（{look}）", ("一层楼", "两层楼"), ("左", "右"),
           ("铁网", "钢板", "铁栏杆", "木板", "工业黄", "带刺铁丝网", "黑色铁网")),
    "DE": ("{story} Schiebetor, {width} breit, öffnet nach {side} ({look})", ("Einstöckiges", "Zweistöckiges"),
           ("links", "rechts"), ("Maschendraht", "Stahlblech", "Eisenstäbe", "Holzbretter", "Industriegelb",
                                 "Maschendraht mit Stacheldraht", "Maschendraht in Schwarz")),
    "EN": ("{story} Sliding Gate, {width} wide, opens {side} ({look})", ("One-Story", "Two-Story"), ("left", "right"),
           ("Chain-link", "Steel Plate", "Iron Bars", "Wooden Planks", "Industrial Yellow", "Barbed Wire", "Black Chain-link")),
    "FR": ("Portail coulissant {story}, largeur {width}, ouverture à {side} ({look})", ("1 étage", "2 étages"),
           ("gauche", "droite"), ("grillage", "tôle d'acier", "barreaux de fer", "planches de bois", "jaune industriel",
                                  "grillage barbelé", "grillage noir")),
    "JP": ("{story}スライドゲート {width} マス幅・{side}開き（{look}）", ("1 階建て", "2 階建て"), ("左", "右"),
           ("金網", "鋼板", "鉄柵", "木の板", "工業用イエロー", "有刺鉄線", "ブラックの金網")),
    "KO": ("{story} 높이의 미닫이 대문, 폭 {width}, {side}으로 열림 ({look})", ("1층", "2층"), ("왼쪽", "오른쪽"),
           ("철망", "강철판", "쇠창살", "나무 판자", "산업용 노란색", "가시철조망", "검은색 철망")),
    "PL": ("{story} brama przesuwna, szer. {width}, otwiera się w {side} ({look})", ("Parterowa", "Piętrowa"),
           ("lewo", "prawo"), ("siatka", "blacha stalowa", "żelazne pręty", "deski", "żółć przemysłowa",
                               "siatka z drutem kolczastym", "czarna siatka")),
    "RU": ("{story} откатные ворота, ширина {width}, открываются {side} ({look})", ("Одноэтажные", "Двухэтажные"),
           ("влево", "вправо"), ("сетка-рабица", "стальной лист", "железные прутья", "доски", "промышленные жёлтые",
                                 "сетка с колючей проволокой", "чёрная сетка-рабица")),
    "TR": ("{story} Sürgülü Kapı, {width} kare genişliğinde, {side} açılır ({look})", ("Tek Katlı", "İki Katlı"),
           ("sola", "sağa"), ("Tel Örgü", "Çelik Levha", "Demir Parmaklık", "Ahşap Kalas", "Endüstriyel Sarı",
                              "Dikenli Tel", "Siyah Tel Örgü")),
}


def ig_ui_with_slide_names(lang: str, text: str) -> str:
    """IG_UI.json with the sliding gate names: hand-written entries keep their order, the names follow Kind_Slide."""
    sentence, stories, sides, looks = SLIDE_NAMES[lang]
    look = dict(zip(SLIDE_NAME_LOOKS, looks, strict=True))
    names = {display_key(k, v, w): sentence.format(story=stories[k.story - 1], look=look[v[:-1]], width=w,
                                                   side=sides["LR".index(v[-1])])
             for k in kinds() if k.story for _, _, v in k.tilesets for w in k.widths}
    out = {}
    for key, value in json.loads(text).items():
        if not re.match(r"IGUI_KnoxPass_Slide\d_", key):
            out[key] = value
            if key == "IGUI_KnoxPass_Kind_Slide":
                out |= names
    assert names.keys() <= out.keys(), f"{lang}/IG_UI.json has no IGUI_KnoxPass_Kind_Slide"
    return json.dumps(out, ensure_ascii=False, indent=4) + "\n"


# Two-story roll door dismantle refund (Lua Core.lua KP.ROLL2F_REFUND, Barrier.lua B.dismantle): its lanes are IsoDoors with
# no buildMaterials, so the refund is what a build records from the recipe (ISBuildingObject.lua:353-367
# getAllRecordedConsumedItems: no mode:keep tool, no DontRecordInput), the same for every style of a width.
REFUND_BEGIN, REFUND_END = "-- BEGIN build_model_gates.py ROLL2F_REFUND\n", "-- END build_model_gates.py ROLL2F_REFUND\n"


def recorded(inputs: list[str]) -> dict[str, int]:
    return {full: int(n) for line in inputs if "mode:keep" not in line and "DontRecordInput" not in line
            for n, full in [re.match(r"item (\d+) \[([\w.]+)\]$", line).groups()]}


def roll2f_refund() -> str:
    kind = next(k for k in kinds() if k.key == "roll2f")
    per = {}
    for variant, width, _ in kind.entities.values():
        mats = recorded(recipe(kind, variant, width)[1])
        assert per.setdefault(width, mats) == mats, (width, variant)
    rows = "".join(f"    [{w}] = {{ " + ", ".join(f'["{t}"] = {n}' for t, n in per[w].items()) + " },\n" for w in kind.widths)
    return REFUND_BEGIN + "KP.ROLL2F_REFUND = {\n" + rows + "}\n" + REFUND_END


def core_lua_with_refund(lua: str) -> str:
    i, j = lua.index(REFUND_BEGIN), lua.index(REFUND_END) + len(REFUND_END)
    return lua[:i] + roll2f_refund() + lua[j:]


# ---- tiles ------------------------------------------------------------------------------------------------------
def edge_of(face: str) -> str:
    return "N" if face in ("N", "S") else "W"


def door_sound(kind: Kind, variant) -> str:
    if kind.key == "gate":   # painted skins sound like their base look
        return DOOR_SOUND[kind.base.get(variant, variant)]
    return DOOR_SOUND["slide" if kind.story else kind.key]


def slot_props(kind: Kind, variant, b: Block, slot: int) -> dict:
    edge = edge_of(b.face)
    if slot % OPEN in (0, 1, 2) and slot < 16:
        p = {f"door{edge}": "", "GarageDoor": str(slot % OPEN + 1 + (3 if slot >= OPEN else 0))}
        if variant in kind.see_through:
            p["doorTrans"] = ""
        return p | {"CustomName": kind.name, "DoorSound": door_sound(kind, variant), FIRE_PROP: FIRE}
    if kind.ends and slot in (END_A, END_B):
        return {"solid": "", "BlocksPlacement": "", "Facing": b.face, "CustomName": kind.name, FIRE_PROP: FIRE}
    if PLACEHOLDER <= slot < PLACEHOLDER + b.width:
        return {f"door{edge}": "", "CustomName": kind.name, FIRE_PROP: FIRE}
    if slot in b.stow:
        return {"CustomName": kind.name, FIRE_PROP: FIRE}
    return {}


# Reader on a gate post (ReaderPost.lua): the door-post reader would sit inside the 0.34-0.60 tile thick posts, so each
# look has its own model on the post faces, hosted on end A. Tiles carry no properties (like the reader tileset) and
# a transparent pack entry; Lua places them. index = colour * 32 + look * 4 + faceIdx (faces N W S E); look = GATE_LOOKS
# order, then the sliding gates' mounts (the gates' pillar models moved onto the slide posts; Kind.pillar)
PILLAR_TILESET, PILLAR_NUMBER, PILLAR_STRIDE = "MinidoracatKnoxPass_readerpillar", 13, 32
_spec = importlib.util.spec_from_file_location("kpbuild", SRC / "build.py")
COLORS = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(COLORS)               # the one colour table (build.py COLORS)


def reader_tex(c: int) -> str:
    return f"WorldItems/MinidoracatKnoxPassReader{COLORS.suffix(COLORS.COLORS[c][0])}"


@cache
def pillar_tiles() -> dict[int, tuple]:
    mount = _manifest("gate")["reader_mount"]
    looks = [(f"MinidoracatKnoxPass_ReaderPillar{lk}", mount[lk]["faces"]) for lk in GATE_LOOKS]
    looks += [(v["model"], v["faces"]) for v in _manifest("slide")["reader_mount"]]
    return {c * PILLAR_STRIDE + li * 4 + fi: (model, tuple(faces[f]["translate"]), tuple(faces[f]["rotate"]),
                                              reader_tex(c), None, None)
            for c in range(len(COLORS.COLORS)) for li, (model, faces) in enumerate(looks)
            for fi, f in enumerate(("N", "W", "S", "E"))}


# Upstairs wall (Barrier.lua): a two-story roll door or gate has objects on its ground floor only, so Lua puts this
# invisible wall on the gate line one floor up, over every lane and end. WallN / WallW = collideN/W + cutN/W + tile type
# wall (IsoWorld.java:894-918): it blocks walking, and IsoRegions counts the cut flags as a wall (IsoRegions.java:322-349),
# so the upstairs room closes. CarSlowFactor keeps cars from hitting it: the physics world builds walls on every floor,
# and a truck taller than one floor (F700 box truck) stuck under the open gate (tallcar-mp); a square carrying the
# property gets no wall / door physics (IsoChunk.calcPhysics), while cars read the property only on their own floor
# (BaseVehicle.breakingObjects / damageObjects), so nothing changes on the ground floor. The closed gate still stops
# cars with its ground-floor door. *Trans adds transparentN/W (sight passes) for the see-through looks (Lua
# KP.SEE_THROUGH). fireRequirement >= FIRE_IMMUNE_THRESHOLD keeps BurnWalls from turning it into a visible burnt wall
# (IsoGridSquare.java:301, 6296, 6341-6350). CantClimb: B42 lets a player climb any outdoor wall with no wall above it
# (IsoPlayer.canClimbOverWall, IsoPlayer.java:5529-5647), so from an upstairs balcony this wall would be climbable.
# Transparent pack entry. index = 2 * see-through + north
UPPER_TILESET, UPPER_NUMBER = "MinidoracatKnoxPass_upperwall", 14
TWO_STORY = ("roll2f", "gate")    # kinds that get the upstairs wall (Lua KP.MODEL_GATES upper = true)


def two_story(kind: Kind) -> bool:
    return kind.key in TWO_STORY or kind.story == 2


def upper_tiles() -> dict[int, dict]:
    return {i: {("WallN" if i % 2 else "WallW") + ("Trans" if i >= 2 else ""): "", "CarSlowFactor": "0",
                FIRE_PROP: FIRE, "CantClimb": ""} for i in range(4)}


def layout() -> dict[str, dict[int, tuple[tuple[str, ...], dict]]]:
    """tileset -> index -> (2D cell sources, props); only indices with a cell, props or (reader pillar) a pack entry."""
    out: dict = {}
    for kind in kinds():
        for b in kind.blocks:
            t = out.setdefault(b.tileset, {})
            v = variant_of(kind, b.tileset)
            for slot in range(STRIDE):
                p = slot_props(kind, v, b, slot)
                cell = b.cells.get(slot)
                if p or cell:
                    t[b.block * STRIDE + slot] = ((str(cell),) if cell else (), p)
            if b.stow:   # the stow host marker: transparent, no properties
                t[b.block * STRIDE + STOW_HOST] = ((), {})
    out[PILLAR_TILESET] = {i: ((), {}) for i in pillar_tiles()}
    out[UPPER_TILESET] = {i: ((), p) for i, p in upper_tiles().items()}
    return out


def tileset_specs() -> list[tuple[str, int, int]]:
    """(name, number, tile count = highest index used + 1, poses included)."""
    out = []
    for kind in kinds():
        for name, number, _ in kind.tilesets:
            last = max(b.block for b in kind.blocks if b.tileset == name)
            out.append((name, number, last * STRIDE + POSE_CLOSE + POSES + 1))
    return out + [(PILLAR_TILESET, PILLAR_NUMBER, max(pillar_tiles()) + 1),
                  (UPPER_TILESET, UPPER_NUMBER, len(upper_tiles()))]


def faces_rows(kind: Kind, b: Block) -> list[tuple[int, ...]]:
    lanes = [PLACEHOLDER + i for i in range(b.width)]
    a, z = ([END_A], [END_B]) if kind.ends else ([], [])
    row = a + lanes + z if b.face in ("N", "S") else z + lanes[::-1] + a
    row = list(b.stow[::-1]) + row if b.stow_head else row + list(b.stow)
    return [tuple(row)] if b.face in ("N", "S") else [(s,) for s in row]


# ---- spriteModels / model scripts / entities ----------------------------------------------------------------------
def _f3(v) -> str:
    return " ".join(f"{float(x):.4f}" for x in v)


def _sm_tile(i: int, model, tr, rot, tex, anim, t) -> str:
    lines = [f"            xy = {i % 8} {i // 8},", f"            modelScript = Base.{model},"]
    if tex:
        lines.append(f"            texture = {tex},")
    lines += [f"            translate = {_f3(tr)},", f"            rotate = {_f3(rot)},", "            scale = 1.0000,"]
    if anim:
        lines += [f"            animation = {anim},", f"            animationTime = {float(t or 0):.4f},"]
    return "        tile\n        {\n" + "\n".join(lines) + "\n        }\n"


def sprite_model_tilesets() -> list[str]:
    """One spriteModels 'tileset' block per tileset (same text layout as build_barrier_tiles.sm_tile), then the fast
    virtual tilesets (rest models only, FAST_SLOTS; model -> <model>Fast)."""
    blocks = []
    for kind in kinds():
        for name, _, _ in kind.tilesets:
            tiles = [_sm_tile(b.block * STRIDE + slot, *sm[slot])
                     for b in sorted((b for b in kind.blocks if b.tileset == name), key=lambda b: b.block)
                     for sm in (hosted(b),) for slot in sorted(sm)]
            blocks.append(f"    tileset\n    {{\n        name = {name},\n\n" + "".join(tiles) + "    }\n")
    tiles = [_sm_tile(i, *v) for i, v in sorted(pillar_tiles().items())]
    blocks.append(f"    tileset\n    {{\n        name = {PILLAR_TILESET},\n\n" + "".join(tiles) + "    }\n")
    for kind in kinds():
        for name, _, _ in kind.tilesets:
            tiles = [_sm_tile(b.block * STRIDE + slot, sm[slot][0] + "Fast", *sm[slot][1:])
                     for b in sorted((b for b in kind.blocks if b.tileset == name), key=lambda b: b.block)
                     for sm in (hosted(b),) for slot in FAST_SLOTS]
            blocks.append(f"    tileset\n    {{\n        name = {fast_tileset(name)},\n\n" + "".join(tiles) + "    }\n")
    return blocks


def model_script() -> str:
    out = []
    for kind in kinds():
        for name, mesh, tex, animated, _, _ in kind.models:
            if animated:
                out.append(f"    model {name}\n    {{\n        mesh = {mesh},\n        animationsMesh = {name},\n"
                           f"        texture = {tex},\n        shader = door,\n        static = false,\n"
                           "        scale = 1.0,\n        undoCoreScale = true,\n    }\n\n"
                           f"    animationsMesh {name}\n    {{\n        meshFile = {mesh},\n"
                           "        keepMeshAnimations = true,\n    }\n")
            else:
                out.append(f"    model {name}\n    {{\n        mesh = {mesh},\n        texture = {tex},\n"
                           "        static = true,\n        scale = 1.0,\n        undoCoreScale = true,\n    }\n")
    return "module Base\n{\n" + "\n".join(out) + "}\n"


def entity_path(kind: Kind) -> Path:
    return MEDIA / "scripts" / "entities" / f"entity_knoxpass_{kind.key}.txt"


def entity_script(kind: Kind) -> str:
    skins, ents = [], []
    for name, (variant, width, health) in kind.entities.items():
        blocks = sorted((b for b in kind.blocks if b.entity == name), key=lambda b: kind.faces.index(b.face))
        faces = []
        for b in blocks:
            rows = "".join(f"                    row = {' '.join(f'{b.tileset}_{b.block * STRIDE + s}' for s in r)},\n"
                           for r in faces_rows(kind, b))
            faces.append(f"            face {b.face}\n            {{\n                layer\n                {{\n{rows}"
                         "                }\n            }\n")
        head, inputs = recipe(kind, variant, width)
        hp = f"            health = {health},\n            skillBaseHealth = 0,\n" if kind.ends else ""
        skins.append(f"        entity ES_{name}\n        {{\n            LuaWindowClass = ISEntityWindow,\n"
                     f"            DisplayName = {display_key(kind, variant, width)},\n"
                     f"            Icon = media/{kind.icons[name][1]},\n        }}\n")
        ents.append(f"    entity {name}\n    {{\n        component UiConfig\n        {{\n            xuiSkin = default,\n"
                    f"            entityStyle = ES_{name},\n            uiEnabled = false,\n        }}\n\n"
                    f"        component SpriteConfig\n        {{\n{hp}            dontNeedFrame = true,\n"
                    f"            OnCreate = {ONCREATE},\n            OnIsValid = {ONISVALID},\n\n" + "\n".join(faces) + "        }\n\n"
                    "        component CraftRecipe\n        {\n"
                    + "".join(f"            {k} = {v},\n" for k, v in head.items())
                    + "            inputs\n            {\n" + "".join(f"                {i},\n" for i in inputs)
                    + "            }\n        }\n    }\n")
    return "module Base\n{\n    xuiSkin default\n    {\n" + "\n".join(skins) + "    }\n\n" + "\n".join(ents) + "}\n"


def assets() -> list[tuple[Path, Path]]:
    out = []
    for kind in kinds():
        out += [(src, MEDIA / ship) for *_, src, ship in kind.models]
        out += [(src, MEDIA / ship) for src, ship in kind.textures]
        out += [(src, MEDIA / ship) for src, ship in kind.icons.values()]
    return out


# Tiles that host a 3D model draw every frame instead of from the chunk FBO cache, like the vanilla animated fence
# gates (media/tileGeometry.txt fixtures_doors_fences_01 Translucent = true; TileGeometryFile.java:897-900 ->
# sprite.depthFlags 2 -> FBORenderCell.isObjectRenderLayer_Translucent). Reason (inference, not seen in game): a cached
# copy would be bound to its chunk's FBO area, and a 9-wide leaf or roll door crosses into the next chunk; the host's
# override also changes without the sprite changing (BarrierAnim.lua). The host is one of the middle pieces, which
# share slot 1 / 9, so every middle piece is Translucent (no 2D cell: nothing else to draw); lane 1 hosts nothing.
# doorTrans would do it too but also lets sight through a closed solid door (IsoDoor.TestVision, :1106-1160).
TILE_GEOMETRY = OUT / "common" / "media" / "tileGeometry.txt"


def tile_geometry() -> str:
    sets = []
    for kind in kinds():
        for name, _, _ in kind.tilesets:
            tiles = []
            for b in sorted((b for b in kind.blocks if b.tileset == name), key=lambda b: b.block):
                for slot in (1, OPEN + 1) + ((END_A, END_B) if kind.ends else ()):
                    i = b.block * STRIDE + slot
                    tiles.append(f"        tile\n        {{\n            xy = {i % 8}x{i // 8},\n\n"
                                 "            properties\n            {\n                Translucent = true,\n"
                                 "            }\n        }\n")
            sets.append(f"    tileset\n    {{\n        name = {name},\n\n" + "\n".join(tiles) + "    }\n")
    return "tileGeometry\n{\n    VERSION = 2,\n\n" + "\n".join(sets) + "}\n"


def write() -> None:
    MODELS_SCRIPT.write_text(model_script(), encoding="ascii", newline="\n")
    TILE_GEOMETRY.write_text(tile_geometry(), encoding="ascii", newline="\n")
    for kind in kinds():
        entity_path(kind).write_text(entity_script(kind), encoding="ascii", newline="\n")
    CORE_LUA.write_text(core_lua_with_refund(CORE_LUA.read_text(encoding="utf-8")), encoding="utf-8", newline="\n")
    for lang in SLIDE_NAMES:
        path = TRANSLATE / lang / "IG_UI.json"
        path.write_text(ig_ui_with_slide_names(lang, path.read_text(encoding="utf-8")), encoding="utf-8", newline="\n")


# ---- check ------------------------------------------------------------------------------------------------------
def check(tsets: dict[str, dict], sm_text: str, pack_names: set[str]) -> str:
    """Assert the shipped r4 assets; tsets = tiledef name -> tileset, sm_text = spriteModels.txt."""
    # tiledef: one tileset per style / look at its NUMBERS number, the reader pillars 13, the upstairs wall 14,
    # <= 512 tiles (IsoWorld.java:651-652); the numbers that shipped before the painted colours never move
    specs = tileset_specs()
    nums = {n: no for n, no, _ in specs}
    assert nums == NUMBERS | {PILLAR_TILESET: PILLAR_NUMBER, UPPER_TILESET: UPPER_NUMBER} and len(set(nums.values())) == len(nums)
    all_nums = {n: t["number"] for n, t in tsets.items()}
    assert set(all_nums.values()) == set(range(1, 100)) and len(all_nums) == 99, sorted(all_nums.values())
    shipped = {"MinidoracatKnoxPass_barrier2": 4, PILLAR_TILESET: 13, UPPER_TILESET: 14,
               **{f"MinidoracatKnoxPass_roll2f_{s}": 5 + i for i, s in enumerate(("industry", "green", "white"))},
               **{f"MinidoracatKnoxPass_gate_{lk.lower()}": 8 + i for i, lk in enumerate(GATE_LOOKS)}}
    assert all(nums[n] == no for n, no in shipped.items()), "a shipped tileset number moved: saved sprites would change"
    pillar = pillar_tiles()
    n_looks = len(GATE_LOOKS) + len(_manifest("slide")["reader_mount"])
    assert len(pillar) == len(COLORS.COLORS) * n_looks * 4 and n_looks * 4 <= PILLAR_STRIDE and not any(tsets[PILLAR_TILESET]["tiles"])
    assert all(f"{PILLAR_TILESET}_{i}" in pack_names for i in pillar)
    lay = layout()
    # upstairs wall: 0 W, 1 N, 2 / 3 the same with sight passing; no car physics; nothing else on the tile, empty 2D
    car = {"CarSlowFactor": "0", FIRE_PROP: FIRE, "CantClimb": ""}
    assert tsets[UPPER_TILESET]["tiles"] == [{"WallW": ""} | car, {"WallN": ""} | car, {"WallWTrans": ""} | car,
                                             {"WallNTrans": ""} | car], tsets[UPPER_TILESET]
    assert all(c == () for c, _ in lay[UPPER_TILESET].values()) and all(
        f"{UPPER_TILESET}_{i}" in pack_names for i in range(4)), "upstairs wall needs 4 transparent pack entries"
    for name, number, count in specs:
        t = tsets[name]
        assert (t["number"], len(t["tiles"])) == (number, count) and count <= 512, (name, t["number"], len(t["tiles"]))
        assert {i: p for i, p in enumerate(t["tiles"]) if p} == {i: p for i, (_, p) in lay[name].items() if p}, name
    # every block: lanes 0-2 / 8-10 = GarageDoor 1-6 on the face's edge, ends solid, placeholders without GarageDoor
    n_blocks = 0
    for kind in kinds():
        assert {(b.width, b.face) for b in kind.blocks} == {(w, f) for w in kind.widths for f in kind.faces}
        variant = {t: v for t, _, v in kind.tilesets}
        for b in kind.blocks:
            n_blocks += 1
            t, base, e = tsets[b.tileset]["tiles"], b.block * STRIDE, edge_of(b.face)
            assert b.block == kind.widths.index(b.width) * len(kind.faces) + kind.faces.index(b.face), b
            for slot, k in ((0, 1), (1, 2), (2, 3), (8, 4), (9, 5), (10, 6)):
                assert t[base + slot].get(f"door{e}") == "" and t[base + slot]["GarageDoor"] == str(k), (b, slot)
                assert not {"WallN", "WallW", "DoorWallN", "DoorWallW", "solid", "cutN", "cutW"} & t[base + slot].keys()
            for k in range(1, b.width + 1):
                p = t[base + PLACEHOLDER + k - 1]
                assert p.get(f"door{e}") == "" and "GarageDoor" not in p and "doorTrans" not in p, (b, k)
                assert f"{b.tileset}_{base + PLACEHOLDER + k - 1}" in pack_names, (b, k)
            for s in (END_A, END_B):
                assert ("solid" in t[base + s]) == kind.ends and (f"{b.tileset}_{base + s}" in pack_names) == kind.ends
            # sliding gate: one stow placeholder per lane, in the entity row past one end, nothing that blocks or
            # makes a door (Lua removes it); side R = side L's model turned 180 deg
            assert len(b.stow) == (b.width if kind.story else 0) and not set(b.stow) & set(range(PLACEHOLDER + b.width)), b
            for s in b.stow:
                assert t[base + s] == {"CustomName": kind.name, FIRE_PROP: FIRE}, (b, s)
                assert f"{b.tileset}_{base + s}" in pack_names, (b, s)
            assert (f"{b.tileset}_{base + STOW_HOST}" in pack_names) == bool(b.stow) and not t[base + STOW_HOST], b
            if b.stow:
                rows, n = [s for r in faces_rows(kind, b) for s in r], b.width
                assert len(rows) == 2 * n + 2 and (rows[:n][::-1] if b.stow_head else rows[-n:]) == list(b.stow), (b, rows)
                side = variant[b.tileset][-1]
                if side == "R":
                    left = next(o for o in kind.blocks if (o.entity, o.face) == (b.entity[:-1] + "L", b.face))
                    assert b.sm[0][0] == left.sm[0][0] and b.stow_head != left.stow_head, b
                    assert [(x - y) % 360 for x, y in zip(b.sm[0][2], left.sm[0][2])] == [0, 180, 0], b
                # the drive cabinet stands on the end the leaf stows past (Lua KP.stowAtA; the reader takes the other)
                at_a = (b.face in "NW") == (side == "L")
                assert ["slidemotor" in b.sm[s][0] for s in (END_A, END_B)] == [at_a, not at_a], b
                assert b.sm[END_A][0].replace("motor", "post") == b.sm[END_B][0].replace("motor", "post"), b
                assert b.stow_head == ((b.face in "NS") == at_a), b
            # manifest: model on lane 1 only: closed = Open t0, open = Close t0, 9 + 9 poses; ends static
            sm = b.sm
            assert set(sm) == {0, OPEN, *range(POSE_OPEN, POSE_OPEN + 9), *range(POSE_CLOSE, POSE_CLOSE + 9)} | (
                {END_A, END_B} if kind.ends else set()) | ({STOW_HOST + OPEN} if b.stow else set()), (b, sorted(sm))
            assert sm[0][4:] == ("Open", 0.0) and sm[OPEN][4:] == ("Close", 0.0), b
            for f in range(POSES + 1):
                assert sm[POSE_OPEN + f][4:] == sm[POSE_CLOSE + f][4:] == ("Open", f / POSES), (b, f)
                assert sm[POSE_OPEN + f][:3] == sm[0][:3], (b, f)   # texture may differ: barrier2 lights go green
            if variant[b.tileset] in kind.paint:   # a painted variant wears its own atlas on every model slot
                look = variant[b.tileset][:-1] if kind.story else variant[b.tileset]
                tex = {s[3] for s in sm.values()}
                assert len(tex) == 1 and next(iter(tex)).lower().endswith("_" + look.lower()), (b, tex)
            # shipped: rest models on HOST / HOST + OPEN, nothing on any lane tile, poses re-based with them
            h, (dx, dy) = hosted(b), (ALONG[b.face][0] * (b.width // 2), ALONG[b.face][1] * (b.width // 2))
            marks = {s for s, _ in mark_slots()} if b.stow else set()
            assert set(h) == set(sm) - {0, OPEN, STOW_HOST + OPEN} | {HOST, HOST + OPEN} | marks, (b, sorted(h))
            assert not {0, 1, 2, OPEN, OPEN + 1, OPEN + 2} & set(h) and not marks & (set(sm) | set(b.cells) | set(b.stow)), b
            for s, o in ((HOST, 0), (HOST + OPEN, OPEN), *((p, p) for p in sm if p >= POSE_OPEN)):
                tr = sm[o][1]
                assert h[s] == (sm[o][0], (tr[0] - dx, tr[1], tr[2] - dy), *sm[o][2:]), (b, s)
            if b.stow:   # the marker's models: the same model, at the same world point as from lane 1
                (ax, ay), (gx, gy), k = ALONG[b.face], GATE_DOOR[b.face], stow_host(b.width)
                past_a = (b.face in "NS") == b.stow_head
                ox, oy = ((-k - 1) * ax - gx, (-k - 1) * ay - gy) if past_a else ((b.width + k) * ax - gx, (b.width + k) * ay - gy)
                for s, o in mark_slots():
                    tr = sm[o][1]
                    assert h[s] == (sm[o][0], (round(tr[0] - ox, 4), tr[1], round(tr[2] - oy, 4)), *sm[o][2:]), (b, s, ox, oy)
                assert not any(base + s in lay[b.tileset] for s in marks) and max(marks) < STRIDE, b
    # host lane: 3 -> 2, 4 -> 3, 6 -> 4, 9 -> 5; re-based origin (spot values: same world point as lane 1's)
    assert [host_lane(w) for w in (3, 4, 6, 9)] == [2, 3, 4, 5] and [stow_host(w) for w in (3, 4, 6)] == [1, 2, 3]
    spot = {("MinidoracatKnoxPass_barrier2", 9, "W"): (0, 0, 5), ("MinidoracatKnoxPass_gate_a", 9, "S"): (5, 0, -1),
            ("MinidoracatKnoxPass_gate_a", 9, "E"): (-1, 0, -5), ("MinidoracatKnoxPass_roll2f_green", 4, "N"): (-2, 0, 0)}
    for kind in kinds():
        for b in kind.blocks:
            if (b.tileset, b.width, b.face) in spot:
                assert hosted(b)[HOST][1] == spot.pop((b.tileset, b.width, b.face)), b
    assert not spot, spot
    # spriteModels: the generated blocks, in order, after the existing tilesets
    gen = sprite_model_tilesets()
    assert sm_text.endswith("\n" + "\n".join(gen) + "}\n"), "r4 spriteModels are stale: rerun the builder"
    # model scripts cover every spriteModel; animated ones have animationsMesh; files copied
    ms = MODELS_SCRIPT.read_text(encoding="ascii")
    assert ms == model_script(), "models_knoxpass_gates.txt is stale"
    assert TILE_GEOMETRY.read_text(encoding="ascii") == tile_geometry(), "tileGeometry.txt is stale"
    names = set(re.findall(r"^    model (\w+)", ms, re.M))
    used = {v[0] for kind in kinds() for b in kind.blocks for v in b.sm.values()}
    used |= {hosted(b)[s][0] + "Fast" for kind in kinds() for b in kind.blocks for s in FAST_SLOTS}
    assert used <= names | {"MinidoracatKnoxPass_BarrierCabinet"}, used - names
    # 加速：每個有動畫的模型都有 <名稱>Fast；clip 正常 6.0 s、加速 3.75 s（引擎 1.5 倍速：4 s／2.5 s）
    animated = [m for kind in kinds() for m in kind.models if m[3]]
    fast = {m[0] for m in animated if m[0].endswith("Fast")}
    assert fast == {m[0] + "Fast" for m in animated if m[0] not in fast}, sorted(fast)
    for name, _, _, _, src, _ in animated:
        assert clip_seconds(src) == {FAST_CLIP_S if name in fast else CLIP_S}, (name, clip_seconds(src))
    for src, dst in assets():
        assert dst.read_bytes() == src.read_bytes(), f"{dst} differs from {src}"
    # entities: faces per the contract, recipe header, icon 64 px
    from PIL import Image
    for kind in kinds():
        text = entity_path(kind).read_text(encoding="ascii")
        assert text == entity_script(kind), f"{entity_path(kind).name} is stale"
        assert "GarageDoor" not in text and text.count(f"OnCreate = {ONCREATE},") == len(kind.entities)
        assert text.count(f"OnIsValid = {ONISVALID},") == len(kind.entities)
        for name in kind.entities:
            with Image.open(kind.icons[name][0]) as im:
                assert im.size == (64, 64) and im.getbbox(), name
    # Lua Core.lua: same tilesets, widths, faces, health, ends
    lua = CORE_LUA.read_text(encoding="utf-8")
    assert core_lua_with_refund(lua) == lua, "Core.lua KP.ROLL2F_REFUND is stale: rerun the builder"
    lua_sets = dict(re.findall(r"^    (MinidoracatKnoxPass_\w+) = (\w+),", lua, re.M))
    slide = [k for k in kinds() if k.story]
    assert set(lua_sets) == {n for n, _, _ in specs} - {PILLAR_TILESET, UPPER_TILESET} - {
        t for k in slide for t, _, _ in k.tilesets}, sorted(lua_sets)
    # sliding gates: Lua builds the tileset names from its defs x SLIDE_LOOKS x l / r; look -> "see" (sight passes:
    # doorTrans lanes, the see-through upstairs wall), "wood" (dismantled with a hammer, as its recipe builds) or ""
    m = re.search(r"^local SLIDE_LOOKS = \{ (.*) \}$", lua, re.M)
    lua_looks = dict(re.findall(r'(\w+) = "(\w*)"', m.group(1)))
    assert lua_looks == {v[:-1].lower(): "wood" if "hammer" in recipe(k, v, k.widths[0])[1][0] else
                         "see" if v in k.see_through else "" for k in slide for _, _, v in k.tilesets}, lua_looks
    assert tuple(lua_looks) == SLIDE_LOOKS and len({(k.story, k.key) for k in slide}) == 4
    assert '"MinidoracatKnoxPass_slide" .. def.story .. "_" .. look .. def.group .. side' in lua
    assert ("for _, def in ipairs({ " + ", ".join(f"SLIDE{k.story}_{k.key.split('w')[1]}" for k in slide) + " }) do") in lua
    assert all(not (v in k.see_through and "hammer" in recipe(k, v, k.widths[0])[1][0]) for k in slide for _, _, v in k.tilesets)
    assert f'KP.UPPER_WALL_TILESET = "{UPPER_TILESET}"' in lua
    assert re.search(rf"^KP\.GATE_SLOT = \{{ .*\bHOST = {HOST}, STOW_HOST = {STOW_HOST}, STOW_REST = {STOW_REST}, .*"
                     rf"\bSTOW_POSE = {STOW_POSE}, POSE_CLOSE = {POSE_CLOSE} \}}", lua, re.M) and (
        "function KP.hostLane(width)\n    return math.floor(width / 2) + 1\nend" in lua) and (
        "function KP.stowHost(width)\n    return math.floor(width / 2)\nend" in lua), "Lua KP.GATE_SLOT / KP.hostLane / KP.stowHost"
    see = {t for k in kinds() if k.key in TWO_STORY for t, _, v in k.tilesets if v in k.see_through and v not in k.base}
    m = re.search(r"^KP\.SEE_THROUGH = \{ (.*) \}$", lua, re.M)
    assert m and set(re.findall(r"(MinidoracatKnoxPass_\w+) = true", m.group(1))) == see, f"Lua KP.SEE_THROUGH != {see}"
    assert f'KP.READER_PILLAR_TILESET = "{PILLAR_TILESET}"' in lua and f"KP.READER_PILLAR_STRIDE = {PILLAR_STRIDE}" in lua
    assert f"KP.READER_PILLAR_LOOKS = {n_looks}" in lua, "Lua KP.READER_PILLAR_LOOKS (orphan reader sweep, ReaderPost.lua)"
    assert ('string.match(spriteName, "^MinidoracatKnoxPass_(.+)$")' in lua
            and '"MinidoracatKnoxPassFast_" .. rest' in lua), "Lua KP.fastTwin no longer matches fast_tileset()"
    gate = kinds()[2]
    assert re.search(r'KP\.GATE_LOOKS = \{ ' + ", ".join(f'"{t}"' for t, _, v in gate.tilesets if v in GATE_LOOKS) + r" \}", lua)
    # painted skins: Lua KP.GATE_SKIN maps every KP.MODEL_GATES tileset named gate_a<colour> to look A (reader pillar,
    # see-through upstairs wall), so those tilesets must be exactly the skins, all of look A
    assert ('if string.match(ts, "^MinidoracatKnoxPass_gate_a%l") then KP.GATE_SKIN[ts] = "MinidoracatKnoxPass_gate_a" end'
            in lua), "Lua KP.GATE_SKIN no longer derives the skins from KP.MODEL_GATES"
    assert {t for t, _, v in gate.tilesets if v in gate.base} == {
        t for t in lua_sets if re.match(r"MinidoracatKnoxPass_gate_a[a-z]", t)} and set(gate.base.values()) == {"A"}
    for kind in kinds():
        for name, _, _ in kind.tilesets:
            group = kind.key.split("w")[1] if kind.story else None
            d = re.search(rf"^local {f'SLIDE{kind.story}_{group}' if kind.story else lua_sets[name]} = \{{(.*?)\}}\n(?!\s)",
                          lua, re.M | re.S).group(1)
            assert re.search(r"widths = \{ " + ", ".join(map(str, kind.widths)) + r" \}", d), (name, d)
            assert re.search(r"faces = \{ " + ", ".join(f'"{f}"' for f in kind.faces) + r" \}", d), (name, d)
            assert re.search(rf"ends = {str(kind.ends).lower()}", d), (name, d)
            assert ("upper = true" in d) == two_story(kind), (name, d)
            assert kind.pillar is None or f"pillar = {kind.pillar}" in d, (name, d)
            assert not kind.story or f'story = {kind.story}, group = "{group}"' in d, (name, d)
            for w in kind.widths:
                hp = {h for (v, wd, h) in kind.entities.values() if wd == w}
                assert len(hp) == 1 and f"[{w}] = {hp.pop()}" in d, (name, w)
    assert set(SLIDE_NAMES) == {d.name for d in TRANSLATE.iterdir()}, "a language has no sliding gate names"
    for lang in SLIDE_NAMES:
        text = (TRANSLATE / lang / "IG_UI.json").read_text(encoding="utf-8")
        assert ig_ui_with_slide_names(lang, text) == text, f"{lang}/IG_UI.json sliding gate names are stale: rerun the builder"
    return f"r4 {len(specs)} tilesets / {n_blocks} blocks / {sum(len(k.entities) for k in kinds())} entities"
