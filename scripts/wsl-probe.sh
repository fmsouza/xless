#!/bin/sh
# Probes a WSL distribution for what docs/research/wsl-builds.md asks before a build started by Windows may sign (#200). Run inside the
# distribution, as the user builds run as (scripts/wsl-probe.ps1 starts it so, with this file on standard input). Needs no root.
#   wsl-probe.sh facts                what xless run --started-by-windows checks (WSLBuildCheck), by grep and test
#   wsl-probe.sh drives-over-vsock    whether this user can reach Windows over vsock, and whether anything there answers 9P
#   wsl-probe.sh tty [file]           whether /dev/tty can be opened, with stdin and stdout as they are (the line to file, if given)
#   wsl-probe.sh crash <limit>        ulimit -c <limit>, then a process that crashes: Windows' side looks for its dump
# One line per result: RESULT <id> <settled|not-settled|unknown> <detail>. "settled" is the answer that lets a build sign. Exit 0,
# or 2 when misused.
# WSL_PROBE_ROOT: where the system's files are (tests; owners are then compared with its own). WSL_PROBE_UID and WSL_PROBE_GROUPS:
# instead of id's (tests).
set -u
LC_ALL=C
export LC_ALL
root="${WSL_PROBE_ROOT:-}"

usage() { echo "usage: wsl-probe.sh facts | drives-over-vsock | tty [file] | crash <limit>" >&2; exit 2; }
result() { printf 'RESULT %s %s %s\n' "$1" "$2" "$3"; }

is_wsl() { grep -qi microsoft "$root/proc/sys/kernel/osrelease" 2>/dev/null; }

# owner and mode of a path, no link followed: "<uid> <mode string>", or nothing (numbers and letters of ls -n alone, as install.sh reads)
# shellcheck disable=SC2012
node() { ls -ldn "$1" 2>/dev/null | awk 'NR == 1 { print $3, $1 }'; }
# Whether a path is root's (the fixture's owner's, under WSL_PROBE_ROOT), no link, and writable by its owner alone.
held() {
  owner=$(node "$root/") ; owner=${owner%% *}
  [ -e "$1" ] && [ ! -L "$1" ] || return 1
  info=$(node "$1")
  [ -n "$info" ] && [ "${info%% *}" = "$owner" ] || return 1
  case "${info#* }" in ?????w*|????????w*) return 1 ;; esac
  return 0
}

# What /etc/wsl.conf says of <section> <key>, as xless reads it (WSLConf): lines end at LF or CR, # starts a comment, blanks around are
# trimmed, section and key without ASCII case; a line ending in \ makes the whole file unreadable. One value per line; "UNREADABLE".
conf_values() {
  tr '\r' '\n' < "$root/etc/wsl.conf" | awk -v want_section="[$1]" -v want_key="$2" '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    { line = $0; i = index(line, "#"); if (i) line = substr(line, 1, i - 1); line = trim(line)
      if (line ~ /\\$/) { bad = 1; exit }
      if (substr(line, 1, 1) == "[") { section = tolower(line); next }
      i = index(line, "="); if (!i) next
      key = tolower(trim(substr(line, 1, i - 1))); value = trim(substr(line, i + 1))
      if (section == tolower(want_section) && key == tolower(want_key)) found[++n] = value }
    END { if (bad) { print "UNREADABLE"; exit } for (j = 1; j <= n; j++) print found[j] }'
}
# Said, and every time as false.
conf_false() {
  values=$(conf_values "$1" "$2") || return 1
  [ -n "$values" ] || return 1
  printf '%s\n' "$values" | awk '{ v = tolower($0); if (v != "false" && v != "0" && v != "\"false\"" && v != "\"0\"") bad = 1 } END { exit bad }'
}

facts() {
  ids="conf conf-owner interop mounts gpu admin"
  if ! is_wsl; then
    for id in $ids; do result "$id" unknown "not-wsl"; done
    return 0
  fi
  if [ ! -r "$root/etc/wsl.conf" ]; then result conf unknown "/etc/wsl.conf cannot be read"
  else
    unmet=""
    for setting in interop.enabled interop.appendWindowsPath automount.enabled automount.mountFsTab gpu.enabled; do
      conf_false "${setting%%.*}" "${setting#*.}" || unmet="$unmet, [${setting%%.*}] ${setting#*.}=false"
    done
    [ "$(conf_values user default)" = xless ] || unmet="$unmet, [user] default=xless"
    if [ -z "$unmet" ]; then result conf settled "every setting is said for certain"; else result conf not-settled "unmet: ${unmet#, }"; fi
  fi
  open=""
  for path in / /etc /etc/wsl.conf; do held "$root$path" || open="$open $path"; done
  if [ -z "$open" ]; then result conf-owner settled "root's alone"; else result conf-owner not-settled "not root's alone:$open"; fi
  # interop: a socket in /run/WSL other than WSL's first process's, or that one where the file does not turn it off (WindowsReach)
  run="$root/run/WSL"
  if [ ! -e "$run" ]; then result interop settled "no /run/WSL"
  elif [ ! -d "$run" ] || [ ! -r "$run" ] || [ ! -x "$run" ]; then result interop unknown "/run/WSL cannot be read"
  else
    first=1_interop
    [ -L "$run/1_interop" ] && first=$(basename "$(readlink "$run/1_interop")")
    others="" own=0
    for socket in "$run"/*; do
      [ -S "$socket" ] || continue
      if [ "$(basename "$socket")" = "$first" ]; then own=1; else others="$others $(basename "$socket")"; fi
    done
    if [ -n "$others" ]; then result interop not-settled "sessions:$others"
    elif [ "$own" = 1 ] && ! conf_false interop enabled; then result interop not-settled "on: /etc/wsl.conf does not turn it off"
    else result interop settled "off"; fi
  fi
  if [ ! -r "$root/proc/self/mountinfo" ]; then result mounts unknown "/proc/self/mountinfo cannot be read"
  else
    windows=$(awk '{ for (i = 7; i <= NF; i++) if ($i == "-") { if ($(i + 1) == "9p" || $(i + 1) == "virtiofs" || $(i + 1) == "drvfs") print $5; break } }' "$root/proc/self/mountinfo" \
      | sed 's/\\040/ /g; s/\\011/	/g; s/\\134/\\/g' | tr '\n' ',' | sed 's/,$//; s/,/, /g')
    if [ -z "$windows" ]; then result mounts settled "none of Windows"; else result mounts not-settled "Windows' files at: $windows"; fi
  fi
  if [ -e "$root/dev/dxg" ]; then result gpu not-settled "/dev/dxg is there"; else result gpu settled "no /dev/dxg"; fi
  uid="${WSL_PROBE_UID:-$(id -u)}"
  groups=" ${WSL_PROBE_GROUPS:-$(id -Gn)} "
  why=""
  [ "$uid" = 0 ] && why="$why, runs as root"
  for group in sudo admin wheel; do case "$groups" in *" $group "*) why="$why, in $group" ;; esac; done
  for path in /usr/bin/sudo /bin/sudo /usr/sbin/sudo; do [ -e "$root$path" ] && why="$why, $path"; done
  if [ -z "$why" ]; then result admin settled "cannot become root"; else result admin not-settled "${why#, }"; fi
}

# Whether this user can make a vsock socket, what vsock connections and listeners ss shows, and whether anything at the host (CID 2)
# accepts a connection on those ports or 50000-50010, and answers 9P's Tversion there.
vsock() {
  if ! is_wsl; then result drives-over-vsock unknown "not-wsl"; return 0; fi
  command -v python3 >/dev/null 2>&1 || { result drives-over-vsock unknown "no python3"; return 0; }
  ports=""
  if command -v ss >/dev/null 2>&1; then
    ports=$(ss -H -a --vsock 2>/dev/null | awk '{ for (i = 5; i <= 6; i++) { n = split($i, a, ":"); if (n == 2 && a[2] ~ /^[0-9]+$/) print a[2] } }' | sort -u | tr '\n' ' ')
    shown=$(ss -H -a --vsock 2>/dev/null | wc -l | tr -d ' ')
  else shown="no-ss"; fi
  python3 - "$shown" "$ports" <<'PY'
import socket, struct, sys
shown, ports = sys.argv[1], sorted({int(p) for p in sys.argv[2].split()} | set(range(50000, 50011)))
def say(state, detail): print("RESULT drives-over-vsock %s %s" % (state, detail))
try:
    socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM).close()
except (AttributeError, OSError) as error:
    say("settled", "no vsock socket for this user: %s" % (getattr(error, "strerror", None) or error))
    sys.exit(0)
accepted, answered = [], []
version = b"9P2000.L"
tversion = struct.pack("<IBHIH", 4 + 1 + 2 + 4 + 2 + len(version), 100, 0xFFFF, 8192, len(version)) + version
for port in ports:
    s = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM)
    s.settimeout(2)
    try:
        s.connect((2, port))
    except OSError:
        s.close()
        continue
    accepted.append(port)
    try:
        s.sendall(tversion)
        reply = s.recv(64)
        if len(reply) >= 7 and reply[4] == 101:
            answered.append(port)
    except OSError:
        pass
    s.close()
if answered:
    say("not-settled", "9P answered on port %s (ss: %s lines)" % (",".join(map(str, answered)), shown))
elif accepted:
    say("unknown", "accepted on port %s, no 9P answer (ss: %s lines)" % (",".join(map(str, accepted)), shown))
else:
    say("settled", "a socket, but nothing accepted on %d ports (ss: %s lines)" % (len(ports), shown))
PY
}

tty_probe() {
  if [ -t 0 ]; then stdin='tty'; else stdin='not-tty'; fi
  if [ -t 1 ]; then stdout='tty'; else stdout='not-tty'; fi
  if (exec 3</dev/tty) 2>/dev/null; then devtty=opens; else devtty=refused; fi
  name=$(tty 2>/dev/null) || name="none"
  case "$devtty" in
    refused) state=settled ;;
    *) state=not-settled ;;
  esac
  line=$(result tty-with-piped-stdin "$state" "stdin=$stdin stdout=$stdout /dev/tty=$devtty tty=$name")
  if [ -n "${1:-}" ]; then printf '%s\n' "$line" > "$1"; else printf '%s\n' "$line"; fi
}

crash() {
  limit="$1"
  case "$limit" in unlimited|[0-9]|[0-9]*[0-9]) ;; *) usage ;; esac
  case "$limit" in *[!0-9]*) [ "$limit" = unlimited ] || usage ;; esac
  # (not POSIX, but every sh of a distribution has it: dash, bash, busybox)
  # shellcheck disable=SC3045
  ulimit -c "$limit" 2>/dev/null || { result crash-dump unknown "ulimit -c $limit refused"; return 0; }
  at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  sh -c 'kill -SEGV $$' 2>/dev/null
  code=$?
  result crash-dump unknown "crashed at $at with core limit $limit (exit $code): Windows' side looks for a new dump"
}

[ "$#" -ge 1 ] || usage
case "$1" in
  facts) [ "$#" = 1 ] || usage; facts ;;
  drives-over-vsock) [ "$#" = 1 ] || usage; vsock ;;
  tty) [ "$#" -le 2 ] || usage; tty_probe "${2:-}" ;;
  crash) [ "$#" = 2 ] || usage; crash "$2" ;;
  *) usage ;;
esac
exit 0
