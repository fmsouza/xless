#!/usr/bin/env bash
# `xless secrets …` with `secrets: { backend: secret-service }` against a real GNOME Keyring: gnome-keyring-daemon on a
# session bus of this test only (dbus-run-session), its keyring in a throwaway HOME (yours is not touched): init's test
# write, import, list, status, export, materialize and rm work on it; libsecret's secret-tool reads what xless stored and
# xless reads what secret-tool stored the way the secret-tool credential helper does (so both decrypt the session's
# secrets alike); a value larger than secret-tool's 8 KiB; unlock/lock say there is nothing to do; passwd is refused;
# a locked keyring with --no-input, or with no display, stops with exit 23; no session bus is an error that names the vault;
# `secrets migrate` moves out to a helper and back (a value it cannot carry stays) and refuses a move to the secret-tool
# helper, which keeps the same items; no vault is ever made.
#   Tests/shell/secrets-service.test.sh     (builds xless with `swift build`; XLESS_BIN=<path> uses that binary)
# Needs dbus-run-session and dbus-send (dbus), gnome-keyring-daemon (gnome-keyring) and secret-tool (libsecret-tools);
# without them it skips, unless XLESS_TEST_SECRET_SERVICE=1 (CI) makes that a failure.
set -euo pipefail
fail() { echo "FAIL: $*"; exit 1; }

if [[ -z "${XLESS_TEST_IN_BUS:-}" ]]; then
  if [[ "$(uname -s)" != Linux ]]; then
    echo "SKIP: the Secret Service backend is for Linux"
    exit 0
  fi
  for tool in dbus-run-session dbus-send gnome-keyring-daemon secret-tool; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      [[ -z "${XLESS_TEST_SECRET_SERVICE:-}" ]] || fail "$tool is not installed, and XLESS_TEST_SECRET_SERVICE is set"
      echo "SKIP: $tool is not installed (packages dbus, gnome-keyring, libsecret-tools)"
      exit 0
    fi
  done
  repo="$(cd "$(dirname "$0")/../.." && pwd)"
  x="${XLESS_BIN:-}"
  if [[ -z "$x" ]]; then
    (cd "$repo" && swift build --product xless -q)
    x="$(cd "$repo" && swift build --show-bin-path)/xless"
  fi
  t=$(mktemp -d)
  trap 'rm -rf "$t"' EXIT
  mkdir -p "$t/home/.config/xless" "$t/run"
  chmod 700 "$t/run" "$t/home"
  # The bus, the keyring and everything they start see this test's HOME and runtime directory only.
  code=0
  env -i PATH="/usr/bin:/bin:/usr/sbin:/sbin" HOME="$t/home" XDG_RUNTIME_DIR="$t/run" LANG=C.UTF-8 \
    XLESS_TEST_IN_BUS=1 XLESS_BIN="$x" XLESS_REPO="$repo" T="$t" dbus-run-session -- bash "$0" || code=$?
  [[ $code == 0 ]] || fail "inside the test's session bus (exit $code)"
  echo "PASS: secrets-service"
  exit 0
fi

# Inside the session bus.
t="$T"
x="$XLESS_BIN"
# The keyring's password: random, of this test only. --unlock makes the login keyring with it (the default collection).
password="$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
printf '%s' "$password" | gnome-keyring-daemon --unlock --components=secrets --daemonize >/dev/null
owner() { dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.secrets 2>/dev/null | grep -q 'boolean true'; }
for _ in $(seq 1 50); do owner && break; sleep 0.2; done
owner || fail "gnome-keyring-daemon did not take org.freedesktop.secrets"
# Stopped with the bus: dbus-run-session ends when this script does, and the daemon leaves with its bus.

config="$t/home/.config/xless/config.yml"
printf 'team: ABCDE12345\nsecrets:\n  backend: secret-service\n' > "$config"
ok() { [[ $code == 0 ]] || fail "$1: exit $code: $(cat "$t/err")"; }
refused() { [[ $code != 0 ]] || fail "$1: it succeeded"; grep -q -- "$2" "$t/err" || fail "$1: $(cat "$t/err")"; }
says() { grep -q -- "$2" "$t/${3:-out}" || fail "$1: $(cat "$t/${3:-out}")"; }
run() { # ARGS…: stdout → $t/out, stderr → $t/err, exit code → $code; no display, so the keyring cannot ask anything
  code=0
  timeout 120 env -i HOME="$t/home" PATH="/usr/bin:/bin" XDG_RUNTIME_DIR="$t/run" DBUS_SESSION_BUS_ADDRESS="$DBUS_SESSION_BUS_ADDRESS" \
    "$x" "$@" >"$t/out" 2>"$t/err" </dev/null || code=$?
}
no_vault() { [[ ! -e "$t/home/.local/share/xless/vault/secrets.vault" ]] || fail "a vault was created"; }

run secrets list; ok "empty list"; says "empty list" "empty"
run secrets init; ok init; says init "a test entry was stored, read back and removed"
[[ -z "$(secret-tool search --all application xless 2>/dev/null)" ]] || fail "init left its test entry in the keyring"

printf -- '-----BEGIN PRIVATE KEY-----\nnot a real key\n-----END PRIVATE KEY-----\n' > "$t/dist.pem"
printf 'hunter2 "quoted" \\ back\n' > "$t/password"
head -c 20000 /dev/urandom > "$t/big"   # more than secret-tool's 8 KiB, and binary
run secrets import XLESS_DIST_KEY@ABCDE12345 --file "$t/dist.pem" --team-id ABCDE12345 --kind generic; ok "import key"
run secrets import XLESS_DEMO_PASSWORD --file "$t/password" --remember 5m; ok "import password"
says "import --remember" "remember is for the encrypted vault" err
run secrets import XLESS_WEBHOOK_SECRET --file "$t/big"; ok "import a large binary value"
no_vault
[[ -f "$t/home/.local/share/xless/vault/lock" ]] || fail "writes did not take the writers' lock"
run secrets import XLESS_DEMO_PASSWORD --file "$t/password"; refused "a second import" "already has an entry XLESS_DEMO_PASSWORD"

# What xless stored, libsecret reads (it decrypted xless's session, and the item has the helper's attributes and label).
secret-tool lookup application xless xless-name XLESS_DEMO_PASSWORD > "$t/looked-up" || fail "secret-tool does not find xless's item"
cmp -s "$t/password" "$t/looked-up" || fail "secret-tool reads another value than xless stored"
secret-tool search --all application xless xless-name XLESS_DEMO_PASSWORD > "$t/item" 2>&1
grep -q '^label = xless XLESS_DEMO_PASSWORD {.*"kind":"password"}$' "$t/item" || fail "the item's label: $(cat "$t/item")"
if grep -q '^attribute\.' "$t/item" && grep '^attribute\.' "$t/item" | grep -qv 'attribute.application = xless\|attribute.xless-name = XLESS_DEMO_PASSWORD'; then
  fail "the item has other attributes: $(cat "$t/item")"
fi

# What the secret-tool credential helper stores (as `secret-tool store` does), xless reads as it is.
printf 'from the helper\n' | secret-tool store --label='xless XLESS_HELPER_PASSWORD {"kind":"password"}' application xless xless-name XLESS_HELPER_PASSWORD
run secrets list; ok list
says list "^XLESS_DIST_KEY@ABCDE12345 *generic *ABCDE12345"
says list "^XLESS_DEMO_PASSWORD *password"
says list "^XLESS_HELPER_PASSWORD *password"
if grep -q hunter2 "$t/out"; then fail "list printed a value"; fi
run secrets export XLESS_HELPER_PASSWORD --out "$t/helper-exported"; ok "export the helper's entry"
[[ "$(cat "$t/helper-exported")" == "from the helper" ]] || fail "the helper's entry reads as: $(cat "$t/helper-exported")"

run secrets status; ok status; says status "the Secret Service's default collection"; says status "Entries:  4"
run auth status; ok "auth status"; says "auth status" "the Secret Service's default collection"

run secrets export XLESS_DEMO_PASSWORD --out "$t/exported"; ok export
cmp -s "$t/password" "$t/exported" || fail "the exported password differs"
run secrets export XLESS_WEBHOOK_SECRET --out "$t/big-exported"; ok "export the large value"
cmp -s "$t/big" "$t/big-exported" || fail "the large value differs"
run secrets materialize --team ABCDE12345 --allow-disk sign=XLESS_DIST_KEY; ok materialize
cmp -s "$t/dist.pem" "$(head -1 "$t/out")/sign/XLESS_DIST_KEY" || fail "the materialized key differs"

run secrets unlock --remember 5m; ok unlock; says unlock "nothing to do"
run secrets lock; ok lock; says lock "nothing to do"
run unlock; ok "xless unlock"; says "xless unlock" "nothing to do"
run secrets passwd; refused passwd "is for the encrypted vault"

run secrets rm XLESS_DEMO_PASSWORD --yes; ok rm
run secrets list; ok "list after rm"
if grep -q XLESS_DEMO_PASSWORD "$t/out"; then fail "rm left the entry: $(cat "$t/out")"; fi
[[ -z "$(secret-tool search --all application xless xless-name XLESS_DEMO_PASSWORD 2>/dev/null)" ]] || fail "rm left the item in the keyring"

# `xless secrets migrate` with the keyring on either side (helpers on PATH: the shipped secret-tool one, and one that keeps
# its credentials in files).
mkdir -p "$t/bin"; chmod 755 "$t/bin"
install -m 755 "$XLESS_REPO/scripts/credential-helpers/xless-credential-secret-tool" "$t/bin/"
cat > "$t/bin/xless-credential-files" <<'H'
#!/bin/sh
d="$HOME/creds"; mkdir -p "$d"
key() { printf '%s' "$1" | tr -c 'A-Za-z0-9._@-' '_'; }
case "$1" in
store) json=$(cat); url=$(printf '%s' "$json" | sed -n 's/^{"ServerURL":"\([^"]*\)".*/\1/p'); printf '%s' "$json" > "$d/$(key "$url")" ;;
get) url=$(cat); f="$d/$(key "$url")"; if [ -f "$f" ]; then cat "$f"; else echo "credentials not found in native keychain"; exit 1; fi ;;
erase) url=$(cat); rm -f "$d/$(key "$url")" ;;
list) printf '{'; sep=''
  for f in "$d"/*; do
    [ -f "$f" ] || continue
    url=$(sed -n 's/^{"ServerURL":"\([^"]*\)".*/\1/p' "$f"); user=$(sed -n 's/.*"Username":"\(.*\)","Secret":".*/\1/p' "$f")
    printf '%s"%s":"%s"' "$sep" "$url" "$user"; sep=','
  done; printf '}' ;;
esac
H
chmod 755 "$t/bin/xless-credential-files"
migrate() { code=0; timeout 120 env -i HOME="$t/home" PATH="$t/bin:/usr/bin:/bin" XDG_RUNTIME_DIR="$t/run" DBUS_SESSION_BUS_ADDRESS="$DBUS_SESSION_BUS_ADDRESS" \
  "$x" secrets migrate --no-input "$@" >"$t/out" 2>"$t/err" </dev/null || code=$?; }
# The secret-tool helper keeps the same items: a move between the two is refused, and nothing is lost.
migrate --to helper:secret-tool --move
refused "a move between two names of one keyring" "are the same store"
[[ "$(secret-tool search --all application xless 2>/dev/null | grep -ac '^label = ')" == 3 ]] || fail "the refused move changed the keyring: $(secret-tool search --all application xless 2>/dev/null | grep -a "^label")"
# To the file helper: the large binary value stays in the keyring (a helper carries text only), the rest moves.
migrate --to helper:files --move
refused "a move that leaves the binary value" "XLESS_WEBHOOK_SECRET"
says "the move" "copied XLESS_DIST_KEY@ABCDE12345"
[[ "$(secret-tool search --all application xless 2>/dev/null | grep -a '^label = ')" == "label = xless XLESS_WEBHOOK_SECRET "* ]] || fail "the keyring after the move: $(secret-tool search --all application xless 2>/dev/null | grep -a "^label")"
# And back into the keyring: every entry as it was.
migrate --from helper:files --to secret-service --move; ok "the move back into the keyring"
[[ -z "$(ls -A "$t/home/creds")" ]] || fail "the file helper still holds: $(ls -A "$t/home/creds")"
run secrets list; ok "list after the moves"
says "list after the moves" "^XLESS_DIST_KEY@ABCDE12345 *generic *ABCDE12345"
says "list after the moves" "^XLESS_HELPER_PASSWORD *password"
run secrets export XLESS_DIST_KEY@ABCDE12345 --out "$t/moved"; ok "export the moved key"
cmp -s "$t/dist.pem" "$t/moved" || fail "the key moved back and forth differs"
no_vault

# A locked keyring: the keyring's window is not asked for with --no-input, nor without a display; exit 23 either way.
login="$(dbus-send --session --print-reply --dest=org.freedesktop.secrets /org/freedesktop/secrets org.freedesktop.Secret.Service.ReadAlias string:default | sed -n 's/.*object path "\(.*\)"/\1/p')"
[[ -n "$login" && "$login" != / ]] || fail "no default collection"
dbus-send --session --print-reply --dest=org.freedesktop.secrets /org/freedesktop/secrets org.freedesktop.Secret.Service.Lock "array:objpath:$login" >/dev/null
run --no-input secrets list; [[ $code == 23 ]] || fail "a locked keyring with --no-input: exit $code: $(cat "$t/err")"
says "a locked keyring with --no-input" "no-input" err
run secrets export XLESS_DIST_KEY@ABCDE12345 --out "$t/locked"; [[ $code == 23 ]] || fail "a locked keyring with no display: exit $code: $(cat "$t/err")"
says "a locked keyring with no display" "no display" err
[[ ! -e "$t/locked" ]] || fail "something was exported from a locked keyring"

# No session bus: an error that says so and names the vault; never another store.
code=0
timeout 60 env -i HOME="$t/home" PATH="/usr/bin:/bin" "$x" secrets list >"$t/out" 2>"$t/err" </dev/null || code=$?
refused "no session bus" "no session bus"
says "no session bus" "backend: vault" err
code=0
timeout 60 env -i HOME="$t/home" PATH="/usr/bin:/bin" DBUS_SESSION_BUS_ADDRESS="unix:path=$t/run/nothing-here" "$x" secrets list >"$t/out" 2>"$t/err" </dev/null || code=$?
refused "a bus address with nothing there" "cannot reach the Secret Service"
no_vault
