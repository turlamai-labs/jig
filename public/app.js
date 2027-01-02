'use strict';

// Jig bench. Three columns and one contract: everything shown comes from the
// operation table through api/op, so the window and an agent call the same
// engine. Boards are the scarce resource, a session is the archive of one run,
// and every action carries a verdict (ok, fail, unknown) with a stable reason.

// ---- i18n ------------------------------------------------------------------
var lang = ((navigator.language || 'en').toLowerCase().indexOf('zh') === 0) ? 'zh' : 'en';
var S = {};

function t(key) { return S[key] || key; }

// Strings carry ~a placeholders; fill them in order.
function fmt(key) {
  var args = Array.prototype.slice.call(arguments, 1);
  var s = t(key);
  args.forEach(function (a) { s = s.replace('~a', a === undefined || a === null ? '' : String(a)); });
  return s;
}

// ---- state ----------------------------------------------------------------
var BOARDS = [];
var SESSIONS = [];
var CURRENT = null;      // session_show answer of the selected run
var DIFF = null;         // session_diff answer while comparing two runs
var OPS = [];
var selectedBoard = null;
var planDraft = '';
var acceptanceDraft = '';
var compareWith = '';

// ---- dom ------------------------------------------------------------------
function $(id) { return document.getElementById(id); }

function setStatus(text, isError) {
  var el = $('statusLine');
  if (el) {
    el.textContent = text || '';
    el.className = 'status' + (isError ? ' err' : '');
  }
  var chip = $('serviceChip');
  if (chip) {
    chip.textContent = isError ? 'engine error' : 'engine ok';
    chip.className = 'transport' + (isError ? ' err' : '');
  }
}

function api(name, args) {
  var req = Object.assign({ lang: lang }, args || {});
  return glaze.api[name](req);
}

// One operation. A refused call is an error of the call; a failed action is
// a verdict inside the archive and comes back ok from session_act.
function op(name, params) {
  setStatus(t('status-working'));
  return api('op', { name: name, params: params || {} }).then(function (r) {
    if (r && r.ok) { setStatus(name + ' ok'); return r.result; }
    var code = (r && r.code) || 'err-internal';
    var message = (r && r.message) || '';
    setStatus(code + ': ' + message, true);
    throw r || { code: code, message: message };
  });
}

// ---- small helpers ---------------------------------------------------------
function text(tag, className, content) {
  var el = document.createElement(tag);
  if (className) el.className = className;
  if (content !== undefined && content !== null) el.textContent = String(content);
  return el;
}

function chip(verdict) {
  var v = verdict || 'unknown';
  var el = text('span', 'chip ' + v, t('verdict-' + v));
  return el;
}

function shortTime(stamp) {
  // "2026-12-31 00:18:34" -> "00:18:34"
  var m = /(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2})(?::(\d{2}))?/.exec(String(stamp || ''));
  if (!m) return String(stamp || '');
  return m[4] + ':' + m[5] + (m[6] ? ':' + m[6] : '');
}

function duration(seconds) {
  var s = Number(seconds) || 0;
  if (s < 1) return (s * 1000).toFixed(0) + ' ms';
  if (s < 60) return s.toFixed(1) + ' s';
  var m = Math.floor(s / 60);
  return m + ' m ' + Math.round(s - m * 60) + ' s';
}

function cliLine(opName, input) {
  var parts = ['jig', opName];
  Object.keys(input || {}).forEach(function (k) {
    var v = input[k];
    parts.push('--' + k, typeof v === 'string' ? v : JSON.stringify(v));
  });
  return parts.join(' ');
}

// ---- boards ----------------------------------------------------------------
function loadBoards() {
  return op('board_list', {}).then(function (r) {
    BOARDS = (r && r.boards) || [];
    if (!selectedBoard && BOARDS.length) selectedBoard = BOARDS[0].id;
    renderBoards();
  }).catch(function () { renderBoards(); });
}

function renderBoards() {
  var list = $('boardList');
  list.textContent = '';
  var held = BOARDS.filter(function (b) { return b.state === 'held'; }).length;
  $('boardsCount').textContent = fmt('bench-boards-count', held, BOARDS.length);
  $('boardsEmpty').textContent = t('bench-boards-empty');
  $('boardsEmpty').hidden = BOARDS.length !== 0;

  BOARDS.forEach(function (b) {
    // A card holds its own Release/Remove buttons, so it cannot be a button:
    // interactive elements do not nest. It is a div that behaves like one.
    var card = document.createElement('div');
    card.className = 'board';
    card.setAttribute('role', 'button');
    card.setAttribute('tabindex', '0');
    card.setAttribute('aria-current', b.id === selectedBoard ? 'true' : 'false');

    var head = text('div', 'board-id');
    head.appendChild(text('span', null, b.label || b.id));
    card.appendChild(head);

    var facts = [b.part, b.probe, b.serial, b.toolchain].filter(Boolean).join(' · ');
    card.appendChild(text('div', 'board-facts', facts || '—'));

    var tail = text('div', 'board-tail');
    if (b.state === 'held') {
      tail.appendChild(text('span', null, fmt('bench-board-held', b.holder || '?')));
      if (b.leaseRemaining !== undefined) {
        tail.appendChild(text('span', null, fmt('bench-board-lease', Math.max(0, Math.round(b.leaseRemaining / 60)))));
      }
    } else if (b.lastVerdict) {
      tail.appendChild(text('span', null, fmt('bench-board-last', b.lastVerdict)));
    }
    card.appendChild(tail);

    card.addEventListener('click', function () {
      selectedBoard = b.id;
      renderBoards();
    });
    card.addEventListener('keydown', function (e) {
      if (e.key !== 'Enter' && e.key !== ' ') return;
      e.preventDefault();
      selectedBoard = b.id;
      renderBoards();
    });

    var acts = text('div', 'board-acts');
    if (b.state === 'held') {
      var rel = text('button', null, t('bench-board-release'));
      rel.type = 'button';
      rel.addEventListener('click', function (e) {
        e.stopPropagation();
        op('board_release', { id: b.id }).then(loadBoards).catch(function () {});
      });
      acts.appendChild(rel);
    } else {
      var del = text('button', null, t('bench-board-remove'));
      del.type = 'button';
      del.addEventListener('click', function (e) {
        e.stopPropagation();
        op('board_remove', { id: b.id }).then(loadBoards).catch(function () {});
      });
      acts.appendChild(del);
    }
    card.appendChild(acts);
    list.appendChild(card);
  });
  renderTargetStrip();
}

function addBoard(event) {
  event.preventDefault();
  var params = {
    label: $('boardLabel').value.trim(),
    part: $('boardPart').value.trim(),
    probe: $('boardProbe').value.trim(),
    serial: $('boardSerial').value.trim(),
    toolchain: $('boardToolchain').value,
    workspace: $('boardWorkspace').value.trim()
  };
  if (!params.label) return;
  op('board_add', params).then(function (b) {
    selectedBoard = b.id;
    $('boardForm').reset();
    loadBoards();
  }).catch(function () {});
}

// ---- sessions --------------------------------------------------------------
function loadSessions() {
  return op('session_list', { limit: 30 }).then(function (r) {
    SESSIONS = (r && r.sessions) || [];
    renderSessionPicker();
    if (CURRENT && !SESSIONS.some(function (s) { return s.id === CURRENT.session.id; })) {
      CURRENT = null;
      DIFF = null;
      renderSession();
    }
  }).catch(function (e) {
    var msg = 'session_list failed: ' + (e && (e.code || e.message) || e);
    setStatus(msg, true);
  });
}

function renderSessionPicker() {
  var sel = $('sessionSelect');
  sel.textContent = '';
  var none = text('option', null, t('bench-session-none'));
  none.value = '';
  sel.appendChild(none);
  SESSIONS.forEach(function (s) {
    var option = text('option', null, s.id);
    option.value = s.id;
    option.title = (s.board || '—') + ' · ' + s.opened + ' · ' + s.status;
    sel.appendChild(option);
  });
  sel.value = CURRENT ? CURRENT.session.id : '';
  $('sessionCloseBtn').disabled = !CURRENT || CURRENT.session.status !== 'open';
}

// The run to compare against: the previous one on the same board, unless the
// person picked another. Older runs are later in the list, so the first match
// is the nearest earlier run.
function renderDiffPicker() {
  var sel = $('diffSelect');
  var button = $('diffBtn');
  sel.textContent = '';
  button.textContent = DIFF ? t('bench-diff-clear') : t('bench-diff');
  if (!CURRENT) {
    sel.disabled = true;
    button.disabled = true;
    var blank = text('option', null, t('bench-diff-none'));
    blank.value = '';
    sel.appendChild(blank);
    return;
  }
  var others = SESSIONS.filter(function (s) { return s.id !== CURRENT.session.id; });
  var sameBoard = others.filter(function (s) { return s.board === CURRENT.session.board; });
  var list = sameBoard.length ? sameBoard : others;
  if (!list.length) {
    sel.disabled = true;
    button.disabled = true;
    var none = text('option', null, t('bench-diff-none'));
    none.value = '';
    sel.appendChild(none);
    return;
  }
  sel.disabled = !!DIFF;
  button.disabled = false;
  list.forEach(function (s) {
    var option = text('option', null, s.id);
    option.value = s.id;
    option.title = (s.board || '—') + ' · ' + s.opened + ' · ' + (s.decision || s.status);
    sel.appendChild(option);
  });
  if (!compareWith || !list.some(function (s) { return s.id === compareWith; })) {
    compareWith = list[0].id;
  }
  sel.value = compareWith;
}

function toggleDiff() {
  if (DIFF) { DIFF = null; renderSession(); return; }
  if (!CURRENT || !compareWith) return;
  op('session_diff', { a: compareWith, b: CURRENT.session.id }).then(function (r) {
    DIFF = r;
    renderSession();
  }).catch(function () {});
}

function openSession() {
  if (!selectedBoard) { setStatus(t('bench-boards-empty'), true); return; }
  var board = BOARDS.filter(function (b) { return b.id === selectedBoard; })[0] || {};
  op('session_open', {
    board: selectedBoard,
    toolchain: board.toolchain || 'ccs',
    holder: 'person',
    plan: planDraft || '',
    acceptance: acceptanceDraft || ''
  }).then(function (s) {
    DIFF = null;
    return selectSession(s.id);
  }).then(loadSessions).then(loadBoards).catch(function () {});
}

// Closing is a judgement: the dialog asks what this run settled and, when the
// run declared an acceptance condition, which of met / not-met / undecided
// applies. The engine refuses a silent close in that case.
function openCloseDialog() {
  if (!CURRENT || CURRENT.session.status !== 'open') return;
  var s = CURRENT.session;
  $('closeTitle').textContent = t('bench-close-title');
  $('closeAcceptance').textContent = s.acceptance
    ? t('bench-acceptance') + ': ' + s.acceptance
    : t('bench-acceptance-none');
  $('closeNote').value = '';
  $('closeDialog').showModal();
}

function closeWith(decision) {
  if (!CURRENT) return;
  op('session_close', {
    session: CURRENT.session.id,
    note: $('closeNote').value.trim(),
    decision: decision,
    author: 'person'
  }).then(function () {
    $('closeDialog').close();
    DIFF = null;
    return selectSession(CURRENT.session.id);
  }).then(loadSessions).then(loadBoards).catch(function () {});
}

function selectSession(id) {
  DIFF = null;
  stopReplay(true);
  $('exportPath').textContent = '';
  $('removePath').textContent = '';
  if (!id) { CURRENT = null; renderSession(); return Promise.resolve(); }
  return op('session_show', { session: id }).then(function (r) {
    CURRENT = r;
    renderSession();
  }).catch(function () {});
}

// The run can grow while the human is not looking. Two ways it does: an agent
// calling session_act on this run from anywhere, and a toolchain call made
// straight at the operations while this run is the focused one. The second
// only happens while it is focused, but the first does not need focus at all,
// so an open run always watches itself. A closed run is watched until someone
// signs it - the reviewer may be at another desk. A note landing is worth the
// redraw too: it is the agent's conclusion, and it is the thing a person reads
// first.
function runSignature(s) {
  // The summary counts every action, while `actions` is only the tail the
  // window asked for: a long run must still be seen to grow.
  var total = (s.summary && s.summary.actions) || (s.actions || []).length;
  return [s.status, s.decision || '', s.sealed ? 'sealed' : '', s.signed ? 'signed' : '',
          total, (s.notes || []).length].join('|');
}

function pollLive() {
  if (document.hidden || !CURRENT || DIFF) return;
  if (CURRENT.session.sealed) return;
  var seen = runSignature(CURRENT.session);
  api('op', { name: 'session_show', params: { session: CURRENT.session.id } })
    .then(function (r) {
      if (!r || !r.ok) return;
      if (runSignature(r.result.session) === seen) return;
      // Rows arrive while the person is reading: follow them only when the
      // last row was already in view, keep the row they opened open, and
      // otherwise leave the scroll alone.
      var list = $('timelineList');
      var atEnd = list.scrollHeight - list.scrollTop - list.clientHeight < 40;
      var keep = list.scrollTop;
      var openRows = {};
      Array.prototype.forEach.call(list.querySelectorAll('.row[aria-expanded="true"]'), function (el) {
        openRows[el.getAttribute('data-n')] = true;
      });
      CURRENT = r.result;
      renderSession();
      Array.prototype.forEach.call(list.querySelectorAll('.row'), function (el) {
        if (openRows[el.getAttribute('data-n')]) el.setAttribute('aria-expanded', 'true');
      });
      list.scrollTop = atEnd ? list.scrollHeight : keep;
      loadSessions();
      loadBoards();
      setStatus(t('bench-action-arrived'));
    })
    .catch(function () {});
}

// ---- replay ----------------------------------------------------------------
// An archive can be walked by the time its actions took, which is not the time
// on the wall: the idle gaps between a flash and the next read are dropped, so
// one axis holds three 40 ms reads and one 26 minute flash. Scrubbing dims what
// has not happened yet and marks the action in flight, so "slow" is seen rather
// than inferred from a share bar.
var REPLAY = { at: null, total: 0, playing: false, timer: null };
var REPLAY_SPEED = 4;

function replayTotal() {
  return (CURRENT.actions || []).reduce(function (sum, a) { return sum + (a.seconds || 0); }, 0);
}

function replayBounds() {
  var out = [];
  var at = 0;
  (CURRENT.actions || []).forEach(function (a) {
    var d = a.seconds || 0;
    out.push([at, at + d]);
    at += d;
  });
  return out;
}

function applyReplay() {
  var rows = $('timelineList').querySelectorAll('.row');
  if (REPLAY.at === null) {
    Array.prototype.forEach.call(rows, function (el) {
      el.classList.remove('pending', 'inflight');
    });
    return;
  }
  var bounds = replayBounds();
  Array.prototype.forEach.call(rows, function (el, i) {
    var b = bounds[i];
    el.classList.remove('pending', 'inflight');
    if (!b) return;
    if (REPLAY.at >= b[1]) return;
    if (REPLAY.at >= b[0]) el.classList.add('inflight');
    else el.classList.add('pending');
  });
}

function replayClock(at, total) {
  return duration(at) + ' / ' + duration(total);
}

function renderReplay() {
  var bar = $('replayBar');
  if (!bar) return;
  var total = CURRENT ? replayTotal() : 0;
  REPLAY.total = total;
  var show = !!CURRENT && !DIFF && (CURRENT.actions || []).length > 0 && total >= 0.5;
  bar.hidden = !show;
  if (!show) {
    if (REPLAY.playing || REPLAY.at !== null) stopReplay(true);
    applyReplay();
    return;
  }
  var value = REPLAY.at === null ? total : Math.min(REPLAY.at, total);
  $('replayRange').max = String(Math.round(total * 1000));
  $('replayRange').value = String(Math.round(value * 1000));
  $('replayClock').textContent = replayClock(value, total);
  $('replayPlay').textContent = t(REPLAY.playing ? 'bench-replay-pause' : 'bench-replay-play');
  applyReplay();
}

function setReplayAt(at) {
  REPLAY.at = Math.max(0, Math.min(REPLAY.total, at));
  $('replayRange').value = String(Math.round(REPLAY.at * 1000));
  $('replayClock').textContent = replayClock(REPLAY.at, REPLAY.total);
  applyReplay();
}

function stopReplay(backToEnd) {
  if (REPLAY.timer) clearInterval(REPLAY.timer);
  REPLAY.timer = null;
  REPLAY.playing = false;
  if (backToEnd) REPLAY.at = null;
  if ($('replayPlay')) $('replayPlay').textContent = t('bench-replay-play');
  if (CURRENT) {
    $('replayClock').textContent = replayClock(REPLAY.at === null ? REPLAY.total : REPLAY.at, REPLAY.total);
    $('replayRange').value = String(Math.round((REPLAY.at === null ? REPLAY.total : REPLAY.at) * 1000));
  }
  applyReplay();
}

function toggleReplay() {
  if (REPLAY.playing) { stopReplay(false); return; }
  if (!(REPLAY.total > 0)) return;
  if (REPLAY.at === null || REPLAY.at >= REPLAY.total) setReplayAt(0);
  REPLAY.playing = true;
  $('replayPlay').textContent = t('bench-replay-pause');
  REPLAY.timer = setInterval(function () {
    var next = (REPLAY.at || 0) + REPLAY_SPEED * 0.1;
    if (next >= REPLAY.total) { setReplayAt(REPLAY.total); stopReplay(true); return; }
    setReplayAt(next);
  }, 100);
}

function runAction() {
  if (!CURRENT) { setStatus(t('bench-no-session'), true); return; }
  if (CURRENT.session.status !== 'open') { setStatus(t('bench-session-closed'), true); return; }
  var name = $('opSel').value;
  var raw = $('opParams').value.trim();
  var params = {};
  if (raw) {
    try { params = JSON.parse(raw); }
    catch (e) { setStatus(String(e && e.message ? e.message : e), true); return; }
  }
  op('session_act', { session: CURRENT.session.id, op: name, params: JSON.stringify(params) })
    .then(function (r) {
      $('opParams').value = '';
      return selectSession(r.session);
    })
    .then(loadBoards)
    .catch(function () {});
}

function addNote() {
  if (!CURRENT) { setStatus(t('bench-no-session'), true); return; }
  var body = $('noteText').value.trim();
  if (!body) return;
  op('session_note', {
    session: CURRENT.session.id,
    text: body,
    anchors: $('noteAnchors').value.trim(),
    author: 'person'
  }).then(function () {
    $('noteText').value = '';
    $('noteAnchors').value = '';
    return selectSession(CURRENT.session.id);
  }).catch(function () {});
}

function renderSession() {
  var list = $('timelineList');
  list.textContent = '';
  var open = CURRENT && CURRENT.session.status === 'open';
  var panel = document.querySelector('.bench .panel.timeline');
  if (panel) panel.classList.toggle('comparing', !!DIFF);

  $('timelineEmpty').textContent = t('bench-timeline-empty');
  $('timelineEmpty').hidden = !!CURRENT;
  $('sessionSelect').value = CURRENT ? CURRENT.session.id : '';
  $('actBtn').disabled = !open || !!DIFF;
  $('opParams').disabled = !open || !!DIFF;
  $('opSel').disabled = !open || !!DIFF;
  $('sessionCloseBtn').disabled = !open;
  $('noteBtn').disabled = !CURRENT;
  $('exportBtn').disabled = !CURRENT;
  // Only a closed, unsigned run can be taken back: an open one is being
  // written into, and a signed one is final.
  $('removeBtn').disabled = !CURRENT || CURRENT.session.status === 'open' || !!CURRENT.session.sealed;
  renderDiffPicker();
  $('diffNote').hidden = !DIFF;

  if (!CURRENT) {
    $('sessionTitle').textContent = t('bench-timeline');
    $('sessionBadge').textContent = '';
    $('sessionBadge').className = 'badge';
    $('focusChip').hidden = true;
    $('sessionSummary').textContent = '';
    $('noteList').textContent = '';
    $('decisionLine').textContent = '';
    $('decisionLine').hidden = true;
    $('signLine').textContent = '';
    $('signLine').hidden = true;
    $('signBtn').hidden = true;
    $('agentEmpty').hidden = true;
    $('planText').value = planDraft;
    $('planText').readOnly = false;
    $('acceptanceText').value = acceptanceDraft;
    $('acceptanceText').readOnly = false;
    renderTargetStrip();
    return;
  }

  var s = CURRENT.session;
  var board = BOARDS.filter(function (b) { return b.id === s.board; })[0] || {};
  $('sessionTitle').textContent = (board.label || s.board || t('bench-timeline')) + ' · ' + shortTime(s.opened);
  var badge = $('sessionBadge');
  badge.textContent = t(s.sealed ? 'bench-session-sealed' : (open ? 'bench-session-held' : 'bench-session-closed'));
  badge.className = 'badge' + (open && !s.sealed ? '' : ' quiet');
  $('sessionBadge').title = CURRENT.path || '';

  if (DIFF) {
    var rows = DIFF.rows || [];
    var counts = { same: 0, changed: 0, added: 0, removed: 0 };
    rows.forEach(function (r) { counts[r.status] = (counts[r.status] || 0) + 1; });
    $('diffNote').textContent = fmt('bench-diff-summary', counts.same, counts.changed, counts.added, counts.removed);
    rows.forEach(function (r) { list.appendChild(renderDiffRow(r)); });
  } else {
    var actions = CURRENT.actions || [];
    var total = (CURRENT.session.summary || {}).seconds || 0;
    actions.forEach(function (a) { list.appendChild(renderRow(a, total)); });
  }

  var sum = CURRENT.session.summary || {};
  var summary = $('sessionSummary');
  summary.textContent = '';
  [['ok', sum.ok || 0], ['fail', sum.fail || 0], ['unknown', sum.unknown || 0]].forEach(function (pair) {
    var item = text('span', null, pair[0] + ' ');
    item.appendChild(text('b', null, pair[1]));
    summary.appendChild(item);
  });
  summary.appendChild(text('span', null, ((CURRENT.actions || []).length || 0) + ' × ' + duration(sum.seconds || 0)));

  var notes = CURRENT.notes || [];
  var noteList = $('noteList');
  noteList.textContent = '';
  notes.forEach(function (n) {
    var li = text('li');
    li.appendChild(text('span', 'meta', shortTime(n.at) + ' · ' + (n.author || '')));
    li.appendChild(text('span', null, n.text || ''));
    if (n.anchors && n.anchors.length) {
      li.appendChild(text('span', 'meta', '# ' + n.anchors.join(', ')));
    }
    noteList.appendChild(li);
  });
  $('agentEmpty').hidden = notes.length !== 0;

  $('planText').value = s.plan || '';
  $('planText').readOnly = true;
  $('acceptanceText').value = s.acceptance || '';
  $('acceptanceText').readOnly = true;
  renderDecisionLine();
  renderSignLine();
  renderFocusChip(s, open);
  renderTargetStrip();
  refreshStripSerial();
  renderReplay();
}

// The strip says what the target last said on the line, because that is the
// question a person at the bench asks before anything else. It is one fetch per
// session load, from the last capture the run holds -- not a live read.
var STRIP_SERIAL = null;

function refreshStripSerial() {
  STRIP_SERIAL = null;
  if (!CURRENT || !CURRENT.actions) return;
  var last = null;
  CURRENT.actions.forEach(function (a) {
    if (a.op === 'serial_tail' && a.evidence && a.evidence.length) last = a;
  });
  if (!last) return;
  op('evidence_show', { id: last.evidence[0] }).then(function (r) {
    var p = null;
    try { p = JSON.parse(r.payload || ''); } catch (e) { p = null; }
    if (!p || p.kind !== 'serial') return;
    var lines = p.lines || [];
    var tail = lines.length ? lines[lines.length - 1] : null;
    var at = (tail && tail.at) || '';
    // A strip says when on the clock, not which day the capture happened.
    if (at.length > 8) at = at.slice(-8);
    STRIP_SERIAL = { source: p.source || '', text: (tail && tail.text) || '', at: at };
    renderTargetStrip();
  }).catch(function () {});
}

// What a toolchain call an agent makes right now would land in. A live run says
// so in the accent colour; an open run that is not the one being written into
// says it is idle, and names the run that is — or that nothing is watching,
// which is the state worth catching before the agent runs three more steps.
function renderFocusChip(s, open) {
  var chip = $('focusChip');
  chip.className = 'chip';
  chip.title = '';
  if (!open) { chip.hidden = true; return; }
  chip.hidden = false;
  if (s.focused) {
    chip.className = 'chip focus';
    chip.textContent = t('bench-focus-live');
    return;
  }
  var other = SESSIONS.filter(function (x) { return x.focused; })[0];
  chip.className = 'chip idle';
  chip.textContent = other ? fmt('bench-focus-elsewhere', other.id || '') : t('bench-focus-none');
  chip.title = t('bench-focus-idle-hint');
}

// The judgement, with the red flag it may carry: a run called met while an
// action failed or stayed unknown says so here rather than hiding it.
function renderDecisionLine() {
  var el = $('decisionLine');
  el.textContent = '';
  el.hidden = true;
  if (!CURRENT) return;
  var s = CURRENT.session;
  if (!s.decision) return;
  var tone = s.decision === 'met' ? 'ok' : (s.decision === 'not-met' ? 'fail' : 'unknown');
  el.hidden = false;
  el.appendChild(text('span', 'label', t('bench-decision')));
  el.appendChild(text('span', 'chip ' + tone, t('bench-decision-' + s.decision)));
  if (s.closedBy || s.closed) {
    el.appendChild(text('span', 'meta', [s.closedBy, s.closed ? shortTime(s.closed) : ''].filter(Boolean).join(' · ')));
  }
  if (s.conflict) {
    var sum = s.summary || {};
    el.appendChild(text('span', 'conflict', fmt('bench-close-conflict', (sum.fail || 0) + (sum.unknown || 0))));
  }
}

// The sign-off: who made the judgement final, and what they said about it.
// A signed run is sealed, so the button that would sign it is gone.
function renderSignLine() {
  var line = $('signLine');
  var btn = $('signBtn');
  line.textContent = '';
  if (!CURRENT) { line.hidden = true; btn.hidden = true; return; }
  var s = CURRENT.session;
  var sealed = !!s.sealed;
  line.hidden = !sealed;
  if (sealed) {
    line.appendChild(text('span', 'label', t('bench-signed')));
    line.appendChild(text('span', 'chip ' + (s.signedAnswer === 'disputed' ? 'fail' : 'ok'),
                          t('bench-signed-' + (s.signedAnswer || 'agreed'))));
    line.appendChild(text('span', 'meta',
                          [s.signedBy, s.signed ? shortTime(s.signed) : ''].filter(Boolean).join(' · ')));
    if (s.signedNote) line.appendChild(text('span', 'meta', s.signedNote));
  }
  // Only a closed, unsigned run can be signed.
  btn.hidden = !(s.status === 'closed' && !sealed);
  btn.textContent = t('bench-sign');
}

function openSignDialog() {
  if (!CURRENT) return;
  $('signTitle').textContent = t('bench-sign-title');
  var s = CURRENT.session;
  $('signDecision').textContent = fmt('bench-sign-decision',
                                      t('bench-decision-' + (s.decision || 'undecided')),
                                      s.closedBy || '');
  $('signAuthor').value = '';
  $('signNote').value = '';
  $('signDialog').showModal();
}

// The run leaving the tool: one Markdown file with the plan, every action and
// its verdict, the conclusions and the commands to replay it. It is written
// beside the archive, so nothing is asked and nothing is overwritten.
function exportRun() {
  if (!CURRENT) return;
  var id = CURRENT.session.id;
  $('exportBtn').disabled = true;
  op('session_export', { session: id }).then(function (r) {
    $('exportPath').textContent = r.path;
    $('exportPath').title = r.path;
    setStatus(fmt('bench-export-done', r.path));
  }).catch(function () {}).then(function () {
    $('exportBtn').disabled = !CURRENT;
  });
}

// A stray run leaves the picker. The dialog says what goes and what stays: the
// file is deleted, the evidence is not, because another run may cite it.
function openRemoveDialog() {
  if (!CURRENT) return;
  $('removeTitle').textContent = t('bench-remove-title');
  $('removeBody').textContent = t('bench-remove-body');
  $('removePath').textContent = CURRENT.path || '';
  $('removePath').title = CURRENT.path || '';
  $('removeDialog').showModal();
}

function removeRun() {
  if (!CURRENT) return;
  var id = CURRENT.session.id;
  op('session_remove', { session: id }).then(function () {
    $('removeDialog').close();
    CURRENT = null;
    DIFF = null;
    return loadSessions();
  }).then(function () {
    renderSession();
    if (!CURRENT && SESSIONS.length) return selectSession(SESSIONS[0].id);
  }).catch(function () {});
}

function signWith(answer) {
  if (!CURRENT) return;
  var author = $('signAuthor').value.trim();
  op('session_sign', {
    session: CURRENT.session.id,
    author: author,
    answer: answer,
    note: $('signNote').value.trim()
  }).then(function () {
    $('signDialog').close();
    return selectSession(CURRENT.session.id);
  }).then(loadSessions).catch(function () {});
}

// A flash takes eighteen seconds and a read takes one millisecond. The bar
// makes that gap visible at a glance; the number beside it keeps it exact.
function durationCell(seconds, total) {
  var cell = text('span', 'row-dur');
  var track = text('span', 'row-track');
  var fill = text('i');
  var share = total > 0 ? Math.min(1, (seconds || 0) / total) : 0;
  fill.style.width = (seconds > 0 ? Math.max(6, share * 100) : 0) + '%';
  track.appendChild(fill);
  cell.appendChild(track);
  cell.appendChild(text('span', null, duration(seconds)));
  return cell;
}

function renderRow(a, total) {
  var li = text('li', 'row ' + (a.verdict || 'unknown'));
  li.setAttribute('aria-expanded', 'false');
  // A row is identified by its action number, so a live redraw can restore
  // the one the person had open instead of folding it shut every 3 seconds.
  if (a.n !== undefined) li.setAttribute('data-n', String(a.n));

  var line = text('div', 'row-line');
  line.appendChild(text('span', 'row-time', shortTime(a.at)));
  line.appendChild(text('span', 'row-op', a.op));
  line.appendChild(chip(a.verdict));
  line.appendChild(durationCell(a.seconds, total));
  line.appendChild(text('span', 'row-result', a.message || a.reason || ''));
  li.appendChild(line);

  var more = text('div', 'row-more');
  var input = a.input || {};
  if (a.reason && a.reason !== 'ok') {
    more.appendChild(text('div', null, 'reason: ' + a.reason));
  }
  if (a.next) more.appendChild(text('div', null, t('verdict-next') + ': ' + a.next));
  more.appendChild(text('div', null, t('bench-command') + ': ' + cliLine(a.op, input)));

  var evidence = a.evidence || [];
  if (evidence.length) {
    var evLine = text('div');
    evLine.appendChild(text('span', null, t('bench-evidence') + ': '));
    evidence.forEach(function (id) {
      var link = text('button', 'link', id);
      link.type = 'button';
      link.addEventListener('click', function (e) {
        e.stopPropagation();
        showEvidence(id);
      });
      evLine.appendChild(link);
      evLine.appendChild(text('span', null, ' '));
    });
    more.appendChild(evLine);
  }
  li.appendChild(more);

  line.addEventListener('click', function () {
    li.setAttribute('aria-expanded', li.getAttribute('aria-expanded') === 'true' ? 'false' : 'true');
  });
  return li;
}

// A diff row carries both sides: the verdict each run gave this step, and the
// evidence of either. `same` rows are kept so the two runs stay aligned.
function renderDiffRow(row) {
  var status = row.status || 'same';
  var a = row.a;
  var b = row.b;
  var face = b || a;
  var li = text('li', 'row diff ' + status);
  li.setAttribute('aria-expanded', 'false');

  var line = text('div', 'row-line');
  line.appendChild(text('span', 'row-status', t('bench-diff-' + status)));
  line.appendChild(text('span', 'row-op', face.op));
  var change = text('span', 'verdict-change');
  if (a) change.appendChild(chip(a.verdict));
  if (a && b) change.appendChild(text('span', 'arrow', '\u2192'));
  if (b) change.appendChild(chip(b.verdict));
  line.appendChild(change);
  line.appendChild(text('span', 'row-dur', duration(face.seconds)));
  line.appendChild(text('span', 'row-result', (b && b.message) || (a && a.message) || ''));
  li.appendChild(line);

  var more = text('div', 'row-more');
  [['bench-diff-before', a], ['bench-diff-after', b]].forEach(function (pair) {
    if (!pair[1]) return;
    var side = pair[1];
    more.appendChild(text('div', null, t(pair[0]) + ': ' + side.verdict +
      (side.reason && side.reason !== 'ok' ? ' · ' + side.reason : '')));
  });
  var evLine = text('div');
  evLine.appendChild(text('span', null, t('bench-evidence') + ': '));
  var any = false;
  [[a, 'bench-diff-before'], [b, 'bench-diff-after']].forEach(function (pair) {
    var side = pair[0];
    if (!side || !(side.evidence || []).length) return;
    any = true;
    evLine.appendChild(text('span', 'meta', t(pair[1]) + ' '));
    side.evidence.forEach(function (id) {
      var link = text('button', 'link', id);
      link.type = 'button';
      link.addEventListener('click', function (e) {
        e.stopPropagation();
        showEvidence(id);
      });
      evLine.appendChild(link);
      evLine.appendChild(text('span', null, ' '));
    });
  });
  if (any) more.appendChild(evLine);
  li.appendChild(more);

  line.addEventListener('click', function () {
    li.setAttribute('aria-expanded', li.getAttribute('aria-expanded') === 'true' ? 'false' : 'true');
  });
  return li;
}

function renderTargetStrip() {
  var strip = $('targetStrip');
  strip.textContent = '';
  var boardId = CURRENT ? CURRENT.session.board : selectedBoard;
  var board = BOARDS.filter(function (b) { return b.id === boardId; })[0];
  if (!board) {
    strip.appendChild(text('span', 'empty', fmt('bench-strip-empty', boardId || '—')));
    return;
  }
  strip.appendChild(text('span', null, t('bench-target')));
  strip.appendChild(text('b', null, board.label || board.id));
  [
    [t('bench-board-part'), board.part],
    [t('bench-board-probe'), board.probe],
    [t('bench-board-serial'), board.serial],
    [t('bench-strip-toolchain'), board.toolchain]
  ].forEach(function (pair) {
    if (!pair[1]) return;
    strip.appendChild(text('span', null, pair[0]));
    strip.appendChild(text('b', null, pair[1]));
  });
  strip.appendChild(text('span', 'empty',
    board.state === 'held' ? fmt('bench-board-held', board.holder || '?') : t('bench-board-free')));
  if (STRIP_SERIAL && STRIP_SERIAL.text) {
    strip.appendChild(text('span', 'strip-tail',
      fmt('bench-strip-tail', STRIP_SERIAL.text, STRIP_SERIAL.at)));
    strip.lastChild.title = fmt('bench-strip-tail-title', STRIP_SERIAL.source);
  }
}

// ---- evidence --------------------------------------------------------------
// A capture is not JSON to the person reading it: a boot log read as text is
// the record. Anything else stays as it was stored, verbatim.
function renderPayload(pre, payload) {
  pre.textContent = '';
  var parsed = null;
  try { parsed = JSON.parse(payload); } catch (e) { parsed = null; }
  if (parsed && parsed.kind === 'serial' && parsed.lines) {
    pre.appendChild(text('span', 'serial-head',
      fmt('bench-serial-head', parsed.source || '—',
          parsed.lines.length, parsed.bytes || 0)));
    (parsed.lines || []).forEach(function (line) {
      var row = text('span', 'serial-line', line.text === undefined ? '' : line.text);
      if (line.at) row.insertBefore(text('span', 'serial-at', line.at), row.firstChild);
      pre.appendChild(row);
    });
    if (parsed.dropped) {
      pre.appendChild(text('span', 'serial-head', fmt('bench-serial-dropped', parsed.dropped)));
    }
    return;
  }
  pre.textContent = payload;
}

function showEvidence(id) {
  op('evidence_show', { id: id }).then(function (r) {
    $('evidenceTitle').textContent = fmt('bench-evidence-title', id);
    $('evidencePath').textContent = r.path || '';
    renderPayload($('evidenceBody'), r.payload || '');
    $('evidenceDialog').showModal();
  }).catch(function () {});
}

// ---- operations list -------------------------------------------------------
function loadOps() {
  return api('ops').then(function (r) {
    OPS = (r && r.ops) || [];
    var sel = $('opSel');
    sel.textContent = '';
    OPS.forEach(function (o) {
      var option = text('option', null, o.name);
      option.value = o.name;
      option.title = o.description || '';
      sel.appendChild(option);
    });
    sel.value = 'ccs_status';
  }).catch(function () {});
}

// ---- about and update ------------------------------------------------------
function openAbout() {
  api('appMeta').then(function (meta) {
    $('aboutVersion').textContent = fmt('label-version', (meta && meta.version) || '');
  }).catch(function () {});
  api('appUpdateState').then(function (r) {
    $('aboutUpdate').textContent = (r && r.phrase) || t('update-idle');
  }).catch(function () { $('aboutUpdate').textContent = t('update-idle'); });
  $('aboutDialog').showModal();
}

function checkUpdates() {
  $('aboutUpdate').textContent = t('update-checking');
  api('appUpdateCheck').then(function (r) {
    $('aboutUpdate').textContent = (r && r.phrase) || '';
    $('aboutDownloadBtn').disabled = !(r && r.state === 'available');
  }).catch(function () { $('aboutUpdate').textContent = t('update-error'); });
}

function downloadUpdate() {
  $('aboutUpdate').textContent = t('update-downloading');
  api('appUpdateDownload').then(function (r) {
    $('aboutUpdate').textContent = (r && r.phrase) || '';
  }).catch(function () { $('aboutUpdate').textContent = t('update-error'); });
}

// ---- theme -----------------------------------------------------------------
function applyTheme(theme) {
  document.documentElement.setAttribute('data-theme', theme);
  $('iconMoon').style.display = theme === 'light' ? 'none' : '';
  $('iconSun').style.display = theme === 'light' ? '' : 'none';
  try { localStorage.setItem('jig-theme', theme); } catch (e) { /* no storage */ }
}

function initTheme() {
  var saved = null;
  try { saved = localStorage.getItem('jig-theme'); } catch (e) { saved = null; }
  var theme = saved || (window.matchMedia && window.matchMedia('(prefers-color-scheme: light)').matches ? 'light' : 'dark');
  applyTheme(theme);
}

// ---- boot ------------------------------------------------------------------
function applyStrings() {
  document.documentElement.lang = lang;
  $('brand').textContent = t('app-name');
  $('tagline').textContent = t('tagline');
  $('refreshBtn').textContent = t('action-refresh');
  $('refreshBtn').title = t('action-refresh');
  $('aboutBtn').textContent = t('action-about');
  $('boardsHead').textContent = t('bench-boards');
  $('lblBoardLabel').textContent = t('bench-board-label');
  $('lblBoardPart').textContent = t('bench-board-part');
  $('lblBoardProbe').textContent = t('bench-board-probe');
  $('lblBoardSerial').textContent = t('bench-board-serial');
  $('lblBoardToolchain').textContent = t('bench-board-toolchain');
  $('lblBoardWorkspace').textContent = t('bench-board-workspace');
  $('boardAddBtn').textContent = t('bench-board-add');
  $('sessionOpenBtn').textContent = t('bench-session-open');
  $('sessionCloseBtn').textContent = t('bench-session-close');
  $('diffSelect').setAttribute('aria-label', t('bench-diff-with'));
  $('diffBtn').textContent = t('bench-diff');
  $('actBtn').textContent = t('bench-act');
  $('replayPlay').textContent = t('bench-replay-play');
  $('replayPlay').title = t('bench-replay-hint');
  $('replayEnd').textContent = t('bench-replay-end');
  $('replayRange').title = t('bench-replay-hint');
  $('opParams').placeholder = t('bench-params');
  $('agentHead').textContent = t('bench-agent');
  $('lblPlan').textContent = t('bench-plan');
  $('planText').title = t('bench-plan-hint');
  $('lblAcceptance').textContent = t('bench-acceptance');
  $('acceptanceText').placeholder = t('bench-acceptance-hint');
  $('lblNote').textContent = t('bench-note');
  $('noteAnchors').placeholder = t('bench-anchors');
  $('noteBtn').textContent = t('bench-add-note');
  $('agentEmpty').textContent = t('bench-agent-empty');
  $('exportBtn').textContent = t('bench-export');
  $('exportBtn').title = t('bench-export-hint');
  $('removeBtn').textContent = t('bench-remove');
  $('removeBtn').title = t('bench-remove-hint');
  $('removeConfirmBtn').textContent = t('bench-remove-confirm');
  $('removeCancelBtn').textContent = t('bench-remove-cancel');
  $('lblCloseNote').textContent = t('bench-close-note');
  $('closeMetBtn').textContent = t('bench-close-met');
  $('closeNotMetBtn').textContent = t('bench-close-not-met');
  $('closeUndecidedBtn').textContent = t('bench-close-undecided');
  $('closeCancelBtn').textContent = t('bench-close-cancel');
  $('signBtn').textContent = t('bench-sign');
  $('signCancelBtn').textContent = t('bench-sign-cancel');
  $('signAgreeBtn').textContent = t('bench-sign-agreed');
  $('signDisputeBtn').textContent = t('bench-sign-disputed');
  $('lblSignAuthor').textContent = t('bench-sign-author');
  $('lblSignNote').textContent = t('bench-sign-note');
  $('evidenceCloseBtn').textContent = t('action-close');
  $('aboutTitle').textContent = t('app-name');
  $('aboutCheckBtn').textContent = t('action-check-updates');
  $('aboutDownloadBtn').textContent = t('action-download-update');
  $('aboutDownloadBtn').disabled = true;
  $('aboutCloseBtn').textContent = t('action-close');
}

function boot() {
  initTheme();
  api('i18nStrings').then(function (strings) {
    S = strings || {};
    applyStrings();
    return Promise.all([loadBoards(), loadSessions(), loadOps()]);
  }).then(function () {
    if (SESSIONS.length) selectSession(SESSIONS[0].id);
    renderSession();
    setInterval(pollLive, 3000);
  }).catch(function (e) {
    var msg = 'boot error: ' + (e && (e.code || e.message) || e);
    setStatus(msg, true);
  });

  $('boardForm').addEventListener('submit', addBoard);
  $('sessionOpenBtn').addEventListener('click', openSession);
  $('sessionCloseBtn').addEventListener('click', openCloseDialog);
  $('sessionSelect').addEventListener('change', function () { selectSession($('sessionSelect').value); });
  $('diffBtn').addEventListener('click', toggleDiff);
  $('diffSelect').addEventListener('change', function () {
    compareWith = $('diffSelect').value;
    if (DIFF) { DIFF = null; }
    if (compareWith && CURRENT) {
      op('session_diff', { a: compareWith, b: CURRENT.session.id }).then(function (r) {
        DIFF = r;
        renderSession();
      }).catch(function () {});
    }
  });
  $('closeMetBtn').addEventListener('click', function () { closeWith('met'); });
  $('signBtn').addEventListener('click', openSignDialog);
  $('signAgreeBtn').addEventListener('click', function () { signWith('agreed'); });
  $('signDisputeBtn').addEventListener('click', function () { signWith('disputed'); });
  $('closeNotMetBtn').addEventListener('click', function () { closeWith('not-met'); });
  $('closeUndecidedBtn').addEventListener('click', function () { closeWith('undecided'); });
  $('actBtn').addEventListener('click', runAction);
  $('replayPlay').addEventListener('click', toggleReplay);
  $('replayEnd').addEventListener('click', function () { stopReplay(true); });
  $('replayRange').addEventListener('input', function () {
    stopReplay(false);
    setReplayAt(Number($('replayRange').value) / 1000);
  });
  $('noteBtn').addEventListener('click', addNote);
  $('exportBtn').addEventListener('click', exportRun);
  $('removeBtn').addEventListener('click', openRemoveDialog);
  $('removeConfirmBtn').addEventListener('click', removeRun);
  $('refreshBtn').addEventListener('click', function () {
    loadBoards(); loadSessions();
    if (CURRENT) selectSession(CURRENT.session.id);
  });
  $('aboutBtn').addEventListener('click', openAbout);
  $('aboutCheckBtn').addEventListener('click', checkUpdates);
  $('aboutDownloadBtn').addEventListener('click', downloadUpdate);
  $('themeToggle').addEventListener('click', function () {
    var now = document.documentElement.getAttribute('data-theme') === 'light' ? 'dark' : 'light';
    applyTheme(now);
  });
  $('planText').addEventListener('input', function () { planDraft = $('planText').value; });
  $('acceptanceText').addEventListener('input', function () { acceptanceDraft = $('acceptanceText').value; });
}

document.addEventListener('DOMContentLoaded', boot);
