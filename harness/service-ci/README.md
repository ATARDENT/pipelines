# Service CI

Service CI checks out one Spring Boot repository and records its exact commit. The default test layout continues to run the existing combined Gradle checks and packaging. Services can opt into named Gradle steps for unit tests, component and black-box integration tests, static analysis, and coverage in the same workspace. Packaging generates a CycloneDX SBOM from the service’s runtime dependencies. Trivy prepares its vulnerability database in parallel with Gradle and scans the SBOM after packaging. Semgrep scans the separate source checkout in parallel. Native queue submission runs in **Package → Native** with its own GitHub credential.

Verify finishes before Package starts, so their Gradle builds do not compete for the same Delegate. Package runs for enabled build modes even if Verify fails; Verify remains failed and keeps the overall pipeline result failed.
Set `skipVerify=true` at run time to skip Verify and run only the enabled Package mode. The default is `false`. For a JVM package, set `buildMode=jvm` and `buildJvmImage=true`; native packaging runs with `buildMode=native`. Skipping Verify also skips its tests, source scans, and dependency scan, while Package still builds and scans the JVM image when enabled.

For JVM packaging, Verify saves its `service.jar` in the Mac Delegate cache under
the service commit and pipeline tools revision. Package checks the jar digest
and reuses it, so **Prepare JVM image context** normally avoids a second
Gradle build. A cache miss, a changed commit, or a changed tools revision
causes Package to build the jar normally. The cache is local to the selected
Delegate; another Delegate starts with a miss.

## Pilot settings

Use the existing GitHub and Docker Hub connectors and the Apple Silicon Mac Delegate 3.x selected by `macos-arm64`. Run the delegate and its Linux container engine before starting Service CI. Merge the central pipeline scripts and the library-ci queue client into the reviewed pipelines branch before enabling queue writes.

- The service repository and branch are the CI codebase. Automatic checkout is disabled because Discovery uses `git clone` to select the remote's SHA-1 or SHA-256 format. Verify and Package initialize the service checkout with that commit's object format before `githubconnector` fetches the same branch. They then check the fetched commit against the revision selected by Discovery. During this pilot, `CheckoutTools` uses `githubconnector` to check out `ATARDENT/pipelines` on `feat/iacm` into `service-ci/tools`.
- In the Harness project, create a dynamic text secret with identifier `serviceCheckoutInstallationToken` using a Custom Secrets Manager configured with the existing GitHub App and installation. Set the manager's `github_app_private_key` input to `<+secrets.getValue("GITHUB_APP_PRIVATE_KEY")>` for a project-level key, or qualify the reference with `org.` or `account.` for an inherited key. This token reads the service repositories for discovery and checkout. See [Harness's GitHub App token setup](https://harness-developer.netlify.app/docs/continuous-integration/ci-articles-faqs/articles/github-app-pat-dispenser/). Separately, create a Harness project Text secret with identifier `serviceIndexWriteToken` containing a fine-grained GitHub personal access token. Set its resource owner to `ATARDENT`, select only the `indexing` repository, and grant Repository permissions → Contents: Read and write. The token owner must have write access to `indexing`; if the organization requires token approval, wait for approval before running CI. `RegisterServiceImage` uses this secret only for index fetch and push.
- Supply serviceRepository as a repository name under ATARDENT and serviceBranch as a short branch name. The service uses the Gradle wrapper and exposes a root Spring Boot bootJar. Service CI uses the Ardent unitTest task when available and otherwise uses test. The componentTest and blackBoxTest tasks must produce separate JUnit results.
- Set architectureTest to enable archTest and coverageMinimum to a line coverage fraction to make coverage a gate. The default "report" generates coverage without a minimum. Native AOT preflight runs processAot and processTestAot when enabled. Set nativeTestPreflight=true to run the optional native preflight gate before queuing. The worker runs native tests again and tests the built native container.
- Keep buildJvmImage and submitNative false for the first checks-only runs. This gives a pilot with no registry, queue, or Hetzner side effects. SCA, SAST and Qlty are blocking. The pilot service still needs its own startup smoke test and fixtures.
- Set buildJvmImage=true on the Mac runner when its container engine permits privileged Docker-in-Docker. The isolated builder uses a private Unix socket and creates a Java 25 BellSoft hardened JRE image for `linux/arm64` deployment. It produces service-image.tar, runs Trivy container security scanning and validates the image CycloneDX SBOM. After successful scans, Skopeo publishes that exact archive as `atardent/SERVICE:s-UUID` without a Docker daemon, then the registration step records the commit and UUID in `ATARDENT/indexing` on `main` using `serviceIndexWriteToken`. Create the Harness text secret `serviceDockerHubPushToken` containing a Docker Hub access token with write access to each service image repository. Set the pipeline's `dockerHubUsername` to the login that owns that token (default `atardent`); the publisher uses a pinned ARM64 Skopeo image from Quay and installs no packages at runtime. A baseline at golden/SERVICE/jvm.cdx.json gates inventory changes when present. Retain the image, reports and commit from a successful run using the configured S3 upload.
- Discovery reads `indexing/service.yaml` before starting verification or packaging. For an already registered JVM image commit, it skips the dynamic Verify and Package stage. The index key is `SERVICE@COMMIT`; each entry contains `deputy` (a stable UUIDv5), `commit`, and `repo`. Failed image builds and failed pushes do not add an entry. Checks-only and native runs still execute normally.
- Use a protected, reviewed branch for Golden SBOM baselines, one per service, runtime and platform. Approve changes to component identities and versions after review. Use separate runtime dependency and image inventories in the native path. An image scan of a stripped native executable cannot observe all dependencies that were linked into it.

## Test dependencies

Service CI uses the Harness Dynamic Stage feature (`PIPE_DYNAMIC_STAGE_EXECUTION`). Discovery loads the verification pipeline and renderer from the `feat/iacm` tools checkout during branch testing. The verification stage uses its own stage network and starts services there.

A service can declare its test infrastructure in `manifest.yaml` at the root of its repository. The pipeline starts every entry under `services` in a container on the current Harness stage network before the tests run. Each entry supplies a Docker `image` and can specify `environment` string values, a `command` argument list, and a `healthcheck` command list. The pipeline waits for configured health checks and Harness cleans up the containers with the stage. The manifest can omit `services` or be absent when tests need no sidecars.

The discovery stage reads the selected service commit and generates the verification stage with one **Follow postgres logs**, for example background step per dependency. Open each step under **Verify → Dependency logs** in the Harness execution to see that service’s output while tests run. If the service branch moves before verification checks it out, rerun Service CI. Each service also has its own log file under `service-ci/reports/test-dependencies`. If startup fails, **Start test dependencies from service manifest** prints the last lines collected for each service.

Use `testEnvironment` to pass string environment variables to Gradle, including optional native preflight tests. A value such as `jdbc:postgresql://{{postgres.host}}:5432/notifications` receives the address of the named dependency on the stage network. Keep fixture credentials in the manifest and use Harness secrets for credentials that grant access outside the test run.

## Test layout

**Verify and Package Service** contains three sibling CI stages. **Build Workspace** validates and prints the service revision selected at discovery. **Verify** and **Package** then run in parallel, checking out that same revision in their own workspaces. Verify runs the tests and source scans.

Verify and Package use the existing GitHub connector for their service checkouts. Discovery resolves the installation token earlier to read the service manifest and select the revision.

- **JVM** runs when `buildMode=jvm` and `buildJvmImage=true`. It prepares its JAR and Trivy database, builds and scans the image, then validates the image SBOM and compares it with the approved baseline in parallel.
- **Native** runs when `buildMode=native`. It records the native build request for the downstream worker and submits it for main when `submitNative=true`.

With `uploadArtifacts=true`, Verify uploads the reports and service JAR as `service-ci-<run>.tar.gz`. Package uploads its own artifacts as `service-ci-<run>-package.tar.gz`. Each stage uploads after its own work succeeds.

Set the Harness `testLayout` input to `existing` to keep the current Gradle checks, including the `test` fallback when no dedicated `unitTest` task exists. This is the default for services and existing input sets. Select `split` for the new named steps. The service must supply `unitTest`, `componentTest` and `blackBoxTest` through its Gradle build or the Ardent plugins. Choose `architectureTest=true` only when it also supplies `archTest`.

The split layout has these steps:

- **Unit test** runs the dedicated `unitTest` task.
- **Integration Test** runs `componentTest` and `blackBoxTest` separately after manifest dependencies are ready.
- **Code Quality Test** runs Checkstyle, PMD, SpotBugs, optional ArchTest, and JaCoCo coverage. Qlty runs in both layouts. The shared PMD and SpotBugs defaults publish findings without blocking on existing violations. Project-configured analyzer policies take precedence. Checkstyle and Qlty remain blocking. Set `coverageMinimum` to enforce a minimum line coverage ratio.
- **Pre-flight Test** can run the GraalVM pre-flight test for native builds. Set `nativeTestPreflight=true` to enable it.

Gradle keeps its dependencies and test execution data in the shared workspace. The coverage step reads the three test suites’ JaCoCo data without running the suites again.

## Gradle cache on the macOS runner

The Gradle build restores and saves a local snapshot under `~/Library/Caches/harness/service-ci/gradle-v1` on the Delegate. A snapshot contains the Gradle module cache and wrapper distributions for one service repository, branch and runner architecture. The first run on a Delegate populates its cache. Later runs on the same Delegate copy the snapshot into their own workspace before Gradle starts. Each run writes a separate Gradle home.

Look for **Restored Gradle dependencies and wrapper cache** in the restore step to confirm a cache hit. Gradle still downloads missing dependencies and refreshes changing dependencies on its normal schedule. A missing or unreadable snapshot allows the build to run with an empty cache.

## Trivy database cache on the macOS runner

Verify and Package restore Trivy's vulnerability database from `~/Library/Caches/harness/service-ci/trivy-0.74-v1` on the Delegate. Package also restores the Java index database. After each download step, the pipeline saves complete database snapshots back to that directory. The two databases have separate snapshots so a successful vulnerability database download is retained even when the Java database download fails. Trivy checks its database metadata and downloads updates when due; the scan steps use the prepared copies without downloading during scanning. Look for **Restored Trivy vulnerability database from Delegate cache** and **Restored Trivy Java index database from Delegate cache** in the restore step. The first run on a Delegate still needs to download each database, and other Delegates have their own caches.

When an update is due, Trivy downloads each database from Docker Hub and retries against Amazon ECR Public if that transfer fails. The database artifacts are OCI images; the Docker Hub connector pulls the scanner image, while Trivy retrieves the database artifacts itself.
Each registry attempt has a 20-minute Trivy timeout, and the surrounding Harness download step has a 45-minute timeout to allow both attempts and container startup.

## Ardent service conventions

The ms-sample project supplies the JVM and native build conventions through its existing Spring Boot and GraalVM plugins. Its current test is a Spring context smoke test. To run it as an Ardent component test, put it in the component package and name DemoApplication explicitly in SpringBootTest. A service using the Ardent suites applies com.ardent.testing.unit-test, com.ardent.testing.component-test and com.ardent.testing.blackbox-test, with test packages starting with unit, component and blackbox respectively. Ardent suites use the service's JUnit Platform settings. Use an included ardent-plugin build for local co-development or configure the service to resolve approved published Gradle plugins. The pipeline runs the tasks the service declares.

For architecture checks, apply com.ardent.testing.arch-test, set ardent.basePackage to the service's root package, and supply the approved ardent.architecture.version in Gradle properties if it differs from the default. A standalone service needs access to the published ardent-ddd-architecture Gradle capability and its BOM. The rules require compiled classes in the service's domain, application and adapter packages. Leave architecture checks disabled for the starter layout in ms-sample until it adopts that structure. Service CI disables archTest when architectureTest is false, including when the plugin attaches it to the default test task.

A future Ardent native plugin can expose a Gradle lifecycle task named preBuildNativeImageTest. The preflight uses that task when present and falls back to GraalVM's nativeTest. The worker continues to run its native test tasks and passes SERVICE_BASE_URL to the black-box test process. Service tests should use that URL to exercise the packaged native container.

## Native worker

Use a protected GitHub queue repository containing queues/native.json initialized to an empty object. Set the Harness queue repository and branch and provide the serviceNativeQueueToken secret with Contents write permission. With buildMode=native and submitNative=true, the Native group adds an immutable repo-and-commit request for main while verification runs. The native worker design assumes protected main only, linux/amd64, and a reviewed allowlist of repositories.

Set up a GitHub Actions dispatcher in the queue repository with a schedule such as 17 * * * * and a manual trigger. Schedules run on the default branch and may be delayed. Configure one active dispatcher and provision a machine only when eligible work is pending. Store worker state separately from requests. Record the claim, worker server ID, timeout, result, order and artifact digest. Retry infrastructure failures with a bounded attempt count. Retain failed test results for review.

1. Test the dispatcher without provisioning, then configure the approved Hetzner Cloud project, location, AMD64 machine size, base image, budget, bootstrapping and teardown policy. Start one ephemeral server for the pending batch. Use a trusted runner image or ephemeral GitHub runner and validate the queued commit is on the allowed protected branch before executing it. Terminate the server at the end of the batch and use a TTL cleanup job for interrupted runs.
2. The included native-worker.sh runs on an approved GraalVM and musl worker. It builds the exact commit, runs nativeTest and nativeComponentTest, then runs blackBoxTest against the packaged native container using serviceBaseUrl. Services need native adapters for component and black-box suites. Exercise startup, HTTPS trust, time zones and files the service uses.
3. Build the produced ELF with Dockerfile.native. Start with gcr.io/distroless/static-debian13:nonroot for a fully static musl binary produced with --static --libc=musl. Verify linkage with readelf and then run the container. For a binary that still requires glibc, start with Distroless base or cc according to its actual libraries. Pin the approved base by digest. A scratch image can be smaller when the app supplies everything it needs, including CA roots and time-zone data if applicable.
4. Scan the final image, validate and compare both CycloneDX inventories against approved native baselines, and pass the exact image archive and reports to the trusted publisher. Leave cloud provisioning and scheduling disabled until the worker and cleanup have been checked in a sandbox.

## Release to Docker Hub

Create the service image repository in the Docker Hub account or organization you plan to publish to. On the trusted publisher, expose a Docker Hub username and an access token with read and write access to the destination repository. Use the same Docker client configuration for Docker, Crane and Cosign. Install Trivy and CycloneDX CLI, and set `COSIGN_KEY` and `COSIGN_PUBLIC_KEY` from the publishing environment.

```bash
printf '%s' "$DOCKER_HUB_TOKEN" | docker login --username "$DOCKER_HUB_USERNAME" --password-stdin
bash harness/service-ci/scripts/release-image.sh "$IMAGE_TAR" "$COMMIT_SHA" \
    "docker.io/$DOCKER_HUB_NAMESPACE/$IMAGE_REPOSITORY" "$RELEASE_TAG" "$GOLDEN_SBOM"
```

The script scans the exact archive from a successful JVM or native build, checks it against the approved Golden SBOM, pushes a candidate tag, signs and attests the resulting digest, verifies both, and then applies the release tag. Serialize releases to the same tag. Run these commands separately after Service CI creates the archive. Keep Docker Hub credentials and signing keys in the trusted publishing environment.

Hetzner worker scheduling requires project setup. The local service sample supplies a basic Spring Boot test and GraalVM configuration, and needs separate component and black-box suites for a real pilot.
