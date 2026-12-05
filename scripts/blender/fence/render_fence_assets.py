"""Knox Pass fence: 2D build/cutaway cells, icon renders, and 7-tile + L-corner verification renders.

Usage:
    "C:/Program Files/Blender Foundation/Blender 5.2/blender.exe" -b --factory-startup --python render_fence_assets.py -- cells icons check
"""
import importlib.util
import sys
from pathlib import Path

sys.dont_write_bytecode = True

import bpy

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
GATE = HERE.parent / "gate"


def _load(name, path):
    sp = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(sp)
    sp.loader.exec_module(mod)
    return mod


RG = _load("knoxpass_render_gate", GATE / "render_gate.py")
R = RG.R
S = _load("knoxpass_fence_spec", HERE / "spec.py")
EXPORT = HERE / "export"


def reset():
    sc = R.reset()
    sc.render.engine = "CYCLES"
    sc.cycles.device, sc.cycles.samples, sc.cycles.use_denoising = "CPU", 24, False
    sc.cycles.max_bounces, sc.cycles.transparent_max_bounces = 1, 12
    return sc


def place_tile(look, story, razor, variant, face, xy=(0, 0)):
    geo = S.geometry(look)
    tr, rot = S.face_transform(face)
    obj = R.import_glb(EXPORT / f"{S.mesh_name(geo, story, razor, variant)}.glb",
                       RG.at(xy) @ R.pz_matrix(tr, rot))
    if look in S.PAINT:
        img = bpy.data.images.load(str(S.texture_path(look)), check_existing=True)
        for mat in obj.data.materials:
            for n in mat.node_tree.nodes:
                if n.type == "TEX_IMAGE":
                    n.image = img
    return obj


def _groups_from_args(args):
    if "proto" in args:
        return list(S.PROTO_GROUPS)
    return list(S.ALL_GROUPS)


def cells(groups):
    jobs = {}
    for look, story, razor in groups:
        geo = S.geometry(look)
        for face in S.FACES:
            for v in S.VARIANTS:
                c_rel = S.cell_rel(look, story, razor, face, v, placeholder=False)
                if c_rel not in jobs:
                    jobs[c_rel] = (geo, 1 if geo not in S.SEE_THROUGH else story, False if geo not in S.SEE_THROUGH else razor, v if geo not in S.SEE_THROUGH else 1, face)
            ph_rel = S.cell_rel(look, story, razor, face, 1, placeholder=True)
            if ph_rel not in jobs:
                jobs[ph_rel] = (geo, story, razor, 1, face)
    for c_rel, (geo, st, rz, v, face) in sorted(jobs.items()):
        reset()
        place_tile(geo, st, rz, v, face, (0, 0))
        R.aim((0, 0, 0), 64, 224, 128, 256)
        R.render(HERE / c_rel)


def icons(groups):
    for look, story, razor in groups:
        t = S.tag(look, story, razor)
        reset()
        m0 = place_tile(look, story, razor, 2, "N", (0, 0))
        m1 = place_tile(look, story, razor, 4, "N", (1, 0))
        RG.fit([m0, m1], margin=4)
        R.render(HERE / "icons" / "_render" / f"{t}.png")


def check(groups):
    """Render 7-tile straight N run (starting x=0 even) + 4-tile W L-corner for each group to temp/fence-proto/."""
    out_dir = REPO / "temp" / "fence-proto"
    out_dir.mkdir(parents=True, exist_ok=True)
    n_set = {(x, 0) for x in range(7)}
    w_set = {(0, y) for y in range(4)}
    has_n = lambda x, y: (x, y) in n_set  # noqa: E731
    has_w = lambda x, y: (x, y) in w_set  # noqa: E731

    for look, story, razor in groups:
        t = S.tag(look, story, razor)
        reset()
        bpy.data.objects["Sun"].data.use_shadow = False
        R.ground()
        ground = bpy.context.object
        ground.location = (3.0, -2.0, 0.0)
        ground.scale = (2.0, 2.0, 1.0)
        objs = []
        for x in range(7):
            v = S.pick_variant(x, 0, True, has_n, has_w)
            objs.append(place_tile(look, story, razor, v, "N", (x, 0)))
        for y in range(4):
            v = S.pick_variant(0, y, False, has_n, has_w)
            objs.append(place_tile(look, story, razor, v, "W", (0, y)))
        RG.fit(objs, margin=36, zoom=1.4)
        R.render(out_dir / f"check_{t}.png")
        print(f"[render_fence_assets] wrote check_{t}.png")


if __name__ == "__main__":
    args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else ["cells", "icons", "check"]
    groups = _groups_from_args(args)
    STEPS = {"cells": cells, "icons": icons, "check": check}
    ran = False
    for step in args:
        if step in STEPS:
            STEPS[step](groups)
            ran = True
    if not ran:
        for fn in STEPS.values():
            fn(groups)
    print("[render_fence_assets] done")
