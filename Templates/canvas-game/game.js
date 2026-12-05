// Comet Dodge: a small canvas game. Drag to steer, avoid comets, collect stars.
const canvas = document.querySelector("#game");
const ctx = canvas.getContext("2d");
const overlay = document.querySelector("#overlay");
const scoreEl = document.querySelector("#score");
const bestEl = document.querySelector("#best");
const haptic = (style) => window.cider?.haptic(style);

let width = 0;
let height = 0;
let best = Number(localStorage.getItem("best") || 0);
let state = null;
let last = 0;

function resize() {
  const dpr = window.devicePixelRatio || 1;
  width = innerWidth;
  height = innerHeight;
  canvas.width = width * dpr;
  canvas.height = height * dpr;
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
}
addEventListener("resize", resize);
resize();

const backdrop = Array.from({ length: 80 }, () => ({
  x: Math.random(), y: Math.random(), r: Math.random() * 1.4 + 0.3, speed: Math.random() * 0.03 + 0.01,
}));

function newGame() {
  return {
    ship: { x: width / 2, y: height - 120, r: 14, targetX: width / 2, targetY: height - 120 },
    comets: [],
    stars: [],
    score: 0,
    time: 0,
    spawn: 0,
    running: true,
  };
}

// ---- input: the ship follows your finger with an offset so it stays visible ----
let dragOffset = null;
canvas.addEventListener("pointerdown", (e) => {
  if (!state?.running) return;
  dragOffset = { x: state.ship.x - e.clientX, y: state.ship.y - e.clientY };
});
canvas.addEventListener("pointermove", (e) => {
  if (!state?.running || !dragOffset) return;
  state.ship.targetX = Math.min(width - 16, Math.max(16, e.clientX + dragOffset.x));
  state.ship.targetY = Math.min(height - 40, Math.max(80, e.clientY + dragOffset.y));
});
addEventListener("pointerup", () => (dragOffset = null));

// ---- game loop ----
function update(dt) {
  const s = state;
  s.time += dt;
  s.ship.x += (s.ship.targetX - s.ship.x) * Math.min(1, dt * 14);
  s.ship.y += (s.ship.targetY - s.ship.y) * Math.min(1, dt * 14);

  // Comets come faster and more often over time.
  s.spawn -= dt;
  if (s.spawn <= 0) {
    const speed = 160 + s.time * 9 + Math.random() * 120;
    s.comets.push({ x: Math.random() * width, y: -30, r: 10 + Math.random() * 18, vx: (Math.random() - 0.5) * 60, vy: speed });
    if (Math.random() < 0.25) s.stars.push({ x: 20 + Math.random() * (width - 40), y: -20, vy: 140, spin: 0 });
    s.spawn = Math.max(0.18, 0.8 - s.time * 0.015);
  }

  for (const c of s.comets) { c.x += c.vx * dt; c.y += c.vy * dt; }
  for (const st of s.stars) { st.y += st.vy * dt; st.spin += dt * 3; }
  s.comets = s.comets.filter((c) => c.y < height + 40);
  s.stars = s.stars.filter((st) => st.y < height + 30);

  for (const st of s.stars) {
    if (Math.hypot(st.x - s.ship.x, st.y - s.ship.y) < s.ship.r + 14) {
      st.y = height + 100;
      s.score += 10;
      haptic("light");
    }
  }
  for (const c of s.comets) {
    if (Math.hypot(c.x - s.ship.x, c.y - s.ship.y) < c.r + s.ship.r * 0.8) return gameOver();
  }
  s.score += dt * 2;
}

function draw() {
  ctx.fillStyle = "#0b1020";
  ctx.fillRect(0, 0, width, height);
  ctx.fillStyle = "rgba(255,255,255,0.7)";
  for (const p of backdrop) {
    p.y = (p.y + p.speed * 0.016) % 1;
    ctx.beginPath();
    ctx.arc(p.x * width, p.y * height, p.r, 0, Math.PI * 2);
    ctx.fill();
  }
  if (!state) return;

  for (const c of state.comets) {
    const tail = ctx.createLinearGradient(c.x, c.y, c.x - c.vx * 0.25, c.y - c.vy * 0.25);
    tail.addColorStop(0, "rgba(251,146,60,0.8)");
    tail.addColorStop(1, "rgba(251,146,60,0)");
    ctx.strokeStyle = tail;
    ctx.lineWidth = c.r * 1.4;
    ctx.lineCap = "round";
    ctx.beginPath();
    ctx.moveTo(c.x, c.y);
    ctx.lineTo(c.x - c.vx * 0.25, c.y - c.vy * 0.25);
    ctx.stroke();
    ctx.fillStyle = "#fdba74";
    ctx.beginPath();
    ctx.arc(c.x, c.y, c.r, 0, Math.PI * 2);
    ctx.fill();
  }

  for (const st of state.stars) {
    ctx.save();
    ctx.translate(st.x, st.y);
    ctx.rotate(st.spin);
    ctx.fillStyle = "#fde047";
    ctx.beginPath();
    for (let i = 0; i < 10; i++) {
      const r = i % 2 ? 6 : 14;
      const a = (i * Math.PI) / 5;
      ctx.lineTo(Math.cos(a) * r, Math.sin(a) * r);
    }
    ctx.fill();
    ctx.restore();
  }

  const { x, y, r } = state.ship;
  ctx.fillStyle = "#38bdf8";
  ctx.beginPath();
  ctx.moveTo(x, y - r * 1.6);
  ctx.lineTo(x + r, y + r);
  ctx.lineTo(x, y + r * 0.5);
  ctx.lineTo(x - r, y + r);
  ctx.closePath();
  ctx.fill();

  scoreEl.textContent = Math.floor(state.score);
}

function frame(now) {
  const dt = Math.min(0.05, (now - last) / 1000 || 0);
  last = now;
  if (state?.running) update(dt);
  draw();
  requestAnimationFrame(frame);
}

function gameOver() {
  state.running = false;
  haptic("error");
  const score = Math.floor(state.score);
  if (score > best) {
    best = score;
    localStorage.setItem("best", String(best));
  }
  showBest();
  document.querySelector("#message").textContent = `Score ${score}. Best ${best}.`;
  document.querySelector("#start").textContent = "Play again";
  overlay.hidden = false;
}

function showBest() {
  bestEl.textContent = best ? `Best ${best}` : "";
}

document.querySelector("#start").addEventListener("click", () => {
  state = newGame();
  overlay.hidden = true;
  haptic("medium");
});

showBest();
requestAnimationFrame(frame);
