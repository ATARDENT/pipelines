import csv
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET

WORK = Path(os.environ.get("LIBRARY_CI_WORKSPACE", "/tmp/library-ci"))
SOURCE = WORK / "source"
REPORTS = WORK / "reports"
DIST = WORK / "dist"
STAGING = WORK / "staged-maven"


def sha256(path):
    with path.open("rb") as data:
        return hashlib.file_digest(data, "sha256").hexdigest()


def prepare():
    repository = os.environ["LIBRARY_REPOSITORY"]
    branch = os.environ["LIBRARY_BRANCH"]
    if not re.fullmatch(r"[a-z0-9][a-z0-9._-]*", repository):
        raise ValueError("Invalid library repository name")
    subprocess.run(["git", "check-ref-format", "refs/heads/" + branch], check=True)
    commit = subprocess.check_output(["git", "-C", SOURCE, "rev-parse", "HEAD"], text=True).strip()
    suffix = "" if branch == "main" else "-b" + hashlib.sha256(branch.encode()).hexdigest()[:12] + "-SNAPSHOT"
    versions = {}
    for line in (SOURCE / "gradle.properties").read_text().splitlines():
        match = re.fullmatch(r"ardent\.version\.([a-z0-9][a-z0-9._-]*)\s*=\s*([0-9][A-Za-z0-9._-]*)", line.strip())
        if match:
            artifact, version = match.groups()
            versions[artifact] = version.removesuffix("-SNAPSHOT") + suffix if suffix else version
    if repository not in versions:
        raise ValueError("Define ardent.version." + repository + " for the root publication")
    required = {"sharedlib", "ardent-dependencies", "ardent-core", "ardent-ddd", "ardent-web"}
    if repository == "sharedlib" and not required <= versions.keys():
        raise ValueError("Sharedlib is missing versions for " + ", ".join(sorted(required - versions.keys())))
    if os.environ.get("LIBRARY_PUBLISH") == "true" and branch == "main":
        snapshots = [name for name, version in versions.items() if version.endswith("-SNAPSHOT")]
        if snapshots:
            raise ValueError("Set stable release versions before publishing from main: " + ", ".join(snapshots))
    for directory in (REPORTS, DIST):
        directory.mkdir(parents=True, exist_ok=True)
    (WORK / "gradle.args").write_text("".join(f"-Pardent.version.{a}={v}\n" for a, v in versions.items()))
    (WORK / "build.json").write_text(json.dumps({
        "repository": repository, "branch": branch, "commit": commit,
        "runId": os.environ.get("LIBRARY_RUN_ID", "local"), "versions": versions,
    }, indent=2) + "\n")


def verify_inventory():
    for name in ("sca.json", "sca-plugin.json"):
        path = REPORTS / name
        if name == "sca-plugin.json" and not (SOURCE / "ardent-plugin").is_dir():
            continue
        data = normalize_sbom(path, path)
        if not any(component.get("purl", "").startswith("pkg:maven/")
                   for component in data.get("components", [])):
            raise ValueError(f"No Maven dependencies found in {path}")


def normalize_sbom(source, destination):
    data = json.loads(source.read_text())
    components = [data, data.get("metadata", {}).get("component", {}), *data.get("components", [])]
    for component in components:
        for reference in component.get("externalReferences", []):
            if reference.get("type") != "vcs":
                continue
            # Gradle may add an ssh:// prefix to a Git SCP-style origin.
            url = re.fullmatch(r"ssh://([^/:]+):([^0-9/][^?#]*)", reference.get("url", ""))
            if url:
                reference["url"] = f"ssh://{url[1]}/{url[2]}"
    destination.write_text(json.dumps(data, indent=2) + "\n")
    return data


def release_sboms():
    build = json.loads((WORK / "build.json").read_text())
    repository = build["repository"]
    shutil.copyfile(REPORTS / "sca.json", REPORTS / f"sbom-{repository}.json")
    for artifact in build["versions"].keys() - {repository}:
        path = SOURCE / artifact / "build/reports/cyclonedx-direct/bom.json"
        normalize_sbom(path, REPORTS / f"sbom-{artifact}.json")


def package():
    build = json.loads((WORK / "build.json").read_text())
    group = "com.ardent"
    records = []
    sboms = []
    priority = ["ardent-dependencies", "ardent-core", "ardent-ddd", "ardent-web"]
    for artifact in sorted(build["versions"], key=lambda name: (priority.index(name) if name in priority else len(priority), name)):
        version = build["versions"][artifact]
        bom = REPORTS / f"sbom-{artifact}.json"
        component = json.loads(bom.read_text())["metadata"]["component"]
        if (component.get("group"), component.get("name"), component.get("version")) != (group, artifact, version):
            raise ValueError(f"SBOM coordinate mismatch for {artifact}:{version}")
        sboms.append({"path": bom.name, "sha256": sha256(bom)})
        directory = STAGING.joinpath(*group.split("."), artifact, version)
        metadata = directory / "maven-metadata.xml"
        entries = []
        if version.endswith("-SNAPSHOT"):
            for entry in ET.parse(metadata).findall("./versioning/snapshotVersions/snapshotVersion"):
                classifier = entry.findtext("classifier", "")
                extension = entry.findtext("extension")
                entries.append((classifier, extension, entry.findtext("value")))
        else:
            prefix = f"{artifact}-{version}"
            for path in sorted(directory.glob(prefix + "*")):
                classifier, dot, extension = path.name[len(prefix):].rpartition(".")
                if dot and extension in {"pom", "jar", "module"}:
                    entries.append((classifier.removeprefix("-"), extension, version))
        expected = {("", "pom"), ("", "module")}
        if artifact != "ardent-dependencies":
            expected.add(("", "jar"))
        if artifact == "ardent-ddd":
            expected.add(("architecture", "jar"))
        if not expected <= {(classifier, extension) for classifier, extension, _ in entries}:
            raise ValueError(f"Missing publication files for {artifact}:{version}")
        for classifier, extension, file_version in entries:
            infix = f"-{classifier}" if classifier else ""
            path = directory / f"{artifact}-{file_version}{infix}.{extension}"
            record = {
                "group": group, "artifact": artifact, "version": version, "classifier": classifier,
                "extension": extension, "path": path.relative_to(STAGING).as_posix(), "sha256": sha256(path),
            }
            records.append(record)
            if artifact == build["repository"] and not classifier and extension == "jar":
                suffix = "" if build["branch"] == "main" else "-SNAPSHOT"
                download = DIST / f"{artifact}{suffix}.jar"
                shutil.copyfile(path, download)
                build["download"] = {"path": download.name, "sha256": record["sha256"]}
    if "download" not in build:
        raise ValueError("No combined JAR found for the repository")
    build["publications"] = records
    build["sboms"] = sboms
    (DIST / "manifest.json").write_text(json.dumps(build, indent=2) + "\n")
    with (WORK / "publish.tsv").open("w", newline="") as data:
        csv.writer(data, delimiter="\t", lineterminator="\n").writerows(record.values() for record in records)


commands = {"prepare": prepare, "verify-inventory": verify_inventory,
            "release-sboms": release_sboms, "package": package}
if __name__ == "__main__":
    commands[sys.argv[1]]()
