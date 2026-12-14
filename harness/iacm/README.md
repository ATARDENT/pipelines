# Kubernetes infrastructure through Harness CI

Import [pipeline-ci.yaml](pipeline-ci.yaml) into Harness. It uses the local
`macos-arm64` Docker runner for all three environments, so `local` can reach
MiniStack on this Mac and `sit`/`prod` can call the Vultr API. It does not use a
Harness IaCM workspace or consume an IaCM workspace entitlement.
The pipeline clones this `pipelines` repository for orchestration and the
`ATARDENT/infras` repository (the local `internal_scripts` checkout) for
Terraform. Infrastructure changes belong in `infras/stacks/`; this repository
contains no Terraform cluster roots.

| Input | Meaning | Example |
| --- | --- | --- |
| `env` | Target environment: `local`, `sit`, or `prod` | `local` |
| `workspace` | Terraform state namespace and cluster name prefix; lowercase letters, digits, `_`, `-`, starting with a letter (max 40 characters) | `service-cluster` |
| `action` | `plan`, `apply`, or `destroy` | `plan` |

Each execution plans first. `apply` applies that saved plan; `destroy` makes and
applies a destroy plan. A `plan` execution does not modify the cluster. State
is separated by `<env>/<workspace>/terraform.tfstate`, and cluster labels use
`<workspace>-<env>` (underscores in workspace become hyphens). Run only one
apply or destroy for the same `env`/`workspace` at a time.

## Folder mapping

- `local` → `infras/stacks/local/ministack/`: MiniStack EKS-like cluster on this Mac.
- `sit` → `infras/stacks/sit/vultr/vke/`: Vultr VKE cluster for SIT.
- `prod` → `infras/stacks/prod/vultr/vke/`: Vultr VKE cluster for production.

Each cloud environment has its own provider folder so another provider can be
added alongside `vultr` later. The pipeline currently selects Vultr for both
cloud environments.
Both Git Clone steps read `feat/iacm` during this test. The
`githubconnector` must be able to read both repositories.
The `infras` repository uses SHA-256 Git objects, so the pipeline initializes
its checkout with that object format before Harness GitClone fetches it.

## Local setup

Start MiniStack on the Mac that runs the Harness delegate:

```sh
docker compose -f harness/iacm/local/ministack/compose.yaml up -d
```

Run `env=local`, `workspace=service-cluster`, `action=plan`, then `apply`.
Use the same `env` and `workspace` with `action=destroy` to remove the cluster.
The CI step creates the MiniStack S3 bucket if needed. This state disappears
when the emulator data is removed.

## Vultr setup

Before `sit` or `prod` can plan, create the following Harness secrets in
`Project_Shifu`:

- `iacmStateBucket`, `iacmStateRegion`, `iacmStateAccessKeyId`,
  `iacmStateSecretAccessKey`: S3 state bucket and writer credentials. Enable
  bucket versioning and restrict access to the relevant state prefixes.
- `vultrSitApiKey` and `vultrProdApiKey`: API keys for the corresponding Vultr
  environments.
- `vultrSitTfvars` and `vultrProdTfvars`: multiline Terraform variables for
  the chosen region and node pool. Example content:

```hcl
region             = "<vultr-region-id>"
kubernetes_version = "<available-vke-version>"
node_plan          = "<available-plan-in-region>"
node_quantity      = 2
```

Check the current Vultr versions and plans for your region before setting
these secrets. A cloud `apply` creates billable nodes. The CI pipeline clones
`feat/iacm` for this test; switch the checkout to a protected branch before
using it for production infrastructure. The Terraform output contains a
sensitive kubeconfig; handle it through a secret manager when configuring
service CD. This CI pipeline provisions the cluster; the optional SIT IaCM
pipeline at `sit/vultr/pipeline-iacm.yaml` also installs Argo Rollouts.

The existing `pipeline.yaml` remains the separate Kong IaCM operations pipeline.
