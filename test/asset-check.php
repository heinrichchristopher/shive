<?php
/* shive_asset(): the ?v= of a js/css URL must follow the file's CONTENT. The package is built with
   every mtime zeroed, so an mtime-based version was always 0 and browsers kept old scripts. */
require dirname(__DIR__) . '/src/usr/local/emhttp/plugins/shive/include/config.php';
$f = dirname(__DIR__) . '/src/usr/local/emhttp/plugins/shive/js/shive.js';
$a = shive_asset('js/shive.js');
touch($f, 1);                       // mtime 1970, like the installed package
$b = shive_asset('js/shive.js');
$tmp = dirname($f) . '/zz-asset-test.js';
file_put_contents($tmp, 'x'); $c1 = shive_asset('js/zz-asset-test.js');
file_put_contents($tmp, 'y'); $c2 = shive_asset('js/zz-asset-test.js'); unlink($tmp);
exit($a === $b && preg_match('/\?v=[0-9a-f]{10}$/', $a) && $c1 !== $c2 && shive_asset('js/nope.js') === '/plugins/shive/js/nope.js?v=0' ? 0 : 1);
