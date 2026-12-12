"""Knox Pass fences: tileset 99, spriteModels, model/entity scripts and 16-language build-menu names.

Imported by build_barrier_tiles.py alongside build_model_gates.py (MG). Sources are the Blender deliverables
under scripts/blender/fence/ (spec.py + manifest.json). Never produces tileGeometry.txt entries (fences bake
into the chunk FBO cache without Translucent).
"""
from __future__ import annotations

import importlib.util
import json
import re
from functools import cache
from pathlib import Path

from PIL import Image

REPO = Path(__file__).resolve().parent.parent
SRC = REPO / "scripts" / "blender" / "fence"
OUT = REPO / "MOD/MinidoracatKnoxPassFor42/Contents/mods/MinidoracatKnoxPassFor42"
MEDIA = OUT / "42" / "media"
MODELS_SCRIPT = MEDIA / "scripts" / "models_knoxpass_fence.txt"
ENTITY_SCRIPT = MEDIA / "scripts" / "entities" / "entity_knoxpass_fence.txt"
CORE_LUA = MEDIA / "lua" / "shared" / "MinidoracatKnoxPass" / "Core.lua"
TRANSLATE = MEDIA / "lua" / "shared" / "Translate"
TILE_GEOMETRY = OUT / "common" / "media" / "tileGeometry.txt"

_spec = importlib.util.spec_from_file_location("knoxpass_fence_spec", SRC / "spec.py")
FS = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(FS)

TILESET = FS.TILESET
NUMBER = FS.TILESET_NUMBER
STRIDE = FS.STRIDE
CUSTOM_NAME = "Knox Pass Fence"
FIRE_PROP = "fireRequirement"
FIRE = "900000"
ONCREATE = "MinidoracatKnoxPass.Fence.onCreate"
ONISVALID = "MinidoracatKnoxPass.Barrier.onIsValid"

HAMMER = "item 1 tags[base:hammer] mode:keep flags[Prop1;MayDegradeVeryLight]"
PAINT_USES = 10

# Per-look sounds and materials (2026-12-05 user rulings, open-issues.md + fence plan section 3)
THUMP_SOUND = {
    "A": "ZombieThumpChainlinkFence",
    "ABlack": "ZombieThumpChainlinkFence",
    "F": "ZombieThumpChainlinkFence",
    "G": "ZombieThumpChainlinkFence",
    "B": "ZombieThumpMetal",
    "C": "ZombieThumpMetalPoleFence",
    "D": "ZombieThumpWood",
    "E": "ZombieThumpWood",
}
BREAK_SOUND = {
    "A": "BreakBarricadeMetal",
    "ABlack": "BreakBarricadeMetal",
    "B": "BreakBarricadeMetal",
    "C": "BreakBarricadeMetal",
    "F": "BreakBarricadeMetal",
    "G": "BreakBarricadeMetal",
    "D": "BreakBarricadePlank",
    "E": "BreakBarricadePlank",
}
MATERIAL = {
    "A": "MetalWire",
    "ABlack": "MetalWire",
    "F": "MetalWire",
    "G": "MetalWire",
    "B": "MetalPlates",
    "C": "MetalBars",
    "D": "Wood",
    "E": "Wood",
}
# Only un-razored one-story metal fences get FenceTypeHigh (user ruling: Bandits vault these, climb sound matches).
FENCE_TYPE_HIGH = {
    "A": "Metal",
    "ABlack": "Metal",
    "F": "Metal",
    "G": "Metal",
    "B": "Metal",
    "C": "MetalGate",
}


@cache
def _manifest() -> dict:
    return json.loads((SRC / "manifest.json").read_text(encoding="utf-8"))


def _groups() -> list[dict]:
    return _manifest()["groups"]


def _item(n: int, full: str, tool: bool = False) -> str:
    return f"item {n} [{full}]" + (" flags[DontRecordInput]" if tool else "")


def tile_props(look: str, story: int, razor: bool, face: str) -> dict[str, str]:
    """Contract tile properties for a fence tile on N or W face (variant and placeholder share the same props)."""
    see = look in FS.SEE_THROUGH
    wall_flag = f"Wall{face}{'Trans' if see else ''}"
    props: dict[str, str] = {
        wall_flag: "",
        "NoWallLighting": "",
        FIRE_PROP: FIRE,
        "ThumpSound": THUMP_SOUND[look],
        "Material": MATERIAL[look],
        "CanScrap": "",
        "CustomName": CUSTOM_NAME,
    }
    if see:
        props["SpearOnlyAttackThrough"] = ""
    if razor or story == 2:
        props["CantClimb"] = ""
    if (not razor) and story == 1 and look in FENCE_TYPE_HIGH:
        props["FenceTypeHigh"] = FENCE_TYPE_HIGH[look]
    return props


def recipe(look: str, story: int, razor: bool) -> tuple[dict, list[str]]:
    """Per-tile CraftRecipe (plan section 6): story 2 doubles materials/time and +1 skill; razor adds wire+barbed."""
    s = story
    time = 200 * s
    xp = time // 10
    base = FS.PAINT[look][0] if look in FS.PAINT else look

    if base in ("D", "E"):
        skill = (3 if base == "D" else 4) + (story - 1)
        head = {
            "timedAction": "BuildWallHammer",
            "time": time,
            "category": "KnoxPassFences",
            "SkillRequired": f"Woodwork:{skill}",
            "xpAward": f"Woodwork:{xp}",
        }
        items: dict[str, int] = {
            "Base.Plank": (4 if base == "D" else 6) * s,
            "Base.Nails": (6 if base == "D" else 8) * s,
        }
        if base == "E":
            items["Base.IronBand"] = 1 * s
            items["Base.Stone2"] = 2 * s
        if razor:
            items["Base.BarbedWire"] = items.get("Base.BarbedWire", 0) + 2 * s
            items["Base.Wire"] = items.get("Base.Wire", 0) + 1 * s
        inputs = [HAMMER] + [_item(q, full) for full, q in items.items()]
        return head, inputs

    skill = (3 if base in ("A", "F", "G") else 4) + (story - 1)
    head = {
        "timedAction": "BuildWallMetal",
        "time": time,
        "category": "KnoxPassFences",
        "SkillRequired": f"MetalWelding:{skill}",
        "xpAward": f"MetalWelding:{xp}",
    }
    tools: dict[str, int] = {"Base.BlowTorch": 2 * s, "Base.WeldingRods": 2 * s}
    mats: dict[str, int] = {"Base.MetalPipe": (3 if base == "C" else 2) * s}
    if base in ("A", "F", "G"):
        mats["Base.Wire"] = 2 * s
    if base == "G":
        mats["Base.BarbedWire"] = 1 * s
    if base == "B":
        mats["Base.SheetMetal"] = 2 * s
    if base == "C":
        mats["Base.MetalBar"] = 1 * s
    if razor:
        mats["Base.BarbedWire"] = mats.get("Base.BarbedWire", 0) + 2 * s
        mats["Base.Wire"] = mats.get("Base.Wire", 0) + 1 * s
    if look in FS.PAINT:
        tools[f"Base.Paint{FS.PAINT[look][1]}"] = PAINT_USES
    inputs = [_item(q, full, True) for full, q in tools.items()] + [_item(q, full) for full, q in mats.items()]
    return head, inputs


# 16-language fence names (same pattern as build_model_gates.SLIDE_NAMES).
# language -> (kind_label, plain_sentence, razor_sentence, (story1, story2), looks in FS.LOOKS order)
_ES_FENCE = (
    "Valla",
    "Valla de {story} ({look})",
    "Valla de {story} ({look}, alambre de cuchillas)",
    ("un piso", "dos pisos"),
    ("malla metálica", "chapa de acero", "barrotes de hierro", "tablones de madera",
     "roble medieval", "amarillo industrial", "malla con alambre de púas", "malla metálica negra"),
)
_PT_FENCE = (
    "Cerca",
    "Cerca de {story} ({look})",
    "Cerca de {story} ({look}, arame farpado laminado)",
    ("Um Andar", "Dois Andares"),
    ("Tela de Arame", "Chapa de Aço", "Barras de Ferro", "Tábuas de Madeira",
     "Carvalho Medieval", "Amarelo Industrial", "Tela com Arame Farpado", "Tela de Arame Preta"),
)
FENCE_NAMES = {
    "AR": _ES_FENCE, "ES": _ES_FENCE, "ES_CL": _ES_FENCE, "ES_MX": _ES_FENCE,
    "PT": _PT_FENCE, "PTBR": _PT_FENCE,
    "CH": (
        "圍欄", "{story}圍欄（{look}）", "{story}圍欄（{look}，刀片刺網）", ("一層樓", "兩層樓"),
        ("鐵網", "鋼板", "鐵欄杆", "木板", "中世紀厚木", "工業黃", "帶刺鐵絲網", "黑色鐵網"),
    ),
    "CN": (
        "围栏", "{story}围栏（{look}）", "{story}围栏（{look}，刀片刺网）", ("一层楼", "两层楼"),
        ("铁网", "钢板", "铁栏杆", "木板", "中世纪厚木", "工业黄", "带刺铁丝网", "黑色铁网"),
    ),
    "DE": (
        "Zaun", "{story} Zaun ({look})", "{story} Zaun ({look}, Natodraht)", ("Einstöckiger", "Zweistöckiger"),
        ("Maschendraht", "Stahlblech", "Eisenstäbe", "Holzbretter",
         "Mittelalterliche Eiche", "Industriegelb", "Maschendraht mit Stacheldraht", "Maschendraht in Schwarz"),
    ),
    "EN": (
        "Fence", "{story} Fence ({look})", "{story} Fence ({look}, Razor Wire)", ("One-Story", "Two-Story"),
        ("Chain-link", "Steel Plate", "Iron Bars", "Wooden Planks",
         "Medieval Oak", "Industrial Yellow", "Barbed Wire", "Black Chain-link"),
    ),
    "FR": (
        "Clôture", "Clôture (hauteur {story}, {look})", "Clôture (hauteur {story}, {look}, fil barbelé rasoir)",
        ("1 étage", "2 étages"),
        ("grillage", "tôle d'acier", "barreaux de fer", "planches de bois",
         "chêne médiéval", "jaune industriel", "grillage barbelé", "grillage noir"),
    ),
    "JP": (
        "フェンス", "{story}フェンス（{look}）", "{story}フェンス（{look}・カミソリワイヤー）", ("1 階建て", "2 階建て"),
        ("金網", "鋼板", "鉄柵", "木の板", "中世風の厚板", "工業用イエロー", "有刺鉄線", "ブラックの金網"),
    ),
    "KO": (
        "울타리", "{story} 높이의 울타리 ({look})", "{story} 높이의 울타리 ({look}, 면도날 철조망)", ("1층", "2층"),
        ("철망", "강철판", "쇠창살", "나무 판자", "중세 참나무", "산업용 노란색", "가시철조망", "검은색 철망"),
    ),
    "PL": (
        "Ogrodzenie", "{story} ogrodzenie ({look})", "{story} ogrodzenie ({look}, drut ostrzowy)",
        ("Parterowe", "Piętrowe"),
        ("siatka", "blacha stalowa", "żelazne pręty", "deski",
         "średniowieczny dąb", "żółć przemysłowa", "siatka z drutem kolczastym", "czarna siatka"),
    ),
    "RU": (
        "Забор", "{story} забор ({look})", "{story} забор ({look}, колючая лента)",
        ("Одноэтажный", "Двухэтажный"),
        ("сетка-рабица", "стальной лист", "железные прутья", "доски",
         "средневековый дуб", "промышленный жёлтый", "сетка с колючей проволокой", "чёрная сетка-рабица"),
    ),
    "TR": (
        "Çit", "{story} Çit ({look})", "{story} Çit ({look}, Jiletli Tel)", ("Tek Katlı", "İki Katlı"),
        ("Tel Örgü", "Çelik Levha", "Demir Parmaklık", "Ahşap Kalas",
         "Orta Çağ Meşesi", "Endüstriyel Sarı", "Dikenli Tel", "Siyah Tel Örgü"),
    ),
}


MOVEABLE_KEY = "Knox_Pass_Fence"
MOVEABLE_NAMES = {
    "AR": "Valla Knox Pass",
    "CH": "Knox Pass 圍欄",
    "CN": "Knox Pass 围栏",
    "DE": "Knox Pass Zaun",
    "EN": "Knox Pass Fence",
    "ES": "Valla Knox Pass",
    "ES_CL": "Valla Knox Pass",
    "ES_MX": "Valla Knox Pass",
    "FR": "Clôture Knox Pass",
    "JP": "Knox Pass フェンス",
    "KO": "Knox Pass 울타리",
    "PL": "Ogrodzenie Knox Pass",
    "PT": "Cerca Knox Pass",
    "PTBR": "Cerca Knox Pass",
    "RU": "Забор Knox Pass",
    "TR": "Knox Pass Çiti",
}


def ig_ui_with_fence_names(lang: str, text: str) -> str:
    """IG_UI.json with IGUI_KnoxPass_Kind_Fence and the enabled IGUI_KnoxPass_Fence* names."""
    kind_label, plain, razor_fmt, stories, looks = FENCE_NAMES[lang]
    look_map = dict(zip(FS.LOOKS, looks, strict=True))
    names = {"IGUI_KnoxPass_Kind_Fence": kind_label}
    for g in _groups():
        tmpl = razor_fmt if g["razor"] else plain
        names[g["displayKey"]] = tmpl.format(story=stories[g["story"] - 1], look=look_map[g["look"]])

    data = json.loads(text)
    cleaned = {k: v for k, v in data.items() if k != "IGUI_KnoxPass_Kind_Fence" and not re.match(r"IGUI_KnoxPass_Fence\d_", k)}
    slide_keys = [k for k in cleaned if k.startswith("IGUI_KnoxPass_Slide")]
    anchor = slide_keys[-1] if slide_keys else "IGUI_KnoxPass_Kind_Slide"

    out = {}
    inserted = False
    for k, v in cleaned.items():
        out[k] = v
        if k == anchor:
            out |= names
            inserted = True
    if not inserted:
        out |= names
    return json.dumps(out, ensure_ascii=False, indent=4) + "\n"


def moveables_with_fence_name(lang: str, text: str | None) -> str:
    """Moveables.json with Knox_Pass_Fence for Translator.getMoveableDisplayName."""
    data = json.loads(text) if text else {}
    data[MOVEABLE_KEY] = MOVEABLE_NAMES[lang]
    return json.dumps(data, ensure_ascii=False, indent=4) + "\n"


def layout() -> dict[str, dict[int, tuple[tuple[str, ...], dict]]]:
    """tileset -> tile index -> ((cell_abs_path,), props) for all enabled groups (slots 0-11)."""
    t: dict[int, tuple[tuple[str, ...], dict]] = {}
    for g in _groups():
        base = g["group"] * STRIDE
        look, story, razor = g["look"], g["story"], g["razor"]
        for face in FS.FACES:
            props = tile_props(look, story, razor, face)
            for v in FS.VARIANTS:
                info = g["variants"][face][str(v)]
                t[base + info["slot"]] = ((str(REPO / info["cell"]),), props)
            ph = g["placeholders"][face]
            t[base + ph["slot"]] = ((str(REPO / ph["cell"]),), props)
    return {TILESET: t}


def tileset_specs() -> list[tuple[str, int, int]]:
    max_idx = max(g["group"] * STRIDE + FS.SLOT_PLACEHOLDER_W for g in _groups())
    return [(TILESET, NUMBER, max_idx + 1)]


def _f3(v) -> str:
    return " ".join(f"{float(x):.4f}" for x in v)


def _sm_tile(i: int, model: str, tr, rot, tex: str | None) -> str:
    lines = [f"            xy = {i % 8} {i // 8},", f"            modelScript = Base.{model},"]
    if tex:
        lines.append(f"            texture = {tex},")
    lines += [f"            translate = {_f3(tr)},", f"            rotate = {_f3(rot)},", "            scale = 1.0000,"]
    return "        tile\n        {\n" + "\n".join(lines) + "\n        }\n"


def sprite_model_tilesets() -> list[str]:
    """One spriteModels 'tileset' block for MinidoracatKnoxPass_fence (variant slots 0-9 only, no placeholders)."""
    tiles = []
    for g in sorted(_groups(), key=lambda x: x["group"]):
        base = g["group"] * STRIDE
        entries = []
        for face in FS.FACES:
            for v in FS.VARIANTS:
                info = g["variants"][face][str(v)]
                entries.append((base + info["slot"], info["model"], info["translate"], info["rotate"], info["texture"]))
        for idx, model, tr, rot, tex in sorted(entries):
            tiles.append(_sm_tile(idx, model, tr, rot, tex))
    return [f"    tileset\n    {{\n        name = {TILESET},\n\n" + "".join(tiles) + "    }\n"]


def model_script() -> str:
    out = []
    for m in _manifest()["models"].values():
        out.append(
            f"    model {m['name']}\n    {{\n"
            f"        mesh = {m['mesh']},\n"
            f"        texture = {m['texture']},\n"
            f"        static = true,\n"
            f"        scale = 1.0,\n"
            f"        undoCoreScale = true,\n"
            f"    }}\n"
        )
    return "module Base\n{\n" + "\n".join(out) + "}\n"


def entity_script() -> str:
    skins, ents = [], []
    for g in _groups():
        name = g["entity"]
        head, inputs = recipe(g["look"], g["story"], g["razor"])
        n_idx = g["group"] * STRIDE + g["placeholders"]["N"]["slot"]
        w_idx = g["group"] * STRIDE + g["placeholders"]["W"]["slot"]
        bs = BREAK_SOUND[g["look"]]
        skins.append(
            f"        entity ES_{name}\n        {{\n"
            f"            LuaWindowClass = ISEntityWindow,\n"
            f"            DisplayName = {g['displayKey']},\n"
            f"            Icon = media/{g['iconShip']},\n"
            f"        }}\n"
        )
        ents.append(
            f"    entity {name}\n    {{\n"
            f"        component UiConfig\n        {{\n"
            f"            xuiSkin = default,\n"
            f"            entityStyle = ES_{name},\n"
            f"            uiEnabled = false,\n"
            f"        }}\n\n"
            f"        component SpriteConfig\n        {{\n"
            f"            health = {g['health']},\n"
            f"            skillBaseHealth = 0,\n"
            f"            dontNeedFrame = true,\n"
            f"            breakSound = {bs},\n"
            f"            OnCreate = {ONCREATE},\n"
            f"            OnIsValid = {ONISVALID},\n\n"
            f"            face W\n            {{\n                layer\n                {{\n"
            f"                    row = {TILESET}_{w_idx},\n"
            f"                }}\n            }}\n\n"
            f"            face N\n            {{\n                layer\n                {{\n"
            f"                    row = {TILESET}_{n_idx},\n"
            f"                }}\n            }}\n"
            f"        }}\n\n"
            f"        component CraftRecipe\n        {{\n"
            + "".join(f"            {k} = {v},\n" for k, v in head.items())
            + "            inputs\n            {\n"
            + "".join(f"                {i},\n" for i in inputs)
            + "            }\n        }\n    }\n"
        )
    return "module Base\n{\n    xuiSkin default\n    {\n" + "\n".join(skins) + "    }\n\n" + "\n".join(ents) + "}\n"


def assets() -> list[tuple[Path, Path]]:
    seen_meshes = set()
    out = []
    for m in _manifest()["models"].values():
        pair = (REPO / m["src"], MEDIA / m["ship"])
        if pair not in seen_meshes:
            seen_meshes.add(pair)
            out.append(pair)
    out += [(REPO / g["icon"], MEDIA / g["iconShip"]) for g in _groups()]
    return out


def write() -> None:
    MODELS_SCRIPT.write_text(model_script(), encoding="ascii", newline="\n")
    ENTITY_SCRIPT.write_text(entity_script(), encoding="ascii", newline="\n")
    for lang in FENCE_NAMES:
        path = TRANSLATE / lang / "IG_UI.json"
        path.write_text(ig_ui_with_fence_names(lang, path.read_text(encoding="utf-8")), encoding="utf-8", newline="\n")
        mv_path = TRANSLATE / lang / "Moveables.json"
        existing = mv_path.read_text(encoding="utf-8") if mv_path.exists() else None
        mv_path.write_text(moveables_with_fence_name(lang, existing), encoding="utf-8", newline="\n")


def _parse_lua_fence_health(lua: str) -> dict[int, dict[str, int]] | None:
    m = re.search(r"KP\.FENCE_HEALTH\s*=\s*\{(.*?)\n\}", lua, re.S)
    if not m:
        return None
    out: dict[int, dict[str, int]] = {}
    for look, inner in re.findall(r"(\w+)\s*=\s*\{([^}]*)\}", m.group(1)):
        for story_s, hp_s in re.findall(r"\[(\d+)\]\s*=\s*(\d+)", inner):
            out.setdefault(int(story_s), {})[look] = int(hp_s)
    return out


def check(tsets: dict[str, dict], sm_text: str, pack_names: set[str], events: set[str]) -> str:
    """Assert shipped fence assets against contract for all 32 groups."""
    groups = sorted(_groups(), key=lambda x: x["group"])
    assert len(groups) == 32 and [g["group"] for g in groups] == list(range(32)), [g["group"] for g in groups]
    expected_triplets = [(lk, st, rz) for lk in FS.LOOKS for rz in FS.RAZORS for st in FS.STORIES]
    assert [(g["look"], g["story"], g["razor"]) for g in groups] == expected_triplets

    # 1. Tileset number 99, no collision with existing tilesets, <= 512 tiles (508 for 32 groups)
    assert TILESET in tsets, f"missing tileset {TILESET}"
    ts = tsets[TILESET]
    nums = [t["number"] for t in tsets.values()]
    assert ts["number"] == NUMBER == 99 and len(nums) == len(set(nums)), nums
    specs = tileset_specs()
    assert len(ts["tiles"]) == specs[0][2] == 508 <= 512, len(ts["tiles"])

    # Independent contract matrix (user rulings + fence plan section 3)
    want_see = {"A", "C", "F", "G", "ABlack"}
    want_thump = {
        "A": "ZombieThumpChainlinkFence", "ABlack": "ZombieThumpChainlinkFence",
        "F": "ZombieThumpChainlinkFence", "G": "ZombieThumpChainlinkFence",
        "B": "ZombieThumpMetal", "C": "ZombieThumpMetalPoleFence",
        "D": "ZombieThumpWood", "E": "ZombieThumpWood",
    }
    want_break = {
        "A": "BreakBarricadeMetal", "ABlack": "BreakBarricadeMetal",
        "B": "BreakBarricadeMetal", "C": "BreakBarricadeMetal",
        "F": "BreakBarricadeMetal", "G": "BreakBarricadeMetal",
        "D": "BreakBarricadePlank", "E": "BreakBarricadePlank",
    }
    want_mat = {
        "A": "MetalWire", "ABlack": "MetalWire", "F": "MetalWire", "G": "MetalWire",
        "B": "MetalPlates", "C": "MetalBars", "D": "Wood", "E": "Wood",
    }
    want_high = {"A": "Metal", "ABlack": "Metal", "F": "Metal", "G": "Metal", "B": "Metal", "C": "MetalGate"}

    # 2. Tile properties & pack entries for every group (12 slots) and empty unused slots
    expected_used = {}
    for g in groups:
        base = g["group"] * STRIDE
        look, story, razor = g["look"], g["story"], g["razor"]
        see = look in want_see
        for fi, face in enumerate(FS.FACES):
            want = tile_props(look, story, razor, face)
            slot0 = FS.SLOT_N0 if fi == 0 else FS.SLOT_W0
            ph_slot = FS.SLOT_PLACEHOLDER_N if fi == 0 else FS.SLOT_PLACEHOLDER_W
            for s in [slot0 + v for v in FS.VARIANTS] + [ph_slot]:
                idx = base + s
                expected_used[idx] = want
                got = ts["tiles"][idx]
                assert got == want, (g["tag"], face, s, got, want)
                wall_key = f"Wall{face}{'Trans' if see else ''}"
                opp_wall_key = f"Wall{face}{'' if see else 'Trans'}"
                assert wall_key in got and opp_wall_key not in got
                assert "NoWallLighting" in got and "Translucent" not in got
                assert got.get(FIRE_PROP) == FIRE and "CanScrap" in got
                assert got.get("CustomName") == CUSTOM_NAME
                assert got.get("ThumpSound") == want_thump[look], (g["tag"], got)
                assert got.get("Material") == want_mat[look], (g["tag"], got)
                assert ("SpearOnlyAttackThrough" in got) == see
                assert ("CantClimb" in got) == (razor or story == 2)
                if (not razor) and story == 1 and look in want_high:
                    assert got.get("FenceTypeHigh") == want_high[look], (g["tag"], got)
                else:
                    assert "FenceTypeHigh" not in got, (g["tag"], got)
                assert not ({"TallHoppableN", "TallHoppableW", "HitByCar", "IsMoveAble", "PickUpTool"} & got.keys())
                assert f"{TILESET}_{idx}" in pack_names, f"missing pack entry {TILESET}_{idx}"
    assert {i: p for i, p in enumerate(ts["tiles"]) if p} == expected_used

    # 3. spriteModels: 320 variant slots, 160 model scripts, 140 unique glbs
    sm_blocks_list = [b for b in sm_text.split("    tileset\n") if f"name = {TILESET}," in b]
    assert len(sm_blocks_list) == 1, f"expected 1 spriteModels block for {TILESET}"
    sm_tiles = {
        int(c) + 8 * int(r): dict(re.findall(r"(\w+) = ([^,\n]+),", body))
        for c, r, body in re.findall(r"xy = (\d+) (\d+),(.*?)\n        }", sm_blocks_list[0], re.S)
    }
    want_sm = {}
    for g in groups:
        base = g["group"] * STRIDE
        for face in FS.FACES:
            for v in FS.VARIANTS:
                info = g["variants"][face][str(v)]
                d = {
                    "modelScript": f"Base.{info['model']}",
                    "translate": _f3(info["translate"]),
                    "rotate": _f3(info["rotate"]),
                    "scale": "1.0000",
                }
                if info["texture"]:
                    d["texture"] = info["texture"]
                want_sm[base + info["slot"]] = d
        assert (base + FS.SLOT_PLACEHOLDER_N) not in sm_tiles and (base + FS.SLOT_PLACEHOLDER_W) not in sm_tiles
    assert sm_tiles == want_sm and len(sm_tiles) == 320, f"expected 320 spriteModels, got {len(sm_tiles)}"

    ms = MODELS_SCRIPT.read_text(encoding="ascii")
    assert ms == model_script(), "models_knoxpass_fence.txt is stale: rerun the builder"
    defined_models = set(re.findall(r"^    model (\w+)", ms, re.M))
    assert len(defined_models) == 160, len(defined_models)
    assert {b["modelScript"].split(".")[1] for b in sm_tiles.values()} <= defined_models
    shipped_glbs = set()
    for m in _manifest()["models"].values():
        assert re.search(rf"model {m['name']}\s*\{{[^}}]*static = true,", ms)
        assert (MEDIA / "textures" / f"{m['texture']}.png").exists(), m["texture"]
        shipped_glbs.add(m["ship"])
    assert len(shipped_glbs) == 140, len(shipped_glbs)
    actual_fence_glbs = {p.name for p in (MEDIA / "models_X" / "IsoObject").glob("MinidoracatKnoxPass_fence*.glb")}
    assert actual_fence_glbs == {Path(s).name for s in shipped_glbs}, "shipped fence glbs mismatch"
    for src, dst in assets():
        assert dst.read_bytes() == src.read_bytes(), f"{dst} differs from {src}"

    # 4. Entities: 32 entities, placeholders only, BreakSound / OnCreate / OnIsValid / no corner
    ent_text = ENTITY_SCRIPT.read_text(encoding="ascii")
    assert ent_text == entity_script(), "entity_knoxpass_fence.txt is stale: rerun the builder"
    assert "corner" not in ent_text
    assert ent_text.count(f"OnCreate = {ONCREATE},") == 32
    assert ent_text.count(f"OnIsValid = {ONISVALID},") == 32
    assert ent_text.count("skillBaseHealth = 0,") == 32
    ent_blocks = dict(re.findall(r"^    entity (\w+)\n    \{(.*?)^    \}", ent_text, re.S | re.M))
    assert len(ent_blocks) == 32, len(ent_blocks)
    for g in groups:
        eb = ent_blocks[g["entity"]]
        assert f"breakSound = {want_break[g['look']]}," in eb, (g["entity"], eb)
    ph_tokens = re.findall(rf"{TILESET}_\d+", ent_text)
    want_ph = {
        f"{TILESET}_{g['group'] * STRIDE + g['placeholders'][face]['slot']}"
        for g in groups for face in FS.FACES
    }
    assert len(ph_tokens) == len(set(ph_tokens)) == 64 and set(ph_tokens) == want_ph <= pack_names
    for g in groups:
        with Image.open(MEDIA / g["iconShip"]) as im:
            assert im.size == (64, 64) and im.getbbox(), g["iconShip"]

    # 5. tileGeometry.txt must not contain fence tileset
    assert TILESET not in TILE_GEOMETRY.read_text(encoding="ascii")

    # 6. Vanilla sounds exist in sounds_*.txt
    for s in set(THUMP_SOUND.values()) | set(BREAK_SOUND.values()):
        assert s in events, f"missing vanilla sound event {s}"

    # 7. Cross-check Core.lua: KP.FENCE_HEALTH, KP.FENCE_LOOKS (saved worlds decode tile numbers by this order, so it is
    # pinned to the shipped one) and KP.FENCE_SEE_THROUGH (which upstairs wall a two-story fence gets)
    core = CORE_LUA.read_text(encoding="utf-8")
    lua_hp = _parse_lua_fence_health(core)
    assert lua_hp == FS.HEALTH, (lua_hp, FS.HEALTH)
    for g in groups:
        assert g["health"] == lua_hp[g["story"]][g["look"]], g["entity"]
    lua_looks = re.search(r"^KP\.FENCE_LOOKS = \{(.*?)\}$", core, re.M)
    assert lua_looks and re.findall(r'"(\w+)"', lua_looks.group(1)) == list(FS.LOOKS) == [
        "A", "B", "C", "D", "E", "F", "G", "ABlack"], "KP.FENCE_LOOKS / FS.LOOKS differ from the shipped look order"
    lua_see = re.search(r"^KP\.FENCE_SEE_THROUGH = \{(.*?)\}$", core, re.M)
    assert lua_see and set(re.findall(r"(\w+) = true", lua_see.group(1))) == FS.SEE_THROUGH, "KP.FENCE_SEE_THROUGH stale"

    # 8. 16-language IG_UI.json fence names & Moveables.json Knox_Pass_Fence
    assert set(FENCE_NAMES) == set(MOVEABLE_NAMES) == {d.name for d in TRANSLATE.iterdir()}
    for lang in FENCE_NAMES:
        ig_text = (TRANSLATE / lang / "IG_UI.json").read_text(encoding="utf-8")
        assert ig_ui_with_fence_names(lang, ig_text) == ig_text, f"{lang}/IG_UI.json fence names are stale"
        mv_path = TRANSLATE / lang / "Moveables.json"
        assert mv_path.exists(), f"missing {lang}/Moveables.json"
        mv_text = mv_path.read_text(encoding="utf-8")
        assert json.loads(mv_text).get(MOVEABLE_KEY) == MOVEABLE_NAMES[lang], f"{lang}/Moveables.json stale"

    return f"fence {len(groups)} groups / {len(defined_models)} models / {len(shipped_glbs)} glbs / {len(groups)} entities"
