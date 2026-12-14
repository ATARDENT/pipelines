# Production on Vultr VKE

Use [../../pipeline-ci.yaml](../../pipeline-ci.yaml) with `env=prod`, a
Terraform `workspace` name, and `action=plan`, `apply`, or `destroy`. Terraform
files are in `ATARDENT/infras` under `stacks/prod/vultr/vke/`; state uses
`prod/<workspace>/terraform.tfstate` in
the configured S3 bucket. Configure the production Vultr secrets listed in the
main [README](../../README.md).

Review the plan and its node cost before running `action=apply`. Keep the
production API key and S3 state prefix separate from SIT access.
