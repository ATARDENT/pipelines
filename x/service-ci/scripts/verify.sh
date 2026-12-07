#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
workspace=${SERVICE_CI_WORKSPACE:-/tmp/service-ci}
common=(--no-daemon --no-configuration-cache --console=plain -I "$root/service.init.gradle")
mkdir -p "$workspace/reports" "$workspace/image-context"

case "$1" in
    build)
        cd "$workspace/source"
        export GRADLE_USER_HOME="${SERVICE_GRADLE_HOME:-$workspace/gradle-build}"
        result=0
        bash ./gradlew "${common[@]}" --continue \
            "-DserviceCiPolicy=$root/policy" "-DserviceCiOutput=$workspace/image-context" \
            "-DserviceCiArchitecture=${SERVICE_ARCHITECTURE:-false}" \
            "-DserviceCiAot=${SERVICE_AOT:-false}" \
            "-DserviceCiCoverageMinimum=${SERVICE_COVERAGE_MINIMUM:-report}" \
            serviceCiCheck serviceCiJar || result=$?
        for report in reports/checkstyle reports/jacoco test-results; do
            if [[ -d "build/$report" ]]; then
                mkdir -p "$workspace/reports/java/$(dirname "$report")"
                cp -R "build/$report" "$workspace/reports/java/$report"
            fi
        done
        exit "$result"
        ;;
    inventory)
        cd "$workspace/scan-source"
        export GRADLE_USER_HOME="${SERVICE_SCAN_GRADLE_HOME:-$workspace/gradle-scan}"
        bash ./gradlew "${common[@]}" -DserviceCiInventory=true cyclonedxDirectBom
        cp build/reports/cyclonedx-direct/bom.json "$workspace/reports/source-sbom.json"
        ;;
    native-preflight)
        cd "$workspace/source"
        export GRADLE_USER_HOME="${SERVICE_NATIVE_GRADLE_HOME:-$workspace/gradle-native-preflight}"
        bash ./gradlew "${common[@]}" -DserviceCiInventory=true serviceCiNativePreflight
        ;;
    *) exit 2 ;;
esac
