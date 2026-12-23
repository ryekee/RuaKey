#!/usr/bin/env python3
"""Regenerate the app icon, retaining the legacy two-directory invocation."""
from pathlib import Path
import subprocess
import sys

if len(sys.argv) not in (1, 3):
    sys.exit("Usage: make-appicon.py [legacy_assets_dir appiconset_dir]")
root = Path(__file__).resolve().parents[1]
output = Path(sys.argv[2]).resolve() if len(sys.argv) == 3 else root / "RuaKey/Assets.xcassets/AppIcon.appiconset"
subprocess.run(["node", root / "scripts/render-brand.mjs", "--appicon", output], check=True)
