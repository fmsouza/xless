#!/usr/bin/env bash
# `xless secrets backup` and `xless secrets restore` with the built xless on real terminals (pseudo-terminals): a backup of the
# vault is a new file of mode 0600 that is never written over; --list reads it without a passphrase, --check with its own
# (and refuses another); a restore into another vault brings back every entry's value, kind, IDs and dates, and into a
# credential helper all but the value it cannot carry (with an error); --dry-run writes nothing; a tampered or truncated
# backup restores nothing; --no-input is refused with exit 23; and no secret, nor the backup's passphrase, is ever in what
# xless printed, on the helper's command line or in its environment, or in any file but the stores.
#   Tests/shell/secrets-backup.test.sh   (builds xless with `swift build`; XLESS_BIN=<path> uses that binary)
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
t=$(mktemp -d /tmp/xbk.XXXXXX)
trap 'rm -rf "$t"' EXIT
x="${XLESS_BIN:-}"
if [[ -z "$x" ]]; then
  (cd "$repo" && env -u DEVELOPER_DIR swift build --product xless -q)
  x="$(cd "$repo" && env -u DEVELOPER_DIR swift build --show-bin-path)/xless"
fi

python3 -I - "$x" "$t" <<'PY'
import base64, json, os, pty, re, select, signal, stat, subprocess, sys, time

xless, t = os.path.realpath(sys.argv[1]), os.path.realpath(sys.argv[2])
PASS = "correct horse battery staple"
OTHER = "another store's passphrase"
BACKUP = "the backup's own passphrase " + os.urandom(4).hex()
PROMPTS = re.compile(rb"(passphrase[^\r\n]{0,60}: |again: |\[y/N\] )$")
keep = {k: os.environ[k] for k in ("LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH") if k in os.environ}
for d in ("home", "data", "other", "third", "config", "run", "tmp", "bin", "in", "out"):
    os.mkdir(f"{t}/{d}", 0o700)
os.chmod(t + "/bin", 0o755)
env = {**keep, "PATH": t + "/bin:/usr/bin:/bin", "HOME": t + "/home", "XDG_DATA_HOME": t + "/data", "XDG_CONFIG_HOME": t + "/config",
       "XDG_RUNTIME_DIR": t + "/run", "TMPDIR": t + "/tmp", "TERM": "dumb", "LC_ALL": "C"}
failures = 0
def check(ok, what, detail=""):
    global failures
    if not ok:
        failures += 1
        print(f"FAIL {what}\n     {detail!r}", flush=True)

def write(path, data, mode=0o600):
    with open(path, "wb") as f: f.write(data if isinstance(data, bytes) else data.encode())
    os.chmod(path, mode)

outputs = []   # everything xless printed
def on_a_terminal(args, answers=(), data="data", seconds=90):
    """xless ARGS as the foreground of a terminal of its own, with the vault in $t/DATA: (exit code, None when it waits for an
    answer nobody gives; output; how many questions)."""
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(t)
        os.execve("/bin/sh", ["sh", "-c", '"$@"; exit $?', "sh", xless, *args], {**env, "XDG_DATA_HOME": f"{t}/{data}"})
    seen, at, answers, asked, end = b"", 0, list(answers), 0, time.time() + seconds
    while True:
        ready, _, _ = select.select([fd], [], [], 0.3)
        if ready:
            try: chunk = os.read(fd, 4096)
            except OSError: chunk = b""
            if not chunk: break
            seen += chunk
            continue
        if PROMPTS.search(seen[at:]):
            asked += 1
            if not answers:
                os.kill(pid, signal.SIGKILL); os.close(fd); os.waitpid(pid, 0)
                outputs.append(seen.decode(errors="replace"))
                return None, outputs[-1], asked
            at = len(seen)
            os.write(fd, (answers.pop(0) + "\n").encode())
            continue
        if time.time() > end:
            os.kill(pid, signal.SIGKILL); os.close(fd); os.waitpid(pid, 0)
            return "timeout", seen.decode(errors="replace"), asked
    _, status = os.waitpid(pid, 0)
    os.close(fd)
    outputs.append(seen.decode(errors="replace"))
    return os.waitstatus_to_exitcode(status), outputs[-1], asked

def plain(*args, data="data"):
    r = subprocess.run([xless, *args], env={**env, "XDG_DATA_HOME": f"{t}/{data}"}, capture_output=True, text=True, stdin=subprocess.DEVNULL, cwd=t)
    outputs.append(r.stdout + r.stderr)
    return r.returncode, outputs[-1]

# The helper: each credential its `store` JSON in $HOME/creds; every run logs its arguments and its environment.
write(t + "/bin/xless-credential-files", r"""#!/bin/sh
{ printf 'ARGS %s\n' "$*"; env; } >> "$HOME/helper.log"
mkdir -p "$HOME/creds"
key() { printf '%s' "$1" | tr -c 'A-Za-z0-9._@-' '_'; }
case "$1" in
store) json=$(cat); url=$(printf '%s' "$json" | sed -n 's/^{"ServerURL":"\([^"]*\)".*/\1/p'); printf '%s' "$json" > "$HOME/creds/$(key "$url")" ;;
get) url=$(cat); f="$HOME/creds/$(key "$url")"; if [ -f "$f" ]; then cat "$f"; else echo "credentials not found in native keychain"; exit 1; fi ;;
erase) url=$(cat); rm -f "$HOME/creds/$(key "$url")" ;;
list) printf '{'; sep=''
  for f in "$HOME"/creds/*; do
    [ -f "$f" ] || continue
    url=$(sed -n 's/^{"ServerURL":"\([^"]*\)".*/\1/p' "$f"); user=$(sed -n 's/.*"Username":"\(.*\)","Secret":".*/\1/p' "$f")
    printf '%s"%s":"%s"' "$sep" "$url" "$user"; sep=','
  done; printf '}' ;;
*) exit 2 ;;
esac
""", 0o755)

# The secrets: an App Store Connect key, a signing key, a password, one past its expiry and a value that is not text.
while True: # macOS's LibreSSL writes a key that begins with a zero byte (1 of 256) too short: another one then
    subprocess.run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", t + "/in/ec.pem"], check=True, capture_output=True)
    if len(subprocess.run(["openssl", "ec", "-in", t + "/in/ec.pem", "-outform", "DER"], check=True, capture_output=True).stdout) == 121: break
subprocess.run(["openssl", "pkcs8", "-topk8", "-nocrypt", "-in", t + "/in/ec.pem", "-out", t + "/in/AuthKey_ABCDE12345.p8"], check=True, capture_output=True)
subprocess.run(["openssl", "genrsa", "-out", t + "/in/dist.pem", "2048"], check=True, capture_output=True)
note = "the note's value " + os.urandom(8).hex()
old = "an old password " + os.urandom(8).hex()
write(t + "/in/note", note)
write(t + "/in/old", old)
write(t + "/in/bin", b"\x00\xffbinary " + os.urandom(8).hex().encode())
values = {"ASC_KEY_P8@ABCDE12345": open(t + "/in/AuthKey_ABCDE12345.p8", "rb").read(), "XLESS_DIST_KEY@ABCDE12345": open(t + "/in/dist.pem", "rb").read(),
          "NOTE": note.encode(), "OLD": old.encode(), "BIN": open(t + "/in/bin", "rb").read()}
# What must never be seen outside the stores: the values that are text, a line from the middle of each key, the passphrases.
markers = [note, old, BACKUP] + [open(t + "/in/" + f).read().splitlines()[2] for f in ("AuthKey_ABCDE12345.p8", "dist.pem")]

os.mkdir(t + "/config/xless", 0o700)
write(t + "/config/xless/config.yml", "unlock: { keep: never }\n")
rc, out, _ = on_a_terminal(["secrets", "init"], [PASS, PASS])
check(rc == 0, "secrets init", out)
for args in (["ASC_KEY_P8@ABCDE12345", "--file", t + "/in/AuthKey_ABCDE12345.p8", "--issuer-id", "69a6de7e-1234-47e3-e053-5b8c7c11a4d1", "--team-id", "ABCDE12345", "--role", "ADMIN", "--expires", "2030-01-02"],
             ["XLESS_DIST_KEY@ABCDE12345", "--file", t + "/in/dist.pem", "--team-id", "ABCDE12345", "--certificate-id", "CERT1"],
             ["NOTE", "--file", t + "/in/note", "--kind", "password"], ["OLD", "--file", t + "/in/old", "--kind", "password", "--expires", "2020-01-01"],
             ["BIN", "--file", t + "/in/bin", "--kind", "generic"]):
    rc, out, _ = on_a_terminal(["secrets", "import", *args], [PASS, "n"])
    check(rc == 0, "import " + args[0], out)
_, listing = plain("secrets", "list")
def rows(text):
    """`secrets list`'s table: name → its fields."""
    return {line.split()[0]: line.split() for line in text.splitlines()[1:] if line.strip()}
check(sorted(rows(listing)) == sorted(values), "the vault has the five", listing)

def exported(name, data):
    """The value of NAME in the vault in $t/DATA."""
    path = f"{t}/tmp/out-{os.urandom(4).hex()}"
    rc, out, _ = on_a_terminal(["secrets", "export", name, "--out", path], [OTHER], data=data)
    if rc != 0: return out
    value = open(path, "rb").read()
    os.remove(path)
    return value

# ---- backup ----------------------------------------------------------------------------------------------------------------
b = t + "/out/store.xlbackup"
rc, out, asked = on_a_terminal(["secrets", "backup", "--out", b], [PASS, BACKUP, BACKUP])
check(rc == 0 and asked == 3, "a backup asks the store's passphrase, then a new one twice", (rc, asked, out))
check("backed up 5 entries" in out and "OLD: past its recorded expiry (2020-01-01)" in out, "it says what it backed up, and what is expired", out)
check("keeps alive every key Apple still accepts" in out, "it says what a backup keeps alive", out)
check(stat.S_IMODE(os.stat(b).st_mode) == 0o600, "the backup is mode 0600", oct(os.stat(b).st_mode))
archive = open(b, "rb").read()
check(json.loads(archive)["format"] == "xless-secrets-backup" and json.loads(archive)["made"]["entries"] == 5, "the backup says what it is", archive[:300])

rc, out, asked = on_a_terminal(["secrets", "backup", "--out", b], [PASS, BACKUP, BACKUP])
check(rc not in (0, None) and asked == 0 and "already exists" in out, "an existing file is refused before anything is asked", (rc, asked, out))
check(open(b, "rb").read() == archive, "and left as it was")
os.symlink(t + "/out/aim", t + "/out/link")
rc, out, asked = on_a_terminal(["secrets", "backup", "--out", t + "/out/link"], [PASS, BACKUP, BACKUP])
check(rc not in (0, None) and asked == 0 and not os.path.exists(t + "/out/aim"), "nothing is written through a link", (rc, asked, out))
rc, out, asked = on_a_terminal(["secrets", "backup", "--out", t + "/out/short"], [PASS, "short", "short"])
check(rc not in (0, None) and "shorter than 8" in out and not os.path.exists(t + "/out/short"), "a short passphrase is refused, and nothing written", (rc, out))
rc, out, asked = on_a_terminal(["secrets", "backup", "--out", t + "/out/differ"], [PASS, BACKUP, BACKUP + "x"])
check(rc not in (0, None) and "differ" in out and not os.path.exists(t + "/out/differ"), "two passphrases that differ are refused, and nothing written", (rc, out))
rc, out, asked = on_a_terminal(["secrets", "backup", "--out", t + "/out/one", "NOTE"], [PASS, BACKUP, BACKUP])
check(rc == 0 and "backed up 1 entry" in out and json.loads(open(t + "/out/one").read())["made"]["entries"] == 1, "a backup of the entries named", (rc, out))
rc, out = plain("secrets", "backup", "--out", t + "/out/new", "--no-input")
check(rc == 23 and "--no-input" in out and not os.path.exists(t + "/out/new"), "--no-input is refused with exit 23", (rc, out))

# ---- --list, --check --------------------------------------------------------------------------------------------------------
rc, out = plain("secrets", "backup", "--list", b)
check(rc == 0 and all(name in out for name in values) and "nothing checked" in out, "--list lists without a passphrase", (rc, out))
check("from vault, 5 entries" in out and "69a6de7e-1234-47e3-e053-5b8c7c11a4d1" in out, "--list shows where it came from and the IDs", out)
rc, out, asked = on_a_terminal(["secrets", "backup", "--check", b], [BACKUP])
check(rc == 0 and asked == 1 and "checked: it opens" in out and "CERT1" in out, "--check opens it with its passphrase", (rc, asked, out))
rc, out, asked = on_a_terminal(["secrets", "backup", "--check", b], [PASS, PASS, PASS])
check(rc not in (0, None) and asked == 3 and "wrong passphrase" in out, "the store's passphrase does not open it", (rc, asked, out))

# ---- restore ------------------------------------------------------------------------------------------------------------------
rc, out, asked = on_a_terminal(["secrets", "init"], [OTHER, OTHER], data="other")
check(rc == 0, "a second vault", out)
rc, out, asked = on_a_terminal(["secrets", "restore", b, "--dry-run"], [BACKUP], data="other")
check(rc == 0 and asked == 1 and "would restore NOTE (password)" in out and "nothing was written" in out, "--dry-run says what it would do", (rc, asked, out))
_, empty = plain("secrets", "list", data="other")
check(rows(empty) == {}, "--dry-run writes nothing", empty)
rc, out, asked = on_a_terminal(["secrets", "restore", b, "NOPE"], [BACKUP, OTHER], data="other")
check(rc not in (0, None) and asked == 0 and "has no entry NOPE" in out, "an unknown entry is refused before anything is asked", (rc, asked, out))
rc, out, asked = on_a_terminal(["secrets", "restore", b], [BACKUP, OTHER], data="other")
check(rc == 0 and asked == 2, "a restore asks the backup's passphrase, then the store's", (rc, asked, out))
check("5 of 5 entries are in the secret store" in out and "revoked at Apple" in out, "it says what it restored, and what a revoked key is worth", out)
_, restored = plain("secrets", "list", data="other")
check(rows(restored) == rows(listing), "the second vault lists every entry as the first (kinds, IDs, dates)", (listing, restored))
for name, value in values.items():
    check(exported(name, "other") == value, f"{name} is the same, byte for byte", name)
rc, out, asked = on_a_terminal(["secrets", "restore", b], [BACKUP, OTHER], data="other")
check(rc == 0 and "NOTE: the secret store" in out and "has the same already" in out, "again: everything is the same already", (rc, out))

# Into a credential helper: BIN is not text, and is not restored (an error); the rest is.
rc, out, asked = on_a_terminal(["secrets", "restore", b, "--to", "helper:files"], [BACKUP])
check(rc not in (0, None, "timeout") and asked == 1, "a restore that leaves an entry out fails, after the backup's passphrase alone", (rc, asked, out))
check("BIN: not restored:" in out and "UTF-8" in out and "1 entry was not restored: BIN" in out, "it says what it left out, and why", out)
check(sorted(os.listdir(t + "/home/creds")) == ["xless_ASC_KEY_P8@ABCDE12345", "xless_NOTE", "xless_OLD", "xless_XLESS_DIST_KEY@ABCDE12345"], "the helper has the four others", os.listdir(t + "/home/creds"))

# What fails restores nothing: a tampered entry, a truncated file, --no-input.
rc, out, asked = on_a_terminal(["secrets", "init"], [OTHER, OTHER], data="third")
doc = json.loads(archive)
sealed = bytearray(base64.b64decode(doc["entries"][0]["sealed"]))
sealed[20] ^= 1
doc["entries"][0]["sealed"] = base64.b64encode(bytes(sealed)).decode()
write(t + "/out/tampered", json.dumps(doc))
rc, out, asked = on_a_terminal(["secrets", "restore", t + "/out/tampered"], [BACKUP, OTHER], data="third")
check(rc not in (0, None) and asked == 1 and "failed its integrity check" in out, "a tampered backup is refused after its passphrase", (rc, asked, out))
write(t + "/out/truncated", archive[: len(archive) // 2])
rc, out, asked = on_a_terminal(["secrets", "restore", t + "/out/truncated"], [BACKUP, OTHER], data="third")
check(rc not in (0, None) and asked == 0 and "truncated" in out, "a truncated backup is refused before anything is asked", (rc, asked, out))
rc, out = plain("secrets", "restore", b, "--no-input", data="third")
check(rc == 23 and "--no-input" in out, "--no-input is refused with exit 23", (rc, out))
_, third = plain("secrets", "list", data="third")
check(rows(third) == {}, "nothing was restored", third)

# No secret on the helper's command line or in its environment, in xless's output, or in a file but the stores; the backup holds
# none in clear.
log = open(t + "/home/helper.log", errors="replace").read()
check(sorted(set(re.findall(r"(?m)^ARGS (.*)$", log))) == ["erase", "get", "list", "store"], "the helper is given its verb only", sorted(set(re.findall(r"(?m)^ARGS (.*)$", log))))
for marker in markers:
    check(marker not in log, "no secret in the helper's arguments or environment", marker)
    check(not any(marker in out for out in outputs), "no secret in what xless printed", marker)
    found = [os.path.join(r, f) for r, _, files in os.walk(t) for f in files
             if not os.path.join(r, f).startswith((t + "/in/", t + "/home/creds/")) and not os.path.islink(os.path.join(r, f))
             and marker.encode() in open(os.path.join(r, f), "rb").read()]
    check(found == [], "no secret in any file but the stores", (marker, found))
    check(base64.b64encode(marker.encode()) not in archive, "nor in the backup, encoded", marker)

print("secrets-backup.test.sh: " + ("passed" if not failures else f"{failures} FAILED"), flush=True)
sys.exit(1 if failures else 0)
PY
