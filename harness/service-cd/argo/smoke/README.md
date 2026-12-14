# Test service CD on MiniStack EKS

This checks the Argo Rollouts controller, a paused canary, a Harness approval
stage, and promotion. It deploys NGINX test images in `argo-smoke`; it does not
deploy `ms_trans_event_notif` yet.

1. Start MiniStack on the Mac that runs the Harness `macos-arm64` Docker runner:

   ```sh
   docker compose -f harness/iacm/local/ministack/compose.yaml up -d
   ```

2. Run [the infrastructure CI pipeline](../../../iacm/pipeline-ci.yaml) with
   `env=local`, `workspace=ministack`, `action=apply`. Review the Terraform
   summary and approve the apply. Wait for the cluster to be active.

3. If MiniStack's Kubernetes node cannot pull public images, run
   [preload-images.sh](../../../iacm/local/ministack/preload-images.sh) on the
   Mac after the cluster exists:

   ```sh
   MINISTACK_CLUSTER_NAME=ministack-local \
     bash harness/iacm/local/ministack/preload-images.sh
   ```

   This loads the Argo controller and NGINX test images into the MiniStack node.

4. Run the same infrastructure CI pipeline with `env=local`,
   `workspace=argo-rollouts`, `action=apply`. Review the Helm release plan and
   approve it. This Terraform workspace installs the Argo Rollouts controller
   and CRDs into the cluster.

5. Import [pipeline-ministack-smoke.yaml](../../pipeline-ministack-smoke.yaml)
   into Harness and run it. It uses the same local Docker runner and Git
   connector as infrastructure CI. The first stage deploys
   `nginx:1.27-alpine`, updates to `nginx:1.28-alpine`, and stops at the
   canary pause. Review the rollout and pods in the first stage's logs. Approve
   the middle stage to promote, then wait for the final stage to report a
   Healthy rollout. No Harness CD Service or VKE kubeconfig secret is needed.

The pipeline resets the `argo-smoke` namespace at the start of each run. A
rejected approval leaves the test rollout paused. To remove it, delete that
namespace with `kubectl` using a MiniStack kubeconfig, or rerun the smoke
pipeline. The test uses replica-based canary weights, not guaranteed request
percentages.

## Before testing the application image

The current [VKE rollout pipeline](../../pipeline-argo.yaml) expects a VKE
kubeconfig, runs on Harness Cloud, and places a Harness Approval step inside a
CI stage. It is not a MiniStack deployment pipeline. The application manifest
also selects the `sit` Spring profile, while the notification controllers and
service wiring currently use `@Profile("local")`. That local profile requires
`server.address` to be a loopback address, which prevents a Kubernetes
readiness probe from reaching the app pod. The application needs a Kubernetes
capable profile, a test PostgreSQL database, and a compatible image before
this smoke test can be replaced with `ms_trans_event_notif`.
