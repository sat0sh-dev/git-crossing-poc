#!/usr/bin/env python3
"""Three-pane Git observer for the Int / Ext / Gerrit PoC."""

from __future__ import annotations

import base64
import json
import os
import re
import shlex
import subprocess
import threading
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from http import HTTPStatus
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any


HOST = os.getenv("OBSERVER_HOST", "0.0.0.0")
PORT = int(os.getenv("OBSERVER_PORT", "8090"))
DATA_DIR = Path(os.getenv("OBSERVER_DATA_DIR", "/var/lib/git-observer"))
STATE_DIR = Path(os.getenv("OBSERVER_STATE_DIR", "/app/state"))
STATIC_DIR = Path(__file__).resolve().parent.parent / "frontend"
INT_GITEA_ORG = os.getenv("INT_GITEA_ORG", "int-org")
EXT_GITEA_ORG = os.getenv("EXT_GITEA_ORG", "ext-org")
GITEA_USER = os.getenv("GITEA_ADMIN_USER", "poc-admin")
GITEA_PASSWORD = os.getenv("GITEA_ADMIN_PASSWORD", "")
GERRIT_USER = os.getenv("GERRIT_ADMIN_USER", "admin")
GERRIT_TOKEN = os.getenv("GERRIT_ADMIN_TOKEN", "")

def load_repositories() -> dict[str, str]:
    config = Path(os.getenv("OBSERVER_REPOSITORIES_FILE", "/app/config/repositories.conf"))
    result: dict[str, str] = {}
    for number, raw in enumerate(config.read_text().splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        try:
            name, project_path = line.split("|", 1)
        except ValueError as exc:
            raise RuntimeError(f"{config}:{number}: expected repository-name|checkout-path") from exc
        result[name.strip()] = project_path.strip()
    if not result:
        raise RuntimeError(f"no repositories configured in {config}")
    return result


REPOSITORIES = load_repositories()

SERVERS = {
    "int": {
        "label": f"Gitea / {INT_GITEA_ORG}",
        "base_url": os.getenv("INT_GIT_URL", "http://gitea:3000"),
        "org": INT_GITEA_ORG,
        "color": "#1565c0",
    },
    "ext": {
        "label": f"Gitea / {EXT_GITEA_ORG}",
        "base_url": os.getenv("EXT_GIT_URL", "http://gitea:3000"),
        "org": EXT_GITEA_ORG,
        "color": "#2e7d32",
    },
    "gerrit": {
        "label": "Supplier Gerrit",
        "base_url": os.getenv("GERRIT_GIT_URL", "http://supplier-gerrit:8080"),
        "color": "#b26a00",
    },
}

CHANGE_ID_RE = re.compile(r"^Change-Id:\s*(I[0-9a-fA-F]{40})\s*$", re.MULTILINE)
HANDOFF_ID_RE = re.compile(r"(?:^|\b)(HANDOFF-\d{4}-\d{3})(?:\b|$)")
SAFE_REV_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._/@{}^~:+-]*(?:\.{2,3}[A-Za-z0-9._/@{}^~:+-]+)?$")
LOCKS: dict[str, threading.Lock] = {}
ACTION_RUN_FIELDS = (
    "id", "name", "status", "run_number", "event", "head_branch", "head_sha",
    "display_title", "created_at", "updated_at", "url",
)


@dataclass(frozen=True)
class GitTarget:
    server: str
    repo: str
    project_path: str
    mirror: Path
    url: str


class ObserverError(RuntimeError):
    pass


def target_for(server: str, repo: str) -> GitTarget:
    if server not in SERVERS:
        raise ObserverError(f"unknown server: {server}")
    if repo not in REPOSITORIES:
        raise ObserverError(f"unknown repository: {repo}")
    project_path = REPOSITORIES[repo]
    base_url = SERVERS[server]["base_url"].rstrip("/")
    if server == "gerrit":
        url = f"{base_url}/a/{project_path}"
    else:
        url = f"{base_url}/{SERVERS[server]['org']}/{repo}.git"
    return GitTarget(server, repo, project_path, DATA_DIR / server / f"{repo}.git", url)


def auth_args(server: str) -> list[str]:
    if server == "gerrit":
        if not GERRIT_TOKEN:
            return []
        credentials = f"{GERRIT_USER}:{GERRIT_TOKEN}"
    else:
        if not GITEA_PASSWORD:
            return []
        credentials = f"{GITEA_USER}:{GITEA_PASSWORD}"
    token = base64.b64encode(credentials.encode()).decode()
    return ["-c", f"http.extraHeader=Authorization: Basic {token}"]


def sanitized(text: str) -> str:
    credentials = [(GERRIT_USER, GERRIT_TOKEN), (GITEA_USER, GITEA_PASSWORD)]
    for user, secret in credentials:
        if secret:
            text = text.replace(secret, "***")
            text = text.replace(base64.b64encode(f"{user}:{secret}".encode()).decode(), "***")
    return text


def run_git(target: GitTarget, args: list[str], *, timeout: int = 30) -> str:
    command = ["git", *auth_args(target.server), "-C", str(target.mirror), *args]
    result = subprocess.run(command, capture_output=True, text=True, timeout=timeout, check=False)
    if result.returncode:
        message = result.stderr.strip() or result.stdout.strip() or "git command failed"
        raise ObserverError(sanitized(message))
    return result.stdout


def refresh_mirror(server: str, repo: str) -> GitTarget:
    if server == "gerrit" and not GERRIT_TOKEN:
        raise ObserverError(
            "Gerrit token is not configured. Set GERRIT_ADMIN_TOKEN in .env and recreate observer."
        )
    target = target_for(server, repo)
    lock = LOCKS.setdefault(f"{server}:{repo}", threading.Lock())
    with lock:
        target.mirror.parent.mkdir(parents=True, exist_ok=True)
        if not target.mirror.exists():
            command = ["git", *auth_args(server), "clone", "--mirror", target.url, str(target.mirror)]
            result = subprocess.run(command, capture_output=True, text=True, timeout=90, check=False)
            if result.returncode:
                message = result.stderr.strip() or result.stdout.strip()
                raise ObserverError(sanitized(message))
        else:
            subprocess.run(
                ["git", "-C", str(target.mirror), "remote", "set-url", "origin", target.url],
                capture_output=True,
                text=True,
                timeout=10,
                check=True,
            )
            run_git(target, ["remote", "update", "--prune"], timeout=90)
    return target


def ensure_mirror(server: str, repo: str) -> GitTarget:
    target = target_for(server, repo)
    if not target.mirror.exists():
        return refresh_mirror(server, repo)
    return target


def list_refs(target: GitTarget) -> list[dict[str, str]]:
    output = run_git(
        target,
        ["for-each-ref", "--sort=refname", "--format=%(refname)%00%(objectname)%00%(objecttype)"],
    )
    refs = []
    for line in output.splitlines():
        parts = line.split("\x00")
        if len(parts) != 3:
            continue
        ref, object_id, object_type = parts
        if ref.startswith(("refs/heads/", "refs/tags/", "refs/changes/")):
            refs.append({"name": ref, "short": short_ref(ref), "hash": object_id, "type": object_type})
    return refs


def short_ref(ref: str) -> str:
    for prefix in ("refs/heads/", "refs/tags/", "refs/changes/"):
        if ref.startswith(prefix):
            return ref[len(prefix) :]
    return ref


def history_selectors(target: GitTarget) -> list[str]:
    selectors = ["--branches", "--tags"]
    if target.server == "gerrit":
        selectors.append("--glob=refs/changes/*")
    return selectors


def list_commits(target: GitTarget, limit: int = 120) -> list[dict[str, Any]]:
    pretty = "%H%x1f%P%x1f%an%x1f%ae%x1f%aI%x1f%cn%x1f%cI%x1f%s%x1f%B%x1e"
    output = run_git(
        target,
        ["log", *history_selectors(target), "--topo-order", f"--max-count={limit}", f"--pretty=format:{pretty}"],
    )
    refs_by_hash: dict[str, list[str]] = {}
    for ref in list_refs(target):
        refs_by_hash.setdefault(ref["hash"], []).append(ref["short"])
    commits = []
    for record in output.split("\x1e"):
        record = record.strip("\n")
        if not record:
            continue
        fields = record.split("\x1f", 8)
        if len(fields) != 9:
            continue
        commit_hash, parents, author, author_email, authored, committer, committed, subject, body = fields
        change_ids = sorted(set(CHANGE_ID_RE.findall(body)))
        handoff_ids = sorted(set(HANDOFF_ID_RE.findall(body)))
        commits.append(
            {
                "hash": commit_hash,
                "short_hash": commit_hash[:8],
                "parents": parents.split() if parents else [],
                "author": author,
                "author_email": author_email,
                "authored_at": authored,
                "committer": committer,
                "committed_at": committed,
                "subject": subject,
                "body": body,
                "change_ids": change_ids,
                "handoff_ids": handoff_ids,
                "refs": refs_by_hash.get(commit_hash, []),
            }
        )
    return commits


def git_graph(target: GitTarget, limit: int = 120) -> str:
    return run_git(
        target,
        [
            "log",
            *history_selectors(target),
            "--graph",
            "--decorate",
            "--oneline",
            "--date-order",
            f"--max-count={limit}",
        ],
    )


def state_for(server: str, repo: str, refresh: bool = False) -> dict[str, Any]:
    target = refresh_mirror(server, repo) if refresh else ensure_mirror(server, repo)
    return {
        "server": server,
        "label": SERVERS[server]["label"],
        "color": SERVERS[server]["color"],
        "repo": repo,
        "project_path": target.project_path,
        "refs": list_refs(target),
        "commits": list_commits(target),
        "graph": git_graph(target),
    }


def validate_revisions(values: list[str], expected: int) -> list[str]:
    if len(values) != expected:
        raise ObserverError(f"this command requires {expected} revision argument(s)")
    for value in values:
        if len(value) > 200 or value.startswith("-") or not SAFE_REV_RE.fullmatch(value):
            raise ObserverError(f"unsafe revision: {value}")
    return values


def execute_readonly(server: str, repo: str, command_name: str, argument_text: str) -> dict[str, Any]:
    target = ensure_mirror(server, repo)
    try:
        values = shlex.split(argument_text)
    except ValueError as exc:
        raise ObserverError(str(exc)) from exc
    if command_name == "branches":
        args = ["for-each-ref", "--sort=refname", "--format=%(objectname:short) %(refname)"]
    elif command_name == "log":
        validate_revisions(values, 0)
        args = ["log", *history_selectors(target), "--graph", "--decorate", "--oneline", "--max-count=80"]
    elif command_name == "show":
        args = ["show", "--stat", "--decorate", "--format=fuller", *validate_revisions(values, 1)]
    elif command_name == "diff":
        args = ["diff", "--stat", *validate_revisions(values, 2)]
    elif command_name == "merge-base":
        args = ["merge-base", *validate_revisions(values, 2)]
    elif command_name == "rev-parse":
        args = ["rev-parse", *validate_revisions(values, 1)]
    else:
        raise ObserverError(f"command is not allowed: {command_name}")
    output = run_git(target, args)
    return {"server": server, "repo": repo, "command": command_name, "args": values, "output": output}


def load_events() -> list[dict[str, Any]]:
    path = STATE_DIR / "events.jsonl"
    if not path.exists():
        return []
    events = []
    for line in path.read_text(encoding="utf-8").splitlines():
        try:
            events.append(json.loads(line))
        except json.JSONDecodeError:
            continue
    return events[-300:]


def gitea_api(path: str) -> Any:
    if not GITEA_PASSWORD:
        raise ObserverError("Gitea credentials are not configured")
    base_url = SERVERS["int"]["base_url"].rstrip("/")
    credentials = base64.b64encode(f"{GITEA_USER}:{GITEA_PASSWORD}".encode()).decode()
    request = urllib.request.Request(
        f"{base_url}{path}",
        headers={"Accept": "application/json", "Authorization": f"Basic {credentials}"},
    )
    try:
        with urllib.request.urlopen(request, timeout=8) as response:
            return json.load(response)
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode(errors="replace").strip()
        raise ObserverError(f"Gitea API returned HTTP {exc.code}: {detail}") from exc
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as exc:
        raise ObserverError(f"Gitea API request failed: {exc}") from exc


def actions_status() -> dict[str, Any]:
    runner_payload = gitea_api("/api/v1/admin/actions/runners")
    runners = [
        {
            "name": runner.get("name", ""),
            "status": runner.get("status", "unknown"),
            "busy": bool(runner.get("busy", False)),
            "labels": [
                label.get("name", "")
                for label in runner.get("labels", [])
                if isinstance(label, dict) and label.get("name")
            ],
        }
        for runner in runner_payload.get("runners", [])
        if isinstance(runner, dict)
    ]
    runs = []
    for repo in [*REPOSITORIES, "integration"]:
        path = (
            f"/api/v1/repos/{urllib.parse.quote(INT_GITEA_ORG, safe='')}/"
            f"{urllib.parse.quote(repo, safe='')}/actions/tasks?limit=1"
        )
        try:
            payload = gitea_api(path)
            latest = (payload.get("workflow_runs") or [None])[0]
            run = {field: latest.get(field) for field in ACTION_RUN_FIELDS} if latest else None
            runs.append({"repository": repo, "run": run})
        except ObserverError as exc:
            runs.append({"repository": repo, "run": None, "error": sanitized(str(exc))})
    return {"org": INT_GITEA_ORG, "runners": runners, "runs": runs}


class Handler(SimpleHTTPRequestHandler):
    server_version = "GitObserver/0.1"

    def __init__(self, *args: Any, **kwargs: Any) -> None:
        super().__init__(*args, directory=str(STATIC_DIR), **kwargs)

    def log_message(self, fmt: str, *args: Any) -> None:
        print(f"[http] {self.address_string()} {fmt % args}", flush=True)

    def json_response(self, payload: Any, status: int = HTTPStatus.OK) -> None:
        encoded = json.dumps(payload, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(encoded)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(encoded)

    def read_json(self) -> dict[str, Any]:
        length = int(self.headers.get("Content-Length", "0"))
        if length > 64_000:
            raise ObserverError("request body too large")
        try:
            value = json.loads(self.rfile.read(length) or b"{}")
        except json.JSONDecodeError as exc:
            raise ObserverError("invalid JSON") from exc
        if not isinstance(value, dict):
            raise ObserverError("JSON body must be an object")
        return value

    def do_GET(self) -> None:  # noqa: N802
        parsed = urllib.parse.urlparse(self.path)
        query = urllib.parse.parse_qs(parsed.query)
        try:
            if parsed.path == "/api/health":
                self.json_response({"status": "ok"})
                return
            if parsed.path == "/api/config":
                self.json_response(
                    {
                        "repositories": [
                            {"name": name, "path": path} for name, path in REPOSITORIES.items()
                        ],
                        "servers": SERVERS,
                        "gerrit_authenticated": bool(GERRIT_TOKEN),
                        "commands": ["branches", "log", "show", "diff", "merge-base", "rev-parse"],
                    }
                )
                return
            if parsed.path == "/api/state":
                repo = query.get("repo", [next(iter(REPOSITORIES))])[0]
                refresh = query.get("refresh", ["0"])[0] == "1"
                states = {}
                for server in SERVERS:
                    try:
                        states[server] = state_for(server, repo, refresh)
                    except (ObserverError, subprocess.SubprocessError) as exc:
                        states[server] = {
                            "server": server,
                            "label": SERVERS[server]["label"],
                            "project_path": REPOSITORIES.get(repo, ""),
                            "error": str(exc),
                        }
                self.json_response({"repo": repo, "states": states})
                return
            if parsed.path == "/api/events":
                self.json_response({"events": load_events()})
                return
            if parsed.path == "/api/actions":
                self.json_response(actions_status())
                return
        except (ObserverError, subprocess.SubprocessError) as exc:
            self.json_response({"error": sanitized(str(exc))}, HTTPStatus.BAD_REQUEST)
            return
        super().do_GET()

    def do_POST(self) -> None:  # noqa: N802
        parsed = urllib.parse.urlparse(self.path)
        try:
            body = self.read_json()
            if parsed.path == "/api/refresh":
                repo = str(body.get("repo", next(iter(REPOSITORIES))))
                result = {}
                for server in SERVERS:
                    try:
                        refresh_mirror(server, repo)
                        result[server] = {"ok": True}
                    except (ObserverError, subprocess.SubprocessError) as exc:
                        result[server] = {"ok": False, "error": sanitized(str(exc))}
                self.json_response({"repo": repo, "result": result})
                return
            if parsed.path == "/api/command":
                result = execute_readonly(
                    str(body.get("server", "")),
                    str(body.get("repo", "")),
                    str(body.get("command", "")),
                    str(body.get("args", "")),
                )
                self.json_response(result)
                return
            self.json_response({"error": "not found"}, HTTPStatus.NOT_FOUND)
        except (ObserverError, subprocess.SubprocessError) as exc:
            self.json_response({"error": sanitized(str(exc))}, HTTPStatus.BAD_REQUEST)


def main() -> None:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    server = ThreadingHTTPServer((HOST, PORT), Handler)
    print(f"Git Observer listening on http://{HOST}:{PORT}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
