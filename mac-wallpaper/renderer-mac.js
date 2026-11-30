(() => {
  'use strict';
  // Mac 版 ChatGPT（原 Codex）專用的簡化 renderer。
  // Windows 版 renderer.js 依賴 CSS 模組雜湊類名（_MainContentSurface_xxxx_2），
  // Mac 版沒有這類名稱，所以這裡改用穩定的 data-app-shell-* 屬性辨識版面。
  // 對外介面與 Windows 版相同：window.__codexDragonWallpaperV1、#codex-dragon-file-v1、attach()/status()/dispose()。
  // 只在本機播放影片；不連網、不讀對話文字、不存資料。
  const key = '__codexDragonWallpaperV1';
  if (window[key] && typeof window[key].dispose === 'function') window[key].dispose();
  const stageId = 'codex-dragon-stage-v1', fileId = 'codex-dragon-file-v1', styleId = 'codex-dragon-style-v1';
  if ([stageId, fileId, styleId].some(id => document.getElementById(id))) return { ok: false, code: 'element-conflict' };
  const root = document.getElementById('root');
  if (!root || !document.body) return { ok: false, code: 'unsupported-layout', layoutReason: 'root-missing' };

  const marker = 'data-codex-dragon-background';
  const clearAttr = 'data-codex-dragon-clear';
  const glassAttr = 'data-codex-dragon-glass';
  const pseudoAttr = 'data-codex-dragon-clear-pseudo';
  const style = document.createElement('style');
  style.id = styleId;
  style.textContent = `
#${stageId} { position: fixed; inset: 0; z-index: -1; pointer-events: none; overflow: hidden; contain: strict; }
#${stageId}[hidden] { display: none !important; }
#${stageId} video { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover; opacity: 0; transition: opacity .8s ease; }
#${stageId}[data-ready="true"] video { opacity: 1; }
#${stageId}::after { content: ""; position: absolute; inset: 0; background: var(--dragon-dim, rgb(0 0 0 / 28%)); }
html[${marker}="v1"], html[${marker}="v1"] body { background: transparent !important; }
html[${marker}="v1"] #root { position: relative; isolation: isolate; }
html[${marker}="v1"] #root main[data-app-shell-main-surface],
html[${marker}="v1"] #root [data-app-shell-surface-backing],
html[${marker}="v1"] [${clearAttr}] { background-color: transparent !important; background-image: none !important; }
html[${marker}="v1"] [${pseudoAttr}]::before, html[${marker}="v1"] [${pseudoAttr}]::after { background-color: transparent !important; background-image: none !important; }
html[${marker}="v1"] [${glassAttr}] {
  background-color: color-mix(in srgb, var(--dragon-glass-base, #1d1e2c) 45%, transparent) !important;
  background-image: none !important;
  -webkit-backdrop-filter: blur(14px) saturate(1.1); backdrop-filter: blur(14px) saturate(1.1);
}
html[${marker}="v1"] #root [data-app-shell-titlebar], html[${marker}="v1"] #root [data-app-shell-main-titlebar] { text-shadow: 0 1px 2px rgb(0 0 0 / 35%); }
@media (prefers-reduced-motion: reduce) { #${stageId} video { transition: none; } }
`;
  const stage = document.createElement('div');
  stage.id = stageId; stage.hidden = true; stage.setAttribute('aria-hidden', 'true');
  const video = document.createElement('video');
  video.muted = true; video.defaultMuted = true; video.loop = true; video.playsInline = true;
  video.preload = 'auto'; video.controls = false; video.tabIndex = -1; video.setAttribute('aria-hidden', 'true');
  stage.appendChild(video);
  const input = document.createElement('input');
  input.type = 'file'; input.id = fileId; input.accept = 'video/mp4'; input.multiple = true;
  input.hidden = true; input.tabIndex = -1; input.setAttribute('aria-hidden', 'true');

  let attached = false, disposed = false, playing = false, code = 'idle', layoutReason = 'not-checked';
  let objectUrl = null, scanTimer = null, observer = null, scanQueued = false;
  const touched = new Set();

  // 版面辨識：只看結構屬性，不看文字。
  function activeMain() {
    const mains = Array.from(root.querySelectorAll('main[data-app-shell-main-surface]'))
      .filter(m => !m.closest('[data-app-shell-active-page="false"]'));
    return mains.length === 1 ? mains[0] : null;
  }
  function layoutSupported() {
    if (!root.isConnected) { layoutReason = 'root-missing'; return false; }
    const frame = root.querySelector('[data-app-shell-frame="true"]');
    if (!frame && !activeMain()) { layoutReason = 'no-shell'; return false; }
    layoutReason = 'ready'; return true;
  }

  // 支援 rgb()/rgba()，以及 Tailwind v4 常見的 oklch()/oklab()/lab()/color(srgb …) 等格式。
  function opaque(color) {
    const c = String(color || '').trim();
    if (!c || c === 'transparent' || c === 'none') return false;
    const m = /^[a-z-]+\((.*)\)$/i.exec(c);
    if (!m) return true;
    const body = m[1];
    let alpha = 1;
    if (body.includes('/')) alpha = parseFloat(body.split('/').pop());
    else if (/^rgba|^hsla/i.test(c)) { const parts = body.split(','); if (parts.length >= 4) alpha = parseFloat(parts[3]); }
    if (/%\s*$/.test(body.split('/').pop()) && body.includes('/')) alpha = alpha / 100;
    return !(alpha <= 0.02);
  }
  const skipSelector = [
    '[role="dialog"]', '[role="menu"]', '[role="listbox"]', '[role="tooltip"]', '[popover]',
    '[data-radix-popper-content-wrapper]', 'input', 'textarea', 'button', 'select', '[contenteditable="true"]',
    'pre', 'code', 'img', 'video', 'canvas', 'svg',
  ].join(',');
  const glassSelector = '[data-app-shell-left-panel-appearance], #app-shell-sidebar, nav[data-app-navigation-rail], [data-composer-surface-variant]';
  function paints(cs) { return opaque(cs.backgroundColor) || (cs.backgroundImage && cs.backgroundImage !== 'none'); }
  function pseudoPaints(el) {
    for (const p of ['::before', '::after']) {
      const cs = getComputedStyle(el, p);
      if (cs.content && cs.content !== 'none' && paints(cs)) return true;
    }
    return false;
  }
  function insideGlass(el) { const g = el.parentElement && el.parentElement.closest('[' + glassAttr + ']'); return !!g && g !== el; }

  // 讓「大面積、不透明」的外殼背景變透明；側欄與輸入框改成毛玻璃，保持文字可讀。
  function scan() {
    scanQueued = false;
    if (!attached || disposed) return;
    const vw = window.innerWidth, vh = window.innerHeight, area = vw * vh;
    const walk = (node, depth) => {
      if (depth > 80 || node.id === stageId) return;
      for (const el of node.children) {
        if (el.id === stageId || el.matches(skipSelector)) continue;
        const r = el.getBoundingClientRect();
        const big = r.width * r.height;
        if (big < area * 0.04 && !el.hasAttribute('data-app-shell-surface-backing')) continue; // 小元件不動
        const glass = el.matches(glassSelector);
        if (!touched.has(el)) {
          const cs = getComputedStyle(el);
          if (glass && opaque(cs.backgroundColor)) {
            el.style.setProperty('--dragon-glass-base', cs.backgroundColor);
            el.setAttribute(glassAttr, ''); touched.add(el);
          } else if (!glass && (big >= area * 0.10 || insideGlass(el) || el.hasAttribute('data-app-shell-surface-backing'))) {
            if (paints(cs)) { el.setAttribute(clearAttr, ''); touched.add(el); }
            if (pseudoPaints(el)) { el.setAttribute(pseudoAttr, ''); touched.add(el); }
          }
        }
        walk(el, depth + 1);
      }
    };
    walk(root, 0);
    for (const el of Array.from(touched)) if (!el.isConnected) touched.delete(el);
  }
  // 診斷：列出仍然不透明、面積夠大的區塊（只回傳標籤、data-app-shell 屬性、顏色與面積，不含文字）。
  function audit() {
    const vw = window.innerWidth, vh = window.innerHeight, area = vw * vh, out = [];
    const describe = el => {
      const attrs = Array.from(el.attributes).filter(a => a.name.startsWith('data-app-shell') || a.name === 'aria-hidden' || a.name === 'role')
        .map(a => a.name.replace('data-app-shell-', '') + '=' + a.value).join(' ');
      const r = el.getBoundingClientRect();
      const mine = [clearAttr, glassAttr, pseudoAttr].filter(a => el.hasAttribute(a)).map(a => a.replace('data-codex-dragon-', '')).join(' ');
      return { tag: el.tagName.toLowerCase(), attrs, mine, cls: String(el.className || '').slice(0, 160),
        bg: getComputedStyle(el).backgroundColor, before: getComputedStyle(el, '::before').backgroundColor,
        after: getComputedStyle(el, '::after').backgroundColor,
        rect: [Math.round(r.left), Math.round(r.top), Math.round(r.width), Math.round(r.height)], cover: +(r.width * r.height / area).toFixed(2) };
    };
    const walk = (node, depth) => {
      if (depth > 80 || out.length > 40) return;
      for (const el of node.children) {
        if (el.id === stageId) continue;
        const r = el.getBoundingClientRect();
        if (r.width * r.height < area * 0.10) continue;
        const cs = getComputedStyle(el);
        if (!el.hasAttribute(glassAttr) && (paints(cs) || pseudoPaints(el))) out.push(describe(el));
        walk(el, depth + 1);
      }
    };
    walk(root, 0);
    // 主畫面中央的元素堆疊（由上到下）
    const stack = document.elementsFromPoint(Math.round(vw * 0.68), Math.round(vh * 0.35)).slice(0, 40).map(describe);
    return { stillOpaque: out, centerStack: stack, viewport: [vw, vh] };
  }
  function queueScan() { if (!scanQueued) { scanQueued = true; requestAnimationFrame(scan); } }
  function unscan() {
    for (const el of touched) { el.removeAttribute(clearAttr); el.removeAttribute(glassAttr); el.removeAttribute(pseudoAttr); el.style.removeProperty('--dragon-glass-base'); }
    touched.clear();
  }

  function hidden() { return document.hidden || document.visibilityState === 'hidden'; }
  function resume() {
    if (!attached || disposed || hidden()) return;
    const p = video.play();
    if (p && p.then) p.then(() => { playing = true; code = 'playing'; }, () => { playing = false; code = 'play-rejected'; });
  }
  function onVisibility() { if (hidden()) { video.pause(); playing = false; code = 'paused'; } else resume(); }
  function onReady() { stage.setAttribute('data-ready', 'true'); }
  function onError() { code = 'media-error'; playing = false; }

  async function attach() {
    if (disposed) return { ok: false, code: 'disposed' };
    if (attached) return { ok: false, code: 'already-attached' };
    if (!layoutSupported()) { code = 'unsupported-layout'; return { ok: false, code, layoutReason }; }
    const file = input.files && input.files[0];
    if (!file || file.name !== 'dragon-wallpaper-ambient-2k-144fps.mp4' || file.type !== 'video/mp4' || file.size <= 0 || file.size > 256 * 1024 * 1024) {
      code = 'invalid-file'; return { ok: false, code };
    }
    attached = true; code = 'loading';
    root.insertBefore(stage, root.firstChild);
    stage.hidden = false;
    document.documentElement.setAttribute(marker, 'v1');
    objectUrl = URL.createObjectURL(file);
    video.src = objectUrl;
    video.load();
    scan();
    observer = new MutationObserver(queueScan);
    observer.observe(root, { childList: true, subtree: true });
    window.addEventListener('resize', queueScan);
    scanTimer = setInterval(queueScan, 3000);
    resume();
    return { ok: true, code: 'loading' };
  }
  function status() {
    layoutSupported();
    return { attached, disposed, playing: playing && !video.paused, code, layoutReason, layoutSupported: layoutReason === 'ready',
      videoWidth: video.videoWidth, videoHeight: video.videoHeight, clearedSurfaces: touched.size,
      mediaTimeMs: Math.floor((video.currentTime || 0) * 1000) };
  }
  function pause() { video.pause(); playing = false; code = 'paused'; return { ok: true, code }; }
  function reveal() { resume(); return { ok: true, code }; }
  function dispose() {
    if (disposed) return;
    disposed = true; attached = false; code = 'disposed';
    if (observer) observer.disconnect();
    if (scanTimer) clearInterval(scanTimer);
    window.removeEventListener('resize', queueScan);
    document.removeEventListener('visibilitychange', onVisibility);
    window.removeEventListener('pagehide', dispose);
    try { video.pause(); video.removeAttribute('src'); video.load(); } catch {}
    if (objectUrl) URL.revokeObjectURL(objectUrl);
    unscan();
    document.documentElement.removeAttribute(marker);
    stage.remove(); input.remove(); style.remove();
    if (window[key] === api) delete window[key];
  }
  const api = Object.freeze({ attach, status, pause, reveal, dispose, audit, flavor: 'mac-simple-3' });
  video.addEventListener('loadeddata', onReady);
  video.addEventListener('error', onError);
  document.addEventListener('visibilitychange', onVisibility);
  window.addEventListener('pagehide', dispose);
  document.head.appendChild(style);
  document.body.appendChild(input);
  window[key] = api;
  return { ok: true, code: 'installed' };
})();
