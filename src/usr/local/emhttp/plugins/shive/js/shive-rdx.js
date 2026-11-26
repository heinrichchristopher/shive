/* shive – RDX and Keyring tabs. Uses Shive.util from shive.js (loaded by head.php).
   Free text (labels, share names, directories) never goes into an onclick attribute: handlers get
   an index into the last overview or a 6-hex id, and every value shown passes through esc().
   Layout primitives (btn, ico, menu, form …) come from Shive.util, shared with every other tab. */
var ShiveRDX = (function () {
  var U = Shive.util, esc = U.esc, get = U.get, post = U.post, toast = U.toast, ago = U.ago;
  var btn = U.btn, ico = U.ico, menu = U.menu, row = U.row, form = U.form, actions = U.actions;
  var M = null;                       // last 'rdx' overview
  var dirs = [], assignShare = null;
  var BAD = ['brake', 'nospace', 'error', 'interrupted'];

  /* ---------------------------------------------------------------- helpers */
  var err = U.errOf;
  function day(t) { return t ? new Date(t * 1000).toLocaleDateString() : '–'; }
  var LV = { green: 'ok', yellow: 'warn', red: 'err' };
  function light(l, title) { return '<span class="shive-light shive-light-' + (LV[l] || 'off') + '" title="' + esc(title || l) + '"></span>'; }
  function status(s) { return '<span class="shive-badge ' + esc(s) + '">' + esc(s === 'nospace' ? 'no space' : s) + '</span>'; }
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
    init: function () { refresh(); setInterval(function () { if (!$('#rdx-wizard:visible, #rdx-share-form:visible, #rdx-assign:visible, .shive-menu.open, #rdx-settings[open]').length) refresh(); }, 15000); },
    render: function () {
      var ks = M.keystore, run = M.running;
      var chip = function (cls, k, v, js) { return '<span class="shive-chip is-' + cls + '"' + (js ? ' onclick="' + js + '" title="click to change"' : '') + '><span class="shive-chip-k">' + esc(k) + '</span> ' + v + '</span>'; };
      var h = '<div class="shive-chips">' +
        chip(M.enabled ? 'ok' : 'off', 'Automatic backup', M.enabled ? 'on' : 'off', 'ShiveRDX.rdx.enable(' + (M.enabled ? 0 : 1) + ')') +
        chip(M.dock.connected ? 'ok' : (M.dock.byid ? 'err' : 'off'), 'Dock', M.dock.byid ? (M.dock.connected ? 'connected' : 'not connected') : 'not registered') +
        chip(LV[ks.level] || 'off', 'Key store', light(ks.level) + ' ' + esc(ks.path ? { green: 'ok', yellow: 'warning', red: 'blocked' }[ks.level] : 'not set up')) +
        chip(run ? 'run' : 'off', 'Now', run ? esc(label(run.cartridge) + ': ' + run.phase) : 'idle') + '</div>' +
        '<div class="shive-chips-act">' + ico('refresh', 'Refresh', 'ShiveRDX.rdx.refresh()') + btn('Start backup', 'ShiveRDX.rdx.run()', 'play') + btn('Cancel and eject', 'ShiveRDX.rdx.eject()', 'eject') + '</div>';
      $('#rdx-bar').html(h);
      rdx.renderSetup(); rdx.renderAttention(); rdx.renderCarts(); shares.render(); settings.render();
    },
    refresh: function () { refresh(); },
    renderSetup: function () {
      var steps = [];
      if (!M.dock.byid) steps.push('<li>Register the RDX dock ' + btn('Find USB disks', 'ShiveRDX.rdx.dockList()', 'search') + '<div id="rdx-docks"></div></li>');
      if (!M.keystore.path) steps.push('<li>Set up the key store in the <b>Keyring</b> tab.</li>');
      if (!(M.profiles || []).length) steps.push('<li>Create a passphrase profile in the <b>Keyring</b> tab.</li>');
      if (!steps.length && !active().length) steps.push('<li>Insert a blank cartridge and choose <b>Set up a cartridge</b>.</li>');
      var probs = (M.errors || []).length ? '<p class="shive-err"><i class="fa fa-exclamation-triangle"></i> Configuration problems: ' + M.errors.map(esc).join('; ') + '</p>' : '';
      var init = M.init && M.init.phase === 'FAILED' ? '<p class="shive-err">The last setup of ' + esc(M.init.label) + ' failed in ' + esc(M.init.failed_in) + ' - everything was rolled back.</p>' : '';
      $('#rdx-setup').html((steps.length ? '<div class="shive-panel"><h3>Getting started</h3><ol>' + steps.join('') + '</ol></div>' : '') + probs + init);
    },
    dockList: function () {
      busy('#rdx-docks', 'looking…');
      get('rdx_dock_list').done(function (r) {
        var d = (r.devices || []).filter(function (x) { return !x.boot_device; }); rdx._docks = d;
        $('#rdx-docks').html(d.length ? '<table class="shive-table shive-compact">' + d.map(function (x, i) {
          return '<tr><td class="shive-mono">' + esc(x.byid) + '</td><td>' + esc(x.vendor + ' ' + x.model) + '</td><td>' + (x.size ? U.bytes(x.size) : 'no medium') + '</td><td>' + btn('This is the dock', 'ShiveRDX.rdx.register(' + i + ')') + '</td></tr>';
        }).join('') + '</table>' : '<p class="shive-hint">No USB disk found (the Unraid flash drive is never offered).</p>');
      }).fail(function (x) { $('#rdx-docks').html('<p class="shive-err">' + esc(err(x)) + '</p>'); });
    },
    register: function (i) { var d = rdx._docks[i]; U.confirm('Register this dock?', d.byid + '\n\nShive will only ever touch this device.', function () { postThen('rdx_dock_register', { byid: d.byid }, 'Dock registered'); }, 'Register'); },
    enable: function (on) {
      U.confirm(on ? 'Turn automatic backup on?' : 'Turn automatic backup off?', on ? 'Inserting a cartridge into the dock then starts its backup.' : 'Inserting a cartridge no longer starts anything; you can still start a backup here.', function () {
        postThen('rdx_enable', { value: on ? 'yes' : 'no' }, on ? 'Automatic backup is on' : 'Automatic backup is off');
      }, on ? 'Turn on' : 'Turn off');
    },
    run: function () { postThen('rdx_run', {}, 'Backup started for the cartridge in the dock'); },
    eject: function () { U.confirm('Cancel and eject?', 'Stops nothing that is running, but exports and closes whatever is open on the cartridge, then ejects it.', function () { postThen('rdx_eject', {}, 'Ejected'); }, 'Eject'); },
    renderAttention: function () {
      var h = '';
      (M.cartridges || []).forEach(function (c, ci) {
        var r = c.last_run; if (!r || c.state !== 'active') return;
        var bad = BAD.indexOf(r.status) >= 0;
        var orph = (r.orphans || []).filter(function (k) { return (c.orphans_confirmed || []).indexOf(k) < 0; });
        if (!bad && !orph.length) return;
        var why = { brake: 'stopped by the brake', nospace: 'not enough space', error: 'failed', interrupted: 'interrupted' }[r.status];
        h += '<div class="shive-attn"><div class="shive-attn-head"><i class="fa fa-exclamation-triangle"></i> <b>' + esc(c.label) + '</b> ' + (bad ? esc(why) + ' - the cartridge stays in the drive' : 'has orphaned data') +
          ' <span class="shive-hint">' + esc(U.fmtTs(r.finished)) + '</span></div>';
        $.each(r.shares || {}, function (k, s) {
          if (s.status === 'brake' && s.brake) {
            var why2 = [];
            if (s.brake.deleted_pct > 0) why2.push(s.brake.deleted_pct + ' % of the files would be deleted');
            if (s.brake.changed_pct > 0) why2.push(s.brake.changed_pct + ' % of the data would be overwritten');
            var top = (s.brake.top || []).slice(0, 3).map(function (t) { return t.dir; }).join(', ');
            h += '<div class="shive-attn-row"><span><b>' + esc(k) + '</b>: ' + esc(why2.join(', ')) + (top ? ' <span class="shive-hint">(mostly ' + esc(top) + ')</span>' : '') + '</span>' +
              btn('Release once and back up', 'ShiveRDX.rdx.release(' + ci + ',\'' + b64(k) + '\')', 'unlock') + '</div>';
          } else if (s.status === 'error' || s.status === 'nospace') {
            h += '<div class="shive-attn-row"><span><b>' + esc(k) + '</b>: ' + esc(s.status === 'nospace' ? 'not enough space on the cartridge' : 'failed') + '</span></div>';
          }
        });
        orph.forEach(function (k) {
          h += '<div class="shive-attn-row"><span>Orphaned dataset <span class="shive-mono">' + esc(k) + '</span> - its share is no longer on this cartridge</span>' + btn('Delete it on the next backup', 'ShiveRDX.rdx.orphan(' + ci + ',\'' + b64(k) + '\')', 'trash') + '</div>';
        });
        // the rows above already explain each share, and the key store has its chip in the status bar:
        // only show run messages that say something else (prefixes are written by shive-rdx-run)
        var shown = Object.keys(r.shares || {}).map(function (k) { return k + ':'; }).concat(['key store:']);
        var msgs = (r.messages || []).filter(function (m) { return m.level !== 'info' && !shown.some(function (p) { return m.text.indexOf(p) === 0; }); });
        if (msgs.length) h += '<details><summary>More from this run</summary><ul>' + msgs.map(function (m) { return '<li class="' + (m.level === 'warning' ? 'shive-warn' : 'shive-err') + '">' + esc(m.text) + '</li>'; }).join('') + '</ul></details>';
        if (bad) h += '<p class="shive-hint">Fix the cause, then press <b>Start backup</b> - or <b>Cancel and eject</b>.</p>';
        h += '</div>';
      });
      $('#rdx-attention').html(h);
    },
    release: function (ci, k64) {
      var c = M.cartridges[ci], k = unb64(k64);
      U.confirm('Release the brake once?', 'Share "' + k + '" on ' + c.label + ' will be written although the change is unusually large. Only do this if the change was intended.', function () {
        postThen('rdx_release', { cartridge: c.id, share: k }, 'Released - the backup runs now');
      }, 'Release and back up');
    },
    orphan: function (ci, k64) {
      var c = M.cartridges[ci], k = unb64(k64);
      U.confirm('Delete the orphaned dataset?', '"' + k + '" will be destroyed on ' + c.label + ' during its next backup.', function () { postThen('rdx_orphan', { cartridge: c.id, share: k, on: 1 }, 'It will be deleted on the next backup'); }, 'Delete');
    },
    renderCarts: function () {
      var rows = active();
      $('#rdx-carts').html(rows.length ? rows.map(function (c) {
        var r = c.last_run, st = r ? r.status : (c.last_success ? 'ok' : 'new');
        var fp = c.fill_pct, fcls = fp == null ? '' : (fp >= +M.cfg.FILL_STOP ? 'err' : fp >= +M.cfg.FILL_WARN ? 'warn' : 'ok');
        var running = M.running && M.running.cartridge === c.id;
        return '<div class="shive-tile' + (BAD.indexOf(st) >= 0 ? ' is-bad' : (c.warnings.length ? ' is-warn' : '')) + '">' +
          '<div class="shive-tile-head"><span><b>' + esc(c.label) + '</b> <span class="shive-mono shive-hint">#' + esc(c.id) + '</span></span>' +
          '<span>' + (running ? status('running') : status(st)) + ' ' + menu([['Retire…', 'ShiveRDX.rdx.retire(\'' + esc(c.id) + '\')'], ['Download header backup', 'ShiveRDX.cart.header(\'' + esc(c.id) + '\')']]) + '</span></div>' +
          '<div class="shive-tile-row"><span class="shive-hint">Last backup</span><span>' + esc(ago(c.last_success)) + '</span></div>' +
          '<div class="shive-tile-row"><span class="shive-hint">Fill</span><span>' + (fp == null ? '–' : '<span class="shive-bar"><span class="is-' + fcls + '" style="width:' + Math.max(1, Math.min(100, fp)) + '%"></span></span> ' + fp + ' %') + '</span></div>' +
          '<div class="shive-tile-row"><span class="shive-hint">Profile</span><span>' + esc(c.profile_name) + '</span></div>' +
          '<div class="shive-tile-row"><span class="shive-hint">Shares</span><span>' + (c.set_shares.map(function (s) { return '<span class="shive-tag">' + esc(s) + '</span>'; }).join(' ') || '<span class="shive-hint">none</span>') + '</span></div>' +
          (c.warnings.length ? '<div class="shive-tile-warn">' + c.warnings.map(esc).join('<br>') + '</div>' : '') + '</div>';
      }).join('') : '<p class="shive-hint">No cartridges yet.</p>');
    },
    retire: function (id) {
      var c = cartById(id);
      $('#rdx-wizard').html('<h3>Retire ' + esc(c.label) + '</h3><p>The cartridge leaves every set, its key file and header backup are deleted - afterwards only its passphrase opens it. Its directories go to the remaining cartridges of each set on their next backup. A share that would be left without any cartridge must get another one first.</p>' +
        form([row('Also erase it', '<label><input type="checkbox" id="ret-wipe"> wipe the cartridge (it must be in the dock)</label>'),
              row('Type the label', '<input type="text" id="ret-confirm" placeholder="' + esc(c.label) + '" autocomplete="off">', 'to confirm')]) +
        actions(btn('Retire', 'ShiveRDX.rdx.retireGo(\'' + esc(id) + '\')', 'archive', 'danger') + btn('Cancel', 'ShiveRDX.wiz.close()'))).show();
    },
    retireGo: function (id) {
      var conf = $('#ret-confirm').val(), wipe = $('#ret-wipe').is(':checked') ? 1 : 0;
      busy('#rdx-wizard', 'retiring…');
      post('rdx_cart_retire', { cartridge: id, confirm: conf, wipe: wipe }).done(function () { close('#rdx-wizard'); done('Cartridge retired'); }).fail(function (x) { close('#rdx-wizard'); toast(err(x), false); });
    }
  };

  /* ================================================================ cartridge setup wizard */
  var wiz = {
    st: null,
    open: function () {
      wiz.st = { pass: null };
      busy('#rdx-wizard', 'looking at the cartridge in the dock…');
      $.when(get('rdx_inspect'), get('rdx_share_candidates')).done(function (a, b) { wiz.st.insp = a[0]; wiz.st.cand = b[0]; wiz.step1(); })
        .fail(function (x) { $('#rdx-wizard').html('<p class="shive-err">' + esc(err(x)) + '</p>' + actions(btn('Close', 'ShiveRDX.wiz.close()'))); });
    },
    close: function () { if (wiz.st) wiz.st.pass = null; close('#rdx-wizard'); },
    step1: function () {
      var i = wiz.st.insp, h = '<h3>Set up a cartridge <span class="shive-hint">step 1 of 2</span></h3>';
      if (!i.present) { $('#rdx-wizard').html(h + '<p class="shive-warn">' + esc(i.reason) + '</p>' + actions(btn('Look again', 'ShiveRDX.wiz.open()', 'refresh') + btn('Close', 'ShiveRDX.wiz.close()'))); return; }
      var what = { empty: 'blank', foreign: 'contains something else (' + (i.found || []).join(', ') + ') - it will be erased', luks: 'an encrypted container Shive does not know ("' + (i.label || '') + '") - it will be erased', registered: i.state === 'retired' ? 'a retired Shive cartridge (' + i.label + ') - it will be erased' : 'the Shive cartridge ' + i.label };
      var info = '<p><i class="fa fa-hdd-o"></i> In the dock: ' + U.bytes(i.capacity) + ', ' + esc(what[i.content] || i.content) + (i.smart ? ' · SMART ' + esc(i.smart) : '') + '</p>';
      if (i.content === 'registered' && i.state !== 'retired') { $('#rdx-wizard').html(h + info + '<p class="shive-err">An active cartridge is never overwritten here. Retire it first if you want to reuse it.</p>' + actions(btn('Close', 'ShiveRDX.wiz.close()'))); return; }
      var opts = (M.shares || []).map(function (s, k) { return '<label class="shive-check"><input type="checkbox" class="wz-share" value="' + k + '"> ' + esc(s.key) + ' <span class="shive-hint">(' + esc(s.labels.join(', ') || 'no cartridge yet') + ')</span></label>'; }).join('');
      $('#rdx-wizard').html(h + info + form([
        row('Label', '<input type="text" id="wz-label" maxlength="47" placeholder="e.g. photos-1" style="width:14rem">', 'letters, digits, . _ -  - goes on the sticker'),
        row('Existing shares', (opts || '<span class="shive-hint">none yet</span>') + '<div class="shive-hint">A share that is already on other cartridges is spread over the set.</div>'),
        row('New share', '<input type="text" id="wz-nkey" placeholder="name, e.g. photos" style="width:12rem"> from ' + wiz.sourceSelect('wz-nsrc')),
        row('Passphrase profile', '<select id="wz-prof">' + (M.profiles || []).map(function (p) { return '<option value="' + esc(p.id) + '"' + (p.default ? ' selected' : '') + '>' + esc(p.name) + '</option>'; }).join('') + '</select> ' +
          '<input type="password" id="wz-pass" placeholder="its passphrase" style="width:20rem" autocomplete="off"> ' + btn('New profile just for this cartridge', 'ShiveRDX.wiz.ownProfile()', 'plus'),
          'tested against the profile before anything is erased')]) +
        '<div id="wz-prof-panel"></div>' + actions(btn('Next', 'ShiveRDX.wiz.step2()', 'arrow-right') + btn('Cancel', 'ShiveRDX.wiz.close()')));
    },
    sourceSelect: function (id) {
      var c = (wiz.st && wiz.st.cand) || { zfs: [], paths: [] };
      return '<select id="' + id + '"><option value="">-</option><optgroup label="ZFS datasets (backed up from a snapshot)">' +
        c.zfs.map(function (d) { return '<option value="zfs:' + esc(d) + '">' + esc(d) + '</option>'; }).join('') + '</optgroup><optgroup label="Folders without ZFS (copied live)">' +
        c.paths.map(function (d) { return '<option value="path:' + esc(d) + '">' + esc(d) + '</option>'; }).join('') + '</optgroup></select>';
    },
    ownProfile: function () {
      var lbl = $('#wz-label').val() || 'cartridge';
      prof.flow('#wz-prof-panel', { name: lbl }, function (id, pass) {
        load().then(function () { wiz.st.pass = pass; $('#wz-prof').html('<option value="' + esc(id) + '" selected>' + esc(lbl) + ' (new)</option>'); $('#wz-pass').val('').attr('placeholder', 'using the new passphrase').prop('disabled', true); });
      });
    },
    step2: function () {
      var lbl = $('#wz-label').val().trim(), s = wiz.st;
      if (!/^[A-Za-z0-9][A-Za-z0-9._-]{0,46}$/.test(lbl)) { toast('Label: 1-47 characters, letters, digits and . _ -', false); return; }
      s.label = lbl; s.profile = $('#wz-prof').val(); if (!s.pass) s.pass = $('#wz-pass').val();
      if (!s.pass) { toast('The passphrase of the profile is needed', false); return; }
      s.shares = $('.wz-share:checked').map(function () { return M.shares[+this.value].key; }).get();
      s.newShares = {};
      var nk = $('#wz-nkey').val().trim(), ns = $('#wz-nsrc').val();
      if (nk || ns) {
        if (!nk || !ns) { toast('A new share needs a name and a source', false); return; }
        var t = ns.split(':')[0], v = ns.substring(t.length + 1);
        s.newShares[nk] = t === 'zfs' ? { type: 'zfs', dataset: v } : { type: 'path', path: v };
      }
      var all = s.shares.concat(Object.keys(s.newShares));
      $('#rdx-wizard').html('<h3>Set up ' + esc(lbl) + ' <span class="shive-hint">step 2 of 2</span></h3>' + form([
        row('Cartridge', U.bytes(s.insp.capacity) + ' in the dock - <b>everything on it is erased</b>'),
        row('Shares', all.map(esc).join(', ') || '<span class="shive-hint">none yet (add them later)</span>'),
        row('Profile', esc($('#wz-prof option:selected').text())),
        row('Type the label', '<input type="text" id="wz-confirm" placeholder="' + esc(lbl) + '" autocomplete="off">', 'to erase the cartridge and set it up')]) +
        actions(btn('Erase and set up', 'ShiveRDX.wiz.go()', 'check', 'danger') + btn('Back', 'ShiveRDX.wiz.step1()') + btn('Cancel', 'ShiveRDX.wiz.close()')));
    },
    go: function () {
      var s = wiz.st, conf = $('#wz-confirm').val();
      if (conf !== s.label) { toast('Type the label exactly to confirm', false); return; }
      busy('#rdx-wizard', 'setting up ' + s.label + ' - partitioning, encrypting, creating the pool… this takes a minute');
      post('rdx_cart_init', { label: s.label, confirm: conf, profile: s.profile, passphrase: s.pass, shares: JSON.stringify(s.shares), new_shares: JSON.stringify(s.newShares) })
        .done(function (r) {
          s.pass = null;
          $('#rdx-wizard').html('<h3><i class="fa fa-check shive-ok"></i> ' + esc(r.label) + ' is ready</h3>' + form([row('Sticker', '<span class="shive-mono">' + esc(r.sticker) + '</span>'), row('LUKS UUID', '<span class="shive-mono">' + esc(r.luks_uuid) + '</span>')]) +
            '<p class="shive-hint">Keep a copy of the header backup away from the server. It is useless without the passphrase, but it can repair a damaged cartridge.</p>' +
            actions(btn('Download header backup', 'ShiveRDX.cart.header(\'' + esc(r.id) + '\')', 'download') + '<label class="shive-check"><input type="checkbox" id="wz-first" checked> start the first backup now</label>' + btn('Done', 'ShiveRDX.wiz.finish()', 'check'))).show();
          refresh();
        }).fail(function (x) { s.pass = null; $('#rdx-wizard').html('<p class="shive-err">' + esc(err(x)) + '</p><p class="shive-hint">Nothing was registered; whatever was done on the cartridge was rolled back.</p>' + actions(btn('Close', 'ShiveRDX.wiz.close()'))); });
    },
    finish: function () { var first = $('#wz-first').is(':checked'); wiz.close(); if (first) rdx.run(); else refresh(); }
  };

  /* ================================================================ shares + assignment table */
  var shares = {
    render: function () {
      $('#rdx-shares').html((M.shares || []).length ? M.shares.map(function (s, i) {
        var src = s.source.type === 'zfs' ? '<span class="shive-mono">' + esc(s.source.dataset) + '</span>' : '<span class="shive-mono">' + esc(s.source.path) + '</span> <span class="shive-tag" title="no ZFS snapshot: copied live, in passes">live</span>';
        var b = s.brake, act = function (a) { return a === 'warn' ? ' <span class="shive-hint">(warn)</span>' : ''; };
        var last = s.cartridges.map(function (c) { return esc(label(c)) + ' <span class="shive-hint">' + esc(ago((s.last || {})[c])) + '</span>'; }).join('<br>');
        var multi = s.cartridges.length > 1, nAs = Object.keys(s.assign).length, nHo = Object.keys(s.handover).length;
        return '<tr><td><b>' + esc(s.key) + '</b></td><td>' + src + '</td><td>' + s.labels.map(function (l) { return '<span class="shive-tag">' + esc(l) + '</span>'; }).join(' ') +
          (multi ? '<div class="shive-hint">' + nAs + ' directories' + (nHo ? ', ' + nHo + ' moving' : '') + '</div>' : '') + '</td>' +
          '<td>' + b.delete_pct + ' %' + act(b.delete_action) + ' / ' + b.change_pct + ' %' + act(b.change_action) + '</td><td>' + last + '</td>' +
          '<td class="shive-nowrap">' + ico('pencil', 'Edit', 'ShiveRDX.shares.editForm(' + i + ')') + (multi ? ico('sitemap', 'Directories', 'ShiveRDX.shares.assign(' + i + ')') : '') + ico('trash', 'Remove', 'ShiveRDX.shares.remove(' + i + ')') + '</td></tr>';
      }).join('') : '<tr><td colspan="6" class="shive-hint">No shares yet - add one, or create it while setting up a cartridge.</td></tr>');
    },
    form: function (s, i) {
      var carts = active().map(function (c) { return '<label class="shive-check"><input type="checkbox" class="sf-cart" value="' + esc(c.id) + '"' + (s && s.cartridges.indexOf(c.id) >= 0 ? ' checked' : '') + '> ' + esc(c.label) + '</label>'; }).join('');
      var b = s ? s.brake : { delete_pct: M.cfg.BRAKE_DELETE_PCT, change_pct: M.cfg.BRAKE_CHANGE_PCT, delete_action: 'stop', change_action: 'stop' };
      var act = function (id, v) { return '<select id="' + id + '"><option value="stop"' + (v === 'stop' ? ' selected' : '') + '>stop</option><option value="warn"' + (v === 'warn' ? ' selected' : '') + '>warn only</option></select>'; };
      var rows = s ? [] : [row('Name on the cartridge', '<input type="text" id="sf-key" placeholder="e.g. photos or home/alice" style="width:16rem">', '1-3 path parts, letters, digits and _ . : -'), row('Source', wiz.sourceSelect('sf-src'))];
      rows.push(row('Cartridges', (carts || '<span class="shive-hint">set up a cartridge first</span>') + '<div class="shive-hint">Several cartridges form a set; each top-level directory goes to one of them.</div>'));
      rows.push(row('Brake: deleted files', 'over <input type="number" id="sf-dp" min="0" max="100" value="' + b.delete_pct + '" style="width:4.5rem"> % ' + act('sf-da', b.delete_action)));
      rows.push(row('Brake: changed data', 'over <input type="number" id="sf-cp" min="0" max="100" value="' + b.change_pct + '" style="width:4.5rem"> % ' + act('sf-ca', b.change_action)));
      rows.push(row('Large files', '<label class="shive-check"><input type="checkbox" id="sf-inplace"' + (s && s.inplace ? ' checked' : '') + '> update in place</label>', 'saves space for big, often changed files such as VM images'));
      $('#rdx-share-form').html('<h3>' + (s ? 'Edit ' + esc(s.key) : 'Add a share') + '</h3>' + form(rows) +
        actions(btn('Save', 'ShiveRDX.shares.save(' + (s ? i : -1) + ')', 'check') + btn('Cancel', 'ShiveRDX.shares.close()'))).show();
    },
    addForm: function () { (wiz.st && wiz.st.cand ? $.Deferred().resolve() : get('rdx_share_candidates').then(function (r) { wiz.st = $.extend(wiz.st || {}, { cand: r }); })).then(function () { shares.form(null); }); },
    editForm: function (i) { shares.form(M.shares[i], i); },
    close: function () { close('#rdx-share-form'); },
    save: function (i) {
      var brake = { delete_pct: +$('#sf-dp').val(), change_pct: +$('#sf-cp').val(), delete_action: $('#sf-da').val(), change_action: $('#sf-ca').val() };
      var carts = $('.sf-cart:checked').map(function () { return this.value; }).get();
      if (i < 0) {
        var src = $('#sf-src').val() || '', t = src.split(':')[0], v = src.substring(t.length + 1);
        var sh = { key: $('#sf-key').val().trim(), source: t === 'zfs' ? { type: 'zfs', dataset: v } : { type: 'path', path: v }, cartridges: carts, brake: brake, inplace: $('#sf-inplace').is(':checked') };
        postThen('rdx_share_add', { share: JSON.stringify(sh) }, '', function () { shares.close(); done('Share added'); });
      } else {
        postThen('rdx_share_edit', { share: M.shares[i].key, changes: JSON.stringify({ brake: brake, cartridges: carts, inplace: $('#sf-inplace').is(':checked') }) }, '', function () { shares.close(); done('Saved'); });
      }
    },
    remove: function (i) {
      var s = M.shares[i];
      U.confirm('Remove share "' + s.key + '"?', 'It is no longer backed up. Its data stays on the cartridges as an orphaned dataset until you confirm the deletion after the next backup.', function () { postThen('rdx_share_remove', { share: s.key }, 'Share removed'); }, 'Remove');
    },
    assign: function (i) {
      assignShare = M.shares[i];
      busy('#rdx-assign', 'reading the share…');
      get('rdx_share_dirs', { share: assignShare.key }).done(function (r) {
        dirs = r.dirs || [];
        var opt = function (sel) { return assignShare.cartridges.map(function (c) { return '<option value="' + esc(c) + '"' + (sel === c ? ' selected' : '') + '>' + esc(label(c)) + '</option>'; }).join(''); };
        $('#rdx-assign').html('<h3>Directories of ' + esc(assignShare.key) + '</h3><p class="shive-hint">Each top-level directory belongs to exactly one cartridge; loose files go to the first cartridge of the set. A moved directory stays on its old cartridge until the new one has backed it up. Split a directory that is too big for one cartridge.</p>' +
          '<table class="shive-table shive-compact"><thead><tr><th>Directory</th><th>Cartridge</th><th></th></tr></thead><tbody>' + dirs.map(function (d, j) {
            if (d.split) return '<tr><td class="shive-mono"><b>' + esc(d.key) + '/</b></td><td class="shive-hint">split by subdirectory</td><td>' + btn('Join', 'ShiveRDX.shares.split(' + j + ',0)') + '</td></tr>';
            var deep = d.key.indexOf('/') >= 0;
            return '<tr><td class="shive-mono">' + (deep ? '&nbsp;&nbsp;&nbsp;' : '') + esc(d.key) + '</td><td><select onchange="ShiveRDX.shares.move(' + j + ',this.value)">' + (d.cartridge ? '' : '<option value="">(new - next backup decides)</option>') + opt(d.cartridge) + '</select>' +
              (d.handover ? ' <span class="shive-tag">moving from ' + esc(label(d.handover.from)) + ' · ' + esc(d.handover.state) + '</span>' : '') + '</td><td>' + (deep ? '' : btn('Split', 'ShiveRDX.shares.split(' + j + ',1)')) + '</td></tr>';
          }).join('') + '</tbody></table>' + actions(btn('Close', 'ShiveRDX.shares.closeAssign()')));
      }).fail(function (x) { $('#rdx-assign').html('<p class="shive-err">' + esc(err(x)) + '</p>' + actions(btn('Close', 'ShiveRDX.shares.closeAssign()'))); });
    },
    closeAssign: function () { close('#rdx-assign'); refresh(); },
    reopen: function () { load().then(function () { shares.assign(M.shares.map(function (s) { return s.key; }).indexOf(assignShare.key)); }); },
    move: function (j, cid) { if (cid) post('rdx_assign', { share: assignShare.key, dir: dirs[j].key, cartridge: cid }).done(shares.reopen).fail(function (x) { toast(err(x), false); }); },
    split: function (j, on) { post('rdx_split', { share: assignShare.key, dir: dirs[j].key, on: on }).done(shares.reopen).fail(function (x) { toast(err(x), false); }); }
  };

  /* ================================================================ RDX settings */
  var settings = {
    fields: [['FILL_WARN', 'Warn above', '%', 'forecast fill level: the set needs another cartridge soon'], ['FILL_STOP', 'No backup above', '%', 'forecast fill level of a cartridge'],
             ['BRAKE_DELETE_PCT', 'Brake default: deleted files', '%', 'for new shares'], ['BRAKE_CHANGE_PCT', 'Brake default: changed data', '%', 'for new shares'],
             ['SCRUB_EVERY_RUNS', 'Scrub every', 'backups', '0 = never by count'], ['SCRUB_MAX_DAYS', 'Scrub at least every', 'days', '0 = never by age'],
             ['REMIND_DAYS', 'Remind after', 'days not inserted', '0 = no reminders'], ['ROTATION_HOURS', 'Rotation window', 'hours', 'the new passphrase stays in RAM this long'],
             ['VERIFY_MONTHS', 'Ask to verify passphrases after', 'months', ''], ['LIVE_MAX_PASSES', 'Copy passes without ZFS', 'at most', 'until nothing changes'],
             ['ALTROOT', 'Mount point while backing up', '', '']],
    render: function () {
      var was = $('#rdx-settings').prop('open');
      $('#rdx-settings').html('<summary><h3><i class="fa fa-sliders"></i> Settings</h3></summary><div class="shive-settings">' + settings.fields.map(function (f) {
        return '<div class="shive-setting"><label for="rs-' + f[0] + '" title="' + esc(f[3]) + '">' + esc(f[1]) + '</label><span class="shive-nowrap"><input type="text" id="rs-' + f[0] + '" value="' + esc(M.cfg[f[0]]) + '" class="' + (f[0] === 'ALTROOT' ? 'wide' : 'num') + '"> <span class="shive-hint">' + esc(f[2]) + '</span></span></div>';
      }).join('') + '</div>' + actions(btn('Apply', 'ShiveRDX.settings.save()', 'check') + '<span id="rs-msg" class="shive-hint"></span>')).prop('open', !!was);
    },
    save: function () {
      var c = {}; settings.fields.forEach(function (f) { c[f[0]] = $('#rs-' + f[0]).val(); });
      post('rdx_cfg_save', { config: JSON.stringify(c) }).done(function () { $('#rs-msg').removeClass('shive-err').text('saved'); load(); }).fail(function (x) { $('#rs-msg').addClass('shive-err').text(err(x)); });
    }
  };

  /* ================================================================ Keyring: profiles (also used by the wizard) */
  var prof = {
    // flow(panel, preset, onDone(id, passphrase)): new profile -> passphrase shown once -> two words -> created
    flow: function (panel, preset, onDone) {
      preset = preset || {};
      $(panel).html('<div class="shive-panel"><h3>New passphrase profile</h3>' + form([
        row('Name', '<input type="text" id="pf-name" maxlength="64" value="' + esc(preset.name || '') + '" style="width:16rem">'),
        row('Description', '<input type="text" id="pf-desc" maxlength="500" style="width:28rem" placeholder="e.g. kept only by them">'),
        row('Passphrase kept at', '<input type="text" id="pf-loc" maxlength="200" style="width:28rem" placeholder="e.g. Password manager > Private > Shive RDX - ' + esc(preset.name || 'name') + '">', 'shown on the emergency sheet and on every cartridge - never the passphrase'),
        row('Passphrase', '<label class="shive-check"><input type="radio" name="pf-mode" value="gen" checked> generate ' + M.words + ' words (recommended)</label><label class="shive-check"><input type="radio" name="pf-mode" value="own"> my own:</label> <input type="password" id="pf-own" style="width:20rem" autocomplete="off">')]) +
        actions(btn('Continue', '', 'arrow-right', 'pf-go') + btn('Cancel', '', '', 'pf-cancel')) + '</div>').show();
      $(panel).find('.pf-cancel').on('click', function () { $(panel).empty(); });
      $(panel).find('.pf-go').on('click', function () {
        var own = $(panel).find('input[name=pf-mode]:checked').val() === 'own', pass = own ? $('#pf-own').val() : '';
        if (own && !pass) { toast('Type your passphrase', false); return; }
        post('rdx_profile_new', { name: $('#pf-name').val(), description: $('#pf-desc').val(), location: $('#pf-loc').val(), passphrase: pass })
          .done(function (r) { prof.confirmStep(panel, r, own ? pass : r.passphrase, $('#pf-name').val(), onDone); }).fail(function (x) { toast(err(x), false); });
      });
    },
    confirmStep: function (panel, r, pass, name, onDone) {
      var full = r.confirm === 'full';
      var show = r.passphrase ? '<p><b>This is the only time the passphrase is shown.</b> Store it now in your password manager, e.g. as <span class="shive-mono">Shive RDX – ' + esc(name) + '</span>, and optionally on paper, apart from the cartridges.</p>' +
        '<div class="shive-pass">' + esc(r.passphrase) + '</div>' + actions(btn('Copy', '', 'clipboard', 'pf-copy')) : '';
      var warn = (r.warnings || []).length ? '<p class="shive-warn">' + r.warnings.map(esc).join('<br>') + '</p>' : '';
      $(panel).html('<div class="shive-panel"><h3>Confirm the passphrase</h3>' + show + warn +
        '<p class="shive-hint"><i class="fa fa-info-circle"></i> Keep the emergency access to your password manager (emergency kit, recovery codes) somewhere that does not depend on this server.</p>' +
        form([row(full ? 'Type the whole passphrase' : 'Type word ' + r.confirm[0] + ' and word ' + r.confirm[1],
          full ? '<input type="password" id="pf-w1" style="width:22rem" autocomplete="off">' : '<input type="text" id="pf-w1" style="width:10rem" autocomplete="off"> <input type="text" id="pf-w2" style="width:10rem" autocomplete="off">')]) +
        actions(btn('Create profile', '', 'check', 'pf-ok') + btn('Cancel', '', '', 'pf-cancel2')) + '</div>');
      $(panel).find('.pf-copy').on('click', function () { if (navigator.clipboard) navigator.clipboard.writeText(r.passphrase).then(function () { toast('copied'); }); });
      $(panel).find('.pf-cancel2').on('click', function () { post('rdx_pending_cancel', { token: r.token }); $(panel).empty(); });
      $(panel).find('.pf-ok').on('click', function () {
        var words = full ? $('#pf-w1').val() : ($('#pf-w1').val().trim() + ' ' + $('#pf-w2').val().trim()), b = $(this);
        b.addClass('busy').text('creating…');
        post('rdx_profile_confirm', { token: r.token, words: words }).done(function (x) { $(panel).empty(); toast('Profile created'); if (onDone) onDone(x.id || x.profile, pass); else refresh(); })
          .fail(function (x) { b.removeClass('busy').text('Create profile'); toast(err(x), false); });
      });
    },
    newForm: function () { prof.flow('#kr-profile-panel', {}, null); },
    byId: function (id) { return (M.profiles || []).filter(function (p) { return p.id === id; })[0]; },
    rotate: function (id) {
      var p = prof.byId(id);
      U.confirm('Rotate the passphrase of "' + p.name + '"?', 'A new passphrase is generated. Each cartridge of this profile switches to it when it is inserted within the next ' + M.cfg.ROTATION_HOURS + ' hours. Keep the old passphrase until no cartridge is pending any more.', function () {
        post('rdx_rotate_start', { profile: id }).done(function (r) { prof.confirmStep('#kr-profile-panel', r, r.passphrase, p.name, function () { refresh(); }); }).fail(function (x) { toast(err(x), false); });
      }, 'Rotate');
    },
    ask: function (title, text, cb) {
      $('#kr-profile-panel').html('<div class="shive-panel"><h3>' + esc(title) + '</h3><p>' + esc(text) + '</p>' + form([row('Passphrase', '<input type="password" id="pf-ask" style="width:22rem" autocomplete="off">')]) +
        actions(btn('OK', '', 'check', 'pf-ask-ok') + btn('Cancel', '', '', 'pf-ask-no')) + '</div>');
      $('.pf-ask-no').on('click', function () { $('#kr-profile-panel').empty(); });
      $('.pf-ask-ok').on('click', function () { $(this).addClass('busy').text('checking…'); cb($('#pf-ask').val()); });
    },
    verify: function (id) {
      prof.ask('Verify the passphrase of ' + prof.byId(id).name, 'It is checked against the profile\'s verifier and not stored.', function (v) {
        post('rdx_profile_verify', { profile: id, passphrase: v }).done(function () { $('#kr-profile-panel').empty(); done('Correct'); }).fail(function (x) { $('#kr-profile-panel').empty(); toast(x.status === 409 ? 'That is not the passphrase of this profile' : err(x), false); });
      });
    },
    reopen: function (id) {
      prof.ask('Reopen the rotation window', 'Type the current (new) passphrase of "' + prof.byId(id).name + '".', function (v) {
        post('rdx_rotate_window', { profile: id, passphrase: v }).done(function () { $('#kr-profile-panel').empty(); done('Rotation window open'); }).fail(function (x) { $('#kr-profile-panel').empty(); toast(x.status === 409 ? 'That is not the current passphrase' : err(x), false); });
      });
    },
    closeWindow: function (id) { postThen('rdx_rotate_cancel', { profile: id }, 'Rotation window closed'); },
    makeDefault: function (id) { postThen('rdx_profile_edit', { profile: id, default: 1 }, 'Default profile set'); },
    edit: function (id) {
      var p = prof.byId(id);
      $('#kr-profile-panel').html('<div class="shive-panel"><h3>Edit ' + esc(p.name) + '</h3>' + form([
        row('Name', '<input type="text" id="pe-name" maxlength="64" value="' + esc(p.name) + '" style="width:16rem">'),
        row('Description', '<input type="text" id="pe-desc" maxlength="500" style="width:28rem" value="' + esc(p.description) + '">'),
        row('Passphrase kept at', '<input type="text" id="pe-loc" maxlength="200" style="width:28rem" value="' + esc(p.location) + '">')]) +
        actions(btn('Save', '', 'check', 'pe-ok') + btn('Cancel', '', '', 'pe-no')) + '</div>');
      $('.pe-no').on('click', function () { $('#kr-profile-panel').empty(); });
      $('.pe-ok').on('click', function () { post('rdx_profile_edit', { profile: id, name: $('#pe-name').val(), description: $('#pe-desc').val(), location: $('#pe-loc').val() }).done(function () { $('#kr-profile-panel').empty(); done('Saved'); }).fail(function (x) { toast(err(x), false); }); });
    },
    del: function (id) { U.confirm('Delete profile "' + prof.byId(id).name + '"?', 'Its verifier is deleted. Only possible when no cartridge uses it.', function () { postThen('rdx_profile_delete', { profile: id }, 'Profile deleted'); }, 'Delete'); }
  };

  /* ================================================================ Keyring: cartridge keys */
  var cart = {
    header: function (id) {
      // a download is a normal form POST (with the CSRF token) so the browser saves the file
      var f = $('<form method="POST" action="/plugins/shive/include/api.php" style="display:none"></form>');
      f.append($('<input name="op">').val('rdx_header')).append($('<input name="cartridge">').val(id)).append($('<input name="csrf_token">').val(window.SHIVE_CSRF || ''));
      $('body').append(f); f.submit(); setTimeout(function () { f.remove(); }, 1000);
    },
    act: function (action, id) {
      var c = cartById(id), need = { verify: 1, reprofile: 1, keyfile: 1 }[action];
      var titles = { verify: 'Check the passphrase of ' + c.label, reprofile: 'Assign ' + c.label + ' to another profile', keyfile: 'New key file for ' + c.label, header: 'Renew the header backup of ' + c.label, rotate: 'Switch ' + c.label + ' to the rotated passphrase' };
      var texts = { verify: 'Type the passphrase that should open this cartridge. It is tested against the cartridge itself.', reprofile: 'Choose the target profile and type its passphrase; it replaces the cartridge\'s passphrase.', keyfile: 'Only after losing the key store: type the cartridge\'s passphrase. A new key file is created and the lost one stops working.', header: 'Writes a fresh header backup into the key store.', rotate: 'Uses the passphrase from the open rotation window.' };
      var rows = [];
      if (action === 'reprofile') rows.push(row('Target profile', '<select id="ca-prof">' + (M.profiles || []).filter(function (p) { return p.id !== c.profile; }).map(function (p) { return '<option value="' + esc(p.id) + '">' + esc(p.name) + '</option>'; }).join('') + '</select>'));
      if (need) rows.push(row('Passphrase', '<input type="password" id="ca-pass" style="width:22rem" autocomplete="off">'));
      $('#kr-cart-panel').html('<div class="shive-panel"><h3>' + esc(titles[action]) + '</h3><p>' + esc(texts[action]) + ' <span class="shive-hint">The cartridge must be in the dock.</span></p>' + (rows.length ? form(rows) : '') +
        actions(btn('Go', '', 'check', 'ca-ok') + btn('Cancel', '', '', 'ca-no')) + '</div>');
      $('.ca-no').on('click', function () { $('#kr-cart-panel').empty(); });
      $('.ca-ok').on('click', function () {
        $(this).addClass('busy').text('working…');
        post('rdx_cart_action', { action: action, cartridge: id, profile: $('#ca-prof').val() || '', passphrase: need ? $('#ca-pass').val() : '' })
          .done(function () { $('#kr-cart-panel').empty(); done(action === 'verify' ? 'The passphrase opens ' + c.label : 'Done'); })
          .fail(function (x) { $('#kr-cart-panel').empty(); toast(x.status === 409 ? 'That passphrase does not fit' : err(x), false); });
      });
    }
  };

  /* ================================================================ Keyring tab */
  var kr = {
    init: function () { refresh(); var ping = function () { post('rdx_keyring_ping', {}); }; ping(); setInterval(ping, 30000); },
    render: function () {
      var ks = M.keystore;
      var h = '<div class="shive-section-head"><h3><i class="fa fa-shield"></i> Key store</h3>' + (ks.path ? btn(ks.path ? 'Move…' : 'Create…', 'ShiveRDX.kr.storeForm()', 'exchange') : '') + '</div>';
      if (ks.path) {
        h += '<div class="shive-store">' + light(ks.level) + ' <span class="shive-mono">' + esc(ks.path) + '</span> <span class="shive-hint">' + esc({ green: 'all checks passed', yellow: 'backups run, with a warning', red: 'no backups until this is fixed' }[ks.level]) + '</span></div>' +
          '<ul class="shive-checks">' + (ks.checks || []).map(function (c) { return '<li>' + light(c.level) + ' ' + esc(c.msg) + '</li>'; }).join('') + '</ul>';
      } else {
        h += '<p>No key store yet. It holds the key files that let Shive open cartridges without you, the verifiers of the profiles and the header backups.</p>';
      }
      h += '<div id="ks-form"' + (ks.path ? ' style="display:none"' : '') + '>' + form([
        row(ks.path ? 'Move to pool' : 'Create on pool', '<input type="text" id="ks-pool" placeholder="pool name" style="width:10rem"> <span class="shive-hint">or a folder</span> <input type="text" id="ks-dir" placeholder="/mnt/..." style="width:16rem">',
          'best: an encrypted pool; it is never exported as a share and never part of Shive\'s snapshots'),
        row('', '<label class="shive-check"><input type="checkbox" id="ks-flash"> I accept a key store on the flash drive (stopgap without a pool)</label>')]) +
        actions(btn(ks.path ? 'Move' : 'Create', 'ShiveRDX.kr.store(' + (ks.path ? 1 : 0) + ')', 'check') + (ks.path ? btn('Cancel', 'ShiveRDX.kr.storeForm()') : '')) + '</div>';
      $('#kr-store').html(h);
      $('#kr-profiles').html((M.profiles || []).length ? M.profiles.map(function (p) {
        var notes = [];
        if (p.window_until) notes.push('<span class="shive-tag is-ok">rotation window until ' + esc(new Date(p.window_until * 1000).toLocaleString()) + '</span>');
        if (p.rotation_pending.length) notes.push('<span class="shive-warn">rotation pending: ' + p.rotation_pending.map(esc).join(', ') + '</span>');
        if (!p.verifier) notes.push('<span class="shive-err">verifier missing</span>');
        var id = esc(p.id);
        return '<tr><td><b>' + esc(p.name) + '</b>' + (p.default ? ' <span class="shive-tag is-ok">default</span>' : '') + (p.description ? '<div class="shive-hint">' + esc(p.description) + '</div>' : '') + (notes.length ? '<div>' + notes.join(' ') + '</div>' : '') + '</td>' +
          '<td>' + esc(p.location || '–') + '</td><td>' + (p.cartridges.map(function (l) { return '<span class="shive-tag">' + esc(l) + '</span>'; }).join(' ') || '–') + '</td>' +
          '<td>' + esc(day(p.created)) + (p.rotated ? '<div class="shive-hint">rotated ' + esc(day(p.rotated)) + '</div>' : '') + '</td><td>' + (p.verified ? esc(day(p.verified)) : '<span class="shive-warn">never</span>') + '</td>' +
          '<td class="shive-nowrap">' + ico('check-circle', 'Verify the passphrase', 'ShiveRDX.prof.verify(\'' + id + '\')') + menu([
            ['Edit…', 'ShiveRDX.prof.edit(\'' + id + '\')'], p.default ? null : ['Make default', 'ShiveRDX.prof.makeDefault(\'' + id + '\')'],
            ['Rotate the passphrase…', 'ShiveRDX.prof.rotate(\'' + id + '\')'],
            p.rotation_pending.length && !p.window_until ? ['Reopen the rotation window…', 'ShiveRDX.prof.reopen(\'' + id + '\')'] : null,
            p.window_until ? ['Close the rotation window', 'ShiveRDX.prof.closeWindow(\'' + id + '\')'] : null,
            p.cartridges.length ? null : ['Delete', 'ShiveRDX.prof.del(\'' + id + '\')']]) + '</td></tr>';
      }).join('') : '<tr><td colspan="6" class="shive-hint">No profiles yet.</td></tr>');
      $('#kr-carts').html(active().length ? active().map(function (c) {
        var id = esc(c.id);
        return '<tr><td><b>' + esc(c.label) + '</b> <span class="shive-mono shive-hint">#' + id + '</span><div class="shive-mono shive-hint">' + esc(c.luks_uuid) + '</div></td>' +
          '<td>' + (c.keyfile ? '<span class="shive-mono">' + esc(c.keyfile) + '</span> <span class="shive-hint">slot ' + c.keyfile_slot + '</span>' : '<span class="shive-err">missing</span>') + '</td>' +
          '<td>' + esc(c.profile_name) + ' <span class="shive-hint">slot ' + c.passphrase_slot + '</span><div class="shive-hint">checked ' + esc(c.verified ? day(c.verified) : 'never') + '</div></td>' +
          '<td>' + (c.header_file ? esc(day(c.header.time)) + ' ' + ico('download', 'Download the header backup', 'ShiveRDX.cart.header(\'' + id + '\')') : '<span class="shive-err">none</span>') + '</td>' +
          '<td class="shive-hint">' + c.warnings.map(esc).join('<br>') + '</td>' +
          '<td class="shive-nowrap">' + ico('check-circle', 'Check the passphrase', 'ShiveRDX.cart.act(\'verify\',\'' + id + '\')') + menu([
            ['Assign to another profile…', 'ShiveRDX.cart.act(\'reprofile\',\'' + id + '\')'], ['New key file (after losing the key store)…', 'ShiveRDX.cart.act(\'keyfile\',\'' + id + '\')'],
            ['Renew the header backup', 'ShiveRDX.cart.act(\'header\',\'' + id + '\')'], c.rotation_pending ? ['Switch to the rotated passphrase now', 'ShiveRDX.cart.act(\'rotate\',\'' + id + '\')'] : null]) + '</td></tr>';
      }).join('') : '<tr><td colspan="6" class="shive-hint">No cartridges yet.</td></tr>');
    },
    storeForm: function () { $('#ks-form').toggle(); },
    store: function (move) {
      var pool = $('#ks-pool').val().trim(), dir = $('#ks-dir').val().trim();
      if (!pool && !dir) { toast('Give a pool or a folder', false); return; }
      postThen(move ? 'rdx_store_move' : 'rdx_store_create', { pool: pool, dir: pool ? '' : dir, flash_ok: $('#ks-flash').is(':checked') ? 1 : 0 }, '', function (r) {
        if (move && r.old_snapshots && r.old_snapshots.length) toast('Moved. The old location still has snapshots that contain the keys: ' + r.old_snapshots.join(', ') + ' - remove them if you can.', false);
        else toast(move ? 'Key store moved' : 'Key store created');
        refresh();
      });
    }
  };

  return { rdx: rdx, wiz: wiz, shares: shares, settings: settings, prof: prof, cart: cart, kr: kr };
})();
