"""Knox Pass fence: 64x64 build-menu icons + manifest.json for scripts/build_fences.py.

Usage:
    python assemble.py
    python assemble.py --all
"""
import json
import sys
from pathlib import Path

from PIL import Image

import spec as S

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
rel = lambda p: p.relative_to(REPO).as_posix()  # noqa: E731


def fit_icon(img: Image.Image, size: int = 64) -> Image.Image:
    img = img.crop(img.getchannel("A").getbbox())
    k = (size - 2) / max(img.size)
    img = img.resize((max(1, round(img.width * k)), max(1, round(img.height * k))), Image.LANCZOS)
    out = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    out.alpha_composite(img, ((size - img.width) // 2, (size - img.height) // 2))
    return out


def build_manifest(groups):
    verify = HERE / "export" / "verify.txt"
    assert verify.exists() and verify.read_text(encoding="utf-8").rstrip().endswith("ALL OK"), \
        "run verify_fence.py first"

    m = {
        "planeY": S.PLANE_Y,
        "tileset": S.TILESET,
        "tilesetNumber": S.TILESET_NUMBER,
        "stride": S.STRIDE,
        "models": {},
        "groups": [],
    }
    for look, story, razor in groups:
        geo = S.geometry(look)
        t = S.tag(look, story, razor)
        icon_file = HERE / "icons" / S.icon_name(look, story, razor)
        render_file = HERE / "icons" / "_render" / f"{t}.png"
        fit_icon(Image.open(render_file).convert("RGBA")).save(icon_file, optimize=True)

        tex = f"IsoObject/{S.texture_name(look)}"
        geo_tex = f"IsoObject/{S.texture_name(geo)}"
        variants = {}
        placeholders = {}
        for fi, face in enumerate(S.FACES):
            tr, rot = S.face_transform(face)
            slot_base = S.SLOT_N0 if fi == 0 else S.SLOT_W0
            ph_slot = S.SLOT_PLACEHOLDER_N if fi == 0 else S.SLOT_PLACEHOLDER_W
            variants[face] = {}
            for v in S.VARIANTS:
                mname = S.model_name(geo, story, razor, v)
                m["models"].setdefault(mname, {
                    "name": mname,
                    "mesh": f"IsoObject/{mname}",
                    "texture": geo_tex,
                    "src": rel(HERE / "export" / f"{mname}.glb"),
                    "ship": f"models_X/IsoObject/{mname}.glb",
                })
                c_rel = S.cell_rel(look, story, razor, face, v)
                assert (HERE / c_rel).exists(), f"missing cell {HERE / c_rel}"
                variants[face][str(v)] = {
                    "slot": slot_base + v,
                    "model": mname,
                    "texture": tex if look in S.PAINT else None,
                    "translate": list(tr),
                    "rotate": list(rot),
                    "cell": rel(HERE / c_rel),
                }
            ph_cell = S.cell_rel(look, story, razor, face, 1)
            assert (HERE / ph_cell).exists(), f"missing placeholder cell {HERE / ph_cell}"
            placeholders[face] = {"slot": ph_slot, "cell": rel(HERE / ph_cell)}

        m["groups"].append({
            "look": look,
            "story": story,
            "razor": razor,
            "group": S.group_index(look, story, razor),
            "tag": t,
            "seeThrough": look in S.SEE_THROUGH,
            "health": S.HEALTH[story][look],
            "entity": S.entity_name(look, story, razor),
            "displayKey": S.display_key(look, story, razor),
            "icon": rel(icon_file),
            "iconShip": f"ui/MinidoracatKnoxPass/{S.icon_name(look, story, razor)}",
            "texture": tex,
            "variants": variants,
            "placeholders": placeholders,
        })

    (HERE / "manifest.json").write_text(json.dumps(m, indent=1) + "\n", encoding="utf-8")
    print(f"manifest: {len(m['groups'])} groups, {len(m['models'])} models")


if __name__ == "__main__":
    groups = [(lk, st, rz) for lk in S.LOOKS for rz in S.RAZORS for st in S.STORIES] if "--all" in sys.argv else list(S.PROTO_GROUPS)
    build_manifest(groups)
