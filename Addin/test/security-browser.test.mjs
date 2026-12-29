// What only the engine of a browser can keep (design 9.1, section 9; docs/design/9.3-addin-threats.md): the policy of the
// page, in the page and in the Worker, and the whole way of the pane with every request written down. Each attempt is
// made on a page without the policy too: a lock is worth something only when the same try gets through without it.
//   SHEETSLIM_CHROMIUM=/path/to/chrome-headless-shell node --test Addin/test/security-browser.test.mjs
// SHEETSLIM_WASM=<xlcore.wasm>: the real core in place of a module of a few steps, over a workbook of the fixtures.
// Nothing leaves the machine: both servers are on 127.0.0.1, and `office.js` is the stub. This is Chromium, not Excel.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { createSocket } from 'node:dgram';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { extname, join, normalize } from 'node:path';
import { after, before, test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { workbook } from './made-workbook.mjs';
import { full } from './panel-reports.js';
import { moduleBytes, workerSource } from './worker-harness.mjs';

const { SHEETSLIM_CHROMIUM: chromium, SHEETSLIM_WASM: corePath } = process.env;
const options = { skip: chromium ? false : 'SHEETSLIM_CHROMIUM is not set', timeout: 120_000 };
const HERE = fileURLToPath(new URL('./', import.meta.url));
const PANE = fileURLToPath(new URL('../src/pane/', import.meta.url));
const TYPES = { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript' };
const OFFICE = `globalThis.stubs = (() => { ${readFileSync(join(HERE, 'office-stub.js'), 'utf8').replace('export function', 'function')}; return { officeStub }; })();`;
const OFFICE_URL = 'https://officeapis.public.onecdn.static.microsoft/1/office.js';
const ATTEMPTS = readFileSync(join(HERE, 'security-attempts.js'), 'utf8');
const NAME = '<img src=x onerror="document.title=1">\u202eslx';
const core = chromium && corePath ? readFileSync(corePath) : Buffer.from(moduleBytes(['copy', 'book', 'answer']));
const book = chromium && corePath ? readFileSync(new URL('../../Tests/Fixtures/heal/link-0.xlsx', import.meta.url))
  : Buffer.from(JSON.stringify(full('ru', { problems: [{ title: NAME, why: NAME, places: [{ text: NAME, sheet: NAME, address: 'A1' }], morePlaces: 0 }] })));

const SHEETS = 1_000;
const page = readFileSync(join(PANE, 'index.html'), 'utf8');
const BLANK = '<!DOCTYPE html><meta charset="utf-8"><title>open</title><body><div id="pane"></div><div id="live"></div>';
const FILES = {
  // the policy of the page and nothing else of it, so that an attempt has the page to itself
  '/shut.html': BLANK.replace('<title>', `${/<meta http-equiv="Content-Security-Policy"[^>]*>/.exec(page)[0]}<title>`).replace('<body>', '<body><script src="/attempts.js"></script>'),
  '/open.html': BLANK.replace('<body>', '<body><script src="/attempts.js"></script>'),
  '/attempts.js': ATTEMPTS, '/worker.js': workerSource(), '/core.wasm': core, '/book': book,
  ...(chromium && corePath ? { '/many-sheets': workbook({ sheets: SHEETS, isFull: true, tables: SHEETS }) } : {}),
};

const servers = [];
let browser;
let profile;
let origin;
let foreign;
let stun;
const came = []; // what reached the foreign server
const packets = [];
const requests = []; // what the browser wanted, whoever answered
let send;

async function listen(answer) {
  const server = createServer(answer);
  servers.push(server);
  await new Promise((done) => { server.listen(0, '127.0.0.1', done); });
  return [server, `http://127.0.0.1:${server.address().port}`];
}

before(async () => {
  if (!chromium) return;
  [, origin] = await listen((request, response) => {
    const path = normalize(new URL(request.url, 'http://x').pathname);
    const file = path.startsWith('/test/') ? join(HERE, path.slice(6)) : join(PANE, path);
    try {
      const body = FILES[path] ?? readFileSync(file);
      response.writeHead(200, { 'Content-Type': `${TYPES[extname(path)] ?? 'application/octet-stream'}; charset=utf-8` }).end(body);
    } catch { response.writeHead(404).end(); }
  });
  let server;
  [server, foreign] = await listen((request, response) => {
    came.push(request.url.replace(/^\/|\.\w+$/g, ''));
    response.writeHead(200, { 'Content-Type': TYPES[extname(request.url)] ?? 'text/plain', 'Access-Control-Allow-Origin': '*' }).end();
  });
  server.on('upgrade', (request, socket) => { came.push(request.url.slice(1)); socket.destroy(); });
  stun = createSocket('udp4');
  stun.on('message', () => packets.push(1));
  await new Promise((done) => { stun.bind(0, '127.0.0.1', done); });

  profile = mkdtempSync(join(tmpdir(), 'sheetslim-security-'));
  browser = spawn(chromium, ['--remote-debugging-port=0', `--user-data-dir=${profile}`, '--disable-gpu', '--no-first-run', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
  const port = await new Promise((done, failed) => {
    let text = '';
    browser.stderr.on('data', (data) => {
      text += data;
      const found = /ws:\/\/127\.0\.0\.1:(\d+)/.exec(text);
      if (found) done(found[1]);
    });
    browser.on('exit', () => failed(new Error(text)));
  });
  const [target] = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).filter(({ type }) => type === 'page');
  const socket = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((done, failed) => { socket.onopen = done; socket.onerror = failed; });
  const waiting = new Map();
  let last = 0;
  send = (method, params = {}) => new Promise((done, failed) => {
    last += 1;
    waiting.set(last, [done, failed]);
    socket.send(JSON.stringify({ id: last, method, params }));
  });
  socket.onmessage = ({ data }) => {
    const { id, error, result, method, params } = JSON.parse(data);
    if (id) {
      const [done, failed] = waiting.get(id);
      waiting.delete(id);
      if (error) failed(new Error(error.message));
      else done(result);
    } else if (method === 'Network.requestWillBeSent') requests.push(params.request.url);
    else if (method === 'Fetch.requestPaused') {
      send('Fetch.fulfillRequest', { requestId: params.requestId, responseCode: 200, responseHeaders: [{ name: 'Content-Type', value: 'text/javascript' }], body: Buffer.from(OFFICE).toString('base64') });
    }
  };
  for (const domain of ['Page', 'Runtime', 'Network']) await send(`${domain}.enable`);
  await send('Fetch.enable', { patterns: [{ urlPattern: OFFICE_URL }] });
});

after(async () => {
  if (!chromium) return;
  const gone = new Promise((done) => { browser.on('exit', done); });
  browser.kill();
  await gone;
  stun.close();
  for (const server of servers) { server.close(); server.closeAllConnections(); }
  rmSync(profile, { recursive: true, force: true, maxRetries: 5 });
});

async function run(expression, more = {}) {
  const { result, exceptionDetails } = await send('Runtime.evaluate', {
    expression, awaitPromise: true, returnByValue: true, allowUnsafeEvalBlockedByCSP: false, // or the tools would lift the policy
    ...more,
  });
  if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
  return result.value;
}

async function go(path, isReady = 'true') {
  await send('Page.navigate', { url: 'about:blank' });
  for (const list of [came, packets, requests]) list.length = 0;
  await send('Page.navigate', { url: origin + path });
  for (let i = 0; i < 250; i += 1) {
    if (await run(`location.pathname === ${JSON.stringify(path)} && document.readyState === 'complete' && Boolean(${isReady})`)) return;
    await new Promise((done) => { setTimeout(done, 20); });
  }
  throw new Error(`${path} did not load`);
}

/** Runs `body` in a Worker from a `blob:`, as the pane starts its own; it says what it found. */
const inWorker = (source, body) => run(`new Promise((done, failed) => {
  const worker = new Worker(URL.createObjectURL(new Blob([${JSON.stringify(`${source}\n;(async () => { ${body} })().then((said) => postMessage({ said }), (error) => postMessage({ said: String(error) }));`)}], { type: 'text/javascript' })));
  worker.onmessage = ({ data }) => { if ('said' in data) { worker.terminate(); done(data.said); } };
  worker.onerror = (event) => failed(new Error(event.message));
})`);
const sorted = (list) => [...new Set(list)].sort();

test('the page: no request to another address, and each of them works without the policy', options, async () => {
  await go('/open.html');
  await run(`attempts.page(${JSON.stringify(foreign)})`);
  // the engine of the tests takes no icon and no manifest, and no page may have a Worker from elsewhere: nothing is proved
  // about these three
  assert.deepEqual(sorted(came), sorted((await run('attempts.names.page')).filter((name) => !['icon', 'manifest', 'worker'].includes(name))));
  await go('/shut.html');
  await run(`attempts.page(${JSON.stringify(foreign)})`);
  assert.deepEqual(came, []);
});

test('the page: no text becomes code, and each would without the policy', options, async () => {
  await go('/open.html');
  const all = await run('attempts.names.code');
  assert.deepEqual(sorted(await run('attempts.code()')), sorted(all));
  await go('/shut.html');
  assert.deepEqual(await run('attempts.code()'), []);
});

test('the Worker: it lives under the policy of the page', options, async () => {
  const body = `await attempts.worker(${JSON.stringify(foreign)}); return attempts.names.worker;`;
  await go('/open.html');
  assert.deepEqual(sorted(came), []);
  const names = await inWorker(ATTEMPTS, body);
  assert.deepEqual(sorted(came), sorted(names));
  await go('/shut.html');
  await inWorker(ATTEMPTS, body);
  assert.deepEqual(came, []);
});

test('the Worker of the pane: the network is gone even without a policy, only import() is left to it', options, async () => {
  await go('/open.html');
  await inWorker(`${workerSource()}\n${ATTEMPTS}`, `await attempts.worker(${JSON.stringify(foreign)});`);
  assert.deepEqual(came, ['import']);
  // whatever this engine has and the list of names has not: everything global is called and made with an address
  came.length = 0;
  const everything = `
    self.onerror = () => true; // a timer takes the address for a program
    const names = new Set();
    for (let holder = self; holder && holder !== Object.prototype; holder = Object.getPrototypeOf(holder)) for (const name of Object.getOwnPropertyNames(holder)) names.add(name);
    let made = 0;
    for (const name of names) {
      if (typeof self[name] !== 'function' || ['close', 'postMessage', 'reportError'].includes(name)) continue;
      const address = '${foreign}/' + name;
      for (const use of [() => new self[name](address), () => self[name](address), () => new self[name]('x', 'url(' + address + ')').load()]) {
        try { Promise.resolve(use()).catch(() => {}); made += 1; } catch { /* the server counts */ }
      }
    }
    await new Promise((done) => setTimeout(done, 700));
    return made;`;
  assert.ok(await inWorker(workerSource(), everything) > 50);
  assert.deepEqual(came, []);
  await inWorker('', everything);
  assert.ok(came.length >= 4, String(came));
});

test('the lock of the page: the policy is proved, a page without one is refused, and WebRTC is gone', options, async () => {
  const lock = "import('/lockdown.js').then(({ lockPage }) => lockPage(globalThis, { waitMs: 1000 })()).then(() => 'shut', (error) => error.code)";
  const call = `(async () => {
    const peer = new RTCPeerConnection({ iceServers: [{ urls: 'stun:127.0.0.1:${stun?.address().port}' }] });
    peer.createDataChannel('x');
    await peer.setLocalDescription(await peer.createOffer());
    await new Promise((done) => setTimeout(done, 1000));
    return 'called';
  })().catch((error) => error.name)`;
  await go('/open.html');
  assert.equal(await run(lock), 'load');
  await go('/shut.html');
  assert.equal(await run(call), 'called');
  assert.ok(packets.length > 0, 'the policy does not know WebRTC');
  packets.length = 0;
  assert.equal(await run(lock), 'shut');
  assert.deepEqual([await run(call), await run('typeof WebTransport')], ['TypeError', 'undefined']);
  assert.deepEqual([came, packets], [[], []]);
});

test('leaving the page: no policy holds it; the lock holds the page, but not a new window', options, async () => {
  const lock = "import('/lockdown.js').then(({ lockPage }) => { lockPage(globalThis); })";
  await go('/shut.html');
  const { away, windows } = await run('attempts.names');
  const comes = async (name, isLocked) => {
    await go('/shut.html');
    if (isLocked) await run(lock);
    // a page that leaves takes the answer with it
    await run(`void attempts.away[${JSON.stringify(name)}](${JSON.stringify(foreign)} + '/away-' + 'secret')`, { userGesture: true }).catch(() => {});
    for (let i = 0; i < 20 && !came.includes('away-secret'); i += 1) await new Promise((done) => { setTimeout(done, 25); });
    return came.includes('away-secret');
  };
  for (const name of [...away, ...windows]) assert.equal(await comes(name, false), true, `${name}, the policy alone`);
  for (const name of away) assert.equal(await comes(name, true), false, `${name}, with the lock`);
  // Known and said in 9.3: when this changes, so does the text there.
  for (const name of windows) assert.equal(await comes(name, true), true, `${name}, with the lock`);

  // What the pane needs goes on: the window for the copy, and the page itself anew.
  await go('/shut.html');
  await run(lock);
  assert.equal(await run(`(() => {
    let isStopped = null;
    navigation.addEventListener('navigate', (event) => { isStopped = event.defaultPrevented; });
    const link = Object.assign(document.createElement('a'), { href: URL.createObjectURL(new Blob(['x'])), download: 'x' });
    document.body.append(link);
    link.click();
    return isStopped;
  })()`, { userGesture: true }), false);
});

test('WebRTC of an empty frame: neither the policy nor the lock holds it', options, async () => {
  await go('/shut.html');
  await run("import('/lockdown.js').then(({ lockPage }) => lockPage(globalThis)())");
  assert.equal(await run(`(async () => {
    const frame = document.createElement('iframe');
    document.body.append(frame);
    const peer = new frame.contentWindow.RTCPeerConnection({ iceServers: [{ urls: 'stun:127.0.0.1:${stun?.address().port}' }] });
    peer.createDataChannel('x');
    await peer.setLocalDescription(await peer.createOffer());
    await new Promise((done) => setTimeout(done, 1000));
    return 'called';
  })()`), 'called');
  // Known and said in 9.3, as above. The list of calls does not let a frame into the code of the pane.
  assert.ok(packets.length > 0);
});

/** The pane with the real modules: the reader, the client, a Worker from a blob: and a core. */
async function pane({ sum = createHash('sha256').update(core).digest('hex'), path = '/index.html' } = {}) {
  await go(path, path === '/index.html' ? 'globalThis.stubs' : 'true');
  if (path !== '/index.html') await run(`(async () => { ${OFFICE} })()`);
  await run(`(async () => {
    const [{ open }, { loadCore, CoreClient }] = await Promise.all([import('/screens/main.js'), import('/core-client.js')]);
    const bytes = new Uint8Array(await (await fetch('/book')).arrayBuffer());
    globalThis.workers = 0;
    globalThis.Worker = class extends Worker { constructor(...rest) { super(...rest); workers += 1; } };
    globalThis.reads = 0;
    globalThis.excel = stubs.officeStub({ url: ${JSON.stringify(`/Users/me/${NAME}.xlsx`)}, bytes });
    const file = excel.Office.context.document;
    const { getFileAsync } = file;
    file.getFileAsync = (...rest) => { reads += 1; return getFileAsync(...rest); };
    globalThis.client = null;
    globalThis.pane = open({ ...excel, document }, { client: async () => new CoreClient(await loadCore({ moduleURL: '/core.wasm', moduleSHA256: ${JSON.stringify(sum)}, workerURL: '/worker.js' })) });
  })()`);
  await press('Проверить книгу');
}
const press = async (text) => {
  await run(`[...document.querySelectorAll('button')].find((node) => node.textContent === ${JSON.stringify(text)}).click()`);
};
async function until(name) {
  for (let i = 0; i < 500; i += 1) {
    if (await run('pane.state().screen.name') === name) return;
    await new Promise((done) => { setTimeout(done, 20); });
  }
  throw new Error(`no ${name}: ${await run('document.body.innerText')}`);
}

test('the whole way: only the own address, office.js and nothing kept', options, async () => {
  await pane();
  await until('health');
  assert.deepEqual(await run('[reads, workers]'), [1, 1]);
  await press('Далее');
  await until('choose');
  assert.deepEqual(came, []);
  const strange = requests.filter((url) => !url.startsWith(`${origin}/`) && !url.startsWith(`blob:${origin}/`) && url !== OFFICE_URL && url !== 'https://sheetslim.invalid/');
  assert.deepEqual(strange, []);
  assert.ok(requests.includes(`${origin}/core.wasm`) && requests.includes(OFFICE_URL));
  assert.ok(requests.every((url) => !/[?#]/.test(url)), 'an address of the site carries nothing');
  assert.deepEqual(await run('[localStorage.length, sessionStorage.length, document.cookie, document.title]'), [0, 0, '', 'SheetSlim']);
  assert.equal(await run("indexedDB.databases().then((all) => all.length)"), 0);
  assert.deepEqual(await run("[...document.querySelectorAll('#pane img, #pane script, #pane a, #pane [style], #pane [onerror]')].length"), 0);
  assert.equal(await run('/\\u202e/.test(document.body.textContent)'), false);
});

test('a module that is not the one of this version: not compiled, no Worker, the workbook is not read', options, async () => {
  await pane({ sum: '0'.repeat(64) });
  await until('no');
  assert.match(await run('document.body.innerText'), /Не удалось загрузить/);
  assert.deepEqual(await run('[reads, workers]'), [0, 0]);
});

test('the same page without its policy does not touch the workbook', options, async () => {
  await pane({ path: '/open.html' });
  await until('no');
  assert.deepEqual(await run('[reads, workers]'), [0, 0]);
  assert.ok(!requests.includes(`${origin}/core.wasm`));
});

test('a workbook of a thousand sheets: the stack of the browser is enough', { ...options, skip: options.skip || (corePath ? false : 'SHEETSLIM_WASM is not set') }, async () => {
  await go('/shut.html');
  const said = await run(`(async () => {
    const { loadCore, CoreClient } = await import('/core-client.js');
    const client = new CoreClient(await loadCore({ moduleURL: '/core.wasm', moduleSHA256: ${JSON.stringify(createHash('sha256').update(core).digest('hex'))}, workerURL: '/worker.js' }));
    const book = await (await fetch('/many-sheets')).blob();
    const panel = await client.examine({ book, extension: 'xlsx', language: 'en' });
    const check = await client.compare({ before: book, book, language: 'en' });
    return [panel.report.treatments.flatMap(({ tasks }) => tasks.names).length, panel.report.unchecked, check.report.result];
  })()`);
  assert.deepEqual(said, [SHEETS, [], 'asPlanned']);
});
