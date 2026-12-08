#!/usr/bin/env bash
# scripts/wsl-probe.sh, the probe run inside a WSL distribution (docs/research/wsl-builds.md): its lines outside WSL, and on fixtures of
# a distribution as xless's should be and as it should not.
set -euo pipefail
export LC_ALL=C
root="$(cd "$(dirname "$0")/../.." && pwd)"
script="$root/scripts/wsl-probe.sh"
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
# every line is a RESULT line of the given state; at least one
every() { # every <state> <file>
  [ -s "$2" ] || fail "no output"
  if grep -v -E "^RESULT [a-z0-9-]+ $1( |\$)" "$2" >/dev/null; then fail "not all $1: $(cat "$2")"; fi
}
line() { grep -E "^RESULT $1 " "$2" || fail "no $1 line in: $(cat "$2")"; }

# Misused
set +e
sh "$script" nonsense >/dev/null 2>&1; [ $? -eq 2 ] || fail "an unknown section is not exit 2"
sh "$script" >/dev/null 2>&1; [ $? -eq 2 ] || fail "no section is not exit 2"
sh "$script" crash >/dev/null 2>&1; [ $? -eq 2 ] || fail "crash without a limit is not exit 2"
sh "$script" crash x1 >/dev/null 2>&1; [ $? -eq 2 ] || fail "crash x1 is not exit 2"
sh "$script" drives-over-vsock 50000,x >/dev/null 2>&1; [ $? -eq 2 ] || fail "drives-over-vsock with a port that is no number is not exit 2"
sh "$script" drives-over-vsock , >/dev/null 2>&1; [ $? -eq 2 ] || fail "drives-over-vsock with no port is not exit 2"
sh "$script" drives-over-vsock-control 1 >/dev/null 2>&1; [ $? -eq 2 ] || fail "drives-over-vsock-control with an argument is not exit 2"
set -e
{ sh "$script" nonsense 2>&1 || true; } | grep -q '^usage: ' || fail "an unknown section says no usage"

# Outside WSL (this system, unless it is WSL): every fact unknown.
if grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null; then
  echo "SKIP: this is WSL, so the part outside it is not run"
else
  sh "$script" facts > "$t/here" || fail "facts here: exit $?"
  every "unknown not-wsl" "$t/here"
fi

# A fixture of xless's distribution, as it should be. Owners are compared with the fixture's root's, so that it holds as root too.
f="$t/root"
mkdir -p "$f/proc/sys/kernel" "$f/proc/self" "$f/etc" "$f/dev" "$f/usr/bin"
chmod 755 "$f" "$f/etc" "$f/dev" "$f/usr" "$f/usr/bin"
printf '6.6.36.6-microsoft-standard-WSL2\n' > "$f/proc/sys/kernel/osrelease"
printf '[interop]\nenabled=false\nappendWindowsPath=false\n[automount]\nenabled=false\nmountFsTab=false\n[gpu]\nenabled=false\n[user]\ndefault=xless\n' > "$f/etc/wsl.conf"
chmod 644 "$f/etc/wsl.conf"
printf '87 28 8:32 / / rw,relatime - ext4 /dev/sdc rw\n22 87 0:20 / /proc rw,nosuid - proc proc rw\n' > "$f/proc/self/mountinfo"
probe() { WSL_PROBE_ROOT="$f" WSL_PROBE_UID=1000 WSL_PROBE_GROUPS="xless users" sh "$script" "$@"; }
probe facts > "$t/good" || fail "facts on the fixture: exit $?"
every settled "$t/good"
for id in conf conf-owner interop mounts gpu admin; do line "$id" "$t/good" >/dev/null; done

# Each fact that fails is said, and only it.
one() { # one <id> <what the line says>: after a change to the fixture
  probe facts > "$t/bad" || fail "facts: exit $?"
  got=$(grep -v -E '^RESULT [a-z0-9-]+ settled' "$t/bad" || true)
  case "$got" in "RESULT $1 not-settled "*"$2"*) ;; *) fail "$1: want one not-settled line with '$2', got: $got" ;; esac
  [ "$(printf '%s\n' "$got" | wc -l | tr -d ' ')" = 1 ] || fail "$1: more than one line: $got"
}
cp "$f/proc/self/mountinfo" "$t/mountinfo"
printf '83 28 0:51 / /mnt/my\\040c ro,noatime - 9p C:\\134 ro,aname=drvfs\n' >> "$f/proc/self/mountinfo"
one mounts "/mnt/my c"
cp "$t/mountinfo" "$f/proc/self/mountinfo"
printf '70 28 0:40 / /usr/lib/wsl/drivers ro - virtiofs drivers ro\n' >> "$f/proc/self/mountinfo"
one mounts /usr/lib/wsl/drivers
cp "$t/mountinfo" "$f/proc/self/mountinfo"
cp "$f/etc/wsl.conf" "$t/conf"
printf '[gpu]\nenabled=true\n' >> "$f/etc/wsl.conf"
one conf "[gpu] enabled=false"
cp "$t/conf" "$f/etc/wsl.conf"
printf '[user]\ndefault=XLESS\n' >> "$f/etc/wsl.conf"
one conf "[user] default=xless"
cp "$t/conf" "$f/etc/wsl.conf"
printf 'x=y \\\n' >> "$f/etc/wsl.conf"
one conf "[interop] enabled=false"
cp "$t/conf" "$f/etc/wsl.conf"
chmod 664 "$f/etc/wsl.conf"
one conf-owner /etc/wsl.conf
chmod 644 "$f/etc/wsl.conf"
chmod 775 "$f/etc"
one conf-owner /etc
chmod 755 "$f/etc"
: > "$f/dev/dxg"
one gpu /dev/dxg
rm "$f/dev/dxg"
: > "$f/usr/bin/sudo"
one admin /usr/bin/sudo
rm "$f/usr/bin/sudo"
WSL_PROBE_ROOT="$f" WSL_PROBE_UID=1000 WSL_PROBE_GROUPS="xless sudo" sh "$script" facts > "$t/bad"
grep -q '^RESULT admin not-settled .*sudo' "$t/bad" || fail "a user in sudo: $(cat "$t/bad")"
WSL_PROBE_ROOT="$f" WSL_PROBE_UID=0 WSL_PROBE_GROUPS="root" sh "$script" facts > "$t/bad"
grep -q '^RESULT admin not-settled .*root' "$t/bad" || fail "root: $(cat "$t/bad")"
mkdir -p "$f/run/WSL"
: > "$f/run/WSL/notasocket"
probe facts > "$t/bad"
every settled "$t/bad"
rm -rf "$f/run/WSL"
rm "$f/proc/self/mountinfo"
probe facts > "$t/bad"
grep -q '^RESULT mounts unknown ' "$t/bad" || fail "no mountinfo: $(cat "$t/bad")"
cp "$t/mountinfo" "$f/proc/self/mountinfo"

# The other sections run anywhere, and say something of the right form.
probe tty < /dev/null > "$t/tty"
line tty-with-piped-stdin "$t/tty" | grep -q 'stdin=not-tty' || fail "tty: $(cat "$t/tty")"
probe tty "$t/tty-file" < /dev/null > /dev/null
line tty-with-piped-stdin "$t/tty-file" >/dev/null
probe crash 0 > "$t/crash" 2>/dev/null
line crash-dump "$t/crash" | grep -q 'unknown' || fail "crash: $(cat "$t/crash")"
# the process that crashes is named, for Windows' side to find its dump by (wsl-crash-<time>-<pid>-<name>-<signal>.dmp)
line crash-dump "$t/crash" | grep -Eq ' process=[A-Za-z0-9_.-]+ ' || fail "crash names no process: $(cat "$t/crash")"
# drives-over-vsock: "nothing accepted" is settled only after a control said where 9P answers (wsl-builds.md#drives-over-vsock)
probe drives-over-vsock > "$t/vsock" 2>/dev/null
[ "$(wc -l < "$t/vsock" | tr -d ' ')" = 1 ] || fail "vsock: $(cat "$t/vsock")"
line drives-over-vsock "$t/vsock" >/dev/null
if grep -q '^RESULT drives-over-vsock settled ' "$t/vsock"; then
  grep -q 'no vsock socket' "$t/vsock" || fail "settled without a control: $(cat "$t/vsock")"
fi
probe drives-over-vsock 50123,50124 > "$t/vsock" 2>/dev/null
line drives-over-vsock "$t/vsock" >/dev/null
if grep -q '^RESULT drives-over-vsock settled .*nothing accepted' "$t/vsock"; then
  grep -q '50123,50124' "$t/vsock" || fail "the control's ports are not said: $(cat "$t/vsock")"
fi
! grep -q 'no control' "$t/vsock" || fail "a control was given: $(cat "$t/vsock")"
probe drives-over-vsock-control > "$t/control" 2>/dev/null
grep -Eq '^CONTROL drives-over-vsock (none|[0-9]+(,[0-9]+)*) ' "$t/control" || fail "control: $(cat "$t/control")"
[ "$(wc -l < "$t/control" | tr -d ' ')" = 1 ] || fail "control: $(cat "$t/control")"
if ! grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null; then
  sh "$script" drives-over-vsock > "$t/vsock" 2>/dev/null
  every "unknown not-wsl" "$t/vsock"
  [ "$(wc -l < "$t/vsock" | tr -d ' ')" = 1 ] || fail "vsock: $(cat "$t/vsock")"
fi
echo "PASS wsl-probe"
