// The game's main menu background, redrawn in code (no game art): a "waterfall" of shotgun shells, live (red) and
// blank (blue), each at a fixed angle, falling straight down at a constant speed in two layers (the near layer moves
// faster), lit by two warm orange lights at the left and right edges, with fog into the dark. The numbers come from the
// game's menu scene: the shells fall 0.243 units a second (5.03 units per 20.7 s loop) seen from 1.75 and 2.85 units
// away with a 54 degree field of view. Drawn at a low resolution, cut down to a few colour levels with ordered
// dithering and scaled up without smoothing.
(() => {
  "use strict";
  const cv = document.getElementById("shells");
  if (!cv) return;
  const ctx = cv.getContext("2d");
  const low = document.createElement("canvas");
  const g = low.getContext("2d", { willReadFrequently: true });
  const PIX = 2;                      // one low-res pixel = 2 screen pixels
  const LEVELS = 9;                   // colour levels per channel (posterised, like the game's screen filter)
  const FALL = 0.2428;                // world units per second (the game's waterfall)
  const VIEW = 2 * Math.tan(27 * Math.PI / 180); // visible height per unit of distance (54 degree field of view)
  const SHELL = 0.55;                 // shell length in world units, as it appears in the menu
  const LAYERS = [1.75, 2.85];        // the two waterfalls' distances from the camera
  const BAYER = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map((v) => (v / 16 - 0.5));
  let W = 0, H = 0, shells = [], running = true, last = 0, grime = null;
  const reduce = matchMedia("(prefers-reduced-motion: reduce)");
  const rnd = (a, b) => a + Math.random() * (b - a);

  // grime: blotchy noise laid over every shell (it moves with the shell)
  function makeGrime() {
    const n = document.createElement("canvas");
    n.width = n.height = 96;
    const q = n.getContext("2d");
    const im = q.createImageData(96, 96);
    const coarse = Array.from({ length: 13 * 13 }, () => Math.random());
    for (let y = 0; y < 96; y++) for (let x = 0; x < 96; x++) {
      const cx = x / 8, cy = y / 8, ix = Math.floor(cx), iy = Math.floor(cy), fx = cx - ix, fy = cy - iy;
      const c = (i, j) => coarse[((iy + j) % 12) * 13 + ((ix + i) % 12)];
      const v = (c(0, 0) * (1 - fx) + c(1, 0) * fx) * (1 - fy) + (c(0, 1) * (1 - fx) + c(1, 1) * fx) * fy;
      const k = Math.round(255 * Math.min(1, 0.72 + 0.28 * v + (Math.random() - 0.5) * 0.14));
      const i = (y * 96 + x) * 4;
      im.data[i] = k; im.data[i + 1] = Math.round(k * 0.96); im.data[i + 2] = Math.round(k * 0.9); im.data[i + 3] = 255;
    }
    q.putImageData(im, 0, 0);
    return g.createPattern(n, "repeat");
  }

  // one shell at a fixed 3D angle somewhere in one of the two layers
  function make() {
    const layer = LAYERS[Math.random() < 0.5 ? 0 : 1];
    const d = Math.max(0.9, layer + rnd(-1.0, 1.0));          // the pile has depth of its own
    // a random direction in 3D: its picture-plane part gives the angle and the visible length
    const z = rnd(-1, 1), phi = rnd(0, Math.PI * 2), r = Math.sqrt(1 - z * z);
    const px = H / (VIEW * d);                                 // low-res pixels per world unit at this distance
    const len = SHELL * px;
    return {
      d, len, wid: len / 3.6,
      a: Math.atan2(r * Math.sin(phi), r * Math.cos(phi)),
      shown: r,                                                // 1 = side-on, 0 = end-on
      facing: z,                                               // >0: the brass end is turned towards us
      x: rnd(-0.08, 1.08) * W,
      y: rnd(-0.15, 1.15) * H,
      vy: FALL * px,                                           // the same world speed: near shells cross faster
      blank: Math.random() < 0.45,
      tone: rnd(0.8, 1.05),
    };
  }
  function resize() {
    W = Math.ceil(innerWidth / PIX); H = Math.ceil(innerHeight / PIX);
    low.width = W; low.height = H;
    cv.width = W * PIX; cv.height = H * PIX;
    ctx.imageSmoothingEnabled = false;
    grime = makeGrime();
    const n = Math.round(Math.min(150, Math.max(60, W * H / 1700)));
    shells = Array.from({ length: n }, make).sort((p, q) => q.d - p.d); // far ones first
  }

  // two warm side lights (the game's colour 0.945, 0.463, 0.224): strong at the screen edges, dark in the middle;
  // fog darkens the far shells
  function lighting(s) {
    const edge = Math.abs(s.x / W - 0.5) * 2;                  // 0 middle .. 1 edge
    const side = 0.04 + 1.15 * edge ** 1.9;               // the middle stays nearly black
    const fog = Math.exp(-(s.d - 0.9) * 0.25);
    return Math.min(1.15, side * fog) * s.tone;
  }
  const hull = (s, l) => s.blank ? `hsl(200 12% ${l}%)` : `hsl(356 54% ${l}%)`; // blue looks grey in orange light
  const brass = (l) => `hsl(16 24% ${l}%)`;
  const glow = (l) => `hsl(6 38% ${l}%)`;                     // pinkish-white shine of the glossy hulls                     // the orange of the lights in the highlights

  // a band shaded across the shell's width, its highlight on the side that faces the nearer light
  function band(s, lit, colour, peak, k) {
    const w = s.wid;
    const gr = g.createLinearGradient(0, -w / 2, 0, w / 2);
    const hi = lit ? 0.2 : 0.8;
    gr.addColorStop(0, colour(peak * 0.08 * k));
    gr.addColorStop(Math.max(0, hi - 0.12), colour(peak * 0.42 * k));
    gr.addColorStop(hi, glow(Math.min(80, peak * 1.5 * k)));   // a thin bright line
    gr.addColorStop(Math.min(1, hi + 0.07), colour(peak * 0.5 * k));
    gr.addColorStop(lit ? 0.7 : 0.3, colour(peak * 0.16 * k));
    gr.addColorStop(1, colour(peak * 0.04 * k));
    return gr;
  }

  function shell(s) {
    const k = lighting(s);
    if (k < 0.04) return;
    const w = s.wid, cap = Math.sqrt(Math.max(0, 1 - s.shown * s.shown)); // how far the end disc opens
    const L = s.len * s.shown, half = L / 2, head = s.len * 0.24 * s.shown;
    const lightAngle = s.x < W / 2 ? Math.PI : 0;              // the nearer light: left or right
    const lit = Math.sin(lightAngle - s.a) < 0;
    const base = s.facing >= 0 ? 1 : -1;                       // brass end at +x (towards us) or -x
    g.save();
    g.translate(s.x, s.y);
    g.rotate(s.a);
    if (L > 0.5) {
      g.fillStyle = band(s, lit, (l) => hull(s, l), s.blank ? 30 : 44, k);
      g.fillRect(base > 0 ? -half : -half + head, -w / 2, L - head, w);
      g.fillStyle = band(s, lit, brass, 72, k);
      g.fillRect(base > 0 ? half - head : -half, -w / 2, head, w);
      g.fillRect(base > 0 ? half - head * 0.18 : -half, -w * 0.56, head * 0.18, w * 1.12);
    }
    const endX = base > 0 ? half : -half;
    if (s.facing >= 0) {
      // the brass end towards us: disc, rings, primer
      g.fillStyle = brass(44 * k);
      g.beginPath(); g.ellipse(endX, 0, Math.max(0.5, w * 0.56 * cap), w * 0.56, 0, 0, Math.PI * 2); g.fill();
      g.strokeStyle = brass(22 * k); g.lineWidth = Math.max(0.5, w * 0.05);
      g.beginPath(); g.ellipse(endX, 0, Math.max(0.4, w * 0.42 * cap), w * 0.42, 0, 0, Math.PI * 2); g.stroke();
      g.fillStyle = brass(58 * k);
      g.beginPath(); g.ellipse(endX, 0, Math.max(0.3, w * 0.14 * cap), w * 0.14, 0, 0, Math.PI * 2); g.fill();
    } else {
      // the crimped end towards us
      const ex = -endX;
      g.fillStyle = hull(s, 22 * k);
      g.beginPath(); g.ellipse(ex, 0, Math.max(0.5, w * 0.5 * cap), w * 0.5, 0, 0, Math.PI * 2); g.fill();
      g.strokeStyle = hull(s, 9 * k); g.lineWidth = Math.max(0.5, w * 0.05);
      for (let i = 0; i < 6; i++) {
        const an = i * Math.PI / 3 + 0.3;
        g.beginPath(); g.moveTo(ex, 0); g.lineTo(ex + Math.cos(an) * w * 0.5 * cap, Math.sin(an) * w * 0.5); g.stroke();
      }
    }
    g.globalCompositeOperation = "multiply";
    g.fillStyle = grime;
    g.fillRect(-half - w, -w * 0.6, L + 2 * w, w * 1.2);
    g.globalCompositeOperation = "source-over";
    g.restore();
  }

  function posterise() {
    const img = g.getImageData(0, 0, W, H), d = img.data, step = 255 / (LEVELS - 1);
    for (let y = 0; y < H; y++) {
      for (let x = 0; x < W; x++) {
        const i = (y * W + x) * 4;
        if (d[i] + d[i + 1] + d[i + 2] < 18) { d[i] = d[i + 1] = d[i + 2] = 0; continue; }
        const t = BAYER[(y & 3) * 4 + (x & 3)] * step;
        const r = d[i] * 1.04 + 4, gg = d[i + 1] * 0.97 + 2, b = d[i + 2] * 0.92 + 3;
        d[i] = Math.round((r + t) / step) * step;
        d[i + 1] = Math.round((gg + t) / step) * step;
        d[i + 2] = Math.round((b + t) / step) * step;
      }
    }
    g.putImageData(img, 0, 0);
  }

  function frame(now) {
    const dt = Math.min(0.05, (now - last) / 1000 || 0);
    last = now;
    g.fillStyle = "#000";
    g.fillRect(0, 0, W, H);
    for (const s of shells) {
      s.y += s.vy * dt;
      // a waterfall: what leaves at the bottom comes back in at the top
      if (s.y - s.len > H) s.y -= H + 2 * s.len;
      shell(s);
    }
    posterise();
    ctx.drawImage(low, 0, 0, W * PIX, H * PIX);
    if (running) requestAnimationFrame(frame);
  }

  const btn = document.getElementById("motion");
  function setRunning(on) {
    running = on;
    if (btn) btn.textContent = on ? "Pause background" : "Play background";
    if (on) { last = performance.now(); requestAnimationFrame(frame); }
  }
  if (btn) btn.addEventListener("click", () => setRunning(!running));
  addEventListener("resize", () => { resize(); if (!running) frame(performance.now()); });
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) running = false;
    else if (btn && btn.textContent.startsWith("Pause")) setRunning(true);
  });
  resize();
  if (reduce.matches) { frame(performance.now()); setRunning(false); } else setRunning(true);
})();
