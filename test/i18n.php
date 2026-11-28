<?php
/* Translation checks (run by test/run.sh; also handy while translating).
   php test/i18n.php keys      every key the GUI code asks for: t('..') / N('..') in js/*.js,
                               shive_t('..') in the .page files and include/*.php
   php test/i18n.php missing   keys used but not in the catalog
   php test/i18n.php check     the catalog: complete, nothing stale, placeholders/tags intact,
                               every message format recognised by the reverse matcher
   php test/i18n.php corpus F  F: English messages, one per line - list those that stay English
   php test/i18n.php formats F F: output of test/i18n-formats.py - list script formats without German
   Message formats (keys never used in t()) count as used when their literal text occurs in the
   sources that produce messages (scripts, include/*.php). */
declare(strict_types=1);
$SRC = dirname(__DIR__) . '/src/usr/local/emhttp/plugins/shive';
$CAT = json_decode((string)file_get_contents("$SRC/include/lang/de_DE.json"), true);
if (!is_array($CAT)) { fwrite(STDERR, "catalog is not valid JSON\n"); exit(2); }

function unq(string $s, string $q): string { return $q === "'" ? str_replace(["\\\\", "\\'"], ["\\", "'"], $s) : stripcslashes($s); }
function used_keys(string $SRC): array {
  $keys = [];
  foreach (glob("$SRC/js/*.js") as $f) {
    preg_match_all("/\\b(?:t|N)\\('((?:[^'\\\\]|\\\\.)*)'/", file_get_contents($f), $m);
    foreach ($m[1] as $k) $keys[unq($k, "'")] = basename($f);
  }
  foreach (array_merge(glob("$SRC/*.page"), glob("$SRC/include/*.php")) as $f) {
    preg_match_all("/shive_t\\('((?:[^'\\\\]|\\\\.)*)'/", file_get_contents($f), $m);
    foreach ($m[1] as $k) $keys[unq($k, "'")] = basename($f);
  }
  unset($keys['%s']);
  return $keys;
}
function producer_text(string $SRC): string {
  $t = '';
  foreach (array_merge(glob("$SRC/scripts/shive-*"), glob("$SRC/scripts/lib/*.sh"), glob("$SRC/include/*.php"), glob("$SRC/event/*")) as $f) $t .= file_get_contents($f) . "\n";
  return $t;
}
function tags(string $s): array { preg_match_all('/<\/?[a-z]+[^>]*>/i', $s, $m); sort($m[0]); return $m[0]; }
function ph(string $s): array { preg_match_all('/%[sd]/', $s, $m); return $m[0]; }

$cmd = $argv[1] ?? 'check';
$keys = used_keys($SRC);
if ($cmd === 'keys') { foreach ($keys as $k => $f) echo "$f\t$k\n"; exit(0); }
if ($cmd === 'missing') { $n = 0; foreach ($keys as $k => $f) if (!isset($CAT[$k])) { echo "$f\t$k\n"; $n++; } exit($n ? 1 : 0); }

// the reverse matcher of include/i18n.php, with German forced on
function load_i18n(string $SRC, array $CAT): void {
  require_once "$SRC/include/i18n.php";
}
// a text that has a catalog entry counts as translated even where German and English are the same word
function known(string $l): bool {
  global $CAT;
  if (isset($CAT[$l])) return true;
  foreach (shive_patterns() as $p) if (preg_match($p['re'], $l)) return true;
  return false;
}
if ($cmd === 'formats') {   // F: "<where>\t<format>" lines (test/i18n-formats.py) - list formats without German
  define('SHIVE_LANG_FORCE', 'de');
  load_i18n($SRC, $CAT);
  $n = 0;
  foreach (file($argv[2], FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) as $l) {
    [$where, $fmt] = explode("\t", $l, 2) + [1 => ''];
    $sample = str_replace(['%s', '%d'], ['Qz', '7'], $fmt);
    if (shive_tr($sample) === $sample && !known($sample)) { echo "$where\t$fmt\n"; $n++; }
  }
  exit($n ? 1 : 0);
}
if ($cmd === 'corpus') {
  define('SHIVE_LANG_FORCE', 'de');
  load_i18n($SRC, $CAT);
  $n = 0;
  foreach (file($argv[2], FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) as $l)
    if (shive_tr($l) === $l && !known($l)) { echo "$l\n"; $n++; }
  exit($n ? 1 : 0);
}

$err = [];
foreach ($keys as $k => $f) if (!isset($CAT[$k])) $err[] = "missing: $k  ($f)";
$prod = producer_text($SRC);
foreach ($CAT as $en => $de) {
  if (!is_string($de) || $de === '') { $err[] = "empty translation: $en"; continue; }
  if (ph($en) !== ph($de)) $err[] = "placeholders differ: $en";
  if (tags($en) !== tags($de)) $err[] = "HTML tags differ: $en";
  if (str_starts_with($en, '%s: ') && !str_starts_with($de, '%s: ')) $err[] = "must keep the \"%s: \" prefix: $en";
  if (isset($keys[$en])) continue;
  // a message format: each literal piece of it must still be in the producing code
  foreach (preg_split('/%[sd]/', $en) as $piece) {
    $piece = trim($piece, " .,:;()-");
    if (strlen($piece) >= 6 && !str_contains($prod, $piece)) { $err[] = "stale (not in the code): $en  [\"$piece\"]"; break; }
  }
}
// every format with placeholders must come back as itself from the reverse matcher
define('SHIVE_LANG_FORCE', 'de');
load_i18n($SRC, $CAT);
foreach ($CAT as $en => $de) {
  if (!ph($en) || !is_string($de) || strlen(preg_replace('/%[sd]/', '', $en)) < SHIVE_TR_MIN_LITERAL) continue;
  $i = 0;
  $sample = preg_replace_callback('/%[sd]/', function ($m) use (&$i) { $i++; return $m[0] === '%d' ? (string)(40 + $i) : "Qz$i"; }, $en);
  $i = 0;
  $want = preg_replace_callback('/%[sd]/', function ($m) use (&$i) { $i++; return $m[0] === '%d' ? (string)(40 + $i) : "Qz$i"; }, $de);
  $got = shive_tr($sample);
  if ($got !== $want) $err[] = "reverse match: \"$sample\" -> \"$got\" (expected \"$want\")";
}
foreach ($err as $e) echo $e, "\n";
echo count($CAT), " entries, ", count($keys), " keys used, ", count($err), " problems\n";
exit($err ? 1 : 0);
