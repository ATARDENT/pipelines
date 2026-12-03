# Library CI

This Harness pipeline checks out the selected branch of one Gradle repository and records its commit. The `sharedlib` build checks the Java modules and the included Gradle plugin in one run. Core, DDD and Web are bundled into `sharedlib.jar` on `main` and `sharedlib-SNAPSHOT.jar` on other branches. GitHub Packages has a combined `com.ardent:sharedlib` package and the original Maven modules, including the BOM and DDD architecture variant.

## Run a pilot

1. Validate the active `library_ci` definition in Harness and use the `sharedlib` input set. The new workflow needs the pipeline tools on the `pipelines` repository’s protected `main` and the Gradle CI task contract on the selected library branch.
2. Keep `publishPackages` and `uploadArtifacts` false for a local-stage pilot. Set `coverageMinimum` to `report` to collect coverage without a minimum. `strictQuality=false` reports security and quality findings so the pilot can reach packaging. Scanner execution errors and failed tests still fail the run. Use `obfuscate=true` to exercise the opt-in ProGuard path.
3. Check JUnit in Harness. The optional S3 bundle contains the named JAR, publication manifest, SBOMs and available reports. Set the artifact connector, bucket and region before enabling `uploadArtifacts`. ProGuard mapping files are kept in the build workspace. Arrange restricted retention separately before relying on obfuscated production releases.

The pipeline uses the existing `githubconnector`, `dockerhubconnector`, Linux AMD64 Docker runner and `linux-amd64` delegate selector. The CLI uses the checked-in Qlty policy when the library repository has no Qlty config. In strict mode, Trivy blocks HIGH and CRITICAL dependency findings and Semgrep blocks findings from the Java rules under `policy/`.

## Enable package publishing

Set the fixed `packagesRepository` variable to the approved repository under `atardent`, then provide `githubPackagesUsername` and `githubPackagesToken` in Harness. The token is a classic PAT with package write access to that repository. Run only against an approved protected branch. Set `strictQuality=true`, choose a positive `coverageMinimum` fraction and opt in with `publishPackages=true`. Stable versions come from `gradle.properties`. To allow snapshot publication, set `snapshotPublishBranches` in the reviewed YAML to the space-separated exact names of approved protected branches. Snapshot versions include a stable branch hash.

The publisher reads and verifies staged files without rerunning the target build and uses Maven Resolver for timestamped snapshots and metadata. Configure the release trigger so publishing runs for the same destination execute one at a time. The Harness CI schema does not accept a Queue step in this stage. An existing release is reused only when its published blobs match the verified manifest. A conflict or partially published coordinate fails visibly. The indexing task records pending status and performs no database operations.

For another repository, supply compatible Gradle CI tasks, `ardent.version.*` properties and Maven publications under `com.ardent`. Remote publishing is currently enabled for the reviewed `sharedlib` profile only.
