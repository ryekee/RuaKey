"""Embed localized plain text in the existing Sparkle feed, before publication."""
import json
from pathlib import Path
import sys
import xml.etree.ElementTree as ET

SPARKLE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE)


def embed(feed, notes):
    tree = ET.parse(feed)
    items = tree.findall("./channel/item")
    if not items:
        raise ValueError("Empty appcast")
    for item in items:
        build = item.findtext(f"{{{SPARKLE}}}version")
        version = item.findtext(f"{{{SPARKLE}}}shortVersionString")
        entry = next((v for v in notes["versions"]
                      if str(v["build"]) == build and v["version"] == version), None)
        if not entry:
            raise ValueError(f"Missing release notes for {version} ({build})")
        lines = [line for section in entry["sections"] for line in section["items"]]
        if not lines:
            raise ValueError(f"Empty release notes for {version} ({build})")
        for old in item.findall("description"):
            item.remove(old)
        for lang in ("en", "zh-Hans", "zh-Hant", "ja"):
            node = ET.SubElement(item, "description", {"xml:lang": lang, f"{{{SPARKLE}}}format": "plain-text"})
            node.text = "\n".join("• " + (line.get(lang) or line["en"]).strip() for line in lines)
    ET.indent(tree)
    tree.write(feed, encoding="utf-8", xml_declaration=True)


if __name__ == "__main__":
    embed(Path(sys.argv[1]), json.loads(Path(sys.argv[2]).read_text()))
