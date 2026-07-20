#!/usr/bin/env python3
"""Render the repo manifest from the single repository inventory."""

from __future__ import annotations

import argparse
from pathlib import Path
import xml.etree.ElementTree as ET


def repositories(path: Path):
    for number, raw in enumerate(path.read_text().splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        try:
            name, checkout_path = line.split("|", 1)
        except ValueError as exc:
            raise SystemExit(f"{path}:{number}: expected repository-name|checkout-path") from exc
        yield name.strip(), checkout_path.strip()


parser = argparse.ArgumentParser()
parser.add_argument("--repositories", required=True, type=Path)
parser.add_argument("--int-url", required=True)
parser.add_argument("--org", required=True)
parser.add_argument("--output", required=True, type=Path)
args = parser.parse_args()

manifest = ET.Element("manifest")
fetch = f"{args.int_url.rstrip('/')}/{args.org}/"
ET.SubElement(manifest, "remote", {"name": "int", "fetch": fetch})
ET.SubElement(manifest, "default", {
    "remote": "int", "revision": "refs/heads/supplier/mirror", "sync-j": "4"
})
for name, checkout_path in repositories(args.repositories):
    ET.SubElement(manifest, "project", {"name": f"{name}.git", "path": checkout_path})

ET.indent(manifest, space="  ")
args.output.parent.mkdir(parents=True, exist_ok=True)
ET.ElementTree(manifest).write(args.output, encoding="utf-8", xml_declaration=True)
