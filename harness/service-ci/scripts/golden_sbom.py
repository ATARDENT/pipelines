#!/usr/bin/env python3
"""Compare the inventory of a CycloneDX SBOM against its approved baseline."""
import argparse
from collections import Counter
import json
from pathlib import Path


def component_identity(component):
    if component.get("purl"):
        return component["purl"]
    return ":".join(component.get(key, "") for key in ("type", "group", "name", "version"))


def inventory(components):
    result = Counter()
    for component in components:
        result[component_identity(component)] += 1
        result.update(inventory(component.get("components", [])))
    return result


def read_components(path):
    bom = json.loads(path.read_text())
    if bom.get("bomFormat") != "CycloneDX" or not bom.get("components"):
        raise ValueError(f"{path} must be a CycloneDX SBOM with a component inventory.")
    return inventory(bom["components"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("golden", type=Path)
    parser.add_argument("actual", type=Path)
    args = parser.parse_args()
    try:
        golden = read_components(args.golden)
        actual = read_components(args.actual)
    except (OSError, KeyError, TypeError, ValueError) as error:
        parser.exit(2, f"SBOM comparison failed: {error}\n")

    for label, difference in (("Removed", golden - actual), ("Added", actual - golden)):
        for package, count in sorted(difference.items()):
            print(f"{label} {count} {package}")
    if golden != actual:
        return 1
    print(f"Approved component inventory matched ({sum(actual.values())} components).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
