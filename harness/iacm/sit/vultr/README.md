# SIT on Vultr VKE

The primary CI pipeline is [../../pipeline-ci.yaml](../../pipeline-ci.yaml).
Select `env=sit`, a Terraform `workspace` name, and `action=plan`, `apply`, or
`destroy`. Terraform files are in `ATARDENT/infras` under
`stacks/sit/vultr/vke/`; state uses
`sit/<workspace>/terraform.tfstate` in the configured S3 bucket. Configure the
SIT Vultr secrets listed in the main [README](../../README.md).

`pipeline-iacm.yaml` is the older, optional Harness IaCM pipeline. It uses
Harness IaCM workspace `vke_on_vultr_sit`, state key
`vke_on_vultr_sit/terraform.tfstate`, and the `stacks/sit/vultr/vke/` root.
It also installs Argo Rollouts after applying VKE. Keep its state separate
from the CI pipeline's state to avoid managing the same cluster twice.
