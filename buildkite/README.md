# Buildkite pipelines

Pipeline definitions in this directory are loaded from this GitHub repository. The
Buildkite UI contains a single bootstrap step that uploads the desired file.

## random_test_pipeline

1. Connect the Buildkite GitHub App to `ATARDENT/pipelines` with code access.
2. Create a Buildkite pipeline named `random_test_pipeline` and select
   `ATARDENT/pipelines` as its repository.
3. Set the pipeline's YAML steps in Buildkite to:

```yaml
steps:
  - label: "Load random-test pipeline from GitHub"
    agents:
      queue: macos-arm64
    command: buildkite-agent pipeline upload buildkite/random-test/pipeline.yml
```

The `macos-arm64` queue must be self-hosted and have an online Buildkite agent.
For a private repository, enable GitHub App token checkout on the queue so the
agent can clone `ATARDENT/pipelines`. The steps loaded from this repository run
in order, matching the former Harness `random_test_pipeline`.

The agent interpolates variables when it uploads the YAML. Shell variables
needed when a step runs use `$$` in `pipeline.yml`; Buildkite removes the extra
`$` during upload. Keep that escaping if you edit the commands.

Run a manual build first. Enable the GitHub push trigger in the pipeline's GitHub
settings if pushes should start builds automatically; because this repository
contains several pipelines, set the branch filter deliberately.
