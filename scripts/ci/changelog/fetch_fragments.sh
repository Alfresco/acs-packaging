#!/usr/bin/env bash
# Usage: fetch_fragments.sh <repository> <ref> <destination>
# Checks out only changelog.d/ of Alfresco/<repository> at <ref> (a branch or tag) into <destination>.
set -euo pipefail

REPOSITORY="${1:?repository name required}"
REF="${2:?branch or tag required}"
DESTINATION="${3:?destination directory required}"

if ! git ls-remote --exit-code "https://${AUTH:-}github.com/Alfresco/${REPOSITORY}.git" "refs/heads/${REF}" "refs/tags/${REF}" >/dev/null; then
  echo "ERROR: ${REPOSITORY} has no branch or tag named '${REF}'" >&2
  exit 1
fi

git -c advice.detachedHead=false clone --quiet --depth 1 --branch "${REF}" --filter=blob:none --sparse \
  "https://${AUTH:-}github.com/Alfresco/${REPOSITORY}.git" "${DESTINATION}"
git -C "${DESTINATION}" sparse-checkout set changelog.d

echo "${REPOSITORY}@${REF} ($(git -C "${DESTINATION}" rev-parse --short HEAD)): $(find "${DESTINATION}/changelog.d" -name '*.md' ! -name README.md 2>/dev/null | wc -l | tr -d ' ') fragment(s)"
