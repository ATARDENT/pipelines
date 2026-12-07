#!/usr/bin/env python3
"""Append a library or service commit to an existing JSON index on GitHub."""

import argparse
import base64
import json
import os
import re
import sys
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlencode
from urllib.request import Request, urlopen


def github_request(method, url, token, payload=None):
    headers = {
        "Accept": "application/vnd.github+json",
        "Authorization": f"Bearer {token}",
        "X-GitHub-Api-Version": "2022-11-28",
    }
    data = None
    if payload is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(payload).encode("utf-8")
    request = Request(url, data=data, headers=headers, method=method)
    with urlopen(request, timeout=30) as response:
        return json.load(response)


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"Duplicate key in the existing JSON: {key!r}")
        result[key] = value
    return result


def append_entry(url, branch, token, key, entry):
    read_url = f"{url}?{urlencode({'ref': branch})}" if branch else url
    attempts = 5
    for attempt in range(attempts):
        try:
            current = github_request("GET", read_url, token)
        except HTTPError as error:
            if error.code == 404:
                raise ValueError(
                    "Index file not found. Check its repository, path, branch and token access. "
                    "Create the file with {} before the first append."
                ) from error
            raise

        if not isinstance(current, dict) or current.get("type") != "file":
            raise ValueError("The GitHub path must point to a file.")
        if current.get("encoding") != "base64" or not current.get("sha"):
            raise ValueError("GitHub did not return inline file contents. Keep the index at most 1 MB.")
        raw = base64.b64decode("".join(current["content"].split()), validate=True)
        index = json.loads(raw.decode("utf-8"), object_pairs_hook=unique_object)
        if not isinstance(index, dict):
            raise ValueError("The index must contain a JSON object.")
        if key in index:
            if index[key] == entry:
                return None
            raise ValueError(f"Index key {key!r} already exists with a different value.")

        index[key] = entry
        content = json.dumps(index, indent=2, ensure_ascii=False, allow_nan=False) + "\n"
        payload = {
            "message": f"Register {key}",
            "content": base64.b64encode(content.encode("utf-8")).decode("ascii"),
            "sha": current["sha"],
        }
        if branch:
            payload["branch"] = branch
        try:
            result = github_request("PUT", url, token, payload)
            return result["commit"]["sha"]
        except HTTPError as error:
            if error.code != 409 or attempt + 1 == attempts:
                raise
            time.sleep(0.2 * 2**attempt)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--file", required=True, help="Index file path in the destination repository")
    parser.add_argument("--type", required=True, choices=("library", "service"), dest="entry_type")
    parser.add_argument("--repo", required=True, help="Source repository to record")
    parser.add_argument("--commit", required=True, help="Source commit to record")
    parser.add_argument("--key", help="Entry ID (default: TYPE:REPO@COMMIT)")
    args = parser.parse_args()

    token = os.environ.get("GITHUB_TOKEN", "").strip()
    if not token:
        parser.error("Set GITHUB_TOKEN to a token with write access to the index.")
    destination = os.environ.get("GITHUB_INDEX_REPO", args.repo).strip()
    if not re.fullmatch(r"[A-Za-z0-9-]+/[A-Za-z0-9_.-]+", destination):
        parser.error("Set GITHUB_INDEX_REPO to OWNER/REPO, or use OWNER/REPO for --repo.")
    path_parts = args.file.split("/")
    if any(part in {"", ".", ".."} for part in path_parts):
        parser.error("--file must be a path relative to the destination repository.")
    if not args.repo.strip() or not args.commit.strip() or (args.key is not None and not args.key.strip()):
        parser.error("--repo, --commit and --key must have a value.")

    path = "/".join(quote(part, safe="") for part in path_parts)
    url = f"https://api.github.com/repos/{destination}/contents/{path}"
    branch = os.environ.get("GITHUB_INDEX_BRANCH", "").strip()
    key = args.key or f"{args.entry_type}:{args.repo}@{args.commit}"
    try:
        sha = append_entry(url, branch, token, key, {"repo": args.repo, "commit": args.commit})
    except HTTPError as error:
        print(f"GitHub request failed (HTTP {error.code}: {error.reason}).", file=sys.stderr)
        return 1
    except (URLError, TimeoutError, ValueError) as error:
        print(f"Could not update the index: {error}", file=sys.stderr)
        return 1

    if sha is None:
        print(f"Already registered: {key}")
    else:
        print(f"Registered {key} in {destination}/{args.file} (commit {sha})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
