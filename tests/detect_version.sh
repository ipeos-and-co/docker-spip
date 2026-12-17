#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/project/4.4"
cp "$root/detect_version.sh" "$tmp/project/"
cat > "$tmp/project/versions.conf" <<'CONF'
declare -A spipVersions=([0]='4.4')
declare -A phpVersions=([4.4]='8.4')
declare -A osVersions=([4.4]='trixie')
declare -A spipPackages=([4.4]='4.4.9')
CONF
export OLD_DIGEST="sha256:$(printf '%064d' 1)"
export NEW_DIGEST="sha256:$(printf '%064d' 2)"
printf 'FROM php:8.4-apache-trixie@%s\n' "$OLD_DIGEST" > "$tmp/project/4.4/Dockerfile"
cat > "$tmp/bin/curl" <<'MOCK'
#!/usr/bin/env bash
[[ "$RELEASE" != error ]] || exit 22
printf '[{"branch":"4.4","last_version_release":"%s"}]\n' "$RELEASE"
MOCK
cat > "$tmp/bin/docker" <<'MOCK'
#!/usr/bin/env bash
[[ "$DIGEST" != error ]] || exit 1
printf 'Name: php:8.4-apache-trixie\nDigest: %s\n' "$DIGEST"
MOCK
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH"
check() {
  local expected=$1 status=0
  export RELEASE=$2 DIGEST=$3
  bash "$tmp/project/detect_version.sh" > "$tmp/output" 2>&1 || status=$?
  if [[ "$status" != "$expected" ]]; then
    cat "$tmp/output"
    echo >&2 "Expected $expected, got $status ($RELEASE / $DIGEST)"
    exit 1
  fi
  echo "PASS: $RELEASE / $DIGEST -> $status"
}
check 0 4.4.9 "$OLD_DIGEST"
check 10 4.4.10 "$OLD_DIGEST"
check 10 4.4.9 "$NEW_DIGEST"
check 10 4.4.10 "$NEW_DIGEST"
check 1 4.4.8 "$OLD_DIGEST"
check 1 4.4.10-rc1 "$OLD_DIGEST"
check 1 error "$OLD_DIGEST"
check 1 4.4.9 error
check 1 4.4.9 invalid
