# VKE from a clean cloud state

This is a **new IaCM workspace**, separate from the existing Kong pipeline. It
creates a Vultr Kubernetes Engine cluster with Terraform, then installs the Argo
Rollouts controller in that cluster. No existing local Kubernetes context is used.

## Harness setup

1. Create IaCM workspace `vke_on_vultr_sit` in `default / Project_Shifu`.
   Point its Git connector and repository at this `pipelines` repository, with
   folder `harness/iacm/vke/terraform` and protected branch `main`.
2. Bind secret workspace environment variables `VULTR_API_KEY`, `STATE_BUCKET`,
   `STATE_REGION`, `STATE_WRITE_ACCESS_KEY_ID`, and
   `STATE_WRITE_SECRET_ACCESS_KEY`. The bucket needs versioning; use a dedicated
   state key and do not share it with Kong. The pipeline uses the S3 backend.
3. Set workspace Terraform variables `cluster_label`, `region`,
   `kubernetes_version`, `node_plan`, `node_quantity`. Get a currently available
   Kubernetes version and node plan for the chosen Vultr region. Start with two
   nodes. Set `account.iacm_deploy_approvers` to a real Harness approval group.
4. Import `pipeline.yaml` as a Harness pipeline. Run `plan`, review the proposed
   cluster and node cost, then run `apply` and approve the exact plan.

The `apply` step uses the saved plan, writes a temporary kubeconfig only in the
execution workspace, and installs Argo Rollouts chart `2.44.0`. Terraform state
contains sensitive cluster credentials and must be access controlled. To set up
service CD, obtain the sensitive `kubeconfig_base64` output through an authorized
secret handling process and store it as Harness secret
`vkeSitKubeconfigBase64`. Never paste it into pipeline YAML or logs.

This repository does not create a Vultr cluster until the IaCM pipeline is
configured and `apply` is approved. Keep the apply run serialized per workspace.
