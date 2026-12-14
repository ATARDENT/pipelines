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
workspaces. Each execution plans first. `apply` applies its saved plan;
`destroy` makes and applies a destroy plan. State keys are
`<env>/<workspace>/terraform.tfstate`. Keep runs for the same environment and
workspace serialized.

The first CI stage renders a base64-encoded pipeline from
`render-execution.py`. Harness's Dynamic stage then runs a single CI stage
containing only the selected workspace's checkout, state setup, plan, and
optional apply. Plan and apply stay in that same generated stage so the saved
plan and temporary SSH key remain in its shared workspace.
This uses the same Dynamic stage capability as `service-ci`.

The generated stage has a **Review plan summary** step. It shows counts and
resource addresses grouped by create, update, replace, delete, and read. The
full Terraform plan stays as a saved file for apply. The temporary JSON used
for the summary is deleted after parsing because Terraform plan JSON can
contain secret values. Run `action=plan` to review this step before applying.

| Environment | Workspace | GitOps Terraform root | Target |
| --- | --- | --- | --- |
| `local` | `ministack` | `stacks/local/ministack` | MiniStack EKS-like experiment on this Mac |
| `sit` / `prod` | `vke` | `stacks/<env>/vultr/vke` | Vultr VKE experiment |
| `sit` / `prod` | `kong-on-vultr` | `stacks/kong-on-vultr` | Vultr VM with Kong gateway |

The mapping is reviewed in `infras/workspaces/<env>/<workspace>.conf`.
`workspace` is the state namespace and stack selector, not a Harness IaCM
workspace. New infrastructure stacks belong in `infras/stacks/` with a
workspace profile and a corresponding credential binding in this pipeline.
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
step creates the MiniStack S3 state bucket if needed. Emulator data and its
state disappear when the emulator data is removed.

## SIT and production state

Configure these Harness secrets in `Project_Shifu` before a cloud plan:

- `iacmStateBucket`, `iacmStateRegion`, `iacmStateAccessKeyId`, and
  `iacmStateSecretAccessKey`: credentials for a versioned S3 state bucket.
  Restrict access to the relevant state prefixes.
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

Review cloud plans before selecting `apply`: VKE and Kong create billable
resources. The production branch should be protected before using this for
production changes. The existing [pipeline.yaml](pipeline.yaml) remains a
separate Harness IaCM definition; do not use it to manage the same Terraform
state key as the CI pipeline.
