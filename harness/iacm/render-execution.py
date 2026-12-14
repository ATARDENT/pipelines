#!/usr/bin/env python3
"""Render one Harness CI stage for the selected infrastructure workspace."""

import base64
import json
import os
import re
import sys

PYTHON_IMAGE = "python:3.12-bookworm@sha256:5f0cc9bc924d72614831d2b1575de5d7c4114609a0d42ca60dfc2f0abca10dd6"
TERRAFORM_IMAGE = "hashicorp/terraform:1.13.5"
AWS_IMAGE = "amazon/aws-cli@sha256:7c55c4b0a46756763006bc78766dcbcbb30f1642f26a5ec73b31af255bff12bd"

# Secret IDs are bound here; Terraform root and backend settings live in infras.
WORKSPACES = {
    ("local", "ministack"): {},
    ("sit", "vke"): {"api_key": "vultrSitApiKey", "tfvars": "vultrSitTfvars"},
    ("prod", "vke"): {"api_key": "vultrProdApiKey", "tfvars": "vultrProdTfvars"},
    ("sit", "kong-on-vultr"): {
        "api_key": "vultrSitApiKey",
        "tfvars": "kongSitTfvars",
        "ssh_key": "kongSitSshPrivateKey",
    },
    ("prod", "kong-on-vultr"): {
        "api_key": "vultrProdApiKey",
        "tfvars": "kongProdTfvars",
        "ssh_key": "kongProdSshPrivateKey",
    },
}


def secret(identifier):
    return f'<+secrets.getValue("{identifier}")>'


def step(name, identifier, kind, spec, timeout="10m"):
    return {"step": {"name": name, "identifier": identifier, "type": kind,
                     "timeout": timeout, "spec": spec}}


def run_step(name, identifier, image, command, env_vars=None, timeout="10m", shell="Sh"):
    spec = {"connectorRef": "dockerhubconnector", "image": image,
            "shell": shell, "command": command}
    if env_vars is not None:
        spec["envVariables"] = env_vars
    return step(name, identifier, "Run", spec, timeout)


def git_clone(name, identifier, repo, directory):
    return step(name, identifier, "GitClone", {
        "connectorRef": "githubconnector", "repoName": repo,
        "cloneDirectory": directory,
        "build": {"type": "branch", "spec": {"branch": "feat/iacm"}},
    }, "5m")


def main():
    env = os.environ["ENV"]
    workspace = os.environ["WORKSPACE"]
    action = os.environ["ACTION"]
    if env not in ("local", "sit", "prod") or not re.fullmatch(r"[a-z][a-z0-9_-]{0,39}", workspace):
        raise ValueError("Invalid environment or workspace")
    if action not in ("plan", "apply", "destroy"):
        raise ValueError("Invalid action")
    profile = WORKSPACES.get((env, workspace))
    if profile is None:
        raise ValueError(f"Unsupported GitOps workspace: {env}/{workspace}")
    if "<+" in env + workspace + action or "${{" in env + workspace + action:
        raise ValueError("Inputs must resolve before rendering")

    steps = [
        git_clone("Checkout pipeline scripts", "checkout_scripts", "pipelines", "pipelines"),
        run_step("Initialize SHA-256 GitOps checkout", "init_gitops", PYTHON_IMAGE,
                 "set -eu\ngit init --object-format=sha256 infras\n"
                 "git -C infras remote add origin https://github.com/ATARDENT/infras.git\n"
                 'test "$(git -C infras rev-parse --show-object-format)" = sha256',
                 shell="Bash", timeout="2m"),
        git_clone("Checkout GitOps source", "checkout_gitops", "infras", "infras"),
        run_step("Validate workspace profile", "validate_workspace", PYTHON_IMAGE,
                 'set -eu\ntest -f "infras/workspaces/$ENV/$WORKSPACE.conf"\n'
                 'test "$(git -C infras rev-parse --show-object-format)" = sha256',
                 {"ENV": env, "WORKSPACE": workspace}, "2m", "Bash"),
    ]

    if env == "local":
        steps.append(run_step("Ensure MiniStack state bucket", "state_bucket", AWS_IMAGE,
            'set -eu\nendpoint=http://host.docker.internal:4566\n'
            'bucket=pipelines-ministack-ci-state\n'
            'aws --endpoint-url="$endpoint" eks list-clusters >/dev/null\n'
            'if ! aws --endpoint-url="$endpoint" s3api head-bucket --bucket "$bucket" >/dev/null 2>&1; then\n'
            '  aws --endpoint-url="$endpoint" s3api create-bucket --bucket "$bucket"\nfi',
            {"AWS_ACCESS_KEY_ID": "test", "AWS_SECRET_ACCESS_KEY": "test",
             "AWS_DEFAULT_REGION": "us-east-1"}, "5m"))
        credentials = {"AWS_ACCESS_KEY_ID": "test", "AWS_SECRET_ACCESS_KEY": "test"}
    else:
        credentials = {
            "STATE_BUCKET": secret("iacmStateBucket"),
            "STATE_REGION": secret("iacmStateRegion"),
            "AWS_ACCESS_KEY_ID": secret("iacmStateAccessKeyId"),
            "AWS_SECRET_ACCESS_KEY": secret("iacmStateSecretAccessKey"),
            "VULTR_API_KEY": secret(profile["api_key"]),
        }

    inputs = {"ENV": env, "WORKSPACE": workspace, "ACTION": action}
    plan_env = {**inputs, **credentials}
    if env != "local":
        plan_env["WORKSPACE_TFVARS"] = secret(profile["tfvars"])
        if "ssh_key" in profile:
            plan_env["WORKSPACE_SSH_PRIVATE_KEY"] = secret(profile["ssh_key"])
    steps.append(run_step(f"Plan {env}/{workspace}", "plan", TERRAFORM_IMAGE,
                          "sh pipelines/harness/iacm/ci.sh plan", plan_env, "25m"))
    steps.append(run_step("Review plan summary", "plan_summary", PYTHON_IMAGE,
                          "python3 pipelines/harness/iacm/summarize-plan.py",
                          {"ENV": env, "WORKSPACE": workspace}, "2m"))
    if action != "plan":
        steps.append(run_step(f"{action.title()} {env}/{workspace}", "apply", TERRAFORM_IMAGE,
                              "sh pipelines/harness/iacm/ci.sh apply",
                              {**inputs, **credentials}, "1h"))

    pipeline = {
        "name": f"Infrastructure {env}/{workspace} {action}",
        "identifier": "infrastructure_workspace_execution",
        "projectIdentifier": "Project_Shifu",
        "orgIdentifier": "default",
        "allowStageExecutions": False,
        "stages": [{"stage": {
            "name": f"Operate {env}/{workspace}",
            "identifier": "operate_workspace",
            "type": "CI",
            "timeout": "3h",
            "delegateSelectors": ["macos-arm64"],
            "variables": [
                {"name": "HARNESS_CI_INTERNAL_ROUTE_TO_RUNNER", "type": "String", "value": "true"},
                {"name": "HARNESS_WORKDIR", "type": "String", "value": "/tmp"},
            ],
            "spec": {
                "cloneCodebase": False,
                "platform": {"os": "MacOS", "arch": "Arm64"},
                "runtime": {"type": "Docker", "spec": {}},
                "execution": {"steps": steps},
            },
        }}],
    }
    encoded = base64.b64encode(json.dumps({"pipeline": pipeline}, separators=(",", ":")).encode())
    print(encoded.decode())


if __name__ == "__main__":
    try:
        main()
    except (KeyError, ValueError) as error:
        print(f"Cannot render infrastructure execution: {error}", file=sys.stderr)
        sys.exit(2)
