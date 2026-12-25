// Runs in every page before its own scripts. Adds what WKWebView leaves out (notifications, cookies for
// local files) and feeds the DevTools console and network panels.
(() => {
  const config = /*HV_CONFIG*/{};
  const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.hv;
  if (!handler || window.__hv) return;
  const isLocal = location.protocol === 'site:';
  const origin = location.protocol + '//' + location.host;
  const send = (type, data) => handler.postMessage(Object.assign({ type }, data));
  const define = (target, name, value) =>
    Object.defineProperty(target, name, { value, writable: true, configurable: true, enumerable: false });

  // ---- Batching: many log lines become one message, so logging in a loop stays cheap.
  let queue = [];
  let timer = 0;
  const flush = () => {
    timer = 0;
    if (!queue.length) return;
    const items = queue;
    queue = [];
    send('batch', { items }).catch(() => {});
  };
  const realSetTimeout = window.setTimeout.bind(window);
  const emit = item => {
    if (queue.length >= 2000) queue.shift();
    queue.push(item);
    if (!timer) timer = realSetTimeout(flush, 60);
  };
  addEventListener('pagehide', flush);

  // ---- Value formatting for the console
  const clip = (text, max = 20000) => (text.length > max ? text.slice(0, max) + '… (' + text.length + ' chars)' : text);
  const format = (value, depth = 0, seen = new Set()) => {
    if (typeof value === 'string') return depth ? JSON.stringify(value) : value;
    if (typeof value === 'function') return 'ƒ ' + (value.name || 'anonymous') + '()';
    if (typeof value === 'bigint') return value + 'n';
    if (value === null || typeof value !== 'object') return String(value);
    if (value instanceof Error) {
      const head = value.name + ': ' + value.message;
      return value.stack ? head + '\n' + value.stack : head;
    }
    if (value instanceof Element) return clip(value.cloneNode(false).outerHTML, 300);
    if (value instanceof Node) return value.nodeName;
    if (value instanceof Date) return isNaN(value) ? 'Invalid Date' : value.toISOString();
    if (value instanceof RegExp) return String(value);
    if (seen.has(value)) return '[Circular]';
    const name = value.constructor && value.constructor.name;
    if (depth > 3) return Array.isArray(value) ? '[…]' : (name || 'Object') + ' {…}';
    seen.add(value);
    const pad = '  '.repeat(depth + 1);
    const wrap = (open, parts, close) => {
      if (!parts.length) return open + close;
      const flat = parts.join(', ');
      return flat.length < 80 && !flat.includes('\n')
        ? open + ' ' + flat + ' ' + close
        : open + '\n' + parts.map(p => pad + p).join(',\n') + '\n' + '  '.repeat(depth) + close;
    };
    let out;
    const more = n => (n > 100 ? ['… ' + (n - 100) + ' more'] : []);
    if (Array.isArray(value) || ArrayBuffer.isView(value) && !(value instanceof DataView)) {
      const parts = Array.from(value.slice(0, 100), v => format(v, depth + 1, seen)).concat(more(value.length));
      out = (Array.isArray(value) ? '' : name + ' ') + wrap('[', parts, ']');
    } else if (value instanceof Map) {
      const parts = [...value].slice(0, 100).map(([k, v]) => format(k, depth + 1, seen) + ' => ' + format(v, depth + 1, seen));
      out = 'Map(' + value.size + ') ' + wrap('{', parts.concat(more(value.size)), '}');
    } else if (value instanceof Set) {
      const parts = [...value].slice(0, 100).map(v => format(v, depth + 1, seen));
      out = 'Set(' + value.size + ') ' + wrap('{', parts.concat(more(value.size)), '}');
    } else {
      const keys = Object.keys(value);
      const parts = keys.slice(0, 100).map(key => {
        let inner;
        try { inner = format(value[key], depth + 1, seen); } catch (e) { inner = '[Throws: ' + e + ']'; }
        return key + ': ' + inner;
      });
      out = (name && name !== 'Object' ? name + ' ' : '') + wrap('{', parts.concat(more(keys.length)), '}');
    }
    seen.delete(value);
    return out;
  };
  const formatAll = args => {
    args = [...args];
    if (typeof args[0] === 'string' && args.length > 1 && /%[sdifoOc]/.test(args[0])) {
      const template = args.shift().replace(/%([sdifoOc%])/g, (match, kind) => {
        if (kind === '%') return '%';
        if (!args.length) return match;
        const arg = args.shift();
        return kind === 'c' ? '' : kind === 'd' || kind === 'i' ? String(parseInt(arg)) : format(arg);
      });
      args.unshift(template);
    }
    return clip(args.map(a => format(a)).join(' '));
  };

  if (config.capture) {
    // ---- Console
    const log = (level, text, source) => emit({ kind: 'log', level, text, source: source || '', time: Date.now() });
    const hook = (name, level, transform) => {
      const original = console[name];
      console[name] = function (...args) {
        try {
          const text = transform ? transform(args) : formatAll(args);
          if (text !== null) log(level, text);
        } catch (e) { /* Logging must never break the page. */ }
        return original.apply(console, args);
      };
    };
    for (const name of ['log', 'info', 'warn', 'error', 'debug']) hook(name, name);
    hook('dir', 'log');
    hook('trace', 'log', args => formatAll(args) + '\n' + (new Error().stack || ''));
    hook('assert', 'error', args => (args[0] ? null : 'Assertion failed: ' + formatAll(args.slice(1))));
    hook('group', 'log', args => '▾ ' + formatAll(args));
    hook('groupCollapsed', 'log', args => '▸ ' + formatAll(args));
    hook('table', 'log', args => format(args[0]));
    const counts = {};
    hook('count', 'log', args => {
      const label = args.length ? String(args[0]) : 'default';
      counts[label] = (counts[label] || 0) + 1;
      return label + ': ' + counts[label];
    });
    const timers = {};
    hook('time', 'log', args => { timers[args[0] || 'default'] = performance.now(); return null; });
    hook('timeEnd', 'log', args => {
      const label = args[0] || 'default';
      if (!(label in timers)) return null;
      const elapsed = performance.now() - timers[label];
      delete timers[label];
      return label + ': ' + elapsed.toFixed(2) + ' ms';
    });

    addEventListener('error', event => {
      if (event instanceof ErrorEvent) {
        const text = event.error ? format(event.error) : event.message;
        log('error', 'Uncaught ' + text, (event.filename || '') + ':' + event.lineno + ':' + event.colno);
      } else if (event.target && event.target !== window) {
        log('error', 'Failed to load ' + event.target.localName + ': ' + (event.target.src || event.target.href || ''));
      }
    }, true);
    addEventListener('unhandledrejection', event => log('error', 'Unhandled promise rejection: ' + format(event.reason)));
    addEventListener('securitypolicyviolation', event =>
      log('error', 'Blocked by Content Security Policy (' + event.violatedDirective + '): ' + event.blockedURI));

    // ---- Network. Requests to the site itself are recorded natively, with real statuses and sizes.
    const isSiteURL = url => url.startsWith('site:');
    const textual = type => /text|json|xml|javascript|urlencoded|graphql/i.test(type || '');
    const describeBody = body => {
      if (body == null) return '';
      if (typeof body === 'string') return clip(body);
      if (body instanceof URLSearchParams) return clip(String(body));
      if (body instanceof FormData) return [...body].map(([k, v]) => k + '=' + (typeof v === 'string' ? v : '[file ' + v.name + ']')).join('\n');
      if (body instanceof Blob) return '[' + body.size + ' bytes]';
      if (body.byteLength !== undefined) return '[' + body.byteLength + ' bytes]';
      return '[stream]';
    };
    const originalFetch = window.fetch;
    define(window, '__hvFetch', originalFetch);
    window.fetch = function (input, init) {
      const isRequest = input instanceof Request;
      let url;
      try { url = new URL(isRequest ? input.url : input, document.baseURI).href; } catch (e) { url = String(input); }
      const useNative = config.bypassCORS && isLocal && /^https?:/.test(url);
      const started = Date.now();
      const promise = useNative ? nativeFetch(input, init) : originalFetch.apply(this, arguments);
      if (isSiteURL(url)) return promise;
      const entry = {
        kind: 'net', type: 'fetch', url, time: started,
        method: ((init && init.method) || (isRequest && input.method) || 'GET').toUpperCase(),
        requestBody: describeBody(init && init.body), requestHeaders: {},
      };
      try { entry.requestHeaders = Object.fromEntries(new Headers((init && init.headers) || (isRequest ? input.headers : {}))); } catch (e) { /* invalid headers reject below */ }
      promise.then(response => {
        entry.status = response.status;
        entry.duration = Date.now() - started;
        entry.responseHeaders = Object.fromEntries(response.headers);
        const type = response.headers.get('content-type');
        if (response.type === 'opaque' || !textual(type) || /event-stream/.test(type)) {
          entry.size = Number(response.headers.get('content-length')) || 0;
          return emit(entry);
        }
        return response.clone().text().then(text => {
          entry.size = text.length;
          entry.responseBody = clip(text, 200000);
          entry.duration = Date.now() - started;
          emit(entry);
        });
      }).catch(error => {
        entry.error = String(error && error.message || error);
        entry.duration = Date.now() - started;
        emit(entry);
      });
      return promise;
    };

    const XHR = XMLHttpRequest.prototype;
    const { open, send: xhrSend, setRequestHeader } = XHR;
    const pending = new WeakMap();
    XHR.open = function (method, url) {
      let full = String(url);
      try { full = new URL(url, document.baseURI).href; } catch (e) { /* open() reports it */ }
      pending.set(this, { kind: 'net', type: 'xhr', url: full, method: String(method).toUpperCase(), requestHeaders: {} });
      return open.apply(this, arguments);
    };
    XHR.setRequestHeader = function (name, value) {
      const entry = pending.get(this);
      if (entry) entry.requestHeaders[name] = String(value);
      return setRequestHeader.apply(this, arguments);
    };
    XHR.send = function (body) {
      const entry = pending.get(this);
      if (entry && !isSiteURL(entry.url)) {
        entry.time = Date.now();
        entry.requestBody = describeBody(body);
        this.addEventListener('loadend', () => {
          entry.status = this.status;
          entry.duration = Date.now() - entry.time;
          if (!this.status) entry.error = 'Request failed';
          entry.responseHeaders = Object.fromEntries(this.getAllResponseHeaders().trim().split(/\r?\n/)
            .filter(Boolean).map(line => [line.slice(0, line.indexOf(':')), line.slice(line.indexOf(':') + 1).trim()]));
          if (this.responseType === '' || this.responseType === 'text') {
            entry.size = this.responseText.length;
            entry.responseBody = clip(this.responseText, 200000);
          }
          emit(entry);
        }, { once: true });
      }
      return xhrSend.apply(this, arguments);
    };

    let navigationLogged = false;
    const observe = type => {
      try {
        new PerformanceObserver(list => {
          for (const e of list.getEntries()) {
            if (isSiteURL(e.name) || e.initiatorType === 'fetch' || e.initiatorType === 'xmlhttprequest') continue;
            if (type === 'navigation') {
              // Reported once when buffered and again after loading.
              if (navigationLogged) continue;
              navigationLogged = true;
            }
            emit({
              kind: 'net', type: type === 'navigation' ? 'document' : e.initiatorType || 'other', method: 'GET', url: e.name,
              status: e.responseStatus || 0, duration: e.duration, size: e.encodedBodySize || e.transferSize || 0,
              time: performance.timeOrigin + e.startTime,
            });
          }
        }).observe({ type, buffered: true });
      } catch (e) { /* Not supported on this iOS version. */ }
    };
    observe('navigation');
    observe('resource');
  }

  // ---- fetch() through the app, for local files only and only when switched on in Settings.
  const toBase64 = buffer => {
    const bytes = new Uint8Array(buffer);
    let binary = '';
    for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
    return btoa(binary);
  };
  async function nativeFetch(input, init) {
    const request = new Request(input, init);
    if (request.signal && request.signal.aborted) throw new DOMException('Aborted', 'AbortError');
    const body = /^(GET|HEAD)$/.test(request.method) ? null : toBase64(await request.arrayBuffer());
    let reply;
    try {
      reply = await send('fetch', { url: request.url, method: request.method, headers: Object.fromEntries(request.headers), body });
    } catch (e) {
      throw new TypeError(String(e && e.message || e));
    }
    const noBody = [101, 204, 205, 304].includes(reply.status);
    const bytes = noBody ? null : Uint8Array.from(atob(reply.body), c => c.charCodeAt(0));
    const response = new Response(bytes, { status: reply.status, headers: reply.headers });
    Object.defineProperty(response, 'url', { value: reply.url });
    return response;
  }
  if (!config.capture && config.bypassCORS && isLocal) {
    const originalFetch = window.fetch;
    window.fetch = function (input, init) {
      let url = '';
      try { url = new URL(input instanceof Request ? input.url : input, document.baseURI).href; } catch (e) { /* rejected below */ }
      return /^https?:/.test(url) ? nativeFetch(input, init) : originalFetch.apply(this, arguments);
    };
  }

  // ---- document.cookie for local files, which WebKit only offers to http(s) pages.
  if (isLocal) {
    const KEY = '__hv_cookies__';
    const read = () => {
      try {
        const all = JSON.parse(localStorage.getItem(KEY)) || {};
        for (const name in all) if (all[name].expires && all[name].expires <= Date.now()) delete all[name];
        return all;
      } catch (e) { return {}; }
    };
    Object.defineProperty(Document.prototype, 'cookie', {
      configurable: true,
      get: () => Object.entries(read()).map(([name, c]) => (name ? name + '=' : '') + c.value).join('; '),
      set: text => {
        const [pair, ...attributes] = String(text).split(';');
        const at = pair.indexOf('=');
        const name = at < 0 ? '' : pair.slice(0, at).trim();
        const cookie = { value: pair.slice(at + 1).trim() };
        for (const attribute of attributes) {
          const [key, ...rest] = attribute.trim().split('=');
          const value = rest.join('=');
          if (/^expires$/i.test(key) && cookie.expires === undefined) cookie.expires = Date.parse(value) || undefined;
          if (/^max-age$/i.test(key) && !isNaN(parseInt(value))) cookie.expires = Date.now() + parseInt(value) * 1000;
        }
        const all = read();
        if (cookie.expires !== undefined && cookie.expires <= Date.now()) delete all[name];
        else all[name] = cookie;
        try { localStorage.setItem(KEY, JSON.stringify(all)); } catch (e) { /* storage full */ }
      },
    });
  }

  // ---- Web Notifications, delivered as iOS notifications
  let permission = (config.permissions && config.permissions[origin]) || 'default';
  const live = new Map();
  class HVNotification extends EventTarget {
    static get permission() { return permission; }
    static get maxActions() { return 0; }
    static async requestPermission(callback) {
      if (permission === 'default') permission = await send('notification.request');
      if (typeof callback === 'function') callback(permission);
      return permission;
    }
    constructor(title, options = {}) {
      if (!arguments.length) throw new TypeError('Not enough arguments');
      super();
      const id = options.tag ? 'tag:' + options.tag : Math.random().toString(36).slice(2) + Date.now().toString(36);
      const info = {
        title: String(title), body: String(options.body ?? ''), tag: String(options.tag ?? ''), icon: String(options.icon ?? ''),
        silent: !!options.silent, data: options.data ?? null, lang: '', dir: 'auto', badge: '', timestamp: options.timestamp ?? Date.now(),
      };
      for (const key in info) Object.defineProperty(this, key, { value: info[key], enumerable: true });
      Object.defineProperty(this, 'id', { value: id });
      for (const name of ['click', 'show', 'close', 'error']) {
        this['on' + name] = null;
        this.addEventListener(name, event => { if (typeof this['on' + name] === 'function') this['on' + name](event); });
      }
      // Extension: `showAt` (epoch ms or Date) or `delay` (ms) lets iOS deliver it even if the app is closed.
      const delay = options.showAt !== undefined ? Number(options.showAt) - Date.now() : Number(options.delay) || 0;
      live.set(id, this);
      Promise.resolve()
        .then(() => {
          if (permission !== 'granted') throw new Error('Notification permission is ' + permission);
          return send('notification.show', { id, title: info.title, body: info.body, silent: info.silent, delay: Math.max(0, delay) });
        })
        .then(() => this.dispatchEvent(new Event('show')), () => { live.delete(id); this.dispatchEvent(new Event('error')); });
    }
    close() {
      if (!live.delete(this.id)) return;
      send('notification.close', { id: this.id }).catch(() => {});
      this.dispatchEvent(new Event('close'));
    }
  }
  Object.defineProperty(HVNotification, 'name', { value: 'Notification' });
  define(window, 'Notification', HVNotification);

  define(window, '__hv', Object.freeze({
    clicked(id) {
      const notification = live.get(id);
      if (notification) notification.dispatchEvent(new Event('click', { cancelable: true }));
    },
    async run(code) {
      const evaluate = window.eval;
      let value;
      if (/\bawait\b/.test(code)) {
        let run;
        try { run = evaluate('(async () => (' + code + '\n))'); } catch (e) { run = evaluate('(async () => {' + code + '\n})'); }
        value = await run();
      } else {
        value = await evaluate(code);
      }
      return typeof value === 'string' ? JSON.stringify(value) : clip(format(value));
    },
  }));
})();
