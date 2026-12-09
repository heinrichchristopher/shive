#!/bin/bash
# Shive regression suite - runs the plugin against the stateful fakes in this directory.
# Usage: bash test/run.sh          (from the repo root; needs php, jq, rsync, python3)
# Every check prints PASS/FAIL; exit status is non-zero if anything failed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; REPO="$(dirname "$HERE")"
SRC="$REPO/src/usr/local/emhttp/plugins/shive"
export PATH="$HERE:$PATH"
export SHIVE_TEST_CORPUS=/tmp/shive-msg-corpus.log; : > "$SHIVE_TEST_CORPUS"   # every logged message, for test/i18n.sh
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "  PASS  $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  FAIL  $1"; }
check(){ if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi; }
sec()  { echo; echo "== $1"; }

# ---------------------------------------------------------------- sandbox
reset() {
  rm -rf /boot/config /var/local/shive /var/log/shive /mnt/pin /mnt/minikeg /mnt/tank /mnt/user /mnt/shive \
         /tmp/fakezfs.json /tmp/fakedocker.json /tmp/notify.log /tmp/docker.log /tmp/ssh.log /etc/cron.d/root
  mkdir -p /boot/config/plugins/shive/schedules /boot/config/plugins/shive/state /boot/config/plugins/dynamix \
           /var/local/shive/state /var/local/shive/locks /var/local/shive/restore /var/log/shive \
           /var/local/emhttp /var/log/plugins /etc/cron.d /usr/local/sbin /usr/local/emhttp/webGui/scripts /usr/local/emhttp/plugins
  printf 'timeZone="Europe/Berlin"\n' > /boot/config/ident.cfg
  printf 'mdState="STARTED"\ncsrf_token="TOKEN123"\n' > /var/local/emhttp/var.ini
  printf '#!/bin/bash\necho "NOTIFY $*" >> /tmp/notify.log\n' > /usr/local/emhttp/webGui/scripts/notify
  chmod +x /usr/local/emhttp/webGui/scripts/notify
  : > /var/log/plugins/shive.plg; : > /var/log/plugins/dynamix.plg
  # update_cron behaving like Unraid's: only dirs named after installed .plg files
  cat > /usr/local/sbin/update_cron <<'EOF'
#!/bin/bash
: > /etc/cron.d/root
for plg in /var/log/plugins/*.plg; do [ -e "$plg" ] || continue; n=$(basename "$plg" .plg)
  for f in /boot/config/plugins/$n/*.cron; do [ -e "$f" ] && cat "$f" >> /etc/cron.d/root; done; done
EOF
  chmod +x /usr/local/sbin/update_cron
  rm -rf /usr/local/emhttp/plugins/shive; ln -s "$SRC" /usr/local/emhttp/plugins/shive
  echo '{}' > /tmp/fakedocker.json
}
A() { php "$HERE/apitest.php" "$@" 2>/dev/null; }
php_save() { php -r "require '$SRC/include/config.php'; \$r=shive_schedule_save($1); echo \$r['ok'] ? \$r['schedule']['id'] : 'ERR:'.implode(';',\$r['errors']);"; }
S="$SRC/scripts"
LOGDIR_T="/var/log/shive/abcdef"   # a schedule-id-shaped dir: housekeeping only touches those

reset
zfs create pin && zfs create pin/appdata && zfs create pin/appdata/paperless && zfs create pin/appdata/grafana
zfs create minikeg && zfs create minikeg/backup && zfs create tank && zfs create tank/backup
echo "v1" > /mnt/pin/appdata/config.txt; echo "db" > /mnt/pin/appdata/paperless/db.sqlite
mkdir -p /mnt/user/appdata && ln -sfn /mnt/pin/appdata/paperless /mnt/user/appdata/paperless
docker_default() { cat > /tmp/fakedocker.json <<'EOF'
{"paperless":{"running":true,"mounts":[{"Type":"bind","Source":"/mnt/user/appdata/paperless","Destination":"/data"}]},
 "grafana":{"running":true,"mounts":[{"Type":"bind","Source":"/mnt/pin/appdata/grafana","Destination":"/g"}]},
 "stopped1":{"running":false,"mounts":[{"Type":"bind","Source":"/mnt/pin/appdata/paperless","Destination":"/x"}]},
 "unrelated":{"running":true,"mounts":[{"Type":"bind","Source":"/mnt/tank/media","Destination":"/m"}]}}
EOF
}
docker_default

sec "schedules, ids, names, cron"
ID=$(php_save '["name"=>"pin/appdata – Daten (täglich)","datasets"=>["pin/appdata"],"recursive"=>true,"docker_aware"=>true,
  "local_target"=>["enabled"=>true,"dataset"=>"minikeg/backup"],
  "remote_target"=>["enabled"=>true,"host"=>"fakehost","user"=>"root","port"=>22,"dataset"=>"tank/backup","own_schedule"=>true,"frequency"=>"weekly","time"=>"04:00","weekday"=>0],
  "retention"=>["source"=>["mode"=>"gfs","hourly"=>0,"daily"=>2,"weekly"=>1,"monthly"=>1],"local"=>["mode"=>"gfs","daily"=>7,"weekly"=>4,"monthly"=>3],"remote"=>["mode"=>"gfs","daily"=>7,"weekly"=>4,"monthly"=>3]]]')
check "schedule saved with free-form name, id=$ID"      "[[ '$ID' =~ ^[0-9a-f]{6}$ ]]"
check "file is keyed by id"                              "[ -f /boot/config/plugins/shive/schedules/$ID.json ]"
check "id registered in used_ids"                        "grep -qx $ID /boot/config/plugins/shive/used_ids"
check "cron: snapshot line with --no-send-remote"        "grep -q 'shive-run $ID --no-send-remote' /etc/cron.d/root"
check "cron: separate send-only remote line"             "grep -q 'shive-run $ID --send-only remote' /etc/cron.d/root"
check "cron: no fallback file when primary works"        "[ ! -f /boot/config/plugins/dynamix/shive.cron ]"
check "forged id in request is not adopted"              "[ \"\$(php_save '[\"id\"=>\"abcdef\",\"name\"=>\"x\",\"datasets\"=>[\"pin/appdata\"]]')\" != abcdef ]"
ID2=$(php_save '["name"=>"pin/appdata – Daten (täglich)","datasets"=>["pin/appdata/grafana"]]')
check "duplicate display name allowed, distinct id"      "[ '$ID2' != '$ID' ] && [[ '$ID2' =~ ^[0-9a-f]{6}$ ]]"
check "exclude_props reduced to one entry stays one"     "[ \"\$(php -r \"require '$SRC/include/config.php'; \\\$s=shive_schedule_load('$ID'); \\\$s['exclude_props']=['mountpoint']; \\\$r=shive_schedule_save(\\\$s); echo count(\\\$r['schedule']['exclude_props']);\")\" = 1 ]"
php -r "require '$SRC/include/config.php'; \$s=shive_schedule_load('$ID'); \$s['exclude_props']=['mountpoint','canmount','sharenfs','sharesmb']; shive_schedule_save(\$s);" >/dev/null
check "invalid name rejected"                            "A POST 'op=schedule_save&schedule={\"name\":\"\",\"datasets\":[\"pin/appdata\"]}' | jq -e '.ok==false'"
check "csrf rejected"                                    "A POST 'op=schedules' nocsrf | jq -e '.ok==false'"
check "resolve by name (cli convenience)"                "[ \"\$(php $SRC/include/cli.php schedule-get 'pin/appdata – Daten (täglich)' | jq -r .id)\" = $ID ] || [ \"\$(php $SRC/include/cli.php schedule-get 'pin/appdata – Daten (täglich)' | jq -r .id)\" = $ID2 ]"

sec "input validation (config comes from a form; keep it to shapes zfs/ssh accept)"
val() { php -r "require '$SRC/include/config.php'; \$r=shive_schedule_save($1); echo \$r['ok']?'ok':'rejected';"; }
check "source dataset: path traversal rejected"           "[ \"\$(val '[\"name\"=>\"v\",\"datasets\"=>[\"../../etc\"]]')\" = rejected ]"
check "source dataset: shell metacharacters rejected"     "[ \"\$(val '[\"name\"=>\"v\",\"datasets\"=>[\"pin/a; rm -rf /\"]]')\" = rejected ]"
check "local backup root validated like a source"         "[ \"\$(val '[\"name\"=>\"v\",\"datasets\"=>[\"pin/appdata\"],\"local_target\"=>[\"enabled\"=>true,\"dataset\"=>\"m/b; id\"]]')\" = rejected ]"
check "remote root validated like a source"               "[ \"\$(val '[\"name\"=>\"v\",\"datasets\"=>[\"pin/appdata\"],\"remote_target\"=>[\"enabled\"=>true,\"host\"=>\"h\",\"dataset\"=>\"t/b\$(id)\"]]')\" = rejected ]"
check "remote host rejected if not hostname-shaped"       "[ \"\$(val '[\"name\"=>\"v\",\"datasets\"=>[\"pin/appdata\"],\"remote_target\"=>[\"enabled\"=>true,\"host\"=>\"h; id\",\"dataset\"=>\"t/b\"]]')\" = rejected ]"
check "remote port must be in range"                      "[ \"\$(val '[\"name\"=>\"v\",\"datasets\"=>[\"pin/appdata\"],\"remote_target\"=>[\"enabled\"=>true,\"host\"=>\"h\",\"dataset\"=>\"t/b\",\"port\"=>99999]]')\" = rejected ]"
check "target inside its own source rejected"             "[ \"\$(val '[\"name\"=>\"v\",\"datasets\"=>[\"pin/appdata\"],\"local_target\"=>[\"enabled\"=>true,\"dataset\"=>\"pin/appdata/b\"]]')\" = rejected ]"
check "custom cron: only cron's own characters (no newline, no shell)" "[ \"\$(val '[\"name\"=>\"v\",\"datasets\"=>[\"pin/appdata\"],\"frequency\"=>\"custom\",\"cron\"=>\"0 3 * * 1;id\"]')\" = rejected ] && [ \"\$(val '[\"name\"=>\"v\",\"datasets\"=>[\"pin/appdata\"],\"frequency\"=>\"custom\",\"cron\"=>\"0 3 * *\\n*\"]')\" = rejected ]"
check "time, weekday and frequency are checked server-side" "[ \"\$(val '[\"name\"=>\"v\",\"datasets\"=>[\"pin/appdata\"],\"time\"=>\"25:61\"]')\" = rejected ] && [ \"\$(val '[\"name\"=>\"v\",\"datasets\"=>[\"pin/appdata\"],\"frequency\"=>\"weekly\",\"weekday\"=>9]')\" = rejected ] && [ \"\$(val '[\"name\"=>\"v\",\"datasets\"=>[\"pin/appdata\"],\"frequency\"=>\"often\"]')\" = rejected ]"
check "a target's own send schedule is checked the same way" "[ \"\$(val '[\"name\"=>\"v\",\"datasets\"=>[\"pin/appdata\"],\"local_target\"=>[\"enabled\"=>true,\"dataset\"=>\"minikeg/b\",\"own_schedule\"=>true,\"frequency\"=>\"custom\",\"cron\"=>\"x\"]]')\" = rejected ]"
check "exclude properties: property names only"           "[ \"\$(val '[\"name\"=>\"v\",\"datasets\"=>[\"pin/appdata\"],\"exclude_props\"=>[\"mountpoint\",\"*\"]]')\" = rejected ] && [ \"\$(val '[\"name\"=>\"v-ok\",\"datasets\"=>[\"pin/appdata\"],\"exclude_props\"=>[\"mountpoint\",\"com.sun:auto-snapshot\"],\"frequency\"=>\"custom\",\"cron\"=>\"*/15 1-5 * * mon-fri\"]')\" = ok ]"
check "legitimate remote config still accepted"           "[ \"\$(val '[\"name\"=>\"v-ok\",\"datasets\"=>[\"pin/appdata\"],\"remote_target\"=>[\"enabled\"=>true,\"host\"=>\"my-nas-01.local\",\"user\"=>\"root\",\"port\"=>2222,\"dataset\"=>\"tank/backups\"]]')\" = ok ]"
for f in /boot/config/plugins/shive/schedules/*.json; do
  grep -q '"name": *"v-ok"' "$f" 2>/dev/null && rm -f "$f"
done
php "$SRC/include/cli.php" cron-write >/dev/null 2>&1

sec "cron fallback when installed under another .plg name"
rm -f /var/log/plugins/shive.plg; : > /var/log/plugins/shive-local.plg
php "$SRC/include/cli.php" cron-write
check "entry still reaches /etc/cron.d/root via fallback"  "grep -q 'shive-run $ID' /etc/cron.d/root"
check "fallback file was created"                        "[ -f /boot/config/plugins/dynamix/shive.cron ]"
rm -f /var/log/plugins/shive-local.plg; : > /var/log/plugins/shive.plg; php "$SRC/include/cli.php" cron-write
check "fallback removed again when primary works"        "[ ! -f /boot/config/plugins/dynamix/shive.cron ]"

sec "housekeeping and idempotence (RAM growth, flash wear)"
M1=$(stat -c %Y /boot/config/plugins/shive/shive.cron 2>/dev/null || echo 0)
sleep 1.1; php "$SRC/include/cli.php" cron-write >/dev/null 2>&1
check "cron-write does not rewrite flash when unchanged"   "[ \"\$(stat -c %Y /boot/config/plugins/shive/shive.cron)\" = '$M1' ]"
mkdir -p "$LOGDIR_T"; for i in $(seq 1 230); do touch -d "-$i minutes" "$LOGDIR_T/old-$i.log"; done
for i in $(seq 1 70); do touch -d "-$i minutes" /var/local/shive/state/housekeep$i.done.json; done
$S/shive-recover --quiet >/dev/null 2>&1
check "run logs are capped, newest kept"                   "[ \"\$(ls '$LOGDIR_T' | wc -l)\" -le 200 ] && [ -f '$LOGDIR_T/old-1.log' ]"
check "retired state files are capped, newest kept"        "[ \"\$(ls /var/local/shive/state/*.done.json 2>/dev/null | wc -l)\" -le 50 ] && [ -f /var/local/shive/state/housekeep1.done.json ]"
rm -rf "$LOGDIR_T" /var/local/shive/state/housekeep*.done.json

sec "static rules"
# `... | grep -q` under pipefail: grep exits at the first match, the writer can get SIGPIPE, and
# the pipeline then reports failure although grep matched (the 2026-09-24 intermittent failure).
check "no grep -q inside a pipeline in any script"           "! grep -rn '|[[:space:]]*(\\?grep -[a-zA-Z]*q' $S $S/lib | grep -v '^[^:]*:[0-9]*:[[:space:]]*#'"

# Unraid's upgradepkg skips a package that `sort -V` ranks older, and it ranks 2026.11.26a BELOW
# 2026.11.26 - without --reinstall a same-day re-release would leave the old code running.
check "plg installs the package with --reinstall"              "grep -q 'Run=\"upgradepkg --install-new --reinstall\"' $REPO/shive.plg"

sec "the snapshot tag prefix is derived in PHP only"
check "run, send and prune all read .tag_prefix"           "[ \"\$(grep -c 'tag_prefix' $S/shive-run $S/shive-send $S/shive-prune | grep -c ':[1-9]')\" = 3 ]"
check "no script rebuilds the prefix from a literal"       "! grep -qE 'PREFIX=\"shive-' $S/shive-run $S/shive-send $S/shive-prune"

sec "target root: local/remote fields take a root, not the literal destination"
check "root missing is reported"                          "A POST 'op=target_parent_status&dataset=minikeg/fresh&target=local' | jq -e '.exists==false and .root==\"minikeg/fresh\"'"
check "create makes it exist"                              "A POST 'op=target_parent_create&dataset=minikeg/fresh&target=local' | jq -e '.ok' && zfs list -H -o name minikeg/fresh"
check "status now reports it exists"                       "A POST 'op=target_parent_status&dataset=minikeg/fresh&target=local' | jq -e '.exists'"
zfs destroy minikeg/fresh >/dev/null 2>&1
check "remote probes need POST (they contact another host)" "A GET 'op=test_remote&spec=ssh://root@h:22/p/b' | jq -e '.ok==false and .error==\"POST\"' && A GET 'op=target_parent_status&dataset=x&target=local' | jq -e '.error==\"POST\"'"

sec "catch-up: a never-run schedule is not \"infinitely overdue\" (field bug 2026-09-11)"
IDC=$(php_save '["name"=>"Nightly","datasets"=>["pin/appdata"],"frequency"=>"daily","time"=>"00:00"]')
check "fresh schedule has a created timestamp"             "[ \"\$(jq -r .created /boot/config/plugins/shive/schedules/$IDC.json)\" -gt 0 ]"
STATE_BEFORE="/boot/config/plugins/shive/state/$IDC.last.json"
php "$SRC/include/cli.php" catchup >/dev/null 2>&1; sleep 0.3
check "never-run schedule does NOT fire on the very next boot" "[ ! -f '$STATE_BEFORE' ]"
php -r "require '$SRC/include/config.php'; \$d=json_decode(file_get_contents(shive_schedule_file('$IDC')),true); \$d['created']=time()-2*86400; file_put_contents(shive_schedule_file('$IDC'), json_encode(\$d));"
php "$SRC/include/cli.php" catchup >/dev/null 2>&1; sleep 1.5
check "but IS caught up once truly overdue since creation" "[ -f '$STATE_BEFORE' ] && jq -e '.status' '$STATE_BEFORE' >/dev/null"
zfs destroy -r pin/appdata@shive-$IDC-$(date +%d%m%Y-%H%M) 2>/dev/null   # the real catchup run's own snapshot
zfs list -H -t snapshot -o name -d 1 pin/appdata | grep "shive-$IDC-" | while read -r sn; do zfs destroy "$sn" 2>/dev/null; done
php -r "require '$SRC/include/config.php'; shive_schedule_delete('$IDC');" >/dev/null 2>&1
: > /tmp/notify.log   # the "truly overdue" sub-case above ran a real job and sent its own
                       # success notification - don't let it pollute a later section's count

sec "docker-aware run, local replication, bookmarks"
: > /tmp/docker.log
$S/shive-run $ID >/dev/null 2>&1; RC=$?
check "run rc=0"                                          "[ $RC = 0 ]"
check "stopped only running+linked (paperless,grafana)"   "[ \"\$(grep -c '^stop' /tmp/docker.log)\" = 2 ] && ! grep -q '^stop.*stopped1' /tmp/docker.log && ! grep -q '^stop.*unrelated' /tmp/docker.log"
check "restarted the same set"                            "[ \"\$(grep -c '^start' /tmp/docker.log)\" = 2 ]"
check "containers running afterwards"                     "jq -e '.paperless.running and .grafana.running' /tmp/fakedocker.json"
check "snapshot on source (parent + child)"               "zfs list -H -t snapshot -o name -r pin/appdata | grep -c shive-$ID- | grep -qx 3"
check "snapshot arrived on local target"                  "zfs list -H -t snapshot -o name -d 1 minikeg/backup/appdata | grep -q shive-$ID-"
check "target received readonly=on"                       "[ \"\$(zfs get -H -o value readonly minikeg/backup/appdata)\" = on ]"
check "remote NOT sent (own schedule, even on a manual run)" "! zfs list -H -o name tank/backup/appdata"
check "bookmark on every dataset of the tree"             "[ \"\$(zfs list -H -t bookmark -o name -r pin/appdata | grep -c bm-)\" = 3 ]"
check "exactly one success notification"                  "[ \"\$(grep -c success /tmp/notify.log)\" = 1 ]"
check "no bogus resume-FAILED alert (finalize ordering)"  "! grep -q 'resume FAILED' /tmp/notify.log"
check "last status keyed by id"                           "jq -e '.status==\"success\"' /boot/config/plugins/shive/state/$ID.last.json"
sleep 2; $S/shive-run $ID >/dev/null 2>&1
check "second run is incremental -I"                      "grep -q 'incremental base: @' /var/log/shive/$ID/*.log"
check "shive-send output landed in the run log"           "grep -q 'send: zfs send' /var/log/shive/$ID/*.log"

sec "send-only remote through ssh"
STOPS_BEFORE=$(grep -c '^stop' /tmp/docker.log)
$S/shive-run $ID --send-only remote >/dev/null 2>&1; RC=$?
check "send-only rc=0"                                    "[ $RC = 0 ]"
check "no snapshot taken, no docker touched"              "! grep -q 'phase: SNAPSHOT$' /var/log/shive/$ID/*send-remote.log && [ \"\$(grep -c '^stop' /tmp/docker.log)\" = $STOPS_BEFORE ]"
check "remote has the snapshots"                          "[ \"\$(zfs list -H -t snapshot -o name -d 1 tank/backup/appdata | grep -c shive-)\" -ge 1 ]"
check "own status file for the send-only run"             "[ -f /boot/config/plugins/shive/state/$ID.send-remote.last.json ]"
$S/shive-run $ID --send-only remote >/dev/null 2>&1
check "re-run is a no-op (already on target)"             "grep -q 'nothing to send' \$(ls -t /var/log/shive/$ID/*send-remote.log | head -1)"
check "tile merges send-only status"                      "jq -e '.schedules[]|select(.id==\"$ID\")|.last.sends.remote.status==\"ok\"' /var/local/shive/status.json"

sec "root semantics are consistent everywhere (PHP helper vs. shell target_for)"
check "shive_target_for appends basename unconditionally"  "[ \"\$(php -r \"require '$SRC/include/config.php'; echo shive_target_for('minikeg/backup','pin/appdata');\")\" = minikeg/backup/appdata ]"
check "prune_preview targets <root>/<basename>, not the root" "A GET \"op=prune_preview&id=$ID\" | jq -e '.preview|keys|any(.==\"local:minikeg/backup/appdata\")'"
check "snapshot_locations maps to <root>/<basename>"       "php -r \"require '$SRC/include/config.php'; \\\$l=shive_snapshot_locations('pin/appdata','shive-$ID-01012026-0000'); echo implode(',', array_column(\\\$l,'dataset'));\" | grep -q 'minikeg/backup/appdata'"
check "single-dataset schedule uses the same rule as multi" "php -r \"require '$SRC/include/config.php'; \\\$s=shive_schedule_load('$ID'); exit(count(\\\$s['datasets'])===1 && shive_target_for(\\\$s['local_target']['dataset'],\\\$s['datasets'][0])==='minikeg/backup/appdata' ? 0 : 1);\""

sec "retention, important flag, propagation"
for i in 1 2; do sleep 3; $S/shive-run $ID --no-prune >/dev/null 2>&1; done
OLD=$(zfs list -H -t snapshot -o name -s creation -d 1 pin/appdata | head -1)
$S/shive-snapshot flag --snapshot "$OLD" --recursive >/dev/null 2>&1
check "flag on source parent+child"                       "[ \"\$(zfs get -H -o value shive:important $OLD)\" = 1 ] && [ \"\$(zfs get -H -o value shive:important pin/appdata/paperless@${OLD#*@})\" = 1 ]"
check "flag propagated to local target"                   "[ \"\$(zfs get -H -o value shive:important minikeg/backup/appdata@${OLD#*@})\" = 1 ]"
check "flag propagated to remote"                         "[ \"\$(zfs get -H -o value shive:important tank/backup/appdata@${OLD#*@})\" = 1 ]"
check "prune keeps important, still uses a daily slot"    "$S/shive-prune --sched $ID --location source --dataset pin/appdata --json | jq -e '(.reasons[\"${OLD#*@}\"]==\"important\") and ([.reasons[]|select(test(\"daily\"))]|length>=1)'"
$S/shive-prune --sched $ID --location source --dataset pin/appdata --recursive >/dev/null 2>&1
check "important survived the real prune"                 "zfs list -H -o name $OLD"
zfs inherit shive:important "tank/backup/appdata@${OLD#*@}" 2>/dev/null
$S/shive-run $ID --send-only remote >/dev/null 2>&1
check "sync_flags re-applies source flag to remote"       "[ \"\$(zfs get -H -o value shive:important tank/backup/appdata@${OLD#*@})\" = 1 ]"
$S/shive-snapshot flag --snapshot "minikeg/backup/appdata@${OLD#*@}" --recursive >/dev/null 2>&1   # idempotent, from target side
$S/shive-snapshot unflag --snapshot "$OLD" --recursive >/dev/null 2>&1
check "unflag propagated everywhere"                      "[ \"\$(zfs get -H -o value shive:important minikeg/backup/appdata@${OLD#*@})\" = - ] && [ \"\$(zfs get -H -o value shive:important tank/backup/appdata@${OLD#*@})\" = - ]"
check "api snapshots exposes important flag"              "A GET 'op=snapshots&dataset=pin/appdata' | jq -e '.snapshots[0]|has(\"important\")'"
check "api schedule label resolves for hex ids"           "A GET 'op=snapshots&dataset=pin/appdata' | jq -e '[.snapshots[].schedule]|all(.!=null and (test(\"deleted\")|not))'"

sec "SIGTERM during a blocking docker stop (array-stop safety net)"
# A container that ignores SIGTERM makes `docker stop -t N` block for its full timeout. If the
# script's own signal handling were deferred until that foreground command returns (plain bash
# behaviour for a synchronous foreground command), a real array-stop's SIGTERM could sit queued
# behind it long enough for stopping_svcs' own unblockable SIGKILL escalation to fire first -
# the container would then never be resumed. Reproduces the exact 2026-09-11 field bug.
IDD=$(php_save '["name"=>"StubbornTest","datasets"=>["pin/appdata"],"docker_aware"=>true]')
cat > /tmp/fakedocker.json <<EOF
{"stubborn":{"running":true,"stop_delay":6,"mounts":[{"Type":"bind","Source":"/mnt/user/appdata/app","Destination":"/data"}]}}
EOF
mkdir -p /mnt/pin/appdata/app; rm -f /mnt/user/appdata/app; ln -sfn /mnt/pin/appdata/app /mnt/user/appdata/app
T0=$(date +%s)
$S/shive-run $IDD --no-send --no-prune --force >/tmp/sigterm-test.log 2>&1 &
RUNPID=$!; sleep 1.5; kill -TERM $RUNPID 2>/dev/null; wait $RUNPID 2>/dev/null
ELAPSED=$(( $(date +%s) - T0 ))
check "signal handled promptly, not deferred behind docker stop (<4s, not ~6s)" "[ $ELAPSED -lt 4 ]"
check "trap fired and logged the abort"                    "grep -q 'signal received - aborting' /tmp/sigterm-test.log"
check "container was resumed despite the abort"            "jq -e '.stubborn.running' /tmp/fakedocker.json"
# The backgrounded docker stop inherits the schedule's flock fd. If it isn't closed in the child,
# a killed run leaves an orphan holding the lock until it exits, and the NEXT scheduled run is
# silently skipped with "another job holds lock" - a backup that never happens and never errors.
python3 -c "import json;d=json.load(open('/tmp/fakedocker.json'));d['stubborn']['running']=True;json.dump(d,open('/tmp/fakedocker.json','w'))"
$S/shive-run $IDD --no-send --no-prune --force >/dev/null 2>&1 &
RP2=$!; sleep 1.5; kill -9 $RP2 2>/dev/null; sleep 0.5
check "killed run leaves no orphan holding the schedule lock" "$S/shive-run $IDD --no-send --no-prune --force 2>&1 | grep -q 'taken on pin/appdata'"
pkill -9 -f "$HERE/docker stop" 2>/dev/null; sleep 0.2
rm -f /mnt/user/appdata/app; docker_default

sec "manual snapshot deletion"
zfs snapshot -r pin/appdata@shive-$ID-99999999-9999 >/dev/null 2>&1
check "destroy needs --yes"                               "! $S/shive-snapshot destroy --snapshot pin/appdata@shive-$ID-99999999-9999"
check "destroy dry-run deletes nothing"                   "$S/shive-snapshot destroy --snapshot pin/appdata@shive-$ID-99999999-9999 --yes --dry-run && zfs list -H -o name pin/appdata@shive-$ID-99999999-9999"
zfs clone pin/appdata@shive-$ID-99999999-9999 pin/klon >/dev/null 2>&1; zfs set clones=pin/klon pin/appdata@shive-$ID-99999999-9999 >/dev/null 2>&1
check "destroy refuses while a clone exists"              "$S/shive-snapshot destroy --snapshot pin/appdata@shive-$ID-99999999-9999 --yes 2>&1 | grep -q 'still has clones'"
zfs inherit clones pin/appdata@shive-$ID-99999999-9999 >/dev/null 2>&1; zfs destroy pin/klon >/dev/null 2>&1
check "api delete needs confirm"                          "A POST 'op=snapshot_delete&snapshot=pin/appdata@shive-$ID-99999999-9999' | jq -e '.ok==false'"
zfs snapshot -r pin/appdata@shive-$ID-88888888-8888 >/dev/null 2>&1; zfs destroy pin/appdata@shive-$ID-88888888-8888 >/dev/null 2>&1
$S/shive-prune --sched $ID --location source --dataset pin/appdata --recursive >/dev/null 2>&1
check "orphaned child snapshot swept by recursive prune"  "! zfs list -H -o name pin/appdata/paperless@shive-$ID-88888888-8888"
check "api delete recursive works"                        "A POST 'op=snapshot_delete&snapshot=pin/appdata@shive-$ID-99999999-9999&recursive=1&confirm=1' | jq -e '.ok' && ! zfs list -H -o name pin/appdata/paperless@shive-$ID-99999999-9999"

sec "multi-dataset schedule + partial source availability"
zfs create pin/media >/dev/null 2>&1; zfs create pin/docs >/dev/null 2>&1
echo m > /mnt/pin/media/m.txt; echo d > /mnt/pin/docs/d.txt
IDM=$(php_save '["name"=>"Multi","datasets"=>["pin/appdata","pin/media","pin/docs"],"recursive"=>true,
  "local_target"=>["enabled"=>true,"dataset"=>"minikeg/multi"]]')
zfs create minikeg/multi >/dev/null 2>&1
$S/shive-run $IDM --no-prune >/dev/null 2>&1
check "each source got its own <root>/<basename> target"  "zfs list -H -o name -r minikeg/multi | grep -qx minikeg/multi/appdata && zfs list -H -o name -r minikeg/multi | grep -qx minikeg/multi/media && zfs list -H -o name -r minikeg/multi | grep -qx minikeg/multi/docs"
SNM=$(zfs list -H -t snapshot -o name -d 1 pin/media | head -1)
$S/shive-snapshot flag --snapshot "$SNM" --recursive >/dev/null 2>&1
check "flag lands on the matching target only"            "[ \"\$(zfs get -H -o value shive:important minikeg/multi/media@${SNM#*@})\" = 1 ] && [ \"\$(zfs get -H -o value shive:important minikeg/multi/docs@${SNM#*@})\" = - ]"
check "prune_preview covers every source and target"      "A GET \"op=prune_preview&id=$IDM\" | jq -e '.preview|keys|length==6'"
# one source removed must not stop the others being backed up
zfs destroy -r pin/docs >/dev/null 2>&1
sleep 3; $S/shive-run $IDM --no-prune >/tmp/partial.log 2>&1
# assert on this run's own output, not on last.json: under load the suite can race the status
# file, and the log is what the run itself actually did
check "missing source is skipped, others still snapshot"  "grep -q \"source dataset 'pin/docs' does not exist - skipped\" /tmp/partial.log && grep -q 'continuing with 2 of 3 source datasets' /tmp/partial.log"
check "the remaining sources did get a fresh snapshot"    "grep -q 'taken on pin/appdata pin/media' /tmp/partial.log"
check "all sources gone is still a hard failure"          "zfs destroy -r pin/media >/dev/null 2>&1; php -r \"require '$SRC/include/config.php'; \\\$s=shive_schedule_load('$IDM'); \\\$s['datasets']=['pin/media','pin/docs']; shive_schedule_save(\\\$s);\"; $S/shive-run $IDM --no-prune >/dev/null 2>&1; jq -e '.status==\"failed\"' /boot/config/plugins/shive/state/$IDM.last.json"
zfs destroy -r minikeg/multi >/dev/null 2>&1
php -r "require '$SRC/include/config.php'; shive_schedule_delete('$IDM');" >/dev/null 2>&1

sec "dataset exclusions: snapshot-level and per target (additive)"
zfs create pin/appdata/models >/dev/null 2>&1; zfs create pin/appdata/cache >/dev/null 2>&1
zfs create minikeg/excl >/dev/null 2>&1; zfs create tank/excl >/dev/null 2>&1
IDE=$(php_save '["name"=>"Excl","datasets"=>["pin/appdata"],"recursive"=>true,
  "exclude_datasets"=>["pin/appdata/models"],
  "local_target"=>["enabled"=>true,"dataset"=>"minikeg/excl"],
  "remote_target"=>["enabled"=>true,"host"=>"fakehost","user"=>"root","port"=>22,"dataset"=>"tank/excl","exclude_datasets"=>["pin/appdata/cache"]]]')
$S/shive-run $IDE --no-prune >/dev/null 2>&1
check "snapshot-excluded dataset gets no snapshot"        "! zfs list -H -t snapshot -o name -d 1 pin/appdata/models | grep -q shive-$IDE-"
check "included children do get one"                      "zfs list -H -t snapshot -o name -d 1 pin/appdata/cache | grep -q shive-$IDE-"
check "one atomic point in time for the whole run"        "[ \"\$(zfs list -H -p -o name,creation -t snapshot -r pin/appdata | grep shive-$IDE- | awk '{print \$2}' | sort -u | wc -l)\" = 1 ]"
check "local target: snapshot exclusion applies"          "! zfs list -H -o name -r minikeg/excl | grep -q '/models$'"
check "local target: keeps what only remote excludes"     "zfs list -H -o name -r minikeg/excl | grep -q '/cache$'"
check "remote target: its own exclusion is additive"      "! zfs list -H -o name -r tank/excl | grep -qE '/(models|cache)$'"
check "remote target still gets the rest"                 "zfs list -H -o name -r tank/excl | grep -q '/appdata$'"
excl_save() { php -r "require '$SRC/include/config.php'; require '$SRC/include/zfs.php'; \$r=shive_schedule_save($1); echo \$r['ok']?'ok':'rejected';"; }
check "exclusion outside the sources rejected"            "[ \"\$(excl_save '[\"name\"=>\"e1\",\"datasets\"=>[\"pin/appdata\"],\"recursive\"=>true,\"exclude_datasets\"=>[\"tank/elsewhere\"]]')\" = rejected ]"
check "misspelled exclusion rejected (would exclude nothing)" "[ \"\$(excl_save '[\"name\"=>\"e2\",\"datasets\"=>[\"pin/appdata\"],\"recursive\"=>true,\"exclude_datasets\"=>[\"pin/appdata/modelz\"]]')\" = rejected ]"
check "excluding a source dataset itself rejected"        "[ \"\$(excl_save '[\"name\"=>\"e3\",\"datasets\"=>[\"pin/appdata\"],\"recursive\"=>true,\"exclude_datasets\"=>[\"pin/appdata\"]]')\" = rejected ]"
check "exclusions on a non-recursive schedule rejected"   "[ \"\$(excl_save '[\"name\"=>\"e4\",\"datasets\"=>[\"pin/appdata\"],\"recursive\"=>false,\"exclude_datasets\"=>[\"pin/appdata/cache\"]]')\" = rejected ]"
check "effective list is derived, never persisted"        "! grep -q exclude_effective /boot/config/plugins/shive/schedules/$IDE.json"
php -r "require '$SRC/include/config.php'; shive_schedule_delete('$IDE');" >/dev/null 2>&1
zfs destroy -r pin/appdata/models >/dev/null 2>&1; zfs destroy -r pin/appdata/cache >/dev/null 2>&1
zfs destroy -r minikeg/excl >/dev/null 2>&1; zfs destroy -r tank/excl >/dev/null 2>&1

# an exclusion on one target only, later promoted to the snapshot level
zfs create pin/appdata/models >/dev/null 2>&1; echo m > /mnt/pin/appdata/models/big
zfs create minikeg/excl >/dev/null 2>&1; zfs create tank/excl >/dev/null 2>&1
IDX=$(php_save '["name"=>"Excl","datasets"=>["pin/appdata"],"recursive"=>true,
  "local_target"=>["enabled"=>true,"dataset"=>"minikeg/excl"],
  "remote_target"=>["enabled"=>true,"host"=>"fakehost","user"=>"root","port"=>22,"dataset"=>"tank/excl",
                    "exclude_datasets"=>["pin/appdata/models"]]]')
$S/shive-run $IDX --no-prune >/dev/null 2>&1
check "target-only exclusion still snapshots the dataset"  "zfs list -H -o name pin/appdata/models@\$(zfs list -H -t snapshot -o name -d 1 pin/appdata | tail -1 | sed 's/.*@//')"
check "excluded only on the target that asked for it"      "zfs list -H -o name -r minikeg/excl | grep -q models && ! zfs list -H -o name -r tank/excl | grep -q models"
check "everything else reached both targets"               "zfs list -H -o name -r tank/excl | grep -q paperless && zfs list -H -o name -r minikeg/excl | grep -q paperless"
# promote it to a snapshot-level exclusion: now nothing anywhere
php -r "require '$SRC/include/config.php'; \$x=shive_schedule_load('$IDX'); \$x['exclude_datasets']=['pin/appdata/models']; \$x['remote_target']['exclude_datasets']=[]; shive_schedule_save(\$x);"
zfs destroy -r minikeg/excl >/dev/null 2>&1; zfs destroy -r tank/excl >/dev/null 2>&1
zfs create minikeg/excl >/dev/null 2>&1; zfs create tank/excl >/dev/null 2>&1
sleep 2; $S/shive-run $IDX --no-prune >/tmp/excl.log 2>&1
check "snapshot-level exclusion skips the snapshot itself"  "grep -q 'excluded from snapshot: pin/appdata/models' /tmp/excl.log"
check "and reaches neither target"                          "! zfs list -H -o name -r minikeg/excl | grep -q models && ! zfs list -H -o name -r tank/excl | grep -q models"
sleep 2; $S/shive-run $IDX --no-prune >/tmp/excl2.log 2>&1
check "per-dataset path still goes incremental on re-run"   "grep -q 'incremental base: @' /tmp/excl2.log && ! grep -q 'ERROR' /tmp/excl2.log"
zfs create pin/appdata/brandnew >/dev/null 2>&1; echo b > /mnt/pin/appdata/brandnew/x
sleep 2; $S/shive-run $IDX --no-prune >/tmp/excl3.log 2>&1
check "a child added later is picked up by a full send"     "zfs list -H -o name -r minikeg/excl | grep -q brandnew"
check "exclusions never fail the run"                       "jq -e '.status==\"success\"' /boot/config/plugins/shive/state/$IDX.last.json"
zfs destroy -r pin/appdata/models >/dev/null 2>&1; zfs destroy -r pin/appdata/brandnew >/dev/null 2>&1
zfs destroy -r minikeg/excl >/dev/null 2>&1; zfs destroy -r tank/excl >/dev/null 2>&1
php -r "require '$SRC/include/config.php'; shive_schedule_delete('$IDX');" >/dev/null 2>&1
: > /tmp/notify.log

sec "dry-run with exclusions must actually show what would be sent (field bug 2026-09-15)"
zfs create pin/appdata/models >/dev/null 2>&1; echo m > /mnt/pin/appdata/models/x
zfs create minikeg/dryex >/dev/null 2>&1    # root only - the per-dataset target under it never existed
IDD2=$(php_save '["name"=>"DryExcl","datasets"=>["pin/appdata"],"recursive"=>true,
  "local_target"=>["enabled"=>true,"dataset"=>"minikeg/dryex","exclude_datasets"=>["pin/appdata/models"]]]')
$S/shive-run $IDD2 --dry-run >/tmp/dryex.log 2>&1
check "dry-run with exclusions actually logs what would send"  "grep -q 'DRY-RUN: zfs send pin/appdata@' /tmp/dryex.log"
check "dry-run correctly shows the exclusion taking effect"    "grep -q 'excluded from local send: pin/appdata/models' /tmp/dryex.log"
check "dry-run prune does not crash on a never-created target" "grep -q 'dataset does not exist yet - nothing to prune' /tmp/dryex.log && ! grep -q FATAL /tmp/dryex.log"
check "run still reports success, not warning"                 "grep -q 'run finished: success' /tmp/dryex.log"
# same target for real now, then prune it directly - must classify normally, not crash
$S/shive-run $IDD2 --no-prune >/dev/null 2>&1
check "prune on a freshly-created real target works"           "$S/shive-prune --sched $IDD2 --location local --dataset minikeg/dryex/appdata --json | jq -e '.keep|length==1'"
zfs destroy -r pin/appdata/models >/dev/null 2>&1; zfs destroy -r minikeg/dryex >/dev/null 2>&1
php -r "require '$SRC/include/config.php'; shive_schedule_delete('$IDD2');" >/dev/null 2>&1

sec "replication base lost on the TARGET side (checked by GUID, explained in plain terms)"
# shive-send driven directly with explicitly named snapshots, so no case depends on the wall clock
IDB=$(php_save '["name"=>"BaseLoss","datasets"=>["pin/bl"],"recursive"=>false,"local_target"=>["enabled"=>true,"dataset"=>"minikeg/bl"]]')
P="shive-$IDB"
blsend() { $S/shive-send --sched $IDB --from "pin/bl@$1" --to local:minikeg/bl/bl > /tmp/bl.log 2>&1; }
blreset() { zfs destroy -r pin/bl >/dev/null 2>&1; zfs destroy -r minikeg/bl >/dev/null 2>&1; zfs create pin/bl; zfs create minikeg/bl; }
blreset
zfs snapshot pin/bl@$P-01010001-0001; blsend $P-01010001-0001
zfs destroy pin/bl@$P-01010001-0001; zfs snapshot pin/bl@$P-01010002-0002; blsend $P-01010002-0002
check "base gone on the source only: bookmark fallback still works"  "grep -q 'incremental base: bookmark' /tmp/bl.log && ! grep -q FATAL /tmp/bl.log"
blreset
zfs snapshot pin/bl@$P-02010001-0001; blsend $P-02010001-0001
zfs snapshot pin/bl@$P-02010002-0002; blsend $P-02010002-0002
zfs destroy pin/bl@$P-02010001-0001; zfs destroy pin/bl@$P-02010002-0002
zfs destroy minikeg/bl/bl@$P-02010002-0002
zfs snapshot pin/bl@$P-02010003-0003; blsend $P-02010003-0003
check "bookmark origin deleted on target: explained, not a raw zfs error" "grep -q 'no longer exists on the target' /tmp/bl.log && grep -q 'reset replication' /tmp/bl.log"
check "... and zfs receive was never even attempted"                  "! grep -q 'cannot receive' /tmp/bl.log"
blreset
zfs snapshot pin/bl@$P-03010001-0001; blsend $P-03010001-0001
zfs destroy pin/bl@$P-03010001-0001; zfs snapshot minikeg/bl/bl@manual-by-hand
zfs snapshot pin/bl@$P-03010002-0002; blsend $P-03010002-0002
check "foreign newer snapshot on target: its own, different explanation" "grep -q 'snapshot newer than the last one Shive sent' /tmp/bl.log"
blreset
zfs snapshot pin/bl@$P-04010001-0001; blsend $P-04010001-0001
zfs destroy pin/bl@$P-04010001-0001; zfs snapshot pin/bl@$P-04010001-0001
blsend $P-04010001-0001
check "same name, different snapshot: no false 'nothing to send'"    "grep -q 'different snapshot with the same name' /tmp/bl.log && ! grep -q 'nothing to send' /tmp/bl.log"
blreset
zfs snapshot pin/bl@$P-05010001-0001; blsend $P-05010001-0001; blsend $P-05010001-0001
check "genuine retry of the same snapshot is still 'nothing to send'" "grep -q 'nothing to send' /tmp/bl.log && ! grep -q FATAL /tmp/bl.log"
# the reason must reach the recorded error (notification + History tab), not only the log file
zfs destroy -r pin/bl >/dev/null 2>&1; zfs destroy -r minikeg/bl >/dev/null 2>&1; zfs create pin/bl; zfs create minikeg/bl
$S/shive-run $IDB --no-prune >/dev/null 2>&1
BO=$(zfs list -H -t snapshot -o name -d 1 pin/bl | tail -1 | sed 's/.*@//')
for sn in $(zfs list -H -t snapshot -o name -d 1 pin/bl | sed 's/.*@//'); do zfs destroy pin/bl@$sn; done
zfs snapshot pin/bl@$P-06010001-0001 >/dev/null; zfs destroy minikeg/bl/bl@$BO
zfs destroy pin/bl@$P-06010001-0001 >/dev/null
sleep 1; $S/shive-run $IDB --no-prune >/dev/null 2>&1
check "reason reaches the recorded error, not just the log"          "jq -e '.errors|any(test(\"no longer exists on the target\"))' /boot/config/plugins/shive/state/$IDB.last.json"
zfs destroy -r pin/bl >/dev/null 2>&1; zfs destroy -r minikeg/bl >/dev/null 2>&1
php -r "require '$SRC/include/config.php'; shive_schedule_delete('$IDB');" >/dev/null 2>&1
: > /tmp/notify.log

sec "progress of running jobs (include/progress.php)"
check "a finished run leaves no progress file behind"       "[ ! -e /var/local/shive/progress/$ID.send ]"
check "idle: the API reports no jobs"                       "A GET 'op=progress' | jq -e '.ok and .jobs==[]'"
IDG=$(php_save '["name"=>"Progress","datasets"=>["pin/pg"],"recursive"=>false,"local_target"=>["enabled"=>true,"dataset"=>"minikeg/pg"]]')
zfs create pin/pg; zfs create minikeg/pg; zfs snapshot pin/pg@shive-$IDG-03010001-0001
SHIVE_PROGRESS=/tmp/prog.send SHIVE_PROGRESS_STEP=2/3 $S/shive-send --sched $IDG --from "pin/pg@shive-$IDG-03010001-0001" --to local:minikeg/pg/pg > /tmp/pg.log 2>&1
check "shive-send with SHIVE_PROGRESS: #start line + zfs send -vP report, send still ok" "head -1 /tmp/prog.send | grep -P '^#start\t[0-9]+\t[0-9]+\tpin/pg\t2/3\$' >/dev/null && grep -P '^size\t' /tmp/prog.send >/dev/null && ! grep -q FATAL /tmp/pg.log && zfs list minikeg/pg/pg@shive-$IDG-03010001-0001 >/dev/null"
check "...the report lines stay out of the log, errors would not" "! grep -P '^(full|size)\t' /tmp/pg.log >/dev/null"
php -r "require '$SRC/include/config.php'; shive_schedule_delete('$IDG');" >/dev/null 2>&1; zfs destroy -r pin/pg; zfs destroy -r minikeg/pg
NOW=$(date +%s)
printf '#start\t%s\t3000\ttank/x\t2/3\nincremental\t@a\ttank/x@b\t1000\nincremental\t@b\ttank/x@c\t2000\nsize\t3000\n00:00:04\t200\ttank/x@b\n00:00:05\t500\ttank/x@c\n' $((NOW - 10)) > /tmp/p1.send
PJ() { php -r 'require "'$SRC'/include/progress.php"; echo json_encode(shive_progress_finish('"$1"'));'; }
check "zfs send report: done = earlier snapshots + current bytes, pct, step, rate, eta" "PJ 'shive_progress_send(\"/tmp/p1.send\")' | jq -e '.done==1500 and .total==3000 and .pct==50 and .step==[2,3] and .item==\"tank/x\" and .rate>=130 and .rate<=170 and .eta>=8 and .eta<=12'"
printf 'x\r   1,000,000  10%%    1.00MB/s    0:00:09 (xfr#1, to-chk=1/2)\r      2000000B  20%%  1000000B/s    0:00:08  ' > /tmp/p1.sync
check "rsync progress2: the latest bytes against the dry run's total" "PJ 'shive_progress_rsync(\"/tmp/p1.sync\", 4000000, '$((NOW - 4))')' | jq -e '.done==2000000 and .pct==50 and .rate>=400000 and .eta>=3 and .eta<=6'"
check "rsync progress2 without a total: rsync's own percentage" "PJ 'shive_progress_rsync(\"/tmp/p1.sync\", 0, 0)' | jq -e '.pct==20 and .eta==null'"

sec "excluded dataset also excludes its container from stop/resume (field question 2026-09-24)"
zfs create pin/appdata/excltest >/dev/null 2>&1; echo x > /mnt/pin/appdata/excltest/x 2>/dev/null || true
mkdir -p /mnt/user/appdata; ln -sfn /mnt/pin/appdata/excltest /mnt/user/appdata/excltest 2>/dev/null
python3 -c "
import json
d = json.load(open('/tmp/fakedocker.json'))
d['excltest'] = {'running': True, 'mounts': [{'Type':'bind','Source':'/mnt/user/appdata/excltest','Destination':'/c'}]}
json.dump(d, open('/tmp/fakedocker.json','w'))
"
IDE=$(php_save '["name"=>"ExclLinked","datasets"=>["pin/appdata"],"recursive"=>true,"docker_aware"=>true]')
check "container linked before any exclusion"                "$S/shive-run $IDE --dry-run 2>&1 | grep -q 'DRY-RUN: docker stop -t [0-9]* excltest'"
php -r "require '$SRC/include/config.php'; \$s=shive_schedule_load('$IDE'); \$s['exclude_datasets']=['pin/appdata/excltest']; shive_schedule_save(\$s);"
check "excluded dataset's container is no longer stopped"    "! $S/shive-run $IDE --dry-run 2>&1 | grep -q 'docker stop -t [0-9]* excltest'"
check "excluded dataset's container is no longer resumed"    "! $S/shive-run $IDE --dry-run 2>&1 | grep -q 'docker start excltest'"
check "editor preview (op=linked with unsaved excludes) agrees" "A GET 'op=linked&datasets=[\"pin/appdata\"]&recursive=1&exclude_datasets=[\"pin/appdata/excltest\"]' | jq -e '[.containers[].name]|index(\"excltest\")|not'"
# edge cases: excluding a dataset must not over- or under-reach
zfs create pin/appdata/excltest/sub >/dev/null 2>&1; mkdir -p /mnt/pin/appdata/excltest/sub
python3 -c "
import json
d = json.load(open('/tmp/fakedocker.json'))
d['ex_child'] = {'running': True, 'mounts': [{'Type':'bind','Source':'/mnt/pin/appdata/excltest/sub','Destination':'/c'}]}
d['ex_mixed'] = {'running': True, 'mounts': [{'Type':'bind','Source':'/mnt/pin/appdata/excltest','Destination':'/c'},{'Type':'bind','Source':'/mnt/pin/appdata/paperless','Destination':'/p'}]}
json.dump(d, open('/tmp/fakedocker.json','w'))
"
LNK=$(php -r "require '$SRC/include/config.php'; require '$SRC/include/docker.php'; echo implode(',', array_column(docker_linked(['pin/appdata'], true, true, ['pin/appdata/excltest']), 'name'));")
check "mount below an excluded dataset is excluded too"       "! echo ',$LNK,' | grep -q ',ex_child,'"
check "container with a non-excluded mount is still stopped"  "echo ',$LNK,' | grep -q ',ex_mixed,'"
check "restoring an excluded dataset still quiesces its users" "php $SRC/include/cli.php linked-dataset pin/appdata/excltest | jq -e '[.[].name]|index(\"excltest\")'"
python3 -c "
import json
d = json.load(open('/tmp/fakedocker.json'))
d.pop('ex_child', None); d.pop('ex_mixed', None); d.pop('excltest', None)
json.dump(d, open('/tmp/fakedocker.json','w'))
"
zfs destroy -r pin/appdata/excltest >/dev/null 2>&1
php -r "require '$SRC/include/config.php'; shive_schedule_delete('$IDE');" >/dev/null 2>&1

sec "container resume: a late success is no alarm, a real failure is"
zfs create pin/qc >/dev/null 2>&1; mkdir -p /mnt/pin/qc/app /mnt/user/appdata; ln -sfn /mnt/pin/qc/app /mnt/user/appdata/qcapp
echo '{"qcflaky":{"running":true,"start_fail":3,"mounts":[{"Type":"bind","Source":"/mnt/pin/qc/app","Destination":"/d"}]}}' > /tmp/fakedocker.json
IDQ=$(php_save '["name"=>"QC","datasets"=>["pin/qc"],"recursive"=>false,"docker_aware"=>true]')
RESUME_RETRY_DELAY=0 $S/shive-run $IDQ --no-send --no-prune >/dev/null 2>&1
check "late-successful resume: no stale resume_failed"      "jq -e '.resume_failed==[] and .errors==[] and .status==\"warning\"' /boot/config/plugins/shive/state/$IDQ.last.json"
check "container really is running"                         "jq -e '.qcflaky.running' /tmp/fakedocker.json"
echo '{"qcflaky":{"running":true,"start_fail":99,"mounts":[{"Type":"bind","Source":"/mnt/pin/qc/app","Destination":"/d"}]}}' > /tmp/fakedocker.json
sleep 1; RESUME_RETRY_DELAY=0 $S/shive-run $IDQ --no-send --no-prune >/dev/null 2>&1
check "genuinely failed resume still alerts, one error"     "jq -e '.resume_failed==[\"qcflaky\"] and (.errors|length)==1' /boot/config/plugins/shive/state/$IDQ.last.json"
echo '{}' > /tmp/fakedocker.json
sec "two schedules never write into the same destination"
check "cross-schedule destination collision rejected"       "A POST 'op=schedule_save&schedule={\"name\":\"clash\",\"datasets\":[\"pin/appdata\"],\"local_target\":{\"enabled\":true,\"dataset\":\"minikeg/backup\"}}' | jq -e '.ok==false and (.errors[0]|test(\"collides\"))'"
sec "restore: truthful rollback, writable DR result, trace-free dry-run"
zfs destroy -r pin/qc >/dev/null 2>&1; zfs create pin/qc; echo v1 > /mnt/pin/qc/f; zfs snapshot pin/qc@a; zfs snapshot pin/qc@b
: > /tmp/notify.log; $S/shive-restore dataset --snapshot pin/qc@a --method rollback --yes >/dev/null 2>&1
check "rollback takes no pre-restore snapshot it would destroy" "! zfs list -H -t snapshot -o name pin/qc | grep -q prerestore"
check "rollback notification says there is no undo point"  "grep -q 'no undo point' /tmp/notify.log"
zfs create minikeg/qcbk >/dev/null 2>&1; zfs snapshot pin/qc@c; zfs send -R pin/qc@c | zfs receive -u -o readonly=on minikeg/qcbk/qc
$S/shive-restore dr --target local --snapshot minikeg/qcbk/qc@c --to pin/qc-dr --recursive >/dev/null 2>&1
check "DR result is writable (readonly not carried over)"   "[ \"\$(zfs get -H -o value readonly pin/qc-dr)\" = off ]"
mkdir -p /mnt/pin/qc/sub; echo x > /mnt/pin/qc/sub/y; zfs snapshot pin/qc@d
$S/shive-restore file --snapshot pin/qc@d --path sub --dest /mnt/pin/qc/sub --mode copy --dry-run >/dev/null 2>&1
check "file-restore dry-run creates no directory"          "! ls -d /mnt/pin/qc/sub.shive-restore-* >/dev/null 2>&1"
sec "restore and backup run exclude each other"
sleep 60 & LIVEQ=$!
jq -n --arg p "$LIVEQ" '{schedule:"restore-pin-qc",pid:($p|tonumber),phase:"QUIESCE"}' > /var/local/shive/state/restore-pin-qc.json
sleep 1; $S/shive-run $IDQ --no-prune >/dev/null 2>&1
check "backup run skips while a dataset restore runs"       "jq -e '.warnings|any(test(\"restore is in progress\"))' /boot/config/plugins/shive/state/$IDQ.last.json"
rm -f /var/local/shive/state/restore-pin-qc.json
jq -n --arg p "$LIVEQ" --arg s "$IDQ" '{schedule:$s,pid:($p|tonumber),phase:"SEND_LOCAL"}' > /var/local/shive/state/$IDQ.json
check "dataset restore refuses while a backup run runs"     "$S/shive-restore dataset --snapshot pin/qc@a --yes 2>&1 | grep -q 'backup run is in progress'"
rm -f /var/local/shive/state/$IDQ.json; kill $LIVEQ 2>/dev/null
sec "the Delete button keeps the replication base on a target"
IDR=$(php_save '["name"=>"QCdel","datasets"=>["pin/qc"],"recursive"=>false,"local_target"=>["enabled"=>true,"dataset"=>"minikeg/qcbk"]]')
zfs destroy -r minikeg/qcbk/qc >/dev/null 2>&1
$S/shive-run $IDR --no-prune >/dev/null 2>&1; sleep 1; $S/shive-run $IDR --no-prune >/dev/null 2>&1
QN=$(zfs list -H -t snapshot -o name -s creation minikeg/qcbk/qc | tail -1); QO=$(zfs list -H -t snapshot -o name -s creation minikeg/qcbk/qc | grep shive- | head -1)
check "deleting the newest on a target is refused"          "$S/shive-snapshot destroy --snapshot $QN --yes 2>&1 | grep -q 'next backup continues from it'"
check "deleting an older one on the target is allowed"      "$S/shive-snapshot destroy --snapshot $QO --yes >/dev/null 2>&1"
sec "send errors explain the way out"
zfs create tank/qcr >/dev/null 2>&1; zfs create tank/qcr/qc >/dev/null 2>&1
QS=$(zfs list -H -t snapshot -o name -d 1 pin/qc | grep shive- | tail -1)
check "remote recovery hint says where to run it"           "$S/shive-send --sched $IDR --from $QS --to ssh://root@fakehost:22/tank/qcr/qc 2>&1 | grep -q 'first on the target fakehost'"
python3 -c "import json; s=json.load(open('/tmp/fakezfs.json')); s['ds']['minikeg/qcbk/qc']['token']='1-dead'; json.dump(s,open('/tmp/fakezfs.json','w'))"
check "stuck resume token explains zfs receive -A"          "$S/shive-send --sched $IDR --from $QS --to local:minikeg/qcbk/qc 2>&1 | grep -q 'zfs receive -A'"
sec "prune dry-run shows the orphan sweep"
zfs create pin/qcr >/dev/null 2>&1; zfs create pin/qcr/c >/dev/null 2>&1
IDO=$(php_save '["name"=>"QCorph","datasets"=>["pin/qcr"],"recursive"=>true]')
zfs snapshot -r pin/qcr@shive-$IDO-01010001-0001; zfs destroy pin/qcr@shive-$IDO-01010001-0001
check "dry-run lists the orphan sweep"                      "$S/shive-prune --sched $IDO --location source --dataset pin/qcr --recursive --dry-run 2>&1 | grep -q 'would sweep orphaned'"
check "... and does not actually sweep"                     "zfs list -H -o name pin/qcr/c@shive-$IDO-01010001-0001"
sec "settings are code (sourced by bash): validated server-side"
check "hostile setting rejected"                            "A POST 'op=config_save&config={\"SSH_OPTS\":\"-o X=\$(id)\"}' | jq -e '.ok==false'"
check "non-numeric timeout rejected"                        "A POST 'op=config_save&config={\"DOCKER_STOP_TIMEOUT\":\"abc\"}' | jq -e '.ok==false'"
check "valid settings saved and read back by bash"          "A POST 'op=config_save&config={\"DOCKER_STOP_TIMEOUT\":\"61\"}' | jq -e .ok && bash -c 'source /boot/config/plugins/shive/shive.cfg; [ \"\$DOCKER_STOP_TIMEOUT\" = 61 ]'"
A POST 'op=config_save&config={"DOCKER_STOP_TIMEOUT":"60"}' >/dev/null
sec "log access and housekeeping only touch schedule-id directories"
mkdir -p /var/log/shive/foreign; for i in $(seq 1 205); do touch -d "-$i min" /var/log/shive/foreign/f$i.log; done
$S/shive-recover --quiet
check "housekeeping leaves foreign log dirs alone"          "[ \"\$(ls /var/log/shive/foreign | wc -l)\" = 205 ]"
check "foreign logs are not readable via the API"           "A GET 'op=log&schedule=foreign&file=f1.log' | jq -e '.ok==false'"
rm -rf /var/log/shive/foreign
check "browse refuses .. segments"                          "A GET 'op=browse&target=local&path=/mnt/pin/qc/.zfs/snapshot/a/../../../../../etc' | jq -e '.ok==false'"
for i in $IDQ $IDR $IDO; do php -r "require '$SRC/include/config.php'; shive_schedule_delete('$i');" >/dev/null 2>&1; done
for d in pin/qc pin/qc-dr pin/qcr minikeg/qcbk tank/qcr; do zfs destroy -r $d >/dev/null 2>&1; done
: > /tmp/notify.log

sec "container start order and post-start wait"
zfs create pin/ord >/dev/null 2>&1
for c in ordapp orddb ordproxy; do mkdir -p /mnt/pin/ord/$c; done
cat > /tmp/fakedocker.json <<'EOF'
{"ordapp":{"running":true,"mounts":[{"Type":"bind","Source":"/mnt/pin/ord/ordapp","Destination":"/d"}]},
 "orddb":{"running":true,"mounts":[{"Type":"bind","Source":"/mnt/pin/ord/orddb","Destination":"/d"}]},
 "ordproxy":{"running":true,"mounts":[{"Type":"bind","Source":"/mnt/pin/ord/ordproxy","Destination":"/d"}]}}
EOF
echo '{"orddb":{"order":10},"ordapp":{"order":20},"ordproxy":{"order":30}}' > /boot/config/plugins/shive/mappings.json
IDN=$(php_save '["name"=>"Order","datasets"=>["pin/ord"],"recursive"=>true,"docker_aware"=>true]')
: > /tmp/docker.log; RESUME_RETRY_DELAY=0 $S/shive-run $IDN --no-send --no-prune >/dev/null 2>&1
check "started in ascending order"                        "[ \"\$(grep '^start ' /tmp/docker.log | awk '{print \$2}' | tr '\n' ' ')\" = 'orddb ordapp ordproxy ' ]"
check "stopped in the exact reverse order"                "[ \"\$(grep '^stop ' /tmp/docker.log | awk '{print \$NF}' | tr '\n' ' ')\" = 'ordproxy ordapp orddb ' ]"
# wait applies between containers, but never after the last one
echo '{"orddb":{"order":10,"wait":2},"ordapp":{"order":20},"ordproxy":{"order":30,"wait":30}}' > /boot/config/plugins/shive/mappings.json
T0=$(date +%s); sleep 1; RESUME_RETRY_DELAY=0 $S/shive-run $IDN --no-send --no-prune >/tmp/ord.log 2>&1; EL=$(( $(date +%s) - T0 ))
check "wait after a container is honoured"                "grep -q 'waiting 2s after orddb' /tmp/ord.log"
check "wait on the LAST container is skipped"             "! grep -q 'waiting 30s' /tmp/ord.log && [ $EL -lt 15 ]"
check "dry-run shows the order without waiting"           "$S/shive-run $IDN --dry-run 2>&1 | grep -q 'DRY-RUN: docker start orddb (then wait 2s)'"
# order survives an ignored container, and unspecified order stays name-stable
echo '{"orddb":{"order":10},"ordapp":{"order":20},"ordproxy":{"ignore":true}}' > /boot/config/plugins/shive/mappings.json
: > /tmp/docker.log; sleep 1; RESUME_RETRY_DELAY=0 $S/shive-run $IDN --no-send --no-prune >/dev/null 2>&1
check "ignored container drops out, order of the rest holds" "[ \"\$(grep '^start ' /tmp/docker.log | awk '{print \$2}' | tr '\n' ' ')\" = 'orddb ordapp ' ]"
echo '{}' > /boot/config/plugins/shive/mappings.json
: > /tmp/docker.log; sleep 1; RESUME_RETRY_DELAY=0 $S/shive-run $IDN --no-send --no-prune >/dev/null 2>&1
check "no order set: name-stable, stop still mirrors start"  "[ \"\$(grep '^start ' /tmp/docker.log | awk '{print \$2}' | tr '\n' ' ')\" = 'ordapp orddb ordproxy ' ] && [ \"\$(grep '^stop ' /tmp/docker.log | awk '{print \$NF}' | tr '\n' ' ')\" = 'ordproxy orddb ordapp ' ]"
# a dry-run must not look like an interrupted real run to shive-recover
$S/shive-run $IDN --dry-run >/dev/null 2>&1
check "dry-run leaves no runtime state behind"            "[ \"\$(ls /var/local/shive/state/$IDN.json 2>/dev/null | wc -l)\" = 0 ]"
$S/shive-run $IDN --dry-run >/dev/null 2>&1 & sleep 0.3; kill -9 %1 2>/dev/null; wait 2>/dev/null
: > /tmp/docker.log; $S/shive-recover --quiet >/dev/null 2>&1
check "an interrupted dry-run triggers no bogus recovery" "[ \"\$(grep -c '^start ' /tmp/docker.log)\" = 0 ]"
check "order/wait clamped and junk rejected on save"      "A POST 'op=mappings_save&mappings={\"x\":{\"order\":\"9999\",\"wait\":-5},\"y\":{\"order\":\"abc\"}}' | jq -e .ok && [ \"\$(jq -r '.x.order' /boot/config/plugins/shive/mappings.json)\" = 999 ] && jq -e '.x.wait==null and .y==null' /boot/config/plugins/shive/mappings.json"
# container icons for the drag&drop start-order list: only Unraid's local icon cache, only real PNGs
ICD=/usr/local/emhttp/state/plugins/dynamix.docker.manager/images; mkdir -p $ICD
printf '\x89PNG\r\n\x1a\nfakeicon' > $ICD/orddb-icon.png; echo 'not a png' > $ICD/ordapp-icon.png
printf '\x89PNG\r\n\x1a\nsecret' > /tmp/evil-icon.png
check "icon op serves the cached container PNG"           "[ \"\$(A GET 'op=icon&name=orddb')\" = \"\$(cat $ICD/orddb-icon.png)\" ]"
check "icon op refuses non-PNG files"                     "[ -z \"\$(A GET 'op=icon&name=ordapp')\" ]"
check "icon op refuses path traversal"                    "[ -z \"\$(A GET 'op=icon&name=../../../../tmp/evil')\" ] && [ -z \"\$(A GET 'op=icon&name=.evil')\" ]"
check "discovery flags which containers have an icon"     "A GET 'op=containers&refresh=1' | jq -e '.containers.orddb.icon==true and .containers.ordapp.icon==false'"
rm -f $ICD/orddb-icon.png $ICD/ordapp-icon.png /tmp/evil-icon.png
echo '{}' > /boot/config/plugins/shive/mappings.json
php -r "require '$SRC/include/config.php'; shive_schedule_delete('$IDN');" >/dev/null 2>&1
zfs destroy -r pin/ord >/dev/null 2>&1; rm -rf /mnt/pin/ord
docker_default
: > /tmp/notify.log

sec "crash recovery"
# Set up our own container state rather than relying on an earlier section's cleanup: the fake
# docker does a read-modify-write, so a late write from a previous (deliberately killed) run can
# race past that cleanup and leave the file in the wrong shape.
docker_default
mkdir -p /mnt/user/appdata; ln -sfn /mnt/pin/appdata/paperless /mnt/user/appdata/paperless
php "$SRC/include/cli.php" discover --refresh >/dev/null 2>&1
sed -i "s/elif a\[0\]=='stop':/elif a[0]=='stop':\n    import time; time.sleep(3)/" "$HERE/docker"
: > /tmp/notify.log
$S/shive-run $ID --no-send --no-prune >/dev/null 2>&1 & sleep 4.5; pkill -9 -f "shive-run $ID"; sleep 3.5   # let the orphaned docker child (and its inherited lock fd) finish
sed -i "/import time; time.sleep(3)/d" "$HERE/docker"
check "a container is down after kill -9"                 "jq -e '[.[]|select(.running==false)]|length>=2' /tmp/fakedocker.json"
$S/shive-recover >/dev/null 2>&1
check "recover restarted the linked containers"           "jq -e '.paperless.running and .grafana.running and (.stopped1.running|not)' /tmp/fakedocker.json"
check "recover wrote crashed status"                      "jq -e '.status==\"crashed\"' /boot/config/plugins/shive/state/$ID.last.json"
check "recovered notification uses display name"          "grep -q 'Daten' /tmp/notify.log"

sec "restore paths"
$S/shive-run $ID --no-send --no-prune >/dev/null 2>&1
SN=$(zfs list -H -t snapshot -o name -s creation -d 1 pin/appdata | grep -v prerestore | tail -1)
check "stage mounted dataset: direct .zfs path"          "$S/shive-restore stage --snapshot $SN 2>/dev/null | jq -e '.staged_id==null and (.path|test(\"/.zfs/snapshot/\"))'"
zfs create -o canmount=off minikeg/cold >/dev/null 2>&1; zfs snapshot minikeg/cold@shive-$ID-x >/dev/null 2>&1
check "stage unmounted dataset: clone"                    "$S/shive-restore stage --snapshot minikeg/cold@shive-$ID-x 2>/dev/null | jq -e '.staged_id!=null'"
check "api stage parses compact json"                     "A POST \"op=stage&snapshot=$SN&target=local\" | jq -e '.ok'"
check "browse flags child datasets"                       "A GET \"op=browse&path=/mnt/pin/appdata/.zfs/snapshot/${SN#*@}&target=local\" | jq -e '[.entries[]|select(.child_dataset)]|length==2'"
check "browse rejects paths outside staging"              "A GET 'op=browse&path=/etc&target=local' | jq -e '.ok==false'"
echo "changed" > /mnt/pin/appdata/config.txt
$S/shive-restore file --snapshot "$SN" --path config.txt --dest /mnt/pin/appdata/config.txt --mode copy >/dev/null 2>&1
check "file restore as copy"                              "ls /mnt/pin/appdata/ | grep -q 'config.txt.shive-restore-'"
$S/shive-restore file --snapshot "$SN" --path config.txt --dest /mnt/pin/appdata/config.txt --mode overwrite --yes >/dev/null 2>&1
check "file restore overwrite"                            "[ \"\$(cat /mnt/pin/appdata/config.txt)\" != changed ]"
echo junk > /mnt/pin/appdata/paperless/db.sqlite
$S/shive-restore dataset --snapshot "$SN" --method rsync --yes >/dev/null 2>&1; RC=$?
check "dataset restore rsync rc=0, .zfs preserved"        "[ $RC = 0 ] && [ -d /mnt/pin/appdata/.zfs ] && [ \"\$(cat /mnt/pin/appdata/paperless/db.sqlite)\" != junk ]"
check "pre-restore snapshot created"                      "zfs list -H -t snapshot -o name pin/appdata | grep -q prerestore"
# pick a snapshot that actually exists ON THE TARGET: the newest source snapshot may never have
# been replicated (earlier sections run with --no-send), which is not what this check is about
SNT=$(zfs list -H -t snapshot -o name -s creation -d 1 minikeg/backup/appdata | tail -1)
check "DR receive from local pool into new dataset"       "[ -n '$SNT' ] && $S/shive-restore dr --target local --snapshot $SNT --to pin/appdata-restored --recursive >/dev/null 2>&1 && zfs list -H -o name pin/appdata-restored"
check "DR refuses existing dataset"                       "$S/shive-restore dr --target local --snapshot $SNT --to pin/appdata 2>&1 | grep -q refusing"
$S/shive-restore unstage --all >/dev/null 2>&1
check "unstage removed all clones"                        "[ \"\$(ls /var/local/shive/restore/ | wc -l)\" = 0 ]"

sec "schedule lifecycle: missing target pool, disabled, rename, delete, history"
check "target pool absent -> warning + skipped"           "php -r \"require '$SRC/include/config.php'; \\\$s=shive_schedule_load('$ID'); \\\$s['local_target']['dataset']='gone/x'; shive_schedule_save(\\\$s);\" && $S/shive-run $ID --no-prune --no-send-remote >/dev/null 2>&1; jq -e '.status==\"warning\" and .sends.local.status==\"skipped\"' /boot/config/plugins/shive/state/$ID.last.json"
php -r "require '$SRC/include/config.php'; \$s=shive_schedule_load('$ID'); \$s['local_target']['dataset']='minikeg/backup'; \$s['enabled']=false; shive_schedule_save(\$s);" >/dev/null
check "disabled schedule: exit 75, no cron line"          "$S/shive-run $ID >/dev/null 2>&1; [ \$? = 75 ] && ! grep -q 'shive-run $ID ' /etc/cron.d/root"
php -r "require '$SRC/include/config.php'; \$s=shive_schedule_load('$ID'); \$s['enabled']=true; shive_schedule_save(\$s);" >/dev/null
check "catch-up does not restart a fresh schedule"        "php $SRC/include/cli.php catchup; ! pgrep -f 'shive-run $ID' "
check "history keyed by id, carries name"                 "A GET 'op=history' | jq -e '.history[\"$ID\"].name|test(\"Daten\")'"
check "logs list labels ids with names"                   "A GET 'op=logs' | jq -e '[.logs[]|select(.schedule==\"$ID\")]|all(.label|test(\"Daten\"))'"
# renaming is an ordinary save (the id travels with the payload) - there is no separate rename op
# no "&" in the test name: the harness parses a raw query string, so it would split the params
# (the real GUI posts form-encoded, where "&" in a value is fine - covered by the save path itself)
RENAMED=$(A GET "op=schedules" | jq -c --arg id "$ID" '.schedules[]|select(.id==$id)|.name="Umbenannt \"x\" y"')
A POST "op=schedule_save&schedule=$RENAMED" > /tmp/rename.json 2>&1
check "rename via a normal save keeps the id"             "jq -e '.ok and .schedule.id==\"$ID\" and (.schedule.name|test(\"Umbenannt\"))' /tmp/rename.json"
check "delete by id removes file and status"              "A POST 'op=schedule_delete&id=$ID2' | jq -e .ok && [ ! -f /boot/config/plugins/shive/schedules/$ID2.json ]"
# the dashboard is shared: with the attribute data-prog-for, Shive's fill() emptied Costrel's bars
# every 15 s, and a plugin filling it as broadly would empty ours (2026-12-09)
check "progress bars carry Shive's own attribute, none fills data-prog-for" "! grep -rnE 'data-prog-for=|\\[data-prog-for\\]' $SRC/js/ && [ \$(grep -rho 'data-shive-prog=' $SRC/js/ | wc -l) -ge 6 ] && grep -q \"\\\$('\\[data-shive-prog\\]')\" $SRC/js/shive.js"
check "dashboard tile renders"                            "php -r '\$mytiles=[]; ob_start(); include \"$SRC/ShiveDashboard.page\"; \$o=ob_get_clean(); exit(isset(\$mytiles[\"shive\"][\"column2\"]) && str_contains(\$o,\"shive-tile.js\") ? 0 : 1);'"

sec "web GUI assets: the package zeroes every mtime"
# shive_asset(): the ?v= of a js/css URL must follow the file's content, or browsers keep old scripts
asset_check() { SRC="$SRC" php <<'PHP'
<?php
$src = getenv('SRC'); require "$src/include/config.php";
$f = "$src/js/shive.js"; $a = shive_asset('js/shive.js');
touch($f, 1); $b = shive_asset('js/shive.js');                 // mtime 1970, like the installed package
$tmp = "$src/js/zz-asset-test.js";
file_put_contents($tmp, 'x'); $c1 = shive_asset('js/zz-asset-test.js');
file_put_contents($tmp, 'y'); $c2 = shive_asset('js/zz-asset-test.js'); unlink($tmp);
exit($a === $b && preg_match('/\?v=[0-9a-f]{10}$/', $a) && $c1 !== $c2 && shive_asset('js/nope.js') === '/plugins/shive/js/nope.js?v=0' ? 0 : 1);
PHP
}
check "assets: ?v= is a content hash - follows the content, not the mtime"  "asset_check"
check "no tab-title or asset URL depends on file mtimes (the package zeroes them)" "! grep -n 'filemtime' $SRC/include/head.php $SRC/Shive*.page"

sec "release changelog: CHANGES.next.md into shive.plg (.github/changes-next.sh)"
CN=$(mktemp -d); mkdir -p "$CN/.github"; cp "$REPO/shive.plg" "$REPO/CHANGES.next.md" "$CN/"; cp "$REPO/.github/changes-next.sh" "$CN/.github/"
printf '<!-- a comment line -->\n\n- Fix: A & B <b> > c\n\n' > "$CN/CHANGES.next.md"
check "notes: comment and blank lines left out"            "[ \"\$($CN/.github/changes-next.sh notes)\" = '- Fix: A & B <b> > c' ]"
check "insert: ###version right after <CHANGES>, XML-escaped, still well-formed" "$CN/.github/changes-next.sh insert 2099.01.01 && [ \"\$(grep -A2 -x '<CHANGES>' $CN/shive.plg | tr '\n' '|')\" = '<CHANGES>|###2099.01.01|- Fix: A &amp; B &lt;b&gt; &gt; c|' ] && python3 -I -c \"import sys, xml.dom.minidom as m; m.parse(sys.argv[1])\" $CN/shive.plg"
check "insert refuses an entry that exists already"         "! $CN/.github/changes-next.sh insert 2099.01.01"
check "reset keeps the comments, then there are no notes"   "$CN/.github/changes-next.sh reset && [ \"\$(cat $CN/CHANGES.next.md)\" = '<!-- a comment line -->' ] && ! $CN/.github/changes-next.sh notes"
rm -rf "$CN"

# ---------------------------------------------------------------- RDX module
# shellcheck source=test/rdx.sh
source "$HERE/rdx.sh"

# ---------------------------------------------------------------- German translation
# shellcheck source=test/i18n.sh
source "$HERE/i18n.sh"

echo; echo "================  $PASS passed, $FAIL failed  ================"
[ $FAIL = 0 ]
