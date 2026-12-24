#!/usr/bin/env bats

INPUTS=(INPUT_JAVA_VERSION INPUT_ALF_LICENCE_S3_PATH INPUT_PYTHON_VERSION INPUT_DTAS_VERSION INPUT_TAS_TESTS
        INPUT_CMIS_SEARCH_TESTS INPUT_SEARCH_API_TESTS INPUT_MTLS_TESTS INPUT_DISTRIBUTION_ZIP_JAVA_VERSIONS
        INPUT_PIPELINE_JAVA_VERSIONS)
SETTINGS=(java-version alf-licence-s3-path python-version dtas-version tas-tests cmis-search-tests search-api-tests
          mtls-tests distribution-zip-java-versions pipeline-java-versions)

setup() {
    CI_DIR="$( cd "$( dirname "$BATS_TEST_FILENAME" )/.." >/dev/null 2>&1 && pwd )"
    RESOLVE="$CI_DIR/resolve-ci-config.sh"

    export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/github_output"
    : > "$GITHUB_OUTPUT"
    unset "${INPUTS[@]}" CI_LOGIC_REF CODE_REF
}

# helper: CI as master runs it (its own ci.yml, same ref as the code)
as_master() {
    export CI_LOGIC_REF="Alfresco/acs-packaging/.github/workflows/ci.yml@refs/heads/master"
    export CODE_REF="refs/heads/master"
}

# helper: CI as a release branch runs it (master's ci.yml for the release branch's code)
as_release() {
    export CI_LOGIC_REF="Alfresco/acs-packaging/.github/workflows/ci.yml@refs/heads/master"
    export CODE_REF="refs/heads/release/26.3"
}

# helper: the scalar settings a release branch's caller must pass
release_scalars() {
    export INPUT_JAVA_VERSION="17"
    export INPUT_ALF_LICENCE_S3_PATH="s3://acs-license/acs/alf23-allenabled.lic"
    export INPUT_PYTHON_VERSION="3.8.12"
    export INPUT_DTAS_VERSION="v1.5.5"
}

get_output() {
    grep "^$1=" "$GITHUB_OUTPUT" | cut -d= -f2-
}

query() {
    get_output "$1" | jq -r "$2"
}

# helper: a scratch git repository on the given branch, holding a copy of .github/ci and a placeholder ci.yml
make_repo() {
    REPO="$BATS_TEST_TMPDIR/repo"
    mkdir -p "$REPO/.github/workflows"
    cp -r "$CI_DIR" "$REPO/.github/ci"
    echo "name: placeholder for master's full workflow" > "$REPO/.github/workflows/ci.yml"
    git init -q -b "$1" "$REPO"
}

# --- resolve-ci-config.sh ---------------------------------------------------------------------------

@test "no inputs: master's defaults from defaults.yml" {
    run bash "$RESOLVE"

    [ "$status" -eq 0 ]
    [ "$(get_output java-version)" = "21" ]
    [ "$(get_output alf-licence-s3-path)" = "s3://acs-license/acs/alf27-allenabled.lic" ]
    [ "$(get_output python-version)" = "3.12.16" ]
    [ "$(get_output dtas-version)" = "v1.7.5" ]
    [ "$(query tas-tests 'length')" = "14" ]
    [ "$(query tas-tests 'any(.[]; .testSuite == "SCIM")')" = "true" ]
    [ "$(query cmis-search-tests '[.[].db] | join(",")')" = "postgres,mysql,mariadb,mariadb,mssql,oracle,oracle-26ai" ]
    [ "$(query cmis-search-tests '[.[] | select(.db == "mariadb") | ."mariadb-tag"] | join(",")')" = "11.8,12.3" ]
    [ "$(query search-api-tests 'length')" = "14" ]
    [ "$(query search-api-tests '[.[]."db-type" | select(startswith("oracle"))] | join(",")')" = "oracle,oracle-26ai" ]
    [ "$(query search-api-tests '[.[] | select(."db-type" == "mariadb") | ."mariadb-tag"] | join(",")')" = "11.8,12.3,11.8,12.3" ]
    [ "$(query mtls-tests 'length')" = "4" ]
    [ "$(get_output distribution-zip-java-versions)" = '["21","25"]' ]
    [ "$(get_output pipeline-java-versions)" = '["DEFAULT","25"]' ]
}

@test "inputs replace the defaults (a release branch's settings)" {
    release_scalars
    export INPUT_TAS_TESTS='
- { testSuite: CMIS (BROWSER binding), pom-dir: tests/tas-cmis, profiles: "all-tas-tests,run-cmis-browser", compose-file: docker-compose-cmis-tests.yml, deploy-timeout: 60 }
- { testSuite: Email, pom-dir: tests/tas-email, profiles: all-tas-tests, compose-file: docker-compose-email-tests.yml, deploy-timeout: 30 }'
    export INPUT_CMIS_SEARCH_TESTS='[{ testSuite: Oracle 19.3.0-ee, db: oracle }]'
    export INPUT_MTLS_TESTS='- { testSuite: Transform Service Mutal TLS, pom-dir: tests/tas-mtls, profiles: run-mtls, compose-file: docker-compose-mtls.yml, disabledHostnameVerification: false, deploy-timeout: 10 }'
    export INPUT_DISTRIBUTION_ZIP_JAVA_VERSIONS="[17, 21]"

    run bash "$RESOLVE"

    [ "$status" -eq 0 ]
    [ "$(get_output java-version)" = "17" ]
    [ "$(get_output dtas-version)" = "v1.5.5" ]
    [ "$(get_output python-version)" = "3.8.12" ]
    [ "$(query tas-tests '[.[].testSuite] | join(",")')" = "CMIS (BROWSER binding),Email" ]
    [ "$(get_output cmis-search-tests)" = '[{"testSuite":"Oracle 19.3.0-ee","db":"oracle"}]' ]
    [ "$(query mtls-tests '.[0].profiles')" = "run-mtls" ]
    # Unquoted JDKs are accepted: matrix values are strings either way
    [ "$(get_output distribution-zip-java-versions)" = '["17","21"]' ]
}

@test "[] means none" {
    export INPUT_MTLS_TESTS="[]"
    export INPUT_PIPELINE_JAVA_VERSIONS="[]"

    run bash "$RESOLVE"

    [ "$status" -eq 0 ]
    [ "$(get_output mtls-tests)" = "[]" ]
    [ "$(get_output pipeline-java-versions)" = "[]" ]
}

@test "a DTAS version that is not a tag like v1.7.5 is rejected" {
    export INPUT_DTAS_VERSION="1.7.5"

    run bash "$RESOLVE"

    [ "$status" -ne 0 ]
    [[ "$output" == *"dtas-version"* ]]
}

@test "an unknown CMIS search DB is rejected" {
    export INPUT_CMIS_SEARCH_TESTS='- { testSuite: DB2, db: db2 }'

    run bash "$RESOLVE"

    [ "$status" -ne 0 ]
    [[ "$output" == *"postgres, mysql, mariadb, mssql, oracle or oracle-26ai"* ]]
    [ ! -s "$GITHUB_OUTPUT" ]
}

@test "every CMIS search DB the resolver accepts has a compose file and properties in ci.yml" {
    local workflow="$CI_DIR/../workflows/ci.yml" db
    for db in postgres mysql mariadb mssql oracle oracle-26ai; do
        export INPUT_CMIS_SEARCH_TESTS="- { testSuite: x, db: ${db} }"
        run bash "$RESOLVE"
        [ "$status" -eq 0 ]
        grep -Eq "^ +${db}\) compose=docker-compose-[a-z0-9-]+\.yml; props=\"\\$\{[A-Z0-9_]+_PROPERTIES\}\" ;;" "$workflow"
    done
}

@test "an unquoted mariadb-tag is rejected (YAML would turn 11.10 into 11.1)" {
    export INPUT_CMIS_SEARCH_TESTS='- { testSuite: MariaDB 11.10, db: mariadb, mariadb-tag: 11.10 }'

    run bash "$RESOLVE"

    [ "$status" -ne 0 ]
    [[ "$output" == *"mariadb-tag"* ]]
}

@test "a search API mariadb-tag must be a quoted version" {
    export INPUT_SEARCH_API_TESTS='- { testSuite: Elasticsearch MariaDB, profiles: "all-tas-tests,elastic", search-engine-type: elasticsearch, db-type: mariadb, mariadb-tag: "latest; rm -rf /" }'

    run bash "$RESOLVE"

    [ "$status" -ne 0 ]
    [[ "$output" == *"mariadb-tag"* ]]
}

@test "scalar inputs are used exactly as written (3.10 stays 3.10)" {
    export INPUT_PYTHON_VERSION="3.10"
    export INPUT_JAVA_VERSION=" 17 "

    run bash "$RESOLVE"

    [ "$status" -eq 0 ]
    [ "$(get_output python-version)" = "3.10" ]
    [ "$(get_output java-version)" = "17" ]
}

@test "a TAS entry without compose-file is rejected" {
    export INPUT_TAS_TESTS='- { testSuite: Email, pom-dir: tests/tas-email, profiles: all-tas-tests, deploy-timeout: 30 }'

    run bash "$RESOLVE"

    [ "$status" -ne 0 ]
    [[ "$output" == *"tas-tests"* ]]
}

@test "a TAS entry with a deploy-timeout that is not a number is rejected" {
    export INPUT_TAS_TESTS='- { testSuite: Email, pom-dir: tests/tas-email, profiles: all-tas-tests, compose-file: x.yml, deploy-timeout: "30m" }'

    run bash "$RESOLVE"

    [ "$status" -ne 0 ]
    [[ "$output" == *"deploy-timeout"* ]]
}

@test "a search API entry without search-engine-type is rejected" {
    export INPUT_SEARCH_API_TESTS='- { testSuite: Opensearch, profiles: "all-tas-tests,elastic", db-type: postgresql }'

    run bash "$RESOLVE"

    [ "$status" -ne 0 ]
    [[ "$output" == *"search-api-tests"* ]]
}

@test "an mTLS entry without disabledHostnameVerification is rejected" {
    export INPUT_MTLS_TESTS='- { testSuite: x, pom-dir: tests/tas-mtls, profiles: run-mtls, compose-file: docker-compose-mtls.yml, deploy-timeout: 10 }'

    run bash "$RESOLVE"

    [ "$status" -ne 0 ]
    [[ "$output" == *"disabledHostnameVerification"* ]]
}

@test "a java-version that is not a number is rejected" {
    export INPUT_JAVA_VERSION="latest"

    run bash "$RESOLVE"

    [ "$status" -ne 0 ]
    [[ "$output" == *"java-version"* ]]
}

@test "a licence path that is not on S3 is rejected" {
    export INPUT_ALF_LICENCE_S3_PATH="/tmp/licence.lic"

    run bash "$RESOLVE"

    [ "$status" -ne 0 ]
    [[ "$output" == *"alf-licence-s3-path"* ]]
}

@test "settings that look like they hold a password are rejected" {
    export INPUT_TAS_TESTS='- { testSuite: Email, pom-dir: tests/tas-email, profiles: "all-tas-tests -Ddb.password=x", compose-file: x.yml, deploy-timeout: 30 }' # pragma: allowlist secret

    run bash "$RESOLVE"

    [ "$status" -ne 0 ]
    [[ "$output" == *"credentials"* ]]
}

# --- defaults only on master ------------------------------------------------------------------------

@test "master running its own CI uses defaults.yml" {
    as_master

    run bash "$RESOLVE"

    [ "$status" -eq 0 ]
    [ "$(query tas-tests 'length')" = "14" ]
    [ "$(get_output java-version)" = "21" ]
}

@test "a PR into master runs its own CI too (both refs are the PR merge ref)" {
    export CI_LOGIC_REF="Alfresco/acs-packaging/.github/workflows/ci.yml@refs/pull/4600/merge"
    export CODE_REF="refs/pull/4600/merge"

    run bash "$RESOLVE"

    [ "$status" -eq 0 ]
    [ "$(query search-api-tests 'length')" = "14" ]
}

@test "release branch: a list its caller does not pass means none, not master's default" {
    as_release
    release_scalars
    export INPUT_TAS_TESTS='- { testSuite: Email, pom-dir: tests/tas-email, profiles: all-tas-tests, compose-file: docker-compose-email-tests.yml, deploy-timeout: 30 }'

    run bash "$RESOLVE"

    [ "$status" -eq 0 ]
    [ "$(query tas-tests '[.[].testSuite] | join(",")')" = "Email" ]
    [ "$(get_output cmis-search-tests)" = "[]" ]
    [ "$(get_output search-api-tests)" = "[]" ]
    [ "$(get_output mtls-tests)" = "[]" ]
    [ "$(get_output distribution-zip-java-versions)" = "[]" ]
    [ "$(get_output pipeline-java-versions)" = "[]" ]
}

@test "release branch: every scalar setting is required" {
    for i in 0 1 2 3; do
        as_release
        release_scalars
        unset "${INPUTS[$i]}"
        : > "$GITHUB_OUTPUT"

        run bash "$RESOLVE"

        [ "$status" -ne 0 ]
        [[ "$output" == *"${SETTINGS[$i]} must be passed"* ]]
        [ ! -s "$GITHUB_OUTPUT" ]
    done
}

@test "release branch: a scalar setting of only spaces counts as not passed" {
    as_release
    release_scalars
    export INPUT_JAVA_VERSION=" "

    run bash "$RESOLVE"

    [ "$status" -ne 0 ]
    [[ "$output" == *"java-version must be passed"* ]]
    [ ! -s "$GITHUB_OUTPUT" ]
}

# --- setup-release-branch-ci.sh -----------------------------------------------------------------------

@test "cut script refuses to run on a branch that is not release/*" {
    make_repo "feature/something"
    cd "$REPO"

    run bash .github/ci/setup-release-branch-ci.sh

    [ "$status" -ne 0 ]
    [[ "$output" == *"release/*"* ]]
    [ "$(cat .github/workflows/ci.yml)" = "name: placeholder for master's full workflow" ]
    [ -f .github/ci/setup-release-branch-ci.sh ]
}

@test "cut script writes a caller of ci.yml@master with every setting and the secrets" {
    make_repo "release/26.3"
    cd "$REPO"

    run bash .github/ci/setup-release-branch-ci.sh

    [ "$status" -eq 0 ]
    [ "$(yq '.jobs.ci.uses' .github/workflows/ci.yml)" = "Alfresco/acs-packaging/.github/workflows/ci.yml@master" ]
    [ "$(yq '.jobs.ci.with | keys | join(",")' .github/workflows/ci.yml)" = "run-maven-cache-job,$(IFS=,; echo "${SETTINGS[*]}")" ]
    [ "$(yq '.jobs.ci.secrets' .github/workflows/ci.yml)" = "inherit" ]
    [ "$(yq '.jobs.ci.permissions."id-token"' .github/workflows/ci.yml)" = "write" ]
}

@test "cut script removes .github/ci/ so the release branch keeps no stale copy" {
    make_repo "release/26.3"
    cd "$REPO"

    run bash .github/ci/setup-release-branch-ci.sh

    [ "$status" -eq 0 ]
    [[ "${lines[-1]}" == *"removed .github/ci/"* ]]
    [ ! -e .github/ci ]
    [ -f .github/workflows/ci.yml ]
}

@test "the caller written at the cut resolves exactly like master's defaults" {
    make_repo "release/26.3"
    (cd "$REPO" && bash .github/ci/setup-release-branch-ci.sh)

    run bash "$RESOLVE"
    [ "$status" -eq 0 ]
    cp "$GITHUB_OUTPUT" "$BATS_TEST_TMPDIR/defaults_output"
    : > "$GITHUB_OUTPUT"

    as_release
    for i in "${!SETTINGS[@]}"; do
        export "${INPUTS[$i]}=$(yq ".jobs.ci.with.\"${SETTINGS[$i]}\"" "$REPO/.github/workflows/ci.yml")"
    done
    run bash "$RESOLVE"

    [ "$status" -eq 0 ]
    diff "$BATS_TEST_TMPDIR/defaults_output" "$GITHUB_OUTPUT"
}

# --- ci.yml stays in sync with the scripts ---------------------------------------------------------

@test "ci.yml declares, resolves and outputs every setting the cut script passes" {
    CI_YML="${CI_YML:-$CI_DIR/../workflows/ci.yml}"

    [ "$(yq '.on.workflow_call.inputs | keys | join(",")' "$CI_YML")" = "run-maven-cache-job,$(IFS=,; echo "${SETTINGS[*]}")" ]
    for i in "${!SETTINGS[@]}"; do
        s="${SETTINGS[$i]}"
        [ "$(yq ".jobs.ci_config.outputs.\"$s\"" "$CI_YML")" = "\${{ steps.ci-config.outputs.$s }}" ]
        [ "$(yq ".jobs.ci_config.steps[] | select(.id == \"ci-config\") | .env.${INPUTS[$i]}" "$CI_YML")" = "\${{ inputs.$s }}" ]
    done
}

@test "every job that reads a CI setting waits for ci_config" {
    CI_YML="${CI_YML:-$CI_DIR/../workflows/ci.yml}"
    local job missing=""

    missing="$(grep -E 'needs\.commit_parser\.outputs\.' "$CI_YML" | grep -v 'needs\.commit_parser\.outputs\.title' || true)"
    [ -z "$missing" ] || { echo "settings still read from commit_parser: $missing"; false; }
    for job in $(yq '.jobs | keys | .[]' "$CI_YML"); do
        if yq ".jobs.\"$job\"" "$CI_YML" | grep -q 'needs\.ci_config\.'; then
            yq -e ".jobs.\"$job\".needs | (. == \"ci_config\" or (tag == \"!!seq\" and any_c(. == \"ci_config\")))" "$CI_YML" >/dev/null \
                || missing+=" $job"
        fi
    done
    [ -z "$missing" ] || { echo "jobs missing ci_config in needs:$missing"; false; }
}

@test "the pre-commit job is skipped, not started, on a branch without a pre-commit config" {
    CI_YML="${CI_YML:-$CI_DIR/../workflows/ci.yml}"

    [ "$(yq '.jobs.ci_config.outputs.precommit' "$CI_YML")" = "\${{ steps.precommit.outputs.present }}" ]
    [[ "$(yq '.jobs.precommit.if' "$CI_YML")" == *"needs.ci_config.outputs.precommit == 'true'"* ]]
    [ "$(yq '[.jobs.precommit.steps[] | select(has("if"))] | length' "$CI_YML")" = "0" ]
}
