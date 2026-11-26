<?php
/* Test helper for test/rdx.sh - drives include/rdx.php with JSON arguments.
     php rdxt.php call <function> '<json array of args>'   -> JSON result
     php rdxt.php validate '<{"profiles":..,"cartridges":..}>'   -> JSON list of errors
     php rdxt.php put '<{"profiles":..,"cartridges":..}>'        -> {"errors":[...]} via rdx_update
     php rdxt.php cfgsave '<json object>'                   -> JSON list of errors
   Shares passed to "call" are normalised first (key "share" or args that look like one). */
declare(strict_types=1);
require '/usr/local/emhttp/plugins/shive/include/rdx.php';

$cmd = $argv[1] ?? '';
$j = fn(int $i) => json_decode($argv[$i] ?? 'null', true);
$print = fn($v) => print(json_encode(is_array($v) ? $v : $v, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE) . "\n");
$normShare = function ($s) {
  if (!is_array($s) || !isset($s['cartridges'])) return $s;
  $n = rdx_norm_cartridges(['shares' => ['x' => $s]]);
  return $n['shares']['x'];
};
switch ($cmd) {
  case 'call':
    $fn = $argv[2];
    $args = array_map($normShare, $j(3) ?? []);
    if ($fn === 'rdx_brake') {            // lines come as a JSON list, oldSize as a {path: size} map
      $sizes = $args[3] ?? [];
      $args[3] = fn(string $p) => (int)($sizes[$p] ?? 0);
    }
    $r = $fn(...$args);
    if (is_array($r) && isset($r['assign'], $r['handover'])) { $r['assign'] = (object)$r['assign']; $r['handover'] = (object)$r['handover']; }
    $print($r); break;
  case 'validate':
    $d = $j(2);
    $print(rdx_validate(rdx_norm_profiles($d['profiles'] ?? []), rdx_norm_cartridges($d['cartridges'] ?? []))); break;
  case 'put':
    $d = $j(2);
    $err = rdx_update(function (&$p, &$c) use ($d) { $p = $d['profiles'] ?? []; $c = $d['cartridges'] ?? []; });
    $print(['errors' => $err]); break;
  case 'cfgsave':
    $print(rdx_cfg_save($j(2) ?? [])); break;
  default: fwrite(STDERR, "rdxt: unknown command\n"); exit(2);
}
