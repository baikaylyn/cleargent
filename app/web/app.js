const RISK_LABEL = { safe: "安全", caution: "确认", protected: "保留" };
const RISK_FULL = { safe: "可安全清理", caution: "需确认", protected: "建议保留" };
const RISK_COLOR = { safe: "var(--safe)", caution: "var(--caution)", protected: "var(--protected)" };
const BACKUP_LABEL = {
  verified: "已验证备份",
  regenerable: "可再生",
  unverified: "未确认备份",
  required: "运行必需",
  appdata: "应用数据",
  trusted: "放心清理",
};

// 大文件每行显示完整绝对路径：路径长就换行，不截断成「…」
function largePathText(it) {
  return it.displayPath || it.path || it.name || "";
}

// 空间历史给本轮条目打的对比标记（后端计算，基线/首次扫描不带）。
function spaceDiffInfo(it) {
  if (!it) return null;
  if (it.isNew) return { cls: "new", text: "本次新增 · 上次扫描没有它" };
  if (it.sizeDelta > 0) return { cls: "grown", text: `较上次 +${formatSize(it.sizeDelta)}` };
  if (it.sizeDelta < 0) return { cls: "shrunk", text: `较上次 −${formatSize(-it.sizeDelta)}` };
  return null;
}
function spaceDiffRowHTML(it) {
  const d = spaceDiffInfo(it);
  return d ? `<div class="row-diff ${d.cls}">${esc(d.text)}</div>` : "";
}
function spaceDiffChipHTML(it) {
  const d = spaceDiffInfo(it);
  return d ? `<span class="chip diff-${d.cls}">${esc(d.text)}</span>` : "";
}
// 勾选框里的小锁（monochrome SVG，跟随 protected 颜色）
const LOCK_SVG = `<svg viewBox="0 0 16 16" width="9" height="9" fill="currentColor" aria-hidden="true"><path d="M8 1a2.5 2.5 0 0 0-2.5 2.5V5H5a2 2 0 0 0-2 2v6a2 2 0 0 0 2 2h6a2 2 0 0 0 2-2V7a2 2 0 0 0-2-2h-.5V3.5A2.5 2.5 0 0 0 8 1Zm1.5 4h-3V3.5a1.5 1.5 0 1 1 3 0V5Z"/></svg>`;
// 树图的颜色编码按「分组维度」走：按位置看就用位置色，按风险/不分组才用风险色。
// 早期用风险色铺满整屏——一水儿棕红像警报，而且两个大块没有任何区分度，已废弃。
const MAP_HEX = {
  appSupport: "#8B7BFF",      // 支持数据
  containers: "#2FB8D6",      // 沙盒容器
  groupContainers: "#35C48F", // 共享容器
  preferences: "#E5AD4A",     // 偏好设置
  caches: "#FF7E8C",          // 缓存
  launchAgents: "#6F8CFF",    // 开机项
  userAgents: "#6F8CFF",      // 用户启动项
  globalAgents: "#58C4DD",    // 全局启动项
  launchDaemons: "#B78CFF",   // 守护进程
  loginItems: "#E5AD4A",      // 登录项
  logs: "#A98BE0",            // 日志
  safe: "#35D98A",
  caution: "#E5B54A",
  protected: "#FF6B70",
  __others__: "#8A94A6",   // 小分组合并后的中性灰蓝
  __all: "#6F8CFF",
  other: "#6F8CFF",
};

function groupColor(key) {
  return MAP_HEX[key] || MAP_HEX.other;
}

function cellHex(it) {
  if (state.mapGroup === "location") return groupColor(it.location || "other");
  return groupColor(it.risk);
}

// 深色宝石质感：同色雾 + 底部暗角 + 顶部高光，不铺满饱和色。
function tileFill(hex) {
  // 用透明色而不是实色：底下的极光能透上来，方块才是玻璃不是塑料
  return `radial-gradient(140% 110% at 18% -6%, color-mix(in srgb, ${hex} 30%, transparent), transparent 56%),` +
         `radial-gradient(120% 100% at 50% 118%, rgba(0,0,0,.30), transparent 62%),` +
         `linear-gradient(158deg, color-mix(in srgb, ${hex} 70%, transparent), color-mix(in srgb, ${hex} 32%, transparent))`;
}

const CONF_LABEL = { high: "高", medium: "中", low: "低" };
const MODE_ORDER = ["orphan", "junk", "startup", "uninstall", "usage", "large"];
const MODE_TITLES = { home: "主页", orphan: "残留", junk: "缓存", startup: "启动项", uninstall: "卸载", usage: "隐私", large: "大文件" };

function clampUnit(n) {
  n = Number(n) || 0;
  return Math.max(0, Math.min(1, n));
}

// 全局扫描态：单个分区扫描、主页全部重扫、或后台静默扫描都算。
// 扫描期间只禁止操作项，不禁止切换页签查看。
function isScanBusy() {
  return !!(state.scanActive || state.batchActive || state.running || state.scanCanceled);
}

const el = (id) => document.getElementById(id);

const state = {
  mode: "orphan",
  items: [],
  running: false,
  status: "",
  progress: 0,
  scanActive: false,
  scanMode: "",
  scanProgress: 0,
  scanPercent: 0,
  scanStatus: "",
  scanCanceled: false,
  riskFilter: null,
  locFilter: null,
  query: "",
  selection: new Set(),
  // 「建议保留」项只在本次运行内解锁，不持久化；重扫/重启后重新上锁。
  unlocked: new Set(),
  inspecting: null,
  autoInspected: false,
  pending: null,
  whitelist: [],
  trash: null,
  lastBatchId: null,
  spaceHistory: null,    // 空间历史：每次扫描的总量与新增/变化
  historySig: "",        // 扫描完成标记变化时才重新拉取空间历史
  autoSelectedFor: null,
  resAppDefaults: null,
  icons: new Map(),
  iconPending: new Set(),
  // 新增：视图与扫描过程
  view: "list",          // list | map
  mapGroup: "location",  // location | risk | flat
  mapFx: (window.HomeFx && window.HomeFx.getFx()) || "matrix", // radar | feed | orbit | pixel | matrix
  recent: [],            // 扫描过程中新发现的条目
  elapsed: 0,
  flowSig: "",           // 扫描流面板的缓存签名，避免每次轮询重建 DOM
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
               (it.appName || "").toLowerCase().includes(q) ||
               (it.path || "").toLowerCase().includes(q))) return false;
    return true;
  });
}

// 扫描结束时按后端 defaultSelect 的保守规则自动勾选（见 pull 里那段）；
// 但「全选」按钮选的是当前列表里所有「安全」项——保守默认只是省事，
// 不该拦住用户主动点的那一下。需确认 / 建议保留永远不进全选。
function selectAllTargets() {
  return filtered().filter((it) => it.risk === "safe" && !isReadOnly(it));
}

// 搜索/筛选把条目隐藏后，不该继续保留对隐藏条目的勾选，否则点「移到废纸篓」会误删看不见的项目
function pruneSelectionToVisible() {
  if (isUninstall()) return;
  const alive = new Set(filtered().map((it) => it.path));
  for (const p of Array.from(state.selection)) {
    if (!alive.has(p)) state.selection.delete(p);
  }
}

function isJunk() {
  return state.mode === "junk";
}

function isLarge() {
  return state.mode === "large";
}

// 大文件模式细分项：给备份状态一个中文名；summaryOnly 只是汇总说明，不能勾选/删除
function itemStatusLabel(it) {
  if (it && it.needsFda) return "需授权";
  if (it && isLarge() && it.backupState && BACKUP_LABEL[it.backupState]) {
    return BACKUP_LABEL[it.backupState];
  }
  if (isStartup()) {
    if (isLoginItem(it)) {
      return it.risk === "safe" ? "可移除" : (it.risk === "caution" ? "登录项" : "只读");
    }
    return { safe: "可清理", caution: "使用中", protected: "只读" }[it.risk] || "";
  }
  return RISK_LABEL[it.risk] || "";
}
function isReadOnly(it) {
  return !!(it && (it.summaryOnly || it.readOnly));
}

function isOrphan() {
  return state.mode === "orphan";
}

// 大文件扫描范围：全部主目录 / 只用常用目录（下载、影片、文稿、桌面、图片）
const LARGE_QUICK_KEY = "cleargent.largeQuick";
function largeQuick() {
  return localStorage.getItem(LARGE_QUICK_KEY) === "1";
}

function isUninstall() {
  return state.mode === "uninstall";
}

function isUsage() {
  return state.mode === "usage";
}

function isStartup() {
  return state.mode === "startup";
}

function isLoginItem(it) {
  return !!(it && it.itemType === "loginItem");
}

function isHome() {
  return state.mode === "home";
}

// 主页卡片用的相对时间（扫描时间点，不说「有改动」）
function timeAgo(ts) {
  if (!ts) return "";
  const d = Date.now() / 1000 - ts;
  if (d < 60) return "刚刚";
  if (d < 3600) return `${Math.round(d / 60)} 分钟前`;
  if (d < 86400) return `${Math.round(d / 3600)} 小时前`;
  if (d < 86400 * 7) return `${Math.round(d / 86400)} 天前`;
  return formatDate(ts);
}

function riskLabel(key) {
  if (isUninstall()) {
    return { safe: "可卸载", caution: "运行中", protected: "系统应用" }[key] || key;
  }
  if (isStartup()) {
    return { safe: "可清理", caution: "使用中", protected: "全局只读" }[key] || key;
  }
  return RISK_FULL[key];
}

function riskFull(key, it) {
  if (it && it.needsFda) return "需完全磁盘访问权限";
  if (isStartup()) {
    if (isLoginItem(it)) {
      if (key === "safe") return "失效 · 可移除";
      if (key === "caution") return "登录项 · 需确认";
    }
    if (key === "safe") {
      const kind = (it && it.kind) || "";
      if (kind.includes("停用")) return "已停用 · 可清理";
      if (kind.includes("备份")) return "备份文件 · 可清理";
      return "失效 · 可清理";
    }
    return {
      caution: "仍在使用 · 需确认",
      protected: "全局只读 · 仅展示",
    }[key] || key;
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

let filtersSig = "";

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

  // 一条极细的分布条，让风险构成在数字之前先被看见
  let bar = el("risk-bar");
  if (!bar) {
    bar = document.createElement("div");
    bar.id = "risk-bar";
    bar.className = "risk-bar";
    el("risk-filters").before(bar);
  }
  const denom = Math.max(1, state.items.length);
  const barHTML = risks.slice(1).filter((r) => r.count > 0).map((r) =>
    `<i style="width:${(r.count / denom * 100).toFixed(2)}%;background:${r.color}"></i>`
  ).join("");

  const riskHTML = risks.map((r) => `
    <div class="filter ${state.riskFilter === r.key ? "on" : ""}" data-risk="${r.key ?? ""}"
         style="--fc:${r.key ? RISK_COLOR[r.key] : "var(--accent)"}">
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

  const locHTML = [
    `<div class="filter ${state.locFilter === null ? "on" : ""}" data-loc="" style="--fc:var(--accent)">
       <span class="label">全部位置</span><span class="count">${state.items.length}</span>
     </div>`,
    ...entries.map(([key, v]) => `
      <div class="filter ${state.locFilter === key ? "on" : ""}" data-loc="${key}"
           style="--fc:${MAP_HEX[key] || MAP_HEX.other}">
        <span class="dot" style="background:${MAP_HEX[key] || MAP_HEX.other}"></span>
        <span class="label">${esc(v.short)}</span><span class="count">${v.count}</span>
      </div>`),
  ].join("");

  // 内容没变就不重建筛选条（扫描轮询每 0.6 秒一次，没必要反复 innerHTML）
  const sig = [state.riskFilter, state.locFilter, isUninstall(), barHTML, riskHTML, locHTML].join("\u0001");
  if (sig === filtersSig) return;
  filtersSig = sig;

  bar.innerHTML = barHTML;
  el("risk-filters").innerHTML = riskHTML;
  el("loc-filters").innerHTML = locHTML;

  el("risk-filters").querySelectorAll(".filter").forEach((n) => {
    n.onclick = () => {
      state.riskFilter = n.dataset.risk || null;
      pruneSelectionToVisible();
      render();
    };
  });
  el("loc-filters").querySelectorAll(".filter").forEach((n) => {
    n.onclick = () => {
      state.locFilter = n.dataset.loc || null;
      pruneSelectionToVisible();
      render();
    };
  });
}

// 列表增量渲染：按 path 复用每一行的 DOM 节点，只重建内容真的变了的行。
// 扫描中每 0.6 秒轮询一次——以前每次整块 innerHTML 会把上百行全部重建、重放入场动画。
const listRowCache = new Map(); // path → { html, node }

function makeRowNode(html) {
  const tpl = document.createElement("template");
  tpl.innerHTML = html.trim();
  return tpl.content.firstElementChild;
}

function bindRowClick(row) {
  row.onclick = (e) => {
    const path = row.dataset.path;
    // 锁图标是勾选框内的 SVG 子节点，不能只判断 e.target 自身的 dataset
    const checkEl = e.target.closest ? e.target.closest("[data-check]") : null;
    if (checkEl) {
      toggleSelect(checkEl.dataset.check || path);
      return;
    }
    state.inspecting = state.inspecting === path ? null : path;
    render();
  };
}

function uninstallRowHTML(it) {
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
        ${spaceDiffRowHTML(it)}
      </div>
      <div class="row-size">${(it.sizeApprox ? "≥ " : "") + formatSize(it.totalBytes)}</div>
      <div class="badge ${it.risk}">${it.risk === "protected" ? "系统" : (it.running ? "运行中" : "可卸载")}</div>
    </div>`;
}

function itemRowHTML(it) {
  const checked = state.selection.has(it.path);
  const readOnly = isReadOnly(it);
  const locked = isLocked(it);
  const unlockedProtected = it.risk === "protected" && !locked && !readOnly;
  const sel = state.inspecting === it.path;
  const sub = [it.kind];
  if (isStartup() && it.locationShort && it.locationShort !== it.kind) sub.push(it.locationShort);
  if (it.appName && it.appName !== it.name) sub.push(it.appName);
  if (it.mtime) sub.push(`${formatDate(it.mtime)} ${daysAgoText(it.mtime)}`);
  if (it.running) sub.push("运行中");
  const sizeText = isLoginItem(it) ? "登录项" : ((it.sizeApprox ? "≥ " : "") + formatSize(it.sizeBytes));
  const checkHTML = readOnly
    ? `<div class="check locked readonly" title="汇总说明项，只用于展示，不能直接删除">${LOCK_SVG}</div>`
    : `<div class="check ${checked ? "on" : ""} ${locked ? "locked lockable" : ""} ${unlockedProtected ? "unlocked-protected" : ""}"
           data-check="${esc(it.path)}"
           title="${readOnly ? (it.readOnly && !it.summaryOnly ? "系统/全局项，只读展示，不能直接删除" : "汇总说明项，只用于展示，不能直接删除") : (locked ? "建议保留项，点击解锁后可选择" : "")}">${locked ? LOCK_SVG : ""}</div>`;
  return `
    <div class="row ${sel ? "sel" : ""} ${readOnly ? "readonly" : ""} ${isLarge() ? "full-path" : ""}" data-path="${esc(it.path)}">
      ${checkHTML}
      <div class="row-main">
        <div class="row-name">${esc(isLarge() ? largePathText(it) : it.name)}</div>
        ${spaceDiffRowHTML(it)}
      </div>
      <div class="row-size">${sizeText}</div>
      <div class="badge ${it.risk} ${isLarge() ? "wide" : ""}">${esc(itemStatusLabel(it))}</div>
    </div>`;
}

function renderList() {
  const rows = filtered();
  const list = el("list");
  const empty = el("empty");

  const clearRows = () => {
    for (const rec of listRowCache.values()) rec.node.remove();
    listRowCache.clear();
    if (list.firstChild) list.textContent = "";
  };

  if (!state.items.length) {
    list.style.display = "none";
    empty.style.display = "flex";
    clearRows();
    el("empty-t1").textContent = state.running
      ? "正在扫描…"
      : (isUninstall() ? "还没有扫描过应用"
        : (isUsage() ? "没有发现隐私痕迹"
          : (isLarge() ? "没有发现大文件"
            : (isStartup() ? "没有发现启动项或登录项"
              : (isJunk() ? "没有发现可清理缓存" : "没有发现残留")))));
    el("empty-t2").textContent = state.running
      ? "首次扫描需要一些时间，正在计算目录体积"
      : (isUninstall()
        ? "点右上角「重新扫描」，列出已安装应用和它们的关联文件"
        : (isUsage()
          ? "浏览历史、终端历史都已经很干净；用一阵子后再扫一次"
          : (isLarge()
            ? "主目录里没有 ≥ 200MB 的文件，也没有 ≥ 400MB 的目录汇总；也可以重新扫描一次"
            : (isStartup()
              ? "用户与全局的 LaunchAgents / LaunchDaemons 里没有可展示项；可以重新扫描一次"
              : (isJunk()
                ? "缓存可能都很新，或者没有已安装应用的缓存；可以稍后重新扫描"
                : "系统很干净，或者可以重新扫描一次")))));
    return;
  }

  if (!rows.length) {
    list.style.display = "none";
    empty.style.display = "flex";
    clearRows();
    if (state.query.trim()) {
      el("empty-t1").textContent = `没有找到「${state.query.trim()}」`;
      el("empty-t2").textContent =
        "只搜索当前页已扫出的结果：可以换个关键词，或点「重新扫描」/ 换一页找找";
    } else {
      el("empty-t1").textContent = "当前筛选条件下没有结果";
      el("empty-t2").textContent = "试试切换左侧的筛选";
    }
    return;
  }

  list.style.display = "block";
  empty.style.display = "none";

  const un = isUninstall();
  const wanted = [];
  const seen = new Set();
  for (const it of rows) {
    const html = un ? uninstallRowHTML(it) : itemRowHTML(it);
    let rec = listRowCache.get(it.path);
    if (!rec) {
      const node = makeRowNode(html);
      bindRowClick(node);
      rec = { html, node };
      listRowCache.set(it.path, rec);
    } else if (rec.html !== html) {
      const node = makeRowNode(html);
      bindRowClick(node);
      rec.node.replaceWith(node);
      rec.node = node;
      rec.html = html;
    }
    wanted.push(rec.node);
    seen.add(it.path);
  }
  // 已经不在当前筛选结果里的行直接移除
  for (const [path, rec] of Array.from(listRowCache)) {
    if (!seen.has(path)) { rec.node.remove(); listRowCache.delete(path); }
  }
  // 顺序对齐：只在位置不对时移动节点，已有节点不重建
  for (let i = 0; i < wanted.length; i++) {
    const cur = list.children[i];
    if (cur !== wanted[i]) list.insertBefore(wanted[i], cur || null);
  }
  while (list.children.length > wanted.length) list.lastElementChild.remove();

  if (un) loadIcons(rows.map((it) => it.path));
}

/* ---------------- 扫描过程：流动感 ---------------- */

// 扫描时不再只有一条进度条：当前在扫哪里、已经发现多少、刚流进来的是什么，一起显示。
// 轮询间隔 0.6s，如果每次都重建 DOM，条目会一直重播入场动画，所以外壳只建一次，
// 之后只更新文字；只有「最近条目」真的变了才重建这一段。
function renderScanFlow() {
  const box = el("scanflow");
  if (!state.running) {
    box.classList.remove("on");
    if (box.innerHTML) box.innerHTML = "";
    state.flowSig = "";
    return;
  }

  box.classList.add("on");
  const found = state.items.length;
  const bytes = state.items.reduce((s, i) => s + displaySize(i), 0);
  const pct = Math.round((state.progress || 0) * 100);
  const status = state.status || "正在扫描…";
  const elapsed = state.elapsed ? `${Math.round(state.elapsed)}s` : "";

  if (!box.querySelector(".sf-head")) {
    box.innerHTML = `
      <div class="sf-head">
        <span class="sf-pulse"></span>
        <span class="sf-status"></span>
        <span class="sf-count"></span>
      </div>
      <div class="sf-bar"><i></i></div>
      <div class="sf-feed"></div>`;
  }

  box.querySelector(".sf-status").textContent = status;
  box.querySelector(".sf-count").textContent = found
    ? `已发现 ${found} 项 · ${formatSize(bytes)}${elapsed ? " · " + elapsed : ""}`
    : (elapsed ? `已用时 ${elapsed}` : "");

  const bar = box.querySelector(".sf-bar");
  // 进度还停在 0 时用不确定态的光带，避免看起来像卡住
  if (pct <= 0) {
    bar.classList.add("indet");
  } else {
    bar.classList.remove("indet");
    bar.querySelector("i").style.width = `${pct}%`;
  }

  const recent = state.recent || [];
  const sig = recent.map((r) => r.path).join("|");
  if (sig !== state.flowSig) {
    state.flowSig = sig;
    const feed = box.querySelector(".sf-feed");
    if (!recent.length) {
      feed.innerHTML = `<span class="sf-idle">正在读取目录，发现的条目会陆续出现在这里</span>`;
    } else {
      feed.innerHTML = recent.map((r) => `
        <span class="sf-chip">
          <i class="dot" style="background:${RISK_COLOR[r.risk] || RISK_COLOR.safe}"></i>
          <b>${esc(r.name || "未命名")}</b>
          <span class="sz">${formatSize(r.sizeBytes)}</span>
        </span>`).join("");
    }
  }
}

/* ---------------- 占用分布：树图 ---------------- */

// squarified treemap：让每个方块尽量接近正方形，面积正比于体积。
// 算法本身与视图无关，分组（位置/风险）只是先切一层容器再递归一次。
function worstRatio(row, area, short) {
  if (!area || !short) return Infinity;
  const t = area / short;
  let worst = 0;
  for (const cell of row) {
    const len = cell.a / t;
    if (len <= 0) return Infinity;
    const r = Math.max(t / len, len / t);
    if (r > worst) worst = r;
  }
  return worst;
}

// items: [{v}] 已按 v 降序；返回 [{it, x, y, w, h}]，坐标相对传入矩形
function squarify(items, x0, y0, W, H) {
  const total = items.reduce((s, i) => s + i.v, 0) || 1;
  const scale = (W * H) / total;
  let rest = items.map((it) => ({ it, a: it.v * scale }));
  const out = [];
  let x = 0, y = 0, w = W, h = H;

  while (rest.length) {
    const short = Math.min(w, h);
    let row = [], rowArea = 0, best = Infinity;
    for (let k = 0; k < rest.length; k++) {
      const testArea = rowArea + rest[k].a;
      const testRow = row.concat([rest[k]]);
      const ratio = worstRatio(testRow, testArea, short);
      if (ratio <= best) { best = ratio; row = testRow; rowArea = testArea; }
      else break;
    }
    rest = rest.slice(row.length);

    if (w >= h) {
      const t = rowArea / h;
      let cy = y;
      for (const cell of row) {
        const ih = cell.a / t;
        out.push({ it: cell.it, x: x0 + x, y: y0 + cy, w: t, h: ih });
        cy += ih;
      }
      x += t; w -= t;
    } else {
      const t = rowArea / w;
      let cx = x;
      for (const cell of row) {
        const iw = cell.a / t;
        out.push({ it: cell.it, x: x0 + cx, y: y0 + y, w: iw, h: t });
        cx += iw;
      }
      y += t; h -= t;
    }
  }
  return out;
}

const GROUP_HEAD = 15;   // 分组标题条高度
const MAP_GAP = 4;       // 组与组之间的间隙

let mapCells = new Map();   // path -> element，跨次渲染复用，切换分组时才有连续变形
let mapTip = null;
let mapResize = null;

function mapGroupKey(it) {
  if (state.mapGroup === "risk") return it.risk;
  if (state.mapGroup === "flat") return "__all";
  return it.location || "other";
}

function mapGroupLabel(key) {
  if (key === "__all") return "全部";
  if (key === "__others__") return "其他位置";
  if (state.mapGroup === "risk") return riskLabel(key);
  const sample = state.items.find((i) => (i.location || "other") === key);
  return sample ? (sample.locationShort || key) : key;
}

function renderMap() {
  const box = el("map");
  if (state.view !== "map") return;

  const items = filtered();
  const total = items.reduce((s, i) => s + Math.max(displaySize(i), 0), 0);
  if (!items.length || total <= 0) {
    if (window.DistFx) window.DistFx.deactivate(box);
    box.innerHTML = `<div class="map-empty">${
      state.running ? "扫描中，分布图会在结果出来后显示" : "当前没有可显示的条目"
    }</div>`;
    mapCells = new Map();
    return;
  }

  const floor = total * 0.002;
  const entries = items.map((it) => ({ it, v: Math.max(displaySize(it), floor) }));

  const groups = new Map();
  for (const e of entries) {
    const key = mapGroupKey(e.it);
    if (!groups.has(key)) groups.set(key, { key, v: 0, list: [] });
    const g = groups.get(key);
    g.v += e.v;
    g.list.push(e);
  }
  const allGroups = Array.from(groups.values()).sort((a, b) => b.v - a.v);

  // 小分组并成「其他位置」，否则会在边上形成一排彩色细条
  let gList = allGroups;
  if (allGroups.length > 3) {
    const keep = allGroups.filter((g) => g.v >= total * 0.035);
    const tiny = allGroups.filter((g) => g.v < total * 0.035);
    if (keep.length >= 2 && tiny.length) {
      gList = keep.concat([{
        key: "__others__",
        v: tiny.reduce((s, g) => s + g.v, 0),
        list: tiny.reduce((a, g) => a.concat(g.list), []),
      }]).sort((a, b) => b.v - a.v);
    }
  }

  // 组内小项也归堆，悬停看成员名
  for (const g of gList) {
    g.list.sort((a, b) => b.v - a.v);
    const small = g.list.filter((e, i) => i > 0 && e.v < total * 0.012);
    if (small.length < 2) continue;
    const keep = g.list.filter((e) => !small.includes(e));
    const sum = small.reduce((s, e) => s + e.v, 0);
    keep.push({
      it: {
        path: `__grouped__:${state.mapGroup}:${g.key}`,
        name: `其他 ${small.length} 项`,
        kind: "小体积条目",
        risk: state.mapGroup === "risk" ? g.key : (small[0].it.risk || "safe"),
        location: g.key,
        locationShort: mapGroupLabel(g.key),
        sizeBytes: sum,
        totalBytes: sum,
        mtime: 0,
        grouped: true,
        members: small.map((e) => e.it),
      },
      v: sum,
    });
    g.list = keep.sort((a, b) => b.v - a.v);
  }

  // 图例跟分组走
  const legend = document.querySelector("#map-head .map-legend");
  if (legend) {
    legend.innerHTML = gList.slice(0, 8).map((g) => {
      const c = groupColor(g.key);
      return `<span><i class="dot" style="background:${c};box-shadow:0 0 7px ${c}99"></i>${
        esc(mapGroupLabel(g.key))}</span>`;
    }).join("");
  }

  // 方格布局：面积不再精确正比于体积，改用尺寸档位表达量级（3×2 / 2×2 / 2×1 / 1×1）。
  // 前两档在 12 列 × 132px 行高下接近正方形，观感比铺满的矩形分割整齐得多。
  const display = [];
  for (const g of gList) {
    for (const e of g.list) display.push({ it: e.it, v: e.v, group: g.key });
  }
  display.sort((a, b) => b.v - a.v);

  if (state.mapFx !== "pixel" && window.DistFx) {
    mapCells = new Map();
    const itemByPath = new Map(display.map((d) => [d.it.path, d.it]));
    window.DistFx.render(box, {
      fx: state.mapFx,
      total,
      display,
      groups: gList.map((g) => ({
        ...g,
        label: mapGroupLabel(g.key),
        color: groupColor(g.key),
      })),
      groupBy: state.mapGroup,
      groupByLabel: state.mapGroup === "risk" ? "按风险" : (state.mapGroup === "flat" ? "不分组" : "按位置"),
      scanning: !!state.running || !!state.batchActive,
      selected: state.selection,
      unlocked: state.unlocked,
      formatSize,
      riskLabel,
      groupLabel: mapGroupLabel,
      groupColor,
      groupKey: mapGroupKey,
      itemColor: (it) => cellHex(it),
      isLocked,
      getItem: (path) => itemByPath.get(path) || state.items.find((i) => i.path === path),
      actions: {
        onActivate: activateMapItem,
        onGroup: filterMapGroup,
        onTipShow: showMapTip,
        onTipMove: moveMapTip,
        onTipHide: hideMapTip,
      },
    });
    return;
  }

  if (window.DistFx) window.DistFx.deactivate(box);
  const frag = document.createDocumentFragment();
  const live = new Set();

  display.forEach((d, rank) => {
    const it = d.it;
    let node = mapCells.get(it.path);

    if (!node) {
      node = document.createElement("div");
      node.dataset.path = it.path;
      node.onclick = (e) => {
        if (it.grouped) return;
        if ((e.metaKey || e.ctrlKey) && !isUninstall()) toggleSelect(it.path);
        else {
          state.inspecting = state.inspecting === it.path ? null : it.path;
          render();
        }
      };
      node.onmouseenter = (e) => showMapTip(it, e);
      node.onmousemove = (e) => moveMapTip(e);
      node.onmouseleave = hideMapTip;
    }

    const span = rank === 0 || rank === 1 ? "g3x2"
      : rank < 4 ? "g2x2"
      : rank < 7 ? "g2x1" : "g1x1";
    const big = span === "g3x2";
    const mid = span === "g2x2";
    const hex = cellHex(it);

    node.className = `tm-cell ${span} ${it.risk}` +
      (isLocked(it) && !it.grouped ? " locked" : "") +
      (it.grouped ? " grouped" : "") +
      (state.selection.has(it.path) ? " sel" : "");
    node.style.background = tileFill(hex);
    node.style.setProperty("--tc", hex);

    const pct = total > 0 ? Math.round((d.v / total) * 100) : 0;
    const showName = big || mid || span === "g2x1";
    const showGroup = showName;
    node.innerHTML =
      (showGroup ? `<span class="tm-gchip" style="color:${hex}">${esc(mapGroupLabel(d.group))}</span>` : "") +
      (showName ? `<span class="tm-name">${esc(it.name)}</span>` : "") +
      `<span class="tm-size">${formatSize(d.v)}</span>` +
      (big && it.kind ? `<span class="tm-kind">${esc(it.kind)}</span>` : "") +
      (big ? `<span class="tm-pct">${pct < 1 ? "<1" : pct}%</span>` : "") +
      (!it.grouped && state.mapGroup === "location"
        ? `<i class="tm-risk" style="background:${MAP_HEX[it.risk]};box-shadow:0 0 7px ${MAP_HEX[it.risk]}"></i>`
        : "");

    frag.appendChild(node);
    live.add(it.path);
    mapCells.set(it.path, node);
  });

  for (const [path, node] of mapCells) {
    if (!live.has(path)) {
      if (node.parentNode) node.parentNode.removeChild(node);
      mapCells.delete(path);
    }
  }

  box.innerHTML = "";
  box.appendChild(frag);
}

function showMapTip(it, e) {
  if (!mapTip) {
    mapTip = document.createElement("div");
    mapTip.className = "tm-tip";
    document.body.appendChild(mapTip);
  }
  const locked = isLocked(it);
  const unlockedProtected = it.risk === "protected" && !locked;
  // 归堆块不是真实条目：把里面的成员名列出来，而不是给一个假路径
  const body = it.grouped
    ? `<div style="margin-top:4px;line-height:1.6">${
        (it.members || []).slice(0, 6).map((m) => esc(m.name)).join("<br>")
      }${(it.members || []).length > 6
        ? `<br>等共 ${it.members.length} 项` : ""}</div>`
    : `<div class="p">${esc(it.path)}</div>
       <div style="margin-top:3px">${esc(it.kind || "")}${
         it.sizeApprox ? " · 体积为估算" : ""
       }${locked ? " · 已锁定，点开可解锁" : (unlockedProtected ? " · 本次已解锁" : "")}</div>`;
  const foot = it.grouped
    ? `<div style="margin-top:5px;color:var(--text-3);font-size:10px">小项合并显示，单独一项请到列表视图查看</div>`
    : `<div style="margin-top:4px;color:var(--text-3);font-size:10px">
         ${isUninstall() ? "点击查看关联文件" : "点击查看说明 · ⌘ 点击勾选"}</div>`;
  mapTip.innerHTML = `
    <b>${esc(it.name)}</b>
    ${body}
    ${it.grouped ? "" : `<span class="r" style="color:${RISK_COLOR[it.risk]};
      background:color-mix(in srgb, ${RISK_COLOR[it.risk]} 15%, transparent)">
      ${riskFull(it.risk, it) || ""} · ${formatSize(displaySize(it))}</span>`}
    ${foot}`;
  mapTip.classList.add("on");
  moveMapTip(e);
}

function moveMapTip(e) {
  if (!mapTip) return;
  const pad = 14;
  const r = mapTip.getBoundingClientRect();
  let x = e.clientX + pad;
  let y = e.clientY + pad;
  if (x + r.width > window.innerWidth - 8) x = e.clientX - r.width - pad;
  if (y + r.height > window.innerHeight - 8) y = e.clientY - r.height - pad;
  mapTip.style.left = `${Math.max(8, x)}px`;
  mapTip.style.top = `${Math.max(8, y)}px`;
}

function hideMapTip() {
  if (mapTip) mapTip.classList.remove("on");
}

function renderDetail() {
  const box = el("detail");
  const it = state.items.find((i) => i.path === state.inspecting);
  if (!it) {
    box.classList.remove("on");
    box.classList.remove("tall");
    box.innerHTML = "";
    box._lastHtml = null;
    return;
  }

  if (isUninstall()) {
    renderUninstallDetail(it);
    return;
  }
  box.classList.remove("tall");

  box.classList.add("on");
  const protectedItem = it.risk === "protected";
  const readOnly = isReadOnly(it);
  const locked = isLocked(it);
  const unlockedProtected = protectedItem && !locked && !readOnly;
  const confWarn = it.confidence === "low" && !isJunk();
  const sizeText = (it.sizeApprox ? "≥ " : "") + formatSize(it.sizeBytes);
  const trusted = isLarge() && it.backupState === "trusted";

  const html = `
    <div class="detail-head">
      <span class="chip" style="color:${RISK_COLOR[it.risk]};
        background:color-mix(in srgb, ${RISK_COLOR[it.risk]} 13%, transparent)">${trusted ? "放心清理" : riskFull(it.risk, it)}</span>
      <span class="detail-name ${isLarge() ? "full-path" : ""}">${esc(isLarge() ? largePathText(it) : it.name)}</span>
      <span class="chip">${esc(it.kind)}</span>
      ${spaceDiffChipHTML(it)}
      ${isLarge() && it.backupState && !trusted ? `<span class="chip" style="color:${RISK_COLOR[it.risk]}">${esc(BACKUP_LABEL[it.backupState] || "")}</span>` : ""}
      ${it.running ? '<span class="chip warn">运行中</span>' : ""}
      ${it.ageDays !== undefined && it.ageDays < 30 ? '<span class="chip">30 天内改动</span>' : ""}
      ${confWarn ? '<span class="chip warn">归属不确定</span>' : ""}
      <span class="detail-meta">${isLoginItem(it) ? "系统「登录时打开」登记" : `${sizeText} · ${formatDate(it.mtime)} ${daysAgoText(it.mtime)}`}${isJunk() ? "" : ` · 置信度 ${CONF_LABEL[it.confidence] || "—"}`}</span>
    </div>

    <div class="blocks">
      <div class="block">
        <div class="k">这是什么</div>
        <div class="v">${esc(it.whatItIs)}</div>
      </div>
      <div class="block">
        <div class="k">${isJunk() ? "删了会怎样" : (isUsage() ? "清理后会怎样" : (isStartup() ? "处理建议" : "为什么留在这里"))}</div>
        <div class="v">${esc(it.whyLeft)}</div>
      </div>
      ${it.evidence && it.evidence.length ? `
      <div class="block full">
        <div class="k">${isStartup() ? "配置与状态" : "目录内容"}</div>
        <div class="v mono">${esc(it.evidence.join("   ·   "))}</div>
      </div>` : ""}
      ${isLarge() && (it.backupSummary || (it.backupEvidence && it.backupEvidence.length)) ? `
      <div class="block full backup-block ${trusted ? "trusted" : ""}">
        <div class="k">${trusted ? "为什么可以放心清理" : "备份核验"}</div>
        <div class="v">
          ${it.backupSummary ? `<div class="bk-sum">${esc(it.backupSummary)}</div>` : ""}
          ${(it.backupEvidence && it.backupEvidence.length) ? `<ul class="bk-list">${
            it.backupEvidence.map((x) => `<li>${esc(x)}</li>`).join("")
          }</ul>` : ""}
        </div>
      </div>` : ""}
      <div class="block full">
        <div class="k">路径</div>
        <div class="v mono">${esc(isLoginItem(it) ? (it.revealPath || "登录时打开登记（应用文件已不存在）") : (it.revealPath || it.path))}</div>
      </div>
    </div>

    <div class="detail-actions">
      ${(!isLoginItem(it) || it.revealPath) ? '<button id="reveal-btn">在 Finder 中显示</button>' : ''}
      ${isJunk() ? '<button class="ghost" id="whitelist-one">加入白名单</button>' : ""}
      ${readOnly ? `
        <span class="hint">${it.readOnly && !it.summaryOnly ? "系统/全局项由管理员拥有，ClearGent 只读展示、不会删除；可在系统设置中管理" : "这是汇总说明项，不能直接删除；请选择对应的可清理子项"}</span>
      ` : locked ? `
        <button class="danger" id="unlock-one">解锁后可删除</button>
        <span class="hint">默认锁定：${esc(it.kind || "建议保留")}；解锁并确认风险后可移到废纸篓</span>
      ` : `
        <button class="danger" id="trash-one">${isLoginItem(it) ? "移出登录时打开" : "移到废纸篓"}</button>
        ${unlockedProtected ? `
          <button class="ghost" id="relock-one">恢复锁定</button>
          <span class="hint unlocked-hint">已解锁：删除进入废纸篓可恢复，存档类数据建议先备份</span>
        ` : ""}
      `}
      <div class="spacer"></div>
      <button class="ghost" id="close-detail">收起</button>
    </div>`;

  // 详情内容没变就不重建（轮询时不重置面板内滚动条，也不重绑事件）
  if (box._lastHtml === html) {
    markDetailScroll();
    return;
  }
  box._lastHtml = html;
  box.innerHTML = html;

  const revealBtn = el("reveal-btn");
  if (revealBtn) revealBtn.onclick = () => reveal(it.revealPath || it.path);
  el("close-detail").onclick = () => { state.inspecting = null; render(); };
  const white = el("whitelist-one");
  if (white) white.onclick = () => addWhitelist(it.path);
  const unlockBtn = el("unlock-one");
  if (unlockBtn) {
    unlockBtn.onclick = async () => { await requestUnlock([it.path]); };
  }
  const relockBtn = el("relock-one");
  if (relockBtn) {
    relockBtn.onclick = () => {
      state.unlocked.delete(it.path);
      state.selection.delete(it.path);
      render();
    };
  }
  const one = el("trash-one");
  if (one && !locked) {
    one.onclick = () => trashPaths([it.path]);
  }
  markDetailScroll();
}

// 内容比卡片高时，底部加一层渐隐——否则最后一行会被硬切一半，看着像没做完
function markDetailScroll() {
  const box = el("detail");
  box.classList.toggle("scroll", box.scrollHeight - box.clientHeight > 2);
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

  const html = `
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

  if (box._lastHtml === html) {
    loadIcons([app.path]);
    markDetailScroll();
    return;
  }
  box._lastHtml = html;
  box.innerHTML = html;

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

  markDetailScroll();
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

/* 苹果菜单「最近使用的项目」：苹果自己那套列表不在文件里，用原生接口清 */
function renderRecentCard() {
  const card = el("recent-card");
  if (!card) return;
  if (!isUsage()) { card.hidden = true; return; }
  card.hidden = false;
  el("recent-sub").textContent = "应用 / 文稿 / 服务器";
  el("clear-recent").disabled = false;
}

function renderFooter() {
  if (isHome()) {
    el("select-all").style.display = "none";
    el("undo-last").style.display = "none";
    el("export-btn").style.display = "none";
    el("sel-info").textContent = "";
    el("trash-btn").style.display = "none";
    return;
  }
  const total = state.items.filter((i) => state.selection.has(i.path));
  const size = total.reduce((s, i) => s + i.sizeBytes, 0);
  const btn = el("trash-btn");

  el("undo-last").style.display = state.lastBatchId ? "" : "none";
  el("export-btn").style.display = state.items.length ? "" : "none";

  if (isUninstall()) {
    el("select-all").style.display = "none";
    btn.style.display = "none";
    el("sel-info").textContent = "";
    return;
  }

  if (isLarge()) {
    // 大文件只允许一键全选「可安全清理 / 放心清理」项；需确认与建议保留仍要逐项勾选
    const all = selectAllTargets();
    const allSelected = all.length > 0 && all.every((i) => state.selection.has(i.path));
    el("select-all").style.display = "";
    el("select-all").textContent = allSelected
      ? "取消全选"
      : (all.length ? `全选可清理项（${all.length}）` : "全选可清理项");
    el("select-all").disabled = all.length === 0;
    btn.style.display = total.length ? "" : "none";
    btn.disabled = total.length === 0;
    el("sel-info").textContent = total.length
      ? `已选 ${total.length} 项 · ${formatSize(size)}`
      : "按体积从大到小排列 · 勾选后才可删除";
    return;
  }
  el("select-all").style.display = "";
  btn.style.display = "";

  if (total.length) {
    const loginOnly = total.every(isLoginItem);
    el("sel-info").textContent = loginOnly
      ? `已选 ${total.length} 项登录项`
      : (size ? `已选 ${total.length} 项 · ${formatSize(size)}` : `已选 ${total.length} 项`);
    btn.disabled = false;
    btn.textContent = loginOnly ? "移出登录项" : "移到废纸篓";
  } else {
    el("sel-info").textContent = "";
    btn.disabled = true;
    btn.textContent = "移到废纸篓";
  }

  const all = selectAllTargets();
  const allSelected = all.length > 0 && all.every((i) => state.selection.has(i.path));
  // 四种模式语义一致：只圈「安全」项，所以文案也统一，不再叫「可清理项」
  el("select-all").textContent = allSelected
    ? "取消全选"
    : (all.length ? `全选安全项（${all.length}）` : "全选安全项");
  el("select-all").disabled = all.length === 0;
}

function renderHeader() {
  const batchScanning = !!state.batchActive;
  const scanBusy = isScanBusy();
  const scanningOther = scanBusy && state.scanActive && state.scanMode && state.scanMode !== state.mode && !isHome();
  let statusText = state.status || (batchScanning ? "正在依次扫描六个分区…" : "准备就绪");
  if (state.scanCanceled) {
    statusText = "正在中断扫描…";
  } else if (scanningOther) {
    const title = MODE_TITLES[state.scanMode] || "分区";
    const pct = Math.round(clampUnit(state.scanProgress) * 100);
    const detail = state.scanStatus ? state.scanStatus.replace(/…$/, "") + " · " : "";
    statusText = `正在扫描「${title}」· ${detail}${pct}%`;
  }
  el("status").textContent = statusText;
  el("status").classList.toggle("is-batch-scanning", scanBusy);
  document.body.classList.toggle("is-batch-scanning", scanBusy);
  document.body.classList.toggle("scan-busy", scanBusy);

  // 主页没有列表/分布、没有筛选，顶栏相关控件一律收起
  const hideChrome = isHome();
  el("view-tabs").style.display = hideChrome ? "none" : "";
  el("search").style.display = hideChrome ? "none" : "";
  el("scope").hidden = hideChrome || !isLarge();
  el("rescan").style.display = hideChrome ? "none" : "";
  el("rescan").disabled = scanBusy;
  el("scope").disabled = scanBusy;

  const stopBtn = el("stop-scan");
  if (stopBtn) {
    stopBtn.hidden = !scanBusy;
    stopBtn.disabled = !!state.scanCanceled;
    stopBtn.textContent = state.scanCanceled ? "正在中断…" : "中断扫描";
  }

  const activeCard = (state.cards || []).find((c) => c && c.running);
  const activeMode = (scanBusy && state.scanMode) || activeCard?.mode || (state.running ? state.mode : null);
  const tabs = el("mode-tabs");
  tabs.classList.remove("is-locked");
  document.querySelectorAll("#mode-tabs button").forEach((b) => {
    const activeScan = !!activeMode && b.dataset.mode === activeMode;
    b.classList.remove("is-locked");
    b.classList.toggle("scan-active", activeScan);
    b.removeAttribute("aria-disabled");
    b.disabled = false;
    b.title = activeScan ? "正在扫描这个分区，可随时点进来查看进度" : "";
  });

  const bar = el("progress");
  bar.classList.toggle("on", scanBusy);
  bar.classList.toggle("is-batch", batchScanning);
  const pct = scanBusy
    ? clampUnit(typeof state.scanPercent === "number" ? state.scanPercent
        : (activeCard ? (MODE_ORDER.indexOf(activeCard.mode) + clampUnit(activeCard.progress)) / MODE_ORDER.length
                      : state.progress))
    : 0;
  bar.querySelector("i").style.width = `${scanBusy ? Math.max(6, Math.round(pct * 100)) : 0}%`;

  const totalSize = state.items.reduce((s, i) => s + displaySize(i), 0);
  // 摘要做成「小标签 + 大数字」的统计块，而不是一行等字号文字
  const summaryHTML = state.items.length
    ? `<span class="sum-n">${state.items.length} <em>${
        isUninstall() ? "个应用" : "项"}</em></span>
       <span class="sum-sep"></span>
       <span class="sum-size">${formatSize(totalSize)}</span>`
    : "";
  const sumEl = el("summary");
  if (sumEl._html !== summaryHTML) {
    sumEl._html = summaryHTML;
    sumEl.innerHTML = summaryHTML;
  }
}

/* 废纸篓事件提示条：由原生在检测到 App 被删除后推送 */
let bannerAutoTimer = null;
let bannerAutoKey = "";

function clearBannerAutoDismiss() {
  if (bannerAutoTimer) {
    clearTimeout(bannerAutoTimer);
    bannerAutoTimer = null;
  }
  bannerAutoKey = "";
}

function renderBanner() {
  const box = el("banner");
  const p = state.pending;

  if (!p || isJunk() || isUninstall() || isUsage() || isStartup()) {
    clearBannerAutoDismiss();
    box.classList.remove("on");
    box.innerHTML = "";
    return;
  }

  box.classList.add("on");
  // 自动收尾：原生在后台已经把它的残留扫好了，这里直接把结果摆出来
  const lo = p.leftovers || null;
  let note = "正在检查它的残留…";
  let label = "清理它的残留";
  let none = false;
  if (lo && lo.ready) {
    if (lo.count) {
      note = `发现 ${lo.count} 项残留 · ${formatSize(lo.bytes)}，已勾好 ${lo.selectable} 项`;
      label = lo.selectable
        ? `清理残留（${formatSize(lo.safeBytes)}）`
        : "查看残留";
    } else {
      note = "没有发现它的残留";
      label = "没有残留";
      none = true;
    }
  }
  box.innerHTML = `
    <span class="banner-dot"></span>
    <div class="banner-text">
      <b>${esc(p.name)}</b> 刚被移入废纸篓${p.bundleId ? `<span class="banner-id">${esc(p.bundleId)}</span>` : ""}
      <span class="banner-lo">${esc(note)}</span>
    </div>
    <button id="banner-scan"${none ? " disabled" : ""}>${esc(label)}</button>
    <button class="ghost" id="banner-dismiss">忽略</button>`;

  el("banner-scan").onclick = async () => {
    await fetch("/api/clearPending", { method: "POST" });
    state.pending = null;
    const res = await fetch("/api/focusOrphans", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ bundleId: p.bundleId || "", name: p.name || "" }),
    });
    applyState(await res.json());
    render();
  };
  el("banner-dismiss").onclick = async () => {
    clearBannerAutoDismiss();
    await fetch("/api/clearPending", { method: "POST" });
    state.pending = null;
    render();
  };
  // 确认没有残留时提示条没有可执行动作，8 秒后自动收起，避免长期占位
  if (none) {
    const key = (p.bundleId || "") + "|" + (p.name || "");
    if (bannerAutoKey !== key) {
      clearBannerAutoDismiss();
      bannerAutoKey = key;
      bannerAutoTimer = setTimeout(async () => {
        bannerAutoTimer = null;
        if (!state.pending) return;
        const cur = state.pending;
        if (((cur.bundleId || "") + "|" + (cur.name || "")) !== key) return;
        await fetch("/api/clearPending", { method: "POST" });
        state.pending = null;
        render();
      }, 8000);
    }
  } else {
    clearBannerAutoDismiss();
  }
}

let lastModeForFx = null;


/* ---------------- 主页 ---------------- */

const HOME_ICON = {
  orphan: "⌫", junk: "◍", startup: "⚙", uninstall: "▣", usage: "◷", large: "◈",
};

function homeCard(c, globalBusy) {
  const pct = Math.round((c.progress || 0) * 100);
  const now = c.running;
  const actionsLocked = !!globalBusy || now;
  const redoLocked = actionsLocked;
  const sub = now
    ? `正在扫描 · ${pct}%`
    : (c.count
      ? `${c.count} 项 · ${formatSize(c.bytes || 0)}`
      : (c.hasCache ? (c.mode === "startup" ? "没有发现启动项" : "没有发现可清理内容") : "还没扫描过"));
  const safe = now ? "" : (c.safeCount
    ? `可安全清理 ${c.safeCount} 项 · ${formatSize(c.safeBytes || 0)}`
    : (c.count ? "没有可安全清理项" : ""));
  // 卡片很窄，只留相对时间；「上次扫描」这个前缀放不下
  const when = now ? "" : (c.finishedAt ? timeAgo(c.finishedAt) : "还没扫过");
  return `
    <div class="hcard${actionsLocked ? " is-action-locked" : ""}" data-mode="${c.mode}">
      <div class="hcard-head">
        <span class="hcard-ico">${HOME_ICON[c.mode] || "•"}</span>
        <span class="hcard-title">${esc(c.title || "")}</span>
        <span class="hcard-dot${now ? " busy" : ""}"></span>
      </div>
      <div class="hcard-num">${now ? "—" : (c.count || 0)}</div>
      <div class="hcard-sub">${esc(sub)}</div>
      <div class="hcard-safe">${esc(safe)}</div>
      <div class="hcard-foot">
        <span class="hcard-when">${esc(when)}</span>
        <span class="hcard-acts">
          <button class="mini" data-open="${c.mode}"
            title="查看该分区">查看</button>
          <button class="mini" data-redo="${c.mode}" ${redoLocked ? "disabled" : ""}
            title="${redoLocked ? "扫描进行中，操作项暂时禁用；可先中断扫描" : "重新扫描该分区"}">重扫</button>
        </span>
      </div>
      <div class="hcard-bar${now ? " on" : ""}"><i style="width:${pct}%"></i></div>
    </div>`;
}

function renderHome() {
  const wrap = el("home");
  wrap.hidden = false;
  // 主页没有条目，详情面板要收起来，否则会留着上一页选中项的说明
  const detail = el("detail");
  detail.classList.remove("on");
  detail.classList.remove("tall");
  detail.innerHTML = "";
  // 主页没有条目列表，风险/位置筛选在这里无从下手，先收起
  el("risk-group").style.display = "none";
  el("loc-group").style.display = "none";
  ["scanflow", "list-head", "list", "empty", "map", "map-head"].forEach((id) => {
    const n = el(id); if (n) n.style.display = "none";
  });

  const cards = Array.isArray(state.cards) ? state.cards : [];
  const scanBusy = isScanBusy() || cards.some((c) => c && c.running);
  const safeCount = state.safeCount || cards.reduce((s, c) => s + (c.safeCount || 0), 0);
  const safeBytes = state.safeBytes || cards.reduce((s, c) => s + (c.safeBytes || 0), 0);

  el("home-num").textContent = safeCount || 0;
  el("home-size").textContent = formatSize(safeBytes);
  el("home-sub").textContent = scanBusy
    ? (state.status || "正在扫描，请稍候…")
    : (safeCount
      ? "这些是六个页面里默认就敢清的部分，点进对应页面再确认"
      : "没有默认可清的内容；也可以逐页重扫看看新变化");
  el("home-hint").textContent = scanBusy
    ? "扫描中 · 可随时切页查看，操作项会暂时置灰；需要停止可点顶栏「中断扫描」"
    : "依次扫完六页，约 1 分钟";

  const btn = el("scan-all");
  btn.disabled = scanBusy;
  btn.textContent = state.batchActive ? "重扫中…" : (scanBusy ? "扫描中…" : "全部重扫");

  el("home-cards").innerHTML = cards.length
    ? cards.map((c) => homeCard(c, scanBusy)).join("")
    : `<div class="hcard-empty">还没有任何扫描结果，点「全部重扫」开始</div>`;

  el("home-cards").querySelectorAll("[data-open]").forEach((b) => {
    b.onclick = () => switchMode(b.dataset.open);
  });
  el("home-cards").querySelectorAll("[data-redo]").forEach((b) => {
    b.onclick = () => rescanQuiet(b.dataset.redo);
  });

  if (window.HomeFx) {
    window.HomeFx.update({
      cards,
      batch: !!state.batchActive,
      running: isScanBusy(),
      status: el("home-sub").textContent || state.status || "",
      safeCount,
      safeBytes,
    });
  }
}

// 只刷新某一页的数据，不把界面切到那一页
async function rescanQuiet(mode) {
  await fetch("/api/scan", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ mode, quiet: true }),
  });
  await pull();
}

async function scanAll() {
  if (isScanBusy()) return;
  const res = await fetch("/api/scanAll", { method: "POST" });
  const data = await res.json().catch(() => ({}));
  if (data && data.started === false) setResult(data.error || "正在扫描，稍后再试", true);
  await pull();
}

function pulseMain() {
  const m = document.querySelector("main");
  if (!m) return;
  m.classList.remove("is-swapping");
  void m.offsetWidth;
  m.classList.add("is-swapping");
}

// 说明文字只跟当前分区有关：同一分区的轮询不再反复解析这段 HTML
function setNoteText(key, html) {
  const n = el("note-text");
  if (n.dataset.noteKey === key) return;
  n.dataset.noteKey = key;
  n.innerHTML = html;
}

function render() {
  // 模式是这个界面的"主题"：整窗强调色、极光、页签都跟着它走
  document.body.dataset.mode = state.mode;

  if (lastModeForFx !== null && lastModeForFx !== state.mode) {
    const h = document.querySelector("header");
    if (h) {
      h.classList.remove("mode-flash");
      void h.offsetWidth;   // 强制回流，让连续切换也能重播动画
      h.classList.add("mode-flash");
      setTimeout(() => h.classList.remove("mode-flash"), 720);
    }
    pulseMain();
  }
  lastModeForFx = state.mode;

  document.querySelectorAll("#mode-tabs button").forEach((b) => {
    b.classList.toggle("on", b.dataset.mode === state.mode);
  });
  if (isHome()) {
    setNoteText("home", `主页是六个页面的总览：每张卡片显示该页有几项、占多大、<br>
       其中多少项可以放心清。<br><br>
       想动手就点「查看」进对应页面；只刷新某一页点「重扫」。<br><br>
       「全部重扫」会依次跑完六页，扫的过程中可以切到任意页面查看，清理/卸载等操作项会暂时置灰；需要停止可点顶栏「中断扫描」。`);
    renderBanner();
    renderHeader();
    renderRecentCard();
    updateSpaceHistoryCard();
    renderHome();
    renderFooter();
    return;
  }
  el("home").hidden = true;
  el("scanflow").style.display = "";
  ["list-head", "list", "empty", "map", "map-head"].forEach((id) => {
    const n = el(id); if (n) n.style.display = "";
  });

  setNoteText(state.mode, isJunk()
    ? `缓存模式只清理已安装应用的可再生成缓存、日志和崩溃报告。<br><br>
       不会删除账号、设置、文档或存档。缓存项默认勾选「应用未运行且 ≥ 10MB」，
       日志与崩溃报告默认勾选「≥ 7 天未改动且 ≥ 100KB」——刚生成的那几份可能还要用于排查，所以不预勾。<br><br>
       想一次清理到底，直接点左下角「全选安全项」，会把当前列表里所有「安全」项都勾上。<br><br>
       所有删除仍先进入废纸篓，可撤销。`
    : (isUninstall()
      ? `列出 /Applications 与 ~/Applications 里的应用，以及它们在 ~/Library 下的关联文件。<br><br>
         点开一个应用，勾选要一起删除的关联文件再卸载；应用和关联文件会进入同一批次，可整体撤销。<br><br>
         Apple 系统应用不允许卸载。`
      : (isLarge()
        ? `列出主目录里 ≥ 200MB 的文件与资源包（应用包、照片图库这类按整体算），
           按体积从大到小排列，最多 200 个。<br><br>
           隐藏目录（.ssh、.git 这类）和 node_modules 之类碎文件堆不参与扫描，
           它们是缓存或凭据，不该在这个视图里动。<br><br>
           大文件可能是你要留着的素材，所以默认一项都不勾；确认后再删，删除进废纸篓可恢复。<br><br>
           标为「放心清理」的绿色条目，已在详情里写明可清理的依据（已安装、重复副本、更新缓存、已解压压缩包、旧构建包或沙盒回收站），删掉不影响当前应用与项目文件。<br><br>
           完整扫描结束会写入「空间历史」并标记本次新增/变大的条目；「只看常用目录」的快速扫描不参与历史对比。`
      : (isStartup()
        ? `单独管理启动项与登录项：列出当前用户与全局的 LaunchAgents / LaunchDaemons、已停用的 plist 备份、旧式登录项，以及「系统设置 → 通用 → 登录项与扩展 → 登录时打开」里的登记项。<br><br>
           指向程序已经不存在的「失效启动项」标为「可清理」并默认勾选；程序仍在的用户级启动项标为「使用中」，默认不勾，确认后可移入废纸篓；/Library 下的全局项归管理员所有，只读展示、不会删除。<br><br>
           「登录时打开」列表直接读取系统登记：目标应用已不存在但登记仍在的「失效登录项」标为「可移除」并默认勾选，移出只清登记、不删应用文件；应用仍在的登录项标为「登录项」，确认后可移出。<br><br>
           「允许在后台」（BTM）和「隐私与安全性」里的权限记录（辅助功能、本地网络等）由系统私有接口和 TCC 保护，本页不直接读取或改写；plist 类删除先进废纸篓，可撤销。`
      : (isUsage()
        ? `两层内容：系统的「最近使用」（最近的应用、文件、服务器与主机、各应用的最近文档、下载来源）
           和更直接暴露个人行为的痕迹——Safari 浏览历史、最近关闭的标签、终端命令历史、SSH 连过的主机。<br><br>
           第一层里当前可访问的记录默认勾选，清了只是列表变空；被 macOS 隐私保护挡住、需要「完全磁盘访问权限」的项标成「需授权」，
           点击清理时会先引导到系统设置授权；第二层标成「需确认」、默认不勾，
           因为它们清掉就找不回，浏览器在跑时还会被重新写回，先退出再清。<br><br>
           不碰账号、密码、书签、.ssh 密钥和 TCC 权限库；删除仍先进入废纸篓，可撤销；Safari 记录和系统最近使用列表需先给 ClearGent 完全磁盘访问权限。`
        : `只列出在系统中找不到对应应用的数据。<br><br>
           所有删除都进废纸篓，可随时恢复。<br><br>
           系统组件一律不列出。`)))));
  renderBanner();
  renderHeader();
  renderRecentCard();
  updateSpaceHistoryCard();
  renderScanFlow();
  renderFilters();
  renderList();
  applyView();
  renderDetail();
  renderFooter();
  applyServiceFocus();
  applyOrphanFocus();
  // 详情面板和页脚都会改变主区的可用高度。render() 里前面的渲染都是同步的，
  // 但页脚文字（撤销按钮、提示语）会在这一轮末尾才定高，所以排树图要放到最后，
  // 并在下一个任务里再补一次 —— 否则方块按旧高度铺，底部会差出一条空带。
  if (state.view === "map") {
    renderMap();
    setTimeout(() => {
      if (state.view === "map") renderMap();
    }, 0);
  }
}

// Finder 右键「用 ClearGent 卸载」带进来的应用：命中后选中并滚到视野里，只做一次。
// 扫描还没出结果时先不动，等下一轮轮询再试（token 记录在闭包里）。
let lastFocusToken = null;

let lastOrphanToken = null;

// 废纸篓提示条点了「清理它的残留」后：只圈这个应用相关的安全项
function applyOrphanFocus() {
  const f = state.focus;
  if (!f || !f.orgToken || !isOrphan()) return;
  const sel = Array.isArray(f.select) ? f.select : [];
  const first = (f.paths || [])[0];

  // 勾选每次同步：扫描分好几轮推状态，第一轮往往还没有条目，靠 token 会锁死在空集上
  const want = new Set(sel);
  const same = want.size === state.selection.size &&
               [...want].every((p) => state.selection.has(p));
  if (!same) {
    state.selection = want;
    renderFooter();
  }
  if (lastOrphanToken === f.orgToken) return;
  if (!first) return;   // 条目还没到，等下一轮
  lastOrphanToken = f.orgToken;
  state.inspecting = first;
  renderDetail();
  const row = document.querySelector(`#list .row[data-path="${cssEsc(first)}"]`);
  if (row) row.scrollIntoView({ block: "center" });
}

function applyServiceFocus() {
  const f = state.focus;
  if (!f || !isUninstall()) return;
  if (lastFocusToken === f.token) return;
  const app = state.items.find((i) => i.path === f.path) ||
    (f.bundleId ? state.items.find((i) => i.bundleId === f.bundleId) : null);
  if (!app) return;
  lastFocusToken = f.token;
  state.selection.clear();
  state.inspecting = app.path;
  renderDetail();
  renderFooter();
  const row = document.querySelector(`#list .row[data-path="${cssEsc(app.path)}"]`);
  if (row) row.scrollIntoView({ block: "center" });
}

// 分布页非树图样式的统一点击入口：普通点击看详情，Cmd/Ctrl 点击走多选/解锁。
function activateMapItem(it, metaKey) {
  if (!it || it.grouped) return;
  if (metaKey && !isUninstall()) {
    toggleSelect(it.path);
    return;
  }
  state.inspecting = state.inspecting === it.path ? null : it.path;
  render();
}

// 雷达/摘要/轨道里的分组节点可直接联动左侧风险或位置筛选。
function filterMapGroup(key) {
  if (!key || key === "__all__" || key === "__others__") return;
  if (state.mapGroup === "risk") {
    state.riskFilter = state.riskFilter === key ? null : key;
  } else if (state.mapGroup === "location") {
    state.locFilter = state.locFilter === key ? null : key;
  } else {
    return;
  }
  pruneSelectionToVisible();
  render();
}

// 列表 / 分布两种视图共用同一份筛选结果，切换只改可见性
let lastViewForSwap = null;
function applyView() {
  const isMap = state.view === "map";
  if (lastViewForSwap !== null && lastViewForSwap !== state.view) pulseMain();
  lastViewForSwap = state.view;
  const scope = el("scope");
  if (scope) {
    scope.hidden = !isLarge();
    scope.textContent = largeQuick() ? "范围：常用目录" : "范围：全部";
    scope.title = largeQuick()
      ? "只扫下载、影片、文稿、桌面、图片；点一下改扫全部主目录"
      : "扫整个主目录，约 20–30 秒；点一下只扫常用目录";
  }
  document.querySelectorAll("#view-tabs button").forEach((b) => {
    b.classList.toggle("on", b.dataset.view === state.view);
  });
  document.querySelectorAll("#map-group button").forEach((b) => {
    b.classList.toggle("on", b.dataset.group === state.mapGroup);
  });
  el("list-head").style.display = isMap ? "none" : "";
  el("map-head").style.display = isMap ? "" : "none";
  el("map").style.display = isMap ? "" : "none";
  if (isMap) {
    el("list").style.display = "none";
    el("empty").style.display = "none";
    renderMap();
  } else {
    hideMapTip();
    if (window.DistFx) window.DistFx.deactivate(el("map"));
    el("map").innerHTML = "";
    mapCells = new Map();
  }
}

/* ---------------- 交互 ---------------- */

// 「建议保留」默认上锁；用户当次显式解锁后才允许勾选/删除（不持久化）。
function isLocked(it) {
  return !!it && it.risk === "protected" && !state.unlocked.has(it.path);
}

async function requestUnlock(paths) {
  if (isScanBusy()) {
    setResult("扫描进行中，操作项暂时禁用；可先继续查看或点「中断扫描」", true);
    return false;
  }
  const lockedItems = state.items.filter((i) => paths.includes(i.path) && isLocked(i));
  if (!lockedItems.length) return true;

  const saves = lockedItems.some((i) =>
    /存档|档案|save|profile|game-slot/i.test(`${i.kind || ""} ${i.name || ""}`));
  const preview = lockedItems.slice(0, 3).map((i) => `· ${esc(i.name)}`).join("<br>");
  const more = lockedItems.length > 3 ? `<br>· 等共 ${lockedItems.length} 项` : "";

  const ok = await askConfirm({
    title: `解锁 ${lockedItems.length} 个建议保留项？`,
    body: `${preview}${more}<br><br>` +
      (saves
        ? `<b style="color:var(--protected)">这些可能是游戏存档或用户档案，删除后游戏进度或配置可能丢失。</b><br>`
        : `这些是默认建议保留的数据（如着色器缓存），删除后可能需要重新生成。<br>`) +
      `清理时只会移到废纸篓、可恢复，但仍建议先确认已有备份。<br>` +
      `<span style="color:var(--text-3)">解锁仅本次运行有效，重新扫描或重启后会再次锁定。</span>`,
    okLabel: "解锁并允许删除",
  });
  if (!ok) return false;

  for (const p of paths) state.unlocked.add(p);
  render();
  return true;
}

async function toggleSelect(path) {
  if (isScanBusy()) {
    setResult("扫描进行中，操作项暂时禁用；可先继续查看或点「中断扫描」", true);
    return;
  }
  const it = state.items.find((i) => i.path === path);
  if (!it) return;
  if (isReadOnly(it)) {
    setResult(it.readOnly && !it.summaryOnly
      ? "系统/全局项只读展示，ClearGent 不会直接删除；可在系统设置中管理"
      : "这是汇总说明项，不能直接删除；请选择对应的可清理子项", true);
    return;
  }
  if (isLocked(it)) {
    // 点锁＝先解锁；确认后顺着用户的勾选意图直接选中
    if (await requestUnlock([path])) state.selection.add(path);
    render();
    return;
  }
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

/* 弹窗收起：先播退出动画再隐藏；被甩出去时顺着惯性走 */
function dismissModal(modal, after) {
  const card = modal.querySelector(".modal-card");
  const dragged = card && card.dataset.dragged === "1";
  modal.classList.add("is-closing");
  modal.dataset.closing = "1";
  setTimeout(() => {
    modal.classList.remove("on", "is-closing");
    delete modal.dataset.closing;
    if (card) {
      card.style.translate = "";
      card.style.opacity = "";
      delete card.dataset.dragged;
    }
    if (after) after();
  }, dragged ? 150 : 180);
}

function resetModal(modal) {
  modal.classList.remove("is-closing");
  modal.style.opacity = "";
  delete modal.dataset.closing;
  const card = modal.querySelector(".modal-card");
  if (card) {
    card.style.translate = "";
    card.style.opacity = "";
    delete card.dataset.dragged;
    card.classList.remove("is-dragging");
  }
}

/* 弹窗可抓、可拖、可中途反悔：跟手、上拉有阻尼、松手按位移和速度决定甩掉还是弹回 */
function bindModalDrag(modal) {
  const card = modal.querySelector(".modal-card");
  if (!card || card._dragBound) return;
  card._dragBound = true;
  let pid = null, startY = 0, startT = 0, dy = 0;

  card.addEventListener("pointerdown", (e) => {
    if ((e.button != null && e.button !== 0) || modal.dataset.closing) return;
    if (e.target.closest("button, input, textarea, select, a, .panel-list")) return;
    pid = e.pointerId;
    startY = e.clientY;
    startT = performance.now();
    dy = 0;
    card.classList.add("is-dragging");
    try { card.setPointerCapture(pid); } catch (_) {}
  });

  card.addEventListener("pointermove", (e) => {
    if (pid === null || e.pointerId !== pid) return;
    const raw = e.clientY - startY;
    dy = raw < 0 ? raw * 0.28 : raw;
    card.style.translate = `0 ${dy}px`;
    modal.style.opacity = String(Math.max(0.25, 1 - Math.max(0, dy) / 340));
  });

  const release = () => {
    if (pid === null) return;
    pid = null;
    card.classList.remove("is-dragging");
    modal.style.opacity = "";
    const dt = Math.max(1, performance.now() - startT);
    const velocity = dy / dt;
    const height = card.getBoundingClientRect().height;
    const limit = Math.min(120, height * 0.26);
    if (dy > limit || velocity > 0.55) {
      card.dataset.dragged = "1";
      card.style.translate = `0 ${height + 120}px`;
      card.style.opacity = "0";
      if (modal._dismiss) modal._dismiss();
    } else {
      card.style.translate = "0 0";
    }
  };
  card.addEventListener("pointerup", release);
  card.addEventListener("pointercancel", release);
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
    resetModal(modal);
    modal.classList.remove("is-wide");
    const confirmCard = modal.querySelector(".modal-card");
    confirmCard.classList.remove("is-wide", "is-history");
    el("modal-body").classList.remove("has-list");
    modal.classList.add("on");
    bindModalDrag(modal);

    let closed = false;
    const done = (value) => {
      if (closed) return;
      closed = true;
      modal._dismiss = null;
      document.removeEventListener("keydown", onKey, true);
      dismissModal(modal, () => {
        el("modal-cancel").style.display = "";
        el("modal-ok").onclick = null;
        el("modal-cancel").onclick = null;
        resolve(value);
      });
    };
    modal._dismiss = () => done(false);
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
    // 列表型面板需要更宽的卡片；确认弹窗保持窄卡片
    const isList = /panel-list/.test(body);
    const isHistory = /space-history/.test(body);
    el("modal-body").classList.toggle("has-list", isList || isHistory);
    const cardEl = modal.querySelector(".modal-card");
    cardEl.classList.toggle("is-wide", isList || isHistory);
    cardEl.classList.toggle("is-history", isHistory);
    el("modal-ok").textContent = "关闭";
    el("modal-cancel").style.display = "none";
    resetModal(modal);
    modal.classList.add("on");
    bindModalDrag(modal);

    let closed = false;
    const done = () => {
      if (closed) return;
      closed = true;
      modal._dismiss = null;
      dismissModal(modal, () => {
        el("modal-cancel").style.display = "";
        el("modal-ok").onclick = null;
        el("modal-cancel").onclick = null;
        modal.onclick = null;
        resolve();
      });
    };
    modal._dismiss = done;
    el("modal-ok").onclick = done;
    el("modal-cancel").onclick = done;
    modal.onclick = (e) => { if (e.target === modal) done(); };
    if (bind) bind();
  });
}

/* ---------------- 白名单 ---------------- */

function whitelistBody() {
  if (!state.whitelist.length) {
    return `<div class="panel-list"><div class="panel-empty">还没有白名单。在缓存详情里点「加入白名单」，这项以后就不再显示。</div></div>`;
  }
  const rows = state.whitelist.map((p) => `
    <div class="panel-row">
      <div class="panel-main">
        <div class="panel-path mono">${esc(p)}</div>
      </div>
      <button class="mini wl-remove" data-path="${esc(p)}">移除</button>
    </div>`).join("");
  return `<div class="panel-list">${rows}</div>`;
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
  if (!batches.length) return `<div class="panel-list"><div class="panel-empty">还没有清理记录。清理过的批次会出现在这里，可逐条撤销。</div></div>`;
  const rows = batches.map((b) => {
    const when = b.at ? new Date(b.at * 1000).toLocaleString() : "未知时间";
    const names = (b.names || []).slice(0, 3).map(esc).join("、");
    const modeLabel = b.mode === "junk" ? "缓存" : (b.mode === "uninstall" ? "卸载" : (b.mode === "usage" ? "记录" : (b.mode === "large" ? "大文件" : (b.mode === "startup" ? "启动项" : "残留"))));
    return `
      <div class="panel-row">
        <div class="panel-main">
          <div class="panel-title"><span class="panel-when">${esc(when)}</span>
            <span class="panel-tag">${b.count} 项 · ${modeLabel}</span></div>
          <div class="panel-path">${names}${(b.names || []).length > 3 ? ` 等 ${b.names.length} 项` : ""}</div>
        </div>
        ${b.undone
          ? '<span class="chip">已撤销</span>'
          : `<button class="mini undo-one" data-id="${esc(b.id)}">撤销</button>`}
      </div>`;
  }).join("");
  return `<div class="panel-list">${rows}</div>`;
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

/* ---------------- 空间历史 ---------------- */

const SPACE_MODE_LABEL = { large: "大文件", junk: "缓存", orphan: "残留", uninstall: "卸载" };

function spaceHistoryData() {
  return state.spaceHistory || { entries: [], latest: {} };
}

async function fetchSpaceHistory() {
  try {
    const res = await fetch("/api/spaceHistory", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: "{}",
    });
    const data = await res.json();
    if (data && typeof data === "object") state.spaceHistory = data;
  } catch (e) { /* 保留上一次成功读取的数据 */ }
  updateSpaceHistoryCard();
  return spaceHistoryData();
}

function latestSpaceEntry(data, mode) {
  const entries = (data && data.entries) || [];
  if (mode) {
    const hit = entries.find((e) => e.mode === mode);
    if (hit) return hit;
  }
  return entries[0] || null;
}

function historyFxLabels() {
  if (window.HistoryFx && HistoryFx.LABELS) return HistoryFx.LABELS;
  return { radar: "雷达", feed: "发现流", orbit: "轨道", pixel: "像素", matrix: "点阵", liquid: "液态", bubble: "气泡" };
}

function currentHistoryFx() {
  if (window.HistoryFx && HistoryFx.currentFx) return HistoryFx.currentFx();
  if (window.HomeFx && HomeFx.getFx) return HomeFx.getFx();
  return state.mapFx || "matrix";
}

function historyFxName() {
  const fx = currentHistoryFx();
  return historyFxLabels()[fx] || fx;
}

/* 顶栏入口当前展示哪个分区：优先当前分区；首页/占用页则跟随最新一条历史 */
function spaceHistoryModeForView(data) {
  const d = data || spaceHistoryData();
  if (SPACE_MODE_LABEL[state.mode]) return state.mode;
  const hit = ((d && d.entries) || []).find((e) => SPACE_MODE_LABEL[e.mode]);
  return hit ? hit.mode : "large";
}

/* space-history.json 按最新在前保存；画布和趋势按时间正序消费 */
function spaceHistoryEntriesForMode(data, mode) {
  return (((data && data.entries) || []).filter((e) => e.mode === mode)).slice().reverse();
}

function headerHistoryModel() {
  const data = spaceHistoryData();
  const mode = spaceHistoryModeForView(data);
  return { fx: currentHistoryFx(), entries: spaceHistoryEntriesForMode(data, mode), mode };
}

let spaceHistoryMode = "large";

function updateSpaceHistoryCard() {
  const sub = el("space-history-sub");
  const btn = el("space-history-btn");
  const canvas = el("space-history-mini");
  const data = spaceHistoryData();
  const entries = data.entries || [];
  const mode = spaceHistoryModeForView(data);
  const e = latestSpaceEntry(data, mode);
  if (btn) {
    if (!e) btn.dataset.dir = "flat";
    else if (e.baseline) btn.dataset.dir = "flat";
    else btn.dataset.dir = Number(e.deltaBytes) > 0 ? "up" : (Number(e.deltaBytes) < 0 ? "down" : "flat");
  }
  if (sub) {
    if (!e) {
      sub.textContent = "等待首次完整扫描";
    } else {
      const label = SPACE_MODE_LABEL[e.mode] || e.mode;
      if (e.baseline) {
        sub.innerHTML = `<span class="sh-sub-mode">${esc(label)}</span> · 基线 ${esc(formatSize(e.totalBytes))}`;
      } else {
        const d = Number(e.deltaBytes) || 0;
        const dir = d > 0 ? "up" : (d < 0 ? "down" : "flat");
        const arrow = d === 0 ? "·" : (d > 0 ? "↑" : "↓");
        const val = d === 0 ? "持平" : formatSize(Math.abs(d));
        sub.innerHTML = `<span class="sh-sub-mode">${esc(label)}</span> ` +
          `<span class="sh-sub-arrow ${dir}">${arrow}</span> ` +
          `<span class="sh-sub-val">${esc(val)}</span>`;
      }
    }
  }
  if (canvas && window.HistoryFx) {
    if (!canvas._historyBound) {
      canvas._historyBound = true;
      HistoryFx.bind(canvas, headerHistoryModel);
    } else if (window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches) {
      HistoryFx.redrawAll();
    }
  }
}

function spaceChangeGroup(kind, label, mark, list, total) {
  if (!list || !list.length) return "";
  const rows = list.map((it) => {
    const where = it.display || it.path || it.name || "";
    let detail = formatSize(it.sizeBytes || 0);
    if (kind === "grown") {
      detail = `+${formatSize(it.deltaBytes || 0)}（${formatSize(it.prevSizeBytes || 0)} → ${formatSize(it.sizeBytes || 0)}）`;
    } else if (kind === "shrunk") {
      detail = `−${formatSize(Math.abs(it.deltaBytes || 0))}（${formatSize(it.prevSizeBytes || 0)} → ${formatSize(it.sizeBytes || 0)}）`;
    }
    return `<div class="sh-change ${kind}">
      <span class="sh-mark">${mark}</span>
      <span class="sh-where">${esc(where)}</span>
      <span class="sh-size">${esc(detail)}</span>
    </div>`;
  }).join("");
  const truncated = total > list.length
    ? `<div class="sh-more">共 ${total} 项，仅显示体积变化最大的 ${list.length} 项</div>` : "";
  return `<div class="sh-group ${kind}">
    <div class="sh-group-title">${label} · ${total} 项</div>
    ${rows}${truncated}
  </div>`;
}

function spaceEntryHTML(e, idx) {
  const when = e.at ? new Date(e.at * 1000).toLocaleString() : "未知时间";
  const label = SPACE_MODE_LABEL[e.mode] || e.mode || "";
  const delta = Number(e.deltaBytes) || 0;
  let deltaText;
  let deltaCls = "";
  if (e.baseline) {
    deltaText = "基线（首次记录）";
  } else if (delta === 0) {
    deltaText = "较上次持平";
  } else if (delta > 0) {
    deltaText = `较上次 +${formatSize(delta)}`;
    deltaCls = "up";
  } else {
    deltaText = `较上次 −${formatSize(-delta)}`;
    deltaCls = "down";
  }
  const chips = [];
  if (!e.baseline) {
    if (e.newCount) chips.push(`<span class="sh-chip new">新增 ${e.newCount} 项 · +${formatSize(e.newBytes || 0)}</span>`);
    if (e.grownCount) chips.push(`<span class="sh-chip grown">变大 ${e.grownCount} 项 · +${formatSize(e.grownBytes || 0)}</span>`);
    if (e.shrunkCount) chips.push(`<span class="sh-chip shrunk">变小 ${e.shrunkCount} 项 · −${formatSize(e.shrunkBytes || 0)}</span>`);
    if (e.removedCount) chips.push(`<span class="sh-chip removed">消失 ${e.removedCount} 项 · −${formatSize(e.removedBytes || 0)}</span>`);
    if (!chips.length) chips.push('<span class="sh-chip same">无条目变化</span>');
  }
  const groups = [
    e.newCount ? spaceChangeGroup("new", "新增", "+", e.newItems || [], e.newCount) : "",
    e.grownCount ? spaceChangeGroup("grown", "变大", "↑", e.grownItems || [], e.grownCount) : "",
    e.shrunkCount ? spaceChangeGroup("shrunk", "变小", "↓", e.shrunkItems || [], e.shrunkCount) : "",
    e.removedCount ? spaceChangeGroup("removed", "消失", "−", e.removedItems || [], e.removedCount) : "",
  ].filter(Boolean).join("");
  const meta = chips.length ? `<div class="sh-entry-meta">${chips.join("")}</div>` : "";
  const changes = groups ? `<div class="sh-changes">${groups}</div>`
    : (e.baseline ? '<div class="sh-baseline">基线已记录，下次完整扫描起会对比新增、变大和消失的条目。</div>' : "");
  return `<details class="sh-entry${e.baseline ? " baseline" : ""}"${idx === 0 ? " open" : ""}>
    <summary>
      <span class="sh-time">${esc(when)}</span>
      <span class="sh-mode">${esc(label)}</span>
      <span class="sh-total">${formatSize(e.totalBytes || 0)} · ${e.count || 0} 项</span>
      <span class="sh-delta ${deltaCls}">${esc(deltaText)}</span>
    </summary>
    ${meta}${changes}
  </details>`;
}

function spaceHistoryModeTabs(data, active) {
  const entries = (data && data.entries) || [];
  return `<div class="sh-mode-tabs" role="tablist" aria-label="空间历史分区">` +
    Object.keys(SPACE_MODE_LABEL).map((m) => {
      const count = entries.filter((e) => e.mode === m).length;
      return `<button type="button" role="tab" class="sh-mode-tab${m === active ? " on" : ""}"
        data-mode="${m}" aria-selected="${m === active ? "true" : "false"}">
        <b>${esc(SPACE_MODE_LABEL[m])}</b><span>${count} 次</span>
      </button>`;
    }).join("") + `</div>`;
}

function historyHeroHTML(data, mode) {
  const list = spaceHistoryEntriesForMode(data, mode); // 时间正序
  const latest = list[list.length - 1] || null;
  const label = SPACE_MODE_LABEL[mode] || mode;
  const fxName = historyFxName();
  let deltaLine = "还没有扫描记录";
  if (latest) {
    if (latest.baseline) {
      deltaLine = `基线记录 · ${latest.count || 0} 项`;
    } else {
      const d = Number(latest.deltaBytes) || 0;
      const arrow = d > 0 ? `较上次 ↑ ${formatSize(d)}` : (d < 0 ? `较上次 ↓ ${formatSize(-d)}` : "较上次持平");
      const extra = latest.newCount ? ` · 新增 ${latest.newCount} 项` : "";
      deltaLine = arrow + extra;
    }
  }
  const dir = latest && !latest.baseline
    ? (Number(latest.deltaBytes) > 0 ? "up" : (Number(latest.deltaBytes) < 0 ? "down" : "flat"))
    : "flat";
  const countLine = list.length ? `已记录 ${list.length} 次完整扫描` : "完成一次完整扫描后开始记录";
  return `<div class="sh-hero" data-dir="${dir}">
    <div class="sh-hero-canvas-wrap">
      <canvas id="sh-history-canvas" class="sh-history-canvas"
        aria-label="空间变动历史可视化：${esc(fxName)}"></canvas>
      <span class="sh-hero-badge">${esc(label)}</span>
    </div>
    <div class="sh-hero-side">
      <div class="sh-hero-kicker">空间变动历史</div>
      <div class="sh-hero-total">${latest ? formatSize(latest.totalBytes || 0) : "暂无记录"}</div>
      <div class="sh-hero-delta">${esc(deltaLine)}</div>
      <div class="sh-hero-fx">可视化：${esc(fxName)} · 跟随主页扫描动效</div>
      <div class="sh-hero-count">${esc(countLine)}</div>
    </div>
  </div>`;
}

function spaceHistoryBody(data, mode) {
  const all = (data && data.entries) || [];
  const active = SPACE_MODE_LABEL[mode] ? mode : "large";
  if (!all.length) {
    return `<div class="panel-list space-history">
      <div class="panel-empty">还没有空间历史记录。完成一次完整扫描后，这里会记录总占用，并对比上一次扫描找出新增、变大、变小和消失的条目。</div>
    </div>`;
  }
  const entries = all.filter((e) => e.mode === active);
  const rows = entries.slice(0, 80).map((e, idx) => spaceEntryHTML(e, idx)).join("");
  const more = entries.length > 80 ? `<div class="sh-more">仅显示最近 80 条，共 ${entries.length} 条记录</div>` : "";
  const empty = entries.length ? "" : `<div class="panel-empty">这个分区还没有历史记录。完成一次完整扫描后会自动出现。</div>`;
  return `<div class="panel-list space-history">
    ${spaceHistoryModeTabs(data, active)}
    ${historyHeroHTML(data, active)}
    <div class="sh-tip">每次完整扫描结束后记录一条；最新在前。点开条目可查看完整路径与体积变化。</div>
    ${rows}${empty}${more}
  </div>`;
}

function bindSpaceHistoryPanel(data) {
  const body = el("modal-body");
  body.querySelectorAll(".sh-mode-tab").forEach((btn) => {
    btn.onclick = () => {
      spaceHistoryMode = btn.dataset.mode;
      body.scrollTop = 0;
      body.innerHTML = spaceHistoryBody(data, spaceHistoryMode);
      bindSpaceHistoryPanel(data);
    };
  });
  const canvas = body.querySelector("#sh-history-canvas");
  const mode = spaceHistoryMode;
  if (canvas && window.HistoryFx) {
    HistoryFx.bind(canvas, () => ({
      fx: currentHistoryFx(),
      entries: spaceHistoryEntriesForMode(data, mode),
      mode,
    }));
  }
}

async function openSpaceHistory(preferredMode) {
  const data = await fetchSpaceHistory();
  spaceHistoryMode = SPACE_MODE_LABEL[preferredMode] ? preferredMode : spaceHistoryModeForView(data);
  await openPanel("空间变动历史", spaceHistoryBody(data, spaceHistoryMode), () => bindSpaceHistoryPanel(data));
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

async function promptFullDiskAccess(onGranted, reason) {
  const ok = await askConfirm({
    title: "需要完全磁盘访问权限",
    body: reason || `macOS 不允许应用直接读取或清空废纸篓。<br><br>
      点「打开设置」后，在「隐私与安全性 › 完全磁盘访问权限」里勾选 ClearGent，
      回到这里会自动重新检测。<br><br>当前不会删除任何文件。`,
    okLabel: "打开设置",
  });
  if (!ok) return;
  await fetch("/api/openSettings", { method: "POST" });
  await waitForPermission(onGranted);
}

// 授权后系统可能不会立刻把权限交给已运行的进程，这里轮询重试，避免用户以为「授权了也没用」
async function waitForPermission(onGranted) {
  for (let i = 0; i < 30; i++) {
    await new Promise((r) => setTimeout(r, 2000));
    await loadTrashInfo();
    if (state.trash && state.trash.exact) {
      if (onGranted) {
        setResult("已获得完全磁盘访问权限，继续清理…", false);
        onGranted();
        return;
      }
      setResult("已获得权限，继续清空…", false);
      await emptyTrashFlow();
      return;
    }
    setResult("等待授权…在系统设置里勾选 ClearGent 即可，无需关闭本窗口", false);
  }
  setResult("仍未获得权限：请勾选 ClearGent，然后退出并重新打开应用", true);
}

async function emptyTrashFlow() {
  if (isScanBusy()) {
    setResult("扫描进行中，操作项暂时禁用；可先继续查看或点「中断扫描」", true);
    return;
  }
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

async function trashPaths(itemPaths) {
  if (!itemPaths || !itemPaths.length) return;
  if (isScanBusy()) {
    setResult("扫描进行中，操作项暂时禁用；可先继续查看或点「中断扫描」", true);
    return;
  }
  const included = state.items.filter((i) => itemPaths.includes(i.path) && !isReadOnly(i));
  if (!included.length) {
    setResult("这是汇总说明项，不能直接删除；请选择对应的可清理子项", true);
    return;
  }
  // 系统最近使用列表 / Safari 记录 / 沙盒容器缓存受 macOS 隐私保护：没有完全
  // 磁盘访问权限时直接去删会被 TCC 拦下（Finder 也会弹「没有访问许可」），
  // 先引导授权再继续。
  if (included.some((i) => i.needsFda)) {
    if (!state.trash) await loadTrashInfo();
    if (!(state.trash && state.trash.exact)) {
      const fdaWhat = included.some((i) => i.location === "junkContainers")
        ? "应用沙盒容器里的缓存" : "最近使用列表 / Safari 数据";
      await promptFullDiskAccess(() => trashPaths(itemPaths),
        `这条记录受 macOS 隐私保护（${fdaWhat}），需要「完全磁盘访问权限」才能清理。<br><br>
         点「打开设置」后，在「隐私与安全性 › 完全磁盘访问权限」里勾选 ClearGent，
         回到这里会自动继续；也可以先不清理，不会删除任何文件。`);
      return;
    }
  }
  const paths = included.map((i) => i.path);
  // 虚拟汇总项（例如已核对备份的安装包快照）删除时展开成真实 memberPaths；
  // 原生护栏只信任扫描状态里列出的真实路径。
  const sendPaths = Array.from(new Set(included.flatMap((i) =>
    (Array.isArray(i.memberPaths) && i.memberPaths.length) ? i.memberPaths : [i.path])));
  const size = included.reduce((s, i) => s + i.sizeBytes, 0);
  const loginCount = included.filter(isLoginItem).length;
  const fileCount = included.length - loginCount;
  const allLogin = loginCount > 0 && fileCount === 0;
  const mixed = loginCount > 0 && fileCount > 0;

  const names = included.slice(0, 3);
  const preview = names.map((i) => `· ${esc(i.name)}`).join("<br>");
  const more = included.length > 3 ? `<br>· 等共 ${included.length} 项` : "";
  const hasProtected = included.some((i) => i.risk === "protected");
  const protectedWarn = hasProtected
    ? `<br><b style="color:var(--protected)">其中包含已解锁的「建议保留」数据（可能是存档/档案），请确认已有备份。</b>`
    : "";
  const memberNote = fileCount && sendPaths.length !== included.length
    ? `<br>将删除其中 ${sendPaths.length} 个已核对备份的实际文件。` : "";
  const loginNote = loginCount
    ? `<br>${loginCount} 项登录项将从「登录时打开」列表移除，<b>不会删除应用文件</b>，之后可在系统设置中重新添加。`
    : "";
  const fileNote = fileCount
    ? `<br>共 <b>${formatSize(size)}</b>。${memberNote}<br>文件进入废纸篓后可随时恢复。`
    : "";
  const title = allLogin
    ? `移出登录时打开 ${included.length} 项`
    : (mixed ? `移除 ${included.length} 项` : `移到废纸篓 ${included.length} 项`);

  const ok = await askConfirm({
    title,
    body: `${preview}${more}${loginNote}${fileNote}${protectedWarn}`,
    okLabel: allLogin ? "移出登录项" : (mixed ? "确认移除" : "移到废纸篓"),
  });
  if (!ok) return;

  setResult(allLogin ? "正在移出登录项…" : (mixed ? "正在移除…" : "正在移到废纸篓…"), false);
  try {
    const res = await fetch("/api/trash", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ paths: sendPaths, ackProtected: hasProtected }),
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
    } else if (allLogin) {
      setResult(`已移出 ${data.removed} 项登录项，下次登录不会再自动打开`, false);
    } else if (mixed) {
      setResult(`已处理 ${data.removed} 项：登录项已移出，文件已移到废纸篓`, false);
    } else {
      setResult(`已将 ${data.removed} 个文件移到废纸篓，可点「撤销上次清理」恢复`, false);
    }
    for (const p of paths) {
      state.selection.delete(p);
      state.unlocked.delete(p);
    }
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
  state.scanActive = !!data.scanActive;
  state.scanMode = data.scanMode || "";
  state.scanProgress = Number(data.scanProgress) || 0;
  state.scanPercent = Number(data.scanPercent) || 0;
  state.scanStatus = data.scanStatus || "";
  state.scanCanceled = state.scanActive && /正在中断扫描/.test(state.scanStatus || "");
  state.pending = data.pending || null;
  state.hasCache = !!data.hasCache;
  // Finder 服务带来的焦点应用（原生持有，可能出现在任意一次状态刷新里）
  state.focus = data.focus || null;
  state.whitelist = data.whitelist || state.whitelist || [];
  state.recent = Array.isArray(data.recent) ? data.recent : [];
  state.cards = Array.isArray(data.cards) ? data.cards : [];
  state.safeCount = data.safeCount || 0;
  state.safeBytes = data.safeBytes || 0;
  state.batchActive = !!data.batch;
  state.elapsed = data.elapsed || 0;

  if (switched) {
    state.selection.clear();
    state.inspecting = null;
    state.riskFilter = null;
    state.locFilter = null;
    state.autoInspected = false;
    state.resAppDefaults = null;
    state.recent = [];
    state.flowSig = "";
    state.unlocked.clear();
    state.unlockScanSig = "";
  }

  // 清理已不存在的选中项（卸载模式的选中项是关联文件，不在 items 里）
  if (!isUninstall()) {
    const alive = new Set(state.items.map((i) => i.path));
    for (const p of Array.from(state.selection)) {
      if (!alive.has(p)) state.selection.delete(p);
    }
    for (const p of Array.from(state.unlocked)) {
      if (!alive.has(p)) state.unlocked.delete(p);
    }
  }

  // 新一轮扫描完成后，「建议保留」解锁状态全部过期，重新上锁（与解锁弹窗承诺一致）
  const scanSig = `${mode}:${data.finishedAt || 0}`;
  if (state.unlockScanSig && state.unlockScanSig !== scanSig && !state.running) {
    state.unlocked.clear();
  }
  if (!state.running) state.unlockScanSig = scanSig;
  if (state.inspecting && !state.items.some((i) => i.path === state.inspecting)) {
    state.inspecting = null;
  }

  // 缓存 / 使用记录 / 启动项：新一次扫描完成后，按默认规则自动勾选
  if ((mode === "junk" || mode === "usage" || mode === "startup") && !state.running && state.items.length) {
    const sig = `${mode}:${data.finishedAt || 0}`;
    if (state.autoSelectedFor !== sig) {
      state.selection.clear();
      for (const it of state.items) {
        if (it.defaultSelect && !isReadOnly(it)) state.selection.add(it.path);
      }
      state.autoSelectedFor = sig;
      pruneSelectionToVisible();
    }
  }

  // 首次载入时自动展开体积最大的一项，直接看到归因说明
  if (!state.autoInspected && state.items.length && !state.inspecting) {
    state.inspecting = state.items[0].path;
    state.autoInspected = true;
  }

  el("wl-sub").textContent = `${state.whitelist.length} 项`;

  // 扫描完成（finishedAt / spaceHistory 变化）或切换分区时，重新拉一次空间历史
  const histSig = `${mode}:${data.finishedAt || 0}:${(data.spaceHistory && data.spaceHistory.at) || 0}`;
  if (state.historySig !== histSig) {
    state.historySig = histSig;
    fetchSpaceHistory();
  }
  render();
}

async function pull() {
  try {
    const res = await fetch("/api/state", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: "{}",
    });
    applyState(await res.json());
  } catch (e) {
    el("status").textContent = "连接中断";
  }
}

async function switchMode(mode) {
  if (mode === state.mode) return;
  // 扫描中允许切换分区查看；页面内的清理/卸载/全选等操作项会置灰禁用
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
  if (isScanBusy()) {
    setResult("扫描进行中，可先等待完成或点「中断扫描」", true);
    return;
  }
  state.selection.clear();
  state.inspecting = null;
  state.autoSelectedFor = null;
  state.recent = [];
  state.flowSig = "";
  const res = await fetch("/api/scan", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ mode: state.mode, quick: isLarge() && largeQuick() }),
  });
  const data = await res.json().catch(() => ({}));
  // 启动失败（如缺少 Python / 无法拉起扫描进程）要让用户看见，而不是静默没反应
  if (data && data.ok === false) {
    setResult(data.error || "扫描未能启动", true);
  }
  await pull();
}

function schedule() {
  setTimeout(async () => {
    await pull();
    schedule();
  }, isScanBusy() ? 600 : 4000);
}

/* ---------------- 绑定 ---------------- */

el("search").addEventListener("input", (e) => {
  state.query = e.target.value;
  pruneSelectionToVisible();
  render();
});

el("rescan").onclick = scan;
el("scan-all").onclick = scanAll;

el("stop-scan").onclick = async () => {
  if (!isScanBusy() || state.scanCanceled) return;
  const ok = await askConfirm({
    title: "中断当前扫描？",
    body: (state.batchActive
      ? "五个分区的「全部重扫」会立即停止。"
      : "当前正在进行的扫描会立即停止。") +
      "本轮尚未完成的扫描结果不会保存，界面会恢复显示上次的扫描结果。",
    okLabel: "中断扫描",
  });
  if (!ok) return;
  const res = await fetch("/api/scan/stop", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: "{}",
  });
  const data = await res.json().catch(() => ({}));
  if (!data || data.ok === false) {
    setResult(data && data.error ? data.error : "中断失败", true);
    return;
  }
  setResult(data.stopped ? "正在中断扫描…" : "当前没有进行中的扫描", !data.stopped);
  await pull();
};

// 扫描期间：允许切换页签/视图/筛选/打开详情，其余操作按钮统一拦截并置灰。
document.addEventListener("click", (e) => {
  if (!isScanBusy()) return;
  const btn = e.target.closest ? e.target.closest("button") : null;
  if (!btn) return;
  if (btn.closest("#mode-tabs") || btn.closest("#view-tabs") || btn.closest("#map-group") ||
      btn.id === "stop-scan" || btn.id === "close-detail" || btn.dataset.open) return;
  if (btn.closest("#modal")) return;
  e.preventDefault();
  e.stopPropagation();
  setResult("扫描进行中，操作项暂时禁用；可先继续查看或点「中断扫描」", true);
}, true);

el("clear-recent").onclick = async () => {
  const ok = await askConfirm({
    title: "清空最近使用的项目？",
    body: "苹果菜单「最近使用的项目」里的应用、文稿、服务器列表会全部清掉，" +
          "这和系统里的「清除菜单」是同一件事。<br><br>清空后无法恢复，但不会删除任何文件。",
    okLabel: "清空",
  });
  if (!ok) return;
  const res = await fetch("/api/clearRecentItems", { method: "POST" });
  const data = await res.json().catch(() => ({}));
  render();
  setResult(`已清空 ${data.removed || 0} 项最近使用记录`, false);
};

el("export-btn").onclick = async () => {
  const res = await fetch("/api/export", { method: "POST" });
  const data = await res.json();
  if (data && data.ok) {
    setResult(`清单已导出：${data.path}`, false);
  } else if (data && !data.cancelled) {
    setResult(data.error || "导出失败", true);
  }
};

el("scope").onclick = () => {
  localStorage.setItem(LARGE_QUICK_KEY, largeQuick() ? "0" : "1");
  render();
  scan();
};

document.querySelectorAll("#mode-tabs button").forEach((b) => {
  b.onclick = () => switchMode(b.dataset.mode);
});

document.querySelectorAll("#view-tabs button").forEach((b) => {
  b.onclick = () => {
    if (state.view === b.dataset.view) return;
    state.view = b.dataset.view;
    render();
  };
});

document.querySelectorAll("#map-group button").forEach((b) => {
  b.onclick = () => {
    if (state.mapGroup === b.dataset.group) return;
    state.mapGroup = b.dataset.group;
    render();
  };
});

// 动效样式只在主页设置一次；分布页跟随同一全局偏好。
window.addEventListener("cleargent:fx-change", (e) => {
  const fx = e.detail;
  if (!fx || fx === state.mapFx) return;
  state.mapFx = fx;
  if (state.view === "map") renderMap();
});

// 窗口尺寸变化时重排树图：方块是绝对定位的，不会跟着容器自动变
if (window.ResizeObserver) {
  const ro = new ResizeObserver(() => {
    if (state.view === "map") {
      clearTimeout(mapResize);
      mapResize = setTimeout(renderMap, 90);
    }
  });
  ro.observe(el("map"));
} else {
  window.addEventListener("resize", () => {
    if (state.view === "map") {
      clearTimeout(mapResize);
      mapResize = setTimeout(renderMap, 90);
    }
  });
}

el("empty-trash").onclick = emptyTrashFlow;
el("open-whitelist").onclick = openWhitelist;
el("open-history").onclick = openHistory;
el("space-history-btn").onclick = () => openSpaceHistory();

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
    const firstErr = Array.isArray(data.results) && data.results.length
      ? (data.results.find((r) => r && !r.ok && r.error) || {}).error
      : "";
    setResult(firstErr || data.error || "撤销失败", true);
  }
  await pull();
  render();
};

el("select-all").onclick = () => {
  const all = selectAllTargets();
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

/* ---------------- 拖动整窗 ---------------- */

// 顶部那一排是自绘标题栏：只要按在空白处（不是按钮/输入框/链接），
// 就把这次 mousedown 交回原生去拖窗。红黄绿是系统标题栏里的按钮，
// 点击根本不会传到这里，不用特殊处理。
const DRAG_BLOCKED = "button, input, textarea, select, a, label, [data-no-drag]";

function wireWindowDrag() {
  const header = document.querySelector("header");
  if (!header) return;
  const native = window.webkit && window.webkit.messageHandlers &&
                 window.webkit.messageHandlers.os;

  header.addEventListener("mousedown", (e) => {
    if (e.button !== 0) return;
    if (e.detail > 1) return;                 // 双击交给 click 判定，不在这里起拖
    if (e.target.closest(DRAG_BLOCKED)) return;
    e.preventDefault();                      // 断掉文字选中，拖动时标题不会变蓝
    if (!native) return;                     // 浏览器里调试时保持原样
    native.postMessage({ id: 0, path: "/api/drag", body: { clicks: e.detail || 1 } });
  });

  // 空白处双击 = 系统「双击标题栏」行为（默认缩放，可在系统设置里改成最小化）
  header.addEventListener("dblclick", (e) => {
    if (e.target.closest(DRAG_BLOCKED)) return;
    if (!native) return;
    native.postMessage({ id: 0, path: "/api/drag", body: { clicks: 2 } });
  });
}

wireWindowDrag();

/* ---------------- 启动 ---------------- */

// 原生检测到废纸篓变化时回调，立刻刷新出提示条
window.__onPending = function () {
  pull();
};

// 原生完成中断收尾后回调：提示并刷新为上次扫描结果
window.__scanStopped = function () {
  setResult("已中断扫描，已恢复上次扫描结果", false);
  pull();
};

// 原生改了状态（比如 Finder 服务把某个应用设为焦点）后叫前端重新拉一次
window.__pull = pull;

(async function boot() {
  await pull();
  // 页面加载不再自动扫描：原生只在「首次真正打开主界面且无缓存」时补一次，
  // 之后一律读缓存。想刷新点右上角「重新扫描」。
  // 这样每次开窗口都不会启动 python3 访问 TCC 保护目录、不会重复弹授权。
  await loadTrashInfo();
  await fetchSpaceHistory();
  setInterval(loadTrashInfo, 20000);
  schedule();
})();
