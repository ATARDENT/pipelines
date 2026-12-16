# Pipelines

- [`harness/`](harness/) contains the existing Harness definitions and their
  support files. Update Git-backed Harness pipeline and input-set paths after
  moving to this layout.
- [`buildkite/`](buildkite/) contains Buildkite definitions loaded from this
  GitHub repository. See the [Buildkite setup guide](buildkite/README.md).
- [`harness/service-cd/pipeline-ci.yaml`](harness/service-cd/pipeline-ci.yaml)
  is the reusable CI-based Argo Rollouts deployment pipeline. Service and
  target settings live in `ATARDENT/infras` GitOps profiles.
- [`harness/iacm/`](harness/iacm/) contains a CI Terraform pipeline with
  `env`, `workspace`, and `action` inputs. GitOps workspace profiles in
  `ATARDENT/infras` select the Terraform root for MiniStack, VKE, Kong, or
  future infrastructure stacks. That repository is checked out locally as
  `internal_scripts`.
- [`harness/service-cd/argo/`](harness/service-cd/argo/) contains an application
  rollout example. Deployment pipelines should select their service and target
  at runtime instead of embedding either in a pipeline definition.
