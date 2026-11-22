/* 原生桥接：把 /api/* 请求转发给原生外壳，不需要本地 HTTP 服务。
   在普通浏览器里打开时自动退化为真实 fetch，便于单独调试界面。 */
(function () {
  const handlers = window.webkit && window.webkit.messageHandlers;
  const native = handlers && handlers.os;
  if (!native) return;

  const pending = new Map();
  let seq = 0;

  window.__nativeResolve = function (id, payload) {
    const resolve = pending.get(id);
    if (!resolve) return;
    pending.delete(id);
    resolve(payload);
  };

  const fallback = window.fetch ? window.fetch.bind(window) : null;

  window.fetch = function (input, init) {
    const url = typeof input === "string" ? input : (input && input.url) || "";
    if (url.indexOf("/api/") !== 0) {
      return fallback ? fallback(input, init) : Promise.reject(new Error("fetch 不可用"));
    }

    let body = {};
    if (init && init.body) {
      try { body = JSON.parse(init.body); } catch (e) { body = {}; }
    }

    return new Promise(function (resolve) {
      const id = ++seq;
      pending.set(id, function (payload) {
        resolve({ ok: true, json: function () { return Promise.resolve(payload); } });
      });
      native.postMessage({ id: id, path: url, body: body });
    });
  };
})();
