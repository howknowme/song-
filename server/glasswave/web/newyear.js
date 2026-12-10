/* Glasswave · New Year
   Glass ornaments (ball, icicle, pine cone, star) and fir branches hang on buttons marked with data-ny,
   and a fir garland with lights spans the three tabs at the bottom. Everything runs on a small Verlet
   simulation: ornaments swing when you scroll, jolt when you press their button, can be grabbed and
   flung, and clink against each other. Turned on from December to mid-January, or in Settings. */
(() => {
  "use strict";
  const root = document.documentElement;
  const reduce = matchMedia("(prefers-reduced-motion: reduce)");

  // ---- on / off -----------------------------------------------------------
  const season = () => { const d = new Date(); return d.getMonth() === 11 || (d.getMonth() === 0 && d.getDate() <= 15); };
  const pref = (k, dflt) => { const v = localStorage.getItem(k); return v === null ? dflt : v === "1"; };
  let enabled = pref("gw-ny", season());
  let sound = pref("gw-ny-sound", true);

  // ---- palette (in tune with the graphite glass) -----------------------------
  const GLASS = [
    { base: "#8e2b3a", hi: "#e9a1aa" },  // cranberry
    { base: "#b08d4f", hi: "#f3e2b4" },  // champagne gold
    { base: "#7d8a99", hi: "#eef3f8" },  // frosted silver
    { base: "#2f5a46", hi: "#9fd0b3" },  // pine
    { base: "#4b5d78", hi: "#c3d3ea" },  // smoky blue glass
  ];
  const NEEDLE_DARK = "#1f3a2e", NEEDLE = "#3f6b4f", NEEDLE_TIP = "#7aa184";
  const BULBS = ["#ffd49a", "#ffe9c4", "#ffbf75", "#ffd49a", "#f2a3a3", "#bfe3c4"];

  // ---- canvas --------------------------------------------------------------
  const cv = document.createElement("canvas");
  cv.className = "ny-canvas";
  cv.setAttribute("aria-hidden", "true");
  const ctx = cv.getContext("2d");
  let W = 0, H = 0, dpr = 1;
  function resize() {
    dpr = Math.min(2, devicePixelRatio || 1);
    W = innerWidth; H = innerHeight;
    cv.width = Math.round(W * dpr); cv.height = Math.round(H * dpr);
    cv.style.width = W + "px"; cv.style.height = H + "px";
  }

  // ---- physics -------------------------------------------------------------
  const G = 0.42;          // gravity, px per frame²
  const DAMP = 0.988;
  const ITER = 8;

  class P {               // a Verlet point
    constructor(x, y, inv = 1) { this.x = this.px = x; this.y = this.py = y; this.inv = inv; this.pin = null; }
  }

  // A thread: points[0] is pinned to an anchor; the last point may carry an ornament.
  class Rope {
    constructor(pins, n, len) { this.pts = []; this.len = len; this.pins = pins; this.n = n; }
  }

  function step(points, links, iter = ITER) {
    for (const p of points) {
      if (p.pin) { const [x, y] = p.pin(); p.px = p.x; p.py = p.y; p.x = x; p.y = y; continue; }
      const vx = (p.x - p.px) * DAMP, vy = (p.y - p.py) * DAMP;
      p.px = p.x; p.py = p.y;
      p.x += vx; p.y += vy + G;
    }
    for (let k = 0; k < iter; k++) {
      for (const [a, b, len] of links) {
        const dx = b.x - a.x, dy = b.y - a.y, d = Math.hypot(dx, dy) || 1e-6;
        const wa = a.pin ? 0 : a.inv, wb = b.pin ? 0 : b.inv, w = wa + wb;
        if (!w) continue;
        const diff = (d - len) / d / w;
        a.x += dx * diff * wa; a.y += dy * diff * wa;
        b.x -= dx * diff * wb; b.y -= dy * diff * wb;
      }
    }
  }

  // ---- pointer -------------------------------------------------------------
  const ptr = { x: -999, y: -999, vx: 0, vy: 0, down: false, t: 0 };
  let grabbed = null, swallowClick = false;
  function push(p, radius, k) {
    if (p.pin) return;
    const d = Math.hypot(p.x - ptr.x, p.y - ptr.y);
    if (d > radius) return;
    const f = (1 - d / radius) * k;
    p.x += ptr.vx * f; p.y += ptr.vy * f;
  }

  // ---- glass clink ---------------------------------------------------------
  let ac = null, lastClink = 0;
  function clink(power) {
    if (!sound || !enabled || !ac || ac.state !== "running") return;
    const now = performance.now();
    if (now - lastClink < 70) return;
    lastClink = now;
    const t = ac.currentTime, vol = Math.min(0.05, 0.012 + power * 0.01);
    const base = 2300 + Math.random() * 1600;
    for (const [ratio, v] of [[1, 1], [2.76, 0.45], [5.4, 0.2]]) {
      const o = ac.createOscillator(), g = ac.createGain();
      o.type = "sine"; o.frequency.value = base * ratio;
      g.gain.setValueAtTime(vol * v, t);
      g.gain.exponentialRampToValueAtTime(0.0001, t + 0.5 / ratio + 0.15);
      o.connect(g).connect(ac.destination);
      o.start(t); o.stop(t + 0.8);
    }
  }
  function wakeAudio() {
    if (!sound) return;
    try { ac = ac || new (window.AudioContext || window.webkitAudioContext)(); if (ac.state === "suspended") ac.resume(); } catch {}
  }

  // ---- ornaments -----------------------------------------------------------
  // A hanging ornament: a thread from an anchor on an element's bottom edge.
  class Hanger {
    constructor(el, opts) {
      this.el = el; this.kind = opts.kind; this.c = opts.color; this.r = opts.r;
      this.fx = opts.fx; this.len = opts.len; this.seg = 4; this.anchor = [0, 0];
      this.pts = []; this.links = []; this.visible = false; this.phase = Math.random() * 6.28;
    }
    build(ax, ay) {
      const n = this.seg, sl = this.len / n;
      this.pts = [];
      for (let i = 0; i <= n; i++) this.pts.push(new P(ax, ay + i * sl, i === n ? 0.25 : 1));
      this.pts[0].pin = () => this.anchor;
      this.links = [];
      for (let i = 0; i < n; i++) this.links.push([this.pts[i], this.pts[i + 1], sl]);
    }
    get bob() { return this.pts[this.pts.length - 1]; }
    update(rect) {
      const ax = rect.left + rect.width * this.fx, ay = rect.bottom - 2;
      this.anchor = [ax, ay];
      if (!this.visible) { this.build(ax, ay); this.visible = true; }
      if (grabbed !== this) for (const p of this.pts) push(p, 30, 0.5);
      step(this.pts, this.links);
      if (grabbed === this) { const b = this.bob; b.x = ptr.x; b.y = ptr.y; constrainGrab(this); }
    }
    kick(power = 1) {
      const b = this.bob;
      b.px -= (Math.random() - 0.5) * 9 * power; b.py += 2 * power;
    }
    draw() { drawThread(this.pts); drawOrnament(this.kind, this.bob, this.pts[this.pts.length - 2], this.r, this.c); }
  }

  // keep a grabbed ornament within reach of its thread (it stretches a bit, then pulls back)
  function constrainGrab(h) {
    const [ax, ay] = h.anchor, b = h.bob, max = h.len * 2.4;
    const dx = b.x - ax, dy = b.y - ay, d = Math.hypot(dx, dy);
    if (d > max) { b.x = ax + dx / d * max; b.y = ay + dy / d * max; }
    // spread the stretch along the thread
    const n = h.pts.length - 1;
    for (let i = 1; i < n; i++) { const p = h.pts[i]; p.x += (ax + (b.x - ax) * i / n - p.x) * 0.5; p.y += (ay + (b.y - ay) * i / n - p.y) * 0.5; }
  }

  // A fir branch lying along an element's top edge: a chain of springy joints.
  class Branch {
    constructor(el, opts) {
      this.el = el; this.dir = opts.dir; this.fx = opts.fx; this.n = opts.n || 6; this.sl = opts.sl || 9;
      this.th = []; this.om = []; this.rest = [];
      for (let i = 0; i < this.n; i++) {
        this.rest.push(i === 0 ? -0.16 : 0.035 + Math.random() * 0.02);
        this.th.push(this.rest[i]); this.om.push(0);
      }
      this.joints = []; this.visible = false; this.cone = opts.cone;
    }
    update(rect) {
      const ax = rect.left + rect.width * this.fx, ay = rect.top - 1;
      let x = ax, y = ay, a = this.dir > 0 ? 0 : Math.PI;
      this.joints = [[x, y]];
      for (let i = 0; i < this.n; i++) {
        // spring towards the rest shape + a touch of gravity on the outer joints
        const acc = -0.09 * (this.th[i] - this.rest[i]) - 0.08 * this.om[i] + 0.004 * Math.cos(a) * this.dir * (i / this.n);
        this.om[i] += acc;
        a += this.th[i] * this.dir;
        const nx = x + Math.cos(a) * this.sl, ny = y + Math.sin(a) * this.sl;
        // the pointer brushes the needles
        const d = Math.hypot(nx - ptr.x, ny - ptr.y);
        if (d < 26) {
          const cross = (Math.cos(a) * ptr.vy - Math.sin(a) * ptr.vx) * this.dir;
          this.om[i] += cross * 0.006 * (1 - d / 26);
        }
        this.th[i] += this.om[i];
        x = nx; y = ny; this.joints.push([x, y]);
      }
      this.visible = true;
    }
    kick(power = 1) { for (let i = 0; i < this.n; i++) this.om[i] += (0.05 + Math.random() * 0.04) * power * (i % 2 ? 1 : -0.6); }
    draw() {
      // side twigs grow from the 2nd and 4th joints and move with the main stem
      const j = this.joints;
      for (const [at, side, len] of [[2, -1, 3], [4, -1, 2], [5, 1, 2]]) {
        if (at + 1 >= j.length) continue;
        const a = Math.atan2(j[at + 1][1] - j[at][1], j[at + 1][0] - j[at][0]) + side * 0.62 * this.dir;
        const twig = [j[at]];
        for (let i = 1; i <= len; i++) {
          const bend = a + side * 0.08 * i * this.dir + 0.05 * i;
          const [px, py] = twig[twig.length - 1];
          twig.push([px + Math.cos(bend) * this.sl * 0.75, py + Math.sin(bend) * this.sl * 0.75]);
        }
        drawFir(twig, 0.85);
      }
      drawFir(j, 1.05, this.cone);
    }
  }

  // The garland across the three tabs (or along the player bar on the desktop).
  class Garland {
    constructor() { this.el = null; this.pts = []; this.links = []; this.hangers = []; this.anchors = []; this.t = 0; }
    target() {
      if (matchMedia("(min-width: 900px)").matches) {
        const p = document.getElementById("player");
        return p && !p.hidden ? p : null;
      }
      return document.querySelector(".tabbar");
    }
    build(rect) {
      const w = rect.width, xs = [0.03, 1 / 3, 2 / 3, 0.97];
      this.fx = xs;
      this.anchors = xs.map((f) => [rect.left + w * f, rect.top - 6]);
      this.pts = []; this.links = []; this.spans = [];
      xs.forEach((f, k) => {
        if (k === xs.length - 1) return;
        const [x0, y0] = this.anchors[k], [x1] = this.anchors[k + 1];
        const span = x1 - x0, n = Math.max(6, Math.min(16, Math.round(span / 12))), sl = span * 1.0 / n;
        const start = this.pts.length ? this.pts[this.pts.length - 1] : null;
        const first = start || new P(x0, y0);
        if (!start) { first.pin = () => this.anchors[0]; this.pts.push(first); }
        const ids = [this.pts.length - 1];
        for (let i = 1; i <= n; i++) {
          const p = new P(x0 + span * i / n, y0);
          if (i === n) { const kk = k + 1; p.pin = () => this.anchors[kk]; }
          this.links.push([this.pts[this.pts.length - 1], p, sl]);
          this.pts.push(p); ids.push(this.pts.length - 1);
        }
        this.spans.push(ids);
      });
      // ornaments between the tabs and at the ends
      const kinds = [["star", 1, 8], ["ball", 0, 10], ["icicle", 2, 6.5], ["cone", 1, 8]];
      this.hangers = this.anchors.map(([x, y], k) => {
        const [kind, ci, r] = kinds[k];
        const h = { kind, c: GLASS[ci], r, len: k === 0 || k === 3 ? 10 : 16, pts: [], links: [] };
        const n = 3, sl = h.len / n;
        for (let i = 0; i <= n; i++) h.pts.push(new P(x, y + i * sl, i === n ? 0.25 : 1));
        h.pts[0].pin = () => this.anchors[k];
        for (let i = 0; i < n; i++) h.links.push([h.pts[i], h.pts[i + 1], sl]);
        h.anchor = this.anchors[k];
        return h;
      });
    }
    update() {
      const el = this.target();
      if (!el) { this.el = null; return; }
      const r = el.getBoundingClientRect();
      if (r.width < 50) { this.el = null; return; }
      if (el !== this.el || Math.abs((this.w || 0) - r.width) > 2) { this.el = el; this.w = r.width; this.build(r); }
      this.anchors.forEach((a, k) => { a[0] = r.left + r.width * this.fx[k]; a[1] = r.top - 6; });
      for (const p of this.pts) push(p, 34, 0.45);
      step(this.pts, this.links, 24);
      for (const h of this.hangers) {
        h.anchor = this.anchors[this.hangers.indexOf(h)];
        if (grabbed !== h) for (const p of h.pts) push(p, 30, 0.5);
        step(h.pts, h.links);
        if (grabbed === h) { const b = h.pts[h.pts.length - 1]; b.x = ptr.x; b.y = ptr.y; constrainGrab(Object.assign(h, { bob: b })); }
      }
      this.t += 1;
    }
    pluck(tab) {
      const ids = this.spans?.[tab];
      if (!ids) return;
      ids.forEach((id, i) => { const p = this.pts[id]; if (!p.pin) p.py -= Math.sin(Math.PI * i / (ids.length - 1)) * 7; });
      for (const h of this.hangers) { const b = h.pts[h.pts.length - 1]; b.px -= (Math.random() - 0.5) * 6; }
    }
    draw() {
      if (!this.el) return;
      drawFir(this.pts.map((p) => [p.x, p.y]), 0.72, false, true);
      // lights
      this.pts.forEach((p, i) => {
        if (i % 2 || p.pin) return;
        const tw = 0.55 + 0.45 * Math.sin(this.t * 0.035 + i * 1.7) * Math.sin(this.t * 0.011 + i);
        drawBulb(p.x, p.y + 1.5, BULBS[(i / 2) % BULBS.length | 0], reduce.matches ? 0.85 : tw);
      });
      for (const h of this.hangers) {
        drawThread(h.pts);
        drawOrnament(h.kind, h.pts[h.pts.length - 1], h.pts[h.pts.length - 2], h.r, h.c);
      }
    }
  }

  // ---- drawing -------------------------------------------------------------
  function drawThread(pts) {
    ctx.beginPath();
    ctx.moveTo(pts[0].x, pts[0].y);
    for (let i = 1; i < pts.length; i++) ctx.lineTo(pts[i].x, pts[i].y);
    ctx.strokeStyle = "rgba(230, 214, 170, .55)";
    ctx.lineWidth = 0.8;
    ctx.stroke();
  }

  function glassFill(cx, cy, r, c) {
    const g = ctx.createRadialGradient(cx - r * 0.35, cy - r * 0.4, r * 0.1, cx, cy, r * 1.05);
    g.addColorStop(0, c.hi);
    g.addColorStop(0.35, c.base);
    g.addColorStop(1, shade(c.base, -0.45));
    return g;
  }
  function shade(hex, k) {
    const n = parseInt(hex.slice(1), 16);
    const f = (v) => Math.max(0, Math.min(255, Math.round(k < 0 ? v * (1 + k) : v + (255 - v) * k)));
    return `rgb(${f(n >> 16)},${f((n >> 8) & 255)},${f(n & 255)})`;
  }
  function cap(w) {  // metal cap with a loop, drawn at the origin pointing up
    const g = ctx.createLinearGradient(-w, 0, w, 0);
    g.addColorStop(0, "#7a6a45"); g.addColorStop(0.45, "#f1e2b8"); g.addColorStop(1, "#6d5f40");
    ctx.fillStyle = g;
    ctx.fillRect(-w / 2, -2.6, w, 3.2);
    ctx.beginPath(); ctx.arc(0, -3.6, 1.4, 0, Math.PI * 2);
    ctx.strokeStyle = "#cdbb8a"; ctx.lineWidth = 0.7; ctx.stroke();
  }
  function specular(x, y, rx, ry, a = 0.75) {
    ctx.beginPath(); ctx.ellipse(x, y, rx, ry, -0.6, 0, Math.PI * 2);
    ctx.fillStyle = `rgba(255,255,255,${a})`; ctx.fill();
  }

  function drawOrnament(kind, bob, prev, r, c) {
    const ang = Math.atan2(bob.y - prev.y, bob.x - prev.x) - Math.PI / 2;
    ctx.save();
    ctx.translate(bob.x, bob.y);
    ctx.rotate(ang);
    ctx.shadowColor = "rgba(0,0,0,.35)"; ctx.shadowBlur = 6; ctx.shadowOffsetY = 3;
    if (kind === "ball") {
      ctx.beginPath(); ctx.arc(0, r + 1, r, 0, Math.PI * 2);
      ctx.fillStyle = glassFill(0, r + 1, r, c); ctx.fill();
      ctx.shadowColor = "transparent";
      // frosted band
      ctx.beginPath(); ctx.ellipse(0, r + 1, r * 0.98, r * 0.26, 0, 0, Math.PI * 2);
      ctx.strokeStyle = "rgba(255,255,255,.22)"; ctx.lineWidth = 1; ctx.stroke();
      specular(-r * 0.38, r * 0.55, r * 0.28, r * 0.16);
      cap(r * 0.55);
    } else if (kind === "icicle") {
      const L = r * 3.2;
      ctx.beginPath();
      ctx.moveTo(-r * 0.55, 1);
      ctx.bezierCurveTo(-r * 0.7, L * 0.35, -r * 0.2, L * 0.75, 0, L);
      ctx.bezierCurveTo(r * 0.2, L * 0.75, r * 0.7, L * 0.35, r * 0.55, 1);
      ctx.closePath();
      const g = ctx.createLinearGradient(-r, 0, r, 0);
      g.addColorStop(0, shade(c.base, -0.35)); g.addColorStop(0.35, c.hi); g.addColorStop(0.6, c.base); g.addColorStop(1, shade(c.base, -0.5));
      ctx.fillStyle = g; ctx.fill();
      ctx.shadowColor = "transparent";
      ctx.strokeStyle = "rgba(255,255,255,.25)"; ctx.lineWidth = 0.7;
      for (let i = 1; i < 5; i++) {   // spiral ribs
        const y = L * i / 5.5, w = r * 0.55 * (1 - i / 6);
        ctx.beginPath(); ctx.moveTo(-w, y - 2); ctx.quadraticCurveTo(0, y + 2, w, y - 1); ctx.stroke();
      }
      specular(-r * 0.22, L * 0.25, r * 0.12, L * 0.16, 0.6);
      cap(r * 0.9);
    } else if (kind === "cone") {
      const L = r * 2.4;
      ctx.beginPath(); ctx.ellipse(0, L / 2 + 1, r * 0.8, L / 2, 0, 0, Math.PI * 2);
      ctx.fillStyle = glassFill(0, L / 2, r, c); ctx.fill();
      ctx.shadowColor = "transparent";
      ctx.fillStyle = "rgba(255,255,255,.16)";
      for (let row = 1; row < 6; row++) {  // scales
        const y = L * row / 6.2 + 1, w = Math.sin(Math.PI * row / 6) * r * 0.75;
        for (let s = -1; s <= 1; s += 1) { ctx.beginPath(); ctx.arc(s * w * 0.55, y, r * 0.22, 0, Math.PI); ctx.fill(); }
      }
      specular(-r * 0.3, L * 0.35, r * 0.18, r * 0.3, 0.55);
      cap(r * 0.6);
    } else if (kind === "star") {
      ctx.beginPath();
      for (let i = 0; i < 10; i++) {
        const a = -Math.PI / 2 + i * Math.PI / 5, rr = i % 2 ? r * 0.45 : r;
        ctx.lineTo(Math.cos(a) * rr, r + 1 + Math.sin(a) * rr);
      }
      ctx.closePath();
      ctx.fillStyle = glassFill(0, r + 1, r, c); ctx.fill();
      ctx.shadowColor = "transparent";
      ctx.strokeStyle = "rgba(255,255,255,.35)"; ctx.lineWidth = 0.6; ctx.stroke();
      specular(-r * 0.2, r * 0.6, r * 0.18, r * 0.1, 0.7);
    }
    ctx.restore();
  }

  // fir needles along a polyline
  function drawFir(pts, scale = 1, cone = false, even = false) {
    ctx.save();
    ctx.lineCap = "round";
    ctx.beginPath(); ctx.moveTo(pts[0][0], pts[0][1]);
    for (const [x, y] of pts.slice(1)) ctx.lineTo(x, y);
    ctx.strokeStyle = "#3b2f22"; ctx.lineWidth = 1.6 * scale; ctx.stroke();
    for (let layer = 0; layer < 3; layer++) {
      ctx.strokeStyle = [NEEDLE_DARK, NEEDLE, NEEDLE_TIP][layer];
      ctx.lineWidth = (layer === 2 ? 1 : 1.3) * scale;
      ctx.beginPath();
      for (let i = 1; i < pts.length; i++) {
        const [x0, y0] = pts[i - 1], [x1, y1] = pts[i];
        const a = Math.atan2(y1 - y0, x1 - x0), seg = Math.hypot(x1 - x0, y1 - y0);
        const per = Math.max(2, Math.round(seg / 2.1));
        for (let s = 0; s < per; s++) {
          const t = (s + layer / 3) / per, x = x0 + (x1 - x0) * t, y = y0 + (y1 - y0) * t;
          const taper = even ? 1 : 1 - (i - 1 + t) / (pts.length * 1.15);
          const len = (11 - layer * 2.3) * scale * (0.5 + 0.5 * taper);
          for (const side of [-1, 1]) {
            const na = a + side * (0.82 - layer * 0.1) + ((s * 7 + i * 3) % 5 - 2) * 0.06;
            const down = Math.sin(na) > 0.25 && !even ? 0.5 : 1;
            ctx.moveTo(x, y); ctx.lineTo(x + Math.cos(na) * len * down, y + Math.sin(na) * len * down);
          }
        }
      }
      ctx.stroke();
    }
    if (cone) {  // a little pine cone at the tip
      const [x, y] = pts[pts.length - 1];
      ctx.fillStyle = "#6b4a2c"; ctx.beginPath(); ctx.ellipse(x, y + 4, 2.4, 4, 0, 0, Math.PI * 2); ctx.fill();
      ctx.fillStyle = "rgba(255,230,190,.25)"; ctx.fillRect(x - 1.6, y + 2, 3.2, 0.8); ctx.fillRect(x - 1.8, y + 4.5, 3.6, 0.8);
    }
    ctx.restore();
  }

  function drawBulb(x, y, color, glow) {
    ctx.save();
    ctx.globalCompositeOperation = "lighter";
    const g = ctx.createRadialGradient(x, y, 0, x, y, 11);
    g.addColorStop(0, hexA(color, 0.55 * glow)); g.addColorStop(1, hexA(color, 0));
    ctx.fillStyle = g; ctx.beginPath(); ctx.arc(x, y, 11, 0, Math.PI * 2); ctx.fill();
    ctx.restore();
    ctx.beginPath(); ctx.ellipse(x, y, 1.9, 2.7, 0, 0, Math.PI * 2);
    ctx.fillStyle = hexA(color, 0.55 + 0.45 * glow); ctx.fill();
  }
  function hexA(hex, a) {
    const n = parseInt(hex.slice(1), 16);
    return `rgba(${n >> 16},${(n >> 8) & 255},${n & 255},${a.toFixed(3)})`;
  }

  // ---- decor registry ------------------------------------------------------
  const decor = new Map();      // element -> [Hanger|Branch]
  const garland = new Garland();
  let seq = 0;
  // data-ny="ball icicle" (ornaments hang from the bottom edge) or "branch" / "branch-r" (fir on the top edge)
  function scan() {
    for (const el of document.querySelectorAll("[data-ny]")) {
      if (decor.has(el)) continue;
      const kinds = el.dataset.ny.split(/\s+/);
      const list = [];
      kinds.forEach((k, i) => {
        const n = seq++;
        if (k.startsWith("branch")) {
          const right = k !== "branch-r";
          list.push(new Branch(el, { dir: right ? 1 : -1, fx: right ? 0.04 : 0.96, n: 7, sl: 12, cone: n % 2 === 0 }));
        } else {
          const fx = kinds.length === 1 ? 0.78 : 0.25 + 0.5 * i / (kinds.length - 1);
          list.push(new Hanger(el, { kind: k, color: GLASS[n % GLASS.length], r: k === "icicle" ? 7 : 10.5,
                                     fx, len: 10 + (n % 3) * 7 }));
        }
      });
      decor.set(el, list);
    }
    for (const el of decor.keys()) if (!el.isConnected) decor.delete(el);
  }

  function allHangers() {
    const out = [];
    for (const list of decor.values()) for (const d of list) if (d instanceof Hanger && d.visible) out.push(d);
    return out;
  }

  // ornaments bump into each other
  function collide() {
    const hs = allHangers().map((h) => ({ b: h.bob, r: h.r * 1.05 }))
      .concat(garland.el ? garland.hangers.map((h) => ({ b: h.pts[h.pts.length - 1], r: h.r })) : []);
    for (let i = 0; i < hs.length; i++) for (let j = i + 1; j < hs.length; j++) {
      const a = hs[i].b, b = hs[j].b;
      const ay = a.y + hs[i].r, by = b.y + hs[j].r;  // ornament centres sit below the thread end
      const dx = b.x - a.x, dy = by - ay, d = Math.hypot(dx, dy), min = hs[i].r + hs[j].r;
      if (d >= min || d === 0) continue;
      const rel = Math.hypot((a.x - a.px) - (b.x - b.px), (a.y - a.py) - (b.y - b.py));
      const o = (min - d) / d / 2;
      a.x -= dx * o; a.y -= dy * o; b.x += dx * o; b.y += dy * o;
      if (rel > 1.2) clink(rel);
    }
  }

  // ---- loop ----------------------------------------------------------------
  let running = false, lastScan = 0;
  function frame(t) {
    if (!enabled) { running = false; ctx.clearRect(0, 0, cv.width, cv.height); return; }
    requestAnimationFrame(frame);
    if (document.hidden) return;
    if (t - lastScan > 600) { scan(); lastScan = t; }
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, W, H);
    const still = reduce.matches;
    for (const [el, list] of decor) {
      const r = el.getBoundingClientRect();
      const shown = r.width > 0 && r.height > 0 && r.bottom > -40 && r.top < H + 40 && !el.closest("[hidden]");
      for (const d of list) {
        if (!shown) { d.visible = false; continue; }
        if (still && d.visible && d instanceof Hanger) {   // reduced motion: hang still, follow the element
          d.anchor = [r.left + r.width * d.fx, r.bottom - 2];
          d.pts.forEach((p, i) => { p.x = d.anchor[0]; p.y = d.anchor[1] + i * d.len / d.seg; });
        } else d.update(r);
        d.draw();
      }
    }
    if (!still) garland.update(); else if (!garland.el) garland.update();
    garland.draw();
    if (!still) collide();
    ptr.vx *= 0.6; ptr.vy *= 0.6;
  }
  function start() {
    if (running || !enabled) return;
    running = true;
    requestAnimationFrame(frame);
  }

  // ---- input ---------------------------------------------------------------
  addEventListener("pointermove", (e) => {
    ptr.vx = e.clientX - ptr.x; ptr.vy = e.clientY - ptr.y;
    if (Math.abs(ptr.vx) > 80 || Math.abs(ptr.vy) > 80) { ptr.vx = 0; ptr.vy = 0; }  // pointer just entered
    ptr.x = e.clientX; ptr.y = e.clientY;
    if (enabled && e.pointerType === "mouse") root.classList.toggle("ny-hover", !!hitOrnament(ptr.x, ptr.y));
  }, { passive: true });

  function hitOrnament(x, y) {
    const all = allHangers().concat(garland.el ? garland.hangers : []);
    let best = null, bd = 1e9;
    for (const h of all) {
      const b = h.bob || h.pts[h.pts.length - 1];
      const r = h.r ?? 8, d = Math.hypot(b.x - x, b.y + r - y);
      if (d < r + 7 && d < bd) { best = h; bd = d; }
    }
    return best;
  }

  addEventListener("pointerdown", (e) => {
    wakeAudio();
    if (!enabled || reduce.matches) return;
    ptr.x = e.clientX; ptr.y = e.clientY; ptr.vx = ptr.vy = 0;
    const h = hitOrnament(e.clientX, e.clientY);
    if (h) {
      grabbed = h; swallowClick = true;
      e.preventDefault(); e.stopPropagation();
      root.classList.add("ny-grabbing");
      return;
    }
    // pressing a decorated button jolts its ornaments; a tab plucks the garland
    const el = e.target.closest?.("[data-ny]");
    if (el && decor.has(el)) decor.get(el).forEach((d) => d.kick(1));
    const tab = e.target.closest?.(".tab");
    if (tab) garland.pluck([...tab.parentNode.querySelectorAll(".tab")].indexOf(tab));
    if (e.target.closest?.("#player button")) garland.pluck(1);
  }, { capture: true });

  const release = () => {
    if (!grabbed) return;
    grabbed = null;
    root.classList.remove("ny-grabbing");
    clink(1.5);
    setTimeout(() => (swallowClick = false), 0);
  };
  addEventListener("pointerup", release, { capture: true });
  addEventListener("pointercancel", release, { capture: true });
  addEventListener("click", (e) => { if (swallowClick) { e.preventDefault(); e.stopPropagation(); swallowClick = false; } }, { capture: true });
  addEventListener("touchmove", (e) => { if (grabbed) e.preventDefault(); }, { passive: false });
  addEventListener("resize", resize);

  // ---- public switch for Settings -------------------------------------------
  window.GlasswaveNY = {
    get enabled() { return enabled; },
    get sound() { return sound; },
    set(on) {
      enabled = on; localStorage.setItem("gw-ny", on ? "1" : "0");
      root.classList.toggle("ny", on);
      if (on) { decor.forEach((l) => l.forEach((d) => (d.visible = false))); garland.el = null; start(); }
    },
    setSound(on) { sound = on; localStorage.setItem("gw-ny-sound", on ? "1" : "0"); if (on) wakeAudio(); },
  };

  // Settings switches
  const on = document.getElementById("nyOn"), bell = document.getElementById("nyBell");
  if (on && bell) {
    on.checked = enabled; bell.checked = sound; bell.disabled = !enabled;
    on.addEventListener("change", () => { window.GlasswaveNY.set(on.checked); bell.disabled = !on.checked; });
    bell.addEventListener("change", () => window.GlasswaveNY.setSound(bell.checked));
  }

  resize();
  document.body.appendChild(cv);
  root.classList.toggle("ny", enabled);
  start();
})();
