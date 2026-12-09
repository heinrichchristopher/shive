<img src="icons/shive-color.png" width="96" align="right" alt="Shive">

# Shive – ZFS snapshot scheduling, retention & replication for Unraid 7.2+

[![CI](https://github.com/heinrichchristopher/shive/actions/workflows/ci.yml/badge.svg)](https://github.com/heinrichchristopher/shive/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

**Install** (Unraid → Plugins → Install Plugin):

```
https://raw.githubusercontent.com/heinrichchristopher/shive/main/shive.plg
```

*Deutsche Fassung: [README.de.md](README.de.md)*

Shive takes scheduled ZFS snapshots of any dataset, prunes them by age or GFS policy, optionally
quiesces the Docker containers whose bind-mounts live on the snapshotted datasets, replicates to a
second local pool and/or an SSH host, and lets you browse and restore files, folders or whole
datasets from the WebGUI. Its RDX module adds an offline copy: encrypted removable cartridges
that are backed up when you insert them and then go back into the cupboard.

**Development.** Built in close collaboration with Claude (Anthropic). Architecture decisions,
all testing on real hardware (a live Unraid 7.3.2 box with real ZFS pools and Docker containers,
and an Unraid 7.4 test server with a real RDX dock), and every design and security call were mine;
Claude wrote code under that direction, ran an extensive regression suite against a stateful
simulator, and went through several dedicated QC passes and a full code review.

---

## Contents

- [Why Shive](#why-shive)
- [Screenshots](#screenshots)
- [Installation](#installation)
- [Features](#features)
  - [Schedules](#schedules)
  - [Exclusions](#exclusions)
  - [Snapshot naming and schedule ID](#snapshot-naming-and-schedule-id)
  - [Docker awareness](#docker-awareness)
  - [Replication](#replication)
  - [Retention](#retention)
  - [Snapshot browser and restore](#snapshot-browser-and-restore)
  - [RDX cartridges (offline backup)](#rdx-cartridges-offline-backup)
  - [Dashboard tile, progress and notifications](#dashboard-tile-progress-and-notifications)
  - [Language](#language)
- [How a run works](#how-a-run-works)
- [Safety nets](#safety-nets)
- [Command line](#command-line)
- [Files and locations](#files-and-locations)
- [First-time setup – recommended path](#first-time-setup--recommended-path)
- [Known limitations](#known-limitations)
- [Requirements](#requirements)
- [Repository layout](#repository-layout)
- [Releasing](#releasing)
- [Third-party assets](#third-party-assets)
- [Contributing / running the tests](#contributing--running-the-tests)

---

## Why Shive

Unraid ships with ZFS, but no built-in interface for snapshots, retention and replication. Shive
fills that gap, with three things it particularly cares about:

- **A failed backup never leaves a container down.** The restart is anchored on an `EXIT` trap
  and backed up by a recovery pass that still catches it after a power loss.
- **Pruning can only ever touch its own snapshots.** Every schedule has a fixed ID, and retention
  filters strictly on that ID's naming pattern.
- **Nothing destructive without explicit confirmation**, and every job has a dry-run mode.

---

## Screenshots

Taken from a test server with demo data (Unraid 7.4.1, English language; with Unraid's German
language pack everything is German - see [README.de.md](README.de.md#bildschirmfotos)).

**Schedules** - one card per schedule: when it runs, what it snapshots, where it copies to.

![Schedules](docs/images/en/schedules.png)

**RDX** - a cartridge being backed up, with its progress; the share list says which snapshot each
share is read from.

![RDX tab with a running backup](docs/images/en/rdx.png)

**Dashboard tile** - every schedule and cartridge at a glance, with the overall traffic light and
the progress of what is running.

![Dashboard tile](docs/images/en/tile.png)

**Snapshots & Restore** - the snapshots of a dataset; ★ keeps one for good, the folder icon opens
it for browsing and restoring.

![Snapshots & Restore](docs/images/en/browser.png)

**History & Logs** and **Keyring** (key store checks, passphrase profiles, the keys of every
cartridge):

![History & Logs](docs/images/en/history.png)
![Keyring](docs/images/en/keyring.png)

---

## Installation

Via Unraid's Plugins page, using the URL above.

For a local test without a GitHub release (`build.sh` needs GNU/Linux tools - `md5sum`, GNU `sed`,
`xmllint`, `python3`; without them, build in the container shown under [Releasing](#releasing)
first, the rest is the same):

```bash
./build.sh                                   # builds the .txz, validates and updates shive.plg,
                                             # also writes build/local/shive.plg (a file:// URL)
mkdir -p /boot/config/plugins/shive
cp build/shive-*.txz /boot/config/plugins/shive/
cp build/local/shive.plg /boot/config/plugins/
plugin install /boot/config/plugins/shive.plg
```

The local `.plg` **must** be named `shive.plg`: Unraid's `update_cron` only scans directories
named after the installed plugin (derived from `/var/log/plugins`). A different name like
`shive-local.plg` would leave the cron file unnoticed - Shive falls back to the dynamix directory
and warns in the Schedules tab in that case, but the correct name is cleaner.

Afterwards reachable at **Settings → Shive**. Uninstalling deliberately leaves schedules and
settings under `/boot/config/plugins/shive/` in place.

---

## Features

### Schedules

A schedule consists of one or more source datasets, a frequency, and retention rules. Multiple
independent schedules are supported.

| Setting | Meaning |
|---|---|
| **Datasets** | Multi-select with a filter field. Optionally recursive, in which case child datasets are included in the same, simultaneous snapshot. Individual child datasets can be excluded from that (see below). |
| **Frequency** | hourly, daily, weekly, monthly, or a custom cron expression |
| **Name** | free-form text up to 64 characters, changeable any time - slashes, umlauts and special characters are fine, e.g. `pin/kilderkin – data`. Names need not be unique. |
| **Enabled** | disabled schedules produce no cron entry |

Cron entries are regenerated in full on every save, so duplicates cannot occur. Renaming only
moves the schedule file; history, logs and the cron entry stay put, because they're keyed by the
ID, not the name.

### Exclusions

Recursive schedules can leave individual child datasets out - useful for large, re-downloadable
data such as model files or caches. Two levels:

- **Exclude from the snapshot** - the dataset gets no snapshot at all. Saves space on the source,
  but leaves you without a local restore point for it.
- **Additionally skip when sending**, configured per target - the snapshot is still taken (local
  restore point intact), only that target doesn't receive it. Typical case: keep it on the fast
  local SSD, but don't push it over the wire to the remote.

The per-target lists are **additive** to the snapshot exclusions: something that never gets a
snapshot can't be replicated anywhere anyway. Excluding a dataset always excludes everything
below it too. Only child datasets that actually exist under the selected sources are offered -
otherwise a typo would silently exclude nothing.

Under the hood: since `zfs snapshot -r` has no exclude option, Shive passes every wanted dataset
to a single `zfs snapshot` call when exclusions are in play - that form is atomic too, so all
datasets keep the identical point in time. Sending drops `-R` for the same reason and transfers
each dataset on its own (parents before children), incrementally as before.

### Snapshot naming and schedule ID

Every schedule gets a random six-digit hex ID when it's created. Snapshots are named:

```
kilderkin/archive@shive-5f946c-09092026-0300
                  └──┬──┘ └──┬─┘ └────┬────┘
                  prefix    ID   date-time
```

The ID is **immutable** and **never reused** - not even after a schedule is deleted. Every ID ever
handed out is recorded in `used_ids`. Two benefits follow:

- Renaming a schedule leaves its existing snapshots untouched.
- A newly created schedule can never inherit and prune an old one's snapshots.

If a manual run lands in the same minute as an existing snapshot, Shive appends the seconds
(`-SS`) once rather than letting the run fail.

### Docker awareness

Enabled per schedule. When on, Shive determines which containers have their data on the target
datasets, stops **only the ones currently running**, takes the snapshot, and starts **exactly
those** back up - immediately after the snapshot, not after replication. Downtime is therefore
seconds, even if the subsequent transfer takes an hour.

The container → dataset mapping is discovered automatically:

```
docker inspect  →  bind-mount paths
                →  /mnt/user/... is rewritten to /mnt/<pool>/...
                →  findmnt -T <path>  →  the actual dataset
```

The result is visible in the **Containers** tab. If a path can't be resolved, the dataset can be
entered there manually; containers that must never be stopped can be set to "ignore".

Without Docker awareness the snapshot runs straight through - containers are never touched.

**Start order and wait.** The Containers tab shows every container with its Unraid icon in two
lists: the **sequence**, sorted by drag & drop (or the arrow buttons / <kbd>Alt</kbd>+<kbd>↑</kbd>/<kbd>↓</kbd>),
and the containers **not in the sequence**. Containers come back up top to bottom - the ones
without a position first, alphabetically - and are **stopped in the exact reverse order**, since
whatever starts last depends on what came before it: `paperless-redis` above `paperless-ngx`
starts redis first and stops the app first. In `mappings.json` the position is stored as
`order` (10, 20, 30, … - unordered containers have none). The wait pauses that many seconds before the next container starts, for a dependency that
needs a moment to become ready; it is skipped after the last one. Both are properties of the
container, so they apply to every schedule it appears in.

### Replication

Two independent targets per schedule:

- **Local backup target** - a dataset on another pool, typically a separate SSD.
- **Remote backup target** - an SSH host (`user@host:port/pool/dataset`).

Both take only a **root** (e.g. `pool/backups`), never a literal destination path. Shive creates
one target dataset per source dataset underneath it automatically, named after the source's last
path component: source `pin/appdata` + root `minikeg/backup` yields the actual target
`minikeg/backup/appdata`. This lets several schedules share one root without colliding, and
`zfs receive` never has to write into a dataset that already exists (which ZFS refuses outright).
If the root itself doesn't exist yet, the editor shows a one-click "create it now" hint - it only
ever creates the root, never the target dataset itself, which comes into being naturally on the
first real transfer.

Both targets receive snapshots via `zfs send -I`. The `-I` transfers **every intermediate
snapshot** since the target's last known state - a weekly sync of daily snapshots therefore
brings across all seven, not just the newest. The target ends up with full, independent snapshots
and its own retention; if the source pool is lost, the complete history still exists there.

**An independent schedule per target** (optional): daily snapshots, but only sync to the remote
host on Sundays. Shive then generates two cron lines - the snapshot job skips that target, a
separate send job catches it up. The send job takes **no** new snapshot and touches **no**
containers - it uses the newest one that already exists.

How the base for an incremental send is chosen:

1. Interrupted stream on the target? → resume with `zfs send -t <token>`
2. Newest shared snapshot → `-I` from there
3. Otherwise: bookmark on the source → `-i` from there
4. Target doesn't exist yet → full send
5. Target exists but shares nothing → abort with a clear message (never a silent overwrite)

The **bookmark** is why source retention and replication never conflict: it takes up no space,
but survives the snapshot's deletion and continues to serve as the base.

Received with `-u -s -o readonly=on` and without `mountpoint`, `canmount`, `sharenfs`, `sharesmb`,
so the backup never mounts over live data and a later browse doesn't block the next sync.

### Retention

Configurable independently for **source**, **local target** and **remote target**. Two modes:

| Mode | Behaviour |
|---|---|
| **Age** | deletes everything older than N days |
| **GFS** | keeps the newest snapshot per hour / day / calendar week / month |

GFS tiers count **calendar buckets that contain snapshots**, not elapsed time. "7 daily" means:
the newest snapshot from each of the last seven days *that have a snapshot at all*. If the server
was off for three days, this creates no gaps - the tiers count what exists. Because a snapshot
belongs to its calendar day permanently, the classification also always comes out the same
regardless of when it's checked, and daylight saving transitions don't matter.

The **hourly tier** defaults to 0 and only makes sense for hourly (or more frequent) schedules: on
a daily schedule, "24 hourly" would simply keep 24 daily snapshots, since each falls in its own
hour.

In general:

- **Only** snapshots carrying the schedule's own prefix are ever considered.
- The newest snapshot is always kept.
- **Snapshots marked important (★) are never deleted** and don't consume a GFS slot either -
  they sit entirely outside the policy.
- Age comes from the ZFS `creation` property, never from the name.
- The **Prune preview** button shows, before anything is actually pruned, whether each snapshot
  would be kept or deleted - and which tier is holding it. Nothing is deleted by the preview.

### Snapshot browser and restore

The **Snapshots & Restore** tab lists and browses snapshots from the source, the local target and
the remote target.

- Mounted datasets are read directly via `.zfs/snapshot/<name>/` - no clone, nothing to clean up.
- Unmounted datasets (backup targets) get a read-only clone from Shive, removed automatically on
  close or once its TTL expires.
- Child datasets show up as empty folders inside their parent's snapshot - their data lives in
  their own snapshots. Shive flags this and links straight there.

Individual snapshots can also be managed directly from there:

- **★ Mark as important** - the snapshot is never touched by retention. Stored as the ZFS
  property `shive:important` on the snapshot itself, so it's visible outside Shive too
  (`zfs get shive:important …`). The flag is applied to **every copy immediately** - source,
  local target and remote - because each location prunes independently. If a target is
  unreachable at the time, that's reported and reconciled automatically on the next replication
  run (the source is authoritative). The click works in both directions: setting it on a target
  copy also lands on the source.
- **Delete** - a single snapshot, optionally including the same-named snapshots on child
  datasets. Requires explicit confirmation; if the snapshot still has a clone (e.g. an open
  browse view), Shive aborts with a clear message instead of a raw ZFS error.

Three restore paths:

| Path | Behaviour |
|---|---|
| **File / folder** | `rsync -aHAX`; **as a copy** next to the target by default (`<dest>.shive-restore-<timestamp>`), overwrite only after explicit confirmation |
| **Whole dataset** | Default: rsync copy-back (snapshot history is preserved). Advanced: `zfs rollback -r` - fast, but destroys every newer snapshot |
| **Disaster recovery (DR)** | receives a snapshot from a backup target into a **new** dataset; live data is never touched, the swap afterwards is a deliberate `zfs rename` |

Before any destructive restore, Shive automatically takes a `shive-prerestore-*` snapshot. If the
target dataset has linked containers, they're stopped and restarted around it - regardless of
whether the schedule itself has Docker awareness enabled.

### RDX cartridges (offline backup)

Insert a cartridge, Shive backs it up, ejects it, and the cartridge goes back into the cupboard -
out of reach of ransomware, a broken pool or a mistake that already reached every online copy.

- **Encrypted**: LUKS2 with a ZFS pool on every cartridge. The automatic backups use a key file kept
  in a key store on an encrypted pool; an 8-word passphrase per profile, shown once and never
  stored on the server, opens every cartridge without the server - `RECOVERY.txt` on each cartridge
  explains how on any Linux live system.
- **Which state**: a fresh snapshot taken when the cartridge is inserted, or - for datasets of a
  Docker-aware schedule - that schedule's newest snapshot, taken with the containers stopped.
  Folders without ZFS are copied live, in passes. The share form says which applies.
- **Brake and space**: a dry run first; mass deletions or changes stop the share (release once if
  intended), a space forecast stops before a cartridge is overfull. On the cartridge the current
  state and one predecessor are kept as snapshots.
- **Never formats on its own**: a cartridge is set up only in the wizard, on the registered dock,
  after typing its label. Only a fully successful run ejects; otherwise the cartridge stays in the
  drive, closed, with an alert.
- **Robust**: an array stop, a pulled cartridge or a crash in the middle of a backup are cleaned up
  (watchdog, marker, rescue on the next insertion); shares can be spread over a set of cartridges;
  reminders for cartridges that were not inserted for a while.
- **Retiring**: when a cartridge is taken out of service you choose what becomes of its data -
  keep it (the passphrase still opens it), make it unreadable (erase the encryption header), or
  overwrite it completely in the background (`shred`, only ever on the registered dock, stopped at
  once if the medium is changed).

Setup, the run in detail, restore and settings: [docs/RDX.md](docs/RDX.md).

### Dashboard tile, progress and notifications

The tile on the main dashboard shows, per schedule, status, the time of the last run, the state of
each send target, one line per RDX cartridge, and an overall traffic light (OK / warning / error)
that also turns red when a cartridge's last backup failed, was braked or ran out of space. It
refreshes every 30 seconds without a page reload.

**Progress.** A running job shows a bar - on the dashboard tile, on its card in the Schedules and
RDX tabs and in History: what it is doing ("copying to the local target", "copying photos"),
dataset or share *n of m*, percentage, amount, speed and time left. Sends report what `zfs send`
measures against its own size estimate; RDX copies are measured against the dry run. While a job
runs the bars update every 3 seconds.

Notifications go through Unraid's own system - **one per run**, never one per dataset or
container:

| Case | Level |
|---|---|
| Run succeeded | normal (can be turned off) |
| Send skipped, pruning failed | warning |
| Snapshot failed | alert |
| **Container failed to restart** | alert, with its own event name for filtering |

**History & Logs** lists every run with its log, the RDX backup runs and the logs of RDX setup and
retiring, the keyring and the overwriting of cartridges.

### Language

Shive follows Unraid's display language: with the German language pack installed and active,
the tabs, the dashboard tile, all messages and the notifications are German; with any other
language they are English. Log files always stay English, so they can be searched and shared.

---

## How a run works

```
PRECHECK → QUIESCE → SNAPSHOT → RESUME → SEND LOCAL → SEND REMOTE → PRUNE → DONE
              │          │          │           │             │
              └──────────┴──────────┴───────────┴─────────────┴──► FINALIZE (always)
```

- **Precheck**: array started, pools present and healthy, remote reachable. If a target is
  unavailable, only its send is skipped - the snapshot happens regardless, and the run ends as a
  warning.
- **Quiesce** records that containers were stopped before the first `docker stop`. If the run
  aborts after that point, the safety net knows containers need to come back up.
- **Resume** happens right after the snapshot.
- **Prune** only runs after resume, and only on a successful snapshot - a pruning failure can
  therefore never leave a container down.
- **Finalize** is anchored on a `trap` and always runs: bring containers back up, write status,
  send one notification.

---

## Safety nets

| Situation | Response |
|---|---|
| Script crashes, is killed, power loss | `shive-recover` finds runs with no live process whose containers are still stopped, starts them, and reports "recovered". Runs on Docker start, before every job, on every visit to the Shive page, and on install. |
| Array is stopped | Running jobs receive SIGTERM while Docker is still up - the `trap` brings containers back before Docker itself shuts down. |
| Two runs of the same schedule | `flock` per schedule; the second one is skipped. |
| Two sends to the same target | its own lock per target dataset. |
| Target snapshot already exists | the send is skipped as "nothing to do". |
| Target has a snapshot newer than the base | a clear error instead of a rejected stream. |
| Missed runs (server was off) | optional catch-up on Docker start, relative to the schedule's own age, never to an assumed-infinite one. |
| Restore clones on pool export | removed automatically on unmount. |
| Array stopped during an RDX backup | the run is stopped by its process id, the cartridge exported and closed, it stays in the drive with an alert. |
| RDX cartridge pulled mid-backup | a watchdog ends the run with an alert; the next insertion closes the stale state properly and backs up again. |

---

## Command line

```bash
shive-run <id|name> [--dry-run] [--force] [--no-prune]
          [--send-only local|remote]      # no snapshot: send the newest existing one
          [--no-send | --no-send-local | --no-send-remote]

shive-send --sched <id> --from pool/ds@snap \
           --to local:pool2/ds | ssh://user@host:22/pool/ds [--recursive] [--dry-run]

shive-prune --sched <id> --location source|local|remote --dataset <ds> \
            [--target ssh://…] [--recursive] [--dry-run] [--json]

shive-snapshot flag|unflag|destroy --snapshot <ds@snap> [--target …] [--recursive] [--yes] [--dry-run]
shive-restore stage|unstage|file|dataset|dr …          (see the script's own header)
shive-recover [--quiet]
shive-discover [--refresh]

shive-rdx-run [--no-eject] | release | eject | recover | remind   # RDX - see docs/RDX.md
shive-rdx-init | shive-rdx-keys | shive-rdx-retire | shive-rdx-shred …
```

`--dry-run` logs every command that would change something, without running it.

---

## Files and locations

| Location | Content |
|---|---|
| `/boot/config/plugins/shive/shive.cfg` | global settings |
| `/boot/config/plugins/shive/schedules/<id>.json` | one file per schedule |
| `/boot/config/plugins/shive/mappings.json` | manual container overrides |
| `/boot/config/plugins/shive/state/<id>*.last.json` | compact status of the last run |
| `/boot/config/plugins/shive/used_ids` | every ID ever assigned (never reused) |
| `/boot/config/plugins/shive/shive.cron` | generated cron lines |
| `/var/local/shive/` | runtime state, locks, discovery cache (volatile) |
| `/var/log/shive/<id>/` | per-run logs (volatile, path configurable), capped at the newest 200 per schedule |
| `/boot/config/plugins/shive/rdx/` | RDX settings, passphrase profiles (no secrets), cartridges and shares |
| key store (a folder on an encrypted pool) | RDX key files, LUKS header backups, passphrase verifiers |

Everything durable lives on the USB flash drive and survives reboots; runtime clutter deliberately
lives in RAM, both to keep it out of the way and to keep writes to the flash drive low. Retired
run-state files are capped at the newest 50 for the same reason - both caps are enforced by
`shive-recover`, which already runs regularly.

---

## First-time setup – recommended path

1. **Create scratch objects** instead of aiming straight at `appdata`:
   ```bash
   zfs create pin/shivetest && zfs create pin/shivetest/child
   docker run -d --name shivetest -v /mnt/pin/shivetest/child:/data alpine \
     sh -c 'while true; do date >> /data/log; sleep 2; done'
   ```
2. **Create a schedule**, enable Docker awareness, set a local target.
3. **Run a dry run** and read the log. The "linked containers" line names exactly the containers
   that would be stopped for real.
4. **Run for real**, then check: snapshots exist on source and target, a bookmark was created,
   the container is running again.
5. **Run a second time** - the log must show "incremental base".
6. **Practice failure paths**: export the target pool (the run must end as a warning, the
   snapshot must still be taken), kill a job with `kill -9` and call `shive-recover`.
7. **Test a restore**: bring back a file as a copy, then as an overwrite.
8. **Look at Prune preview** and check it matches your own expectation.
9. Only then create the real schedule and enable the remote target.

More detail in [`docs/TESTING.md`](docs/TESTING.md).

---

## Known limitations

- **Docker Compose stacks**: Shive does not read the stack's `depends_on`. Containers are stopped
  and started one by one, in the start order set in the Containers tab (unordered ones first,
  alphabetically) - put the containers of a stack into the sequence to keep their dependencies.
- **Bind mounts through `/mnt/user`** can only be resolved if the same path exists on a pool.
  Otherwise, the manual entry in the Containers tab helps.
- **Multiple source datasets in one schedule** land as `<target>/<last-path-component>` - those
  last path components must be unique.
- **The schedule name is a pure label** - storage is keyed by the ID (`<id>.json`). Two schedules
  may share a name; they're told apart by ID.
- **The remote host** needs key-based SSH login without a password prompt, plus `zfs`, `find` and
  `rsync` on its PATH. Setting up the key happens outside the plugin.
- **RDX**: a process that hangs in the kernel after a cartridge was pulled mid-write can only be
  cleared by a restart (Shive says so in its alert; the cartridge's previous state is safe).
  Folders without ZFS are copied live and are only as consistent as their last pass.

---

## Requirements

Unraid 7.2 or newer (responsive WebGUI structure, ZFS 2.3). Binaries used: `zfs`, `zpool`, `jq`,
`docker`, `php`, `rsync`, `flock`, `findmnt`, and for RDX `cryptsetup`, `sgdisk`, `mkfs.exfat`,
`blkid`, `at`, `shred` - all included with Unraid.

---

## Repository layout

```
shive.plg                       installer manifest
build.sh                        builds the .txz package and patches version/MD5 into shive.plg
.github/workflows/              ci.yml (lint + regression suite), release.yml (builds and publishes a release)
src/usr/local/emhttp/plugins/shive/
  Shive*.page                   WebGUI (Settings → Shive; tabs) + ShiveDashboard.page (tile)
  include/config.php            schedules, cron generation, status aggregation
  include/zfs.php               read-only zfs/zpool listing, local + ssh
  include/docker.php            container → dataset discovery, manual overrides
  include/retention.php         age / GFS classification (pure function)
  include/cli.php               CLI used by the scripts (shared logic with the GUI)
  include/api.php               AJAX endpoint
  include/progress.php          progress of running jobs (read-only, for the tabs and the tile)
  include/rdx.php               RDX model: cartridges, shares, assignment, key store, brake, fill
  include/i18n.php, lang/       German translation (messages translated on the way out)
  scripts/shive-run             job runner (state machine, trap-based container resume)
  scripts/shive-send            send/receive abstraction (local:… or ssh://…)
  scripts/shive-prune           retention executor
  scripts/shive-snapshot        manual per-snapshot flag/unflag/destroy
  scripts/shive-restore         stage / file / dataset / DR restore
  scripts/shive-recover         crash safety net, clone + log/state housekeeping
  scripts/shive-rdx-{run,init,keys,retire,shred,trigger}   RDX backup run, setup, keys, retire, overwrite, udev hook
  scripts/lib/{common,guard-none,guard-docker,rdx}.sh
  event/{started,docker_started,stopping_svcs,unmounting_disks}   Unraid array lifecycle hooks
docs/RDX.md                     the RDX module for users: setup, run, restore, settings
docs/ARCHITECTURE.md            how it works, the rules per subsystem, decisions, bug log
docs/TESTING.md                 manual tests on a live box, RDX on a server with a dock, what was verified
test/                           regression suite + stateful simulator (zfs, docker, ssh, RDX dock) - see test/README.md
icons/                          logo sources (colour = README, line-art = source of the plugin's images)
```

---

## Releasing

Releases are built on GitHub by the **Release** workflow (`.github/workflows/release.yml`), never
on a local machine:

1. Along the way, every user-visible change adds its line to `CHANGES.next.md` (`- ...`, English,
   as Unraid users read it under Plugins). That file is the changelog of the next release; merge it
   into `main` with the changes. Leave `shive.plg` alone - the workflow writes the changelog entry,
   `version` and `pkgMD5`; do not commit a `shive.plg` a local test build has patched.
2. On GitHub: **Actions → Release → Run workflow**, branch `main`, enter the version. Tick
   **Only test and build** for a dry run: nothing is published, and the package can be downloaded
   from the run (artifact) to try it on a test box first.
3. The workflow checks the version (format, not in the future, newer than the current one, notes in
   `CHANGES.next.md`, not released yet), runs lint and the regression suite, puts the notes as
   `###<version>` into the `<CHANGES>` block of `shive.plg`, builds the package once in a pinned
   container, commits `shive.plg` with the new changelog entry, version and MD5 together with the
   emptied `CHANGES.next.md`, tags it, creates the GitHub release with the package attached (the
   notes become the release notes) and only
   then pushes `main` - so no Unraid server sees a new `.plg` before its package exists. At the end it
   downloads the published package and compares its MD5 with `shive.plg` on `main`.

The package is never rebuilt anywhere else: identical sources can give different bytes with another
liblzma build, so the MD5 in `shive.plg` belongs to this one file by construction
([docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), "Build, install, release").

**Local test build** (for a test box, see [Installation](#installation)), in the same container
image as the workflow:

```bash
podman run --rm -v "$PWD":/src -w /src \
  docker.io/library/python:3.12-slim@sha256:4a68d3169325c47e1bafbb86425220f03fbdff6f079a419e8d39407183288217 \
  bash -c 'export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq libxml2-utils >/dev/null && bash ./build.sh <version>'
git checkout shive.plg     # the build patched version and MD5 into it - not for committing
```

The digest pins the `linux/amd64` image (GitHub's runners are amd64); on SELinux hosts add
`--security-opt label=disable`. On Linux with `python3`, `xmllint` and GNU tools, `./build.sh
<version>` also works directly.

Versions are calendar dates (`YYYY.MM.DD`); further releases on the same day get a letter suffix:
`YYYY.MM.DDa`, `…b`, `…c`, and so on (Unraid compares plugin versions as strings, so `2026.11.22a`
sorts after `2026.11.22`).

## Third-party assets

The logo is the "Cask" icon by [justicon](https://www.flaticon.com/authors/justicon) from
[Flaticon](https://www.flaticon.com/free-icon/cask_2617498), used under their Free License
(attribution required) - see [NOTICE.md](NOTICE.md).

## Contributing / running the tests

`bash test/run.sh` runs the regression suite against a stateful simulator of ZFS, Docker, SSH and
an RDX dock - no Unraid, no real pools and no dock required. It needs `php-cli`, `jq`, `rsync`,
`python3` and `pkill` (from `procps`), and must run as root in a throwaway container, in a *copy*
of the checkout: it writes under `/boot`, `/var` and `/mnt` and patches `test/docker` in place.
CI runs it on every push. For example with Podman (`label=disable` only matters on SELinux hosts):

```bash
podman run --rm --security-opt label=disable -v "$PWD":/src:ro docker.io/library/ubuntu:24.04 bash -c '
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get install -y -qq php-cli jq rsync python3 procps >/dev/null
cp -a /src /work && cd /work && bash test/run.sh'
```

Known: under Podman the check "dataset restore rsync rc=0, .zfs preserved" fails, because `rsync -X`
cannot set `security.selinux` extended attributes in the container; the restored content is
correct. Details, helpers and the fakes: [test/README.md](test/README.md).
