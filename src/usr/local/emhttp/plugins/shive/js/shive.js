/* shive – WebGUI client. Depends on jQuery + swal (both provided by the Unraid webGUI).
   Text: every visible string goes through t() - include/lang/de_DE.json, delivered by head.php as
   window.SHIVE_I18N only when Unraid's German language pack is active. t() returns plain text;
   a format that contains HTML gets escaped arguments, any other result is escaped as a whole.
   N() marks a string for the catalog that is translated later, where it is shown. */
var Shive = (function () {
  var API = '/plugins/shive/include/api.php';
  // HTML-escapes text for element content AND for quoted attribute values (quotes included)
  function esc(s) { return $('<div>').text(s == null ? '' : String(s)).html().replace(/"/g, '&quot;').replace(/'/g, '&#39;'); }
  var I18N = window.SHIVE_I18N || {};
  function t(fmt) {   // %s / %d are filled in order; any other "%" is literal
    var a = arguments, i = 1;
    return String(I18N[fmt] || fmt).replace(/%[sd]/g, function () { var v = a[i++]; return v == null ? '' : String(v); });
  }
  function N(s) { return s; }
  function get(op, data) { return $.getJSON(API, $.extend({ op: op }, data || {})); }
  function token() {
    var t = window.SHIVE_CSRF || $('#shive-schedules').data('csrf') || (typeof csrf_token !== 'undefined' ? csrf_token : '');
    if (!t) console.warn('shive: no csrf token available on this page');
    return String(t);
  }
  function post(op, data) {
    return $.ajax({ url: API, type: 'POST', dataType: 'json', headers: { 'X-Shive-Csrf': token() },
      data: $.extend({ op: op, csrf_token: token() }, data || {}) });
  }
  function toast(msg, ok) { swal({ title: ok === false ? t('Error') : 'Shive', text: msg, type: ok === false ? 'error' : 'success', timer: ok === false ? undefined : 2500, showConfirmButton: ok === false, confirmButtonText: t('OK') }); }
  function confirm(title, text, cb, danger) { swal({ title: title, text: text, type: 'warning', showCancelButton: true, confirmButtonText: danger || t('Proceed'), cancelButtonText: t('Cancel'), closeOnConfirm: true }, function (ok) { if (ok) cb(); }); }
  function fmtTs(t) { return t ? new Date(t * 1000).toLocaleString() : '–'; }
  function fmtIso(t) { return t ? new Date(t).toLocaleString() : '–'; }
  function bytes(b) { var u = ['B', 'K', 'M', 'G', 'T']; var i = 0; while (b >= 1024 && i < 4) { b /= 1024; i++; } return (Math.round(b * 10) / 10) + u[i]; }
  // status words of runs and sends, shown in badges and tiles
  var WORDS = [N('success'), N('failed'), N('crashed'), N('warning'), N('running'), N('disabled'), N('ok'), N('skipped'), N('never ran'), N('array-stopped')];
  var PHASES = { INIT: N('starting'), PRECHECK: N('checking'), QUIESCE: N('stopping containers'), SNAPSHOT: N('taking the snapshot'), SELECT_SNAPSHOT: N('choosing the snapshot'),
                 RESUME: N('starting containers'), SEND_LOCAL: N('copying to the local target'), SEND_REMOTE: N('copying to the remote target'), PRUNE: N('pruning'), FINALIZE: N('finishing'), DONE: N('done') };
  var FREQ = { hourly: N('hourly'), daily: N('daily'), weekly: N('weekly'), monthly: N('monthly'), custom: N('custom') };
  function phaseLabel(p) { return t(PHASES[p] || p); }
  function badge(s) { return '<span class="shive-badge ' + esc(s) + '">' + esc(t(s)) + '</span>'; }
  void WORDS;
  function ago(d) {
    if (!d) return t('never');
    var s = Date.now() / 1000 - d;
    if (s < 3600) return t('%d min ago', Math.max(1, Math.round(s / 60)));
    if (s < 86400) return t('%d h ago', Math.round(s / 3600));
    var n = Math.round(s / 86400); return n === 1 ? t('1 day ago') : t('%d days ago', n);
  }

  /* ---- progress of running jobs (include/progress.php, api op "progress"). Any element with
     data-shive-prog="sched:<schedule id>" or "rdx:<cartridge id>" is filled with the bars of the
     matching jobs on every poll: every 3 s while something runs, every 15 s otherwise. When jobs
     start or end, the subscribers (the tabs, the dashboard tile) reload themselves.
     Our own attribute: the dashboard is shared with other plugins. Until 2026.12.09 this was
     data-prog-for, which Costrel used too - fill() emptied Costrel's bars every 15 s, and a plugin
     filling that attribute as broadly would have emptied ours. */
  function dur(s) {
    s = Math.max(0, Math.round(s));
    if (s < 60) return t('%d s', s);
    if (s < 3600) return t('%d min', Math.round(s / 60));
    return t('%d h %d min', Math.floor(s / 3600), Math.round((s % 3600) / 60));
  }
  function rdxPhase(p) {   // shive-rdx-run: precheck, open, "check <share>", "sync <share>[ pass <n>]", scrub
    var m = /^sync (.+?)(?: pass (\d+))?$/.exec(p || '');
    if (m) return m[2] ? t('copying %s, pass %d', m[1], m[2]) : t('copying %s', m[1]);
    m = /^check (.+)$/.exec(p || '');
    if (m) return t('checking %s', m[1]);
    return t({ precheck: N('checking'), open: N('opening the cartridge'), scrub: N('scrubbing'), shred: N('overwriting') }[p] || p);
  }
  function progHtml(j) {
    var rdxShare = j.kind === 'rdx' && /^(sync|check) /.test(j.phase);   // the phase already names the share
    var parts = [[j.kind === 'rdx' ? rdxPhase(j.phase) : phaseLabel(j.phase), rdxShare]];   // [text, holds a name]
    if (j.item && !rdxShare) parts.push([j.item, true]);   // dataset, share or cartridge
    if (j.step && j.step[1] > 1) parts.push([t('%d of %d', j.step[0], j.step[1])]);
    if (j.pct != null) parts.push([Math.floor(j.pct) + ' %']);
    if (j.done != null && j.total) parts.push([bytes(j.done) + ' / ' + bytes(j.total)]);
    if (j.rate) parts.push([bytes(j.rate) + '/s']);
    if (j.eta != null && j.pct != null) parts.push([j.eta < 60 ? t('under 1 min left') : t('about %s left', dur(j.eta))]);
    var ind = j.pct == null;
    // each part stays in one piece (the line broke inside "1,5 MB/s"), the line wraps between parts;
    // a name may wrap inside (css: .is-name), a long one would stick out of a narrow tile
    return '<div class="shive-prog"><div class="shive-prog-bar' + (ind ? ' is-ind' : '') + '"><span' + (ind ? '' : ' style="width:' + Math.max(1, Math.min(100, j.pct)) + '%"') + '></span></div>' +
      '<div class="shive-prog-text">' + parts.map(function (p) { return '<span' + (p[1] ? ' class="is-name"' : '') + '>' + esc(p[0]) + '</span>'; }).join(' · ') + '</div></div>';
  }
  var prog = {
    jobs: [], subs: [], keys: null, timer: null,
    watch: function (cb) { if (cb) prog.subs.push(cb); if (!prog.timer) prog.poll(); },
    set: function (jobs) { prog.jobs = jobs || []; if (prog.keys === null) prog.keys = prog.sig(); prog.fill(); },
    sig: function () { return prog.jobs.map(function (j) { return j.key; }).sort().join(','); },
    poll: function () {
      clearTimeout(prog.timer);
      var next = function () { prog.timer = setTimeout(prog.poll, prog.jobs.length ? 3000 : 15000); };
      if (document.hidden) return next();
      get('progress').done(function (r) {
        prog.jobs = r.jobs || [];
        var sig = prog.sig(), changed = prog.keys !== null && sig !== prog.keys;
        prog.keys = sig; prog.fill();
        if (changed) prog.subs.forEach(function (cb) { cb(prog.jobs); });
      }).always(next);
    },
    fill: function () {
      $('[data-shive-prog]').each(function () {
        var k = $(this).attr('data-shive-prog');
        $(this).html(prog.jobs.filter(function (j) { return (j.kind === 'rdx' ? 'rdx:' : 'sched:') + j.id === k; }).map(progHtml).join(''));
      });
    }
  };

  /* ---- layout primitives shared by every tab (css: shive-btn, shive-ico, shive-menu, shive-form,
     shive-tile …). `js` arguments are trusted handler code built from ids/indices, never free text. */
  function btn(label, js, icon, cls) { return '<a class="shive-btn' + (cls ? ' ' + cls : '') + '" onclick="' + js + '">' + (icon ? '<i class="fa fa-' + icon + '"></i> ' : '') + esc(label) + '</a>'; }
  function ico(icon, title, js) { return '<a class="shive-ico" title="' + esc(title) + '" onclick="' + js + '"><i class="fa fa-' + icon + '"></i></a>'; }
  function menu(items) {   // [[label, js], ...] -> "..." menu; null entries are skipped
    items = items.filter(Boolean);
    return '<span class="shive-menu"><a class="shive-ico" title="' + esc(t('More actions')) + '" onclick="Shive.util.menuToggle(event,this)"><i class="fa fa-ellipsis-h"></i></a><span class="shive-menu-list">' +
      items.map(function (i) { return '<a onclick="' + i[1] + '">' + esc(i[0]) + '</a>'; }).join('') + '</span></span>';
  }
  function menuClose() { $('.shive-menu.open').removeClass('open'); }
  function menuToggle(ev, el) {
    ev.stopPropagation();
    var m = $(el).closest('.shive-menu'), open = m.hasClass('open');
    menuClose();
    if (open) return;
    m.addClass('open');
    // position:fixed - Unraid's .content has overflow-x:auto, which clips an absolutely placed menu
    // at the panel's edge; opens upwards when there is no room below
    var l = m.find('.shive-menu-list'), r = el.getBoundingClientRect(), h = l.outerHeight(), w = l.outerWidth();
    var top = r.bottom + 2;
    if (top + h > window.innerHeight - 8 && r.top - h - 2 > 8) top = r.top - h - 2;
    l.css({ top: top, left: Math.max(8, Math.min(r.right - w, window.innerWidth - w - 8)) });
  }
  $(document).on('click', menuClose);
  window.addEventListener('scroll', menuClose, true);   // a fixed menu would drift away from its button
  function row(label, content, hint) { return '<label class="shive-form-l">' + esc(label) + '</label><div>' + content + (hint ? ' <span class="shive-hint">' + esc(hint) + '</span>' : '') + '</div>'; }
  function form(rows) { return '<div class="shive-form">' + rows.join('') + '</div>'; }
  function actions(html) { return '<div class="shive-actions">' + html + '</div>'; }
  function choice(name, opts) {   // radio list: [[value, label html, checked], ...]
    return '<div class="shive-choice">' + opts.map(function (o) {
      return '<label><input type="radio" name="' + name + '" value="' + esc(o[0]) + '"' + (o[2] ? ' checked' : '') + '> <span>' + o[1] + '</span></label>';
    }).join('') + '</div>';
  }
  // In-page modal instead of window.confirm/prompt: every choice is a labelled control, nothing
  // depends on knowing what "OK" or "Cancel" stands for. buttons: [{label, icon, cls, fn(box)}];
  // fn returning false keeps the dialog open (e.g. a confirmation that was not typed yet).
  function dialog(o) {
    $('.shive-modal-wrap').remove();
    var w = $('<div class="shive shive-modal-wrap"><div class="shive-modal" role="dialog" aria-modal="true"><h3></h3><div class="shive-modal-body"></div><div class="shive-actions"></div></div></div>');
    var close = function () { w.remove(); $(document).off('keydown.shivedlg'); };
    w.find('h3').text(o.title); w.find('.shive-modal-body').html(o.body);
    (o.buttons || []).forEach(function (b, i) {
      $('<a class="shive-btn" data-b="' + i + '"></a>').addClass(b.cls || '').html((b.icon ? '<i class="fa fa-' + b.icon + '"></i> ' : '') + esc(b.label))
        .on('click', function () { if (b.fn(w) !== false) close(); }).appendTo(w.find('.shive-actions'));
    });
    $('<a class="shive-btn"></a>').text(t('Cancel')).on('click', close).appendTo(w.find('.shive-actions'));
    w.on('mousedown', function (e) { if (e.target === w[0]) close(); });
    $(document).on('keydown.shivedlg', function (e) { if (e.key === 'Escape') close(); });
    $('body').append(w);
    if (o.change) { w.on('change input', function () { o.change(w); }); o.change(w); }
    w.find('input[type=text],input:not([type])').first().trigger('focus');
    return w;
  }
  function errOf(x, fallback) { return (x && x.responseJSON && x.responseJSON.error) || fallback || t('request failed (HTTP %s)', x ? x.status : '?'); }
  // Tab titles come from Unraid (its _() reads <pack>/shive.txt, written by shive_titles_sync()). That
  // file can be missing at the moment the nav is rendered (first view after a boot, a language pack
  // update), so the labels are also translated here, from the same catalog. No-op once translated.
  var TABS = [N('Schedules'), N('Containers'), N('Snapshots & Restore'), N('History & Logs'), N('RDX'), N('Keyring'), N('Options')];
  $(function () {
    $('.tabs [role="tab"]').find('*').addBack().contents().filter(function () { return this.nodeType === 3; }).each(function () {
      var k = $.trim(this.nodeValue);
      if (TABS.indexOf(k) >= 0 && I18N[k]) this.nodeValue = this.nodeValue.replace(k, I18N[k]);
    });
  });
  var datasets = [], pools = [], schedules = [];

  function loadInventory() {
    return get('datasets').then(function (r) { datasets = r.datasets; pools = r.pools; });
  }

  /* ------------------------------------------------------------ schedules */
  var sched = {
    init: function () { loadInventory().then(function () { sched.fillSelects(); sched.load(); }); prog.watch(function () { if ($('#sched-editor:visible').length === 0) sched.load(); }); },
    fillSelects: function () {
      var opts = datasets.map(function (d) { return '<option value="' + esc(d.name) + '">' + esc(d.name) + (d.encrypted ? ' 🔒' : '') + '</option>'; }).join('');
      $('#f-local-ds-list').html(opts);
      $('#f-datasets').html(datasets.map(function (d) { return '<label data-name="' + esc(d.name) + '"><input type="checkbox" class="f-ds" value="' + esc(d.name) + '" onchange="Shive.sched.dsCount()">' + esc(d.name) + (d.encrypted ? ' 🔒' : '') + '</label>'; }).join(''));
    },
    load: function () {
      var tgt = function (tg, where) {
        if (!tg.enabled) return '<span class="shive-hint">–</span>';
        return '<span class="shive-mono">' + esc(where) + '</span><br><span class="shive-hint">' + (tg.own_schedule ? esc(t(FREQ[tg.frequency] || tg.frequency)) + ' · <span class="shive-mono">' + esc(tg.cron_expr) + '</span>' : esc(t('right after the snapshot'))) + '</span>';
      };
      get('schedules').then(function (r) {
        schedules = r.schedules;
        $('#cron-warning').remove();
        if (!r.cron_active) $('#shive-schedules').prepend('<p id="cron-warning" class="shive-attn">' +
          '<i class="fa fa-exclamation-triangle shive-err"></i> ' + t('No Shive entry found in /etc/cron.d/root – scheduled runs will not fire. Run <span class="shive-mono">update_cron</span> on the console, or re-save a schedule to retry.') + '</p>');
        get('status').then(function (st) {
          var byId = {}; st.schedules.forEach(function (s) { byId[s.id] = s; });
          if (!schedules.length) { $('#sched-tiles').html('<p class="shive-hint">' + esc(t('No schedules yet.')) + ' <a onclick="Shive.sched.edit()">' + esc(t('Add the first one')) + '</a>' + '</p>'); return; }
          $('#sched-tiles').html(schedules.map(function (s) {
            var x = byId[s.id] || {}, l = x.last, id = esc(s.id);
            var stt = x.running ? 'running' : (l ? l.status : 'never');
            var cls = !s.enabled ? 'off' : stt === 'running' ? 'run' : (stt === 'failed' || stt === 'crashed') ? 'bad' : stt === 'warning' ? 'warn' : stt === 'never' ? 'off' : '';
            var first = s.datasets.slice(0, 3), rest = s.datasets.slice(3), tag = function (d) { return '<span class="shive-tag shive-mono">' + esc(d) + '</span>'; };
            var ds = first.map(tag).join(' ') + (rest.length ? ' <details class="shive-more"><summary>' + esc(t('+%d more', rest.length)) + '</summary>' + rest.map(tag).join(' ') + '</details>' : '') +
              (s.recursive ? ' <span class="shive-hint">' + esc(t('+ children')) + '</span>' : '');
            var r = s.remote_target;
            return '<div class="shive-tile' + (cls ? ' is-' + cls : '') + '">' +
              '<div class="shive-tile-head"><span><b>' + esc(s.name) + '</b> <span class="shive-mono shive-hint">#' + id + '</span></span>' +
                '<span>' + (s.enabled ? (stt === 'never' ? '<span class="shive-badge idle">' + esc(t('never run')) + '</span>' : badge(stt)) : badge('disabled')) + '</span></div>' +
              '<div data-shive-prog="sched:' + id + '"></div>' +
              '<div class="shive-tile-row"><span class="shive-hint">' + esc(t('Last run')) + '</span><span>' + (l ? esc(fmtIso(l.finished)) : esc(t('never'))) + '</span></div>' +
              '<div class="shive-tile-row"><span class="shive-hint">' + esc(t('When')) + '</span><span>' + esc(t(FREQ[s.frequency] || s.frequency)) + ' · <span class="shive-mono">' + esc(s.cron_expr) + '</span></span></div>' +
              '<div class="shive-tile-row"><span class="shive-hint">' + esc(t('Datasets')) + '</span><span>' + ds + '</span></div>' +
              '<div class="shive-tile-row"><span class="shive-hint">' + esc(t('Containers')) + '</span><span>' + (s.docker_aware ? esc(t('stopped for the snapshot')) : '<span class="shive-hint">' + esc(t('not touched')) + '</span>') + '</span></div>' +
              '<div class="shive-tile-row"><span class="shive-hint">' + esc(t('Local copy')) + '</span><span>' + tgt(s.local_target, s.local_target.dataset) + '</span></div>' +
              '<div class="shive-tile-row"><span class="shive-hint">' + esc(t('Remote copy')) + '</span><span>' + tgt(r, r.host + ':' + r.dataset) + '</span></div>' +
              (x.messages && x.messages.length ? '<div class="shive-tile-warn">' + x.messages.map(esc).join('<br>') + '</div>' : '') +
              '<div class="shive-tile-foot">' + btn(t('Run'), 'Shive.sched.run(\'' + id + '\',0)', 'play') + btn(t('Edit'), 'Shive.sched.edit(\'' + id + '\')', 'pencil') +
                menu([[t('Dry run'), 'Shive.sched.run(\'' + id + '\',1)'], [t('Prune preview'), 'Shive.sched.prunePreview(\'' + id + '\')'], [t('Delete…'), 'Shive.sched.del(\'' + id + '\')']]) + '</div></div>';
          }).join(''));
          prog.fill();
        });
      });
    },
    selectedDs: function () { return $('.f-ds:checked').map(function () { return this.value; }).get(); },
    setDs: function (list) { $('.f-ds').each(function () { this.checked = list.indexOf(this.value) >= 0; }); sched.dsCount(); },
    dsCount: function () { var n = sched.selectedDs().length; $('#f-ds-count').text(n ? t('%d selected: %s', n, sched.selectedDs().join(', ')) : t('none selected')); sched.excludeUI(); },
    // Only children of the selected sources can be excluded - anything else would be a typo the
    // backend rejects anyway, so don't offer it. Keeps ticks that are still valid after a change.
    excludeUI: function () {
      var srcs = sched.selectedDs(), rec = $('#f-recursive').is(':checked');
      var children = datasets.map(function (d) { return d.name; }).filter(function (n) {
        return srcs.some(function (s) { return n !== s && n.indexOf(s + '/') === 0; });
      });
      $('#f-excl-wrap').toggle(rec && children.length > 0);

      var render = function (id, list) {
        var was = $('#' + id + ' input:checked').map(function () { return this.value; }).get();
        $('#' + id).html(list.map(function (n) {
          return '<label><input type="checkbox" class="shive-excl" value="' + esc(n) + '"' + (was.indexOf(n) >= 0 ? ' checked' : '') +
                 (id === 'f-exclude' ? ' onchange="Shive.sched.excludeUI()"' : '') + '>' + esc(n) + '</label>';
        }).join('') || '<span class="shive-hint">' + esc(t('no child datasets')) + '</span>');
      };
      render('f-exclude', children);
      // A dataset with no snapshot can't be sent anywhere, so offering it again per target would
      // suggest a choice that doesn't exist - drop those from the target lists entirely.
      var snapExcluded = sched.excluded('f-exclude');
      var sendable = children.filter(function (n) {
        return !snapExcluded.some(function (x) { return n === x || n.indexOf(x + '/') === 0; });
      });
      ['f-local-exclude', 'f-remote-exclude'].forEach(function (id) {
        render(id, sendable);
        if (!sendable.length) $('#' + id).html('<span class="shive-hint">' + esc(t('nothing left to skip – every child dataset is already excluded from the snapshot')) + '</span>');
      });
      // A snapshot exclusion changes which containers get stopped. If the linked-containers
      // preview is already on screen, refresh it rather than leave a list that is now wrong.
      if ($('#f-linked').data('shown')) sched.showLinked();
    },
    excluded: function (id) { return $('#' + id + ' input:checked').map(function () { return this.value; }).get(); },
    setExcluded: function (id, list) {
      $('#' + id + ' input').each(function () { this.checked = (list || []).indexOf(this.value) >= 0; });
    },
    filterDs: function () { var q = $('#f-ds-filter').val().toLowerCase(); $('#f-datasets label').each(function () { $(this).toggle(!q || $(this).data('name').toLowerCase().indexOf(q) >= 0); }); },
    // show only the fields the selected mode actually uses (backend ignores the others anyway)
    retUI: function (loc) {
      var gfs = $('#f-ret-' + loc + '-mode').val() === 'gfs';
      $('.ret-gfs-' + loc).css('visibility', gfs ? '' : 'hidden');
      $('.ret-age-' + loc).css('visibility', gfs ? 'hidden' : '');
    },
    sendCfg: function (loc) {
      return { own_schedule: $('#f-' + loc + '-own').is(':checked'), frequency: $('#f-' + loc + '-frequency').val(),
               time: $('#f-' + loc + '-time').val(), weekday: $('#f-' + loc + '-weekday').val(),
               monthday: $('#f-' + loc + '-monthday').val(), cron: $('#f-' + loc + '-cron').val() };
    },
    sendUI: function (loc) {
      var on = $('#f-' + loc + '-own').is(':checked'), f = $('#f-' + loc + '-frequency').val();
      $('#f-' + loc + '-sched').toggle(on);
      $('#f-' + loc + '-time-wrap').toggle(f !== 'custom');
      $('#f-' + loc + '-weekday-wrap').toggle(f === 'weekly');
      $('#f-' + loc + '-monthday-wrap').toggle(f === 'monthly');
      $('#f-' + loc + '-cron-wrap').toggle(f === 'custom');
    },
    freqUI: function () {
      var f = $('#f-frequency').val();
      $('#f-time-wrap').toggle(f !== 'custom'); $('#f-weekday-wrap').toggle(f === 'weekly'); $('#f-monthday-wrap').toggle(f === 'monthly'); $('#f-cron-wrap').toggle(f === 'custom');
    },
    edit: function (id) {
      var s = id ? schedules.filter(function (x) { return x.id === id; })[0] : null;
      $('#sched-editor-title').text(s ? t('Edit schedule "%s"', s.name) : t('New schedule')); $('#sched-errors').text('');
      $('#f-name').val(s ? s.name : ''); $('#sched-editor').data('edit-id', s ? s.id : '');
      $('#f-enabled').prop('checked', s ? s.enabled : true);
      $('#f-ds-filter').val(''); sched.filterDs(); sched.setDs(s ? s.datasets : []); $('#f-recursive').prop('checked', s ? s.recursive : true);
      $('#f-frequency').val(s ? s.frequency : 'daily'); $('#f-time').val(s ? s.time : '03:00'); $('#f-weekday').val(s ? s.weekday : 0); $('#f-monthday').val(s ? s.monthday : 1); $('#f-cron').val(s ? s.cron : '');
      $('#f-docker').prop('checked', s ? s.docker_aware : false); $('#f-linked').text('').data('shown', false);
      sched.excludeUI();
      sched.setExcluded('f-exclude', s ? s.exclude_datasets : []);
      sched.excludeUI();   // again: the target lists are filtered by the snapshot exclusions just set
      sched.setExcluded('f-local-exclude', s ? s.local_target.exclude_datasets : []);
      sched.setExcluded('f-remote-exclude', s ? s.remote_target.exclude_datasets : []);
      $('#f-local-on').prop('checked', s ? s.local_target.enabled : false); $('#f-local-ds').val(s ? s.local_target.dataset : '');
      $('#f-remote-on').prop('checked', s ? s.remote_target.enabled : false);
      $('#f-remote-user').val(s ? s.remote_target.user : 'root'); $('#f-remote-host').val(s ? s.remote_target.host : ''); $('#f-remote-port').val(s ? s.remote_target.port : 22); $('#f-remote-ds').val(s ? s.remote_target.dataset : ''); $('#f-remote-result').text('');
      $('#f-local-parent-hint').hide(); $('#f-remote-parent-hint').hide();
      ['local', 'remote'].forEach(function (loc) {
        var t = s ? s[loc + '_target'] : null, d = loc === 'remote' ? 'weekly' : 'daily';
        $('#f-' + loc + '-own').prop('checked', t ? t.own_schedule : false);
        $('#f-' + loc + '-frequency').val(t ? t.frequency : d);
        $('#f-' + loc + '-time').val(t ? t.time : '04:00');
        $('#f-' + loc + '-weekday').val(t ? t.weekday : 0);
        $('#f-' + loc + '-monthday').val(t ? t.monthday : 1);
        $('#f-' + loc + '-cron').val(t ? t.cron : '');
        sched.sendUI(loc);
      });
      ['source', 'local', 'remote'].forEach(function (k) {
        var r = s ? s.retention[k] : { mode: 'gfs', days: 30, hourly: 0, daily: 7, weekly: 4, monthly: 3 };
        ['mode', 'days', 'hourly', 'daily', 'weekly', 'monthly'].forEach(function (f) { $('#f-ret-' + k + '-' + f).val(r[f] == null ? 0 : r[f]); });
        sched.retUI(k);
      });
      $('#f-excl').val(s ? s.exclude_props.join(',') : 'mountpoint,canmount,sharenfs,sharesmb'); $('#f-notify').prop('checked', s ? s.notify_success : true);
      sched.freqUI(); $('#sched-editor').show(); $('#prune-preview').hide();
      $('html,body').animate({ scrollTop: $('#sched-editor').offset().top - 80 }, 200);
    },
    collect: function () {
      var ret = {};
      ['source', 'local', 'remote'].forEach(function (k) { ret[k] = {}; ['mode', 'days', 'hourly', 'daily', 'weekly', 'monthly'].forEach(function (f) { ret[k][f] = $('#f-ret-' + k + '-' + f).val(); }); });
      return {
        id: $('#sched-editor').data('edit-id') || '', exclude_datasets: sched.excluded('f-exclude'),
        name: $('#f-name').val(), enabled: $('#f-enabled').is(':checked'), datasets: sched.selectedDs(), recursive: $('#f-recursive').is(':checked'),
        frequency: $('#f-frequency').val(), time: $('#f-time').val(), weekday: $('#f-weekday').val(), monthday: $('#f-monthday').val(), cron: $('#f-cron').val(),
        docker_aware: $('#f-docker').is(':checked'),
        local_target: $.extend({ enabled: $('#f-local-on').is(':checked'), dataset: $('#f-local-ds').val(), exclude_datasets: sched.excluded('f-local-exclude') }, sched.sendCfg('local')),
        remote_target: $.extend({ enabled: $('#f-remote-on').is(':checked'), user: $('#f-remote-user').val(), host: $('#f-remote-host').val(), port: $('#f-remote-port').val(), dataset: $('#f-remote-ds').val(), exclude_datasets: sched.excluded('f-remote-exclude') }, sched.sendCfg('remote')),
        retention: ret, exclude_props: $('#f-excl').val().split(','), notify_success: $('#f-notify').is(':checked')
      };
    },
    save: function () {
      // the id travels with the payload, so renaming is an ordinary save - no separate call
      post('schedule_save', { schedule: JSON.stringify(sched.collect()) }).done(function (r) {
        if (!r.ok) { $('#sched-errors').html(r.errors.map(esc).join('<br>')); return; }
        $('#sched-editor').hide(); toast(t('Schedule saved, cron updated.')); sched.load();
      }).fail(function (x) { var r = x.responseJSON || {}; $('#sched-errors').html((r.errors || [r.error || t('save failed: HTTP %s', x.status)]).map(esc).join('<br>')); });
    },
    nameOf: function (id) { var s = schedules.filter(function (x) { return x.id === id; })[0]; return s ? s.name : id; },
    del: function (id) {
      var name = sched.nameOf(id);
      confirm(t('Delete schedule "%s"?', name), t('Existing snapshots are NOT deleted; only the schedule, its cron entry and its status.'), function () {
        post('schedule_delete', { id: id }).done(function () { toast(t('Deleted.')); sched.load(); });
      }, t('Delete'));
    },
    run: function (id, dry) {
      var go = function () { post('run', { id: id, dry_run: dry }).done(function () { toast(dry ? t('Dry run started in background – see History & Logs.') : t('Run started in background – see History & Logs.')); setTimeout(sched.load, 3000); }); };
      if (dry) go(); else confirm(t('Run "%s" now?', sched.nameOf(id)), t('Linked containers will be stopped briefly if Docker awareness is enabled.'), go, t('Run now'));
    },
    showLinked: function () {
      // several requests can be in flight when exclusions are ticked quickly; only the newest one
      // may write the result, or a slow older response would overwrite a newer, correct state
      var seq = (sched._linkedSeq = (sched._linkedSeq || 0) + 1);
      var c = sched.collect();
      if (!c.datasets.length) { $('#f-linked').text(t('select datasets first')); return; }
      $('#f-linked').data('shown', true).text(t('scanning…'));
      // op=linked applies the same docker_linked() rule the job itself uses - deliberately not
      // reimplemented here, so the preview can't disagree with what actually gets stopped
      get('linked', { datasets: JSON.stringify(c.datasets), recursive: c.recursive ? 1 : 0, exclude_datasets: JSON.stringify(c.exclude_datasets || []) }).done(function (r) {
        if (seq !== sched._linkedSeq) return;
        var names = (r.containers || []).map(function (ct) { return ct.running ? ct.name : t('%s (stopped)', ct.name); });
        $('#f-linked').html(names.length ? esc(t('Linked: %s', names.join(', '))) : esc(t('No containers found on these datasets – check the Containers tab.')));
      }).fail(function () { if (seq === sched._linkedSeq) $('#f-linked').text(t('could not determine linked containers')); });
    },
    // spec passed to the target_parent_* ops: 'local' target uses the dataset directly,
    // 'remote' builds the ssh spec from whatever is currently typed (mirrors testRemote())
    parentTarget: function (loc) {
      if (loc === 'local') return { target: 'local', dataset: $('#f-local-ds').val().trim() };
      return { target: 'ssh://' + ($('#f-remote-user').val() || 'root') + '@' + $('#f-remote-host').val() + ':' + ($('#f-remote-port').val() || 22) + '/' + $('#f-remote-ds').val().trim(),
               dataset: $('#f-remote-ds').val().trim() };
    },
    checkParent: function (loc) {
      var tg = sched.parentTarget(loc), hint = $('#f-' + loc + '-parent-hint');
      if (!tg.dataset || (loc === 'remote' && !$('#f-remote-host').val())) { hint.hide(); return; }
      post('target_parent_status', tg).done(function (r) {
        if (!r.ok || r.exists) { hint.hide(); return; }
        hint.show().html(t('root <span class="shive-mono">%s</span> does not exist yet', esc(r.root)) + ' – <a onclick="Shive.sched.createParent(\'' + loc + '\')">' + esc(t('create it now')) + '</a>');
      }).fail(function () { hint.hide(); });   // e.g. remote unreachable - testRemote already covers that error
    },
    createParent: function (loc) {
      var tg = sched.parentTarget(loc), hint = $('#f-' + loc + '-parent-hint');
      hint.text(t('creating…'));
      post('target_parent_create', tg).done(function (r) {
        hint.removeClass('shive-err').text(t('created %s', r.root));
        setTimeout(function () { hint.hide(); }, 3000);
      }).fail(function (x) { hint.addClass('shive-err').text((x.responseJSON || {}).error || t('create failed')); });
    },
    testRemote: function () {
      var spec = 'ssh://' + ($('#f-remote-user').val() || 'root') + '@' + $('#f-remote-host').val() + ':' + ($('#f-remote-port').val() || 22) + '/' + $('#f-remote-ds').val();
      $('#f-remote-result').text(t('testing…'));
      post('test_remote', { spec: spec }).always(function (r, st, x) { r = (r && r.responseJSON) || r || {}; $('#f-remote-result').html((r.ok ? '<span class="shive-ok">' + esc(t('OK')) + '</span> ' : '<span class="shive-err">' + esc(t('FAILED')) + '</span> ') + esc(r.output || r.error || '')); });
    },
    prunePreview: function (id) {
      $('#prune-preview').show().html(esc(t('computing…')));
      get('prune_preview', { id: id }).done(function (r) {
        var h = '<h3>' + esc(t('Prune preview for "%s" (nothing is deleted)', sched.nameOf(id))) + '</h3>';
        var LOC = { source: N('source'), local: N('local target'), remote: N('remote target') };
        $.each(r.preview, function (key, p) {   // key: "<location>:<dataset>"
          var loc = key.split(':')[0], where = '<b>' + esc(t(LOC[loc] || loc)) + '</b> <span class="shive-mono">' + esc(key.substring(loc.length + 1)) + '</span>';
          if (!p) { h += '<p>' + where + ': ' + esc(t('unavailable')) + '</p>'; return; }
          var pol = /^age: keep (\d+) days$/.exec(p.policy_summary || ''), polText = pol ? t('age: keep %d days', pol[1]) : p.policy_summary;
          h += '<p>' + where + ' – ' + esc(t('%s: keep %d, destroy %d', polText, p.keep.length, p.destroy.length)) + '</p><ul class="shive-mono">';
          // retention.php reasons: "newest", "important", "within 30d", "daily 2026-11-26", joined with ", "
          var why = function (r) { return String(r || '').split(', ').map(function (x) {
            var m = /^(hourly|daily|weekly|monthly) (.+)$/.exec(x), w = /^within (\d+)d$/.exec(x);
            return m ? t(FREQ[m[1]]) + ' ' + m[2] : w ? t('within %sd', w[1]) : t({ newest: N('newest'), important: N('important') }[x] || x);
          }).join(', '); };
          p.keep.forEach(function (k) { h += '<li class="shive-ok">' + esc(t('keep %s', k)) + ' <span class="shive-hint">(' + esc(why(p.reasons[k])) + ')</span></li>'; });
          p.destroy.forEach(function (k) { h += '<li class="shive-err">' + esc(t('destroy %s', k)) + '</li>'; });
          h += '</ul>';
        });
        $('#prune-preview').html(h + actions(btn(t('Close'), '$(\'#prune-preview\').hide()')));
      });
    }
  };

  /* ------------------------------------------------------------ containers */
  // The start order is still stored as the per-container integer "order" in mappings.json (the
  // runner sorts by it, unordered = 0 starts first). The GUI just presents it as a list: position
  // i in the sequence is saved as (i+1)*step, the pool as "no order". Pointer events instead of
  // HTML5 drag&drop, because the latter does nothing on touch screens.
  var ctr = {
    data: null, ov: {}, dirty: false, drag: null,
    load: function (refresh, force) {
      if (refresh && ctr.dirty && !force) { confirm(t('Discard unsaved changes?'), t('The start order or dataset changes you made are lost when rescanning.'), function () { ctr.load(true, true); }, t('Discard and rescan')); return; }
      $('#ctr-msg').removeClass('shive-warn').text(refresh ? t('scanning…') : '');
      get('containers', { refresh: refresh ? 1 : 0 }).then(function (r) {
        get('mappings').then(function (m) {
          ctr.data = r; ctr.ov = m.mappings || {};
          ctr.renderMap(); ctr.renderOrder(); ctr.setDirty(false);
          $('#ctr-msg').text(t('scanned %s', new Date(r.updated * 1000).toLocaleTimeString()));
        });
      });
      if (!ctr._bound) {
        ctr._bound = true;
        $(window).on('beforeunload', function () { if (ctr.dirty) return t('Unsaved start order / dataset changes'); });
        $('#shive-containers').on('input change', '.ov-ds, .ov-ignore, .ov-wait', function () {
          if ($(this).hasClass('ov-ignore')) ctr.item(this.getAttribute('data-name')).toggleClass('is-ignored', this.checked);
          ctr.setDirty(true);
        }).on('pointerdown', '.shive-grip', ctr.dragStart)
          .on('keydown', '.shive-ctr-item', ctr.key);
      }
    },
    names: function () { return Object.keys(ctr.data.containers); },
    item: function (n) { return $('#ctr-seq, #ctr-pool').children('.shive-ctr-item').filter(function () { return this.getAttribute('data-name') === n; }); },
    icon: function (c) {
      var fb = '<span class="shive-ctr-icon shive-ctr-noicon"><i class="fa fa-cube"></i></span>';
      if (!c.icon) return fb;
      return '<img class="shive-ctr-icon" alt="" loading="lazy" src="' + API + '?op=icon&name=' + encodeURIComponent(c.name) + '&v=' + ctr.data.updated +
             '" onerror="this.outerHTML=\'' + fb.replace(/"/g, '&quot;') + '\'">';
    },
    state: function (c) {
      return c.missing ? '<span class="shive-pill is-err">' + esc(t('not found')) + '</span>' : '<span class="shive-pill is-' + (c.running ? 'ok' : 'off') + '">' + esc(c.running ? t('running') : t('stopped')) + '</span>';
    },
    renderMap: function () {
      var row = function (n) {
        var c = ctr.data.containers[n], o = ctr.ov[n] || {};
        return '<tr' + (c.override === 'ignore' ? ' class="shive-dim"' : '') + '><td><span class="shive-ctr-cell">' + ctr.icon(c) + '<span><b>' + esc(n) + '</b><br>' + ctr.state(c) + '</span></span></td>' +
          '<td class="shive-mono">' + (c.override === 'ignore' ? '<i>' + esc(t('ignored')) + '</i>' : c.datasets.map(esc).join('<br>') || '<span class="shive-err">' + esc(t('unresolved')) + '</span>') +
            (c.override === 'manual' ? '<br><span class="shive-hint">' + esc(t('(override)')) + '</span>' : '') + '</td>' +
          '<td class="shive-mono shive-hint">' + c.mounts.map(esc).join('<br>') + '</td>' +
          '<td><input type="text" class="ov-ds" data-name="' + esc(n) + '" value="' + esc((o.datasets || []).join(',')) + '" style="width:100%"></td>' +
          '<td><input type="checkbox" class="ov-ignore" data-name="' + esc(n) + '"' + (o.ignore ? ' checked' : '') + '></td></tr>';
      };
      // containers Docker does not know (removed, or not created yet) keep their overrides, but
      // they are not what one looks for here: collapsed below, still in the DOM so Save keeps them
      var names = ctr.names(), gone = names.filter(function (n) { return ctr.data.containers[n].missing; });
      $('#ctr-rows').html(names.filter(function (n) { return gone.indexOf(n) < 0; }).map(row).join('') || '<tr><td colspan="5" class="shive-hint">' + esc(t('no containers')) + '</td></tr>');
      $('#ctr-missing').html(gone.map(row).join(''));
      $('#ctr-missing-sum').text(gone.length === 1 ? t('1 container not found in Docker (removed, or not created yet) – its settings are kept') : t('%d containers not found in Docker (removed, or not created yet) – their settings are kept', gone.length));
      $('#ctr-missing-wrap').toggle(gone.length > 0);
    },
    itemHtml: function (c) {
      var o = ctr.ov[c.name] || {}, n = esc(c.name);
      var info = c.override === 'ignore' ? t('ignored – never stopped') : (c.datasets.length === 1 ? t('1 dataset') : c.datasets.length ? t('%d datasets', c.datasets.length) : t('no datasets'));
      return '<li class="shive-ctr-item' + (o.ignore ? ' is-ignored' : '') + '" data-name="' + n + '" tabindex="0">' +
        '<span class="shive-grip" title="' + esc(t('Drag to move')) + '"><i class="fa fa-bars"></i></span>' +
        '<span class="shive-pos"></span>' + ctr.icon(c) +
        '<span class="shive-ctr-name"><b>' + n + '</b><small>' + esc(info) + '</small></span>' + ctr.state(c) +
        '<label class="shive-wait" title="' + esc(t('Seconds to wait before the next container starts')) + '">' + esc(t('wait')) + ' <input type="number" class="ov-wait" data-name="' + n + '" min="0" max="600" value="' + (o.wait || 0) + '"> ' + esc(t('s')) + '</label>' +
        '<span class="shive-ctr-btns">' +
          '<button type="button" class="shive-ib in-seq" title="' + esc(t('Move up')) + '" onclick="Shive.ctr.move(this,-1)"><i class="fa fa-chevron-up"></i></button>' +
          '<button type="button" class="shive-ib in-seq" title="' + esc(t('Move down')) + '" onclick="Shive.ctr.move(this,1)"><i class="fa fa-chevron-down"></i></button>' +
          '<button type="button" class="shive-ib in-seq" title="' + esc(t('Remove from sequence')) + '" onclick="Shive.ctr.toPool(this)"><i class="fa fa-times"></i></button>' +
          '<button type="button" class="shive-ib in-pool" title="' + esc(t('Append to sequence')) + '" onclick="Shive.ctr.toSeq(this)"><i class="fa fa-plus"></i></button>' +
        '</span></li>';
    },
    renderOrder: function () {
      var all = ctr.names().map(function (n) { return ctr.data.containers[n]; }).filter(function (c) { return !c.missing; });
      var ord = function (c) { return (ctr.ov[c.name] || {}).order || 0; };
      // same sort the runner uses: by order, ties keep name order (discovery is name-sorted)
      var seq = all.filter(function (c) { return ord(c) > 0; }).sort(function (a, b) { return ord(a) - ord(b) || (a.name < b.name ? -1 : 1); });
      $('#ctr-seq').html(seq.map(ctr.itemHtml).join(''));
      $('#ctr-pool').html(all.filter(function (c) { return ord(c) === 0; }).map(ctr.itemHtml).join(''));
      ctr.renumber();
    },
    sortPool: function () {
      var p = $('#ctr-pool');
      p.children('.shive-ctr-item').sort(function (a, b) { return a.getAttribute('data-name') < b.getAttribute('data-name') ? -1 : 1; }).appendTo(p);
    },
    renumber: function () {
      var items = $('#ctr-seq').children('.shive-ctr-item');
      items.each(function (i) {
        $(this).find('.shive-pos').text(i + 1);
        $(this).find('.ov-wait').prop('disabled', i === items.length - 1)
          .attr('title', i === items.length - 1 ? t('skipped after the last container') : '');
      });
      $('#ctr-pool .ov-wait').prop('disabled', false).attr('title', '');
      ctr.emptyState();
    },
    emptyState: function () {
      $('#ctr-seq, #ctr-pool').each(function () { $(this).toggleClass('is-empty', !$(this).children('.shive-ctr-item:not(.shive-dragging), .shive-ctr-ph').length); });
    },
    setDirty: function (d) {
      ctr.dirty = d;
      if (d) $('#ctr-msg').addClass('shive-warn').text(t('unsaved changes'));
    },
    moved: function (li) { ctr.sortPool(); ctr.renumber(); ctr.setDirty(true); if (li) li.focus(); },
    move: function (btn, dir) {
      var li = $(btn).closest('.shive-ctr-item'), to = dir < 0 ? li.prev('.shive-ctr-item') : li.next('.shive-ctr-item');
      if (!to.length) return;
      if (dir < 0) li.insertBefore(to); else li.insertAfter(to);
      ctr.moved(li[0]);
    },
    toPool: function (btn) { var li = $(btn).closest('.shive-ctr-item').appendTo('#ctr-pool'); ctr.moved(li[0]); },
    toSeq: function (btn) { var li = $(btn).closest('.shive-ctr-item').appendTo('#ctr-seq'); ctr.moved(li[0]); },
    key: function (e) {
      if (e.target !== this || !e.altKey || (e.key !== 'ArrowUp' && e.key !== 'ArrowDown')) return;
      e.preventDefault();
      if ($(this).parent().is('#ctr-pool')) { if (e.key === 'ArrowUp') ctr.toSeq(this); return; }
      ctr.move(this, e.key === 'ArrowUp' ? -1 : 1);
    },
    dragStart: function (e) {
      if (e.pointerType === 'mouse' && e.button !== 0) return;
      var li = $(this).closest('.shive-ctr-item')[0], r = li.getBoundingClientRect();
      e.preventDefault();
      var ph = document.createElement('li'); ph.className = 'shive-ctr-ph'; ph.style.height = r.height + 'px';
      li.parentNode.insertBefore(ph, li);
      ctr.drag = { li: li, ph: ph, from: li.parentNode, idx: $(li).index(), dx: e.clientX - r.left, dy: e.clientY - r.top, x: e.clientX, y: e.clientY };
      $(li).addClass('shive-dragging').css({ width: r.width, left: r.left, top: r.top });
      $('body').addClass('shive-noselect');
      $(document).on('pointermove.shivedrag', ctr.dragMove).on('pointerup.shivedrag pointercancel.shivedrag', ctr.dragEnd);
      // keep scrolling while the pointer rests near the window edge (long lists on small screens)
      ctr.drag.timer = setInterval(function () {
        var d = ctr.drag, edge = 60, v = d.y < edge ? d.y - edge : (d.y > window.innerHeight - edge ? d.y - window.innerHeight + edge : 0);
        if (v) { window.scrollBy(0, v / 3); ctr.place(); }
      }, 16);
      ctr.emptyState();
    },
    dragMove: function (e) {
      var d = ctr.drag; d.x = e.clientX; d.y = e.clientY;
      d.li.style.left = (d.x - d.dx) + 'px'; d.li.style.top = (d.y - d.dy) + 'px';
      ctr.place();
    },
    place: function () {
      var d = ctr.drag, x = d.x, y = d.y, seq = $('#ctr-seq')[0], pool = $('#ctr-pool')[0];
      var hit = function (el, pad) { var r = el.getBoundingClientRect(); return x >= r.left - pad && x <= r.right + pad && y >= r.top - pad && y <= r.bottom + pad; };
      var list = hit(pool, 12) ? pool : hit(seq, 48) ? seq : d.ph.parentNode;
      var kids = $(list).children('.shive-ctr-item').not(d.li).get(), before = null;
      if (list === seq) for (var i = 0; i < kids.length; i++) { var r = kids[i].getBoundingClientRect(); if (y < r.top + r.height / 2) { before = kids[i]; break; } }
      // the pool is always alphabetical, so where in it the item lands doesn't matter
      if (before) { if (d.ph.nextSibling !== before) list.insertBefore(d.ph, before); }
      else if (d.ph.parentNode !== list || $(d.ph).nextAll('.shive-ctr-item').not(d.li).length) list.appendChild(d.ph);
      ctr.emptyState();
    },
    dragEnd: function () {
      var d = ctr.drag; if (!d) return;
      clearInterval(d.timer); $(document).off('.shivedrag'); $('body').removeClass('shive-noselect');
      d.ph.parentNode.insertBefore(d.li, d.ph); $(d.ph).remove();
      $(d.li).removeClass('shive-dragging').css({ width: '', left: '', top: '' });
      ctr.drag = null;
      if (d.li.parentNode !== d.from || $(d.li).index() !== d.idx) ctr.moved(d.li); else ctr.renumber();
    },
    save: function () {
      var m = {}, set = function (n, k, v) { if (v && !(Array.isArray(v) && !v.length)) { m[n] = m[n] || {}; m[n][k] = v; } };
      $('.ov-ds').each(function () { set(this.getAttribute('data-name'), 'datasets', $(this).val().split(',').map($.trim).filter(Boolean)); });
      $('.ov-ignore:checked').each(function () { set(this.getAttribute('data-name'), 'ignore', true); });
      var seq = $('#ctr-seq').children('.shive-ctr-item'), step = seq.length * 10 <= 999 ? 10 : 1, shown = {};
      // gaps of 10 keep mappings.json readable and hand-editable ("put x between 20 and 30")
      seq.each(function (i) { set(this.getAttribute('data-name'), 'order', (i + 1) * step); });
      $('#ctr-seq, #ctr-pool').children('.shive-ctr-item').each(function () {
        var n = this.getAttribute('data-name'); shown[n] = true;
        set(n, 'wait', parseInt($(this).find('.ov-wait').val(), 10) || 0);
      });
      // a container that is gone right now (not in either list) keeps the position it had
      $.each(ctr.ov, function (n, o) { if (!shown[n]) { set(n, 'order', o.order || 0); set(n, 'wait', o.wait || 0); } });
      post('mappings_save', { mappings: JSON.stringify(m) }).done(function () { ctr.dirty = false; toast(t('Containers saved.')); ctr.load(true); })
        .fail(function (x) { toast((x.responseJSON || {}).error || t('save failed'), false); });
    }
  };

  /* ------------------------------------------------------------ browser / restore */
  var br = {
    cur: { target: 'local', dataset: '', snapshot: '', root: '', rel: '', staged: null, remote: false },
    init: function () {
      loadInventory().then(function () {
        get('schedules').then(function (r) {
          schedules = r.schedules;   // fillDs() needs these to derive <root>/<basename> targets
          var opts = '<option value="local">' + esc(t('this server')) + '</option>';
          r.schedules.forEach(function (s) { if (s.remote_target.enabled) opts += '<option value="' + esc(s.remote_target.spec) + '">' + esc(s.remote_target.host) + ' (' + esc(s.name) + ')</option>'; });
          $('#b-target').html(opts).on('change', br.fillDs); br.fillDs();
        });
      });
    },
    fillDs: function () {
      var t = $('#b-target').val();
      if (t === 'local') { $('#b-dataset').html(datasets.map(function (d) { return '<option value="' + esc(d.name) + '">' + esc(d.name) + '</option>'; }).join('')); return; }
      // Remote: the spec's path is the backup ROOT - snapshots live in <root>/<basename> per
      // source dataset, so offer those, not the (always empty) root itself.
      var root = t.replace(/^ssh:\/\/[^\/]+\//, ''), opts = [];
      schedules.forEach(function (s) {
        if (!s.remote_target.enabled || s.remote_target.spec !== t) return;
        s.datasets.forEach(function (ds) { opts.push(root + '/' + ds.split('/').pop()); });
      });
      opts = opts.filter(function (v, i, a) { return a.indexOf(v) === i; });
      if (!opts.length) opts = [root];   // fall back to the root (e.g. schedule list not loaded)
      $('#b-dataset').html(opts.map(function (d) { return '<option value="' + esc(d) + '">' + esc(d) + '</option>'; }).join(''));
    },
    snaps: function () {
      br.cur.target = $('#b-target').val(); br.cur.dataset = $('#b-dataset').val();
      $('#b-rows').html('<tr><td colspan="7" class="shive-hint">' + esc(t('loading…')) + '</td></tr>');
      get('snapshots', { target: br.cur.target, dataset: br.cur.dataset, all: $('#b-all').is(':checked') ? 1 : 0 }).done(function (r) {
        if (!r.snapshots.length) { $('#b-rows').html('<tr><td colspan="7" class="shive-hint">' + esc(t('no snapshots')) + '</td></tr>'); return; }
        var isLocal = br.cur.target === 'local';
        $('#b-rows').html(r.snapshots.map(function (s) {
          var q = "'" + esc(s.full) + "'";
          return '<tr><td><button class="shive-star' + (s.important ? ' on' : '') + '" title="' +
              esc(s.important ? t('Important – excluded from pruning. Click to unmark.') : t('Mark as important (never pruned)')) +
              '" onclick="Shive.br.star(' + q + ',' + (s.important ? 1 : 0) + ')">' + (s.important ? '★' : '☆') + '</button></td>' +
            '<td class="shive-mono">' + esc(s.name) + '</td><td>' + esc(br.schedLabel(s.schedule)) + '</td><td>' + fmtTs(s.creation) + '</td><td>' + bytes(s.used) + '</td><td>' + bytes(s.referenced) + '</td>' +
            '<td class="shive-nowrap">' + ico('folder-open', t('Browse the files'), 'Shive.br.open(' + q + ')') + menu([
              isLocal ? [t('Restore the whole dataset…'), 'Shive.br.restoreDataset(' + q + ')'] : null,
              [t('Receive as a new dataset…'), 'Shive.br.dr(' + q + ')'], [t('Delete…'), 'Shive.br.del(' + q + ')']]) + '</td></tr>';
        }).join(''));
      }).fail(function (x) { $('#b-rows').html('<tr><td colspan="7" class="shive-err">' + esc(errOf(x)) + '</td></tr>'); });
    },
    // a schedule name is free text and never goes through t(); only Shive's own labels do
    schedLabel: function (n) { return !n ? '–' : n === 'pre-restore' ? t('pre-restore') : n.replace(/ \(deleted\)$/, ' ' + t('(deleted)')); },
    out: function (text) { $('#b-out').show(); $('#b-out-pre').text(text); },
    star: function (full, isOn) {
      post('snapshot_flag', { snapshot: full, target: br.cur.target, unset: isOn ? 1 : 0, recursive: 1 })
        .done(function () { br.snaps(); })
        .fail(function (x) { toast((x.responseJSON || {}).error || t('could not change the flag'), false); });
    },
    del: function (full) {
      dialog({ title: t('Delete snapshot'), body: '<p class="shive-mono">' + esc(full) + '</p>' + choice('dl-rec', [
          ['1', t('<b>This snapshot and the snapshot of the same name on every child dataset</b><br><span class="shive-hint">recommended for recursive schedules</span>'), true],
          ['0', t('<b>Only this one dataset</b><br><span class="shive-hint">copies on child datasets are swept by the next retention run</span>')]]) +
          '<p class="shive-err">' + esc(t('The snapshot is destroyed permanently. This cannot be undone.')) + '</p>',
        buttons: [{ label: t('Delete permanently'), icon: 'trash', cls: 'danger', fn: function (w) {
          var rec = w.find('input[name=dl-rec]:checked').val();
          post('snapshot_delete', { snapshot: full, target: br.cur.target, recursive: rec, confirm: 1 })
            .done(function () { toast(t('Snapshot deleted.')); br.snaps(); })
            .fail(function (x) { var r = x.responseJSON || {}; br.out(r.output || r.error || t('delete failed')); toast(t('Delete failed – see output.'), false); });
        } }] });
    },
    open: function (full) {
      br.closeTree();
      post('stage', { snapshot: full, target: br.cur.target }).done(function (r) {
        if (!r.ok) { toast(r.error, false); return; }
        br.cur.snapshot = full; br.cur.root = r.path; br.cur.rel = ''; br.cur.staged = r.staged_id; br.cur.remote = r.remote;
        $('#b-tree-title').text(r.staged_id ? t('%s (read-only clone, auto-cleanup)', full) : full); $('#b-tree').show(); br.list();
      }).fail(function (x) { toast((x.responseJSON || {}).error || t('stage failed'), false); });
    },
    closeTree: function () { if (br.cur.staged) post('unstage', { id: br.cur.staged }); br.cur.staged = null; $('#b-tree').hide(); },
    // File and folder names come from the snapshot - anybody with write access to a share chooses
    // them. They never go into an onclick attribute: handlers get an index into br.cur.paths.
    list: function () {
      var paths = br.cur.paths = [''], at = function (rel) { paths.push(rel); return paths.length - 1; };
      var crumbs = '<a onclick="Shive.br.cd(0)">/</a>', acc = '';
      br.cur.rel.split('/').filter(Boolean).forEach(function (p) { acc += '/' + p; crumbs += ' / <a onclick="Shive.br.cd(' + at(acc) + ')">' + esc(p) + '</a>'; });
      $('#b-crumbs').html(crumbs);
      get('browse', { path: br.cur.root + br.cur.rel, target: br.cur.target }).done(function (r) {
        $('#b-tree-rows').html(r.entries.map(function (e) {
          var i = at(br.cur.rel + '/' + e.name);
          if (e.child_dataset) return '<tr><td><i class="fa fa-cube shive-dim"></i> ' + esc(e.name) + ' <span class="shive-hint">' + t('child dataset <span class="shive-mono">%s</span> – its data is in its own snapshots, not in this one', esc(e.child_dataset)) + '</span></td><td></td><td></td>' +
            '<td>' + btn(t('Open its snapshots'), 'Shive.br.jump(' + at(e.child_dataset) + ')', 'external-link') + '</td></tr>';
          return '<tr><td>' + (e.dir ? '<a onclick="Shive.br.cd(' + i + ')"><i class="fa fa-folder"></i> ' + esc(e.name) + '</a>' : '<i class="fa fa-file-o shive-dim"></i> ' + esc(e.name)) + '</td><td>' + (e.dir ? '' : bytes(e.size)) + '</td><td>' + fmtTs(e.mtime) + '</td>' +
            '<td>' + ico('undo', t('Restore…'), 'Shive.br.restoreAt(' + i + ')') + '</td></tr>';
        }).join('') || '<tr><td colspan="4" class="shive-hint">' + esc(t('empty')) + '</td></tr>');
      }).fail(function (x) { toast((x.responseJSON || {}).error || t('browse failed'), false); });
    },
    cd: function (i) { br.cur.rel = br.cur.paths[i] || ''; br.list(); },
    restoreAt: function (i) { br.restoreDialog(br.cur.paths[i] || ''); },
    restoreHere: function () { br.restoreDialog(br.cur.rel); },
    jump: function (j) { var ds = br.cur.paths[j]; br.closeTree(); $('#b-target').val('local'); br.fillDs(); $('#b-dataset').val(ds); br.snaps(); },
    liveDest: function (rel) {
      var d = datasets.filter(function (x) { return x.name === br.cur.snapshot.split('@')[0]; })[0];
      return (d && d.mountpoint !== 'none' ? d.mountpoint : '/mnt/user/…') + rel;
    },
    // The three restore dialogs ask everything at once, with labelled choices. What gets executed is
    // unchanged: the same ops with the same parameters as before (mode/method/recursive, confirm=1).
    restoreDialog: function (rel) {
      var snap = br.cur.snapshot;
      var run = function (w, dry) {
        var dest = $.trim(w.find('#rd-dest').val()), mode = w.find('input[name=rd-mode]:checked').val();
        if (!dest) { toast(t('Enter a destination path'), false); return false; }
        if (!dry && mode === 'overwrite' && !w.find('#rd-ok').is(':checked')) { toast(t('Tick the box to confirm overwriting %s', dest), false); return false; }
        br.out(dry ? t('dry run…') : t('restoring…'));
        post('restore_file', { snapshot: snap, target: br.cur.target, path: rel, dest: dest, mode: mode, confirm: 1, dry_run: dry ? 1 : 0 })
          .done(function (r) { br.out(r.output); toast(r.ok ? (dry ? t('Restore dry run finished.') : t('Restore finished.')) : t('Restore failed – see output.'), r.ok); })
          .fail(function (x) { br.out((x.responseJSON || {}).output || errOf(x)); toast(t('Restore failed – see output.'), false); });
      };
      dialog({ title: t('Restore files'), body: form([
          row(t('From'), '<span class="shive-mono">' + esc(snap) + '</span>'),
          row(t('Path'), '<span class="shive-mono">' + esc(rel || '/') + '</span>'),
          row(t('Destination'), '<input type="text" id="rd-dest" value="' + esc(br.liveDest(rel)) + '" style="width:100%">', t('a path on this server')),
          row(t('How'), choice('rd-mode', [
            ['copy', t('<b>As a copy next to it</b><br><span class="shive-hint">written to &lt;destination&gt;.shive-restore-&lt;timestamp&gt; – nothing is overwritten</span>'), true],
            ['overwrite', t('<b>Overwrite the destination in place</b><br><span class="shive-hint">files there are replaced by the snapshot version (rsync -a; permissions, ownership and timestamps kept)</span>')]]) +
            '<label class="shive-check" id="rd-ok-wrap"><input type="checkbox" id="rd-ok"> ' + esc(t('replace the files in the destination')) + '</label>')]),
        buttons: [{ label: t('Dry run'), icon: 'flask', fn: function (w) { return run(w, true); } },
                  { label: t('Restore'), icon: 'undo', fn: function (w) { return run(w, false); } }],
        change: function (w) {
          var ow = w.find('input[name=rd-mode]:checked').val() === 'overwrite';
          w.find('#rd-ok-wrap').toggle(ow);
          w.find('[data-b=1]').toggleClass('danger', ow).html('<i class="fa fa-undo"></i> ' + esc(ow ? t('Overwrite now') : t('Restore as copy')));
        } });
    },
    restoreDataset: function (full) {
      var run = function (w, dry) {
        var method = w.find('input[name=rs-method]:checked').val();
        if (!dry && w.find('#rs-typed').val() !== 'RESTORE') { toast(t('Type RESTORE to confirm'), false); return false; }
        br.out(dry ? t('dry run…') : t('running – this can take a while…'));
        post('restore_dataset', { snapshot: full, method: method, confirm: 1, dry_run: dry ? 1 : 0 })
          .done(function (r) { br.out(r.output); toast(r.ok ? (dry ? t('Dry run finished.') : t('Dataset restored.')) : t('Restore failed – see output.'), r.ok); })
          .fail(function (x) { br.out((x.responseJSON || {}).output || errOf(x)); toast(t('Restore failed – see output.'), false); });
      };
      dialog({ title: t('Restore the whole dataset'), body: '<p class="shive-mono">' + esc(full) + '</p>' + choice('rs-method', [
          ['rsync', t('<b>Copy back</b> <span class="shive-hint">(rsync --delete from the snapshot into the live dataset)</span><br><span class="shive-hint">a pre-restore snapshot is taken first, so this can be undone; all snapshots are kept</span>'), true],
          ['rollback', t('<b>Rollback</b> <span class="shive-hint">(zfs rollback -r, instant)</span><br><span class="shive-err">no undo: every newer snapshot and bookmark is destroyed, and replication of this dataset may need a reset</span>')]]) +
          '<p>' + esc(t('Linked containers are stopped before and started again after the restore.')) + '</p>' +
          form([row(t('Type RESTORE'), '<input type="text" id="rs-typed" autocomplete="off" style="width:10rem">', t('to confirm'))]),
        buttons: [{ label: t('Dry run'), icon: 'flask', fn: function (w) { return run(w, true); } },
                  { label: t('Restore dataset'), icon: 'undo', cls: 'danger', fn: function (w) { return run(w, false); } }] });
    },
    dr: function (full) {
      dialog({ title: t('Receive as a new dataset'), body: '<p class="shive-mono">' + esc(full) + '</p>' + form([
          row(t('New local dataset'), '<input type="text" id="dr-to" placeholder="' + esc(t('e.g. pool/appdata-restored')) + '" style="width:100%">', t('must not exist yet')),
          row(t('Include'), choice('dr-rec', [['1', t('this dataset <b>and its child datasets</b> <span class="shive-hint">(zfs send -R)</span>'), true], ['0', esc(t('only this dataset'))]]))]) +
          '<p class="shive-hint">' + esc(t('The live dataset is not touched. Swap afterwards with zfs rename.')) + '</p>',
        buttons: [{ label: t('Receive'), icon: 'download', fn: function (w) {
          var to = $.trim(w.find('#dr-to').val());
          if (!to) { toast(t('Enter the name of the new dataset'), false); return false; }
          br.out(t('receiving…'));
          post('restore_dr', { target: br.cur.target, snapshot: full, to: to, recursive: w.find('input[name=dr-rec]:checked').val(), confirm: 1 })
            .done(function (r) { br.out(r.output); toast(r.ok ? t('Received.') : t('Failed – see output.'), r.ok); })
            .fail(function (x) { br.out((x.responseJSON || {}).output || errOf(x)); toast(t('Failed – see output.'), false); });
        } }] });
    }
  };

  /* ------------------------------------------------------------ logs / history */
  var log = {
    init: function () {
      get('history').done(function (r) {
        var h = '';
        $.each(r.history, function (id, x) {
          var l = x.last, stt = x.running ? 'running' : (l ? l.status : 'never');
          var cls = stt === 'running' ? 'run' : (stt === 'failed' || stt === 'crashed') ? 'bad' : stt === 'warning' ? 'warn' : stt === 'never' ? 'off' : '';
          var tr = function (k, v) { return '<div class="shive-tile-row"><span class="shive-hint">' + esc(k) + '</span><span>' + v + '</span></div>'; };
          h += '<div class="shive-tile' + (cls ? ' is-' + cls : '') + '"><div class="shive-tile-head"><span><b>' + esc(x.name || id) + '</b> <span class="shive-mono shive-hint">#' + esc(id) + '</span></span>' +
            (stt === 'never' ? '<span class="shive-badge idle">' + esc(t('never run')) + '</span>' : badge(stt)) + '</div>';
          if (x.running) h += tr(t('Now'), esc(phaseLabel(x.running.phase))) + '<div data-shive-prog="sched:' + esc(id) + '"></div>';
          if (l) {
            h += tr(t('Finished'), esc(fmtIso(l.finished))) + tr(t('Snapshot'), '<span class="shive-mono">' + esc(l.snapshot || '–') + '</span>');
            $.each(l.sends || {}, function (k, v) { h += tr(t({ local: N('Local copy'), remote: N('Remote copy') }[k] || k), esc(t(v.status)) + (v.finished ? ' <span class="shive-hint">' + esc(fmtIso(v.finished)) + '</span>' : v.reason ? ' <span class="shive-hint">(' + esc(v.reason) + ')</span>' : '')); });
            if (l.containers && l.containers.length) h += '<details class="shive-more"><summary>' + esc(l.containers.length === 1 ? t('1 container stopped and started') : t('%d containers stopped and started', l.containers.length)) + '</summary><span class="shive-hint">' + l.containers.map(esc).join(', ') + '</span></details>';
            var probs = (l.resume_failed && l.resume_failed.length ? ['<span class="shive-err">' + esc(t('STILL DOWN: %s', l.resume_failed.join(', '))) + '</span>'] : [])
              .concat((l.errors || []).map(function (e) { return '<span class="shive-err">' + esc(e) + '</span>'; }))
              .concat((l.warnings || []).map(function (e) { return esc(e); }));
            if (probs.length) h += '<div class="shive-tile-warn">' + probs.join('<br>') + '</div>';
          } else if (!x.running) h += '<p class="shive-hint">' + esc(t('never ran')) + '</p>';
          h += '</div>';
        });
        $('#log-history').html(h || '<p class="shive-hint">' + esc(t('No runs yet.')) + '</p>');
        prog.fill();
      });
      get('logs').done(function (r) {
        $('#log-select').html(r.logs.map(function (l) { return '<option value="' + esc(l.schedule) + '|' + esc(l.file) + '">' + esc(l.label || l.schedule) + ' – ' + esc(l.file) + ' (' + bytes(l.size) + ')</option>'; }).join('') || '<option>' + esc(t('no logs')) + '</option>');
      });
    },
    view: function () {
      var v = ($('#log-select').val() || '').split('|');
      get('log', { schedule: v[0], file: v[1] }).done(function (r) { $('#log-content').text(r.content).show(); }).fail(function () { $('#log-content').text(t('not found')).show(); });
    }
  };

  /* ------------------------------------------------------------ settings */
  var cfg = {
    keys: ['LOG_DIR', 'NOTIFY_ON_SUCCESS', 'DOCKER_STOP_TIMEOUT', 'SSH_KEY', 'SSH_OPTS', 'CATCHUP_ON_START', 'RESTORE_CLONE_TTL', 'PRERESTORE_KEEP'],
    load: function () { get('config').done(function (r) { cfg.keys.forEach(function (k) { $('#c-' + k).val(r.config[k]); }); }); },
    save: function () {
      var c = {}; cfg.keys.forEach(function (k) { c[k] = $('#c-' + k).val(); });
      $('#cfg-msg').removeClass('shive-err').text(t('saving…'));
      post('config_save', { config: JSON.stringify(c) })
        .done(function () { $('#cfg-msg').removeClass('shive-err').text(t('saved %s', new Date().toLocaleTimeString())); })
        .fail(function (x) { $('#cfg-msg').addClass('shive-err').text(t('save failed: %s', (x.responseJSON || {}).error || ('HTTP ' + x.status))); });
    }
  };

  // shared with js/shive-rdx.js (the RDX and Keyring tabs), so the helpers exist once
  var util = { esc: esc, t: t, N: N, get: get, post: post, toast: toast, confirm: confirm, fmtTs: fmtTs, bytes: bytes, badge: badge, ago: ago, phaseLabel: phaseLabel, rdxPhase: rdxPhase, dur: dur,
               btn: btn, ico: ico, menu: menu, menuToggle: menuToggle, row: row, form: form, actions: actions, choice: choice, dialog: dialog, errOf: errOf };
  return { sched: sched, ctr: ctr, br: br, log: log, cfg: cfg, util: util, prog: prog };
})();
