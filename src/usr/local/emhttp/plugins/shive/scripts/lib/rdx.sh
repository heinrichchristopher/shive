#!/bin/bash
# shive - RDX helpers. Sourced after lib/common.sh by the shive-rdx-* scripts.
#
# Secrets: a passphrase only ever lives in the shell variable RDX_PASS (never exported, never
# logged) and reaches cryptsetup through stdin - printf is a bash builtin, so it never appears in
# a process list. Key files are passed by path. Nothing secret goes to the flash: key files,
# verifier containers and header backups live in the key store, a passphrase waiting for
# confirmation or inside a rotation window lives in RAM ($RDX_VAR, tmpfs, 0700/0600).

RDX_VAR="$SHIVE_VAR/rdx"
# The cryptsetup KDF for every keyslot and verifier, fixed so that a weak emergency PC can still
# open a cartridge and no benchmark decides the cost. This is the only place it is defined.
RDX_KDF=(--pbkdf argon2id --pbkdf-memory 1048576 --pbkdf-parallel 4 --iter-time 2000)
RDX_VERIFIER_MIB=16
# shellcheck disable=SC2034  # read by shive-rdx-keys
RDX_PENDING_TTL=900            # seconds a generated passphrase waits for its confirmation

# shellcheck disable=SC2034  # the RDX_* settings are read by the scripts that source this file
rdx_load() {
  local j; j=$($SHIVE_CLI rdx-config) || die "cannot read rdx.cfg"
  RDX_ENABLED=$(jq -r .ENABLED <<<"$j"); RDX_KEYSTORE=$(jq -r .KEYSTORE <<<"$j")
  RDX_KEYSTORE_DATASET=$(jq -r .KEYSTORE_DATASET <<<"$j"); RDX_FLASH_OK=$(jq -r .KEYSTORE_FLASH_OK <<<"$j")
  RDX_DOCK_BYID=$(jq -r .DOCK_BYID <<<"$j"); RDX_ALTROOT=$(jq -r .ALTROOT <<<"$j")
  RDX_ROTATION_HOURS=$(jq -r .ROTATION_HOURS <<<"$j"); RDX_LIVE_MAX_PASSES=$(jq -r .LIVE_MAX_PASSES <<<"$j")
  umask 077
  mkdir -p "$RDX_VAR/pending" "$RDX_VAR/rotation"; chmod 700 "$RDX_VAR" "$RDX_VAR/pending" "$RDX_VAR/rotation"
}
rdx_audit() { $SHIVE_CLI rdx-audit "$@" >/dev/null 2>&1 || true; }
# one line from stdin into RDX_PASS, without the newline (also accepts a missing final newline)
rdx_read_secret() { RDX_PASS=""; IFS= read -r RDX_PASS || [ -n "$RDX_PASS" ]; }
rdx_forget() { RDX_PASS=""; unset RDX_PASS; }
rdx_token() { od -An -N12 -tx1 /dev/urandom | tr -d ' \n'; }

# ---- LUKS helpers -----------------------------------------------------------
rdx_slots() { cryptsetup luksDump "$1" 2>/dev/null | sed -n 's/^  \([0-9]\{1,2\}\): luks2$/\1/p'; }
rdx_has_slot() { local s; for s in $(rdx_slots "$1"); do [ "$s" = "$2" ] && return 0; done; return 1; }
rdx_epoch() { cryptsetup luksDump "$1" 2>/dev/null | sed -n 's/^Epoch:[[:space:]]*//p' | head -1; }
# rdx_pass_test <device|file> [slot]  - RDX_PASS against a keyslot. Piped as a key file without
# a newline, which is byte-for-byte what a typed passphrase gives (preflight: verified).
rdx_pass_test() {
  local s=(); [ -n "${2:-}" ] && s=(--key-slot "$2")
  printf '%s' "$RDX_PASS" | cryptsetup open --test-passphrase "${s[@]}" --key-file - "$1" >/dev/null 2>&1
}
# rdx_verifier_create <profile-id>  - small LUKS2 file with the same KDF as the cartridges; lets a
# typed passphrase be checked without storing it. Replaced atomically.
rdx_verifier_create() {
  local f="$RDX_KEYSTORE/verifiers/$1.luks" tmp="$RDX_KEYSTORE/verifiers/.$1.new"
  rm -f "$tmp"
  truncate -s "${RDX_VERIFIER_MIB}M" "$tmp" && chmod 600 "$tmp" || return 1
  printf '%s' "$RDX_PASS" | cryptsetup luksFormat --type luks2 --batch-mode "${RDX_KDF[@]}" \
      --label "shive-verifier-$1" --key-file - "$tmp" >/dev/null 2>&1 || { rm -f "$tmp"; return 1; }
  rdx_pass_test "$tmp" || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$f"
}
# rdx_header_backup <device> <cartridge-id>  -> prints the LUKS epoch the backup matches
rdx_header_backup() {
  local f="$RDX_KEYSTORE/headers/$2.img" tmp="$RDX_KEYSTORE/headers/.$2.new"
  rm -f "$tmp"
  cryptsetup luksHeaderBackup "$1" --header-backup-file "$tmp" >/dev/null 2>&1 || { rm -f "$tmp"; return 1; }
  chmod 600 "$tmp"; mv -f "$tmp" "$f"
  rdx_epoch "$1"
}
# rdx_new_slot_after <device> <slots-before>  -> the slot that appeared
rdx_new_slot_after() {
  local s
  for s in $(rdx_slots "$1"); do case " $2 " in *" $s "*) ;; *) echo "$s"; return 0;; esac; done
  return 1
}
# rdx_set_passphrase <device> <keyfile> <old-slot>  -> new slot
# RDX_PASS goes into a free slot (authorised by the key file), then the old passphrase slot is
# killed. The new passphrase therefore lands in another slot than before - callers record it.
rdx_set_passphrase() {
  local dev="$1" kf="$2" old="$3" before new
  before=$(rdx_slots "$dev" | tr '\n' ' ')
  printf '%s' "$RDX_PASS" | cryptsetup luksAddKey "${RDX_KDF[@]}" --key-file "$kf" "$dev" - >/dev/null 2>&1 || return 1
  new=$(rdx_new_slot_after "$dev" "$before") || return 1
  if [ "$old" != "$new" ] && rdx_has_slot "$dev" "$old"; then
    cryptsetup luksKillSlot --batch-mode --key-file "$kf" "$dev" "$old" >/dev/null 2>&1 || { echo "$new"; return 2; }
  fi
  echo "$new"
}
# rdx_new_keyfile <device> <old-keyfile-slot> <dest>  -> new slot
# Emergency path after losing the key store: RDX_PASS (the cartridge's passphrase) authorises a
# fresh 4 KiB key file; the lost key file's slot is killed with the new one.
rdx_new_keyfile() {
  local dev="$1" old="$2" dest="$3" tmp before new
  tmp="$dest.new"; rm -f "$tmp"
  head -c 4096 /dev/urandom > "$tmp" && chmod 600 "$tmp" || return 1
  before=$(rdx_slots "$dev" | tr '\n' ' ')
  printf '%s' "$RDX_PASS" | cryptsetup luksAddKey "${RDX_KDF[@]}" --key-file - "$dev" "$tmp" >/dev/null 2>&1 || { rm -f "$tmp"; return 1; }
  new=$(rdx_new_slot_after "$dev" "$before") || { rm -f "$tmp"; return 1; }
  if [ "$old" != "$new" ] && rdx_has_slot "$dev" "$old"; then
    cryptsetup luksKillSlot --batch-mode --key-file "$tmp" "$dev" "$old" >/dev/null 2>&1 || true
  fi
  mv -f "$tmp" "$dest"
  echo "$new"
}

# ---- the inserted cartridge -------------------------------------------------
# rdx_inserted <cartridge-id>  - the cartridge in the registered dock must be this one.
# Sets RDX_DEV (its LUKS partition), RDX_CART (JSON), RDX_UUID, RDX_KEY (key file path).
# shellcheck disable=SC2034  # the RDX_* results are read by the caller
rdx_inserted() {
  [ -n "$RDX_DOCK_BYID" ] || die "no RDX dock registered"
  RDX_DEV="/dev/disk/by-id/$RDX_DOCK_BYID-part2"
  [ -e "$RDX_DEV" ] || die "no Shive cartridge in the dock"
  RDX_UUID=$(cryptsetup luksUUID "$RDX_DEV" 2>/dev/null) || die "the cartridge in the dock has no LUKS container"
  RDX_CART=$($SHIVE_CLI rdx-cart-get "$RDX_UUID") || die "the cartridge in the dock is not registered (LUKS UUID $RDX_UUID)"
  [ "$(jq -r .id <<<"$RDX_CART")" = "$1" ] || die "the cartridge in the dock is $(jq -r .label <<<"$RDX_CART"), not [$1]"
  RDX_KEY="$RDX_KEYSTORE/keys/$RDX_UUID.key"
}

# ---- RAM: pending confirmations and rotation windows -------------------------
rdx_pending_sweep() {
  local d now; now=$(date +%s)
  for d in "$RDX_VAR"/pending/*/; do
    [ -d "$d" ] || continue
    [ "$(cat "$d/expires" 2>/dev/null || echo 0)" -gt "$now" ] || rm -rf "$d"
  done
}
# rdx_rotation_get <profile-id>  - RDX_PASS from the open window; an expired window is deleted
rdx_rotation_get() {
  local f="$RDX_VAR/rotation/$1"
  [ -f "$f.pass" ] || return 1
  if [ "$(cat "$f.until" 2>/dev/null || echo 0)" -le "$(date +%s)" ]; then rm -f "$f.pass" "$f.until"; return 1; fi
  RDX_PASS=$(cat "$f.pass")
}
rdx_rotation_put() {
  local f="$RDX_VAR/rotation/$1" until
  until=$(( $(date +%s) + RDX_ROTATION_HOURS * 3600 ))
  ( umask 077; printf '%s' "$RDX_PASS" > "$f.pass"; echo "$until" > "$f.until" )
  # delete it when the window closes even if nothing reads it again (at runs it detached)
  echo "$SHIVE_EMHTTP/scripts/shive-rdx-keys rotate-expire --profile $1" | at now + "$RDX_ROTATION_HOURS" hours >/dev/null 2>&1 || true
  echo "$until"
}
rdx_rotation_drop() { rm -f "$RDX_VAR/rotation/$1.pass" "$RDX_VAR/rotation/$1.until"; }

# ---- dock, cartridge content, pool prerequisites ----------------------------------
rdx_dock_dev() { echo "/dev/disk/by-id/$RDX_DOCK_BYID"; }
# Setup, backup runs and keyring actions on a cartridge never overlap: one lock for the dock.
rdx_lock_dock() { exec 6>"$RDX_VAR/dock.lock"; flock -n 6 || die "the RDX dock is busy (a backup, setup or keyring action is running)"; }
# The key store must pass the traffic light before secrets are written into it.
rdx_store_ok() {
  local st; st=$($SHIVE_CLI rdx-keystore-status)
  [ "$(jq -r .backup_allowed <<<"$st")" = true ] && return 0
  die "key store not usable: $(jq -r '[.checks[]|select(.level=="red")|.msg]|join("; ")' <<<"$st")"
}
# Cartridge pools use compatibility=openzfs-2.1-linux; Shive ships the feature list for systems
# that lack it (the .plg installs it at boot, this covers a deleted copy).
rdx_ensure_compat() {
  [ -f /usr/share/zfs/compatibility.d/openzfs-2.1-linux ] || [ -f /etc/zfs/compatibility.d/openzfs-2.1-linux ] && return 0
  mkdir -p /etc/zfs/compatibility.d && cp "$SHIVE_EMHTTP/include/zfs-compat/openzfs-2.1-linux" /etc/zfs/compatibility.d/
}
# Health of the medium. The Tandberg RDX dock answers SMART only as a SCSI device (-d sat:
# "unsupported scsi opcode"), other bridges may want sat - try both, first answer wins.
rdx_smart() {
  local t out
  for t in scsi sat; do
    out=$(smartctl -H -d "$t" "$1" 2>/dev/null | sed -n 's/.*\(SMART Health Status\|self-assessment test result\): *//p' | head -1)
    [ -n "$out" ] && { echo "$out"; return 0; }
  done
}
# Lock / unlock the eject button. "eject -i" sends a CD-ROM ioctl, which an RDX dock (a SCSI disk)
# rejects ("CD-ROM lock door command failed"); sg_prevent sends PREVENT ALLOW MEDIUM REMOVAL.
rdx_button() {   # <on|off> <device>
  if command -v sg_prevent >/dev/null; then
    if [ "$1" = on ]; then sg_prevent --prevent=1 "$2" >/dev/null 2>&1; else sg_prevent --allow "$2" >/dev/null 2>&1; fi && return 0
  fi
  eject -i "$1" "$2" >/dev/null 2>&1
}
rdx_shive_version() { sed -n 's/^<!ENTITY version *"\([^"]*\)">.*/\1/p' /var/log/plugins/shive.plg 2>/dev/null | head -1; }
rdx_wait_part() {   # <path> - partitions show up asynchronously after sgdisk
  local i; for ((i = 0; i < 30; i++)); do [ -e "$1" ] && return 0; sleep 0.5; done; return 1
}
# rdx_inspect -> JSON describing what is in the dock: no medium / empty / foreign content /
# unknown LUKS container / registered Shive cartridge (with id, label, state).
rdx_inspect() {
  local dev cap uuid label cart fs p sigs="" smart
  dev=$(rdx_dock_dev)
  [ -n "$RDX_DOCK_BYID" ] && [ -e "$dev" ] || { echo '{"present":false,"reason":"the registered dock is not connected"}'; return 0; }
  cap=$(lsblk -bdno SIZE "$dev" 2>/dev/null | head -1)
  [ "${cap:-0}" -gt 0 ] 2>/dev/null || { echo '{"present":false,"reason":"no cartridge in the dock"}'; return 0; }
  smart=$(rdx_smart "$dev")
  if [ -e "$dev-part2" ] && cryptsetup isLuks "$dev-part2" 2>/dev/null; then
    uuid=$(cryptsetup luksUUID "$dev-part2"); label=$(blkid -s LABEL -o value "$dev-part2" 2>/dev/null)
    if cart=$($SHIVE_CLI rdx-cart-get "$uuid"); then
      jq -nc --argjson c "$cap" --arg u "$uuid" --arg s "$smart" --argjson x "$cart" \
        '{present:true, capacity:$c, content:"registered", luks_uuid:$u, cartridge:$x.id, label:$x.label, state:$x.state, smart:$s}'
    else
      jq -nc --argjson c "$cap" --arg u "$uuid" --arg l "$label" --arg s "$smart" \
        '{present:true, capacity:$c, content:"luks", luks_uuid:$u, label:$l, smart:$s}'
    fi
    return 0
  fi
  for p in "$dev" "$dev"-part*; do
    [ -e "$p" ] || continue
    fs=$(blkid -p -o export "$p" 2>/dev/null | sed -n 's/^\(TYPE\|PTTYPE\)=//p' | tr '\n' ' ')
    sigs+="$fs"
  done
  if [ -n "${sigs// /}" ]; then
    jq -nc --argjson c "$cap" --arg f "$sigs" --arg s "$smart" '{present:true, capacity:$c, content:"foreign", found:($f|split(" ")|map(select(length>0))|unique), smart:$s}'
  else
    jq -nc --argjson c "$cap" --arg s "$smart" '{present:true, capacity:$c, content:"empty", smart:$s}'
  fi
}

# rdx_cart_rotate <cartridge-id> <device> <keyfile> <cartridge-json> <profile-generation>
# Moves a cartridge to the passphrase in RDX_PASS (the open rotation window), renews the header
# backup and records slot, generation and header epoch. Prints the new slot; rc 2 = the old slot
# could not be killed (both passphrases work until it is). Shared by shive-rdx-keys and the run.
rdx_cart_rotate() {
  local cid="$1" dev="$2" kf="$3" cart="$4" gen="$5" old new rc epoch
  old=$(jq -r .passphrase_slot <<<"$cart")
  new=$(rdx_set_passphrase "$dev" "$kf" "$old"); rc=$?
  [ -n "$new" ] || return 1
  epoch=$(rdx_header_backup "$dev" "$cid") || epoch=0
  jq -nc --arg id "$cid" --argjson s "$new" --argjson g "$gen" --argjson t "$(date +%s)" --argjson e "${epoch:-0}" \
    '{id:$id, passphrase_slot:$s, profile_generation:$g, header:{time:$t, epoch:$e}}' | $SHIVE_CLI rdx-cart-update || return 1
  rdx_audit cart-rotate cartridge="$cid" generation="$gen" slot="$new"
  echo "$new"
  return $(( rc == 2 ? 2 : 0 ))
}

