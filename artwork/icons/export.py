"""Build RuaKey's two template layers from art.json. Requires librsvg."""
import json
import re
import subprocess
from pathlib import Path

here = Path(__file__).resolve().parent
resources = here.parents[1] / "RuaKey/Resources"
entries = json.loads((here / "art.json").read_text())
art = [entry["svg"] for entry in entries]
index = {}
for i, entry in enumerate(entries):
    for name in entry["names"]:
        if name in index:
            raise ValueError(f"Duplicate icon name: {name}")
        index[name] = i

# Draw the final visible contribution of each tone into its own alpha mask.
# Black occludes the other layer, including holes and overlapping shapes.
cell = 96
cols = 16
width = cols * cell
height = ((len(art) * 2 + cols - 1) // cols) * cell
sheet = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}">']
for i, source in enumerate(art):
    for layer, tone in enumerate(("lo", "hi")):
        n = i * 2 + layer
        x, y = n % cols * cell, n // cols * cell
        svg = source.replace("UNIQ", f"rk{n}_").replace("RKFILLUID", f"rk{n}_")
        svg = re.sub(r'(width|height)="24"', rf'\1="{cell}"', svg, count=2)
        svg = svg.replace(f"var(--{tone})", "white")
        svg = re.sub(r"var\(--(hi|lo)\)", "black", svg)
        sheet.append(f'<g transform="translate({x} {y})"><mask id="m{n}" maskUnits="userSpaceOnUse" x="0" y="0" width="{cell}" height="{cell}">{svg}</mask>'
                     f'<rect width="{cell}" height="{cell}" fill="white" mask="url(#m{n})"/></g>')
sheet.append("</svg>")
subprocess.run(["rsvg-convert", "-o", resources / "RKIcons.png"],
               input="".join(sheet).encode(), check=True)
(resources / "RKIcons.json").write_text(json.dumps(index, indent=2, sort_keys=True) + "\n")
