# Regression suite and simulator (not shipped in the plugin package)

## Running it

`bash test/run.sh` must run **as root in a throwaway Linux container** (it writes under `/boot`,
`/var`, `/mnt`) and **in a copy of the checkout** (it `sed -i`s `test/docker`). It needs php-cli,
jq, rsync, python3 and procps (`pkill`); the command is in the top-level README.md ("Contributing /
running the tests"). Every check prints PASS/FAIL, the exit status is non-zero if anything failed.

`run.sh` is one linear script: its sections (`sec "..."`) build on shared simulator state, there is
no per-test selection. To work on one area, trim the script in the container copy. It sources
`rdx.sh` (the RDX module) and then `i18n.sh` (the German translation) at the end.

Known noise:
- Under Podman "dataset restore rsync rc=0, .zfs preserved" fails, because `rsync -X` cannot set
  `security.selinux` xattrs in the container; the restored content is correct.
- A few checks depend on wall-clock seconds (log file picked by `ls -t`, same-minute snapshot names,
  timing limits). Under heavy load one can flake: re-run before assuming a regression.

## Helpers

- `apitest.php GET|POST 'op=...&k=v' [nocsrf]` drives `include/api.php` directly.
- `rdxt.php` calls `include/rdx.php` functions with JSON arguments (`call`, `validate`, `put`,
  `cfgsave`).
- `i18n.php check | missing | corpus F | formats F` validates the catalog `include/lang/de_DE.json`,
  lists texts without a German entry, and checks the messages the suite produced (`run.sh` exports
  `SHIVE_TEST_CORPUS`, which makes `log()` and `notify()` collect them) and every message format of
  the scripts (extracted by `i18n-formats.py`).

## Fakes

The fakes are stateful and stand in for the real tools on `PATH`:

- `zfs`, `zpool`: state in `/tmp/fakezfs.json`; snapshot contents are materialised under
  `/mnt/<pool>/.zfs/snapshot/`. Device pools (create with options incl. the compatibility-file
  check, export/import with altroot and readonly, scrub, status), mountpoint inheritance,
  `create -p`, holds, read-only pools. An exported device pool is keyed by its LUKS UUID, so a new
  `luksFormat` hides it, as on real disks. Failure injection: `/tmp/fakezpool.fail`,
  `/tmp/fakezfs.fail` (subcommand names), `/tmp/fakezpool.after-export` (a bash snippet run after an
  export). Not modelled: encryption, inherited properties other than mountpoint, `receive -F`;
  `-R -I` child handling is approximated.
- `docker`: containers in `/tmp/fakedocker.json` (`stop_delay`, `start_fail` for failure tests),
  every call logged to `/tmp/docker.log`.
- `findmnt`: maps paths to fake datasets; non-ZFS paths from `/tmp/fakefindmnt.json`
  (`{"/mnt/disk1": "/dev/mapper/md1p1 xfs"}`).
- `ssh`: runs the remote command locally, logs to `/tmp/ssh.log`.
- `fakerdx`: an RDX dock with cartridges, one Python file. `fakedock`, `cryptsetup`, `sgdisk`,
  `wipefs`, `mkfs.exfat`, `mount`, `umount`, `eject`, `udevadm`, `smartctl`, `blkid`, `lsblk`,
  `partprobe`, `sg_prevent`, `shred` and `at` are symlinks to it.
  - `fakedock insert <id> [bytes]`, `remove`, `press` (eject button, honours the lock), `state`,
    `media <id>`, `set <id> key=json` (e.g. `fail='{"sgdisk":1}'`, `scrub_errors=2`), `reset`.
  - Every block device is a regular file: `/dev/disk/by-id/usb-FAKE_RDX_DOCK_0001-0:0[-partN]`
    links into `/tmp/fakedock/`, cartridge state lives in `/tmp/fakemedia/<id>/`.
  - `cryptsetup` follows the real stdin rules (a key file is read whole, a typed passphrase is one
    line), returns rc 2 for a wrong key and refuses with rc 99 if a known secret appears in its
    arguments or environment (logged to `/tmp/fakecrypt-leaks.log`, checked at the end of `rdx.sh`).
  - `wipefs -a` refuses an exFAT partition without `-f`; after `wipefs` the old LUKS header comes
    back with the same partition layout, like on a real disk.
  - `at now` runs the job at once, any later time only queues it in `/tmp/fakeat.log`.
