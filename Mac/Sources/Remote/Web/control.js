'use strict';
// Touch control: tap clicks, drag scrolls, hold right-clicks, hold then drag moves.
const touchButton = $('#touch');
const HOLD = 480, SLOP = 9;
let gesture, lastTap, scrolling = false, pendingScroll;
let target = 'sky';

function touching() { return touchButton.getAttribute('aria-pressed') === 'true'; }

async function input(event) {
  for (let tries = 0; ; tries++) {
    try { return await request('input', event); }
    catch (error) {
      // 429 means the Mac did not run this event, so it is safe to repeat.
      if (error.status !== 429 || tries >= 8) throw error;
      await new Promise(resolve => setTimeout(resolve, 60));
    }
  }
}
// Keep events in the order they were made.
let queue = Promise.resolve();
function sendInput(event) {
  const id = session;
  const job = queue.then(() => { if (id === session) return input(event); });
  queue = job.catch(() => {});
  return job.catch(error => { notice(error.message, true); throw error; });
}

// Position inside the picture as 0...1, or null on the black bars around it.
function locate(clientX, clientY) {
  const box = canvas.getBoundingClientRect();
  let x = clientX - box.left, y = clientY - box.top, width = box.width, height = box.height;
  if (player.classList.contains('rotated')) {
    [x, y] = [y, box.width - x];
    [width, height] = [height, width];
  }
  const scale = Math.min(width / canvas.width, height / canvas.height);
  const u = (x - (width - canvas.width * scale) / 2) / (canvas.width * scale);
  const v = (y - (height - canvas.height * scale) / 2) / (canvas.height * scale);
  return u >= 0 && u <= 1 && v >= 0 && v <= 1 ? {x: u, y: v} : null;
}

touchButton.onclick = () => {
  const on = !touching();
  touchButton.setAttribute('aria-pressed', String(on));
  canvas.classList.toggle('touching', on);
  cancelGesture();
  notice(on ? 'Tap to click, drag to scroll, hold to right-click, hold then drag to move.' : 'Touch control off.');
};

function cancelGesture() {
  clearTimeout(gesture?.timer);
  gesture = null;
  canvas.classList.remove('held');
}

canvas.addEventListener('pointerdown', event => {
  if (!touching()) return;
  // A second finger, or a tap on the black bars, brings the hidden controls back.
  if (gesture || !event.isPrimary) { cancelGesture(); return revealControls(); }
  const start = locate(event.clientX, event.clientY);
  if (!start) return revealControls();
  event.preventDefault();
  canvas.setPointerCapture(event.pointerId);
  const current = gesture = {id: event.pointerId, start, at: start, cx: event.clientX, cy: event.clientY, mode: 'tap'};
  current.timer = setTimeout(() => {
    if (gesture !== current || current.mode !== 'tap') return;
    current.mode = 'hold';
    canvas.classList.add('held');
  }, HOLD);
});

canvas.addEventListener('pointermove', event => {
  if (event.pointerId !== gesture?.id) return;
  const g = gesture;
  const now = locate(event.clientX, event.clientY);
  if ((g.mode === 'tap' || g.mode === 'hold') &&
      Math.hypot(event.clientX - g.cx, event.clientY - g.cy) > SLOP) {
    g.mode = g.mode === 'tap' ? 'scroll' : 'drag';
    clearTimeout(g.timer);
  }
  if (!now) return;
  if (g.mode === 'scroll') scrollBy(g.start, now.x - g.at.x, now.y - g.at.y);
  g.at = now;
});

function scrollBy(at, dx, dy) {
  pendingScroll ??= {at, dx: 0, dy: 0};
  pendingScroll.dx += dx * canvas.width;
  pendingScroll.dy += dy * canvas.height;
  if (!scrolling) flushScroll();
}
// Merge movement while a request is in flight so a slow link never builds a backlog.
async function flushScroll() {
  scrolling = true;
  try {
    while (pendingScroll) {
      const {at, dx, dy} = pendingScroll;
      pendingScroll = null;
      const limit = value => Math.max(-2000, Math.min(2000, Math.round(value)));
      await sendInput({type: 'scroll', x: at.x, y: at.y, dx: limit(dx), dy: limit(dy)});
    }
  } catch { pendingScroll = null; }
  finally { scrolling = false; }
}

canvas.addEventListener('pointerup', event => {
  if (event.pointerId !== gesture?.id) return;
  const g = gesture;
  cancelGesture();
  if (g.mode === 'tap') {
    const now = performance.now();
    const near = lastTap && now - lastTap.time < 420 &&
      Math.hypot(event.clientX - lastTap.cx, event.clientY - lastTap.cy) < 24;
    const count = near ? lastTap.count % 3 + 1 : 1;
    // Repeat taps reuse the first position so macOS reads them as a double-click.
    const point = near ? lastTap.point : g.start;
    lastTap = {time: now, cx: event.clientX, cy: event.clientY, count, point};
    sendInput({type: 'click', ...point, count}).catch(() => {});
  } else if (g.mode === 'hold') {
    sendInput({type: 'click', ...g.start, right: true}).catch(() => {});
  } else if (g.mode === 'drag') {
    sendInput({type: 'drag', ...g.start, toX: g.at.x, toY: g.at.y}).catch(() => {});
  }
});
canvas.addEventListener('pointercancel', cancelGesture);
canvas.addEventListener('contextmenu', event => { if (touching()) event.preventDefault(); });

for (const button of document.querySelectorAll('[data-target]')) {
  button.onclick = () => {
    target = button.dataset.target;
    for (const other of document.querySelectorAll('[data-target]')) {
      other.setAttribute('aria-pressed', String(other === button));
    }
    $('#keys').hidden = target !== 'mac';
    $('#line').placeholder = target === 'mac' ? 'Text for the active Mac app' : 'What should Skydive do?';
  };
}
for (const button of document.querySelectorAll('[data-key]')) {
  button.onclick = () => sendInput({
    type: 'key', key: button.dataset.key, command: 'command' in button.dataset
  }).catch(() => {});
}
$('#typing').onsubmit = async event => {
  event.preventDefault();
  const text = $('#line').value;
  if (!text) return;
  $('#send').disabled = true;
  try {
    if (target === 'mac') await sendInput({type: 'text', text});
    else notice(await request('command', {instruction: text.trim()}));
    if ($('#line').value === text) $('#line').value = '';
  } catch (error) { notice(error.message, true); }
  finally { $('#send').disabled = false; }
};
