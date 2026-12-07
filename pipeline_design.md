# Decision
- Cloud storage: Cloudflare R2 (0.015$/GB/hour)

<details>
  <summary>Cloudflare R2 pricing mechanism</summary>
  Storage is paid per GB-hours. For example:

  | Scenario | Cost |
  | --- | ---|
  | 1 TB for full month | 15$ |
  | 1 TB for only half month | 7.5$ |
  | 500 GB for full month | 7.5$ |
  | 500 GB for half month then 1 TB for half month | 11.25$ |

  In general, the pricing is dynamic based on usage, basically pay-as-you-go.
</details>

<details>
  <summary>Why choose Cloudflare R2</summary>
  No ingress fee (inbound). No egress fee (outbound). More details will be shared at training pipeline.

  Much cheaper than other service like AWS S3, GCP. No egress fee makes it cheaper for our use case.
</details>

- GPU cloud provider when needed:
    + On-demand: Spheron
    + Spot-instance: Spheron/Vast-ai (to be decided)

- Spot Instance training strategy:
    + Copy dataset to R2
    + Checkpointing saving to Cloudflare R2
    + Continue by downloading from dataset and checkpoint saved to R2, using MosaicML streaming
    + Download best checkpoint
    + Delete dataset, checkpoint on R2

Dataset and checkpoint will be stored on Google Drive?