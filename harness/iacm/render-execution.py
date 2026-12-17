#!/usr/bin/env python3
"""Render plan, approval, and apply stages for one infrastructure workspace."""

import base64
import json
import os
from pathlib import Path
import re
import shlex
import sys

PYTHON_IMAGE = "python:3.12-bookworm@sha256:5f0cc9bc924d72614831d2b1575de5d7c4114609a0d42ca60dfc2f0abca10dd6"
TERRAFORM_IMAGE = "hashicorp/terraform:1.13.5"
AWS_IMAGE = "amazon/aws-cli@sha256:7c55c4b0a46756763006bc78766dcbcbb30f1642f26a5ec73b31af255bff12bd"
GO_IMAGE = "golang:1.26.12-bookworm"

def load_profile(env, workspace):
    path = Path("infras/workspaces") / env / f"{workspace}.conf"
    if not path.is_file():
        raise ValueError(f"No GitOps workspace profile: {env}/{workspace}")
    profile = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        match = re.fullmatch(r"([A-Z][A-Z0-9_]*)=([A-Za-z0-9_./:@-]+)", line)
        if not match:
            raise ValueError(f"Invalid profile entry in {path}: {line}")
        key, value = match.groups()
        if key in profile:
            raise ValueError(f"Duplicate profile entry: {key}")
        profile[key] = value
    if not profile.get("STACK_ROOT", "").startswith("stacks/"):
        raise ValueError("Workspace profile must select a Terraform stack")
    root = (Path("infras") / profile["STACK_ROOT"]).resolve()
    if not root.is_relative_to(Path("infras/stacks").resolve()) or not (root / "main.tf").is_file():
        raise ValueError("Workspace profile selects an invalid Terraform stack")
    return profile


def profile_secrets(profile):
    result = {}
    for key, identifier in profile.items():
        if key.startswith("SECRET_"):
            env_name = key.removeprefix("SECRET_")
            if not re.fullmatch(r"[A-Z][A-Z0-9_]*", env_name):
                raise ValueError(f"Invalid secret environment variable: {key}")
            result[env_name] = secret(identifier)
    if profile.get("VARIABLES_SECRET") == "required" and "WORKSPACE_TFVARS" not in result:
        raise ValueError("Workspace profile needs SECRET_WORKSPACE_TFVARS")
    if profile.get("SSH_KEY_SECRET") == "required" and "WORKSPACE_SSH_PRIVATE_KEY" not in result:
        raise ValueError("Workspace profile needs SECRET_WORKSPACE_SSH_PRIVATE_KEY")
    return result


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


def git_clone(name, identifier, repo, directory, branch):
    return step(name, identifier, "GitClone", {
        "connectorRef": "githubconnector", "repoName": repo,
        "cloneDirectory": directory,
        "build": {"type": "branch", "spec": {"branch": branch}},
    }, "5m")


def checkout_steps():
    return [
        git_clone("Checkout pipeline scripts", "checkout_scripts", "pipelines", "pipelines", "main"),
        run_step("Initialize SHA-256 GitOps checkout", "init_gitops", PYTHON_IMAGE,
                 "set -eu\ngit init --object-format=sha256 infras\n"
                 "git -C infras remote add origin https://github.com/ATARDENT/infras.git\n"
                 'test "$(git -C infras rev-parse --show-object-format)" = sha256',
                 shell="Bash", timeout="2m"),
        git_clone("Checkout GitOps source", "checkout_gitops", "infras", "infras", "feat/iacm"),
        run_step("Validate workspace profile", "validate_workspace", PYTHON_IMAGE,
                 'set -eu\ntest -f "infras/workspaces/$ENV/$WORKSPACE.conf"\n'
                 'test "$(git -C infras rev-parse --show-object-format)" = sha256',
                 {"ENV": os.environ["ENV"], "WORKSPACE": os.environ["WORKSPACE"]}, "2m", "Bash"),
    ]


def ci_stage(name, identifier, steps):
    return {"stage": {
        "name": name, "identifier": identifier, "type": "CI", "timeout": "3h",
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
    }}


def main():
    env = os.environ["ENV"]
    workspace = os.environ["WORKSPACE"]
    action = os.environ["ACTION"]
    if env not in ("local", "sit", "prod") or not re.fullmatch(r"[a-z][a-z0-9_-]{0,39}", workspace):
        raise ValueError("Invalid environment or workspace")
    if action not in ("plan", "apply", "destroy"):
        raise ValueError("Invalid action")
    if "<+" in env + workspace + action or "${{" in env + workspace + action:
        raise ValueError("Inputs must resolve before rendering")
    profile = load_profile(env, workspace)
    bound_secrets = profile_secrets(profile)

    steps = checkout_steps()

    if env == "local":
        steps.append(run_step("Ensure MiniStack state bucket", "state_bucket", AWS_IMAGE,
            'set -eu\nendpoint=http://host.docker.internal:4566\n'
            'bucket=pipelines-ministack-ci-state\n'
            'aws --endpoint-url="$endpoint" eks list-clusters >/dev/null\n'
            'if ! aws --endpoint-url="$endpoint" s3api head-bucket --bucket "$bucket" >/dev/null 2>&1; then\n'
            '  aws --endpoint-url="$endpoint" s3api create-bucket --bucket "$bucket"\nfi',
            {"AWS_ACCESS_KEY_ID": "test", "AWS_SECRET_ACCESS_KEY": "test",
             "AWS_DEFAULT_REGION": "us-east-1"}, "5m"))
        credentials = {"AWS_ACCESS_KEY_ID": "test", "AWS_SECRET_ACCESS_KEY": "test",
                       "AWS_DEFAULT_REGION": "us-east-1", "STATE_BUCKET": "pipelines-ministack-ci-state"}
    else:
        credentials = {
            "STATE_BUCKET": secret("iacmStateBucket"),
            "STATE_REGION": secret("iacmStateRegion"),
            "AWS_DEFAULT_REGION": secret("iacmStateRegion"),
            "AWS_ACCESS_KEY_ID": secret("iacmStateAccessKeyId"),
            "AWS_SECRET_ACCESS_KEY": secret("iacmStateSecretAccessKey"),
        }

    inputs = {"ENV": env, "WORKSPACE": workspace, "ACTION": action,
              "EXECUTION_ID": "<+pipeline.executionId>"}
    plan_env = {**inputs, **credentials, **bound_secrets}
    prepare_script = profile.get("PREPARE_SCRIPT")
    prepare_image = profile.get("PREPARE_IMAGE")
    if bool(prepare_script) != bool(prepare_image):
        raise ValueError("PREPARE_SCRIPT and PREPARE_IMAGE must be set together")
    if prepare_script:
        script_path = (Path("infras") / prepare_script).resolve()
        if not script_path.is_relative_to(Path("infras").resolve()) or not script_path.is_file():
            raise ValueError("PREPARE_SCRIPT must exist in the GitOps repository")
        prepare_command = "sh " + shlex.quote(f"infras/{prepare_script}")
        steps.append(run_step("Prepare workspace access", "prepare_access", prepare_image,
                              prepare_command, plan_env, "5m"))
    steps.append(run_step(f"Plan {env}/{workspace}", "plan", TERRAFORM_IMAGE,
                          "sh pipelines/harness/iacm/ci.sh plan", plan_env, "25m"))
    steps.append(run_step("Review plan summary", "plan_summary", GO_IMAGE,
                          'set -eu\n'
                          'trap \'rm -f "$ENV-$WORKSPACE.plan.json"\' EXIT\n'
                          'GOBIN="$PWD/.tf-summarize-bin"; export GOBIN\n'
                          'mkdir -p "$GOBIN"\n'
                          'go install github.com/dineshba/tf-summarize@v0.3.20\n'
                          '"$GOBIN/tf-summarize" "$ENV-$WORKSPACE.plan.json"',
                          {"ENV": env, "WORKSPACE": workspace}, "10m", "Bash"))
    stages = [ci_stage(f"Plan {env}/{workspace}", "plan_workspace", steps)]
    if action != "plan":
        artifact_env = {**inputs, **credentials}
        steps.append(run_step("Record saved plan identity", "record_plan", PYTHON_IMAGE,
                              "python3 pipelines/harness/iacm/plan-identity.py create",
                              inputs, "2m"))
        steps.append(run_step("Store saved plan", "store_plan", AWS_IMAGE,
                              "sh pipelines/harness/iacm/plan-artifact.sh upload",
                              artifact_env, "5m"))
        approval_group = ("account._account_all_users" if env == "local"
                          else "account.iacm_deploy_approvers")
        stages.append({"stage": {
            "name": f"Approve {action} {env}/{workspace}",
            "identifier": "approve_workspace", "type": "Approval",
            "spec": {"execution": {"steps": [step(
                "Approve reviewed Terraform plan", "approve_plan", "HarnessApproval", {
                    "approvalMessage": (
                        f"Review the tf-summarize output in Plan {env}/{workspace}. "
                        f"Approve only if the {action} changes are expected. "
                        "The saved plan from this execution will be applied unchanged."
                    ),
                    "includePipelineExecutionHistory": True,
                    "approvers": {"userGroups": [approval_group], "minimumCount": 1,
                                  "disallowPipelineExecutor": env != "local"},
                    "approverInputs": [],
                }, "24h")]}}
        }})
        apply_steps = checkout_steps()
        apply_steps.append(run_step("Retrieve approved plan", "retrieve_plan", AWS_IMAGE,
                                    "sh pipelines/harness/iacm/plan-artifact.sh download",
                                    artifact_env, "5m"))
        apply_steps.append(run_step("Verify approved plan", "verify_plan", PYTHON_IMAGE,
                                    "python3 pipelines/harness/iacm/plan-identity.py verify",
                                    inputs, "2m"))
        if prepare_script:
            apply_steps.append(run_step("Refresh workspace access", "prepare_access", prepare_image,
                                        prepare_command, plan_env, "5m"))
        apply_env = {**inputs, **credentials, **bound_secrets}
        apply_steps.append(run_step(f"{action.title()} approved plan", "apply", TERRAFORM_IMAGE,
                                    "sh pipelines/harness/iacm/ci.sh apply",
                                    apply_env, "1h"))
        apply_steps.append(run_step("Remove saved plan", "remove_plan", AWS_IMAGE,
                                    "if ! sh pipelines/harness/iacm/plan-artifact.sh delete; then\n"
                                    "  echo 'Plan cleanup failed; bucket lifecycle will remove it.' >&2\n"
                                    "fi",
                                    artifact_env, "5m"))
        stages.append(ci_stage(f"{action.title()} {env}/{workspace}",
                               "apply_workspace", apply_steps))

    pipeline = {
        "name": f"Infrastructure {env}/{workspace} {action}",
        "identifier": "infrastructure_workspace_execution",
        "projectIdentifier": "Project_Shifu",
        "orgIdentifier": "default",
        "allowStageExecutions": False,
        "stages": stages,
    }
    encoded = base64.b64encode(json.dumps({"pipeline": pipeline}, separators=(",", ":")).encode())
    print(encoded.decode())


if __name__ == "__main__":
    try:
        main()
    except (KeyError, ValueError) as error:
        print(f"Cannot render infrastructure execution: {error}", file=sys.stderr)
        sys.exit(2)
