#!/usr/bin/env python3
"""Stands in for `az` and `gh` while an environment is created or deleted. Used only by tests."""

import json
import os
import sys
from pathlib import Path
from typing import Any

import jmespath

STATE = Path(os.environ["FAKE_STATE"])
state: dict[str, Any] = json.loads(STATE.read_text())
tool, args = Path(sys.argv[0]).name, sys.argv[1:]
state["log"].append(" ".join([tool, *args]))
groups: dict[str, Any] = state["groups"]


def option(name: str) -> str:
    return args[args.index(name) + 1] if name in args else ""


def finish(result: object = None) -> None:
    STATE.write_text(json.dumps(state))
    value = jmespath.search(option("--query") or option("--jq") or "@", result) if result is not None and tool == "az" else result
    if value is not None and option("-o") != "none":
        print("\n".join(map(str, value)) if isinstance(value, list) else value if isinstance(value, str) else json.dumps(value))
    sys.exit()


group = groups.get(option("-g") or option("-n"), {})
if tool == "gh":
    path = next((a for a in args if a.startswith("repos/")), "")
    match args[:2]:
        case ["repo", "view"]:
            finish("me/app")
        case ["variable", "set"]:
            state["variables"][args[2]] = option("--body")
            finish()
    if "DELETE" in args:
        state["environments"].remove(path.rsplit("/", 1)[1])
        finish()
    if path.endswith("/environments"):
        finish([e for e in state["environments"] if f'"{e}"' in option("--jq")] or None)
    if path.endswith("/actions/variables"):
        finish([v for v in state["variables"] if f'"{v}"' in option("--jq")] or None)
    if "/actions/runs" in path:
        finish(str(state["running"]))
    sys.exit(f"fake gh does not know: {args}")

match [a for a in args[: next((i for i, a in enumerate(args) if a.startswith("-")), len(args))]]:
    case ["account", "show"]:
        finish({"id": "sub-1", "name": "Test"})
    case ["provider", "register"]:
        finish()
    case ["group", "exists"]:
        finish("true" if group else "false")
    case ["group", "show"]:
        finish(group)
    case ["group", "create"]:
        groups[option("-n")] = {"location": option("-l")}
        finish()
    case ["group", "delete"]:
        if group.get("locks"):
            sys.exit("ScopeLocked")
        del groups[option("-n")]
        finish()
    case ["resource", "list"]:
        finish([])
    case ["postgres", "flexible-server", "list-skus"]:
        # A restricted region answers with no versions at all, as Azure does.
        allowed = option("-l") in state["regions"]
        versions = [{"name": "17"}, {"name": "18"}] if allowed else []
        feature = {"name": "OfferRestricted", "status": "Disabled" if allowed else "Enabled"}
        finish([{"supportedServerVersions": versions, "supportedFeatures": [feature]}])
    case ["identity", "list"]:
        finish([{"principalId": i} for i in group["identities"]])
    case ["acr", "list"]:
        finish([{"id": "/registry"}])
    case ["role", "assignment", "list"]:
        finish([{"id": f"/role/{i}", "principalId": i} for i in state["roles"]])
    case ["role", "assignment", "delete"]:
        state["roles"].remove(option("--ids").removeprefix("/role/"))
        finish()
    case ["lock", "list"]:
        finish([{"id": f"/lock/{lock}", "name": lock} for lock in group["locks"]])
    case ["lock", "delete"]:
        for g in groups.values():
            g["locks"] = [lock for lock in g.get("locks", []) if f"/lock/{lock}" != option("--ids")]
        finish()
    case ["monitor", "log-analytics", "workspace", "list"]:
        finish([{"name": "logs"}])
    case ["monitor", "log-analytics", "workspace", "delete"]:
        finish()
    case ["ad", "app", "list"]:
        finish([{"displayName": a, "appId": a} for a in state["apps"]])
    case ["ad", "app", "delete"]:
        state["apps"].remove(option("--id"))
        finish()
    case other:
        sys.exit(f"fake az does not know: {other}")
