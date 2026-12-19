# Deploy `ms_trans_event_notif` to MiniStack

All infrastructure is installed through [IaCM CI](../../iacm/pipeline-ci.yaml).
Use the [reusable Service CD CI pipeline](../pipeline-ci.yaml). The application
Helm chart and target profile live in `ATARDENT/infras/deployments/`.

Run these pipelines in order:

1. Start the local MiniStack emulator and run IaCM with `env=local`,
   `workspace=ministack`, `action=apply` if the cluster is not already active.
2. Run IaCM with `env=local`, `workspace=argo-rollouts`, `action=apply`.
   Approve the Helm plan. This installs the Rollout controller and CRDs.
3. Run IaCM with `env=local`, `workspace=notification-db`, `action=apply`.
   Approve the Helm plan. This creates a disposable PostgreSQL Deployment,
   Service, and synthetic test Secret in `ms-trans-event-notif-local`.
4. Run Service CI for `serviceRepository=ms_trans_event_notif`,
   `serviceBranch=feat/iacm`, `buildMode=jvm`, and `buildJvmImage=true`.
   Publish the ARM64 image to Docker Hub. Service CI tags it as
   `atardent/ms_trans_event_notif:s-<service UUID>`.
5. Import `harness/service-cd/pipeline-ci.yaml` into Harness and run it with
   `env=local`, `service=ms_trans_event_notif`, and `image` set to the published
   Service CI tag or digest. Leave `kubeconfigBase64` empty. If this is the
   existing kubectl-managed Rollout, use its current image and set
   `adoptExisting=true` for this run only. Later runs use
   `adoptExisting=false`; a changed image pauses at the 25% canary before
   promotion. The local chart currently uses two replicas, so Argo rounds that
   weight to a whole pod; it is not exactly 25% of requests.

The pipeline mirrors the selected image to MiniStack's local ECR. No VKE
kubeconfig, Harness Kubernetes Service, or manually created database Secret is
needed. The database uses `emptyDir` and fixture credentials; deleting its
pod loses all test data. This is only for the local MiniStack experiment.

The service image must include the new `ministack` Spring profile. It binds to
the pod network for Kubernetes health checks while the stub notification
provider calls back through the pod loopback address. The existing `local`
profile still rejects non-loopback binding.

If approval is rejected during an update, the Rollout remains paused. Resolve
or abort that revision before a new deployment.
Destroy the database IaCM workspace before the cluster, after removing the
service Rollout. Separate Terraform states do not enforce that order.
