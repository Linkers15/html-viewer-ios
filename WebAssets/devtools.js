// Runs in an isolated world: it shares the page's DOM and storage, but the page cannot see or tamper with it.
var __dt = (() => {
  const COOKIES = '__hv_cookies__';
  let nextId = 1;
  const byId = new Map();
  const ids = new WeakMap();
  const idOf = node => {
    let id = ids.get(node);
    if (!id) {
      id = nextId++;
      ids.set(node, id);
      byId.set(id, new WeakRef(node));
    }
    return id;
  };
  const nodeOf = id => {
    const node = byId.get(id) && byId.get(id).deref();
    if (!node || !node.isConnected) throw new Error('This element is no longer in the page.');
    return node;
  };
  const kids = node => [...(node.shadowRoot ? [node.shadowRoot] : []), ...node.childNodes].filter(child =>
    child.id !== '__hv_highlight' &&
    (child.nodeType === 1 || child.nodeType === 8 || child.nodeType === 11 || (child.nodeType === 3 && child.data.trim())));
  const describe = node => ({
    id: idOf(node),
    type: node.nodeType,
    name: node.nodeType === 1 ? node.localName : node.nodeType === 11 ? '#shadow-root' : node.nodeName,
    text: node.nodeType === 3 || node.nodeType === 8 ? node.data.trim().slice(0, 500) : '',
    attributes: node.nodeType === 1 ? [...node.attributes].map(a => ({ name: a.name, value: a.value.slice(0, 2000) })) : [],
    childCount: kids(node).length,
  });

  let box;
  const highlight = node => {
    if (box) box.remove();
    box = null;
    if (!node || !node.getBoundingClientRect) return;
    const r = node.getBoundingClientRect();
    box = document.createElement('div');
    box.id = '__hv_highlight';
    box.style.cssText = `all:initial;position:fixed;pointer-events:none;z-index:2147483647;left:${r.left}px;top:${r.top}px;` +
      `width:${r.width}px;height:${r.height}px;background:rgba(80,140,255,.3);outline:2px solid rgb(60,120,255)`;
    document.documentElement.appendChild(box);
  };
  const pathTo = node => {
    const path = [];
    for (let n = node; n && n !== document; n = n.parentNode || n.host) path.unshift(idOf(n));
    return path;
  };

  let cancelPick = null;
  const pick = () => new Promise(resolve => {
    if (cancelPick) cancelPick();
    const types = ['touchstart', 'touchend', 'pointerdown', 'pointerup', 'mousedown', 'mouseup', 'click'];
    const finish = result => {
      for (const type of types) window.removeEventListener(type, handle, true);
      cancelPick = null;
      resolve(result);
    };
    const handle = event => {
      event.preventDefault();
      event.stopImmediatePropagation();
      if (event.type !== 'click') return highlight(event.target);
      finish(pathTo(event.composedPath()[0]));
    };
    cancelPick = () => finish([]);
    // touchstart must not be cancelled, or WebKit never sends the click that ends the pick.
    for (const type of types) if (!type.startsWith('touch')) window.addEventListener(type, handle, { capture: true });
  });

  const STYLES = ['display', 'position', 'width', 'height', 'margin', 'padding', 'border', 'color', 'background-color', 'background-image',
    'font-family', 'font-size', 'font-weight', 'line-height', 'text-align', 'flex', 'flex-direction', 'justify-content', 'align-items',
    'gap', 'grid-template-columns', 'overflow', 'opacity', 'visibility', 'z-index', 'transform', 'transition', 'animation', 'box-shadow',
    'border-radius', 'box-sizing', 'pointer-events'];
  const matchedRules = node => {
    const found = [];
    const walk = rules => {
      for (const rule of rules) {
        try {
          if (rule.selectorText && node.matches(rule.selectorText)) found.push({ selector: rule.selectorText, css: rule.style.cssText });
          if (rule.cssRules && rule.cssRules.length && (!rule.media || matchMedia(rule.media.mediaText).matches)) walk(rule.cssRules);
        } catch (e) { /* unsupported selector */ }
      }
    };
    for (const sheet of document.styleSheets) {
      try { walk(sheet.cssRules); } catch (e) { /* cross-origin sheet */ }
    }
    return found.slice(0, 100);
  };

  // ---- Storage
  const area = kind => (kind === 'session' ? sessionStorage : localStorage);
  const readCookies = () => { try { return JSON.parse(localStorage.getItem(COOKIES)) || {}; } catch (e) { return {}; } };
  const writeCookies = all => localStorage.setItem(COOKIES, JSON.stringify(all));
  const request = r => new Promise((resolve, reject) => {
    r.onsuccess = () => resolve(r.result);
    r.onerror = () => reject(r.error);
    r.onblocked = () => reject(new Error('The page is still using this database. Reload the page and try again.'));
  });
  const withStore = async (name, store, mode, work) => {
    const db = await request(indexedDB.open(name));
    try {
      const tx = db.transaction(store, mode);
      const done = new Promise((resolve, reject) => { tx.oncomplete = resolve; tx.onabort = tx.onerror = () => reject(tx.error); });
      const result = await work(tx.objectStore(store));
      await done;
      return result;
    } finally {
      db.close();
    }
  };
  const show = value => {
    if (value === undefined) return 'undefined';
    try {
      return JSON.stringify(value, (key, v) =>
        typeof v === 'bigint' ? v + 'n' : v instanceof Blob ? `[Blob ${v.size} bytes]` : v instanceof ArrayBuffer ? `[ArrayBuffer ${v.byteLength} bytes]`
          : v instanceof Map ? [...v] : v instanceof Set ? [...v] : v, 2);
    } catch (e) { return String(value); }
  };

  return {
    root: () => describe(document.documentElement),
    children: id => kids(nodeOf(id)).map(describe),
    highlight: id => { highlight(id ? nodeOf(id) : null); return true; },
    scrollTo: id => { nodeOf(id).scrollIntoView({ block: 'center' }); return true; },
    pick,
    cancelPick: () => { if (cancelPick) cancelPick(); highlight(null); return true; },
    html: id => { const n = nodeOf(id); return n.outerHTML ?? n.data ?? n.innerHTML ?? ''; },
    setHTML: (id, html) => {
      const node = nodeOf(id);
      if (node === document.documentElement) node.innerHTML = html.replace(/^\s*<html[^>]*>|<\/html>\s*$/gi, '');
      else if (node.nodeType === 1) node.outerHTML = html;
      else node.data = html;
      return true;
    },
    setAttribute: (id, name, value) => {
      if (value === null) nodeOf(id).removeAttribute(name); else nodeOf(id).setAttribute(name, value);
      return true;
    },
    remove: id => { nodeOf(id).remove(); highlight(null); return true; },
    details: id => {
      const node = nodeOf(id);
      const computed = getComputedStyle(node);
      const r = node.getBoundingClientRect();
      return {
        box: `${Math.round(r.width * 10) / 10} × ${Math.round(r.height * 10) / 10} at (${Math.round(r.left)}, ${Math.round(r.top)})`,
        computed: STYLES.map(name => ({ name, value: computed.getPropertyValue(name) })).filter(s => s.value),
        rules: matchedRules(node),
      };
    },

    storage: kind => Object.keys(area(kind)).filter(k => k !== COOKIES).sort().map(key => ({ key, value: area(kind).getItem(key) })),
    storageSet: (kind, key, value) => { area(kind).setItem(key, value); return true; },
    storageRemove: (kind, key) => { area(kind).removeItem(key); return true; },
    storageClear: kind => {
      const store = area(kind);
      for (const key of Object.keys(store)) if (key !== COOKIES) store.removeItem(key);
      return true;
    },
    cookies: () => Object.entries(readCookies()).filter(([, c]) => !c.expires || c.expires > Date.now())
      .map(([key, c]) => ({ key, value: c.value })),
    cookieSet: (key, value) => { const all = readCookies(); all[key] = Object.assign(all[key] || {}, { value }); writeCookies(all); return true; },
    cookieRemove: key => { const all = readCookies(); delete all[key]; writeCookies(all); return true; },
    cookieClear: () => { localStorage.removeItem(COOKIES); return true; },

    databases: async () => {
      const list = await indexedDB.databases();
      const result = [];
      for (const { name, version } of list) {
        const db = await request(indexedDB.open(name));
        result.push({ name, version, stores: [...db.objectStoreNames] });
        db.close();
      }
      return result;
    },
    records: (name, store) => withStore(name, store, 'readonly', async s => {
      const [keys, values] = await Promise.all([request(s.getAllKeys(null, 500)), request(s.getAll(null, 500))]);
      return keys.map((key, i) => ({ key: show(key), value: show(values[i]) }));
    }),
    recordPut: (name, store, key, value) => withStore(name, store, 'readwrite', async s => {
      const parsed = JSON.parse(value);
      await request(s.keyPath === null ? s.put(parsed, JSON.parse(key)) : s.put(parsed));
      return true;
    }),
    recordDelete: (name, store, index) => withStore(name, store, 'readwrite', async s => {
      const keys = await request(s.getAllKeys(null, 500));
      if (index < keys.length) await request(s.delete(keys[index]));
      return true;
    }),
    storeClear: (name, store) => withStore(name, store, 'readwrite', async s => { await request(s.clear()); return true; }),
    databaseDelete: async name => { await request(indexedDB.deleteDatabase(name)); return true; },

    source: () => (document.doctype ? new XMLSerializer().serializeToString(document.doctype) + '\n' : '') + document.documentElement.outerHTML,
    sources: () => {
      const seen = new Set();
      const add = (url, type) => (url && !seen.has(url) && /^(site|https?):/.test(url) ? (seen.add(url), [{ url, type }]) : []);
      return [
        ...add(location.href.split('#')[0], 'document'),
        ...[...document.querySelectorAll('link[rel~=stylesheet]')].flatMap(e => add(e.href, 'stylesheet')),
        ...[...document.scripts].flatMap(e => add(e.src, 'script')),
        ...[...document.querySelectorAll('iframe')].flatMap(e => add(e.src, 'frame')),
        ...[...document.images].flatMap(e => add(e.currentSrc || e.src, 'image')),
        ...performance.getEntriesByType('resource').flatMap(e => add(e.name, e.initiatorType || 'other')),
      ];
    },
    info: () => {
      const nav = performance.getEntriesByType('navigation')[0];
      const paint = performance.getEntriesByName('first-contentful-paint')[0];
      const ms = v => (v > 0 ? Math.round(v) + ' ms' : '–');
      const meta = [...document.querySelectorAll('meta[name], meta[property]')]
        .map(m => ({ name: m.getAttribute('name') || m.getAttribute('property'), value: m.content }));
      return [
        { title: 'Page', rows: [
          { name: 'Title', value: document.title }, { name: 'URL', value: location.href }, { name: 'Origin', value: location.origin },
          { name: 'Charset', value: document.characterSet }, { name: 'Mode', value: document.compatMode === 'CSS1Compat' ? 'Standards' : 'Quirks' },
          { name: 'Language', value: document.documentElement.lang || '–' }, { name: 'Elements', value: String(document.getElementsByTagName('*').length) },
          { name: 'Secure context', value: String(isSecureContext) } ] },
        { title: 'Performance', rows: [
          { name: 'Response', value: ms(nav && nav.responseEnd) }, { name: 'First contentful paint', value: ms(paint && paint.startTime) },
          { name: 'DOM ready', value: ms(nav && nav.domContentLoadedEventEnd) }, { name: 'Load', value: ms(nav && nav.loadEventEnd) },
          { name: 'Resources', value: String(performance.getEntriesByType('resource').length) } ] },
        { title: 'Viewport', rows: [
          { name: 'Window', value: innerWidth + ' × ' + innerHeight }, { name: 'Screen', value: screen.width + ' × ' + screen.height },
          { name: 'Pixel ratio', value: String(devicePixelRatio) },
          { name: 'Color scheme', value: matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light' } ] },
        { title: 'Browser', rows: [{ name: 'User agent', value: navigator.userAgent }] },
        { title: 'Meta tags', rows: meta },
      ];
    },
  };
})();
