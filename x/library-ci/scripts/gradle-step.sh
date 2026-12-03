#!/usr/bin/env bash
set -euo pipefail

workspace=${LIBRARY_CI_WORKSPACE:-/tmp/library-ci}
cd "$workspace/source"
export GRADLE_USER_HOME="${LIBRARY_CI_GRADLE_HOME:-$workspace/gradle-home}"
version_args=()
while IFS= read -r argument; do
    version_args+=("$argument")
done < "$workspace/gradle.args"
policy="$PWD/gradle/library-ci"
init="$PWD/gradle/library-ci.init.gradle"
quality=${LIBRARY_QUALITY_STRICT:-false}
minimum=${LIBRARY_COVERAGE_MINIMUM:-}
if [[ "$minimum" == report ]]; then minimum=""; fi
if [[ -n "$minimum" && ! "$minimum" =~ ^(0(\.[0-9]+)?|1(\.0+)?)$ ]]; then
    echo "Coverage minimum must be a fraction between 0 and 1." >&2
    exit 1
fi
gradle=(bash ./gradlew --console=plain --no-daemon --no-configuration-cache "${version_args[@]}")
checks=("-I" "$init" "-DlibraryCiPolicyDir=$policy" "-DlibraryCiQualityStrict=$quality")
mkdir -p "$workspace/reports"
case "$1" in
    inventory)
        "${gradle[@]}" "${checks[@]}" cyclonedxBom
        cp build/reports/cyclonedx/bom.json "$workspace/reports/sca.json"
        if [[ -d ardent-plugin ]]; then
            "${gradle[@]}" -p ardent-plugin "${checks[@]}" cyclonedxBom
            cp ardent-plugin/build/reports/cyclonedx/bom.json "$workspace/reports/sca-plugin.json"
        fi
        ;;
    check)
        main_result=0
        plugin_result=0
        "${gradle[@]}" "${checks[@]}" "-DlibraryCiCoverageMinimum=$minimum" --continue libraryCiCheck || main_result=$?
        if [[ -d ardent-plugin ]]; then
            "${gradle[@]}" -p ardent-plugin "${checks[@]}" --continue libraryCiCheck || plugin_result=$?
        fi
        while IFS= read -r -d '' report; do
            relative=${report#./}
            mkdir -p "$workspace/reports/java/$(dirname "$relative")"
            cp "$report" "$workspace/reports/java/$relative"
        done < <(find . -type f \( -path '*/build/reports/checkstyle/*' -o -path '*/build/reports/pmd/*' \
            -o -path '*/build/reports/spotbugs/*' -o -path '*/build/reports/jacoco/*' \
            -o -path '*/build/test-results/*/TEST-*.xml' \) -print0)
        (( main_result == 0 && plugin_result == 0 ))
        ;;
    build)
        staging="$workspace/staged-maven"
        mkdir "$staging"
        "${gradle[@]}" "-PlibraryCiStagingDirectory=$staging" \
            "-PlibraryCiObfuscate=${LIBRARY_OBFUSCATE:-false}" \
            publishAllPublicationsToLibraryCiStagingRepository
        if [[ -d "$policy/consumer" ]]; then
            cp -R "$policy/consumer" "$workspace/consumer"
            for module in sharedlib ardent-web; do
                "${gradle[@]}" -p "$workspace/consumer" "-PconsumerRepository=$staging" \
                    "-PconsumerSource=$PWD" "-PconsumerModule=$module" check
                mkdir -p "$workspace/reports/consumer/$module"
                cp -R "$workspace/consumer/build/test-results" "$workspace/reports/consumer/$module/"
            done
        fi
        ;;
    *) exit 2 ;;
esac
