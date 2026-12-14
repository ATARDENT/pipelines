# Disposable EKS-like test cluster

This test stack uses MiniStack's AWS EKS API to create a fresh local k3s
cluster. It tests EKS-style Terraform provisioning plus the common Helm and
Argo Rollouts behavior. It does **not** emulate Vultr's `vultr_kubernetes`
resource or verify VKE-specific networking and credentials.

## Normal Harness CI pipeline (recommended for this test)

`pipeline-ci.yaml` provisions the EKS-like cluster using ordinary **CI Run
steps**. It has no IaCM stage, workspace, or Harness CD Service. The plan and
apply steps use the same saved plan within one execution; the state is stored
in a MiniStack S3 bucket so later CI executions can plan or destroy the same
cluster. Its cluster name is `pipelines-ministack-ci-sit`, separate from the
standalone local test.

The local Docker runner mounts a run-specific CI workspace into every step.
The pipeline clones this repository into its `pipelines` subdirectory and uses
workspace-relative commands to run `ci.sh`.

1. Configure a Harness local Docker runner on this Mac using the existing
   `macos-arm64` delegate selector, plus `githubconnector` and
   `dockerhubconnector`. Push these files to the `feat/iacm` branch used by
   this test pipeline's Git Clone step.
2. Start the emulator with
   `docker compose -f harness/iacm/ministack/compose.yaml up -d`.
3. Import `pipeline-ci.yaml` into Harness CI. Run `action=plan`, then
   `action=apply`. The apply run creates its own plan before applying it.
   Use `action=destroy` before stopping the emulator.

The MiniStack S3 state bucket and its lockfile live only as long as that
emulator's data persists. Do not use this state arrangement for a real cloud
cluster. CI plan/apply/destroy uses CI entitlement and runner capacity rather
than IaCM entitlement; check your account's CI quota separately.

## IaCM pipeline (optional)

`pipeline-iacm.yaml` is the optional Harness IaCM pipeline. It creates or removes
the EKS-like cluster through MiniStack; it does not start the MiniStack emulator
or install Argo Rollouts. To use it:

1. Create IaCM workspace `ministack_eks_local` in `default / Project_Shifu`.
   Select **OpenTofu**, connect this `pipelines` repository, and set its folder
   to `harness/iacm/ministack`. Leave out a backend block so Harness manages
   the workspace state. Use a protected Git branch containing these files.
2. Set up a Harness **local Docker runner** and delegate on the same Mac as
   MiniStack, and make the IaCM stage run there. This YAML specifies Docker
   runtime; confirm your runner is eligible in the Harness project before
   executing. A Harness Cloud runner cannot reach `host.docker.internal` here.
3. Start only the emulator with
   `docker compose -f harness/iacm/ministack/compose.yaml up -d`. It needs the
   Docker socket mount in that Compose file to spawn its own k3s container.
4. Import `pipeline-iacm.yaml` into Harness. Run `action=plan`, review the one EKS
   cluster, then run `action=apply`. Run `action=destroy` before stopping the
   emulator. The workspace holds state across these executions.

**The cluster currently running on this Mac was created by the standalone
local Terraform state, not the Harness workspace.** Run `./down.sh` before
the first Harness `apply`, then start just the emulator as in step 3. Do not
apply both state stores to the same MiniStack cluster name.

Prerequisites: Docker, AWS CLI, kubectl, Helm, and curl. For a repository-local
AWS CLI, create `.state/venv` and install `awscli` there; `up.sh` will find it.
Run `./up.sh`, then
use `.state/kubeconfig` with `KUBECONFIG`. Run `./down.sh` to remove the cluster
and MiniStack container. The scripts use a local Terraform state and do not
touch the Harness IaCM workspace or Rancher Desktop Kubernetes context.

Run `harness/service-cd/argo/smoke/run.sh` from the repository root
to install Argo Rollouts and exercise initial deployment, a paused canary, and
promotion with a small NGINX fixture. This checks the Kubernetes delivery
mechanism. The real `ms_trans_event_notif` image still requires the application
and architecture fixes documented in `harness/service-cd/argo/README.md`.
The smoke script imports its public images through host Docker because the
nested k3s runtime may not be able to resolve Docker Hub on Rancher Desktop.

The kubeconfig uses an AWS CLI exec credential. Any Harness runner using it
must have `aws` on its PATH and dummy local AWS credentials. `up.sh` creates
`.state/runner-kubeconfig`, whose API address is `host.docker.internal` with
TLS verification against the original `127.0.0.1` certificate name. This is
for Docker-based runners on this Mac; the ordinary kubeconfig remains usable
from the host. Store the runner kubeconfig as a restricted Harness secret if
connecting a pipeline. Keep MiniStack bound to localhost for local-only testing.

## Connecting Harness

Use a Harness **local Docker runner on this Mac**, with a Linux ARM64 step
image that contains `kubectl`, the Argo Rollouts kubectl plugin, AWS CLI, and a
shell. Set `KUBECONFIG` from the runner kubeconfig secret and set local dummy
AWS credentials (`AWS_ACCESS_KEY_ID=test`, `AWS_SECRET_ACCESS_KEY=test`,
`AWS_DEFAULT_REGION=us-east-1`). The kubeconfig's exec block calls AWS CLI to
make an EKS token. Do not run this local target from the VKE pipeline's Harness
Cloud runtime: its container cannot reach your Mac's `host.docker.internal`.

The networking and authentication path was verified from a fresh Docker
container using AWS CLI plus kubectl: `kubectl get nodes` returned the Ready
MiniStack node. An actual Harness execution still requires configuring the
local runner and a suitable tool image in your Harness account.
