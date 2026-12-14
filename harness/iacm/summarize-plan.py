#!/usr/bin/env python3
"""Print a compact, value-free summary of a Terraform plan JSON file."""

import json
import os
import sys
from collections import defaultdict
from pathlib import Path


LABELS = {
    ("create",): "Create",
    ("update",): "Update",
    ("delete",): "Delete",
    ("delete", "create"): "Replace",
    ("create", "delete"): "Replace",
    ("read",): "Read",
}
ORDER = ("Create", "Update", "Replace", "Delete", "Read")
MAX_ROWS_PER_GROUP = 25


def summarize(data):
    version = data.get("format_version", "")
    if version.split(".", 1)[0] != "1":
        raise ValueError(f"Unsupported Terraform plan JSON version: {version}")

    groups = defaultdict(list)
    for resource in data.get("resource_changes", []):
        actions = tuple(resource["change"]["actions"])
        if actions == ("no-op",):
            continue
        label = LABELS.get(actions)
        if label is None:
            raise ValueError(f"Unsupported resource action: {actions}")
        groups[label].append(resource["address"])

    print("Terraform plan summary")
    print("  " + "  ".join(f"{label}: {len(groups[label])}" for label in ORDER))
    if not any(groups.values()):
        print("  No resource changes.")
    for label in ORDER:
        addresses = sorted(groups[label])
        if not addresses:
            continue
        print(f"\n{label} ({len(addresses)}):")
        for address in addresses[:MAX_ROWS_PER_GROUP]:
            print(f"  • {address}")
        if len(addresses) > MAX_ROWS_PER_GROUP:
            print(f"  … and {len(addresses) - MAX_ROWS_PER_GROUP} more")

    outputs = [name for name, change in data.get("output_changes", {}).items()
               if change.get("actions") != ["no-op"]]
    if outputs:
        print(f"\nOutputs changed: {len(outputs)}")


def main():
    env = os.environ["ENV"]
    workspace = os.environ["WORKSPACE"]
    path = Path(f"{env}-{workspace}.plan.json")
    try:
        with path.open(encoding="utf-8") as source:
            summarize(json.load(source))
    finally:
        path.unlink(missing_ok=True)


if __name__ == "__main__":
    try:
        main()
    except (KeyError, OSError, ValueError) as error:
        print(f"Cannot summarize Terraform plan: {error}", file=sys.stderr)
        sys.exit(1)
