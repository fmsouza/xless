#!/usr/bin/env bash
# `xless secrets migrate` with the built xless on real terminals (pseudo-terminals), between the vault and a credential
# helper that keeps its credentials in files and logs how it was run: --dry-run reads nothing and asks nothing; a move to the
# helper leaves the value it cannot carry (not text) in the vault, and says so; moving back and forth keeps every entry's
# value, kind, IDs and dates; the vault's passphrase is asked once and the vault is locked afterwards; the offer to make the
# target secrets.backend writes config.yml; the same backend twice and an unknown name are refused; and no secret is ever on
# the helper's command line or in its environment, in xless's output, or in any file but the stores.
#   Tests/shell/secrets-migrate.test.sh   (builds xless with `swift build`; XLESS_BIN=<path> uses that binary)
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
t=$(mktemp -d /tmp/xmg.XXXXXX)
trap 'rm -rf "$t"' EXIT
x="${XLESS_BIN:-}"
if [[ -z "$x" ]]; then
  (cd "$repo" && env -u DEVELOPER_DIR swift build --product xless -q)
  x="$(cd "$repo" && env -u DEVELOPER_DIR swift build --show-bin-path)/xless"
fi

python3 -I - "$x" "$t" <<'PY'
import os, pty, re, select, signal, subprocess, sys, time

xless, t = os.path.realpath(sys.argv[1]), os.path.realpath(sys.argv[2])
PASS = "correct horse battery staple"
PROMPTS = re.compile(rb"(passphrase[^\r\n]{0,60}: |again: |\[y/N\] )$")
keep = {k: os.environ[k] for k in ("LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH") if k in os.environ}
for d in ("home", "data", "config", "run", "tmp", "bin", "in"):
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

def on_a_terminal(args, answers=(), seconds=60):
    """xless ARGS as the foreground of a terminal of its own: (exit code, None when it waits for an answer nobody gives; output; how many questions)."""
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(t)
        os.execve("/bin/sh", ["sh", "-c", '"$@"; exit $?', "sh", xless, *args], env)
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
                return None, seen.decode(errors="replace"), asked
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

def plain(*args):
    r = subprocess.run([xless, *args], env=env, capture_output=True, text=True, stdin=subprocess.DEVNULL, cwd=t)
    outputs.append(r.stdout + r.stderr)
    return r.returncode, outputs[-1]
outputs = []   # everything xless printed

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

# The secrets: an App Store Connect key, a signing key, a password and a value that is not text.
while True: # macOS's LibreSSL writes a key that begins with a zero byte (1 of 256) too short: another one then
    subprocess.run(["openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", t + "/in/ec.pem"], check=True, capture_output=True)
    if len(subprocess.run(["openssl", "ec", "-in", t + "/in/ec.pem", "-outform", "DER"], check=True, capture_output=True).stdout) == 121: break
subprocess.run(["openssl", "pkcs8", "-topk8", "-nocrypt", "-in", t + "/in/ec.pem", "-out", t + "/in/AuthKey_ABCDE12345.p8"], check=True, capture_output=True)
subprocess.run(["openssl", "genrsa", "-out", t + "/in/dist.pem", "2048"], check=True, capture_output=True)
note = "the note's value " + os.urandom(8).hex()
write(t + "/in/note", note)
write(t + "/in/bin", b"\x00\xffbinary " + os.urandom(8).hex().encode())
values = {"ASC_KEY_P8@ABCDE12345": open(t + "/in/AuthKey_ABCDE12345.p8", "rb").read(), "XLESS_DIST_KEY@ABCDE12345": open(t + "/in/dist.pem", "rb").read(),
          "NOTE": note.encode(), "BIN": open(t + "/in/bin", "rb").read()}
# What must never be seen outside the stores: the note, and a line from the middle of each key.
markers = [note] + [open(t + "/in/" + f).read().splitlines()[2] for f in ("AuthKey_ABCDE12345.p8", "dist.pem")]

os.mkdir(t + "/config/xless", 0o700)
write(t + "/config/xless/config.yml", "unlock: { keep: never }\n")
rc, out, _ = on_a_terminal(["secrets", "init"], [PASS, PASS])
check(rc == 0, "secrets init", out)
for args in (["ASC_KEY_P8@ABCDE12345", "--file", t + "/in/AuthKey_ABCDE12345.p8", "--issuer-id", "69a6de7e-1234-47e3-e053-5b8c7c11a4d1", "--team-id", "ABCDE12345", "--role", "ADMIN", "--expires", "2030-01-02"],
             ["XLESS_DIST_KEY@ABCDE12345", "--file", t + "/in/dist.pem", "--team-id", "ABCDE12345", "--certificate-id", "CERT1"],
             ["NOTE", "--file", t + "/in/note", "--kind", "password"], ["BIN", "--file", t + "/in/bin", "--kind", "generic"]):
    rc, out, _ = on_a_terminal(["secrets", "import", *args], [PASS, "n"])
    check(rc == 0, "import " + args[0], out)
_, listing = plain("secrets", "list")
def rows(text):
    """`secrets list`'s table: name → its fields."""
    return {line.split()[0]: line.split() for line in text.splitlines()[1:] if line.strip()}
check(sorted(rows(listing)) == sorted(values), "the vault has the four", listing)

def exported(name):
    """The value of NAME in the configured store."""
    path = f"{t}/tmp/out-{os.urandom(4).hex()}"
    rc, out, _ = on_a_terminal(["secrets", "export", name, "--out", path], [PASS])
    if rc != 0: return out
    data = open(path, "rb").read()
    os.remove(path)
    return data

# --dry-run: names only.
rc, out, asked = on_a_terminal(["secrets", "migrate", "--to", "helper:files", "--move", "--dry-run"])
check(rc == 0 and asked == 0, "--dry-run asks nothing", (rc, out))
check("would move ASC_KEY_P8@ABCDE12345 (asc-api-key)" in out and "no secret was read" in out, "--dry-run says what it would do", out)
check(not os.path.exists(t + "/home/creds") or not os.listdir(t + "/home/creds"), "--dry-run writes nothing", out)

# Refused before anything: the same backend twice, an unknown entry, a backend that is none.
rc, out = plain("secrets", "migrate", "--to", "vault")
check(rc != 0 and "same backend" in out, "the same backend twice is refused", out)
rc, out, asked = on_a_terminal(["secrets", "migrate", "--to", "helper:files", "NOPE"])
check(rc not in (0, None) and asked == 0 and "has no entry NOPE" in out, "an unknown entry is refused before the passphrase", (rc, out))
rc, out = plain("secrets", "migrate", "--to", "wallet")
check(rc != 0 and "helper:<name>" in out, "a backend that is none is refused with the list", out)

# To the helper, moving: BIN is not text, and stays in the vault; the rest moves. One passphrase; no offer (not complete).
rc, out, asked = on_a_terminal(["secrets", "migrate", "--to", "helper:files", "--move"], [PASS])
check(rc not in (0, None, "timeout") and asked == 1, "a move that leaves an entry behind fails, after one passphrase", (rc, asked, out))
check("BIN: left in the source:" in out and "UTF-8" in out and "1 entry was not moved: BIN" in out, "it says what it left, and why", out)
check("removed from the source" in out and "3 of 4 entries are in the credential helper" in out, "it says what moved", out)
_, vault_now = plain("secrets", "list")
check(list(rows(vault_now)) == ["BIN"], "only BIN is left in the vault", vault_now)
check(sorted(os.listdir(t + "/home/creds")) == ["xless_ASC_KEY_P8@ABCDE12345", "xless_NOTE", "xless_XLESS_DIST_KEY@ABCDE12345"], "the helper has the three others", os.listdir(t + "/home/creds"))

# Back to the vault: everything as it was (values, kinds, IDs, dates).
rc, out, asked = on_a_terminal(["secrets", "migrate", "--from", "helper:files", "--to", "vault", "--move"], [PASS])
check(rc == 0 and asked == 1, "moving back from the helper", (rc, asked, out))
check(os.listdir(t + "/home/creds") == [], "the helper is empty", os.listdir(t + "/home/creds"))
_, back = plain("secrets", "list")
check(rows(back) == rows(listing),"the vault lists every entry as before (kinds, IDs, dates)", (listing, back))
for name, value in values.items():
    check(exported(name) == value, f"{name} is the same, byte for byte", name)

# A complete move to the helper offers to make it secrets.backend; yes writes config.yml.
rc, out = plain("secrets", "rm", "BIN", "--yes")
check(rc == 0, "rm BIN", out)
rc, out, asked = on_a_terminal(["secrets", "migrate", "--to", "helper:files", "--move"], [PASS, "y"])
check(rc == 0 and asked == 2, "a complete move asks the passphrase, then whether to use the target", (rc, asked, out))
check("secrets: { backend: helper, helper: files }" in open(t + "/config/xless/config.yml").read() or "helper: files" in open(t + "/config/xless/config.yml").read(),
      "config.yml names the helper", open(t + "/config/xless/config.yml").read())
check("keep: never" in open(t + "/config/xless/config.yml").read(), "config.yml keeps the rest", open(t + "/config/xless/config.yml").read())
_, helper_list = plain("secrets", "list")
check(rows(helper_list) == {k: v for k, v in rows(listing).items() if k != "BIN"}, "the helper lists them as the vault did", (listing, helper_list))
for name in ("ASC_KEY_P8@ABCDE12345", "XLESS_DIST_KEY@ABCDE12345", "NOTE"):
    check(exported(name) == values[name], f"{name} is the same in the helper", name)

# --no-input: the vault's passphrase is not asked, exit 23.
rc, out = plain("secrets", "migrate", "--to", "vault", "--no-input")
check(rc == 23 and "--no-input" in out, "--no-input refuses the passphrase with exit 23", (rc, out))

# No secret on the helper's command line or in its environment, in xless's output, or in a file but the stores.
log = open(t + "/home/helper.log", errors="replace").read()
check(sorted(set(re.findall(r"(?m)^ARGS (.*)$", log))) == ["erase", "get", "list", "store"], "the helper is given its verb only", sorted(set(re.findall(r"(?m)^ARGS (.*)$", log))))
for marker in markers:
    check(marker not in log, "no secret in the helper's arguments or environment", marker)
    check(not any(marker in out for out in outputs), "no secret in what xless printed", marker)
    found = [os.path.join(r, f) for r, _, files in os.walk(t) for f in files
             if not os.path.join(r, f).startswith((t + "/in/", t + "/home/creds/")) and marker.encode() in open(os.path.join(r, f), "rb").read()]
    check(found == [], "no secret in any file but the stores", (marker, found))

print("secrets-migrate.test.sh: " + ("passed" if not failures else f"{failures} FAILED"), flush=True)
sys.exit(1 if failures else 0)
PY
