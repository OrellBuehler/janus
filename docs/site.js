(function () {
  var SCENES = {
    back: '<div class="scene back"><i class="sun"></i><i class="far"></i><i class="near"></i><i class="lake"></i></div>',
    front: '<div class="scene front"><i class="head"></i><i class="body"></i></div>'
  };
  var MARGIN = 0.04;
  var other = function (cam) { return cam === 'back' ? 'front' : 'back'; };
  var clamp = function (v, lo, hi) { return Math.min(hi, Math.max(lo, v)); };
  var round = function (v) { return Math.round(v * 1000) / 1000; };

  function frames(state) {
    var main = state.primary, second = other(main), out = {};
    if (state.preset === 'pip') {
      out[main] = [0, 0, 1, 1];
      out[second] = [state.pip.x, state.pip.y, state.pip.w, state.pip.w];
    } else if (state.preset === 'sideBySide') {
      out[main] = [0, 0, state.split, 1];
      out[second] = [state.split, 0, 1 - state.split, 1];
    } else {
      out[main] = [0, 0, 1, state.split];
      out[second] = [0, state.split, 1, 1 - state.split];
    }
    return out;
  }

  function place(element, frame, isPip) {
    element.style.left = frame[0] * 100 + '%';
    element.style.top = frame[1] * 100 + '%';
    element.style.width = frame[2] * 100 + '%';
    element.style.height = frame[3] * 100 + '%';
    element.classList.toggle('pip', isPip);
    element.style.zIndex = isPip ? 2 : 1;
  }

  // ---- the live phone ----
  var screen = document.getElementById('screen');
  var feeds = { back: document.getElementById('feed-back'), front: document.getElementById('feed-front') };
  var divider = document.getElementById('divider');
  var stateBox = document.getElementById('state');
  var eventsBox = document.getElementById('events');
  var recFlag = document.getElementById('rec-flag');
  var timer = document.getElementById('timer');
  var shutter = document.getElementById('shutter');
  feeds.back.innerHTML = SCENES.back;
  feeds.front.innerHTML = SCENES.front;

  var state = { preset: 'pip', primary: 'back', pip: { x: 0.62, y: 0.5, w: 0.34 }, split: 0.5 };
  var recording = null;
  var events = [];

  function describe(s) {
    var f = frames(s), second = other(s.primary);
    var list = function (a) { return '[' + a.map(function (v) { return round(v).toFixed(2); }).join(', ') + ']'; };
    return { preset: s.preset, primary: s.primary, second: second, main: list(f[s.primary]), small: list(f[second]) };
  }

  function render() {
    var f = frames(state), second = other(state.primary);
    place(feeds[state.primary], f[state.primary], false);
    place(feeds[second], f[second], state.preset === 'pip');
    divider.className = 'divider' + (state.preset === 'sideBySide' ? ' v' : state.preset === 'topBottom' ? ' h' : '');
    divider.style.left = state.preset === 'sideBySide' ? state.split * 100 + '%' : '';
    divider.style.top = state.preset === 'topBottom' ? state.split * 100 + '%' : '';
    document.querySelectorAll('.panel .seg button').forEach(function (b) {
      b.classList.toggle('on', b.dataset.preset === state.preset);
    });
    var d = describe(state);
    var cls = function (cam) { return cam === 'back' ? 'b' : 'f'; };
    stateBox.innerHTML =
      '<span class="k">preset </span>' + d.preset + '\n' +
      '<span class="k">' + d.primary + '  </span><span class="' + cls(d.primary) + '">' + d.main + '</span>\n' +
      '<span class="k">' + d.second + ' </span><span class="' + cls(d.second) + '">' + d.small + '</span>';
  }

  function commit() {
    render();
    if (!recording) { return; }
    var d = describe(state);
    var time = ((performance.now() - recording.start) / 1000).toFixed(2);
    events.push('<span class="k">' + time + 's</span>  ' + d.preset + ' · ' + d.second + ' <span class="' + (d.second === 'back' ? 'b' : 'f') + '">' + d.small + '</span>');
    eventsBox.innerHTML = events.slice(-5).join('\n');
  }

  function setRecording(on) {
    if (on) {
      recording = { start: performance.now() };
      events = [];
      recording.tick = setInterval(function () {
        var s = Math.floor((performance.now() - recording.start) / 1000);
        timer.textContent = String(Math.floor(s / 60)).padStart(2, '0') + ':' + String(s % 60).padStart(2, '0');
      }, 250);
      timer.textContent = '00:00';
      commit();
    } else {
      clearInterval(recording.tick);
      var count = events.length;
      recording = null;
      eventsBox.innerHTML += '\n<span class="k">stopped · ' + count + ' layout event' + (count === 1 ? '' : 's') + ' saved</span>';
    }
    timer.hidden = !on;
    shutter.classList.toggle('on', on);
    shutter.setAttribute('aria-label', on ? 'Stop recording' : 'Start recording');
    recFlag.textContent = on ? '● recording' : 'not recording';
    recFlag.classList.toggle('on', on);
  }

  function swap() {
    state.primary = other(state.primary);
    commit();
  }

  shutter.addEventListener('click', function () { setRecording(!recording); });
  shutter.addEventListener('pointerdown', function (e) { e.stopPropagation(); });
  document.getElementById('swap').addEventListener('click', swap);
  document.querySelectorAll('.panel .seg button').forEach(function (b) {
    b.addEventListener('click', function () {
      state.preset = b.dataset.preset;
      state.split = 0.5;
      commit();
    });
  });

  var drag = null, lastTap = 0;
  function point(e) {
    var r = screen.getBoundingClientRect();
    return { x: (e.clientX - r.left) / r.width, y: (e.clientY - r.top) / r.height };
  }
  screen.addEventListener('pointerdown', function (e) {
    var p = point(e);
    drag = { kind: null, start: p, moved: false };
    if (state.preset === 'pip') {
      var q = state.pip;
      if (p.x >= q.x && p.x <= q.x + q.w && p.y >= q.y && p.y <= q.y + q.w) {
        drag.kind = 'pip';
        drag.dx = p.x - q.x;
        drag.dy = p.y - q.y;
      }
    } else {
      var along = state.preset === 'sideBySide' ? p.x : p.y;
      if (Math.abs(along - state.split) < 0.09) { drag.kind = 'split'; }
    }
    screen.setPointerCapture(e.pointerId);
  });
  screen.addEventListener('pointermove', function (e) {
    if (!drag) { return; }
    var p = point(e);
    if (Math.abs(p.x - drag.start.x) + Math.abs(p.y - drag.start.y) > 0.03) { drag.moved = true; }
    if (!drag.kind || !drag.moved) { return; }
    screen.classList.add('dragging');
    if (drag.kind === 'pip') {
      state.pip.x = clamp(p.x - drag.dx, MARGIN, 1 - MARGIN - state.pip.w);
      state.pip.y = clamp(p.y - drag.dy, MARGIN, 1 - MARGIN - state.pip.w);
    } else {
      state.split = clamp(state.preset === 'sideBySide' ? p.x : p.y, 0.3, 0.7);
    }
    render();
  });
  function release() {
    if (!drag) { return; }
    var wasDrag = drag.moved && drag.kind;
    screen.classList.remove('dragging');
    if (wasDrag && drag.kind === 'pip') {
      var cx = state.pip.x + state.pip.w / 2, cy = state.pip.y + state.pip.w / 2;
      state.pip.x = cx < 0.5 ? MARGIN : 1 - MARGIN - state.pip.w;
      state.pip.y = cy < 0.5 ? MARGIN + 0.06 : 1 - MARGIN - state.pip.w - 0.12;
      commit();
    } else if (wasDrag) {
      if (Math.abs(state.split - 0.5) < 0.04) { state.split = 0.5; }
      commit();
    } else if (!drag.moved) {
      var now = performance.now();
      if (now - lastTap < 350) { swap(); lastTap = 0; } else { lastTap = now; }
    }
    drag = null;
  }
  screen.addEventListener('pointerup', release);
  screen.addEventListener('pointercancel', release);
  render();

  // ---- recomposition minis ----
  var miniPrimary = 'back';
  function renderMinis() {
    document.querySelectorAll('.mini').forEach(function (mini) {
      if (!mini.firstChild) {
        mini.innerHTML = '<div class="feed" data-cam="back">' + SCENES.back + '</div><div class="feed" data-cam="front">' + SCENES.front + '</div>';
      }
      var s = { preset: mini.dataset.preset, primary: miniPrimary, pip: { x: 0.58, y: 0.58, w: 0.36 }, split: 0.5 };
      var f = frames(s);
      mini.querySelectorAll('.feed').forEach(function (feed) {
        var cam = feed.dataset.cam;
        place(feed, f[cam], s.preset === 'pip' && cam !== miniPrimary);
      });
    });
  }
  document.querySelectorAll('.recompose .seg button').forEach(function (b) {
    b.addEventListener('click', function () {
      miniPrimary = b.dataset.primary;
      document.querySelectorAll('.recompose .seg button').forEach(function (x) { x.classList.toggle('on', x === b); });
      renderMinis();
    });
  });
  renderMinis();

  // ---- format probe ----
  var ladder = document.getElementById('ladder');
  var rungs = Array.prototype.slice.call(ladder.querySelectorAll('.rung'));
  var probeRun = 0;
  function settle(rung) {
    var cost = parseFloat(rung.dataset.cost);
    rung.classList.remove('wait');
    rung.style.setProperty('--w', Math.min(100, cost * 50));
    rung.classList.toggle('over', cost > 1);
    rung.classList.toggle('fits', cost <= 1);
    rung.querySelector('.res').textContent = cost > 1 ? 'cost ' + cost.toFixed(2) + ' · no' : 'cost ' + cost.toFixed(2) + ' · used';
  }
  function probe(animated) {
    var run = ++probeRun;
    if (!animated) { rungs.forEach(settle); return; }
    rungs.forEach(function (rung) {
      rung.classList.add('wait');
      rung.classList.remove('over', 'fits');
      rung.style.setProperty('--w', 0);
      rung.querySelector('.res').textContent = '';
    });
    rungs.forEach(function (rung, index) {
      setTimeout(function () {
        if (run !== probeRun) { return; }
        rung.querySelector('.res').textContent = 'measuring…';
        rung.classList.remove('wait');
        setTimeout(function () { if (run === probeRun) { settle(rung); } }, 500);
      }, 300 + index * 900);
    });
  }
  probe(false);
  var calm = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  document.getElementById('rerun').addEventListener('click', function () { probe(!calm); });
  if (!calm && 'IntersectionObserver' in window) {
    var seen = new IntersectionObserver(function (entries) {
      if (entries[0].isIntersecting) { seen.disconnect(); probe(true); }
    }, { threshold: 0.6 });
    seen.observe(ladder);
  }
})();
