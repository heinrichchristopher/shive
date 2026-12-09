/* shive – RDX and Keyring tabs. Uses Shive.util from shive.js (loaded by head.php).
   Free text (labels, share names, directories) never goes into an onclick attribute: handlers get
   an index into the last overview or a 6-hex id, and every value shown passes through esc().
   Layout primitives (btn, ico, menu, form …) come from Shive.util, shared with every other tab.
   Text: every visible string goes through t() (include/lang/de_DE.json). t() returns plain text;
   a format that contains HTML gets escaped arguments, any other result is escaped as a whole. */
var ShiveRDX = (function () {
  var U = Shive.util, esc = U.esc, get = U.get, post = U.post, toast = U.toast, ago = U.ago, t = U.t, N = U.N;
  var btn = U.btn, ico = U.ico, menu = U.menu, row = U.row, form = U.form, actions = U.actions;
  var M = null;                       // last 'rdx' overview
  var dirs = [], assignShare = null;
  var BAD = ['brake', 'nospace', 'error', 'interrupted'];

  /* ---------------------------------------------------------------- helpers */
  var err = U.errOf;
  /* A refused passphrase (HTTP 409 from the keys/init scripts) is a typing error, not a failure: say so in
     the dialog itself, keep it open and give the button back so the person can type it again. */
  function passFail(panel, ok, label, input, x) {
    if (!x || x.status !== 409) { $(panel).empty(); toast(err(x), false); return; }
    $(panel).find('.pass-err').remove();
    $(panel).find('.shive-panel').append('<p class="shive-err pass-err"><i class="fa fa-exclamation-triangle"></i> ' + esc(t('Wrong passphrase - please check what you typed')) + '</p>');
    $(ok).removeClass('busy').text(label); $(input).val('').focus();
  }
  function day(d) { return d ? new Date(d * 1000).toLocaleDateString() : '–'; }
  var LV = { green: 'ok', yellow: 'warn', red: 'err' };
  function light(l, title) { return '<span class="shive-light shive-light-' + (LV[l] || 'off') + '" title="' + esc(title || l) + '"></span>'; }
  // N() marks a string for the catalog that is translated later, where it is shown
  var STATUS = { ok: N('ok'), brake: N('brake'), nospace: N('no space'), error: N('error'), interrupted: N('interrupted'), running: N('running'), new: N('new'), skipped: N('skipped'), unknown: N('unknown'), retired: N('retired'), 'array-stopped': N('array stopped'), warning: N('warning') };
  var KS = { green: N('ok'), yellow: N('warning'), red: N('blocked') };
  var KS_LONG = { green: N('all checks passed'), yellow: N('backups run, with a warning'), red: N('no backups until this is fixed') };
  var HANDOVER = { copying: N('copying'), released: N('released') };
  function phase(p) { return U.rdxPhase(p); }
  function status(s) { return '<span class="shive-badge ' + esc(s) + '">' + esc(t(STATUS[s] || s)) + '</span>'; }
  function cartById(id) { return (M.cartridges || []).filter(function (c) { return c.id === id; })[0]; }
  function label(id) { var c = cartById(id); return c ? c.label : id; }
  function active() { return (M.cartridges || []).filter(function (c) { return c.state === 'active'; }); }
  function b64(s) { return btoa(unescape(encodeURIComponent(s))); }
  function unb64(s) { return decodeURIComponent(escape(atob(s))); }
  function load() { return get('rdx').then(function (r) { M = r; return r; }); }
  function busy(sel, text) { $(sel).html('<p><i class="fa fa-spinner fa-spin"></i> ' + esc(text) + '</p>').show(); }
  function done(msg) { toast(msg); refresh(); }
  function refresh() { return load().then(function () { if ($('#shive-rdx').length) rdx.render(); if ($('#shive-keyring').length) kr.render(); }); }
  function postThen(op, data, msg, after) { return post(op, data).done(function (r) { if (after) after(r); else done(msg); }).fail(function (x) { toast(err(x), false); }); }
  function close(sel) { $(sel).hide().empty(); }

  /* ================================================================ RDX tab */
  var rdx = {
    init: function () { refresh(); Shive.prog.watch(function () { if ($('#shive-rdx').is(':visible') && !$('#rdx-wizard:visible, #rdx-share-form:visible, #rdx-assign:visible').length) refresh(); }); setInterval(function () { if ($('#shive-rdx').is(':visible') && !$('#rdx-wizard:visible, #rdx-share-form:visible, #rdx-assign:visible, .shive-menu.open, #rdx-settings[open]').length) refresh(); }, 15000); },
    render: function () {
      var ks = M.keystore, run = M.running, sh = (M.cartridges || []).filter(function (c) { return c.wipe === 'running'; })[0];
      var chip = function (cls, k, v, js) { return '<span class="shive-chip is-' + cls + '"' + (js ? ' onclick="' + js + '" title="' + esc(t('click to change')) + '"' : '') + '><span class="shive-chip-k">' + esc(k) + '</span> ' + v + '</span>'; };
      var h = '<div class="shive-chips">' +
        chip(M.enabled ? 'ok' : 'off', t('Automatic backup'), esc(M.enabled ? t('enabled') : t('disabled')), 'ShiveRDX.rdx.enable(' + (M.enabled ? 0 : 1) + ')') +
        chip(M.dock.connected ? 'ok' : (M.dock.byid ? 'err' : 'off'), t('Dock'), esc(M.dock.byid ? (M.dock.connected ? t('connected') : t('not connected')) : t('not registered'))) +
        chip(LV[ks.level] || 'off', t('Key store'), light(ks.level) + ' ' + esc(ks.path ? t(KS[ks.level]) : t('not set up'))) +
        chip(run || sh ? 'run' : 'off', t('Now'), run ? esc(label(run.cartridge) + ': ' + phase(run.phase)) : sh ? esc(sh.label + ': ' + phase('shred')) : esc(t('idle'))) + '</div>' +
        '<div class="shive-chips-act">' + ico('refresh', t('Refresh'), 'ShiveRDX.rdx.refresh()') + btn(t('Start backup'), 'ShiveRDX.rdx.run()', 'play') + btn(t('Cancel and eject'), 'ShiveRDX.rdx.eject()', 'eject') + '</div>';
      $('#rdx-bar').html(h);
      rdx.renderSetup(); rdx.renderAttention(); rdx.renderCarts(); rdx.renderRetired(); shares.render(); settings.render();
    },
    refresh: function () { refresh(); },
    renderSetup: function () {
      var steps = [];
      if (!M.dock.byid) steps.push('<li>' + esc(t('Register the RDX dock')) + ' ' + btn(t('Find USB disks'), 'ShiveRDX.rdx.dockList()', 'search') + '<div id="rdx-docks"></div></li>');
      if (!M.keystore.path) steps.push('<li>' + t('Set up the key store in the <b>Keyring</b> tab.') + '</li>');
      if (!(M.profiles || []).length) steps.push('<li>' + t('Create a passphrase profile in the <b>Keyring</b> tab.') + '</li>');
      if (!steps.length && !active().length) steps.push('<li>' + t('Insert a blank cartridge and choose <b>Set up a cartridge</b>.') + '</li>');
      var probs = (M.errors || []).length ? '<p class="shive-err"><i class="fa fa-exclamation-triangle"></i> ' + esc(t('Configuration problems: %s', M.errors.join('; '))) + '</p>' : '';
      var init = M.init && M.init.phase === 'FAILED' ? '<p class="shive-err">' + esc(t('The last setup of %s failed in %s - everything was rolled back.', M.init.label, M.init.failed_in)) + '</p>' : '';
      $('#rdx-setup').html((steps.length ? '<div class="shive-panel"><h3>' + esc(t('Getting started')) + '</h3><ol>' + steps.join('') + '</ol></div>' : '') + probs + init);
    },
    dockList: function () {
      busy('#rdx-docks', t('looking…'));
      get('rdx_dock_list').done(function (r) {
        var d = (r.devices || []).filter(function (x) { return !x.boot_device; }); rdx._docks = d;
        $('#rdx-docks').html(d.length ? '<table class="shive-table shive-compact">' + d.map(function (x, i) {
          return '<tr><td class="shive-mono">' + esc(x.byid) + '</td><td>' + esc(x.vendor + ' ' + x.model) + '</td><td>' + (x.size ? U.bytes(x.size) : esc(t('no medium'))) + '</td><td>' + btn(t('This is the dock'), 'ShiveRDX.rdx.register(' + i + ')') + '</td></tr>';
        }).join('') + '</table>' : '<p class="shive-hint">' + esc(t('No USB disk found (the Unraid flash drive is never offered).')) + '</p>');
      }).fail(function (x) { $('#rdx-docks').html('<p class="shive-err">' + esc(err(x)) + '</p>'); });
    },
    register: function (i) { var d = rdx._docks[i]; U.confirm(t('Register this dock?'), d.byid + '\n\n' + t('Shive will only ever touch this device.'), function () { postThen('rdx_dock_register', { byid: d.byid }, t('Dock registered')); }, t('Register')); },
    enable: function (on) {
      U.confirm(on ? t('Turn automatic backup on?') : t('Turn automatic backup off?'), on ? t('Inserting a cartridge into the dock then starts its backup.') : t('Inserting a cartridge no longer starts anything; you can still start a backup here.'), function () {
        postThen('rdx_enable', { value: on ? 'yes' : 'no' }, on ? t('Automatic backup is on') : t('Automatic backup is off'));
      }, on ? t('Turn on') : t('Turn off'));
    },
    run: function () { postThen('rdx_run', {}, t('Backup started for the cartridge in the dock')); },
    eject: function () { U.confirm(t('Cancel and eject?'), t('Stops nothing that is running, but exports and closes whatever is open on the cartridge, then ejects it.'), function () { postThen('rdx_eject', {}, t('Ejected')); }, t('Eject')); },
    renderAttention: function () {
      var h = '';
      (M.cartridges || []).forEach(function (c, ci) {
        var r = c.last_run; if (!r || c.state !== 'active' || (M.running && M.running.cartridge === c.id)) return;   // a new run is on it
        var bad = BAD.indexOf(r.status) >= 0;
        var orph = (r.orphans || []).filter(function (k) { return (c.orphans_confirmed || []).indexOf(k) < 0; });
        if (!bad && !orph.length) return;
        var why = { brake: N('stopped by the brake'), nospace: N('not enough space'), error: N('failed'), interrupted: N('interrupted') }[r.status];
        h += '<div class="shive-attn"><div class="shive-attn-head"><i class="fa fa-exclamation-triangle"></i> <b>' + esc(c.label) + '</b> ' + esc(bad ? t('%s - the cartridge stays in the drive', t(why)) : t('has orphaned data')) +
          ' <span class="shive-hint">' + esc(U.fmtTs(r.finished)) + '</span></div>';
        $.each(r.shares || {}, function (k, s) {
          if (s.status === 'brake' && s.brake) {
            var why2 = [];
            if (s.brake.deleted_pct > 0) why2.push(t('%s % of the files would be deleted', s.brake.deleted_pct));
            if (s.brake.changed_pct > 0) why2.push(t('%s % of the data would be overwritten', s.brake.changed_pct));
            var top = (s.brake.top || []).slice(0, 3).map(function (d) { return d.dir; }).join(', ');
            h += '<div class="shive-attn-row"><span><b>' + esc(k) + '</b>: ' + esc(why2.join(', ')) + (top ? ' <span class="shive-hint">' + esc(t('(mostly %s)', top)) + '</span>' : '') + '</span>' +
              btn(t('Release once and back up'), 'ShiveRDX.rdx.release(' + ci + ',\'' + b64(k) + '\')', 'unlock') + '</div>';
          } else if (s.status === 'error' || s.status === 'nospace') {
            h += '<div class="shive-attn-row"><span><b>' + esc(k) + '</b>: ' + esc(s.status === 'nospace' ? t('not enough space on the cartridge') : t('failed')) + '</span></div>';
          }
        });
        orph.forEach(function (k) {
          h += '<div class="shive-attn-row"><span>' + t('Orphaned dataset <span class="shive-mono">%s</span> - its share is no longer on this cartridge', esc(k)) + '</span>' + btn(t('Delete it on the next backup'), 'ShiveRDX.rdx.orphan(' + ci + ',\'' + b64(k) + '\')', 'trash') + '</div>';
        });
        // the rows above already explain each share, and the key store has its chip in the status bar:
        // only show run messages that say something else. Messages arrive translated (api.php);
        // shive-rdx-run starts them with "<share>: " or "key store: ", and the German formats keep
        // "%s: " in front (pinned by a check), so the translated "key store: " prefix is used.
        var shown = Object.keys(r.shares || {}).map(function (k) { return k + ':'; }).concat([t('key store: %s').replace('%s', '')]);
        var msgs = (r.messages || []).filter(function (m) { return m.level !== 'info' && !shown.some(function (p) { return m.text.indexOf(p) === 0; }); });
        if (msgs.length) h += '<details><summary>' + esc(t('More from this run')) + '</summary><ul>' + msgs.map(function (m) { return '<li class="' + (m.level === 'warning' ? 'shive-warn' : 'shive-err') + '">' + esc(m.text) + '</li>'; }).join('') + '</ul></details>';
        if (bad) h += '<p class="shive-hint">' + t('Fix the cause, then press <b>Start backup</b> - or <b>Cancel and eject</b>.') + '</p>';
        h += '</div>';
      });
      $('#rdx-attention').html(h);
    },
    release: function (ci, k64) {
      var c = M.cartridges[ci], k = unb64(k64);
      U.confirm(t('Release the brake once?'), t('Share "%s" on %s will be written although the change is unusually large. Only do this if the change was intended.', k, c.label), function () {
        postThen('rdx_release', { cartridge: c.id, share: k }, t('Released - the backup runs now'));
      }, t('Release and back up'));
    },
    orphan: function (ci, k64) {
      var c = M.cartridges[ci], k = unb64(k64);
      U.confirm(t('Delete the orphaned dataset?'), t('"%s" will be destroyed on %s during its next backup.', k, c.label), function () { postThen('rdx_orphan', { cartridge: c.id, share: k, on: 1 }, t('It will be deleted on the next backup')); }, t('Delete'));
    },
    renderCarts: function () {
      var rows = active();
      $('#rdx-carts').html(rows.length ? rows.map(function (c) {
        var r = c.last_run, st = r ? r.status : (c.last_success ? 'ok' : 'new');
        var fp = c.fill_pct, fcls = fp == null ? '' : (fp >= +M.cfg.FILL_STOP ? 'err' : fp >= +M.cfg.FILL_WARN ? 'warn' : 'ok');
        var running = M.running && M.running.cartridge === c.id;
        return '<div class="shive-tile' + (running ? ' is-run' : BAD.indexOf(st) >= 0 ? ' is-bad' : (c.warnings.length ? ' is-warn' : '')) + '">' +
          '<div class="shive-tile-head"><span><b>' + esc(c.label) + '</b> <span class="shive-mono shive-hint">#' + esc(c.id) + '</span></span>' +
          '<span>' + (running ? status('running') : status(st)) + ' ' + menu([[t('Rename…'), 'ShiveRDX.cart.rename(\'' + esc(c.id) + '\')'], [t('Retire…'), 'ShiveRDX.rdx.retire(\'' + esc(c.id) + '\')'], [t('Download header backup'), 'ShiveRDX.cart.header(\'' + esc(c.id) + '\')']]) + '</span></div>' +
          '<div data-shive-prog="rdx:' + esc(c.id) + '"></div>' +
          '<div class="shive-tile-row"><span class="shive-hint">' + esc(t('Last backup')) + '</span><span>' + esc(ago(c.last_success)) + '</span></div>' +
          '<div class="shive-tile-row"><span class="shive-hint">' + esc(t('Fill')) + '</span><span>' + (fp == null ? '–' : '<span class="shive-bar"><span class="is-' + fcls + '" style="width:' + Math.max(1, Math.min(100, fp)) + '%"></span></span> ' + fp + ' %') + '</span></div>' +
          '<div class="shive-tile-row"><span class="shive-hint">' + esc(t('Profile')) + '</span><span>' + esc(c.profile_name) + '</span></div>' +
          '<div class="shive-tile-row"><span class="shive-hint">' + esc(t('Shares')) + '</span><span>' + (c.set_shares.map(function (s) { return '<span class="shive-tag">' + esc(s) + '</span>'; }).join(' ') || '<span class="shive-hint">' + esc(t('none')) + '</span>') + '</span></div>' +
          (c.warnings.length ? '<div class="shive-tile-warn">' + c.warnings.map(esc).join('<br>') + '</div>' : '') + '</div>';
      }).join('') : '<p class="shive-hint">' + esc(t('No cartridges yet.')) + '</p>');
      Shive.prog.fill();
    },
    retire: function (id) {
      var c = cartById(id);
      $('#rdx-wizard').html('<h3>' + esc(t('Retire %s', c.label)) + '</h3><p>' + esc(t('The cartridge leaves every set and its key file and header backup are deleted. Its directories go to the remaining cartridges of each set on their next backup. A share that would be left without any cartridge must get another one first.')) + '</p>' +
        form([row(t('The data on it'),
                '<label class="shive-check"><input type="radio" name="ret-wipe" value="" checked> ' + esc(t('keep it - the passphrase still opens the cartridge')) + '</label><br>' +
                '<label class="shive-check"><input type="radio" name="ret-wipe" value="quick"> ' + esc(t('make it unreadable - erases the encryption header, a few seconds (the cartridge must be in the dock)')) + '</label><br>' +
                '<label class="shive-check"><input type="radio" name="ret-wipe" value="shred"> ' + esc(t('overwrite everything - in the background, about %s (the cartridge must be in the dock)', U.dur(c.capacity * 2 / 1e8))) + '</label>' +
                '<div class="shive-hint">' + esc(t('Overwriting is thorough on hard disks; flash media (SSD, USB sticks) keep spare cells that no overwrite reaches.')) + '</div>'),
              row(t('Type the label'), '<input type="text" id="ret-confirm" placeholder="' + esc(c.label) + '" autocomplete="off">', t('to confirm'))]) +
        actions(btn(t('Retire'), 'ShiveRDX.rdx.retireGo(\'' + esc(id) + '\')', 'archive', 'danger') + btn(t('Cancel'), 'ShiveRDX.wiz.close()'))).show();
    },
    retireGo: function (id) {
      var conf = $('#ret-confirm').val(), wipe = $('input[name=ret-wipe]:checked').val() || '';
      busy('#rdx-wizard', wipe === 'shred' ? t('retiring and starting the overwrite…') : t('retiring…'));
      post('rdx_cart_retire', { cartridge: id, confirm: conf, wipe: wipe }).done(function () { close('#rdx-wizard'); done(wipe === 'shred' ? t('Cartridge retired - overwriting it in the background') : t('Cartridge retired')); }).fail(function (x) { close('#rdx-wizard'); toast(err(x), false); });
    },
    // retired cartridges: what became of their data, and the overwrite job
    renderRetired: function () {
      var rows = (M.cartridges || []).filter(function (c) { return c.state === 'retired'; });
      var WIPE = { '': N('data kept - its passphrase still opens it'), quick: N('erased - the encryption header is gone, the data cannot be read'), incomplete: N('the overwrite did not finish'), full: N('overwritten completely') };
      $('#rdx-retired').html(rows.length ? '<div class="shive-section"><div class="shive-section-head"><h3><i class="fa fa-archive"></i> ' + esc(t('Retired cartridges')) + ' <span class="shive-hint">' + rows.length + '</span></h3></div>' +
        '<table class="shive-table shive-compact"><tbody>' + rows.map(function (c) {
          var w = c.wipe || '', act = '';
          if (w === 'running') act = btn(t('Cancel'), 'ShiveRDX.rdx.shredCancel()', 'times');
          else if (w !== 'full') act = btn(w === 'incomplete' ? t('Overwrite again…') : t('Overwrite completely…'), 'ShiveRDX.rdx.shredForm(\'' + esc(c.id) + '\')', 'eraser');
          return '<tr><td><b>' + esc(c.label) + '</b> <span class="shive-mono shive-hint">#' + esc(c.id) + '</span></td><td class="shive-hint">' + esc(t('retired %s', ago(c.retired))) + '</td>' +
            '<td>' + (w === 'running' ? '<div data-shive-prog="rdx:' + esc(c.id) + '"></div>' : '<span class="' + (w === 'incomplete' ? 'shive-warn' : '') + '">' + esc(t(WIPE[w] || WIPE[''])) + '</span>') + '</td><td class="shive-nowrap">' + act + '</td></tr>';
        }).join('') + '</tbody></table></div>' : '');
      Shive.prog.fill();
    },
    shredForm: function (id) {
      var c = cartById(id);
      $('#rdx-wizard').html('<h3>' + esc(t('Overwrite %s completely', c.label)) + '</h3>' +
        '<p>' + esc(t('Everything on the cartridge in the dock is overwritten (two passes: random data, then zeros). This takes about %s; the dock is busy meanwhile, and Shive ejects the cartridge when it is done.', U.dur(c.capacity * 2 / 1e8))) + '</p>' +
        '<p class="shive-hint">' + esc(t('Only the registered dock is ever written to, and only if the cartridge in it has the capacity of this one. If the medium is changed meanwhile, the job stops at once.')) + '</p>' +
        form([row(t('Type the label'), '<input type="text" id="ret-confirm" placeholder="' + esc(c.label) + '" autocomplete="off">', t('to confirm'))]) +
        actions(btn(t('Overwrite'), 'ShiveRDX.rdx.shredGo(\'' + esc(id) + '\')', 'eraser', 'danger') + btn(t('Cancel'), 'ShiveRDX.wiz.close()'))).show();
    },
    shredGo: function (id) {
      busy('#rdx-wizard', t('checking the cartridge and starting…'));
      post('rdx_shred_start', { cartridge: id, confirm: $('#ret-confirm').val() }).done(function () { close('#rdx-wizard'); done(t('Overwriting in the background')); }).fail(function (x) { close('#rdx-wizard'); toast(err(x), false); });
    },
    shredCancel: function () {
      U.confirm(t('Stop the overwrite?'), t('The cartridge will be half overwritten and unusable. You can start the overwrite again later.'), function () { postThen('rdx_shred_cancel', {}, t('Stopping…')); }, t('Stop'));
    }
  };

  /* ================================================================ cartridge setup wizard */
  var wiz = {
    st: null,
    open: function () {
      wiz.st = { pass: null };
      busy('#rdx-wizard', t('looking at the cartridge in the dock…'));
      $.when(get('rdx_inspect'), get('rdx_share_candidates')).done(function (a, b) { wiz.st.insp = a[0]; wiz.st.cand = b[0]; wiz.step1(); })
        .fail(function (x) { $('#rdx-wizard').html('<p class="shive-err">' + esc(err(x)) + '</p>' + actions(btn(t('Close'), 'ShiveRDX.wiz.close()'))); });
    },
    close: function () { if (wiz.st) wiz.st.pass = null; close('#rdx-wizard'); },
    step1: function () {
      var i = wiz.st.insp, h = '<h3>' + esc(t('Set up a cartridge')) + ' <span class="shive-hint">' + esc(t('step %d of %d', 1, 2)) + '</span></h3>';
      if (!i.present) { $('#rdx-wizard').html(h + '<p class="shive-warn">' + esc(i.reason) + '</p>' + actions(btn(t('Look again'), 'ShiveRDX.wiz.open()', 'refresh') + btn(t('Close'), 'ShiveRDX.wiz.close()'))); return; }
      var what = { empty: t('blank'), foreign: t('contains something else (%s) - it will be erased', (i.found || []).join(', ')), luks: t('an encrypted container Shive does not know ("%s") - it will be erased', i.label || ''),
                   registered: i.state === 'retired' ? t('a retired Shive cartridge (%s) - it will be erased', i.label) : t('the Shive cartridge %s', i.label) };
      var info = '<p><i class="fa fa-hdd-o"></i> ' + esc(t('In the dock: %s, %s', U.bytes(i.capacity), what[i.content] || i.content)) + (i.smart ? ' · SMART ' + esc(i.smart) : '') + '</p>';
      if (i.content === 'registered' && i.state !== 'retired') { $('#rdx-wizard').html(h + info + '<p class="shive-err">' + esc(t('An active cartridge is never overwritten here. Retire it first if you want to reuse it.')) + '</p>' + actions(btn(t('Close'), 'ShiveRDX.wiz.close()'))); return; }
      var opts = (M.shares || []).map(function (s, k) { return '<label class="shive-check"><input type="checkbox" class="wz-share" value="' + k + '"> ' + esc(s.key) + ' <span class="shive-hint">(' + esc(s.labels.join(', ') || t('no cartridge yet')) + ')</span></label>'; }).join('');
      $('#rdx-wizard').html(h + info + form([
        row(t('Label'), '<input type="text" id="wz-label" maxlength="47" placeholder="' + esc(t('e.g. photos-1')) + '" style="width:14rem">', t('letters, digits, . _ -  - goes on the sticker')),
        row(t('Existing shares'), (opts || '<span class="shive-hint">' + esc(t('none yet')) + '</span>') + '<div class="shive-hint">' + esc(t('A share that is already on other cartridges is spread over the set.')) + '</div>'),
        row(t('New share'), '<input type="text" id="wz-nkey" placeholder="' + esc(t('name, e.g. photos')) + '" style="width:12rem"> ' + esc(t('from')) + ' ' + wiz.sourceSelect('wz-nsrc')),
        row(t('Passphrase profile'), '<select id="wz-prof">' + (M.profiles || []).map(function (p) { return '<option value="' + esc(p.id) + '"' + (p.default ? ' selected' : '') + '>' + esc(p.name) + '</option>'; }).join('') + '</select> ' +
          '<input type="password" id="wz-pass" placeholder="' + esc(t('its passphrase')) + '" style="width:20rem" autocomplete="off"> ' + btn(t('New profile just for this cartridge'), 'ShiveRDX.wiz.ownProfile()', 'plus'),
          t('tested against the profile before anything is erased'))]) +
        '<div id="wz-prof-panel"></div>' + actions(btn(t('Next'), 'ShiveRDX.wiz.step2()', 'arrow-right') + btn(t('Cancel'), 'ShiveRDX.wiz.close()')));
    },
    sourceSelect: function (id) {
      var c = (wiz.st && wiz.st.cand) || { zfs: [], paths: [] };
      return '<select id="' + id + '" onchange="ShiveRDX.wiz.srcHint(\'' + id + '\')"><option value="">-</option><optgroup label="' + esc(t('ZFS datasets (backed up from a snapshot)')) + '">' +
        c.zfs.map(function (d) { return '<option value="zfs:' + esc(d) + '">' + esc(d) + '</option>'; }).join('') + '</optgroup><optgroup label="' + esc(t('Folders without ZFS (copied live)')) + '">' +
        c.paths.map(function (d) { return '<option value="path:' + esc(d) + '">' + esc(d) + '</option>'; }).join('') + '</optgroup></select>' +
        '<div class="shive-hint" id="' + id + '-hint" style="margin-top:.3rem;max-width:42rem"></div>';
    },
    // which snapshot a backup of the chosen source reads, said before it is saved
    srcHint: function (id) {
      var v = $('#' + id).val() || '', ty = v.split(':')[0], d = v.substring(ty.length + 1), dk = ((wiz.st && wiz.st.cand) || {}).docker || {}, h = '';
      if (ty === 'zfs') h = dk[d] ? t('This dataset belongs to the Docker-aware schedule "%s": RDX backs up that schedule\'s newest snapshot, taken with the containers stopped. The backup is as old as that snapshot.', dk[d])
                                  : t('A snapshot is taken when the cartridge is inserted. The containers keep running, so the state is as consistent as after a power cut (crash-consistent).');
      else if (ty === 'path') h = t('A folder without ZFS is copied live, in passes - not a consistent state.');
      $('#' + id + '-hint').text(h);
    },
    ownProfile: function () {
      var lbl = $('#wz-label').val() || t('cartridge');
      prof.flow('#wz-prof-panel', { name: lbl }, function (id, pass) {
        load().then(function () { wiz.st.pass = pass; $('#wz-prof').html('<option value="' + esc(id) + '" selected>' + esc(t('%s (new)', lbl)) + '</option>'); $('#wz-pass').val('').attr('placeholder', t('using the new passphrase')).prop('disabled', true); });
      });
    },
    step2: function () {
      var lbl = $('#wz-label').val().trim(), s = wiz.st;
      if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,46}$/.test(lbl)) { toast(t('Label: 1-47 characters, letters, digits and . _ -'), false); return; }
      var same = active().filter(function (c) { return c.label.toLowerCase() === lbl.toLowerCase(); })[0];   // the label is what a person tells cartridges apart by
      if (same) { toast(t('The label "%s" is already used by the cartridge [%s] - choose another one', same.label, same.id), false); return; }
      s.label = lbl; s.profile = $('#wz-prof').val(); if (!s.pass) s.pass = $('#wz-pass').val();
      if (!s.pass) { toast(t('The passphrase of the profile is needed'), false); return; }
      s.shares = $('.wz-share:checked').map(function () { return M.shares[+this.value].key; }).get();
      s.newShares = {};
      var nk = $('#wz-nkey').val().trim(), ns = $('#wz-nsrc').val();
      if (nk || ns) {
        if (!nk || !ns) { toast(t('A new share needs a name and a source'), false); return; }
        var ty = ns.split(':')[0], v = ns.substring(ty.length + 1);
        s.newShares[nk] = ty === 'zfs' ? { type: 'zfs', dataset: v } : { type: 'path', path: v };
      }
      var all = s.shares.concat(Object.keys(s.newShares));
      $('#rdx-wizard').html('<h3>' + esc(t('Set up %s', lbl)) + ' <span class="shive-hint">' + esc(t('step %d of %d', 2, 2)) + '</span></h3>' + form([
        row(t('Cartridge'), t('%s in the dock - <b>everything on it is erased</b>', esc(U.bytes(s.insp.capacity)))),
        row(t('Shares'), all.map(esc).join(', ') || '<span class="shive-hint">' + esc(t('none yet (add them later)')) + '</span>'),
        row(t('Profile'), esc($('#wz-prof option:selected').text())),
        row(t('Type the label'), '<input type="text" id="wz-confirm" placeholder="' + esc(lbl) + '" autocomplete="off">', t('to erase the cartridge and set it up'))]) +
        actions(btn(t('Erase and set up'), 'ShiveRDX.wiz.go()', 'check', 'danger') + btn(t('Back'), 'ShiveRDX.wiz.step1()') + btn(t('Cancel'), 'ShiveRDX.wiz.close()')));
    },
    go: function () {
      var s = wiz.st, conf = $('#wz-confirm').val();
      if (conf !== s.label) { toast(t('Type the label exactly to confirm'), false); return; }
      busy('#rdx-wizard', t('setting up %s - partitioning, encrypting, creating the pool… this takes a minute', s.label));
      post('rdx_cart_init', { label: s.label, confirm: conf, profile: s.profile, passphrase: s.pass, shares: JSON.stringify(s.shares), new_shares: JSON.stringify(s.newShares) })
        .done(function (r) {
          s.pass = null;
          $('#rdx-wizard').html('<h3><i class="fa fa-check shive-ok"></i> ' + esc(t('%s is ready', r.label)) + '</h3>' + form([row(t('Sticker'), '<span class="shive-mono">' + esc(r.sticker) + '</span>'), row('LUKS UUID', '<span class="shive-mono">' + esc(r.luks_uuid) + '</span>')]) +
            '<p class="shive-hint">' + esc(t('Keep a copy of the header backup away from the server. It is useless without the passphrase, but it can repair a damaged cartridge.')) + '</p>' +
            actions(btn(t('Download header backup'), 'ShiveRDX.cart.header(\'' + esc(r.id) + '\')', 'download') + '<label class="shive-check"><input type="checkbox" id="wz-first" checked> ' + esc(t('start the first backup now')) + '</label>' + btn(t('Done'), 'ShiveRDX.wiz.finish()', 'check'))).show();
          refresh();
        }).fail(function (x) {
          s.pass = null;
          if (x.status === 409) { $('#rdx-wizard').html('<p class="shive-err"><i class="fa fa-exclamation-triangle"></i> ' + esc(t('Wrong passphrase - please check what you typed')) + '</p><p class="shive-hint">' + esc(t('Nothing was changed on the cartridge.')) + '</p>' + actions(btn(t('Back'), 'ShiveRDX.wiz.step1()') + btn(t('Cancel'), 'ShiveRDX.wiz.close()'))); return; }
          $('#rdx-wizard').html('<p class="shive-err">' + esc(err(x)) + '</p><p class="shive-hint">' + esc(t('Nothing was registered; whatever was done on the cartridge was rolled back.')) + '</p>' + actions(btn(t('Close'), 'ShiveRDX.wiz.close()')));
        });
    },
    finish: function () { var first = $('#wz-first').is(':checked'); wiz.close(); if (first) rdx.run(); else refresh(); }
  };

  /* ================================================================ shares + assignment table */
  var shares = {
    render: function () {
      $('#rdx-shares').html((M.shares || []).length ? M.shares.map(function (s, i) {
        var src = s.source.type === 'zfs' ? '<span class="shive-mono">' + esc(s.source.dataset) + '</span> <span class="shive-tag" title="' + esc((s.mode || {}).mode === 'schedule' ? t('RDX backs up the newest snapshot of the Docker-aware schedule that covers this dataset.') : t('A snapshot is taken when the cartridge is inserted. The containers keep running, so the state is as consistent as after a power cut (crash-consistent).')) + '">' + esc((s.mode || {}).mode === 'schedule' ? t('last snapshot of "%s"', s.mode.schedules.join(', ')) : t('fresh snapshot')) + '</span>' : '<span class="shive-mono">' + esc(s.source.path) + '</span> <span class="shive-tag" title="' + esc(t('no ZFS snapshot: copied live, in passes')) + '">' + esc(t('live')) + '</span>';
        var b = s.brake, act = function (a) { return a === 'warn' ? ' <span class="shive-hint">' + esc(t('(warn)')) + '</span>' : ''; };
        var last = s.cartridges.map(function (c) { return esc(label(c)) + ' <span class="shive-hint">' + esc(ago((s.last || {})[c])) + '</span>'; }).join('<br>');
        var multi = s.cartridges.length > 1, nAs = Object.keys(s.assign).length, nHo = Object.keys(s.handover).length;
        return '<tr><td><b>' + esc(s.key) + '</b></td><td>' + src + '</td><td>' + s.labels.map(function (l) { return '<span class="shive-tag">' + esc(l) + '</span>'; }).join(' ') +
          (multi ? '<div class="shive-hint">' + esc(nHo ? t('%d directories, %d moving', nAs, nHo) : t('%d directories', nAs)) + '</div>' : '') + '</td>' +
          '<td>' + b.delete_pct + ' %' + act(b.delete_action) + ' / ' + b.change_pct + ' %' + act(b.change_action) + '</td><td>' + last + '</td>' +
          '<td class="shive-nowrap">' + ico('pencil', t('Edit'), 'ShiveRDX.shares.editForm(' + i + ')') + (multi ? ico('sitemap', t('Directories'), 'ShiveRDX.shares.assign(' + i + ')') : '') + ico('trash', t('Remove'), 'ShiveRDX.shares.remove(' + i + ')') + '</td></tr>';
      }).join('') : '<tr><td colspan="6" class="shive-hint">' + esc(t('No shares yet - add one, or create it while setting up a cartridge.')) + '</td></tr>');
    },
    form: function (s, i) {
      var carts = active().map(function (c) { return '<label class="shive-check"><input type="checkbox" class="sf-cart" value="' + esc(c.id) + '"' + (s && s.cartridges.indexOf(c.id) >= 0 ? ' checked' : '') + '> ' + esc(c.label) + '</label>'; }).join('');
      var b = s ? s.brake : { delete_pct: M.cfg.BRAKE_DELETE_PCT, change_pct: M.cfg.BRAKE_CHANGE_PCT, delete_action: 'stop', change_action: 'stop' };
      var act = function (id, v) { return '<select id="' + id + '"><option value="stop"' + (v === 'stop' ? ' selected' : '') + '>' + esc(t('stop')) + '</option><option value="warn"' + (v === 'warn' ? ' selected' : '') + '>' + esc(t('warn only')) + '</option></select>'; };
      var rows = s ? [] : [row(t('Name on the cartridge'), '<input type="text" id="sf-key" placeholder="' + esc(t('e.g. photos or home/alice')) + '" style="width:16rem">', t('1-3 path parts, letters, digits and _ . : -')), row(t('Source'), wiz.sourceSelect('sf-src'))];
      rows.push(row(t('Cartridges'), (carts || '<span class="shive-hint">' + esc(t('set up a cartridge first')) + '</span>') + '<div class="shive-hint">' + esc(t('Several cartridges form a set; each top-level directory goes to one of them.')) + '</div>'));
      rows.push(row(t('Brake: deleted files'), esc(t('over')) + ' <input type="number" id="sf-dp" min="0" max="100" value="' + b.delete_pct + '" style="width:4.5rem"> % ' + act('sf-da', b.delete_action)));
      rows.push(row(t('Brake: changed data'), esc(t('over')) + ' <input type="number" id="sf-cp" min="0" max="100" value="' + b.change_pct + '" style="width:4.5rem"> % ' + act('sf-ca', b.change_action)));
      rows.push(row(t('Large files'), '<label class="shive-check"><input type="checkbox" id="sf-inplace"' + (s && s.inplace ? ' checked' : '') + '> ' + esc(t('update in place')) + '</label>', t('saves space for big, often changed files such as VM images')));
      $('#rdx-share-form').html('<h3>' + esc(s ? t('Edit %s', s.key) : t('Add a share')) + '</h3>' + form(rows) +
        actions(btn(t('Save'), 'ShiveRDX.shares.save(' + (s ? i : -1) + ')', 'check') + btn(t('Cancel'), 'ShiveRDX.shares.close()'))).show();
    },
    addForm: function () { (wiz.st && wiz.st.cand ? $.Deferred().resolve() : get('rdx_share_candidates').then(function (r) { wiz.st = $.extend(wiz.st || {}, { cand: r }); })).then(function () { shares.form(null); }); },
    editForm: function (i) { shares.form(M.shares[i], i); },
    close: function () { close('#rdx-share-form'); },
    save: function (i) {
      var brake = { delete_pct: +$('#sf-dp').val(), change_pct: +$('#sf-cp').val(), delete_action: $('#sf-da').val(), change_action: $('#sf-ca').val() };
      var carts = $('.sf-cart:checked').map(function () { return this.value; }).get();
      if (i < 0) {
        var src = $('#sf-src').val() || '', ty = src.split(':')[0], v = src.substring(ty.length + 1);
        var sh = { key: $('#sf-key').val().trim(), source: ty === 'zfs' ? { type: 'zfs', dataset: v } : { type: 'path', path: v }, cartridges: carts, brake: brake, inplace: $('#sf-inplace').is(':checked') };
        postThen('rdx_share_add', { share: JSON.stringify(sh) }, '', function () { shares.close(); done(t('Share added')); });
      } else {
        postThen('rdx_share_edit', { share: M.shares[i].key, changes: JSON.stringify({ brake: brake, cartridges: carts, inplace: $('#sf-inplace').is(':checked') }) }, '', function () { shares.close(); done(t('Saved')); });
      }
    },
    remove: function (i) {
      var s = M.shares[i];
      U.confirm(t('Remove share "%s"?', s.key), t('It is no longer backed up. Its data stays on the cartridges as an orphaned dataset until you confirm the deletion after the next backup.'), function () { postThen('rdx_share_remove', { share: s.key }, t('Share removed')); }, t('Remove'));
    },
    assign: function (i) {
      assignShare = M.shares[i];
      busy('#rdx-assign', t('reading the share…'));
      get('rdx_share_dirs', { share: assignShare.key }).done(function (r) {
        dirs = r.dirs || [];
        var opt = function (sel) { return assignShare.cartridges.map(function (c) { return '<option value="' + esc(c) + '"' + (sel === c ? ' selected' : '') + '>' + esc(label(c)) + '</option>'; }).join(''); };
        $('#rdx-assign').html('<h3>' + esc(t('Directories of %s', assignShare.key)) + '</h3><p class="shive-hint">' + esc(t('Each top-level directory belongs to exactly one cartridge; loose files go to the first cartridge of the set. A moved directory stays on its old cartridge until the new one has backed it up. Split a directory that is too big for one cartridge.')) + '</p>' +
          '<table class="shive-table shive-compact"><thead><tr><th>' + esc(t('Directory')) + '</th><th>' + esc(t('Cartridge')) + '</th><th></th></tr></thead><tbody>' + dirs.map(function (d, j) {
            if (d.split) return '<tr><td class="shive-mono"><b>' + esc(d.key) + '/</b></td><td class="shive-hint">' + esc(t('split by subdirectory')) + '</td><td>' + btn(t('Join'), 'ShiveRDX.shares.split(' + j + ',0)') + '</td></tr>';
            var deep = d.key.indexOf('/') >= 0;
            return '<tr><td class="shive-mono">' + (deep ? '&nbsp;&nbsp;&nbsp;' : '') + esc(d.key) + '</td><td><select onchange="ShiveRDX.shares.move(' + j + ',this.value)">' + (d.cartridge ? '' : '<option value="">' + esc(t('(new - next backup decides)')) + '</option>') + opt(d.cartridge) + '</select>' +
              (d.handover ? ' <span class="shive-tag">' + esc(t('moving from %s · %s', label(d.handover.from), t(HANDOVER[d.handover.state] || d.handover.state))) + '</span>' : '') + '</td><td>' + (deep ? '' : btn(t('Split'), 'ShiveRDX.shares.split(' + j + ',1)')) + '</td></tr>';
          }).join('') + '</tbody></table>' + actions(btn(t('Close'), 'ShiveRDX.shares.closeAssign()')));
      }).fail(function (x) { $('#rdx-assign').html('<p class="shive-err">' + esc(err(x)) + '</p>' + actions(btn(t('Close'), 'ShiveRDX.shares.closeAssign()'))); });
    },
    closeAssign: function () { close('#rdx-assign'); refresh(); },
    reopen: function () { load().then(function () { shares.assign(M.shares.map(function (s) { return s.key; }).indexOf(assignShare.key)); }); },
    move: function (j, cid) { if (cid) post('rdx_assign', { share: assignShare.key, dir: dirs[j].key, cartridge: cid }).done(shares.reopen).fail(function (x) { toast(err(x), false); }); },
    split: function (j, on) { post('rdx_split', { share: assignShare.key, dir: dirs[j].key, on: on }).done(shares.reopen).fail(function (x) { toast(err(x), false); }); }
  };

  /* ================================================================ RDX settings */
  var settings = {
    fields: [['FILL_WARN', N('Warn above'), '%', N('forecast fill level: the set needs another cartridge soon')], ['FILL_STOP', N('No backup above'), '%', N('forecast fill level of a cartridge')],
             ['BRAKE_DELETE_PCT', N('Brake default: deleted files'), '%', N('for new shares')], ['BRAKE_CHANGE_PCT', N('Brake default: changed data'), '%', N('for new shares')],
             ['SCRUB_EVERY_RUNS', N('Scrub every'), N('backups'), N('0 = never by count')], ['SCRUB_MAX_DAYS', N('Scrub at least every'), N('days'), N('0 = never by age')],
             ['REMIND_DAYS', N('Remind after'), N('days not inserted'), N('0 = no reminders')], ['ROTATION_HOURS', N('Rotation window'), N('hours'), N('the new passphrase stays in RAM this long')],
             ['VERIFY_MONTHS', N('Ask to verify passphrases after'), N('months'), ''], ['LIVE_MAX_PASSES', N('Copy passes without ZFS'), N('at most'), N('until nothing changes')],
             ['ALTROOT', N('Mount point while backing up'), '', '']],
    render: function () {
      var was = $('#rdx-settings').prop('open');
      $('#rdx-settings').html('<summary><h3><i class="fa fa-sliders"></i> ' + esc(t('Settings')) + '</h3></summary><div class="shive-settings">' + settings.fields.map(function (f) {
        return '<div class="shive-setting"><label for="rs-' + f[0] + '" title="' + esc(f[3] ? t(f[3]) : '') + '">' + esc(t(f[1])) + '</label><span class="shive-nowrap"><input type="text" id="rs-' + f[0] + '" value="' + esc(M.cfg[f[0]]) + '" class="' + (f[0] === 'ALTROOT' ? 'wide' : 'num') + '"> <span class="shive-hint">' + esc(f[2] ? t(f[2]) : '') + '</span></span></div>';
      }).join('') + '</div>' + actions(btn(t('Apply'), 'ShiveRDX.settings.save()', 'check') + '<span id="rs-msg" class="shive-hint"></span>')).prop('open', !!was);
    },
    save: function () {
      var c = {}; settings.fields.forEach(function (f) { c[f[0]] = $('#rs-' + f[0]).val(); });
      post('rdx_cfg_save', { config: JSON.stringify(c) }).done(function () { $('#rs-msg').removeClass('shive-err').text(t('saved')); load(); }).fail(function (x) { $('#rs-msg').addClass('shive-err').text(err(x)); });
    }
  };

  /* ================================================================ Keyring: profiles (also used by the wizard) */
  var prof = {
    // flow(panel, preset, onDone(id, passphrase)): new profile -> passphrase shown once -> two words -> created
    flow: function (panel, preset, onDone) {
      preset = preset || {};
      $(panel).html('<div class="shive-panel"><h3>' + esc(t('New passphrase profile')) + '</h3>' + form([
        row(t('Name'), '<input type="text" id="pf-name" maxlength="64" value="' + esc(preset.name || '') + '" style="width:16rem">'),
        row(t('Description'), '<input type="text" id="pf-desc" maxlength="500" style="width:28rem" placeholder="' + esc(t('e.g. kept only by them')) + '">'),
        row(t('Passphrase kept at'), '<input type="text" id="pf-loc" maxlength="200" style="width:28rem" placeholder="' + esc(t('e.g. Password manager > Private > Shive RDX - %s', preset.name || t('name'))) + '">', t('shown on the emergency sheet and on every cartridge - never the passphrase')),
        row(t('Passphrase'), '<label class="shive-check"><input type="radio" name="pf-mode" value="gen" checked> ' + esc(t('generate %d words (recommended)', M.words)) + '</label><label class="shive-check"><input type="radio" name="pf-mode" value="own"> ' + esc(t('my own:')) + '</label> <input type="password" id="pf-own" style="width:20rem" autocomplete="off">')]) +
        actions(btn(t('Continue'), '', 'arrow-right', 'pf-go') + btn(t('Cancel'), '', '', 'pf-cancel')) + '</div>').show();
      $(panel).find('.pf-cancel').on('click', function () { $(panel).empty(); });
      $(panel).find('.pf-go').on('click', function () {
        var own = $(panel).find('input[name=pf-mode]:checked').val() === 'own', pass = own ? $('#pf-own').val() : '';
        if (own && !pass) { toast(t('Type your passphrase'), false); return; }
        post('rdx_profile_new', { name: $('#pf-name').val(), description: $('#pf-desc').val(), location: $('#pf-loc').val(), passphrase: pass })
          .done(function (r) { prof.confirmStep(panel, r, own ? pass : r.passphrase, $('#pf-name').val(), onDone); }).fail(function (x) { toast(err(x), false); });
      });
    },
    confirmStep: function (panel, r, pass, name, onDone) {
      var full = r.confirm === 'full';
      var show = r.passphrase ? '<p>' + t('<b>This is the only time the passphrase is shown.</b> Store it now in your password manager, e.g. as <span class="shive-mono">Shive RDX – %s</span>, and optionally on paper, apart from the cartridges.', esc(name)) + '</p>' +
        '<div class="shive-pass">' + esc(r.passphrase) + '</div>' + actions(btn(t('Copy'), '', 'clipboard', 'pf-copy')) : '';
      var warn = (r.warnings || []).length ? '<p class="shive-warn">' + r.warnings.map(esc).join('<br>') + '</p>' : '';
      $(panel).html('<div class="shive-panel"><h3>' + esc(t('Confirm the passphrase')) + '</h3>' + show + warn +
        '<p class="shive-hint"><i class="fa fa-info-circle"></i> ' + esc(t('Keep the emergency access to your password manager (emergency kit, recovery codes) somewhere that does not depend on this server.')) + '</p>' +
        form([row(full ? t('Type the whole passphrase') : t('Type word %d and word %d', r.confirm[0], r.confirm[1]),
          full ? '<input type="password" id="pf-w1" style="width:22rem" autocomplete="off">' : '<input type="text" id="pf-w1" style="width:10rem" autocomplete="off"> <input type="text" id="pf-w2" style="width:10rem" autocomplete="off">')]) +
        actions(btn(t('Create profile'), '', 'check', 'pf-ok') + btn(t('Cancel'), '', '', 'pf-cancel2')) + '</div>');
      $(panel).find('.pf-copy').on('click', function () { if (navigator.clipboard) navigator.clipboard.writeText(r.passphrase).then(function () { toast(t('copied')); }); });
      $(panel).find('.pf-cancel2').on('click', function () { post('rdx_pending_cancel', { token: r.token }); $(panel).empty(); });
      $(panel).find('.pf-ok').on('click', function () {
        var words = full ? $('#pf-w1').val() : ($('#pf-w1').val().trim() + ' ' + $('#pf-w2').val().trim()), b = $(this);
        b.addClass('busy').text(t('creating…'));
        post('rdx_profile_confirm', { token: r.token, words: words }).done(function (x) { $(panel).empty(); toast(t('Profile created')); if (onDone) onDone(x.id || x.profile, pass); else refresh(); })
          .fail(function (x) { b.removeClass('busy').text(t('Create profile')); toast(err(x), false); });
      });
    },
    newForm: function () { prof.flow('#kr-profile-panel', {}, null); },
    byId: function (id) { return (M.profiles || []).filter(function (p) { return p.id === id; })[0]; },
    rotate: function (id) {
      var p = prof.byId(id);
      U.confirm(t('Rotate the passphrase of "%s"?', p.name), t('A new passphrase is generated. Each cartridge of this profile switches to it when it is inserted within the next %d hours. Keep the old passphrase until no cartridge is pending any more.', M.cfg.ROTATION_HOURS), function () {
        post('rdx_rotate_start', { profile: id }).done(function (r) { prof.confirmStep('#kr-profile-panel', r, r.passphrase, p.name, function () { refresh(); }); }).fail(function (x) { toast(err(x), false); });
      }, t('Rotate'));
    },
    ask: function (title, text, cb) {
      $('#kr-profile-panel').html('<div class="shive-panel"><h3>' + esc(title) + '</h3><p>' + esc(text) + '</p>' + form([row(t('Passphrase'), '<input type="password" id="pf-ask" style="width:22rem" autocomplete="off">')]) +
        actions(btn(t('OK'), '', 'check', 'pf-ask-ok') + btn(t('Cancel'), '', '', 'pf-ask-no')) + '</div>');
      $('.pf-ask-no').on('click', function () { $('#kr-profile-panel').empty(); });
      $('.pf-ask-ok').on('click', function () { $(this).addClass('busy').text(t('checking…')); cb($('#pf-ask').val()); });
      $('#pf-ask').focus().on('keydown', function (e) { if (e.which === 13) $('.pf-ask-ok').click(); });
    },
    verify: function (id) {
      prof.ask(t('Verify the passphrase of %s', prof.byId(id).name), t('It is checked against the profile\'s verifier and not stored.'), function (v) {
        post('rdx_profile_verify', { profile: id, passphrase: v }).done(function () { $('#kr-profile-panel').empty(); done(t('Correct')); }).fail(function (x) { passFail('#kr-profile-panel', '.pf-ask-ok', t('OK'), '#pf-ask', x); });
      });
    },
    reopen: function (id) {
      prof.ask(t('Reopen the rotation window'), t('Type the current (new) passphrase of "%s".', prof.byId(id).name), function (v) {
        post('rdx_rotate_window', { profile: id, passphrase: v }).done(function () { $('#kr-profile-panel').empty(); done(t('Rotation window open')); }).fail(function (x) { passFail('#kr-profile-panel', '.pf-ask-ok', t('OK'), '#pf-ask', x); });
      });
    },
    closeWindow: function (id) { postThen('rdx_rotate_cancel', { profile: id }, t('Rotation window closed')); },
    makeDefault: function (id) { postThen('rdx_profile_edit', { profile: id, default: 1 }, t('Default profile set')); },
    edit: function (id) {
      var p = prof.byId(id);
      $('#kr-profile-panel').html('<div class="shive-panel"><h3>' + esc(t('Edit %s', p.name)) + '</h3>' + form([
        row(t('Name'), '<input type="text" id="pe-name" maxlength="64" value="' + esc(p.name) + '" style="width:16rem">'),
        row(t('Description'), '<input type="text" id="pe-desc" maxlength="500" style="width:28rem" value="' + esc(p.description) + '">'),
        row(t('Passphrase kept at'), '<input type="text" id="pe-loc" maxlength="200" style="width:28rem" value="' + esc(p.location) + '">')]) +
        actions(btn(t('Save'), '', 'check', 'pe-ok') + btn(t('Cancel'), '', '', 'pe-no')) + '</div>');
      $('.pe-no').on('click', function () { $('#kr-profile-panel').empty(); });
      $('.pe-ok').on('click', function () { post('rdx_profile_edit', { profile: id, name: $('#pe-name').val(), description: $('#pe-desc').val(), location: $('#pe-loc').val() }).done(function () { $('#kr-profile-panel').empty(); done(t('Saved')); }).fail(function (x) { toast(err(x), false); }); });
    },
    del: function (id) { U.confirm(t('Delete profile "%s"?', prof.byId(id).name), t('Its verifier is deleted. Only possible when no cartridge uses it.'), function () { postThen('rdx_profile_delete', { profile: id }, t('Profile deleted')); }, t('Delete')); }
  };

  /* ================================================================ Keyring: cartridge keys */
  var cart = {
    header: function (id) {
      // POST with the token in the X-Shive-Csrf header, like every other call (a plain form POST can
      // only carry it in the body, where Unraid's own request filter may remove it), then hand the
      // answer to the browser as a file. An error comes back as JSON and is shown, not downloaded.
      var tok = window.SHIVE_CSRF || '';
      fetch('/plugins/shive/include/api.php', {
        method: 'POST', credentials: 'same-origin',
        headers: { 'X-Shive-Csrf': tok, 'Content-Type': 'application/x-www-form-urlencoded' },
        body: 'op=rdx_header&cartridge=' + encodeURIComponent(id) + '&csrf_token=' + encodeURIComponent(tok)
      }).then(function (r) {
        if (!r.ok) return r.json().then(function (j) { throw new Error(j && j.error || r.status); }, function () { throw new Error('HTTP ' + r.status); });
        // only the attachment is the header image: an expired session (login page) or a rejected token
        // (empty body) also answers 200 and must not be saved as a header backup
        var m = /filename="([^"]+)"/.exec(r.headers.get('Content-Disposition') || '');
        if (!m || (r.headers.get('Content-Type') || '').indexOf('application/octet-stream') !== 0) throw new Error(t('No header backup was received - reload the page (the session may have expired) and try again.'));
        return r.blob().then(function (b) { return { blob: b, name: m[1] }; });
      }).then(function (f) {
        var a = document.createElement('a');
        a.href = URL.createObjectURL(f.blob); a.download = f.name; a.style.display = 'none';
        document.body.appendChild(a); a.click();
        setTimeout(function () { URL.revokeObjectURL(a.href); a.remove(); }, 1000);
      }).catch(function (e) { toast(String(e && e.message || e), false); });
    },
    rename: function (id) {
      var c = cartById(id);
      swal({ title: t('Rename %s', c.label), text: t('The name changes in Shive now; the label on the cartridge itself follows when its next backup run starts (not at insertion alone). Data and keys stay as they are.'), type: 'input', inputValue: c.label, showCancelButton: true, closeOnConfirm: false, confirmButtonText: t('Rename'), cancelButtonText: t('Cancel') }, function (v) {
        if (v === false) return;
        v = String(v).trim();
        if (v === c.label) { swal.close(); return; }
        post('rdx_cart_rename', { cartridge: id, label: v }).done(function () { swal.close(); done(t('Renamed')); }).fail(function (x) { swal.showInputError(err(x)); });
      });
    },
    act: function (action, id) {
      var c = cartById(id), need = { verify: 1, reprofile: 1, keyfile: 1 }[action];
      var titles = { verify: t('Check the passphrase of %s', c.label), reprofile: t('Assign %s to another profile', c.label), keyfile: t('New key file for %s', c.label), header: t('Renew the header backup of %s', c.label), rotate: t('Switch %s to the rotated passphrase', c.label) };
      var texts = { verify: t('Type the passphrase that should open this cartridge. It is tested against the cartridge itself.'), reprofile: t('Choose the target profile and type its passphrase; it replaces the cartridge\'s passphrase.'), keyfile: t('Only after losing the key store: type the cartridge\'s passphrase. A new key file is created and the lost one stops working.'), header: t('Writes a fresh header backup into the key store.'), rotate: t('Uses the passphrase from the open rotation window.') };
      var rows = [];
      if (action === 'reprofile') rows.push(row(t('Target profile'), '<select id="ca-prof">' + (M.profiles || []).filter(function (p) { return p.id !== c.profile; }).map(function (p) { return '<option value="' + esc(p.id) + '">' + esc(p.name) + '</option>'; }).join('') + '</select>'));
      if (need) rows.push(row(t('Passphrase'), '<input type="password" id="ca-pass" style="width:22rem" autocomplete="off">'));
      $('#kr-cart-panel').html('<div class="shive-panel"><h3>' + esc(titles[action]) + '</h3><p>' + esc(texts[action]) + ' <span class="shive-hint">' + esc(t('The cartridge must be in the dock.')) + '</span></p>' + (rows.length ? form(rows) : '') +
        actions(btn(t('Go'), '', 'check', 'ca-ok') + btn(t('Cancel'), '', '', 'ca-no')) + '</div>');
      $('.ca-no').on('click', function () { $('#kr-cart-panel').empty(); });
      $('.ca-ok').on('click', function () {
        $(this).addClass('busy').text(t('working…'));
        post('rdx_cart_action', { action: action, cartridge: id, profile: $('#ca-prof').val() || '', passphrase: need ? $('#ca-pass').val() : '' })
          .done(function () { $('#kr-cart-panel').empty(); done(action === 'verify' ? t('The passphrase opens %s', c.label) : t('Done')); })
          .fail(function (x) { passFail('#kr-cart-panel', '.ca-ok', t('Go'), '#ca-pass', x); });
      });
    }
  };

  /* ================================================================ Keyring tab */
  var kr = {
    // Unraid 7.4 renders every tab of a page group at once (the others are just hidden), so this
    // init runs on EVERY Shive page view. "The keyring is open" must therefore mean: the Keyring
    // tab is the one on screen - otherwise it blocks every backup while any Shive tab is open.
    init: function () {
      refresh();
      var open = false, last = 0;
      var onScreen = function () { return $('#shive-keyring').is(':visible') && !document.hidden; };
      var tick = function () {
        if (onScreen()) { if (!open || Date.now() - last > 25000) { post('rdx_keyring_ping', {}); last = Date.now(); open = true; } }
        else if (open) { post('rdx_keyring_close', {}); open = false; }
      };
      tick(); setInterval(tick, 3000);
      // best effort when the page goes away; the marker expires after 90 s anyway
      $(window).on('pagehide', function () { if (open) post('rdx_keyring_close', {}); });
    },
    render: function () {
      var ks = M.keystore;
      var h = '<div class="shive-section-head"><h3><i class="fa fa-shield"></i> ' + esc(t('Key store')) + '</h3>' + (ks.path ? btn(t('Move…'), 'ShiveRDX.kr.storeForm()', 'exchange') : '') + '</div>';
      if (ks.path) {
        h += '<div class="shive-store">' + light(ks.level) + ' <span class="shive-mono">' + esc(ks.path) + '</span> <span class="shive-hint">' + esc(t(KS_LONG[ks.level])) + '</span></div>' +
          '<ul class="shive-checks">' + (ks.checks || []).map(function (c) { return '<li>' + light(c.level) + ' ' + esc(c.msg) + '</li>'; }).join('') + '</ul>' +
          ((ks.orphans || []).length ? '<p class="shive-warn"><i class="fa fa-exclamation-triangle"></i> ' + esc(t('Files in the key store that belong to no cartridge any more: %d (%s). They open nothing, but they are secrets.', ks.orphans.length, ks.orphans.join(', '))) + ' ' + btn(t('Delete them'), 'ShiveRDX.kr.orphans()', 'trash') + '</p>' : '');
      } else {
        h += '<p>' + esc(t('No key store yet. It holds the key files that let Shive open cartridges without you, the verifiers of the profiles and the header backups.')) + '</p>';
      }
      h += '<div id="ks-form"' + (ks.path ? ' style="display:none"' : '') + '>' + form([
        row(ks.path ? t('Move to pool') : t('Create on pool'), '<input type="text" id="ks-pool" placeholder="' + esc(t('pool name')) + '" style="width:10rem"> <span class="shive-hint">' + esc(t('or a folder')) + '</span> <input type="text" id="ks-dir" placeholder="/mnt/..." style="width:16rem">',
          t('best: an encrypted pool; it is never exported as a share and never part of Shive\'s snapshots')),
        row('', '<label class="shive-check"><input type="checkbox" id="ks-flash"> ' + esc(t('I accept a key store on the flash drive (stopgap without a pool)')) + '</label>')]) +
        actions(btn(ks.path ? t('Move') : t('Create'), 'ShiveRDX.kr.store(' + (ks.path ? 1 : 0) + ')', 'check') + (ks.path ? btn(t('Cancel'), 'ShiveRDX.kr.storeForm()') : '')) + '</div>';
      $('#kr-store').html(h);
      $('#kr-profiles').html((M.profiles || []).length ? M.profiles.map(function (p) {
        var notes = [];
        if (p.window_until) notes.push('<span class="shive-tag is-ok">' + esc(t('rotation window until %s', new Date(p.window_until * 1000).toLocaleString())) + '</span>');
        if (p.rotation_pending.length) notes.push('<span class="shive-warn">' + esc(t('rotation pending: %s', p.rotation_pending.join(', '))) + '</span>');
        if (!p.verifier) notes.push('<span class="shive-err">' + esc(t('verifier missing')) + '</span>');
        var id = esc(p.id);
        return '<tr><td><b>' + esc(p.name) + '</b>' + (p.default ? ' <span class="shive-tag is-ok">' + esc(t('default')) + '</span>' : '') + (p.description ? '<div class="shive-hint">' + esc(p.description) + '</div>' : '') + (notes.length ? '<div>' + notes.join(' ') + '</div>' : '') + '</td>' +
          '<td>' + esc(p.location || '–') + '</td><td>' + (p.cartridges.map(function (l) { return '<span class="shive-tag">' + esc(l) + '</span>'; }).join(' ') || '–') + '</td>' +
          '<td>' + esc(day(p.created)) + (p.rotated ? '<div class="shive-hint">' + esc(t('rotated %s', day(p.rotated))) + '</div>' : '') + '</td><td>' + (p.verified ? esc(day(p.verified)) : '<span class="shive-warn">' + esc(t('never')) + '</span>') + '</td>' +
          '<td class="shive-nowrap">' + ico('check-circle', t('Verify the passphrase'), 'ShiveRDX.prof.verify(\'' + id + '\')') + menu([
            [t('Edit…'), 'ShiveRDX.prof.edit(\'' + id + '\')'], p.default ? null : [t('Make default'), 'ShiveRDX.prof.makeDefault(\'' + id + '\')'],
            [t('Rotate the passphrase…'), 'ShiveRDX.prof.rotate(\'' + id + '\')'],
            p.rotation_pending.length && !p.window_until ? [t('Reopen the rotation window…'), 'ShiveRDX.prof.reopen(\'' + id + '\')'] : null,
            p.window_until ? [t('Close the rotation window'), 'ShiveRDX.prof.closeWindow(\'' + id + '\')'] : null,
            p.cartridges.length ? null : [t('Delete'), 'ShiveRDX.prof.del(\'' + id + '\')']]) + '</td></tr>';
      }).join('') : '<tr><td colspan="6" class="shive-hint">' + esc(t('No profiles yet.')) + '</td></tr>');
      $('#kr-carts').html(active().length ? active().map(function (c) {
        var id = esc(c.id);
        return '<tr><td><b>' + esc(c.label) + '</b> <span class="shive-mono shive-hint">#' + id + '</span><div class="shive-mono shive-hint">' + esc(c.luks_uuid) + '</div></td>' +
          '<td>' + (c.keyfile ? '<span class="shive-mono">' + esc(c.keyfile) + '</span> <span class="shive-hint">' + esc(t('slot %d', c.keyfile_slot)) + '</span>' : '<span class="shive-err">' + esc(t('missing')) + '</span>') + '</td>' +
          '<td>' + esc(c.profile_name) + ' <span class="shive-hint">' + esc(t('slot %d', c.passphrase_slot)) + '</span><div class="shive-hint">' + esc(t('checked %s', c.verified ? day(c.verified) : t('never'))) + '</div></td>' +
          '<td>' + (c.header_file ? esc(day(c.header.time)) + ' ' + ico('download', t('Download the header backup'), 'ShiveRDX.cart.header(\'' + id + '\')') : '<span class="shive-err">' + esc(t('none')) + '</span>') + '</td>' +
          '<td class="shive-hint">' + c.warnings.map(esc).join('<br>') + '</td>' +
          '<td class="shive-nowrap">' + ico('check-circle', t('Check the passphrase'), 'ShiveRDX.cart.act(\'verify\',\'' + id + '\')') + menu([
            [t('Rename…'), 'ShiveRDX.cart.rename(\'' + id + '\')'],
            [t('Assign to another profile…'), 'ShiveRDX.cart.act(\'reprofile\',\'' + id + '\')'], [t('New key file (after losing the key store)…'), 'ShiveRDX.cart.act(\'keyfile\',\'' + id + '\')'],
            [t('Renew the header backup'), 'ShiveRDX.cart.act(\'header\',\'' + id + '\')'], c.rotation_pending ? [t('Switch to the rotated passphrase now'), 'ShiveRDX.cart.act(\'rotate\',\'' + id + '\')'] : null]) + '</td></tr>';
      }).join('') : '<tr><td colspan="6" class="shive-hint">' + esc(t('No cartridges yet.')) + '</td></tr>');
    },
    storeForm: function () { $('#ks-form').toggle(); },
    orphans: function () {
      U.confirm(t('Delete the files that belong to no cartridge?'), t('Key files and header backups of cartridges that are not registered any more. Do this only when you will not take those cartridges back (for example after losing the configuration, their key files would be the way back).'), function () {
        postThen('rdx_orphans_delete', {}, t('Deleted'));
      }, t('Delete'));
    },
    store: function (move) {
      var pool = $('#ks-pool').val().trim(), dir = $('#ks-dir').val().trim();
      if (!pool && !dir) { toast(t('Give a pool or a folder'), false); return; }
      postThen(move ? 'rdx_store_move' : 'rdx_store_create', { pool: pool, dir: pool ? '' : dir, flash_ok: $('#ks-flash').is(':checked') ? 1 : 0 }, '', function (r) {
        if (move && r.old_snapshots && r.old_snapshots.length) toast(t('Moved. The old location still has snapshots that contain the keys: %s - remove them if you can.', r.old_snapshots.join(', ')), false);
        else toast(move ? t('Key store moved') : t('Key store created'));
        refresh();
      });
    }
  };

  return { rdx: rdx, wiz: wiz, shares: shares, settings: settings, prof: prof, cart: cart, kr: kr };
})();
