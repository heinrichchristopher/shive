#!/bin/bash
# rdx-preflight.sh - hardware and platform checks before the Shive RDX module is built.
#
# Run as root on the Unraid server the RDX dock is attached to:
#     bash rdx-preflight.sh                  # everything that is safe, asks before each hardware step
#     bash rdx-preflight.sh --help           # all options
#
# Safety: in its default mode this script writes to NO disk. All LUKS/ZFS/partitioning probes run on
# loop files in RAM and are removed on exit. The cartridge is only read (SMART, a 2 GiB read test) and
# ejected. The only destructive step is --write-test, which needs the dock's by-id path on the command
# line, refuses any device that is not the confirmed dock and asks you to type that path again.
#
# Output: a Markdown report (default /tmp/rdx-preflight-<date>.md, i.e. RAM - not the flash drive).
# It contains no secrets; the passphrases used are fixed test strings for throw-away containers.
#
# Not shipped in the plugin package (build.sh packs src/ only).
set -uo pipefail
export LC_ALL=C
PREFLIGHT_VERSION="2026.11.26"

# ---------------------------------------------------------------- options
usage() {
  cat <<'EOF'
Usage: rdx-preflight.sh [options]

  --only LIST            run only these steps (comma separated)
  --skip LIST            skip these steps
                         steps: sys tools pools shares connect addons crypt stack rsync at dock hw notify write
  --dock DEV|SERIAL      use this device as RDX dock (/dev/sdX, /dev/disk/by-id/..., or its ID_SERIAL)
  --non-interactive      never ask; steps that need a human are skipped
  --big                  rsync test with 500000 files instead of 50000
  --scratch DIR          where the rsync test tree is built (default: RAM under /tmp)
  --notify-test          send one Unraid test notification (with -l link) and ask whether it arrived
  --write-test PATH      DESTRUCTIVE throughput test on a blank TEST cartridge in the dock.
                         PATH must be the dock's /dev/disk/by-id/usb-... path (whole device).
  --write-gib N          amount of data for --write-test (default 20)
  --report FILE          report file (default /tmp/rdx-preflight-<date>.md)
  -h, --help             this help

Steps:
  sys      Unraid/kernel/ZFS version, RAM, array state
  tools    required binaries and their versions                      (concept check 5, 7)
  pools    which pools/disks sit on LUKS, two detection methods       (check 9)
  shares   share .cfg format on this Unraid version                   (check 9)
  connect  Unraid Connect flash backup: active? what is uploaded?     (check 8)
  addons   is /mnt/addons free to use                                 (check 5)
  crypt    cryptsetup features on a file: stdin keyfile, --test-passphrase --key-slot,
           slot handling, header backup, 16 MiB verifier container    (check 7)
  stack    GPT + exFAT + LUKS2 + ZFS pool on a loop device, export/import, readonly import (check 5, 7)
  rsync    --itemize-changes dry run: are deletions reported reliably (check 10)
  at       'at now' works
  dock     find the RDX dock, udev properties, media-change polling
  hw       interactive: insert/eject cartridge -> udev events, test udev rule -> at chain,
           Unassigned Devices behaviour, SMART, read speed, eject lock (check 1, 2, 3, 4, 6)
  notify   only with --notify-test
  write    only with --write-test                                     (check 6)
EOF
}

ONLY=""; SKIP=""; DOCK_ARG=""; INTERACTIVE=1; BIG=0; SCRATCH=""; NOTIFY_TEST=0
WRITE_PATH=""; WRITE_GIB=20; REPORT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --only) ONLY="${2:-}"; shift 2;;
    --skip) SKIP="${2:-}"; shift 2;;
    --dock) DOCK_ARG="${2:-}"; shift 2;;
    --non-interactive) INTERACTIVE=0; shift;;
    --big) BIG=1; shift;;
    --scratch) SCRATCH="${2:-}"; shift 2;;
    --notify-test) NOTIFY_TEST=1; shift;;
    --write-test) WRITE_PATH="${2:-}"; shift 2;;
    --write-gib) WRITE_GIB="${2:-}"; shift 2;;
    --report) REPORT="${2:-}"; shift 2;;
    -h|--help) usage; exit 0;;
    *) echo "unknown option: $1 (see --help)" >&2; exit 2;;
  esac
done
[[ "$WRITE_GIB" =~ ^[0-9]+$ ]] && [ "$WRITE_GIB" -ge 1 ] || { echo "--write-gib needs a positive number" >&2; exit 2; }
[ -t 0 ] || INTERACTIVE=0
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 2; }

TS=$(date +%Y%m%d-%H%M)
REPORT="${REPORT:-/tmp/rdx-preflight-$TS.md}"
WORK=$(mktemp -d /tmp/rdx-preflight.XXXXXX) || { echo "mktemp failed" >&2; exit 1; }
chmod 0700 "$WORK"
BODY="$WORK/body.md"; : > "$BODY"
RAND=$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')
KDF=(--pbkdf argon2id --pbkdf-memory 1048576 --pbkdf-parallel 4 --iter-time 2000)   # as in the concept
TESTPASS="able baker cider delta eagle fable gamma"          # fixed test string, throw-away containers only
TESTPASS2="harbor ivory jumper kettle lemon mango nectar"

# ---------------------------------------------------------------- report helpers
SUMMARY=()
if [ -t 1 ]; then C_OK=$'\e[32m'; C_WARN=$'\e[33m'; C_FAIL=$'\e[31m'; C_DIM=$'\e[2m'; C_OFF=$'\e[0m'
else C_OK=""; C_WARN=""; C_FAIL=""; C_DIM=""; C_OFF=""; fi

# sum <OK|WARN|FAIL|SKIP|INFO> <check> <detail>
sum() {
  SUMMARY+=("$1|$2|$3")
  local c="$C_DIM"
  case "$1" in OK) c="$C_OK";; WARN) c="$C_WARN";; FAIL) c="$C_FAIL";; esac
  printf '  %s%-4s%s %s - %s\n' "$c" "$1" "$C_OFF" "$2" "$3"
}
section() { printf '\n## %s\n' "$1" >> "$BODY"; printf '\n== %s\n' "$1"; }
note() { printf '\n%s\n' "$*" >> "$BODY"; }
MAXLINES=80
LAST_OUT=""
# _record <title> <rc> <output>
_record() {
  local n; n=$(printf '%s\n' "$3" | wc -l)
  {
    printf '\n`$ %s` (rc=%s)\n\n```\n' "$1" "$2"
    printf '%s\n' "$3" | head -n "$MAXLINES"
    [ "$n" -gt "$MAXLINES" ] && printf '... (%s more lines)\n' $((n - MAXLINES))
    printf '```\n'
  } >> "$BODY"
}
# cmd <title> <command...>   - run, record output, return rc
cmd() {
  local title="$1"; shift
  local rc; LAST_OUT=$(timeout "${CMD_TIMEOUT:-120}" "$@" 2>&1); rc=$?
  _record "$title" "$rc" "$LAST_OUT"; return $rc
}
# cmd_in <stdin-file> <title> <command...>
cmd_in() {
  local in="$1" title="$2"; shift 2
  local rc; LAST_OUT=$(timeout "${CMD_TIMEOUT:-120}" "$@" < "$in" 2>&1); rc=$?
  _record "$title" "$rc" "$LAST_OUT"; return $rc
}
have() { command -v "$1" >/dev/null 2>&1; }
need() { local t miss=(); for t in "$@"; do have "$t" || miss+=("$t"); done; [ ${#miss[@]} -eq 0 ] && return 0; MISSING="${miss[*]}"; return 1; }
now() { date +%s.%N; }
secs() { awk -v a="$1" -v b="$2" 'BEGIN{printf "%.1f", b-a}'; }
uptime_s() { cut -d' ' -f1 /proc/uptime; }
mem_avail_mb() { awk '/^MemAvailable:/{print int($2/1024)}' /proc/meminfo; }

ask_enter() { [ "$INTERACTIVE" = 1 ] || return 1; local _a; read -r -p "  >> $1  [Enter] " _a; return 0; }
ask_yn() { [ "$INTERACTIVE" = 1 ] || return 1; local a; read -r -p "  >> $1 [y/N] " a; [[ "$a" =~ ^[yYjJ] ]]; }

# ---------------------------------------------------------------- cleanup (LIFO)
CLEANUP=()
on_cleanup() { CLEANUP+=("$1"); }
run_cleanup() {
  local i
  for ((i=${#CLEANUP[@]}-1; i>=0; i--)); do eval "${CLEANUP[$i]}" >/dev/null 2>&1 || true; done
  CLEANUP=()
}
ABORTED=0
finish() {
  local rc=$?
  trap - EXIT INT TERM
  run_cleanup
  write_report
  rm -rf "$WORK"
  echo
  echo "Report: $REPORT"
  [ "$ABORTED" = 1 ] && echo "(aborted - report is partial)"
  exit $rc
}
trap finish EXIT
trap 'ABORTED=1; echo; echo "interrupted - cleaning up"; exit 130' INT TERM

write_report() {
  {
    echo "# Shive RDX preflight report"
    echo
    echo "- generated: $(date -Is)"
    echo "- script: rdx-preflight.sh $PREFLIGHT_VERSION"
    echo "- options: only='${ONLY}' skip='${SKIP}' dock='${DOCK_ARG}' interactive=$INTERACTIVE big=$BIG write-test='${WRITE_PATH}' write-gib=$WRITE_GIB"
    [ "$ABORTED" = 1 ] && echo "- **ABORTED - partial report**"
    echo
    echo "## Summary"
    echo
    echo "| Result | Check | Detail |"
    echo "|---|---|---|"
    local l s c d
    for l in "${SUMMARY[@]}"; do
      s="${l%%|*}"; l="${l#*|}"; c="${l%%|*}"; d="${l#*|}"
      printf '| %s | %s | %s |\n' "$s" "$c" "${d//|/\\|}"
    done
    cat "$BODY"
  } > "$REPORT"
}

want() {
  local s="$1"
  if [ -n "$ONLY" ]; then [[ ",$ONLY," == *",$s,"* ]] || return 1; fi
  [[ ",$SKIP," == *",$s,"* ]] && return 1
  return 0
}

echo "Shive RDX preflight $PREFLIGHT_VERSION - report goes to $REPORT"

# ================================================================= steps
step_sys() {
  section "System"
  local ver; ver=$(sed -n 's/^version="\(.*\)"/\1/p' /etc/unraid-version 2>/dev/null)
  if [ -n "$ver" ]; then sum OK "system" "Unraid $ver, kernel $(uname -r)"
  else sum WARN "system" "not an Unraid system (/etc/unraid-version missing) - Unraid-specific checks will be skipped"; fi
  cmd "uname -a" uname -a
  have zfs && cmd "zfs version" zfs version
  cmd "free -m" free -m
  cmd "nproc" nproc
  local md; md=$(sed -n 's/^mdState="\(.*\)"/\1/p' /var/local/emhttp/var.ini 2>/dev/null)
  note "Array state (mdState): ${md:-unknown}"
  local m; m=$(mem_avail_mb)
  if [ "${m:-0}" -ge 2048 ]; then sum OK "RAM" "${m} MiB available (argon2id needs 1 GiB per unlock)"
  else sum WARN "RAM" "only ${m} MiB available - argon2id with 1 GiB may fail"; fi
}

step_tools() {
  section "Tools (concept checks 5 and 7)"
  local required=(cryptsetup sgdisk wipefs mkfs.exfat eject at udevadm rsync lsblk blkid losetup flock jq php zpool zfs logger timeout findmnt)
  local optional=(smartctl partprobe blockdev fuser dmsetup git)
  local t v miss=()
  note "| tool | path | version |"$'\n'"|---|---|---|"
  for t in "${required[@]}" "${optional[@]}"; do
    if have "$t"; then
      case "$t" in
        at) v=$(at -V 2>&1 | head -1);;
        php) v=$(php -v 2>/dev/null | head -1);;
        mkfs.exfat) v=$(mkfs.exfat -V 2>&1 | head -1);;
        zpool|zfs) v=$(zfs version 2>/dev/null | head -1);;
        blkid) v=$(blkid -V 2>&1 | head -1);;
        logger|timeout|findmnt|flock|wipefs|losetup|lsblk|eject|fuser|blockdev|partprobe) v=$("$t" --version 2>&1 | head -1);;
        *) v=$("$t" --version 2>&1 | head -1);;
      esac
      printf '| %s | %s | %s |\n' "$t" "$(command -v "$t")" "${v//|/\\|}" >> "$BODY"
    else
      printf '| %s | **missing** | |\n' "$t" >> "$BODY"
      for v in "${required[@]}"; do [ "$v" = "$t" ] && miss+=("$t"); done
    fi
  done
  if [ ${#miss[@]} -eq 0 ]; then sum OK "required tools" "all present (cryptsetup $(cryptsetup --version 2>/dev/null | awk '{print $2}'), rsync $(rsync --version | awk 'NR==1{print $3}'))"
  else sum FAIL "required tools" "missing: ${miss[*]}"; fi
  local o=()
  for t in "${optional[@]}"; do have "$t" || o+=("$t"); done
  [ ${#o[@]} -gt 0 ] && sum WARN "optional tools" "missing: ${o[*]}"
  if pgrep -x atd >/dev/null 2>&1; then sum OK "atd" "running"; else sum WARN "atd" "atd not running - 'at now' jobs would never start"; fi
}

step_pools() {
  section "Pools on LUKS (concept check 9)"
  need zpool lsblk || { sum SKIP "pool encryption" "missing: $MISSING"; return; }
  cmd "zpool list" zpool list -H -o name,health,size,alloc,free
  local p dev chain crypt plain tbl=""
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    crypt=0; plain=0
    cmd "zpool status -P $p" zpool status -P "$p"
    while IFS= read -r dev; do
      [ -b "$dev" ] || continue
      chain=$(lsblk -s -n -o NAME,TYPE "$dev" 2>/dev/null | awk '{print $NF}' | tr '\n' ' ')
      case " $chain " in *" crypt "*) crypt=$((crypt+1));; *) plain=$((plain+1));; esac
      tbl+="| $p | $dev | $chain |"$'\n'
    done < <(zpool status -P "$p" 2>/dev/null | awk '$1 ~ /^\/dev\// {print $1}')
    if [ $crypt -gt 0 ] && [ $plain -eq 0 ]; then sum INFO "pool $p" "all $crypt vdev(s) on LUKS (lsblk chain)"
    elif [ $crypt -eq 0 ] && [ $plain -gt 0 ]; then sum INFO "pool $p" "not on LUKS ($plain vdev(s))"
    else sum WARN "pool $p" "mixed or unknown: $crypt LUKS, $plain plain vdev(s)"; fi
  done < <(zpool list -H -o name 2>/dev/null)
  note "Method A - device chain per vdev (lsblk -s, TYPE column bottom-up):"
  note "| pool | vdev | chain |"$'\n'"|---|---|---|"$'\n'"$tbl"
  cmd "zfs native encryption (pool roots)" zfs get -H -o name,value encryption -d 0
  if [ -f /var/local/emhttp/disks.ini ]; then
    note "Method B - /var/local/emhttp/disks.ini (Unraid's own view):"
    local t
    t=$(awk -F= '
      /^\[/ { if (n!="") print "| " n " | " ty " | " dv " | " fs " | " ls " | " st " |"; n=""; ty=""; dv=""; fs=""; ls=""; st=""; next }
      { gsub(/"/,"",$2) }
      $1=="name"{n=$2} $1=="type"{ty=$2} $1=="device"{dv=$2} $1=="fsType"{fs=$2} $1=="luksState"{ls=$2} $1=="fsStatus"{st=$2}
      END { if (n!="") print "| " n " | " ty " | " dv " | " fs " | " ls " | " st " |" }' /var/local/emhttp/disks.ini)
    note "| name | type | device | fsType | luksState | fsStatus |"$'\n'"|---|---|---|---|---|---|"$'\n'"$t"
    sum INFO "disks.ini" "present - compare method A and B in the details"
  else
    sum SKIP "disks.ini" "not found (not Unraid?)"
  fi
  cmd "lsblk overview" lsblk -o NAME,TYPE,FSTYPE,SIZE,MOUNTPOINTS
}

step_shares() {
  section "Share configuration format (concept check 9)"
  local d=/boot/config/shares
  [ -d "$d" ] || { sum SKIP "share .cfg" "$d not found"; return; }
  local files=("$d"/*.cfg)
  [ -e "${files[0]}" ] || { sum WARN "share .cfg" "no .cfg files in $d"; return; }
  sum INFO "share .cfg" "${#files[@]} share config file(s)"
  cmd "keys used across all share .cfg files" sh -c "grep -ho '^[A-Za-z0-9_]*=' $d/*.cfg | sort | uniq -c"
  cmd "sample: ${files[0]}" cat "${files[0]}"
  local t f
  t=$(for f in "${files[@]}"; do
    awk -F= -v n="$(basename "$f" .cfg)" '{gsub(/"/,"",$2); v[$1]=$2}
      END{printf "| %s | %s | %s | %s | %s | %s |\n", n, v["shareExport"], v["shareExportNFS"], v["shareSecurity"], v["shareUseCache"], v["shareCachePool"]}' "$f"
  done)
  note "| share | shareExport | shareExportNFS | shareSecurity | shareUseCache | shareCachePool |"$'\n'"|---|---|---|---|---|---|"$'\n'"$t"
  if [ -d /mnt/user ]; then
    local m=() x
    for x in /mnt/user/*/; do x=$(basename "$x"); [ -f "$d/$x.cfg" ] || m+=("$x"); done
    note "Top-level folders in /mnt/user without a .cfg: ${m[*]:-(none)}"
  fi
  [ -f /var/local/emhttp/shares.ini ] && cmd "shares.ini (first 40 lines)" head -n 40 /var/local/emhttp/shares.ini
}

step_connect() {
  section "Unraid Connect flash backup (concept check 8)"
  local plg
  local f; plg=""
  for f in /var/log/plugins/*; do case "${f,,}" in *connect*|*my.servers*|*unraid-api*) plg+="${f##*/} ";; esac; done
  note "Related plugins: ${plg:-(none)}"
  if [ -d /boot/.git ]; then
    sum WARN "flash backup" "/boot/.git exists - a flash backup repository is set up; check what it uploads"
    if have git; then
      cmd "last flash backup commit" git -C /boot log -1 --format='%ci %s'
      cmd "remote (credentials masked)" sh -c "git -C /boot remote -v | sed -E 's#//[^@/]*@#//***@#'"
      cmd "would config/plugins/shive/rdx/ be uploaded? (empty output = yes, uploaded)" git -C /boot check-ignore -v config/plugins/shive/rdx/cartridges.json
    fi
    [ -f /boot/.gitignore ] && cmd "/boot/.gitignore" cat /boot/.gitignore
  else
    sum OK "flash backup" "no /boot/.git - flash backup does not seem to be active"
  fi
  local c=/boot/config/plugins/dynamix.my.servers/myservers.cfg
  [ -f "$c" ] && cmd "myservers.cfg keys (values masked)" sh -c "sed -E 's/=.*/=***/' '$c'"
}

step_addons() {
  section "/mnt/addons (concept check 5)"
  if [ -d /mnt/addons ]; then
    cmd "ls -la /mnt/addons" ls -la /mnt/addons
    cmd "mounts below /mnt/addons" findmnt -R /mnt/addons
    sum INFO "/mnt/addons" "exists (see details for current use)"
  else
    sum INFO "/mnt/addons" "does not exist yet"
  fi
  if [ -d /usr/local/emhttp/plugins ]; then
    cmd "plugins that mention /mnt/addons" sh -c "grep -rlI --exclude-dir=images /mnt/addons /usr/local/emhttp/plugins 2>/dev/null | head -20"
  fi
}

# ---- cryptsetup on plain files (no device-mapper needed)
luks_slots() { cryptsetup luksDump "$1" 2>/dev/null | awk '/^Keyslots:/{k=1;next} /^[A-Za-z]/{k=0} k && /^ +[0-9]+: luks2/{sub(":","",$1); printf "%s ", $1}'; }
step_crypt() {
  section "cryptsetup features (concept check 7)"
  need cryptsetup || { sum SKIP "cryptsetup" "missing"; return; }
  cmd "cryptsetup --version" cryptsetup --version
  local f="$WORK/c1.img" key="$WORK/c1.key" p1="$WORK/p1" p1nl="$WORK/p1nl" p2="$WORK/p2" wrong="$WORK/wrong" t0 t1 rc
  head -c 4096 /dev/urandom > "$key"
  printf '%s' "$TESTPASS" > "$p1"; printf '%s\n' "$TESTPASS" > "$p1nl"; printf '%s' "$TESTPASS2" > "$p2"; printf 'wrong words here\n' > "$wrong"
  truncate -s 64M "$f"

  t0=$(now)
  cmd_in "$key" "luksFormat luks2 argon2id (concept KDF) --key-file - (keyfile via stdin)" \
    cryptsetup luksFormat --type luks2 --batch-mode "${KDF[@]}" --label shive-preflight --key-file - "$f"
  rc=$?; t1=$(now)
  if [ $rc -eq 0 ]; then sum OK "[7] keyfile via stdin" "luksFormat --key-file - works ($(secs "$t0" "$t1") s incl. KDF benchmark)"
  else sum FAIL "[7] keyfile via stdin" "luksFormat --key-file - failed (rc=$rc)"; return; fi

  cmd_in "$p1" "luksAddKey: authorise with keyfile, new passphrase from stdin ('-'), no trailing newline" \
    cryptsetup luksAddKey "${KDF[@]}" --key-file "$key" "$f" -
  rc=$?
  note "Keyslots now: $(luks_slots "$f")"
  [ $rc -eq 0 ] && sum OK "[7] passphrase via stdin" "luksAddKey ... - works, slots: $(luks_slots "$f")" || sum FAIL "[7] passphrase via stdin" "luksAddKey ... - failed (rc=$rc)"

  t0=$(now)
  cmd_in "$p1nl" "typed-style passphrase (stdin, newline-terminated) --test-passphrase --key-slot 1" \
    cryptsetup open --test-passphrase --key-slot 1 "$f"
  rc=$?; t1=$(now)
  if [ $rc -eq 0 ]; then sum OK "[7] --test-passphrase --key-slot" "works; typed passphrase matches one added via stdin; unlock KDF took $(secs "$t0" "$t1") s"
  else sum FAIL "[7] --test-passphrase --key-slot" "rc=$rc - passphrase added via stdin does NOT match the typed one"; fi

  cmd_in "$wrong" "wrong passphrase -> expected rc 2" cryptsetup open --test-passphrase --key-slot 1 "$f"
  note "rc for a wrong passphrase: $? (simulator must return the same)"
  cmd_in "$key" "keyfile via stdin for open --test-passphrase --key-slot 0" cryptsetup open --test-passphrase --key-slot 0 --key-file - "$f"
  [ $? -eq 0 ] && sum OK "[7] keyfile unlock via stdin" "open --key-file - works" || sum FAIL "[7] keyfile unlock via stdin" "failed"
  cmd "missing device -> rc" cryptsetup luksUUID "$WORK/does-not-exist"
  note "rc for a missing device: $?"

  # pitfall: a passphrase piped WITH newline as keyfile is a different key than the typed one
  cmd_in "$p1nl" "pitfall: add passphrase WITH trailing newline as keyfile ('-')" cryptsetup luksAddKey --pbkdf pbkdf2 --iter-time 100 --key-file "$key" "$f" -
  local nlslot; nlslot=$(luks_slots "$f" | awk '{print $NF}')
  cmd_in "$p1nl" "typed-style test against that slot ($nlslot) -> expected to FAIL" cryptsetup open --test-passphrase --key-slot "$nlslot" "$f"
  if [ $? -ne 0 ]; then sum INFO "[7] newline pitfall" "confirmed: passphrases must be piped without trailing newline (printf '%s')"
  else sum WARN "[7] newline pitfall" "not reproduced - cryptsetup strips the newline here"; fi
  cmd "luksKillSlot $nlslot authorised by keyfile" cryptsetup -q luksKillSlot --key-file "$key" "$f" "$nlslot"
  [ $? -eq 0 ] && sum OK "[7] luksKillSlot with keyfile" "works" || sum FAIL "[7] luksKillSlot with keyfile" "failed"

  # rotation as in the concept: add new passphrase into a free slot, kill slot 1
  cmd_in "$p2" "rotation: luksAddKey new passphrase" cryptsetup luksAddKey "${KDF[@]}" --key-file "$key" "$f" -
  cmd "rotation: luksKillSlot 1" cryptsetup -q luksKillSlot --key-file "$key" "$f" 1
  note "Keyslots after rotation: $(luks_slots "$f") (new passphrase is no longer in slot 1)"
  sum INFO "[7] rotation" "slots after add+kill: $(luks_slots "$f")"
  cryptsetup luksAddKey --help 2>&1 | grep -- '--new-key-slot' >/dev/null && note "luksAddKey supports --new-key-slot" || note "luksAddKey has no --new-key-slot option"

  cmd "luksUUID" cryptsetup luksUUID "$f"
  if have blkid; then
    cmd "blkid -p (label visible to udev/blkid?)" blkid -p -o export "$f"
    [[ "$LAST_OUT" == *"LABEL=shive-preflight"* ]] && sum OK "[7] LUKS2 label" "visible via blkid" || sum WARN "[7] LUKS2 label" "not visible via blkid"
  fi
  cmd "luksHeaderBackup" cryptsetup luksHeaderBackup "$f" --header-backup-file "$WORK/hdr.img"
  [ -f "$WORK/hdr.img" ] && note "header backup size: $(stat -c %s "$WORK/hdr.img") bytes"
  cmd "luksDump" cryptsetup luksDump "$f"

  # verifier container: does 16 MiB suffice with the concept KDF?
  local s ok=""
  for s in 16 17 20 32; do
    truncate -s 0 "$WORK/v.img"; truncate -s "${s}M" "$WORK/v.img"
    if cmd_in "$p1" "verifier container ${s} MiB" cryptsetup luksFormat --type luks2 --batch-mode "${KDF[@]}" --key-file - "$WORK/v.img"; then
      cmd_in "$p1nl" "verifier ${s} MiB: typed test" cryptsetup open --test-passphrase "$WORK/v.img" && { ok=$s; break; }
    fi
  done
  if [ "$ok" = 16 ]; then sum OK "[7] verifier container" "16 MiB works"
  elif [ -n "$ok" ]; then sum WARN "[7] verifier container" "16 MiB fails, smallest working size tried: ${ok} MiB"
  else sum FAIL "[7] verifier container" "no tried size worked"; fi
  rm -f "$f" "$WORK/v.img"
}

# ---- ZFS compatibility feature file
# The concept creates cartridge pools with compatibility=openzfs-2.1-linux so that any
# current live system can import them. Some Unraid releases ship only "grub2" in
# /usr/share/zfs/compatibility.d. If the file is missing, a temporary copy (feature list
# from OpenZFS 2.1, identical to upstream) goes to /etc/zfs/compatibility.d and is removed
# again by the cleanup. COMPAT_TEMP=1 tells the caller that the copy is ours.
COMPAT=openzfs-2.1-linux
COMPAT_TEMP=0
COMPAT_CHECKED=0
compat_present() { [ -f "/etc/zfs/compatibility.d/$COMPAT" ] || [ -f "/usr/share/zfs/compatibility.d/$COMPAT" ]; }
write_compat_file() {
  mkdir -p /etc/zfs/compatibility.d
  cat > "/etc/zfs/compatibility.d/$COMPAT" <<'FEAT'
# Features supported by OpenZFS 2.1 on Linux
allocation_classes
async_destroy
bookmark_v2
bookmark_written
bookmarks
device_rebuild
device_removal
draid
edonr
embedded_data
empty_bpobj
enabled_txg
encryption
extensible_dataset
filesystem_limits
hole_birth
large_blocks
large_dnode
livelist
log_spacemap
lz4_compress
multi_vdev_crash_dump
obsolete_counts
project_quota
redacted_datasets
redaction_bookmarks
resilver_defer
sha512
skein
spacemap_histogram
spacemap_v2
userobj_accounting
zpool_checkpoint
zstd_compress
FEAT
}
ensure_compat() {
  if compat_present; then
    [ "$COMPAT_CHECKED" = 1 ] || sum OK "[7] compatibility file" "$COMPAT is shipped by this system"
    COMPAT_CHECKED=1
    return 0
  fi
  if [ "$COMPAT_CHECKED" = 0 ]; then
    cmd "compatibility.d contents" ls -la /usr/share/zfs/compatibility.d /etc/zfs/compatibility.d
    sum WARN "[7] compatibility file" "$COMPAT missing on this system - testing with a temporary copy in /etc/zfs/compatibility.d (Shive has to ship it)"
  fi
  COMPAT_CHECKED=1
  [ -d /etc/zfs/compatibility.d ] || on_cleanup "rmdir /etc/zfs/compatibility.d"
  write_compat_file
  on_cleanup "rm -f '/etc/zfs/compatibility.d/$COMPAT'"
  COMPAT_TEMP=1
}

# ---- GPT + exFAT + LUKS + ZFS on a loop device
step_stack() {
  section "Partitioning, LUKS and ZFS on a loop device (concept checks 5 and 7)"
  need losetup sgdisk mkfs.exfat cryptsetup zpool zfs wipefs || { sum SKIP "stack" "missing: $MISSING"; return; }
  [ "$(mem_avail_mb)" -ge 2048 ] || { sum SKIP "stack" "less than 2 GiB RAM available"; return; }
  local img="$WORK/stack.img" key="$WORK/stack.key" loop map="rdxpf-$RAND" pool="rdxpf$RAND" alt="/mnt/addons/shive-rdx-preflight-$RAND" rc t0 t1
  truncate -s 512M "$img"; head -c 4096 /dev/urandom > "$key"
  loop=$(losetup -f --show -P "$img" 2>&1) || { sum SKIP "stack" "losetup failed: $loop"; return; }
  on_cleanup "losetup -d '$loop'"
  cmd "wipefs -a" wipefs -a "$loop"
  cmd "sgdisk (concept layout)" sgdisk -Z -n1:0:+128M -t1:0700 -c1:RDX-INFO -n2:0:0 -t2:8309 -c2:shive-rdx "$loop"
  rc=$?
  have partprobe && partprobe "$loop" >/dev/null 2>&1
  have udevadm && udevadm settle >/dev/null 2>&1
  sleep 1
  cmd "sgdisk -p" sgdisk -p "$loop"
  if [ $rc -ne 0 ] || [ ! -b "${loop}p2" ]; then sum FAIL "[5] sgdisk layout" "rc=$rc, partitions: $(ls "${loop}"p* 2>/dev/null | tr '\n' ' ')"; return; fi
  sum OK "[5] sgdisk layout" "128 MiB exFAT partition + LUKS partition created"
  cmd "mkfs.exfat -L RDX-INFO" mkfs.exfat -L RDX-INFO "${loop}p1"
  if [ $? -eq 0 ]; then
    mkdir -p "$WORK/p1mnt"
    if mount -t exfat "${loop}p1" "$WORK/p1mnt" 2>/dev/null; then
      echo "preflight" > "$WORK/p1mnt/RECOVERY.txt" && sync
      umount "$WORK/p1mnt"; sum OK "[5] mkfs.exfat" "works, mountable, writable"
    else sum WARN "[5] mkfs.exfat" "formatted, but mount -t exfat failed"; fi
  else sum FAIL "[5] mkfs.exfat" "failed"; fi

  cmd_in "$key" "luksFormat on partition 2 (concept KDF, keyfile via stdin)" \
    cryptsetup luksFormat --type luks2 --batch-mode "${KDF[@]}" --label preflight-1 --key-file - "${loop}p2" || { sum FAIL "[7] LUKS on partition" "luksFormat failed"; return; }
  have udevadm && udevadm settle >/dev/null 2>&1
  have blkid && cmd "blkid partition 2" blkid -p -o export "${loop}p2"
  t0=$(now)
  cmd_in "$key" "cryptsetup open --key-file -" cryptsetup open --key-file - "${loop}p2" "$map" || { sum FAIL "[7] cryptsetup open" "failed"; return; }
  t1=$(now)
  on_cleanup "cryptsetup close '$map'"
  sum OK "[7] cryptsetup open" "keyfile unlock took $(secs "$t0" "$t1") s"

  [ -d /mnt/addons ] || on_cleanup "rmdir /mnt/addons"      # registered first = runs last (LIFO)
  mkdir -p "$alt"; on_cleanup "rmdir '$alt'"
  ensure_compat
  cmd "zpool create (concept options)" zpool create -o ashift=12 -o compatibility=$COMPAT -o cachefile=none \
      -O canmount=off -O mountpoint=/ -O compression=zstd -O atime=off -O xattr=sa \
      -O acltype=posix -O dnodesize=auto -O recordsize=1M -R "$alt" "$pool" "/dev/mapper/$map"
  rc=$?
  [ $rc -eq 0 ] || { sum FAIL "[7] zpool create" "rc=$rc - see details"; return; }
  on_cleanup "zpool export '$pool'"
  sum OK "[7] zpool create" "all concept properties accepted incl. compatibility=$COMPAT"
  cmd "zfs create share dataset" zfs create "$pool/share1"
  echo "hello" > "$alt/share1/file.txt"
  cmd "mountpoint inheritance" zfs get -r -o name,property,value,source mountpoint,compression,canmount "$pool"
  [ -f "$alt/share1/file.txt" ] && sum OK "[5] altroot mount" "dataset mounted at $alt/share1" || sum FAIL "[5] altroot mount" "file not visible under $alt/share1"
  cmd "zfs snapshot" zfs snapshot "$pool/share1@t1"
  cmd "zpool get" zpool get compatibility,cachefile,ashift "$pool"
  cmd "zpool export" zpool export "$pool"
  sleep 5
  if zpool list "$pool" >/dev/null 2>&1; then sum WARN "[7] no auto-import" "pool came back after export - something imports it automatically"
  else sum OK "[7] no auto-import" "pool stays exported (cachefile=none)"; fi
  cmd "discover with zpool import -d /dev/mapper" zpool import -d /dev/mapper
  cmd "re-import with altroot" zpool import -d /dev/mapper -R "$alt" "$pool"
  rc=$?
  [ $rc -eq 0 ] && [ -f "$alt/share1/file.txt" ] && sum OK "[7] re-import" "data visible after import -R" || sum FAIL "[7] re-import" "rc=$rc"
  cmd "export" zpool export "$pool"
  cmd "readonly import (as on the emergency live stick)" zpool import -d /dev/mapper -o readonly=on -R "$alt" "$pool"
  rc=$?
  if [ $rc -eq 0 ] && [ -d "$alt/share1/.zfs/snapshot/t1" ]; then sum OK "[7] readonly import" "works, snapshot browsable"
  else sum WARN "[7] readonly import" "rc=$rc, snapshot dir: $(ls "$alt/share1/.zfs/snapshot" 2>&1 | tr '\n' ' ')"; fi
  cmd "export" zpool export "$pool"
  if [ "$COMPAT_TEMP" = 1 ]; then
    # What happens on a box without the file, e.g. after Shive was removed?
    rm -f "/etc/zfs/compatibility.d/$COMPAT"
    cmd "import without the compatibility file" zpool import -d /dev/mapper -R "$alt" "$pool"
    rc=$?
    if [ $rc -eq 0 ]; then
      cmd "zpool status without the compatibility file" zpool status "$pool"
      sum INFO "[7] import without $COMPAT" "works (see zpool status in the details)"
      cmd "export" zpool export "$pool"
    else
      sum WARN "[7] import without $COMPAT" "rc=$rc - the file must be present before any import"
    fi
    write_compat_file
  fi
  run_cleanup
}

# ---- rsync dry-run reporting
step_rsync() {
  section "rsync --itemize-changes in a dry run (concept check 10)"
  need rsync || { sum SKIP "rsync" "missing"; return; }
  local n=50000; [ "$BIG" = 1 ] && n=500000
  local base="${SCRATCH:-$WORK}/rsync-$RAND" dirs=100 per i j d
  per=$((n / dirs))
  if [ -z "$SCRATCH" ] && [ "$BIG" = 1 ] && [ "$(mem_avail_mb)" -lt 6144 ]; then
    sum SKIP "[10] rsync --big" "needs ~6 GiB free RAM under /tmp; use --scratch DIR on a pool"; return
  fi
  mkdir -p "$base/dst" || { sum FAIL "[10] rsync" "cannot create $base"; return; }
  on_cleanup "rm -rf '$base'"
  echo "  building test tree with $n files in $base ..."
  for ((i=0; i<dirs; i++)); do
    printf -v d 'd%03d' "$i"; mkdir -p "$base/dst/$d"
    for ((j=0; j<per; j++)); do printf 'x' > "$base/dst/$d/f$j"; done
  done
  cp -a "$base/dst" "$base/src"
  local src="$base/src" exp_del_f=0 exp_del_d=0 exp_mod=0 exp_time=0 exp_new=0
  # deletions: every 100th file in d001..d049
  for ((i=1; i<50; i++)); do printf -v d 'd%03d' "$i"; for ((j=0; j<per; j+=100)); do rm "$src/$d/f$j"; exp_del_f=$((exp_del_f+1)); done; done
  # a whole directory deleted
  rm -r "$src/d050"; exp_del_f=$((exp_del_f+per)); exp_del_d=$((exp_del_d+1))
  # size changes
  for ((i=51; i<60; i++)); do printf -v d 'd%03d' "$i"; for ((j=0; j<per; j+=50)); do printf 'yy' >> "$src/$d/f$j"; exp_mod=$((exp_mod+1)); done; done
  # mtime-only changes
  for ((j=0; j<per; j+=50)); do touch -d '2001-01-01' "$src/d060/f$j"; exp_time=$((exp_time+1)); done
  # new files
  for ((j=0; j<100; j++)); do printf 'n' > "$src/d061/new$j"; exp_new=$((exp_new+1)); done
  # excluded directory -> must be deleted on the target by --delete-excluded
  printf -- '- /d099/\n' > "$base/rules"
  exp_del_f=$((exp_del_f+per)); exp_del_d=$((exp_del_d+1))

  local out="$base/out" t0 t1 rc xflags=(-aHAX)
  t0=$(now)
  rsync "${xflags[@]}" --numeric-ids --delete --delete-excluded --filter="merge $base/rules" --dry-run \
        --itemize-changes --out-format='%i %l %n' --stats "$src/" "$base/dst/" > "$out" 2>&1
  rc=$?; t1=$(now)
  if [ $rc -ne 0 ]; then
    note "rsync with -aHAX returned rc=$rc, retrying with -aH (xattrs/ACLs not supported on the scratch filesystem?)"
    xflags=(-aH); t0=$(now)
    rsync "${xflags[@]}" --numeric-ids --delete --delete-excluded --filter="merge $base/rules" --dry-run \
          --itemize-changes --out-format='%i %l %n' --stats "$src/" "$base/dst/" > "$out" 2>&1
    rc=$?; t1=$(now)
  fi
  local got_del_f got_del_d got_mod got_time got_new
  got_del_f=$(grep -c '^\*deleting .*[^/]$' "$out")
  got_del_d=$(grep -c '^\*deleting .*/$' "$out")
  got_new=$(grep -c '^>f+++++++++ ' "$out")
  got_mod=$(grep -cE '^>f\.s' "$out")
  got_time=$(grep -cE '^>f\.\.t' "$out")
  note "rsync $(rsync --version | awk 'NR==1{print $3}'), flags ${xflags[*]}, rc=$rc, dry run took $(secs "$t0" "$t1") s for $n files"
  note "| kind | expected | reported |"$'\n'"|---|---|---|"$'\n'"| deleted files | $exp_del_f | $got_del_f |"$'\n'"| deleted dirs (excluded + removed, top level only) | >= $exp_del_d | $got_del_d |"$'\n'"| size changed (>f.s) | $exp_mod | $got_mod |"$'\n'"| time only (>f..t) | $exp_time | $got_time |"$'\n'"| new (>f+++++++++) | $exp_new | $got_new |"
  cmd "rsync --stats part" sh -c "sed -n '/^Number of files/,\$p' '$out'"
  cmd "sample of itemized lines" sh -c "grep -E '^(\*deleting|>f)' '$out' | awk 'NR%500==1' | head -30"
  if [ $rc -eq 0 ] && [ "$got_del_f" = "$exp_del_f" ] && [ "$got_mod" = "$exp_mod" ] && [ "$got_time" = "$exp_time" ] && [ "$got_new" = "$exp_new" ]; then
    sum OK "[10] rsync deletions (exclude rule)" "all $exp_del_f deletions reported as *deleting incl. --delete-excluded; changes/new exact; $(secs "$t0" "$t1") s for $n files"
  else
    sum FAIL "[10] rsync deletions (exclude rule)" "rc=$rc; deleted $got_del_f/$exp_del_f, size $got_mod/$exp_mod, time $got_time/$exp_time, new $got_new/$exp_new"
  fi
  if grep -E '^\*deleting' "$out" | awk '$2 != 0 {x=1} END {exit !x}'; then note "Deleted entries carry a size."
  else sum INFO "[10] size of deleted files" "rsync prints %l=0 for deletions - Shive must read old sizes from the cartridge"; fi

  # include-list style (how a split share will look): only d000..d049 belong on this cartridge
  : > "$base/rules2"
  for ((i=0; i<50; i++)); do printf '+ /d%03d/***\n' "$i" >> "$base/rules2"; done
  printf -- '- /*\n' >> "$base/rules2"
  rsync "${xflags[@]}" --numeric-ids --delete --delete-excluded --filter="merge $base/rules2" --dry-run \
        --itemize-changes --out-format='%i %l %n' "$src/" "$base/dst/" > "$out" 2>&1
  rc=$?
  local exp2=$((50 * per)) got2   # every file of d050..d099 in dst
  got2=$(grep -c '^\*deleting .*[^/]$' "$out")
  # minus files only deleted because they are already deleted in src within d000..d049
  local exp2b=$(( exp2 + (exp_del_f - 2*per) ))
  if [ $rc -eq 0 ] && [ "$got2" = "$exp2b" ]; then sum OK "[10] rsync deletions (include list)" "$got2 deletions as expected"
  else sum FAIL "[10] rsync deletions (include list)" "rc=$rc, reported $got2, expected $exp2b"; fi
  rm -rf "$base"
}

step_at() {
  section "at now"
  need at || { sum SKIP "at" "missing"; return; }
  local f="$WORK/at-ok" i
  cmd "echo touch | at now" sh -c "echo 'touch $f' | at now"
  for ((i=0; i<40; i++)); do [ -f "$f" ] && break; sleep 1; done
  if [ -f "$f" ]; then sum OK "at now" "job ran after ${i} s"; else sum FAIL "at now" "job did not run within 40 s (atd?)"; fi
}

# ---- dock detection
DOCK_DEV=""; DOCK_SYS=""; DOCK_SERIAL=""; DOCK_BYID=""
# device-mapper/md holders of the dock disk or its partitions (e.g. an open LUKS mapping)
dock_holders() { local h; for h in "$DOCK_SYS"/holders/* "$DOCK_SYS"/"${DOCK_DEV##*/}"*/holders/*; do [ -e "$h" ] && printf '%s ' "${h##*/}"; done; return 0; }
media_present() { [ -n "$DOCK_SYS" ] && [ "$(cat "$DOCK_SYS/size" 2>/dev/null || echo 0)" -gt 0 ]; }
step_dock() {
  section "RDX dock detection"
  need udevadm lsblk || { sum SKIP "dock" "missing: $MISSING"; return; }
  local b dev props bus rem vendor model serial size cands=() tbl=""
  for b in /sys/block/sd*; do
    [ -e "$b" ] || continue
    dev="/dev/${b##*/}"
    props=$(udevadm info -q property -n "$dev" 2>/dev/null)
    bus=$(sed -n 's/^ID_BUS=//p' <<<"$props"); serial=$(sed -n 's/^ID_SERIAL=//p' <<<"$props")
    rem=$(cat "$b/removable" 2>/dev/null); size=$(cat "$b/size" 2>/dev/null)
    vendor=$(tr -s ' ' 2>/dev/null < "$b/device/vendor"); model=$(tr -s ' ' 2>/dev/null < "$b/device/model")
    tbl+="| $dev | $bus | $rem | $vendor | $model | $serial | $((size/2048)) MiB |"$'\n'
    [ "$bus" = usb ] && [ "$rem" = 1 ] && cands+=("$dev")
  done
  note "| device | bus | removable | vendor | model | ID_SERIAL | size |"$'\n'"|---|---|---|---|---|---|---|"$'\n'"$tbl"
  local pick=""
  if [ -n "$DOCK_ARG" ]; then
    if [ -e "$DOCK_ARG" ]; then pick=$(readlink -f "$DOCK_ARG")
    else for b in /sys/block/sd*; do
        dev="/dev/${b##*/}"
        [ "$(udevadm info -q property -n "$dev" 2>/dev/null | sed -n 's/^ID_SERIAL=//p')" = "$DOCK_ARG" ] && pick="$dev"
      done; fi
    [ -n "$pick" ] || { sum FAIL "dock" "--dock '$DOCK_ARG' not found"; return; }
  elif [ ${#cands[@]} -eq 1 ]; then pick="${cands[0]}"
  elif [ ${#cands[@]} -gt 1 ] && [ "$INTERACTIVE" = 1 ]; then
    echo "  several removable USB devices: ${cands[*]}"
    read -r -p "  >> which one is the RDX dock (e.g. /dev/sdx, empty = none)? " pick
  fi
  if [ -z "$pick" ]; then sum WARN "dock" "no removable USB disk found - is the dock connected and powered? (use --dock)"; return; fi
  dev="$pick"; b="/sys/block/${dev##*/}"
  [ -d "$b" ] || { sum FAIL "dock" "$dev is not a whole disk"; return; }
  props=$(udevadm info -q property -n "$dev" 2>/dev/null)
  serial=$(sed -n 's/^ID_SERIAL=//p' <<<"$props")
  vendor=$(tr -s ' ' 2>/dev/null < "$b/device/vendor"); model=$(tr -s ' ' 2>/dev/null < "$b/device/model")
  if [ "$INTERACTIVE" = 1 ] && [ -z "$DOCK_ARG" ]; then
    ask_yn "Use $dev ($vendor $model, serial $serial) as the RDX dock?" || { sum SKIP "dock" "not confirmed"; return; }
  fi
  DOCK_DEV="$dev"; DOCK_SYS="$b"; DOCK_SERIAL="$serial"
  DOCK_BYID=$(for l in /dev/disk/by-id/*; do [[ "$l" == *-part* ]] && continue; [ "$(readlink -f "$l")" = "$dev" ] && echo "$l"; done | grep '/usb-' | head -1)
  sum OK "dock" "$dev = $vendor $model, ID_SERIAL=$serial, by-id ${DOCK_BYID:-?}"
  cmd "udevadm info -q property" udevadm info -q property -n "$dev"
  cmd "udevadm info -q symlink" udevadm info -q symlink -n "$dev"
  cmd "media event polling" sh -c "for f in events events_async events_poll_msecs; do printf '%s: ' \$f; cat '$b/'\$f 2>/dev/null || echo '-'; done; printf 'events_dfl_poll_msecs: '; cat /sys/module/block/parameters/events_dfl_poll_msecs 2>/dev/null || echo '-'"
  media_present && note "A cartridge is currently inserted." || note "No cartridge inserted (size 0)."
  cmd "udev rules that RUN something (names only)" sh -c "grep -l 'RUN' /etc/udev/rules.d/*.rules /lib/udev/rules.d/*.rules 2>/dev/null"
}

# ---- interactive hardware sequence
wait_media() { # <present|absent> <timeout s> -> rc 0 when reached, prints seconds
  local want="$1" max="$2" i
  for ((i=0; i<max; i++)); do
    if [ "$want" = present ] && media_present; then echo "$i"; return 0; fi
    if [ "$want" = absent ] && ! media_present; then echo "$i"; return 0; fi
    sleep 1
  done
  echo "$max"; return 1
}
PH_NAMES=(); PH_START=()
phase_mark() { PH_NAMES+=("$1"); PH_START+=("$(uptime_s)"); }
step_hw() {
  section "Insert / eject cartridge (concept checks 1, 2, 3, 4, 6)"
  [ -n "$DOCK_DEV" ] || { sum SKIP "hw" "no dock (step 'dock' must succeed first)"; return; }
  [ "$INTERACTIVE" = 1 ] || { sum SKIP "hw" "needs a human (interactive mode)"; return; }
  echo "  This step asks you to insert and remove a cartridge. Nothing is written to it."
  ask_yn "Start the hardware sequence now?" || { sum SKIP "hw" "declined"; return; }
  local s polled=0 old_poll=""

  if media_present; then
    ask_enter "A cartridge is inserted. Please press the eject button and take it out, then press Enter."
    wait_media absent 60 >/dev/null || { sum FAIL "hw" "cartridge still reported as present"; return; }
  fi

  # temporary udev rule -> hook -> at now -> job : the exact chain Phase 5 will use
  local hook="$WORK/udev-hook.sh" job="$WORK/at-job.sh" rule="/etc/udev/rules.d/99-shive-rdx-preflight.rules" lg
  lg=$(command -v logger)
  # the at job records its PATH: udev starts RUN programs with a minimal environment and at
  # passes the submitting environment on, so Phase 5 needs to know what the job really gets
  cat > "$job" <<EOF
#!/bin/sh
read up rest < /proc/uptime
echo "\$up \$* PATH=\$PATH" >> "$WORK/at-jobs.log"
EOF
  cat > "$hook" <<EOF
#!/bin/sh
$lg -t shive-rdx-preflight "udev-hook \$*"
echo "$job \$*" | $(command -v at || echo at) now >/dev/null 2>&1
EOF
  chmod 0755 "$hook" "$job"
  printf '%s\n' "SUBSYSTEM==\"block\", ENV{DEVTYPE}==\"disk\", ENV{ID_SERIAL}==\"$DOCK_SERIAL\", ACTION==\"add|change|remove\", RUN+=\"$hook action=\$env{ACTION} kernel=%k media_change=\$env{DISK_MEDIA_CHANGE} eject_request=\$env{DISK_EJECT_REQUEST} fs=\$env{ID_FS_TYPE}\"" > "$rule"
  on_cleanup "rm -f '$rule'; udevadm control --reload"
  udevadm control --reload
  note "Temporary rule (removed afterwards):"$'\n\n```\n'"$(cat "$rule")"$'\n```'
  local marker="preflight-start-$RAND"
  logger -t shive-rdx-preflight "$marker"
  timeout 3600 udevadm monitor --udev --kernel --property --subsystem-match=block > "$WORK/udev.log" 2>&1 &
  local mon=$!
  on_cleanup "kill $mon"
  sleep 1

  # 1) insert
  phase_mark insert-1
  ask_enter "Insert a cartridge now (preferably the blank test cartridge). Press Enter once it is in."
  s=$(wait_media present 45)
  if [ $? -ne 0 ]; then
    old_poll=$(cat "$DOCK_SYS/events_poll_msecs" 2>/dev/null)
    echo "  no medium detected - enabling media polling (events_poll_msecs=2000) for this test"
    echo 2000 > "$DOCK_SYS/events_poll_msecs" 2>/dev/null && polled=1
    [ -n "$old_poll" ] && on_cleanup "echo '$old_poll' > '$DOCK_SYS/events_poll_msecs'"
    s=$(wait_media present 30) || { sum FAIL "[1] media detection" "cartridge not detected, even with polling"; return; }
  fi
  if [ $polled = 1 ]; then sum WARN "[1] media detection" "only detected with events_poll_msecs=2000 (after polling: ${s} s)"
  else sum OK "[1] media detection" "detected ${s} s after Enter, no polling needed"; fi

  echo "  waiting 20 s to see whether anything (e.g. Unassigned Devices) mounts or opens it ..."
  sleep 20
  # 2) Unassigned Devices / auto-mount
  cmd "lsblk of the cartridge" lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINTS "$DOCK_DEV"
  cmd "blkid -p (read-only probe)" sh -c "blkid -p '$DOCK_DEV' ${DOCK_DEV}[0-9]* 2>&1"
  local mounted holders
  mounted=$(findmnt -rn -o SOURCE,TARGET | awk -v d="$DOCK_DEV" 'index($1,d)==1' || true)
  holders=$(dock_holders)
  note "mounted: ${mounted:-(nothing)}; holders: ${holders:-(none)}"
  if [ -z "$mounted" ] && [ -z "$holders" ]; then sum OK "[3] no auto-mount" "nothing mounted or opened the cartridge within 20 s"
  else sum FAIL "[3] no auto-mount" "mounted: ${mounted:-none}; holders: ${holders:-none}"; fi
  if [ -f /var/log/plugins/unassigned.devices.plg ]; then
    local ud=/boot/config/plugins/unassigned.devices/unassigned.devices.cfg
    [ -f "$ud" ] && cmd "Unassigned Devices config for this serial" awk -v s="[\"$DOCK_SERIAL\"]" '$0==s{p=1;print;next} /^\[/{p=0} p' "$ud"
    note "Unassigned Devices is installed."
  else note "Unassigned Devices is not installed."; fi

  # 3) SMART
  if have smartctl; then
    cmd "smartctl --scan-open" smartctl --scan-open
    local dt okt=""
    for dt in sat scsi auto; do
      cmd "smartctl -d $dt -i -H -A" smartctl -d "$dt" -i -H -A "$DOCK_DEV"
      if [[ "$LAST_OUT" == *"ID# ATTRIBUTE_NAME"* ]] || [[ "$LAST_OUT" == *"SMART Health Status"* ]] || [[ "$LAST_OUT" == *"SMART overall-health"* ]]; then okt="$dt"; break; fi
    done
    [ -n "$okt" ] && sum OK "[4] SMART" "readable with -d $okt" || sum WARN "[4] SMART" "no SMART data with -d sat/scsi/auto"
  else sum SKIP "[4] SMART" "smartctl missing"; fi

  # 4) read throughput (read-only)
  local out mb
  out=$(dd if="$DOCK_DEV" of=/dev/null bs=4M count=512 iflag=direct 2>&1 | tail -1)
  mb=$(awk '{for(i=1;i<=NF;i++) if($i ~ /^[MG]B\/s$/) {v=$(i-1); if($i=="GB/s") v*=1000; print v}}' <<<"$out")
  note "read test: $out"
  [ -n "$mb" ] && sum INFO "[6] read speed" "${mb} MB/s sequential read (2 GiB, direct I/O)" || sum WARN "[6] read speed" "dd: $out"

  # 5) eject lock. "eject -i" is a CD-ROM ioctl that a Tandberg RDX dock rejects ("CD-ROM lock
  # door command failed", seen 2026-11-26); sg_prevent sends PREVENT ALLOW MEDIUM REMOVAL, which
  # it accepts. Shive uses sg_prevent when present - test the same here.
  phase_mark lock
  local lock_on=(eject -i on "$DOCK_DEV") lock_off=(eject -i off "$DOCK_DEV") how="eject -i"
  if have sg_prevent; then lock_on=(sg_prevent --prevent=1 "$DOCK_DEV"); lock_off=(sg_prevent --allow "$DOCK_DEV"); how="sg_prevent"; fi
  cmd "lock: $how" "${lock_on[@]}"
  local lrc=$?
  ask_enter "Eject button is now LOCKED via $how (rc=$lrc). Press the eject button on the dock once, wait ~10 s, then press Enter."
  local stayed=0
  media_present && stayed=1
  [ $stayed = 1 ] && ask_yn "Did the cartridge stay in the dock?" && stayed=2
  if [ $lrc -eq 0 ] && [ $stayed = 2 ]; then sum OK "[2] lock ($how)" "button locked, cartridge stayed in"
  else sum FAIL "[2] lock ($how)" "rc=$lrc, media present=$stayed (1=present but you said it moved, 0=gone)"; fi
  cmd "unlock: $how" "${lock_off[@]}"
  [ $? -eq 0 ] && sum OK "[2] unlock ($how)" "unlock command accepted" || sum FAIL "[2] unlock ($how)" "failed"
  if ! media_present; then
    ask_enter "The cartridge is out. Please insert it again and press Enter."
    wait_media present 45 >/dev/null || { sum FAIL "hw" "cartridge not detected again"; return; }
    sleep 3
  fi

  # 6) software eject
  phase_mark eject-cmd
  cmd "eject" eject "$DOCK_DEV"
  local erc=$?
  s=$(wait_media absent 30); local gone=$?
  if [ $erc -eq 0 ] && [ $gone -eq 0 ] && ask_yn "Did the cartridge come out of the dock?"; then sum OK "[2] eject" "cartridge ejected by command (${s} s)"
  else sum FAIL "[2] eject" "rc=$erc, medium gone=$([ $gone -eq 0 ] && echo yes || echo no)"; fi

  # 7) second insert + manual removal
  phase_mark insert-2
  ask_enter "Insert the cartridge once more and press Enter."
  wait_media present 45 >/dev/null || sum WARN "[1] second insert" "not detected"
  sleep 5
  phase_mark manual-remove
  ask_enter "Now press the dock's eject button (button is unlocked) and press Enter when the cartridge is out."
  wait_media absent 30 >/dev/null || sum WARN "[1] manual removal" "medium still reported as present"
  sleep 5
  phase_mark end
  kill "$mon" 2>/dev/null; wait "$mon" 2>/dev/null

  # ---- analyse udev events per phase
  local ev
  # header lines look like "KERNEL[1234.567890] change   /devices/... (block)" (monotonic clock),
  # kernel events carry DEVNAME=sdX, udev events DEVNAME=/dev/sdX
  ev=$(awk -v dev="${DOCK_DEV##*/}" '
    /^(KERNEL|UDEV) *\[/ { src=$0; sub(/ *\[.*/,"",src); ts=$0; sub(/^[^[]*\[/,"",ts); sub(/\].*/,"",ts)
                          rest=$0; sub(/^[^]]*\] */,"",rest); split(rest,a," "); act=a[1]; next }
    /^DEVNAME=/ { dn=substr($0,9) } /^DISK_MEDIA_CHANGE=/ { mc=substr($0,19) } /^DISK_EJECT_REQUEST=/ { er=substr($0,20) }
    /^ID_FS_TYPE=/ { fs=substr($0,12) } /^DEVTYPE=/ { dt=substr($0,9) }
    /^$/ { if (src!="" && dn ~ ("(^|/)" dev "[0-9]*$")) print ts, src, act, (dn ~ /^\// ? dn : "/dev/" dn), dt, (mc==""?"-":mc), (er==""?"-":er), (fs==""?"-":fs); src=""; dn=""; mc=""; er=""; fs=""; dt="" }' "$WORK/udev.log")
  local tbl="" i ts p cnt_insert=0 cnt_remove=0 line
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    ts="${line%% *}"; p="?"
    for ((i=0; i<${#PH_NAMES[@]}; i++)); do awk -v a="$ts" -v b="${PH_START[$i]}" 'BEGIN{exit !(a>=b)}' && p="${PH_NAMES[$i]}"; done
    tbl+="| $p | ${line// / | } |"$'\n'
  done <<<"$ev"
  note "udev/kernel events for ${DOCK_DEV} (phase = step during which it arrived):"
  note "| phase | uptime | source | action | device | devtype | DISK_MEDIA_CHANGE | DISK_EJECT_REQUEST | ID_FS_TYPE |"$'\n'"|---|---|---|---|---|---|---|---|---|"$'\n'"${tbl:-| (no events) |}"
  cnt_insert=$(grep -cE '^\| (insert-1|insert-2) \| [^|]* \| UDEV \| (change|add) \| /dev/[a-z]+ ' <<<"$tbl")
  cnt_remove=$(grep -cE '^\| (eject-cmd|manual-remove) \| [^|]* \| UDEV \| (change|remove) \| /dev/[a-z]+ ' <<<"$tbl")
  if [ "$cnt_insert" -ge 2 ]; then sum OK "[1] udev on insert" "$cnt_insert udev events for the disk during the two inserts$([ $polled = 1 ] && echo ' (with polling)')"
  else sum FAIL "[1] udev on insert" "only $cnt_insert udev events for the disk during the two inserts"; fi
  if [ "$cnt_remove" -ge 2 ]; then sum OK "[1] udev on removal" "$cnt_remove udev events during eject command and button removal"
  else sum WARN "[1] udev on removal" "only $cnt_remove udev events during eject/removal"; fi
  local hooks jobs
  hooks=$(awk -v m="$marker" 'index($0,m){f=1;next} f && /shive-rdx-preflight: udev-hook/' /var/log/syslog 2>/dev/null | wc -l)
  jobs=$(wc -l < "$WORK/at-jobs.log" 2>/dev/null || echo 0)
  cmd "syslog lines of the test rule" sh -c "awk -v m='$marker' 'index(\$0,m){f=1;next} f && /shive-rdx-preflight/' /var/log/syslog"
  [ -f "$WORK/at-jobs.log" ] && cmd "jobs started via at from the udev hook" cat "$WORK/at-jobs.log"
  if [ "$hooks" -gt 0 ] && [ "$jobs" -gt 0 ]; then sum OK "[1] udev rule -> at now" "rule matched by ID_SERIAL fired $hooks times, $jobs at jobs ran"
  elif [ "$hooks" -gt 0 ]; then sum WARN "[1] udev rule -> at now" "rule fired $hooks times, but no at job ran"
  else sum FAIL "[1] udev rule -> at now" "the test rule never fired (match on ID_SERIAL=$DOCK_SERIAL)"; fi
  MAXLINES=200 cmd "raw udevadm monitor output (first 200 lines)" cat "$WORK/udev.log"
  run_cleanup
}

step_notify() {
  section "Notification with link (TESTING.md part C, item 5)"
  [ "$NOTIFY_TEST" = 1 ] || { sum SKIP "notify" "not requested (--notify-test)"; return; }
  local n=/usr/local/emhttp/webGui/scripts/notify
  [ -x "$n" ] || { sum SKIP "notify" "$n missing"; return; }
  cmd "notify -l" "$n" -e "Shive preflight" -s "Shive RDX preflight test" -d "Test notification from rdx-preflight.sh. The link should open Settings > Shive." -i normal -l "/Settings/Shive"
  if [ "$INTERACTIVE" = 1 ]; then
    ask_yn "Did the notification arrive with subject and text in the WebGUI?" && sum OK "notify" "arrived" || sum FAIL "notify" "did not arrive / empty"
    ask_yn "Does clicking it open Settings > Shive?" && sum OK "notify -l" "link works" || sum WARN "notify -l" "link does not work"
  else sum INFO "notify" "sent, check the WebGUI"; fi
}

step_write() {
  section "Write throughput on a TEST cartridge (concept check 6) - DESTRUCTIVE"
  [ -n "$WRITE_PATH" ] || { sum SKIP "[6] write test" "not requested (--write-test /dev/disk/by-id/usb-...)"; return; }
  [ "$INTERACTIVE" = 1 ] || { sum SKIP "[6] write test" "needs interactive confirmation"; return; }
  [ -n "$DOCK_DEV" ] || { sum SKIP "[6] write test" "dock not detected/confirmed"; return; }
  need sgdisk mkfs.exfat cryptsetup zpool zfs wipefs || { sum SKIP "[6] write test" "missing: $MISSING"; return; }
  case "$WRITE_PATH" in /dev/disk/by-id/usb-*) ;; *) sum FAIL "[6] write test" "path must be /dev/disk/by-id/usb-..."; return;; esac
  case "$WRITE_PATH" in *-part[0-9]*) sum FAIL "[6] write test" "give the whole device, not a partition"; return;; esac
  [ "$(readlink -f "$WRITE_PATH")" = "$DOCK_DEV" ] || { sum FAIL "[6] write test" "$WRITE_PATH is not the confirmed dock $DOCK_DEV - refused"; return; }
  if ! media_present; then ask_enter "Insert the blank TEST cartridge and press Enter."; wait_media present 45 >/dev/null || { sum FAIL "[6] write test" "no cartridge"; return; }; fi
  local mounted holders inpool
  mounted=$(findmnt -rn -o SOURCE | awk -v d="$DOCK_DEV" 'index($1,d)==1' || true)
  holders=$(dock_holders)
  inpool=$(zpool status -P 2>/dev/null | grep -F "$DOCK_DEV" || true)
  if [ -n "$mounted$holders$inpool" ]; then sum FAIL "[6] write test" "cartridge is in use (mounted/held/pool member) - refused"; return; fi
  cmd "current content" lsblk -o NAME,SIZE,FSTYPE,LABEL "$DOCK_DEV"
  local sig; sig=$(blkid -p "$DOCK_DEV" "${DOCK_DEV}"[0-9]* 2>/dev/null || true)
  echo
  echo "  !!! ALL DATA ON THIS CARTRIDGE WILL BE DESTROYED !!!"
  lsblk -o NAME,SIZE,FSTYPE,LABEL "$DOCK_DEV" | sed 's/^/    /'
  if [ -n "$sig" ]; then
    echo "  The cartridge is NOT empty:"; echo "$sig" | sed 's/^/    /'
    local e; read -r -p "  >> type ERASE to continue anyway: " e; [ "$e" = ERASE ] || { sum SKIP "[6] write test" "not confirmed"; return; }
  fi
  local typed; read -r -p "  >> type the full device path ($WRITE_PATH) to erase it: " typed
  [ "$typed" = "$WRITE_PATH" ] || { sum SKIP "[6] write test" "confirmation did not match - nothing written"; return; }

  local key="$WORK/w.key" map="rdxwt-$RAND" pool="rdxwt$RAND" alt="/mnt/addons/shive-rdx-preflight-w$RAND" p1 p2 t0 t1 i blobmb=1024
  head -c 4096 /dev/urandom > "$key"
  on_cleanup "wipefs -af '${WRITE_PATH}-part2' '${WRITE_PATH}-part1'; wipefs -a '$WRITE_PATH'; sgdisk -Z '$WRITE_PATH'"   # -f: exFAT reads as a nested DOS table
  cmd "wipefs" wipefs -a "$WRITE_PATH"
  cmd "sgdisk (concept layout)" sgdisk -Z -n1:0:+128M -t1:0700 -c1:RDX-INFO -n2:0:0 -t2:8309 -c2:shive-rdx "$WRITE_PATH" || { sum FAIL "[6] write test" "sgdisk failed"; return; }
  have partprobe && partprobe "$WRITE_PATH" >/dev/null 2>&1; udevadm settle
  p1="${WRITE_PATH}-part1"; p2="${WRITE_PATH}-part2"
  for ((i=0; i<15; i++)); do [ -b "$p2" ] && break; sleep 1; done
  [ -b "$p2" ] && sum OK "[5] by-id partition names" "$p1 / $p2 appear" || { sum FAIL "[5] by-id partition names" "$p2 did not appear: $(ls "${WRITE_PATH}"* 2>&1 | tr '\n' ' ')"; return; }
  cmd "mkfs.exfat" mkfs.exfat -L RDX-INFO "$p1"
  cmd_in "$key" "luksFormat (fast pbkdf2 for this throughput test only)" cryptsetup luksFormat --type luks2 --batch-mode --pbkdf pbkdf2 --iter-time 100 --label preflight-write --key-file - "$p2" || { sum FAIL "[6] write test" "luksFormat failed"; return; }
  cmd_in "$key" "open" cryptsetup open --key-file - "$p2" "$map" || { sum FAIL "[6] write test" "open failed"; return; }
  on_cleanup "cryptsetup close '$map'"
  [ -d /mnt/addons ] || on_cleanup "rmdir /mnt/addons"
  mkdir -p "$alt"; on_cleanup "rmdir '$alt'"
  ensure_compat
  cmd "zpool create" zpool create -o ashift=12 -o compatibility=$COMPAT -o cachefile=none \
      -O canmount=off -O mountpoint=/ -O compression=zstd -O atime=off -O xattr=sa \
      -O acltype=posix -O dnodesize=auto -O recordsize=1M -R "$alt" "$pool" "/dev/mapper/$map" || { sum FAIL "[6] write test" "zpool create failed"; return; }
  on_cleanup "zpool export '$pool'"
  zfs create "$pool/data"
  [ "$(mem_avail_mb)" -lt 4096 ] && blobmb=256
  echo "  generating ${blobmb} MiB of incompressible data in RAM ..."
  head -c "$((blobmb * 1048576))" /dev/urandom > "$WORK/blob"
  local count=$(( (WRITE_GIB * 1024 + blobmb - 1) / blobmb ))
  echo "  writing $((count * blobmb)) MiB with rsync ..."
  t0=$(now)
  for ((i=1; i<=count; i++)); do rsync -a "$WORK/blob" "$alt/data/blob-$i" || break; printf '\r  %d/%d' "$i" "$count"; done
  zpool sync "$pool"; t1=$(now); echo
  rm -f "$WORK/blob"
  local secw mbs hours
  secw=$(secs "$t0" "$t1")
  mbs=$(awk -v m="$((count * blobmb))" -v s="$secw" 'BEGIN{printf "%.0f", m*1.048576/s}')
  hours=$(awk -v r="$mbs" 'BEGIN{ if (r>0) printf "%.1f", 965000/r/3600; else print "?"}')
  sum INFO "[6] write speed" "${mbs} MB/s through rsync+ZFS(zstd)+LUKS ($((count * blobmb)) MiB in ${secw} s) -> ~${hours} h for 965 GB"
  cmd "zpool list -v" zpool list -v "$pool"
  t0=$(now); CMD_TIMEOUT=14400 cmd "zpool scrub -w" zpool scrub -w "$pool"; t1=$(now)
  local scr; scr=$(awk -v m="$((count * blobmb))" -v s="$(secs "$t0" "$t1")" 'BEGIN{ if (s>0) printf "%.0f", m*1.048576/s; else print "?"}')
  sum INFO "[6] scrub speed" "${scr} MB/s ($(secs "$t0" "$t1") s for $((count * blobmb)) MiB)"
  echo "  cleaning up the test cartridge (wipe) ..."
  run_cleanup
  sum OK "[6] write test cleanup" "pool exported, LUKS closed, cartridge wiped"
}

# ================================================================= main
for s in sys tools pools shares connect addons crypt stack rsync at dock hw notify write; do
  if want "$s"; then "step_$s"; fi
done
echo
echo "Done."
