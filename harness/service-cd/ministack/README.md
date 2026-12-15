# Deploy `ms_trans_event_notif` to MiniStack

All infrastructure is installed through [IaCM CI](../../iacm/pipeline-ci.yaml).
The [service pipeline](../pipeline-ministack-service.yaml) uses CI stages on
the `macos-arm64` runner and does not consume a Harness CD Service license.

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
5. Import and run `pipeline-ministack-service.yaml` with that image tag (or
   its immutable digest) as the
   `image` input. The first run creates the healthy baseline. The pipeline
   checks `/actuator/health` through the stable Service, pauses for Harness
   approval, then verifies the rollout.
6. Run Service CI for a changed service commit, then run Service CD with its
   new image reference. This run stops at a 25% replica canary, checks health through
   the canary Service, waits for approval, then progresses through 50% and
   100%. The percentages are replica weights, not guaranteed request weights.

The image repository must be readable by the MiniStack node. No VKE
kubeconfig, Harness Kubernetes Service, or manually created database Secret is
needed. The database uses `emptyDir` and fixture credentials; deleting its
pod loses all test data. This is only for the local MiniStack experiment.

The service image must include the new `ministack` Spring profile. It binds to
the pod network for Kubernetes health checks while the stub notification
provider calls back through the pod loopback address. The existing `local`
profile still rejects non-loopback binding.

If approval is rejected during an update, the Rollout remains paused. Run a
new CD execution only after aborting or resolving that paused revision.
Destroy the database IaCM workspace before the cluster, after removing the
service Rollout. Separate Terraform states do not enforce that order.
