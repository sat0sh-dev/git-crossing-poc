#!/usr/bin/env python3
"""Validate the dependency-free JSON representation used as YAML 1.2."""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

HANDOFF_RE = re.compile(r"^HANDOFF-\d{4}-\d{3}$")
HASH_RE = re.compile(r"^[0-9a-f]{40}$")
CHANGE_ID_RE = re.compile(r"^I[0-9a-f]{40}$")


def fail(message: str) -> None:
    raise ValueError(message)


def validate(data: object, require_return: bool) -> None:
    if not isinstance(data, dict):
        fail("manifest root must be an object")
    required = {"schema_version", "handoff_id", "branch", "status", "repositories"}
    missing = sorted(required - data.keys())
    if missing:
        fail(f"missing fields: {', '.join(missing)}")
    if data["schema_version"] != 1:
        fail("schema_version must be 1")
    if not isinstance(data["handoff_id"], str) or not HANDOFF_RE.fullmatch(data["handoff_id"]):
        fail("invalid handoff_id")
    expected_status = "returned" if require_return else "handed_off"
    if data["status"] != expected_status:
        fail(f"status must be {expected_status}")
    repositories = data["repositories"]
    if not isinstance(repositories, list) or not repositories:
        fail("repositories must be a non-empty array")
    seen_paths: set[str] = set()
    for index, item in enumerate(repositories):
        label = f"repositories[{index}]"
        if not isinstance(item, dict):
            fail(f"{label} must be an object")
        for field in ("name", "path", "handoff_commit", "change_ids"):
            if field not in item:
                fail(f"{label}.{field} is required")
        if item["path"] in seen_paths:
            fail(f"duplicate repository path: {item['path']}")
        seen_paths.add(item["path"])
        if not isinstance(item["handoff_commit"], str) or not HASH_RE.fullmatch(item["handoff_commit"]):
            fail(f"{label}.handoff_commit is invalid")
        change_ids = item["change_ids"]
        if not isinstance(change_ids, list) or not change_ids:
            fail(f"{label}.change_ids must be non-empty")
        for change_id in change_ids:
            if not isinstance(change_id, str) or not CHANGE_ID_RE.fullmatch(change_id):
                fail(f"{label} has invalid Change-Id: {change_id!r}")
        if require_return:
            submitted = item.get("submitted_commit")
            if not isinstance(submitted, str) or not HASH_RE.fullmatch(submitted):
                fail(f"{label}.submitted_commit is required for return")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--return", dest="require_return", action="store_true")
    args = parser.parse_args()
    try:
        data = json.loads(args.manifest.read_text(encoding="utf-8"))
        validate(data, args.require_return)
    except (OSError, json.JSONDecodeError, ValueError) as exc:
        print(f"manifest validation failed: {exc}", file=sys.stderr)
        return 1
    print(f"manifest validation passed: {args.manifest}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

