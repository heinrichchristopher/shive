# Testing Shive on a real Unraid box

The automated regression suite (`bash test/run.sh`, no Unraid needed) is described in README.md
under "Contributing / running the tests" and in CLAUDE.md. This file covers what the suite cannot:

- **Part A** - the core (snapshots, Docker, replication, retention, restore) on a live box,
  without risking data
- **Part B** - the RDX module on the production server
- **Part C** - the log of manual verifications done so far, and what is still open

Known limitations are listed in README.md.

---

## Part A: core on a live box

Order matters: steps 1-8 are reversible and touch only scratch objects; step 9 goes live.

### A1. Build and install locally

`build.sh` needs GNU/Linux tools (`md5sum`, GNU `sed`, `xmllint`, `python3`). On Linux run it
directly; on macOS build in the pinned container from the "Releasing" section of README.md. Use
today's date as the version (`./build.sh YYYY.MM.DD`, a/b/c for further builds the same day) -
never a future one.

```
./build.sh                                  # builds build/shive-<ver>-noarch-1.txz, validates + patches shive.plg,
                                            # and writes build/local/shive.plg (file:// URL, no GitHub release needed)
mkdir -p /boot/config/plugins/shive
cp build/shive-*.txz /boot/config/plugins/shive/
cp build/local/shive.plg /tmp/shive.plg
plugin install /tmp/shive.plg               # add "forced" if the installed version sorts higher
```

The local .plg must be named `shive.plg`: `update_cron` only scans `/boot/config/plugins/<name>/`
for names present in `/var/log/plugins`. Install it from a copy, not from
`/boot/config/plugins/shive.plg` itself - `plugin install` refuses that file with "not re-installing
same plugin". After the first save, `grep shive /etc/cron.d/root`.
Check: `Settings → Shive` opens, the dashboard tile shows "No schedules yet".

### A2. Scratch datasets (source + local target)

```
zfs create -o recordsize=16K pin/shivetest
zfs create pin/shivetest/child
dd if=/dev/urandom of=/mnt/pin/shivetest/a.bin bs=1M count=50
dd if=/dev/urandom of=/mnt/pin/shivetest/child/b.bin bs=1M count=20
zfs create minikeg/shivetest-backup-parent          # target *parent* must exist
```

### A3. Scratch container

```
docker run -d --name shivetest -v /mnt/pin/shivetest/child:/data alpine sh -c 'while true; do date >> /data/log; sleep 2; done'
```

*Containers → Rescan* must list `shivetest → pin/shivetest/child`. If it shows *unresolved*, the
bind path did not resolve - enter the dataset in the override column and *Save*.

### A4. Schedule + dry run

*Schedules → Add schedule*: name `test`, datasets `pin/shivetest` (recursive), hourly, Docker
awareness on, local target root `minikeg/shivetest-backup-parent` (Shive creates `.../shivetest`
under it), retention source GFS 2/1/1, local age 1 day.
On the schedule's tile: *… → Dry run*, then *History & Logs* → open the log. Expect every
`zfs`/`docker` command logged as `DRY-RUN:` and the container never stopped.

### A5. Real run, then verify each contract

*Run* on the tile (confirm). Then:

```
zfs list -t snapshot -r pin/shivetest              # shive-<hex>-DDMMYYYY-HHMM on parent AND child
zfs list -t snapshot -r minikeg/shivetest-backup-parent
zfs list -t bookmark pin/shivetest                 # pin/shivetest#shive-<hex>-bm-local-minikeg-…
docker inspect -f '{{.State.Running}}' shivetest   # true
grep -c . /mnt/pin/shivetest/child/log             # keeps growing => container resumed
cat /boot/config/plugins/shive/state/<id>.last.json | jq .
```

Run twice more (hourly cron or *Run*) - the second send must log `incremental base: @…`.

### A6. Failure paths (this is the part worth doing)

* **Crash recovery:** start a run, in another shell `pkill -9 -f 'shive-run <id>'` while it is
  in QUIESCE/SNAPSHOT (watch `jq .phase /var/local/shive/state/<id>.json`). Then run
  `shive-recover`. The container must be running again; notification "recovered";
  `<id>.last.json` status `crashed`.
* **Target offline:** `zpool export minikeg` (only with a scratch pool, or a USB stick pool), run →
  status `warning`, local send `skipped`, snapshot still taken. `zpool import minikeg`, run again →
  `-I` catches up all missed snapshots on the target.
* **Stop failure:** `docker pause shivetest`, then *Run* → the stop times out → the job aborts
  *before* the snapshot, the container gets `docker start` (no-op on paused; unpause manually) -
  the alert must say "failed to stop".
* **Reboot path:** `started` only rewrites cron; recovery + catch-up run at `docker_started`
  (event names verified on 7.2.8).
* **Array stop:** trigger a run, stop the array. `stopping_svcs` must terminate the job and the
  container must be running before Docker itself shuts down (syslog `shive:` lines).
* **Retention:** *… → Prune preview* on the tile; compare keep/destroy with the policy. Nothing is
  deleted by the preview.

### A7. Independent remote schedule

Set the remote target to "own send schedule", weekly. Then:

```
cat /boot/config/plugins/shive/shive.cron   # snapshot line has --no-send-remote, second line --send-only remote
/usr/local/emhttp/plugins/shive/scripts/shive-run <id> --send-only remote --dry-run
```

The dry run must log `send-only (remote): using existing snapshot shive-<hex>-…` and must NOT log a
`zfs snapshot` or any `docker stop`. Run it for real after two snapshot runs - the target receives
both.

### A8. Restore

* *Snapshots & Restore*: open a snapshot (folder icon) → `child/` → restore icon on `log` →
  *As a copy next to it* → `log.shive-restore-<ts>` appears next to it.
* The same with *Overwrite the destination in place* (tick the box) → the file is replaced,
  mtime/owner preserved. *Dry run* in the same dialog changes nothing.
* Open a snapshot **on minikeg** (unmounted target) → a clone `minikeg/shive-restore/<id>` appears
  (`zfs list -r minikeg/shive-restore`) and vanishes when the tree is closed or after the TTL.
* *… → Restore the whole dataset* with *Copy back*: append junk to `a.bin`, restore (type
  RESTORE), the checksum matches the snapshot; a `shive-prerestore-*` snapshot exists; the container
  was cycled.
* DR: *… → Receive as a new dataset* from minikeg → `pin/shivetest-restored` exists, the live
  dataset is untouched.

### A9. Clean up

```
docker rm -f shivetest
# delete schedule "test" in the GUI (tile … → Delete; removes cron + status), then:
zfs destroy -r pin/shivetest; zfs destroy -r pin/shivetest-restored
zfs destroy -r minikeg/shivetest-backup-parent
```

### A10. Going live on appdata

Create the real schedule (`pin/appdata`, recursive, Docker awareness, local target
`minikeg/appdata-backup`), *Dry run* first and read the "linked containers" line in the log - that
list is exactly what will be stopped. Set the start order in the *Containers* tab before the first
real run. First real run at a quiet time: the initial full send of appdata is the only long step,
and it does not keep containers down - they are back right after the snapshot. Keep the remote
target disabled until *Test connection* is green and one manual `shive-send --dry-run` against it
looks right.

---

## Part B: RDX on the production server

Everything that does not need the production server is covered by the suite (`test/rdx.sh`) and
was run on an Unraid VM with the real dock passed through (see Part C). These are the steps for
the production box, in this order.

### B1. Preflight

`tools/rdx-preflight.sh` checks the platform and the dock: udev events on insert/eject, a test
udev rule that hands over to `at now`, the eject lock (`sg_prevent`), whether Unassigned Devices
touches the cartridge, SMART through the USB bridge, read speed, the cryptsetup features the module
relies on (keyfile and passphrase via stdin, `--test-passphrase --key-slot`, slot rotation, header
backup, size of the verifier container), GPT + exFAT + LUKS2 + ZFS on a loop device incl.
export/readonly import, how pools on LUKS are detected, the share `.cfg` format, the Unraid Connect
flash backup, and whether rsync's dry run reports every deletion. The script is not part of the
plugin package; copy it to the server.

```
bash rdx-preflight.sh                       # safe: writes to no disk, asks before each hardware step
bash rdx-preflight.sh --write-test /dev/disk/by-id/usb-<dock>-0:0   # DESTRUCTIVE, blank test cartridge only
```

The default mode writes to no disk; LUKS/ZFS probes run on loop files in RAM and are removed on
exit. The report is written to `/tmp/rdx-preflight-<date>.md`.

### B2. Set up

1. *Keyring*: create the key store on an encrypted pool (traffic light green), then the passphrase
   profiles. Store each passphrase in the password manager when it is shown - it is shown once.
2. *RDX*: register the dock (*Getting started → Find USB disks*), add the shares.
3. *RDX → Set up a cartridge* with a blank cartridge; download the header backup and keep it away
   from the server.
4. First backup (*Start backup*), then turn on *Automatic backup*.

### B3. Hardware checklist

With a blank test cartridge, RDX enabled and a test share. Items 1-5 were done on the VM (Part C);
6 and 7 are still open and need the production server.

1. Watch the events: `udevadm monitor --udev --property --subsystem-match=block` in one shell.
2. Insert a set-up cartridge: a `change` event with `DISK_MEDIA_CHANGE=1` for the dock's disk must
   appear, syslog shows `[rdx-trigger] change event ... backup queued`, the backup runs and the
   cartridge is ejected at the end.
3. While a backup runs (a large share, or `SHIVE_RDX_RSYNC_OPTS=--bwlimit=1000`), press the eject
   button: the cartridge must stay in (`sg_prevent --prevent=1`).
4. Let a backup be braked (e.g. change many files of a test share): the cartridge stays in the
   drive; the button works again afterwards.
5. Take a cartridge out by hand while no run is active: a `change` event with `DISK_MEDIA_CHANGE=1`
   appears, a run starts, finds no medium and ends quietly (no notification).
6. Stop the array during a backup (simulated in the VM by running `event/stopping_svcs` in the
   middle of a throttled run - 1 s, see Part C): the run stops, the cartridge stays in, closed
   (`ls /dev/mapper` shows no `rdx-*`), and an alert says it was interrupted. **Still open on the
   production server:** the real array stop.
7. **Open:** with Unassigned Devices installed, inserting must not mount anything and must not hold
   the device.

A backup can be triggered without taking the cartridge out:
`echo "change $(cat /proc/sys/kernel/random/uuid) SHIVERDX=1" > /sys/block/sdX/uevent`.

### B4. Restore from a live stick

**Open** (phase 7): open a cartridge on a machine without Unraid and Shive, using only the
passphrase and `RECOVERY.txt`, and copy files back. The procedure is written up with docs/RDX.md.

---

## Part C: verification log

### Core on Unraid 7.3.2 / ZFS 2.3.4 (2026-09-11)

Scratch datasets (`pin/shivetest`, `minikeg/backup/shivetest`), schedule id `dc749d`, one recursive
source dataset with a local target.

1. **Done** - `zfs send -R -I` with a child dataset created after the baseline send: the new child
   (`beta`) arrived on the target in the same incremental stream, full content verified via `diff`
   after a manual `zfs mount` (targets are `canmount`/`mountpoint`-excluded and received with `-u`,
   so they never auto-mount - by design).
2. **Done** - `readonly=on` on the target root propagates to every child dataset via ZFS property
   inheritance (`zfs get -r readonly` shows `SOURCE=inherited`); no per-child `-o readonly=on`
   needed.
3. **Done** - bookmark fallback: with the shared snapshot destroyed on the source, the next send
   used `zfs send -i <bookmark>` instead of `-R -i #bookmark` (which ZFS rejects), log line
   `incremental base: bookmark #... (shared snapshot already pruned; intermediates lost)`, the
   target ended up in sync, status success.
4. **Done** - container discovery on Docker 29: the `|SHIVE|` separator parses correctly. Found and
   fixed: a bind-mounted *subdirectory* of a dataset made findmnt report `dataset[/subpath]`, which
   was taken as the dataset name verbatim. Now stripped to the real dataset name.
5. **Open** - the `notify -l` parameter on 7.3 (drop it from `common.sh` if notifications arrive
   empty).
6. **Done** - found and fixed: `docker stop` ran in the foreground, so a container ignoring SIGTERM
   deferred `stopping_svcs`' own SIGTERM; past its 60 s SIGKILL window the resume trap never ran and
   the container stayed down after an array stop. Now `docker stop` is backgrounded + `wait`.
   Verified before and after the fix, live and in the suite. A real array stop (not a simulated
   SIGTERM) is still open.
7. **Done** - `zfs set`/`get`/`inherit shive:important` on a real snapshot: `set` → value 1,
   SOURCE=local; `inherit` → value -, SOURCE=-.

Both bugs are described in docs/ARCHITECTURE.md.

### RDX with the real dock (2026-11-26)

Tandberg RDX dock (USB 1a5a:0006) and a 1 TB test cartridge, passed through to an Unraid 7.4.1 VM.
Hardware checklist items 1-5 (B3):

- Insert: `change` with `DISK_MEDIA_CHANGE=1` on the disk, the partitions follow ~0.15 s later.
  Removal by the button: the same `change`, then the partitions are removed. (Items 1, 5.)
- With the trigger enabled, inserting the cartridge ran the backup (unlock, copy, snapshot) and
  ejected it 7 s later; the eject's own removal event was merged, no second run. (Item 2.)
- Button pressed during a running backup (600 MB, throttled): the dock flashed orange once and
  kept the cartridge; the backup finished (610 MB, 147 s) and the cartridge was ejected afterwards.
  While locked the cartridge LED blinks three times, pauses, repeats; while working it is lit; idle
  it blinks. The button press raises no udev event. (Item 3.)
- Mass deletion in the source: the brake stopped the share, nothing was written, the cartridge
  stayed closed in the drive with an alert; the button ejected it afterwards (lock released), and
  that removal ended as a quiet idle run. (Item 4.)
- Throughput: 128 MB/s write through rsync + ZFS + LUKS (~2.1 h for 965 GB), scrub 132 MB/s.

### RDX build 2026.11.28b in the VM (2026-11-28)

Virtual cartridges (qcow2 attached as USB disks, `virsh attach-device` / `detach-device`), ZFS pools
`tank` and `vault` (key store), array state simulated (no licence).
- **Fresh snapshot per run:** insert → run → `tank/photos@shive-<cartridge id>-…` read and removed again,
  ejected, light green. A stale own snapshot (hold `shive-rdx-<id>`) was swept at the next run.
- **Docker-aware schedule** on `tank/docs`: before its first run → error "has no snapshot yet", nothing
  backed up, cartridge stays, dashboard light red; after the schedule ran → its snapshot read (age 4 s),
  no hold left. The share form shows the matching hint in German; the share list names the mode.
- **Array stop (F13):** `event/stopping_svcs` during a 600 MB throttled run: 3 rsync processes in one
  process group, hook done in 1 s, pool exported, mapping closed, own snapshot removed, marker gone.
- **Pulled cartridge (F10):** `virsh detach-device` mid-copy: pool SUSPENDED, rsync in D state, the run
  ended within ~6 s (watchdog), German alert; the marker stayed. Re-inserting: the run found the
  marker, `dmsetup remove --force`, reopened the mapping, `zpool clear` (the stuck rsync woke up and
  died), export, close - then the interrupted backup ran to the end (2.1 GB), ejected. Content
  identical to the source (`diff -r`), scrub 0 errors, previous snapshot present.
- Source checks via the API: key store (dataset and `/mnt/vault`), a missing folder and the
  cartridge mount point are refused, in German; candidates leave the key store out.
- Not simulable here: a run that does not exit after the cartridge vanished ("no longer reacts"
  alert); the real array stop; a real Docker container quiesce.

### Build 2026.11.28c in the VM (2026-11-28)

- **Progress:** a 3 GB local send reported 0 % → 53 % → done with bytes, rate and step; an RDX copy
  throttled to 4-6 MB/s showed share 1 of 2, 16 → 76 %, MB/s and time left, matching the rsync
  output. Screenshots of the tile, the Schedules and the RDX tab checked (German).
- **RDX snapshot carried along:** schedule "Photos hourly" with a local target sent while an RDX run
  held `tank/photos@shive-<cartridge>-…` inside the `-I` range: the snapshot arrived on the target and
  was removed by `shive-send` in the same run ("an RDX snapshot the stream carried along").
- **No JavaScript errors** (headless Chromium console) on every tab, with the schedule editor, the
  prune preview, the setup wizard, the share form and the assignment table opened.
- Insert → backup → eject still automatic; dashboard light green afterwards, no job left over.

### Still open

- Core: `notify -l` on 7.3 (C, item 5); a real array stop during a run (A6, C item 6).
- RDX: preflight on the production server (B1), array stop during a backup and Unassigned Devices
  (B3, items 6-7), restore from a live stick (B4).
