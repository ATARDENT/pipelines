# Pipelines

- [`harness/`](harness/) contains the existing Harness definitions and their
  support files. Update Git-backed Harness pipeline and input-set paths after
  moving to this layout.
- [`buildkite/`](buildkite/) contains Buildkite definitions loaded from this
  GitHub repository. See the [Buildkite setup guide](buildkite/README.md).
- [`harness/service-cd/`](harness/service-cd/) contains a Kubernetes canary-then-rolling
  deployment pipeline and an explanation of the screenshot steps.
- [`harness/iacm/`](harness/iacm/) contains a CI Terraform pipeline with
  `env`, `workspace`, and `action` inputs. `local/` targets MiniStack on this
  Mac; `sit/vultr/` and `prod/vultr/` target Vultr VKE. Terraform roots live
  in the separate `ATARDENT/infras` GitOps repository (checked out locally as
  `internal_scripts`).
- [`harness/service-cd/argo/`](harness/service-cd/argo/) contains the VKE
  `ms_trans_event_notif` rollout and its CI-stage deployment pipeline.
