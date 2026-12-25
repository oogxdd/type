#!/usr/bin/env python3
"""Fail when a workspace crate depends on a workspace crate it may not import.

Layers follow docs/architecture/12-modular-core.md: imports point downward
only, and shells import the `type-core` facade alone. Add each new crate to
LAYERS; an unknown workspace crate is an error so that the table stays whole.
"""
import json
import subprocess
import sys

# Higher number = higher layer. A crate may depend only on crates in a lower
# layer, and shells (SHELL) only on the facade.
LAYERS = {
    "type-note": 10,
    "type-sync-peer": 20,
    "type-core": 50,
    "type-ffi": 90,
    "type-gpui": 90,
}
FACADE = "type-core"
SHELLS = {"type-ffi", "type-gpui"}


def main() -> int:
    meta = json.loads(
        subprocess.check_output(
            ["cargo", "metadata", "--format-version", "1", "--no-deps"]
        )
    )
    names = {pkg["name"] for pkg in meta["packages"]}
    errors = []
    for name in sorted(names - LAYERS.keys()):
        errors.append(f"{name}: not in LAYERS in scripts/check-layers.py")
    for pkg in meta["packages"]:
        src = pkg["name"]
        for dep in pkg["dependencies"]:
            dst = dep["name"]
            if dst not in names or dep.get("kind") == "dev":
                continue
            if src in SHELLS and dst != FACADE:
                errors.append(f"{src} -> {dst}: shells import only {FACADE}")
            elif LAYERS.get(dst, 0) >= LAYERS.get(src, 0):
                errors.append(f"{src} -> {dst}: must point to a lower layer")
    for line in errors:
        print(f"check-layers: {line}", file=sys.stderr)
    if not errors:
        print(f"check-layers: {len(names)} crates ok")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
