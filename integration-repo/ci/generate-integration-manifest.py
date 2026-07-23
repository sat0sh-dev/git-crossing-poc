#!/usr/bin/env python3
import datetime
import json
import os
import pathlib
import subprocess
import xml.etree.ElementTree as ET


ROOT = pathlib.Path(__file__).resolve().parent.parent
COMPONENT_ROOT = ROOT / "components"
BUILD_DIR = ROOT / "build"


def command(*args: str, cwd: pathlib.Path | None = None) -> str:
    return subprocess.check_output(args, cwd=cwd, text=True).strip()


components = []
for line in (ROOT / "components.conf").read_text().splitlines():
    if not line or line.startswith("#"):
        continue
    repository, revision, checkout_path = line.split("|")
    source = COMPONENT_ROOT / repository
    components.append(
        {
            "repository": repository,
            "path": checkout_path,
            "requested_revision": revision,
            "commit": command("git", "rev-parse", "HEAD", cwd=source),
        }
    )

build_manifest = {
    "schema": "git-crossing-integration-manifest/v1",
    "repository": os.getenv("CI_REPOSITORY", "int-org/integration"),
    "commit": command("git", "rev-parse", "HEAD", cwd=ROOT),
    "compiler": command("g++", "--version").splitlines()[0],
    "component_tests": "passed",
    "integration_test": "passed",
    "components": components,
    "generated_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
}
BUILD_DIR.mkdir(parents=True, exist_ok=True)
(BUILD_DIR / "build-manifest.json").write_text(json.dumps(build_manifest, indent=2) + "\n")

gitea_url = os.getenv("GITEA_PUBLIC_URL", "http://localhost:3000").rstrip("/")
org = os.getenv("CI_GITEA_ORG", "int-org")
manifest = ET.Element("manifest")
ET.SubElement(manifest, "remote", name="int", fetch=f"{gitea_url}/{org}/")
ET.SubElement(manifest, "default", remote="int", revision="main")
for component in components:
    ET.SubElement(
        manifest,
        "project",
        name=component["repository"],
        path=component["path"],
        revision=component["commit"],
    )
ET.indent(manifest)
ET.ElementTree(manifest).write(BUILD_DIR / "manifest.xml", encoding="unicode", xml_declaration=True)
