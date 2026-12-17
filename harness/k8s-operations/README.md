# Kubernetes operations via Harness CI

Import `pipeline.yaml` into Harness project `Project_Shifu`. This is a CI
pipeline using the `macos-arm64` delegate, `githubconnector`, and
`dockerhubconnector` already used by Service CD. The runner and GitOps checkout
currently use the `feat/iacm` branches, matching the existing CI pipelines.

| Input | Purpose |
| --- | --- |
| `env` | `local` (MiniStack), `sit` (VKE), or `prod` (VKE) |
| `service` | GitOps service key, such as `ms_trans_event_notif` |
| `action` | `destroy-deployment`, `restart-deployment`, `scale-deployment`, or `restart-pods` |
| `namespace` | Must match the selected GitOps profile |
| `replicas` | Nonnegative integer, required only for scaling |
| `kubeconfigBase64` | Harness Secret input for SIT or production VKE; empty for local |

The pipeline checks out `ATARDENT/infras` and loads
`k8s-operations/<env>/<service>.conf`. The profile supplies the cluster kind,
expected namespace, workload kind, and Kubernetes workload name. Thus
`ms_trans_event_notif` resolves to the `ms-trans-event-notif` Argo Rollout.
Add a profile in `infras` for each new service and environment. Set
`WORKLOAD_KIND=deployment` for an ordinary Deployment or `rollout` for an Argo
Rollout. The profile does not store credentials.

Local access uses the MiniStack EKS endpoint and a short lived token. For SIT
and production, provide the corresponding VKE kubeconfig as a Harness secret
at execution time. Use separate Harness secrets for the two environments and
restrict who can run each environment. The pipeline checks that the requested
namespace matches GitOps, and verifies the workload exists before acting.

`restart-deployment` uses Kubernetes rollout restart for a Deployment and
Argo Rollouts `spec.restartAt` for a Rollout. `restart-pods` deletes only pods
whose ReplicaSets are owned by the selected workload, allowing its controller
to replace them. `destroy-deployment` deletes the selected workload resource;
it does not destroy its namespace, Services, Secrets, or cluster. Scaling waits
for the controller to report the requested number of current, ready, and
available replicas before the pipeline succeeds.
