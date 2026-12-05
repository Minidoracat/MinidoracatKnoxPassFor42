"""Knox Pass fence: shared numbers (pure Python; loaded by path by Blender scripts, assemble.py and build_fences.py).

Model space (same convention as ../slide/spec.py and ../gate/spec.py):
  1 unit = 1 tile, +X along the fence line (a-end at x = -0.5, b-end at x = +0.5),
  +Y toward the tile's north/west wall edge (edge at y = +0.5), floor z = 0.
  Fence centre plane is at y = PLANE_Y (one constant so switching between edge 0.5 and concept 0.105 only
  requires changing PLANE_Y and re-running the generator).

Five variants per (look, story, razor) group:
  0  single-tile panel, a-post only (b-end meets neighbour's a-post)
  1  single-tile panel, both a-post and b-post (isolated tile or segment end)
  2  2-tile panel left half, a-post only (open seam at x = +0.5)
  3  2-tile panel right half, no posts (open seam at x = -0.5, b-end meets neighbour's a-post)
  4  2-tile panel right half, b-post only (open seam at x = -0.5)

Tileset MinidoracatKnoxPass_fence (tiledef number 99, stride 16 per group):
  group = look_idx * 4 + (1 if razor else 0) * 2 + (story - 1)
  slot 0..4   N variants v0..v4
  slot 5..9   W variants v0..v4 (same glb, rotated +90 deg and shifted -2 * PLANE_Y along X so a=north, b=south)
  slot 10     N build placeholder (2D cell of v1)
  slot 11     W build placeholder (2D cell of v1)
  slot 12..15 unused
"""
import importlib.util
from pathlib import Path

HERE = Path(__file__).resolve().parent


def _load(name, path):
    sp = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(sp)
    sp.loader.exec_module(mod)
    return mod


SS = _load("knoxpass_slide_spec", HERE.parent / "slide" / "spec.py")
G = SS.G

PLANE_Y = 0.57                      # single constant controlling fence plane Y (0.57 = 0.07 outside tile edge; 0.5 = edge)
FENCE_POST_HW = 0.09
FZ0 = 0.04
TOP = SS.TOP                        # {1: 2.15, 2: 4.45}

LOOKS = ("A", "B", "C", "D", "E", "F", "G", "ABlack")
PAINT = {"ABlack": ("A", "Black")}
SEE_THROUGH = frozenset({"A", "C", "F", "G", "ABlack"})
CUTOUT = frozenset({"A", "F", "G", "ABlack"})
STORIES = (1, 2)
RAZORS = (False, True)
VARIANTS = (0, 1, 2, 3, 4)
FACES = ("N", "W")

TILESET = "MinidoracatKnoxPass_fence"
TILESET_NUMBER = 99
STRIDE = 16
SLOT_N0 = 0
SLOT_W0 = 5
SLOT_PLACEHOLDER_N = 10
SLOT_PLACEHOLDER_W = 11

# Prototype scope (4 groups); Lua decodes all 32 groups uniformly.
PROTO_GROUPS = (
    ("A", 1, False),
    ("A", 1, True),
    ("A", 2, True),
    ("B", 1, False),
)
ALL_GROUPS = tuple((lk, st, rz) for lk in LOOKS for rz in RAZORS for st in STORIES)

HEALTH = {
    1: {"A": 500, "ABlack": 500, "F": 500, "G": 500, "C": 600, "D": 600, "B": 700, "E": 800},
    2: {"A": 800, "ABlack": 800, "F": 800, "G": 800, "C": 900, "D": 900, "B": 1000, "E": 1100},
}


def geometry(look):
    return PAINT[look][0] if look in PAINT else look


def group_index(look, story, razor):
    return LOOKS.index(look) * 4 + (1 if razor else 0) * 2 + (story - 1)


def tag(look, story, razor):
    return f"{look}{story}{'R' if razor else ''}"


def mesh_name(look, story, razor, variant):
    return f"MinidoracatKnoxPass_fence{story}_{geometry(look)}{'R' if razor else ''}_v{variant}"


def model_name(look, story, razor, variant):
    return f"MinidoracatKnoxPass_fence{story}_{look}{'R' if razor else ''}_v{variant}"


def entity_name(look, story, razor):
    return f"MinidoracatKnoxPassFence{story}_{look}{'R' if razor else ''}"


def display_key(look, story, razor):
    return f"IGUI_KnoxPass_Fence{story}_{look}{'R' if razor else ''}"


def icon_name(look, story, razor):
    return f"fence{story}_{look.lower()}{'r' if razor else ''}.png"


def texture_name(look):
    return "MinidoracatKnoxPass_gate_E" if look == "E" else f"MinidoracatKnoxPass_slide_{look}"


def texture_path(look):
    if look == "E":
        return HERE.parent / "gate" / "textures" / f"{texture_name(look)}.png"
    return HERE.parent / "slide" / "textures" / f"{texture_name(look)}.png"


def face_transform(face):
    """Return (translate, rotate) for spriteModels and Blender pz_matrix.

    delta = PLANE_Y - 0.5 shifts the fence along its line so all corner posts (N-a, N-b, W-a, W-b) still meet at
    PZ (-PLANE_Y, -PLANE_Y) relative to tile (0, 0) for any PLANE_Y:
      N: rotate (0, 180, 0) + translate (-delta, 0, 0) -> model (x, y, z) maps to PZ (x - delta, -y, z),
         a=-0.5 at PZ x=-PLANE_Y, b=+0.5 at PZ x=1-PLANE_Y, plane at PZ y=-PLANE_Y.
      W: rotate (0,  90, 0) + translate (-2*PLANE_Y, 0, -delta) -> model (x, y, z) maps to PZ (y - 2*PLANE_Y, x - delta, z),
         a=-0.5 at PZ y=-PLANE_Y, b=+0.5 at PZ y=1-PLANE_Y, plane at PZ x=-PLANE_Y.
    Works because fence geometry is symmetric about y=PLANE_Y.
    """
    delta = round(PLANE_Y - 0.5, 4)
    if face == "N":
        return (-delta, 0.0, 0.0), (0.0, 180.0, 0.0)
    if face == "W":
        return (round(-2.0 * PLANE_Y, 4), 0.0, -delta), (0.0, 90.0, 0.0)
    raise ValueError(f"unsupported fence face {face!r}")


def pick_variant(x, y, north, has_n, has_w):
    """Pure variant selector matching the plan's pillar rule (section 2).

    For N edge at (x, y): a = west end (x), b = east end (x+1).
    For W edge at (x, y): swap x and y: a = north end (y), b = south end (y+1).
    """
    if north:
        a = (x % 2 == 0) or (not has_n(x - 1, y)) or has_w(x, y) or has_w(x, y - 1)
        b = ((x + 1) % 2 == 0) or (not has_n(x + 1, y)) or has_w(x + 1, y) or has_w(x + 1, y - 1)
        has_next = has_n(x + 1, y)
    else:
        a = (y % 2 == 0) or (not has_w(x, y - 1)) or has_n(x, y) or has_n(x - 1, y)
        b = ((y + 1) % 2 == 0) or (not has_w(x, y + 1)) or has_n(x, y + 1) or has_n(x - 1, y + 1)
        has_next = has_w(x, y + 1)

    if a and b:
        return 1 if not has_next else 0
    if a and not b:
        return 2
    if not a and b:
        return 3 if has_next else 4
    # Both a and b false cannot occur because x and x+1 have opposite parity.
    raise AssertionError(f"unreachable parity state at ({x}, {y}, north={north})")


def cell_rel(look, story, razor, face, variant, placeholder=False):
    g = geometry(look)
    if g in SEE_THROUGH:
        return f"cells/{tag(g, story, razor)}/{face}/v1.png"
    if placeholder:
        return f"cells/{tag(g, story, razor)}/{face}/v1.png"
    return f"cells/{tag(g, 1, False)}/{face}/v{variant}.png"


if __name__ == "__main__":
    assert len(LOOKS) == 8
    groups = [group_index(lk, st, rz) for lk, st, rz in ALL_GROUPS]
    assert len(ALL_GROUPS) == 32 and groups == list(range(32))
    assert max(groups) * STRIDE + SLOT_PLACEHOLDER_W < 512
    assert [group_index(lk, st, rz) for lk, st, rz in PROTO_GROUPS] == [0, 2, 3, 4]
    meshes = {mesh_name(lk, st, rz, v) for lk, st, rz in ALL_GROUPS for v in VARIANTS}
    models = {model_name(lk, st, rz, v) for lk, st, rz in ALL_GROUPS for v in VARIANTS}
    cells = (
        {cell_rel(lk, st, rz, f, v, placeholder=False) for lk, st, rz in ALL_GROUPS for f in FACES for v in VARIANTS}
        | {cell_rel(lk, st, rz, f, 1, placeholder=True) for lk, st, rz in ALL_GROUPS for f in FACES}
    )
    assert len(meshes) == 140, len(meshes)
    assert len(models) == 160, len(models)
    assert len(cells) == 80, len(cells)
    # Test 7-tile N line starting at x=0 (even) + 4-tile W line at x=0, y=0..3
    n_set = {(x, 0) for x in range(7)}
    w_set = {(0, y) for y in range(4)}
    n_vars = [pick_variant(x, 0, True, lambda x0, y0: (x0, y0) in n_set, lambda x0, y0: (x0, y0) in w_set) for x in range(7)]
    w_vars = [pick_variant(0, y, False, lambda x0, y0: (x0, y0) in n_set, lambda x0, y0: (x0, y0) in w_set) for y in range(4)]
    assert n_vars == [2, 3, 2, 3, 2, 3, 1], n_vars
    assert w_vars == [2, 3, 2, 4], w_vars
    # Verify 4-way corner coincidence at (-PLANE_Y, -PLANE_Y) in PZ coords
    import math
    def _pz_pt(tile, v, face):
        tr, rot = face_transform(face)
        th = math.radians(-rot[1])
        c, s = math.cos(th), math.sin(th)
        rx, ry, rz = v[0], v[2], v[1]   # S * v
        mx = c * rx + s * rz             # Ry * S * v
        mz = -s * rx + c * rz
        px, py, pz = -mx, -mz, ry        # P * Ry * S * v
        return (round(tile[0] + px + tr[0], 4), round(tile[1] - py + tr[2], 4), round(pz + tr[1], 4))
    a_pt, b_pt = (-0.5, PLANE_Y, 0.0), (0.5, PLANE_Y, 0.0)
    corner = (round(-PLANE_Y, 4), round(-PLANE_Y, 4), 0.0)
    assert _pz_pt((0, 0), a_pt, "N") == corner
    assert _pz_pt((-1, 0), b_pt, "N") == corner
    assert _pz_pt((0, 0), a_pt, "W") == corner
    assert _pz_pt((0, -1), b_pt, "W") == corner
    print("spec ok")
