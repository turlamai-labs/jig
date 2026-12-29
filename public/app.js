'use strict';

// Jig workbench. Everything shown comes from the operation table through
// the engine routes: the toolchains found on this computer, the state
// of the selected one, and the result of whichever operation was run.
// The toolchains share one panel; fields that belong to one of them carry
// data-for="<tool> [<tool>...]" and are shown only for those.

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

// ---- state -----------------------------------------------------------------
var TOOLS = [];          // tools_list answer
var OPS = [];            // operation table
var active = null;       // selected toolchain name
var projectPaths = {};   // remembered project files per toolchain

// ---- dom ----------------------------------------------------------------
var $ = function (id) { return document.getElementById(id); };

function setStatus(text, isError) {
  var el = $('statusLine');
  el.textContent = text || '';
  el.className = 'status' + (isError ? ' err' : '');
}

function remember(tool) {
  try { projectPaths = JSON.parse(localStorage.getItem('jig-projects') || '{}') || {}; } catch (e) { projectPaths = {}; }
  return projectPaths[tool] || '';
}
function rememberSet(tool, value) {
  projectPaths[tool] = value;
  try { localStorage.setItem('jig-projects', JSON.stringify(projectPaths)); } catch (e) { /* no storage */ }
}

function api(name, args) {
  var req = Object.assign({ lang: lang }, args || {});
  return glaze.api[name](req).then(function (r) {
    if (r && r.ok === false) throw r;
    return r;
  });
}

// Run one operation, render its answer, and answer the value.
function runOp(name, params) {
  setStatus(t('status-working'));
  $('opSel').value = name;
  $('resultPre').textContent = '';
  return api('op', { name: name, params: params || {} }).then(function (r) {
    $('resultPre').textContent = JSON.stringify(r, null, 2);
    if (r.ok) { renderValue(name, r.result, params); setStatus(name + ' ok'); loadHistory(); return r.result; }
    renderError(name, r);
    setStatus(r.code + ': ' + (r.message || ''), true);
    throw r;
  }).catch(function (e) {
    if (e && e.code) { loadHistory(); return; }   // already shown
    setStatus(String(e && e.message ? e.message : e), true);
    throw e;
  });
}

// ---- run history ----------------------------------------------------------------
// The records of this computer, newest first. A row shows the record; a
// record that names a log shows the end of that log.
var HISTORY = [];

function fileName(path) { var parts = String(path || '').split(/[\\/]/); return parts[parts.length - 1] || path; }

function shortTime(text) {
  // "Friday, December 25th, 2026 3:41:46am" -> "12-25 03:41"
  var m = /(\w+) (\d+)(?:st|nd|rd|th), (\d+) (\d+):(\d+)(?::\d+)?(am|pm)?/.exec(text || '');
  if (!m) return text || '';
  var months = { January: '01', February: '02', March: '03', April: '04', May: '05', June: '06', July: '07', August: '08', September: '09', October: '10', November: '11', December: '12' };
  var hour = Number(m[4]);
  if (m[7] === 'pm' && hour !== 12) hour += 12;
  if (m[7] === 'am' && hour === 12) hour = 0;
  return months[m[1]] + '-' + m[2] + ' ' + String(hour).padStart(2, '0') + ':' + m[5];
}

function loadHistory() {
  return api('op', { name: 'history_list', params: { limit: 20 } }).then(function (r) {
    HISTORY = (r && r.result && r.result.records) || [];
    renderHistory();
  }).catch(function () { /* the panel keeps its last list */ });
}

function renderHistory() {
  var body = $('historyBody');
  body.textContent = '';
  $('historyTable').hidden = HISTORY.length === 0;
  $('historyEmpty').hidden = HISTORY.length !== 0;
  HISTORY.forEach(function (rec, index) {
    var tr = document.createElement('tr');
    var cells = [shortTime(rec.time), rec.op, rec.project || '', rec['ok?'] ? t('verdict-ok') : t('verdict-failed'), rec.summary || ''];
    cells.forEach(function (text, i) {
      var td = document.createElement('td');
      td.textContent = text;
      if (i === 3) td.className = rec['ok?'] ? 'ok' : 'err';
      td.title = text;
      tr.appendChild(td);
    });
    tr.addEventListener('click', function () { showRecord(index); });
    body.appendChild(tr);
  });
}

function showRecord(index) {
  var rec = HISTORY[index];
  if (!rec) return;
  $('opSel').value = 'history_list';
  $('resultPre').textContent = JSON.stringify(rec, null, 2);
  $('resultPre').hidden = false;
  $('rawToggle').checked = true;
  if (rec.log) {
    runOp('log_tail', { path: rec.log, lines: 80 }).then(function (r) {
      $('resultPre').textContent = JSON.stringify(rec, null, 2);
    }).catch(function () { /* the error is already shown */ });
  } else {
    resetResult();
    badge(!!rec['ok?'], (rec.op || '') + ' ' + (rec['ok?'] ? t('verdict-ok') : t('verdict-failed')));
    showOutput(rec.summary || JSON.stringify(rec, null, 2));
  }
}

// ---- static text -----------------------------------------------------------
function applyStaticText() {
  document.title = t('app-name');
  document.documentElement.lang = lang === 'zh' ? 'zh' : 'en';
  $('brand').textContent = t('app-name');
  $('tagline').textContent = t('tagline');
  $('refreshBtn').textContent = t('action-refresh');
  $('aboutBtn').textContent = t('action-about');
  $('toolsHead').textContent = t('section-tools');
  $('lblProject').textContent = t('label-project-file');
  $('lblConfig').textContent = t('label-configuration');
  $('lblMode').textContent = t('label-mode');
  $('optMake').textContent = t('mode-make');
  $('optBuild').textContent = t('mode-build');
  $('buildBtn').textContent = t('action-build');
  $('rebuildBtn').textContent = t('action-rebuild');
  $('targetsBtn').textContent = t('action-list-targets');
  $('flashBtn').textContent = t('action-flash');
  $('lblCcxml').textContent = t('label-ccxml');
  $('lblImage').textContent = t('label-image-optional');
  $('lblWorkspace').textContent = t('label-workspace');
  $('lblDebugCcxml').textContent = t('label-ccxml');
  $('lblDebugName').textContent = t('label-configuration-name');
  $('debugBtn').textContent = t('action-debug');
  $('sessionsBtn').textContent = t('action-sessions');
  $('logBtn').textContent = t('action-log-tail');
  $('lblSession').textContent = t('label-session');
  $('lblCore').textContent = t('label-core');
  $('connectBtn').textContent = t('action-connect');
  $('memBtn').textContent = t('action-read-memory');
  $('lblAddress').textContent = t('label-address');
  $('lblBytes').textContent = t('label-bytes');
  $('memNote').textContent = t('note-ccs-memory');
  $('lblEval').textContent = t('label-evaluate');
  $('evalBtn').textContent = t('action-evaluate');
  $('resumeBtn').textContent = t('action-resume');
  $('pauseBtn').textContent = t('action-pause');
  $('stepOverBtn').textContent = t('action-step-over');
  $('stepInBtn').textContent = t('action-step-in');
  $('stepOutBtn').textContent = t('action-step-out');
  $('restartBtn').textContent = t('action-restart');
  $('runControlNote').textContent = t('note-ccs-run');
  $('runBtn').textContent = t('action-run');
  $('lblBreak').textContent = t('label-breakpoint');
  $('lblTimeout').textContent = t('label-timeout');
  $('runNote').textContent = t('note-iar-run');
  $('stepsBtn').textContent = t('action-steps');
  $('lblSteps').textContent = t('label-steps');
  $('stepsNote').textContent = t('note-iar-steps');
  $('targetHead').textContent = t('section-target');
  $('targetBtn').textContent = t('action-refresh-history');
  $('actionsHead').textContent = t('section-actions');
  $('resultHead').textContent = t('section-result');
  $('lblRaw').textContent = t('label-raw');
  $('lblMemAddress').textContent = t('label-address');
  $('lblMemValue').textContent = t('label-value');
  $('aboutTitle').textContent = t('app-name');
  $('aboutCheckBtn').textContent = t('action-check-updates');
  $('aboutDownloadBtn').textContent = t('action-download-update');
  $('aboutCloseBtn').textContent = t('action-close');
  $('historyHead').textContent = t('section-history');
  $('historyBtn').textContent = t('action-refresh-history');
  $('historyEmpty').textContent = t('phrase-no-history') + ' ' + t('note-history-hint');
  $('histColTime').textContent = t('col-time');
  $('histColOp').textContent = t('col-op');
  $('histColProject').textContent = t('col-project');
  $('histColVerdict').textContent = t('col-verdict');
}

// ---- toolchains ---------------------------------------------------------------
var platformNames = { windows: 'Windows', macos: 'macOS', linux: 'Linux' };

function tool(name) {
  return TOOLS.filter(function (x) { return x.name === name; })[0] || null;
}

function renderTools() {
  var list = $('toolList');
  list.textContent = '';
  TOOLS.forEach(function (tl) {
    var card = document.createElement('button');
    card.type = 'button';
    card.className = 'tool-card' + (tl.path ? '' : ' missing') + (tl.name === active ? ' active' : '');
    card.setAttribute('role', 'option');
    card.setAttribute('aria-selected', tl.name === active ? 'true' : 'false');
    var vendor = document.createElement('span');
    vendor.className = 'vendor';
    vendor.textContent = tl.vendor;
    var title = document.createElement('span');
    title.className = 'title';
    title.textContent = tl.name + (tl.version ? ' ' + tl.version : '');
    var state = document.createElement('span');
    state.className = 'state ' + (tl.path ? 'ok' : 'muted');
    state.textContent = tl.path ? t('label-found') : t('label-not-found');
    card.appendChild(vendor);
    card.appendChild(title);
    card.appendChild(state);
    card.title = tl.note + '\n' + t('label-platforms') + ': ' +
      (tl.platforms || []).map(function (p) { return platformNames[p] || p; }).join(', ');
    card.addEventListener('click', function () { selectTool(tl.name); });
    list.appendChild(card);
  });
}

// Status metrics of the selected toolchain: what is installed and what
// the tool reports right now.
function statusOp(name) {
  return { ccs: 'ccs_status', iar: 'iar_status', keil: 'keil_status', csolution: 'csolution_status',
           jlink: 'jlink_status', openocd: 'openocd_status' }[name] || null;
}

function renderStatus(name, st) {
  var metrics = $('toolMetrics');
  metrics.textContent = '';
  var badges = $('toolBadges');
  badges.textContent = '';
  var service = $('serviceChip');
  function metric(label, ok, text) {
    var div = document.createElement('div');
    div.className = 'metric-item';
    var k = document.createElement('span');
    k.className = 'k';
    k.textContent = label;
    var v = document.createElement('b');
    v.className = 'metric ' + (ok ? 'ok' : 'muted');
    v.textContent = text || (ok ? t('label-found') : t('label-not-found'));
    div.appendChild(k);
    div.appendChild(v);
    metrics.appendChild(div);
  }
  if (name === 'ccs') {
    metric(t('label-headless-build'), st['headless-build']);
    metric(t('label-flash-loader'), st.flash);
    var up = st['service-running?'];
    metric(t('label-ccs-service'), up, up ? fmt('phrase-service-up', st.port) : t('phrase-service-down'));
    service.textContent = up ? 'CCS :' + st.port : '';
    service.className = 'transport ' + (up ? 'ok' : '');
    if (st.log) metric(t('label-log'), true, st.log);
    $('toolNote').textContent = st.root ? '' : t('phrase-not-installed');
  } else if (name === 'iar') {
    metric(t('label-headless-build'), st['headless-build']);
    metric(t('label-batch-debug'), st['batch-debug']);
    service.textContent = '';
    $('toolNote').textContent = st.root ? t('note-iar-batch') : t('phrase-missing-tool').replace('~a', 'IAR');
  } else if (name === 'jlink') {
    metric('JLink.exe', st.commander);
    metric(t('label-flash-loader'), st.flash);
    metric(t('label-read-memory'), st['read-memory']);
    service.textContent = '';
    $('toolNote').textContent = st.root ? t('note-probe') : t('phrase-missing-tool').replace('~a', 'J-Link');
  } else if (name === 'openocd') {
    metric('openocd', st.flash);
    service.textContent = '';
    $('toolNote').textContent = st.root ? t('note-probe') : t('phrase-missing-tool').replace('~a', 'OpenOCD');
  } else if (name === 'csolution') {
    metric('cbuild', st['headless-build']);
    metric('pyocd', st.flash);
    service.textContent = '';
    $('toolNote').textContent = st.root ? t('note-csolution') : t('phrase-missing-tool').replace('~a', 'csolution');
  } else if (name === 'keil') {
    metric('UV4.exe', st['headless-build']);
    service.textContent = '';
    $('toolNote').textContent = st.root ? t('note-keil-windows') : t('phrase-missing-tool').replace('~a', 'µVision');
  } else {
    var tl = tool(name);
    $('toolNote').textContent = tl ? tl.note : '';
    service.textContent = '';
  }
  if (st.root) metric(t('label-toolpath'), true, st.root);
}

function loadStatus() {
  var op = statusOp(active);
  return op ? api('op', { name: op, params: {} }).then(function (r) {
    $('resultPre').textContent = JSON.stringify(r, null, 2);
    renderStatus(active, r.result);
  }) : Promise.resolve(renderStatus(active, {}));
}

// Show the fields of the selected toolchain, load its status, and recall
// its project file. Toolchains without an adapter on this host show a
// note instead of actions.
function selectTool(name) {
  active = name;
  var tl = tool(name);
  var known = !!statusOp(name);
  Array.prototype.forEach.call(document.querySelectorAll('[data-for]'), function (el) {
    var forTools = (el.getAttribute('data-for') || '').split(/\s+/);
    el.style.display = (!known || forTools.indexOf(name) >= 0) ? '' : 'none';
  });
  var lblConfig = $('lblConfig');
  lblConfig.textContent = (name === 'keil' || name === 'csolution') ? t('label-target') : t('label-configuration');
  $('buildConfig').value = name === 'ccs' ? 'Release' : (name === 'csolution' ? '' : 'Debug');
  $('lblProject').textContent = name === 'csolution' ? t('label-solution-file') : t('label-project-file');
  $('buildProject').value = remember(name);
  $('flashImage').value = '';
  $('flashCcxml').value = remember(name + ':ccxml');
  $('debugWorkspace').value = '';
  var probe = name === 'jlink' || name === 'openocd';
  var memoryKnown = name === 'ccs' || name === 'iar' || name === 'jlink';
  $('memoryForm').style.display = memoryKnown ? '' : 'none';
  var hasAdapter = known && tl && tl.path;
  $('buildForm').style.display = (known && !probe) ? '' : 'none';
  $('flashForm').style.display = known ? '' : 'none';
  $('lblImage').textContent = probe ? t('label-image') : (name === 'csolution' ? t('label-run-file') : t('label-image-optional'));
  $('probeNote').textContent = t('note-probe');
  $('lblDevice').textContent = t('label-device');
  $('lblMemDevice').textContent = t('label-device');
  $('lblInterface').textContent = t('label-interface');
  $('lblSpeed').textContent = t('label-speed');
  $('lblBinAddress').textContent = t('label-bin-address');
  $('lblOcdInterface').textContent = t('label-ocd-interface');
  $('lblOcdTarget').textContent = t('label-ocd-target');
  $('lblOcdDir').textContent = t('label-ocd-dir');
  $('runForm').style.display = name === 'iar' ? '' : 'none';
  $('stepsForm').style.display = name === 'iar' ? '' : 'none';
  ['buildBtn', 'rebuildBtn', 'targetsBtn', 'flashBtn', 'debugBtn', 'sessionsBtn', 'logBtn', 'connectBtn', 'memBtn', 'runBtn', 'stepsBtn',
   'resumeBtn', 'pauseBtn', 'stepOverBtn', 'stepInBtn', 'stepOutBtn', 'restartBtn', 'evalBtn']
    .forEach(function (id) { $(id).disabled = !hasAdapter; });
  $('toolTitle').textContent = tl ? (tl.vendor + ' ' + tl.name + (tl.version ? ' ' + tl.version : '')) : name;
  renderTools();
  $('toolDetail').textContent = tl ? tl.note : '';
  renderTarget();
  return loadStatus().catch(function () { /* status says */ });
}

function loadTools() {
  return api('op', { name: 'tools_list', params: {} }).then(function (r) {
    TOOLS = r.result;
    if (!active) {
      var first = ['ccs', 'iar', 'keil'].filter(function (n) { return tool(n) && tool(n).path; })[0] || 'ccs';
      active = first;
    }
    renderTools();
    return selectTool(active);
  });
}

// ---- actions -----------------------------------------------------------------------
function currentProject() {
  var value = $('buildProject').value.trim();
  rememberSet(active, value);
  return value;
}

function readFlashCcxml() { rememberSet(active + ':ccxml', $('flashCcxml').value.trim()); return $('flashCcxml').value.trim(); }

function build(mode) {
  var project = currentProject();
  var config = $('buildConfig').value.trim() || (active === 'ccs' ? 'Release' : 'Debug');
  if (active === 'ccs') return runOp('ccs_build', { project: project, configuration: config });
  if (active === 'iar') return runOp('iar_build', { project: project, configuration: config, mode: mode || $('buildMode').value });
  if (active === 'csolution') return runOp('csolution_build', { solution: project, target: config || undefined, mode: mode || 'build' });
  return runOp('keil_build', { project: project, target: config, mode: mode || 'build' });
}

function flash() {
  var project = currentProject();
  var config = $('buildConfig').value.trim() || 'Debug';
  var image = $('flashImage').value.trim();
  if (active === 'ccs') {
    var ccxml = readFlashCcxml();
    return runOp('ccs_flash', { ccxml: ccxml, image: image });
  }
  if (active === 'iar') return runOp('iar_flash', { project: project, configuration: config, image: image || undefined });
  if (active === 'jlink') {
    if (!image) { setStatus(t('note-need-image'), true); return Promise.reject(); }
    return runOp('jlink_flash', { image: image, device: $('jlinkDevice').value.trim(), interface: $('jlinkInterface').value,
                                  speed: Number($('jlinkSpeed').value) || 4000, address: $('probeAddress').value.trim() || undefined });
  }
  if (active === 'openocd') {
    if (!image) { setStatus(t('note-need-image'), true); return Promise.reject(); }
    return runOp('openocd_flash', { image: image, interface: $('ocdInterface').value.trim(), target: $('ocdTarget').value.trim(),
                                    address: $('probeAddress').value.trim() || undefined, searchDir: $('ocdDir').value.trim() || undefined });
  }
  if (active === 'csolution') {
    if (!image) { setStatus(t('note-need-run-file'), true); return Promise.reject(); }
    return runOp('pyocd_flash', { runFile: image });
  }
  return runOp('keil_flash', { project: project, target: config || undefined });
}

function runToBreakpoint() {
  var breakText = $('runBreak').value.trim();
  var limit = Number($('runTimeout').value) || 10;
  return runOp('iar_run', { project: currentProject(), configuration: $('buildConfig').value.trim() || 'Debug',
                            breakpoint: breakText || undefined, timeoutSeconds: limit });
}

function runDebugSteps() {
  var steps = $('debugSteps').value.trim();
  if (!steps) { setStatus(t('note-iar-steps'), true); return Promise.reject(); }
  return runOp('iar_debug', { project: currentProject(), configuration: $('buildConfig').value.trim() || 'Debug',
                             steps: steps });
}

// Run control of the CCS session chosen in the memory form (or the
// active one when none is chosen).
function runControl(name, extra) {
  var params = { sessionId: $('memSession').value || undefined };
  Object.keys(extra || {}).forEach(function (k) { params[k] = extra[k]; });
  return runOp(name, params);
}

function evaluateExpr() {
  var expression = $('evalExpr').value.trim();
  if (!expression) { setStatus(t('note-ccs-run'), true); return Promise.reject(); }
  return runControl('ccs_evaluate', { expression: expression });
}

function readMemory() {
  var address = $('memAddress').value.trim();
  var bytes = Number($('memBytes').value) || 64;
  if (active === 'iar') {
    return runOp('iar_read_memory', { project: currentProject(), configuration: $('buildConfig').value.trim() || 'Debug',
                                     address: address, bytes: bytes });
  }
  if (active === 'jlink') {
    return runOp('jlink_read_memory', { device: $('jlinkMemDevice').value.trim() || $('jlinkDevice').value.trim(),
                                         address: address, bytes: bytes, interface: $('jlinkInterface').value });
  }
  var session = $('memSession').value;
  if (!session) { setStatus(t('note-ccs-memory'), true); return Promise.reject(); }
  return runOp('ccs_read_memory', { sessionId: session, coreId: Number($('memCore').value) || 0, address: address, bytes: bytes });
}

function listSessions() {
  return runOp('ccs_sessions', {}).then(function (sessions) {
    var sel = $('memSession');
    sel.textContent = '';
    (sessions || []).forEach(function (s) {
      var o = document.createElement('option');
      o.value = s.id;
      o.textContent = s.name || s.id;
      sel.appendChild(o);
    });
    if (!(sessions || []).length) setStatus(t('note-no-sessions'));
    setTarget('ccs', [{ k: t('target-sessions'), v: (sessions || []).length ? (sessions || []).map(function (s) { return s.id + ' ' + (s.name || ''); }).join(', ') : t('target-none') }]
      .concat((TARGET.ccs || []).filter(function (f) { return f.k !== t('target-sessions'); })));
    return sessions;
  });
}

// ---- target view --------------------------------------------------------------------
// What the last operations saw on the target, per toolchain. A fact is
// {k, v}; it is set by the operation that learned it, never inferred.
var TARGET = { ccs: [], iar: [], keil: [] };

function setTarget(tool, facts) {
  TARGET[tool] = facts || [];
  renderTarget();
}

function addTarget(tool, fact) {
  var facts = (TARGET[tool] || []).filter(function (f) { return f.k !== fact.k; });
  setTarget(tool, facts.concat([fact]));
}

function shortValue(v) {
  var text = (typeof v === 'string') ? v : JSON.stringify(v);
  if (text === undefined) text = String(v);
  return text.length > 120 ? text.slice(0, 117) + '...' : text;
}

function renderTarget() {
  var facts = TARGET[active] || [];
  var body = $('targetBody');
  body.textContent = '';
  $('targetTable').hidden = facts.length === 0;
  $('targetEmpty').hidden = facts.length > 0;
  $('targetEmpty').textContent = active === 'iar' ? t('note-target-iar') : t('target-none');
  facts.forEach(function (f) {
    var tr = document.createElement('tr');
    var k = document.createElement('td'); k.className = 'name'; k.textContent = f.k;
    var v = document.createElement('td'); v.textContent = shortValue(f.v);
    tr.appendChild(k); tr.appendChild(v);
    body.appendChild(tr);
  });
}

function targetRefresh() {
  if (active === 'iar') { setStatus(t('note-target-iar')); return Promise.resolve(); }
  if (active === 'ccs') return runOp('ccs_sessions', {});
  setStatus(t('note-keil-windows'));
  return Promise.resolve();
}

// ---- result rendering ----------------------------------------------------------------
function resetResult() {
  $('problemsList').hidden = true;
  $('problemsList').textContent = '';
  $('memoryTable').hidden = true;
  $('memoryBody').textContent = '';
  $('outputPre').hidden = true;
  $('outputPre').textContent = '';
  $('logNote').textContent = '';
  $('resultBadge').className = 'badge';
  $('resultBadge').textContent = '';
}

function badge(ok, text) {
  var b = $('resultBadge');
  b.className = 'badge ' + (ok ? 'ok' : 'warn');
  b.textContent = text;
}

function showProblems(lines) {
  if (!lines || !lines.length) return;
  var ul = $('problemsList');
  ul.textContent = '';
  lines.forEach(function (line) {
    var li = document.createElement('li');
    li.textContent = line;
    ul.appendChild(li);
  });
  ul.hidden = false;
}

function showOutput(text) {
  if (!text) return;
  var pre = $('outputPre');
  pre.textContent = text;
  pre.hidden = false;
}

function showLog(path) {
  if (!path) return;
  $('logNote').textContent = t('label-log-file') + ': ' + path;
}

function showMemory(words) {
  if (!words || !words.length) return;
  var body = $('memoryBody');
  body.textContent = '';
  words.forEach(function (w) {
    var tr = document.createElement('tr');
    [w.address, w.value].forEach(function (text) {
      var td = document.createElement('td');
      td.textContent = text;
      tr.appendChild(td);
    });
    body.appendChild(tr);
  });
  $('memoryTable').hidden = false;
}

function round(seconds) { return seconds === undefined ? '—' : (Math.round(seconds * 10) / 10); }

// The one-line verdict and the lines that explain it, per operation.
function renderValue(name, r, params) {
  resetResult();
  var ok = r && (r['ok?'] !== false);
  if (name === 'ccs_build' || name === 'iar_build' || name === 'keil_build' || name === 'csolution_build') {
    if (r['ok?']) {
      badge(true, r.warnings ? fmt('phrase-warnings-only', round(r.seconds)) : fmt('phrase-build-ok', round(r.seconds), r.errors || 0, r.warnings || 0));
    } else {
      badge(false, fmt('phrase-build-failed', round(r.seconds), r.errors || 0, r.warnings || 0));
    }
    showProblems(r.problems);
    showProblems(r.tail);
    showLog(r.log);
    return;
  }
  if (name === 'ccs_flash' || name === 'iar_flash' || name === 'keil_flash' || name === 'jlink_flash' || name === 'openocd_flash' || name === 'pyocd_flash') {
    badge(ok, ok ? fmt('phrase-flash-ok', round(r.seconds)) : fmt('phrase-flash-failed', r.exit));
    showOutput(r.output);
    showLog(r.log);
    return;
  }
  if (name === 'ccs_read_memory' || name === 'iar_read_memory' || name === 'jlink_read_memory') {
    badge(ok, fmt('phrase-done', t('section-memory'), round(r.seconds)));
    if (r.words) showMemory(r.words);
    else showOutput(JSON.stringify(r, null, 2));
    addTarget(name === 'iar_read_memory' ? 'iar' : (name === 'jlink_read_memory' ? 'jlink' : 'ccs'),
              { k: t('target-memory'), v: fmt('target-memory-at', r.address || ((r.words || [])[0] || {}).address || '?', r.bytes || (r.words || []).length * 4) });
    return;
  }
  if (name === 'ccs_connect') {
    addTarget('ccs', { k: t('target-connected'), v: params.coreId + ' / ' + params.sessionId });
    badge(true, fmt('phrase-done', name, ''));
    showOutput(JSON.stringify(r, null, 2));
    return;
  }
  if (name === 'ccs_state') {
    addTarget('ccs', { k: t('target-state'), v: r });
    badge(true, fmt('phrase-done', name, ''));
    showOutput(JSON.stringify(r, null, 2));
    return;
  }
  if (name === 'iar_run') {
    var phrase = r.state === 'breakpoint' ? 'phrase-run-break' : (r.state === 'timeout' ? 'phrase-run-timeout' : 'phrase-run-stopped');
    badge(true, fmt(phrase, r.pc || '?', r.seconds || 0));
    showOutput(r.output);
    showLog(r.log);
    addTarget('iar', { k: t('target-last-run'), v: fmt(phrase, r.pc || '?', r.seconds || 0) });
    addTarget('iar', { k: t('target-pc'), v: r.pc || '?' });
    return;
  }
  if (name === 'iar_debug') {
    var entries = r.steps || [];
    var failed = entries.filter(function (s) { return !s['ok?']; }).length;
    badge(failed === 0, fmt('phrase-steps', entries.length, failed, round(r.seconds)));
    showOutput(entries.map(function (s) {
      return s.step + ' => ' + (s['ok?'] ? JSON.stringify(s.result, null, 1) : 'ERROR: ' + s.error);
    }).join('\n\n'));
    addTarget('iar', { k: t('target-last-run'), v: fmt('phrase-steps', entries.length, failed, round(r.seconds)) });
    return;
  }
  if (name === 'ccs_log_tail' || name === 'log_tail') {
    badge(true, (r.lines || []).length + ' ' + t('section-log'));
    showOutput((r.lines || []).join('\n'));
    return;
  }
  if (name === 'ccs_debug_launch') {
    badge(!!r['ok?'], r['session-id'] ? t('label-session') + ': ' + r['session-id'] : t('phrase-failed'));
    showProblems(r.log);
    listSessions();
    return;
  }
  if (name === 'ccs_sessions') {
    badge(true, (r || []).length + ' ' + t('section-sessions'));
    showOutput((r || []).map(function (s) { return s.id + '  ' + (s.name || ''); }).join('\n'));
    return;
  }
  if (name === 'ccs_disconnect' || name === 'ccs_terminate') {
    setTarget('ccs', (TARGET.ccs || []).filter(function (f) { return f.k !== t('target-connected') && f.k !== t('target-state'); }));
    badge(true, fmt('phrase-done', name, ''));
    showOutput(JSON.stringify(r, null, 2));
    return;
  }
  if (name === 'keil_targets' || name === 'csolution_targets') {
    badge(true, (r.targets || []).join(', '));
    showOutput((r.targets || []).join('\n'));
    return;
  }
  if (name === 'ccs_resume' || name === 'ccs_pause' || name === 'ccs_step' || name === 'ccs_restart' || name === 'ccs_reset' || name === 'ccs_load') {
    badge(ok, fmt('phrase-done', name, ''));
    showOutput(JSON.stringify(r, null, 2));
    addTarget('ccs', { k: t('target-state'), v: r.state || r });
    return;
  }
  if (name === 'ccs_evaluate') {
    badge(ok, fmt('phrase-done', name, ''));
    showOutput(JSON.stringify(r, null, 2));
    addTarget('ccs', { k: params.expression, v: (r && r.result !== undefined) ? r.result : JSON.stringify(r) });
    return;
  }
  badge(ok, fmt('phrase-done', name, ''));
  showOutput(JSON.stringify(r, null, 2));
}

function renderError(name, r) {
  resetResult();
  badge(false, r.code);
  var d = r.detail || r.data || {};
  if (d.problems) showProblems(d.problems);
  if (d.tail) showProblems(d.tail);
  if (d.log) showProblems(d.log);
  if (d.output) showOutput(typeof d.output === 'string' ? d.output : JSON.stringify(d.output, null, 2));
  var lines = [r.message || ''];
  if (d.exit !== undefined) lines.push('exit ' + d.exit);
  if (typeof d === 'string') lines.push(d);
  showProblems(lines.filter(Boolean));
}

// ---- op picker ------------------------------------------------------------------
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
  resetResult();
  $('rawToggle').checked = true;
  $('resultPre').hidden = false;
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
  }).then(function () { loadHistory(); setStatus(''); })
    .catch(function () { /* status already says */ });

  $('refreshBtn').addEventListener('click', function () {
    loadTools().then(function () { setStatus(''); });
  });

  $('buildForm').addEventListener('submit', function (ev) { ev.preventDefault(); build(); });
  $('rebuildBtn').addEventListener('click', function () { build('build'); });
  $('targetsBtn').addEventListener('click', function () {
    if (active === 'csolution') return runOp('csolution_targets', { solution: currentProject() });
    runOp('keil_targets', { project: currentProject() });
  });
  $('flashForm').addEventListener('submit', function (ev) { ev.preventDefault(); flash(); });
  $('debugForm').addEventListener('submit', function (ev) {
    ev.preventDefault();
    var p = { workspace: $('debugWorkspace').value.trim() };
    if ($('debugCcxml').value.trim()) p.ccxml = $('debugCcxml').value.trim();
    if ($('debugName').value.trim()) p.configurationName = $('debugName').value.trim();
    runOp('ccs_debug_launch', p);
  });
  $('sessionsBtn').addEventListener('click', listSessions);
  $('logBtn').addEventListener('click', function () { runOp('ccs_log_tail', { lines: 80 }); });
  $('memoryForm').addEventListener('submit', function (ev) { ev.preventDefault(); readMemory(); });
  $('runForm').addEventListener('submit', function (ev) { ev.preventDefault(); runToBreakpoint(); });
  $('stepsForm').addEventListener('submit', function (ev) { ev.preventDefault(); runDebugSteps(); });
  $('runControlForm').addEventListener('submit', function (ev) { ev.preventDefault(); evaluateExpr(); });
  $('resumeBtn').addEventListener('click', function () { runControl('ccs_resume'); });
  $('pauseBtn').addEventListener('click', function () { runControl('ccs_pause'); });
  $('stepOverBtn').addEventListener('click', function () { runControl('ccs_step', { kind: 'over' }); });
  $('stepInBtn').addEventListener('click', function () { runControl('ccs_step', { kind: 'into' }); });
  $('stepOutBtn').addEventListener('click', function () { runControl('ccs_step', { kind: 'out' }); });
  $('restartBtn').addEventListener('click', function () { runControl('ccs_restart'); });
  $('targetBtn').addEventListener('click', targetRefresh);
  $('connectBtn').addEventListener('click', function () {
    var session = $('memSession').value;
    if (!session) { setStatus(t('note-ccs-memory'), true); return; }
    runOp('ccs_connect', { sessionId: session, coreId: Number($('memCore').value) || 0 });
  });
  $('rawToggle').addEventListener('change', function () { $('resultPre').hidden = !this.checked; });
  $('opSel').addEventListener('change', function () { describeOp(this.value); });
  $('historyBtn').addEventListener('click', loadHistory);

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
