# RDX module checks - sourced by test/run.sh (uses its ok/bad/check/sec helpers, $HERE, $SRC).
# Pools and names here are neutral test values; nothing in the module may depend on them.
# shellcheck shell=bash
RX() { php "$HERE/rdxt.php" "$@"; }
CLI() { php "$SRC/include/cli.php" "$@"; }
RDXCFG=/boot/config/plugins/shive/rdx
rm -rf "$RDXCFG" /var/local/shive/rdx /mnt/addons /etc/zfs/compatibility.d /tmp/rdxt
mkdir -p /tmp/rdxt
fakedock reset

# ================================================================ simulator
# Only what the real tools do that the module depends on; the rest of the fakes is exercised by
# the module checks below.
sec "rdx simulator: behaviour of the real tools the module relies on"
DOCKDEV=/dev/disk/by-id/usb-FAKE_RDX_DOCK_0001-0:0
fakedock insert c1 2000000000
wipefs -a $DOCKDEV >/dev/null
sgdisk -Z -n1:0:+128M -t1:0700 -c1:RDX-INFO -n2:0:0 -t2:8309 -c2:shive-rdx $DOCKDEV >/dev/null
head -c 4096 /dev/urandom > /tmp/rdxt/c1.key
PASS1='alpha bravo charlie delta echo foxtrot golf'
cryptsetup luksFormat --type luks2 --batch-mode --key-file /tmp/rdxt/c1.key $DOCKDEV-part2
printf '%s' "$PASS1" | cryptsetup luksAddKey --key-file /tmp/rdxt/c1.key $DOCKDEV-part2 -
printf '%s\n' "$PASS1" | cryptsetup luksAddKey --key-file /tmp/rdxt/c1.key $DOCKDEV-part2 -
check "typed passphrase opens; one piped with a newline never will" "printf '%s\n' \"\$PASS1\" | cryptsetup open --test-passphrase --key-slot 1 $DOCKDEV-part2 && ! printf '%s\n' \"\$PASS1\" | cryptsetup open --test-passphrase --key-slot 2 $DOCKDEV-part2"
rm -f /tmp/fakecrypt-leaks.log
cryptsetup luksAddKey --key-file /tmp/rdxt/c1.key $DOCKDEV-part2 "$PASS1" >/dev/null 2>&1; RC=$?
check "leak check: a passphrase as an argument -> rc 99, logged" "[ $RC = 99 ] && grep -q 'via arg' /tmp/fakecrypt-leaks.log"
SECRET_ENV="$PASS1" cryptsetup luksUUID $DOCKDEV-part2 >/dev/null 2>&1; RC=$?
check "leak check: a passphrase in the environment -> rc 99"  "[ $RC = 99 ] && grep -q 'env:SECRET_ENV' /tmp/fakecrypt-leaks.log"
rm -f /tmp/fakecrypt-leaks.log
cryptsetup open --key-file /tmp/rdxt/c1.key $DOCKDEV-part2 rdx-t1
ZOPTS=(-o ashift=12 -o compatibility=openzfs-2.1-linux -o cachefile=none -O canmount=off -O mountpoint=/ -O compression=zstd
       -O atime=off -O xattr=sa -O acltype=posix -O dnodesize=auto -O recordsize=1M -R /mnt/addons/shive-rdx)
check "zpool create needs the compatibility file (as on Unraid 7.4)" "! zpool create ${ZOPTS[*]} rdx-t1 /dev/mapper/rdx-t1 2>/dev/null && mkdir -p /etc/zfs/compatibility.d && touch /etc/zfs/compatibility.d/openzfs-2.1-linux && zpool create ${ZOPTS[*]} rdx-t1 /dev/mapper/rdx-t1"
zfs create rdx-t1/photos; echo pic > /mnt/addons/shive-rdx/photos/a.jpg
check "while the pool is imported: no close, no eject"        "! cryptsetup close rdx-t1 2>/dev/null && ! eject $DOCKDEV 2>/dev/null"
zpool export rdx-t1
zpool import -d /dev/mapper -o readonly=on -R /tmp/rdxt/ro rdx-t1
check "readonly import (live stick): readable, no writes"     "[ -f /tmp/rdxt/ro/photos/a.jpg ] && ! zfs snapshot rdx-t1/photos@x 2>/dev/null"
zpool export rdx-t1; cryptsetup close rdx-t1
eject -i on $DOCKDEV >/dev/null
check "eject button locked (eject -i, sg_prevent): pressing it does nothing" "[ \"\$(fakedock press)\" = locked ] && eject -i off $DOCKDEV >/dev/null && sg_prevent --prevent=1 $DOCKDEV && [ \"\$(fakedock press)\" = locked ] && sg_prevent --allow $DOCKDEV && [ \"\$(fakedock state | jq -r .locked)\" = false ]"
wipefs -a $DOCKDEV; sgdisk -n1:0:+128M -t1:0700 -n2:0:0 -t2:8309 $DOCKDEV >/dev/null
check "wipefs + same layout: the old LUKS header reappears"   "cryptsetup isLuks $DOCKDEV-part2"
eject $DOCKDEV
rm -rf /etc/zfs/compatibility.d

# ================================================================ configuration
sec "rdx config (rdx.cfg)"
check "defaults: switched off, concept thresholds"            "CLI rdx-config | jq -e '.ENABLED==\"no\" and .FILL_WARN==\"85\" and .FILL_STOP==\"90\" and .ALTROOT==\"/mnt/addons/shive-rdx\"'"
check "a value with \$(...) is rejected"                       "RX cfgsave '{\"KEYSTORE\":\"/mnt/x\$(id)\"}' | jq -e 'length==1'"
check "warn level must be below stop level"                   "RX cfgsave '{\"FILL_WARN\":\"95\",\"FILL_STOP\":\"90\"}' | jq -e '.[0]|test(\"below\")'"
check "dock device must be a usb- by-id name"                 "RX cfgsave '{\"DOCK_BYID\":\"ata-WDC_1234\"}' | jq -e 'length==1'"
check "valid settings are saved single-quoted"                "RX cfgsave '{\"ENABLED\":\"yes\",\"DOCK_BYID\":\"usb-FAKE_RDX_DOCK_0001-0:0\",\"KEYSTORE\":\"/mnt/vault/shive-keystore\"}' | jq -e 'length==0' && grep -qx \"ENABLED='yes'\" $RDXCFG/rdx.cfg"
M1=$(stat -c %Y $RDXCFG/rdx.cfg); sleep 1.1
RX cfgsave '{"ENABLED":"yes"}' >/dev/null
check "unchanged settings do not rewrite the flash"           "[ \"\$(stat -c %Y $RDXCFG/rdx.cfg)\" = $M1 ]"

sec "rdx model: profiles, cartridges, shares, validation"
P1=$(CLI rdx-new-id); P2=$(CLI rdx-new-id); C1=$(CLI rdx-new-id); C2=$(CLI rdx-new-id); C3=$(CLI rdx-new-id)
check "ids come from the shared used_ids list"                "grep -qx $P1 /boot/config/plugins/shive/used_ids && grep -qx $C3 /boot/config/plugins/shive/used_ids"
zfs create tank/photos; zfs create tank/games; zfs create tank/home; zfs create tank/home/alice
MODEL=$(jq -n --arg p1 "$P1" --arg p2 "$P2" --arg c1 "$C1" --arg c2 "$C2" --arg c3 "$C3" '{
 profiles:{default:$p1, profiles:{($p1):{name:"Default",location:"Password manager > Shive RDX - Default"},
                                    ($p2):{name:"Second person",description:"kept by them",location:"their own manager"}}},
 cartridges:{cartridges:{($c1):{label:"photos-1",luks_uuid:"11111111-2222-3333-4444-555555555555",profile:$p1},
                         ($c2):{label:"games-1",profile:$p1},($c3):{label:"games-2",profile:$p2}},
   shares:{photos:{source:{type:"zfs",dataset:"tank/photos"},cartridges:[$c1]},
           games:{source:{type:"zfs",dataset:"tank/games"},cartridges:[$c2,$c3],split:["big"],
                  assign:{"2024":$c2,"0":$c3,"big/x":$c3,"big/y":$c2}},
           "home/alice":{source:{type:"zfs",dataset:"tank/home/alice"},cartridges:[$c1]},
           media:{source:{type:"path",path:"/mnt/disk1/Media Library"},cartridges:[$c1]}}}}')
check "valid model is accepted and saved"                     "RX put '$MODEL' | jq -e '.errors==[]' && [ -f $RDXCFG/profiles.json ] && [ -f $RDXCFG/cartridges.json ]"
check "numeric directory names stay object keys (2024, 0)"    "jq -e '.shares.games.assign[\"2024\"]==\"$C2\" and .shares.games.assign[\"0\"]==\"$C3\"' $RDXCFG/cartridges.json"
check "model reloads with no errors"                          "CLI rdx-model | jq -e '.errors==[] and (.cartridges.shares.games.assign|type)==\"object\"'"
check "no secret-looking fields in the flash files"           "! grep -qiE 'passphrase\"|keyfile\"|secret' $RDXCFG/profiles.json $RDXCFG/cartridges.json"
M2=$(stat -c %Y $RDXCFG/cartridges.json); sleep 1.1
RX put "$MODEL" >/dev/null
check "saving an identical model does not touch the flash"    "[ \"\$(stat -c %Y $RDXCFG/cartridges.json)\" = $M2 ]"
inv() { local out; out=$(RX validate "$(jq -c "$1" <<<"$MODEL")"); jq -e --arg re "$2" 'any(.[]; test($re))' <<<"$out" >/dev/null; }
check "duplicate profile name rejected (case-insensitive)"    "inv '.profiles.profiles[\"$P2\"].name=\"default\"' 'already used'"
check "missing default profile rejected"                      "inv '.profiles.default=\"\"' 'default'"
check "cartridge with unknown profile rejected"               "inv '.cartridges.cartridges[\"$C2\"].profile=\"abcdef\"' 'unknown passphrase profile'"
check "label longer than LUKS allows rejected"                "inv '.cartridges.cartridges[\"$C2\"].label=\"$(printf 'x%.0s' {1..48})\"' 'label'"
check "label with a space rejected"                           "inv '.cartridges.cartridges[\"$C2\"].label=\"games 1\"' 'label'"
check "duplicate active label rejected"                       "inv '.cartridges.cartridges[\"$C3\"].label=\"GAMES-1\"' 'already used'"
check "share key with a space rejected"                       "inv '.cartridges.shares[\"my share\"]=.cartridges.shares.photos | del(.cartridges.shares.photos)' 'name must be'"
check "share key with .. rejected"                            "inv '.cartridges.shares[\"../x\"]=.cartridges.shares.photos | del(.cartridges.shares.photos)' 'name must be'"
check "overlapping sources rejected"                          "inv '.cartridges.shares.home={source:{type:\"zfs\",dataset:\"tank/home\"},cartridges:[\"$C1\"]}' 'overlaps'"
check "source path outside /mnt rejected"                     "inv '.cartridges.shares.media.source.path=\"/etc\"' 'below /mnt'"
check "assignment to a foreign cartridge rejected"            "inv '.cartridges.shares.games.assign.z=\"$C1\"' 'not a cartridge of this share'"
check "dir assigned whole and below rejected"                 "inv '.cartridges.shares.games.assign.a=\"$C2\" | .cartridges.shares.games.assign[\"a/b\"]=\"$C3\" | .cartridges.shares.games.split+=[\"a\"]' 'cannot also be assigned|inside'"
check "one-level-deep key needs a split parent"               "inv '.cartridges.shares.games.assign[\"q/r\"]=\"$C2\"' 'not marked as split'"
check "split dir assigned as a whole rejected"                "inv '.cartridges.shares.games.assign.big=\"$C2\"' 'cannot also be assigned'"
check "retired cartridge in a set rejected"                   "inv '.cartridges.cartridges[\"$C3\"].state=\"retired\"' 'retired'"
check "handover must target the assigned cartridge"           "inv '.cartridges.shares.games.handover[\"2024\"]={from:\"$C3\",to:\"$C3\",state:\"copying\"}' 'handover'"
check "invalid model: nothing written"                        "RX put \"\$(jq -c '.profiles.default=\"\"' <<<\"\$MODEL\")\" | jq -e '.errors|length>0' && [ \"\$(stat -c %Y $RDXCFG/cartridges.json)\" = $M2 ]"

# ================================================================ assignment + rules with real rsync
sec "rdx assignment: rsync rules split a share exactly once"
SRCT=/tmp/rdxt/src; rm -rf $SRCT; mkdir -p "$SRCT"
for d in 2024 0 alpha "with space" 'star*' 'br[x]' 'back\slash' -dash "ümlaut" big/x big/y big/z; do mkdir -p "$SRCT/$d"; echo "$d" > "$SRCT/$d/f.txt"; done
echo loose > "$SRCT/loose.txt"; echo inbig > "$SRCT/big/loose-in-big.txt"
GAMES=$(jq -c --arg c2 "$C2" --arg c3 "$C3" '{source:{type:"path",path:"/mnt/x"},cartridges:[$c2,$c3],split:["big"],
  assign:{"2024":$c2,"0":$c3,"alpha":$c3,"with space":$c2,"star*":$c3,"br[x]":$c2,"back\\slash":$c3,"-dash":$c2,"ümlaut":$c3,"big/x":$c3,"big/y":$c2,"big/z":$c3}}' <<<'{}')
rsync_to() {  # rsync_to <share-json> <cart> <dst>
  RX call rdx_rules "[$1,\"$2\"]" | jq -r '.[]' > /tmp/rdxt/rules
  mkdir -p "$3"; rsync -a --delete --delete-excluded --filter="merge /tmp/rdxt/rules" "$SRCT/" "$3/"
}
rsync_to "$GAMES" "$C2" /tmp/rdxt/d2; rsync_to "$GAMES" "$C3" /tmp/rdxt/d3
exactly_once() {  # every source file on exactly one cartridge, nothing extra
  local f n bad=0
  while IFS= read -r -d '' f; do f=${f#"$SRCT"/}; n=0
    [ -f "/tmp/rdxt/d2/$f" ] && n=$((n+1)); [ -f "/tmp/rdxt/d3/$f" ] && n=$((n+1))
    [ $n = 1 ] || { echo "not exactly once: $f ($n)"; bad=1; }
  done < <(find "$SRCT" -type f -print0)
  [ "$(find /tmp/rdxt/d2 /tmp/rdxt/d3 -type f | wc -l)" = "$(find "$SRCT" -type f | wc -l)" ] || bad=1
  return $bad
}
check "every file lands on exactly one cartridge (tricky names)" "exactly_once"
check "loose files go to the set's first cartridge"           "[ -f /tmp/rdxt/d2/loose.txt ] && [ -f /tmp/rdxt/d2/big/loose-in-big.txt ] && [ ! -e /tmp/rdxt/d3/loose.txt ]"
check "split dir: subdirs follow their own assignment"        "[ -f /tmp/rdxt/d3/big/x/f.txt ] && [ -f /tmp/rdxt/d2/big/y/f.txt ] && [ ! -e /tmp/rdxt/d2/big/x ]"
check "wildcard characters in names are literal"              "[ -f '/tmp/rdxt/d3/star*/f.txt' ] && [ -f '/tmp/rdxt/d2/br[x]/f.txt' ] && [ -f '/tmp/rdxt/d3/back\\slash/f.txt' ]"
check "single-cartridge share: no rules at all"               "[ \"\$(RX call rdx_rules '[{\"source\":{\"type\":\"path\",\"path\":\"/mnt/x\"},\"cartridges\":[\"$C1\"]},\"$C1\"]')\" = '[]' ]"
# two-phase handover: move alpha from C3 to C2
G2=$(RX call rdx_reassign "[$GAMES,\"alpha\",\"$C2\"]")
check "reassign starts a handover (copying)"                  "jq -e '.handover.alpha.from==\"$C3\" and .handover.alpha.to==\"$C2\" and .handover.alpha.state==\"copying\"' <<<'$G2'"
rsync_to "$G2" "$C3" /tmp/rdxt/d3; rsync_to "$G2" "$C2" /tmp/rdxt/d2
check "during copying the dir is on both cartridges"          "[ -f /tmp/rdxt/d2/alpha/f.txt ] && [ -f /tmp/rdxt/d3/alpha/f.txt ]"
G3=$(RX call rdx_handover_after_success "[$G2,\"$C3\"]")
check "old cartridge's run does not release it"               "jq -e '.handover.alpha.state==\"copying\"' <<<'$G3'"
G3=$(RX call rdx_handover_after_success "[$G2,\"$C2\"]")
check "new cartridge's good run releases it"                  "jq -e '.handover.alpha.state==\"released\"' <<<'$G3'"
check "brake on the old cartridge ignores the released dir"   "RX call rdx_brake_exempt '[$G3,\"$C3\"]' | jq -e '.==[\"alpha\"]'"
rsync_to "$G3" "$C3" /tmp/rdxt/d3
check "after release the old cartridge deletes it"            "[ ! -e /tmp/rdxt/d3/alpha ] && [ -f /tmp/rdxt/d2/alpha/f.txt ]"
G4=$(RX call rdx_handover_after_success "[$G3,\"$C3\"]")
check "handover entry gone after the old cartridge's run"     "jq -e '.handover|length==0' <<<'$G4'"
GB=$(RX call rdx_reassign "[$GAMES,\"alpha\",\"$C2\"]"); GB=$(RX call rdx_reassign "[$GB,\"alpha\",\"$C3\"]")
check "moving back before arrival cancels the handover"       "jq -e '(.handover|length)==0 and .assign.alpha==\"$C3\"' <<<'$GB'"
# coverage: new and vanished directories
mkdir -p /mnt/tank/games/old /mnt/tank/games/2024 /mnt/tank/games/newdir /mnt/tank/games/big/w; echo f > /mnt/tank/games/loose
rmdir /mnt/tank/games/old
check "coverage finds new dirs and stale keys"                "CLI rdx-coverage games --free '{\"$C2\":100,\"$C3\":900}' | jq -e '([.unassigned[].key]|sort)==[\"big/w\",\"newdir\"] and (.stale|index(\"0\")!=null) and .assign.newdir==\"$C3\"'"
CLI rdx-coverage games --free "{\"$C2\":100,\"$C3\":900}" --write >/dev/null
check "--write persists new dirs and drops stale keys"        "jq -e '.shares.games.assign.newdir==\"$C3\" and .shares.games.assign[\"big/w\"]!=null and (.shares.games.assign|has(\"0\")|not)' $RDXCFG/cartridges.json"
check "plan spreads by free space, sizes counted"             "RX call rdx_plan_assign '[$GAMES,[{\"key\":\"n1\",\"bytes\":500},{\"key\":\"n2\",\"bytes\":10}],{\"$C2\":600,\"$C3\":400}]' | jq -e '.n1==\"$C2\" and .n2==\"$C3\"'"
check "rules via CLI for a real share"                        "CLI rdx-rules games $C3 | grep -qx '+ /newdir/\\*\\*\\*' && CLI rdx-rules games $C3 | tail -1 | grep -qx -- '- /\\*'"
check "rules refuse a cartridge outside the set"              "! CLI rdx-rules games $C1 2>/dev/null"

# ================================================================ brake
sec "rdx brake: dry-run counts against what is on the cartridge"
B=/tmp/rdxt/brake; rm -rf $B; mkdir -p $B/src $B/dst
for i in $(seq 1 100); do d=$((i % 5)); mkdir -p $B/src/d$d; head -c 1000 /dev/zero > $B/src/d$d/f$i; done
rsync -a $B/src/ $B/dst/
dry() { rsync -a --delete --delete-excluded --dry-run --itemize-changes --out-format='%i %l %n' ${1:+--filter="$1"} $B/src/ $B/dst/; }
brk() {  # brk <totals-json|null> [filter] -> verdict json (old sizes from the cartridge copy)
  local lines sizes
  lines=$(dry "${2:-}" | jq -Rsc 'split("\n")|map(select(length>0))')
  sizes=$(cd $B/dst && find . -type f -printf '%P\t%s\n' | jq -Rsc 'split("\n")|map(select(length>0)|split("\t")|{(.[0]):(.[1]|tonumber)})|add')
  RX call rdx_brake "[$lines,$1,{\"delete_pct\":10,\"change_pct\":20,\"delete_action\":\"${3:-stop}\",\"change_action\":\"stop\"},$sizes,[],[]]"
}
TOT='{"files":100,"bytes":100000}'
check "first run (no totals): brake suspended"                 "rm -f $B/src/d1/f1 $B/src/d1/f6; brk null | jq -e '.first_run and .verdict==\"ok\" and .deleted_files==2'"
check "2 % deleted: below 10 % -> ok"                          "brk '$TOT' | jq -e '.verdict==\"ok\" and .deleted_pct==2'"
for i in $(seq 11 5 81); do rm -f $B/src/d1/f$i; done
check "17 % deleted -> stop, reason given"                     "brk '$TOT' | jq -e '.verdict==\"stop\" and .deleted_files==17 and (.reasons[0]|test(\"deleted files\"))'"
check "same with action warn -> warn"                          "brk '$TOT' '' warn | jq -e '.verdict==\"warn\"'"
check "top list names the directory with the deletions"       "brk '$TOT' | jq -e '.top[0].dir==\"d1\" and .top[0].deleted==17'"
rsync -a $B/src/ $B/dst/ --delete
for i in $(seq 2 5 102); do [ -f $B/src/d2/f$i ] && head -c 10 /dev/urandom > $B/src/d2/f$i; done   # "encrypted": new, smaller content
check "changed data counts the OLD size on the cartridge"     "brk '{\"files\":83,\"bytes\":83000}' | jq -e '.changed_files==20 and .changed_bytes==20000 and .changed_new_bytes==200 and .verdict==\"stop\"'"
rsync -a $B/src/ $B/dst/ --delete
for i in $(seq 1 30); do echo new > $B/src/d3/n$i; done
check "new files only: growth never trips the brake"          "brk '{\"files\":83,\"bytes\":83000}' | jq -e '.new_files==30 and .verdict==\"ok\"'"
rsync -a $B/src/ $B/dst/ --delete
check "deletions through an exclude rule count too"           "brk '{\"files\":113,\"bytes\":83120}' '- /d4/' | jq -e '.deleted_files>=16 and .verdict==\"stop\"'"
LX=$(dry '- /d4/' | jq -Rsc 'split("\n")|map(select(length>0))')
RX call rdx_brake "[$LX,{\"files\":113,\"bytes\":83120},{\"delete_pct\":10,\"change_pct\":20,\"delete_action\":\"stop\",\"change_action\":\"stop\"},{},[\"d4\"],[]]" > /tmp/rdxt/exempt.json
check "handover dirs are exempt"                              "jq -e '.verdict==\"ok\" and .exempt>=16' /tmp/rdxt/exempt.json"
check "parser: deletion with spaces in the name"              "RX call rdx_brake_parse '[\"*deleting   0 a dir/my file.txt\"]' | jq -e '.op==\"del\" and .path==\"a dir/my file.txt\"'"
check "parser: attribute-only change is not a data change"    "RX call rdx_brake_parse '[\".f...p..... 10 x\"]' | jq -e '.op==\"attr\"'"

sec "rdx fill forecast"
check "84 % -> ok, 85 % -> warn, 90 % -> stop"                "RX call rdx_fill '[1000,800,40,0,85,90]' | jq -e '.state==\"ok\"' && RX call rdx_fill '[1000,800,50,0,85,90]' | jq -e '.state==\"warn\"' && RX call rdx_fill '[1000,800,50,50,85,90]' | jq -e '.state==\"stop\"'"
check "CLI uses the configured thresholds"                    "CLI rdx-fill 1000 870 0 0 | jq -e '.state==\"warn\" and .pct==87'"

# ================================================================ phase 2: key store
sec "rdx key store: create, permissions, share config, traffic light"
K="$S/shive-rdx-keys"
rm -rf "$RDXCFG" /var/local/shive/rdx /boot/config/shares /etc/samba /etc/exports /tmp/fakefindmnt.json
fakedock reset
zfs create vault
KST=$($K store-create --pool vault 2>/dev/null)
KS=/mnt/vault/shive-keystore
check "store-create on a ZFS pool makes <pool>/shive-keystore"  "zfs list -H -o name vault/shive-keystore && [ -d $KS/keys ] && [ -d $KS/verifiers ] && [ -d $KS/headers ]"
check "key store dirs 0700, audit.log 0600"                    "[ \"\$(stat -c %a $KS $KS/keys $KS/verifiers $KS/headers | sort -u)\" = 700 ] && [ \"\$(stat -c %a $KS/audit.log)\" = 600 ]"
check "share config written with SMB and NFS off"             "grep -qx 'shareExport=\"-\"' /boot/config/shares/shive-keystore.cfg && grep -qx 'shareExportNFS=\"-\"' /boot/config/shares/shive-keystore.cfg"
check "share config in Unraid's format, pinned to the pool"   "[ \"\$(grep -c '^share[A-Za-z0-9]*=\"' /boot/config/shares/shive-keystore.cfg)\" = 20 ] && grep -qx 'shareUseCache=\"only\"' /boot/config/shares/shive-keystore.cfg && grep -qx 'shareCachePool=\"vault\"' /boot/config/shares/shive-keystore.cfg && head -1 /boot/config/shares/shive-keystore.cfg | grep -qx '# Generated settings:'"
check "rdx.cfg points at the store and its dataset"           "grep -qx \"KEYSTORE='$KS'\" $RDXCFG/rdx.cfg && grep -qx \"KEYSTORE_DATASET='vault/shive-keystore'\" $RDXCFG/rdx.cfg"
check "audit.log records the creation"                         "grep -q ' store-create path=$KS dataset=vault/shive-keystore' $KS/audit.log"
check "devices unknown -> yellow, backup still allowed"       "jq -e '.level==\"yellow\" and .backup_allowed and (.checks[]|select(.id==\"encrypted\")|.level==\"yellow\")' <<<'$KST'"
ksl() { CLI rdx-keystore-status | jq -r --arg id "$1" '.checks[]|select(.id==$id)|.level'; }
mkdir -p /dev/mapper; printf 'FAKEMAP /tmp/x vaultcrypt\n' > /dev/mapper/vault-luks
python3 -c "import json; s=json.load(open('/tmp/fakezfs.json')); s.setdefault('vdevs',{})['vault']=['/dev/mapper/vault-luks']; json.dump(s,open('/tmp/fakezfs.json','w'))"
check "pool on LUKS -> encrypted green, overall green"         "[ \"\$(ksl encrypted)\" = green ] && CLI rdx-keystore-status | jq -e '.level==\"green\"'"
echo plain > /dev/rdxt-plain-dev
python3 -c "import json; s=json.load(open('/tmp/fakezfs.json')); s['vdevs']['vault']=['/dev/mapper/vault-luks','/dev/rdxt-plain-dev']; json.dump(s,open('/tmp/fakezfs.json','w'))"
check "one vdev without LUKS -> yellow"                        "[ \"\$(ksl encrypted)\" = yellow ]"
python3 -c "import json; s=json.load(open('/tmp/fakezfs.json')); s['vdevs']['vault']=['/dev/mapper/vault-luks']; json.dump(s,open('/tmp/fakezfs.json','w'))"
zfs snapshot vault/shive-keystore@autosnap-1
check "foreign snapshot of the key store -> yellow"           "[ \"\$(ksl snapshots)\" = yellow ] && CLI rdx-keystore-status | jq -e '.backup_allowed'"
zfs destroy vault/shive-keystore@autosnap-1
sed -i 's/^shareExport=.*/shareExport="e"/' /boot/config/shares/shive-keystore.cfg
check "share exported via SMB in its config -> red, no backup" "[ \"\$(ksl not_shared)\" = red ] && CLI rdx-keystore-status | jq -e '.backup_allowed==false'"
sed -i 's/^shareExport=.*/shareExport="-"/' /boot/config/shares/shive-keystore.cfg
mkdir -p /etc/samba; printf '[shive-keystore]\n  path = /mnt/user/shive-keystore\n' > /etc/samba/smb-shares.conf
check "share currently exported (smb-shares.conf) -> red"      "[ \"\$(ksl not_shared)\" = red ]"
rm -rf /etc/samba
printf '"/mnt/user/shive-keystore" -async(sec=sys,rw)\n' > /etc/exports
check "share currently exported via NFS -> red"                "[ \"\$(ksl not_shared)\" = red ]"
rm -f /etc/exports
sed -i 's/^mdState=.*/mdState="STOPPED"/' /var/local/emhttp/var.ini
check "array stopped -> red"                                   "[ \"\$(ksl reachable)\" = red ]"
sed -i 's/^mdState=.*/mdState="STARTED"/' /var/local/emhttp/var.ini
RX cfgsave '{"KEYSTORE":"/boot/config/shive-keystore","KEYSTORE_DATASET":""}' >/dev/null
check "key store on the flash -> red"                          "[ \"\$(ksl flash)\" = red ]"
RX cfgsave '{"KEYSTORE_FLASH_OK":"yes"}' >/dev/null
check "... accepted explicitly -> yellow"                      "[ \"\$(ksl flash)\" = yellow ]"
RX cfgsave '{"KEYSTORE":"/mnt/user/shive-keystore","KEYSTORE_FLASH_OK":"no"}' >/dev/null
check "user-share path (/mnt/user) -> red"                     "[ \"\$(ksl pool_path)\" = red ]"
RX cfgsave "{\"KEYSTORE\":\"$KS\",\"KEYSTORE_DATASET\":\"vault/shive-keystore\"}" >/dev/null
check "back to green"                                          "CLI rdx-keystore-status | jq -e '.level==\"green\"'"
mkdir -p /mnt/disk1; printf '{"/mnt/disk1": "/dev/mapper/md1p1 xfs"}' > /tmp/fakefindmnt.json
printf 'FAKEMAP /tmp/x md1p1\n' > /dev/mapper/md1p1
check "non-ZFS location: LUKS found via the mount source"      "RX call rdx_keystore_encryption '[\"/mnt/disk1/shive-keystore\",\"\"]' | jq -e '.state==true'"
check "a second store-create is refused"                       "! $K store-create --pool vault 2>/dev/null"
check "flash location needs --flash-ok"                        "rm -rf $KS.tmp; ! SHIVE_X=1 $K store-move --dir /boot/config/ks 2>/dev/null"

sec "rdx key store is never snapshotted or replicated by Shive"
IDV=$(php_save '["name"=>"vault all","datasets"=>["vault"],"recursive"=>true]')
check "recursive schedule above it: excluded automatically"    "CLI schedule-get $IDV | jq -e '(.exclude_datasets|index(\"vault/shive-keystore\"))!=null and .exclude_auto==[\"vault/shive-keystore\"]'"
check "...but never written into the schedule file"           "! grep -q shive-keystore /boot/config/plugins/shive/schedules/$IDV.json"
SCH=$(CLI schedule-get $IDV | jq -c .)
A POST "op=schedule_save&schedule=$SCH" >/dev/null
check "saving the loaded schedule keeps the file clean"       "! grep -q shive-keystore /boot/config/plugins/shive/schedules/$IDV.json"
$S/shive-run $IDV --no-send --no-prune >/dev/null 2>&1
check "a run snapshots the pool but not the key store"        "zfs list -H -t snapshot -o name vault | grep -q 'vault@shive-$IDV-' && ! zfs list -H -t snapshot -o name vault/shive-keystore | grep -q ."
check "a schedule ON the key store is rejected"               "php -r \"require '$SRC/include/config.php'; \\\$r=shive_schedule_save(['name'=>'ks','datasets'=>['vault/shive-keystore']]); exit(\\\$r['ok'] || !str_contains(implode(';',\\\$r['errors']),'key store') ? 1 : 0);\""
IDN=$(php_save '["name"=>"vault flat","datasets"=>["vault"],"recursive"=>false]')
check "non-recursive schedule: nothing to exclude"            "CLI schedule-get $IDN | jq -e '.exclude_datasets==[] and .exclude_auto==[]'"
for x in $IDV $IDN; do php -r "require '$SRC/include/config.php'; shive_schedule_delete('$x');" >/dev/null 2>&1; done
zfs list -H -t snapshot -o name vault | while read -r sn; do zfs destroy "$sn"; done

# ================================================================ phase 2: profiles
sec "rdx passphrase profiles: Diceware, confirmation, verifier"
check "word list: 6500 words, a-x only, 8 words = 101 bits"   "RX call rdx_passphrase_words '[]' | grep -qx 8 && [ \"\$(grep -cvE '^#' $SRC/include/rdx-wordlist.txt)\" = 6500 ] && ! grep -vE '^(#.*|[a-x]+)$' $SRC/include/rdx-wordlist.txt | grep -q ."
words_at() { local -a w; read -ra w <<<"$1"; echo "${w[$(jq '.[0]' <<<"$2")-1]} ${w[$(jq '.[1]' <<<"$2")-1]}"; }
NEW=$($K profile-new --name "Default" --location "Password manager > Shive RDX - Default" 2>/dev/null)
PA=$(jq -r .passphrase <<<"$NEW"); TOKA=$(jq -r .token <<<"$NEW"); CONFA=$(jq -c .confirm <<<"$NEW")
check "generated: 8 lowercase a-x words, >= 90 bits"           "[[ '$PA' =~ ^[a-x]+(\ [a-x]+){7}$ ]] && jq -e '.bits>=90 and .words==8 and .warnings==[]' <<<'$NEW'"
check "nothing is created before the confirmation"            "[ ! -f $RDXCFG/profiles.json ] || ! jq -e '.profiles|length>0' $RDXCFG/profiles.json"
check "the pending passphrase sits only in RAM (0600)"        "! grep -rqF '$PA' /boot/config $KS /var/log/shive 2>/dev/null && [ \"\$(stat -c %a /var/local/shive/rdx/pending/$TOKA/pass)\" = 600 ]"
echo "wrong words" | $K profile-confirm --token "$TOKA" >/dev/null 2>&1; RC=$?
check "wrong confirmation words -> exit 2, still pending"      "[ $RC = 2 ] && [ -d /var/local/shive/rdx/pending/$TOKA ]"
PIDA=$(words_at "$PA" "$CONFA" | $K profile-confirm --token "$TOKA" 2>/dev/null | jq -r .id)
check "right words: profile created, first one is default"    "[[ '$PIDA' =~ ^[0-9a-f]{6}$ ]] && jq -e '.default==\"$PIDA\" and .profiles[\"$PIDA\"].name==\"Default\"' $RDXCFG/profiles.json"
check "verifier container in the key store, 16 MiB"           "[ \"\$(stat -c %s $KS/verifiers/$PIDA.luks)\" = 16777216 ] && [ \"\$(stat -c %a $KS/verifiers/$PIDA.luks)\" = 600 ]"
check "passphrase gone from the server after confirming"      "! grep -rqF '$PA' /boot/config $KS /var/local/shive /var/log/shive /tmp/fakecrypt.json 2>/dev/null && [ ! -d /var/local/shive/rdx/pending/$TOKA ]"
check "the typed passphrase opens the verifier"               "printf '%s\n' '$PA' | cryptsetup open --test-passphrase $KS/verifiers/$PIDA.luks"
check "profile-verify: right passphrase ok, timestamp set"    "printf '%s\n' '$PA' | $K profile-verify --profile $PIDA | jq -e .ok && jq -e '.profiles[\"$PIDA\"].verified>0' $RDXCFG/profiles.json"
echo "nope" | $K profile-verify --profile $PIDA >/dev/null 2>&1; RC=$?
check "profile-verify: wrong passphrase -> exit 2"             "[ $RC = 2 ]"
check "duplicate profile name rejected"                       "! $K profile-new --name ' default ' 2>/dev/null"
check "weak own passphrase rejected"                          "! echo 'abc' | $K profile-new --name Weak --own 2>/dev/null"
PB='Tiger Yacht 77 zebra!'
NEWB=$(printf '%s\n' "$PB" | $K profile-new --name "Second person" --description "kept by them" --location "their manager" --own 2>/dev/null)
check "own passphrase: not echoed back, layout warning"        "jq -e '(has(\"passphrase\")|not) and (.warnings|any(test(\"keyboard\")))' <<<'$NEWB'"
PIDB=$(words_at "$PB" "$(jq -c .confirm <<<"$NEWB")" | $K profile-confirm --token "$(jq -r .token <<<"$NEWB")" 2>/dev/null | jq -r .id)
check "second profile created, default unchanged"             "[[ '$PIDB' =~ ^[0-9a-f]{6}$ ]] && jq -e '.default==\"$PIDA\"' $RDXCFG/profiles.json"
check "profile-edit: rename, location, make default"          "$K profile-edit --profile $PIDB --name 'Person B' --location 'B manager' --default >/dev/null && jq -e '.default==\"$PIDB\" and .profiles[\"$PIDB\"].name==\"Person B\"' $RDXCFG/profiles.json"
$K profile-edit --profile $PIDA --default >/dev/null
NEWX=$($K profile-new --name "Expiring" 2>/dev/null)
echo 0 > "/var/local/shive/rdx/pending/$(jq -r .token <<<"$NEWX")/expires"
check "an expired confirmation is refused"                    "words_at \"\$(jq -r .passphrase <<<'$NEWX')\" '$(jq -c .confirm <<<"$NEWX")' | $K profile-confirm --token $(jq -r .token <<<"$NEWX") 2>&1 | grep -q expired"
check "profile names and locations only, no secret in profiles.json" "! grep -qiE 'pass(phrase)?\"|secret|verifier' $RDXCFG/profiles.json"

# ================================================================ phase 2: cartridge keyslots + rotation
sec "rdx rotation and the keyslots of a cartridge"
RX cfgsave '{"DOCK_BYID":"usb-FAKE_RDX_DOCK_0001-0:0"}' >/dev/null
fakedock insert k1 2000000000
sgdisk -Z -n1:0:+128M -t1:0700 -n2:0:0 -t2:8309 $DOCKDEV >/dev/null
head -c 4096 /dev/urandom > /tmp/rdxt-k1.key
cryptsetup luksFormat --type luks2 --batch-mode --label keys-1 --key-file /tmp/rdxt-k1.key $DOCKDEV-part2
printf '%s' "$PA" | cryptsetup luksAddKey --key-file /tmp/rdxt-k1.key $DOCKDEV-part2 -
KU=$(cryptsetup luksUUID $DOCKDEV-part2); mv /tmp/rdxt-k1.key $KS/keys/$KU.key; chmod 600 $KS/keys/$KU.key
CK=$(CLI rdx-new-id)
RX put "$(CLI rdx-model | jq -c --arg c "$CK" --arg u "$KU" --arg p "$PIDA" '{profiles, cartridges:(.cartridges|.cartridges[$c]={label:"keys-1",luks_uuid:$u,profile:$p})}')" >/dev/null
check "cart-verify: the profile passphrase opens slot 1"       "printf '%s\n' '$PA' | $K cart-verify --cartridge $CK | jq -e .ok && CLI rdx-cart-get $CK | jq -e '.verified>0'"
echo "nope" | $K cart-verify --cartridge $CK >/dev/null 2>&1; RC=$?
check "cart-verify: wrong passphrase -> exit 2"                "[ $RC = 2 ]"
check "an action for another cartridge id is refused"         "! printf '%s\n' '$PA' | $K cart-verify --cartridge $PIDB 2>/dev/null"
ROT=$($K rotate-start --profile $PIDA 2>/dev/null); PN=$(jq -r .passphrase <<<"$ROT")
RW=$(words_at "$PN" "$(jq -c .confirm <<<"$ROT")" | $K profile-confirm --token "$(jq -r .token <<<"$ROT")" 2>/dev/null)
check "rotation confirmed: generation 2, cartridge pending"    "jq -e '.generation==2 and .pending==[\"keys-1\"] and .window_until>0' <<<'$RW'"
check "new passphrase only in RAM, for the window"            "[ \"\$(cat /var/local/shive/rdx/rotation/$PIDA.pass)\" = '$PN' ] && [ \"\$(stat -c %a /var/local/shive/rdx/rotation/$PIDA.pass)\" = 600 ] && ! grep -rqF '$PN' /boot/config $KS 2>/dev/null"
check "window expiry queued with at"                          "grep -q 'now + 24 hours.*rotate-expire --profile $PIDA' /tmp/fakeat.log"
check "verifier now knows the new passphrase, not the old"    "printf '%s' '$PN' | $K profile-verify --profile $PIDA >/dev/null && ! printf '%s' '$PA' | $K profile-verify --profile $PIDA >/dev/null 2>&1"
CR=$($K cart-rotate --cartridge $CK 2>/dev/null)
check "cart-rotate: new passphrase in another slot"           "jq -e '.slot==2 and .generation==2' <<<'$CR' && CLI rdx-cart-get $CK | jq -e '.passphrase_slot==2 and .profile_generation==2'"
check "... it opens the cartridge typed, the old one doesn't" "printf '%s\n' '$PN' | cryptsetup open --test-passphrase --key-slot 2 $DOCKDEV-part2 && ! printf '%s\n' '$PA' | cryptsetup open --test-passphrase $DOCKDEV-part2 2>/dev/null"
check "... header backup renewed and its epoch recorded"      "[ -f $KS/headers/$CK.img ] && [ \"\$(CLI rdx-cart-get $CK | jq .header.epoch)\" = \"\$(cryptsetup luksDump $DOCKDEV-part2 | sed -n 's/^Epoch:[[:space:]]*//p')\" ]"
check "cart-rotate twice is refused"                          "! $K cart-rotate --cartridge $CK 2>/dev/null"
echo 0 > /var/local/shive/rdx/rotation/$PIDA.until
check "expired window: rotate-expire deletes the passphrase"  "$K rotate-expire --profile $PIDA | jq -e '.open==false' && [ ! -e /var/local/shive/rdx/rotation/$PIDA.pass ]"
echo "nope" | $K rotate-window --profile $PIDA >/dev/null 2>&1; RC=$?
check "reopening needs the current passphrase (wrong -> 2)"   "[ $RC = 2 ]"
check "reopening with it works"                               "printf '%s\n' '$PN' | $K rotate-window --profile $PIDA | jq -e '.window_until>0' && [ -f /var/local/shive/rdx/rotation/$PIDA.pass ]"
check "rotate-cancel closes the window"                       "$K rotate-cancel --profile $PIDA >/dev/null && [ ! -e /var/local/shive/rdx/rotation/$PIDA.pass ]"
echo "nope" | $K cart-reprofile --cartridge $CK --profile $PIDB >/dev/null 2>&1; RC=$?
check "reprofile: wrong target passphrase -> exit 2"           "[ $RC = 2 ] && CLI rdx-cart-get $CK | jq -e '.profile==\"$PIDA\"'"
check "reprofile to the second profile"                       "printf '%s\n' '$PB' | $K cart-reprofile --cartridge $CK --profile $PIDB >/dev/null && CLI rdx-cart-get $CK | jq -e '.profile==\"$PIDB\" and .profile_generation==1' && printf '%s' '$PB' | cryptsetup open --test-passphrase --key-slot \$(CLI rdx-cart-get $CK | jq .passphrase_slot) $DOCKDEV-part2"
check "profile-delete refused while a cartridge uses it"      "! $K profile-delete --profile $PIDB 2>/dev/null"
mv $KS/keys/$KU.key /tmp/rdxt-lost.key
check "keyfile lost: cart-keyfile restores it with the passphrase" "printf '%s\n' '$PB' | $K cart-keyfile --cartridge $CK >/dev/null && [ -f $KS/keys/$KU.key ] && cryptsetup open --test-passphrase --key-file $KS/keys/$KU.key $DOCKDEV-part2"
check "... the lost key file no longer opens the cartridge"   "! cryptsetup open --test-passphrase --key-file /tmp/rdxt-lost.key $DOCKDEV-part2 2>/dev/null && CLI rdx-cart-get $CK | jq -e '.keyfile_slot!=0'"
check "audit.log has the actions and no passphrase"           "grep -q ' cart-rotate cartridge=$CK' $KS/audit.log && grep -q ' cart-keyfile cartridge=$CK' $KS/audit.log && ! grep -qF -e '$PA' -e '$PN' -e '$PB' $KS/audit.log"
eject $DOCKDEV

sec "rdx key store move"
zfs create vault2
MV=$($K store-move --pool vault2 2>/dev/null)
check "store-move: files at the new place, checksums matched" "jq -e '.path==\"/mnt/vault2/shive-keystore\" and .old_snapshots==[]' <<<'$MV' && [ -f /mnt/vault2/shive-keystore/verifiers/$PIDA.luks ] && [ -f /mnt/vault2/shive-keystore/keys/$KU.key ]"
check "old dataset removed (no snapshots), cfg updated"       "! zfs list vault/shive-keystore 2>/dev/null && grep -qx \"KEYSTORE_DATASET='vault2/shive-keystore'\" $RDXCFG/rdx.cfg"
check "verifier still works after the move"                   "printf '%s' '$PN' | $K profile-verify --profile $PIDA | jq -e .ok"
zfs snapshot vault2/shive-keystore@other-tool
MV2=$($K store-move --pool vault 2>/dev/null)
check "moving away from a snapshotted store reports the snapshots" "jq -e '.old_snapshots==[\"vault2/shive-keystore@other-tool\"]' <<<'$MV2' && zfs list vault2/shive-keystore >/dev/null && [ ! -e /mnt/vault2/shive-keystore/keys ]"

# ================================================================ phase 3: setup wizard
I="$S/shive-rdx-init"
KS=/mnt/vault/shive-keystore
sec "rdx setup: dock registration and what is in the dock"
check "dock-list shows the dock with its udev serial"          "$I dock-list | jq -e '.devices|any(.byid==\"usb-FAKE_RDX_DOCK_0001-0:0\" and .serial==\"FAKE_RDX_DOCK_0001\" and .boot_device==false)'"
check "dock-register refuses a partition"                     "! $I dock-register --byid usb-FAKE_RDX_DOCK_0001-0:0-part2 2>/dev/null"
check "dock-register stores by-id name and serial"            "$I dock-register --byid usb-FAKE_RDX_DOCK_0001-0:0 >/dev/null && grep -qx \"DOCK_SERIAL='FAKE_RDX_DOCK_0001'\" $RDXCFG/rdx.cfg"
check "inspect: empty dock"                                   "$I inspect | jq -e '.present==false and (.reason|test(\"no cartridge\"))'"
fakedock insert n1 3000000000
check "inspect: blank cartridge (SMART via -d scsi)"          "$I inspect | jq -e '.content==\"empty\" and .capacity==3000000000 and .smart==\"OK\"'"
sgdisk -n1:0:+128M -t1:0700 $DOCKDEV >/dev/null; mkfs.exfat -L VENDOR $DOCKDEV-part1 >/dev/null
check "inspect: foreign content (vendor-formatted)"           "$I inspect | jq -e '.content==\"foreign\" and (.found|index(\"exfat\"))!=null'"
eject $DOCKDEV; fakedock insert k1
check "inspect: a registered cartridge is recognised"         "$I inspect | jq -e '.content==\"registered\" and .label==\"keys-1\" and .cartridge==\"$CK\"'"
eject $DOCKDEV; fakedock insert u1 3000000000
sgdisk -n1:0:+128M -n2:0:0 $DOCKDEV >/dev/null; head -c 64 /dev/urandom > /tmp/rdxt-u.key
cryptsetup luksFormat --type luks2 --batch-mode --label someone-else --key-file /tmp/rdxt-u.key $DOCKDEV-part2
check "inspect: an unknown LUKS container"                    "$I inspect | jq -e '.content==\"luks\" and .label==\"someone-else\"'"
eject $DOCKDEV

sec "rdx setup: refused before anything is touched"
fakedock insert n1
GPT0=$(fakedock media n1 | jq -c .gpt)
untouched() { [ "$(fakedock media n1 | jq -c .gpt)" = "$GPT0" ]; }
check "--confirm must repeat the label"                       "! printf '%s\n' '$PN' | $I cartridge --label photos-1 --confirm photos1 --profile $PIDA 2>/dev/null && untouched"
printf '%s\n' "wrong" | $I cartridge --label photos-1 --confirm photos-1 --profile $PIDA >/dev/null 2>&1; RC=$?
check "wrong passphrase -> exit 2, cartridge untouched"        "[ $RC = 2 ] && untouched"
check "invalid new share -> dry run fails, untouched"          "! printf '%s\n' '$PN' | $I cartridge --label photos-1 --confirm photos-1 --profile $PIDA --new-share 'bad name' --dataset tank/photos 2>/dev/null && untouched"
check "unknown existing share -> refused, untouched"           "! printf '%s\n' '$PN' | $I cartridge --label photos-1 --confirm photos-1 --profile $PIDA --share nosuch 2>/dev/null && untouched"
check "label of an active cartridge -> refused"               "! printf '%s\n' '$PB' | $I cartridge --label keys-1 --confirm keys-1 --profile $PIDB 2>/dev/null && untouched"
mkdir -p /mnt/addons/shive-rdx/leftover
check "altroot not empty -> refused"                          "! printf '%s\n' '$PN' | $I cartridge --label photos-1 --confirm photos-1 --profile $PIDA 2>/dev/null && untouched"
rm -rf /mnt/addons/shive-rdx
sed -i 's/^shareExport=.*/shareExport="e"/' /boot/config/shares/shive-keystore.cfg
check "key store red -> refused"                              "! printf '%s\n' '$PN' | $I cartridge --label photos-1 --confirm photos-1 --profile $PIDA 2>/dev/null && untouched"
sed -i 's/^shareExport=.*/shareExport="-"/' /boot/config/shares/shive-keystore.cfg
eject $DOCKDEV; fakedock insert k1
check "registered cartridge is never overwritten"             "printf '%s\n' '$PN' | $I cartridge --label other-1 --confirm other-1 --profile $PIDA 2>&1 | grep -q retire && cryptsetup isLuks $DOCKDEV-part2 && [ \"\$(cryptsetup luksUUID $DOCKDEV-part2)\" = $KU ]"
eject $DOCKDEV

sec "rdx setup: a new cartridge, end to end"
fakedock insert n1
rm -f /etc/zfs/compatibility.d/openzfs-2.1-linux
KEYS0=$(ls $KS/keys | wc -l)
OUT=$(printf '%s\n' "$PN" | $I cartridge --label photos-1 --confirm photos-1 --profile $PIDA --new-share photos --dataset tank/photos 2>/dev/null)
N1=$(jq -r .id <<<"$OUT"); U1=$(jq -r .luks_uuid <<<"$OUT")
check "setup succeeded, cartridge registered with its share"   "[[ '$N1' =~ ^[0-9a-f]{6}$ ]] && jq -e '.cartridges[\"$N1\"].luks_uuid==\"$U1\" and .cartridges[\"$N1\"].profile==\"$PIDA\" and .cartridges[\"$N1\"].profile_generation==2 and .cartridges[\"$N1\"].passphrase_slot==1 and .shares.photos.cartridges==[\"$N1\"]' $RDXCFG/cartridges.json"
check "GPT layout: RDX-INFO (exFAT) + shive-rdx (LUKS, label)"  "[ \"\$(blkid -s PARTLABEL -o value $DOCKDEV-part1)\" = RDX-INFO ] && [ \"\$(blkid -s LABEL -o value $DOCKDEV-part1)\" = RDX-INFO ] && [ \"\$(blkid -s PARTLABEL -o value $DOCKDEV-part2)\" = shive-rdx ] && [ \"\$(blkid -s LABEL -o value $DOCKDEV-part2)\" = photos-1 ]"
check "keyslots: 0 = key file (in the store), 1 = passphrase"  "[ \"\$(cryptsetup luksDump $DOCKDEV-part2 | sed -n 's/^  \([0-9]*\): luks2$/\1/p' | tr '\n' ' ')\" = '0 1 ' ] && cryptsetup open --test-passphrase --key-slot 0 --key-file $KS/keys/$U1.key $DOCKDEV-part2 && printf '%s\n' '$PN' | cryptsetup open --test-passphrase --key-slot 1 $DOCKDEV-part2"
check "key file 0600, exactly one new one"                    "[ \"\$(stat -c %a $KS/keys/$U1.key)\" = 600 ] && [ \"\$(ls $KS/keys | wc -l)\" = $((KEYS0 + 1)) ] && [ \"\$(stat -c %s $KS/keys/$U1.key)\" = 4096 ]"
check "concept KDF on both slots"                             "[ \"\$(cryptsetup luksDump $DOCKDEV-part2 | grep -c 'Memory:     1048576')\" = 2 ]"
check "header backup in the store, epoch recorded"            "[ -f $KS/headers/$N1.img ] && [ \"\$(jq .cartridges[\\\"$N1\\\"].header.epoch $RDXCFG/cartridges.json)\" = \"\$(cryptsetup luksDump $DOCKDEV-part2 | sed -n 's/^Epoch:[[:space:]]*//p')\" ]"
check "left closed: pool exported, mapping gone"              "! zpool list rdx-$N1 2>/dev/null && [ ! -e /dev/mapper/rdx-$N1 ]"
check "missing compatibility file was installed from Shive"   "cmp -s /etc/zfs/compatibility.d/openzfs-2.1-linux $SRC/include/zfs-compat/openzfs-2.1-linux"
mkdir -p /tmp/rdxt/info; mount -t exfat $DOCKDEV-part1 /tmp/rdxt/info
check "RECOVERY.txt: label, pool, location, live-stick steps"  "grep -q 'Label:          photos-1' /tmp/rdxt/info/RECOVERY.txt && grep -q \"zpool import -d /dev/mapper -o readonly=on -R /mnt/rdx rdx-$N1\" /tmp/rdxt/info/RECOVERY.txt && grep -q 'Password manager > Shive RDX - Default' /tmp/rdxt/info/RECOVERY.txt"
check "cartridge.json on the info partition"                  "jq -e '.id==\"$N1\" and .luks_uuid==\"$U1\" and .shares==[\"photos\"] and .profile.name==\"Default\"' /tmp/rdxt/info/cartridge.json"
check "no secret on the info partition"                       "! grep -rqF -e '$PN' -e '$PA' /tmp/rdxt/info && ! grep -rq \"\$(head -c 16 $KS/keys/$U1.key | od -An -tx1 | tr -d ' \n')\" /tmp/rdxt/info"
umount /tmp/rdxt/info
cryptsetup open --key-file $KS/keys/$U1.key $DOCKDEV-part2 rdx-$N1; zpool import -d /dev/mapper -R /mnt/addons/shive-rdx rdx-$N1
check "pool: concept properties, dataset per share"           "zpool get -H -o value compatibility,cachefile rdx-$N1 | tr '\n' ' ' | grep -qx 'openzfs-2.1-linux none ' && [ \"\$(zfs get -H -o value mountpoint rdx-$N1/photos)\" = /mnt/addons/shive-rdx/photos ] && [ \"\$(zfs get -H -o value compression rdx-$N1)\" = zstd ]"
zpool export rdx-$N1; cryptsetup close rdx-$N1
check "audit.log: start and success, no state file left"      "grep -q \"cart-init-start cartridge=$N1 label=photos-1 content=foreign\" $KS/audit.log && grep -q \"cart-init cartridge=$N1\" $KS/audit.log && [ ! -e /var/local/shive/rdx/init.json ]"
check "inspect now says registered"                           "$I inspect | jq -e '.content==\"registered\" and .cartridge==\"$N1\"'"
eject $DOCKDEV
fakedock insert n2 3000000000
OUT2=$(printf '%s\n' "$PN" | $I cartridge --label photos-2 --confirm photos-2 --profile $PIDA --share photos 2>/dev/null); N2=$(jq -r .id <<<"$OUT2")
check "second cartridge joins the existing set"               "jq -e '.shares.photos.cartridges==[\"$N1\",\"$N2\"]' $RDXCFG/cartridges.json"
eject $DOCKDEV

sec "rdx setup: a failure in any phase rolls everything back"
inject() {  # inject <media> <phase-expected> <how> [extra init args]
  local m="$1" want="$2" how="$3" cnt keys hdr out; shift 3
  fakedock insert "$m" 3000000000
  cnt=$(jq '.cartridges|length' $RDXCFG/cartridges.json); keys=$(ls $KS/keys | wc -l); hdr=$(ls $KS/headers | wc -l)
  case "$how" in
    media:*) fakedock set "$m" "fail={\"${how#media:}\":1}";;
    zpool) echo create > /tmp/fakezpool.fail;; zfs) echo create > /tmp/fakezfs.fail;;
    # the precheck must see the real model; only the final write may fail: right after the
    # export, the fake zpool swaps cartridges.json for a directory
    register) printf 'mv %s/cartridges.json /tmp/rdxt-carts.json && mkdir %s/cartridges.json\n' "$RDXCFG" "$RDXCFG" > /tmp/fakezpool.after-export;;
  esac
  out=$(printf '%s\n' "$PN" | $I cartridge --label "fail-$m" --confirm "fail-$m" --profile $PIDA "$@" 2>&1); local rc=$?
  rm -f /tmp/fakezpool.fail /tmp/fakezfs.fail /tmp/fakezpool.after-export; fakedock set "$m" 'fail={}'
  [ "$how" = register ] && { rmdir $RDXCFG/cartridges.json; mv /tmp/rdxt-carts.json $RDXCFG/cartridges.json; }
  [ $rc != 0 ] || { echo "    no failure for $how"; return 1; }
  [ "$(jq -r .failed_in /var/local/shive/rdx/init.json)" = "$want" ] || { echo "    failed in $(jq -r .failed_in /var/local/shive/rdx/init.json), expected $want: $out"; return 1; }
  [ "$(jq '.cartridges|length' $RDXCFG/cartridges.json)" = "$cnt" ] || { echo "    a cartridge was registered"; return 1; }
  [ "$(ls $KS/keys | wc -l)" = "$keys" ] && [ "$(ls $KS/headers | wc -l)" = "$hdr" ] || { echo "    key file or header backup left behind"; return 1; }
  [ "$(fakedock media "$m" | jq -c .gpt)" = null ] || { echo "    partition table not wiped"; return 1; }
  compgen -G '/dev/mapper/rdx-*' >/dev/null && { echo "    mapping left open"; return 1; }
  zpool list -H -o name 2>/dev/null | grep '^rdx-' >/dev/null && { echo "    pool left imported"; return 1; }
  grep -q "cart-init-failed cartridge=.* phase=$want" $KS/audit.log || { echo "    no audit line"; return 1; }
  eject $DOCKDEV
}
check "failure in PARTITION (sgdisk) rolls back"              "inject f1 PARTITION media:sgdisk"
check "failure in INFO_FS (mkfs.exfat) rolls back"            "inject f2 INFO_FS media:mkfs"
check "failure in LUKS (luksFormat) rolls back"               "inject f3 LUKS media:luksFormat"
check "failure in PASSPHRASE (luksAddKey) rolls back"         "inject f4 PASSPHRASE media:luksAddKey"
check "failure in OPEN rolls back (key file removed)"         "inject f5 OPEN media:open"
check "failure in POOL (zpool create) rolls back"             "inject f6 POOL zpool"
check "failure in DATASETS (zfs create) rolls back"           "inject f7 DATASETS zfs --share photos"
check "failure in RECOVERY (mount) rolls back"                "inject f8 RECOVERY media:mount"
check "failure in REGISTER (flash write) wipes it again"      "inject f9 REGISTER register --share photos"

sec "rdx retire"
R="$S/shive-rdx-retire"
check "wrong confirmation -> refused"                         "! $R --cartridge $N1 --confirm photos 2>/dev/null"
check "retire photos-1: leaves the set, keys deleted"         "$R --cartridge $N1 --confirm photos-1 >/dev/null && jq -e '.cartridges[\"$N1\"].state==\"retired\" and .shares.photos.cartridges==[\"$N2\"]' $RDXCFG/cartridges.json && [ ! -e $KS/keys/$U1.key ] && [ ! -e $KS/headers/$N1.img ]"
check "the last cartridge of a share cannot be retired"      "! $R --cartridge $N2 --confirm photos-2 2>/dev/null && jq -e '.cartridges[\"$N2\"].state==\"active\"' $RDXCFG/cartridges.json"
fakedock insert n1
check "inspect shows a retired cartridge as retired"        "$I inspect | jq -e '.content==\"registered\" and .state==\"retired\"'"
check "...and its label can be used again"                   "printf '%s\n' '$PN' | $I cartridge --label photos-1 --confirm photos-1 --profile $PIDA --share photos 2>/dev/null | jq -e '.label==\"photos-1\"'"
N3=$(jq -r --arg u "$(cryptsetup luksUUID $DOCKDEV-part2)" '.cartridges|to_entries[]|select(.value.luks_uuid==$u)|.key' $RDXCFG/cartridges.json)
check "retire --wipe erases the inserted cartridge"           "$R --cartridge $N3 --confirm photos-1 --wipe >/dev/null && [ \"\$(fakedock media n1 | jq -c .gpt)\" = null ] && $I inspect | jq -e '.content==\"empty\"'"
eject $DOCKDEV

# ================================================================ phase 4: backup run
RUNR="$S/shive-rdx-run"
summ() { jq -r "$1" /var/local/shive/rdx/runs/$N2.json; }
own_snaps() { zfs list -H -t snapshot -o name tank/photos | grep -c "@shive-$N2-" || true; }
in_dock() { [ "$(fakedock state | jq -r .media)" = "$1" ]; }
# cart_ls <media> <cid> <share>: file list (relative) of a share on a cartridge, then eject again
cart_ls() {
  fakedock insert "$1" >/dev/null 2>&1 || true
  local u; u=$(cryptsetup luksUUID $DOCKDEV-part2)
  cryptsetup open --key-file $KS/keys/$u.key $DOCKDEV-part2 chk && zpool import -d /dev/mapper -o readonly=on -R /tmp/rdxt/chk "rdx-$2" >/dev/null
  (cd "/tmp/rdxt/chk/$3" 2>/dev/null && find . -type f ! -path './.zfs/*' | sort)
  zpool export "rdx-$2"; cryptsetup close chk; eject $DOCKDEV
}
cart_snaps() {  # cart_snaps <media> <cid> <share> -> number of snapshots of that share on the cartridge
  fakedock insert "$1" >/dev/null 2>&1 || true
  local u n; u=$(cryptsetup luksUUID $DOCKDEV-part2)
  cryptsetup open --key-file $KS/keys/$u.key $DOCKDEV-part2 chk && zpool import -d /dev/mapper -o readonly=on -R /tmp/rdxt/chk "rdx-$2" >/dev/null
  n=$(zfs list -H -t snapshot -o name -d 1 "rdx-$2/$3" | wc -l)
  zpool export "rdx-$2"; cryptsetup close chk; eject $DOCKDEV; echo "$n"
}
mkdir -p /tmp/rdxt
P=/mnt/tank/photos
for y in 2023 2024 2025; do mkdir -p $P/$y; for i in $(seq 1 10); do head -c 1000 /dev/urandom > $P/$y/img$i.jpg; done; done
echo readme > $P/README.txt
zfs snapshot tank/photos@shive-abcdef-01112026-0300

sec "rdx backup run: a normal run"
: > /tmp/notify.log
fakedock insert n2
$RUNR >/dev/null 2>&1; RC=$?
check "run ok: exit 0, ejected"                                "[ $RC = 0 ] && [ \"\$(summ .status)\" = ok ] && in_dock null"
check "no Docker-aware schedule: an own fresh snapshot, not the old Shive one" "[[ \"\$(summ .shares.photos.source)\" == tank/photos@shive-$N2-* ]] && [ \"\$(summ .shares.photos.source_mode)\" = fresh ] && [ \"\$(summ .shares.photos.own_snapshot)\" = true ] && [ \"\$(summ .shares.photos.consistent)\" = true ]"
check "the source hold is released, the own snapshot removed"   "[ -z \"\$(zfs holds -H tank/photos@shive-abcdef-01112026-0300)\" ] && [ \"\$(zfs list -H -t snapshot -o name tank/photos | grep -c '@shive-'$N2)\" = 0 ]"
check "notification: done, amount, fill level"                 "grep -q 'RDX photos-2: backup done' /tmp/notify.log && grep -q 'written\.' /tmp/notify.log && grep -q 'Duration: under 1 min' /tmp/notify.log"
check "cartridge holds exactly the snapshot's files"           "[ \"\$(cart_ls n2 $N2 photos)\" = \"\$(cd $P/.zfs/snapshot/shive-abcdef-01112026-0300 && find . -type f | sort)\" ]"
check "cartridge record: totals, last success, usage"          "jq -e '.cartridges[\"$N2\"]|.shares.photos.files==31 and .shares.photos.bytes>30000 and .last_success>0 and .runs==1 and .used>0 and .free>0' $RDXCFG/cartridges.json"
check "nothing left open, button unlocked"                     "! zpool list -H -o name | grep -q rdx- && ! ls /dev/mapper | grep -q rdx- && [ \"\$(fakedock state | jq -r .locked)\" = false ]"
check "a log file per run"                                    "ls /var/log/shive/rdx/$N2-*.log >/dev/null"

sec "rdx backup run: current + exactly one previous snapshot"
mkdir -p $P/2026; head -c 2000 /dev/urandom > $P/2026/new.jpg
zfs snapshot tank/photos@shive-abcdef-02112026-0300
fakedock insert n2; $RUNR >/dev/null 2>&1
check "second run: two snapshots on the cartridge"             "[ \"\$(cart_snaps n2 $N2 photos)\" = 2 ]"
echo more > $P/2026/more.txt; zfs snapshot tank/photos@shive-abcdef-03112026-0300
fakedock insert n2; $RUNR >/dev/null 2>&1
check "third run: still two - the oldest went, not the previous" "[ \"\$(cart_snaps n2 $N2 photos)\" = 2 ]"

sec "rdx backup run: the brake (ransomware, release, empty mount)"
for y in 2023 2024; do for i in $(seq 1 10); do head -c 900 /dev/urandom > $P/$y/img$i.jpg; done; done   # 20 of 33 files "encrypted"
zfs snapshot tank/photos@shive-abcdef-04112026-0300
BEFORE=$(cart_ls n2 $N2 photos | md5sum)
: > /tmp/notify.log
fakedock insert n2; $RUNR >/dev/null 2>&1; RC=$?
check "mass change -> brake: exit 3, cartridge stays in the drive" "[ $RC = 3 ] && [ \"\$(summ .status)\" = brake ] && in_dock n2"
check "brake alert names the reason and the directories"       "grep -q 'alert' /tmp/notify.log && grep -q 'BRAKE' /tmp/notify.log && grep -q 'changed data' /tmp/notify.log && grep -qE '(2023|2024) \(' /tmp/notify.log"
check "nothing was written, left exported and closed"          "! zpool list rdx-$N2 2>/dev/null && [ ! -e /dev/mapper/rdx-$N2 ] && [ \"\$(cart_ls n2 $N2 photos | md5sum)\" = \"$BEFORE\" ]"
check "release once: next run passes and ejects"               "$RUNR release --cartridge $N2 --share photos >/dev/null && fakedock insert n2 && $RUNR >/dev/null 2>&1; [ \"\$(summ .status)\" = warning ] && in_dock null && [ ! -e /var/local/shive/rdx/release/$N2/photos ]"
for i in $(seq 1 10); do head -c 800 /dev/urandom > $P/2025/img$i.jpg; done; echo 1 > $P/x1; echo 1 > $P/x2
zfs snapshot tank/photos@shive-abcdef-05112026-0300
fakedock insert n2; $RUNR >/dev/null 2>&1
check "the release is used up: the next mass change brakes"    "[ \"\$(summ .status)\" = brake ]"
eject $DOCKDEV 2>/dev/null
A POST "op=rdx_cart_rename&cartridge=$N2&label=photos-two" >/dev/null
check "renamed in Shive: the label on the cartridge is still the old one" "fakedock insert n2 && [ \"\$(blkid -s LABEL -o value $DOCKDEV-part2)\" = photos-2 ]"
eject $DOCKDEV 2>/dev/null; fakedock insert n2; $RUNR >/dev/null 2>&1
check "next insertion writes the new label and renews the header backup" "[ \"\$(blkid -s LABEL -o value $DOCKDEV-part2)\" = photos-two ] && grep -q photos-two $KS/headers/$N2.img && [ \"\$(CLI rdx-model | jq -r --arg c $N2 '.cartridges.cartridges[\$c].header.epoch')\" = \"\$(cryptsetup luksDump $DOCKDEV-part2 | sed -n 's/^Epoch:[[:space:]]*//p')\" ]"
eject $DOCKDEV 2>/dev/null
A POST "op=rdx_cart_rename&cartridge=$N2&label=photos-2" >/dev/null
eject $DOCKDEV 2>/dev/null
RX put "$(CLI rdx-model | jq -c '{profiles, cartridges:(.cartridges|.shares.photos.brake.change_action="warn")}')" >/dev/null
mkdir -p /mnt/disk1/Media; for i in $(seq 1 20); do echo "m$i" > "/mnt/disk1/Media/m$i.txt"; done
RX put "$(CLI rdx-model | jq -c --arg c "$N2" '{profiles, cartridges:(.cartridges|.shares.media={source:{type:"path",path:"/mnt/disk1/Media"},cartridges:[$c]})}')" >/dev/null
: > /tmp/notify.log
fakedock insert n2; $RUNR >/dev/null 2>&1
check "non-ZFS share: copied live, flagged in the notification" "[ \"\$(summ .shares.media.consistent)\" = false ] && [ \"\$(summ .shares.media.status)\" = ok ] && grep -q 'live share without a snapshot' /tmp/notify.log"
check "quiet live share: one pass, settled"                    "[ \"\$(summ .shares.media.passes)\" = 1 ] && [ \"\$(summ .shares.media.settled)\" = true ] && grep -q 'nothing changed at the end' /tmp/notify.log"
check "warn-only brake: change reported, run still ok"        "[ \"\$(summ .status)\" = warning ] && [ \"\$(summ .shares.photos.status)\" = ok ] && in_dock null"
cp -a /mnt/disk1/Media /tmp/rdxt/media.bak
find /mnt/disk1/Media -type f -delete
fakedock insert n2; $RUNR >/dev/null 2>&1; RC=$?
check "empty source (failed mount) -> brake for that share"    "[ $RC = 3 ] && [ \"\$(summ .shares.media.status)\" = brake ] && [ \"\$(summ .shares.media.brake.deleted_pct)\" = 100 ]"
check "...while the other share of the cartridge still ran"    "[ \"\$(summ .shares.photos.status)\" = ok ]"
cp -a /tmp/rdxt/media.bak/. /mnt/disk1/Media/      # same content and mtimes: nothing to copy again
eject $DOCKDEV

sec "rdx backup run: a live share is copied in passes until it settles (max LIVE_MAX_PASSES)"
check "LIVE_MAX_PASSES: 1-10, default 5"                       "CLI rdx-config | jq -e '.LIVE_MAX_PASSES==\"5\"' && RX cfgsave '{\"LIVE_MAX_PASSES\":\"0\"}' | jq -e 'length==1' && RX cfgsave '{\"LIVE_MAX_PASSES\":\"11\"}' | jq -e 'length==1'"
echo first > /mnt/disk1/Media/a-first.txt; head -c 2000000 /dev/urandom > /mnt/disk1/Media/big.bin
wait_phase() { local i; for i in $(seq 1 300); do grep -q "\"sync $1\"" /var/local/shive/rdx/run/active.json 2>/dev/null && return 0; sleep 0.05; done; return 1; }
( wait_phase media && sleep 0.5 && echo "changed while copying" >> /mnt/disk1/Media/a-first.txt ) & W=$!
fakedock insert n2; SHIVE_RDX_RSYNC_OPTS="--bwlimit=1000" $RUNR >/dev/null 2>&1; wait $W
check "change during the first pass: second pass, then settled" "[ \"\$(summ .shares.media.passes)\" = 2 ] && [ \"\$(summ .shares.media.settled)\" = true ] && [ \"\$(summ .shares.media.status)\" = ok ] && in_dock null"
cart_grep() {  # cart_grep <media> <cid> <file> <text>: is <text> in <file> on the cartridge?
  fakedock insert "$1" >/dev/null 2>&1 || true
  local u r; u=$(cryptsetup luksUUID $DOCKDEV-part2)
  cryptsetup open --key-file $KS/keys/$u.key $DOCKDEV-part2 chk && zpool import -d /dev/mapper -o readonly=on -R /tmp/rdxt/chk "rdx-$2" >/dev/null
  grep -q "$4" "/tmp/rdxt/chk/$3"; r=$?
  zpool export "rdx-$2"; cryptsetup close chk; eject $DOCKDEV; return $r
}
check "...the cartridge has the changed file"                  "cart_grep n2 $N2 media/a-first.txt 'changed while copying'"
# a growing file (download, log): rsync's quick check compares size and whole-second mtimes
( while [ ! -e /tmp/rdxt/stop-writer ]; do echo "$RANDOM" >> /mnt/disk1/Media/hot.txt; sleep 0.005; done ) & W=$!
: > /tmp/notify.log
fakedock insert n2; SHIVE_RDX_RSYNC_OPTS="--bwlimit=1000" $RUNR >/dev/null 2>&1; touch /tmp/rdxt/stop-writer; wait $W; rm -f /tmp/rdxt/stop-writer
check "always changing: stops after 5 passes, says so"         "[ \"\$(summ .shares.media.passes)\" = 5 ] && [ \"\$(summ .shares.media.settled)\" = false ] && grep -q 'still changing after 5 passes' /tmp/notify.log && [ \"\$(summ .shares.media.status)\" = ok ]"
head -c 2000000 /dev/urandom > /mnt/disk1/Media/big2.bin   # new file: slow first pass, no brake
SNM=$(cart_snaps n2 $N2 media)
( wait_phase media && sleep 0.3 && find /mnt/disk1/Media -name 'm*.txt' -delete ) & W=$!
fakedock insert n2; SHIVE_RDX_RSYNC_OPTS="--bwlimit=1000" $RUNR >/dev/null 2>&1; RC=$?; wait $W
check "mass deletion during the run: brake in pass 2"          "[ $RC = 3 ] && [ \"\$(summ .shares.media.status)\" = brake ] && jq -e '.messages|any(.text|test(\"BRAKE in pass 2\"))' /var/local/shive/rdx/runs/$N2.json && in_dock n2"
check "...no new snapshot for that share"                      "[ \"\$(cart_snaps n2 $N2 media)\" = $SNM ]"
find /mnt/disk1/Media -name 'hot.txt' -delete
cp -a /tmp/rdxt/media.bak/. /mnt/disk1/Media/
fakedock insert n2; $RUNR >/dev/null 2>&1

sec "rdx backup run: no snapshot, space, refusals"
zfs create tank/docs; echo doc > /mnt/tank/docs/a.txt
RX put "$(CLI rdx-model | jq -c --arg c "$N2" '{profiles, cartridges:(.cartridges|.shares.docs={source:{type:"zfs",dataset:"tank/docs"},cartridges:[$c]})}')" >/dev/null
fakedock insert n2; $RUNR >/dev/null 2>&1
check "no Shive snapshot on the source: own one, removed after" "[ \"\$(summ .shares.docs.own_snapshot)\" = true ] && [ \"\$(summ .shares.docs.status)\" = ok ] && [ -z \"\$(zfs list -H -t snapshot -o name tank/docs)\" ]"
sec "rdx backup run: which snapshot a source is read from"
snap_age() { python3 -c "import json,sys,time; s=json.load(open('/tmp/fakezfs.json')); s['ds'][sys.argv[1]]['snaps'][sys.argv[2]]=int(time.time())-int(sys.argv[3]); json.dump(s,open('/tmp/fakezfs.json','w'))" "$@"; }
run_n2() { eject $DOCKDEV 2>/dev/null; fakedock insert n2; $RUNR >/dev/null 2>&1; RC=$?; }
check "the CLI: a dataset no schedule covers -> fresh"          "[ \"\$(CLI rdx-source-mode tank/docs | jq -r .mode)\" = fresh ]"
IDK=$(php_save '["name"=>"Docs docker","datasets"=>["tank/docs"],"recursive"=>false,"docker_aware"=>true,"frequency"=>"daily"]')
IDP=$(php_save '["name"=>"Docs plain","datasets"=>["tank/docs"],"recursive"=>false,"docker_aware"=>false,"frequency"=>"daily"]')
check "the CLI: an enabled Docker-aware schedule covers it -> its prefix; a plain schedule does not" "CLI rdx-source-mode tank/docs | jq -e --arg p shive-$IDK- '.mode==\"schedule\" and .prefixes==[\$p] and .schedules==[\"Docs docker\"] and .interval==86400'"
check "the candidates name the Docker-aware dataset"            "A GET 'op=rdx_share_candidates' | jq -e '.docker[\"tank/docs\"]==\"Docs docker\"'"
check "the share list says which snapshot each share reads"     "A GET 'op=rdx' | jq -e '[.shares[]|select(.key==\"docs\")][0].mode.mode==\"schedule\" and [.shares[]|select(.key==\"photos\")][0].mode.mode==\"fresh\"'"
zfs snapshot tank/docs@shive-$N2-01012020-0000; zfs hold shive-rdx-$N2 tank/docs@shive-$N2-01012020-0000
: > /tmp/notify.log; run_n2
check "Docker-aware, no schedule snapshot yet: error, nothing backed up, the stale own snapshot is NOT used" "[ \"\$(summ .shares.docs.status)\" = error ] && jq -e '.messages|any(.text|test(\"no snapshot yet\"))' /var/local/shive/rdx/runs/$N2.json && in_dock n2"
check "...and that stale own snapshot of a dead run was swept"  "[ \"\$(zfs list -H -t snapshot -o name tank/docs | grep -c '@shive-'$N2)\" = 0 ]"
zfs snapshot tank/docs@shive-$IDK-28112026-0300; snap_age tank/docs shive-$IDK-28112026-0300 3600
zfs snapshot tank/docs@shive-$N2-02022020-0000; zfs hold shive-rdx-$N2 tank/docs@shive-$N2-02022020-0000
run_n2
check "Docker-aware: the schedule's snapshot is read, a newer-named own one is ignored" "[ \"\$(summ .shares.docs.source)\" = tank/docs@shive-$IDK-28112026-0300 ] && [ \"\$(summ .shares.docs.source_mode)\" = schedule ] && [ \"\$(summ .shares.docs.status)\" = ok ]"
check "...no age warning for a fresh snapshot; hold released, snapshot kept" "! jq -e '.messages|any(.text|test(\"days .* old\"))' /var/local/shive/rdx/runs/$N2.json && [ -z \"\$(zfs holds -H tank/docs@shive-$IDK-28112026-0300)\" ] && zfs list tank/docs@shive-$IDK-28112026-0300 >/dev/null"
snap_age tank/docs shive-$IDK-28112026-0300 $((5*86400))
run_n2
check "Docker-aware: a snapshot older than twice the interval -> warning with its age, still backed up" "[ \"\$(summ .shares.docs.status)\" = ok ] && jq -e '.messages|any(.level==\"warning\" and (.text|test(\"Docker-aware schedule .Docs docker. is 5 days\")))' /var/local/shive/rdx/runs/$N2.json"
php -r "require '$SRC/include/config.php'; shive_schedule_delete('$IDK'); shive_schedule_delete('$IDP');" >/dev/null 2>&1
zfs destroy tank/docs@shive-$IDK-28112026-0300; eject $DOCKDEV 2>/dev/null
fakedock set n2 pool_extra_used=2700000000
fakedock insert n2; $RUNR >/dev/null 2>&1; RC=$?
check "not enough space -> exit 3, stays in the drive"         "[ $RC = 3 ] && [ \"\$(summ .status)\" = nospace ] && in_dock n2 && jq -e '.messages|any(.text|test(\"set needs another cartridge\"))' /var/local/shive/rdx/runs/$N2.json"
fakedock set n2 pool_extra_used=0; eject $DOCKDEV
RUNS0=$(jq ".cartridges[\"$N2\"].runs" $RDXCFG/cartridges.json)
sed -i 's/^mdState=.*/mdState="STOPPED"/' /var/local/emhttp/var.ini; : > /tmp/notify.log
fakedock insert n2; $RUNR >/dev/null 2>&1
check "array stopped: notified and ejected, nothing opened"   "in_dock null && grep -q 'array stopped' /tmp/notify.log && [ \"\$(jq '.cartridges[\"$N2\"].runs' $RDXCFG/cartridges.json)\" = $RUNS0 ]"
sed -i 's/^mdState=.*/mdState="STARTED"/' /var/local/emhttp/var.ini; : > /tmp/notify.log
fakedock insert z9 3000000000; $RUNR >/dev/null 2>&1
check "unknown cartridge: 'set it up', stays in the drive"     "in_dock z9 && grep -q 'new cartridge' /tmp/notify.log"
eject $DOCKDEV
sed -i 's/^shareExport=.*/shareExport="e"/' /boot/config/shares/shive-keystore.cfg; : > /tmp/notify.log
fakedock insert n2; $RUNR >/dev/null 2>&1; RC=$?
check "key store red: alert, nothing opened, stays"            "[ $RC = 1 ] && in_dock n2 && grep -q 'key store not usable' /tmp/notify.log && [ ! -e /dev/mapper/rdx-$N2 ]"
sed -i 's/^shareExport=.*/shareExport="-"/' /boot/config/shares/shive-keystore.cfg
U2=$(CLI rdx-cart-get $N2 | jq -r .luks_uuid); mv $KS/keys/$U2.key /tmp/rdxt-k2.key
$RUNR >/dev/null 2>&1; RC=$?
check "key file missing: alert, stays"                         "[ $RC = 1 ] && in_dock n2 && jq -e '.messages|any(.text|test(\"key file\"))' /var/local/shive/rdx/runs/$N2.json"
mv /tmp/rdxt-k2.key $KS/keys/$U2.key
exec 7>/var/local/shive/rdx/dock.lock; flock -n 7
$RUNR >/dev/null 2>&1; RC=$?; exec 7>&-
check "dock busy (another action): exit 75, nothing done"      "[ $RC = 75 ] && in_dock n2"
eject $DOCKDEV

sec "rdx backup run: interrupted, crashed, recovered"
head -c 3000000 /dev/urandom > $P/2026/big.bin; zfs snapshot tank/photos@shive-abcdef-06112026-0300
SN_BEFORE=$(cart_snaps n2 $N2 photos)
fakedock insert n2
SHIVE_RDX_RSYNC_OPTS="--bwlimit=100" $RUNR >/dev/null 2>&1 & RP=$!
for i in $(seq 1 100); do grep -q '"sync photos"' /var/local/shive/rdx/run/active.json 2>/dev/null && break; sleep 0.2; done
sleep 1; kill -TERM $RP; wait $RP; RC=$?
check "SIGTERM mid-copy: interrupted, stays in the drive"      "[ \"\$(summ .status)\" = interrupted ] && in_dock n2 && [ $RC = 1 ]"
check "...exported, closed, hold released, no half snapshot"   "! zpool list rdx-$N2 2>/dev/null && [ ! -e /dev/mapper/rdx-$N2 ] && [ \"\$(own_snaps)\" = 0 ] && ! pgrep -f 'rsync.*shive-rdx' >/dev/null && [ \"\$(cart_snaps n2 $N2 photos)\" = $SN_BEFORE ]"
fakedock insert n2
SHIVE_RDX_RSYNC_OPTS="--bwlimit=100" $RUNR >/dev/null 2>&1 & RP=$!
for i in $(seq 1 100); do grep -q '"sync photos"' /var/local/shive/rdx/run/active.json 2>/dev/null && break; sleep 0.2; done
sleep 1; kill -9 $RP; wait $RP 2>/dev/null
check "kill -9 leaves the cartridge open (what recover is for)" "zpool list rdx-$N2 >/dev/null && [ \"\$(own_snaps)\" = 1 ] && zfs holds -H \"\$(zfs list -H -t snapshot -o name tank/photos | grep @shive-$N2-)\" | grep -F shive-rdx-$N2 >/dev/null"
$RUNR recover >/dev/null 2>&1
check "recover: rsync stopped, hold released, exported, closed" "! pgrep -f 'rsync.*shive-rdx' >/dev/null && [ \"\$(own_snaps)\" = 0 ] && ! zpool list rdx-$N2 2>/dev/null && [ ! -e /dev/mapper/rdx-$N2 ] && [ \"\$(fakedock state | jq -r .locked)\" = false ]"
$RUNR >/dev/null 2>&1
check "the next run completes normally"                        "[ \"\$(summ .status)\" != error ] && [ \"\$(summ .status)\" != interrupted ] && in_dock null && [ \"\$(cart_snaps n2 $N2 photos)\" = 2 ]"

sec "rdx backup run: an own snapshot a replication stream carries along"
zfs create tank/rdxrep; zfs create vault/rep; echo a > /mnt/tank/rdxrep/a.txt
IDX=$(php_save '["name"=>"Rep","datasets"=>["tank/rdxrep"],"recursive"=>false,"local_target"=>["enabled"=>true,"dataset"=>"vault/rep"]]')
$S/shive-run $IDX >/dev/null 2>&1
zfs snapshot "tank/rdxrep@shive-$N2-01012026-0000"; sleep 1
$S/shive-run $IDX >/dev/null 2>&1
check "the -I stream brought it, shive-send removed it on the target; the source keeps its own" "[ \"\$(zfs list -H -t snapshot -o name vault/rep/rdxrep | grep -c \"@shive-$IDX-\")\" -ge 1 ] && ! zfs list -H -t snapshot -o name vault/rep/rdxrep | grep -q \"@shive-$N2-\" && zfs list tank/rdxrep@shive-$N2-01012026-0000 >/dev/null && grep -q 'an RDX snapshot the stream carried along' /var/log/shive/$IDX/*.log"
php -r "require '$SRC/include/config.php'; shive_schedule_delete('$IDX');" >/dev/null 2>&1; zfs destroy -r tank/rdxrep; zfs destroy -r vault/rep

sec "rdx backup run: busy pool, marker, array stop"
# slow_run: start a run that is still copying (rsync throttled) and wait until it is; sets RP
slow_run() {
  head -c 3000000 /dev/urandom > $P/2026/slow-$1.bin
  fakedock insert n2
  SHIVE_RDX_WATCH_SEC=1 SHIVE_RDX_RSYNC_OPTS="--bwlimit=100" $RUNR >/dev/null 2>&1 & RP=$!
  for i in $(seq 1 100); do grep -q '"sync photos"' /var/local/shive/rdx/run/active.json 2>/dev/null && break; sleep 0.2; done
  sleep 1
}
ACTJ=/var/local/shive/rdx/run/active.json
slow_run p
A GET 'op=progress' > /tmp/rdxt-prog.json
check "progress while copying: share, step, percentage, bytes" "jq -e '.jobs[0].kind==\"rdx\" and .jobs[0].id==\"$N2\" and (.jobs[0].phase|startswith(\"sync \")) and .jobs[0].pct>0 and .jobs[0].pct<100 and .jobs[0].total>0 and .jobs[0].step[1]>=1' /tmp/rdxt-prog.json || cat /tmp/rdxt-prog.json"
check "the dashboard status carries the same jobs"            "A GET 'op=status' | jq -e '.progress[0].kind==\"rdx\"'"
check "while the cartridge is open its pool is in no dataset list (schedules, browser, sources)" "zpool list rdx-$N2 >/dev/null && A GET 'op=datasets' | jq -e --arg p rdx-$N2 '([.pools[].name]|index(\$p))==null and ([.datasets[].name|select(startswith(\$p))]|length)==0' && A GET 'op=rdx_share_candidates' | jq -e --arg p rdx-$N2 '([.zfs[]|select(startswith(\$p))]|length)==0'"
kill -TERM $RP; wait $RP
check "...and none once the run ended"                         "A GET 'op=progress' | jq -e '.jobs==[]'"
check "the copy's statistics are still read with progress2 on" "[ -s /var/local/shive/rdx/run/sync.txt ] || jq -e '.shares.photos' /var/local/shive/rdx/runs/$N2.json >/dev/null"
: > /tmp/notify.log; echo 2 > /tmp/fakezpool.busy
slow_run a; kill -TERM $RP; wait $RP
check "pool busy for the first two exports: retried, then closed" "[ \"\$(cat /tmp/fakezpool.busy)\" = 0 ] && ! zpool list rdx-$N2 2>/dev/null && [ ! -e /dev/mapper/rdx-$N2 ] && [ ! -e $ACTJ ] && [ \"\$(summ .status)\" = interrupted ]"
rm -f /tmp/fakezpool.busy
: > /tmp/notify.log; echo 99 > /tmp/fakezpool.busy
slow_run b; kill -TERM $RP; wait $RP
check "pool stuck for good: still open, the marker stays" "zpool list rdx-$N2 >/dev/null && [ -e /dev/mapper/rdx-$N2 ] && jq -e '.dirty==true and .pool==\"rdx-$N2\"' $ACTJ >/dev/null"
rm -f /tmp/fakezpool.busy
$RUNR recover >/dev/null 2>&1
check "recover with the marker (no live pid): closed, marker gone, keyring button free" "! zpool list rdx-$N2 2>/dev/null && [ ! -e /dev/mapper/rdx-$N2 ] && [ ! -e $ACTJ ] && [ \"\$(fakedock state | jq -r .locked)\" = false ] && grep -q 'recovered after a crash' /tmp/notify.log"
echo 99 > /tmp/fakezpool.busy
slow_run c; kill -TERM $RP; wait $RP
rm -f /tmp/fakezpool.busy
: > /tmp/notify.log; $RUNR >/dev/null 2>&1
check "the next run rescues what is open and goes on (no 'already open' dead end)" "[ \"\$(summ .status)\" != error ] && in_dock null && ! zpool list rdx-$N2 2>/dev/null && [ ! -e $ACTJ ] && grep -q 'recovered after a crash' /tmp/notify.log"
: > /tmp/notify.log
slow_run e
T0=$(date +%s); fakedock remove; wait $RP; T1=$(date +%s)
check "cartridge pulled mid-copy: the watchdog ends the run, quickly, with its own alert" "[ \$((T1 - T0)) -lt 40 ] && [ \"\$(summ .status)\" = interrupted ] && grep -q 'cartridge was lost during the backup' /tmp/notify.log && jq -e '.messages|any(.text|test(\"removed or became unreachable\"))' /var/local/shive/rdx/runs/$N2.json >/dev/null && ! pgrep -f 'rsync.*shive-rdx' >/dev/null"
check "...nothing waits for the dead device: the marker stays for the rescue" "[ -e $ACTJ ] || ! zpool list rdx-$N2 2>/dev/null"
: > /tmp/notify.log; fakedock insert n2; $RUNR >/dev/null 2>&1
check "put back: the next run backs up normally and ejects" "[ \"\$(summ .status)\" != error ] && [ \"\$(summ .status)\" != interrupted ] && in_dock null && ! zpool list rdx-$N2 2>/dev/null && [ ! -e /dev/mapper/rdx-$N2 ] && [ ! -e $ACTJ ]"
slow_run d
T0=$(date +%s); bash $SRC/event/stopping_svcs >/dev/null 2>&1; T1=$(date +%s)
wait $RP 2>/dev/null
check "array stop (stopping_svcs): the run is stopped by its pid, closed, quick" "[ \$((T1 - T0)) -lt 30 ] && [ \"\$(summ .status)\" = interrupted ] && in_dock n2 && ! zpool list rdx-$N2 2>/dev/null && [ ! -e /dev/mapper/rdx-$N2 ] && [ ! -e $ACTJ ] && ! pgrep -f 'rsync.*shive-rdx' >/dev/null"
check "the hook finds the run by pid, not by a command-line pattern" "! grep -n 'pkill.*shive-rdx-run\\|pgrep.*shive-rdx-run' $SRC/event/stopping_svcs"
$RUNR >/dev/null 2>&1
check "the run after an array stop completes normally"         "[ \"\$(summ .status)\" != error ] && in_dock null"

sec "rdx backup run: Shive's retention vs. a held snapshot"
IDR=$(php_save '["name"=>"photos","datasets"=>["tank/photos"],"recursive"=>false,"retention"=>["source"=>["mode"=>"gfs","hourly"=>0,"daily"=>1,"weekly"=>0,"monthly"=>0]]]')
for d in 01 02; do zfs snapshot "tank/photos@shive-$IDR-${d}012026-0300"; done
zfs hold shive-rdx-test "tank/photos@shive-$IDR-01012026-0300"
$S/shive-prune --sched "$IDR" --location source --dataset tank/photos >/tmp/rdxt-prune.log 2>&1; RC=$?
check "prune keeps a held snapshot without failing"            "[ $RC = 0 ] && zfs list tank/photos@shive-$IDR-01012026-0300 >/dev/null && grep -q 'held' /tmp/rdxt-prune.log"
zfs release shive-rdx-test "tank/photos@shive-$IDR-01012026-0300"
$S/shive-prune --sched "$IDR" --location source --dataset tank/photos >/dev/null 2>&1
check "...and removes it once the hold is gone"                "! zfs list tank/photos@shive-$IDR-01012026-0300 2>/dev/null"
php -r "require '$SRC/include/config.php'; shive_schedule_delete('$IDR');" >/dev/null 2>&1
for sn in $(zfs list -H -t snapshot -o name tank/photos | grep "shive-$IDR-"); do zfs destroy "$sn"; done

sec "rdx backup run: orphans, rotation, a share across two cartridges"
RX put "$(CLI rdx-model | jq -c '{profiles, cartridges:(.cartridges|del(.shares.docs))}')" >/dev/null
fakedock insert n2; $RUNR >/dev/null 2>&1
check "removed share: dataset stays, reported as orphaned"     "[ \"\$(summ .status)\" = warning ] && jq -e '.messages|any(.text|test(\"orphaned dataset docs\"))' /var/local/shive/rdx/runs/$N2.json && cart_ls n2 $N2 docs | grep -q a.txt"
RX put "$(CLI rdx-model | jq -c --arg c "$N2" '{profiles, cartridges:(.cartridges|.cartridges[$c].orphans_confirmed=["docs"])}')" >/dev/null
fakedock insert n2; $RUNR >/dev/null 2>&1
check "confirmed orphan: destroyed, confirmation cleared"      "jq -e '.messages|any(.text|test(\"removed orphaned dataset docs\"))' /var/local/shive/rdx/runs/$N2.json && jq -e '.cartridges[\"$N2\"].orphans_confirmed==[]' $RDXCFG/cartridges.json && [ -z \"\$(cart_ls n2 $N2 docs)\" ]"
ROT=$($K rotate-start --profile $PIDA 2>/dev/null); PR=$(jq -r .passphrase <<<"$ROT")
words_at "$PR" "$(jq -c .confirm <<<"$ROT")" | $K profile-confirm --token "$(jq -r .token <<<"$ROT")" >/dev/null 2>&1
fakedock insert n2; $RUNR >/dev/null 2>&1
check "rotation window open: the run switches the passphrase"  "jq -e '.messages|any(.text|test(\"rotated to generation 3\"))' /var/local/shive/rdx/runs/$N2.json && CLI rdx-cart-get $N2 | jq -e '.profile_generation==3'"
fakedock insert n2
check "...the new passphrase opens the cartridge"             "printf '%s\n' '$PR' | cryptsetup open --test-passphrase --key-slot \$(CLI rdx-cart-get $N2 | jq .passphrase_slot) $DOCKDEV-part2"
eject $DOCKDEV
$K rotate-cancel --profile $PIDA >/dev/null
fakedock insert n4 3000000000
N4=$(printf '%s\n' "$PR" | $I cartridge --label games-1 --confirm games-1 --profile $PIDA --new-share games --dataset tank/games 2>/dev/null | jq -r .id)
eject $DOCKDEV
RX put "$(CLI rdx-model | jq -c --arg a "$N2" --arg b "$N4" '{profiles, cartridges:(.cartridges|.shares.games.cartridges=[$b,$a])}')" >/dev/null
G=/mnt/tank/games
find /mnt/tank/games -mindepth 1 -maxdepth 1 ! -name .zfs -exec rm -rf {} +
for d in alpha beta gamma delta; do mkdir -p $G/$d; head -c 5000 /dev/urandom > $G/$d/data.bin; done; echo loose > $G/loose.txt
zfs snapshot tank/games@shive-abcdef-07112026-0300
fakedock insert n2; $RUNR >/dev/null 2>&1
check "new dirs assigned by free space and written"           "[ \"\$(summ .shares.games.status)\" = ok ] && jq -e '.shares.games.assign|length==4' $RDXCFG/cartridges.json"
fakedock insert n4; $RUNR >/dev/null 2>&1
check "second cartridge of the set ran as well"               "jq -e '.cartridges[\"$N4\"].shares.games.files>0' $RDXCFG/cartridges.json"
# shellcheck disable=SC2034  # read inside the check strings
L2=$(cart_ls n2 $N2 games)
# shellcheck disable=SC2034
L4=$(cart_ls n4 $N4 games)
check "the set holds every file exactly once"                 "[ \"\$(printf '%s\n%s\n' \"\$L2\" \"\$L4\" | grep -v '^$' | sort)\" = \"\$(cd $G/.zfs/snapshot/shive-abcdef-07112026-0300 && find . -type f | sort)\" ] && [ -z \"\$(comm -12 <(echo \"\$L2\") <(echo \"\$L4\"))\" ]"
check "loose files on the set's first cartridge"              "grep -qx './loose.txt' <<<\"\$L4\""
: > /tmp/notify.log; fakedock insert n2; $RUNR >/dev/null 2>&1
check "the done notification points at the other cartridge"   "grep -q 'games-1: last backup today' /tmp/notify.log"

# ================================================================ phase 5: trigger
U_S=/usr/local/emhttp/plugins/shive/scripts      # the installed path, as udev, at and the events use it
RULE=/etc/udev/rules.d/99-shive-rdx.rules
summ_any() { jq -r "$1" /var/local/shive/rdx/runs/$N2.json; }
sec "rdx trigger: udev rule and the master switch"
rm -f $RULE /tmp/fakeudevadm.log
CLI rdx-udev-write
check "RDX off: no udev rule"                                  "[ ! -e $RULE ]"
CLI rdx-enable yes
check "rdx-enable yes: rule for the dock serial, udev reloaded" "grep -q 'ENV{ID_SERIAL}==\"FAKE_RDX_DOCK_0001\"' $RULE && grep -q 'ENV{DISK_MEDIA_CHANGE}==\"1\"' $RULE && grep -q \"RUN+=\\\"$U_S/shive-rdx-trigger change\\\"\" $RULE && grep -q 'control --reload-rules' /tmp/fakeudevadm.log"
check "a synthetic media-change uevent is accepted, too"       "grep -q 'ENV{SYNTH_ARG_SHIVERDX}==\"1\"' $RULE"
check "...and the daily reminder in the cron file"             "grep -q 'shive-rdx-run remind' /etc/cron.d/root"
check "the plugin writes the rule at every boot, drops it on removal" "grep -q 'rdx-udev-write' $REPO/shive.plg && grep -q 'rm -f /etc/udev/rules.d/99-shive-rdx.rules' $REPO/shive.plg"
CLI rdx-enable no
check "rdx-enable no: rule and reminder gone"                  "[ ! -e $RULE ] && ! grep -q 'shive-rdx-run remind' /etc/cron.d/root"
: > /tmp/fakeat.log
$U_S/shive-rdx-trigger change
check "trigger does nothing while RDX is off"                  "[ ! -s /tmp/fakeat.log ]"
CLI rdx-enable yes

sec "rdx trigger: insert -> udev -> at -> backup -> eject"
# what udev does with the installed rule: run its RUN program for a matching media-change event
cat > /tmp/fakedock.hook <<EOF
grep -q "ENV{ID_SERIAL}==\"\$ID_SERIAL\"" $RULE 2>/dev/null && $U_S/shive-rdx-trigger change
EOF
touch /tmp/fakeat.sync; : > /tmp/fakeat.log; : > /tmp/notify.log; rm -f /var/local/shive/rdx/trigger.stamp
echo "inserted" > $P/2026/via-trigger.txt; zfs snapshot tank/photos@shive-abcdef-08112026-0300
fakedock insert n2
check "inserting the cartridge ran the backup and ejected it"  "in_dock null && [ \"\$(summ_any .status)\" != error ] && grep -q 'RDX photos-2: backup done' /tmp/notify.log && [[ \"\$(summ_any .shares.photos.source)\" == tank/photos@shive-$N2-* ]]"
check "exactly one job: the removal event was merged"          "[ \"\$(wc -l < /tmp/fakeat.log)\" = 1 ] && grep -q 'shive-rdx-run --wait' /tmp/fakeat.log"
rm -f /tmp/fakedock.hook /tmp/fakeat.sync /var/local/shive/rdx/trigger.stamp
: > /tmp/fakeat.log; touch /tmp/fakeat.hold
$U_S/shive-rdx-trigger change; $U_S/shive-rdx-trigger change; $U_S/shive-rdx-trigger add
check "several events within 10 s -> one job"                  "[ \"\$(wc -l < /tmp/fakeat.log)\" = 1 ]"
rm -f /tmp/fakeat.hold
fakedock insert n2
( exec 7>/var/local/shive/rdx/dock.lock; flock 7; sleep 3 ) & LP=$!
sleep 0.5; $RUNR --wait >/dev/null 2>&1; RC=$?; wait $LP
check "--wait: the queued run waits for the dock, then runs"    "[ $RC = 0 ] && in_dock null"

sec "rdx trigger: array stop, crash recovery, reminders"
head -c 3000000 /dev/urandom > $P/2026/big2.bin; zfs snapshot tank/photos@shive-abcdef-09112026-0300
fakedock insert n2
SHIVE_RDX_RSYNC_OPTS="--bwlimit=100" $U_S/shive-rdx-run >/dev/null 2>&1 & RP=$!
for i in $(seq 1 100); do grep -q '"sync photos"' /var/local/shive/rdx/run/active.json 2>/dev/null && break; sleep 0.2; done
bash $SRC/event/stopping_svcs; wait $RP
check "array stopping: the run is stopped, cartridge closed and kept" "[ \"\$(summ_any .status)\" = interrupted ] && in_dock n2 && ! zpool list rdx-$N2 2>/dev/null && [ ! -e /dev/mapper/rdx-$N2 ]"
SHIVE_RDX_RSYNC_OPTS="--bwlimit=100" $U_S/shive-rdx-run >/dev/null 2>&1 & RP=$!
for i in $(seq 1 100); do grep -q '"sync photos"' /var/local/shive/rdx/run/active.json 2>/dev/null && break; sleep 0.2; done
sleep 0.5; kill -9 $RP; wait $RP 2>/dev/null
$S/shive-recover --quiet
check "shive-recover cleans up after a dead run"               "! zpool list rdx-$N2 2>/dev/null && [ ! -e /dev/mapper/rdx-$N2 ] && [ \"\$(own_snaps)\" = 0 ] && [ ! -e /var/local/shive/rdx/run/active.json ]"
U2=$(CLI rdx-cart-get $N2 | jq -r .luks_uuid)
cryptsetup open --key-file $KS/keys/$U2.key $DOCKDEV-part2 rdx-$N2 && zpool import -d /dev/mapper -R /mnt/addons/shive-rdx rdx-$N2
$S/shive-recover --quiet
check "...but never closes a cartridge opened on purpose"      "zpool list rdx-$N2 >/dev/null && [ -e /dev/mapper/rdx-$N2 ]"
zpool export rdx-$N2; cryptsetup close rdx-$N2; eject $DOCKDEV
RX put "$(CLI rdx-model | jq -c --arg c "$N2" '{profiles, cartridges:(.cartridges|.cartridges[$c].last_seen=(now-40*86400|floor) | .cartridges[$c].reminded=0)}')" >/dev/null
: > /tmp/notify.log
$U_S/shive-rdx-run remind
check "reminder: a cartridge not seen for 40 days"            "grep -q 'photos-2 was last seen 40 days ago' /tmp/notify.log"
: > /tmp/notify.log; $U_S/shive-rdx-run remind
check "...not repeated the next day"                          "! grep -q 'photos-2' /tmp/notify.log"
CLI rdx-enable no

# ================================================================ phase 6: WebGUI (api.php)
sec "rdx webgui: overview, CSRF, no secrets"
A GET 'op=rdx' > /tmp/rdxt-ov.json
check "overview: cartridges, shares, profiles, key store"       "jq -e '.ok and (.cartridges|map(.label)|index(\"photos-2\"))!=null and (.shares|map(.key)|index(\"photos\"))!=null and (.profiles|length)>=2 and .keystore.level!=null' /tmp/rdxt-ov.json"
check "key file shown as a fingerprint only"                   "jq -e --arg c $N2 '.cartridges[]|select(.id==\$c)|.keyfile|test(\"^[0-9a-f]{4}( [0-9a-f]{4}){3}\$\")' /tmp/rdxt-ov.json && ! grep -qF \"\$(od -An -tx1 -N16 $KS/keys/$U2.key | tr -d ' \n')\" /tmp/rdxt-ov.json"
check "no passphrase anywhere in the overview"                 "! grep -qF -e '$PA' -e '$PN' -e '$PB' -e '$PR' /tmp/rdxt-ov.json"
check "a state change without the CSRF token is refused"       "A POST 'op=rdx_enable&value=yes' nocsrf | jq -e '.ok==false and (.error|test(\"csrf\"))' && [ ! -e $RULE ]"
check "a state change via GET is refused"                      "A GET 'op=rdx_enable&value=yes' | jq -e '.ok==false' && [ ! -e $RULE ]"
check "enable/disable through the API"                         "A POST 'op=rdx_enable&value=yes' | jq -e '.enabled' && [ -e $RULE ] && A POST 'op=rdx_enable&value=no' | jq -e '.enabled==false' && [ ! -e $RULE ]"
check "settings: invalid value refused, ENABLED not settable"  "A POST 'op=rdx_cfg_save&config={\"FILL_WARN\":\"95\",\"FILL_STOP\":\"90\"}' | jq -e '.ok==false' && A POST 'op=rdx_cfg_save&config={\"REMIND_DAYS\":\"20\",\"ENABLED\":\"yes\"}' | jq -e '.ok and .cfg.REMIND_DAYS==\"20\" and .cfg.ENABLED==\"no\"'"
check "dashboard status carries the RDX cartridges"            "A GET 'op=status' | jq -e '.rdx.cartridges|map(.label)|index(\"photos-2\")!=null'"
CID0=$(jq -r '[.cartridges|to_entries[]|select(.value.state=="active")][0].key' $RDXCFG/cartridges.json); RF=/var/local/shive/rdx/runs/$CID0.json
cp -a "$RF" /tmp/rdxt-run.bak 2>/dev/null || echo '{}' > /tmp/rdxt-run.bak
check "overall light: a cartridge in 'brake' turns the dashboard red" "jq '.status=\"brake\"' /tmp/rdxt-run.bak > $RF && A GET 'op=status' | jq -e '.health==\"error\"' && jq -e '.health==\"error\"' /var/local/shive/status.json"
check "overall light: 'no space' and 'error' as well"          "jq '.status=\"nospace\"' /tmp/rdxt-run.bak > $RF && A GET 'op=status' | jq -e '.health==\"error\"' && jq '.status=\"error\"' /tmp/rdxt-run.bak > $RF && A GET 'op=status' | jq -e '.health==\"error\"'"
check "overall light: the cartridge row is green again after a good run" "jq '.status=\"ok\"' /tmp/rdxt-run.bak > $RF && A GET 'op=status' | jq -e --arg c $CID0 '.rdx.cartridges[]|select(.id==\$c)|.health!=\"error\"'"
cp /tmp/rdxt-run.bak "$RF"
check "a finished RDX run refreshes the dashboard status"      "grep -q 'status-rebuild' $SRC/scripts/shive-rdx-run"
check "RDX logs are listed and readable"                       "f=\$(A GET 'op=logs' | jq -r '[.logs[]|select(.schedule==\"rdx\")][0].file') && [ -n \"\$f\" ] && A GET \"op=log&schedule=rdx&file=\$f\" | jq -e '.ok and (.content|length)>0' && A GET 'op=log&schedule=rdx&file=../../etc/passwd' | jq -e '.ok==false'"
check "RDX setup / keyring logs are listed and readable, nothing else of LOG_DIR" "A GET 'op=logs' | jq -e 'any(.logs[]; .schedule==\"rdx-sys\" and .file==\"rdx-init.log\")' && A GET 'op=log&schedule=rdx-sys&file=rdx-init.log' | jq -e '.ok and (.content|length)>0' && A GET 'op=log&schedule=rdx-sys&file=restore.log' | jq -e '.ok==false'"

sec "rdx webgui: profiles and cartridges through the API"
NP=$(A POST 'op=rdx_profile_new&name=Web profile&location=somewhere safe')
NPW=$(words_at "$(jq -r .passphrase <<<"$NP")" "$(jq -c .confirm <<<"$NP")")
check "new profile via the API: passphrase shown once, then two words" "jq -e '.ok and (.passphrase|split(\" \")|length)==8' <<<'$NP' && A POST \"op=rdx_profile_confirm&token=\$(jq -r .token <<<'$NP')&words=$NPW\" | jq -e '.ok and (.id|test(\"^[0-9a-f]{6}\$\"))'"
WP=$(jq -r .passphrase <<<"$NP"); WID=$(jq -r --arg n 'Web profile' '.profiles|to_entries[]|select(.value.name==$n)|.key' $RDXCFG/profiles.json)
check "verify via the API: wrong -> 409, right -> ok"          "A POST 'op=rdx_profile_verify&profile=$WID&passphrase=nope' | jq -e '.ok==false' && A POST \"op=rdx_profile_verify&profile=$WID&passphrase=$WP\" | jq -e '.ok'"
fakedock insert w1 3000000000
mkdir -p /mnt/disk1/WebDocs; echo w > /mnt/disk1/WebDocs/a.txt
A POST "op=rdx_cart_init&label=web-1&confirm=web-1&profile=$WID&passphrase=$WP&new_shares={\"webdocs\":{\"type\":\"path\",\"path\":\"/mnt/disk1/WebDocs\"}}" > /tmp/rdxt-init.json
check "cartridge setup through the API (passphrase via stdin)" "jq -e '.ok and .label==\"web-1\"' /tmp/rdxt-init.json || { cat /tmp/rdxt-init.json; false; }"
W1=$(jq -r '.cartridges|to_entries[]|select(.value.label=="web-1")|.key' $RDXCFG/cartridges.json)
check "keyring action on the inserted cartridge: verify"       "A POST \"op=rdx_cart_action&action=verify&cartridge=$W1&passphrase=$WP\" | jq -e '.ok'"
check "header backup download (POST + CSRF)"                   "A POST \"op=rdx_header&cartridge=$W1\" | head -1 | grep -qx FAKELUKSHDR && A POST \"op=rdx_header&cartridge=$W1\" nocsrf | jq -e '.ok==false'"
A POST 'op=rdx_keyring_ping' >/dev/null
WRUNS0=$(jq ".cartridges[\"$W1\"].runs_since_scrub" $RDXCFG/cartridges.json)
$RUNR >/dev/null 2>&1
check "keyring tab open: an inserted cartridge is not backed up" "jq -e '.status==\"skipped\"' /var/local/shive/rdx/runs/$W1.json && in_dock w1"
check "a skipped insertion is not counted as a run (scrub not brought forward)" "[ \"\$(jq '.cartridges[\"$W1\"].runs_since_scrub' $RDXCFG/cartridges.json)\" = $WRUNS0 ]"
A POST 'op=rdx_keyring_close' >/dev/null
check "leaving the keyring tab ends the block at once"         "[ ! -e /var/local/shive/rdx/keyring.open ]"
check "keyring ping only while that tab is on screen (every tab's init runs on each page view)" "grep -qF \"\$('#shive-keyring').is(':visible') && !document.hidden\" $SRC/js/shive-rdx.js"
rm -f /var/local/shive/rdx/keyring.open

sec "rdx webgui: shares and the assignment table"
check "add a share via the API; a duplicate name is refused"   "A POST \"op=rdx_share_add&share={\\\"key\\\":\\\"extra\\\",\\\"source\\\":{\\\"type\\\":\\\"zfs\\\",\\\"dataset\\\":\\\"tank/docs\\\"},\\\"cartridges\\\":[\\\"$W1\\\"]}\" | jq -e '.ok' && A POST \"op=rdx_share_add&share={\\\"key\\\":\\\"extra\\\",\\\"source\\\":{\\\"type\\\":\\\"zfs\\\",\\\"dataset\\\":\\\"tank/x\\\"},\\\"cartridges\\\":[\\\"$W1\\\"]}\" | jq -e '.ok==false and (.error|test(\"already exists\"))'"
KSD=$(sed -n "s/^KEYSTORE_DATASET='\(.*\)'/\1/p" $RDXCFG/rdx.cfg); KSP=$(sed -n "s/^KEYSTORE='\(.*\)'/\1/p" $RDXCFG/rdx.cfg)
SADD() { A POST "op=rdx_share_add&share={\"key\":\"src-t\",\"source\":$1,\"cartridges\":[\"$W1\"]}"; }
mkdir -p "$KSP" /mnt/addons/shive-rdx
check "source: the key store (dataset) is refused"              "SADD '{\"type\":\"zfs\",\"dataset\":\"'$KSD'\"}' | jq -e '.ok==false and (.error|test(\"key store\"))'"
check "source: the key store (path) is refused"                 "SADD '{\"type\":\"path\",\"path\":\"'$KSP'\"}' | jq -e '.ok==false and (.error|test(\"key store\"))'"
check "source: a folder that contains the key store is refused" "SADD '{\"type\":\"path\",\"path\":\"'$(dirname "$KSP")'\"}' | jq -e '.ok==false and (.error|test(\"key store\"))'"
check "source: the cartridge's mount point is refused"          "SADD '{\"type\":\"path\",\"path\":\"/mnt/addons/shive-rdx\"}' | jq -e '.ok==false and (.error|test(\"mount point\"))'"
check "source: a folder that does not exist is refused"         "SADD '{\"type\":\"path\",\"path\":\"/mnt/tank/no-such-folder\"}' | jq -e '.ok==false and (.error|test(\"does not exist\"))'"
check "source: a dataset that does not exist is refused"        "SADD '{\"type\":\"zfs\",\"dataset\":\"tank/no-such-dataset\"}' | jq -e '.ok==false and (.error|test(\"does not exist\"))'"
check "source: nothing of that was saved"                       "jq -e '.shares|has(\"src-t\")|not' $RDXCFG/cartridges.json"
check "source: the offered candidates leave out the key store"  "A GET 'op=rdx_share_candidates' | jq -e --arg d \"\$KSD\" --arg p \"\$KSP\" '(.zfs|index(\$d))==null and (.paths|index(\$p))==null and (.zfs|length)>0'"
check "edit the brake of a share"                              "A POST 'op=rdx_share_edit&share=extra&changes={\"brake\":{\"delete_pct\":3,\"delete_action\":\"warn\"}}' | jq -e '.ok' && jq -e '.shares.extra.brake.delete_pct==3 and .shares.extra.brake.delete_action==\"warn\"' $RDXCFG/cartridges.json"
check "share directories for the editor"                       "A GET 'op=rdx_share_dirs&share=games' | jq -e '.ok and (.dirs|map(.key)|index(\"alpha\"))!=null'"
GA=$(jq -r '.shares.games.assign.alpha' $RDXCFG/cartridges.json); GO=$([ "$GA" = "$N2" ] && echo "$N4" || echo "$N2")
check "moving a directory starts a handover"                   "A POST \"op=rdx_assign&share=games&dir=alpha&cartridge=$GO\" | jq -e '.ok' && jq -e --arg f $GA --arg t $GO '.shares.games.handover.alpha.from==\$f and .shares.games.handover.alpha.to==\$t' $RDXCFG/cartridges.json"
mkdir -p /mnt/tank/games/beta/sub1 /mnt/tank/games/beta/sub2
GB=$(jq -r '.shares.games.assign.beta' $RDXCFG/cartridges.json)
check "split: subdirectories keep the directory's cartridge"   "A POST 'op=rdx_split&share=games&dir=beta&on=1' | jq -e '.ok' && jq -e --arg c $GB '(.shares.games.split|index(\"beta\"))!=null and .shares.games.assign[\"beta/sub1\"]==\$c and (.shares.games.assign|has(\"beta\")|not)' $RDXCFG/cartridges.json"
check "join it again"                                          "A POST 'op=rdx_split&share=games&dir=beta&on=0' | jq -e '.ok' && jq -e --arg c $GB '.shares.games.assign.beta==\$c and (.shares.games.split|index(\"beta\"))==null' $RDXCFG/cartridges.json"
check "confirm an orphan for deletion"                         "A POST \"op=rdx_orphan&cartridge=$W1&share=old&on=1\" | jq -e '.ok' && jq -e --arg c $W1 '.cartridges[\$c].orphans_confirmed==[\"old\"]' $RDXCFG/cartridges.json"
check "remove a share via the API"                             "A POST 'op=rdx_share_remove&share=extra' | jq -e '.ok' && jq -e '.shares|has(\"extra\")|not' $RDXCFG/cartridges.json"
check "rename a cartridge via the API (format, duplicate, record only)" "A POST \"op=rdx_cart_rename&cartridge=$W1&label=web-1\" | jq -e '.ok' && A POST \"op=rdx_cart_rename&cartridge=\$W1&label=bad%20name\" | jq -e '.ok==false' && A POST \"op=rdx_cart_rename&cartridge=\$W1&label=web-one\" | jq -e '.ok' && jq -e --arg i \$W1 '.cartridges[\$i].label==\"web-one\"' $RDXCFG/cartridges.json && A POST \"op=rdx_cart_rename&cartridge=\$W1&label=web-1\" | jq -e '.ok' && A POST 'op=rdx_cart_rename&cartridge=zzzzzz&label=x' | jq -e '.ok==false'"
check "retire via the API"                                     "A POST \"op=rdx_cart_retire&cartridge=$W1&confirm=web-1&wipe=1\" | jq -e '.ok==false' ; A POST 'op=rdx_share_remove&share=webdocs' >/dev/null; A POST \"op=rdx_cart_retire&cartridge=$W1&confirm=web-1&wipe=1\" | jq -e '.ok and .wiped' && [ \"\$(fakedock media w1 | jq -c .gpt)\" = null ]"
eject $DOCKDEV
check "the RDX and Keyring pages render"                       "php -r 'ob_start(); include \"$SRC/ShiveRDX.page\"; \$o=ob_get_clean(); exit(str_contains(\$o,\"id=\\\"rdx-carts\\\"\") && str_contains(\$o,\"shive-rdx.js\") ? 0 : 1);' && php -r 'ob_start(); include \"$SRC/ShiveKeyring.page\"; \$o=ob_get_clean(); exit(str_contains(\$o,\"id=\\\"kr-profiles\\\"\") ? 0 : 1);'"
check "UI state classes are prefixed (is-ok, is-warn ...) - Unraid styles span.warn, .green ... itself" "! grep -nE '\\.shive-(chip|tile|tag|pill|light)\\.(ok|warn|err|run|off|bad|green|yellow|red)([^-a-z]|\$)|shive-bar>\\.(ok|warn|err)' $SRC/css/shive.css && ! grep -nE 'class=\"(shive-[a-z-]+ )?(ok|warn|err|green|yellow|red)[\" ]' $SRC/js/shive.js $SRC/js/shive-rdx.js"
check "Shive tabs use the shared layout (no webGUI buttons, no dl/dt rows)" "! grep -nE '<input type=\"button\"|<dl>|buttons-spaced' $SRC/Shive{Schedules,Containers,Browser,Log,Settings,RDX,Keyring}.page $SRC/js/shive.js $SRC/js/shive-rdx.js"

# ================================================================ small findings: label, stale keys, passphrase hint, durations, blank cartridge, overwrite
sec "rdx setup: a taken label and other refusals say why"
SN() { jq -r "$1" $RDXCFG/cartridges.json; }
KSP=$(sed -n "s/^KEYSTORE='\(.*\)'/\1/p" $RDXCFG/rdx.cfg)
mkcart() {   # <media> <label>: set up a cartridge through the API, prints its id (it stays in the dock)
  eject $DOCKDEV >/dev/null 2>&1; fakedock remove >/dev/null 2>&1; fakedock insert "$1" 3000000000 >/dev/null 2>&1
  A POST "op=rdx_cart_init&label=$2&confirm=$2&profile=$WID&passphrase=$WP" | jq -r '.id // empty'
}
SH1=$(mkcart s1 stale-1)
check "a cartridge for the label checks was set up"               "[ -n '$SH1' ]"
eject $DOCKDEV >/dev/null 2>&1; fakedock remove >/dev/null 2>&1; fakedock insert s9 3000000000
DUP=$(A POST "op=rdx_cart_init&label=STALE-1&confirm=STALE-1&profile=$WID&passphrase=$WP" | jq -r .error)
check "a taken label (any case) names the cartridge that has it" "grep -q 'already used by the cartridge \[$SH1\]' <<<'$DUP'"
check "...and the cartridge in the dock was not touched"          "[ \"\$(fakedock media s9 | jq -c .gpt)\" = null ]"
BADS=$(A POST "op=rdx_cart_init&label=x-1&confirm=x-1&profile=$WID&passphrase=$WP&shares=[\"no-such-share\"]" | jq -r .error)
check "a refused setup says why, not only that it was refused"   "grep -q 'nothing was changed: .' <<<'$BADS'"

sec "rdx key store: files that belong to no cartridge"
U_OLD=$(SN ".cartridges[\"$SH1\"].luks_uuid")
check "the cartridge has its key file and header backup"         "[ -f $KSP/keys/$U_OLD.key ] && [ -f $KSP/headers/$SH1.img ]"
jq "del(.cartridges[\"$SH1\"])" $RDXCFG/cartridges.json > /tmp/rdxt-c.json && cp /tmp/rdxt-c.json $RDXCFG/cartridges.json   # the configuration entry is lost, the files stay
check "key store: both files are listed as belonging to nobody"  "CLI rdx-keystore-orphans | jq -e '(index(\"keys/$U_OLD.key\")!=null) and (index(\"headers/$SH1.img\")!=null)'"
SH2=$(mkcart s1 stale-2)
check "set up again over the old container: its key file and header backup are gone" "[ -n '$SH2' ] && [ ! -e $KSP/keys/$U_OLD.key ] && [ ! -e $KSP/headers/$SH1.img ] && [ -f $KSP/headers/$SH2.img ]"
U2=$(SN ".cartridges[\"$SH2\"].luks_uuid")
echo x > "$KSP/keys/$(cat /proc/sys/kernel/random/uuid).key"; echo x > $KSP/headers/abcdef.img
check "a stray key file and header backup are listed"            "CLI rdx-keystore-orphans | jq -e 'length>=2 and (index(\"headers/abcdef.img\")!=null)'"
check "...and the Keyring tab data carries the list"             "A GET 'op=rdx' | jq -e '.keystore.orphans|index(\"headers/abcdef.img\")!=null'"
check "delete them: only those, the active ones stay"            "A POST 'op=rdx_orphans_delete' | jq -e '.ok and .deleted>=2' && [ \"\$(CLI rdx-keystore-orphans)\" = '[]' ] && [ -f $KSP/keys/$U2.key ] && [ -f $KSP/headers/$SH2.img ]"

sec "rdx: a wrong passphrase is named as such"
check "wrong passphrase on a cartridge action: 409 and it says so" "A POST \"op=rdx_cart_action&action=verify&cartridge=$SH2&passphrase=nope\" | jq -e '.ok==false and .rc==2 and (.error|test(\"wrong passphrase\"))'"
check "right passphrase: the same action passes"                 "A POST \"op=rdx_cart_action&action=verify&cartridge=$SH2&passphrase=$WP\" | jq -e '.ok'"
check "wrong passphrase for a profile says so"                   "A POST \"op=rdx_profile_verify&profile=$WID&passphrase=nope\" | jq -e '.ok==false and (.error|test(\"wrong passphrase\"))'"

sec "rdx backup run: durations in messages, a blank cartridge in the dock"
eval "$(grep '^dur_text()' $S/shive-rdx-run)"
check "duration: seconds are never claimed"                       "[ \"\$(dur_text 4)\" = 'under 1 min' ] && [ \"\$(dur_text 59)\" = 'under 1 min' ] && [ \"\$(dur_text 60)\" = '1 min' ] && [ \"\$(dur_text 3000)\" = '50 min' ]"
check "duration: hours, rounded to minutes"                       "[ \"\$(dur_text 4500)\" = '1 h 15 min' ] && [ \"\$(dur_text 3599)\" = '1 h 0 min' ]"
eject $DOCKDEV >/dev/null 2>&1; fakedock remove >/dev/null 2>&1; fakedock insert b1 3000000000
: > /tmp/notify.log; T0=$SECONDS; $RUNR --no-eject >/dev/null 2>&1; DT=$((SECONDS - T0))
check "a blank cartridge does not make the run wait 20 s"         "[ $DT -lt 12 ]"
check "...it is reported as new, and nothing was written to it"   "grep -q 'new cartridge' /tmp/notify.log && [ \"\$(fakedock media b1 | jq -c .gpt)\" = null ]"

sec "rdx retire: overwriting a cartridge completely"
SHR="$S/shive-rdx-shred"
FSEC() { echo "$1" > /tmp/fakeshred.secs; }
waitshred() { local i; for i in $(seq 1 80); do [ -f /var/local/shive/rdx/run/shred.json ] || return 0; sleep 0.5; done; return 1; }
shiftmedia() { eject $DOCKDEV >/dev/null 2>&1; fakedock remove >/dev/null 2>&1; fakedock insert "$1" 3000000000 >/dev/null 2>&1; }
: > /tmp/fakeshred.log; : > /tmp/notify.log; FSEC 0.4
check "shred is called in exactly one place, with the approved device only" "[ \"\$(grep -rhE '^[[:space:]]*shred ' $S | wc -l)\" = 1 ] && grep -qF 'shred -v -z -n 1 -- \"\$SH_DEV\"' $S/shive-rdx-shred"
check "no overwrite of an active cartridge"                       "! $SHR start --cartridge $SH2 --confirm stale-2 2>/dev/null"
SH3=$(mkcart s3 sh-3)
check "retire without wiping: the data is kept, the record says so" "$R --cartridge $SH3 --confirm sh-3 >/dev/null && [ \"\$(SN '.cartridges[\"$SH3\"].wipe')\" = '' ] && [ \"\$(SN '.cartridges[\"$SH3\"].state')\" = retired ]"
check "overwrite refused: the label was not typed right"          "! $SHR start --cartridge $SH3 --confirm nope 2>/dev/null"
shiftmedia s1
check "overwrite refused: another registered cartridge is in the dock" "$SHR start --cartridge $SH3 --confirm sh-3 2>&1 | grep -q 'stale-2' ; [ ! -s /tmp/fakeshred.log ] && [ \"\$(fakedock media s1 | jq -r '.gpt.parts.part2.name // \"gone\"')\" != gone ]"
eject $DOCKDEV >/dev/null 2>&1; fakedock remove >/dev/null 2>&1; fakedock insert d4 4000000000
check "overwrite refused: the capacity is not that of the cartridge" "! $SHR start --cartridge $SH3 --confirm sh-3 2>/dev/null && [ ! -s /tmp/fakeshred.log ]"
shiftmedia s3
CLI rdx-cfg-set <<<'{"DOCK_SERIAL":"SOME_OTHER_DOCK"}' >/dev/null
check "overwrite refused: the device is not the registered dock"   "! $SHR start --cartridge $SH3 --confirm sh-3 2>/dev/null && [ ! -s /tmp/fakeshred.log ]"
CLI rdx-cfg-set <<<'{"DOCK_SERIAL":"FAKE_RDX_DOCK_0001"}' >/dev/null
FSEC 3
check "overwrite starts through the API"                          "A POST \"op=rdx_shred_start&cartridge=$SH3&confirm=sh-3\" | jq -e '.ok and .started'"
sleep 2
check "while it runs: the record says running"                    "[ \"\$(A GET 'op=rdx' | jq -r '.cartridges[]|select(.id==\"$SH3\")|.wipe')\" = running ]"
check "...a progress job with a percentage is reported"          "A GET 'op=progress' | jq -e '.jobs|any(.phase==\"shred\" and .item==\"sh-3\" and .pct!=null and .total>0)'"
check "...the eject button is locked, the dock is busy"          "[ \"\$(fakedock state | jq -r .locked)\" = true ] && ! flock -n /var/local/shive/rdx/dock.lock true"
check "...a second overwrite and a backup run are refused"       "! $SHR start --cartridge $SH3 --confirm sh-3 2>/dev/null; $RUNR --no-eject >/dev/null 2>&1; [ \$? = 75 ]"
check "it finishes"                                               "waitshred"
check "...the record says full, the cartridge is ejected and wiped" "[ \"\$(SN '.cartridges[\"$SH3\"].wipe')\" = full ] && [ \"\$(fakedock state | jq -r .media)\" = null ] && [ \"\$(fakedock media s3 | jq -c .gpt)\" = null ] && grep -q 'overwritten completely' /tmp/notify.log"
check "...only the dock was ever written to, the lock is free again" "[ \"\$(sort -u /tmp/fakeshred.log)\" = \"\$(readlink -f $DOCKDEV)\" ] && flock -n /var/local/shive/rdx/dock.lock true"
FSEC 0.4
SH7=$(mkcart s7 sh-7)
check "retire and overwrite in one go (API)"                      "A POST \"op=rdx_cart_retire&cartridge=$SH7&confirm=sh-7&wipe=shred\" | jq -e '.ok and .overwriting' && [ ! -e $KSP/keys/\$(SN '.cartridges[\"$SH7\"].luks_uuid').key ]"
check "...it ends with full"                                      "waitshred && [ \"\$(SN '.cartridges[\"$SH7\"].wipe')\" = full ] && [ \"\$(fakedock media s7 | jq -c .gpt)\" = null ]"
: > /tmp/notify.log; : > /tmp/fakeshred.log
SH5=$(mkcart s5 sh-5); $R --cartridge $SH5 --confirm sh-5 >/dev/null; FSEC 8
check "overwrite of sh-5 starts"                                  "$SHR start --cartridge $SH5 --confirm sh-5 | jq -e .started"
sleep 2; fakedock remove >/dev/null 2>&1; fakedock insert d4 4000000000 >/dev/null 2>&1
check "the medium is changed meanwhile: the job stops, says so"  "waitshred && [ \"\$(SN '.cartridges[\"$SH5\"].wipe')\" = incomplete ] && grep -q 'medium in the dock was changed' /tmp/notify.log"
check "...the other medium was not touched, nothing else was shredded" "[ \"\$(wc -l < /tmp/fakeshred.log)\" = 1 ] && [ \"\$(fakedock media d4 | jq -c .gpt)\" = null ]"
: > /tmp/notify.log
SH6=$(mkcart s6 sh-6); $R --cartridge $SH6 --confirm sh-6 >/dev/null
check "overwrite of sh-6 starts"                                  "$SHR start --cartridge $SH6 --confirm sh-6 | jq -e .started"
sleep 2
check "cancel through the API"                                    "A POST 'op=rdx_shred_cancel' | jq -e '.ok'"
check "...the record says incomplete, the button is free"         "waitshred && [ \"\$(SN '.cartridges[\"$SH6\"].wipe')\" = incomplete ] && [ \"\$(fakedock state | jq -r .locked)\" = false ] && grep -q 'did not finish' /tmp/notify.log"
FSEC 0.4
check "start again: the medium has no header any more, the label decides" "$SHR start --cartridge $SH6 --confirm sh-6 | jq -e .started && waitshred && [ \"\$(SN '.cartridges[\"$SH6\"].wipe')\" = full ]"
eject $DOCKDEV >/dev/null 2>&1; fakedock remove >/dev/null 2>&1; fakedock insert f6 3000000000
sgdisk -n1:0:+128M -t1:0700 $DOCKDEV >/dev/null; mkfs.exfat -L FOREIGN $DOCKDEV-part1 >/dev/null; : > /tmp/fakeshred.log
check "no header and the same capacity, but a file system on it: refused" "$SHR start --cartridge $SH6 --confirm sh-6 2>&1 | grep -q 'holds data (' ; [ ! -s /tmp/fakeshred.log ] && [ \"\$(fakedock media f6 | jq -r '.gpt.parts.part1.name // \"gone\"')\" != gone ]"
SH8=$(mkcart s8 sh-8); $R --cartridge $SH8 --confirm sh-8 >/dev/null
SH9=$(mkcart s8 sh-9)
check "a retired cartridge set up again: its old record no longer says the data is kept" "[ -n '$SH9' ] && [ \"\$(SN '.cartridges[\"$SH8\"].wipe')\" = quick ]"
check "a stopped job shows as incomplete after a restart"        "jq '.cartridges[\"$SH6\"].wipe=\"running\"' $RDXCFG/cartridges.json > /tmp/rdxt-c.json && cp /tmp/rdxt-c.json $RDXCFG/cartridges.json && [ \"\$(A GET 'op=rdx' | jq -r '.cartridges[]|select(.id==\"$SH6\")|.wipe')\" = incomplete ]"
check "retire --wipe records the quick wipe"                      "[ \"\$(SN '.cartridges[\"$W1\"].wipe')\" = quick ]"

# the fake cryptsetup logs every secret it sees in argv or the environment (see the simulator checks)
check "no secret ever reached cryptsetup's argv/env (whole RDX suite)" "[ ! -s /tmp/fakecrypt-leaks.log ]"

rm -rf /tmp/rdxt /tmp/rdxt-* "$RDXCFG" /var/local/shive/rdx /boot/config/shares /tmp/fakefindmnt.json /dev/mapper/vault-luks /dev/mapper/md1p1 /dev/rdxt-plain-dev /mnt/disk1 /var/log/shive/rdx
zfs destroy -r vault2 >/dev/null 2>&1; zfs destroy -r vault >/dev/null 2>&1
fakedock reset

