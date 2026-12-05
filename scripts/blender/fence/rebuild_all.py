"""One-shot full rebuild for all 32 Knox Pass fence groups (Blender export, verify, renders, manifest, MOD build & check).

Usage from repo root after editing PLANE_Y or fence geometry:
    python scripts/blender/fence/rebuild_all.py
"""
import argparse
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
DEFAULT_BLENDER = r"C:\Program Files\Blender Foundation\Blender 5.2\blender.exe"


def run(cmd: list[str], cwd: Path) -> None:
    print("+", " ".join(cmd), flush=True)
    subprocess.run(cmd, cwd=cwd, check=True)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--blender", default=DEFAULT_BLENDER)
    ap.add_argument("--skip-render", action="store_true", help="skip Cycles renders when only geometry/smoke check changed")
    args = ap.parse_args()

    py = sys.executable
    b = args.blender
    run([py, str(HERE / "spec.py")], HERE)
    run([b, "-b", "--factory-startup", "--python", str(HERE / "build_fence.py"), "--", "all"], HERE)
    run([b, "-b", "--factory-startup", "--python", str(HERE / "verify_fence.py"), "--", "all"], HERE)
    if not args.skip_render:
        run([b, "-b", "--factory-startup", "--python", str(HERE / "render_fence_assets.py"), "--", "all", "cells", "icons", "check"], HERE)
    run([py, str(HERE / "assemble.py"), "--all"], HERE)
    run([py, str(REPO / "scripts" / "build_barrier_tiles.py")], REPO)
    run([py, str(REPO / "scripts" / "build_barrier_tiles.py"), "--check"], REPO)


if __name__ == "__main__":
    main()
