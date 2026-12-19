# Reusable Service CD pipeline

Import [`pipeline-ci.yaml`](pipeline-ci.yaml) into Harness. It uses CI stages,
so it does not require a Harness CD Service. The same pipeline handles every
onboarded service and target. Its inputs are:

| Input | Meaning |
| --- | --- |
| `env` | Deployment environment (`local`, `sit`, or `prod`) |
| `service` | Name of a deployment profile in `infras/deployments/<env>/` |
| `image` | Immutable digest or Service CI UUID tag to deploy |
| `adoptExisting` | Set `true` only for the first Helm run that adopts existing kubectl-managed resources; otherwise leave `false` |
| `kubeconfigBase64` | Optional Harness Secret input for targets using `CLUSTER_KIND=kubeconfig-secret`; leave empty for MiniStack |

The pipeline clones `ATARDENT/infras` and reads
`deployments/<env>/<service>.conf`. That profile selects a deployment method,
namespace, Rollout, stable and canary Services, image repository, health path,
and cluster connection. For `DEPLOY_METHOD=helm`, it also selects a chart,
values file, and Helm release name. Other profiles can still select a plain
manifest with `DEPLOY_METHOD=manifest` and `IMAGE_REPLACE`. Add a new service or
target in the GitOps repository; do not add a new Harness pipeline. The cluster
must have Argo Rollouts installed already.

The first CI stage applies the manifest or upgrades the Helm release, waits for a healthy baseline or a
paused canary, and tests its health endpoint. A Harness Approval stage gates
promotion. The final CI stage verifies the same image is still deployed,
promotes a paused Rollout, waits for Healthy, and checks the stable Service.

For MiniStack profiles, the prepare stage first mirrors the selected Service CI
image into MiniStack's local ECR registry. The Rollout then uses that local ECR
reference. This avoids relying on Docker Hub DNS inside the nested Kubernetes
node for every new image tag. Remote targets use the original image reference.

For the local test, use `env=local`, `service=ms_trans_event_notif`, and the
image tag or digest published by Service CI. Run IaCM first for `ministack`,
`argo-rollouts`, and `notification-db`. The GitOps profile and workload manifest
are in `ATARDENT/infras/deployments/local/`.

## First Helm run for an existing service

The current `ms_trans_event_notif` Rollout and its two Services were created by
`kubectl`, so Helm does not own them yet. Run Service CD once with the **same
image that is already deployed** and `adoptExisting=true`. The pipeline passes
`--take-ownership` to Helm for this migration. Review the rendered chart first;
the chart was checked against the current manifest with the live image. The
approval stage still appears, but no new canary is expected when the image is
unchanged. After this run, leave `adoptExisting=false`. A later run with a new
image exercises the 25% canary and approval.
The local chart currently uses two replicas, so its 25% step rounds to a
whole pod rather than an exact request percentage.

The Argo controller and PostgreSQL remain IaCM workspaces. The service chart
manages only the Rollout and its stable and canary Services. Do not use Helm's
release readiness as the canary gate; the pipeline waits for the Argo Rollout
and checks the canary before approval.

After deployment, check the stable Service from the Mac without switching your
Rancher Desktop Kubernetes context:

```sh
sh harness/service-cd/health-local.sh local ms_trans_event_notif
```

To keep a browser URL open until you press Ctrl+C, add `serve`:

```sh
sh harness/service-cd/health-local.sh local ms_trans_event_notif serve
```

While that command runs, open
`http://127.0.0.1:18080/actuator/health` on the same Mac.

The helper reads the selected GitOps profile, creates a temporary MiniStack
kubeconfig, forwards the stable Service to `127.0.0.1:18080`, requests the
profile's health path, and cleans up the port forward and kubeconfig.
