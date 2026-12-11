# Service CI dependency log pilot

Import `x/service-ci/dependency-pilot.yaml` as the separate `service_ci_dependency_log_pilot` pipeline in Project X. Harness Dynamic Stages require [`PIPE_DYNAMIC_STAGE_EXECUTION`](https://developer.harness.io/docs/platform/pipelines/add-a-stage/#add-a-dynamic-stage). The pilot uses the same `macos-arm64` delegate selector and GitHub App installation-token secret as Service CI.

Run with `serviceRepository=ms_trans_event_notif` and `serviceBranch=main` to see `Follow postgres logs` in the generated stage. With a second service declared in the selected branch's `manifest.yaml`, the stage shows both log steps. A missing manifest or an empty `services` mapping produces zero background steps. The generated build stage checks that the selected branch still points at the commit used for discovery. It starts the same dependency runner from `pipelines/main` and gives the log steps 20 seconds to stream.

After changing the shared checkout or runner configuration, regenerate the pilot from the `pipelines` repository root.

```sh
ruby x/service-ci/scripts/render-dependency-pilot.rb > x/service-ci/dependency-pilot.yaml
```
