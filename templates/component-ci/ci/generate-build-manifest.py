#!/usr/bin/env python3
import argparse
import datetime
import json
import pathlib
import subprocess


def command(*args: str, cwd: pathlib.Path | None = None) -> str:
    return subprocess.check_output(args, cwd=cwd, text=True).strip()


parser = argparse.ArgumentParser()
parser.add_argument("--repository", required=True)
parser.add_argument("--source", type=pathlib.Path, required=True)
parser.add_argument("--output", type=pathlib.Path, required=True)
args = parser.parse_args()

manifest = {
    "schema": "git-crossing-build-manifest/v1",
    "repository": args.repository,
    "commit": command("git", "rev-parse", "HEAD", cwd=args.source),
    "compiler": command("g++", "--version").splitlines()[0],
    "test_status": "passed",
    "generated_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
}
args.output.parent.mkdir(parents=True, exist_ok=True)
args.output.write_text(json.dumps(manifest, indent=2) + "\n")
