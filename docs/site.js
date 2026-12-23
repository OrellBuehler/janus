(function () {
  var SCENES = {
    back: '<div class="scene back"><i class="sun"></i><i class="far"></i><i class="near"></i><i class="lake"></i></div>',
    front: '<div class="scene front"><i class="head"></i><i class="body"></i></div>'
  };
  var MARGIN = 0.04, ATTACH = 0.06;
  var other = function (cam) { return cam === 'back' ? 'front' : 'back'; };
  var clamp = function (v, lo, hi) { return Math.min(hi, Math.max(lo, v)); };
  var all = function (selector) { return Array.prototype.slice.call(document.querySelectorAll(selector)); };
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

  var presetButtons = all('.panel .seg button');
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
    choose(presetButtons, presetButtons.filter(function (b) { return b.dataset.preset === state.preset; })[0]);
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
    log(events.slice(-5).join('\n'));
  }

  function log(html) {
    eventsBox.innerHTML = html;
    eventsBox.scrollTop = eventsBox.scrollHeight;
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
      log(eventsBox.innerHTML + '\n<span class="k">stopped · ' + count + ' layout event' + (count === 1 ? '' : 's') + ' saved</span>');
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
  presetButtons.forEach(function (b) {
    b.addEventListener('click', function () {
      state.preset = b.dataset.preset;
      state.split = 0.5;
      commit();
    });
  });

  // As in the app, the small picture stays where it is dropped and only attaches to a margin it is near.
  // The margins start below the badge and above the shutter.
  function attach(value, size, low, high, reach) {
    if (value <= low + reach) { return low; }
    if (value >= high - size - reach) { return high - size; }
    return value;
  }
  function snapPiP() {
    var badge = document.getElementById('badge'), across = 9 / 16;
    var top = (badge.offsetTop + badge.offsetHeight) / screen.clientHeight;
    var bottom = shutter.offsetTop / screen.clientHeight;
    state.pip.x = attach(state.pip.x, state.pip.w, MARGIN, 1 - MARGIN, ATTACH);
    state.pip.y = attach(state.pip.y, state.pip.w, top + MARGIN * across, bottom - MARGIN * across, ATTACH * across);
  }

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
      state.pip.x = clamp(p.x - drag.dx, 0, 1 - state.pip.w);
      state.pip.y = clamp(p.y - drag.dy, 0, 1 - state.pip.w);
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
      snapPiP();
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
  snapPiP();
  render();

  // ---- recomposition minis ----
  var miniPrimary = 'back';
  function renderMinis() {
    document.querySelectorAll('#minis .mini').forEach(function (mini) {
      if (!mini.firstChild) {
        mini.innerHTML = '<div class="feed" data-cam="back">' + SCENES.back + '</div><div class="feed" data-cam="front">' + SCENES.front + '</div>';
      }
      var primary = mini.dataset.fixed || miniPrimary;
      var s = { preset: mini.dataset.preset, primary: primary, pip: { x: 0.58, y: 0.58, w: 0.36 }, split: 0.5 };
      var f = frames(s);
      mini.querySelectorAll('.feed').forEach(function (feed) {
        var cam = feed.dataset.cam;
        place(feed, f[cam], s.preset === 'pip' && cam !== primary);
      });
    });
  }
  var primaryButtons = all('.recompose .seg button');
  primaryButtons.forEach(function (b) {
    b.addEventListener('click', function () {
      miniPrimary = b.dataset.primary;
      choose(primaryButtons, b);
      renderMinis();
    });
  });
  renderMinis();

  // ---- feature examples ----
  var calm = window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  function watch(element, change) {
    if (!('IntersectionObserver' in window)) { return false; }
    new IntersectionObserver(function (entries) {
      var on = entries[entries.length - 1].isIntersecting;
      element.classList.toggle('offscreen', !on);
      if (change) { change(on); }
    }).observe(element);
    return true;
  }
  all('[data-pause]').forEach(function (element) { watch(element); });

  // Runs `step` with the seconds since the last picture, while playing and on screen.
  function player(button, element, step) {
    var playing = !calm, visible = true, request = 0, last = null;
    function tick(now) {
      request = 0;
      if (!playing || !visible) { return; }
      if (last !== null) { step(Math.min(now - last, 100) / 1000); }
      last = now;
      request = requestAnimationFrame(tick);
    }
    function run() {
      button.textContent = playing ? 'Pause the example' : 'Play the example';
      element.classList.toggle('paused', !playing);
      if (playing && visible && !request) {
        last = null;
        request = requestAnimationFrame(tick);
      }
    }
    button.addEventListener('click', function () { playing = !playing; run(); });
    if (watch(element, function (on) { visible = on; run(); })) { visible = false; }
    run();
    return function () { return playing; };
  }

  function choose(buttons, chosen) {
    buttons.forEach(function (b) {
      b.classList.toggle('on', b === chosen);
      b.setAttribute('aria-pressed', String(b === chosen));
    });
  }

  var PERSON = '<i class="say"></i><i class="head"><i class="mouth"></i></i><i class="body"></i>';
  var PEOPLE = {
    back: '<div class="scene back person"><i class="far"></i>' + PERSON + '</div>',
    front: '<div class="scene front person">' + PERSON + '</div>'
  };
  var WHO = { front: 'You', back: 'Them' };

  function pair(mini) {
    var out = {};
    ['back', 'front'].forEach(function (cam) {
      var feed = document.createElement('div');
      feed.className = 'feed';
      feed.innerHTML = PEOPLE[cam];
      mini.appendChild(feed);
      out[cam] = feed;
    });
    return out;
  }

  function arrange(shown, primary) {
    var f = frames({ preset: 'pip', primary: primary, pip: { x: 0.56, y: 0.57, w: 0.39 }, split: 0.5 });
    ['back', 'front'].forEach(function (cam) { place(shown[cam], f[cam], cam !== primary); });
  }

  // sound: which side is heard how loud
  var soundFeeds = pair(document.getElementById('sound-phone'));
  var sound = { primary: 'back', mix: 'follow' };
  var WAVE = [4, 9, 16, 28, 44, 34, 20, 30, 52, 40, 24, 12, 8, 18, 36, 56, 46, 30, 38, 22, 10, 16, 26, 14, 6];
  var bars = all('#demo-sound .bars').map(function (element) {
    element.innerHTML = WAVE.map(function () { return '<i></i>'; }).join('');
    var heights = element.dataset.side === 'back' ? WAVE : WAVE.slice().reverse();
    return { side: element.dataset.side, lines: Array.prototype.slice.call(element.children), heights: heights };
  });
  function levels() {
    if (sound.mix === 'front') { return { back: 0, front: 1 }; }
    if (sound.mix === 'back') { return { back: 1, front: 0 }; }
    if (sound.mix === 'both') { return { back: 0.708, front: 0.708 }; }
    var out = {};
    out[sound.primary] = 1;
    out[other(sound.primary)] = 0.25;
    return out;
  }
  function renderSound() {
    var level = levels();
    arrange(soundFeeds, sound.primary);
    bars.forEach(function (wave) {
      wave.lines.forEach(function (line, index) {
        line.style.height = Math.max(2, wave.heights[index] * level[wave.side]) + 'px';
      });
    });
    document.getElementById('sound-status').textContent = {
      follow: 'The ' + sound.primary + ' picture is large: its sound in full, the ' + other(sound.primary) + ' low.',
      front: 'Only the front sound plays.',
      back: 'Only the back sound plays.',
      both: 'Front and back alike.'
    }[sound.mix];
  }
  var mixButtons = all('#demo-sound [data-mix]');
  mixButtons.forEach(function (b) {
    b.addEventListener('click', function () {
      sound.mix = b.dataset.mix;
      choose(mixButtons, b);
      renderSound();
    });
  });
  document.getElementById('sound-swap').addEventListener('click', function () {
    sound.primary = other(sound.primary);
    renderSound();
  });
  renderSound();

  // automatic cuts: the app's rules for placing them, on an invented conversation
  var TURNS = [['back', 0, 7], ['front', 7.4, 9], ['back', 10.4, 15.6], ['front', 16, 21.6], ['back', 22, 22.7], ['front', 23, 24.2], ['back', 24.6, 30]];
  var LENGTH = 30;
  var PACES = { calm: { shot: 6, turn: 1.8 }, normal: { shot: 3, turn: 1 }, lively: { shot: 1.5, turn: 0.6 } };

  function join(runs, run) {
    var previous = runs[runs.length - 1];
    if (previous && previous.side === run.side && run.first - previous.last <= 1.5) {
      previous.last = run.last;
      previous.count += run.count;
    } else {
      runs.push({ side: run.side, first: run.first, last: run.last, count: run.count });
    }
  }
  function uninterrupted(runs, length) {
    var out = [];
    runs.forEach(function (run, index) {
      var before = out[out.length - 1], after = runs[index + 1];
      var interrupts = run.count < length && before && before.side !== run.side && after && after.side !== run.side;
      if (!interrupts) { join(out, run); }
    });
    return out;
  }
  function cutsFor(pace) {
    var rule = PACES[pace];
    var runs = TURNS.map(function (t) { return { side: t[0], first: t[1], last: t[2], count: t[2] - t[1] }; });
    var turns = uninterrupted(uninterrupted(runs, 0.3), rule.turn).filter(function (run) { return run.count >= rule.turn; });
    var cuts = [{ time: 0, large: turns[0].side }], previous = 0;
    turns.slice(1).forEach(function (run) {
      if (run.side === cuts[cuts.length - 1].large) { return; }
      var time = Math.max(run.first - 0.2, 0);
      if (time < previous + rule.shot) {
        time = previous + rule.shot;
        if (run.last - time < Math.min(rule.turn, 1)) { return; }
      }
      if (time > LENGTH - 1) { return; }
      cuts.push({ time: time, large: run.side });
      previous = time;
    });
    return cuts;
  }

  var cutFeeds = pair(document.getElementById('cuts-phone'));
  var speakerText = document.getElementById('cuts-speaker');
  var largeText = document.getElementById('cuts-large');
  var playhead = document.getElementById('playhead');
  var pace = 'normal', cuts = cutsFor(pace), clock = calm ? 18 : 5.5, onScreen = '';
  function span(from, to, side) {
    return '<i class="' + side + '" style="left:' + from / LENGTH * 100 + '%;width:' + (to - from) / LENGTH * 100 + '%"></i>';
  }
  all('#lanes .lane').forEach(function (lane) {
    if (lane.dataset.lane === 'large') { return; }
    lane.innerHTML = TURNS.filter(function (t) { return t[0] === lane.dataset.lane; }).map(function (t) { return span(t[1], t[2], t[0]); }).join('');
  });
  function showCuts() {
    var large = cuts.filter(function (cut) { return cut.time <= clock; }).pop().large;
    var turn = TURNS.filter(function (t) { return t[1] <= clock && clock < t[2]; })[0];
    var speaker = turn ? turn[0] : '';
    playhead.style.left = clock / LENGTH * 100 + '%';
    if (onScreen === large + speaker) { return; }
    onScreen = large + speaker;
    arrange(cutFeeds, large);
    ['back', 'front'].forEach(function (cam) { cutFeeds[cam].classList.toggle('talking', cam === speaker); });
    speakerText.textContent = speaker ? WHO[speaker] : '—';
    speakerText.className = speaker;
    largeText.textContent = WHO[large];
    largeText.className = large;
  }
  function renderPace() {
    cuts = cutsFor(pace);
    document.querySelector('#lanes [data-lane="large"]').innerHTML = cuts.map(function (cut, index) {
      return span(cut.time, index + 1 < cuts.length ? cuts[index + 1].time : LENGTH, cut.large);
    }).join('');
    var name = pace.charAt(0).toUpperCase() + pace.slice(1);
    document.getElementById('cuts-status').textContent = name + ': ' + (cuts.length - 1) + ' cuts in ' + LENGTH + ' seconds of invented talk.';
    onScreen = '';
    showCuts();
  }
  var paceButtons = all('#demo-cuts [data-pace]');
  paceButtons.forEach(function (b) {
    b.addEventListener('click', function () {
      pace = b.dataset.pace;
      choose(paceButtons, b);
      renderPace();
    });
  });
  renderPace();
  player(document.getElementById('cuts-play'), document.getElementById('demo-cuts'), function (seconds) {
    clock = (clock + seconds * 1.5) % LENGTH;
    showCuts();
  });

  // face: the frame of the small picture goes after the face, calmly
  var SIDE = 54, SLACK = 3, HOME = { x: 18, y: 33 };
  var movers = all('#demo-face .mover');
  var faceFrame = document.getElementById('face-frame');
  var faceSmall = document.getElementById('face-small');
  var following = true, faceTime = 0, face = { x: 64, y: 60 };
  function wanted() {
    return { x: clamp(face.x - SIDE / 2, 0, 90 - SIDE), y: clamp(face.y - 2 - 0.42 * SIDE, 0, 160 - SIDE) };
  }
  var goal = wanted(), aim = wanted();
  function showFace() {
    movers.forEach(function (mover) {
      mover.setAttribute('x', face.x.toFixed(2));
      mover.setAttribute('y', face.y.toFixed(2));
    });
    faceFrame.setAttribute('x', aim.x.toFixed(2));
    faceFrame.setAttribute('y', aim.y.toFixed(2));
    faceSmall.setAttribute('viewBox', aim.x.toFixed(2) + ' ' + aim.y.toFixed(2) + ' ' + SIDE + ' ' + SIDE);
  }
  var facePlaying = player(document.getElementById('face-play'), document.getElementById('demo-face'), function (seconds) {
    faceTime += seconds;
    face = { x: 45 + 19 * Math.sin(faceTime * 0.75 + 1.5) + 4 * Math.sin(faceTime * 1.9), y: 60 + 4 * Math.sin(faceTime * 0.9) };
    var target = following ? wanted() : HOME;
    var share = 1 - Math.exp(-seconds / (following ? 0.35 : 1.2));
    ['x', 'y'].forEach(function (axis) {
      var lag = target[axis] - goal[axis];
      var slack = following ? SLACK : 0;
      if (Math.abs(lag) > slack) { goal[axis] = target[axis] - (lag > 0 ? slack : -slack); }
      aim[axis] += clamp((goal[axis] - aim[axis]) * share, -45 * seconds, 45 * seconds);
    });
    showFace();
  });
  document.getElementById('face-follow').addEventListener('click', function () {
    following = !following;
    this.setAttribute('aria-pressed', String(following));
    document.getElementById('face-status').textContent = following ? 'The small picture follows the face.' : 'The small picture stays where it was set.';
    if (!facePlaying()) {
      goal = following ? wanted() : { x: HOME.x, y: HOME.y };
      aim = { x: goal.x, y: goal.y };
      showFace();
    }
  });
  showFace();

  // zoom
  var zoomButtons = all('.pill button');
  zoomButtons.forEach(function (b) {
    b.addEventListener('click', function () {
      choose(zoomButtons, b);
      document.getElementById('zoom-scene').style.transform = 'scale(' + 2 * b.dataset.zoom + ')';
    });
  });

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
  document.getElementById('rerun').addEventListener('click', function () { probe(!calm); });
  if (!calm && 'IntersectionObserver' in window) {
    var seen = new IntersectionObserver(function (entries) {
      if (entries[0].isIntersecting) { seen.disconnect(); probe(true); }
    }, { threshold: 0.6 });
    seen.observe(ladder);
  }
})();
