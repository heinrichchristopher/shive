<?php
/* shive – AJAX endpoint for the WebGUI and dashboard tile. All responses are JSON.
   GET  ?op=...            read-only operations
   POST op=... csrf_token= state-changing operations (Unraid csrf token required) */
declare(strict_types=1);
require_once __DIR__ . '/config.php';
require_once __DIR__ . '/zfs.php';
require_once __DIR__ . '/docker.php';
require_once __DIR__ . '/retention.php';
require_once __DIR__ . '/rdx.php';
require_once __DIR__ . '/progress.php';

header('Content-Type: application/json; charset=utf-8');
$ident = @parse_ini_file('/boot/config/ident.cfg') ?: [];
date_default_timezone_set($ident['timeZone'] ?? 'UTC');

function reply($v, int $code = 200): never { http_response_code($code); echo json_encode(shive_tr_reply($v), JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE); exit; }
function fail(string $msg, int $code = 400): never { reply(['ok' => false, 'error' => $msg], $code); }
function script(string $name, array $args, ?int &$rc = null): string {
  return shive_run(SHIVE_SCRIPTS . '/' . $name . ' ' . implode(' ', array_map('escapeshellarg', $args)), $rc);
}
/* RDX scripts: no shell, arguments as an array, an optional secret on stdin (never argv or env).
   They print one JSON object on success and log lines on stderr; on failure the last FATAL line
   (or the last line) is the message. */
function rdx_script(string $name, array $args, ?string $stdin = null): array {
  $p = proc_open(array_merge([SHIVE_SCRIPTS . '/' . $name], $args), [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes);
  if (!is_resource($p)) return ['rc' => 127, 'json' => null, 'error' => "cannot start $name"];
  if ($stdin !== null) fwrite($pipes[0], $stdin);
  fclose($pipes[0]);
  $out = stream_get_contents($pipes[1]); $err = stream_get_contents($pipes[2]);
  fclose($pipes[1]); fclose($pipes[2]);
  $rc = proc_close($p);
  $json = null;
  foreach (array_reverse(explode("\n", trim((string)$out))) as $l) if (str_starts_with($l, '{') || str_starts_with($l, '[')) { $json = json_decode($l, true); break; }
  $msg = '';
  if ($rc !== 0) {
    $lines = array_values(array_filter(array_map('trim', explode("\n", (string)$err))));
    foreach (array_reverse($lines) as $l) if (preg_match('/FATAL: (.*)$/', $l, $m)) { $msg = $m[1]; break; }
    if ($msg === '' && $lines) $msg = preg_replace('/^\S+ \S+ \[\d+\] /', '', end($lines));
  }
  return ['rc' => $rc, 'json' => $json, 'error' => $msg];
}
function rdx_reply(array $r): never {
  if ($r['rc'] === 0) reply(['ok' => true] + (is_array($r['json']) ? $r['json'] : []));
  reply(['ok' => false, 'error' => $r['error'] ?: 'failed', 'rc' => $r['rc']], $r['rc'] === 2 ? 409 : 400);
}
// log files of the RDX scripts in LOG_DIR itself => label in the log list
const RDX_SYS_LOGS = ['rdx-init.log' => 'RDX setup and retire', 'rdx-keys.log' => 'RDX keyring', 'rdx-shred.log' => 'RDX overwrite'];
function rdx_errs(array $err): never { $err ? reply(['ok' => false, 'error' => implode('; ', $err), 'errors' => $err], 400) : reply(['ok' => true]); }

$post = $_SERVER['REQUEST_METHOD'] === 'POST';
$in = $post ? $_POST : $_GET;
if ($post) {
  $expected = shive_csrf_token();
  $got = (string)($in['csrf_token'] ?? ($_SERVER['HTTP_X_SHIVE_CSRF'] ?? ''));
  if ($expected === '' || $got !== $expected)
    fail(sprintf('invalid csrf token (received %d chars via %s, var.ini has %d chars%s; POST fields: %s)',
      strlen($got), isset($in['csrf_token']) ? 'form' : (isset($_SERVER['HTTP_X_SHIVE_CSRF']) ? 'header' : 'none'),
      strlen($expected), $expected === '' ? ' - var.ini unreadable' : '', implode(',', array_keys($_POST)) ?: '(empty)'), 403);
}
$op = $in['op'] ?? '';
$json = fn(string $k) => json_decode($in[$k] ?? 'null', true);

switch ($op) {
  /* ---- status / config ---- */
  case 'status':   reply(shive_status_rebuild() + ['rdx' => rdx_tile(), 'progress' => shive_progress()]);
  case 'progress': reply(['ok' => true, 'jobs' => shive_progress()]);   // polled every few seconds while a job runs
  case 'config':   reply(['ok' => true, 'config' => shive_cfg()]);
  case 'config_save':
    if (!$post) fail('POST');
    $err = shive_cfg_save($json('config') ?: []);
    $err ? reply(['ok' => false, 'error' => implode('; ', $err), 'errors' => $err], 400) : reply(['ok' => true, 'config' => shive_cfg()]);

  /* ---- inventory ---- */
  case 'datasets': reply(['ok' => true, 'pools' => array_values(zfs_pools()), 'datasets' => array_values(zfs_datasets())]);
  case 'containers': reply(['ok' => true] + docker_discover(!empty($in['refresh'])));
  case 'icon':
    // The one non-JSON response: the container's PNG icon for the Containers tab, 404 if Unraid
    // has none cached (the GUI then shows a generic glyph). See docker_icon_file() for the limits.
    $f = docker_icon_file((string)($in['name'] ?? ''));
    if ($f === null) { http_response_code(404); header('Content-Type: text/plain'); exit; }
    header('Content-Type: image/png');
    header('X-Content-Type-Options: nosniff');
    header('Cache-Control: private, max-age=86400');
    header('Content-Length: ' . filesize($f));
    readfile($f);
    exit;
  case 'mappings': reply(['ok' => true, 'mappings' => docker_mappings()]);
  case 'mappings_save': if (!$post) fail('POST'); docker_mappings_save($json('mappings') ?: []); docker_discover(true); reply(['ok' => true]);

  /* ---- schedules ---- */
  case 'schedules':
    $sch = array_values(shive_schedules());
    $active = @file_get_contents('/etc/cron.d/root') ?: '';
    $need = (bool)array_filter($sch, fn($s) => $s['enabled']);
    reply(['ok' => true, 'schedules' => $sch,
           'cron_active' => !$need || str_contains($active, 'shive-run'),
           'cron_lines' => substr_count($active, 'shive-run')]);
  case 'schedule_save': if (!$post) fail('POST'); $r = shive_schedule_save($json('schedule') ?: []); reply($r, $r['ok'] ? 200 : 400);
  case 'schedule_delete': if (!$post) fail('POST'); reply(['ok' => shive_schedule_delete($in['id'] ?? '')]);
  case 'linked':
    // Accepts either a saved schedule's id, or datasets+recursive straight from the editor
    // (which has no id yet) - so the container-matching rule lives in docker_linked() only,
    // instead of being reimplemented in JS for the unsaved case.
    if (isset($in['datasets'])) {
      $ds = array_values(array_filter((array)$json('datasets')));
      if (!$ds) fail('datasets required');
      $exd = array_values(array_filter((array)$json('exclude_datasets')));
      reply(['ok' => true, 'containers' => docker_linked($ds, !empty($in['recursive']), true, $exd)]);
    }
    $s = shive_schedule_load($in['id'] ?? '') ?: fail('not found', 404);
    reply(['ok' => true, 'containers' => docker_linked($s['datasets'], $s['recursive'], true, $s['exclude_datasets'])]);
  case 'run':
    if (!$post) fail('POST');
    $s = shive_schedule_load($in['id'] ?? '') ?: fail('not found', 404);
    $flags = !empty($in['dry_run']) ? ' --dry-run' : '';
    shive_run('nohup ' . SHIVE_SCRIPTS . '/shive-run ' . $s['id'] . " --force$flags >/dev/null 2>&1 &");   // id: same state-key namespace as cron runs
    reply(['ok' => true, 'dry_run' => $flags !== '']);
  case 'prune_preview':
    $s = shive_schedule_load($in['id'] ?? '') ?: fail('not found', 404);
    $res = [];
    foreach ($s['datasets'] as $ds) {
      $res["source:$ds"] = json_decode(script('shive-prune', ['--sched', $s['id'], '--location', 'source', '--dataset', $ds, '--json']), true);
      if ($s['local_target']['enabled']) {
        $t = shive_target_for($s['local_target']['dataset'], $ds);
        $res["local:$t"] = json_decode(script('shive-prune', ['--sched', $s['id'], '--location', 'local', '--dataset', $t, '--json']), true);
      }
      if ($s['remote_target']['enabled']) {
        $t = shive_target_for($s['remote_target']['dataset'], $ds);
        $res["remote:$t"] = json_decode(script('shive-prune', ['--sched', $s['id'], '--location', 'remote', '--dataset', $t, '--target', $s['remote_target']['spec'], '--json']), true);
      }
    }
    reply(['ok' => true, 'preview' => $res]);
  case 'target_parent_status':
    // local_target/remote_target.dataset is a ROOT: every source lands at <root>/<basename>,
    // so it's the root itself (not some computed parent) that must already exist for the
    // first receive to succeed - zfs receive creates exactly one new leaf, never a chain.
    // POST like test_remote: it may open an ssh connection to the host typed into the editor.
    if (!$post) fail('POST');
    $ds = trim($in['dataset'] ?? ''); $target = $in['target'] ?? 'local';
    if ($ds === '') fail('dataset required');
    zfs_exec($target, 'zfs list -H -o name ' . escapeshellarg($ds), $rc);
    reply(['ok' => true, 'root' => $ds, 'exists' => $rc === 0]);
  case 'target_parent_create':
    if (!$post) fail('POST');
    $ds = trim($in['dataset'] ?? ''); $target = $in['target'] ?? 'local';
    if ($ds === '') fail('dataset required');
    $o = zfs_exec($target, 'zfs create -p ' . escapeshellarg($ds), $rc);
    reply(['ok' => $rc === 0, 'output' => $o, 'root' => $ds], $rc === 0 ? 200 : 500);
  case 'test_remote':
    if (!$post) fail('POST');   // contacts another host (and may add its key to known_hosts)
    $spec = $in['spec'] ?? '';
    try { [$pre, $ds] = zfs_ssh($spec); } catch (Throwable $e) { fail($e->getMessage()); }
    // $ds is the configured backup ROOT (sources land at <root>/<basename>), so probe it
    // directly - taking its dirname here was left over from when the field was a literal path.
    $o = shive_run($pre . ' ' . escapeshellarg('zfs list -H -o name,avail ' . escapeshellarg($ds) . ' && zfs --version | head -1'), $rc);
    reply(['ok' => $rc === 0, 'output' => $o]);

  /* ---- snapshots / browse / restore ---- */
  case 'snapshots':
    $target = $in['target'] ?? 'local'; $ds = $in['dataset'] ?? '';
    if ($ds === '') fail('dataset required');
    $prefix = !empty($in['all']) ? '' : 'shive-';
    reply(['ok' => true, 'snapshots' => zfs_snapshots($ds, $target, !empty($in['recursive']), $prefix)]);
  case 'snapshot_flag':
    if (!$post) fail('POST');
    $args = [empty($in['unset']) ? 'flag' : 'unflag', '--snapshot', $in['snapshot'] ?? '', '--target', $in['target'] ?? 'local'];
    if (!empty($in['recursive'])) $args[] = '--recursive';
    $o = script('shive-snapshot', $args, $rc);
    reply(['ok' => $rc === 0, 'output' => $o], $rc === 0 ? 200 : 500);
  case 'snapshot_delete':
    if (!$post) fail('POST');
    if (empty($in['confirm'])) fail('confirmation required');
    $args = ['destroy', '--snapshot', $in['snapshot'] ?? '', '--target', $in['target'] ?? 'local', '--yes'];
    if (!empty($in['recursive'])) $args[] = '--recursive';
    if (!empty($in['dry_run'])) $args[] = '--dry-run';
    $o = script('shive-snapshot', $args, $rc);
    reply(['ok' => $rc === 0, 'output' => $o], $rc === 0 ? 200 : 500);
  case 'stage':
    if (!$post) fail('POST');
    $o = script('shive-restore', ['stage', '--snapshot', $in['snapshot'] ?? '', '--target', $in['target'] ?? 'local'], $rc);
    $j = null; foreach (array_reverse(explode("\n", trim($o))) as $line) if (str_starts_with($line, '{')) { $j = json_decode($line, true); break; }
    $rc === 0 && $j ? reply(['ok' => true] + $j) : fail($o, 500);
  case 'unstage':
    if (!$post) fail('POST');
    script('shive-restore', ['unstage', '--id', $in['id'] ?? '']); reply(['ok' => true]);
  case 'browse':
    $p = $in['path'] ?? ''; $t = $in['target'] ?? 'local';
    if (!preg_match('#^(/mnt/[^/]+(?:/[^/]+)*/\.zfs/snapshot/[^/]+|/mnt/shive/restore/[^/]+|/tmp/shive-restore/[^/]+)(/.*)?$#', $p)
        || preg_match('#(^|/)\.\.?(/|$)#', $p)) fail('path outside snapshot staging area');   // no ./.. segments
    $entries = zfs_browse($p, $t);
    // Inside <mountpoint>/.zfs/snapshot/<snap>/<rel>, a child dataset shows up as an EMPTY directory
    // (its data lives in its own snapshot). Flag those so the GUI points at the child's snapshot.
    if ($t === 'local' && preg_match('#^(/mnt/.+?)/\.zfs/snapshot/[^/]+(/.*)?$#', $p, $mm)) {
      $rel = trim($mm[2] ?? '', '/');
      $mps = []; foreach (zfs_datasets() as $d) $mps[$d['mountpoint']] = $d['name'];
      foreach ($entries as &$e) if ($e['dir']) {
        $live = $mm[1] . ($rel !== '' ? "/$rel" : '') . '/' . $e['name'];
        if (isset($mps[$live]) && $mps[$live] !== ($mps[$mm[1]] ?? '')) $e['child_dataset'] = $mps[$live];
      } unset($e);
    }
    reply(['ok' => true, 'entries' => $entries]);
  case 'restore_file':
    if (!$post) fail('POST');
    $args = ['file', '--snapshot', $in['snapshot'] ?? '', '--target', $in['target'] ?? 'local', '--path', $in['path'] ?? '',
             '--dest', $in['dest'] ?? '', '--mode', ($in['mode'] ?? 'copy') === 'overwrite' ? 'overwrite' : 'copy'];
    if (!empty($in['confirm'])) $args[] = '--yes';
    if (!empty($in['dry_run'])) $args[] = '--dry-run';
    $o = script('shive-restore', $args, $rc); reply(['ok' => $rc === 0, 'output' => $o]);
  case 'restore_dataset':
    if (!$post) fail('POST');
    if (empty($in['confirm'])) fail('confirmation required');
    $args = ['dataset', '--snapshot', $in['snapshot'] ?? '', '--method', ($in['method'] ?? 'rsync') === 'rollback' ? 'rollback' : 'rsync', '--yes'];
    if (!empty($in['dry_run'])) $args[] = '--dry-run';
    $o = script('shive-restore', $args, $rc); reply(['ok' => $rc === 0, 'output' => $o]);
  case 'restore_dr':
    if (!$post) fail('POST');
    if (empty($in['confirm'])) fail('confirmation required');
    $args = ['dr', '--target', $in['target'] ?? '', '--snapshot', $in['snapshot'] ?? '', '--to', $in['to'] ?? ''];
    if (!empty($in['recursive'])) $args[] = '--recursive';
    if (!empty($in['dry_run'])) $args[] = '--dry-run';
    $o = script('shive-restore', $args, $rc); reply(['ok' => $rc === 0, 'output' => $o]);

  /* ---- RDX (cartridges, shares, key store, profiles) ---- */
  case 'rdx':         reply(rdx_overview());
  case 'rdx_dock_list': rdx_reply(rdx_script('shive-rdx-init', ['dock-list']));
  case 'rdx_inspect': rdx_reply(rdx_script('shive-rdx-init', ['inspect']));
  case 'rdx_share_candidates': reply(['ok' => true] + rdx_share_candidates());
  case 'rdx_share_dirs': reply(rdx_share_dirs((string)($in['share'] ?? '')));
  case 'rdx_header':
    // A header backup holds keyslots, which are useless without a key - still, downloads are POST
    // + CSRF like any other action. The only binary response of the RDX part.
    if (!$post) fail('POST');
    $cid = (string)($in['cartridge'] ?? ''); $ks = rdx_cfg()['KEYSTORE'];
    $f = rdx_valid_id($cid) && $ks !== '' ? "$ks/headers/$cid.img" : '';
    if ($f === '' || !is_file($f)) fail('no header backup', 404);
    $lbl = rdx_load_cartridges()['cartridges'][$cid]['label'] ?? $cid;
    header('Content-Type: application/octet-stream');
    header('Content-Disposition: attachment; filename="shive-rdx-header-' . $lbl . '-' . $cid . '.img"');
    header('Content-Length: ' . filesize($f));
    readfile($f); exit;
  case 'rdx_keyring_ping':
    // the Keyring tab touches this every 30 s; while it is fresh, an inserted cartridge is not backed up
    if (!$post) fail('POST');
    @mkdir(RDX_VAR, 0700, true); touch(RDX_VAR . '/keyring.open'); reply(['ok' => true]);
  case 'rdx_keyring_close':
    // the Keyring tab was left (or closed): an inserted cartridge may be backed up again at once
    if (!$post) fail('POST');
    @unlink(RDX_VAR . '/keyring.open'); reply(['ok' => true]);
  case 'rdx_enable':
    if (!$post) fail('POST');
    $v = ($in['value'] ?? '') === 'yes' ? 'yes' : 'no';
    if ($err = rdx_cfg_save(['ENABLED' => $v])) rdx_errs($err);
    if (rdx_udev_write()) shive_run('udevadm control --reload-rules');
    shive_cron_write(); rdx_audit('rdx-enable', ['value' => $v]);
    reply(['ok' => true, 'enabled' => $v === 'yes']);
  case 'rdx_cfg_save':
    if (!$post) fail('POST');
    $c = array_diff_key((array)$json('config'), array_flip(['ENABLED', 'DOCK_SERIAL', 'DOCK_BYID', 'KEYSTORE', 'KEYSTORE_DATASET']));   // those have their own actions
    if ($err = rdx_cfg_save(array_map('strval', $c))) rdx_errs($err);
    shive_cron_write();
    reply(['ok' => true, 'cfg' => rdx_cfg()]);
  case 'rdx_dock_register':
    if (!$post) fail('POST');
    rdx_reply(rdx_script('shive-rdx-init', ['dock-register', '--byid', (string)($in['byid'] ?? '')]));
  case 'rdx_store_create': case 'rdx_store_move':
    if (!$post) fail('POST');
    $a = [$op === 'rdx_store_create' ? 'store-create' : 'store-move'];
    if (($in['pool'] ?? '') !== '') array_push($a, '--pool', (string)$in['pool']); else array_push($a, '--dir', (string)($in['dir'] ?? ''));
    if (!empty($in['flash_ok'])) $a[] = '--flash-ok';
    set_time_limit(600);
    rdx_reply(rdx_script('shive-rdx-keys', $a));
  case 'rdx_orphans_delete':
    if (!$post) fail('POST');
    rdx_reply(rdx_script('shive-rdx-keys', ['orphans-delete']));
  case 'rdx_profile_new': case 'rdx_rotate_start':
    if (!$post) fail('POST');
    $own = ($in['passphrase'] ?? '') !== '';
    $a = $op === 'rdx_profile_new'
      ? ['profile-new', '--name', (string)($in['name'] ?? ''), '--description', (string)($in['description'] ?? ''), '--location', (string)($in['location'] ?? '')]
      : ['rotate-start', '--profile', (string)($in['profile'] ?? '')];
    if (!empty($in['default'])) $a[] = '--default';
    if ($own) $a[] = '--own';
    rdx_reply(rdx_script('shive-rdx-keys', $a, $own ? (string)$in['passphrase'] . "\n" : null));
  case 'rdx_profile_confirm':
    if (!$post) fail('POST');
    set_time_limit(300);
    rdx_reply(rdx_script('shive-rdx-keys', ['profile-confirm', '--token', (string)($in['token'] ?? '')], (string)($in['words'] ?? '') . "\n"));
  case 'rdx_pending_cancel':
    if (!$post) fail('POST');
    rdx_reply(rdx_script('shive-rdx-keys', ['pending-cancel', '--token', (string)($in['token'] ?? '')]));
  case 'rdx_profile_edit':
    if (!$post) fail('POST');
    $a = ['profile-edit', '--profile', (string)($in['profile'] ?? '')];
    foreach (['name', 'description', 'location'] as $k) if (isset($in[$k])) array_push($a, "--$k", (string)$in[$k]);
    if (!empty($in['default'])) $a[] = '--default';
    rdx_reply(rdx_script('shive-rdx-keys', $a));
  case 'rdx_profile_delete': case 'rdx_rotate_cancel':
    if (!$post) fail('POST');
    rdx_reply(rdx_script('shive-rdx-keys', [$op === 'rdx_profile_delete' ? 'profile-delete' : 'rotate-cancel', '--profile', (string)($in['profile'] ?? '')]));
  case 'rdx_profile_verify': case 'rdx_rotate_window':
    if (!$post) fail('POST');
    set_time_limit(120);
    rdx_reply(rdx_script('shive-rdx-keys', [$op === 'rdx_profile_verify' ? 'profile-verify' : 'rotate-window', '--profile', (string)($in['profile'] ?? '')], (string)($in['passphrase'] ?? '') . "\n"));
  case 'rdx_cart_action':
    // keyring actions on the inserted cartridge: verify, reprofile, keyfile, header, rotate
    if (!$post) fail('POST');
    $act = (string)($in['action'] ?? '');
    if (!in_array($act, ['verify', 'reprofile', 'keyfile', 'header', 'rotate'], true)) fail('unknown action');
    $a = ["cart-$act", '--cartridge', (string)($in['cartridge'] ?? '')];
    if ($act === 'reprofile') array_push($a, '--profile', (string)($in['profile'] ?? ''));
    set_time_limit(300);
    rdx_reply(rdx_script('shive-rdx-keys', $a, in_array($act, ['verify', 'reprofile', 'keyfile'], true) ? (string)($in['passphrase'] ?? '') . "\n" : null));
  case 'rdx_cart_init':
    if (!$post) fail('POST');
    $a = ['cartridge', '--label', (string)($in['label'] ?? ''), '--confirm', (string)($in['confirm'] ?? ''), '--profile', (string)($in['profile'] ?? '')];
    foreach ((array)$json('shares') as $k) array_push($a, '--share', (string)$k);
    foreach ((array)$json('new_shares') as $k => $sh) {
      $sh = (array)$sh;
      array_push($a, '--new-share', (string)$k);
      if (($sh['type'] ?? '') === 'path') array_push($a, '--path', (string)($sh['path'] ?? '')); else array_push($a, '--dataset', (string)($sh['dataset'] ?? ''));
    }
    set_time_limit(900);
    rdx_reply(rdx_script('shive-rdx-init', $a, (string)($in['passphrase'] ?? '') . "\n"));
  case 'rdx_cart_retire':
    if (!$post) fail('POST');
    $a = ['--cartridge', (string)($in['cartridge'] ?? ''), '--confirm', (string)($in['confirm'] ?? '')];
    // wipe: '' keep the data | 'quick' erase the container header (seconds) | 'shred' overwrite everything in the background (hours)
    $wipe = (string)($in['wipe'] ?? '');
    if ($wipe === 'shred') $a[] = '--shred'; elseif ($wipe !== '' && $wipe !== '0') $a[] = '--wipe';
    set_time_limit(120);
    rdx_reply(rdx_script('shive-rdx-retire', $a));
  case 'rdx_shred_start': case 'rdx_shred_cancel':
    if (!$post) fail('POST');
    if ($op === 'rdx_shred_cancel') rdx_reply(rdx_script('shive-rdx-shred', ['cancel']));
    rdx_reply(rdx_script('shive-rdx-shred', ['start', '--cartridge', (string)($in['cartridge'] ?? ''), '--confirm', (string)($in['confirm'] ?? '')]));
  case 'rdx_run':
    // "Start backup now" - the same run the trigger starts, in the background
    if (!$post) fail('POST');
    shive_run('nohup ' . SHIVE_SCRIPTS . '/shive-rdx-run --wait >/dev/null 2>&1 &');
    reply(['ok' => true]);
  case 'rdx_release':
    // "Release once and back up": the brake lets this share pass on the next run, which starts now
    if (!$post) fail('POST');
    $r = rdx_script('shive-rdx-run', ['release', '--cartridge', (string)($in['cartridge'] ?? ''), '--share', (string)($in['share'] ?? '')]);
    if ($r['rc'] !== 0) rdx_reply($r);
    shive_run('nohup ' . SHIVE_SCRIPTS . '/shive-rdx-run --wait >/dev/null 2>&1 &');
    reply(['ok' => true]);
  case 'rdx_eject':
    if (!$post) fail('POST');
    rdx_reply(rdx_script('shive-rdx-run', ['eject']));
  case 'rdx_cart_rename': if (!$post) fail('POST'); rdx_errs(rdx_cart_rename((string)($in['cartridge'] ?? ''), (string)($in['label'] ?? '')));
  case 'rdx_share_add':    if (!$post) fail('POST'); rdx_errs(rdx_share_add((array)$json('share')));
  case 'rdx_share_edit':   if (!$post) fail('POST'); rdx_errs(rdx_share_edit((string)($in['share'] ?? ''), (array)$json('changes')));
  case 'rdx_share_remove': if (!$post) fail('POST'); rdx_errs(rdx_share_remove((string)($in['share'] ?? '')));
  case 'rdx_assign':       if (!$post) fail('POST'); rdx_errs(rdx_share_assign((string)($in['share'] ?? ''), (string)($in['dir'] ?? ''), (string)($in['cartridge'] ?? '')));
  case 'rdx_split':        if (!$post) fail('POST'); rdx_errs(rdx_share_split((string)($in['share'] ?? ''), (string)($in['dir'] ?? ''), !empty($in['on'])));
  case 'rdx_orphan':       if (!$post) fail('POST'); rdx_errs(rdx_orphan_confirm((string)($in['cartridge'] ?? ''), (string)($in['share'] ?? ''), !empty($in['on'])));

  /* ---- logs ---- */
  case 'logs':
    $dir = rtrim(shive_cfg()['LOG_DIR'], '/'); $list = [];
    $names = []; foreach (shive_schedules() as $s) $names[$s['id']] = $s['name'];
    foreach (glob("$dir/[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]/*.log") ?: [] as $f) {
      $key = basename(dirname($f));
      $list[] = ['schedule' => $key, 'label' => $names[$key] ?? "$key (deleted)", 'file' => basename($f), 'size' => filesize($f), 'mtime' => filemtime($f)];
    }
    if (is_file("$dir/restore.log")) $list[] = ['schedule' => 'restore', 'file' => 'restore.log', 'size' => filesize("$dir/restore.log"), 'mtime' => filemtime("$dir/restore.log")];
    $lbl = []; foreach (rdx_load_cartridges()['cartridges'] as $cid => $x) $lbl[(string)$cid] = $x['label'];
    foreach (glob("$dir/rdx/*.log") ?: [] as $f) {
      $cid = explode('-', basename($f))[0];
      $list[] = ['schedule' => 'rdx', 'label' => 'RDX ' . ($lbl[$cid] ?? (basename($f, '.log'))), 'file' => basename($f), 'size' => filesize($f), 'mtime' => filemtime($f)];
    }
    // the RDX scripts that are not backup runs: setup and retire, keyring actions, overwriting
    foreach (RDX_SYS_LOGS as $f => $l) if (is_file("$dir/$f"))
      $list[] = ['schedule' => 'rdx-sys', 'label' => shive_t($l), 'file' => $f, 'size' => filesize("$dir/$f"), 'mtime' => filemtime("$dir/$f")];
    usort($list, fn($a, $b) => $b['mtime'] <=> $a['mtime']);
    reply(['ok' => true, 'logs' => array_slice($list, 0, 200)]);
  case 'log':
    $dir = rtrim(shive_cfg()['LOG_DIR'], '/');
    $f = basename($in['file'] ?? ''); $s = basename($in['schedule'] ?? '');
    if (!in_array($s, ['restore', 'rdx', 'rdx-sys'], true) && (!shive_valid_id($s) || !str_ends_with($f, '.log'))) fail('not found', 404);
    if ($s === 'rdx' && !preg_match('/^[A-Za-z0-9_.-]+\.log$/', $f)) fail('not found', 404);
    if ($s === 'rdx-sys' && !isset(RDX_SYS_LOGS[$f])) fail('not found', 404);
    $path = $s === 'restore' ? "$dir/restore.log" : ($s === 'rdx-sys' ? "$dir/$f" : "$dir/$s/$f");
    if (!is_file($path)) fail('not found', 404);
    reply(['ok' => true, 'content' => shive_run('tail -n 2000 ' . escapeshellarg($path))]);
  case 'history':
    $out = [];
    foreach (shive_schedules() as $s) $out[$s['id']] = ['name' => $s['name'], 'last' => shive_last_status($s['id']), 'running' => shive_running($s['id']),
      'sends' => array_filter(['local' => shive_last_status($s['id'] . '.send-local'), 'remote' => shive_last_status($s['id'] . '.send-remote')])];
    reply(['ok' => true, 'history' => $out]);

  default: fail("unknown op '$op'", 404);
}
