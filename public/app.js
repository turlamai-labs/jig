'use strict';

// Jig workbench — the first slice. Everything shown comes from the
// operation table through the engine routes: tools found on this
// computer, the state of Code Composer Studio, and the result of
// whichever operation was run. The formal workbench is designed in
// design/; this page is the honest face of what exists.

// ---- i18n --------------------------------------------------------------
var lang = ((navigator.language || 'en').toLowerCase().indexOf('zh') === 0)
  ? 'zh' : 'en';
var S = {};

function t(key) { return S[key] || key; }
function fmt(key) {
  var args = Array.prototype.slice.call(arguments, 1);
  var s = t(key);
  args.forEach(function (a) { s = s.replace('~a', a === undefined ? '' : String(a)); });
  return s;
}

// ---- dom ----------------------------------------------------------------
var $ = function (id) { return document.getElementById(id); };

function setStatus(text, isError) {
  var el = $('statusLine');
  el.textContent = text || '';
  el.className = 'status' + (isError ? ' err' : '');
}

function api(name, args) {
  var req = Object.assign({ lang: lang }, args || {});
  return glaze.api[name](req).then(function (r) {
    if (r && r.ok === false) throw r;
    return r;
  });
}

// Run one operation and show the raw answer. Errors show their code,
// message and detail exactly as the agent faces receive them.
function runOp(name, params) {
  setStatus(t('status-working'));
  $('resultPre').textContent = '';
  $('opSel').value = name;
  return api('op', { name: name, params: params || {} }).then(function (r) {
    $('resultPre').textContent = JSON.stringify(r, null, 2);
    if (r.ok) { setStatus(name); return r.result; }
    var msg = r.code + ': ' + (r.message || '') + (r.detail ? ' — ' + JSON.stringify(r.detail) : '');
    setStatus(msg, true);
    throw r;
  }).catch(function (e) {
    if (e && e.code) return;              // already shown
    setStatus(String(e && e.message ? e.message : e), true);
    throw e;
  });
}

// ---- static text -----------------------------------------------------------
function applyStaticText() {
  document.title = t('app-name');
  $('brand').textContent = t('app-name');
  $('tagline').textContent = t('tagline');
  $('refreshBtn').textContent = t('action-refresh');
  $('aboutBtn').textContent = t('action-about');
  $('toolsHead').textContent = t('section-tools');
  $('toolsNote').textContent = t('note-tools');
  $('lblTool').textContent = t('label-kind');
  $('lblState').textContent = t('label-found');
  $('lblPlatform').textContent = t('label-platforms');
  $('ccsHead').textContent = t('section-ccs');
  $('lblBuild').textContent = t('label-ccs-headless-build') + ':';
  $('lblFlash').textContent = t('label-ccs-flash') + ':';
  $('lblLog').textContent = t('label-log') + ':';
  $('actionsHead').textContent = t('section-actions');
  $('buildBtn').textContent = t('action-build');
  $('lblProject').textContent = t('label-project');
  $('lblConfig').textContent = t('label-configuration');
  $('flashBtn').textContent = t('action-flash');
  $('lblCcxml').textContent = t('label-ccxml');
  $('lblImage').textContent = t('label-image');
  $('debugBtn').textContent = t('action-debug');
  $('lblWorkspace').textContent = t('label-workspace');
  $('lblDebugCcxml').textContent = t('label-ccxml');
  $('lblDebugName').textContent = t('label-configuration-name');
  $('sessionsBtn').textContent = t('section-sessions');
  $('logBtn').textContent = t('action-log-tail');
  $('resultHead').textContent = t('section-result');
  $('aboutTitle').textContent = t('app-name');
  $('aboutCheckBtn').textContent = t('action-check-updates');
  $('aboutDownloadBtn').textContent = t('action-download-update');
  $('aboutCloseBtn').textContent = t('action-close');
}

// ---- tools ------------------------------------------------------------------
var platformNames = { windows: 'Windows', macos: 'macOS', linux: 'Linux' };

function renderTools(tools) {
  var body = $('toolsBody');
  body.textContent = '';
  tools.forEach(function (tool) {
    var tr = document.createElement('tr');
    function cell(cls, text) {
      var td = document.createElement('td');
      if (cls) td.className = cls;
      td.textContent = text;
      tr.appendChild(td);
      return td;
    }
    cell('name', tool.name);
    cell('', tool.kind === 'ide' ? t('kind-ide') : tool.kind === 'toolchain' ? t('kind-toolchain') : t('kind-probe'));
    var state = cell('', tool.path ? t('label-found') : t('label-not-found'));
    state.className = tool.path ? 'ok' : 'muted';
    cell('', (tool.platforms || []).map(function (p) { return platformNames[p] || p; }).join(', '));
    tr.title = tool.note;
    tr.addEventListener('click', function () {
      $('toolDetail').textContent =
        tool.vendor + ' ' + tool.name + (tool.version ? ' ' + tool.version : '') +
        (tool.path ? '\n' + t('label-toolpath') + ': ' + tool.path : '') +
        '\n' + tool.note;
    });
    body.appendChild(tr);
  });
}

function loadTools() {
  return runOp('tools_list').then(renderTools);
}

// ---- CCS -----------------------------------------------------------------------
function renderStatus(st) {
  $('mBuild').textContent = st['headless-build'] ? t('label-found') : t('label-not-found');
  $('mFlash').textContent = st.flash ? t('label-found') : t('label-not-found');
  $('mLog').textContent = st.log || '—';
  var up = st['service-running?'];
  $('ccsBadge').textContent = up ? fmt('phrase-service-up', st.port) : t('phrase-service-down');
  $('ccsBadge').className = 'badge ' + (up ? 'ok' : 'warn');
  $('serviceChip').textContent = up ? 'CCS : ' + st.port : '';
  $('serviceChip').className = 'transport ' + (up ? 'ok' : '');
  $('serviceNote').textContent = st.root ? '' : t('phrase-not-installed');
}

function loadStatus() {
  return runOp('ccs_status').then(renderStatus);
}

// ---- op picker ------------------------------------------------------------------
var OPS = [];

function renderOps(ops) {
  OPS = ops || [];
  var sel = $('opSel');
  sel.textContent = '';
  OPS.map(function (o) { return o.name; }).sort().forEach(function (name) {
    var o = document.createElement('option');
    o.value = name;
    o.textContent = name;
    sel.appendChild(o);
  });
}

function describeOp(name) {
  var op = OPS.filter(function (o) { return o.name === name; })[0];
  $('resultPre').textContent = op ? JSON.stringify(op, null, 2) : name;
}

// ---- about ---------------------------------------------------------------------
function aboutRender(r) {
  $('aboutVersion').textContent = fmt('label-version', r.version || '');
  $('aboutUpdate').textContent = r.phrase || '';
  $('aboutDownloadBtn').disabled = !r.state || r.state.phase !== 'available';
}

function aboutFailed(e) {
  $('aboutUpdate').textContent = t('update-error');
}

// ---- boot -------------------------------------------------------------------------
function boot() {
  api('i18nStrings').then(function (r) {
    S = r;
    applyStaticText();
    return api('appMeta');
  }).then(function (r) {
    $('aboutVersion').textContent = fmt('label-version', r.version);
    return api('ops');
  }).then(function (r) {
    renderOps(r.ops);
    return loadTools();
  }).then(loadStatus)
    .then(function () { setStatus(''); })
    .catch(function () { /* status already says */ });

  $('refreshBtn').addEventListener('click', function () {
    loadTools().then(loadStatus).then(function () { setStatus(''); });
  });

  $('buildForm').addEventListener('submit', function (ev) {
    ev.preventDefault();
    runOp('ccs_build', { project: $('buildProject').value.trim(), configuration: $('buildConfig').value.trim() || 'Release' });
  });
  $('flashForm').addEventListener('submit', function (ev) {
    ev.preventDefault();
    runOp('ccs_flash', { ccxml: $('flashCcxml').value.trim(), image: $('flashImage').value.trim() });
  });
  $('debugForm').addEventListener('submit', function (ev) {
    ev.preventDefault();
    var p = { workspace: $('debugWorkspace').value.trim() };
    if ($('debugCcxml').value.trim()) p.ccxml = $('debugCcxml').value.trim();
    if ($('debugName').value.trim()) p.configurationName = $('debugName').value.trim();
    runOp('ccs_debug_launch', p);
  });
  $('sessionsBtn').addEventListener('click', function () { runOp('ccs_sessions'); });
  $('logBtn').addEventListener('click', function () { runOp('ccs_log_tail', { lines: 80 }); });
  $('opSel').addEventListener('change', function () { describeOp(this.value); });

  $('aboutBtn').addEventListener('click', function () {
    $('aboutDialog').showModal();
    $('aboutUpdate').textContent = t('update-checking');
    api('appUpdateCheck').then(aboutRender).catch(aboutFailed);
  });
  $('aboutForm').addEventListener('submit', function (ev) { ev.preventDefault(); $('aboutDialog').close(); });
  $('aboutCheckBtn').addEventListener('click', function () {
    api('appUpdateCheck').then(aboutRender).catch(aboutFailed);
  });
  $('aboutDownloadBtn').addEventListener('click', function () {
    api('appUpdateDownload').then(aboutRender).catch(aboutFailed);
  });
}

// ---- theme ---------------------------------------------------------------
(function initTheme() {
  var root = document.documentElement;
  var stored = null;
  try { stored = localStorage.getItem('jig-theme'); } catch (e) { /* no storage */ }
  if (stored === 'light' || stored === 'dark') root.setAttribute('data-theme', stored);
  function syncIcons() {
    var dark = root.getAttribute('data-theme') !== 'light';
    $('iconMoon').style.display = dark ? '' : 'none';
    $('iconSun').style.display = dark ? 'none' : '';
  }
  syncIcons();
  $('themeToggle').addEventListener('click', function () {
    var next = root.getAttribute('data-theme') === 'light' ? 'dark' : 'light';
    if (next === 'dark') root.removeAttribute('data-theme'); else root.setAttribute('data-theme', next);
    try { localStorage.setItem('jig-theme', next); } catch (e) { /* no storage */ }
    syncIcons();
  });
})();

document.addEventListener('DOMContentLoaded', boot);
