#!/usr/bin/env bash
# Resolves the settings for .github/workflows/ci.yml (ACS-13099). A workflow_call input always wins. What an empty
# input means depends on who runs the CI:
# - master (or a branch based on it) running its own ci.yml: master's default from defaults.yml (next to this script);
# - a release branch running master's ci.yml: "none" for a list, so a suite added on master after the branch was cut
#   stays off there until the branch's own caller lists it. The scalar settings have no "none" and are required.
# Release branches run master's copy of this script, because ci.yml checks it out at job.workflow_sha.
#
# Reads:  INPUT_<SETTING> for each setting in defaults.yml (YAML or JSON; [] means "none"),
#         CI_LOGIC_REF (job.workflow_ref, e.g. owner/repo/.github/workflows/ci.yml@refs/heads/master), CODE_REF (github.ref)
# Writes: name=value lines to $GITHUB_OUTPUT (and the log)
set -euo pipefail

defaults="$(dirname "${BASH_SOURCE[0]}")/defaults.yml"
fail() { echo "::error title=Invalid CI configuration::$1"; exit 1; }

# The CI logic comes from the same ref as the code when a branch runs its own ci.yml (on a PR both are
# refs/pull/<n>/merge). A release branch calls ci.yml@master, so the two differ. Without the refs (local runs), act as master.
if [[ -z "${CI_LOGIC_REF:-}" || "${CI_LOGIC_REF}" == *"@${CODE_REF:-}" ]]; then
  use_defaults=true
  echo "Running this branch's own CI: settings that are not passed use defaults.yml"
else
  use_defaults=false
  echo "Running ${CI_LOGIC_REF##*@}'s CI for ${CODE_REF:-}: lists that are not passed mean none"
fi

# The input as compact JSON; when it is empty, the default for that key on master and [] (none) on a release branch
resolve() {
  local input="$1" key="$2"
  if [[ -n "${input//[[:space:]]/}" ]]; then
    yq -p=yaml -o=json -I=0 '.' <<<"${input}"
  elif [[ "${use_defaults}" == true ]]; then
    yq -o=json -I=0 ".[\"${key}\"]" "${defaults}"
  else
    echo "[]"
  fi
}

# Scalar settings have no "none", so a release branch must pass them
for setting in java-version alf-licence-s3-path python-version dtas-version; do
  input_var="INPUT_$(tr 'a-z-' 'A-Z_' <<<"${setting}")"
  value="${!input_var:-}"
  if [[ -z "${value//[[:space:]]/}" && "${use_defaults}" != true ]]; then
    fail "${setting} must be passed by a release branch's caller; it has no \"none\""
  fi
done
# Used as written: parsing "3.10" as YAML would turn it into 3.1
scalar() {
  local value="${1#"${1%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  if [[ -n "${value}" ]]; then
    echo "${value}"
  else
    yq -r ".[\"$2\"]" "${defaults}"
  fi
}

java_version=$(scalar "${INPUT_JAVA_VERSION:-}" java-version)
[[ "${java_version}" =~ ^[0-9]+$ ]] || fail "java-version must be a number, for example \"21\""
licence=$(scalar "${INPUT_ALF_LICENCE_S3_PATH:-}" alf-licence-s3-path)
[[ "${licence}" == s3://* ]] || fail "alf-licence-s3-path must be an s3:// path"
python_version=$(scalar "${INPUT_PYTHON_VERSION:-}" python-version)
[[ "${python_version}" =~ ^[0-9]+(\.[0-9]+)*$ ]] || fail "python-version must be a version, for example \"3.12.16\""
dtas_version=$(scalar "${INPUT_DTAS_VERSION:-}" dtas-version)
[[ "${dtas_version}" =~ ^v[0-9]+(\.[0-9]+)*$ ]] || fail "dtas-version must be a tag, for example v1.7.5"

str='type == "string"'
num='type == "number"'
# Optional; a quoted version, as it is written into tests/environment/.env
tag='(has("mariadb-tag") | not) or (."mariadb-tag" | type == "string" and test("^[0-9]+(\\.[0-9]+)*$"))'

tas_tests=$(resolve "${INPUT_TAS_TESTS:-}" tas-tests)
jq -e "type == \"array\" and all(.[]; (.testSuite | ${str}) and (.\"pom-dir\" | ${str}) and (.profiles | ${str}) and (.\"compose-file\" | ${str}) and (.\"deploy-timeout\" | ${num}))" <<<"${tas_tests}" >/dev/null \
  || fail "tas-tests: every entry needs a testSuite, pom-dir, profiles, compose-file and a deploy-timeout in minutes"

cmis_search_tests=$(resolve "${INPUT_CMIS_SEARCH_TESTS:-}" cmis-search-tests)
jq -e "type == \"array\" and all(.[]; (.testSuite | ${str}) and (.db | IN(\"postgres\", \"mysql\", \"mariadb\", \"mssql\", \"oracle\", \"oracle-26ai\")) and (${tag}))" <<<"${cmis_search_tests}" >/dev/null \
  || fail "cmis-search-tests: every entry needs a testSuite and a db (postgres, mysql, mariadb, mssql, oracle or oracle-26ai); a mariadb-tag must be a quoted version"

search_api_tests=$(resolve "${INPUT_SEARCH_API_TESTS:-}" search-api-tests)
jq -e "type == \"array\" and all(.[]; (.testSuite | ${str}) and (.profiles | ${str}) and (.\"search-engine-type\" | ${str}) and (.\"db-type\" | ${str}) and (${tag}))" <<<"${search_api_tests}" >/dev/null \
  || fail "search-api-tests: every entry needs a testSuite, profiles, search-engine-type and db-type; a mariadb-tag must be a quoted version"

mtls_tests=$(resolve "${INPUT_MTLS_TESTS:-}" mtls-tests)
jq -e "type == \"array\" and all(.[]; (.testSuite | ${str}) and (.\"pom-dir\" | ${str}) and (.profiles | ${str}) and (.\"compose-file\" | ${str}) and (.disabledHostnameVerification | type == \"boolean\") and (.\"deploy-timeout\" | ${num}))" <<<"${mtls_tests}" >/dev/null \
  || fail "mtls-tests: every entry needs a testSuite, pom-dir, profiles, compose-file, disabledHostnameVerification (true or false) and a deploy-timeout in minutes"

# JDK lists: numbers are accepted and turned into strings, as matrix values are strings anyway
is_jdk_list='type == "array" and all(.[]; type == "string" or type == "number")'
dist_zip_jdks=$(resolve "${INPUT_DISTRIBUTION_ZIP_JAVA_VERSIONS:-}" distribution-zip-java-versions)
jq -e "${is_jdk_list}" <<<"${dist_zip_jdks}" >/dev/null || fail "distribution-zip-java-versions must be a list of JDK versions"
dist_zip_jdks=$(jq -c 'map(tostring)' <<<"${dist_zip_jdks}")
pipeline_jdks=$(resolve "${INPUT_PIPELINE_JAVA_VERSIONS:-}" pipeline-java-versions)
jq -e "${is_jdk_list}" <<<"${pipeline_jdks}" >/dev/null || fail "pipeline-java-versions must be a list of JDK versions"
pipeline_jdks=$(jq -c 'map(tostring)' <<<"${pipeline_jdks}")

# Job outputs must not look like they hold a password, or GitHub drops them
for value in "${tas_tests}" "${cmis_search_tests}" "${search_api_tests}" "${mtls_tests}"; do
  [[ "${value,,}" != *password* ]] || fail "keep credentials out of the test lists; pass them in the job step instead"
done

{
  echo "java-version=${java_version}"
  echo "alf-licence-s3-path=${licence}"
  echo "python-version=${python_version}"
  echo "dtas-version=${dtas_version}"
  echo "tas-tests=${tas_tests}"
  echo "cmis-search-tests=${cmis_search_tests}"
  echo "search-api-tests=${search_api_tests}"
  echo "mtls-tests=${mtls_tests}"
  echo "distribution-zip-java-versions=${dist_zip_jdks}"
  echo "pipeline-java-versions=${pipeline_jdks}"
} | tee -a "${GITHUB_OUTPUT:-/dev/null}"
