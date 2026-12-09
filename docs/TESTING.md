# Testing Shive on a real Unraid box

The automated regression suite (`bash test/run.sh`, no Unraid needed) is described in
[test/README.md](../test/README.md). This file covers what the suite cannot:

- **Part A** - the core (snapshots, Docker, replication, retention, restore) on a live box,
  without risking data
- **Part B** - the RDX module on a server with a dock
- **Part C** - what has been verified on real systems so far, and what is still open

Known limitations are listed in README.md.

---

## Part A: core on a live box

Order matters: steps 1-8 are reversible and touch only scratch objects; step 9 goes live.

### A1. Build and install locally

`build.sh` needs GNU/Linux tools (`md5sum`, GNU `sed`, `xmllint`, `python3`); without them, build
in the pinned container from the "Releasing" section of README.md. Use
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

## Part B: RDX on a server with a dock

Everything that does not need real hardware is covered by the suite (`test/rdx.sh`); the hardware
behaviour was checked on an Unraid VM with a real dock passed through (Part C).

### B1. Set up

1. *Keyring*: create the key store on an encrypted pool (traffic light green), then the passphrase
   profiles. Store each passphrase in the password manager when it is shown - it is shown once.
2. *RDX*: register the dock (*Getting started → Find USB disks*), add the shares.
3. *RDX → Set up a cartridge* with a blank cartridge; download the header backup and keep it away
   from the server.
4. First backup (*Start backup*), then turn on *Automatic backup*.

### B2. Hardware checklist

With a blank test cartridge, RDX enabled and a test share. Items 1-5 were done on the VM (Part C);
6 and 7 are still open.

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
6. **Open:** stop the array during a backup: the run stops, the cartridge stays in, closed
   (`ls /dev/mapper` shows no `rdx-*`), and an alert says it was interrupted. (In the VM this was
   simulated by running `event/stopping_svcs` in the middle of a throttled run.)
7. **Open:** with Unassigned Devices installed, inserting must not mount anything and must not hold
   the device.

A backup can be triggered without taking the cartridge out:
`echo "change $(cat /proc/sys/kernel/random/uuid) SHIVERDX=1" > /sys/block/sdX/uevent`.

### B3. Restore from a live stick

**Open:** open a cartridge on a machine without Unraid and Shive, using only the passphrase and
`RECOVERY.txt`, and copy files back. The procedure is in [RDX.md](RDX.md).

---

## Part C: verified on real systems

### Core on Unraid 7.3.2 / ZFS 2.3.4 (2026-09-11)

- `zfs send -R -I` carries a child dataset created after the baseline send; `readonly=on` on the
  target root is inherited by every child; the bookmark fallback sends `-i <bookmark>` and the target
  ends up in sync.
- Container discovery on Docker 29. Found and fixed: a bind-mounted subdirectory made `findmnt`
  report `dataset[/subpath]`.
- Found and fixed: a foreground `docker stop` deferred `stopping_svcs`' SIGTERM, so a container
  ignoring SIGTERM stayed down after an array stop; `docker stop` now runs backgrounded + `wait`.
- `zfs set`/`get`/`inherit shive:important` behave as the module expects.

### RDX with the real dock (Unraid 7.4.1 VM, 2026-11-26 to 2026-11-29)

Tandberg RDX dock (USB 1a5a:0006) with a 1 TB test cartridge passed through; for everything else
virtual cartridges (qcow2 attached as USB disks), pools `tank` and `vault` (key store).

- **Dock (B2 items 1-5):** insert and removal raise `change` with `DISK_MEDIA_CHANGE=1`, the
  partitions follow ~0.15 s later. Inserting ran the backup and ejected the cartridge, the eject's
  own event was merged. The button is locked during a backup (the dock flashes orange once and keeps
  the cartridge; the press raises no udev event). A braked share wrote nothing and left the
  cartridge closed in the drive. 128 MB/s write through rsync + ZFS + LUKS, scrub 132 MB/s.
- **Which snapshot:** a fresh own snapshot per run, swept again; a Docker-aware schedule's snapshot
  is read, and before its first run the share fails with "has no snapshot yet".
- **Interruptions:** `event/stopping_svcs` during a throttled run ended it in 1 s, pool exported,
  mapping closed. A cartridge pulled mid-copy (pool SUSPENDED, rsync in D state) ended the run within
  ~6 s; re-inserting rescued the open state and the backup ran to the end, content identical,
  scrub 0 errors.
- **Overwrite:** `shred` exists on Unraid 7.4.1 (coreutils 9.12); the real `shred -v -z -n 1` ran
  over a retired 1 GiB cartridge, record `full`, ejected. Pulling the cartridge mid-overwrite stopped
  it (`incomplete`); an ext4/GPT medium of the same capacity was refused.
- **GUI** (headless Chromium, de_DE): progress bars, retire and overwrite dialogs, keyring messages,
  History & Logs with the RDX logs; folder names with quotes and HTML open as plain folders; no
  JavaScript errors on any tab.

### README screenshots (Unraid 7.4.1 VM, 2026-12-09)

`docs/images/{en,de}/` come from the real WebUI (headless Firefox, 1400 px, en-US and de_DE) on
release 2026.12.02 with the JS/CSS of the progress-bar change. Demo data rebuilt as on 2026-11-29:
pools `tank` and `vault` (encrypted, key store) as image files, the three schedules with
`backup-nas` (the VM itself over SSH) as remote target, cartridges `offsite-1` / `offsite-2` as
qcow2 USB disks with one shared serial (the "dock"), the running backup throttled with
`--bwlimit`. The virtual dock cannot eject ("eject failed" in the run record; not shown in the GUI).

### Still open

- Core: whether `notify -l` works on 7.3 (drop it from `common.sh` if notifications arrive empty); a
  real array stop during a run (A6).
- RDX: a real array stop during a backup and Unassigned Devices (B2, items 6-7), restore from a live
  stick (B3).
