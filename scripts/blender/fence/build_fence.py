"""Knox Pass fence: build static .glb variants v0..v4 per (look, story, razor) -> export/*.glb.

Usage:
    "C:/Program Files/Blender Foundation/Blender 5.2/blender.exe" -b --factory-startup --python build_fence.py
    "C:/Program Files/Blender Foundation/Blender 5.2/blender.exe" -b --factory-startup --python build_fence.py -- all

Reuses ../gate/build_gate.py (Builder, atlas layout) and ../slide/atlas.py (extend) read-only.
Never touches or re-exports any existing gate/slide/barrier folders.
"""
import importlib.util
import math
import sys
import types
from pathlib import Path

import bmesh
import bpy
from mathutils import Vector

sys.dont_write_bytecode = True

HERE = Path(__file__).resolve().parent
GATE = HERE.parent / "gate"
SLIDE = HERE.parent / "slide"

BG = types.ModuleType("build_gate")
BG.__file__ = str(GATE / "build_gate.py")
_src = (GATE / "build_gate.py").read_text(encoding="utf-8")
exec(compile(_src[:_src.index("\nlooks = sys.argv")], BG.__file__, "exec"), BG.__dict__)
A = BG.A


def _load(name, path):
    sp = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(sp)
    sp.loader.exec_module(mod)
    return mod


S = _load("knoxpass_fence_spec", HERE / "spec.py")
_load("knoxpass_slide_atlas", SLIDE / "atlas.py").extend(A)


# ---------------------------------------------------------------- geometry helpers
def _clip_poly_x(poly, lo, hi):
    """Sutherland-Hodgman clip of 2D (x, z) polygon against lo <= x <= hi."""
    def clip_half(pts, keep_fn, intersect_fn):
        if not pts:
            return []
        out = []
        prev = pts[-1]
        prev_in = keep_fn(prev)
        for cur in pts:
            cur_in = keep_fn(cur)
            if cur_in:
                if not prev_in:
                    out.append(intersect_fn(prev, cur))
                out.append(cur)
            elif prev_in:
                out.append(intersect_fn(prev, cur))
            prev, prev_in = cur, cur_in
        return out

    def ix_at(x_val):
        def fn(a, b):
            dx = b[0] - a[0]
            if abs(dx) < 1e-12:
                return (x_val, a[1])
            t = (x_val - a[0]) / dx
            return (x_val, a[1] + t * (b[1] - a[1]))
        return fn

    pts = clip_half(poly, lambda p: p[0] >= lo - 1e-7, ix_at(lo))
    return clip_half(pts, lambda p: p[0] <= hi + 1e-7, ix_at(hi))


def beam_clip_x(m, p0, p1, w, y0, y1, paint, clip_lo, clip_hi, skip_lo=False, skip_hi=False):
    """Diagonal brace in XZ plane from p0 to p1, clipped to [clip_lo, clip_hi]."""
    p0v, p1v = Vector(p0), Vector(p1)
    d = (p1v - p0v).normalized()
    n = Vector((-d.y, d.x)) * (w / 2.0)
    poly = _clip_poly_x([(q.x, q.y) for q in (p0v + n, p1v + n, p1v - n, p0v - n)], clip_lo, clip_hi)
    if len(poly) < 3:
        return
    mid_x = sum(p[0] for p in poly) / len(poly)
    mid_z = sum(p[1] for p in poly) / len(poly)
    uv = A.swatch_uv(paint)
    for y, s in ((y0, -1), (y1, 1)):
        m.face([(x, y, z) for x, z in poly], [uv] * len(poly), (0, s, 0))
    for i in range(len(poly)):
        ax, az = poly[i]
        bx, bz = poly[(i + 1) % len(poly)]
        if skip_lo and abs(ax - clip_lo) < 1e-5 and abs(bx - clip_lo) < 1e-5:
            continue
        if skip_hi and abs(ax - clip_hi) < 1e-5 and abs(bx - clip_hi) < 1e-5:
            continue
        if (ax - bx) ** 2 + (az - bz) ** 2 < 1e-10:
            continue
        ox = (ax + bx) / 2.0 - mid_x
        oz = (az + bz) / 2.0 - mid_z
        m.face([(ax, y0, az), (bx, y0, bz), (bx, y1, bz), (ax, y1, az)], [uv] * 4, (ox, 0, oz))


# ---------------------------------------------------------------- posts (at x = -0.5 / +0.5, y = PLANE_Y)
def post_parts(m, look, story, x):
    g = S.geometry(look)
    y, hw, top = S.PLANE_Y, S.FENCE_POST_HW, S.TOP[story]
    hp = top + 0.10
    # Concrete footing flush with post face (must not protrude past post face when meeting gate leaves, plan sec 5).
    if g != "E":
        m.box((x - hw, y - hw, 0.0), (x + hw, y + hw, 0.16), "footing")
    if g == "D":
        m.box((x - hw, y - hw, 0.16), (x + hw, y + hw, hp - 0.04),
              lambda ax, sg: "cap" if ax == 2 else (A.PANEL2, 1.0, 1.0))
        m.pyramid(x, y, hw, hw, hp - 0.04, hp + 0.05, "cap")
    elif g == "E":
        m.box((x - hw, y - hw, 0.0), (x + hw, y + hw, hp - 0.04),
              lambda ax, sg: "post" if ax == 2 else (A.PANEL2, 1.0, 1.0))
        m.box((x - hw - 0.02, y - hw - 0.02, hp - 0.04), (x + hw + 0.02, y + hw + 0.02, hp + 0.02), "stone_cap", skip=())
        m.pyramid(x, y, hw, hw, hp + 0.02, hp + 0.08, "stone_cap")
    else:
        m.box((x - hw, y - hw, 0.16), (x + hw, y + hw, hp),
              lambda ax, sg: "post" if ax == 2 else (A.PANEL2, 1.0, 1.0))
        m.box((x - hw - 0.02, y - hw - 0.02, hp), (x + hw + 0.02, y + hw + 0.02, hp + 0.04), "cap", skip=())


# ---------------------------------------------------------------- panels (variants 0..4)
def panel_parts(m, look, story, variant):
    """Build the fence panel inside [-0.5, +0.5] for variant 0..4."""
    g = S.geometry(look)
    y, hw, top, z0 = S.PLANE_Y, S.FENCE_POST_HW, S.TOP[story], S.FZ0
    t = 0.10 if g == "E" else S.SS.LEAF_T[g]
    y0, y1 = y - t / 2.0, y + t / 2.0

    is_single = variant in (0, 1)
    is_left = variant == 2
    is_right = variant in (3, 4)

    # Closed panel endpoints: extend 0.01 inside the post face at x = -0.5 / +0.5 so neighbours connect cleanly.
    in_a = -0.5 + hw - 0.01
    in_b = 0.5 - hw + 0.01
    xa = -0.5 if is_right else in_a
    xb = 0.5 if is_left else in_b
    open_a = is_right
    open_b = is_left

    def skip_open(extra=()):
        s = list(extra) + [(2, -1)]
        if open_a:
            s.append((0, -1))
        if open_b:
            s.append((0, 1))
        return tuple(s)

    rx0 = xa if open_a else xa + t
    rx1 = xb if open_b else xb - t

    if g == "A":
        if not open_a:
            m.box((xa, y0, z0), (xa + t, y1, top), "frame")
        if not open_b:
            m.box((xb - t, y0, z0), (xb, y1, top), "frame")
        rails = [z0, top - t] + ([2.25 - t / 2.0] if story == 2 else [])
        for zr in rails:
            m.box((rx0, y0, zr), (rx1, y1, zr + t), "frame", skip=skip_open())
        if is_single:
            m.beam((xa + t, z0 + t), (xb - t, top - t), 0.055, y - 0.022, y + 0.022, "brace")
            m.slab(xa + t - 0.01, xb - t + 0.01, y - 0.002, y + 0.002, z0 + t - 0.01, top - t + 0.01, (A.PANEL, 1.0, 1.0))
        else:
            # 2-tile continuous panel: diagonal brace spans full 2-tile bay and is clipped at seam x = +/-0.5.
            full_a = (in_a + t) if is_left else (in_a - 1.0 + t)
            full_b = (in_b + 1.0 - t) if is_left else (in_b - t)
            beam_clip_x(m, (full_a, z0 + t), (full_b, top - t), 0.055, y - 0.022, y + 0.022, "brace",
                        rx0, rx1, skip_lo=open_a, skip_hi=open_b)
            # Mid vertical mullion split cleanly at the seam
            mt = t * 0.4
            if is_left:
                m.box((0.5 - mt, y0 + 0.01, z0 + t), (0.5, y1 - 0.01, top - t), "frame", skip=((2, -1), (0, 1)))
                m.slab(xa + t - 0.01, 0.5, y - 0.002, y + 0.002, z0 + t - 0.01, top - t + 0.01, (A.PANEL, 1.0, 1.0))
            else:
                m.box((-0.5, y0 + 0.01, z0 + t), (-0.5 + mt, y1 - 0.01, top - t), "frame", skip=((2, -1), (0, -1)))
                m.slab(-0.5, xb - t + 0.01, y - 0.002, y + 0.002, z0 + t - 0.01, top - t + 0.01, (A.PANEL, 1.0, 1.0))

    elif g == "B":
        sx0 = -0.5 if open_a else xa + 0.02
        sx1 = 0.5 if open_b else xb - 0.02
        # Panel sheet: edge=None omits end caps so 2-tile seam has no internal coplanar faces; frame encloses top/ends.
        m.slab(sx0, sx1, y - 0.02, y + 0.02, z0 + 0.02, top - 0.02, (A.PANEL, 1.0, 1.0))
        if not open_a:
            m.box((xa, y0, z0), (xa + t, y1, top), "frame")
        if not open_b:
            m.box((xb - t, y0, z0), (xb, y1, top), "frame")
        m.box((rx0, y0, z0), (rx1, y1, z0 + t), "frame", skip=skip_open())
        m.box((rx0, y0, top - t), (rx1, y1, top), "frame", skip=skip_open())
        n = 3 * story
        for i in range(1, n + 1):
            z = z0 + (top - z0) * i / (n + 1)
            m.box((rx0, y - 0.04, z - 0.035), (rx1, y + 0.04, z + 0.035), "rib", skip=skip_open())
        if not is_single:
            mt = t * 0.4
            if is_left:
                m.box((0.5 - mt, y0 + 0.018, z0 + t), (0.5, y1 - 0.018, top - t), "rib", skip=((2, -1), (0, 1)))
            else:
                m.box((-0.5, y0 + 0.018, z0 + t), (-0.5 + mt, y1 - 0.018, top - t), "rib", skip=((2, -1), (0, -1)))

    elif g == "C":
        bar_top = top - 0.22
        if not open_a:
            m.box((xa, y0, z0), (xa + t, y1, bar_top), "rail", skip=((2, -1), (2, 1)))
            m.pyramid(xa + t / 2.0, y, t / 2.0, t / 2.0, bar_top, top, "top")
        if not open_b:
            m.box((xb - t, y0, z0), (xb, y1, bar_top), "rail", skip=((2, -1), (2, 1)))
            m.pyramid(xb - t / 2.0, y, t / 2.0, t / 2.0, bar_top, top, "top")
        rails = [(z0, z0 + 0.12), (bar_top - 0.29, bar_top - 0.17)] + ([(2.0, 2.1)] if story == 2 else [])
        for rz0, rz1 in rails:
            m.box((rx0, y0, rz0), (rx1, y1, rz1), "rail", skip=skip_open())
        span = rx1 - rx0
        n = max(2, round(span / 0.14))
        for i in range(n):
            bx = rx0 + (i + 0.5) * span / n
            m.box((bx - 0.0175, y - 0.0175, z0 + 0.06), (bx + 0.0175, y + 0.0175, bar_top), "bar", skip=((2, -1), (2, 1)))
            m.pyramid(bx, y, 0.035, 0.035, bar_top - 0.02, top - 0.04, "top")

    elif g == "D":
        d = 0.025
        m.slab(xa, xb, y - d, y + d, z0 + 0.06, top, (A.PANEL, 1.0, 1.0))
        m.rect(2, 1, top, xa, xb, y - d, y + d, "top")
        if not open_a:
            m.rect(0, -1, xa, y - d, y + d, z0 + 0.06, top, "top")
        if not open_b:
            m.rect(0, 1, xb, y - d, y + d, z0 + 0.06, top, "top")
        m.box((xa, y - 0.045, z0), (xb, y + 0.045, z0 + 0.07), "hinge", skip=skip_open())
        rails = [(z0 + 0.14, z0 + 0.36)] + ([(2.14, 2.36)] if story == 2 else []) + [(top - 0.26, top - 0.04)]
        for s in (-1, 1):
            ya, yb = sorted((y + s * d, y + s * t / 2.0))
            ya_b, yb_b = sorted((y + s * d, y + s * (t / 2.0 - 0.002)))
            for rz0, rz1 in rails:
                m.box((xa, ya, rz0), (xb, yb, rz1),
                      lambda ax, sg: (A.STRIP, 1.0, None) if ax == 1 else "rail", skip=skip_open())
            for (_, lo), (hi, _) in zip(rails, rails[1:]):
                if is_single:
                    m.beam((xa + 0.08, lo - 0.02), (xb - 0.08, hi + 0.02), 0.14, ya_b, yb_b, "brace")
                else:
                    full_a = (in_a + 0.08) if is_left else (in_a - 1.0 + 0.08)
                    full_b = (in_b + 1.0 - 0.08) if is_left else (in_b - 0.08)
                    beam_clip_x(m, (full_a, lo - 0.02), (full_b, hi + 0.02), 0.14, ya_b, yb_b, "brace",
                                xa, xb, skip_lo=open_a, skip_hi=open_b)

    elif g == "E":
        d = 0.05
        m.slab(xa, xb, y - d, y + d, z0, top, (A.PANEL, 1.0, 1.0))
        m.rect(2, 1, top, xa, xb, y - d, y + d, "top")
        if not open_a:
            m.rect(0, -1, xa, y - d, y + d, z0, top, "top")
        if not open_b:
            m.rect(0, 1, xb, y - d, y + d, z0, top, "top")
        bands = (0.55, 1.55) if story == 1 else (0.75, 2.35, 3.75)
        for s in (-1, 1):
            ya, yb = sorted((y + s * d, y + s * (d + 0.015)))
            for rz in bands:
                m.box((xa, ya, rz - 0.08), (xb, yb, rz + 0.08),
                      lambda ax, sg: (A.STRIP, 1.0, None) if ax == 1 else "band", skip=skip_open())

    elif g == "F":
        ft, k = 0.10, t / 2.0
        yf0, yf1 = y - ft / 2.0, y + ft / 2.0
        rx0 = xa if open_a else xa + ft
        rx1 = xb if open_b else xb - ft
        if not open_a:
            m.box((xa, yf0, z0), (xa + ft, yf1, top), "frame")
        if not open_b:
            m.box((xb - ft, yf0, z0), (xb, yf1, top), "frame")
        rails = [z0, top - ft] + ([2.25 - ft / 2.0] if story == 2 else [])
        for zr in rails:
            m.box((rx0, yf0, zr), (rx1, yf1, zr + ft), "frame", skip=skip_open())
        if is_single:
            m.beam((xa + ft, z0 + ft), (xb - ft, top - ft), 0.055, y - 0.022, y + 0.022, "brace")
            m.slab(xa + ft - 0.01, xb - ft + 0.01, y - 0.002, y + 0.002, z0 + ft - 0.01, top - ft + 0.01, (A.PANEL, 1.0, 1.0))
        else:
            full_a = (in_a + ft) if is_left else (in_a - 1.0 + ft)
            full_b = (in_b + 1.0 - ft) if is_left else (in_b - ft)
            beam_clip_x(m, (full_a, z0 + ft), (full_b, top - ft), 0.055, y - 0.022, y + 0.022, "brace",
                        rx0, rx1, skip_lo=open_a, skip_hi=open_b)
            mt = ft * 0.4
            if is_left:
                m.box((0.5 - mt, yf0 + 0.01, z0 + ft), (0.5, yf1 - 0.01, top - ft), "frame", skip=((2, -1), (0, 1)))
                m.slab(xa + ft - 0.01, 0.5, y - 0.002, y + 0.002, z0 + ft - 0.01, top - ft + 0.01, (A.PANEL, 1.0, 1.0))
            else:
                m.box((-0.5, yf0 + 0.01, z0 + ft), (-0.5 + mt, yf1 - 0.01, top - ft), "frame", skip=((2, -1), (0, -1)))
                m.slab(-0.5, xb - ft + 0.01, y - 0.002, y + 0.002, z0 + ft - 0.01, top - ft + 0.01, (A.PANEL, 1.0, 1.0))
        m.box((xa, y - k, z0), (xb, y + k, z0 + 0.30),
              lambda ax, sg: (A.STRIP, 1.0, None) if ax == 1 else "frame", skip=skip_open())

    elif g == "G":
        ft, rail = 0.09, top - 0.46
        yf0, yf1 = y - ft / 2.0, y + ft / 2.0
        rx0 = xa if open_a else xa + ft
        rx1 = xb if open_b else xb - ft
        if not open_a:
            m.box((xa, yf0, z0), (xa + ft, yf1, rail), "frame")
        if not open_b:
            m.box((xb - ft, yf0, z0), (xb, yf1, rail), "frame")
        rails = [z0, rail - ft] + ([2.25 - ft / 2.0] if story == 2 else [])
        for zr in rails:
            m.box((rx0, yf0, zr), (rx1, yf1, zr + ft), "frame", skip=skip_open())
        sx0 = -0.5 if open_a else xa + ft - 0.01
        sx1 = 0.5 if open_b else xb - ft + 0.01
        m.slab(sx0, sx1, y - 0.002, y + 0.002, z0 + ft - 0.01, rail - ft + 0.01, (A.PANEL, 1.0, 1.0))
        for px in ((xa,) if not open_a else ()) + ((xb - ft,) if not open_b else ()):
            m.box((px + 0.01, y - 0.02, rail), (px + ft - 0.01, y + 0.02, rail + 0.42), "frame")
        for dz in (0.14, 0.27, 0.40):
            m.box((xa, y - 0.008, rail + dz - 0.008), (xb, y + 0.008, rail + dz + 0.008), "bar", skip=skip_open())
        for dy in (-1, 1):
            yy = y + dy * (t / 2.0 - 0.002)
            m.slab(xa, xb, yy - 0.002, yy + 0.002, rail + 0.02, rail + 0.44, (A.STRIP, 1.0, None))


# ---------------------------------------------------------------- razor wire topper (low-poly ~340 tris/tile)
def _add_prism(m, p0, p1, half_w, paint):
    p0v, p1v = Vector(p0), Vector(p1)
    d = (p1v - p0v).normalized()
    up = Vector((0, 0, 1)) if abs(d.z) < 0.9 else Vector((1, 0, 0))
    u = d.cross(up).normalized() * half_w
    v = d.cross(u).normalized() * half_w
    r0 = [p0v + u + v, p0v - u + v, p0v - u - v, p0v + u - v]
    r1 = [p1v + u + v, p1v - u + v, p1v - u - v, p1v + u - v]
    uv = A.swatch_uv(paint)
    for i in range(4):
        j = (i + 1) % 4
        out = ((r0[i] + r0[j] + r1[j] + r1[i]) / 4.0) - ((p0v + p1v) / 2.0)
        m.face([tuple(r0[i]), tuple(r0[j]), tuple(r1[j]), tuple(r1[i])], [uv] * 4, tuple(out))


def _sweep_tube(m, pts, r, paint, sides=3):
    uv = A.swatch_uv(paint)
    rings = []
    for idx, p in enumerate(pts):
        t = (pts[min(idx + 1, len(pts) - 1)] - pts[max(idx - 1, 0)]).normalized()
        ref = Vector((0, 0, 1)) if abs(t.z) < 0.9 else Vector((1, 0, 0))
        u = t.cross(ref).normalized() * r
        v = t.cross(u).normalized() * r
        ring = [p + u * math.cos(2 * math.pi * k / sides) + v * math.sin(2 * math.pi * k / sides) for k in range(sides)]
        rings.append((p, ring))
    for (p0, r0), (p1, r1) in zip(rings, rings[1:]):
        mid = (p0 + p1) / 2.0
        for k in range(sides):
            kn = (k + 1) % sides
            out = ((r0[k] + r0[kn] + r1[kn] + r1[k]) / 4.0) - mid
            m.face([tuple(r0[k]), tuple(r0[kn]), tuple(r1[kn]), tuple(r1[k])], [uv] * 4, tuple(out))


def razor_parts(m, story, a_post, b_post):
    """Add low-poly (~340 tris/tile) concertina razor wire + Y brackets on top of the fence.

    Base sits at TOP[story] + 0.055 (radius 0.205 centred at TOP[story] + 0.26), matching plan section 5.
    Uses integer 3 full helical turns per 1-tile span [-0.5, +0.5] so adjacent tiles meet seamlessly at x = +/-0.5.
    UVs map to atlas swatches ("cap" for arms, "stone_cap" for wire/blades) so no extra material or texture is needed.
    """
    y = S.PLANE_Y
    z_base = S.TOP[story]
    radius = 0.205
    zc = z_base + 0.26
    wire_r = 0.0085
    arm_xs = ([(-0.5)] if a_post else []) + ([(0.5)] if b_post else [])

    for ax in arm_xs:
        _add_prism(m, (ax, y, z_base - 0.02), (ax, y, z_base + 0.14), 0.020, "hinge")
        for s in (-1, 1):
            _add_prism(m, (ax, y, z_base + 0.10), (ax, y + s * 0.21, z_base + 0.39), 0.016, "hinge")

    turns = 3
    steps = turns * 6          # 18 segments/coil -> 2 * 18 * 3 * 2 = 216 tris
    blade_uv = A.swatch_uv("stone_cap")
    for dir_sign, phase in ((1.0, 0.0), (-1.0, math.pi)):
        pts = []
        for i in range(steps + 1):
            u = i / steps
            x = -0.5 + u
            ang = dir_sign * turns * 2.0 * math.pi * u + phase
            pts.append(Vector((x, y + radius * math.cos(ang), zc + radius * math.sin(ang))))
        _sweep_tube(m, pts, wire_r, "stone_cap", sides=3)

        for i in range(steps):
            u = (i + 0.5) / steps
            ang = dir_sign * turns * 2.0 * math.pi * u + phase
            p = Vector((-0.5 + u, y + radius * math.cos(ang), zc + radius * math.sin(ang)))
            rad = Vector((0.0, p.y - y, p.z - zc)).normalized()
            tang = (pts[i + 1] - pts[i]).normalized()
            tri = [tuple(p + tang * 0.022 + rad * 0.004), tuple(p + rad * 0.024), tuple(p - tang * 0.022 + rad * 0.004)]
            # Double-sided triangle blade (2 tris) so visible from both sides under backface culling.
            nrm = (Vector(tri[1]) - Vector(tri[0])).cross(Vector(tri[2]) - Vector(tri[0]))
            m.face(tri, [blade_uv] * 3, tuple(nrm))
            m.face(tri[::-1], [blade_uv] * 3, tuple(-nrm))

    for py, pz in ((y, zc + radius), (y - radius * 0.85, zc), (y + radius * 0.85, zc)):
        _sweep_tube(m, [Vector((-0.5, py, pz)), Vector((0.5, py, pz))], 0.007, "stone_cap", sides=3)


def variant_parts(look, story, razor, variant):
    a_post = variant in (0, 1, 2)
    b_post = variant in (1, 4)

    def build(m):
        if a_post:
            post_parts(m, look, story, -0.5)
        if b_post:
            post_parts(m, look, story, 0.5)
        panel_parts(m, look, story, variant)
        if razor:
            razor_parts(m, story, a_post, b_post)
    return build


def material(look):
    path = S.texture_path(look)
    mat = bpy.data.materials.new(S.texture_name(look))
    nt = mat.node_tree
    bsdf = nt.nodes["Principled BSDF"]
    bsdf.inputs["Roughness"].default_value = 0.6
    tex = nt.nodes.new("ShaderNodeTexImage")
    img = bpy.data.images.load(str(path), check_existing=True)
    img.name = S.texture_name(look)
    tex.image = img
    tex.interpolation = "Closest"
    nt.links.new(tex.outputs["Color"], bsdf.inputs["Base Color"])
    if S.geometry(look) in S.CUTOUT:
        rnd = nt.nodes.new("ShaderNodeMath")
        rnd.operation = "ROUND"
        nt.links.new(tex.outputs["Alpha"], rnd.inputs[0])
        nt.links.new(rnd.outputs[0], bsdf.inputs["Alpha"])
    return mat


def build_variant(name, parts, look):
    bpy.ops.wm.read_factory_settings(use_empty=True)
    sc = bpy.context.scene
    m = BG.Builder()
    parts(m)
    me = m.to_mesh(name)
    me.materials.append(material(S.geometry(look)))
    obj = bpy.data.objects.new(name, me)
    sc.collection.objects.link(obj)
    for o in sc.objects:
        o.select_set(o == obj)
    path = HERE / "export" / f"{name}.glb"
    path.parent.mkdir(parents=True, exist_ok=True)
    bpy.ops.export_scene.gltf(
        filepath=str(path), export_format="GLB", use_selection=True, export_yup=True, export_apply=False,
        export_texcoords=True, export_normals=True, export_materials="EXPORT", export_image_format="AUTO",
        export_skins=False, export_animations=False, export_cameras=False, export_lights=False,
    )
    tris = sum(len(p.vertices) - 2 for p in me.polygons)
    print(f"[build_fence] {name}: verts={len(me.vertices)} tris={tris} -> {path}")


if __name__ == "__main__":
    args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    if "proto" in args:
        groups = list(S.PROTO_GROUPS)
    else:
        groups = list(S.ALL_GROUPS)
    built = set()
    for look, story, razor in groups:
        geo = S.geometry(look)
        for v in S.VARIANTS:
            name = S.mesh_name(geo, story, razor, v)
            if name not in built:
                built.add(name)
                build_variant(name, variant_parts(geo, story, razor, v), geo)
    print(f"[build_fence] done ({len(built)} glbs)")
