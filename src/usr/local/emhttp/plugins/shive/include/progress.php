<?php
/* shive – progress of the jobs that are running right now, for the WebGUI and the dashboard tile.
   Nothing here writes: the jobs leave their traces in tmpfs and this only reads them.
   - schedule runs: state/<key>.json (phase), and while a send runs progress/<key>.send - what
     shive-send's `zfs send -vP` reports on stderr, after a "#start" line of its own
   - the RDX run: rdx/run/active.json (phase, share, expected bytes), rsync --info=progress2 in
     rdx/run/sync.out, `zpool status` while it scrubs
   Each job: kind, key, phase, item, step [i, n], done, total (bytes), pct, rate (bytes/s), eta (s).
   pct/eta stay null where nothing can be measured (the job shows an indeterminate bar). */
declare(strict_types=1);
require_once __DIR__ . '/config.php';

function shive_progress(): array {
  $jobs = [];
  foreach (glob(SHIVE_VAR . '/state/*.json') ?: [] as $f) {
    $j = json_decode((string)@file_get_contents($f), true);
    if (!is_array($j) || ($j['phase'] ?? 'DONE') === 'DONE' || !file_exists('/proc/' . (int)($j['pid'] ?? 0))) continue;
    $key = basename($f, '.json');
    if (!preg_match('/^([0-9a-f]{6})(\.send-(local|remote))?$/', $key, $m)) continue;
    $job = ['kind' => 'schedule', 'key' => $key, 'id' => $m[1], 'phase' => (string)$j['phase'], 'started' => $j['started'] ?? null];
    if (str_starts_with($job['phase'], 'SEND_')) $job += shive_progress_send(SHIVE_VAR . "/progress/$key.send");
    $jobs[] = shive_progress_finish($job);
  }
  $act = RDX_VAR_PATH . '/run/active.json';
  $a = json_decode((string)@file_get_contents($act), true);
  if (is_array($a) && !empty($a['pid']) && file_exists('/proc/' . (int)$a['pid'])) {
    $job = ['kind' => 'rdx', 'key' => 'rdx:' . ($a['cartridge'] ?? ''), 'id' => (string)($a['cartridge'] ?? ''), 'phase' => (string)($a['phase'] ?? ''),
            'item' => $a['share'] ?? null, 'step' => isset($a['share_index'], $a['share_count']) ? [(int)$a['share_index'], (int)$a['share_count']] : null];
    if (str_starts_with($job['phase'], 'sync ')) $job += shive_progress_rsync(RDX_VAR_PATH . '/run/sync.out', (int)($a['expect'] ?? 0), (int)($a['sync_start'] ?? 0));
    elseif ($job['phase'] === 'scrub' && !empty($a['pool'])) $job += shive_progress_scrub((string)$a['pool']);
    $jobs[] = shive_progress_finish($job);
  }
  // overwriting a retired cartridge (shive-rdx-shred): its own job, hours long
  $sj = json_decode((string)@file_get_contents(RDX_VAR_PATH . '/run/shred.json'), true);
  if (is_array($sj) && !empty($sj['pid']) && file_exists('/proc/' . (int)$sj['pid'])) {
    $jobs[] = shive_progress_finish(['kind' => 'rdx', 'key' => 'rdx:' . ($sj['cartridge'] ?? ''), 'id' => (string)($sj['cartridge'] ?? ''), 'phase' => 'shred',
                                     'item' => $sj['label'] ?? null] + shive_progress_shred($sj));
  }
  return $jobs;
}
const RDX_VAR_PATH = SHIVE_VAR . '/rdx';

// rate and time left from what was done since the start (steady, no history needed)
function shive_progress_finish(array $j): array {
  $j += ['item' => null, 'step' => null, 'done' => null, 'total' => null, 'pct' => null, 'rate' => null, 'eta' => null];
  if ($j['done'] !== null && $j['total'] && $j['pct'] === null) $j['pct'] = min(99.9, round($j['done'] * 100 / $j['total'], 1));
  if (!empty($j['since']) && $j['done']) {
    $dt = max(1, time() - $j['since']);
    $j['rate'] = (int)round($j['done'] / $dt);
    if ($j['total'] && $j['rate'] > 0 && $j['eta'] === null) $j['eta'] = max(0, (int)round(($j['total'] - $j['done']) / $j['rate']));
  }
  unset($j['since']);
  return $j;
}

/* `zfs send -vP` on stderr: "full\t<ds@snap>\t<size>" / "incremental\t<from>\t<ds@snap>\t<size>"
   per snapshot in sending order, "size\t<total>", then once a second "HH:MM:SS\t<bytes>\t<ds@snap>"
   (bytes of the snapshot being sent). Done = the snapshots before it + its bytes. */
function shive_progress_send(string $file): array {
  $out = [];
  $fh = @fopen($file, 'r');
  if (!$fh) return $out;
  $order = []; $sizes = []; $total = 0; $cur = null; $curBytes = 0;
  $size = filesize($file) ?: 0;
  // the header is at the top; the latest report at the end - a long send writes one line a second
  $head = (string)fread($fh, 262144);
  $tail = $size > 262144 ? (fseek($fh, -8192, SEEK_END) === 0 ? (string)fread($fh, 8192) : '') : '';
  fclose($fh);
  foreach (explode("\n", $head . "\n" . $tail) as $l) {
    $c = explode("\t", rtrim($l, "\r"));
    if ($c[0] === '#start' && count($c) >= 4) {
      $out['since'] = (int)$c[1]; $out['total'] = (int)$c[2] ?: null; $out['item'] = $c[3];
      if (!empty($c[4]) && preg_match('#^(\d+)/(\d+)$#', $c[4], $m)) $out['step'] = [(int)$m[1], (int)$m[2]];
    } elseif ($c[0] === 'full' && count($c) >= 3) { $order[] = $c[1]; $sizes[$c[1]] = (int)$c[2]; }
    elseif ($c[0] === 'incremental' && count($c) >= 4) { $order[] = $c[2]; $sizes[$c[2]] = (int)$c[3]; }
    elseif ($c[0] === 'size' && count($c) >= 2) $total = (int)$c[1];
    elseif (count($c) >= 3 && preg_match('/^\d{2}:\d{2}:\d{2}$/', $c[0])) { $cur = $c[2]; $curBytes = (int)$c[1]; }
  }
  if ($total) $out['total'] = $total;
  if ($cur !== null) {
    $done = $curBytes;
    if (in_array($cur, $order, true)) foreach ($order as $s) { if ($s === $cur) break; $done += $sizes[$s]; }
    $out['done'] = $done;
  } elseif (isset($out['since'])) $out['done'] = 0;
  return $out;
}

/* rsync --info=progress2 with --no-human-readable: "\r      1234567B  43%  4097970B/s    0:01:23".
   The percentage is measured against the bytes the dry run expects (rsync's own total grows while
   it scans); rsync's figure is the fallback. */
function shive_progress_rsync(string $file, int $expect, int $since): array {
  $size = @filesize($file);
  if ($size === false) return [];
  $fh = @fopen($file, 'r');
  if (!$fh) return [];
  if ($size > 4096) fseek($fh, -4096, SEEK_END);
  $buf = (string)fread($fh, 4096); fclose($fh);
  $out = ['since' => $since ?: null, 'total' => $expect ?: null, 'done' => 0];
  foreach (array_reverse(preg_split('/[\r\n]+/', $buf)) as $l) {
    if (!preg_match('#^\s*([\d,.]+)B?\s+(\d+)%\s+\S+\s+\d+:\d{2}:\d{2}#', $l, $m)) continue;   // --no-h prints "68190208B"
    $out['done'] = (int)str_replace([',', '.'], '', $m[1]);
    if (!$expect) $out['pct'] = (float)$m[2];
    break;
  }
  return $out;
}

/* zpool status while it scrubs: "... 1.23G / 4.56G scanned ..., 27.0% done, 00:01:23 to go" */
function shive_progress_scrub(string $pool): array {
  if (!preg_match('/^rdx-[0-9a-f]{6}$/', $pool)) return [];
  $s = shive_run('timeout 10 zpool status ' . escapeshellarg($pool));
  $out = [];
  if (preg_match('/([\d.]+)% done/', $s, $m)) $out['pct'] = (float)$m[1];
  if (preg_match('/(?:(\d+) days? )?(\d+):(\d{2}):(\d{2}) to go/', $s, $m)) $out['eta'] = (int)$m[1] * 86400 + (int)$m[2] * 3600 + (int)$m[3] * 60 + (int)$m[4];
  return $out;
}

/* shred -v: "shred: <dev>: pass 1/2 (random)...12GiB/931GiB 1%" - the percentage of the pass that runs;
   two passes (random, then zeros) count as one job. */
function shive_progress_shred(array $sj): array {
  $out = ['since' => (int)($sj['started'] ?? 0) ?: null, 'total' => ((int)($sj['size'] ?? 0) * (int)($sj['passes'] ?? 2)) ?: null, 'done' => 0, 'pct' => 0.0];
  $file = RDX_VAR_PATH . '/run/shred.out';
  $size = @filesize($file);
  if (!$size) return $out;
  $fh = @fopen($file, 'r');
  if (!$fh) return $out;
  if ($size > 4096) fseek($fh, -4096, SEEK_END);
  $buf = (string)fread($fh, 4096); fclose($fh);
  if (preg_match_all('#pass (\d+)/(\d+) \([^)]*\)\.\.\.\S+ (\d+)%#', $buf, $m, PREG_SET_ORDER)) {
    $l = end($m);
    $out['pct'] = min(99.9, round((((int)$l[1] - 1) * 100 + (int)$l[3]) / max(1, (int)$l[2]), 1));
    if ($out['total']) $out['done'] = (int)round($out['total'] * $out['pct'] / 100);
  }
  return $out;
}
