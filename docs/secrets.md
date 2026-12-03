# The secret store (`xless secrets`)

On your own machine, xless keeps Apple keys in an encrypted file rather than in plain `.p8` and `.pem` files, or in
your desktop keyring or pass through a [credential helper](#keeping-the-secrets-in-your-keyring-or-pass-credential-helpers),
or on a Mac in [the macOS Keychain](#keeping-the-secrets-in-the-macos-keychain), or on Windows with [a key that Windows
keeps for you](#keeping-the-secrets-with-windows-own-key-dpapi-and-credential-manager), or on Linux in [your desktop keyring
through the Secret Service](#keeping-the-secrets-in-your-desktop-keyring-the-secret-service).
When a command needs a secret that the environment does not provide, it reads it from this store. CI keeps using environment
variables and `_FILE` variables ([signing-and-testflight.md](signing-and-testflight.md#secrets)), and never opens the
store.

```sh
xless secrets init                                   # asks a new passphrase, twice
xless secrets import ASC_KEY_P8 --file AuthKey_ABC123DEFG.p8 --issuer-id 69a6de7e-...
xless secrets import XLESS_DIST_KEY --file dist-key.pem
xless secrets list                                   # names, kinds and IDs; never a value
xless ship --platform ios                            # asks the passphrase once, when it needs a key
```

## Commands

| Command | What it does |
|---|---|
| `init` | Creates the store and asks its passphrase twice (at least 8 characters). The passphrase cannot be recovered. |
| `status` | Where the store is, how many entries it has, and whether it is unlocked. |
| `list` | Every entry's name, kind, team, key ID, issuer ID, certificate ID, certificate type, API key role, auth key services, creation and expiry dates. No passphrase needed. |
| `import <name> --file <path>` | Adds the file's content. `--kind` (default: from the name), `--team-id`, `--key-id`, `--issuer-id`, `--certificate-id`, `--expires YYYY-MM-DD`, `--role` (an API key's), `--services` (an auth key's: `apns,siwa`) record what it is. Then offers to delete the file. |
| `export <name> --out <path>` | Writes the secret to a new file (mode 0600; an existing file is never overwritten). That copy is in clear: delete it once used. |
| `rm <name>` | Removes an entry, after asking (`--yes` skips the question). It cannot be recovered. |
| `unlock --remember 30m` | Keeps the store unlocked for that long, or without a duration for the default time: the same as [`xless unlock`](#staying-unlocked). |
| `lock` | Forgets the store's unlock now (`xless lock` forgets everything held). |
| `passwd` | Changes the passphrase. |
| `migrate --to <backend>` | Copies (`--move`: moves) every entry, or those named, to another backend, in memory only: [moving the secrets to another backend](#moving-the-secrets-to-another-backend). |
| `backup --out <file>` | Writes every entry, or those named, to one new file sealed with a passphrase of its own; `--check <file>` checks one, `--list <file>` lists one without its passphrase: [backing up the store](#backing-up-the-store). |
| `restore <file>` | Puts a backup's entries, or those named, back into the store (`--to`: another backend): [backing up the store](#backing-up-the-store). |

Kinds: `asc-api-key` (an App Store Connect API key: `.p8`, key ID and issuer ID required), `signing-key` (an RSA
private key PEM from `xless sign bootstrap` or `xless certs create`), `auth-key` (an APNs, Sign in with Apple, DeviceCheck or MusicKit `.p8`),
`password` and `generic`. Keys are checked when imported: a `.p8` must be a P-256 private key, a signing key an RSA one.
A file named `AuthKey_<KEY_ID>.p8`, as Apple names them, gives the key ID. One name is xless's own,
`xless-apple-session` (kind `apple-session`): the Apple ID session that `xless auth login --across-reboots` saves
([security.md](security.md#across-reboots)).

[`xless auth api-key create`](apple-account.md#xless-auth-api-key) puts a new App Store Connect API key straight into
the store (as `ASC_KEY_P8@<TEAM_ID>`, with its key ID, issuer ID, team and role), and `xless auth api-key import`
checks a `.p8` against App Store Connect before storing it. Like every recorded field, the role is part of what the
seal authenticates ([the file](#the-file)).

[`xless certs create`](apple-account.md#xless-certs) and `xless sign bootstrap` generate a certificate's private key
and seal it into the store before the certificate is requested (as `XLESS_DIST_KEY`, `XLESS_DEVID_KEY`,
`XLESS_INSTALLER_KEY` or `XLESS_<TYPE>_KEY`, with `@<TEAM_ID>` when a team is selected), then record the certificate's
ID, type and expiry with it.

[`xless keys create`](apple-account.md#xless-keys) puts a new APNs, Sign in with Apple, DeviceCheck or MusicKit key
straight into the store (as `XLESS_APNS_KEY@<TEAM_ID>`, `XLESS_SIWA_KEY`, `XLESS_DEVICECHECK_KEY`, `XLESS_MUSICKIT_KEY`
or `XLESS_AUTH_KEY`, kind `auth-key`, with its key ID, team and services); `xless keys revoke` removes it again.

[`xless webhooks create`](apple-account.md#xless-webhooks) makes a webhook's signing secret and keeps it in the store
as `XLESS_WEBHOOK_SECRET.<webhook ID>` (with `@<TEAM_ID>` when a team is selected, kind `generic`); `xless webhooks
delete` removes it again. `xless secrets export <entry> --out <file>` hands it to the server that checks the
signatures.

The App Review demo account's password, which [`xless store push`](appstore-manifest.md#xless-store-push) sends, is the
secret `app.yml` names (`review.demoAccount.passwordSecret`, `XLESS_DEMO_PASSWORD` by default):
`xless secrets import XLESS_DEMO_PASSWORD --file demo-password.txt` stores it as a `password`.

## How the pipeline finds a secret

For each secret, xless looks at `NAME`, then at the file named by `NAME_FILE`, then at the store's entry `NAME`. The
store is only opened when it has such an entry, so a command that needs no key never asks the passphrase.

| Secret | Store entry |
|---|---|
| `ASC_KEY_P8` | `ASC_KEY_P8` (kind `asc-api-key`) |
| `ASC_KEY_ID`, `ASC_ISSUER_ID` | the key ID and issuer ID recorded with `ASC_KEY_P8` |
| `XLESS_DIST_KEY`, `XLESS_DEVID_KEY`, `XLESS_INSTALLER_KEY` | the entry of the same name (kind `signing-key`) |
| `XLESS_DEMO_PASSWORD` (or the name in `passwordSecret`) | the entry of the same name (kind `password`) |

With several teams, name the entries `NAME@<TEAM_ID>` (for example `XLESS_DIST_KEY@ABCDE12345`) and record the team
with `--team-id`. While only one entry stands for a name, it is used whatever its suffix; with several, xless stops and
names them. A project's run (`xless ship`, the stage commands, `next-build`, `xless run`) prefers the entries of the
project's `teamID`: that team's (`NAME@<TEAM_ID>`, or recorded with `--team-id`), else one recorded for no team;
another team's entry is never used for it. (Account commands given `--team`, such as `sign bootstrap`, are stricter: they take
only entries recorded for that team.)

The commands that run the pipeline in this process read the store: `xless ship` and the stage commands (`sign`,
`package`, `upload`, …), `certs create` and `next-build`, each asking the passphrase at most once.

### `xless run` and Docker builds

`xless run` ([signing-and-testflight.md](signing-and-testflight.md#one-command-testflight)) needs nothing else once the
keys are in the store. A secret whose `NAME_FILE` is set (in the environment, or in a `testflight.env`, the older way)
comes from that file; every other one the run needs comes from the store. The App Store Connect key and its two IDs
come from one place: set all of them, or none (`ASC_KEY_ID` without `ASC_KEY_P8_FILE` is refused).

- **Natively**, xless reads the store itself. The run first checks, from the names alone (no passphrase), that
  the store holds every secret the run needs, so a missing key stops the run before the build. Then it asks the
  passphrase, once, before the first step and saying for which secrets, and every step of the run has the store: the run
  starts again in [a session of its own](#one-unlock-for-a-script), which ends with it. (A dry run, and a run whose
  secrets all come from files, ask nothing.) The build gets none of it: with `--config` its step runs with
  `XLESS_NO_SECRET_STORE=1` and is not told of the session, and it leaves the session keyring, so the build code it
  runs cannot reach a held unlock. What that means for the store while the build runs, and how to have nothing held then:
  [security.md](security.md#while-xless-run-builds). [In WSL](security.md#in-wsl) a run that builds holds nothing: each step
  that needs the store asks the passphrase itself, after the build (and an overlay's build number before it). Where nothing can be held, a note says why and each step asks by
  itself. (Every tool any xless runs, in a project directory's single process too,
  starts in a POSIX session of its own and an empty session keyring, with `XLESS_NO_SECRET_STORE=1`:
  [security.md](security.md#the-build-and-your-secrets).) This keeps xless itself from handing out a secret there; it
  is no sandbox: code that runs on your machine as you can read your files, which is why the overlays build in Docker, or on a Mac in
  [a sandbox](security.md#an-overlays-build-on-a-mac).
- **With `--docker`**, the store is not in any container. Before the first step, the xless on your machine (asking the
  passphrase once) writes the secrets each container needs into a fresh `$XDG_RUNTIME_DIR/xless/<random>/` (a tmpfs on
  systemd hosts: never on disk), one directory per container (step 1 gets the App Store Connect key; step 3, or the
  project's one container, which builds too ([security.md](security.md#a-build-that-means-harm)), that key and the
  signing keys; the macOS App-Store ship its own two keys), directories 0700
  and files 0600. Each directory is mounted read-only into its container only (`/secrets/store`, with
  `NAME_FILE=/secrets/store/NAME`) and removed when that container ends; the rest goes when the run ends, on an error
  and when it is stopped (by any signal but SIGKILL). The build container (step 2) never sees them, and the run refuses
  to start if they would be inside a folder mounted into it. Without a tmpfs (no `XDG_RUNTIME_DIR`, as on macOS, or
  one on a disk) the run refuses, unless you pass `--allow-disk-secrets`: then they go to
  `~/.cache/xless/secrets/<random>/` (under your home directory, which Colima and Docker Desktop share with their VM)
  for the length of the run. The run does this with `xless secrets materialize` (not listed in `--help`).
- **The TestFlight demo account's password** (a run that uploads with `testflight.external.review.demoAccount` in
  [xless.yml](xless-yml.md#testflight) or the overlay) is handed to the container that uploads only: an overlay's step 3,
  the container that signs and uploads for a project whose build has an image of its own, the project's one container
  otherwise, or the macOS App-Store ship; never to step 1 or to a build's container of its own. The project's one
  container builds too: the build's tools start there without the variable, but the file is in their container, and
  their code can read it ([security.md](security.md#a-build-that-means-harm)). Natively no step is handed a file: the
  xless that uploads reads the variable, its file or the store itself, the build's tools start without the variable, and
  a `NAME_FILE` that your user can read, the build's code can read (but for an overlay app's build on a Mac, whose sandbox
  opens no home directory: [security.md](security.md#an-overlays-build-on-a-mac)). Its secret is `passwordSecret`
  (`XLESS_DEMO_PASSWORD` by default), a name of your own if you like (`NAME@<TEAM_ID>` too; not a key's or token's,
  nor a variable the system or xless uses, such as `PATH`, `HOME`, `ENV` or `XLESS_*`); the xless on your machine
  reads it from the configuration (`xless secrets named-by`, not listed in `--help`). `NAME_FILE` wins, mounted
  read-only into that container; otherwise it comes from the store like the keys, from an entry of kind `password`.
  Apple never gives the password back, so xless sends it only when the demo account is new, renamed or newly required:
  a store without it stops nothing up front (the run says so, and asks the passphrase only if the store holds it or
  something else the run needs), and only an upload that must send it fails. A demo account with `required: false` is
  never sent a password, and nothing is given.

CI keeps using the environment and `_FILE` variables, and never opens the store.

### Moving from `testflight.env`

`~/.config/xless/testflight.env`, a file of variables that `xless run` reads, is the older way to name keys on your own
machine. It goes on working (each run says so once, on standard error). To move:

```sh
xless secrets init                             # when there is no store yet
xless secrets import-env --team-id ABCDE12345  # ~/.config/xless/testflight.env, or the file you name
```

`import-env` reads the file as data (nothing in it is run) and imports what its variables name, with one passphrase: the
App Store Connect API key (`ASC_KEY_P8_FILE`, with `ASC_KEY_ID` and `ASC_ISSUER_ID` or its `_FILE`), the three signing
keys and `XLESS_DEMO_PASSWORD`, as `NAME@<TEAM_ID>` with `--team-id`, else `NAME`. Each is checked first as
`xless secrets import` checks it, and one the store has already is left as it is (the store's may be another one: it names
those lines apart, to compare first). Then it offers to delete each key file, and says which lines of `testflight.env` have
done their work and which it did not move (an image's name, a password under a name of your own): set those in the
environment, or keep their lines. The file itself is not changed. The team goes into `teamID` of xless.yml or the overlay,
the groups into its `testflight` block.

A line that is not `NAME=value`, or whose value a shell would read in another way (a command, a `$` of something that is not
set, `$'…'`, a `~` that is not `~/` at the start), is an error, for `xless run` too: with its number and the variable's name,
and no part of the value. Put a value that is meant as it is, a password with a `$` say, in single quotes.

The passphrase is read from the terminal (`/dev/tty`) only, never from a pipe, a file, an argument or the
environment. A command that needs the store when it is locked and has no terminal (a script, `nohup`) stops with an
error that says so; with `--no-input` it stops with exit code 23 even where there is one
([security.md](security.md#asking-for-nothing---no-input)).

## Staying unlocked

A command asks the passphrase only when it reads or writes a secret, never to list or check names, and once however many
it needs (the App Store Connect API key and a new certificate's key, say). It says which command asks, what for and how long
it is kept: until the command ends, unless you keep it. After the passphrase, or a sign-in to Apple, xless offers that
with one question:

```text
xless provision apply opens the secret store (the secret ASC_KEY_ID). The passphrase is asked once for this command, and forgotten when it ends unless you keep it.
Secret store passphrase:
The next commands of this terminal need not ask again: the secret store can stay unlocked, and the Apple ID session of a sign-in be kept, for 8 h (2 h without use). `xless lock` ends it.
Keep both for this terminal? [y/N]
```

A yes covers both: the next commands of this terminal ask neither the passphrase nor a sign-in, for that long at most. It
is of this terminal: another one is asked by itself, also when it shares the unlock.
Enter, or anything else, keeps nothing, and what was typed before the question was shown is no answer to it (nor to any
other question of xless's). It is not asked in CI, with `--no-input`, inside `xless session` or without a
terminal, nor where nothing can be held. To be asked no more, say it in `~/.config/xless/config.yml`:

```yaml
unlock: { keep: ask }       # the default; always: keep both without the question (it says so); never: neither
```

`xless unlock` keeps the store unlocked beforehand (and asks whether a sign-in is to be kept too, once one is needed):

```sh
xless unlock                # the passphrase, once: the store stays unlocked for this terminal
xless unlock --for 2d       # … for two days; --idle 4h: … and 4 h without use
xless run . && xless release submit
xless auth status           # what is held, where, until when (--json for a script)
xless lock                  # forget everything held, now
```

- **How long:** 8 hours and at most 2 hours without use, unless you say otherwise; never more than 7 days. Set your own
  times, and a lower maximum, in `~/.config/xless/config.yml`:

  ```yaml
  unlock: { duration: 8h, idle: 2h, maximum: 7d }
  ```
- **Where:** in memory only, in the xless agent (Linux and macOS). Where none can run (xless says why: started without a
  shell, as by `ssh host xless …`, Linux before 5.3, a container that blocks `pidfd_open`, or no place for its socket) the Linux kernel keyring keeps it, if it works, for an hour at most.
  There only that hour and `xless lock` in the same login end it: not a time without use (`--idle` is refused), a closed
  terminal, sleep or a locked screen.
  `--remember [<duration>]` on `unlock`, `init`, `import` and `export` does the same while it does its own work.
- **For whom:** the commands you run in the same terminal, and the scripts they are in. Another terminal shares it after an
  `xless unlock` of its own; cron jobs and services are not served. Closing the terminals, putting the
  machine to sleep and locking the screen (macOS) end what the agent holds; `passwd` and a replaced store end it
  everywhere. Other users, and the tools xless
  runs (the build's plugins and scripts, npm), never reach it, nor does a container. The whole model, what it does not stop, and how to
  lock with a Linux screen locker: [security.md](security.md#holding-an-unlock-off-by-default-in-memory).

### One unlock for a script
<a id="one-unlock-for-a-script"></a>

`xless session` runs a script whose xless commands ask for nothing: the passphrase once, before it starts, and with
`--sign-in` at most one sign-in (none when a session is kept and Apple still takes it).

```sh
xless session -- ./release.sh
xless session --sign-in -- sh -c 'xless provision apply --yes && xless run . && xless release submit'
```

What was typed for it is held by an xless agent of its own, which ends with the script: when the command returns, when
xless or the terminal goes away, on a signal (`SIGTERM` and `SIGHUP` are passed on to the script; Ctrl-C reaches it as
without xless), even when xless is killed outright. `xless lock`, sleep and (macOS) a locked screen end it sooner, and so
does the time of `unlock.duration` in config.yml (8 hours unless you lower it; a time without use does not): the script
runs on, and its next command that needs the store asks, or stops with `--no-input`. `xless auth status`, in any of your
terminals, shows the sessions that run: which command, what is held for it, until when. Where nothing can be held, it
stops before it asks for anything. The exit code is the script's. Nothing is offered inside, and a session in a
session asks nothing again. A store that was unlocked before stays so, for as long as it was. With `--no-input`, a locked
store stops it (exit 23) before the script starts; with a credential helper there is nothing to hold, and the script runs.

**Who else has it:** what `xless unlock` gives a terminal, for the time of the script: the xless commands that the script
and the programs it starts run in its POSIX session, and only those told of it (`XLESS_SESSION`, a socket's path, in the
script's environment; no secret). The tools that xless itself runs (compilers, SwiftPM plugins, npm, cargo, hooks) are in
sessions of their own and refused, told of it or not. A tool that **the script runs directly** (`npm install`, `make`) is in
the script's session, as it would be in your terminal's, and code it runs could run xless: keep those out of the script, or
run them before it. `xless run` uses the same for its own steps, and runs no code of the project itself.

## Keeping the secrets in your keyring or pass (credential helpers)

If you already keep secrets in a desktop keyring (GNOME Keyring, KWallet or KeePassXC, through the Secret Service) or
in [pass](https://www.passwordstore.org/), xless can keep its secrets there instead of in its own encrypted file. xless
is a static binary and does not link libsecret or GnuPG: it runs a small helper program, `xless-credential-<name>`,
which talks to your keyring. For a desktop keyring, [`backend: secret-service`](#keeping-the-secrets-in-your-desktop-keyring-the-secret-service)
does the same without a helper, and reads the items the `secret-tool` helper wrote. Choose it in `~/.config/xless/config.yml` (`$XDG_CONFIG_HOME/xless/config.yml`):

```yaml
secrets:
  backend: helper        # or vault, the default: the encrypted file described below
  helper: secret-tool    # runs xless-credential-secret-tool, found on PATH
```

xless ships two helpers in `share/xless/credential-helpers/` (`~/.local/share/xless/credential-helpers/` with the
default install prefix). Put the one you want on PATH:

```sh
ln -s ~/.local/share/xless/credential-helpers/xless-credential-secret-tool ~/.local/bin/   # needs secret-tool (libsecret-tools)
ln -s ~/.local/share/xless/credential-helpers/xless-credential-pass ~/.local/bin/          # needs pass
```

| Helper | Where each secret goes |
|---|---|
| `secret-tool` | One keyring item per secret, with the attributes `application=xless` and `xless-name=<NAME>`, labelled `xless <NAME> <its kind and IDs>`. A locked keyring asks to be unlocked in its own window. secret-tool takes values of less than 8 KiB (keys and passwords are far smaller); the helper refuses longer ones. |
| `pass` | `xless/<NAME>/secret` (the value) and `xless/<NAME>/username` (its kind and IDs), both encrypted to your pass key. GnuPG asks your key's passphrase through its agent; `export GPG_TTY=$(tty)` for a terminal prompt. `xless secrets list` reads every entry's `username`. |

Every `xless secrets` command works the same with a helper, and so does everything that reads or writes secrets
(`xless ship`, `xless run`, `xless auth api-key create`, `xless certs create`, `xless keys create`, `xless provision`,
`sign bootstrap`). A few have nothing to do: `init` checks that the helper answers, `unlock` and `lock` leave locking
to the keyring (`xless unlock` too), `--remember` is ignored, and `passwd` is refused (change the keyring's or the GnuPG key's password with
their own tools). To move what the vault holds to the helper, or back: [`xless secrets migrate --to helper:<name>`](#moving-the-secrets-to-another-backend).

What xless does to keep the helper honest: it runs only `xless-credential-<name>` from an absolute directory on PATH,
and refuses it when the file, the directory it is in, or the PATH directory it was found in can be written by the group
or others, or belongs to someone other than you or root: whoever can change the helper can read every secret. (With a
umask of 002, as on distributions that give each user a group of their own, `~/.local/bin` is group-writable:
`chmod g-w ~/.local/bin`, or link the helper from a directory that is not. Keep the directories above it yours too.) The helper gets
only its verb as argument; its environment is cut down to what a keyring needs (`HOME`, `PATH`, the locale, `XDG_*`,
`DBUS_SESSION_BUS_ADDRESS`, `DISPLAY`, `WAYLAND_DISPLAY`, `XAUTHORITY`, `GNUPGHOME`, `GPG_TTY`, `PASSWORD_STORE_*`,
`TMPDIR`, `TERM`, `TZ`, `USER`, `LOGNAME`), never a secret variable, and it inherits no open file of xless's. Secrets
go only through its stdin and stdout pipes; xless reads at most 4 MiB of answer into memory it zeroes afterwards, and
stops the helper (and anything it started) after 120 seconds. Its stderr is xless's, so the keyring's or GnuPG's own
messages reach you; xless never quotes what a failed `get` or `store` printed. While it runs, the helper has the
terminal (when xless has it): it may prompt on `/dev/tty`, and Ctrl-C stops it. With a helper, the integrity of the names and IDs
is the keyring's.

Two xless commands writing through the helper at the same time take turns: each write (list, then store or erase)
holds the vault's writers' lock, `$XDG_DATA_HOME/xless/vault/lock` (the directory is created, mode 0700, when it does
not exist yet), so neither works from a list the other has changed.

### When the helper cannot keep a key Apple offers once

An App Store Connect API key's and an auth key's private key can be downloaded once only. So before `xless auth
api-key create`, `xless keys create` or `xless provision apply` asks Apple for one (and before `xless certs create`,
`sign bootstrap`, `xless webhooks create` and `xless auth api-key import` store anything), xless checks that the helper
works: it stores a throwaway entry `xless-helper-probe.<random>`, reads it back and erases it (once per command; GnuPG
or the keyring may ask to be unlocked for it). A helper that fails any of the three stops the command before anything is
created at Apple. If it could not erase the entry, the error names it: remove it with `xless secrets rm <name>` once the
helper works.

If the store still fails after Apple created the key (with either backend: the keyring locked meanwhile, a full disk),
xless keeps the private key in memory and writes it to a new file instead of dropping it: `$XDG_RUNTIME_DIR/xless-rescued-AuthKey_<KEY_ID>.p8`
when `$XDG_RUNTIME_DIR` is a directory only you can enter (a tmpfs emptied when you log out, on systemd hosts), else
a path it asks on the terminal (Enter gives up). The file is new (an existing file is never overwritten, a symlink
never followed) and has mode 0600. The command still fails, and its error gives the exact command that puts the key
into the store with its IDs, for example:

```sh
xless secrets import ASC_KEY_P8@ABCDE12345 --file /run/user/1000/xless-rescued-AuthKey_2X9R4HXF34.p8 \
  --kind asc-api-key --team-id ABCDE12345 --key-id 2X9R4HXF34 --issuer-id 69a6de7e-… --role APP_MANAGER
```

`import` offers to delete the file afterwards. With neither a usable `$XDG_RUNTIME_DIR` nor a terminal, the key is
lost and the error says so: revoke it (`xless auth api-key revoke <KEY_ID>`, `xless keys revoke <KEY_ID>`).

### Writing a credential helper

A helper is any executable named `xless-credential-<name>` (`<name>`: lower-case letters, digits, `.`, `_`, `-`). It
speaks the shape of Docker's credential helpers: xless runs `xless-credential-<name> <verb>`, writes the request on its
stdin and closes it, and reads the answer on its stdout. Exit 0 on success. On a failure, say why on stderr and exit
non-zero.

| Verb | stdin | stdout |
|---|---|---|
| `store` | `{"ServerURL":"xless:<NAME>","Username":"<description>","Secret":"<value>"}` | nothing; replaces what it had for that ServerURL |
| `get` | `xless:<NAME>` | `{"ServerURL":"xless:<NAME>","Username":"<description>","Secret":"<value>"}`; if it has none: `credentials not found in native keychain` and exit 1 |
| `erase` | `xless:<NAME>` | nothing |
| `list` | nothing | `{"xless:<NAME>":"<description>",…}` for every credential it holds (`{}` for none) |

- `<NAME>` is the entry's name (`ASC_KEY_P8@ABCDE12345`): letters, digits and `. _ @ -`, starting with a letter or a
  digit. ServerURLs that do not start with `xless:` are not xless's: xless ignores them in `list`.
- The description (Username) is xless's, not secret, and must come back unchanged: compact JSON of the entry's kind
  and IDs, such as `{"keyID":"2X9R4HXF34","kind":"asc-api-key","teamID":"ABCDE12345"}`. `list` returns it for every
  credential without giving any value; keep it cheap, since xless lists once per command (the shipped pass helper
  decrypts each description, so GnuPG may ask for its key once).
- The value is text (UTF-8 without NUL bytes) and must come back byte for byte, trailing newlines included. xless writes
  the request on one line and escapes only `"`, `\` and control characters (as `\n`, `\t`, `\r`, `\b`, `\f`,
  `\u00XX`); other characters come as UTF-8. It reads any valid JSON answer.
- Keep the secret out of argv, the environment and files in clear: give it to your keyring through a pipe. Errors go
  to stderr; never print the request back.

`share/xless/credential-helpers/` has the two shipped helpers, in POSIX sh and awk, as examples.

## Keeping the secrets in the macOS Keychain

On a Mac, xless can keep its secrets in your Keychain instead of its own encrypted file: it unlocks with your login, it is
in the backups you already make, and Keychain Access shows it. xless talks to the Keychain itself (Security.framework):
there is no helper to install, and no secret is ever on a command line. Choose it in `~/.config/xless/config.yml`:

```yaml
secrets:
  backend: keychain     # the login keychain
```

```yaml
secrets:
  backend: keychain
  keychain: /Users/you/Library/Keychains/xless.keychain-db   # a keychain file of your own (an absolute path)
```

Each entry is one password item of that keychain: service `xless`, account the entry's name (`ASC_KEY_P8@ABCDE12345`),
name `xless <NAME>`, kind `xless secret`, and the entry's kind and IDs as JSON in the item's own attribute, so `xless
secrets list` reads them without reading any secret and without a prompt. A secret can be any bytes.

Every `xless secrets` command works the same with the Keychain, and so does everything that reads or writes secrets
(`xless ship`, `xless run` and the stage commands, `xless auth api-key create`, `xless certs create`, `xless keys
create`, `xless provision apply`, `sign bootstrap`, `xless webhooks create`). A few differ:

- `init` creates nothing: it checks that the keychain answers and keeps what it is given (it stores a throwaway entry
  `xless-store-probe.<random>`, reads it back and removes it). Before Apple creates a key it offers once, the account
  commands make the same test write, as [with a helper](#when-the-helper-cannot-keep-a-key-apple-offers-once), and the
  rescue of such a key applies as there.
- `unlock`, `lock` and `xless unlock` have nothing to do, and `--remember` is ignored: the system locks and unlocks the
  keychain, and asks for its password when it must. There is nothing for the xless agent to hold.
- `passwd` is refused: the login keychain's password is your login password; another keychain's is changed in Keychain
  Access.
- `xless auth login --across-reboots` is refused ([why](security.md#with-the-macos-keychain)).

**Who may read an item.** A new item may be read by the program that made it only, without a question: the xless you ran.
`security find-generic-password -w`, Keychain Access, any other program and any other build of xless (after an upgrade,
or one put in the place of yours) are asked about by the system first, in a window that wants your login password ("Always
Allow" lets that program read the item from then on). After an upgrade, expect that window once per item the new xless
reads. What this does not stop, any program of yours running that same xless: [security.md](security.md#with-the-macos-keychain).

**When it is not there.** Over `ssh` without a session of yours on the Mac, or with a locked keychain that cannot show its
window, a command that needs it stops with an error that says which, and what to do: `security unlock-keychain` (with the
keychain's path, for another one) first, or `secrets: { backend: vault }`. xless never falls back to another store by
itself. Elsewhere than on a Mac, `backend: keychain` is an error.

Two xless commands writing at once take turns under the vault's writers' lock file, as with a helper. To move what the vault
holds into the Keychain, or back: [`xless secrets migrate --to keychain`](#moving-the-secrets-to-another-backend).

Not there yet: keeping a signing key with its certificate as an *identity* that `codesign` and Xcode could use (xless
signs with its own signer: [security.md](security.md#with-an-installed-xcode)), and asking for Touch ID or your password
on every read.

## Keeping the secrets with Windows' own key (DPAPI and Credential Manager)

On Windows the vault asks its passphrase in every command: nothing keeps it unlocked there ([security.md](security.md#windows)).
Instead, xless can keep its secrets in a file whose key Windows seals for your account, and opens for you while you are signed
in: no passphrase, no question. Choose it in `%LOCALAPPDATA%\xless\config.yml` (`%XDG_CONFIG_HOME%\xless\config.yml` when that is set):

```yaml
secrets:
  backend: windows
```

- **The file** is `%LOCALAPPDATA%\xless\vault\secrets-windows.vault`, beside the vault's, as private as it is. Its entries are
  sealed as the vault's are (AES-256-GCM, the name, kind and IDs authenticated with the secret), under a random 256-bit key.
  There is no limit on an entry's size.
- **The key** is sealed by Windows' DPAPI for your account (bound to the store's ID) and kept as one generic credential of
  Credential Manager, `xless:vault-data-key`, whose user name is the store's ID. You see it in Control Panel → Credential
  Manager → Windows Credentials. xless calls Windows itself; no program is started, and no secret is on a command line, in the
  environment or in a file in clear.

Every `xless secrets` command works the same, and so does every account command that reads or writes keys. A few differ:

- `init` makes the store: it stores a throwaway entry `xless-store-probe.<random>`, reads it back and removes it, and the first
  entry kept makes the key and the file. Before Apple creates a key it offers once, the account commands make the same test write,
  as [with a helper](#when-the-helper-cannot-keep-a-key-apple-offers-once), and the rescue of such a key applies as there.
- `unlock`, `lock` and `xless unlock` have nothing to do, and `--remember` is ignored: the key is opened for each command and
  forgotten at its end; nothing is held between commands.
- `passwd` is refused: the key goes with your Windows password. Change that as usual (Ctrl+Alt+Del, Change a password).
- `xless auth login --across-reboots` is refused ([why](security.md#with-windows-own-key)).

**Before your Windows password is reset** by an administrator, or with a reset disk (rather than changed by you, with the old
one), take your secrets out: such a reset makes Windows lose the keys DPAPI sealed for you, and with them this store. Move them
to the vault first ([`xless secrets migrate --to vault --move`](#moving-the-secrets-to-another-backend), after `xless secrets
init` if there is no vault yet), and back once the password is set.

**When it is not there.** Over OpenSSH (a network logon, whose session has no credentials for Credential Manager), in a service or
a task that runs without your profile, or with a roaming profile whose key is not on this computer, a command that needs the key
stops with an error that says which, and what to do: run xless where you signed in to Windows, or `secrets: { backend: vault }`.
xless never falls back to another store by itself. Elsewhere than on Windows, `backend: windows` is an error.

**What does not belong together is refused, never repaired:** a file whose key is not in Credential Manager (removed, or another
Windows account or computer), a key in Credential Manager without its file (xless does not make a new store over it, or that
store's secrets would be lost: put the file back, or remove the credential if its store is gone for good), a key of another store.

What this protects against, and what it does not: [security.md](security.md#with-windows-own-key). Not there yet: Windows
Hello before the key is opened, the counterpart of Touch ID.

## Keeping the secrets in your desktop keyring (the Secret Service)

On a Linux desktop, xless can keep its secrets in your keyring, the one that unlocks with your login: GNOME Keyring, KWallet
(KDE Frameworks 5.97 or later) or KeePassXC with its Secret Service integration on. xless talks to it itself, over the
session D-Bus (the Secret Service API, `org.freedesktop.secrets`): there is no helper to install, no `secret-tool` to have,
and no secret is ever on a command line. Choose it in `~/.config/xless/config.yml`:

```yaml
secrets:
  backend: secret-service    # the keyring's default collection (GNOME's "Login")
```

```yaml
secrets:
  backend: secret-service
  collection: Work           # another collection, by its alias or its label (what Seahorse or KWallet Manager shows)
```

Each entry is one item of that collection, made exactly as the [`secret-tool` helper](#keeping-the-secrets-in-your-keyring-or-pass-credential-helpers)
makes it: the attributes `application=xless` and `xless-name=<NAME>`, and the label `xless <NAME> <its kind and IDs as JSON>`,
so `xless secrets list` reads them without reading any secret. **Items the helper wrote are read as they are**, and the other way
round: moving from `backend: helper, helper: secret-tool` to `backend: secret-service` is changing that one line (with the
default collection; the helper uses it too). A secret can be any bytes, of any size (the helper's 8 KiB limit was `secret-tool`'s).

Every `xless secrets` command works the same, and so does everything that reads or writes secrets (`xless ship`, `xless run`
and the stage commands, `xless auth api-key create`, `xless certs create`, `xless keys create`, `xless provision apply`,
`sign bootstrap`, `xless webhooks create`). A few differ:

- `init` creates nothing: it checks that the keyring answers and keeps what it is given (it stores a throwaway entry
  `xless-store-probe.<random>`, reads it back and removes it). Before Apple creates a key it offers once, the account
  commands make the same test write, as [with a helper](#when-the-helper-cannot-keep-a-key-apple-offers-once), and the
  rescue of such a key applies as there.
- `unlock`, `lock` and `xless unlock` have nothing to do, and `--remember` is ignored: the keyring locks and unlocks itself.
- `passwd` is refused: change the keyring's password in Seahorse (Passwords and Keys) or KWallet Manager.
- `xless auth login --across-reboots` is refused ([why](security.md#across-reboots)).

**A locked keyring** is unlocked by the keyring itself: xless asks it to, and it shows its own window for its password (xless
never sees that password). With `--no-input`, or without a display (no `DISPLAY` or `WAYLAND_DISPLAY`: over `ssh`, say), that
window is not asked for: the command stops with exit code 23 and says so. Unlock the keyring first (log in to the desktop, or
unlock it in Seahorse or KWallet Manager), and run it again. xless waits for the window at most 2 minutes, and for any other
answer of the keyring 25 seconds.

**On the bus, the secrets are encrypted**: xless opens the session with `dh-ietf1024-sha256-aes128-cbc-pkcs7` (a key agreed with
the keyring, AES-128), as libsecret does. A keyring that offers only `plain` (secrets in clear on the bus) is refused, unless
you allow it:

```yaml
secrets:
  backend: secret-service
  allow-plain: true          # only for a keyring that offers no encrypted session
```

**When it is not there.** A headless server, a container, `ssh` without a desktop session and WSL usually have no session bus,
or no keyring on it. xless looks for the bus in `DBUS_SESSION_BUS_ADDRESS`, else at `$XDG_RUNTIME_DIR/bus`, and for a keyring
that owns `org.freedesktop.secrets` there; without one, a command that needs it stops with an error that says which, and what to
do: run it in your desktop session, or `secrets: { backend: vault }`. xless never falls back to another store by itself, and
does not start one. Elsewhere than on Linux, `backend: secret-service` is an error.

**Which to choose.** Prefer `backend: secret-service` to the `secret-tool` helper wherever a keyring answers on the session bus:
nothing to install or put on PATH, no size limit, encrypted on the bus, and the same items. Keep the helper for a keyring the
Secret Service cannot reach but libsecret can (KWallet before 5.97 has no Secret Service), and the vault (the default) on a
server, in a container, or where you build code you do not trust natively ([security.md](security.md#with-the-secret-service)).

Two xless commands writing at once take turns under the vault's writers' lock file, as with a helper. To move what the vault holds
into the keyring, or back: [`xless secrets migrate --to secret-service`](#moving-the-secrets-to-another-backend).
What this protects against, and what it does not: [security.md](security.md#with-the-secret-service). Tested against GNOME
Keyring; KWallet and KeePassXC speak the same protocol, and have not been tried ([systems.md](systems.md#linux)).

## Moving the secrets to another backend

`xless secrets migrate` moves what one backend holds to another in one step, either way: from the vault to the Keychain on a
new laptop, back to the vault for a headless machine, from a credential helper to a built-in backend.

```sh
xless secrets migrate --to keychain --dry-run    # what would be copied, skipped and in conflict; nothing read or asked
xless secrets migrate --to keychain --move       # from config.yml's backend; asks the vault's passphrase once
xless secrets migrate --from helper:pass --to vault ASC_KEY_P8@ABCDE12345   # copies only that entry
```

A backend is `vault`, `helper:<name>`, `keychain` (`keychain:<path>` for a keychain file), `windows` or `secret-service`
(`secret-service:<collection>`); `--from` is config.yml's `secrets.backend` by default. A bare `keychain` or `secret-service`
is the one config.yml sets up, when it names that backend (its keychain file, its collection, `allow-plain`). The vault has to
exist first (`xless secrets init`); the other backends need nothing.

- **In memory only.** Each entry is read from the source and written to the target inside the one xless process: never
  through a file, an argument or an environment variable. The source is unlocked once (one passphrase for the vault), the
  target once.
- **Every field.** The value byte for byte, and the name, kind, team, key ID, issuer ID, certificate ID, certificate type,
  role, services, creation and expiry dates. Into the vault, each entry is sealed with all its fields, as `import` seals it.
- **Checked before anything is removed.** The target is test-written first (a throwaway entry stored, read back and removed,
  as before Apple creates a key). After the copy, the target is listed again and every entry is read back from it and compared,
  value and fields. Only then, with `--move` (the default is a copy: the source untouched), is it removed from the source, and
  only if the source still holds what was copied. Before a move between two backends other than the vault, xless also checks
  that they are two stores (an entry written to the target must not show in the source): `backend: helper, helper: secret-tool`
  and `backend: secret-service` keep the same items, and moving between them would remove the only copy. That is refused.
- **Conflicts.** An entry the target has already is left as it is and named, unless it is the same (kind, fields and value):
  then there is nothing to copy, and `--move` removes it from the source. `--replace` overwrites the target's, and says which.
- **Safe to run again.** Stopped at any point (Ctrl-C, a keyring that went away), the same command goes on where it stopped:
  what was copied is found the same. An entry is never in neither store.
- **What does not move.** The saved Apple ID session (`xless-apple-session`) is kept by the vault only: it stays where it is,
  and you sign in again with `xless auth login` once the other backend is in use. An entry the target cannot hold (a value
  that is not text, for a credential helper) is named and left in the source. The command then ends with an error, as it
  does for a conflict, so a script sees that not everything moved.
- **Afterwards** it offers to set `secrets.backend` in config.yml to the target (on a terminal; otherwise it prints the line
  to set), and forgets the vault's unlock if the vault was the source, as `xless secrets lock` does.
- `--no-input` (and CI): whatever either side would ask (the vault's passphrase, a locked keyring's window) is refused with
  exit code 23. `--dry-run` asks nothing.

## Backing up the store

The store holds keys that cannot be downloaded again: Apple offers an API key's or an auth key's `.p8` once, and a
certificate is of no use without the private key xless made for it. Losing them means revoking and creating them again, and
provisioning the apps that use them again. `xless secrets backup` writes them to one file that opens anywhere with a
passphrase of its own; `xless secrets restore` puts them back, into the same backend or another.

```sh
xless secrets backup --out /media/usb/xless-2026-12.xlbackup   # every entry; asks the store's passphrase, then a new one twice
xless secrets backup --check /media/usb/xless-2026-12.xlbackup # asks the backup's passphrase, checks every seal, lists the entries
xless secrets backup --list /media/usb/xless-2026-12.xlbackup  # the same list, without the passphrase and unchecked
xless secrets restore /media/usb/xless-2026-12.xlbackup --dry-run
xless secrets restore /media/usb/xless-2026-12.xlbackup        # into config.yml's backend (--to <backend> for another)
```

- **What is in it.** Every entry of config.yml's backend (`--from <backend>` for another, with the names `migrate` takes),
  or those named: each value byte for byte, with its name, kind, team, key ID, issuer ID, certificate ID, certificate type,
  role, services, creation and expiry dates. The backup also records when it was made, by which xless, from which backend,
  and how many entries it holds. The saved Apple ID session (`xless-apple-session`) is left out: it is short-lived and tied
  to the machine; sign in again after a restore.
- **Its own passphrase,** asked twice on the terminal (at least 8 characters), not the store's: a backup must open without
  the machine, the keychain or the Windows account it came from. It cannot be recovered; keep it apart from the file.
- **The vault's format and cryptography:** each entry sealed with AES-256-GCM under a random data key, every field
  authenticated with it, the data key wrapped under a key derived from the passphrase by scrypt (N = 2^17, r = 8, p = 1).
  Beyond what the vault checks, the backup authenticates its list of entries (how many, in which order, each one's seal) and
  when, by which xless and from where it was made: an entry removed, added, swapped from another backup or reordered, a
  changed field or a truncated file makes the whole backup fail to open, with an error, and nothing is restored from it.
- **The file** is new: an existing file, or a link, at `--out` is refused before anything is asked, and nothing is written
  through a link. It is mode 0600 (on Windows, an access list that names only you). It is read back once written.
- **Restoring** opens the whole backup and checks every seal before anything is written; then each entry is copied as
  [`migrate`](#moving-the-secrets-to-another-backend) copies it (one write, under the target's own lock), then read back
  from the target and compared. An entry the target has already is left as it is, and named, unless it is the same (kind, fields and value);
  `--replace` overwrites it, and says which. An entry the target cannot hold (a value that is not text, for a credential
  helper) is named and left out. Anything left out makes the command end with an error. `--dry-run` opens and checks the
  backup, lists what would be restored, skipped and in conflict, and writes nothing (the target is not unlocked).
  `helper:secret-tool` and `secret-service` keep the same keyring items: restoring into either writes those.
- **Expiry and revocation.** `--check`, `--list` and `restore` name the entries past their recorded expiry. A key revoked at
  Apple since the backup was made is of no use restored: `xless auth api-key list`, `xless certs list` and `xless keys list`
  show what Apple still has.
- **An old backup keeps every key it holds alive** for whoever has the file and its passphrase, as long as Apple accepts the
  key ([security.md](security.md#backups)). Keep backups off the machine, and destroy the old ones once their keys are revoked
  or replaced.
- An xless older than a backup's format refuses it with an error that says to upgrade. A backup's passphrase is always
  typed: with `--no-input` both commands are refused with exit code 23 before anything is read or asked, and without a
  terminal (CI) with an error that says so. `--list` asks nothing.

## The file

The store is `$XDG_DATA_HOME/xless/vault/secrets.vault` (`~/.local/share/xless/vault/secrets.vault` by default), in a
directory of mode 0700, with mode 0600. xless refuses to use it if the directory or the file is a symlink, belongs to
another user, or can be read or written by anyone else; it never fixes the permissions itself. With the default
install prefix that directory is inside the install's `~/.local/share/xless`: running the install line again keeps it,
and removing the install by hand removes it with the rest ([uninstall.md](uninstall.md#uninstall)).

Each entry is encrypted with AES-256-GCM under a random 256-bit data key; the data key is encrypted with a key derived
from the passphrase by scrypt (N = 2^17, r = 8, p = 1, recorded in the file). The names, kinds, IDs and the rest of
each entry's metadata are in clear (so `list` works without the passphrase) but authenticated with the secret, every
field whether it is set or not: an entry whose name, kind or metadata was altered, added or removed in the file fails
to open, with an error, and nothing of it is used. Writes go to a temporary file in the same directory that replaces the store
in one step, under a lock, so concurrent commands do not lose each other's changes and a crash never leaves half a
file.

On Windows the store is `%LOCALAPPDATA%\xless\vault\secrets.vault`, owned by you, with an access list that names only you
([security.md](security.md#windows)). There every command asks the passphrase: `unlock`, `--remember` and the credential helpers are not
there yet. To be asked nothing, keep the secrets [with Windows' own key](#keeping-the-secrets-with-windows-own-key-dpapi-and-credential-manager).

### Store format and older xless releases

The file says which format it has (`"version"`) and the oldest format an xless must know to change it
(`"minimumReaderVersion"`). This release writes format 2. A store made by an earlier release (format 1, where the
type, role and services were authenticated only when set) still opens as it is; the first command that changes the
store with it unlocked (`import`, `passwd`, `xless auth api-key create`, `xless certs create`, …; a remembered
unlock counts, and nothing extra is asked) seals every entry again with all its fields and moves the file to format 2.
Commands that only read it change nothing.

An xless older than a store's `minimumReaderVersion` still reads the entries it knows, but refuses to change the file
(`import`, `rm`, `passwd`, and the account commands that store keys), before asking anything or creating anything at
Apple, with an error that says to upgrade xless (`[config]`, exit 10 from `xless secrets`; `[account]`, exit 20 from
the account commands); the file is left as it was. Fields it does not know are written back unchanged whenever it does
change the file. A key revoked (or a webhook deleted) at Apple before that refusal stays revoked: `xless auth api-key
revoke`, `xless keys revoke`, `xless webhooks delete` and `xless certs revoke` say so, and that the entry is removed with
`xless secrets rm` once xless is upgraded. A [saved Apple ID
session](security.md#across-reboots) is an entry of a format of its own (3): a release that does not know it lists it as
`generic`, keeps it and says that a newer xless wrote it. Releases before format 2 do not open a format-2 store at all ("the secret store is format version 2;
this xless reads version 1"): after an upgrade has moved the store, going back to such a release means restoring a
copy of the old file.

`passwd` encrypts the data key again under the new passphrase; it does not encrypt the entries again (except to move
a store of the first format to format 2). A copy of the old
file (a backup) still opens with the old passphrase, so after a passphrase leak, revoke the keys at Apple too.

## What it protects against, and what it does not

[security.md](security.md) has the whole model: the caches, process hardening, and which host gets what.

The store protects keys at rest: a stolen disk or laptop, a backup or a synced home directory, and other users of the
machine. It does not protect against malware running as you outside what xless starts, while the store is unlocked
([what it can do](security.md#what-an-attacker-who-runs-as-you-can-do)), nor against someone who has both the file and
the passphrase.
