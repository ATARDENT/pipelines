# Infrastructure operations through Harness CI

Import [pipeline-ci.yaml](pipeline-ci.yaml) into Harness. It uses the local
`macos-arm64` Docker runner and takes exactly three runtime inputs:

| Input | Meaning | Example |
| --- | --- | --- |
| `env` | `local`, `sit`, or `prod` | `local` |
| `workspace` | GitOps stack profile and Terraform state namespace | `ministack` |
| `action` | `plan`, `apply`, or `destroy` | `plan` |

The pipeline clones `pipelines` for the CI script and `ATARDENT/infras` for the
Terraform roots and workspace profiles. It uses CI steps, not Harness IaCM
workspaces. Each execution plans first. `apply` and `destroy` pause for a
Harness approval after showing the plan summary, then apply the exact saved
plan. `action=plan` stops after the summary. State keys are
`<env>/<workspace>/terraform.tfstate`. Keep runs for the same environment and
workspace serialized.

The first CI stage checks out both repositories, reads the selected GitOps
workspace profile, and renders a base64-encoded pipeline from
`render-execution.py`. Harness's Dynamic stage runs a selected plan CI stage.
For `apply` and `destroy` it then runs an Approval stage and an apply CI stage.
This uses the same Dynamic stage capability as `service-ci`.

The **Review plan summary** step uses
[tf-summarize](https://github.com/dineshba/tf-summarize) v0.3.20 to show the
resource changes. It installs the pinned Go module in the CI step. Terraform
plan JSON is deleted after summarizing because it can contain secret values.
The saved binary plan and an identity file are uploaded to the state bucket
under `ci-plans/<execution ID>/`. The apply stage downloads them, verifies
their SHA-256 digest and both repository revisions, and applies that plan.
If either branch changes while approval is pending, the apply stage stops and
a new plan is required. Temporary plan artifacts are deleted after a
successful apply.

For local MiniStack, the approval group is `account._account_all_users` and
the pipeline executor can approve. For SIT and production, configure the
`account.iacm_deploy_approvers` user group; the executor cannot approve.
Approval expires after 24 hours. Configure the cloud state bucket with
encryption, restricted access to `ci-plans/`, and a lifecycle rule to delete
`ci-plans/` objects after two days. This removes artifacts left by rejected,
timed-out, or failed executions. The saved plan contains sensitive values.

| Environment | Workspace | GitOps Terraform root | Target |
| --- | --- | --- | --- |
| `local` | `ministack` | `stacks/local/ministack` | MiniStack EKS-like experiment on this Mac |
| `local` | `argo-rollouts` | `stacks/local/argo-rollouts` | Argo Rollouts controller on the MiniStack cluster |
| `local` | `notification-db` | `stacks/local/notification-db` | Disposable PostgreSQL for the service CD experiment |
| `sit` / `prod` | `vke` | `stacks/<env>/vultr/vke` | Vultr VKE experiment |
| `sit` / `prod` | `kong-on-vultr` | `stacks/kong-on-vultr` | Vultr VM with Kong gateway |

The mapping is reviewed in `infras/workspaces/<env>/<workspace>.conf`.
`workspace` is the state namespace and stack selector, not a Harness IaCM
workspace. Add resources to an existing Terraform root without changing this
pipeline. For a new stack, add a Terraform root and a workspace profile in
`infras`; the renderer discovers the profile at execution time. Profile
entries named `SECRET_<ENV_VAR>` bind a Harness secret ID to that environment
variable. Provision the named secrets in Harness before running the stack.
For a provider that needs an access file, the profile can specify
`PREPARE_SCRIPT` and `PREPARE_IMAGE` to run a GitOps-owned setup script before
both plan and apply. `PREPARED_FILE` and `PREPARED_TARGET` tell the generic
runner where to copy its output for Terraform. New providers can also use
normal provider environment variables without a setup script.
The `infras` repository uses SHA-256 Git objects, so the pipeline initializes
that checkout before Harness GitClone fetches it. The `githubconnector` must
be able to read both repositories on `feat/iacm` while this flow is tested.

## Local MiniStack

Start MiniStack on the Mac that hosts the Harness runner:

```sh
docker compose -f harness/iacm/local/ministack/compose.yaml up -d
```

Run `env=local`, `workspace=ministack`, `action=plan`, then `apply`. Use the
same environment and workspace with `action=destroy` to remove it. The CI
step creates the MiniStack S3 state bucket if needed. Approve the local apply
or destroy in the execution view after reviewing the summary. Emulator data and its
state disappear when the emulator data is removed.

Once the cluster is active, run `env=local`, `workspace=argo-rollouts`,
`action=apply` to install the controller through a separate Terraform Helm
release. Its GitOps profile selects a setup script that obtains a short-lived
MiniStack Kubernetes token before plan and again after approval. Destroy
`argo-rollouts` before destroying `ministack`; separate Terraform states do not
enforce that dependency.

For the real service test, run `local/notification-db` after the cluster is
active. This workspace creates a disposable PostgreSQL workload and fixture
Secret in the cluster. See the [MiniStack service CD guide](../service-cd/ministack/README.md)
for the complete pipeline order.

If the MiniStack node cannot resolve Docker Hub, preload the sandbox and
PostgreSQL images from the Mac before applying `notification-db`:

```sh
bash harness/iacm/local/ministack/preload-images.sh \
  rancher/mirrored-pause:3.6 postgres:17-alpine
```

The preloader targets the `ministack-local` cluster by default. Set
`MINISTACK_CLUSTER_NAME` to target another local cluster. A failed Helm release
waits up to 600 seconds for pod readiness and is removed because it is atomic.

## SIT and production state

Configure these Harness secrets in `Project_Shifu` before a cloud plan:

- `iacmStateBucket`, `iacmStateRegion`, `iacmStateAccessKeyId`, and
  `iacmStateSecretAccessKey`: credentials for a versioned S3 state bucket.
  Allow upload and download under `ci-plans/` and restrict access to the
  relevant state prefixes.
- `vultrSitApiKey` and `vultrProdApiKey`: credentials for the corresponding
  Vultr environment.

For VKE, configure `vultrSitTfvars` and `vultrProdTfvars` with the current
region, Kubernetes version, node plan, and node count. The pipeline supplies
`cluster_label` from `<workspace>-<env>`. Example secret content:

```hcl
region             = "<vultr-region-id>"
kubernetes_version = "<available-vke-version>"
node_plan          = "<available-plan-in-region>"
node_quantity      = 2
```

For Kong, configure `kongSitTfvars` and `kongProdTfvars` with a registered
Vultr SSH key ID and any region, plan, or firewall overrides. Configure
`kongSitSshPrivateKey` and `kongProdSshPrivateKey` with the matching unencrypted
private key. The pipeline writes the key only into the temporary CI workspace.
Example Terraform variables secret:

```hcl
ssh_key_id        = "<registered-vultr-ssh-key-id>"
region            = "sgp"
plan              = "vc2-1c-2gb"
firewall_group_id = "<firewall-group-id>"
```

Review cloud plans before approving `apply`: VKE and Kong create billable
resources. The production branch should be protected before using this for
production changes. The existing [pipeline.yaml](pipeline.yaml) remains a
separate Harness IaCM definition; do not use it to manage the same Terraform
state key as the CI pipeline.
