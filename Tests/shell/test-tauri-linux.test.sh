#!/usr/bin/env bash
# scripts/test-tauri-linux.sh up to its docker run, with a fake docker and a fake uname first on PATH (no image, no pack, no
# Xcode): the architecture (ARCH: --platform and the -amd64 volumes only when it is not the host's), the pack (XLESS_XCODE_PIN,
# from a directory store), and the overlay and Mac reference (XLESS_TAURI_OVERLAY, relative to the repository;
# XLESS_TAURI_REFERENCE, absolute or relative to the repository, mounted read-only at /ref), each checked before docker runs.
# The fake uname is never Darwin, so the Mac-only asset-catalog step (swift build, assetutil) stays off on a Mac too.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
unset ARCH XLESS_XCODE_PIN XLESS_TAURI_OVERLAY XLESS_TAURI_REFERENCE   # the caller's shell may export them; each case sets its own

mkdir -p "$t/bin" "$t/home" "$t/elsewhere"
# uname -m: $FAKE_MACHINE; uname: Linux.
cat > "$t/bin/uname" <<'EOF'
#!/bin/sh
if [ "${1:-}" = -m ]; then echo "$FAKE_MACHINE"; else echo Linux; fi
EOF
# docker: no context but the default one (so no --context); run: its words one per line in $FAKE_DIR/argv, its stdin in
# $FAKE_DIR/stdin; anything else fails (volume ls is not reached: XLESS_XCODES is set).
cat > "$t/bin/docker" <<'EOF'
#!/bin/sh
case "$1" in
  context) echo default ;;
  run) printf '%s\n' "$@" >> "$FAKE_DIR/argv"; cat >> "$FAKE_DIR/stdin" ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$t/bin/uname" "$t/bin/docker"
# A pack store with both Xcodes for both architectures.
V="$(sed -n 's/^XCODE_VERSION=//p' "$repo/versions.env")"
for v in "$V" 26.2; do
  for a in arm64 amd64; do mkdir -p "$t/store/$v-0TEST-$a"; echo '{}' > "$t/store/$v-0TEST-$a/pack.json"; done
done

# tt MACHINE [script args...]: runs scripts/test-tauri-linux.sh from $t/elsewhere with the fakes first on PATH,
# HOME=$t/home, XLESS_XCODES=$t/store, XLESS_IMAGE=fake-image, DOCKER_CONTEXT/DOCKER_HOST/XLESS_TESTFLIGHT_ENV empty; callers
# prefix ARCH=…, XLESS_XCODE_PIN=…, XLESS_TAURI_OVERLAY=…, XLESS_TAURI_REFERENCE=… (unset above, whatever the caller's
# shell exports). Sets $code and $out (stdout+stderr);
# $t/argv and $t/stdin are removed first, so a refused run leaves neither.
tt() {
  local machine="$1"; shift
  rm -f "$t/argv" "$t/stdin"; code=0
  out="$(cd "$t/elsewhere" && PATH="$t/bin:$PATH" FAKE_MACHINE="$machine" FAKE_DIR="$t" HOME="$t/home" XLESS_XCODES="$t/store" \
    XLESS_IMAGE=fake-image DOCKER_CONTEXT="" DOCKER_HOST="" XLESS_TESTFLIGHT_ENV="" "$repo/scripts/test-tauri-linux.sh" "$@" 2>&1)" || code=$?
}
has() { grep -qxF -- "$1" "$t/argv" || fail "docker run has no '$1': $(cat "$t/argv")"; }
refused() {   # EXPECTED-MESSAGE: exit 2 with that message alone, and no docker run
  [[ "$code" == 2 ]] || fail "expected exit 2, got $code: $out"
  [[ "$out" == "$1" ]] || fail "expected '$1', got '$out'"
  [[ ! -e "$t/argv" ]] || fail "docker ran: $(cat "$t/argv")"
}
pack() { echo "type=bind,src=$t/store/$1,dst=/xcodes/$1,readonly"; }

# ARCH foreign to the host (amd64 on an arm64 host): --platform, and the -amd64 work and Rust volumes and pack.
ARCH=amd64 tt aarch64
[[ "$code" == 0 ]] || fail "ARCH=amd64 on arm64: exit $code: $out"
has --platform; has linux/amd64
has xless-work-amd64:/cache/work; has xless-rustup-amd64:/cache/rustup; has xless-cargo-amd64:/cache/cargo
has "$(pack "$V-0TEST-amd64")"; has fake-image; has PLATFORM=ios; has XLESS_BUILD_NUMBER=1.0.0.2026010101

# The native x86_64 host (#16, #21), without ARCH and with ARCH=amd64 (the host's): the host's volumes, no suffix. Without
# ARCH, no --platform; with it, --platform names the host's own architecture (harmless).
for a in "" amd64; do
  ARCH="$a" tt x86_64
  [[ "$code" == 0 ]] || fail "ARCH='$a' on x86_64: exit $code: $out"
  has xless-work:/cache/work; has xless-rustup:/cache/rustup; has xless-cargo:/cache/cargo; has "$(pack "$V-0TEST-amd64")"
  if [[ -z "$a" ]]; then ! grep -qx -- --platform "$t/argv" || fail "no ARCH on x86_64 passed --platform: $(cat "$t/argv")"
  else has --platform; has linux/amd64; fi
done
ARCH=x86_64 tt x86_64
refused "test-tauri-linux: ARCH must be arm64 or amd64"

tt x86_64 --platform macos
[[ "$code" == 0 ]] || fail "--platform macos: exit $code: $out"
has PLATFORM=macos; has XLESS_BUILD_NUMBER=1.0.0.202601010000

# Defaults: the example overlay and the 27.0 reference, the reference mounted at /ref; the in-container script reads them from
# there and names no path of the reference of its own.
tt x86_64
[[ "$code" == 0 ]] || fail "defaults: exit $code: $out"
has "$repo:/repo:ro"; has "$repo/samples/HelloTauri/reference:/ref:ro"
has OVERLAY=samples/HelloTauri/xless.overlay.example.yml; has "REFHOST=$repo/samples/HelloTauri/reference"
# shellcheck disable=SC2016   # the in-container script's own words
grep -qxF 'o=/repo/$OVERLAY' "$t/stdin" || fail "the container's overlay is not /repo/\$OVERLAY: $(cat "$t/stdin")"
grep -qxF 'r=/ref' "$t/stdin" || fail "the container's reference is not /ref"
! grep -qF samples/HelloTauri/reference "$t/stdin" || fail "the container names the default reference: $(grep -F samples/HelloTauri/reference "$t/stdin")"

# The 26.2 run: that overlay, that pack, that reference (absolute), iOS and macOS.
mkdir -p "$t/ref26/macos"
echo '{}' > "$t/ref26/reference.json"; : > "$t/ref26/allowed-gaps.txt"
echo '{}' > "$t/ref26/macos/reference.json"; : > "$t/ref26/macos/allowed-gaps.txt"; echo '{}' > "$t/ref26/macos/dmg.json"
for p in ios macos; do
  XLESS_XCODE_PIN=26.2 XLESS_TAURI_OVERLAY=samples/HelloTauri/xless.overlay-26.2.yml XLESS_TAURI_REFERENCE="$t/ref26" tt x86_64 --platform "$p"
  [[ "$code" == 0 ]] || fail "26.2 $p: exit $code: $out"
  has OVERLAY=samples/HelloTauri/xless.overlay-26.2.yml; has "$t/ref26:/ref:ro"; has "REFHOST=$t/ref26"
  has "$(pack 26.2-0TEST-amd64)"; has "PLATFORM=$p"
done

# A relative reference is the repository's, from any directory, and is mounted by its absolute path (a relative -v would be
# a named volume).
XLESS_TAURI_REFERENCE=samples/HelloTauri/reference tt x86_64
[[ "$code" == 0 ]] || fail "relative reference: exit $code: $out"
has "$repo/samples/HelloTauri/reference:/ref:ro"

# Refused before docker runs: no overlay, no reference directory, a reference without its reviewed allowed-gaps.txt (a fresh
# make tauri-reference writes none), a reference without its macOS half.
XLESS_TAURI_OVERLAY=samples/HelloTauri/nope.yml tt x86_64
refused "test-tauri-linux: no overlay $repo/samples/HelloTauri/nope.yml"
XLESS_TAURI_REFERENCE="$t/none" tt x86_64
refused "test-tauri-linux: no reference directory $t/none"
XLESS_TAURI_REFERENCE=samples/none tt x86_64
refused "test-tauri-linux: no reference directory $repo/samples/none"
mkdir -p "$t/fresh/macos"; echo '{}' > "$t/fresh/reference.json"; echo '{}' > "$t/fresh/macos/reference.json"
XLESS_TAURI_REFERENCE="$t/fresh" tt x86_64
refused "test-tauri-linux: no allowed-gaps.txt in $t/fresh; copy samples/HelloTauri/reference/allowed-gaps.txt there and review it against the new reference (docs/research/parity-known-gaps.md)"
XLESS_TAURI_REFERENCE="$t/fresh" tt x86_64 --platform macos
refused "test-tauri-linux: no allowed-gaps.txt in $t/fresh/macos; copy samples/HelloTauri/reference/macos/allowed-gaps.txt there and review it against the new reference (docs/research/parity-known-gaps.md)"
rm "$t/ref26/macos/dmg.json"
XLESS_TAURI_REFERENCE="$t/ref26" tt x86_64 --platform macos
refused "test-tauri-linux: no dmg.json in $t/ref26/macos"
rm -r "$t/ref26/macos"
XLESS_TAURI_REFERENCE="$t/ref26" tt x86_64 --platform macos
refused "test-tauri-linux: no reference.json in $t/ref26/macos"
XLESS_TAURI_REFERENCE="$t/ref26" tt x86_64   # the iOS half alone is enough for iOS
[[ "$code" == 0 ]] || fail "iOS-only reference: exit $code: $out"

# Every reference path the script uses is the one it chose: no line but the default names the 27.0 reference (the Mac-only
# asset step, which cannot run here, included).
n="$(grep -v '^[[:space:]]*#' "$repo/scripts/test-tauri-linux.sh" | grep -c 'samples/HelloTauri/reference' || true)"
[[ "$n" == 1 ]] || fail "scripts/test-tauri-linux.sh names samples/HelloTauri/reference on $n code lines, not only its default"

echo "PASS test-tauri-linux"
