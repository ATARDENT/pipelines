# Pipelines

- [`harness/`](harness/) contains the existing Harness definitions and their
  support files. Update Git-backed Harness pipeline and input-set paths after
  moving to this layout.
- [`buildkite/`](buildkite/) contains Buildkite definitions loaded from this
  GitHub repository. See the [Buildkite setup guide](buildkite/README.md).
- [`harness/service-cd/`](harness/service-cd/) contains a Kubernetes canary-then-rolling
  deployment pipeline and an explanation of the screenshot steps.
- [`harness/iacm/vke/`](harness/iacm/vke/) provisions a fresh Vultr Kubernetes
  Engine cluster and installs Argo Rollouts.
- [`harness/iacm/ministack/`](harness/iacm/ministack/) contains a normal Harness
  CI pipeline for a disposable EKS-like local cluster and Argo rollout tests.
- [`harness/service-cd/argo/`](harness/service-cd/argo/) contains the VKE
  `ms_trans_event_notif` rollout and its CI-stage deployment pipeline.
