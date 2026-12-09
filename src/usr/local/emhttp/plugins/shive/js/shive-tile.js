/* shive – dashboard tile refresh (loaded by ShiveDashboard.page, after shive.js and the catalog) */
(function () {
  var icons = { ok: 'fa-check-circle', warning: 'fa-exclamation-triangle', error: 'fa-times-circle' };
  var U = Shive.util, t = U.t, N = U.N, esc = U.esc;
  var WORDS = { brake: N('brake'), nospace: N('no space'), error: N('error'), interrupted: N('interrupted'), local: N('local'), remote: N('remote') };
  function w(s) { return t(WORDS[s] || s); }   // run/send status words are marked in shive.js
  function ago(d) {
    if (!d) return '–';
    var s = (Date.now() - new Date(d)) / 1000;
    if (s < 60) return t('%ds ago', Math.round(s)); if (s < 3600) return t('%dm ago', Math.round(s / 60)); if (s < 86400) return t('%dh ago', Math.round(s / 3600));
    return t('%dd ago', Math.round(s / 86400));
  }
  // the parts of a status line, each in one piece; the line wraps between them (css). A part given as
  // [text, true] holds names and may wrap inside: Unraid's dashboard cell is white-space:nowrap
  function pieces(a) { return a.map(function (p) { p = [].concat(p); return '<span' + (p[1] ? ' class="is-name"' : '') + '>' + esc(p[0]) + '</span>'; }).join(' · '); }
  function render(st) {
    $('#shive-tile-health').attr('class', 'shive-health-' + st.health).html('<i class="fa ' + icons[st.health] + '"></i>');
    if (!st.schedules.length && !(st.rdx && st.rdx.cartridges.length)) { $('#shive-tile-body').html('<span class="shive-meta">' + esc(t('No schedules yet.')) + ' <a href="/Settings/Shive">' + esc(t('Create one')) + '</a></span>'); return; }
    var h = '';
    st.schedules.forEach(function (s) {
      var l = s.last, m = [];
      if (s.running) m.push(t('running'));   // the progress bar below says what it is doing
      else if (l) {
        m.push(w(l.status) + ' ' + ago(l.finished));
        $.each(l.sends || {}, function (k, v) { m.push(w(k) + ': ' + (v.status === 'ok' ? w('ok') + ' ' + ago(v.finished) : w(v.status))); });
        if (l.resume_failed && l.resume_failed.length) m.push([t('DOWN: %s', l.resume_failed.join(',')), true]);
        else if (s.docker_aware && l.containers && l.containers.length) m.push(t('%d containers', l.containers.length));
      } else m.push(t('never ran'));
      h += '<div class="shive-row"><span><i class="fa ' + icons[s.health] + ' shive-health-' + s.health + '"></i> <a href="/Settings/Shive">' + esc(s.name) + '</a>' + (s.enabled ? '' : ' <span class="shive-meta">' + esc(t('(disabled)')) + '</span>') + '</span><span class="shive-meta">' + pieces(m) + '</span></div>' +
        '<div data-shive-prog="sched:' + esc(s.id) + '"></div>';
    });
    if (st.rdx && st.rdx.cartridges.length) {
      h += '<div class="shive-row shive-group"><span>RDX' + (st.rdx.enabled ? '' : ' <span class="shive-meta">' + esc(t('(automatic backup off)')) + '</span>') + '</span><span></span></div>';
      st.rdx.cartridges.forEach(function (c) {
        var m = [c.running ? t('backing up now') : (c.last_success ? t('backup %s', ago(new Date(c.last_success * 1000))) : t('no backup yet'))];
        if (!c.running && c.status && ['brake', 'nospace', 'error', 'interrupted'].indexOf(c.status) >= 0) m.push(w(c.status));
        if (c.fill_pct != null) m.push(t('%s % full', c.fill_pct));
        h += '<div class="shive-row"><span><i class="fa ' + icons[c.health] + ' shive-health-' + c.health + '"></i> ' + esc(c.label) + '</span><span class="shive-meta">' + pieces(m) + '</span></div>' +
          '<div data-shive-prog="rdx:' + esc(c.id) + '"></div>';
      });
    }
    $('#shive-tile-body').html(h);
    Shive.prog.set(st.progress);   // the bars of running jobs; Shive.prog polls them while they run
  }
  function refresh() { $.getJSON('/plugins/shive/include/api.php?op=status', render).fail(function () { $('#shive-tile-body').html('<span class="shive-meta">' + esc(t('status unavailable')) + '</span>'); }); }
  $(function () { refresh(); setInterval(refresh, 30000); Shive.prog.watch(refresh); });
})();
