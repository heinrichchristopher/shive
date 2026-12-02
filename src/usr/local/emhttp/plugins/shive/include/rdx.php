<?php
/* shive – RDX module: data model, validation and the pure decision functions.

   On the flash (metadata only, never a secret):
     /boot/config/plugins/shive/rdx/rdx.cfg          settings (single-quoted KEY='value' lines)
     /boot/config/plugins/shive/rdx/profiles.json    passphrase profiles (names, where the
                                                     passphrase is kept - never the passphrase)
     /boot/config/plugins/shive/rdx/cartridges.json  cartridges, shares, assignment table, brake
   Runtime state: /var/local/shive/rdx/ (tmpfs). Keys live in the user-chosen key store.

   Identity: cartridges and profiles get a random, never-reused 6-hex id from the same used_ids
   list as schedules (shive_new_id), so a cartridge's snapshot tag shive-<id>- can never collide
   with a schedule's. A "share" here is one backup unit: a source (ZFS dataset or a path) that is
   stored as the dataset rdx-<cartridge-id>/<key> on every cartridge of its set. The key doubles as
   that dataset path and is therefore restricted to ZFS-safe characters.

   Everything that decides something is a pure function of its arguments (rdx_validate,
   rdx_rules, rdx_coverage, rdx_plan_assign, rdx_brake, rdx_fill) so the suite can pin it down
   without a cartridge. Shell scripts reach this file only through cli.php rdx-*. */
declare(strict_types=1);
require_once __DIR__ . '/config.php';

const RDX_DIR = SHIVE_PLG . '/rdx';
const RDX_VAR = SHIVE_VAR . '/rdx';
const RDX_CFG_DEFAULTS = [
  'ENABLED' => 'no',                 // master switch; nothing reacts to a cartridge while 'no'
  'DOCK_SERIAL' => '',               // udev ID_SERIAL of the registered dock
  'DOCK_BYID' => '',                 // its /dev/disk/by-id name (usb-...-0:0); the only device RDX touches
  'KEYSTORE' => '',                  // directory of the key store (keys/, verifiers/, headers/, audit.log)
  'KEYSTORE_DATASET' => '',          // its ZFS dataset, '' when it is a plain directory
  'KEYSTORE_FLASH_OK' => 'no',       // user explicitly accepted a key store on the flash (no pool)
  'ALTROOT' => '/mnt/addons/shive-rdx',
  'SCRUB_EVERY_RUNS' => '4',         // scrub on every Nth successful run ...
  'SCRUB_MAX_DAYS' => '31',          // ... or when the last scrub is older than this (0 = off)
  'FILL_WARN' => '85',               // forecast fill level: warn ("set needs another cartridge soon")
  'FILL_STOP' => '90',               // ... no run above this
  'REMIND_DAYS' => '30',             // remind when a cartridge has not been seen for this long (0 = off)
  'ROTATION_HOURS' => '24',          // passphrase rotation window (new passphrase only in RAM)
  'VERIFY_MONTHS' => '12',           // warn when a passphrase has not been verified for this long
  'BRAKE_DELETE_PCT' => '10',        // default brake thresholds for newly added shares
  'BRAKE_CHANGE_PCT' => '20',
  'LIVE_MAX_PASSES' => '5',          // shares without a snapshot: copy passes until nothing changes, at most this many
];
const RDX_WORDLIST = __DIR__ . '/rdx-wordlist.txt';
const RDX_UDEV_RULE = '/etc/udev/rules.d/99-shive-rdx.rules';
const RDX_ENTROPY_BITS = 90;       // generated passphrases: at least this many bits
const RDX_MIN_OWN_BITS = 50;       // own passphrases below this are refused, below RDX_ENTROPY_BITS warned
// The cryptsetup KDF (argon2id, 1 GiB, 4 threads, 2 s) is defined once, in scripts/lib/rdx.sh.

/* ---------------- shapes ---------------- */
function rdx_valid_id(string $id): bool { return shive_valid_id($id); }
function rdx_valid_dataset(string $d): bool { return (bool)preg_match('#^[a-zA-Z0-9][\w.\-]*(/[\w.\-]+)*$#', $d); }
/* share key = dataset path below rdx-<id>: 1-3 ZFS-safe components, no leading dot/dash */
function rdx_valid_share_key(string $k): bool {
  if (strlen($k) > 128) return false;
  $parts = explode('/', $k);
  if (count($parts) > 3) return false;
  foreach ($parts as $p) if (!preg_match('/^[A-Za-z0-9_][A-Za-z0-9_.:-]{0,63}$/', $p)) return false;
  return true;
}
/* LUKS2 labels are at most 47 bytes; the label is also shown in notifications and on the sticker */
function rdx_valid_label(string $l): bool { return (bool)preg_match('/^[A-Za-z0-9][A-Za-z0-9._-]{0,46}$/', $l); }
function rdx_valid_uuid(string $u): bool { return (bool)preg_match('/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/', $u); }
/* a path below /mnt (share on any pool or the array); spaces are fine, it is always quoted */
function rdx_valid_source_path(string $p): bool {
  if (!preg_match('#^/mnt/[^/]+(/[^/]+)*$#', $p) || preg_match('/[\x00-\x1F\x7F]/', $p)) return false;
  foreach (explode('/', substr($p, 1)) as $c) if ($c === '.' || $c === '..') return false;
  return true;
}
/* one component of an assignment key: any directory name rsync can express in a merge file */
function rdx_valid_dir_component(string $c): bool {
  return $c !== '' && $c !== '.' && $c !== '..' && strlen($c) <= 255 && !str_contains($c, '/')
    && !preg_match('/[\x00-\x1F\x7F]/', $c) && (bool)preg_match('//u', $c);
}
/* assignment key: a top-level directory, or <split-dir>/<subdir> one level deeper */
function rdx_valid_assign_key(string $k): bool {
  $p = explode('/', $k);
  if (count($p) < 1 || count($p) > 2) return false;
  foreach ($p as $c) if (!rdx_valid_dir_component($c)) return false;
  return true;
}
function rdx_printable(string $s, int $max): bool {
  $len = function_exists('mb_strlen') ? mb_strlen($s, 'UTF-8') : strlen($s);
  return $len <= $max && (bool)preg_match('//u', $s) && !preg_match('/[\x00-\x1F\x7F]/u', $s);
}

/* ---------------- rdx.cfg ---------------- */
function rdx_cfg(): array {
  $c = @parse_ini_file(RDX_DIR . '/rdx.cfg', false, INI_SCANNER_RAW) ?: [];
  $c = array_map(fn($v) => trim((string)$v, "'\""), $c);
  return array_merge(RDX_CFG_DEFAULTS, array_intersect_key($c, RDX_CFG_DEFAULTS));
}
function rdx_cfg_validate(array $c): array {
  $e = [];
  $int = fn($k, $lo, $hi) => ctype_digit((string)$c[$k]) && (int)$c[$k] >= $lo && (int)$c[$k] <= $hi;
  foreach (['ENABLED', 'KEYSTORE_FLASH_OK'] as $k) if (!in_array($c[$k], ['yes', 'no'], true)) $e[] = "$k must be yes or no";
  if ($c['DOCK_SERIAL'] !== '' && !preg_match('/^[A-Za-z0-9._:-]{1,128}$/', $c['DOCK_SERIAL'])) $e[] = 'dock serial: letters, digits and ._:- only';
  if ($c['DOCK_BYID'] !== '' && !preg_match('/^usb-[A-Za-z0-9._:-]{1,160}$/', $c['DOCK_BYID'])) $e[] = 'dock device: a /dev/disk/by-id name starting with usb-';
  if ($c['KEYSTORE'] !== '' && (!preg_match('#^/(mnt|boot)/[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$#', $c['KEYSTORE']) || str_contains($c['KEYSTORE'], '..')))
    $e[] = 'key store: an absolute path below /mnt (letters, digits, ._-)';
  if ($c['KEYSTORE_DATASET'] !== '' && !rdx_valid_dataset($c['KEYSTORE_DATASET'])) $e[] = 'key store dataset: invalid ZFS dataset name';
  if (!preg_match('#^/mnt/[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$#', $c['ALTROOT']) || str_contains($c['ALTROOT'], '..')) $e[] = 'mount point: an absolute path below /mnt';
  foreach ([['SCRUB_EVERY_RUNS', 0, 1000], ['SCRUB_MAX_DAYS', 0, 3650], ['FILL_WARN', 1, 99], ['FILL_STOP', 1, 100],
            ['REMIND_DAYS', 0, 3650], ['ROTATION_HOURS', 1, 720], ['VERIFY_MONTHS', 1, 120],
            ['BRAKE_DELETE_PCT', 0, 100], ['BRAKE_CHANGE_PCT', 0, 100], ['LIVE_MAX_PASSES', 1, 10]] as [$k, $lo, $hi])
    if (!$int($k, $lo, $hi)) $e[] = "$k: whole number $lo-$hi";
  if (!$e && (int)$c['FILL_WARN'] >= (int)$c['FILL_STOP']) $e[] = 'fill warning level must be below the stop level';
  return $e;
}
function rdx_cfg_save(array $in): array {
  $c = array_map('strval', array_intersect_key(array_merge(rdx_cfg(), $in), RDX_CFG_DEFAULTS));
  if ($err = rdx_cfg_validate($c)) return $err;
  $out = '';
  foreach ($c as $k => $v) $out .= $k . "='" . $v . "'\n";   // validated: no quote, no $, no backtick
  rdx_write_if_changed(RDX_DIR . '/rdx.cfg', $out);
  return [];
}
/* flash wear: only touch the file when the content really changes */
function rdx_write_if_changed(string $file, string $data): bool {
  if (is_file($file) && file_get_contents($file) === $data) return false;
  @mkdir(dirname($file), 0755, true);
  $tmp = $file . '.tmp';
  if (@file_put_contents($tmp, $data) !== strlen($data) || !@rename($tmp, $file)) {
    @unlink($tmp);
    throw new RuntimeException("cannot write $file");
  }
  return true;
}

/* ---------------- model defaults / normalisation ---------------- */
function rdx_profile_defaults(): array {
  return ['id' => '', 'name' => '', 'description' => '', 'location' => '', 'created' => 0,
          'generation' => 1,     // +1 per rotation; a cartridge with an older generation has "rotation pending"
          'rotated' => 0, 'verified' => 0];
}
function rdx_cartridge_defaults(): array {
  return ['id' => '', 'label' => '', 'luks_uuid' => '', 'profile' => '', 'profile_generation' => 1,
          'passphrase_slot' => 1,  // rotation moves the passphrase to another slot; never assume 1
          'keyfile_slot' => 0,     // regenerating a lost keyfile moves it, too
          'state' => 'active', 'created' => 0, 'capacity' => 0,
          'last_seen' => 0, 'last_success' => 0, 'runs' => 0, 'runs_since_scrub' => 0, 'last_scrub' => 0,
          'verified' => 0,         // last successful passphrase test against this cartridge
          'used' => 0, 'free' => 0,   // pool usage after the last run (spreads new directories by free space)
          'orphans_confirmed' => [],  // orphaned datasets the user confirmed for deletion (WebGUI)
          'reminded' => 0,            // last "not seen for N days" reminder
          'retired' => 0,             // when it was retired
          'wipe' => '',               // retired: '' data kept (the passphrase still opens it) | quick (header gone) | running | incomplete | full (overwritten completely)
          'header' => ['time' => 0, 'epoch' => 0],
          'shares' => (object)[]]; // per share on this cartridge: {files, bytes, last_success, snapshot}
}
function rdx_share_defaults(): array {
  return ['source' => ['type' => 'zfs', 'dataset' => '', 'path' => ''], 'cartridges' => [],
          'assign' => (object)[], 'split' => [], 'handover' => (object)[],
          'brake' => ['delete_pct' => 10, 'change_pct' => 20, 'delete_action' => 'stop', 'change_action' => 'stop'],
          'inplace' => false, 'added' => 0];
}
function rdx_norm_profiles(array $p): array {
  $out = ['version' => 1, 'default' => (string)($p['default'] ?? ''), 'profiles' => []];
  foreach ((array)($p['profiles'] ?? []) as $id => $x) {
    if (!is_array($x)) continue;
    $x = array_merge(rdx_profile_defaults(), $x);
    $x['id'] = (string)$id;
    foreach (['created', 'generation', 'rotated', 'verified'] as $k) $x[$k] = (int)$x[$k];
    foreach (['name', 'description', 'location'] as $k) $x[$k] = (string)$x[$k];
    $out['profiles'][(string)$id] = $x;
  }
  foreach ($p as $k => $v) if (!array_key_exists($k, $out)) $out[$k] = $v;   // keep unknown keys (stage-2 vault)
  return $out;
}
function rdx_norm_cartridges(array $c): array {
  $out = ['version' => 1, 'cartridges' => [], 'shares' => []];
  foreach ((array)($c['cartridges'] ?? []) as $id => $x) {
    if (!is_array($x)) continue;
    $x = array_replace(rdx_cartridge_defaults(), $x);
    $x['id'] = (string)$id;
    foreach (['profile_generation', 'passphrase_slot', 'keyfile_slot', 'created', 'capacity', 'last_seen', 'last_success', 'runs',
              'runs_since_scrub', 'last_scrub', 'verified', 'used', 'free', 'reminded', 'retired'] as $k) $x[$k] = (int)$x[$k];
    $x['orphans_confirmed'] = array_values(array_map('strval', (array)$x['orphans_confirmed']));
    $x['header'] = array_merge(['time' => 0, 'epoch' => 0], (array)$x['header']);
    $x['shares'] = (array)$x['shares'];
    $out['cartridges'][(string)$id] = $x;
  }
  foreach ((array)($c['shares'] ?? []) as $key => $x) {
    if (!is_array($x)) continue;
    $d = rdx_share_defaults();
    $x = array_merge($d, $x);
    $x['source'] = array_merge($d['source'], (array)$x['source']);
    $x['brake'] = array_merge($d['brake'], (array)$x['brake']);
    foreach (['delete_pct', 'change_pct'] as $k) $x['brake'][$k] = (int)$x['brake'][$k];
    $x['cartridges'] = array_values(array_map('strval', (array)$x['cartridges']));
    $x['assign'] = array_map('strval', (array)$x['assign']);
    $x['split'] = array_values(array_map('strval', (array)$x['split']));
    $x['handover'] = (array)$x['handover'];
    $x['inplace'] = (bool)$x['inplace'];
    $x['added'] = (int)$x['added'];
    $out['shares'][(string)$key] = $x;
  }
  return $out;
}

/* ---------------- validation ---------------- */
/* The whole model must be consistent before anything is saved. "Every path exactly once" is
   enforced structurally: an assignment key may not be a prefix of another, a split directory is
   never assigned as a whole, and every target is a cartridge of the share's own set. */
function rdx_validate(array $profiles, array $carts): array {
  $e = [];
  $P = $profiles['profiles'];
  $names = [];
  foreach ($P as $id => $p) {
    if (!rdx_valid_id((string)$id) || $p['id'] !== (string)$id) { $e[] = "profile '$id': invalid id"; continue; }
    if (trim($p['name']) === '' || !rdx_printable($p['name'], 64)) $e[] = "profile [$id]: name must be 1-64 printable characters";
    $lk = strtolower(trim($p['name']));
    if (isset($names[$lk])) $e[] = "profile [$id]: the name '{$p['name']}' is already used by [{$names[$lk]}]";
    $names[$lk] = $id;
    if (!rdx_printable($p['description'], 500)) $e[] = "profile [$id]: description must be printable, at most 500 characters";
    if (!rdx_printable($p['location'], 200)) $e[] = "profile [$id]: location must be printable, at most 200 characters";
    if ($p['generation'] < 1) $e[] = "profile [$id]: generation must be >= 1";
  }
  if ($P && !isset($P[$profiles['default']])) $e[] = 'exactly one profile must be the default';
  if (!$P && $profiles['default'] !== '') $e[] = 'default profile set but there are no profiles';

  $C = $carts['cartridges'];
  $labels = []; $uuids = [];
  foreach ($C as $id => $c) {
    if (!rdx_valid_id((string)$id) || $c['id'] !== (string)$id) { $e[] = "cartridge '$id': invalid id"; continue; }
    if (!rdx_valid_label($c['label'])) $e[] = "cartridge [$id]: label must be 1-47 characters (letters, digits, ._-), starting with a letter or digit";
    if (!in_array($c['state'], ['active', 'retired'], true)) $e[] = "cartridge [$id]: state must be active or retired";
    if (!in_array($c['wipe'], ['', 'quick', 'running', 'incomplete', 'full'], true)) $e[] = "cartridge [$id]: invalid wipe state";
    if ($c['state'] === 'active') {
      $lk = strtolower($c['label']);
      if (isset($labels[$lk])) $e[] = "cartridge [$id]: label '{$c['label']}' is already used by [{$labels[$lk]}]";
      $labels[$lk] = $id;
      if (!isset($P[$c['profile']])) $e[] = "cartridge {$c['label']} [$id]: unknown passphrase profile '{$c['profile']}'";
    }
    if ($c['luks_uuid'] !== '') {
      if (!rdx_valid_uuid($c['luks_uuid'])) $e[] = "cartridge [$id]: invalid LUKS UUID";
      elseif (isset($uuids[$c['luks_uuid']])) $e[] = "cartridge [$id]: LUKS UUID already registered for [{$uuids[$c['luks_uuid']]}]";
      else $uuids[$c['luks_uuid']] = $id;
    }
    if ($c['passphrase_slot'] < 0 || $c['passphrase_slot'] > 31 || $c['keyfile_slot'] < 0 || $c['keyfile_slot'] > 31
        || $c['passphrase_slot'] === $c['keyfile_slot']) $e[] = "cartridge [$id]: keyfile and passphrase need two different slots 0-31";
  }

  $S = $carts['shares'];
  $sources = [];
  foreach ($S as $key => $s) {
    $key = (string)$key;
    $where = "share '$key'";
    if (!rdx_valid_share_key($key)) { $e[] = "$where: name must be 1-3 path components of letters, digits and _.:- (it becomes a dataset on the cartridge)"; continue; }
    $src = $s['source'];
    if ($src['type'] === 'zfs') {
      if (!rdx_valid_dataset($src['dataset'])) $e[] = "$where: invalid source dataset '{$src['dataset']}'";
      $sid = 'zfs:' . $src['dataset'];
    } elseif ($src['type'] === 'path') {
      if (!rdx_valid_source_path($src['path'])) $e[] = "$where: source path must be an absolute path below /mnt";
      $sid = 'path:' . $src['path'];
    } else { $e[] = "$where: source type must be zfs or path"; continue; }
    foreach ($sources as $other => $osid) {
      [$t1, $v1] = explode(':', $sid, 2); [$t2, $v2] = explode(':', $osid, 2);
      if ($t1 === $t2 && ($v1 === $v2 || str_starts_with($v1, $v2 . '/') || str_starts_with($v2, $v1 . '/')))
        $e[] = "$where: source overlaps with share '$other' - every file must belong to exactly one share";
    }
    $sources[$key] = $sid;
    if (!$s['cartridges']) $e[] = "$where: needs at least one cartridge";
    if (count($s['cartridges']) !== count(array_unique($s['cartridges']))) $e[] = "$where: a cartridge is listed twice";
    foreach ($s['cartridges'] as $cid) {
      if (!isset($C[$cid])) $e[] = "$where: unknown cartridge [$cid]";
      elseif ($C[$cid]['state'] !== 'active') $e[] = "$where: cartridge {$C[$cid]['label']} [$cid] is retired";
    }
    foreach (['delete_pct', 'change_pct'] as $k)
      if ($s['brake'][$k] < 0 || $s['brake'][$k] > 100) $e[] = "$where: brake $k must be 0-100";
    foreach (['delete_action', 'change_action'] as $k)
      if (!in_array($s['brake'][$k], ['stop', 'warn'], true)) $e[] = "$where: brake $k must be stop or warn";
    // assignment table
    foreach ($s['split'] as $sp) {
      if (!rdx_valid_dir_component($sp)) $e[] = "$where: invalid split directory '$sp'";
      if (isset($s['assign'][$sp])) $e[] = "$where: '$sp' is split one level deeper, so it cannot also be assigned as a whole";
    }
    if (count($s['split']) !== count(array_unique($s['split']))) $e[] = "$where: a split directory is listed twice";
    $keys = array_keys($s['assign']);
    foreach ($s['assign'] as $k => $cid) {
      $k = (string)$k;
      if (!rdx_valid_assign_key($k)) { $e[] = "$where: invalid directory '$k' in the assignment table"; continue; }
      if (!in_array($cid, $s['cartridges'], true)) $e[] = "$where: '$k' is assigned to [$cid], which is not a cartridge of this share";
      $parts = explode('/', $k);
      if (count($parts) === 2 && !in_array($parts[0], $s['split'], true)) $e[] = "$where: '$k' is one level deep, but '{$parts[0]}' is not marked as split";
    }
    foreach ($keys as $a) foreach ($keys as $b) {
      $a = (string)$a; $b = (string)$b;
      if ($a !== $b && str_starts_with($b, $a . '/')) $e[] = "$where: '$b' lies inside '$a' - every path must be assigned exactly once";
    }
    foreach ($s['handover'] as $k => $h) {
      $k = (string)$k; $h = (array)$h;
      if (!isset($s['assign'][$k])) { $e[] = "$where: handover for '$k', which is not in the assignment table"; continue; }
      if (($h['to'] ?? '') !== $s['assign'][$k]) $e[] = "$where: handover of '$k' must target its assigned cartridge";
      if (($h['from'] ?? '') === ($h['to'] ?? '') || !isset($C[$h['from'] ?? ''])) $e[] = "$where: handover of '$k' needs a different, known source cartridge";
      if (!in_array($h['state'] ?? '', ['copying', 'released'], true)) $e[] = "$where: handover state of '$k' must be copying or released";
    }
  }
  return $e;
}

/* ---------------- persistence (locked read-modify-write) ---------------- */
function rdx_load_profiles(): array {
  $j = json_decode((string)@file_get_contents(RDX_DIR . '/profiles.json'), true);
  return rdx_norm_profiles(is_array($j) ? $j : []);
}
function rdx_load_cartridges(): array {
  $j = json_decode((string)@file_get_contents(RDX_DIR . '/cartridges.json'), true);
  return rdx_norm_cartridges(is_array($j) ? $j : []);
}
/* PHP turns numeric keys ("2024", "123456") into integers, and json_encode writes an array with
   keys 0..n-1 as a list - a directory called "0" or a lone "2024" would silently lose its key.
   Every map in the model is therefore cast to an object right before encoding. */
function rdx_objectify(array $doc): array {
  foreach (['profiles', 'cartridges', 'shares'] as $k) if (isset($doc[$k]) && is_array($doc[$k])) {
    foreach ($doc[$k] as $id => $x) {
      if ($k === 'cartridges' && is_array($x)) { $x['shares'] = (object)(array)($x['shares'] ?? []); }
      if ($k === 'shares' && is_array($x)) { $x['assign'] = (object)(array)$x['assign']; $x['handover'] = (object)(array)$x['handover']; }
      $doc[$k][$id] = $x;
    }
    $doc[$k] = (object)$doc[$k];
  }
  return $doc;
}
function rdx_json(array $x): string {
  return json_encode(rdx_objectify($x), JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE) . "\n";
}
/* The only way to change the model: $fn gets both documents by reference, the result is
   normalised and validated as a whole, and only files whose content changed are written.
   Returns [] on success or the list of validation errors (nothing is written then). */
function rdx_update(callable $fn): array {
  @mkdir(RDX_VAR, 0700, true);
  $lock = fopen(RDX_VAR . '/model.lock', 'c');
  flock($lock, LOCK_EX);
  try {
    $p = rdx_load_profiles(); $c = rdx_load_cartridges();
    $r = $fn($p, $c);
    if ($r === false) return ['aborted'];
    if (is_string($r)) return [$r];               // the change was refused for this reason
    $p = rdx_norm_profiles($p); $c = rdx_norm_cartridges($c);
    if ($err = rdx_validate($p, $c)) return $err;
    try {
      rdx_write_if_changed(RDX_DIR . '/profiles.json', rdx_json($p));
      rdx_write_if_changed(RDX_DIR . '/cartridges.json', rdx_json($c));
    } catch (RuntimeException $ex) { return [$ex->getMessage()]; }
    return [];
  } finally { flock($lock, LOCK_UN); fclose($lock); }
}

/* ---------------- assignment: coverage, auto-assign ---------------- */
/* $listing: what is at the share root right now - [['name'=>..,'dir'=>bool,'bytes'=>int|null], ...]
   and, for every split directory, its children under $listing_split[<dir>] in the same shape.
   Returns the directories nobody owns yet and the assignment keys that no longer exist.
   Loose files (at the root or inside a split directory) always belong to the set's first
   cartridge, so they never need an entry. */
function rdx_coverage(array $share, array $listing, array $listingSplit = []): array {
  $unassigned = []; $stale = [];
  $present = [];
  foreach ($listing as $x) {
    if (empty($x['dir'])) continue;
    $n = (string)$x['name']; $present[$n] = $x;
    if (in_array($n, $share['split'], true)) {
      foreach ($listingSplit[$n] ?? [] as $y) {
        if (empty($y['dir'])) continue;
        $k = $n . '/' . $y['name']; $present[$k] = $y;
        if (!isset($share['assign'][$k])) $unassigned[] = ['key' => $k, 'bytes' => $y['bytes'] ?? null];
      }
    } elseif (!isset($share['assign'][$n])) {
      $unassigned[] = ['key' => $n, 'bytes' => $x['bytes'] ?? null];
    }
  }
  foreach (array_keys($share['assign']) as $k) {
    $k = (string)$k;
    if (!isset($present[$k])) $stale[] = $k;
  }
  return ['unassigned' => $unassigned, 'stale' => $stale];
}
/* New directories go to the cartridge of the set with the most free space (ties: set order).
   $free: [cartridge-id => bytes]; a directory's size, when known, is taken off its cartridge so
   several new directories spread out. Single-cartridge shares need no table at all. */
function rdx_plan_assign(array $share, array $unassigned, array $free): array {
  $set = $share['cartridges'];
  if (count($set) <= 1) return [];
  $f = [];
  foreach ($set as $cid) $f[$cid] = (int)($free[$cid] ?? 0);
  $out = [];
  foreach ($unassigned as $u) {
    $best = null;
    foreach ($set as $cid) if ($best === null || $f[$cid] > $f[$best]) $best = $cid;
    $out[$u['key']] = $best;
    $f[$best] -= (int)($u['bytes'] ?? 0);
  }
  return $out;
}

/* ---------------- rsync filter rules for one share on one cartridge ---------------- */
/* rsync treats a backslash as an escape only in a pattern that contains a wildcard character.
   $wild: the finished pattern will contain one anyway (e.g. "/***"), so \ * ? [ in the name are
   all escaped. Otherwise the name is escaped only if it brings its own *?[ along - a name with
   just a backslash stays literal, because without a wildcard rsync takes it verbatim. */
function rdx_rule_escape(string $name, bool $wild = true): string {
  if (!$wild && strpbrk($name, '*?[') === false) return $name;
  return addcslashes($name, '\\*?[');
}
/* Lines for an rsync merge file (--filter="merge FILE"), first match wins:
   - this cartridge's directories (and those it still holds during a handover) are included,
   - the set's first cartridge also keeps loose files at the root and inside split directories,
   - everything else is excluded, and --delete-excluded removes it from this cartridge.
   An empty list means "everything" (the share has a single cartridge). */
function rdx_rules(array $share, string $cid): array {
  if (count($share['cartridges']) <= 1) return [];
  $primary = $share['cartridges'][0];
  $mine = function (string $k) use ($share, $cid): bool {
    if (($share['assign'][$k] ?? null) === $cid) return true;
    return rdx_holds_handover($share, $k, $cid);
  };
  $rules = [];
  $split = $share['split']; sort($split, SORT_STRING);
  foreach ($split as $p) {
    $kids = [];
    foreach (array_keys($share['assign']) as $k) {
      $k = (string)$k;
      if (str_starts_with($k, $p . '/') && $mine($k)) $kids[] = substr($k, strlen($p) + 1);
    }
    sort($kids, SORT_STRING);
    if (!$kids && $cid !== $primary) continue;
    $ep = rdx_rule_escape($p); $epl = rdx_rule_escape($p, false);
    foreach ($kids as $x) $rules[] = '+ /' . $ep . '/' . rdx_rule_escape($x) . '/***';
    if ($cid === $primary) { $rules[] = '- /' . $ep . '/*/'; $rules[] = '+ /' . $epl . '/'; }
    else { $rules[] = '+ /' . $epl . '/'; $rules[] = '- /' . $ep . '/*'; }
  }
  $top = [];
  foreach (array_keys($share['assign']) as $k) { $k = (string)$k; if (!str_contains($k, '/') && $mine($k)) $top[] = $k; }
  sort($top, SORT_STRING);
  foreach ($top as $k) $rules[] = '+ /' . rdx_rule_escape($k) . '/***';
  $rules[] = $cid === $primary ? '- /*/' : '- /*';
  return $rules;
}

/* ---------------- two-phase handover ---------------- */
/* A directory moved to another cartridge stays on the old one ("copying") until the new
   cartridge reports a good run with it ("released"); only then does the old cartridge let
   --delete-excluded remove it, and the entry is gone after the old cartridge's next good run.
   So there is never a moment in which the directory is on no cartridge at all. */
function rdx_holds_handover(array $share, string $key, string $cid): bool {
  $h = $share['handover'][$key] ?? null;
  return $h && ($h['from'] ?? '') === $cid && ($h['state'] ?? '') === 'copying';
}
/* directories whose changes on this cartridge must not trip the brake */
function rdx_brake_exempt(array $share, string $cid): array {
  $out = [];
  foreach ($share['handover'] as $k => $h) {
    $h = (array)$h;
    if (($h['to'] ?? '') === $cid || (($h['from'] ?? '') === $cid && ($h['state'] ?? '') === 'released')) $out[] = (string)$k;
  }
  sort($out, SORT_STRING);
  return $out;
}
/* state after a successful run of this share on $cid */
function rdx_handover_after_success(array $share, string $cid): array {
  foreach ($share['handover'] as $k => $h) {
    $h = (array)$h;
    if (($h['to'] ?? '') === $cid && ($h['state'] ?? '') === 'copying') $share['handover'][$k]['state'] = 'released';
    elseif (($h['from'] ?? '') === $cid && ($h['state'] ?? '') === 'released') unset($share['handover'][$k]);
  }
  return $share;
}
/* reassign a directory: starts a handover unless the old owner never had it */
function rdx_reassign(array $share, string $key, string $to): array {
  $from = $share['assign'][$key] ?? null;
  $share['assign'][$key] = $to;
  if ($from === null || $from === $to) { unset($share['handover'][$key]); return $share; }
  $h = $share['handover'][$key] ?? null;
  if ($h && ($h['state'] ?? '') === 'copying' && ($h['from'] ?? '') === $to) { unset($share['handover'][$key]); return $share; }  // moved back before it arrived
  $share['handover'][$key] = ['from' => ($h && ($h['state'] ?? '') === 'copying') ? $h['from'] : $from, 'to' => $to, 'state' => 'copying', 'since' => time()];
  return $share;
}

/* ---------------- brake ---------------- */
/* Parses rsync --dry-run --itemize-changes --out-format='%i %l %n' output.
   Counted against what is on the cartridge for this share after its last good run ($totals:
   files, bytes): deleted files, and the data that changed files would overwrite. New files do
   not count (growth is normal - the fill forecast covers it). rsync prints the NEW size for a
   changed file and 0 for a deletion, so the old size comes from $oldSize(path) (stat on the
   cartridge). Paths under $exempt (directories in a handover) are ignored. A share without
   totals is on its first run: the brake is suspended. */
function rdx_brake_parse(string $line): ?array {
  $line = rtrim($line, "\r\n");
  if ($line === '') return null;
  if (str_starts_with($line, '*deleting')) {
    if (!preg_match('/^\*deleting\s+(\d+) (.*)$/s', $line, $m)) return null;
    return ['op' => 'del', 'size' => (int)$m[1], 'path' => $m[2]];
  }
  if (!preg_match('/^([<>ch.*][fdLDS][^ ]{9}) (\d+) (.*)$/s', $line, $m)) return null;
  $i = $m[1];
  if ($i[1] !== 'f') return ['op' => 'other', 'size' => 0, 'path' => $m[3]];
  if ($i[0] !== '>' && $i[0] !== '<') return ['op' => 'attr', 'size' => (int)$m[2], 'path' => $m[3]];
  if (substr($i, 2) === '+++++++++') return ['op' => 'new', 'size' => (int)$m[2], 'path' => $m[3]];
  return ['op' => 'chg', 'size' => (int)$m[2], 'path' => $m[3]];
}
function rdx_brake_bucket(string $path, array $split): string {
  $p = explode('/', $path);
  if (count($p) === 1) return '/';                       // loose file at the root
  if (in_array($p[0], $split, true) && count($p) > 2) return $p[0] . '/' . $p[1];
  return $p[0];
}
function rdx_brake(iterable $lines, ?array $totals, array $brake, callable $oldSize, array $exempt = [], array $split = []): array {
  $r = ['deleted_files' => 0, 'deleted_bytes' => 0, 'changed_files' => 0, 'changed_bytes' => 0, 'changed_new_bytes' => 0,
        'new_files' => 0, 'new_bytes' => 0, 'exempt' => 0, 'top' => []];
  $agg = [];
  foreach ($lines as $l) {
    $x = rdx_brake_parse((string)$l);
    if (!$x || $x['op'] === 'other' || $x['op'] === 'attr') continue;
    if (str_ends_with($x['path'], '/')) continue;        // directories: only their files count
    $skip = false;
    foreach ($exempt as $ex) if (str_starts_with($x['path'], rtrim($ex, '/') . '/')) { $skip = true; break; }
    if ($skip) { $r['exempt']++; continue; }
    $b = rdx_brake_bucket($x['path'], $split);
    if ($x['op'] === 'del') {
      $old = (int)$oldSize($x['path']);
      $r['deleted_files']++; $r['deleted_bytes'] += $old;
      $agg[$b]['deleted'] = ($agg[$b]['deleted'] ?? 0) + 1;
    } elseif ($x['op'] === 'chg') {
      $old = (int)$oldSize($x['path']);
      $r['changed_files']++; $r['changed_bytes'] += $old; $r['changed_new_bytes'] += $x['size'];
      $agg[$b]['changed'] = ($agg[$b]['changed'] ?? 0) + 1;
    } else {
      $r['new_files']++; $r['new_bytes'] += $x['size'];
    }
  }
  $r['first_run'] = $totals === null;
  $files = (int)($totals['files'] ?? 0); $bytes = (int)($totals['bytes'] ?? 0);
  $r['deleted_pct'] = $files > 0 ? round($r['deleted_files'] * 100 / $files, 2) : 0.0;
  $r['changed_pct'] = $bytes > 0 ? round($r['changed_bytes'] * 100 / $bytes, 2) : 0.0;
  $r['reasons'] = [];
  $verdict = 'ok';
  if (!$r['first_run']) {
    foreach ([['deleted_pct', 'delete_pct', 'delete_action', 'deleted files'], ['changed_pct', 'change_pct', 'change_action', 'changed data']] as [$v, $t, $act, $label]) {
      if ($r[$v] > $brake[$t]) {
        $r['reasons'][] = sprintf('%s %.2f %% > %d %%', $label, $r[$v], $brake[$t]);
        if ($brake[$act] === 'stop') $verdict = 'stop';
        elseif ($verdict === 'ok') $verdict = 'warn';
      }
    }
  }
  $r['verdict'] = $verdict;
  uasort($agg, fn($a, $b) => (($b['deleted'] ?? 0) + ($b['changed'] ?? 0)) <=> (($a['deleted'] ?? 0) + ($a['changed'] ?? 0)) ?: 0);
  foreach (array_slice($agg, 0, 10, true) as $dir => $v)
    $r['top'][] = ['dir' => (string)$dir, 'deleted' => $v['deleted'] ?? 0, 'changed' => $v['changed'] ?? 0];
  return $r;
}

/* ---------------- fill forecast ---------------- */
/* Worst case for the next run: everything new and every changed file needs new blocks, because
   the previous snapshot keeps the old ones, and deletions free nothing for the same reason. */
function rdx_fill(int $capacity, int $used, int $newBytes, int $changedBytes, int $warn, int $stop): array {
  $proj = $used + $newBytes + $changedBytes;
  $pct = $capacity > 0 ? round($proj * 100 / $capacity, 1) : 100.0;
  $state = $pct >= $stop ? 'stop' : ($pct >= $warn ? 'warn' : 'ok');
  return ['capacity' => $capacity, 'used' => $used, 'projected' => $proj, 'pct' => $pct, 'state' => $state,
          'now_pct' => $capacity > 0 ? round($used * 100 / $capacity, 1) : 100.0];
}

/* ---------------- read-side helpers ---------------- */
function rdx_model(): array {
  $p = rdx_load_profiles(); $c = rdx_load_cartridges();
  return ['cfg' => rdx_cfg(), 'profiles' => $p, 'cartridges' => $c, 'errors' => rdx_validate($p, $c)];
}
function rdx_objectify_model(array $m): array {
  $m['profiles'] = rdx_objectify($m['profiles']); $m['cartridges'] = rdx_objectify($m['cartridges']);
  return $m;
}
function rdx_share_get(string $key): ?array {
  $c = rdx_load_cartridges();
  return $c['shares'][$key] ?? null;
}
/* the source directory of a share: a ZFS dataset's mountpoint or the configured path */
function rdx_share_root(array $share): ?string {
  if ($share['source']['type'] === 'path') return $share['source']['path'];
  if (!function_exists('zfs_datasets')) require_once __DIR__ . '/zfs.php';
  $ds = zfs_datasets()[$share['source']['dataset']] ?? null;
  return $ds['mountpoint'] ?? null;
}
/* top-level listing (and children of split directories) of a directory, sizes left unknown */
function rdx_list_dir(string $root): array {
  $out = [];
  foreach (@scandir($root) ?: [] as $n) {
    if ($n === '.' || $n === '..' || $n === '.zfs') continue;
    $p = $root . '/' . $n;
    $out[] = ['name' => $n, 'dir' => is_dir($p) && !is_link($p), 'bytes' => null];
  }
  return $out;
}

/* ---------------- passphrases ---------------- */
function rdx_wordlist(): array {
  static $w = null;
  if ($w === null) {
    $w = [];
    foreach (@file(RDX_WORDLIST, FILE_IGNORE_NEW_LINES) ?: [] as $l) if (preg_match('/^[a-x]+$/', $l)) $w[] = $l;
  }
  return $w;
}
/* number of words for RDX_ENTROPY_BITS: 8 with the 6,500-word list (101 bits; 7 would be 88.7) */
function rdx_passphrase_words(): int {
  $n = count(rdx_wordlist());
  return $n > 1 ? (int)ceil(RDX_ENTROPY_BITS / log($n, 2)) : 0;
}
/* Diceware from a CSPRNG: lowercase a-x words separated by single spaces - types the same on a
   US or German layout, which matters on a borrowed emergency PC. */
function rdx_passphrase_generate(): string {
  $w = rdx_wordlist(); $k = rdx_passphrase_words();
  if ($k === 0) throw new RuntimeException('word list missing');
  $out = [];
  for ($i = 0; $i < $k; $i++) $out[] = $w[random_int(0, count($w) - 1)];
  return implode(' ', $out);
}
/* Strength of a passphrase the user brings along. Words from the list count as Diceware words,
   anything else is estimated per character from the character classes used (optimistic for
   real-world text - hence the warning threshold sits at the level of a generated passphrase). */
function rdx_passphrase_strength(string $p): array {
  $r = ['bits' => 0, 'ok' => false, 'errors' => [], 'warnings' => []];
  if ($p === '' || preg_match('/[\x00-\x1F\x7F]/', $p)) { $r['errors'][] = 'empty or contains control characters'; return $r; }
  if ($p !== trim($p) || str_contains($p, '  ')) $r['errors'][] = 'no leading, trailing or double spaces - they are invisible when typing it in an emergency';
  $words = explode(' ', $p);
  $list = array_flip(rdx_wordlist());
  if (count($words) >= 2 && !array_diff_key(array_flip($words), $list)) {
    $r['bits'] = round(count($words) * log(count($list), 2), 1);
  } else {
    $cs = 0;
    if (preg_match('/[a-z]/', $p)) $cs += 26;
    if (preg_match('/[A-Z]/', $p)) $cs += 26;
    if (preg_match('/[0-9]/', $p)) $cs += 10;
    if (str_contains($p, ' ')) $cs += 1;
    if (preg_match('/[^A-Za-z0-9 ]/', $p)) $cs += 33;
    $len = function_exists('mb_strlen') ? mb_strlen($p, 'UTF-8') : strlen($p);
    // repeated characters add little: count distinct characters at full weight, repeats at a quarter
    $distinct = count(array_unique(preg_split('//u', $p, -1, PREG_SPLIT_NO_EMPTY)));
    $r['bits'] = round(($distinct + ($len - $distinct) / 4) * log(max($cs, 2), 2), 1);
  }
  if ($r['bits'] < RDX_MIN_OWN_BITS) $r['errors'][] = sprintf('too weak (about %.0f bits, at least %d needed)', $r['bits'], RDX_MIN_OWN_BITS);
  elseif ($r['bits'] < RDX_ENTROPY_BITS) $r['warnings'][] = sprintf('weaker than a generated passphrase (about %.0f bits instead of %d or more)', $r['bits'], RDX_ENTROPY_BITS);
  if (preg_match('/[^a-x0-9 ]/', $p)) $r['warnings'][] = 'contains characters that sit elsewhere on other keyboard layouts (y, z, capitals, umlauts, punctuation) - typing it on an emergency PC with a US layout may fail';
  $r['ok'] = !$r['errors'];
  return $r;
}

/* ---------------- audit log (in the key store, never secrets) ---------------- */
function rdx_audit(string $action, array $kv = []): bool {
  $ks = rdx_cfg()['KEYSTORE'];
  if ($ks === '' || !is_dir($ks)) return false;
  $line = date('c') . ' ' . preg_replace('/[^A-Za-z0-9_.-]/', '_', $action);
  foreach ($kv as $k => $v) $line .= ' ' . preg_replace('/[^A-Za-z0-9_]/', '_', (string)$k) . '=' . preg_replace('/[\s\x00-\x1F\x7F]+/', '_', (string)$v);
  $f = $ks . '/audit.log';
  $new = !is_file($f);
  $ok = file_put_contents($f, $line . "\n", FILE_APPEND | LOCK_EX) !== false;
  if ($new) @chmod($f, 0600);
  return $ok;
}

/* ---------------- key store: safety checks (the traffic light) ---------------- */
/* Each check: green = fine, yellow = backup runs with a warning, red = no backup until fixed.
   Detection paths: ZFS pool vdevs (zpool status -P) or the mount source (findmnt) are followed
   down with lsblk; any "crypt" layer below every vdev means LUKS. ZFS native encryption counts as
   encrypted too. */
function rdx_cmd_lines(string $cmd): array {
  exec($cmd . ' 2>/dev/null', $out, $rc);
  return $rc === 0 ? $out : [];
}
function rdx_dev_encrypted(string $dev): ?bool {
  $types = rdx_cmd_lines('lsblk -nso TYPE ' . escapeshellarg($dev));
  if (!$types) return null;
  return in_array('crypt', array_map('trim', $types), true);
}
function rdx_path_storage(string $path): array {
  $m = rdx_cmd_lines('findmnt -no SOURCE,FSTYPE -T ' . escapeshellarg($path));
  [$src, $fs] = array_pad(preg_split('/\s+/', trim($m[0] ?? '')), 2, '');
  $src = preg_replace('/\[.*$/', '', $src);   // bind mounts: dataset[/subdir]
  return ['source' => $src, 'fstype' => $fs];
}
function rdx_keystore_encryption(string $path, string $dataset): array {
  if ($dataset !== '') {
    $enc = trim(rdx_cmd_lines('zfs get -H -o value encryption ' . escapeshellarg($dataset))[0] ?? '');
    if ($enc !== '' && $enc !== 'off' && $enc !== '-') return ['state' => true, 'how' => "ZFS native encryption ($enc)"];
    $pool = explode('/', $dataset)[0];
    $devs = [];
    foreach (rdx_cmd_lines('zpool status -P ' . escapeshellarg($pool)) as $l)
      if (preg_match('#^\s+(/dev/\S+)\s#', $l, $m)) $devs[] = $m[1];
  } else {
    $st = rdx_path_storage($path);
    $devs = str_starts_with($st['source'], '/dev/') ? [$st['source']] : [];
  }
  if (!$devs) return ['state' => null, 'how' => 'could not determine the devices below the key store'];
  $all = true;
  foreach ($devs as $d) {
    $e = rdx_dev_encrypted($d);
    if ($e === null) return ['state' => null, 'how' => "could not inspect $d"];
    $all = $all && $e;
  }
  return ['state' => $all, 'how' => $all ? 'LUKS below ' . implode(', ', $devs) : 'not encrypted: ' . implode(', ', $devs)];
}
/* the Unraid share a path belongs to: /mnt/<pool or disk>/<share>/... */
function rdx_share_of_path(string $path): ?string {
  if (!preg_match('#^/mnt/([^/]+)/([^/]+)#', $path, $m)) return null;
  if (in_array($m[1], ['user', 'user0', 'disks', 'remotes', 'addons', 'rootshare'], true)) return null;
  return $m[2];
}
function rdx_share_exported(string $share): array {
  $why = [];
  $cfg = @parse_ini_file("/boot/config/shares/$share.cfg", false, INI_SCANNER_RAW);
  if (is_array($cfg)) {
    $smb = trim((string)($cfg['shareExport'] ?? '-'), '"'); $nfs = trim((string)($cfg['shareExportNFS'] ?? '-'), '"');
    if ($smb !== '-') $why[] = "SMB export is '$smb' in shares/$share.cfg";
    if ($nfs !== '-') $why[] = "NFS export is '$nfs' in shares/$share.cfg";
  } else {
    $why[] = "no shares/$share.cfg - Unraid would create the share with its default export settings";
  }
  $smbconf = (string)@file_get_contents('/etc/samba/smb-shares.conf');
  if ($smbconf !== '' && preg_match('/^\[' . preg_quote($share, '/') . '\]\s*$/mi', $smbconf)) $why[] = 'currently exported via SMB';
  $exports = (string)@file_get_contents('/etc/exports');
  if ($exports !== '' && preg_match('#"?/mnt/user/' . preg_quote($share, '#') . '"?\s#', $exports)) $why[] = 'currently exported via NFS';
  return $why;
}
function rdx_keystore_status(?array $cfg = null): array {
  $cfg = $cfg ?? rdx_cfg();
  $path = $cfg['KEYSTORE']; $ds = $cfg['KEYSTORE_DATASET'];
  $checks = [];
  $add = function (string $id, string $level, string $msg) use (&$checks) { $checks[] = ['id' => $id, 'level' => $level, 'msg' => $msg]; };
  if ($path === '') {
    $add('configured', 'red', 'no key store has been set up yet');
    return ['path' => '', 'dataset' => '', 'level' => 'red', 'backup_allowed' => false, 'checks' => $checks];
  }
  // 1. not on the flash
  $onFlash = str_starts_with(rtrim($path, '/') . '/', '/boot/');
  if ($onFlash) $add('flash', $cfg['KEYSTORE_FLASH_OK'] === 'yes' ? 'yellow' : 'red',
    $cfg['KEYSTORE_FLASH_OK'] === 'yes' ? 'on the flash drive (accepted as a stopgap): keyfiles lie unencrypted on the stick and in a flash backup'
                                        : 'on the flash drive - keyfiles would lie unencrypted on the stick and in a flash backup; choose a pool');
  else $add('flash', 'green', 'not on the flash drive');
  if (str_starts_with($path, '/mnt/user/') || str_starts_with($path, '/mnt/user0/')) $add('pool_path', 'red', 'use the pool path (/mnt/<pool>/...), not a user share path');
  // 2. reachable
  $var = @parse_ini_file('/var/local/emhttp/var.ini', false, INI_SCANNER_RAW) ?: [];
  $started = trim((string)($var['mdState'] ?? ''), '"') === 'STARTED';
  $dirsOk = is_dir($path) && is_writable($path);
  foreach (['keys', 'verifiers', 'headers'] as $d) $dirsOk = $dirsOk && is_dir("$path/$d");
  if (!$onFlash && !$started) $add('reachable', 'red', 'the array is not started');
  elseif (!$dirsOk) $add('reachable', 'red', "not reachable or incomplete: $path (keys/, verifiers/, headers/)");
  else $add('reachable', 'green', 'reachable');
  // 3. encrypted
  if ($onFlash) $add('encrypted', 'yellow', 'the flash drive is not encrypted');
  elseif ($dirsOk) {
    $enc = rdx_keystore_encryption($path, $ds);
    $add('encrypted', $enc['state'] === true ? 'green' : 'yellow',
      $enc['state'] === true ? 'encrypted (' . $enc['how'] . ')' : 'keyfiles lie unencrypted on disk - ' . $enc['how']);
  }
  // 4. not exported
  $share = $onFlash ? null : rdx_share_of_path($path);
  if ($share !== null) {
    $why = rdx_share_exported($share);
    $add('not_shared', $why ? 'red' : 'green', $why ? "share '$share' must not be exported: " . implode('; ', $why) : "share '$share' is not exported");
  }
  // 5. no foreign snapshots (Shive itself never snapshots the key store)
  if ($ds !== '') {
    $snaps = rdx_cmd_lines('zfs list -H -t snapshot -o name -d 1 ' . escapeshellarg($ds));
    $add('snapshots', $snaps ? 'yellow' : 'green', $snaps ? 'keys are contained in snapshots made by other tools: ' . implode(', ', array_slice($snaps, 0, 5)) . (count($snaps) > 5 ? ', ...' : '') : 'no snapshots of the key store');
  }
  $levels = array_column($checks, 'level');
  $level = in_array('red', $levels, true) ? 'red' : (in_array('yellow', $levels, true) ? 'yellow' : 'green');
  return ['path' => $path, 'dataset' => $ds, 'level' => $level, 'backup_allowed' => $level !== 'red', 'checks' => $checks,
          'orphans' => $dirsOk ? rdx_keystore_orphans($path) : []];
}
/* Files in the key store that belong to no active cartridge: the key file of a cartridge that was set
   up again over the old one, a header backup whose cartridge is gone. They open nothing any more
   but are secret material, so the Keyring tab lists them and deletes them on request. Never
   deleted by themselves: after losing cartridges.json they are the way to take a cartridge back. */
function rdx_keystore_orphans(string $path): array {
  $c = rdx_load_cartridges(); $uuids = []; $ids = [];
  foreach ($c['cartridges'] as $id => $x) if ($x['state'] === 'active') { $ids[(string)$id] = 1; $uuids[(string)$x['luks_uuid']] = 1; }
  $out = [];
  foreach (glob(rtrim($path, '/') . '/keys/*.key') ?: [] as $f) {
    $n = basename($f, '.key');
    if (rdx_valid_uuid($n) && !isset($uuids[$n])) $out[] = 'keys/' . basename($f);
  }
  foreach (glob(rtrim($path, '/') . '/headers/*.img') ?: [] as $f) {
    $n = basename($f, '.img');
    if (rdx_valid_id($n) && !isset($ids[$n])) $out[] = 'headers/' . basename($f);
  }
  return $out;
}

/* ---------------- model operations used by shive-rdx-keys ---------------- */
function rdx_profile_meta_errors(array $m): array {
  $e = [];
  if (isset($m['name']) && (trim((string)$m['name']) === '' || !rdx_printable((string)$m['name'], 64))) $e[] = 'name must be 1-64 printable characters';
  if (isset($m['description']) && !rdx_printable((string)$m['description'], 500)) $e[] = 'description: printable, at most 500 characters';
  if (isset($m['location']) && !rdx_printable((string)$m['location'], 200)) $e[] = 'location: printable, at most 200 characters';
  return $e;
}
/* cartridges whose passphrase is still from an older generation of their profile */
function rdx_rotation_pending(array $profiles, array $carts, string $pid): array {
  $gen = $profiles['profiles'][$pid]['generation'] ?? 1; $out = [];
  foreach ($carts['cartridges'] as $id => $c)
    if ($c['state'] === 'active' && $c['profile'] === $pid && $c['profile_generation'] < $gen) $out[] = (string)$id;
  return $out;
}

/* ---------------- register / retire a cartridge ---------------- */
/* $in: {cartridge:{id,label,luks_uuid,profile,capacity,passphrase_slot,keyfile_slot,header},
         shares:[existing share keys to add this cartridge to],
         new_shares:{key:{source:{type,dataset|path}}}}
   Applied to both documents in one go, so a cartridge and the shares it was set up for appear
   together or not at all. The same function serves the dry run before anything is formatted. */
function rdx_apply_register(array &$p, array &$c, array $in): void {
  $x = (array)($in['cartridge'] ?? []);
  $id = (string)($x['id'] ?? '');
  $pid = (string)($x['profile'] ?? '');
  $cfg = rdx_cfg();
  $c['cartridges'][$id] = [
    'label' => (string)($x['label'] ?? ''), 'luks_uuid' => (string)($x['luks_uuid'] ?? ''), 'profile' => $pid,
    'profile_generation' => (int)($p['profiles'][$pid]['generation'] ?? 1),
    'passphrase_slot' => (int)($x['passphrase_slot'] ?? 1), 'keyfile_slot' => (int)($x['keyfile_slot'] ?? 0),
    'state' => 'active', 'created' => time(), 'capacity' => (int)($x['capacity'] ?? 0),
    'verified' => time(),                     // the passphrase was just tested against the verifier
    'header' => (array)($x['header'] ?? ['time' => 0, 'epoch' => 0]), 'shares' => [],
  ];
  foreach ((array)($in['shares'] ?? []) as $k) {
    $k = (string)$k;
    if (!isset($c['shares'][$k])) { $c['shares'][$k] = ['source' => ['type' => '?'], 'cartridges' => []]; continue; }  // fails validation
    if (!in_array($id, $c['shares'][$k]['cartridges'], true)) $c['shares'][$k]['cartridges'][] = $id;
  }
  foreach ((array)($in['new_shares'] ?? []) as $k => $sh) {
    $k = (string)$k;
    if (isset($c['shares'][$k])) { $c['shares'][$k]['cartridges'] = []; continue; }  // name taken: fails validation
    $c['shares'][$k] = ['source' => (array)($sh['source'] ?? []), 'cartridges' => [$id], 'added' => time(),
      'brake' => ['delete_pct' => (int)$cfg['BRAKE_DELETE_PCT'], 'change_pct' => (int)$cfg['BRAKE_CHANGE_PCT'],
                  'delete_action' => 'stop', 'change_action' => 'stop']];
  }
}
function rdx_register_check(array $in): array {
  $p = rdx_load_profiles(); $c = rdx_load_cartridges();
  $x = (array)($in['cartridge'] ?? []);
  $e = [];
  if (!rdx_valid_id((string)($x['id'] ?? ''))) $e[] = 'invalid cartridge id';
  elseif (isset($c['cartridges'][$x['id']])) $e[] = 'cartridge id already in use';
  rdx_apply_register($p, $c, $in);
  return array_merge($e, rdx_validate(rdx_norm_profiles($p), rdx_norm_cartridges($c)));
}
/* Retire: the record stays (history), the label becomes free, the cartridge leaves every set and
   its directories become unassigned (the next run of a remaining cartridge picks them up).
   Refused while a share would be left without any cartridge. */
function rdx_apply_retire(array &$p, array &$c, string $id): array {
  if (!isset($c['cartridges'][$id]) || $c['cartridges'][$id]['state'] !== 'active') return ['unknown or already retired cartridge'];
  $orphans = [];
  foreach ($c['shares'] as $k => $sh) {
    if (!in_array($id, $sh['cartridges'], true)) continue;
    $left = array_values(array_diff($sh['cartridges'], [$id]));
    if (!$left) { $orphans[] = (string)$k; continue; }
    $c['shares'][$k]['cartridges'] = $left;
    foreach ($sh['assign'] as $dir => $cid) if ($cid === $id) unset($c['shares'][$k]['assign'][$dir], $c['shares'][$k]['handover'][$dir]);
    foreach ($sh['handover'] as $dir => $h) if (($h['from'] ?? '') === $id || ($h['to'] ?? '') === $id) unset($c['shares'][$k]['handover'][$dir]);
  }
  if ($orphans) return ['these shares would be left without a cartridge - give them another cartridge or remove them first: ' . implode(', ', $orphans)];
  $c['cartridges'][$id]['state'] = 'retired';
  $c['cartridges'][$id]['retired'] = time();
  return [];
}

/* Rename: the label is only a record (a cartridge is recognised by its LUKS UUID and id), so this
   needs no cartridge in the dock; rdx_validate checks the format and that no other cartridge uses it. */
function rdx_cart_rename(string $id, string $label): array {
  if (!rdx_valid_label($label)) return ['label must be 1-47 characters (letters, digits, ._-), starting with a letter or digit'];
  return rdx_update(function (&$p, &$c) use ($id, $label) {
    if (!isset($c['cartridges'][$id])) return 'unknown cartridge';
    $c['cartridges'][$id]['label'] = $label;
  });
}

/* ---------------- after a backup run ---------------- */
/* $r: {id, success:bool, used, free, scrubbed:bool, shares:{key:{files,bytes,snapshot}}, destroyed:[keys]}
   Shares listed under "shares" had a good run: their totals (the brake's reference next time) and
   the two-phase handover advance. Orphans that were destroyed leave the confirmation list. */
function rdx_apply_run(array &$c, array $r): void {
  $id = (string)($r['id'] ?? '');
  if (!isset($c['cartridges'][$id])) return;
  $x = &$c['cartridges'][$id];
  $now = time();
  $x['last_seen'] = $now; $x['runs']++;
  if (isset($r['used'])) $x['used'] = (int)$r['used'];
  if (isset($r['free'])) $x['free'] = (int)$r['free'];
  if (!empty($r['scrubbed'])) { $x['last_scrub'] = $now; $x['runs_since_scrub'] = 0; } else $x['runs_since_scrub']++;
  if (!empty($r['success'])) $x['last_success'] = $now;
  foreach ((array)($r['shares'] ?? []) as $k => $t) {
    $k = (string)$k;
    $x['shares'][$k] = ['files' => (int)($t['files'] ?? 0), 'bytes' => (int)($t['bytes'] ?? 0), 'last_success' => $now,
                        'snapshot' => (string)($t['snapshot'] ?? '')];
    if (isset($c['shares'][$k])) $c['shares'][$k] = rdx_handover_after_success($c['shares'][$k], $id);
  }
  foreach ((array)($r['destroyed'] ?? []) as $k) {
    $x['orphans_confirmed'] = array_values(array_diff($x['orphans_confirmed'], [(string)$k]));
    unset($x['shares'][(string)$k]);
  }
  unset($x);
}
/* scrub due? every Nth run or when the last one is too old */
function rdx_scrub_due(array $cart, array $cfg): bool {
  $n = (int)$cfg['SCRUB_EVERY_RUNS']; $days = (int)$cfg['SCRUB_MAX_DAYS'];
  if ($n > 0 && $cart['runs_since_scrub'] + 1 >= $n) return true;
  if ($days > 0 && ($cart['last_scrub'] === 0 || time() - $cart['last_scrub'] > $days * 86400)) return true;
  return false;
}

/* ---------------- trigger: udev rule ---------------- */
/* One rule for the registered dock, only while RDX is enabled. It fires on a real medium change
   (DISK_MEDIA_CHANGE=1: insert and removal; partprobe/BLKRRPART changes do not carry it) and when
   the dock itself appears with a cartridge (add). The trigger only queues a job with "at now". */
function rdx_udev_rule(array $cfg): string {
  if ($cfg['ENABLED'] !== 'yes' || $cfg['DOCK_SERIAL'] === '') return '';
  $run = SHIVE_SCRIPTS . '/shive-rdx-trigger';
  $m = 'SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", ENV{ID_SERIAL}=="' . $cfg['DOCK_SERIAL'] . '"';   // validated: [A-Za-z0-9._:-]
  // The third line accepts a synthetic event, which starts a backup of the inserted cartridge
  // without taking it out and putting it back:
  //   echo "change $(cat /proc/sys/kernel/random/uuid) SHIVERDX=1" > /sys/block/sdX/uevent
  // The kernel delivers extra variables of a synthetic event prefixed with SYNTH_ARG_ and accepts
  // only letters and digits in their names (DISK_MEDIA_CHANGE=1 is refused: EINVAL).
  return "# Shive RDX - generated from rdx.cfg, do not edit. Starts a backup when a cartridge is inserted.\n"
       . "ACTION==\"change\", ENV{DISK_MEDIA_CHANGE}==\"1\", $m, RUN+=\"$run change\"\n"
       . "ACTION==\"change\", ENV{SYNTH_ARG_SHIVERDX}==\"1\", $m, RUN+=\"$run change\"\n"
       . "ACTION==\"add\", $m, RUN+=\"$run add\"\n";
}
/* writes or removes the rule; returns true when something changed (the caller reloads udev) */
function rdx_udev_write(?array $cfg = null): bool {
  $rule = rdx_udev_rule($cfg ?? rdx_cfg());
  $cur = is_file(RDX_UDEV_RULE) ? (string)file_get_contents(RDX_UDEV_RULE) : null;
  if ($rule === '') { if ($cur === null) return false; @unlink(RDX_UDEV_RULE); return true; }
  if ($cur === $rule) return false;
  @mkdir(dirname(RDX_UDEV_RULE), 0755, true);
  file_put_contents(RDX_UDEV_RULE, $rule);
  return true;
}

/* ---------------- reminders ---------------- */
/* Active cartridges not seen for REMIND_DAYS; each is reminded again at most once a week. */
function rdx_remind_due(array $carts, array $cfg, int $now): array {
  $days = (int)$cfg['REMIND_DAYS']; $out = [];
  if ($days <= 0) return [];
  foreach ($carts['cartridges'] as $id => $c) {
    if ($c['state'] !== 'active') continue;
    $seen = $c['last_seen'] ?: $c['created'];          // never inserted since setup: count from setup
    if ($seen === 0 || $now - $seen < $days * 86400) continue;
    if ($c['reminded'] && $now - $c['reminded'] < 7 * 86400) continue;
    $out[] = ['id' => (string)$id, 'label' => $c['label'], 'days' => intdiv($now - $seen, 86400)];
  }
  return $out;
}

/* ---------------- WebGUI overview ---------------- */
function rdx_json_file(string $f): ?array {
  $j = json_decode((string)@file_get_contents($f), true);
  return is_array($j) ? $j : null;
}
/* first 16 hex digits of the key file's SHA-256, grouped - identifies it, reveals nothing */
function rdx_key_fingerprint(string $file): ?string {
  if (!is_file($file)) return null;
  return implode(' ', str_split(substr(hash_file('sha256', $file), 0, 16), 4));
}
/* everything the RDX and Keyring tabs show, in one read; never a secret */
function rdx_overview(): array {
  $cfg = rdx_cfg(); $p = rdx_load_profiles(); $c = rdx_load_cartridges(); $now = time();
  $ks = rdx_keystore_status($cfg);
  $active = rdx_json_file(RDX_VAR . '/run/active.json');
  $running = $active && !empty($active['pid']) && file_exists('/proc/' . (int)$active['pid']) ? $active : null;
  $init = rdx_json_file(RDX_VAR . '/init.json');
  if ($init && ($init['phase'] ?? '') !== 'FAILED' && !file_exists('/proc/' . (int)($init['pid'] ?? 0))) $init = null;
  $profiles = [];
  foreach ($p['profiles'] as $id => $x) {
    $id = (string)$id;
    $until = (int)@file_get_contents(RDX_VAR . "/rotation/$id.until");
    $x['default'] = $p['default'] === $id;
    $x['cartridges'] = []; $x['rotation_pending'] = [];
    foreach ($c['cartridges'] as $cid => $cc) if ($cc['state'] === 'active' && $cc['profile'] === $id) {
      $x['cartridges'][] = $cc['label'];
      if ($cc['profile_generation'] < $x['generation']) $x['rotation_pending'][] = $cc['label'];
    }
    $x['window_until'] = $until > $now && is_file(RDX_VAR . "/rotation/$id.pass") ? $until : 0;
    $x['verifier'] = $cfg['KEYSTORE'] !== '' && is_file($cfg['KEYSTORE'] . "/verifiers/$id.luks");
    $profiles[] = $x;
  }
  $carts = [];
  foreach ($c['cartridges'] as $id => $x) {
    $id = (string)$id;
    $prof = $p['profiles'][$x['profile']] ?? null;
    $x['profile_name'] = $prof['name'] ?? '?';
    $kf = $cfg['KEYSTORE'] !== '' && $x['luks_uuid'] !== '' ? $cfg['KEYSTORE'] . '/keys/' . $x['luks_uuid'] . '.key' : '';
    $x['keyfile'] = $kf !== '' ? rdx_key_fingerprint($kf) : null;
    $hb = $cfg['KEYSTORE'] !== '' ? $cfg['KEYSTORE'] . "/headers/$id.img" : '';
    $x['header_file'] = $hb !== '' && is_file($hb);
    $x['rotation_pending'] = $prof && $x['profile_generation'] < $prof['generation'];
    $x['fill_pct'] = ($x['used'] + $x['free']) > 0 ? round($x['used'] * 100 / ($x['used'] + $x['free']), 1) : null;
    $x['last_run'] = rdx_json_file(RDX_VAR . "/runs/$id.json");
    $x['set_shares'] = [];
    foreach ($c['shares'] as $k => $sh) if (in_array($id, $sh['cartridges'], true)) $x['set_shares'][] = (string)$k;
    $w = [];
    if ($x['state'] === 'active') {
      if ($x['keyfile'] === null) $w[] = 'key file missing - regenerate it with the passphrase';
      if (!$x['header_file']) $w[] = 'no header backup';
      if ($x['verified'] === 0) $w[] = 'passphrase never verified';
      elseif ($now - $x['verified'] > (int)$cfg['VERIFY_MONTHS'] * 30 * 86400) $w[] = 'passphrase not verified for over ' . $cfg['VERIFY_MONTHS'] . ' months';
      if ($x['rotation_pending']) $w[] = 'rotation pending';
      $seen = $x['last_seen'] ?: $x['created'];
      if ((int)$cfg['REMIND_DAYS'] > 0 && $seen && $now - $seen > (int)$cfg['REMIND_DAYS'] * 86400) $w[] = 'not seen for ' . intdiv($now - $seen, 86400) . ' days';
    }
    $x['warnings'] = $w;
    // a job that was running when the server went down is not running any more
    if ($x['wipe'] === 'running') {
      $sj = rdx_json_file(RDX_VAR . '/run/shred.json');
      if (!$sj || ($sj['cartridge'] ?? '') !== $id || empty($sj['pid']) || !file_exists('/proc/' . (int)$sj['pid'])) $x['wipe'] = 'incomplete';
    }
    $x['shares'] = (object)$x['shares'];
    $carts[] = $x;
  }
  $shares = [];
  foreach ($c['shares'] as $k => $sh) {
    $sh['key'] = (string)$k;
    $sh['mode'] = $sh['source']['type'] === 'zfs' ? rdx_source_mode($sh['source']['dataset']) : ['mode' => 'live', 'schedules' => []];
    $sh['labels'] = array_map(fn($cid) => $c['cartridges'][$cid]['label'] ?? $cid, $sh['cartridges']);
    $sh['last'] = (object)array_filter(array_map(fn($cid) => (int)($c['cartridges'][$cid]['shares'][$k]['last_success'] ?? 0), array_combine($sh['cartridges'], $sh['cartridges']) ?: []));
    $sh['assign'] = (object)$sh['assign']; $sh['handover'] = (object)$sh['handover'];
    $shares[] = $sh;
  }
  $dockDev = $cfg['DOCK_BYID'] !== '' ? '/dev/disk/by-id/' . $cfg['DOCK_BYID'] : '';
  return [
    'ok' => true, 'cfg' => $cfg, 'enabled' => $cfg['ENABLED'] === 'yes', 'errors' => rdx_validate($p, $c),
    'dock' => ['byid' => $cfg['DOCK_BYID'], 'serial' => $cfg['DOCK_SERIAL'], 'connected' => $dockDev !== '' && file_exists($dockDev)],
    'keystore' => $ks, 'profiles' => $profiles, 'cartridges' => $carts, 'shares' => $shares,
    'running' => $running, 'init' => $init, 'words' => rdx_passphrase_words(),
  ];
}

/* ---------------- WebGUI: shares and the assignment table ---------------- */
/* Which snapshot does a backup of this ZFS source read?
   - 'fresh':    RDX takes its own snapshot when the cartridge is inserted (a plain zfs snapshot:
                 crash-consistent, containers keep running) and removes it afterwards.
   - 'schedule': an enabled, Docker-aware Shive schedule covers the dataset. Its snapshots are taken
                 with the containers stopped, so RDX reads the newest of those instead
                 (prefixes = those schedules' tag prefixes; interval = the shortest of their
                 intervals, null for a custom cron). RDX's own snapshots never count. */
function rdx_source_mode(string $ds): array {
  $under = fn(string $x, string $base) => $x === $base || str_starts_with($x . '/', $base . '/');
  $prefixes = []; $names = []; $interval = null;
  static $schedules = null; $schedules ??= shive_schedules();   // read once per request
  foreach ($schedules as $s) {
    if (empty($s['enabled']) || empty($s['docker_aware'])) continue;
    $covered = false;
    foreach ($s['datasets'] as $d) if ($ds === $d || (!empty($s['recursive']) && $under($ds, $d))) $covered = true;
    foreach ($s['exclude_datasets'] ?? [] as $x) if ($under($ds, $x)) $covered = false;
    if (!$covered) continue;
    $prefixes[] = $s['tag_prefix']; $names[] = $s['name'];
    $iv = shive_interval_seconds($s);
    if ($iv !== null) $interval = $interval === null ? $iv : min($interval, $iv);
  }
  return $prefixes ? ['mode' => 'schedule', 'prefixes' => $prefixes, 'schedules' => $names, 'interval' => $interval]
                   : ['mode' => 'fresh', 'prefixes' => [], 'schedules' => [], 'interval' => null];
}
/* May this be a backup source? null = yes, otherwise the reason. The source must exist, and it must
   not hold the key store (keyfiles, headers and verifiers never go onto a cartridge) nor the
   mount point of the cartridge (the backup would copy itself). */
function rdx_source_check(array $src, array $cfg): ?string {
  $within = fn(string $a, string $b) => $a === $b || str_starts_with(rtrim($a, '/') . '/', rtrim($b, '/') . '/');
  $root = null;
  if (($src['type'] ?? '') === 'path') {
    $p = (string)($src['path'] ?? '');
    if (!rdx_valid_source_path($p)) return 'the source must be a folder below /mnt';
    if (!is_dir($p)) return sprintf('the source folder does not exist: %s', $p);
    $root = rtrim($p, '/');
  } else {
    if (!function_exists('zfs_datasets')) require_once __DIR__ . '/zfs.php';
    $d = (string)($src['dataset'] ?? '');
    static $all = null; $all ??= zfs_datasets();   // one `zfs list` per request, also when every candidate is checked
    $ds = $all[$d] ?? null;
    if ($ds === null) return sprintf('the source dataset does not exist: %s', $d);
    if (preg_match('#^/mnt/#', (string)$ds['mountpoint'])) $root = rtrim($ds['mountpoint'], '/');
    $ksds = (string)($cfg['KEYSTORE_DATASET'] ?? '');
    if ($ksds !== '' && ($within($d, $ksds) || $within($ksds, $d))) return 'the source contains the key store - it holds the keyfiles of the cartridges and is never copied onto a cartridge';
  }
  if ($root !== null) {
    $ks = rtrim((string)($cfg['KEYSTORE'] ?? ''), '/');
    if ($ks !== '' && ($within($ks, $root) || $within($root, $ks))) return 'the source contains the key store - it holds the keyfiles of the cartridges and is never copied onto a cartridge';
    $alt = rtrim((string)($cfg['ALTROOT'] ?? ''), '/');
    if ($alt !== '' && ($within($alt, $root) || $within($root, $alt))) return 'the source overlaps the mount point of the cartridge';
  }
  return null;
}
function rdx_share_add(array $in): array {
  $key = trim((string)($in['key'] ?? ''));
  $cfg = rdx_cfg();
  $src = (array)($in['source'] ?? []);
  $src = ($src['type'] ?? '') === 'path' ? ['type' => 'path', 'path' => rtrim((string)($src['path'] ?? ''), '/')]
                                         : ['type' => 'zfs', 'dataset' => (string)($src['dataset'] ?? '')];
  if ($key !== '' && rdx_share_get($key)) return ["a share named '$key' already exists"];
  if ($why = rdx_source_check($src, $cfg)) return [$why];
  return rdx_update(function (&$p, &$c) use ($key, $src, $in, $cfg) {
    if (isset($c['shares'][$key])) return "a share named '$key' already exists";
    $c['shares'][$key] = ['source' => $src, 'cartridges' => array_values(array_map('strval', (array)($in['cartridges'] ?? []))),
      'inplace' => !empty($in['inplace']), 'added' => time(),
      'brake' => ['delete_pct' => (int)($in['brake']['delete_pct'] ?? $cfg['BRAKE_DELETE_PCT']),
                  'change_pct' => (int)($in['brake']['change_pct'] ?? $cfg['BRAKE_CHANGE_PCT']),
                  'delete_action' => (string)($in['brake']['delete_action'] ?? 'stop'),
                  'change_action' => (string)($in['brake']['change_action'] ?? 'stop')]];
  }) ?: [];
}
/* brake, inplace and the set of cartridges; a cartridge leaving the set loses its directories
   (they become unassigned and go to the remaining cartridges on their next run) */
function rdx_share_edit(string $key, array $in): array {
  return rdx_update(function (&$p, &$c) use ($key, $in) {
    if (!isset($c['shares'][$key])) return 'share not found';
    $sh = &$c['shares'][$key];
    if (isset($in['brake'])) foreach (['delete_pct', 'change_pct', 'delete_action', 'change_action'] as $k)
      if (isset($in['brake'][$k])) $sh['brake'][$k] = str_ends_with($k, '_pct') ? (int)$in['brake'][$k] : (string)$in['brake'][$k];
    if (isset($in['inplace'])) $sh['inplace'] = (bool)$in['inplace'];
    if (isset($in['cartridges'])) {
      $new = array_values(array_unique(array_map('strval', (array)$in['cartridges'])));
      foreach ($sh['assign'] as $d => $cid) if (!in_array($cid, $new, true)) unset($sh['assign'][$d], $sh['handover'][$d]);
      foreach ($sh['handover'] as $d => $h) if (!in_array($h['from'] ?? '', $new, true)) unset($sh['handover'][$d]);
      $sh['cartridges'] = $new;
    }
    unset($sh);
  });
}
function rdx_share_remove(string $key): array {
  return rdx_update(function (&$p, &$c) use ($key) { if (!isset($c['shares'][$key])) return 'share not found'; unset($c['shares'][$key]); });
}
function rdx_share_assign(string $key, string $dir, string $cid): array {
  return rdx_update(function (&$p, &$c) use ($key, $dir, $cid) {
    if (!isset($c['shares'][$key]) || !in_array($cid, $c['shares'][$key]['cartridges'], true)) return 'not a cartridge of this share';
    $c['shares'][$key] = rdx_reassign($c['shares'][$key], $dir, $cid);
  });
}
/* Split a top-level directory one level deeper (every existing subdirectory keeps the cartridge
   the directory had, so nothing moves until you reassign) or join it again (the cartridge that
   holds most of its subdirectories gets it). */
function rdx_share_split(string $key, string $dir, bool $on): array {
  $sh = rdx_share_get($key);
  $root = $sh ? rdx_share_root($sh) : null;
  $subs = [];
  if ($root !== null) foreach (rdx_list_dir("$root/$dir") as $x) if ($x['dir']) $subs[] = $x['name'];
  return rdx_update(function (&$p, &$c) use ($key, $dir, $on, $subs) {
    if (!isset($c['shares'][$key]) || !rdx_valid_dir_component($dir)) return false;
    $sh = &$c['shares'][$key];
    if ($on) {
      if (in_array($dir, $sh['split'], true)) return 'already split';
      $owner = $sh['assign'][$dir] ?? null;
      unset($sh['assign'][$dir], $sh['handover'][$dir]);
      $sh['split'][] = $dir;
      if ($owner !== null) foreach ($subs as $x) if (rdx_valid_dir_component($x)) $sh['assign']["$dir/$x"] = $owner;
    } else {
      if (!in_array($dir, $sh['split'], true)) return 'not split';
      $count = [];
      foreach ($sh['assign'] as $k => $cid) if (str_starts_with((string)$k, "$dir/")) { $count[$cid] = ($count[$cid] ?? 0) + 1; unset($sh['assign'][$k], $sh['handover'][$k]); }
      arsort($count);
      $sh['split'] = array_values(array_diff($sh['split'], [$dir]));
      if ($count) $sh['assign'][$dir] = (string)array_key_first($count);
    }
    unset($sh);
  });
}
function rdx_orphan_confirm(string $cid, string $key, bool $on): array {
  return rdx_update(function (&$p, &$c) use ($cid, $key, $on) {
    if (!isset($c['cartridges'][$cid]) || !rdx_valid_share_key($key)) return false;
    $l = array_values(array_diff($c['cartridges'][$cid]['orphans_confirmed'], [$key]));
    if ($on) $l[] = $key;
    $c['cartridges'][$cid]['orphans_confirmed'] = $l;
  });
}
/* the share root as the assignment editor shows it */
function rdx_share_dirs(string $key): array {
  $sh = rdx_share_get($key);
  if (!$sh) return ['ok' => false, 'error' => 'share not found'];
  $root = rdx_share_root($sh);
  if ($root === null || !is_dir($root)) return ['ok' => false, 'error' => 'the share source is not available'];
  $rows = [];
  foreach (rdx_list_dir($root) as $x) {
    if (!$x['dir']) continue;
    $n = $x['name'];
    if (in_array($n, $sh['split'], true)) {
      $rows[] = ['key' => $n, 'split' => true];
      foreach (rdx_list_dir("$root/$n") as $y) if ($y['dir'])
        $rows[] = ['key' => "$n/{$y['name']}", 'cartridge' => $sh['assign']["$n/{$y['name']}"] ?? null, 'handover' => $sh['handover']["$n/{$y['name']}"] ?? null];
    } else $rows[] = ['key' => $n, 'cartridge' => $sh['assign'][$n] ?? null, 'handover' => $sh['handover'][$n] ?? null, 'split' => false];
  }
  return ['ok' => true, 'root' => $root, 'dirs' => $rows];
}
/* sources a new share can use: ZFS datasets, plus top-level folders of pools and array disks */
function rdx_share_candidates(): array {
  if (!function_exists('zfs_datasets')) require_once __DIR__ . '/zfs.php';
  $cfg = rdx_cfg();
  $zfs = array_values(array_map(fn($d) => $d['name'], array_filter(zfs_datasets(),
    fn($d) => substr_count($d['name'], '/') >= 1 && rdx_source_check(['type' => 'zfs', 'dataset' => $d['name']], $cfg) === null)));
  $paths = [];
  foreach (glob('/mnt/*/*', GLOB_ONLYDIR) ?: [] as $d) {
    if (preg_match('#^/mnt/(user|user0|disks|remotes|addons|rootshare)/#', $d)) continue;
    if (rdx_source_check(['type' => 'path', 'path' => $d], $cfg) !== null) continue;
    $paths[] = $d;
  }
  $docker = [];   // dataset => name of the Docker-aware schedule whose snapshot RDX reads for it
  foreach ($zfs as $d) { $m = rdx_source_mode($d); if ($m['mode'] === 'schedule') $docker[$d] = implode(', ', $m['schedules']); }
  return ['zfs' => $zfs, 'paths' => $paths, 'docker' => (object)$docker];
}

/* dashboard tile: one line per active cartridge, only when RDX is set up */
function rdx_tile(): ?array {
  $cfg = rdx_cfg();
  $c = rdx_load_cartridges();
  $act = array_filter($c['cartridges'], fn($x) => $x['state'] === 'active');
  if (!$act) return null;
  $active = rdx_json_file(RDX_VAR . '/run/active.json');
  $running = $active && file_exists('/proc/' . (int)($active['pid'] ?? 0)) ? (string)($active['cartridge'] ?? '') : '';
  $out = ['enabled' => $cfg['ENABLED'] === 'yes', 'cartridges' => []];
  foreach ($act as $id => $x) {
    $last = rdx_json_file(RDX_VAR . "/runs/$id.json");
    $h = 'ok';
    if ($last && in_array($last['status'] ?? '', ['error', 'brake', 'nospace', 'interrupted'], true)) $h = 'error';
    elseif (!$x['last_success'] || ((int)$cfg['REMIND_DAYS'] > 0 && time() - $x['last_success'] > (int)$cfg['REMIND_DAYS'] * 86400)) $h = 'warning';
    $out['cartridges'][] = ['id' => (string)$id, 'label' => $x['label'], 'last_success' => $x['last_success'], 'health' => $h,
      'status' => $last['status'] ?? null, 'running' => $running === (string)$id,
      'fill_pct' => ($x['used'] + $x['free']) > 0 ? round($x['used'] * 100 / ($x['used'] + $x['free'])) : null];
  }
  return $out;
}

