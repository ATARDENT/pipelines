#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
workspace=${SERVICE_CI_WORKSPACE:-/tmp/service-ci}
command=${1:-}
init_script=service.init.gradle
if [[ "$command" == jar ]]; then
    # Packaging already follows verification. Building the jar does not need
    # the CycloneDX and static-analysis plugins from the full init script.
    init_script=service-jar.init.gradle
fi
common=(--no-daemon --no-configuration-cache --console=plain -I "$root/$init_script")
mkdir -p "$workspace/reports" "$workspace/image-context"
cd "$workspace/source"

if [[ "$command" == jar && -s "$workspace/image-context/service.jar" &&
      -s "$workspace/image-context/service.jar.identity" ]]; then
    read -r saved_source saved_tools saved_digest < "$workspace/image-context/service.jar.identity"
    source_commit=$(git rev-parse HEAD)
    tools_commit=$(git -C "$workspace/tools" rev-parse HEAD)
    if command -v sha256sum >/dev/null 2>&1; then
        jar_digest=$(sha256sum "$workspace/image-context/service.jar" | cut -d ' ' -f 1)
    else
        jar_digest=$(shasum -a 256 "$workspace/image-context/service.jar" | cut -d ' ' -f 1)
    fi
    if [[ "$saved_source" == "$source_commit" && "$saved_tools" == "$tools_commit" &&
          "$saved_digest" =~ ^[0-9a-f]{64}$ &&
          "$jar_digest" == "$saved_digest" ]]; then
        echo "Reusing service jar from Verify for $source_commit."
        exit 0
    fi
    rm -f "$workspace/image-context/service.jar" "$workspace/image-context/service.jar.identity"
fi

if [[ -f "$workspace/test-dependencies.env" ]]; then
    source "$workspace/test-dependencies.env"
fi

if [[ "$command" == native-preflight ]]; then
    export GRADLE_USER_HOME="${SERVICE_NATIVE_GRADLE_HOME:-$workspace/gradle-native-preflight}"
    exec bash ./gradlew "${common[@]}" -DserviceCiInventory=true \
        "-DserviceCiNativePreflightReports=$workspace/reports/junit/native-preflight" \
        -PnativeBuild=true serviceCiNativePreflight
fi

export GRADLE_USER_HOME="${SERVICE_GRADLE_HOME:-$workspace/gradle-build}"
reports=()
junit_suite=
split_checks=true
case "$command" in
    build)
        split_checks=false
        tasks=(cyclonedxDirectBom serviceCiCheck serviceCiJar)
        reports=(reports/checkstyle reports/jacoco test-results)
        ;;
    unit)
        tasks=(serviceCiUnitTest)
        junit_suite=unitTest
        ;;
    component)
        tasks=(serviceCiComponentTest)
        junit_suite=componentTest
        ;;
    blackbox)
        tasks=(serviceCiBlackBoxTest)
        junit_suite=blackBoxTest
        ;;
    checkstyle)
        tasks=(checkstyleMain checkstyleTest)
        reports=(reports/checkstyle)
        ;;
    pmd)
        tasks=(pmdMain pmdTest)
        reports=(reports/pmd)
        ;;
    spotbugs)
        tasks=(spotbugsMain spotbugsTest)
        reports=(reports/spotbugs)
        ;;
    architecture)
        tasks=(archTest)
        junit_suite=archTest
        ;;
    coverage)
        tasks=(serviceCiCheckCoverage)
        reports=(reports/jacoco)
        ;;
    package)
        tasks=(serviceCiPackage)
        ;;
    jar)
        split_checks=false
        tasks=(serviceCiJar)
        ;;
    *)
        printf 'Unknown Service CI operation: %s\n' "$command" >&2
        exit 2
        ;;
esac

result=0
bash ./gradlew "${common[@]}" --continue \
    "-DserviceCiPolicy=$root/policy" "-DserviceCiOutput=$workspace/image-context" \
    "-DserviceCiArchitecture=${SERVICE_ARCHITECTURE:-false}" \
    "-DserviceCiAot=${SERVICE_AOT:-false}" \
    "-DserviceCiCoverageMinimum=${SERVICE_COVERAGE_MINIMUM:-report}" \
    "-DserviceCiSplitChecks=$split_checks" "${tasks[@]}" || result=$?

if [[ "$command" == build || "$command" == package ]]; then
    if [[ -s build/reports/cyclonedx-direct/bom.json ]]; then
        cp build/reports/cyclonedx-direct/bom.json "$workspace/reports/source-sbom.json"
    fi
fi
if (( ${#reports[@]} )); then
    for report in "${reports[@]}"; do
        if [[ -d "build/$report" ]]; then
            mkdir -p "$workspace/reports/java/$report"
            cp -R "build/$report/." "$workspace/reports/java/$report"
        fi
    done
fi
if [[ "$junit_suite" == unitTest && ! -d build/test-results/unitTest ]]; then
    junit_suite=test
fi
if [[ -n "$junit_suite" && -d "build/test-results/$junit_suite" ]]; then
    mkdir -p "$workspace/reports/junit/$command"
    cp -R "build/test-results/$junit_suite/." "$workspace/reports/junit/$command"
fi
exit "$result"
