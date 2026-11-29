<?php
/* shive – CLI entry point used by the shell scripts (single source of truth shared with the GUI).
   php cli.php <command> [args]
     schedule-get <id|name>          print validated schedule JSON (exit 1 if missing)
     cron-write                     regenerate /boot/config/plugins/shive/shive.cron + update_cron
     status-rebuild                 aggregate last-status files -> /var/local/shive/status.json
     linked <id|name>                containers linked to a schedule  -> [{name,running}]
     linked-dataset <dataset>       containers linked to one dataset -> [{name,running}]
     locations <ds> <snap>          every location holding that snapshot (source + targets)
     discover [--refresh]           container/dataset discovery (cached 5 min)
     retention --policy <json>      stdin: "name<TAB>creation-epoch" lines -> {keep,destroy,...}
     catchup                        run schedules whose last run is older than their interval
   RDX (include/rdx.php):
     rdx-config                     validated rdx.cfg as JSON
     rdx-model                      {cfg, profiles, cartridges, errors}
     rdx-validate                   list model errors; exit 1 if there are any
     rdx-new-id                     allocate a never-used 6-hex id (shared with schedules)
     rdx-rules <share> <cart>       rsync merge-file rules for that share on that cartridge
     rdx-coverage <share> [--free JSON] [--write]
                                    unassigned/stale directories at the share root; with --write the
                                    new ones are assigned (most free space) and stale keys dropped
     rdx-brake <share> <cart> [--dest DIR] [--totals JSON]
                                    stdin: rsync '%i %l %n' dry-run lines -> brake verdict JSON
     rdx-fill <capacity> <used> <new> <changed>   fill forecast JSON
     rdx-ids                        every cartridge id, one per line (their snapshot names are RDX's own)
     rdx-source-mode <dataset>      which snapshot a backup reads: fresh (own) or the Docker-aware schedule's
     rdx-cfg-set                    stdin: JSON settings to merge into rdx.cfg (validated)
     rdx-keystore-status            traffic light of the key store as JSON
     rdx-keystore-orphans           key files / header backups that belong to no active cartridge (JSON list)
     rdx-audit <action> [k=v ...]   append a line to the key store's audit.log (never secrets)
     rdx-passphrase                 print a newly generated Diceware passphrase
     rdx-strength                   stdin: passphrase -> strength JSON
     rdx-profile-check              stdin: JSON {name, description, location} -> error text
     rdx-profile-add | rdx-profile-edit   stdin: JSON {id, name, description, location[, default]}
     rdx-profile-delete <id>        refused while an active cartridge uses the profile
     rdx-profile-rotated <id>       generation +1, rotated = now; prints the new generation
     rdx-profile-verified <id>      verified = now
     rdx-cart-get <id|luks-uuid>    cartridge JSON (exit 1 if unknown)
     rdx-cart-update                stdin: JSON {id, <slot/profile/header/... fields>}
     rdx-cart-register [--dry-run]  stdin: JSON {cartridge, shares, new_shares} - all or nothing
     rdx-cart-retire <id> [--dry-run]   retire: leaves its sets, record kept
     rdx-run-record                 stdin: JSON result of a backup run -> model
     rdx-scrub-due <id>             exit 0 when a scrub is due
     rdx-udev-write                 install/remove the trigger rule for the registered dock
     rdx-enable yes|no              RDX master switch (rdx.cfg + udev rule + reminder cron line)
     rdx-remind                     cartridges due for a "not seen for N days" reminder (JSON)
   Language (include/i18n.php):
     lang                           "de" or "en" - the one language rule
     tr                             stdin: English message(s) -> translated (unchanged in English)
     titles-sync | titles-remove    the tab-title file in the language pack (install/boot/uninstall) */
declare(strict_types=1);
require_once __DIR__ . '/config.php';
require_once __DIR__ . '/zfs.php';
require_once __DIR__ . '/docker.php';
require_once __DIR__ . '/retention.php';
require_once __DIR__ . '/rdx.php';

$ident = @parse_ini_file('/boot/config/ident.cfg') ?: [];
date_default_timezone_set($ident['timeZone'] ?? 'UTC');

$cmd = $argv[1] ?? '';
$out = static fn($v) => print(json_encode($v, JSON_UNESCAPED_SLASHES) . "\n");

switch ($cmd) {
  case 'lang': echo shive_lang(), "\n"; break;
  case 'tr': echo shive_tr(rtrim((string)stream_get_contents(STDIN), "\n")), "\n"; break;
  case 'titles-sync': echo shive_titles_sync(), "\n"; break;
  case 'titles-remove': shive_titles_remove(); break;
  case 'schedule-get':
    $s = shive_schedule_resolve($argv[2] ?? '');
    if (!$s) { fwrite(STDERR, "schedule not found\n"); exit(1); }
    $out($s); break;
  case 'cron-write': shive_cron_write(); break;
  case 'status-rebuild': $out(shive_status_rebuild()); break;
  case 'linked':
    $s = shive_schedule_resolve($argv[2] ?? '');
    if (!$s) { fwrite(STDERR, "schedule not found\n"); exit(1); }
    $out(docker_linked($s['datasets'], $s['recursive'], true, $s['exclude_datasets'])); break;
  case 'linked-dataset': $out(docker_linked([$argv[2] ?? ''], true)); break;
  case 'locations':   // <dataset> <snapshot-name> -> every copy of that snapshot
    $out(shive_snapshot_locations($argv[2] ?? '', $argv[3] ?? '')); break;
  case 'discover': $out(docker_discover(in_array('--refresh', $argv, true))); break;
  case 'retention':
    $i = array_search('--policy', $argv, true);
    $policy = json_decode($argv[$i + 1] ?? '{}', true);
    if (!is_array($policy)) { fwrite(STDERR, "bad policy\n"); exit(1); }
    $snaps = [];
    while (($l = fgets(STDIN)) !== false) {
      $l = trim($l); if ($l === '') continue;
      [$n, $c, $imp] = array_pad(explode("\t", $l, 3), 3, '');
      // zfs prints '-' for an unset user property
      $snaps[] = ['name' => $n, 'creation' => (int)$c, 'important' => ($imp !== '' && $imp !== '-')];
    }
    $out(retention_plan($snaps, $policy)); break;
  case 'catchup':
    if ((shive_cfg()['CATCHUP_ON_START'] ?? 'yes') !== 'yes') break;
    foreach (shive_schedules() as $s) {
      if (!$s['enabled'] || !($iv = shive_interval_seconds($s))) continue;
      $last = shive_last_status($s['id']);
      // A schedule that has never run is "overdue" only relative to when it was CREATED, not
      // infinitely so - the old PHP_INT_MAX fallback made every brand-new schedule fire on the
      // very next reboot, regardless of whether its scheduled time had even been reached yet.
      $age = $last ? time() - (int)strtotime($last['finished'] ?? '1970-01-01') : time() - (int)($s['created'] ?: time());
      if ($age > $iv) {
        shive_run('logger -t shive ' . escapeshellarg("catch-up: starting overdue schedule {$s['name']} [{$s['id']}]"));
        shive_run('nohup ' . SHIVE_SCRIPTS . '/shive-run ' . $s['id'] . ' >/dev/null 2>&1 &');
      }
    }
    break;
  case 'rdx-config': $out(rdx_cfg()); break;
  case 'rdx-model': $out(rdx_objectify_model(rdx_model())); break;
  case 'rdx-validate':
    $m = rdx_model();
    foreach ($m['errors'] as $e) fwrite(STDERR, $e . "\n");
    exit($m['errors'] ? 1 : 0);
  case 'rdx-new-id': echo shive_new_id(), "\n"; break;
  case 'rdx-rules':
    $sh = rdx_share_get($argv[2] ?? '');
    if (!$sh) { fwrite(STDERR, "share not found\n"); exit(1); }
    if (!in_array($argv[3] ?? '', $sh['cartridges'], true)) { fwrite(STDERR, "cartridge is not part of this share's set\n"); exit(1); }
    foreach (rdx_rules($sh, $argv[3]) as $r) echo $r, "\n";
    break;
  case 'rdx-coverage':
    $key = $argv[2] ?? '';
    $sh = rdx_share_get($key);
    if (!$sh) { fwrite(STDERR, "share not found\n"); exit(1); }
    $root = rdx_share_root($sh);
    if ($root === null || !is_dir($root)) { fwrite(STDERR, "share source is not available\n"); exit(1); }
    $i = array_search('--free', $argv, true);
    $free = $i !== false ? (json_decode($argv[$i + 1] ?? '{}', true) ?: []) : [];
    $top = rdx_list_dir($root); $sub = [];
    foreach ($sh['split'] as $sp) if (is_dir("$root/$sp")) $sub[$sp] = rdx_list_dir("$root/$sp");
    $cov = rdx_coverage($sh, $top, $sub);
    $cov['assign'] = rdx_plan_assign($sh, $cov['unassigned'], $free);
    $cov['unmappable'] = array_values(array_filter(array_column($cov['unassigned'], 'key'), fn($k) => !rdx_valid_assign_key((string)$k)));
    if (in_array('--write', $argv, true) && ($cov['assign'] || $cov['stale'])) {
      $err = rdx_update(function (&$p, &$c) use ($key, $cov) {
        foreach ($cov['assign'] as $k => $cid) if (rdx_valid_assign_key((string)$k)) $c['shares'][$key]['assign'][(string)$k] = $cid;
        foreach ($cov['stale'] as $k) { unset($c['shares'][$key]['assign'][$k], $c['shares'][$key]['handover'][$k]); }
      });
      if ($err) { foreach ($err as $e) fwrite(STDERR, $e . "\n"); exit(1); }
    }
    $cov['assign'] = (object)$cov['assign'];
    $out($cov); break;
  case 'rdx-brake':
    $key = $argv[2] ?? ''; $cid = $argv[3] ?? '';
    $c = rdx_load_cartridges();
    $sh = $c['shares'][$key] ?? null;
    if (!$sh || !isset($c['cartridges'][$cid])) { fwrite(STDERR, "share or cartridge not found\n"); exit(1); }
    $i = array_search('--dest', $argv, true);
    $dest = $i !== false ? rtrim((string)($argv[$i + 1] ?? ''), '/') : '';
    $old = function (string $rel) use ($dest): int {
      if ($dest === '') return 0;
      $st = @lstat($dest . '/' . $rel);
      return $st ? (int)$st['size'] : 0;
    };
    $totals = $c['cartridges'][$cid]['shares'][$key] ?? null;
    $ti = array_search('--totals', $argv, true);        // later copy passes: against the previous pass
    if ($ti !== false) $totals = json_decode($argv[$ti + 1] ?? 'null', true);
    $lines = (function () { while (($l = fgets(STDIN)) !== false) yield $l; })();
    $out(rdx_brake($lines, is_array($totals) && isset($totals['files']) ? $totals : null, $sh['brake'], $old,
                   rdx_brake_exempt($sh, $cid), $sh['split'])); break;
  case 'rdx-fill':
    $cfg = rdx_cfg();
    $out(rdx_fill((int)($argv[2] ?? 0), (int)($argv[3] ?? 0), (int)($argv[4] ?? 0), (int)($argv[5] ?? 0),
                  (int)$cfg['FILL_WARN'], (int)$cfg['FILL_STOP'])); break;
  case 'rdx-cfg-set':
    $in = json_decode((string)stream_get_contents(STDIN), true);
    $err = is_array($in) ? rdx_cfg_save(array_map('strval', $in)) : ['invalid JSON'];
    foreach ($err as $e) fwrite(STDERR, $e . "\n");
    exit($err ? 1 : 0);
  case 'rdx-ids': foreach (array_keys(rdx_load_cartridges()['cartridges']) as $id) echo $id, "\n"; break;
  case 'rdx-source-mode': $out(rdx_source_mode((string)($argv[2] ?? ''))); break;
  case 'rdx-keystore-status': $out(rdx_keystore_status()); break;
  case 'rdx-keystore-orphans': $out(rdx_keystore_orphans(rdx_cfg()['KEYSTORE'])); break;
  case 'rdx-audit':
    $kv = [];
    foreach (array_slice($argv, 3) as $a) { [$k, $v] = array_pad(explode('=', $a, 2), 2, ''); $kv[$k] = $v; }
    exit(rdx_audit($argv[2] ?? 'unknown', $kv) ? 0 : 1);
  case 'rdx-passphrase': echo rdx_passphrase_generate(), "\n"; break;
  case 'rdx-strength': $out(rdx_passphrase_strength(rtrim((string)stream_get_contents(STDIN), "\n"))); break;
  case 'rdx-profile-check':      // stdin: JSON meta -> error text (empty = fine)
    echo implode('; ', rdx_profile_meta_errors((array)json_decode((string)stream_get_contents(STDIN), true))); break;
  case 'rdx-profile-add': case 'rdx-profile-edit':
    $in = json_decode((string)stream_get_contents(STDIN), true);
    $id = (string)($in['id'] ?? '');
    if (!is_array($in) || !rdx_valid_id($id)) { fwrite(STDERR, "invalid profile id\n"); exit(1); }
    if ($err = rdx_profile_meta_errors($in)) { foreach ($err as $e) fwrite(STDERR, $e . "\n"); exit(1); }
    $err = rdx_update(function (&$p, &$c) use ($cmd, $id, $in) {
      if ($cmd === 'rdx-profile-add') {
        if (isset($p['profiles'][$id])) return false;
        $p['profiles'][$id] = ['name' => trim((string)$in['name']), 'description' => (string)($in['description'] ?? ''),
                               'location' => (string)($in['location'] ?? ''), 'created' => time(), 'generation' => 1];
        if (($p['default'] ?? '') === '' || !empty($in['default'])) $p['default'] = $id;   // the first profile becomes the default
        return true;
      }
      if (!isset($p['profiles'][$id])) return false;
      foreach (['name', 'description', 'location'] as $k) if (isset($in[$k])) $p['profiles'][$id][$k] = $k === 'name' ? trim((string)$in[$k]) : (string)$in[$k];
      if (!empty($in['default'])) $p['default'] = $id;
      return true;
    });
    foreach ($err as $e) fwrite(STDERR, $e . "\n");
    exit($err ? 1 : 0);
  case 'rdx-profile-delete':
    $id = $argv[2] ?? ''; $used = [];
    $err = rdx_update(function (&$p, &$c) use ($id, &$used) {
      if (!isset($p['profiles'][$id])) return false;
      foreach ($c['cartridges'] as $cid => $x) if ($x['state'] === 'active' && $x['profile'] === $id) $used[] = $x['label'];
      if ($used) return false;
      unset($p['profiles'][$id]);
      if ($p['default'] === $id) $p['default'] = (string)(array_key_first($p['profiles']) ?? '');
      return true;
    });
    if ($used) { fwrite(STDERR, 'still used by: ' . implode(', ', $used) . " - assign those cartridges to another profile first\n"); exit(1); }
    foreach ($err as $e) fwrite(STDERR, $e . "\n");
    exit($err ? 1 : 0);
  case 'rdx-profile-rotated': case 'rdx-profile-verified':
    $id = $argv[2] ?? ''; $gen = 0;
    $err = rdx_update(function (&$p, &$c) use ($cmd, $id, &$gen) {
      if (!isset($p['profiles'][$id])) return false;
      if ($cmd === 'rdx-profile-rotated') { $p['profiles'][$id]['generation']++; $p['profiles'][$id]['rotated'] = time(); }
      else $p['profiles'][$id]['verified'] = time();
      $gen = $p['profiles'][$id]['generation'];
      return true;
    });
    if ($err) { foreach ($err as $e) fwrite(STDERR, $e . "\n"); exit(1); }
    if ($cmd === 'rdx-profile-rotated') echo $gen, "\n";
    break;
  case 'rdx-cart-get':
    $ref = $argv[2] ?? ''; $c = rdx_load_cartridges();
    foreach ($c['cartridges'] as $id => $x) if ((string)$id === $ref || ($x['luks_uuid'] !== '' && $x['luks_uuid'] === $ref)) { $x['shares'] = (object)$x['shares']; $out($x); exit(0); }
    exit(1);
  case 'rdx-cart-update':
    $in = json_decode((string)stream_get_contents(STDIN), true);
    $id = (string)($in['id'] ?? '');
    $allowed = ['passphrase_slot', 'keyfile_slot', 'profile', 'profile_generation', 'verified', 'header', 'last_seen', 'wipe'];
    $err = rdx_update(function (&$p, &$c) use ($id, $in, $allowed) {
      if (!isset($c['cartridges'][$id])) return false;
      foreach ($allowed as $k) if (array_key_exists($k, $in)) $c['cartridges'][$id][$k] = $in[$k];
      return true;
    });
    foreach ($err as $e) fwrite(STDERR, $e . "\n");
    exit($err ? 1 : 0);
  case 'rdx-cart-register':       // stdin: JSON (see rdx_apply_register); --dry-run only validates
    $in = json_decode((string)stream_get_contents(STDIN), true);
    if (!is_array($in)) { fwrite(STDERR, "invalid JSON\n"); exit(1); }
    if (in_array('--dry-run', $argv, true)) $err = rdx_register_check($in);
    else {
      $err = rdx_register_check($in);
      if (!$err) $err = rdx_update(function (&$p, &$c) use ($in) { rdx_apply_register($p, $c, $in); });
    }
    foreach ($err as $e) fwrite(STDERR, $e . "\n");
    exit($err ? 1 : 0);
  case 'rdx-cart-retire':         // <id> [--dry-run]
    $id = $argv[2] ?? ''; $why = [];
    $dry = in_array('--dry-run', $argv, true);
    $err = rdx_update(function (&$p, &$c) use ($id, $dry, &$why) {
      $why = rdx_apply_retire($p, $c, $id);
      return ($why || $dry) ? false : true;
    });
    if ($why) { foreach ($why as $e) fwrite(STDERR, $e . "\n"); exit(1); }
    if ($err && !$dry) { foreach ($err as $e) fwrite(STDERR, $e . "\n"); exit(1); }
    break;
  case 'rdx-run-record':          // stdin: JSON result of a backup run (see rdx_apply_run)
    $in = json_decode((string)stream_get_contents(STDIN), true);
    if (!is_array($in)) { fwrite(STDERR, "invalid JSON\n"); exit(1); }
    $err = rdx_update(function (&$p, &$c) use ($in) { rdx_apply_run($c, $in); });
    foreach ($err as $e) fwrite(STDERR, $e . "\n");
    exit($err ? 1 : 0);
  case 'rdx-scrub-due':           // <cartridge-id> -> exit 0 if a scrub is due
    $c = rdx_load_cartridges();
    exit(isset($c['cartridges'][$argv[2] ?? '']) && rdx_scrub_due($c['cartridges'][$argv[2]], rdx_cfg()) ? 0 : 1);
  case 'rdx-udev-write':          // write/remove the udev rule; reload udev when it changed
    if (rdx_udev_write()) shive_run('udevadm control --reload-rules');
    break;
  case 'rdx-enable':              // yes|no - the master switch: rdx.cfg, udev rule, reminder cron line
    $v = $argv[2] ?? '';
    if (!in_array($v, ['yes', 'no'], true)) { fwrite(STDERR, "usage: rdx-enable yes|no\n"); exit(2); }
    if ($err = rdx_cfg_save(['ENABLED' => $v])) { foreach ($err as $e) fwrite(STDERR, $e . "\n"); exit(1); }
    if (rdx_udev_write()) shive_run('udevadm control --reload-rules');
    shive_cron_write();
    rdx_audit('rdx-enable', ['value' => $v]);
    break;
  case 'rdx-remind':              // due reminders as JSON; marks them as reminded
    $due = rdx_remind_due(rdx_load_cartridges(), rdx_cfg(), time());
    if ($due) rdx_update(function (&$p, &$c) use ($due) { foreach ($due as $d) $c['cartridges'][$d['id']]['reminded'] = time(); });
    $out($due); break;
  default: fwrite(STDERR, "unknown command '$cmd'\n"); exit(2);
}
