#!/usr/bin/env bash
# scripts/test-rn-linux.sh's Mac reference (XLESS_RN_REFERENCE) up to its docker runs, with a fake docker and a fake uname
# first on PATH (no image, no pack, no Xcode): absolute, or relative to the repository from any directory, and mounted
# read-only at /ref by its absolute path (docker -v takes a relative path as the name of a volume); one without reference.json
# is refused before docker runs. The fake uname is never Darwin, so the Mac-only steps (assetutil, the simulator) stay off.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

mkdir -p "$t/bin" "$t/home" "$t/elsewhere"
cat > "$t/bin/uname" <<'IN'
#!/bin/sh
if [ "${1:-}" = -m ]; then echo x86_64; else echo Linux; fi
IN
# docker: no context but the default one; run: its words one per line, appended to $FAKE_DIR/argv (the script runs it several times).
cat > "$t/bin/docker" <<'IN'
#!/bin/sh
case "$1" in
  context) echo default ;;
  run) printf '%s\n' "$@" >> "$FAKE_DIR/argv"; cat > /dev/null ;;
  *) exit 1 ;;
esac
IN
chmod +x "$t/bin/uname" "$t/bin/docker"
V="$(sed -n 's/^XCODE_VERSION=//p' "$repo/versions.env")"
mkdir -p "$t/store/$V-0TEST-amd64"; echo '{}' > "$t/store/$V-0TEST-amd64/pack.json"

# rn [XLESS_RN_REFERENCE]: runs scripts/test-rn-linux.sh from $t/elsewhere with the fakes; sets $code and $out (stdout+stderr).
rn() {
  rm -f "$t/argv"; code=0
  out="$(cd "$t/elsewhere" && PATH="$t/bin:$PATH" FAKE_DIR="$t" HOME="$t/home" XLESS_XCODES="$t/store" XLESS_IMAGE=fake-image \
    DOCKER_CONTEXT="" DOCKER_HOST="" XLESS_TESTFLIGHT_ENV="" ARCH="" XLESS_XCODE_PIN="" XLESS_RN_OVERLAY="" XLESS_RN_TEST_VOLUME="" \
    XLESS_RN_REFERENCE="${1:-}" "$repo/scripts/test-rn-linux.sh" 2>&1)" || code=$?
}
mounts() {   # REFDIR: the runs that compare mount it, read-only, at /ref, and nothing else there
  [[ "$code" == 0 ]] || fail "exit $code: $out"
  grep -qxF -- "$1:/ref:ro" "$t/argv" || fail "no run mounts $1 at /ref: $(cat "$t/argv")"
  ! grep -v -xF -- "$1:/ref:ro" "$t/argv" | grep -q ':/ref:ro$' || fail "a run mounts another reference: $(grep ':/ref:ro$' "$t/argv")"
}

rn; mounts "$repo/samples/HelloRN/reference"
rn samples/HelloRN/reference; mounts "$repo/samples/HelloRN/reference"
mkdir -p "$t/ref26"; echo '{}' > "$t/ref26/reference.json"
rn "$t/ref26"; mounts "$t/ref26"
rn samples/none
[[ "$code" == 2 && "$out" == "test-rn-linux: no reference.json in $repo/samples/none" ]] || fail "missing reference: exit $code: $out"
[[ ! -e "$t/argv" ]] || fail "docker ran: $(cat "$t/argv")"

echo "PASS test-rn-linux"
