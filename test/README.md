# Sandbox simulator (not shipped in the plugin package)

Stateful fakes used for the 2026-09-08 audit: `zfs`, `zpool` (state in /tmp/fakezfs.json, snapshot
contents materialised under /mnt/<pool>/.zfs/snapshot/), `docker` (/tmp/fakedocker.json), `findmnt`
(maps paths to fake datasets), `ssh` (runs the remote command locally, logs to /tmp/ssh.log).
`apitest.php GET|POST 'op=...&k=v' [nocsrf]` drives include/api.php.
`run.sh` is the regression suite: schedules/ids/names, cron incl. the update_cron
fallback, docker-aware runs, local + ssh replication, send-only, bookmarks, retention + important
flag propagation/sync, manual deletion, crash recovery, every restore path, API ops, tile.

RDX simulator (`fakerdx`, one Python file; `fakedock`, `cryptsetup`, `sgdisk`, `wipefs`,
`mkfs.exfat`, `mount`, `umount`, `eject`, `udevadm`, `smartctl`, `blkid`, `lsblk`, `partprobe` and
`at` are symlinks to it): an RDX dock with cartridges. `fakedock insert <id> [bytes]`, `remove`,
`press` (eject button, honours `eject -i on`), `state`, `set <id> key=json` (failure injection, e.g.
`fail='{"open":1}'`, `scrub_errors=2`, `pool_extra_used=...`), `reset`. Every block device is a
regular file: `/dev/disk/by-id/usb-FAKE_RDX_DOCK_0001-0:0[-partN]` link into /tmp/fakedock/, cartridge
state lives in /tmp/fakemedia/<id>/meta.json, a plain file (verifier container) keeps its LUKS
header inline. `cryptsetup` follows the real stdin rules (a key file, or `--key-file -`, is read
whole; a typed passphrase is one line), returns rc 2 for a wrong key and refuses with rc 99 if a
known secret ever appears in its arguments or environment (/tmp/fakecrypt-leaks.log). `zpool` now
also models device pools (create with options incl. the compatibility-file check, export/import
with altroot and readonly, scrub, status, get); `zfs` adds mountpoint inheritance, `create -p`,
holds and read-only pools; `zpool status -P` lists vdevs (device pools: their device; implicit
pools: `s['vdevs'][pool]` set by a test). `findmnt` also maps non-ZFS paths from
/tmp/fakefindmnt.json (`{"/mnt/disk1": "/dev/mapper/md1p1 xfs"}`). `at now` runs the job at once,
any later time only queues it in /tmp/fakeat.log. Failure injection: `fakedock set <id>
fail='{"sgdisk":1}'` (also mkfs, luksFormat, luksAddKey, open, mount), /tmp/fakezpool.fail and
/tmp/fakezfs.fail (subcommand names), /tmp/fakezpool.after-export (a bash snippet run after an
export). An exported device pool is keyed by its LUKS UUID, so a new luksFormat hides it, as on
real disks; `wipefs -a` refuses an exFAT partition without `-f`, like the real one. `rdx.sh` (sourced by `run.sh`) holds the RDX
checks, `rdxt.php` calls include/rdx.php functions with JSON arguments.

Setup: symlink src/usr/local/emhttp/plugins/shive to /usr/local/emhttp/plugins/shive, put this dir
first in PATH, create /boot/config/ident.cfg (timeZone) and /var/local/emhttp/var.ini (mdState,
csrf_token), a stub /usr/local/emhttp/webGui/scripts/notify, then `zfs create` a pool layout.
Known gaps vs. real ZFS: no encryption/keys, mountpoint is the only inherited property, `-R -I` child
handling approximated, no `receive -F`.

## Running it

Run it as root in a throwaway Linux container and in a *copy* of the checkout; the commands are in
the top-level README.md ("Contributing / running the tests"). Two things matter there: the suite
patches `test/docker` in place (`sed -i`), which on a bind-mounted working tree left the file
modified (mode), and the crash-recovery checks need `pkill` (package `procps`). Under Podman on
macOS one check ("dataset restore rsync rc=0, .zfs preserved") fails because `rsync -X` cannot set
`security.selinux` xattrs inside the VM; the restored content is correct.

## Harness flakiness under load

`run.sh`'s log-file and same-minute snapshot-naming checks depend on real wall-clock
timestamps (second granularity). Run many times back-to-back in a loaded/shared environment,
an occasional check can flake (log file picked by `ls -t` on a same-second tie, or a
subprocess-fork-heavy step taking longer than its neighbour). This is sandbox scheduling
jitter, not a product defect - the underlying logic for every check that has flaked here
(retention/important-flag propagation, replication) was independently confirmed via a
deterministic unit test with synthetic timestamps and via isolated repeated reproduction of
the real end-to-end path. If a run fails, re-run it before assuming a regression; a check
that fails consistently across several consecutive runs is the one worth investigating.

## Translation

`i18n.sh` (sourced last by `run.sh`) checks the German translation: the language rule, the
tab-title file in the language pack, German API replies and notifications with English logs, and
that every message the suite produced has a German form - `run.sh` exports `SHIVE_TEST_CORPUS`,
which makes `log()` and `notify()` collect them. `i18n-formats.py` extracts every message format of the scripts, which must all have a German
entry. `i18n.php check` validates the catalog
(`include/lang/de_DE.json`) on its own; `i18n.php missing` lists texts that still need an entry.
