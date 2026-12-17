#!/bin/bash
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/project"
cp -a "$root"/{update.sh,detect_version.sh,versions.conf,Dockerfile.tpl,README.md,docker-entrypoint.sh,spip-hardening.conf,4.4} "$tmp/project/"
export DIGEST="sha256:$(printf '%064d' 2)"
cat > "$tmp/bin/docker" <<'MOCK'
#!/bin/bash
[[ "${DOCKER_FAIL:-0}" == 0 ]] || exit 1
printf 'Digest: %s\n' "$DIGEST"
MOCK
cat > "$tmp/bin/git" <<'MOCK'
#!/bin/bash
printf '%040d\trefs/tags/2.0.1\n' 1
MOCK
cat > "$tmp/bin/curl" <<'MOCK'
#!/bin/bash
if [[ "$*" == *releases.json* ]]; then
  printf '[{"branch":"4.4","last_version_release":"%s"}]\n' "$RELEASE"
else
  [[ "${FAIL_ARCHIVE:-0}" == 0 ]] || exit 22
  while [[ "$1" != -o ]]; do shift; done
  printf 'archive fixture' > "$2"
fi
MOCK
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH"
cd "$tmp/project"
source versions.conf
current=${spipPackages[4.4]}
export RELEASE="4.4.$(( ${current##*.} + 1 ))"
old_digest=$(awk '$1 == "FROM" { sub(/^.*@/, "", $2); print $2; exit }' 4.4/Dockerfile)
cp versions.conf "$tmp/config-before"
cp 4.4/Dockerfile "$tmp/before"
# Detection alone must not modify the repository.
status=0
bash detect_version.sh || status=$?
[[ "$status" == 10 ]]
cmp versions.conf "$tmp/config-before"
cmp 4.4/Dockerfile "$tmp/before"
echo 'PASS: detection alone is read-only'
# Simulate a failure in update.sh after detection succeeds.
export FAIL_ARCHIVE=1
if bash detect_version.sh --apply > "$tmp/log" 2>&1; then exit 1; fi
unset FAIL_ARCHIVE
cmp versions.conf "$tmp/config-before"
cmp 4.4/Dockerfile "$tmp/before"
echo 'PASS: failed update restores configured SPIP version'
# SPIP-only update.
export DIGEST="$old_digest"
bash detect_version.sh --apply > "$tmp/log" 2>&1 || { cat "$tmp/log"; exit 1; }
source versions.conf
[[ "${spipPackages[4.4]}" == "$RELEASE" ]]
grep -Fq "FROM php:8.4-apache-trixie@$DIGEST" 4.4/Dockerfile
echo 'PASS: SPIP-only update'
# PHP-only update.
export DIGEST="sha256:$(printf '%064d' 2)"
cp versions.conf "$tmp/config-before"
bash detect_version.sh --apply > "$tmp/log" 2>&1 || { cat "$tmp/log"; exit 1; }
cmp versions.conf "$tmp/config-before"
grep -Fq "FROM php:8.4-apache-trixie@$DIGEST" 4.4/Dockerfile
echo 'PASS: PHP-only update'
# Both dependencies unchanged: no generation (archive mock would fail).
FAIL_ARCHIVE=1 bash detect_version.sh --apply
echo 'PASS: no update skips generation'
cp 4.4/Dockerfile "$tmp/before"
if DOCKER_FAIL=1 bash update.sh; then exit 1; fi
cmp 4.4/Dockerfile "$tmp/before"
echo 'PASS: manual digest failure does not unpin image'
bash update.sh > "$tmp/log" 2>&1 || { cat "$tmp/log"; exit 1; }
echo 'PASS: manual update still works'
