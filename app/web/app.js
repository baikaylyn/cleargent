const RISK_LABEL = { safe: "安全", caution: "确认", protected: "保留" };
const RISK_FULL = { safe: "可安全清理", caution: "需确认", protected: "建议保留" };
const RISK_COLOR = { safe: "var(--safe)", caution: "var(--caution)", protected: "var(--protected)" };
const CONF_LABEL = { high: "高", medium: "中", low: "低" };

const el = (id) => document.getElementById(id);

const state = {
  mode: "orphan",
  items: [],
  running: false,
  status: "",
  progress: 0,
  riskFilter: null,
  locFilter: null,
  query: "",
  selection: new Set(),
  inspecting: null,
  autoInspected: false,
  pending: null,
  whitelist: [],
  trash: null,
  lastBatchId: null,
  autoSelectedFor: null,
  resAppDefaults: null,
  icons: new Map(),
  iconPending: new Set(),
};

/* ---------------- 工具 ---------------- */

function formatSize(bytes) {
  if (!bytes) return "0 B";
  const units = ["B", "KB", "MB", "GB", "TB"];
  let i = 0;
  let v = bytes;
  while (v >= 1024 && i < units.length - 1) { v /= 1024; i++; }
  return (v >= 100 || i === 0 ? Math.round(v) : v.toFixed(1)) + " " + units[i];
}

function formatDate(ts) {
  if (!ts) return "未知";
  const d = new Date(ts * 1000);
  const p = (n) => String(n).padStart(2, "0");
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`;
}

function daysAgoText(ts) {
  if (!ts) return "";
  const days = Math.floor((Date.now() / 1000 - ts) / 86400);
  if (days <= 0) return "今天有改动";
  if (days === 1) return "1 天前";
  if (days < 30) return `${days} 天前`;
  if (days < 365) return `${Math.floor(days / 30)} 个月前`;
  return `${Math.floor(days / 365)} 年前`;
}

function esc(s) {
  return String(s).replace(/[&<>"']/g, (c) =>
    ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
}

/* ---------------- 筛选 ---------------- */

function filtered() {
  const q = state.query.trim().toLowerCase();
  return state.items.filter((it) => {
    if (state.riskFilter && it.risk !== state.riskFilter) return false;
    if (state.locFilter && it.location !== state.locFilter) return false;
    if (q && !(it.name.toLowerCase().includes(q) ||
               (it.kind || "").toLowerCase().includes(q) ||
               (it.bundleId || "").toLowerCase().includes(q) ||
               (it.appName || "").toLowerCase().includes(q))) return false;
    return true;
  });
}

function selectableItems() {
  return filtered().filter((it) =>
    it.defaultSelect !== undefined ? !!it.defaultSelect : it.risk === "safe");
}

function isJunk() {
  return state.mode === "junk";
}

function isUninstall() {
  return state.mode === "uninstall";
}

function isUsage() {
  return state.mode === "usage";
}

function riskLabel(key) {
  if (isUninstall()) {
    return { safe: "可卸载", caution: "运行中", protected: "系统应用" }[key] || key;
  }
  return RISK_FULL[key];
}

function displaySize(it) {
  return isUninstall() && it.totalBytes !== undefined ? it.totalBytes : it.sizeBytes;
}

/* ---------------- 应用图标 ---------------- */

function cssEsc(s) {
  return window.CSS && CSS.escape ? CSS.escape(s) : String(s).replace(/["\\]/g, "\\$&");
}

function appIconHTML(path, cls) {
  const src = state.icons.get(path);
  return `<img class="app-icon ${cls || ""}" data-icon="${esc(path)}"` +
    (src ? ` src="${src}"` : "") + ` alt="">`;
}

function paintIcon(path, dataURL) {
  document.querySelectorAll(`img.app-icon[data-icon="${cssEsc(path)}"]`).forEach((img) => {
    img.src = dataURL;
  });
}

// 图标由原生外壳按需渲染，逐个取回后直接贴到已渲染的行上（不整页重绘）
function loadIcons(paths) {
  const todo = [...new Set(paths)].filter((p) =>
    p && !state.icons.has(p) && !state.iconPending.has(p));
  if (!todo.length) return;

  (async () => {
    for (const path of todo) {
      state.iconPending.add(path);
      try {
        const res = await fetch("/api/appicon", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ path }),
        });
        const data = await res.json();
        if (data && data.ok && data.dataURL) {
          state.icons.set(path, data.dataURL);
          paintIcon(path, data.dataURL);
        }
      } catch (e) {
        /* 图标缺失不影响列表 */
      } finally {
        state.iconPending.delete(path);
      }
    }
  })();
}

/* ---------------- 渲染 ---------------- */

function renderFilters() {
  const risks = [
    { key: null, label: "全部", count: state.items.length, color: "var(--text-3)" },
    ...["safe", "caution", "protected"].map((k) => ({
      key: k,
      label: riskLabel(k),
      count: state.items.filter((i) => i.risk === k).length,
      color: RISK_COLOR[k],
    })),
  ];

  el("risk-group").style.display = "";
  el("loc-group").style.display = isUninstall() ? "none" : "";

  el("risk-filters").innerHTML = risks.map((r) => `
    <div class="filter ${state.riskFilter === r.key ? "on" : ""}" data-risk="${r.key ?? ""}">
      <span class="dot" style="background:${r.color}"></span>
      <span class="label">${r.label}</span>
      <span class="count">${r.count}</span>
    </div>`).join("");

  const locs = {};
  for (const it of state.items) {
    locs[it.location] = locs[it.location] || { short: it.locationShort, count: 0 };
    locs[it.location].count++;
  }
  const entries = Object.entries(locs).sort((a, b) => b[1].count - a[1].count);

  el("loc-filters").innerHTML = [
    `<div class="filter ${state.locFilter === null ? "on" : ""}" data-loc="">
       <span class="label">全部位置</span><span class="count">${state.items.length}</span>
     </div>`,
    ...entries.map(([key, v]) => `
      <div class="filter ${state.locFilter === key ? "on" : ""}" data-loc="${key}">
        <span class="label">${esc(v.short)}</span><span class="count">${v.count}</span>
      </div>`),
  ].join("");

  el("risk-filters").querySelectorAll(".filter").forEach((n) => {
    n.onclick = () => {
      state.riskFilter = n.dataset.risk || null;
      render();
    };
  });
  el("loc-filters").querySelectorAll(".filter").forEach((n) => {
    n.onclick = () => {
      state.locFilter = n.dataset.loc || null;
      render();
    };
  });
}

function renderList() {
  const rows = filtered();
  const list = el("list");
  const empty = el("empty");

  if (!state.items.length) {
    list.style.display = "none";
    empty.style.display = "flex";
    el("empty-t1").textContent = state.running
      ? "正在扫描…"
      : (isUninstall() ? "还没有扫描过应用"
        : (isUsage() ? "没有发现使用记录"
          : (isJunk() ? "没有发现可清理缓存" : "没有发现残留")));
    el("empty-t2").textContent = state.running
      ? "首次扫描需要一些时间，正在计算目录体积"
      : (isUninstall()
        ? "点右上角「重新扫描」，列出已安装应用和它们的关联文件"
        : (isUsage()
          ? "记录可能已经被清理过；打开一些应用或文件后，再重新扫描"
          : (isJunk()
            ? "缓存可能都很新，或者没有已安装应用的缓存；可以稍后重新扫描"
            : "系统很干净，或者可以重新扫描一次")));
    return;
  }

  if (!rows.length) {
    list.style.display = "none";
    empty.style.display = "flex";
    el("empty-t1").textContent = "当前筛选条件下没有结果";
    el("empty-t2").textContent = "试试切换左侧的筛选";
    return;
  }

  list.style.display = "block";
  empty.style.display = "none";

  if (isUninstall()) {
    list.innerHTML = rows.map((it) => {
      const sel = state.inspecting === it.path;
      const sub = [it.bundleId || "无 bundle id", `版本 ${it.version || "未知"}`];
      sub.push(it.residualCount
        ? `关联 ${it.residualCount} 项 · ${formatSize(it.residualBytes)}`
        : "没有关联文件");
      return `
        <div class="row ${sel ? "sel" : ""}" data-path="${esc(it.path)}">
          ${appIconHTML(it.path)}
          <div class="row-main">
            <div class="row-name">${esc(it.name)}</div>
            <div class="row-sub">${esc(sub.join(" · "))}</div>
          </div>
          <div class="row-size">${(it.sizeApprox ? "≥ " : "") + formatSize(it.totalBytes)}</div>
          <div class="badge ${it.risk}">${it.risk === "protected" ? "系统" : (it.running ? "运行中" : "可卸载")}</div>
        </div>`;
    }).join("");
    bindRowClicks(list);
    loadIcons(rows.map((it) => it.path));
    return;
  }

  list.innerHTML = rows.map((it) => {
    const checked = state.selection.has(it.path);
    const locked = it.risk === "protected";
    const sel = state.inspecting === it.path;
    const sub = [it.kind];
    if (it.appName && it.appName !== it.name) sub.push(it.appName);
    sub.push(`${formatDate(it.mtime)} ${daysAgoText(it.mtime)}`);
    if (it.running) sub.push("运行中");
    const sizeText = (it.sizeApprox ? "≥ " : "") + formatSize(it.sizeBytes);
    return `
      <div class="row ${sel ? "sel" : ""}" data-path="${esc(it.path)}">
        <div class="check ${checked ? "on" : ""} ${locked ? "locked" : ""}" data-check="${esc(it.path)}"></div>
        <div class="row-main">
          <div class="row-name">${esc(it.name)}</div>
          <div class="row-sub">${esc(sub.join(" · "))}</div>
        </div>
        <div class="row-size">${sizeText}</div>
        <div class="badge ${it.risk}">${RISK_LABEL[it.risk]}</div>
      </div>`;
  }).join("");

  bindRowClicks(list);
}

function bindRowClicks(list) {
  list.querySelectorAll(".row").forEach((row) => {
    row.onclick = (e) => {
      const path = row.dataset.path;
      if (e.target.dataset.check !== undefined) {
        toggleSelect(path);
        return;
      }
      state.inspecting = state.inspecting === path ? null : path;
      render();
    };
  });
}

function renderDetail() {
  const box = el("detail");
  const it = state.items.find((i) => i.path === state.inspecting);
  if (!it) {
    box.classList.remove("on");
    box.classList.remove("tall");
    box.innerHTML = "";
    return;
  }

  if (isUninstall()) {
    renderUninstallDetail(it);
    return;
  }
  box.classList.remove("tall");

  box.classList.add("on");
  const locked = it.risk === "protected";
  const confWarn = it.confidence === "low" && !isJunk();
  const sizeText = (it.sizeApprox ? "≥ " : "") + formatSize(it.sizeBytes);

  box.innerHTML = `
    <div class="detail-head">
      <span class="chip" style="color:${RISK_COLOR[it.risk]};
        background:color-mix(in srgb, ${RISK_COLOR[it.risk]} 13%, transparent)">${RISK_FULL[it.risk]}</span>
      <span class="detail-name">${esc(it.name)}</span>
      <span class="chip">${esc(it.kind)}</span>
      ${it.running ? '<span class="chip warn">运行中</span>' : ""}
      ${it.ageDays !== undefined && it.ageDays < 30 ? '<span class="chip">30 天内改动</span>' : ""}
      ${confWarn ? '<span class="chip warn">归属不确定</span>' : ""}
      <span class="detail-meta">${sizeText} · ${formatDate(it.mtime)} ${daysAgoText(it.mtime)}${isJunk() ? "" : ` · 置信度 ${CONF_LABEL[it.confidence] || "—"}`}</span>
    </div>

    <div class="blocks">
      <div class="block">
        <div class="k">这是什么</div>
        <div class="v">${esc(it.whatItIs)}</div>
      </div>
      <div class="block">
        <div class="k">${isJunk() ? "删了会怎样" : (isUsage() ? "清理后会怎样" : "为什么留在这里")}</div>
        <div class="v">${esc(it.whyLeft)}</div>
      </div>
      ${it.evidence && it.evidence.length ? `
      <div class="block full">
        <div class="k">目录内容</div>
        <div class="v mono">${esc(it.evidence.join("   ·   "))}</div>
      </div>` : ""}
      <div class="block full">
        <div class="k">路径</div>
        <div class="v mono">${esc(it.path)}</div>
      </div>
    </div>

    <div class="detail-actions">
      <button id="reveal-btn">在 Finder 中显示</button>
      ${isUsage() ? "" : '<button class="ghost" id="whitelist-one">加入白名单</button>'}
      <button class="danger" id="trash-one" ${locked ? "disabled" : ""}>移到废纸篓</button>
      ${locked ? '<span class="hint">该目录含存档或游戏数据，已锁定保护</span>' : ""}
      <div class="spacer"></div>
      <button class="ghost" id="close-detail">收起</button>
    </div>`;

  el("reveal-btn").onclick = () => reveal(it.path);
  el("close-detail").onclick = () => { state.inspecting = null; render(); };
  const white = el("whitelist-one");
  if (white) white.onclick = () => addWhitelist(it.path);
  const one = el("trash-one");
  if (one && !locked) {
    one.onclick = () => trashPaths([it.path]);
  }
}

/* 卸载模式：应用详情 + 关联文件勾选 */
function ensureResidualDefaults(app) {
  if (state.resAppDefaults === app.path) return;
  state.resAppDefaults = app.path;
  state.selection.clear();
  for (const r of app.residuals || []) {
    if (r.defaultSelect) state.selection.add(r.path);
  }
}

function renderUninstallDetail(app) {
  const box = el("detail");
  ensureResidualDefaults(app);
  box.classList.add("on", "tall");

  const locked = app.risk === "protected";
  const residuals = app.residuals || [];
  const selected = residuals.filter((r) => state.selection.has(r.path));
  const selBytes = selected.reduce((s, r) => s + r.sizeBytes, 0);

  const resRows = residuals.length ? residuals.map((r) => {
    const checked = state.selection.has(r.path);
    return `
      <div class="res-row">
        <div class="check ${checked ? "on" : ""}" data-res="${esc(r.path)}"></div>
        <div class="res-main">
          <div class="res-name">${esc(r.name)}</div>
          <div class="res-sub">${esc(r.groupLabel)} · ${esc(r.path)}</div>
        </div>
        <div class="res-size">${(r.sizeApprox ? "≥ " : "") + formatSize(r.sizeBytes)}</div>
      </div>`;
  }).join("") : `<div class="res-empty">没有找到与这个应用关联的文件，只会移除应用本体。</div>`;

  const allSelected = residuals.length > 0 && selected.length === residuals.length;
  const total = app.sizeBytes + selBytes;

  box.innerHTML = `
    <div class="detail-head">
      ${appIconHTML(app.path, "big")}
      <span class="chip" style="color:${RISK_COLOR[app.risk]};
        background:color-mix(in srgb, ${RISK_COLOR[app.risk]} 13%, transparent)">${riskLabel(app.risk)}</span>
      <span class="detail-name">${esc(app.name)}</span>
      <span class="chip">${esc(app.version ? "v" + app.version : "版本未知")}</span>
      ${app.running ? '<span class="chip warn">运行中</span>' : ""}
      <span class="detail-meta">应用 ${formatSize(app.sizeBytes)} · 关联文件 ${formatSize(app.residualBytes)} · ${daysAgoText(app.mtime)}</span>
    </div>

    <div class="blocks">
      <div class="block">
        <div class="k">这是什么</div>
        <div class="v">${esc(app.whatItIs)}</div>
      </div>
      <div class="block">
        <div class="k">卸载会怎样</div>
        <div class="v">${esc(app.whyLeft)}</div>
      </div>
      <div class="block full">
        <div class="k">应用路径</div>
        <div class="v mono">${esc(app.path)}</div>
      </div>
    </div>

    <div class="res-head">
      <div class="res-title">关联文件</div>
      ${residuals.length ? `<button class="mini" id="res-toggle">${allSelected ? "全不选" : "全选"}</button>` : ""}
      <span class="res-meta">已选 ${selected.length}/${residuals.length} 项 · ${formatSize(selBytes)}</span>
    </div>
    <div class="res-list">${resRows}</div>

    <div class="detail-actions">
      <button id="reveal-btn">在 Finder 中显示</button>
      ${locked ? '<span class="hint">系统自带应用，不可卸载</span>' : ""}
      <div class="spacer"></div>
      <button class="ghost" id="close-detail">收起</button>
      <button class="danger" id="uninstall-btn" ${locked ? "disabled" : ""}>
        卸载应用${total ? " · " + formatSize(total) : ""}
      </button>
    </div>`;

  el("reveal-btn").onclick = () => reveal(app.path);
  el("close-detail").onclick = () => { state.inspecting = null; render(); };
  loadIcons([app.path]);

  box.querySelectorAll(".check[data-res]").forEach((node) => {
    node.onclick = () => {
      const p = node.dataset.res;
      if (state.selection.has(p)) state.selection.delete(p);
      else state.selection.add(p);
      render();
    };
  });

  const toggle = el("res-toggle");
  if (toggle) {
    toggle.onclick = () => {
      if (allSelected) {
        for (const r of residuals) state.selection.delete(r.path);
      } else {
        for (const r of residuals) state.selection.add(r.path);
      }
      render();
    };
  }

  const btn = el("uninstall-btn");
  if (btn && !locked) btn.onclick = () => uninstallApp(app);
}

/* 卸载：应用本体 + 勾选的关联文件，进入同一批次，可整体撤销 */
async function uninstallApp(app) {
  const residuals = app.residuals || [];
  const picked = residuals.filter((r) => state.selection.has(r.path));
  const size = app.sizeBytes + picked.reduce((s, r) => s + r.sizeBytes, 0);
  const skipped = residuals.length - picked.length;

  const preview = picked.slice(0, 4).map((r) =>
    `· ${esc(r.groupLabel)}：${esc(r.name)}`).join("<br>");
  const more = picked.length > 4 ? `<br>· 等共 ${picked.length} 项关联文件` : "";

  const body = `应用：<b>${esc(app.name)}</b>${app.bundleId ? `（${esc(app.bundleId)}）` : ""}<br><br>
    ${app.running ? "该应用正在运行，会先正常退出再卸载。<br><br>" : ""}
    将移到废纸篓：<br>· 应用本体 ${formatSize(app.sizeBytes)}<br>${preview}${more}
    ${skipped ? `<br><br>另有 ${skipped} 项未勾选的关联文件会保留。` : ""}
    <br><br>共 <b>${formatSize(size)}</b>，全部进入废纸篓，可撤销。`;

  const ok = await askConfirm({
    title: `卸载 ${app.name}`,
    body,
    okLabel: "卸载",
  });
  if (!ok) return;

  setResult("正在退出应用并移到废纸篓…", false);
  try {
    const res = await fetch("/api/uninstall", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        appPath: app.path,
        bundleId: app.bundleId || "",
        paths: picked.map((r) => r.path),
      }),
    });
    const data = await res.json();
    if (!data.ok) {
      setResult(data.error || "卸载失败", true);
      return;
    }
    const failed = (data.results || []).filter((r) => !r.ok);
    if (data.batchId) state.lastBatchId = data.batchId;
    if (!data.appRemoved) {
      setResult("应用本体没能移入废纸篓：可能仍在运行或没有权限", true);
    } else if (failed.length) {
      setResult(`${data.removed} 项已移入废纸篓，${failed.length} 项失败：${failed[0].error}`, true);
    } else {
      setResult(`${app.name} 已卸载，共 ${formatSize(size)} 移入废纸篓，可撤销`, false);
    }
    state.inspecting = null;
    state.resAppDefaults = null;
    state.selection.clear();
    await pull();
    await loadTrashInfo();
  } catch (e) {
    setResult("请求失败：" + e.message, true);
  }
}

function renderFooter() {
  const total = state.items.filter((i) => state.selection.has(i.path));
  const size = total.reduce((s, i) => s + i.sizeBytes, 0);
  const btn = el("trash-btn");

  el("undo-last").style.display = state.lastBatchId ? "" : "none";

  if (isUninstall()) {
    el("select-all").style.display = "none";
    btn.style.display = "none";
    el("sel-info").textContent = "";
    return;
  }
  el("select-all").style.display = "";
  btn.style.display = "";

  if (total.length) {
    el("sel-info").textContent = `已选 ${total.length} 项 · ${formatSize(size)}`;
    btn.disabled = false;
  } else {
    el("sel-info").textContent = "";
    btn.disabled = true;
  }

  const all = selectableItems();
  const allSelected = all.length > 0 && all.every((i) => state.selection.has(i.path));
  el("select-all").textContent = allSelected
    ? "取消全选"
    : (isJunk() ? "全选保守项" : "全选可清理项");
}

function renderHeader() {
  el("status").textContent = state.status || "准备就绪";
  const bar = el("progress");
  bar.classList.toggle("on", state.running);
  bar.querySelector("i").style.width = `${Math.round(state.progress * 100)}%`;

  const totalSize = state.items.reduce((s, i) => s + displaySize(i), 0);
  el("summary").textContent = state.items.length
    ? `${state.items.length} ${isUninstall() ? "个应用" : "项"} · ${formatSize(totalSize)}`
    : "";
}

/* 废纸篓事件提示条：由原生在检测到 App 被删除后推送 */
function renderBanner() {
  const box = el("banner");
  const p = state.pending;

  if (!p || isJunk() || isUninstall() || isUsage()) {
    box.classList.remove("on");
    box.innerHTML = "";
    return;
  }

  box.classList.add("on");
  box.innerHTML = `
    <span class="banner-dot"></span>
    <div class="banner-text">
      <b>${esc(p.name)}</b> 刚被移入废纸篓${p.bundleId ? `<span class="banner-id">${esc(p.bundleId)}</span>` : ""}
    </div>
    <button id="banner-scan">扫描它的残留</button>
    <button class="ghost" id="banner-dismiss">忽略</button>`;

  el("banner-scan").onclick = async () => {
    await fetch("/api/clearPending", { method: "POST" });
    state.pending = null;
    await scan();
  };
  el("banner-dismiss").onclick = async () => {
    await fetch("/api/clearPending", { method: "POST" });
    state.pending = null;
    render();
  };
}

function render() {
  document.querySelectorAll("#mode-tabs button").forEach((b) => {
    b.classList.toggle("on", b.dataset.mode === state.mode);
  });
  el("note-text").innerHTML = isJunk()
    ? `缓存模式只清理已安装应用的可再生成缓存、日志和崩溃报告。<br><br>
       不会删除账号、设置、文档或存档；默认只勾选 30 天未改动、应用未运行且大于 10MB 的项目。<br><br>
       所有删除仍先进入废纸篓，可撤销。`
    : (isUninstall()
      ? `列出 /Applications 与 ~/Applications 里的应用，以及它们在 ~/Library 下的关联文件。<br><br>
         点开一个应用，勾选要一起删除的关联文件再卸载；应用和关联文件会进入同一批次，可整体撤销。<br><br>
         Apple 系统应用不允许卸载。`
      : (isUsage()
        ? `使用记录包括最近启动的应用、最近打开的文件、最近连接的服务器与主机、各应用自己的最近文档列表，以及下载来源记录。<br><br>
           清理只会清空这些历史列表，不会删除应用、文件或账号数据；默认全选。<br><br>
           所有删除仍先进入废纸篓，可撤销。`
        : `只列出在系统中找不到对应应用的数据。<br><br>
           所有删除都进废纸篓，可随时恢复。<br><br>
           系统组件一律不列出。`));
  renderBanner();
  renderHeader();
  renderFilters();
  renderList();
  renderDetail();
  renderFooter();
}

/* ---------------- 交互 ---------------- */

function toggleSelect(path) {
  const it = state.items.find((i) => i.path === path);
  if (!it || it.risk === "protected") return;
  if (state.selection.has(path)) state.selection.delete(path);
  else state.selection.add(path);
  render();
}

async function reveal(path) {
  await fetch("/api/reveal", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ path }),
  });
}

/* 页面内确认弹窗：WKWebView 不会弹原生 confirm，必须自己实现 */
function askConfirm({ title, body, okLabel = "确定", cancelLabel = "取消", hideCancel = false }) {
  return new Promise((resolve) => {
    const modal = el("modal");
    el("modal-title").textContent = title || "确认";
    el("modal-body").innerHTML = body || "";
    el("modal-ok").textContent = okLabel;
    el("modal-cancel").textContent = cancelLabel;
    el("modal-cancel").style.display = hideCancel ? "none" : "";
    modal.classList.add("on");

    const done = (value) => {
      modal.classList.remove("on");
      el("modal-cancel").style.display = "";
      el("modal-ok").onclick = null;
      el("modal-cancel").onclick = null;
      document.removeEventListener("keydown", onKey, true);
      resolve(value);
    };
    const onKey = (e) => {
      if (e.key === "Escape") { e.preventDefault(); done(false); }
      else if (e.key === "Enter") { e.preventDefault(); done(true); }
    };

    el("modal-ok").onclick = () => done(true);
    el("modal-cancel").onclick = () => done(false);
    modal.onclick = (e) => { if (e.target === modal) done(false); };
    document.addEventListener("keydown", onKey, true);
    setTimeout(() => el("modal-ok").focus(), 30);
  });
}

/* 只读面板：内容里可以带自己的按钮，绑定交给 bind */
function openPanel(title, body, bind) {
  return new Promise((resolve) => {
    const modal = el("modal");
    el("modal-title").textContent = title;
    el("modal-body").innerHTML = body;
    el("modal-ok").textContent = "关闭";
    el("modal-cancel").style.display = "none";
    modal.classList.add("on");

    const done = () => {
      modal.classList.remove("on");
      el("modal-cancel").style.display = "";
      el("modal-ok").onclick = null;
      el("modal-cancel").onclick = null;
      modal.onclick = null;
      resolve();
    };
    el("modal-ok").onclick = done;
    el("modal-cancel").onclick = done;
    modal.onclick = (e) => { if (e.target === modal) done(); };
    if (bind) bind();
  });
}

/* ---------------- 白名单 ---------------- */

function whitelistBody() {
  if (!state.whitelist.length) {
    return `<div class="panel-empty">还没有白名单。在缓存详情里点「加入白名单」，这项以后就不再显示。</div>`;
  }
  return state.whitelist.map((p) => `
    <div class="panel-row">
      <div class="panel-main">
        <div class="panel-path mono">${esc(p)}</div>
      </div>
      <button class="mini wl-remove" data-path="${esc(p)}">移除</button>
    </div>`).join("");
}

function bindWhitelist() {
  el("modal-body").querySelectorAll(".wl-remove").forEach((btn) => {
    btn.onclick = async () => {
      await fetch("/api/whitelist", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ action: "remove", path: btn.dataset.path }),
      });
      await pull();
      el("modal-body").innerHTML = whitelistBody();
      bindWhitelist();
      setResult("已移出白名单", false);
    };
  });
}

async function openWhitelist() {
  await openPanel("白名单", whitelistBody(), bindWhitelist);
}

async function addWhitelist(path) {
  const res = await fetch("/api/whitelist", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ action: "add", path }),
  });
  const data = await res.json();
  if (!data.ok) {
    setResult(data.error || "加入白名单失败", true);
    return;
  }
  setResult("已加入白名单，这项以后不再显示", false);
  state.inspecting = null;
  await pull();
}

/* ---------------- 清理记录 ---------------- */

function historyBody(batches) {
  if (!batches.length) return `<div class="panel-empty">还没有清理记录。</div>`;
  return batches.map((b) => {
    const when = b.at ? new Date(b.at * 1000).toLocaleString() : "未知时间";
    const names = (b.names || []).slice(0, 3).map(esc).join("、");
    return `
      <div class="panel-row">
        <div class="panel-main">
          <div class="panel-title">${esc(when)} · ${b.count} 项 · ${b.mode === "junk" ? "缓存" : (b.mode === "uninstall" ? "卸载" : (b.mode === "usage" ? "记录" : "残留"))}</div>
          <div class="panel-path">${names}${b.count > 3 ? " 等" : ""}</div>
        </div>
        ${b.undone
          ? '<span class="chip">已撤销</span>'
          : `<button class="mini undo-one" data-id="${esc(b.id)}">撤销</button>`}
      </div>`;
  }).join("");
}

async function fetchHistory() {
  const res = await fetch("/api/history", { method: "POST" });
  const data = await res.json();
  return data.batches || [];
}

function bindHistory(batches) {
  el("modal-body").querySelectorAll(".undo-one").forEach((btn) => {
    btn.onclick = async () => {
      btn.disabled = true;
      btn.textContent = "撤销中…";
      const res = await fetch("/api/undo", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ batchId: btn.dataset.id }),
      });
      const data = await res.json();
      if (data.ok) {
        setResult(`已从废纸篓恢复 ${data.restored} 项，重新扫描后可再次看到`, false);
        if (state.lastBatchId === btn.dataset.id) state.lastBatchId = null;
      } else {
        setResult(data.error || "撤销失败", true);
      }
      const next = await fetchHistory();
      el("modal-body").innerHTML = historyBody(next);
      bindHistory(next);
      await pull();
    };
  });
}

async function openHistory() {
  const batches = await fetchHistory();
  await openPanel("清理记录", historyBody(batches), () => bindHistory(batches));
}

/* ---------------- 废纸篓 ---------------- */

async function loadTrashInfo() {
  try {
    const res = await fetch("/api/trashInfo", { method: "POST" });
    const data = await res.json();
    state.trash = data;
    el("trash-sub").textContent = data.exact
      ? `${data.count} 项 · ${formatSize(data.size)}`
      : "需要完全磁盘访问权限";
  } catch (e) {
    el("trash-sub").textContent = "读取失败";
  }
}

async function promptFullDiskAccess() {
  const ok = await askConfirm({
    title: "需要完全磁盘访问权限",
    body: `macOS 不允许应用直接读取或清空废纸篓。<br><br>
      点「打开设置」后，在「隐私与安全性 › 完全磁盘访问权限」里勾选 ClearGent，
      回到这里会自动重新检测。<br><br>当前不会删除任何文件。`,
    okLabel: "打开设置",
  });
  if (!ok) return;
  await fetch("/api/openSettings", { method: "POST" });
  await waitForPermission();
}

// 授权后系统可能不会立刻把权限交给已运行的进程，这里轮询重试，避免用户以为「授权了也没用」
async function waitForPermission() {
  for (let i = 0; i < 30; i++) {
    await new Promise((r) => setTimeout(r, 2000));
    await loadTrashInfo();
    if (state.trash && state.trash.exact) {
      setResult("已获得权限，继续清空…", false);
      await emptyTrashFlow();
      return;
    }
    setResult("等待授权…在系统设置里勾选 ClearGent 即可，无需关闭本窗口", false);
  }
  setResult("仍未获得权限：请勾选 ClearGent，然后退出并重新打开应用", true);
}

async function emptyTrashFlow() {
  if (!state.trash) await loadTrashInfo();
  const t = state.trash;
  if (!t || !t.exact) {
    await promptFullDiskAccess();
    return;
  }
  if (!t.count) {
    setResult("废纸篓已经是空的", false);
    return;
  }

  const ok = await askConfirm({
    title: "清空废纸篓",
    body: `废纸篓中有 <b>${t.count} 项 · ${formatSize(t.size)}</b>。<br><br>
      清空后这些文件<b>无法恢复</b>，之前「撤销上次清理」的记录也会失效。`,
    okLabel: "清空",
  });
  if (!ok) return;

  setResult("正在清空废纸篓…", false);
  const res = await fetch("/api/emptyTrash", { method: "POST" });
  const data = await res.json();
  if (data.ok) {
    setResult(`已清空废纸篓，释放 ${formatSize(t.size)}`, false);
    state.lastBatchId = null;
  } else if (data.needsPermission) {
    await promptFullDiskAccess();
  } else {
    setResult("清空失败：没有权限或文件被占用", true);
  }
  await loadTrashInfo();
  render();
}

async function trashPaths(paths) {
  if (!paths.length) return;
  const size = state.items
    .filter((i) => paths.includes(i.path))
    .reduce((s, i) => s + i.sizeBytes, 0);

  const names = state.items.filter((i) => paths.includes(i.path)).slice(0, 3);
  const preview = names.map((i) => `· ${esc(i.name)}`).join("<br>");
  const more = paths.length > 3 ? `<br>· 等共 ${paths.length} 项` : "";

  const ok = await askConfirm({
    title: `移到废纸篓 ${paths.length} 项`,
    body: `${preview}${more}<br><br>共 <b>${formatSize(size)}</b>。文件进入废纸篓后可随时恢复。`,
    okLabel: "移到废纸篓",
  });
  if (!ok) return;

  setResult("正在移到废纸篓…", false);
  try {
    const res = await fetch("/api/trash", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ paths }),
    });
    const data = await res.json();
    if (!data.ok) {
      setResult(data.error || "操作失败", true);
      return;
    }
    const failed = (data.results || []).filter((r) => !r.ok);
    if (data.batchId) state.lastBatchId = data.batchId;
    if (failed.length) {
      setResult(`${data.removed} 项已移除，${failed.length} 项失败：${failed[0].error}`, true);
    } else {
      setResult(`已将 ${data.removed} 项移到废纸篓，可点「撤销上次清理」恢复`, false);
    }
    for (const p of paths) state.selection.delete(p);
    if (paths.includes(state.inspecting)) state.inspecting = null;
    await pull();
    await loadTrashInfo();
  } catch (e) {
    setResult("请求失败：" + e.message, true);
  }
}

function setResult(msg, isErr) {
  const node = el("result-msg");
  node.textContent = msg;
  node.classList.toggle("err", !!isErr);
  if (msg) {
    clearTimeout(setResult._t);
    setResult._t = setTimeout(() => { node.textContent = ""; }, 6000);
  }
}

/* ---------------- 数据同步 ---------------- */

function applyState(data) {
  const mode = data.mode || state.mode;
  const switched = mode !== state.mode;
  state.mode = mode;
  state.items = data.items || [];
  state.running = !!data.running;
  state.status = data.status || "";
  state.progress = data.progress || 0;
  state.pending = data.pending || null;
  state.hasCache = !!data.hasCache;
  state.whitelist = data.whitelist || state.whitelist || [];

  if (switched) {
    state.selection.clear();
    state.inspecting = null;
    state.riskFilter = null;
    state.locFilter = null;
    state.autoInspected = false;
    state.resAppDefaults = null;
  }

  // 清理已不存在的选中项（卸载模式的选中项是关联文件，不在 items 里）
  if (!isUninstall()) {
    const alive = new Set(state.items.map((i) => i.path));
    for (const p of Array.from(state.selection)) {
      if (!alive.has(p)) state.selection.delete(p);
    }
  }
  if (state.inspecting && !state.items.some((i) => i.path === state.inspecting)) {
    state.inspecting = null;
  }

  // 缓存 / 使用记录：新一次扫描完成后，按默认规则自动勾选
  if ((mode === "junk" || mode === "usage") && !state.running && state.items.length) {
    const sig = `${mode}:${data.finishedAt || 0}`;
    if (state.autoSelectedFor !== sig) {
      state.selection.clear();
      for (const it of state.items) {
        if (it.defaultSelect) state.selection.add(it.path);
      }
      state.autoSelectedFor = sig;
    }
  }

  // 首次载入时自动展开体积最大的一项，直接看到归因说明
  if (!state.autoInspected && state.items.length && !state.inspecting) {
    state.inspecting = state.items[0].path;
    state.autoInspected = true;
  }

  el("wl-sub").textContent = `${state.whitelist.length} 项`;
  render();
}

async function pull() {
  try {
    const res = await fetch("/api/state", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ mode: state.mode }),
    });
    applyState(await res.json());
  } catch (e) {
    el("status").textContent = "连接中断";
  }
}

async function switchMode(mode) {
  if (mode === state.mode) return;
  const res = await fetch("/api/mode", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ mode }),
  });
  const data = await res.json();
  if (data && data.ok === false) {
    setResult(data.error || "暂时不能切换", true);
    return;
  }
  applyState(data);
  render();
}

async function scan() {
  state.selection.clear();
  state.inspecting = null;
  state.autoSelectedFor = null;
  await fetch("/api/scan", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ mode: state.mode }),
  });
  await pull();
}

function schedule() {
  setTimeout(async () => {
    await pull();
    schedule();
  }, state.running ? 600 : 4000);
}

/* ---------------- 绑定 ---------------- */

el("search").addEventListener("input", (e) => {
  state.query = e.target.value;
  render();
});

el("rescan").onclick = scan;

document.querySelectorAll("#mode-tabs button").forEach((b) => {
  b.onclick = () => switchMode(b.dataset.mode);
});

el("empty-trash").onclick = emptyTrashFlow;
el("open-whitelist").onclick = openWhitelist;
el("open-history").onclick = openHistory;

el("undo-last").onclick = async () => {
  if (!state.lastBatchId) return;
  const ok = await askConfirm({
    title: "撤销上次清理",
    body: "将把上次移入废纸篓的文件移回原位置。如果废纸篓已被清空，则无法恢复。",
    okLabel: "撤销",
  });
  if (!ok) return;
  const res = await fetch("/api/undo", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ batchId: state.lastBatchId }),
  });
  const data = await res.json();
  if (data.ok) {
    setResult(`已恢复 ${data.restored} 项，重新扫描后可再次看到`, false);
    state.lastBatchId = null;
  } else {
    setResult(data.error || "撤销失败", true);
  }
  await pull();
  render();
};

el("select-all").onclick = () => {
  const all = selectableItems();
  const allSelected = all.length > 0 && all.every((i) => state.selection.has(i.path));
  if (allSelected) {
    for (const it of all) state.selection.delete(it.path);
  } else {
    for (const it of all) state.selection.add(it.path);
  }
  render();
};

el("trash-btn").onclick = () => {
  trashPaths(Array.from(state.selection));
};

document.addEventListener("keydown", (e) => {
  if ((e.metaKey || e.ctrlKey) && e.key === "a") {
    e.preventDefault();
    el("select-all").click();
  }
  if (e.key === "Escape" && state.inspecting) {
    state.inspecting = null;
    render();
  }
});

/* ---------------- 启动 ---------------- */

// 原生检测到废纸篓变化时回调，立刻刷新出提示条
window.__onPending = function () {
  pull();
};

(async function boot() {
  await pull();
  // 页面加载不再自动扫描：原生只在「首次真正打开主界面且无缓存」时补一次，
  // 之后一律读缓存。想刷新点右上角「重新扫描」。
  // 这样每次开窗口都不会启动 python3 访问 TCC 保护目录、不会重复弹授权。
  await loadTrashInfo();
  setInterval(loadTrashInfo, 20000);
  schedule();
})();
