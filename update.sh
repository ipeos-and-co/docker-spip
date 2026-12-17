#!/bin/bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
source ./versions.conf

fail() {
  echo >&2 "ERROR: $*"
  exit 1
}

declare -A targetPackages=() targetDigests=()
plan=false
if (( $# > 0 )); then
  [[ $# == 2 && "$1" == --plan ]] || fail 'Usage: update.sh [--plan FILE]'
  plan=true
  while read -r branch package digest extra; do
    [[ "$branch" =~ ^[0-9]+\.[0-9]+$ && -z "$extra" ]] || fail 'Invalid plan row.'
    [[ -n "${spipPackages[$branch]:-}" && -z "${targetPackages[$branch]:-}" ]] \
      || fail "Unknown or duplicate branch: $branch"
    pattern="^${branch//./\\.}\\.(0|[1-9][0-9]*)$"
    [[ "$package" =~ $pattern && "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] \
      || fail "Invalid target for SPIP $branch."
    current="${spipPackages[$branch]}"
    (( ${package##*.} >= ${current##*.} )) || fail "Refusing downgrade of SPIP $branch."
    targetPackages[$branch]="$package"
    targetDigests[$branch]="$digest"
  done < "$2"
  (( ${#targetPackages[@]} > 0 )) || fail 'Empty update plan.'
fi

tmpZip=''
trap 'if [[ -n "$tmpZip" ]]; then rm -f "$tmpZip"; fi' EXIT

for spipVersion in "${spipVersions[@]}"; do
  if $plan && [[ -z "${targetPackages[$spipVersion]:-}" ]]; then
    continue
  fi
  mkdir -p "./${spipVersion}"

  spipPackage="${targetPackages[$spipVersion]:-${spipPackages[$spipVersion]}}"
  phpVersion="${phpVersions[$spipVersion]}"
  osVersion="${osVersions[$spipVersion]}"
  spipCliVersion="${spipCliVersions[$spipVersion]}"

  # Epingle l'image de base par empreinte : le tag est une reference mutable.
  baseRef="php:${phpVersion}-apache-${osVersion}"
  if $plan; then
    baseDigest="${targetDigests[$spipVersion]}"
  else
    echo "Resolving digest of ${baseRef}..."
    manifest="$(docker buildx imagetools inspect "${baseRef}")" \
      || fail "Unable to inspect ${baseRef}."
    baseDigest="$(awk '$1 == "Digest:" && !seen++ { print $2 }' <<< "$manifest")"
  fi
  [[ "${baseDigest}" =~ ^sha256:[0-9a-f]{64}$ ]] \
    || fail "Unable to resolve digest of ${baseRef}."
  baseImage="${baseRef}@${baseDigest}"
  echo "Base image: ${baseImage}"

  # Idem pour spip-cli : le Dockerfile verifie apres clonage qu'il obtient ce commit.
  echo "Resolving commit of spip-cli ${spipCliVersion}..."
  # Sur un tag annote, `refs/tags/X` designe l'objet-tag et `refs/tags/X^{}` le commit :
  # c'est le second que `git rev-parse HEAD` renvoie dans le clone.
  spipCliCommit="$(git ls-remote https://git.spip.net/spip-contrib-outils/spip-cli.git \
    "refs/tags/${spipCliVersion}^{}" "refs/tags/${spipCliVersion}" \
    | awk '$2 ~ /\^\{\}$/ { peeled = $1 } $2 !~ /\^\{\}$/ { plain = $1 } \
           END { print (peeled != "" ? peeled : plain) }')"
  if [[ ! "${spipCliCommit}" =~ ^[0-9a-f]{40}$ ]]; then
    echo >&2 "ERROR: unable to resolve tag ${spipCliVersion} of spip-cli (got '${spipCliCommit}')."
    exit 1
  fi
  echo "spip-cli ${spipCliVersion} -> ${spipCliCommit}"

  # Compute the sha256 of the official SPIP archive (SPIP publishes no checksum)
  # so the generated Dockerfile can verify its download
  echo "Fetching spip-v${spipPackage}.zip to compute its sha256..."
  tmpZip="$(mktemp)"
  curl -fsSL -o "${tmpZip}" "https://files.spip.net/spip/archives/spip-v${spipPackage}.zip"
  spipSha256="$(sha256sum "${tmpZip}" | cut -d ' ' -f 1)"
  rm -f "${tmpZip}"
  tmpZip=''

  (
    set -x

    sed -r \
      -e 's!%%BASE_IMAGE%%!'"${baseImage}"'!g' \
      -e 's!%%PHP_VERSION%%!'"${phpVersion}"'!g' \
      -e 's!%%OS_VERSION%%!'"${osVersion}"'!g' \
      -e 's!%%SPIP_VERSION%%!'"${spipVersion}"'!g' \
      -e 's!%%SPIP_PACKAGE%%!'"${spipPackage}"'!g' \
      -e 's!%%SPIP_SHA256%%!'"${spipSha256}"'!g' \
      -e 's!%%SPIP_CLI_VERSION%%!'"${spipCliVersion}"'!g' \
      -e 's!%%SPIP_CLI_COMMIT%%!'"${spipCliCommit}"'!g' \
      "Dockerfile.tpl" > "./${spipVersion}/Dockerfile"

    cp -a ./docker-entrypoint.sh "./${spipVersion}/docker-entrypoint.sh"
    chmod +x "./${spipVersion}/docker-entrypoint.sh"
    cp -a ./spip-hardening.conf "./${spipVersion}/spip-hardening.conf"

    # Keep the README supported-tags line in sync with the package version
    sed -i -E 's!'"${spipVersion//./\\.}"'\.[0-9]+!'"${spipPackage}"'!g' README.md
    if [[ "$spipPackage" != "${spipPackages[$spipVersion]}" ]]; then
      sed -i -E "/^declare -A spipPackages=/,/^\)/ s!^([[:space:]]*\[${spipVersion//./\\.}\]=').*(')\$!\\1${spipPackage}\\2!" versions.conf
    fi
  )
done
