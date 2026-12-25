/* ClearGent 主页扫描可视化：雷达 / 发现流 / 轨道 / 像素 / 点阵 / 液态 / 气泡。
 * 只消费主页已有的 cards、batch、status 等真实状态，不构造扫描路径。 */
(function () {
  "use strict";

  const ORDER = ["orphan", "junk", "startup", "uninstall", "usage", "large"];
  const META = {
    orphan:    { name: "残留", icon: "⌫", color: "#5b8cff", hint: "检查残留配置、缓存目录与已卸载应用痕迹" },
    junk:      { name: "缓存", icon: "◍", color: "#f5a524", hint: "统计可再生成的缓存、日志和崩溃报告" },
    startup:   { name: "启动项", icon: "⚙", color: "#38bdf8", hint: "检查用户与全局启动项、守护进程与登录项" },
    uninstall: { name: "卸载", icon: "▣", color: "#ff6b70", hint: "读取应用体积、关联文件与卸载入口" },
    usage:     { name: "隐私", icon: "◷", color: "#a78bfa", hint: "汇总最近使用记录和可清理的隐私痕迹" },
    large:     { name: "大文件", icon: "◈", color: "#37d3c0", hint: "按体积定位大文件；这一步只统计，不会自动删除" }
  };
  const FXS = [
    ["radar", "雷达"],
    ["feed", "发现流"],
    ["orbit", "轨道"],
    ["pixel", "像素"],
    ["matrix", "点阵"],
    ["liquid", "液态"],
    ["bubble", "气泡"]
  ];
  const STORE_KEY = "cleargent.homeFx.v1";
  const CHANGE_EVENT = "cleargent:fx-change";
  const FX_IDS = FXS.map(([id]) => id);
  const THEMES = [
    ["glass", "玻璃"],
    ["black", "纯黑"],
    ["light", "纯白"],
    ["apple", "苹果"]
  ];
  const THEME_KEY = "cleargent.theme.v1";
  const THEME_IDS = THEMES.map(([id]) => id);

  function currentTheme() {
    const t = document.documentElement.dataset.theme;
    if (THEME_IDS.includes(t)) return t;
    const saved = (() => { try { return localStorage.getItem(THEME_KEY); } catch (_) { return null; } })();
    return THEME_IDS.includes(saved) ? saved : "black";
  }

  let themeTweenTimer = 0;
  function setTheme(id) {
    if (!THEME_IDS.includes(id)) return currentTheme();
    const apply = () => {
      document.documentElement.dataset.theme = id;
      try { localStorage.setItem(THEME_KEY, id); } catch (_) {}
      if (root) {
        root.querySelectorAll("[data-theme-set]").forEach((b) =>
          b.classList.toggle("on", b.dataset.themeSet === id));
        syncStyleLabel();
      }
      window.dispatchEvent(new CustomEvent("cleargent:theme-change", { detail: id }));
    };
    const reduce = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    if (document.startViewTransition && !reduce) {
      // 整页交叉淡入：底、卡片、文字一起过渡，不会「啪」一下换掉
      document.startViewTransition(apply);
    } else {
      const de = document.documentElement;
      de.classList.add("theme-tween");
      apply();
      clearTimeout(themeTweenTimer);
      themeTweenTimer = setTimeout(() => de.classList.remove("theme-tween"), 420);
    }
    return id;
  }

  let root = null;
  let current = null;
  let activeFx = "matrix";
  let rafStarted = false;

  try {
    const saved = localStorage.getItem(STORE_KEY);
    if (saved && FXS.some(([id]) => id === saved)) activeFx = saved;
  } catch (_) {}

  function formatBytes(bytes) {
    const n = Number(bytes) || 0;
    if (n >= 1024 ** 3) return (n / 1024 ** 3).toFixed(1) + " GB";
    if (n >= 1024 ** 2) return (n / 1024 ** 2).toFixed(1) + " MB";
    if (n >= 1024) return (n / 1024).toFixed(1) + " KB";
    return n + " B";
  }

  function clamp01(n) {
    n = Number(n) || 0;
    return Math.max(0, Math.min(1, n));
  }

  function esc(s) {
    return String(s == null ? "" : s).replace(/[&<>"']/g, (ch) => ({
      "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
    }[ch]));
  }

  function derive(data) {
    data = data || {};
    const cards = Array.isArray(data.cards) ? data.cards : [];
    const byMode = {};
    cards.forEach((c) => { if (c && c.mode) byMode[c.mode] = c; });

    let active = -1;
    let activeCard = null;
    ORDER.forEach((m, i) => {
      const c = byMode[m];
      if (!activeCard && c && c.running) {
        active = i;
        activeCard = c;
      }
    });

    const scanning = !!data.batch || cards.some((c) => c && c.running);
    if (active < 0 && scanning) {
      const match = /(\d+)\s*\/\s*5/.exec(data.status || "");
      if (match) active = Math.max(0, Math.min(4, Number(match[1]) - 1));
    }

    const stagePct = activeCard ? clamp01(activeCard.progress) : 0;
    let done = ORDER.filter((m) => {
      const c = byMode[m];
      return c && !c.running && c.finishedAt && (!scanning || active < 0 || ORDER.indexOf(m) < active);
    }).length;

    let overall;
    if (scanning) {
      overall = active >= 0 ? (active + stagePct) / ORDER.length : done / ORDER.length;
    } else {
      done = ORDER.filter((m) => byMode[m] && byMode[m].finishedAt).length;
      overall = done / ORDER.length;
    }

    const safeCount = Number(data.safeCount) || cards.reduce((s, c) => s + (c.safeCount || 0), 0);
    const safeBytes = Number(data.safeBytes) || cards.reduce((s, c) => s + (c.safeBytes || 0), 0);
    const totalBytes = cards.reduce((s, c) => s + (c.bytes || 0), 0);

    return {
      cards, byMode, scanning, active, stagePct, done, overall,
      safeCount, safeBytes, totalBytes,
      status: data.status || ""
    };
  }

  function titleFor(v) {
    if (v.scanning) {
      const m = ORDER[v.active];
      if (m) return v.status || `${META[m].hint}…`;
      return v.status || "正在依次扫描六个分区…";
    }
    if (v.safeCount > 0) return `可安全清理 ${v.safeCount} 项 · ${formatBytes(v.safeBytes)}`;
    if (v.done > 0) return "本轮扫描完成，没有发现默认可清理内容";
    return "还没有扫描结果，点「全部重扫」开始";
  }

  function descFor(v) {
    if (v.scanning) {
      const m = ORDER[v.active];
      return m ? `${META[m].hint}。全部重扫期间分区标签会暂时锁定，避免扫描队列和手动切换互相打断；扫描只读，不会删除文件。`
               : "正在切换扫描分区，完成后即可进入对应页面。";
    }
    return "带锁的建议保留项不会默认勾选；需要时可在对应页面手动解锁，删除仍会进入废纸篓。";
  }

  function build() {
    if (!root) return;
    const switchHtml = FXS.map(([id, name]) =>
      `<button type="button" data-fx="${id}"${id === activeFx ? ' class="on"' : ""}>${name}</button>`).join("");

    const themeNow = currentTheme();
    const themeHtml = THEMES.map(([id, name]) =>
      `<button type="button" data-theme-set="${id}"${id === themeNow ? ' class="on"' : ""}>${name}</button>`).join("");

    const steps = ORDER.map((m, i) => `
      <div class="hfx-step" data-step="${i}" style="--c:${META[m].color}">
        <div class="hfx-step-line">
          <span class="hfx-step-ico">${META[m].icon}</span>
          <span class="hfx-step-name">${META[m].name}</span>
          <span class="hfx-step-dot"></span>
        </div>
        <div class="hfx-step-bar"><i></i></div>
      </div>`).join("");

    const chips = ORDER.map((m, i) => {
      const segs = Array.from({ length: 14 }, (_, bi) => {
        const h = 34 + ((bi * 29 + i * 13) % 63);
        return `<i data-seg="${bi}" style="--h:${h}%;--bi:${bi}"></i>`;
      }).join("");
      return `
      <div class="hfx-chip" data-chip="${i}" style="--c:${META[m].color}">
        <div class="hfx-chip-top">
          <span class="hfx-chip-ico">${META[m].icon}</span>
          <b>${META[m].name}</b>
          <span class="hfx-chip-state"></span>
        </div>
        <div class="hfx-chip-num" data-num>—</div>
        <div class="hfx-chip-meta" data-meta>等待扫描</div>
        <div class="hfx-chip-meter" aria-hidden="true">${segs}</div>
        <div class="hfx-chip-progress"><i data-chip-bar></i></div>
      </div>`;
    }).join("");

    const planets = ORDER.map((m, i) =>
      `<span class="hfx-planet" data-planet="${i}" data-i="${i}" style="--c:${META[m].color}">${META[m].icon}</span>`).join("");

    const TILES = 30;
    const bins = ORDER.map((m, i) => `
      <div class="hfx-bin" data-bin="${i}" style="--c:${META[m].color}">
        <div class="hfx-bin-head"><i></i><b>${META[m].name}</b><span class="hfx-bin-count" data-count>0</span></div>
        <div class="hfx-px" data-px-track>${Array.from({ length: TILES }, (_, k) =>
          `<i class="hfx-t" style="--i:${k}"></i>`).join("")}</div>
        <div class="hfx-bin-state" data-px-state>待扫</div>
      </div>`).join("");

    const cats = ORDER.map((m, i) => `
      <div class="hfx-mcat" data-cat="${i}" style="--c:${META[m].color}">
        <div class="hfx-mcat-line"><i></i><b>${META[m].name}</b><span data-size>—</span></div>
        <div class="hfx-mcat-bar"><i></i></div>
      </div>`).join("");

    root.innerHTML = `
      <div class="hfx-bar">
        <div class="hfx-status" data-status-line>
          <i></i><b data-bar-title>准备就绪</b>
        </div>
        <div class="hfx-style" data-style-wrap>
          <button type="button" class="hfx-style-btn" data-style-toggle
                  aria-haspopup="true" aria-expanded="false" title="外观与扫描动效">
            <span class="hfx-style-ico">◑</span>
            <span class="hfx-style-label" data-style-label>${styleLabel()}</span>
            <span class="hfx-style-caret" aria-hidden="true">⌄</span>
          </button>
          <div class="hfx-style-pop" data-style-pop hidden>
            <div class="hfx-style-group">
              <em>外观</em>
              <div class="hfx-style-chips" role="group" aria-label="外观">${themeHtml}</div>
            </div>
            <div class="hfx-style-group">
              <em>扫描动效</em>
              <div class="hfx-style-chips" role="group" aria-label="扫描动效">${switchHtml}</div>
            </div>
          </div>
        </div>
      </div>
      <div class="hfx-stage">
        <section class="hfx-panel" data-panel="radar">
          <div class="hfx-radar">
            <div class="hfx-radar-visual">
              <div class="hfx-radar-circle">
                <i class="hfx-ring r1"></i><i class="hfx-ring r2"></i><i class="hfx-ring r3"></i>
                <i class="hfx-sweep"></i><i class="hfx-ping"></i><i class="hfx-ping p2"></i>
                <div class="hfx-radar-core"><b data-pct>0%</b><span data-core-label>READY</span></div>
              </div>
            </div>
            <div>
              <div class="hfx-kicker">SCAN RADAR</div>
              <h3 class="hfx-title" data-title></h3>
              <p class="hfx-desc" data-desc></p>
              <div class="hfx-bar-track"><i data-bar></i></div>
              <div class="hfx-steps">${steps}</div>
            </div>
          </div>
        </section>

        <section class="hfx-panel" data-panel="feed">
          <div class="hfx-feed">
            <div>
              <div class="hfx-kicker">LIVE DISCOVERY</div>
              <h3 class="hfx-title" data-title></h3>
              <p class="hfx-desc" data-desc></p>
            </div>
            <div class="hfx-feed-grid">${chips}</div>
            <div class="hfx-feed-note">这里按六个分区显示真实扫描摘要；具体路径和风险项请进入对应页面确认。</div>
          </div>
        </section>

        <section class="hfx-panel" data-panel="orbit">
          <div class="hfx-orbit">
            <div class="hfx-orbit-stage">
              <div class="hfx-orbit-circle">
                <i class="hfx-orbit-ring"></i><i class="hfx-orbit-ring inner"></i>
                ${planets}
              </div>
              <div class="hfx-orbit-core"><b data-pct>0%</b><span data-core-label>READY</span></div>
            </div>
            <div class="hfx-orbit-copy">
              <div class="hfx-kicker">ORBIT STAGES</div>
              <h3 class="hfx-title" data-title></h3>
              <p class="hfx-desc" data-desc></p>
              <div class="hfx-bar-track"><i data-bar></i></div>
            </div>
          </div>
        </section>

        <section class="hfx-panel" data-panel="pixel">
          <div class="hfx-pixel">
            <div class="hfx-pixel-head">
              <div class="hfx-kicker">PIXEL SCAN</div>
              <div class="hfx-pixel-hint">每格 ≈ 3.3% 进度 · 颜色 = 分区</div>
            </div>
            <div class="hfx-bins">${bins}</div>
            <div class="hfx-pixel-note">像素格只表示各分区扫描进度；扫描过程不会删除文件。</div>
          </div>
        </section>

        <section class="hfx-panel" data-panel="matrix">
          <div class="hfx-matrix">
            <div class="hfx-matrix-head">
              <div style="min-width:0">
                <div class="hfx-matrix-total" data-total>—<small data-total-sub></small></div>
                <div class="hfx-matrix-path" data-path></div>
              </div>
            </div>
            <div class="hfx-matrix-canvas-wrap"><canvas data-canvas="matrix"></canvas></div>
            <div class="hfx-matrix-cats">${cats}</div>
            <div class="hfx-matrix-foot">
              <span class="hfx-search">⌕</span>
              <span data-foot>缓存和日志多为可再生成内容；正式删除前仍会列出条目并等待确认。</span>
            </div>
          </div>
        </section>

        <section class="hfx-panel" data-panel="liquid">
          <div class="hfx-vis">
            <div class="hfx-vis-head">
              <div class="hfx-kicker">LIQUID SCAN</div>
              <div class="hfx-vis-hint">液面高度 = 扫描进度 · 每层厚度 = 分区体积</div>
            </div>
            <div class="hfx-vis-stage hfx-liq-stage"><canvas data-canvas="liquid"></canvas></div>
            <div class="hfx-vis-cats">${cats}</div>
          </div>
        </section>

        <section class="hfx-panel" data-panel="bubble">
          <div class="hfx-vis">
            <div class="hfx-vis-head">
              <div class="hfx-kicker">BUBBLE SCAN</div>
              <div class="hfx-vis-hint">正在扫描的分区气泡更密更快 · 颜色 = 分区</div>
            </div>
            <div class="hfx-vis-stage hfx-bub-stage"><canvas data-canvas="bubble"></canvas></div>
            <div class="hfx-vis-cats">${cats}</div>
          </div>
        </section>
      </div>`;

    const wrap = root.querySelector("[data-style-wrap]");
    const toggle = root.querySelector("[data-style-toggle]");
    const pop = root.querySelector("[data-style-pop]");
    if (toggle && pop) {
      toggle.addEventListener("click", (e) => {
        e.stopPropagation();
        const open = pop.hidden;
        pop.hidden = !open;
        toggle.setAttribute("aria-expanded", String(open));
        wrap.classList.toggle("is-open", open);
      });
      pop.addEventListener("click", (e) => e.stopPropagation());
      document.addEventListener("click", () => {
        if (pop.hidden) return;
        pop.hidden = true;
        toggle.setAttribute("aria-expanded", "false");
        wrap.classList.remove("is-open");
      });
      document.addEventListener("keydown", (e) => {
        if (e.key !== "Escape" || pop.hidden) return;
        pop.hidden = true;
        toggle.setAttribute("aria-expanded", "false");
        wrap.classList.remove("is-open");
      });
    }

    root.querySelectorAll("[data-fx]").forEach((btn) => {
      btn.addEventListener("click", () => setActiveFx(btn.dataset.fx));
    });

    root.querySelectorAll("[data-theme-set]").forEach((btn) => {
      btn.addEventListener("click", () => setTheme(btn.dataset.themeSet));
    });

    applyFx();
    if (!rafStarted) {
      rafStarted = true;
      requestAnimationFrame(drawLoop);
      // 窗口被遮挡/最小化时浏览器会暂停 rAF，降级用定时器低频补帧，避免再露出时停在旧画面
      setInterval(() => {
        if (document.hidden) paintActive(performance.now());
      }, 180);
    }
  }

  function styleLabel() {
    const fxName = (FXS.find(([id]) => id === activeFx) || FXS[0])[1];
    const themeName = (THEMES.find(([id]) => id === currentTheme()) || THEMES[0])[1];
    return `${fxName} · ${themeName}`;
  }

  function syncStyleLabel() {
    if (!root) return;
    const node = root.querySelector("[data-style-label]");
    if (node) node.textContent = styleLabel();
  }

  function applyFx() {
    if (!root) return;
    root.querySelectorAll("[data-fx]").forEach((b) =>
      b.classList.toggle("on", b.dataset.fx === activeFx));
    const next = root.querySelector(`.hfx-panel[data-panel="${activeFx}"]`);
    const animate = root._fxReady === true;
    root._fxReady = true;
    root.querySelectorAll(".hfx-panel").forEach((p) => {
      if (p === next) {
        p.classList.remove("is-leaving");
        clearTimeout(p._leaveTimer);
        if (!p.classList.contains("on")) {
          p.classList.remove("on");
          void p.offsetWidth;           // 重排一次，让进场动画每次从第一帧开始
          p.classList.add("on");
        }
        return;
      }
      if (!p.classList.contains("on")) return;
      if (!animate) { p.classList.remove("on"); return; }
      // 旧面板原地淡出再卸掉 .on；这期间若又切回它，会取消退出
      p.classList.add("is-leaving");
      clearTimeout(p._leaveTimer);
      p._leaveTimer = setTimeout(() => {
        p.classList.remove("is-leaving");
        if (p.dataset.panel !== activeFx) p.classList.remove("on");
      }, 210);
    });
    syncStyleLabel();
  }

  function setActiveFx(id) {
    if (!FX_IDS.includes(id) || id === activeFx) return activeFx;
    activeFx = id;
    try { localStorage.setItem(STORE_KEY, activeFx); } catch (_) {}
    applyFx();
    window.dispatchEvent(new CustomEvent(CHANGE_EVENT, { detail: activeFx }));
    return activeFx;
  }

  function setText(selector, text) {
    if (!root) return;
    root.querySelectorAll(selector).forEach((n) => { n.textContent = text; });
  }

  function stageState(i, v) {
    if (v.scanning) {
      if (i < v.active) return { cls: "done", pct: 1 };
      if (i === v.active) return { cls: "active", pct: v.stagePct };
      return { cls: "", pct: 0 };
    }
    const c = v.byMode[ORDER[i]];
    return c && c.finishedAt ? { cls: "done", pct: 1 } : { cls: "", pct: 0 };
  }

  function updateDom(v) {
    if (!root) return;
    current = v;
    const pct = Math.round(v.overall * 100);
    const title = titleFor(v);
    const desc = descFor(v);
    const coreLabel = v.scanning ? "SCAN" : (v.done === ORDER.length ? "DONE" : "READY");

    root.classList.toggle("is-scanning", v.scanning);
    root.querySelectorAll(".hfx-panel").forEach((panel) =>
      panel.classList.toggle("is-scanning", v.scanning));
    root.querySelector("[data-status-line]").classList.toggle("is-idle", !v.scanning);
    setText("[data-bar-title]", v.scanning ? title : (v.status || title));
    setText("[data-title]", title);
    setText("[data-desc]", desc);
    setText("[data-pct]", pct + "%");
    setText("[data-core-label]", coreLabel);
    root.querySelectorAll("[data-bar]").forEach((bar) => { bar.style.width = pct + "%"; });

    ORDER.forEach((m, i) => {
      const c = v.byMode[m] || {};
      const st = stageState(i, v);

      const step = root.querySelector(`[data-step="${i}"]`);
      if (step) {
        step.classList.toggle("active", st.cls === "active");
        step.classList.toggle("done", st.cls === "done");
        step.querySelector(".hfx-step-bar > i").style.width = Math.round(st.pct * 100) + "%";
      }

      const chip = root.querySelector(`[data-chip="${i}"]`);
      if (chip) {
        chip.classList.toggle("active", st.cls === "active");
        chip.classList.toggle("done", st.cls === "done");
        chip.querySelector("[data-num]").textContent = c.count != null ? c.count : "—";
        chip.querySelector("[data-meta]").textContent = c.running
          ? `扫描中 · ${Math.round((c.progress || 0) * 100)}%`
          : (c.bytes ? `${formatBytes(c.bytes)}${c.safeCount ? ` · ${c.safeCount} 项可清` : ""}` : "等待扫描");
        const chipPct = Math.round(clamp01(st.pct) * 100);
        const chipBar = chip.querySelector("[data-chip-bar]");
        if (chipBar) chipBar.style.width = `${chipPct}%`;
        chip.querySelectorAll("[data-seg]").forEach((seg, bi) => {
          seg.classList.toggle("on", bi < Math.round(chipPct / 100 * 14));
        });
      }

      const planet = root.querySelector(`[data-planet="${i}"]`);
      if (planet) planet.classList.toggle("active", st.cls === "active");

      const bin = root.querySelector(`[data-bin="${i}"]`);
      if (bin) {
        bin.classList.toggle("active", st.cls === "active");
        bin.classList.toggle("done", st.cls === "done");
        bin.querySelector("[data-count]").textContent = c.count != null ? c.count : "0";
        const tiles = bin.querySelectorAll(".hfx-t");
        const ratio = clamp01(st.pct);
        const on = Math.round(ratio * tiles.length);
        const stateText = st.cls === "active" ? `${Math.round(ratio * 100)}%`
          : (st.cls === "done" ? "完成" : "待扫");
        const stateNode = bin.querySelector("[data-px-state]");
        if (stateNode) stateNode.textContent = stateText;
        const key = `${on}|${st.cls}`;
        if (bin._pxKey !== key) {
          bin._pxKey = key;
          tiles.forEach((t, k) => {
            t.classList.toggle("on", k < on);
            t.classList.toggle("lead", st.cls === "active" && k === on - 1);
          });
        }
      }

      root.querySelectorAll(`[data-cat="${i}"]`).forEach((mcat) => {
        mcat.classList.toggle("active", st.cls === "active");
        mcat.classList.toggle("done", st.cls === "done");
        mcat.querySelector("[data-size]").textContent = c.bytes ? formatBytes(c.bytes) : "—";
        mcat.querySelector(".hfx-mcat-bar > i").style.width = Math.round(st.pct * 100) + "%";
      });
    });

    const totalNode = root.querySelector("[data-total]");
    if (totalNode) {
      totalNode.firstChild.nodeValue = v.safeBytes > 0 ? formatBytes(v.safeBytes) : "—";
      const sub = root.querySelector("[data-total-sub]");
      if (sub) sub.textContent = v.safeCount ? `${v.safeCount} 项默认可安全清理` : "本轮暂未发现默认可清理项";
    }
    const path = root.querySelector("[data-path]");
    if (path) {
      if (v.scanning) {
        const m = ORDER[v.active];
        path.innerHTML = `<b>Calculating</b> · ${esc(m ? META[m].hint : "正在切换扫描分区")}`;
      } else {
        path.innerHTML = `<b>Scan complete</b> · 六个分区结果已缓存在本机`;
      }
    }
  }

  function hash(c, r) {
    const x = Math.sin(c * 127.1 + r * 311.7) * 43758.5453123;
    return x - Math.floor(x);
  }

  function drawMatrix(canvas, time) {
    if (!canvas || !current) return;
    const ctx = canvas.getContext("2d");
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    const cssW = canvas.clientWidth || 900;
    const cssH = canvas.clientHeight || 150;
    if (canvas.width !== Math.round(cssW * dpr) || canvas.height !== Math.round(cssH * dpr)) {
      canvas.width = Math.round(cssW * dpr);
      canvas.height = Math.round(cssH * dpr);
    }
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, cssW, cssH);

    const cols = Math.max(72, Math.min(124, Math.floor(cssW / 9)));
    const rows = 13;
    const pitchX = cssW / cols;
    const pitchY = cssH / rows;
    const dot = Math.max(3, Math.min(5, pitchX * .48));
    const filledCols = Math.floor(current.overall * cols);
    const reduced = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;

    const weights = ORDER.map((m) => {
      const b = current.byMode[m] && current.byMode[m].bytes;
      return b > 0 ? b : 1;
    });
    const totalW = weights.reduce((s, x) => s + x, 0);
    const boundaries = [];
    let acc = 0;
    weights.forEach((w) => { acc += w / totalW; boundaries.push(acc); });
    function colorAt(col) {
      const p = col / cols;
      for (let i = 0; i < boundaries.length; i++) if (p <= boundaries[i]) return META[ORDER[i]].color;
      return META[ORDER[ORDER.length - 1]].color;
    }

    for (let c = 0; c < cols; c++) {
      const color = colorAt(c);
      for (let r = 0; r < rows; r++) {
        if (hash(c, r) < .10) continue;
        const x = c * pitchX + (pitchX - dot) / 2;
        const y = r * pitchY + (pitchY - dot) / 2;
        if (c > filledCols) {
          ctx.fillStyle = "rgba(255,255,255,.055)";
          ctx.fillRect(x, y, dot, dot);
          continue;
        }
        const edgeDist = filledCols - c;
        if (current.scanning && current.overall < 1 && edgeDist <= 3) {
          ctx.fillStyle = edgeDist === 0 ? "rgba(255,244,214,.95)" : color;
          ctx.shadowColor = edgeDist === 0 ? "#ffd9a0" : color;
          ctx.shadowBlur = reduced ? 0 : 7 * (1 - edgeDist / 3);
        } else {
          const alpha = reduced ? .72 : .58 + .22 * Math.sin(time / 560 + c * .37 + r * .81);
          ctx.globalAlpha = alpha;
          ctx.fillStyle = color;
          ctx.shadowBlur = 0;
        }
        ctx.fillRect(x, y, dot, dot);
        ctx.globalAlpha = 1;
        ctx.shadowBlur = 0;
      }
    }

    if (current.scanning && current.overall < 1) {
      const ex = filledCols * pitchX;
      const g = ctx.createLinearGradient(ex - 34, 0, ex + 16, 0);
      g.addColorStop(0, "rgba(255,255,255,0)");
      g.addColorStop(.72, "rgba(255,214,160,.10)");
      g.addColorStop(1, "rgba(255,255,255,.30)");
      ctx.fillStyle = g;
      ctx.fillRect(ex - 34, 0, 50, cssH);
      ctx.fillStyle = "rgba(255,255,255,.68)";
      ctx.fillRect(ex + 1, 4, 2, cssH - 8);
    }
  }

  function hexA(hex, a) {
    const h = String(hex || "").replace("#", "");
    const f = h.length === 3 ? h.split("").map((c) => c + c).join("") : h;
    const n = parseInt(f, 16);
    if (!Number.isFinite(n)) return `rgba(255,255,255,${a})`;
    return `rgba(${(n >> 16) & 255},${(n >> 8) & 255},${n & 255},${a})`;
  }

  function fitCanvas(canvas) {
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    const W = canvas.clientWidth || 900;
    const H = canvas.clientHeight || 180;
    if (canvas.width !== Math.round(W * dpr) || canvas.height !== Math.round(H * dpr)) {
      canvas.width = Math.round(W * dpr);
      canvas.height = Math.round(H * dpr);
    }
    const ctx = canvas.getContext("2d");
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, W, H);
    return { ctx, W, H };
  }

  /* 液态：五层彩色液体按扫描顺序自下而上注满，厚度由分区体积决定；正在注入的那层液面起伏更大并带落滴 */
  function drawLiquid(canvas, time) {
    if (!canvas || !current) return;
    const v = current;
    const { ctx, W, H } = fitCanvas(canvas);
    const reduced = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    const t = reduced ? 0 : time;
    const topPad = 12, botPad = 8;
    const avail = Math.max(40, H - topPad - botPad);
    const weights = ORDER.map((m) => {
      const c = v.byMode[m] || {};
      return 0.12 + Math.sqrt(Math.max(0, Number(c.bytes) || 0));
    });
    const sumW = weights.reduce((a, b) => a + b, 0) || 1;
    let base = H - botPad;
    ORDER.forEach((m, i) => {
      const st = stageState(i, v);
      const fill = clamp01(st.pct);
      const thickness = (weights[i] / sumW) * avail;
      const color = META[m].color;
      if (fill > 0) {
        const active = st.cls === "active";
        const layerH = Math.max(2, thickness * fill);
        const amp = active ? 5.5 : 2.4;
        const sp = active ? 0.0026 : 0.0012;
        const surface = (x) => base - layerH
          + Math.sin(x * 0.017 + t * sp * (i + 1)) * amp
          + Math.sin(x * 0.041 - t * sp * 1.6 + i * 1.3) * amp * 0.45;
        ctx.beginPath();
        ctx.moveTo(0, base + 2);
        for (let x = 0; x <= W; x += 6) ctx.lineTo(x, surface(x));
        ctx.lineTo(W, base + 2);
        ctx.closePath();
        const g = ctx.createLinearGradient(0, base - layerH - 10, 0, base);
        g.addColorStop(0, hexA(color, active ? 0.95 : 0.86));
        g.addColorStop(1, hexA(color, 0.42));
        ctx.fillStyle = g;
        ctx.fill();
        // 液面高光
        ctx.beginPath();
        for (let x = 0; x <= W; x += 6) (x === 0 ? ctx.moveTo(x, surface(x)) : ctx.lineTo(x, surface(x)));
        ctx.strokeStyle = "rgba(255,255,255,.42)";
        ctx.lineWidth = 1.4;
        ctx.stroke();
        // 正在注入：落滴 + 涟漪
        if (active && !reduced) {
          const phase = (t % 1400) / 1400;
          const dx = W * (0.22 + 0.56 * ((Math.floor(t / 1400) * 37) % 10) / 10);
          const dropY = surface(dx) - (1 - phase) * 46;
          ctx.beginPath();
          ctx.arc(dx, dropY, 4.2, 0, Math.PI * 2);
          ctx.fillStyle = hexA(color, 0.95);
          ctx.fill();
          ctx.beginPath();
          ctx.ellipse(dx, surface(dx) + 1, 8 + phase * 16, 2 + phase * 3, 0, 0, Math.PI * 2);
          ctx.strokeStyle = `rgba(255,255,255,${0.5 * (1 - phase)})`;
          ctx.lineWidth = 1.2;
          ctx.stroke();
        }
      }
      base -= thickness;
    });
  }

  /* 气泡：五条分区泳道，气泡自底向上升腾；扫描中的分区更密更快，未扫到的只有零星小泡 */
  function drawBubble(canvas, time) {
    if (!canvas || !current) return;
    const v = current;
    const { ctx, W, H } = fitCanvas(canvas);
    const reduced = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    const t = reduced ? 800 : time;
    const lanes = ORDER.length;
    const laneW = W / lanes;
    ORDER.forEach((m, i) => {
      const st = stageState(i, v);
      const color = META[m].color;
      const active = st.cls === "active";
      const done = st.cls === "done";
      const intensity = active ? 1 : done ? 0.72 : 0.26;
      const rate = active ? 1.9 : done ? 1.15 : 0.55;
      const laneX = (i + 0.5) * laneW;
      const count = 12;
      for (let k = 0; k < count; k++) {
        const ph = hash(i * 13 + k, 7);
        const r0 = 4.5 + hash(k + 3, i + 11) * 9;
        const speed = (0.00013 + hash(i + k, 5) * 0.00012) * rate;
        let p = (t * speed + ph) % 1;
        if (p < 0) p += 1;
        const px = laneX + Math.sin(p * 7 + k * 1.9 + i) * laneW * 0.2 * (0.5 + p * 0.6);
        const py = H - 8 - p * (H - 18);
        const r = r0 * (active ? 1.1 : 0.92) * (0.8 + 0.35 * Math.sin(p * Math.PI));
        const edge = p < 0.1 ? p / 0.1 : (p > 0.84 ? (1 - p) / 0.16 : 1);
        const a = Math.max(0, intensity * edge);
        if (a <= 0.01) continue;
        const g = ctx.createRadialGradient(px - r * 0.35, py - r * 0.35, r * 0.12, px, py, r);
        g.addColorStop(0, hexA(color, 0.95 * a));
        g.addColorStop(0.62, hexA(color, 0.5 * a));
        g.addColorStop(1, hexA(color, 0.14 * a));
        ctx.beginPath();
        ctx.arc(px, py, r, 0, Math.PI * 2);
        ctx.fillStyle = g;
        ctx.fill();
        ctx.strokeStyle = hexA(color, 0.78 * a);
        ctx.lineWidth = 1;
        ctx.stroke();
        ctx.beginPath();
        ctx.arc(px - r * 0.32, py - r * 0.36, r * 0.2, 0, Math.PI * 2);
        ctx.fillStyle = `rgba(255,255,255,${0.7 * a})`;
        ctx.fill();
      }
    });
  }

  function paintActive(time) {
    if (!root) return;
    const canvas = root.querySelector(".hfx-panel.on:not(.is-leaving) canvas[data-canvas]");
    if (!canvas || root.offsetParent === null) return;
    if (activeFx === "matrix") drawMatrix(canvas, time);
    else if (activeFx === "liquid") drawLiquid(canvas, time);
    else if (activeFx === "bubble") drawBubble(canvas, time);
  }

  function drawLoop(time) {
    paintActive(time);
    requestAnimationFrame(drawLoop);
  }

  window.HomeFx = {
    ids: FX_IDS.slice(),
    getFx() { return activeFx; },
    setFx(id) { return setActiveFx(id); },
    onChange(handler) {
      window.addEventListener(CHANGE_EVENT, (e) => handler(e.detail));
    },
    update(data) {
      if (!root) {
        root = document.getElementById("home-fx");
        if (!root) return;
        build();
      }
      updateDom(derive(data));
    }
  };
})();
