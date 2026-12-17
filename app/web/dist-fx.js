/* ClearGent 分布页可视化：与主页共用雷达 / 发现流 / 轨道 / 像素 / 点阵语言。
 * 本模块只渲染当前筛选后的真实条目；点击、多选、解锁和提示仍由 app.js 处理。 */
(function () {
  "use strict";

  const DOT_ROWS = 13;
  const LOCK_SVG = `<svg viewBox="0 0 16 16" width="9" height="9" fill="currentColor" aria-hidden="true"><path d="M8 1a2.5 2.5 0 0 0-2.5 2.5V5H5a2 2 0 0 0-2 2v6a2 2 0 0 0 2 2h6a2 2 0 0 0 2-2V7a2 2 0 0 0-2-2h-.5V3.5A2.5 2.5 0 0 0 8 1Zm1.5 4h-3V3.5a1.5 1.5 0 1 1 3 0V5Z"/></svg>`;

  function esc(s) {
    return String(s == null ? "" : s).replace(/[&<>"']/g, (ch) => ({
      "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
    }[ch]));
  }

  function pct(v, total) {
    return total > 0 ? Math.max(0, Math.round((v / total) * 100)) : 0;
  }

  // 分组卡片百分比按最大余数法分配，保证一组加起来正好 100%，不出现 101%/102%
  function groupShares(gs, total) {
    const raw = gs.map((g) => (total > 0 ? (g.v / total) * 100 : 0));
    const out = raw.map((v) => Math.floor(v));
    let remain = 100 - out.reduce((a, b) => a + b, 0);
    const order = raw
      .map((v, i) => ({ i, frac: v - Math.floor(v) }))
      .sort((a, b) => b.frac - a.frac || a.i - b.i);
    for (let k = 0; remain > 0 && order.length; k++, remain--) {
      out[order[k % order.length].i]++;
    }
    return out;
  }

  function clamp(n, min, max) {
    return Math.max(min, Math.min(max, n));
  }

  function groupCount(g) {
    if (Number.isFinite(g.count)) return g.count;
    return (g.list || []).reduce((n, e) => n + (e.it && e.it.grouped ? (e.it.members || []).length || 1 : 1), 0);
  }

  function visualGroups(groups) {
    const sorted = (groups || []).slice().sort((a, b) => b.v - a.v);
    if (sorted.length <= 8) return sorted;
    const keep = sorted.slice(0, 7);
    const rest = sorted.slice(7);
    keep.push({
      key: "__others__",
      label: "其他分组",
      v: rest.reduce((s, g) => s + g.v, 0),
      count: rest.reduce((s, g) => s + groupCount(g), 0),
      list: rest.reduce((a, g) => a.concat(g.list || []), []),
      merged: true
    });
    return keep;
  }

  function groupLabel(g, model) {
    return g.label || model.groupLabel(g.key);
  }

  function groupColor(g, model) {
    return g.color || model.groupColor(g.key);
  }

  function filterable(g, model) {
    if (g.merged || g.key === "__all__" || g.key === "__others__") return false;
    return model.groupBy === "risk" || model.groupBy === "location";
  }

  function lockHtml(it, model) {
    return model.isLocked(it) ? `<span class="dfx-lock" title="建议保留，点开后可解锁">${LOCK_SVG}</span>` : "";
  }

  function itemMeta(d, model) {
    const it = d.it;
    const parts = [];
    const gl = model.groupLabel(d.group || model.groupKey(it));
    if (gl) parts.push(gl);
    if (it.grouped) parts.push("归堆条目");
    else if (it.kind) parts.push(it.kind);
    if (model.groupBy !== "risk") parts.push(model.riskLabel(it.risk));
    return esc(parts.filter(Boolean).join(" · "));
  }

  function rowHtml(d, model) {
    const it = d.it;
    const color = model.itemColor(it, d.group);
    const selected = model.selected.has(it.path) ? " selected" : "";
    const locked = model.isLocked(it) ? " locked" : "";
    const grouped = it.grouped ? " grouped" : "";
    return `
      <button type="button" class="dfx-row${selected}${locked}${grouped}"
        data-path="${esc(it.path)}" data-inspect="1" title="${esc(it.path)}">
        <i class="dfx-row-dot" style="background:${color};box-shadow:0 0 8px ${color}88"></i>
        <span class="dfx-row-main">
          <span class="dfx-row-name">${lockHtml(it, model)}${esc(it.name)}</span>
          <span class="dfx-row-meta">${itemMeta(d, model)}</span>
        </span>
        <span class="dfx-row-size">${esc(model.formatSize(d.v))}</span>
      </button>`;
  }

  function overviewHtml(model, hint) {
    const count = model.display.length;
    return `
      <div class="dfx-overview">
        <div class="dfx-overview-main">
          <div class="dfx-kicker">DISTRIBUTION · ${esc(model.groupByLabel || "")}</div>
          <div class="dfx-total">${esc(model.formatSize(model.total))}
            <span>${count} 个显示条目</span>
          </div>
        </div>
        <div class="dfx-hint">${esc(hint)}</div>
      </div>`;
  }

  function groupCardHtml(g, model, share) {
    const color = groupColor(g, model);
    const label = groupLabel(g, model);
    if (!Number.isFinite(share)) share = pct(g.v, model.total);
    const canFilter = filterable(g, model);
    const tag = canFilter ? "button" : "div";
    const attrs = canFilter
      ? ` role="button" tabindex="0" data-group-filter="${esc(g.key)}" title="点击按此分组筛选"`
      : ` title="该汇总分组不能直接筛选"`;
    return `
      <${tag} class="dfx-group-card" style="--c:${color}"${attrs}>
        <span class="dfx-group-top">
          <i></i><b>${esc(label)}</b><em>${share}%</em>
        </span>
        <span class="dfx-group-size">${esc(model.formatSize(g.v))}</span>
        <span class="dfx-group-count">${groupCount(g)} 项</span>
        <span class="dfx-group-bar"><i style="width:${share}%"></i></span>
      </${tag}>`;
  }

  function rankHtml(model, limit = 14) {
    const rows = model.display.slice(0, limit);
    return `
      <div class="dfx-list-card">
        <div class="dfx-card-title">体积靠前的条目</div>
        <div class="dfx-rank">${rows.map((d) => rowHtml(d, model)).join("")}</div>
      </div>`;
  }

  function radarHtml(model) {
    const gs = visualGroups(model.groups);
    const nodes = gs.map((g, i) => {
      const color = groupColor(g, model);
      const share = pct(g.v, model.total);
      const n = gs.length;
      const angle = -Math.PI / 2 + (i * Math.PI * 2) / n;
      const radius = n <= 3 ? 30 : 35;
      const x = 50 + radius * Math.cos(angle);
      const y = 50 + radius * Math.sin(angle);
      const size = clamp(56 + Math.sqrt(share) * 78, 56, 122);
      const canFilter = filterable(g, model);
      return `
        <button type="button"
          class="dfx-node dfx-radar-node${canFilter ? " filterable" : ""}"
          style="--c:${color};left:${x}%;top:${y}%;width:${size}px;height:${size}px"
          ${canFilter ? `data-group-filter="${esc(g.key)}"` : "disabled"}
          title="${esc(groupLabel(g, model))} · ${esc(model.formatSize(g.v))}">
          <b>${share}%</b><span>${esc(groupLabel(g, model))}</span>
        </button>`;
    }).join("");

    return `
      <div class="dfx-split">
        <section class="dfx-stage-card">
          <div class="dfx-card-title">分组雷达</div>
          <div class="dfx-radar-stage">
            <div class="dfx-radar-disc">
              <i class="dfx-ring r1"></i><i class="dfx-ring r2"></i><i class="dfx-ring r3"></i>
              <i class="dfx-radar-sweep"></i>
              ${nodes}
              <div class="dfx-core"><b>${esc(model.formatSize(model.total))}</b><span>${model.display.length} 项</span></div>
            </div>
          </div>
        </section>
        ${rankHtml(model, 14)}
      </div>`;
  }

  function feedHtml(model) {
    const gs = visualGroups(model.groups);
    return `
      <div class="dfx-feed">
        <section class="dfx-group-grid">${(() => { const shares = groupShares(gs, model.total); return gs.map((g, i) => groupCardHtml(g, model, shares[i])).join(""); })()}</section>
        ${rankHtml(model, 22)}
      </div>`;
  }

  function orbitHtml(model) {
    const gs = visualGroups(model.groups);
    const planets = gs.map((g, i) => {
      const color = groupColor(g, model);
      const share = pct(g.v, model.total);
      const n = gs.length;
      const angle = -Math.PI / 2 + (i * Math.PI * 2) / n;
      const radius = n <= 3 ? 30 : 35;
      const x = 50 + radius * Math.cos(angle);
      const y = 50 + radius * Math.sin(angle);
      const size = clamp(34 + Math.sqrt(share) * 34, 34, 68);
      const canFilter = filterable(g, model);
      return `
        <button type="button"
          class="dfx-planet${canFilter ? " filterable" : ""}"
          style="--c:${color};left:${x}%;top:${y}%;width:${size}px;height:${size}px"
          ${canFilter ? `data-group-filter="${esc(g.key)}"` : "disabled"}
          title="${esc(groupLabel(g, model))} · ${esc(model.formatSize(g.v))}">
          <span>${share}%</span>
        </button>`;
    }).join("");

    return `
      <div class="dfx-split">
        <section class="dfx-stage-card">
          <div class="dfx-card-title">占用轨道</div>
          <div class="dfx-orbit-stage">
            <div class="dfx-orbit-disc">
              <i class="dfx-orbit-ring"></i><i class="dfx-orbit-ring inner"></i>
              <div class="dfx-orbit-rotor">${planets}</div>
              <div class="dfx-core"><b>${esc(model.formatSize(model.total))}</b><span>${model.display.length} 项</span></div>
            </div>
          </div>
        </section>
        ${rankHtml(model, 14)}
      </div>`;
  }

  // 像素 / 点阵共用一块「体积马赛克」：整张卡就是一片格子，
  // 每个条目按体积占一段连续格子，格子的颜色就是它所在分组的颜色；
  // 像素 = 大方块，点阵 = 小方点（和主页里两种动效的语言对齐）。
  function legendKeysHtml(model, top) {
    return top.map((d, k) => {
      const it = d.it;
      const color = model.itemColor(it, d.group) || "#6F8CFF";
      const selected = model.selected.has(it.path);
      return `
        <button type="button" class="dfx-mos-key${selected ? " selected" : ""}${model.isLocked(it) ? " locked" : ""}"
          data-k="${k}" data-path="${esc(it.path)}" data-inspect="1" style="--c:${color}"
          title="${esc(it.name)} · ${esc(model.formatSize(d.v))}">
          <i class="dfx-mos-swatch"></i>
          <span class="dfx-mos-key-main">
            <span class="dfx-mos-key-name">${lockHtml(it, model)}${esc(it.name)}</span>
            <span class="dfx-mos-key-meta">${esc(model.groupLabel(d.group || model.groupKey(it)))} · ${esc(model.formatSize(d.v))}</span>
          </span>
        </button>`;
    }).join("");
  }

  /* 液态 / 气泡：与像素马赛克同一张卡壳（标题 + 画布 + 可点图例），数据取体积前 8 项 */
  function visualHtml(model, fresh, kind) {
    const top = model.display.slice(0, 8);
    const title = kind === "liquid" ? "液态占比" : "气泡分布";
    const sub = kind === "liquid"
      ? "液层厚度 = 体积占比 · 颜色 = 所在分组 · 悬停看对应条目"
      : "气泡越密越大 = 体积越大 · 颜色 = 所在分组 · 悬停看对应条目";
    return `
      <div class="dfx-mos-wrap">
        <section class="dfx-mos-card dfx-vis-card dfx-vis--${kind}${fresh ? " is-fresh" : ""}">
          <div class="dfx-mos-head">
            <div class="dfx-card-title">${title} · 前 ${top.length} 项</div>
            <div class="dfx-mos-sub">${sub}</div>
          </div>
          <div class="dfx-vis-stage"><canvas class="dfx-vis-canvas" data-vis="${kind}"></canvas></div>
          <div class="dfx-mos-keys">${legendKeysHtml(model, top)}</div>
        </section>
      </div>`;
  }

  function visHexA(hex, a) {
    const h = String(hex || "").replace("#", "");
    const f = h.length === 3 ? h.split("").map((c) => c + c).join("") : h;
    const n = parseInt(f, 16);
    if (!Number.isFinite(n)) return `rgba(255,255,255,${a})`;
    return `rgba(${(n >> 16) & 255},${(n >> 8) & 255},${n & 255},${a})`;
  }

  function visHash(c, r) {
    const x = Math.sin(c * 127.1 + r * 311.7) * 43758.5453123;
    return x - Math.floor(x);
  }

  function fitVisCanvas(canvas) {
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    const W = canvas.clientWidth || 900;
    const H = canvas.clientHeight || 220;
    if (canvas.width !== Math.round(W * dpr) || canvas.height !== Math.round(H * dpr)) {
      canvas.width = Math.round(W * dpr);
      canvas.height = Math.round(H * dpr);
    }
    const ctx = canvas.getContext("2d");
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, W, H);
    return { ctx, W, H };
  }

  function visTop(model) {
    const top = model.display.slice(0, 8);
    const totalV = top.reduce((s, d) => s + (Number(d.v) || 0), 0) || 1;
    return {
      top, totalV,
      colors: top.map((d) => model.itemColor(d.it, d.group) || "#6F8CFF")
    };
  }

  function drawVisLiquid(canvas, model, time) {
    const { ctx, W, H } = fitVisCanvas(canvas);
    const { top, totalV, colors } = visTop(model);
    const reduced = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    const t = reduced ? 0 : time;
    // 分布页表达真实占比：按体积线性分厚度，小块保留最小厚度以免看不见
    const weights = top.map((d) => Math.max(0.018, (Number(d.v) || 0) / totalV));
    const sumW = weights.reduce((a, b) => a + b, 0) || 1;
    const topPad = 10, botPad = 8;
    const avail = Math.max(40, H - topPad - botPad);
    const boost = model.scanning ? 1.6 : 1;
    let base = H - botPad;
    top.forEach((d, i) => {
      const thickness = (weights[i] / sumW) * avail;
      const color = colors[i];
      const layerH = Math.max(3, thickness);
      const amp = (2.6 + (i % 3)) * boost;
      const sp = 0.0013 * (1 + (i % 4) * 0.15);
      const surface = (x) => base - layerH
        + Math.sin(x * 0.016 + t * sp * (i + 1)) * amp
        + Math.sin(x * 0.039 - t * sp * 1.7 + i * 1.4) * amp * 0.45;
      ctx.beginPath();
      ctx.moveTo(0, base + 2);
      for (let x = 0; x <= W; x += 6) ctx.lineTo(x, surface(x));
      ctx.lineTo(W, base + 2);
      ctx.closePath();
      const g = ctx.createLinearGradient(0, base - layerH - 10, 0, base);
      g.addColorStop(0, visHexA(color, 0.94));
      g.addColorStop(1, visHexA(color, 0.4));
      ctx.fillStyle = g;
      ctx.fill();
      ctx.beginPath();
      for (let x = 0; x <= W; x += 6) (x === 0 ? ctx.moveTo(x, surface(x)) : ctx.lineTo(x, surface(x)));
      ctx.strokeStyle = "rgba(255,255,255,.4)";
      ctx.lineWidth = 1.3;
      ctx.stroke();
      base -= thickness;
    });
  }

  function drawVisBubble(canvas, model, time) {
    const { ctx, W, H } = fitVisCanvas(canvas);
    const { top, colors } = visTop(model);
    const reduced = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    const t = reduced ? 800 : time;
    const lanes = Math.max(1, top.length);
    const laneW = W / lanes;
    const totalV = top.reduce((s, d) => s + (Number(d.v) || 0), 0) || 1;
    top.forEach((d, i) => {
      const color = colors[i];
      const share = (Number(d.v) || 0) / totalV;
      const count = 6 + Math.round(share * 22);
      const laneX = (i + 0.5) * laneW;
      for (let k = 0; k < count; k++) {
        const ph = visHash(i * 17 + k, 7);
        const r0 = 4 + visHash(k + 3, i + 11) * (5 + share * 18);
        const speed = 0.00012 + visHash(i + k, 5) * 0.00012;
        let p = (t * speed + ph) % 1;
        if (p < 0) p += 1;
        const px = laneX + Math.sin(p * 7 + k * 1.9 + i) * laneW * 0.22 * (0.45 + p * 0.55);
        const py = H - 8 - p * (H - 18);
        const r = r0 * (0.82 + 0.3 * Math.sin(p * Math.PI));
        const edge = p < 0.1 ? p / 0.1 : (p > 0.84 ? (1 - p) / 0.16 : 1);
        const a = Math.max(0, 0.86 * edge);
        if (a <= 0.01) continue;
        const g = ctx.createRadialGradient(px - r * 0.35, py - r * 0.35, r * 0.12, px, py, r);
        g.addColorStop(0, visHexA(color, 0.95 * a));
        g.addColorStop(0.62, visHexA(color, 0.5 * a));
        g.addColorStop(1, visHexA(color, 0.14 * a));
        ctx.beginPath();
        ctx.arc(px, py, r, 0, Math.PI * 2);
        ctx.fillStyle = g;
        ctx.fill();
        ctx.strokeStyle = visHexA(color, 0.78 * a);
        ctx.lineWidth = 1;
        ctx.stroke();
        ctx.beginPath();
        ctx.arc(px - r * 0.32, py - r * 0.36, r * 0.2, 0, Math.PI * 2);
        ctx.fillStyle = `rgba(255,255,255,${0.7 * a})`;
        ctx.fill();
      }
    });
  }

  function drawVis(box, time) {
    const model = box._dfxModel;
    if (!model) return;
    const canvas = box.querySelector("canvas[data-vis]");
    if (!canvas || !canvas.clientWidth) return;
    const kind = canvas.dataset.vis;
    if (kind === "liquid") drawVisLiquid(canvas, model, time);
    else if (kind === "bubble") drawVisBubble(canvas, model, time);
  }

  function visAlive(box) {
    return box.isConnected && box.classList.contains("dfx-host") && (box._dfxFx === "liquid" || box._dfxFx === "bubble");
  }

  function startVisLoop(box) {
    if (box._visRaf) return;
    const step = (time) => {
      if (!visAlive(box)) { box._visRaf = 0; return; }
      drawVis(box, time);
      box._visRaf = requestAnimationFrame(step);
    };
    box._visRaf = requestAnimationFrame(step);
    // 窗口被遮挡时 rAF 暂停，用低频定时器补帧
    if (!box._visTimer) {
      box._visTimer = setInterval(() => {
        if (!visAlive(box)) { clearInterval(box._visTimer); box._visTimer = 0; return; }
        if (document.hidden) drawVis(box, performance.now());
      }, 200);
    }
  }

  function stopVisLoop(box) {
    if (!box) return;
    if (box._visRaf) { cancelAnimationFrame(box._visRaf); box._visRaf = 0; }
    if (box._visTimer) { clearInterval(box._visTimer); box._visTimer = 0; }
  }

  function mosaicHtml(model, fresh, pixel, cols, rows) {
    const top = model.display.slice(0, 8);
    const totalCells = cols * rows;
    const totalV = top.reduce((s, d) => s + (Number(d.v) || 0), 0) || 1;

    const counts = top.map((d) => Math.max(1, Math.floor(((Number(d.v) || 0) / totalV) * totalCells)));
    let used = counts.reduce((sum, n) => sum + n, 0);
    if (used > totalCells) {
      for (let i = counts.length - 1; i >= 0 && used > totalCells; i--) {
        const cut = Math.min(counts[i] - 1, used - totalCells);
        counts[i] -= cut; used -= cut;
      }
    } else {
      let i = 0;
      while (used < totalCells) { counts[i % counts.length]++; used++; i++; }
    }

    const cells = [];
    top.forEach((d, k) => {
      const it = d.it;
      const color = model.itemColor(it, d.group) || "#6F8CFF";
      const selected = model.selected.has(it.path);
      for (let n = 0; n < counts[k]; n++) {
        cells.push(`<i class="dfx-mc${selected ? " is-sel" : ""}${k % 2 ? " is-alt" : ""}" data-k="${k}" style="--c:${color}"></i>`);
      }
    });
    const keys = legendKeysHtml(model, top);

    return `
      <div class="dfx-mos-wrap">
        <section class="dfx-mos-card dfx-mos--${pixel ? "pixel" : "dot"}${fresh ? " is-fresh" : ""}">
          <div class="dfx-mos-head">
            <div class="dfx-card-title">${pixel ? "像素方块" : "体积点阵"} · 前 ${top.length} 项</div>
            <div class="dfx-mos-sub">每格 = 一份体积 · 颜色 = 所在分组 · 悬停看对应条目</div>
          </div>
          <div class="dfx-mos" style="--cols:${cols}">${cells.join("")}</div>
          <div class="dfx-mos-keys">${keys}</div>
        </section>
      </div>`;
  }

  function template(model, fresh, cols, rows) {
    const fx = model.fx;
    const hint = {
      radar: "分组面积越大，占用越高；点亮的分组可点击筛选，右侧条目可查看详情。",
      feed: "按当前分组汇总体积与数量，下方是体积靠前的真实条目。",
      orbit: "轨道节点代表分组占比；点击可筛选，右侧可进入条目详情。",
      matrix: "每个点代表一份体积，颜色是它所在的分组；悬停或点击下方条目看详情。",
      pixel: "每个方块代表一份体积，颜色是它所在的分组；悬停或点击下方条目看详情。",
      liquid: "液层越厚占用越大，颜色是它所在的分组；悬停或点击下方条目看详情。",
      bubble: "气泡越密越大占用越大，颜色是它所在的分组；悬停或点击下方条目看详情。"
    }[fx] || "点击方块查看详情，Cmd/Ctrl + 点击可多选。";

    let body;
    if (fx === "radar") body = radarHtml(model);
    else if (fx === "feed") body = feedHtml(model);
    else if (fx === "orbit") body = orbitHtml(model);
    else if (fx === "matrix") body = mosaicHtml(model, fresh, false, cols, rows);
    else if (fx === "pixel") body = mosaicHtml(model, fresh, true, cols, rows);
    else if (fx === "liquid") body = visualHtml(model, fresh, "liquid");
    else if (fx === "bubble") body = visualHtml(model, fresh, "bubble");
    else body = feedHtml(model);

    return `<div class="dfx dfx--${esc(fx)}${fresh ? " is-fresh" : ""}${model.scanning ? " is-scanning" : ""}">${overviewHtml(model, hint)}${body}</div>`;
  }

  function bindOnce(box) {
    box.addEventListener("click", (e) => {
      if (!box.classList.contains("dfx-host")) return;
      const model = box._dfxModel;
      if (!model) return;

      const groupNode = e.target.closest("[data-group-filter]");
      if (groupNode) {
        const g = (model.groups || []).find((x) => x.key === groupNode.dataset.groupFilter);
        if (g && filterable(g, model)) model.actions.onGroup(g.key);
        return;
      }

      const itemNode = e.target.closest("[data-inspect]");
      if (itemNode) {
        const it = model.getItem(itemNode.dataset.path);
        if (it) model.actions.onActivate(it, e.metaKey || e.ctrlKey);
      }
    });

    box.addEventListener("keydown", (e) => {
      if (!box.classList.contains("dfx-host")) return;
      if (e.key !== "Enter" && e.key !== " ") return;
      const groupNode = e.target.closest("[data-group-filter]");
      if (groupNode) {
        e.preventDefault();
        groupNode.click();
      }
    });

    box.addEventListener("mouseover", (e) => {
      if (!box.classList.contains("dfx-host")) return;
      const model = box._dfxModel;
      if (!model) return;
      const mos = box.querySelector(".dfx-mos");
      if (mos) {
        const hot = e.target.closest("[data-k]");
        mos.querySelectorAll(".dfx-mc.is-hot").forEach((n) => n.classList.remove("is-hot"));
        if (hot) mos.querySelectorAll(`.dfx-mc[data-k="${hot.dataset.k}"]`).forEach((n) => n.classList.add("is-hot"));
      }
      const node = e.target.closest("[data-path]");
      if (!node) return;
      const it = model.getItem(node.dataset.path);
      if (it) model.actions.onTipShow(it, e);
    });

    box.addEventListener("mousemove", (e) => {
      if (!box.classList.contains("dfx-host")) return;
      box._dfxModel?.actions.onTipMove(e);
    });

    box.addEventListener("mouseout", (e) => {
      if (!box.classList.contains("dfx-host")) return;
      const mos = box.querySelector(".dfx-mos");
      if (mos && !e.relatedTarget) {
        mos.querySelectorAll(".dfx-mc.is-hot").forEach((n) => n.classList.remove("is-hot"));
      }
      const node = e.target.closest("[data-path]");
      if (node && (!e.relatedTarget || !node.contains(e.relatedTarget))) {
        box._dfxModel?.actions.onTipHide();
      }
    });
  }

  window.DistFx = {
    render(box, model) {
      if (!box || !model) return;
      if (!box._dfxBound) {
        box._dfxBound = true;
        bindOnce(box);
      }
      box.classList.add("dfx-host");
      box._dfxModel = model;
      const fresh = box._dfxFx !== model.fx;
      box._dfxFx = model.fx;
      // 像素 / 点阵：格子数按容器真实宽度算，宽了多给几列，窄了少给几列
      const width = box.clientWidth || 960;
      const cols = model.fx === "pixel"
        ? clamp(Math.round(width / 18), 16, 64)
        : clamp(Math.round(width / 12), 24, 64);
      let rows = model.fx === "pixel" ? 12 : 11;
      box.innerHTML = template(model, fresh, cols, rows);

      // 让马赛克铺满卡片可用高度：量格子高度与卡片内剩余空间，重算行数再渲染
      if (model.fx === "matrix" || model.fx === "pixel") {
        const mos = box.querySelector(".dfx-mos");
        const card = box.querySelector(".dfx-mos-card");
        const cell = mos && mos.querySelector(".dfx-mc");
        if (mos && card && cell && box.clientHeight > 120) {
          const cs = getComputedStyle(card);
          const ch = cell.getBoundingClientRect().height || 1;
          const gap = parseFloat(getComputedStyle(mos).rowGap) || 2;
          const rowsGap = (card.children.length - 1) * (parseFloat(cs.rowGap) || 0);
          const chrome = Array.from(card.children).reduce((sum, n) => sum + n.getBoundingClientRect().height, 0)
            + rowsGap + parseFloat(cs.paddingTop) + parseFloat(cs.paddingBottom);
          const spare = card.getBoundingClientRect().height - chrome;
          const fit = Math.floor((mos.getBoundingClientRect().height + spare + gap) / (ch + gap));
          const next = clamp(fit, 7, 34);
          if (Math.abs(next - rows) >= 1) {
            rows = next;
            box.innerHTML = template(model, fresh, cols, rows);
          }
        }
      }

      // 液态 / 气泡是画布动效，切换过来才启动逐帧绘制
      if (model.fx === "liquid" || model.fx === "bubble") startVisLoop(box);
      else stopVisLoop(box);
    },
    deactivate(box) {
      if (!box) return;
      stopVisLoop(box);
      box.classList.remove("dfx-host");
      box._dfxModel = null;
    }
  };
})();
