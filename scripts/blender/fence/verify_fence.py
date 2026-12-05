"""Re-import every export/*.glb and verify structure, symmetry, footing flushness, triangle counts and total size.

Usage:
    "C:/Program Files/Blender Foundation/Blender 5.2/blender.exe" -b --factory-startup --python verify_fence.py
"""
import importlib.util
import sys
import traceback
import types
from pathlib import Path

HERE = Path(__file__).resolve().parent
GATE = HERE.parent / "gate"
V = types.ModuleType("verify_gate")
V.__file__ = str(GATE / "verify_gate.py")
_src = (GATE / "verify_gate.py").read_text(encoding="utf-8")
exec(compile(_src[:_src.index("\ndef leaf(")], V.__file__, "exec"), V.__dict__)
out = V.out

_sp = importlib.util.spec_from_file_location("knoxpass_fence_spec", HERE / "spec.py")
S = importlib.util.module_from_spec(_sp)
_sp.loader.exec_module(S)

STATS = {}


def check_variant(look, story, razor, variant):
    geo = S.geometry(look)
    glb = HERE / "export" / f"{S.mesh_name(geo, story, razor, variant)}.glb"
    j, size = V.gltf(glb)
    assert not j.get("animations"), f"{glb.name} must be static (no animations)"
    assert not j.get("skins"), f"{glb.name} must be static (no skins)"
    assert [i.get("name") for i in j["images"]] == [S.texture_name(geo)], j["images"]
    assert (j["materials"][0].get("alphaMode") == "MASK") == (geo in S.CUTOUT), j["materials"]

    _, rig, mesh = V.load(glb)
    assert rig is None, f"{glb.name} should have no armature"
    ws = V.verts(mesh)
    b = V.box(ws)
    tris = V.tris(mesh)
    STATS[(geo, story, razor, variant)] = (size, len(mesh.data.vertices), tris)
    out(f"== {glb.name}: {size} bytes, verts={len(mesh.data.vertices)}, tris={tris}, bbox={b}")

    # Symmetry about y = PLANE_Y (when razor wire is absent, or even with razor wire which is also symmetric about PLANE_Y)
    mid_y = (b[0][1] + b[1][1]) / 2.0
    assert abs(mid_y - S.PLANE_Y) < 1e-3, (glb.name, b, mid_y)

    # Footing (z <= 0.16) must not protrude past post face (|y - PLANE_Y| <= FENCE_POST_HW).
    hw = S.FENCE_POST_HW
    for w in ws:
        if w.z <= 0.16 - 1e-3:
            assert abs(w.y - S.PLANE_Y) <= hw + 1e-3, (glb.name, "footing protrudes in Y", tuple(w))
            assert abs(w.x) <= 0.5 + hw + 1e-3, (glb.name, "footing protrudes in X", tuple(w))

    # Height bounds (G v3 without posts reaches TOP[1] - 0.02 = 2.13)
    if story == 1 and not razor:
        assert S.TOP[1] - 0.05 <= b[1][2] <= S.TOP[1] + 0.20 < S.G.STORY, b
    elif story == 1 and razor:
        assert S.TOP[1] + 0.40 <= b[1][2] <= S.G.STORY + 0.25, b
    elif story == 2:
        assert b[1][2] > S.G.STORY and b[1][2] <= 2 * S.G.STORY + 0.10, b


def check(fn, *a):
    try:
        fn(*a)
    except Exception:
        V.failed.append(a)
        out("FAIL " + traceback.format_exc())


args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
groups = list(S.PROTO_GROUPS) if "proto" in args else list(S.ALL_GROUPS)
seen = set()
for lk, st, rz in groups:
    geo = S.geometry(lk)
    if (geo, st, rz) in seen:
        continue
    seen.add((geo, st, rz))
    for v in S.VARIANTS:
        check(check_variant, geo, st, rz, v)

# Verify razor wire triangle delta (~306-378 tris/tile) between A1 and A1R.
if all(("A", 1, rz, v) in STATS for rz in (False, True) for v in S.VARIANTS):
    deltas = [STATS[("A", 1, True, v)][2] - STATS[("A", 1, False, v)][2] for v in S.VARIANTS]
    out(f"\nrazor triangle deltas (A1R - A1) for v0..v4: {deltas}")
    assert all(280 <= d <= 420 for d in deltas), deltas

total_bytes = sum(v[0] for v in STATS.values())
avg_bytes = total_bytes / len(STATS)
out(f"\nsummary: {len(STATS)} glbs, total {total_bytes} bytes ({total_bytes / 1024:.1f} KB, "
    f"{total_bytes / (1024 * 1024):.2f} MB), avg {avg_bytes:.0f} bytes ({avg_bytes / 1024:.1f} KB), "
    f"extrapolated 140 glbs = {avg_bytes * 140 / (1024 * 1024):.2f} MB")
out(f"\n{'FAILED ' + str(V.failed) if V.failed else 'ALL OK'}")
(HERE / "export" / "verify.txt").write_text("\n".join(V.lines) + "\n", encoding="utf-8")
sys.exit(1 if V.failed else 0)
