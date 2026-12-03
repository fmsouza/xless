#!/usr/bin/env bash
# On a Mac, `xless secrets …` with `secrets: { backend: keychain }` in config.yml, against a throwaway keychain file (made,
# unlocked and deleted here with `security`): init's test write (store, read back, remove), import, list, status, export,
# materialize and rm work on the Keychain; each entry is one generic-password item of service `xless`; unlock/lock say
# there is nothing to do; passwd is refused; `secrets migrate` moves out to a helper and back; a keychain that is not there
# is an error that names the fix; no vault is made.
#   Tests/shell/secrets-keychain.test.sh     (builds xless with `swift build`; XLESS_BIN=<path> uses that binary)
set -euo pipefail
if [[ "$(uname -s)" != Darwin ]]; then
  echo "SKIP: the macOS Keychain is on a Mac only"
  exit 0
fi
repo="$(cd "$(dirname "$0")/../.." && pwd)"
t=$(mktemp -d)
t="$(cd "$t" && pwd -P)"
kc="$t/xless-test.keychain-db"
trap 'security delete-keychain "$kc" 2>/dev/null || true; rm -rf "$t"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
x="${XLESS_BIN:-}"
if [[ -z "$x" ]]; then
  (cd "$repo" && env -u DEVELOPER_DIR swift build --product xless -q)
  x="$(cd "$repo" && env -u DEVELOPER_DIR swift build --show-bin-path)/xless"
fi

# A keychain of this test only: its password is random and never leaves this test.
password="$(openssl rand -hex 16)"
security create-keychain -p "$password" "$kc"
security set-keychain-settings "$kc"   # no automatic lock while the test runs
security unlock-keychain -p "$password" "$kc"

mkdir -p "$t/home/.config/xless" "$t/run"
chmod 700 "$t/run"
config="$t/home/.config/xless/config.yml"
printf 'team: ABCDE12345\nsecrets:\n  backend: keychain\n  keychain: %s\n' "$kc" > "$config"
ok() { [[ $code == 0 ]] || fail "$1: exit $code: $(cat "$t/err")"; }
refused() { [[ $code != 0 ]] || fail "$1: it succeeded"; grep -q -- "$2" "$t/err" || fail "$1: $(cat "$t/err")"; }
says() { grep -q -- "$2" "$t/${3:-out}" || fail "$1: $(cat "$t/${3:-out}")"; }
run() { # ARGS…: stdout → $t/out, stderr → $t/err, exit code → $code; stopped after 120 s (a window the system opened would wait)
  code=0
  perl -e 'alarm shift; exec @ARGV or die "exec: $!"' 120 \
    env -i HOME="$t/home" PATH="/usr/bin:/bin:/usr/sbin:/sbin" XDG_RUNTIME_DIR="$t/run" "$x" "$@" >"$t/out" 2>"$t/err" </dev/null || code=$?
}

run secrets list; ok "empty list"; says "empty list" "empty"
run secrets init; ok init; says init "a test entry was stored, read back and removed"
security find-generic-password -s xless "$kc" >/dev/null 2>&1 && fail "init left its test entry in the keychain"

printf -- '-----BEGIN PRIVATE KEY-----\nnot a real key\n-----END PRIVATE KEY-----\n' > "$t/dist.pem"
printf 'hunter2 "quoted" \\ back\n' > "$t/password"
run secrets import XLESS_DIST_KEY@ABCDE12345 --file "$t/dist.pem" --team-id ABCDE12345 --kind generic; ok "import key"
run secrets import XLESS_DEMO_PASSWORD --file "$t/password" --remember 5m; ok "import password"
says "import --remember" "remember is for the encrypted vault" err
# One generic-password item per entry, found by its attributes alone (no value is read, so the system asks nothing).
security find-generic-password -s xless -a XLESS_DEMO_PASSWORD "$kc" > "$t/item" 2>&1 || fail "the password is not in the keychain: $(cat "$t/item")"
grep -q '<blob>="xless XLESS_DEMO_PASSWORD"' "$t/item" || fail "the item's label: $(cat "$t/item")"
if grep -q hunter2 "$t/item"; then fail "the item's attributes hold the value"; fi
[[ ! -e "$t/home/.local/share/xless/vault/secrets.vault" ]] || fail "a vault was created"
[[ -f "$t/home/.local/share/xless/vault/lock" ]] || fail "keychain writes did not take the writers' lock"
run secrets import XLESS_DEMO_PASSWORD --file "$t/password"; refused "a second import" "already has an entry XLESS_DEMO_PASSWORD"

run secrets list; ok list
says list "^XLESS_DIST_KEY@ABCDE12345 *generic *ABCDE12345"
says list "^XLESS_DEMO_PASSWORD *password"
if grep -q hunter2 "$t/out"; then fail "list printed a value"; fi
run secrets status; ok status; says status "the keychain $kc"; says status "Entries:  2"
run auth status; ok "auth status"; says "auth status" "kept in the keychain $kc"

run secrets export XLESS_DEMO_PASSWORD --out "$t/exported"; ok export
cmp -s "$t/password" "$t/exported" || fail "the exported password differs"
run secrets materialize --team ABCDE12345 --allow-disk sign=XLESS_DIST_KEY; ok materialize
cmp -s "$t/dist.pem" "$(head -1 "$t/out")/sign/XLESS_DIST_KEY" || fail "the materialized key differs"

run secrets unlock --remember 5m; ok unlock; says unlock "nothing to do"
run secrets lock; ok lock; says lock "nothing to do"
run unlock; ok "xless unlock"; says "xless unlock" "nothing to do"
run secrets passwd; refused passwd "is for the encrypted vault"

run secrets rm XLESS_DEMO_PASSWORD --yes; ok rm
run secrets list; ok "list after rm"
if grep -q XLESS_DEMO_PASSWORD "$t/out"; then fail "rm left the entry: $(cat "$t/out")"; fi
security find-generic-password -s xless -a XLESS_DEMO_PASSWORD "$kc" >/dev/null 2>&1 && fail "rm left the item in the keychain"

# `xless secrets migrate` out of the keychain (the bare name is config.yml's keychain file) to a helper that keeps its
# credentials in files, and back: the key and its IDs as they were.
mkdir -p "$t/bin"; chmod 755 "$t/bin"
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
migrate() { code=0; perl -e 'alarm shift; exec @ARGV or die "exec: $!"' 120 \
  env -i HOME="$t/home" PATH="$t/bin:/usr/bin:/bin:/usr/sbin:/sbin" XDG_RUNTIME_DIR="$t/run" "$x" secrets migrate --no-input "$@" >"$t/out" 2>"$t/err" </dev/null || code=$?; }
migrate --to helper:files --move; ok "the move out of the keychain"
says "the move out of the keychain" "copied XLESS_DIST_KEY@ABCDE12345"
security find-generic-password -s xless "$kc" >/dev/null 2>&1 && fail "the move left an item in the keychain"
migrate --from helper:files --to keychain --move; ok "the move back into the keychain"
run secrets list; ok "list after the moves"; says "list after the moves" "^XLESS_DIST_KEY@ABCDE12345 *generic *ABCDE12345"
run secrets export XLESS_DIST_KEY@ABCDE12345 --out "$t/moved"; ok "export the moved key"
cmp -s "$t/dist.pem" "$t/moved" || fail "the key moved back and forth differs"

# A keychain that is not there: an error that says so, never another store.
printf 'secrets:\n  backend: keychain\n  keychain: %s/missing.keychain-db\n' "$t" > "$config"
run secrets list; refused "a missing keychain" "is not there"
grep -q "backend: vault" "$t/err" || fail "the error does not name the vault: $(cat "$t/err")"
[[ ! -e "$t/home/.local/share/xless/vault/secrets.vault" ]] || fail "a vault was created"
echo "PASS: secrets-keychain"
