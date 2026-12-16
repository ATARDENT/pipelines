# Local EKS-like test cluster

This MiniStack stack runs on the Mac hosting the Harness local Docker runner.
The primary CI pipeline is [../../pipeline-ci.yaml](../../pipeline-ci.yaml).
Select `env=local`, a Terraform `workspace` name, and `action=plan`, `apply`,
or `destroy`. Terraform files are in `ATARDENT/infras` under
`stacks/local/ministack/` (the local checkout is named `internal_scripts`);
state is kept in MiniStack
S3 under `local/<workspace>/terraform.tfstate`.

After the `ministack` cluster is active, run the same CI pipeline with
`env=local`, `workspace=argo-rollouts`, and `action=apply`. That separate
Terraform state installs the Argo Rollouts controller through Helm. Review
its plan and approve the apply. Destroy `argo-rollouts` before `ministack`.

Start the emulator before running the CI pipeline:

```sh
docker compose -f harness/iacm/local/ministack/compose.yaml up -d
```

The Compose file keeps MiniStack state and S3 data in named Docker volumes.
Stopping or restarting Rancher Desktop retains these volumes; deleting the
volumes resets the local emulator and its IaCM state.

The `up.sh` and `down.sh` helpers are for a separate, standalone local test
using the default cluster name in `stacks/local/ministack/main.tf`.
They use local state
and are independent of the CI pipeline's S3 state.

`pipeline-iacm.yaml` is an optional Harness IaCM version. Its Git folder is
`stacks/local/ministack` in `ATARDENT/infras` and its Harness IaCM workspace is
`ministack_eks_local`. The CI pipeline does not require that entitlement.

MiniStack emulates an EKS API for testing Terraform and Kubernetes behavior.
It does not emulate Vultr or verify VKE networking and credentials.
