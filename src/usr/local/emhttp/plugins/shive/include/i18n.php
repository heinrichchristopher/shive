<?php
/* shive – translation. German when Unraid's locale is German (de_*) AND that language pack is
   installed; English otherwise. English is the source language everywhere: code, state files,
   logs and run messages are English; translation happens only on the way out.

   - shive_t($fmt, ...$args)  forward: look up an English format, fill %s/%d (pages, PHP output)
   - shive_tr($text)          reverse: an English message built elsewhere (bash, PHP, state files)
                              is matched against the catalog formats and rebuilt in German - so
                              messages stay English where they are produced and stored
   - shive_tr_reply($data)    applies shive_tr to the message fields of an API reply
   The catalog is include/lang/de_DE.json: {"English format": "German format"}. Placeholders are
   %s (text) and %d (number); every other "%" is literal. No sprintf: "% full" must stay text. */

const SHIVE_LANG_DIR = '/usr/local/emhttp/languages';
const SHIVE_DYNAMIX_CFG = '/boot/config/plugins/dynamix/dynamix.cfg';
// keys of API replies whose string values are human-readable messages
const SHIVE_TR_MIN_LITERAL = 7;
const SHIVE_TR_KEYS = ['error', 'errors', 'warnings', 'messages', 'msg', 'text', 'reason', 'reasons', 'message', 'hint'];

/* The one language rule. Unraid keeps the display language in dynamix.cfg ([display] locale) and
   copies it into the session at login; the pack itself is unpacked to SHIVE_LANG_DIR/<locale>. */
function shive_locale(): string {
  static $loc = null;
  if ($loc !== null) return $loc;
  $c = @parse_ini_file(SHIVE_DYNAMIX_CFG, true) ?: [];
  $loc = (string)($c['display']['locale'] ?? $c['locale'] ?? '');
  return $loc;
}
function shive_lang(): string {
  static $lang = null;
  if ($lang !== null) return $lang;
  if (defined('SHIVE_LANG_FORCE')) return $lang = SHIVE_LANG_FORCE;   // test/i18n.php only
  $loc = shive_locale();
  $lang = (preg_match('/^de_[A-Z]{2}$/', $loc) && is_dir(SHIVE_LANG_DIR . "/$loc")) ? 'de' : 'en';
  return $lang;
}
function shive_catalog(): array {
  static $cat = null;
  if ($cat !== null) return $cat;
  if (shive_lang() !== 'de') return $cat = [];
  $cat = json_decode((string)@file_get_contents(__DIR__ . '/lang/de_DE.json'), true);
  return $cat = is_array($cat) ? $cat : [];
}

// fill %s / %d in order; a literal "%" that is not followed by s or d stays as it is
function shive_fill(string $fmt, array $args): string {
  $i = 0;
  return preg_replace_callback('/%[sd]/', function ($m) use (&$i, $args) {
    $v = $args[$i++] ?? '';
    return $m[0] === '%d' && is_numeric($v) ? (string)(0 + $v) : (string)$v;
  }, $fmt);
}
function shive_t(string $fmt, ...$args): string {
  $c = shive_catalog();
  return shive_fill($c[$fmt] ?? $fmt, $args);
}

/* Reverse matching. Formats are tried most specific first (longest literal text), each as an
   anchored regex: %s = any text (also none), %d = a number. Captured %s values are translated too (they are
   often messages themselves, or lists of them joined with "; " / ", "). */
function shive_patterns(): array {
  static $p = null;
  if ($p !== null) return $p;
  $p = [];
  foreach (shive_catalog() as $en => $de) {
    // short formats ("keep %s", "%s (new)") are for t() only: as patterns they would catch
    // unrelated text, so a pattern needs at least SHIVE_TR_MIN_LITERAL characters of its own
    if (!preg_match('/%[sd]/', $en) || strlen(preg_replace('/%[sd]/', '', $en)) < SHIVE_TR_MIN_LITERAL) continue;
    $re = '';
    foreach (preg_split('/(%[sd])/', $en, -1, PREG_SPLIT_DELIM_CAPTURE) as $part)
      $re .= $part === '%s' ? '(.*?)' : ($part === '%d' ? '(-?[0-9]+(?:\.[0-9]+)?)' : preg_quote($part, '/'));
    $p[] = ['re' => '/^' . $re . '$/su', 'de' => $de, 'lit' => strlen(preg_replace('/%[sd]/', '', $en)), 'en' => $en];
  }
  usort($p, fn($a, $b) => $b['lit'] <=> $a['lit'] ?: strcmp($a['en'], $b['en']));
  return $p;
}
function shive_tr(string $text, int $depth = 0): string {
  $c = shive_catalog();
  if (!$c || $text === '' || $depth > 4) return $text;
  if (isset($c[$text])) return $c[$text];
  if (str_contains($text, "\n")) return implode("\n", array_map(fn($l) => shive_tr($l, $depth + 1), explode("\n", $text)));
  foreach (shive_patterns() as $p) {
    if (!preg_match($p['re'], $text, $m)) continue;
    array_shift($m);
    return shive_fill($p['de'], array_map(fn($a) => shive_tr_part($a, $depth + 1), $m));
  }
  // several messages joined with "; " (e.g. all validation errors in one "error" field)
  if (str_contains($text, '; ')) return implode('; ', array_map(fn($x) => shive_tr($x, $depth + 1), explode('; ', $text)));
  return $text;
}
// a captured value: a message itself, or a list of messages
function shive_tr_part(string $a, int $depth): string {
  $t = shive_tr($a, $depth);
  if ($t !== $a) return $t;
  foreach (['; ', ', '] as $sep)
    if (str_contains($a, $sep)) {
      $parts = explode($sep, $a);
      $tp = array_map(fn($x) => shive_tr($x, $depth), $parts);
      if ($tp !== $parts) return implode($sep, $tp);
    }
  return $a;
}
function shive_tr_reply($v, bool $msg = false) {
  if (shive_lang() !== 'de') return $v;
  if (is_string($v)) return $msg ? shive_tr($v) : $v;
  if (!is_array($v)) return $v;
  foreach ($v as $k => $x) $v[$k] = shive_tr_reply($x, $msg || (is_string($k) && in_array($k, SHIVE_TR_KEYS, true)));
  return $v;
}

/* Tab titles are translated by Unraid itself (its _() on the .page Title), from the language
   pack's directory: for /Settings/Shive it also reads <pack>/shive.txt. Shive writes that file
   from its catalog - only into an installed pack, never over a file the pack ships itself (ours
   carry SHIVE_TITLES_MARK), and drops Unraid's cached .dot so a change takes effect. The pack
   lives in RAM, so this costs no flash writes; it runs at install/boot and on every Shive page. */
const SHIVE_TITLES_MARK = '; generated by Shive - translations of its tab titles';
const SHIVE_TITLES = ['Schedules', 'Containers', 'Snapshots & Restore', 'History & Logs', 'Keyring', 'Options'];
// Unraid's _() key normalisation (Translations.php, default branch)
function shive_unraid_key(string $t): string {
  return preg_replace(['/\&amp;|[\?\{\}\|\&\~\!\[\]\(\)\/\\\\:\*^\.\"\']|<.+?\/?>/', '/^(null|yes|no|true|false|on|off|none)$/i', '/  +/'], ['', '$1.', ' '], trim($t));
}
function shive_titles_sync(): string {
  $loc = shive_locale();
  if (!preg_match('/^[a-z]{2}_[A-Z]{2}$/', $loc) || !is_dir(SHIVE_LANG_DIR . "/$loc")) return 'no pack';
  $f = SHIVE_LANG_DIR . "/$loc/shive.txt";
  $cur = @file_get_contents($f);
  if ($cur !== false && !str_starts_with($cur, SHIVE_TITLES_MARK)) return 'pack has its own';
  if (shive_lang() !== 'de') {   // a pack Shive has no translation for: nothing of ours may stay
    if ($cur !== false) { @unlink($f); @unlink(SHIVE_LANG_DIR . "/$loc/shive.dot"); }
    return 'not translated';
  }
  $c = shive_catalog();
  $lines = [SHIVE_TITLES_MARK];
  foreach (SHIVE_TITLES as $en) if (isset($c[$en])) $lines[] = shive_unraid_key($en) . '=' . $c[$en];
  $new = implode("\n", $lines) . "\n";
  if ($cur === $new) return 'current';
  if (@file_put_contents($f, $new) === false) return 'not writable';
  @unlink(SHIVE_LANG_DIR . "/$loc/shive.dot");
  return 'written';
}
function shive_titles_remove(): void {
  foreach (glob(SHIVE_LANG_DIR . '/*/shive.txt') ?: [] as $f)
    if (str_starts_with((string)@file_get_contents($f), SHIVE_TITLES_MARK)) { @unlink($f); @unlink(substr($f, 0, -3) . 'dot'); }
}

// for the browser: the catalog (German only) as a script tag
function shive_i18n_script(): string {
  $c = shive_catalog();
  return '<script>window.SHIVE_LANG = ' . json_encode(shive_lang()) . '; window.SHIVE_I18N = '
       . ($c ? json_encode($c, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_HEX_TAG | JSON_HEX_AMP) : '{}') . ";</script>\n";
}
