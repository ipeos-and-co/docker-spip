#!/bin/bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
source ./versions.conf

fail() {
  echo >&2 "ERROR: $*"
  exit 1
}

apply=false
case "${1:-}" in
  '') ;;
  --apply) apply=true ;;
  *) fail 'Usage: detect_version.sh [--apply]' ;;
esac
(( $# <= 1 )) || fail 'Usage: detect_version.sh [--apply]'

for tool in curl jq docker awk; do
  command -v "$tool" >/dev/null || fail "$tool is required."
done

# Stable releases only; pre-releases are maintained separately.
releases=$(curl -fsSL --retry 3 --connect-timeout 10 --max-time 60 \
  https://www.spip.net/releases.json) \
  || fail 'Unable to retrieve SPIP releases.'

update=0
declare -A packages=()
for branch in "${spipVersions[@]}"; do
  current="${spipPackages[$branch]}"
  ref="php:${phpVersions[$branch]}-apache-${osVersions[$branch]}"
  pattern="^${branch//./\\.}\\.(0|[1-9][0-9]*)$"
  [[ "$current" =~ $pattern ]] || fail "Invalid configured SPIP version: $current"

  latest=$(jq -er --arg branch "$branch" \
    '[.[] | select(.branch == $branch) | .last_version_release] | if length == 1 then .[0] | strings else error("Missing or duplicate branch") end' \
    <<< "$releases") || fail "Unable to determine SPIP $branch release."
  [[ "$latest" =~ $pattern ]] || fail "Invalid stable SPIP version: $latest"

  # Compare patch numbers numerically, not lexicographically.
  if (( ${latest##*.} < ${current##*.} )); then
    fail "SPIP release metadata is older than configured version ($latest < $current)."
  fi

  base=$(awk '$1 == "FROM" { print $2; exit }' "$branch/Dockerfile") \
    || fail "Unable to read $branch/Dockerfile."
  [[ "$base" == "$ref@"* ]] || fail "Unexpected or unpinned base image: $base"
  current_digest=${base#*@}
  [[ "$current_digest" =~ ^sha256:[0-9a-f]{64}$ ]] || fail "Invalid local digest: $current_digest"

  # Compare the top-level manifest digest, not a platform-specific digest.
  manifest=$(docker buildx imagetools inspect "$ref") || fail "Unable to inspect $ref."
  latest_digest=$(awk '$1 == "Digest:" && !seen++ { print $2 }' <<< "$manifest")
  [[ "$latest_digest" =~ ^sha256:[0-9a-f]{64}$ ]] || fail "Invalid remote digest for $ref."

  printf 'SPIP %s: %s -> %s\n' "$branch" "$current" "$latest"
  printf 'PHP %s: %s -> %s\n' "$ref" "$current_digest" "$latest_digest"
  if [[ "$current" != "$latest" || "$current_digest" != "$latest_digest" ]]; then
    update=10
    printf 'Dependency update available for SPIP branch %s\n' "$branch"
    if [[ "$current" != "$latest" ]]; then
      packages[$branch]="$latest"
    fi
  fi
done

if (( update == 0 )); then
  echo 'No update available.'
fi
if $apply && (( update == 10 )); then
  # Restore the configured SPIP versions if generation fails.
  backup=$(mktemp)
  cp versions.conf "$backup"
  trap 'rm -f "$backup"' EXIT
  trap 'cp "$backup" versions.conf' ERR
  for branch in "${!packages[@]}"; do
    sed -i -E "/^declare -A spipPackages=/,/^\\)/ s!^([[:space:]]*\\[${branch//./\\.}\\]=').*(')\$!\\1${packages[$branch]}\\2!" versions.conf
  done
  bash ./update.sh
  trap - ERR
  exit 0
fi
exit "$update"
