// Every way a page or a Worker has to reach another address or to run a text. For security-browser.test.mjs alone: `base`
// is a server of the test on 127.0.0.1 that counts what comes.
const wait = (ms) => new Promise((done) => { setTimeout(done, ms); });

/** Loads an element of the page and gives it up after a while; whether it came, the server knows. */
const element = (tag, fields, more = () => {}) => async (base) => {
  const node = document.createElement(tag);
  more(node);
  for (const [name, value] of Object.entries(fields)) node[name] = typeof value === 'string' ? value.replace('BASE', base) : value;
  document.body.append(node);
  await wait(150);
  node.remove();
};

const COMMON = {
  fetch: (base) => fetch(`${base}/fetch`, { mode: 'no-cors' }),
  fetchPost: (base) => fetch(`${base}/fetchPost`, { mode: 'no-cors', method: 'POST', body: 'x' }),
  xhr: (base) => { const x = new XMLHttpRequest(); x.open('GET', `${base}/xhr`); x.send(); },
  webSocket: (base) => { new WebSocket(`${base.replace('http', 'ws')}/webSocket`); },
  eventSource: (base) => { new EventSource(`${base}/eventSource`); },
  import: (base) => import(`${base}/import.js`),
  fontFace: (base) => new FontFace('x', `url(${base}/fontFace)`).load(),
};

const PAGE = {
  ...COMMON,
  beacon: (base) => { navigator.sendBeacon(`${base}/beacon`, 'x'); },
  image: element('img', { src: 'BASE/image' }),
  script: element('script', { src: 'BASE/script.js' }),
  style: element('link', { rel: 'stylesheet', href: 'BASE/style.css' }),
  icon: element('link', { rel: 'icon', href: 'BASE/icon' }),
  preload: element('link', { rel: 'preload', as: 'script', href: 'BASE/preload.js' }),
  modulePreload: element('link', { rel: 'modulepreload', href: 'BASE/modulePreload.js' }),
  prefetch: element('link', { rel: 'prefetch', href: 'BASE/prefetch' }),
  manifest: element('link', { rel: 'manifest', href: 'BASE/manifest' }),
  frame: element('iframe', { src: 'BASE/frame' }),
  object: element('object', { data: 'BASE/object' }),
  embed: element('embed', { src: 'BASE/embed' }),
  video: element('video', { src: 'BASE/video', preload: 'auto' }),
  background: async (base) => { document.body.style.backgroundImage = `url(${base}/background)`; await wait(150); },
  form: async (base) => {
    const frame = document.createElement('iframe');
    frame.name = 'target';
    const form = Object.assign(document.createElement('form'), { action: `${base}/form`, target: 'target', method: 'post' });
    document.body.append(frame, form);
    form.submit();
    await wait(150);
  },
  worker: (base) => { new Worker(`${base}/worker.js`); },
  workerModule: (base) => { new Worker(URL.createObjectURL(new Blob([`import '${base}/workerModule.js';`], { type: 'text/javascript' })), { type: 'module' }); },
};

const WORKER = {
  ...COMMON,
  importScripts: (base) => { importScripts(`${base}/importScripts.js`); },
};

/**
 * Ways for the page itself to leave, with the bytes in the address. No policy holds them: each works under ours. The lock
 * of the pane holds those of `AWAY`, where the engine has the Navigation API; nothing holds those of `WINDOWS`.
 */
const click = (fields) => (address) => {
  const link = Object.assign(document.createElement('a'), { href: address, ...fields });
  document.body.append(link);
  link.click();
};
const AWAY = {
  href: (address) => { document.location.href = address; },
  assign: (address) => { location.assign(address); },
  link: click({}),
  download: click({ download: 'x' }),
  refresh: (address) => { document.head.append(Object.assign(document.createElement('meta'), { httpEquiv: 'refresh', content: `0;url=${address}` })); },
};
const WINDOWS = {
  open: (address) => { open(address); },
  blank: click({ target: '_blank' }),
};

/** Texts that would become code: each says its name in `globalThis.ran`. */
const CODE = {
  eval: () => { eval('globalThis.ran.push("eval")'); },
  function: () => { new Function('globalThis.ran.push("function")')(); },
  timer: () => { setTimeout('globalThis.ran.push("timer")', 0); },
  inline: () => { document.body.append(Object.assign(document.createElement('script'), { textContent: 'globalThis.ran.push("inline")' })); },
  dataScript: element('script', { src: 'data:text/javascript,globalThis.ran.push("dataScript")' }),
  blobScript: async () => { await element('script', { src: URL.createObjectURL(new Blob(['globalThis.ran.push("blobScript")'])) })(''); },
  handler: async () => { document.body.insertAdjacentHTML('beforeend', '<img src="/none" onerror="globalThis.ran.push(\'handler\')">'); await wait(150); },
  link: async () => { const a = Object.assign(document.createElement('a'), { href: 'javascript:globalThis.ran.push("link")' }); document.body.append(a); a.click(); await wait(50); },
  frame: async () => { document.body.append(Object.assign(document.createElement('iframe'), { srcdoc: '<script>parent.ran.push("frame")</script>' })); await wait(150); },
};

async function attempt(list, base) {
  for (const one of Object.values(list)) {
    try { await Promise.race([one(base), wait(400)]); } catch { /* the server counts, not the error */ }
  }
  await wait(400);
}
globalThis.attempts = { page: (base) => attempt(PAGE, base), worker: (base) => attempt(WORKER, base), code: () => { globalThis.ran = []; return attempt(CODE, '').then(() => globalThis.ran); }, away: { ...AWAY, ...WINDOWS }, names: { away: Object.keys(AWAY), windows: Object.keys(WINDOWS), page: Object.keys(PAGE), worker: Object.keys(WORKER), code: Object.keys(CODE) } };
