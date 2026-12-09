# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Shive is an Unraid 7.2+ plugin: scheduled ZFS snapshots, age/GFS retention, optional Docker
quiesce/resume, local + SSH replication, and a snapshot browser/restore in the WebGUI. Bash does
the orchestration, PHP holds the decision logic and the GUI backend. `docs/ARCHITECTURE.md` describes
each subsystem and its rules and ends with a compact bug log; read the relevant section before
changing a subsystem, and add a line to the bug log when you fix a non-trivial bug.

## Commands

Lint (what CI's `lint` job runs):

```bash
find src \( -name '*.php' -o -name '*.page' \) -print0 | xargs -0 -n1 php -l
P=src/usr/local/emhttp/plugins/shive
for f in $P/scripts/shive-* $P/scripts/lib/*.sh $P/event/*; do bash -n "$f"; done
shellcheck -S warning -x $P/scripts/shive-* $P/scripts/lib/*.sh $P/event/*
for f in $P/js/*.js; do node -e "new Function(require('fs').readFileSync('$f','utf8'))"; done
xmllint --noout shive.plg
```

`bash -n` does not catch everything: a misplaced `# shellcheck disable` (e.g. before a single
`case` branch) is a shellcheck parse error, so run shellcheck too.

Regression suite: `bash test/run.sh` runs the plugin against the stateful fakes in `test/`
(`zfs`, `zpool`, `docker`, `findmnt`, `ssh`). It must run **as root in a throwaway Linux container**
(it writes under `/boot`, `/var`, `/mnt`) and **in a copy of the checkout** (it `sed -i`s
`test/docker`). Needs php-cli, jq, rsync, python3, procps (`pkill`). With Podman:

```bash
podman run --rm --security-opt label=disable -v "$PWD":/src:ro docker.io/library/ubuntu:24.04 bash -c '
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get install -y -qq php-cli jq rsync python3 procps >/dev/null
cp -a /src /work && cd /work && bash test/run.sh'
```

There is no per-test selection: `run.sh` is one linear script whose sections (`sec "..."`) build
on shared simulator state; each check prints PASS/FAIL and the exit code is non-zero on any FAIL.
To iterate on one area, temporarily trim the script in the container copy. Known noise: under
Podman "dataset restore rsync rc=0, .zfs preserved" fails (`rsync -X` can't set selinux
xattrs); wall-clock-dependent checks can flake under load - re-run before assuming a regression.
New features and bug fixes get a permanent check in `run.sh`. RDX checks live in `test/rdx.sh`
(sourced at the end of `run.sh`) and run against the RDX simulator `test/fakerdx` (dock, cartridges,
cryptsetup, sgdisk, ... - see `test/README.md`). `test/apitest.php GET|POST
'op=...&k=v' [nocsrf]` drives `include/api.php` directly.

Build: `./build.sh [YYYY.MM.DD[a|b|c…]]` (same-day re-releases get a letter suffix) needs GNU tools
(`md5sum`, GNU sed, xmllint, python3); run it in the pinned `python:3.12-slim@sha256:…` container
shown in README.md "Releasing".
It builds a deterministic `build/shive-<ver>-noarch-1.txz`, patches `version`/`pkgMD5` into
`shive.plg`, and writes `build/local/shive.plg` for a `file://` test install. A local build is only
for test boxes - don't commit the `shive.plg` it patched. Releases are made only by the GitHub
workflow `release.yml` (Actions → Release, version as input), which builds once and attaches that
exact file - never rebuild a release elsewhere (MD5s differ across liblzma builds). A local test
`.plg` must be named `shive.plg` or Unraid's `update_cron` won't find the cron file.
Changelog: a user-visible change adds its line to `CHANGES.next.md` in the same commit (English, as
users read it under Plugins); the release workflow moves those lines into `shive.plg` - never edit
its `<CHANGES>` block by hand.

## Architecture

All shipped code lives under `src/usr/local/emhttp/plugins/shive/` (mirrors the Unraid filesystem).

- **Scripts (`scripts/`)**: `shive-run` is the job runner, a state machine
  `PRECHECK → QUIESCE → SNAPSHOT → RESUME → SEND_LOCAL → SEND_REMOTE → PRUNE → DONE` with FINALIZE
  on `trap EXIT`. It calls `shive-send` (one code path for `local:pool/ds` and
  `ssh://user@host:port/ds`), `shive-prune`, etc. `lib/common.sh` is sourced by all of them.
- **Guards**: `shive-run` only knows `guard_prepare/guard_quiesce/guard_resume`;
  `lib/guard-docker.sh` implements them for containers, `guard-none.sh` is no-ops. The core never
  mentions Docker.
- **PHP (`include/`)**: `config.php` (schedules, validation, cron generation, status), `zfs.php`,
  `docker.php` (container → dataset discovery via `docker inspect` + `findmnt`), `retention.php`
  (pure keep/destroy function), `rdx.php` (RDX model), `progress.php` (read-only progress of
  running jobs). Shell scripts reach PHP logic only through `cli.php <command>`;
  the GUI reaches it through `api.php` (GET = read, POST = state-changing, CSRF-checked).
- **GUI**: each `Shive*.page` must `require` `include/head.php` (assets, CSRF token,
  `shive-recover` safety net). Unraid 7.4 renders **all tabs of the group in one page view** (the
  others are only hidden), so every tab's init script runs whenever any Shive tab is open: code
  that means "this tab is open" must check `:visible` (see the keyring ping). `js/shive.js` holds all tab logic;
  `ShiveDashboard.page` + `shive-tile.*` is the dashboard tile.
- **Events (`event/`)**: Unraid array lifecycle hooks - `docker_started` runs recover + catch-up,
  `stopping_svcs` SIGTERMs running jobs so the trap restarts containers before Docker stops.

### Invariants that are easy to break

- **Schedule identity is a random, never-reused 6-hex id** (`used_ids`). Schedule files, cron
  lines, state, locks and log dirs are keyed by the id; the display name is free UTF-8 and must
  never reach a path or shell. Snapshot tags are `shive-<hex>-DDMMYYYY-HHMM`; scripts read the
  prefix from the schedule JSON's `.tag_prefix`, never rebuild it from a literal.
- **One rule, one implementation.** Duplicated PHP/JS/shell rules have repeatedly drifted. The only
  sanctioned pair is `target_for()` in `shive-run` ↔ `shive_target_for()` in `config.php`
  (always `<root>/<basename>`), pinned by a test. Container matching lives only in
  `docker_linked()`; derived schedule fields are stripped only in `shive_strip_derived()`.
- **Containers must always come back up.** `guard_quiesce` records `quiesced=true` in the state
  file *before* the first `docker stop`; `shive-recover` restarts containers for dead PIDs with
  `quiesced && !resumed`. Dry-runs must not set `quiesced`. Background commands must close the
  flock fd (`9>&-`), and `docker stop` runs backgrounded + `wait` so a trapped SIGTERM isn't
  deferred.
- **Shell under `set -o pipefail`**: never `... | grep -q` to decide something (SIGPIPE → false
  failure; a static check in `run.sh` rejects it). Pipe stages that may legitimately match nothing
  need `|| true`.
- **Retention only touches this schedule's tag prefix**, always keeps the newest snapshot, and
  skips snapshots with the ZFS user property `shive:important=1`.
- Replication base selection: resume token → newest shared snapshot (`-I`) → source bookmark
  `#shive-<hex>-bm-<targetid>` (`-i`, verified by GUID via `bm_check`) → full send if target absent
  → refuse otherwise. Never `receive -F` onto live data.
- **Every visible string goes through translation**: `t('…')` in JS, `shive_t('…')` in pages and
  PHP output, `N('…')` for a string stored and translated later; a free-text value (a schedule or
  share name) never does. Messages stay English where they are produced, stored and logged - they
  are translated on the way out (`shive_tr_reply()` in api.php's `reply()`, `shive_tr` in
  `notify()`), by matching them against the formats in `include/lang/de_DE.json`. A new or changed
  text needs its German entry: `php test/i18n.php missing` lists them, the suite checks the catalog
  and that every message it produces translates. One language rule: `shive_lang()`.
- Any value that ends up in a shell command or in the bash-sourced `shive.cfg` is validated
  server-side and quoted (`escapeshellarg`, single-quoted settings).

### On-box paths

Durable config on flash: `/boot/config/plugins/shive/` (`shive.cfg`, `schedules/<id>.json`,
`mappings.json`, `used_ids`, `shive.cron`, `state/*.last.json`) - avoid needless writes (USB wear).
Volatile: `/var/local/shive/` (run state, locks, discovery cache) and `/var/log/shive/<id>/`.
