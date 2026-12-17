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
status=0
bash detect_version.sh --plan > plan || status=$?
[[ "$status" == 10 && "$(cat plan)" == "4.4 $RELEASE $DIGEST" ]]
DOCKER_FAIL=1 bash update.sh --plan plan > "$tmp/log" 2>&1 || { cat "$tmp/log"; exit 1; }
source versions.conf
[[ "${spipPackages[4.4]}" == "$RELEASE" ]]
grep -Fq "FROM php:8.4-apache-trixie@$DIGEST" 4.4/Dockerfile
echo 'PASS: detected version and digest applied without resolving PHP again'
bash detect_version.sh --plan > plan
[[ ! -s plan ]]
echo 'PASS: subsequent detection is unchanged'
cp 4.4/Dockerfile "$tmp/before"
printf '4.4 %s invalid\n' "$RELEASE" > plan
if bash update.sh --plan plan; then exit 1; fi
cmp 4.4/Dockerfile "$tmp/before"
printf '4.4 %s %s\n' "$current" "$DIGEST" > plan
if bash update.sh --plan plan; then exit 1; fi
cmp 4.4/Dockerfile "$tmp/before"
echo 'PASS: invalid plan and downgrade rejected'
if DOCKER_FAIL=1 bash update.sh; then exit 1; fi
cmp 4.4/Dockerfile "$tmp/before"
echo 'PASS: manual digest failure does not unpin image'
bash update.sh > "$tmp/log" 2>&1 || { cat "$tmp/log"; exit 1; }
echo 'PASS: manual update still works'
