#!/usr/bin/env python3
"""Bind a saved Terraform plan to the exact source revisions used to create it."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys


def revision(repo):
    return subprocess.check_output(
        ["git", "-C", repo, "rev-parse", "HEAD"], text=True
    ).strip()


def main():
    env = os.environ["ENV"]
    workspace = os.environ["WORKSPACE"]
    plan = Path(f"{env}-{workspace}.tfplan")
    manifest = Path(f"{env}-{workspace}.plan-identity.json")
    if not plan.is_file():
        raise ValueError(f"Saved plan is missing: {plan}")
    digest = hashlib.sha256(plan.read_bytes()).hexdigest()
    if sys.argv[1:] == ["create"]:
        data = {
            "env": env,
            "workspace": workspace,
            "action": os.environ["ACTION"],
            "plan_sha256": digest,
            "pipelines_revision": revision("pipelines"),
            "infras_revision": revision("infras"),
        }
        manifest.write_text(json.dumps(data, sort_keys=True) + "\n", encoding="utf-8")
        print(f"Saved plan SHA-256: {digest}")
    elif sys.argv[1:] == ["verify"]:
        data = json.loads(manifest.read_text(encoding="utf-8"))
        expected = {
            "env": env,
            "workspace": workspace,
            "action": os.environ["ACTION"],
            "plan_sha256": digest,
            "pipelines_revision": revision("pipelines"),
            "infras_revision": revision("infras"),
        }
        if data != expected:
            raise ValueError("Saved plan or source revision changed after approval; run a new plan")
        print(f"Approved plan verified: SHA-256 {digest}")
    else:
        raise ValueError("Usage: plan-identity.py create|verify")


if __name__ == "__main__":
    try:
        main()
    except (KeyError, OSError, subprocess.CalledProcessError, ValueError) as error:
        print(f"Plan identity check failed: {error}", file=sys.stderr)
        sys.exit(1)
