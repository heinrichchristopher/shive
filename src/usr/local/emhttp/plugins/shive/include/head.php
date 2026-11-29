<?php
/* shive - shared head include for every Shive tab page.
   Each ShiveXxx.page requires this once near the top of its body:
     assets (css+js), the embedded CSRF token, and the container-resume
   safety net (cheap, idempotent - safe to fire on every page view). */
require_once __DIR__ . '/config.php';
exec('/usr/local/emhttp/plugins/shive/scripts/shive-recover --quiet >/dev/null 2>&1 &');
echo "<link rel='stylesheet' href='" . shive_asset('css/shive.css') . "'>\n";
echo '<script>window.SHIVE_CSRF = ' . json_encode(shive_csrf_token()) . ";</script>\n";
shive_titles_sync();          // repairs the tab titles if a language pack update removed our file
echo shive_i18n_script();
echo "<script src='" . shive_asset('js/shive.js') . "'></script>\n";
