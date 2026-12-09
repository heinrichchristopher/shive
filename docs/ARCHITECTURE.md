# Shive – Architecture

How Shive works and the rules that keep it correct, per subsystem, as it is now. The last section
is a compact log of the bugs found so far; the long write-ups of the individual rounds are in the
git history of this file (before 2026-11-29).

All shipped code lives under `src/usr/local/emhttp/plugins/shive/`. Bash orchestrates, PHP holds
the decision logic and the GUI backend; scripts reach PHP only through `include/cli.php`, the GUI
only through `include/api.php` (GET = read, POST = state-changing, CSRF-checked).

---

## 1. Core

### Job runner (`shive-run`)

```
INIT → PRECHECK → QUIESCE → SNAPSHOT → RESUME → SEND_LOCAL → SEND_REMOTE → PRUNE → DONE
                    │           │          │          │            │
                    └───────────┴──────────┴──────────┴────────────┴──► FINALIZE (trap EXIT)
```

- The state file `/var/local/shive/state/<id>.json` is rewritten after every phase. FINALIZE
  reads everything it needs for the notification first, then writes the last status and retires
  the state file as `*.done.json`.
- Containers always come back: `guard_quiesce` records `quiesced=true, resumed=false` **before**
  the first `docker stop`; FINALIZE always calls `guard_resume`. `shive-recover` restarts the
  containers of a state file whose pid is dead and that has `quiesced && !resumed`, and writes a
  `crashed` status. It runs at `docker_started` (at `started` only when Docker is disabled), on
  plugin install, before every job and on every Shive page view, under its own `flock`.
- `docker stop` runs in the background and the runner `wait`s for it: bash defers a trapped signal
  until a *foreground* command returns, but `wait` returns at once. Every background command closes
  the schedule's lock fd (`9>&-`), or an orphan keeps the lock and the next run is skipped silently.
  `guard_resume` retries a failed start from FINALIZE (`RESUME_RETRY_DELAY`); a later success clears
  the error and leaves a warning.
- PRUNE runs after RESUME and only after a successful snapshot, so pruning can never keep a container
  down. Locks: `flock` per schedule (a second run is skipped) and per target dataset.
- A missing source dataset is skipped with a warning; the run fails only when no source is left. A
  missing target root or an unreachable host skips only that send (`warning`).
- Snapshot name `shive-<id>-DDMMYYYY-HHMM`, chosen after the dataset list is built and checked for a
  same-minute collision on every dataset of it (then `-SS` is appended once).
- **Dry runs** log every changing command as `DRY-RUN:`, never set `quiesced`, show the start plan
  anyway, and remove their state file on exit (a killed dry run must not look like a crashed run).
- Backup runs and dataset restores exclude each other (`active_runs()`).
- **Own send schedules**: with `own_schedule` on a target, the snapshot job gets `--no-send-<loc>`
  (also honoured on a manual run) and a second cron line runs `--send-only <loc>`: no snapshot, no
  containers, the newest existing snapshot is sent (`-I` carries the ones in between). Own flock and
  status file (`<id>.send-<loc>.last.json`); the tile merges both.

### Schedules: identity, files, validation, cron

- **Identity is a random 6-hex id** (`shive_new_id()`), checked against the append-only `used_ids`,
  so it is never reused, not even after a delete. It keys the schedule file
  (`schedules/<id>.json`), cron lines, state, locks and log dirs. Only ids of existing schedule files
  are accepted from a request. Renaming is an ordinary save.
- **The name is free UTF-8** up to 64 characters (control characters and invalid UTF-8 refused). It
  never reaches a path or a shell, is escaped at display time and never goes through `t()`.
- `created` (immutable) lets catch-up measure a never-run schedule from its creation, not from
  "infinitely overdue". Catch-up runs at `docker_started` when `CATCHUP_ON_START` is on.
- List fields are taken verbatim on save (`array_replace_recursive` merged lists by index). Derived
  fields (`tag_prefix`, `cron_expr`, `exclude_effective`, `exclude_auto`, …) are removed only in
  `shive_strip_derived()`. Scripts read the tag prefix from the schedule JSON (`.tag_prefix`).
- **Server-side validation** of everything that reaches a shell or ZFS: source and target datasets
  (shape, no `..`), host, user, port, frequency/time/weekday/day/custom cron
  (`shive_timing_errors()`, also for a target's own schedule), exclude properties (property names
  only), exclusions (see below). Two schedules may not write into the same `<root>/<basename>`.
  Settings (`shive.cfg`, sourced by bash) are validated per key and written single-quoted.
- **Cron**: the whole file is regenerated on every save, written to flash only when it changed.
  Unraid's `update_cron` only scans the config directories of installed `.plg` names (from
  `/var/log/plugins`), so `shive_cron_install()` verifies the entry reached `/etc/cron.d/root` and
  otherwise falls back to `plugins/dynamix/shive.cron` (removed again when not needed); the
  Schedules tab warns then. cron's PATH lacks `/usr/sbin` and `/sbin`, so `common.sh` appends them.

### Containers (`include/docker.php`)

- Discovery: `docker inspect` bind sources (separator `|SHIVE|`, rc checked) → `/mnt/user/<x>`
  rewritten to `/mnt/<pool>/<x>` → `findmnt -no SOURCE,FSTYPE -T` → dataset when FSTYPE is zfs; a
  bind of a subdirectory reports `dataset[/subpath]`, everything from `[` is cut. Cached 5 min in
  `discovery.json`. `mappings.json` holds per-container overrides: `datasets`, `ignore`, `order`,
  `wait`.
- `docker_linked()` is the only matching rule: a container is linked when one of its datasets
  equals a source or (recursive) lies below it, minus excluded datasets. The run, the API and the
  editor preview (unsaved datasets and exclusions) all use it. A dataset restore quiesces the users
  of that dataset even if it is excluded from the schedule.
- **Start order**: ascending `order`, unordered first, name-stable; stop is the exact reverse
  (derived, not configured). `wait` pauses after a container, never after the last one. Values are
  clamped in `docker_mappings_save()`. The GUI's drag & drop list stores position *i* as
  `order = (i+1)*10` (step 1 above 99 containers; clamped to 999); the storage format is unchanged.
  Drag & drop uses pointer events (works on touch), with buttons and Alt+arrows for keyboards.
- **Icons** (`op=icon`, the one non-JSON op) come only from Unraid's local icon cache, never from the
  network: the name must be a Docker name (no `/`, no leading `.`), the file a real PNG under 1 MiB.

### Replication (`shive-send`)

- One code path for `local:pool/ds` and `ssh://user@host:port/ds`; `t_exec` runs a command on the
  target.
- **Targets are roots**: the destination is always `<root>/<basename of source>`. The only rule
  implemented twice is `target_for()` (shell) ↔ `shive_target_for()` (PHP), pinned by a test. A
  missing root is created only on request in the editor (`target_parent_create`, POST), never
  silently by a run.
- **Base selection**: resume token → newest shared snapshot (`-I`) → source bookmark
  `#shive-<id>-bm-<targetid>` (`-i`, verified by GUID in `bm_check`) → full send when the target is
  absent → refuse otherwise. Never `receive -F` onto live data. A bookmark exists on every dataset of
  the tree and is refreshed after each successful send (not on a no-op).
- `bm_check` compares GUIDs: the bookmark's origin gone from the target, or a foreign snapshot newer
  than it, each get their own explanation and recovery step (reset replication / destroy that
  snapshot) - `zfs receive` is not attempted, and the reason reaches the recorded error
  (`send_failure_reason()`). "Already on the target - nothing to send" is decided by GUID, not by
  name (names only carry the minute). A resume token that cannot complete names `zfs receive -A`;
  hints name the remote host.
- Receive with `-u -s -o readonly=on` and `-x` for `mountpoint canmount sharenfs sharesmb`
  (configurable), so a backup never mounts over live data. `-R` for recursive schedules, raw `-w`
  for encrypted sources. With exclusions each dataset is sent on its own, parents first.
- `sync_flags` writes the source's `shive:important` to every shared snapshot on the target on every
  run, the no-op path included (source is authoritative).
- Snapshots named `shive-<RDX cartridge id>-…` that an `-I` stream carried along are destroyed on the
  target right after the receive (`cli.php rdx-ids`).
- Trees are read with `mapfile`: Unraid creates a dataset per share, and share names may contain
  spaces.

### Exclusions

- Two levels: `exclude_datasets` on the schedule (no snapshot at all) and per target (snapshot taken,
  not sent there). Target lists are additive; `exclude_effective` is derived per target at load time,
  never persisted.
- `zfs snapshot -r` cannot exclude, so with exclusions every wanted dataset goes into **one**
  `zfs snapshot` call (still atomic). Without exclusions the `-R` path is used unchanged.
- Validation refuses exclusions that are not below a source, that are a source, that do not exist,
  or that are set on a non-recursive schedule (skipped when ZFS does not answer, so a stopped array
  cannot block a save). A dry run decides by the configured list (`EXCLUDE_SNAP`), not by the
  snapshot that a dry run never made.
- The RDX key store is excluded automatically from every recursive schedule above it
  (`exclude_auto`, never persisted); a schedule on the key store is refused.
- GUI: the per-target lists only offer datasets that still get a snapshot; the exclusion boxes are
  styled as a red minus, not a checkmark.

### Retention (`include/retention.php`, `shive-prune`)

- Only snapshots with the schedule's own prefix are considered; the newest is always kept; age comes
  from `creation`. GFS walks newest first, the first snapshot of an hour / day / ISO week / month
  claims the bucket while the tier has quota - tiers count buckets that contain snapshots, so
  `hourly` (default 0) only makes sense on hourly schedules. Buckets are computed in the server
  time zone (DST safe).
- `shive:important=1` (a ZFS user property on the snapshot) is set aside before the policy: never
  deleted, uses no slot. A held snapshot (an RDX run reads it) is skipped with a log line.
- A recursive prune sweeps orphaned child snapshots whose parent twin is gone (important ones
  excluded); a dry run lists the sweep. A target dataset that does not exist yet is "nothing to prune".
- `shive-prerestore-*` snapshots keep `PRERESTORE_KEEP`.

### Important flag and manual deletion (`shive-snapshot`)

- `flag`/`unflag` write the property to every copy (`cli.php locations`: source and both targets,
  child paths mapped), in whichever direction was clicked; unreachable locations are reported and
  reconciled by the next send.
- `destroy` needs `--yes` (the API also `confirm`), supports `--dry-run`/`--recursive`, refuses while
  a clone exists (an open browse view), and refuses the newest snapshot on a target (the base of the
  next send).
- A rollback restore destroys newer snapshots, important ones included; it needs RESTORE typed and
  says so.

### Restore (`shive-restore`)

- Browse: mounted datasets via `.zfs/snapshot/<name>/` (no clone); unmounted ones (targets) via a
  read-only clone `<pool>/shive-restore/<id>` with TTL (`RESTORE_CLONE_TTL`), removed on close,
  on unmount and by `shive-recover`. Child datasets appear as empty folders; the API flags them and
  the GUI links to their own snapshots. Browse paths must stay below the staging path, no `..`.
- File/folder: `rsync -aHAX --numeric-ids`, as a copy `<dest>.shive-restore-<ts>` by default,
  overwrite after confirmation; a dry run creates nothing.
- Dataset: rsync copy-back per dataset (`--exclude /.zfs/`, child mountpoints excluded) after a
  `shive-prerestore-*` snapshot, or `zfs rollback -r` (no pre-restore snapshot: the rollback would
  destroy it, and the notification says there is no undo point). Linked containers are quiesced with
  the same state-file safety; the state file is retired as `*.done.json` on every way out.
- DR: `zfs send` from a target into a **new** dataset, received with `-x readonly` so the result is
  writable; an existing dataset is refused.

### Housekeeping and flash wear

Durable config on flash (`/boot/config/plugins/shive/`), written only when the content changes.
Logs and run state live in RAM: `shive-recover` keeps the newest 200 logs per schedule and the newest
50 retired state files, and only ever touches `<LOG_DIR>/<6-hex id>/` (the log API likewise), so a
LOG_DIR pointed at `/var/log` reaches nothing else.

### Progress (`include/progress.php`)

Read-only, from what running jobs leave in tmpfs:
- Sends: `shive-run` exports `SHIVE_PROGRESS` (+ `SHIVE_PROGRESS_STEP=n/m`); `shive-send` writes a
  `#start` line and runs `zfs send -vP`, whose reports go to that file (per-snapshot sizes, `size`,
  then `HH:MM:SS <bytes> <ds@snap>` once a second). Done = earlier snapshots + current bytes.
  Non-report lines are passed on to stderr.
- RDX: `active.json` carries share, step and the dry run's expected bytes; the copy runs with
  `--info=progress2` (CR separated, bytes with a `B` suffix under `--no-human-readable`); the
  percentage is measured against the dry run. Scrub from `zpool status`; overwrite from `shred -v`
  (two passes turned into one percentage).
- Rate and time left = done / elapsed of the step. The GUI (`Shive.prog`) fills every
  `[data-shive-prog="sched:<id>"|"rdx:<cartridge>"]` container, polling every 3 s while jobs run
  and every 15 s otherwise. **Our own attribute**: the dashboard is shared with other plugins and
  `fill()` empties a container without a job of its own; with the shared `data-prog-for` Shive
  emptied Costrel's bars every 15 s (and a plugin filling that as broadly would empty ours). The
  bar's text is one `<span>` per part, joined by ` · `; the parts are `nowrap`, a name (`.is-name`:
  dataset, share, cartridge) may break inside.

### Notifications

One per run, through Unraid's `notify`. The description is one fact per line, HTML-escaped and
joined with `<br>` (Unraid renders HTML); container names go into the long message (`-m`). Classes:
success (optional), warning, alert, and `container resume FAILED` as its own event name.

---

## 2. RDX module

Encrypted offline backup of selected shares to RDX cartridges (LUKS2 + ZFS), started by inserting a
cartridge. User guide: [RDX.md](RDX.md).

### Model (`include/rdx.php`)

- Flash holds metadata only: `rdx/rdx.cfg` (single-quoted, validated), `profiles.json`,
  `cartridges.json`. No passphrase, key file or verifier ever goes to the flash. Runtime state in
  `/var/local/shive/rdx/`.
- One write path: `rdx_update(fn)` takes a lock, validates the whole model and writes only changed
  files; an invalid result or a failed write writes nothing and returns the error. Every map is cast
  to an object before encoding (`rdx_objectify`: PHP turns `"2024"` into an integer key).
- Cartridges and profiles get ids from the shared `used_ids`, so a cartridge's own snapshot tag
  `shive-<id>-…` never collides with a schedule prefix. The label is a unique name among active
  cartridges, checked first and naming the cartridge that has it.
- **Share** = backup unit, keyed by its dataset path on the cartridge (`rdx-<id>/<key>`); source is a
  ZFS dataset or a path below `/mnt`. `rdx_source_check` refuses the key store (dataset, path or a
  folder containing it), the cartridge's mount point, overlaps and sources that do not exist.
- **Assignment table, every path exactly once**: a share on several cartridges maps each top-level
  directory to one cartridge; a directory marked `split` maps its subdirectories instead. Loose files
  go to the set's first cartridge. New directories go to the cartridge with the most free space,
  vanished ones are dropped (`rdx-coverage --write`).
- **Rules**: `rdx_rules()` emits an rsync merge file (first match wins) plus `--delete-excluded`;
  `\ * ? [` are escaped in wildcard patterns, a bare `+ /dir/` only if the name contains `*?[`. The
  suite proves "exactly once" with real rsync on hostile names.
- **Two-phase handover**: a moved directory stays on the old cartridge until the new one had a good
  run with it; the brake ignores it on both sides; moving it back before arrival cancels.
- **Brake**: from the dry run (`%i %l %n`): deleted files against the file count on the cartridge,
  changed data against its bytes (rsync prints the new size and 0 for a deletion, so the old size is
  read from the cartridge). New files never count; no totals = first run = brake suspended. **Fill
  forecast** (`rdx_fill`, 85 % warn / 90 % stop) assumes deletions free nothing while the previous
  snapshot exists.

### Key store, profiles, rotation (`shive-rdx-keys`, `lib/rdx.sh`)

- **Secrets only through stdin**: a passphrase is read into the unexported `RDX_PASS` and handed to
  cryptsetup with the builtin `printf`, without a newline (byte-identical to typing). Never in argv,
  never in the environment (also not to `jq`); the fake cryptsetup refuses with rc 99 if it sees one.
- **Key store**: `<pool>/shive-keystore` (or `/mnt/<pool>/shive-keystore`), dirs 0700, files 0600,
  `audit.log` without secrets. Its share `.cfg` is written before Unraid can create one with defaults:
  the 20 keys Unraid writes, SMB and NFS off, `shareUseCache="only"` on its pool (`"no"` on an array
  disk) so the mover never touches it. Flash needs `--flash-ok`. `store-move` copies, compares
  SHA-256, switches, deletes; the old dataset is destroyed only if it has no snapshots.
- **Traffic light** (`rdx_keystore_status`): red = no backup (flash, unreachable, exported via share
  cfg / live `smb-shares.conf` / `/etc/exports`, user-share path, array stopped), yellow = unknown
  encryption, flash accepted, foreign snapshots, one vdev without LUKS. Encrypted = ZFS native
  encryption, or every vdev (`zpool status -P`, or the `findmnt` source) has a `crypt` layer.
- **Diceware**: EFF large list reduced to a-x words (6,500 words, 12.67 bits): 8 words = 101 bits,
  computed from `RDX_ENTROPY_BITS = 90`. Own passphrases: < 50 bits refused, < 90 warned, characters
  outside `[a-x0-9 ]` warned.
- **Confirm before anything exists**: a new passphrase is parked in RAM for 15 min and shown once
  with two word positions to confirm; only then the verifier (16 MiB LUKS2 file, self-tested) and the
  profile are created.
- **Rotation**: confirming bumps the profile's `generation`, keeps the new passphrase in RAM until
  `ROTATION_HOURS` (an `at` job and every read check the expiry); `cart-rotate` adds it via the key
  file, kills the old slot, renews the header backup. Other actions: `cart-reprofile`, `cart-verify`,
  `cart-keyfile` (after losing the store: the passphrase authorises a new key file), `cart-header`.
  Each works only on the cartridge in the registered dock (matched by LUKS UUID).
- **Stale keys**: setting a cartridge up over an old container deletes exactly that container's key
  file and header backups (found by the UUID inside the image). Everything else that belongs to no
  active cartridge is only listed in the Keyring tab with a delete button - after losing
  `cartridges.json` these files are the way to take a cartridge back.
- Mismatched passphrases exit 2 (HTTP 409) with "wrong passphrase"; the dialogs show it inline.

### Setup and retire (`shive-rdx-init`, `shive-rdx-retire`)

- **Only the registered dock**: the device is always `/dev/disk/by-id/<DOCK_BYID>`, never an
  argument; `dock-register` takes whole `usb-*` disks only, never the boot device. `inspect`
  classifies the medium: none / blank / foreign / unknown LUKS / registered (active or retired).
- **Everything checked before the first write**: the typed label, the dock lock, the key store
  light, the passphrase against the verifier, the content (an active cartridge is never overwritten),
  size, a free altroot and a dry run of the model change.
- **Phases with rollback**: WIPE … REGISTER, recorded in `init.json`; any failure destroys the pool,
  closes the mapping, wipes the partitions and deletes the new key file and header backup. The
  cartridge is registered last, with its shares, in one model update.
- Layout: GPT with `RDX-INFO` (exFAT: `RECOVERY.txt` with the live-stick steps and the profile's
  location, `cartridge.json`, never a secret) and `shive-rdx` (LUKS2, slot 0 = 4 KiB key file,
  slot 1 = passphrase, both self-tested). Partitions are wiped with `wipefs -af` (an exFAT boot
  sector looks like a nested partition table), `udevadm settle` after `partprobe`.
- ZFS compatibility file `openzfs-2.1-linux` is shipped (`include/zfs-compat/`) and copied to
  `/etc/zfs/compatibility.d` at every boot unless the system has one (Unraid 7.4.1 ships only grub2).
- **Retire**: the record stays (`retired`), the label is free, the cartridge leaves every set, key
  file and header backup are deleted; refused while a share would be left without a cartridge.
  `--wipe` erases the signatures (`wipe=quick`), `--shred` overwrites (below); otherwise the data is
  kept and the passphrase still opens it. A retired cartridge set up again gets `wipe=quick`.

### Backup run (`shive-rdx-run`)

- **Checks before anything is opened**: a medium in the dock, a registered active cartridge (unknown:
  "set it up", stays; retired: notice, stays), array started (else notice + eject), key store not red,
  no restore mode, no keyring action, Keyring tab not open, tools, key file. Only a run that opened
  the cartridge is recorded (`rdx-run-record`). A blank disk (no PTTYPE) is not waited for 20 s.
- **Which snapshot** (`rdx_source_mode`): a dataset covered by an enabled Docker-aware schedule is
  read from that schedule's newest snapshot (none yet = error, older than twice its interval =
  warning); any other dataset gets an own plain snapshot `shive-<cartridge id>-…`, held while read,
  removed afterwards, leftovers swept at the next run. Folders without ZFS are copied live. The GUI
  shows which applies.
- **Per share**: dry run → brake → fill forecast → rsync → snapshot on the cartridge → destroy all but
  the previous one. Live shares are copied in passes until a dry run finds nothing (`settled`) or
  `LIVE_MAX_PASSES` (1-10, default 5); every pass goes through the brake again. A braked, full or
  failed share leaves the others alone. "Release once" is a RAM flag the next run consumes for one
  share.
- **Outcome**: ok/warning → export, close, unlock, eject, notification (amount, duration in whole
  minutes, fill level). brake/nospace/error/interrupted → export, close, unlock, the cartridge stays,
  alert with the reasons; the dashboard light turns red. Exit 0 / 3 (brake, space) / 1 / 75 (busy).
- rsync: `--filter='P /.zfs'`, `-x`/`Px security.selinux` (else it tries to remove labels and fails
  with rc 23), `--no-human-readable`. It runs in its own process group (`setsid`), backgrounded +
  `wait`, with the lock fds closed (`6>&- 8>&-`); `reap_rsync` ends the group and never blocks on a
  process stuck in the kernel.
- **Closing reliably**: `run/active.json` is the marker of an open cartridge and is removed only after
  export and close succeeded; export/close retry under `timeout`. `recover` (every page view, array
  start), the next run and the array stop rescue a dead run's cartridge (`rescue_dead_run`). A
  cartridge opened on purpose (restore, by hand) is never closed behind the user's back.
- **Pulled cartridge**: a watchdog (every 5 s) checks medium, partition and pool health; two bad
  polls send SIGUSR2, the run stops rsync, tries a forced export and ends `interrupted`. If the run
  is stuck in the kernel the watchdog alerts after 40 s (put it back or restart). The next insertion
  closes the stale mapping (`dmsetup remove --force`, reopen, `zpool clear`, export) and backs up.
  `failmode=continue` stays forbidden.
- While a cartridge is open its pool (`rdx-<6 hex>` with an altroot) is left out of every dataset list.

### Trigger (`shive-rdx-trigger`, udev)

- `/etc/udev/rules.d/99-shive-rdx.rules` exists only while RDX is enabled and a dock registered
  (written at every boot, removed on uninstall). It matches the dock's `ID_SERIAL` and fires on
  `change` with `DISK_MEDIA_CHANGE=1` (insert and removal; Shive's own partitioning does not carry
  it), on a synthetic `change` with `SYNTH_ARG_SHIVERDX=1`, and on `add`.
- The trigger merges events for 10 s and queues `shive-rdx-run --wait` with `at now`; the run waits
  for the dock lock and inspects what is in the drive (a removal ends as a quiet idle run).
- `event/stopping_svcs` signals a running RDX run by the pid in `active.json` (checked against
  `/proc`), waits up to 60 s, then runs `recover`, then handles `shive-run`.
- Reminders: with `REMIND_DAYS` > 0 a daily cron line mentions a cartridge not seen for that long, at
  most once a week.

### Overwriting a retired cartridge (`shive-rdx-shred`)

- `shred -v -z -n 1` in a background worker that inherits the dock lock until it ends. `shred` is
  called in exactly one line, with the device `rdx_shred_target` approved (a test counts the lines).
- Approval: the registered by-id name (whole usb disk), the serial recorded at registration, not the
  boot device, nothing mounted, no holders, this cartridge's capacity, and either its LUKS UUID or no
  LUKS container at all - then the typed label decides, and the medium must carry no signature
  (`blkid -p` on the disk and every partition). Another registered cartridge in the dock is named and
  nothing is written.
- A watchdog every second compares the real device, size, serial and kernel `diskseq`; a difference
  kills `shred`, the record becomes `incomplete`. Nothing resumes by itself (cancel, changed medium,
  restart, uninstall); on success the cartridge is ejected and the record says `full`.

### Hardware facts (Tandberg RDX dock, USB 1a5a:0006, Unraid 7.4.1)

- `ID_SERIAL` carries the instance suffix (`…-0:0`); the disk polls for media change (2 s).
  Insert/removal raise `change` with `DISK_MEDIA_CHANGE=1`, the partitions follow ~0.15 s later; the
  button raises no event.
- SMART answers with `-d scsi` only (`rdx_smart` tries scsi, then sat).
- `eject -i` fails on this SCSI disk; `sg_prevent --prevent=1/--allow` locks the button
  (`rdx_button`, fallback `eject -i`).
- Synthetic uevents prefix extra variables with `SYNTH_ARG_` and refuse names with `_`, so
  `DISK_MEDIA_CHANGE=1` cannot be faked.
- 128 MB/s write through rsync + ZFS + LUKS, scrub 132 MB/s.

---

## 3. WebGUI

- Every `Shive*.page` requires `include/head.php` (assets, CSRF token, `shive-recover`). Unraid 7.4
  renders **all tabs of the group in one page view** and only hides the others, so every tab's init
  runs on each view: "this tab is open" means `:visible` (the Keyring tab's ping that blocks backups
  is sent only while it is on screen; leaving it removes the marker at once).
- Assets are versioned by a content hash (`shive_asset()`): the package zeroes every mtime.
- `js/shive.js` holds the tab logic and `Shive.util` (escape, GET/POST with CSRF, toast, dialogs,
  buttons, menus, form grids), used by `shive-rdx.js` and the dashboard tile. Restore and delete
  questions are in-page dialogs with labelled choices, never `confirm()`.
- **Free text never reaches handler code**: handlers get an index into the last loaded list or a hex
  id; `esc()` escapes `& < > " '`. File names from a snapshot are attacker-controlled (anyone who can
  write to a share).
- State changes are POST + CSRF; so are `test_remote` and `target_parent_status`, which contact the
  host typed into the editor. Scripts are started with `proc_open` and an argument array, a secret
  goes to their stdin. A response never carries a secret except a new passphrase, once; key files
  are shown as a SHA-256 prefix.
- **Unraid CSS traps** (7.4.1): `span.warn`, `.green/.red`, `.warning`, `.failed` are styled by
  Unraid, so state modifiers are always `is-ok/is-warn/is-err/…` (a test rejects bare ones);
  `select` is `width:100%`; `.content` clips absolutely positioned elements (the "…" menu is
  `position:fixed` and closes on scroll); `--background-color`/`--text-color` exist in all themes.
  The **dashboard cell** (`td` of a tile) is `white-space:nowrap`: a long line there widens the whole
  dashboard column (and pushes the neighbour column off screen), so `#shive-tile-body` sets
  `white-space:normal` and its lines wrap between their parts; a long name wraps inside, in the tile
  and in the tabs' tiles (head, dataset tags). The tile's rows look like Unraid's own tiles (Array,
  Shares): 25px rows without rules between them, a group heading ("RDX") like their column headings.
- The settings tab is called "Options": Unraid's language packs translate titles they know
  ("Settings"), which would leave it the only German tab title among English ones.

---

## 4. German translation

- Shive is German when Unraid's display locale starts with `de_` **and** the language pack is
  installed; English otherwise. `shive_lang()` is the only place that decides.
- English is the source language everywhere (code, state, logs). One catalog
  `include/lang/de_DE.json`; placeholders `%s`/`%d` are filled by Shive's own code, never `sprintf`.
- Forward: `t()` in JS, `shive_t()` in pages, `N()` for strings stored first and translated where
  shown. Reverse: messages are matched against the catalog's formats on the way out
  (`shive_tr_reply()` in the API, `shive_tr` in `notify()`); a format needs at least 7 literal
  characters; captured values are translated too. Notification descriptions are built from parts,
  one message per line, so they stay translatable.
- Tab titles: Unraid translates them from `<pack>/shive.txt`, which Shive writes from the catalog
  (install, boot, `event/started`, every page view; never over a file the pack ships; drops
  `shive.dot`). `shive.js` translates the labels in the browser too, for a nav rendered before the
  file existed.
- Terms follow the German Unraid pack: Freigabe, Sicherung, Schlüsseldatei, Neu laden, Zeitplan,
  Kassette, Schlüsselablage, Schlüsselbund, Bremse.
- Checks (`test/i18n.php`, `test/i18n.sh`): every key has an entry, nothing stale, placeholders and
  tags match, every format survives the reverse matcher, every message the suite produced translates,
  and every message format in the scripts and PHP has German (`test/i18n-formats.py`).

---

## 5. Build, install, release

- `build.sh` assembles the package with Python's `tarfile`/`lzma` (sorted entries, zeroed
  mtime/uid/gid, fixed xz parameters), checks its tools first and patches `version`/`pkgMD5` into
  `shive.plg`. Identical sources gave different MD5s on different machines (likely liblzma), so a
  package is built exactly once and the MD5 in `shive.plg` is taken from that file - never from a
  rebuild. A design that built locally and again in CI failed for exactly that reason.
- Releases are made only by `.github/workflows/release.yml` (started by hand with the version): it
  checks the version (format, not in the future, newer than the current one, notes in
  `CHANGES.next.md`, no tag yet), runs `ci.yml` (reusable), moves the notes into `shive.plg` as
  `###<version>` (`.github/changes-next.sh`: XML-escaped, refuses an entry that exists), builds in
  the pinned `python:3.12-slim` linux/amd64 image, commits `shive.plg` with the emptied
  `CHANGES.next.md`, tags, creates the release with the package and the same notes, and only
  then pushes `main` (a `.plg` must never point at a package that does not exist yet); finally it
  compares the downloaded asset's MD5 with `shive.plg` on `main`. A dry run keeps the package as a
  run artifact and publishes nothing. `shive.plg` on `main` changes its version only through it.
  The earlier pinned digest was the arm64 manifest of the image (built on an Apple-silicon Mac) and
  could not run on amd64.
- The `.plg` installs with `upgradepkg --install-new --reinstall`: `sort -V` ranks `2026.11.26a`
  below `2026.11.26`, so without `--reinstall` a same-day re-release would leave the old code running.
- `plugin install` refuses the installed file itself ("not re-installing same plugin"); a local test
  `.plg` must be named `shive.plg` (`update_cron`, see Cron).
- `<PLUGIN icon="…">` must be a bare `*.png` name (resolved under `plugins/<name>/images/` or
  `plugins/<name>/`); anything else falls back to the default icon.

## 6. Decisions

D1 container discovery via `findmnt` · D2 resume right after the snapshot · D3 received snapshots
are the target's history, `-I` keeps it gap-free · D4 bookmarks, no holds, for replication · D5
`.zfs/snapshot` directly, clones only for unmounted datasets · D6 rsync restore by default, rollback
advanced · D7 bash orchestration, PHP decisions · D8 `-R` with property exclusion · D9 logs in RAM,
compact last status on flash · D10 Unraid 7.2+ only · D11 everything keyed by the random schedule
id, never by the name.

---

## 7. Bug log

One line per bug: what went wrong → what fixed it. "live" = found on the production box, "VM" = on
the Unraid test VM.

| Date | Area | Bug → fix |
|---|---|---|
| 2026-09-08 | shive-run | FINALIZE read the state file after retiring it → bogus "container resume FAILED" on every run; reads first now |
| 2026-09-08 | shive-send | targets received without `readonly` mounted and drifted, breaking the next incremental → `-o readonly=on` |
| 2026-09-08 | shive-send | bookmark fallback used `-R -i #bm` (unsupported) → bookmarks on every dataset, per-dataset fallback |
| 2026-09-08 | shive-send | a snapshot already on the target went down the bookmark path → "nothing to send" |
| 2026-09-08 | API | staging parsed only the last line of pretty JSON → Browse never worked; `jq -c` |
| 2026-09-08 | zfs.php | `(int)$id` and a digits-only tag regex → hex ids shown as "(deleted)"; string keys, hex regex |
| 2026-09-08 | catch-up, history | looked up status by name (files are id-keyed) → every schedule re-ran at boot, History "never ran" |
| 2026-09-08 | restore | DR refused local targets; rsync copy-back tried to delete `.zfs` (rc 23) → fixed, `--exclude /.zfs/` |
| 2026-09-08 | various | string compare of health levels, `LOG_FILE` not exported, browse regex for pool-root datasets, `test_remote` on a top-level dataset, docker template `\t`, unlocked recover |
| 2026-09-10 | cron | `update_cron` never saw `shive-local.plg`'s file, and cron's PATH lacked `/usr/sbin` → verified install with fallback, full PATH |
| 2026-09-10 | schedules | a wider name charset exposed an unquoted name in cron lines → files and cron keyed by id, name never reaches a shell |
| 2026-09-11 | shive-prune | `grep` with zero matches under pipefail → spurious "prune failed"; `\|\| true` |
| 2026-09-11 | snapshots | same-minute check on the parent only; orphaned child snapshots never pruned → tree-wide check, orphan sweep |
| 2026-09-11 | schedules | a request could set its own id; `array_replace_recursive` merged lists by index → only known ids, lists verbatim |
| 2026-09-11 | docker | `findmnt` reports `dataset[/subpath]` for a bound subdirectory → cut at `[` (live) |
| 2026-09-11 | shive-run | foreground `docker stop` deferred SIGTERM → container left down after an array stop; background + `wait` (live) |
| 2026-09-11 | targets | root vs. literal destination depended on the dataset count; four call sites drifted → always `<root>/<basename>`, one PHP helper |
| 2026-09-11 | shive-run | orphaned `docker stop` held the schedule lock → next run skipped silently; `9>&-` |
| 2026-09-11 | shive-run | one missing source failed the whole schedule → skipped with a warning |
| 2026-09-11 | catch-up | a never-run schedule counted as infinitely overdue → `created` timestamp (live) |
| 2026-09-11 | validation | target roots, host, user, port were not validated → same shape checks as sources |
| 2026-09-12 | housekeeping | logs and retired state grew without limit; `shive.cron` rewritten on every save → caps, write if changed |
| 2026-09-12 | shellcheck | a `disable` directive before a `case` branch is a parse error `bash -n` misses → moved before the `case` |
| 2026-09-14 | exclusions | collision check on the first dataset only, `zfs snapshot` fails the whole batch → check every dataset |
| 2026-09-15 | exclusions | dry run checked the snapshot it never made → showed nothing; `shive-prune` died on a not-yet-created target (live) |
| 2026-09-21 | shive-send | base deleted on the target only gave a raw receive error; same-named snapshot reported "nothing to send" → GUID checks |
| 2026-09-24 | docker | an excluded dataset still stopped its container (live) → exclusions in `docker_linked()` |
| 2026-09-24 | shell | `... \| grep -q` under pipefail: SIGPIPE made matches fail at random (six sites, worst: the orphan sweep) → banned, static check |
| 2026-09-24 | resume | a retry that succeeded kept `resume_failed` → cleared, warning |
| 2026-09-24 | restore | rollback promised an undo snapshot it destroyed; DR result read-only; file dry run made a directory; runs and restores could overlap |
| 2026-09-24 | delete | the newest snapshot on a target (next base) could be deleted → refused |
| 2026-09-24 | schedules, settings | two schedules could write into the same target; settings expanded `$(...)` when sourced → refused, single-quoted |
| 2026-09-24 | LOG_DIR | housekeeping and the log API reached every subfolder of LOG_DIR → id directories only |
| 2026-09-25 | dry run | set `quiesced` and kept its state file → a killed dry run made recover "resume" containers |
| 2026-11-26 | plg | `upgradepkg` skipped same-day re-releases (`sort -V`) → `--reinstall` (VM) |
| 2026-11-26 | RDX setup | `wipefs -a` refuses an exFAT partition → `-af`; a failed `rename()` was ignored → write errors roll back (VM) |
| 2026-11-26 | RDX run | an orphaned rsync inherited the dock lock → `6>&- 8>&-`; rsync tried to remove selinux labels → `Px` filter |
| 2026-11-26 | RDX keys | the generated passphrase went into `jq --arg` (argv) → stdin |
| 2026-11-26 | RDX dock | `eject -i` fails on the real dock, SMART only via `-d scsi` → `sg_prevent`, scsi first |
| 2026-11-26 | GUI | Unraid styles `.green`, `span.warn` …; `confirm()` with "OK = copy, Cancel = overwrite" → own classes, labelled dialogs |
| 2026-11-28 | RDX GUI | every tab's init runs on each page view, so the Keyring ping blocked every backup (live) → only while visible |
| 2026-11-28 | assets | `?v=<mtime>` was always 0 (zeroed mtimes) → browsers kept old scripts (live); content hash |
| 2026-11-28 | RDX | the key store could be a share source; ~30 messages untranslated; a failed cartridge left the light green (VM) |
| 2026-11-28 | RDX run | a stale own snapshot of a dead run was read for ever → source mode, sweep (VM, F14) |
| 2026-11-28 | RDX run | a busy pool left the cartridge open with a dead-end marker; array stop by `pkill -f` → marker + rescue, pid (VM, F13) |
| 2026-11-28 | RDX run | a pulled cartridge hung the run → watchdog, `interrupted`, rescue on the next insertion (VM, F10) |
| 2026-11-28 | shive-send | an RDX snapshot carried along by `-I` stayed on the target for ever → removed after the receive |
| 2026-11-29 | zfs.php | an open cartridge's pool was offered as a dataset → left out of every list |
| 2026-11-29 | RDX | taken label reported late; "1 min" for 4 s; stale keys left behind; `verify` said only `false`; a blank cartridge waited 20 s (VM, F5/F8/F12/F17/F19) |
| 2026-11-29 | browser | folder names reached `onclick` with quotes unescaped → script in the admin's session; indices, `esc()` escapes quotes |
| 2026-11-29 | cron | frequency, time, weekday and custom cron were checked only in the browser → `shive_timing_errors()` |
| 2026-11-29 | shive-send | `for d in $(zfs list …)` broke on dataset names with spaces → `mapfile` |
| 2026-11-29 | RDX shred | a header-less foreign cartridge of the same capacity could be overwritten → refused if it carries any signature |
| 2026-11-29 | RDX run | skipped insertions were counted as runs (early scrub); a re-set-up retired cartridge said "data kept" |
| 2026-11-29 | restore | a dataset restore's state file was never retired (or became a "crashed run") → `*.done.json` on every way out |
| 2026-12-02 | RDX GUI | header-backup download (form POST, no CSRF header) did not work → `fetch` with the `X-Shive-Csrf` header, errors shown as a message; cartridges can be renamed (`rdx_cart_rename`; the label in the LUKS header follows when the next backup run starts) |
| 2026-12-09 | GUI | found through Costrel (owner's screen recording, Costrel's tile jumped every 15 s): `Shive.prog.fill()` filled every `[data-prog-for]` on the page, and Costrel used the same attribute → Shive emptied Costrel's bars until Costrel's next poll; in the VM's dashboard a foreign 15-s fill also took Shive's bar away for ~1.5 s each time (rAF trace) → own attribute `data-shive-prog`. Also: Unraid's dashboard cell is `nowrap`, a long name or progress line widened the column (866 px instead of 680 at 1400 px, the left column pushed off screen), and a long name stuck out of the tabs' tiles → lines wrap between their parts, names inside; checked at 900/1400 px |
