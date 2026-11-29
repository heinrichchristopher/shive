# RDX cartridges – offline backups with Shive

Shive's RDX module copies chosen datasets and folders onto **encrypted removable cartridges**
(RDX, or any removable USB disk in a dock registered by its serial number). You insert a cartridge,
Shive backs it up and ejects it, and the cartridge goes back into the cupboard. A cartridge that is
not in the server is out of reach of ransomware, a broken pool, a fire in the rack or a mistake that
has already reached every online copy.

It complements Shive's schedules; it does not replace them:

| Layer | Protects against | Done by |
|---|---|---|
| Snapshots on the source pool | "I deleted that file" | Shive schedules |
| Local and remote replication | a failed disk or a failed server | Shive schedules |
| **RDX cartridge in the cupboard** | ransomware, theft, fire, errors replicated everywhere | **RDX** |

---

## What happens when a cartridge is inserted

```
insert ─► udev ─► at ─► shive-rdx-run
  checks (known cartridge? array started? key store green? keyring tab closed?)
  lock the eject button ─► unlock LUKS with the key file ─► import the pool
  for every share of this cartridge:
      snapshot of the source ─► dry run ─► brake ─► space forecast
      ─► rsync ─► snapshot on the cartridge (current + one predecessor)
  orphans, scrub when due ─► export ─► close ─► unlock the button
  all fine: eject                      anything wrong: stays in, closed, alert
```

**Which state is backed up.** For a ZFS dataset Shive reads a snapshot, never the live data:

- **Normally** RDX takes a fresh, plain `zfs snapshot` the moment the cartridge is inserted
  (`shive-<cartridge id>-DDMMYYYY-HHMM`), holds it while it reads and removes it afterwards. The
  containers keep running, so the state is crash-consistent - as after a power cut.
- **If an enabled, Docker-aware Shive schedule covers the dataset**, RDX reads that schedule's
  newest snapshot instead - it was taken with the containers stopped. The backup is then as old as
  that snapshot: RDX warns when it is older than twice the schedule's interval, and refuses the
  share (alert) when the schedule has not taken one yet.
- **A folder that is not a ZFS dataset** is copied live, in passes, until a pass finds nothing left
  to do (at most 5 passes); the report marks it "not consistent".

The share form says which of the three applies before you save, and the share list shows it per
share ("fresh snapshot" / "last snapshot of ‹schedule›" / "live").

**The brake.** Before writing anything a dry run measures what would change. More than 10 % of the
files deleted or 20 % of the data changed (both adjustable per share, "stop" or "warn only") stops
that share: nothing is written, the cartridge stays in the drive and an alert names the most
affected directories. If the change was intended, **Release once and back up** lets it pass on the
next run. The first run of a share on a cartridge is never braked.

**Space.** A forecast from the dry run warns at 85 % and stops a share before the cartridge would be
more than 90 % full. The set then needs another cartridge.

**On the cartridge** every share is its own dataset. After each successful copy Shive takes a
snapshot there and keeps exactly two: the current one and its predecessor - the predecessor is never
sacrificed, so a run that copied something unwanted can still be undone from the cartridge.
Datasets whose share no longer belongs to the cartridge are reported as orphans and only deleted
after you confirm it. Every 4th run (at the latest after 31 days) the pool is scrubbed.

**When anything goes wrong** the cartridge stays in the drive, exported and closed, and an alert
explains why. Only a fully successful run ejects.

---

## Setting it up

All of this happens in the WebGUI, tabs **RDX** and **Keyring**.

1. **Key store** (Keyring tab). The key files of the cartridges, the LUKS header backups and the
   passphrase verifiers live here. A traffic light checks it: not on the flash drive, reachable,
   on an encrypted pool, not exported as a share, no snapshots that could keep old keys. Backups
   only run while it is green or yellow. The key store is never offered as a backup source. Files
   that belong to no cartridge any more (for example after the configuration was lost) are listed
   with a button to delete them - Shive never deletes them by itself, because in that situation they
   are the way to take a cartridge back.
2. **Passphrase profile** (Keyring tab), e.g. "Home". Shive generates a passphrase of 8 words,
   shows it **once** and asks for two of the words to make sure it was written down. It is never
   stored on the server - a small LUKS container ("verifier") only lets Shive check a typed
   passphrase. It opens every cartridge of the profile without the server (see *Restore*).
3. **Register the dock** (RDX tab). From then on Shive only ever touches that one device; the
   Unraid flash drive is never offered.
4. **Set up a cartridge** (RDX tab, wizard). Insert a blank cartridge, give it a label, choose the
   shares and the profile, and type the label once to confirm - this is the only step that erases
   anything, and it only works on the registered dock. Layout: a 128 MiB exFAT partition `RDX-INFO`
   with `RECOVERY.txt`, and a LUKS2 partition with a ZFS pool `rdx-<cartridge id>`. Key slot 0 is the
   key file (for the automatic backups), key slot 1 the profile's passphrase (for emergencies).
5. **Shares** (RDX tab). A share is a name on the cartridge plus a source - a ZFS dataset or a
   folder below `/mnt/<pool>/`. Shares can be added and removed at any time. A share usually lives
   on one cartridge; when it outgrows it, give it a set of several cartridges: each top-level
   directory then belongs to exactly one of them (the assignment table - new directories go to the
   cartridge with the most free space, loose files to the first one). A directory can be split one
   level deeper and moved to another cartridge; the move is a handover that keeps the old copy
   until the new one has been written.

Turn **Automatic backup** on in the RDX tab, and every insertion starts a backup.

**Label.** The name you give a cartridge is only what you read on the sticker and in messages; its
identity is a random id (and the LUKS UUID). A label that an active cartridge already has is refused
- the form says which cartridge - because two cartridges that look alike are how the wrong one gets
pulled from the cupboard. A retired cartridge frees its label.

## Retiring a cartridge

**Retire…** on a cartridge card takes it out of its sets (its directories go to the other cartridges
of each set on their next run) and deletes its key file and header backup. What happens to the data
on it is your choice, asked in the same dialog:

| Choice | Result |
|---|---|
| **keep it** (default) | Nothing is erased. The passphrase still opens the cartridge - the way to read it in an emergency. |
| **make it unreadable** | Erases the encryption header (seconds, cartridge in the dock). Without the header not even the passphrase opens it. Header backups kept elsewhere (flash backups, snapshots of the key store) would undo this. |
| **overwrite everything** | `shred -v -z -n 1` over the whole cartridge in the background: one pass of random data, one of zeros. Takes hours (about 5-6 h per TB at 100 MB/s); the dock is busy meanwhile, the progress shows on the RDX tab, and the cartridge is ejected when it is done. |

Retired cartridges stay listed under **Retired cartridges** with what became of their data. From
there a cartridge whose data was kept can still be overwritten later, and an overwrite that did
not finish can be started again. Flash media (SSD, USB sticks) keep spare cells that no overwrite
reaches - for those only encryption protects.

**The overwrite only ever writes to the registered dock.** Before the first byte Shive checks that
the device is the registered dock (by its udev serial), is a whole disk, is not the Unraid boot
device, is not mounted, mapped or in use, has the capacity of this cartridge, and holds this
cartridge's LUKS container. A cartridge without a container any more (made unreadable, or an
earlier overwrite was interrupted) is identified by the typed label and the capacity - and it must
be blank: a cartridge that carries a partition table or a file system is somebody's data and is
refused, even when it has the same capacity. While it writes, a watchdog repeats the check every
second; if the medium was changed or removed, the job is killed on the spot. The eject button is
locked meanwhile. Nothing resumes by itself: after an interruption you start it again and type the
label again.

---

## While it runs

- The **RDX tab** shows the run on the cartridge's card: phase ("checking photos", "copying photos",
  "scrubbing"), share *n of m*, percentage, amount, speed and time left. The percentage is measured
  against what the dry run expects.
- The **dashboard tile** shows the same bar under the cartridge, and the overall traffic light turns
  red when a cartridge's last run ended in error, brake, no space or interruption.
- **Start backup** runs it without taking the cartridge out; **Cancel and eject** closes and ejects.
- While the **Keyring tab** is open, an inserted cartridge is not backed up (it may have been
  inserted for a key action); start it from the RDX tab afterwards.

## Reminders and rotation

A daily check (09:17) reminds you of cartridges not inserted for 30 days. Passphrases can be
rotated per profile: Shive generates a new one, and every cartridge of the profile switches to it
when it is next inserted while the rotation window (24 h) is open.

---

## When something interrupts a backup

| Situation | What Shive does |
|---|---|
| **Array stopped during a backup** | The array-stop hook ends the run by its process id; rsync and its helpers are stopped as a group, the pool is exported and the cartridge closed (with retries), and it stays in the drive with an "interrupted" alert. |
| **Cartridge pulled, cable or power lost** | A watchdog notices within seconds, stops the copy and ends the run with its own alert ("the cartridge was lost during the backup"). Put the cartridge back: the next run first closes the stale state properly (reopen, `zpool clear`, export, close) and then backs up as usual. If a process hangs in the kernel and nothing changes, a restart clears it - the data on the cartridge is not at risk, its previous snapshot is untouched. |
| **Crash or power loss of the server** | A marker remembers the open cartridge until it is closed; the next page load, the next array start or the next run cleans up (holds released, own snapshots removed, export, close). |
| **An overwrite is interrupted** (cancelled, medium changed, cartridge pulled, server restarted) | The cartridge is marked "overwrite did not finish", an alert says why, nothing resumes. Start it again from **Retired cartridges**. |
| **A replication stream carried an RDX snapshot along** | `zfs send -I` takes every snapshot in its range, including one RDX holds at that moment. Shive removes it on the target right after the receive. |

---

## Restore

**On the server** open the cartridge by hand with its passphrase:

```bash
touch /var/local/shive/rdx/restore-mode      # an inserted cartridge is not backed up meanwhile
cryptsetup open /dev/disk/by-id/<dock>-part2 rdx      # type the passphrase
zpool import -d /dev/mapper -o readonly=on -R /mnt/rdx rdx-<cartridge id>
# the shares are folders below /mnt/rdx/, the previous state is in /mnt/rdx/<share>/.zfs/snapshot/
zpool export rdx-<cartridge id> && cryptsetup close rdx
rm /var/local/shive/rdx/restore-mode
```

**Without Unraid** - every cartridge carries the steps in `RECOVERY.txt` on its `RDX-INFO`
partition (readable on any computer): boot a Linux live system with ZFS (e.g. Ubuntu), install
`zfsutils-linux` and `cryptsetup` if needed, find the partition labelled `shive-rdx`, unlock it by
typing the passphrase, import the pool read-only, copy the files, export and close. Only the
passphrase is needed - keep it outside the server (password manager, paper in a safe place).

---

## Settings

RDX tab → Settings (stored in `/boot/config/plugins/shive/rdx/rdx.cfg`):

| Setting | Default | Meaning |
|---|---|---|
| Brake: deleted / changed | 10 % / 20 % | default for new shares (each share has its own) |
| Fill warning / stop | 85 % / 90 % | space forecast |
| Scrub every … runs / at the latest after … days | 4 / 31 | |
| Reminder after … days | 30 | 0 = off |
| Rotation window | 24 h | how long a rotated passphrase waits for cartridges |
| Verify passphrase every … months | 12 | the Keyring tab asks you to type it |
| Live copy: passes | 5 | folders without ZFS |
| Mount point while backing up | `/mnt/addons/shive-rdx` | |

## Files

| Location | Content |
|---|---|
| `/boot/config/plugins/shive/rdx/rdx.cfg` | settings, dock, key store path |
| `/boot/config/plugins/shive/rdx/profiles.json` | passphrase profiles (names, generations - no secrets) |
| `/boot/config/plugins/shive/rdx/cartridges.json` | cartridges, shares, assignment table |
| `<key store>/keys/<luks uuid>.key` | key file of a cartridge |
| `<key store>/headers/<cartridge id>.img` | LUKS header backup |
| `<key store>/verifiers/<profile id>.luks` | checks a typed passphrase |
| `/var/local/shive/rdx/` | run state, last run per cartridge, locks (RAM) |
| `/var/log/shive/rdx/` | run logs |
| `/var/log/shive/rdx-init.log`, `rdx-keys.log`, `rdx-shred.log` | setup and retire, keyring actions, overwrites of retired cartridges |

All of these logs can be read in **History & Logs** as well.

## Command line

```bash
shive-rdx-run [--no-eject] [--wait]      # back up the inserted cartridge
shive-rdx-run release --cartridge <id> --share <key>
shive-rdx-run eject | recover | remind
shive-rdx-init dock-list | dock-register --byid … | inspect | cartridge …
shive-rdx-keys …                          # key store, profiles, rotation, key slots
shive-rdx-retire --cartridge <id> --confirm <label> [--wipe | --shred]
shive-rdx-shred start --cartridge <id> --confirm <label> | cancel | status
```

Design details: [ARCHITECTURE.md](ARCHITECTURE.md), section "RDX module".
