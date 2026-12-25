/* 空间变动历史的可视化画布：沿用主页/分布页的 7 种扫描动效（雷达 / 发现流 / 轨道 /
 * 像素 / 点阵 / 液态 / 气泡），小尺寸用于顶栏常驻入口，大尺寸用于历史面板。
 * 只消费 space-history.json 里的真实扫描记录；没有记录时画缓慢的空态动效。 */
(function () {
  "use strict";

  const LABELS = {
    radar: "雷达", feed: "发现流", orbit: "轨道",
    pixel: "像素", matrix: "点阵", liquid: "液态", bubble: "气泡",
  };
  const FXS = Object.keys(LABELS);
  const registry = new Map();
  let rafId = 0;
  let reduced = false;
  try {
    reduced = !!(window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches);
  } catch (_) {}

  function currentFx() {
    try {
      if (window.HomeFx && typeof window.HomeFx.getFx === "function") {
        const fx = window.HomeFx.getFx();
        if (FXS.includes(fx)) return fx;
      }
    } catch (_) {}
    return "matrix";
  }

  const paletteCache = new Map();
  function palette(canvas) {
    const key = [
      document.body && document.body.dataset ? document.body.dataset.mode : "",
      document.documentElement.dataset.theme || "",
    ].join("|");
    if (paletteCache.has(key)) return paletteCache.get(key);
    const cs = getComputedStyle(canvas);
    const get = (name, fallback) => (cs.getPropertyValue(name) || "").trim() || fallback;
    // 跟随当前页面强调色：蓝/青/橙/红/紫分别对应 残留/大文件/缓存/卸载/隐私/首页
    const accent = get("--accent", "#37d3c0");
    const accent2 = get("--accent-2", "#4f8dff");
    const mix = (a, b, t) => {
      const ca = hexToRgb(a);
      const cb = hexToRgb(b);
      const ch = (i) => Math.round(ca[i] + (cb[i] - ca[i]) * t);
      return `rgb(${ch(0)},${ch(1)},${ch(2)})`;
    };
    const p = {
      accent,
      accent2,
      cyan: mix(accent, "#ffffff", 0.40),
      violet: mix(accent2, "#ffffff", 0.24),
      highlight: mix(accent, "#ffffff", 0.78),
      safe: "#5fe3b0",
      caution: "#ffc978",
      text3: "#7f93aa",
    };
    paletteCache.set(key, p);
    return p;
  }

  function hexToRgb(hex) {
    const s = String(hex || "").trim();
    if (/^#[0-9a-f]{6}$/i.test(s)) {
      return [parseInt(s.slice(1, 3), 16), parseInt(s.slice(3, 5), 16), parseInt(s.slice(5, 7), 16)];
    }
    if (/^#[0-9a-f]{3}$/i.test(s)) {
      return [parseInt(s[1] + s[1], 16), parseInt(s[2] + s[2], 16), parseInt(s[3] + s[3], 16)];
    }
    const m = s.match(/rgba?\(\s*([\d.]+)[,\s]+([\d.]+)[,\s]+([\d.]+)/i);
    if (m) return [Number(m[1]) || 0, Number(m[2]) || 0, Number(m[3]) || 0];
    return [125, 136, 153];
  }
  function rgba(hex, alpha) {
    const c = hexToRgb(hex);
    return `rgba(${c[0]},${c[1]},${c[2]},${Math.max(0, Math.min(1, alpha))})`;
  }
  function changeColor(entry, pal, idx) {
    if (!entry) return pal.accent;
    if (entry.baseline) return pal.accent2;
    const seq = [pal.accent, pal.cyan, pal.accent2, pal.violet];
    return seq[Math.abs(Number(idx) || 0) % seq.length];
  }

  function roundRect(ctx, x, y, w, h, r) {
    const rr = Math.min(r, Math.abs(w) / 2, Math.abs(h) / 2);
    ctx.beginPath();
    ctx.moveTo(x + rr, y);
    ctx.lineTo(x + w - rr, y);
    ctx.quadraticCurveTo(x + w, y, x + w, y + rr);
    ctx.lineTo(x + w, y + h - rr);
    ctx.quadraticCurveTo(x + w, y + h, x + w - rr, y + h);
    ctx.lineTo(x + rr, y + h);
    ctx.quadraticCurveTo(x, y + h, x, y + h - rr);
    ctx.lineTo(x, y + rr);
    ctx.quadraticCurveTo(x, y, x + rr, y);
    ctx.closePath();
  }

  function hash(n) {
    const x = Math.sin(n * 127.1 + 311.7) * 43758.5453;
    return x - Math.floor(x);
  }

  function prep(model, w, h) {
    const list = Array.isArray(model && model.entries) ? model.entries.slice(-16) : [];
    const n = list.length;
    const vals = list.map((e) => Number(e.totalBytes) || 0);
    const min = n ? Math.min(...vals) : 0;
    const max = n ? Math.max(...vals) : 0;
    const same = n < 2 || max === min;
    const normOf = (v) => {
      if (!n) return 0.4;
      if (same) return 0.62;
      return 0.24 + 0.7 * ((v - min) / (max - min));
    };
    const latest = n ? list[n - 1] : null;
    return {
      fx: FXS.includes(model && model.fx) ? model.fx : currentFx(),
      list, n, latest,
      normOf,
      normAt: (idx) => {
        if (!n) return 0.34 + 0.12 * Math.sin(idx * 1.7);
        return normOf(Number(list[Math.max(0, Math.min(n - 1, idx))].totalBytes) || 0);
      },
      latestNorm: n ? normOf(Number(latest.totalBytes) || 0) : 0.45,
      delta: latest ? Number(latest.deltaBytes) || 0 : 0,
      size: Math.min(w, h),
    };
  }

  /* ---------------- 7 种可视化 ---------------- */

  function drawPixel(ctx, w, h, p, t, pal, hero) {
    const cols = Math.max(4, Math.floor(w / (hero ? 8 : 5)));
    const rows = Math.max(2, Math.floor(h / (hero ? 7 : 4)));
    const cw = w / cols;
    const ch = h / rows;
    const gap = hero ? 1.4 : 0.9;
    const scanCol = ((t * (hero ? 0.7 : 0.5)) % 1) * cols;
    for (let c = 0; c < cols; c++) {
      const idx = p.n <= 1 ? 0 : Math.min(p.n - 1, Math.floor((c / cols) * p.n));
      const entry = p.n ? p.list[idx] : null;
      const val = p.n <= 1
        ? (p.n ? p.latestNorm : 0.42) * (0.82 + 0.18 * Math.sin(t * 1.2 + c * 0.4))
        : p.normAt(idx) * (0.93 + 0.07 * Math.sin(t * 0.8 + c * 0.6));
      const lit = Math.max(1, Math.round(val * rows));
      const base = changeColor(entry, pal, idx);
      const scanGlow = Math.exp(-Math.pow(c - scanCol, 2) / 2.4);
      for (let r = 0; r < rows; r++) {
        const x = c * cw + gap / 2;
        const y = h - (r + 1) * ch + gap / 2;
        const ww = cw - gap;
        const hh = ch - gap;
        if (r < lit) {
          const a = 0.30 + 0.5 * (r / Math.max(1, rows - 1)) + 0.25 * scanGlow;
          ctx.fillStyle = rgba(p.n ? base : pal.accent, Math.min(0.95, a));
          roundRect(ctx, x, y, ww, hh, Math.max(0.8, Math.min(ww, hh) * 0.24));
          ctx.fill();
        } else {
          ctx.fillStyle = rgba(pal.text3, 0.08 + 0.05 * scanGlow);
          roundRect(ctx, x, y, ww, hh, Math.max(0.8, Math.min(ww, hh) * 0.24));
          ctx.fill();
        }
      }
    }
  }

  function drawMatrix(ctx, w, h, p, t, pal, hero) {
    const step = hero ? 8 : 4;
    const cols = Math.max(5, Math.floor(w / step));
    const rows = Math.max(3, Math.floor(h / step));
    const cw = w / cols;
    const ch = h / rows;
    const scanCol = ((t * (hero ? 0.55 : 0.4)) % 1) * cols;
    const radius = hero ? 1.9 : 1.05;
    for (let c = 0; c < cols; c++) {
      const idx = p.n <= 1 ? 0 : Math.min(p.n - 1, Math.floor((c / cols) * p.n));
      const entry = p.n ? p.list[idx] : null;
      const val = p.n <= 1
        ? (p.n ? p.latestNorm : 0.38) * (0.8 + 0.2 * Math.sin(t * 1.1 + c * 0.35))
        : p.normAt(idx) * (0.92 + 0.08 * Math.sin(t * 0.7 + c * 0.5));
      const lit = Math.max(1, Math.round(val * rows));
      const base = p.n ? changeColor(entry, pal, idx) : pal.accent;
      const glow = Math.exp(-Math.pow(c - scanCol, 2) / 3);
      for (let r = 0; r < rows; r++) {
        const cx = (c + 0.5) * cw;
        const cy = h - (r + 0.5) * ch;
        if (r < lit) {
          const a = 0.28 + 0.62 * (r / Math.max(1, rows - 1)) + 0.25 * glow;
          ctx.fillStyle = rgba(base, Math.min(0.95, a));
          ctx.beginPath();
          ctx.arc(cx, cy, radius * (0.85 + 0.3 * glow), 0, Math.PI * 2);
          ctx.fill();
          if (glow > 0.55) {
            ctx.fillStyle = rgba("#ffffff", 0.45 * glow);
            ctx.beginPath();
            ctx.arc(cx, cy, radius * 0.45, 0, Math.PI * 2);
            ctx.fill();
          }
        } else {
          ctx.fillStyle = rgba(pal.text3, 0.12);
          ctx.beginPath();
          ctx.arc(cx, cy, radius * 0.55, 0, Math.PI * 2);
          ctx.fill();
        }
      }
    }
  }

  function drawLiquid(ctx, w, h, p, t, pal, hero) {
    const baseY = h - Math.max(2, p.latestNorm * h * 0.78);
    const amp = Math.max(1.2, (hero ? 5 : 2.2) * (0.8 + 0.2 * Math.sin(t * 0.8)));
    const layers = [
      { speed: 0.9, freq: (hero ? 2.1 : 2.8), phase: 0.0, color: pal.accent2, alpha: 0.30, k: 1.0 },
      { speed: 1.25, freq: (hero ? 2.9 : 3.6), phase: 1.4, color: pal.accent, alpha: 0.42, k: 0.72 },
      { speed: 1.7, freq: (hero ? 3.7 : 4.5), phase: 2.7, color: pal.cyan, alpha: 0.26, k: 0.45 },
    ];
    for (const L of layers) {
      ctx.beginPath();
      ctx.moveTo(0, h);
      const stepX = hero ? 5 : 3;
      for (let x = 0; x <= w + stepX; x += stepX) {
        const y = baseY + Math.sin(x / w * Math.PI * L.freq + t * L.speed + L.phase) * amp * L.k
          + Math.sin(x / w * Math.PI * L.freq * 1.9 - t * 0.5 * L.speed) * amp * 0.28 * L.k;
        ctx.lineTo(x, y);
      }
      ctx.lineTo(w, h);
      ctx.closePath();
      const g = ctx.createLinearGradient(0, baseY - amp, 0, h);
      g.addColorStop(0, rgba(L.color, L.alpha + 0.12));
      g.addColorStop(1, rgba(L.color, 0.03));
      ctx.fillStyle = g;
      ctx.fill();
    }
    // 水面高光
    ctx.beginPath();
    const stepX = hero ? 4 : 2.5;
    for (let x = 0; x <= w + stepX; x += stepX) {
      const y = baseY + Math.sin(x / w * Math.PI * 2.4 + t * 1.25) * amp * 0.75
        + Math.sin(x / w * Math.PI * 5 - t * 0.8) * amp * 0.22;
      if (x === 0) ctx.moveTo(x, y); else ctx.lineTo(x, y);
    }
    ctx.strokeStyle = rgba(pal.highlight, 0.72);
    ctx.lineWidth = hero ? 1.8 : 1.2;
    ctx.stroke();
    // 顶部漂浮的小点，像扫描时冒出的变化标记
    const dots = hero ? 10 : 5;
    for (let i = 0; i < dots; i++) {
      const x = w * ((hash(i * 3.1) + t * (0.03 + i * 0.004)) % 1);
      const y = baseY - (hero ? 8 : 4) - Math.abs(Math.sin(t * 0.9 + i * 1.7)) * (hero ? 16 : 8);
      ctx.fillStyle = rgba(i % 3 === 0 ? pal.cyan : (i % 3 === 1 ? pal.accent : pal.violet), 0.62);
      ctx.beginPath();
      ctx.arc(x, y, hero ? 1.6 : 1, 0, Math.PI * 2);
      ctx.fill();
    }
  }

  function drawBubble(ctx, w, h, p, t, pal, hero) {
    const levelY = h - Math.max(2, p.latestNorm * h * 0.56);
    const cols = p.n > 1 ? p.n : 1;
    // 底部一层淡雾，标出当前水位
    const g = ctx.createLinearGradient(0, levelY, 0, h);
    g.addColorStop(0, rgba(p.delta > 0 ? pal.caution : pal.accent, 0.16));
    g.addColorStop(1, rgba(p.accent2, 0.02));
    ctx.fillStyle = g;
    ctx.fillRect(0, levelY, w, h - levelY);
    ctx.strokeStyle = rgba(p.accent, 0.45);
    ctx.lineWidth = 1;
    ctx.beginPath();
    ctx.moveTo(0, levelY + Math.sin(t * 1.1) * 1.2);
    for (let x = 0; x <= w; x += 4) {
      ctx.lineTo(x, levelY + Math.sin(x / w * Math.PI * 4 + t * 1.1) * 1.2);
    }
    ctx.stroke();
    // 气泡：数量由扫描次数/变化项决定，尺寸随变化量放大
    const count = hero ? 18 : 7;
    for (let i = 0; i < count; i++) {
      const entry = p.list.length ? p.list[i % p.list.length] : null;
      const mag = entry ? Math.min(1, Math.abs(Number(entry.deltaBytes) || 0) / Math.max(1, Number(entry.totalBytes) || 1) * 8) : 0;
      const grow = Math.min(1, (entry ? (Number(entry.newCount) || 0) / 4 : 0));
      const baseR = (hero ? 2.4 : 1.25) + (hero ? 5.5 : 2.6) * Math.max(mag, grow * 0.6, 0.18);
      const speed = 0.08 + hash(i * 7.3) * 0.11;
      const progress = (t * speed + hash(i * 2.9)) % 1;
      const x = w * (0.06 + 0.88 * hash(i * 5.7)) + Math.sin(t * 0.9 + i * 1.3) * (hero ? 7 : 2.4);
      const y = h - progress * h * 0.9;
      const alpha = 0.28 + 0.5 * (1 - progress);
      const col = entry ? changeColor(entry, pal, i) : pal.accent;
      ctx.strokeStyle = rgba(col, alpha);
      ctx.fillStyle = rgba(col, alpha * 0.24);
      ctx.lineWidth = hero ? 1.4 : 1;
      ctx.beginPath();
      ctx.arc(x, y, baseR * (0.85 + 0.15 * Math.sin(t * 2 + i)), 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();
      ctx.fillStyle = rgba("#ffffff", alpha * 0.55);
      ctx.beginPath();
      ctx.arc(x - baseR * 0.3, y - baseR * 0.3, Math.max(0.6, baseR * 0.18), 0, Math.PI * 2);
      ctx.fill();
    }
    // 底部水位刻度点
    for (let i = 0; i <= 4; i++) {
      ctx.fillStyle = rgba(pal.text3, 0.35);
      ctx.beginPath();
      ctx.arc((w * i) / 4, h - 1.5, 0.9, 0, Math.PI * 2);
      ctx.fill();
    }
  }

  function drawRadar(ctx, w, h, p, t, pal, hero) {
    const cx = w / 2;
    const cy = h / 2;
    const r = Math.min(w, h) * (hero ? 0.44 : 0.46);
    ctx.strokeStyle = rgba(pal.text3, 0.26);
    ctx.lineWidth = 1;
    for (const k of [1, 0.68, 0.36]) {
      ctx.beginPath();
      ctx.arc(cx, cy, r * k, 0, Math.PI * 2);
      ctx.stroke();
    }
    ctx.beginPath();
    ctx.moveTo(cx - r, cy);
    ctx.lineTo(cx + r, cy);
    ctx.moveTo(cx, cy - r);
    ctx.lineTo(cx, cy + r);
    ctx.strokeStyle = rgba(pal.text3, 0.16);
    ctx.stroke();
    const sweep = t * 1.35;
    const trail = hero ? 26 : 14;
    for (let i = 0; i < trail; i++) {
      const a0 = sweep - (i + 1) * 0.028;
      const a1 = sweep - i * 0.028;
      ctx.beginPath();
      ctx.moveTo(cx, cy);
      ctx.arc(cx, cy, r, a0, a1);
      ctx.closePath();
      ctx.fillStyle = rgba(pal.accent, (1 - i / trail) * 0.18);
      ctx.fill();
    }
    ctx.strokeStyle = rgba(pal.accent, 0.9);
    ctx.lineWidth = hero ? 1.6 : 1.1;
    ctx.beginPath();
    ctx.moveTo(cx, cy);
    ctx.lineTo(cx + Math.cos(sweep) * r, cy + Math.sin(sweep) * r);
    ctx.stroke();
    // 每次扫描一个光点，角度按时间顺序展开，半径按总量归一化
    const n = Math.max(1, p.n);
    for (let i = 0; i < n; i++) {
      const entry = p.n ? p.list[i] : null;
      const angle = -Math.PI / 2 + i * 1.13 + Math.sin(t * 0.25 + i) * 0.04;
      const rr = p.n <= 1 ? r * 0.58 : r * (0.24 + 0.62 * p.normAt(i));
      const bx = cx + Math.cos(angle) * rr;
      const by = cy + Math.sin(angle) * rr;
      const pulse = 0.75 + 0.25 * Math.sin(t * 2.4 + i * 1.2);
      const col = entry ? changeColor(entry, pal, i) : pal.accent;
      ctx.fillStyle = rgba(col, 0.22 * pulse);
      ctx.beginPath();
      ctx.arc(bx, by, (hero ? 5.5 : 3.2) * pulse, 0, Math.PI * 2);
      ctx.fill();
      ctx.fillStyle = rgba(col, 0.95);
      ctx.beginPath();
      ctx.arc(bx, by, hero ? 2.1 : 1.3, 0, Math.PI * 2);
      ctx.fill();
    }
    ctx.fillStyle = rgba(pal.highlight, 0.92);
    ctx.beginPath();
    ctx.arc(cx, cy, hero ? 2.6 : 1.6, 0, Math.PI * 2);
    ctx.fill();
  }

  function drawFeed(ctx, w, h, p, t, pal, hero) {
    const cols = hero ? 22 : 10;
    const gap = hero ? 3 : 1.5;
    const bw = Math.max(1.2, (w - gap * (cols - 1)) / cols);
    const scanCol = ((t * (hero ? 0.30 : 0.20)) % 1) * cols;
    // 柱高按时间正序在已有记录之间平滑插值，避免分段跳变留下空档
    for (let c = 0; c < cols; c++) {
      const u = cols > 1 ? c / (cols - 1) : 0;
      let val;
      if (!p.n) {
        val = 0.32 + 0.08 * Math.sin(t * 1.1 + c * 0.6);
      } else if (p.n === 1) {
        val = p.latestNorm * (0.82 + 0.18 * Math.sin(t * 1.15 + c * 0.7));
      } else {
        const f = u * (p.n - 1);
        const i0 = Math.min(p.n - 1, Math.floor(f));
        const i1 = Math.min(p.n - 1, i0 + 1);
        const frac = f - i0;
        const v0 = p.normAt(i0);
        const v1 = p.normAt(i1);
        val = (v0 + (v1 - v0) * frac) * (0.93 + 0.07 * Math.sin(t * 0.8 + c * 0.45));
      }
      const glow = Math.exp(-Math.pow(c - scanCol, 2) / 5.0);
      const hh = Math.max(2, val * h * (hero ? 0.86 : 0.82));
      const x = c * (bw + gap);
      const y = h - hh;
      const g = ctx.createLinearGradient(0, y, 0, h);
      g.addColorStop(0, rgba(pal.accent, Math.min(0.95, 0.66 + 0.26 * glow)));
      g.addColorStop(1, rgba(pal.accent, 0.08));
      ctx.fillStyle = g;
      roundRect(ctx, x, y, bw, hh, Math.min(bw / 2, 2.4));
      ctx.fill();
      // 每根柱顶上的流动光点
      ctx.fillStyle = rgba(pal.highlight, 0.45 + 0.30 * glow + 0.12 * Math.sin(t * 2 + c));
      ctx.beginPath();
      ctx.arc(x + bw / 2, y + 1.2, hero ? 1.2 : 0.8, 0, Math.PI * 2);
      ctx.fill();
    }
    // 柔和的扫描高光带：两端透明，来回淡入淡出，避免边缘硬切
    const flowPos = (t * (hero ? 0.24 : 0.16)) % 1;
    const flowAlpha = Math.sin(flowPos * Math.PI);
    const band = hero ? 34 : 16;
    const fx = flowPos * w;
    const x0 = Math.max(0, fx - band / 2);
    const x1 = Math.min(w, fx + band / 2);
    if (x1 > x0) {
      const lg = ctx.createLinearGradient(x0, 0, x1, 0);
      lg.addColorStop(0, rgba(pal.cyan, 0));
      lg.addColorStop(0.5, rgba(pal.cyan, 0.14 * flowAlpha));
      lg.addColorStop(1, rgba(pal.cyan, 0));
      ctx.fillStyle = lg;
      ctx.fillRect(x0, 0, x1 - x0, h);
    }
  }

  function drawOrbit(ctx, w, h, p, t, pal, hero) {
    const cx = w / 2;
    const cy = h / 2;
    const rx = w * 0.38;
    const ry = h * 0.34;
    ctx.save();
    ctx.translate(cx, cy);
    ctx.rotate(-0.28);
    ctx.strokeStyle = rgba(pal.text3, 0.24);
    ctx.lineWidth = 1;
    for (const k of [1, 0.68, 0.38]) {
      ctx.beginPath();
      ctx.ellipse(0, 0, rx * k, ry * k, 0, 0, Math.PI * 2);
      ctx.stroke();
    }
    const n = Math.max(1, p.n);
    for (let i = 0; i < n; i++) {
      const entry = p.n ? p.list[i] : null;
      const orbit = [1, 0.68, 0.38][i % 3];
      const angle = t * (0.55 + (i % 3) * 0.14) + i * 2.1;
      const ox = Math.cos(angle) * rx * orbit;
      const oy = Math.sin(angle) * ry * orbit;
      const col = entry ? changeColor(entry, pal, i) : [pal.accent, pal.cyan, pal.accent2, pal.violet][i % 4];
      // 行星尾迹
      const trailAng = angle - 0.34;
      ctx.strokeStyle = rgba(col, 0.30);
      ctx.lineWidth = hero ? 1.4 : 1;
      ctx.beginPath();
      ctx.ellipse(0, 0, rx * orbit, ry * orbit, 0, trailAng, angle);
      ctx.stroke();
      const rr = hero ? 3.2 : 1.8;
      ctx.fillStyle = rgba(col, 0.26);
      ctx.beginPath();
      ctx.arc(ox, oy, rr * 2.1, 0, Math.PI * 2);
      ctx.fill();
      ctx.fillStyle = rgba(col, 0.95);
      ctx.beginPath();
      ctx.arc(ox, oy, rr, 0, Math.PI * 2);
      ctx.fill();
    }
    // 中心核心
    const coreCol = pal.highlight;
    const coreR = (hero ? 5.2 : 2.8) * (0.9 + 0.1 * Math.sin(t * 2.1));
    ctx.fillStyle = rgba(coreCol, 0.22);
    ctx.beginPath();
    ctx.arc(0, 0, coreR * 2.6, 0, Math.PI * 2);
    ctx.fill();
    ctx.fillStyle = rgba(coreCol, 0.95);
    ctx.beginPath();
    ctx.arc(0, 0, coreR, 0, Math.PI * 2);
    ctx.fill();
    ctx.restore();
  }

  function drawOne(ctx, w, h, p, t, pal, hero) {
    ctx.clearRect(0, 0, w, h);
    switch (p.fx) {
      case "pixel": drawPixel(ctx, w, h, p, t, pal, hero); break;
      case "liquid": drawLiquid(ctx, w, h, p, t, pal, hero); break;
      case "bubble": drawBubble(ctx, w, h, p, t, pal, hero); break;
      case "radar": drawRadar(ctx, w, h, p, t, pal, hero); break;
      case "feed": drawFeed(ctx, w, h, p, t, pal, hero); break;
      case "orbit": drawOrbit(ctx, w, h, p, t, pal, hero); break;
      case "matrix":
      default: drawMatrix(ctx, w, h, p, t, pal, hero); break;
    }
  }

  function renderCanvas(canvas, nowMs) {
    const provider = registry.get(canvas);
    if (!provider || !canvas.isConnected) return;
    const cw = canvas.clientWidth;
    const ch = canvas.clientHeight;
    if (!cw || !ch) return;
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    const pw = Math.round(cw * dpr);
    const ph = Math.round(ch * dpr);
    if (canvas.width !== pw || canvas.height !== ph) {
      canvas.width = pw;
      canvas.height = ph;
    }
    const ctx = canvas.getContext("2d");
    if (!ctx) return;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    let model = {};
    try { model = provider(canvas) || {}; } catch (_) { model = {}; }
    const hero = cw >= 220;
    const pal = palette(canvas);
    const p = prep(model, cw, ch);
    const t = reduced ? 0 : nowMs / 1000;
    drawOne(ctx, cw, ch, p, t, pal, hero);
  }

  function loop(now) {
    rafId = 0;
    for (const canvas of Array.from(registry.keys())) {
      if (!canvas.isConnected) registry.delete(canvas);
      else if (!document.hidden) {
        try { renderCanvas(canvas, now); } catch (_) {}
      }
    }
    if (registry.size) rafId = requestAnimationFrame(loop);
  }

  function ensureLoop() {
    if (!rafId && registry.size && !reduced) rafId = requestAnimationFrame(loop);
  }

  function bind(canvas, provider) {
    if (!canvas || typeof provider !== "function") return;
    registry.set(canvas, provider);
    // 立即画一帧，prefers-reduced-motion 下也有静态图
    try { renderCanvas(canvas, performance.now()); } catch (_) {}
    ensureLoop();
  }

  function redrawAll() {
    paletteCache.clear();
    for (const canvas of Array.from(registry.keys())) {
      if (!canvas.isConnected) registry.delete(canvas);
      else try { renderCanvas(canvas, performance.now()); } catch (_) {}
    }
    ensureLoop();
  }

  window.addEventListener("cleargent:fx-change", redrawAll);
  window.addEventListener("cleargent:theme-change", redrawAll);
  window.addEventListener("resize", redrawAll);
  document.addEventListener("visibilitychange", () => {
    if (!document.hidden) redrawAll();
  });

  window.HistoryFx = { bind, redrawAll, LABELS, currentFx };
})();