"""Knox Pass fence: 64x64 build-menu icons + manifest.json for scripts/build_fences.py.

Usage:
    python assemble.py
    python assemble.py --all
"""
import json
import sys
from pathlib import Path

from PIL import Image, ImageDraw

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
        variants = {}
        placeholders = {}
        for fi, face in enumerate(S.FACES):
            tr, rot = S.face_transform(face)
            slot_base = S.SLOT_N0 if fi == 0 else S.SLOT_W0
            ph_slot = S.SLOT_PLACEHOLDER_N if fi == 0 else S.SLOT_PLACEHOLDER_W
            variants[face] = {}
            for v in S.VARIANTS:
                mname = S.model_name(look, story, razor, v)
                gname = S.mesh_name(look, story, razor, v)
                m["models"].setdefault(mname, {
                    "name": mname,
                    "mesh": f"IsoObject/{gname}",
                    "texture": tex,
                    "src": rel(HERE / "export" / f"{gname}.glb"),
                    "ship": f"models_X/IsoObject/{gname}.glb",
                })
                c_rel = S.cell_rel(look, story, razor, face, v, placeholder=False)
                assert (HERE / c_rel).exists(), f"missing cell {HERE / c_rel}"
                variants[face][str(v)] = {
                    "slot": slot_base + v,
                    "model": mname,
                    "texture": None,
                    "translate": list(tr),
                    "rotate": list(rot),
                    "cell": rel(HERE / c_rel),
                }
            ph_cell = S.cell_rel(look, story, razor, face, 1, placeholder=True)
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
    glbs = len({x["src"] for x in m["models"].values()})
    print(f"manifest: {len(m['groups'])} groups, {len(m['models'])} models, {glbs} glbs")


def build_contact_sheet(groups):
    out_dir = REPO / "temp" / "fence-proto"
    cols = [(1, False), (1, True), (2, False), (2, True)]
    want = {(lk, st, rz) for lk, st, rz in groups}
    if not all((out_dir / f"check_{S.tag(lk, st, rz)}.png").exists() for lk in S.LOOKS for st, rz in cols if (lk, st, rz) in want):
        return
    cw, ch, label_h, pad = 440, 320, 24, 6
    rows = [lk for lk in S.LOOKS if any((lk, st, rz) in want for st, rz in cols)]
    sheet = Image.new("RGBA", (len(cols) * cw, len(rows) * ch), (30, 32, 36, 255))
    draw = ImageDraw.Draw(sheet)
    for ri, lk in enumerate(rows):
        for ci, (st, rz) in enumerate(cols):
            if (lk, st, rz) not in want:
                continue
            t = S.tag(lk, st, rz)
            im = Image.open(out_dir / f"check_{t}.png").convert("RGBA")
            k = min((cw - 2 * pad) / im.width, (ch - label_h - 2 * pad) / im.height)
            im = im.resize((max(1, round(im.width * k)), max(1, round(im.height * k))), Image.LANCZOS)
            x0, y0 = ci * cw, ri * ch
            draw.rectangle((x0 + 1, y0 + 1, x0 + cw - 2, y0 + ch - 2), outline=(64, 68, 76, 255))
            draw.text((x0 + 8, y0 + 5), t, fill=(235, 238, 244, 255))
            sheet.alpha_composite(im, (x0 + (cw - im.width) // 2, y0 + label_h + (ch - label_h - im.height) // 2))
    sheet_path = out_dir / "check_all.png"
    sheet.save(sheet_path, optimize=True)
    print(f"contact sheet: {sheet_path} ({sheet.width}x{sheet.height})")


if __name__ == "__main__":
    groups = list(S.PROTO_GROUPS) if "--proto" in sys.argv else list(S.ALL_GROUPS)
    build_manifest(groups)
    build_contact_sheet(groups)
