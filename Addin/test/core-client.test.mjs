import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { test } from 'node:test';
import { SLICE_BYTES, readBook } from '../src/pane/book-reader.js';
import { CoreClient, CoreError, checkCheckReport, checkPanelReport, loadCore } from '../src/pane/core-client.js';
import { failed, fakeOffice, noise } from './excel-file-fake.mjs';
import { PANELS, checkReport, panelReport } from './panel-fixtures.js';
import { moduleBytes, moduleOf, spawner, workerSource } from './worker-harness.mjs';

const tasks = { names: [{ name: 'битое_1', sheet: 'Лист 1', isHidden: true }], styles: ['Старый'], rows: [{ sheet: 'Лист 1', first: 5, last: 9 }] };
const PANEL = Object.freeze({
  schema: 1, health: { kind: 'canHeal', title: 'Есть лишнее', text: '' }, totals: [], links: [], protectedSheets: ['Свод'],
  onlyApp: [], problems: [{ title: 'П', why: '', advice: '', places: [{ text: 'Лист 1, B7', sheet: 'Лист 1', address: 'B7', visibility: 'visible' }], morePlaces: 0 }],
  unchecked: [], opening: 'fine',
  treatments: [{ id: 'NAME-001.broken', title: 'Имена', warnings: [], isTickedByDefault: true, before: 3, removed: 1, isUndoable: true, tasks }],
});
const CHECK = Object.freeze({
  schema: 1, result: 'asPlanned', account: 'exact', removed: { names: 1, styles: 0, rows: 0 }, notRemoved: { names: [], styles: [], rows: [] },
  notRemovedCounts: { names: 0, styles: 0, rows: 0 }, recalculated: 0, differences: [], moreDifferences: 0,
});

const blob = (value) => new Blob([typeof value === 'string' || value instanceof Uint8Array ? value : JSON.stringify(value)]);
const answerWith = (file) => moduleOf(['copy', file, 'answer']);
const answersBook = answerWith('book');

function client(module, { limits, source = workerSource(), prelude } = {}) {
  const { spawn, log } = spawner({ prelude });
  return { log, client: new CoreClient({ module, workerSource: source }, { spawn, limits: { silenceMs: 20_000, ...limits } }) };
}
const examine = (at, book, more = {}) => at.client.examine({ book, extension: 'xlsx', language: 'ru', ...more });
const compare = (at, before, book, more = {}) => at.client.compare({ before, book, language: 'en', ...more });

/** The request fails so, and nothing is left behind it. */
async function fails(at, promise, code) {
  await assert.rejects(promise, (error) => {
    assert.equal(error.code, code, String(error));
    return true;
  });
  await Promise.all(at.log.threads);
  assert.deepEqual([at.log.alive, at.log.released], [0, at.log.started]);
}

test('a check: the bytes of the workbook reach the core, its answer comes back, the Worker is gone', async () => {
  const at = client(answersBook);
  const { report } = await examine(at, blob(PANEL));
  assert.deepEqual(report, PANEL);
  const again = await examine(at, blob({ ...PANEL, extra: { later: [1] } }));
  assert.deepEqual(again.report.extra, { later: [1] }, 'a field of a newer core stays');
  await Promise.all(at.log.threads);
  assert.deepEqual([at.log.started, at.log.alive, at.log.released], [2, 0, 2], 'a new Worker for every request');
});

test('the request is the one of the design', async () => {
  // the core answers with the request itself: not a report, so the answer is refused, but it can be overheard
  const heard = [];
  const { spawn } = spawner();
  const at = {};
  at.client = new CoreClient({ module: answerWith('request.json'), workerSource: workerSource() }, {
    spawn: (source) => {
      const made = spawn(source);
      const post = made.worker.postMessage;
      made.worker.postMessage = (message, transfer) => { heard.push(message); post(message, transfer); };
      return made;
    },
  });
  await assert.rejects(examine(at, blob('x'), { extension: null }), { code: 'badAnswer' });
  await assert.rejects(compare(at, blob('x'), blob('y'), { tasks }), { code: 'badAnswer' });
  const starts = heard.filter(({ type }) => type === 'start');
  assert.deepEqual(starts.map(({ request }) => JSON.parse(request)), [
    { schema: 1, want: 'panel', extension: null, language: 'ru' }, { schema: 1, want: 'check', language: 'en', tasks },
  ]);
  assert.deepEqual(starts.map(({ inputs }) => inputs), [['book'], ['before', 'book']]);
  assert.equal(heard[0].type, 'start', 'the module goes first, the bytes after it');
});

test('a comparison keeps the workbook "before" of the page whole', async () => {
  const bytes = noise(SLICE_BYTES + 10);
  const before = blob(bytes);
  const { report } = await compare(client(answersBook), before, blob(CHECK));
  assert.equal(report.result, 'asPlanned');
  assert.ok(Buffer.from(await before.arrayBuffer()).equals(bytes));
});

test('from Excel straight to the core', async () => {
  const padding = ' '.repeat(2 * SLICE_BYTES);
  const spaces = new TextEncoder().encode(`${JSON.stringify(PANEL)}${padding}`);
  spaces[SLICE_BYTES + 5] = 0x0a; // the slices of a real workbook differ
  const { office, log } = fakeOffice(spaces);
  const { report, read } = await examine(client(answersBook), (onChunk, signal) => readBook({ office, limit: 1e9, keep: true, onChunk, signal }));
  assert.deepEqual(report, PANEL);
  assert.deepEqual([read.size, read.blob.size, log.open], [spaces.length, spaces.length, 0]);
});

test('an error of Excel comes as it is, and the Worker is gone', async () => {
  const { office, log } = fakeOffice(noise(100), { slice: () => failed('Busy', 7) });
  const at = client(answersBook);
  await fails(at, examine(at, (onChunk, signal) => readBook({ office, limit: 1e9, onChunk, signal })), 'excel');
  assert.equal(log.open, 0);
  await fails(at, examine(at, (onChunk, signal) => readBook({ office, limit: 10, onChunk, signal })), 'tooLarge');
});

test('the Worker has no network before the module and the workbook come', async () => {
  const names = ['fetch', 'WebSocket', 'BroadcastChannel', 'importScripts', 'XMLHttpRequest'];
  const { spawn, log } = spawner({ prelude: 'self.XMLHttpRequest = class {};' });
  const probe = `self.postMessage({ type: 'probe', left: ${JSON.stringify(names)}.filter((name) => self[name] !== undefined) });`;
  const { worker } = spawn(`self.postMessage({ type: 'probe', left: ${JSON.stringify(names)}.filter((name) => self[name] !== undefined) });${workerSource()}${probe}`);
  const heard = [];
  await new Promise((done) => { worker.onmessage = ({ data }) => { heard.push(data); if (heard.length === 3) done(); }; });
  worker.terminate();
  await Promise.all(log.threads);
  assert.deepEqual(heard.map(({ type, left, stillThere }) => [type, left ?? stillThere]), [['probe', names], ['ready', []], ['probe', []]]);
});

test('a Worker that keeps the network gets neither the module nor a byte', async () => {
  const at = client(answersBook, { prelude: "Object.defineProperty(self, 'fetch', { value() {}, configurable: false, writable: false });" });
  let given = 0;
  await fails(at, examine(at, async (give) => { await give(new Uint8Array(5)); given += 1; }), 'load');
  assert.equal(given, 0);
});

test('a module that falls, ends with an error, or says nothing', async () => {
  const cases = [
    [moduleOf(['trap']), 'crashed'],
    [moduleOf(['copy', 'book', 'answer'], ['trap']), 'crashed'],
    [moduleOf(['copy', 'book', 'answer'], ['exit', 3]), 'crashed'],
    [moduleOf(['exit', 0]), 'badAnswer'],
    [new WebAssembly.Module(Uint8Array.of(0, 0x61, 0x73, 0x6d, 1, 0, 0, 0)), 'crashed'],
  ];
  for (const [module, code] of cases) {
    const at = client(module);
    await fails(at, examine(at, blob(PANEL)), code);
  }
  const hang = client(moduleOf(['hang']), { limits: { silenceMs: 1_500 } });
  await fails(hang, examine(hang, blob(PANEL)), 'silent');
});

test('no memory for the module', async () => {
  const at = client(answersBook, { source: workerSource("const WebAssembly = { instantiate() { throw new RangeError('Out of memory'); } };") });
  await fails(at, examine(at, blob(PANEL)), 'outOfMemory');
  // the core that gets no memory falls as with any other fault: what it has taken tells one from the other
  const pages = (megabytes) => (megabytes << 20) / 65_536;
  for (const [taken, code] of [[100, 'crashed'], [500, 'crashed'], [780, 'outOfMemory'], [1_023, 'outOfMemory']]) {
    const full = client(moduleOf(['grow', pages(taken)], ['trap']));
    await fails(full, examine(full, blob(PANEL)), code);
  }
  const refused = client(moduleOf(['trap']), { source: workerSource("WebAssembly.Memory.prototype.grow = () => { throw new RangeError('no'); };") });
  await fails(refused, examine(refused, blob(PANEL)), 'outOfMemory');
  const ended = client(moduleOf(['grow', pages(1_000)], ['exit', 3]));
  await fails(ended, examine(ended, blob(PANEL)), 'crashed');
});

test('a Worker that does not start, falls, or cannot be made', async () => {
  const falls = client(answersBook, { source: 'throw new Error("no");' });
  await fails(falls, examine(falls, blob(PANEL)), 'crashed');
  const mute = client(answersBook, { source: 'self.onmessage = () => {};', limits: { silenceMs: 300 } });
  await fails(mute, examine(mute, blob(PANEL)), 'silent');
  const none = new CoreClient({ module: answersBook, workerSource: '' }, { spawn: () => { throw new Error('SecurityError'); } });
  await assert.rejects(none.examine({ book: blob('') }), { code: 'load' });
  await assert.rejects(none.examine({ book: blob('') }), { code: 'load' }, 'and the client is free again');
});

test('without a stand-in the Worker comes from a blob: of the page, and its address is taken back', async () => {
  const kept = globalThis.Worker;
  const { spawn } = spawner();
  const seen = [];
  globalThis.Worker = function BrowserWorker(url) {
    seen.push(url);
    return spawn(workerSource()).worker;
  };
  try {
    const { report } = await new CoreClient({ module: answersBook, workerSource: workerSource() }).examine({ book: blob(PANEL), extension: null, language: 'en' });
    assert.deepEqual(report, PANEL);
    assert.match(seen[0], /^blob:/);
    await assert.rejects(fetch(seen[0]), 'the address is still alive');
  } finally {
    if (kept === undefined) delete globalThis.Worker; else globalThis.Worker = kept;
  }
});

test('progress: only what has its form', async () => {
  const lines = ['{"phase":"module","done":3,"total":10}', 'text', '{"phase":"module","done":11,"total":10}', '{"phase":"<b>","done":1,"total":1}',
    `{"phase":"${'a'.repeat(5_000)}"}`, 'null', '', '{"phase":"дом","done":0,"total":1}', '{"phase":"end","done":10,"total":10,"more":1}'];
  const steps = [];
  const at = client(moduleOf(['copy', 'before', 'stdout'], ['copy', 'book', 'answer']));
  await compare(at, blob(`${lines.join('\n')}\n{"phase":"unfinished"`), blob(CHECK), { onProgress: (step) => steps.push(step) });
  assert.deepEqual(steps, [{ phase: 'module', done: 3, total: 10 }, { phase: 'end', done: 10, total: 10 }]);
});

test('a core that talks for ever is ended', async () => {
  const line = '{"phase":"a","done":1,"total":1}\n';
  const noisy = client(moduleOf(['chatter', line.length]), { limits: { messages: 100 } });
  await fails(noisy, compare(noisy, blob(line), blob(CHECK)), 'badAnswer');
  const long = client(moduleOf(['chatter', line.length]), { limits: { totalMs: 1_500, messages: 1e9 } });
  await fails(long, compare(long, blob(line), blob(CHECK)), 'silent');
});

test('an answer that is not one', async () => {
  const cases = ['', '{', 'null', '[]', '{"schema":1}', '"\ud800"', Uint8Array.of(0x22, 0xff, 0x22)];
  for (const answer of cases) {
    const at = client(answersBook);
    await fails(at, examine(at, blob(answer)), 'badAnswer');
  }
  const large = client(answersBook, { limits: { answerBytes: 1_000 } });
  await fails(large, examine(large, blob(`${JSON.stringify(PANEL)}${' '.repeat(1_000)}`)), 'badAnswer');
});

test('a Worker that lies about its answer', async () => {
  const parts = '[new TextEncoder().encode("{}")]';
  const lies = [
    '{ type: "done", code: 0, size: 2, parts: "{}" }', `{ type: "done", code: 0, size: 3, parts: ${parts} }`,
    `{ type: "done", code: "0", size: 2, parts: ${parts} }`, '{ type: "done" }', 'null', '{ type: "ready", stillThere: [] }',
  ];
  for (const lie of lies) {
    const at = client(answersBook, { source: `self.onmessage = ({ data }) => { if (data.type === "run") self.postMessage(${lie}); };self.postMessage({ type: "ready", stillThere: [] });` });
    await assert.rejects(examine(at, blob('x')), { code: 'badAnswer' }, lie);
  }
});

test('stopping: before, while Excel reads, while the core works', async () => {
  const at = client(moduleOf(['hang']));
  await assert.rejects(examine(at, blob('x'), { signal: AbortSignal.abort() }), { code: 'stopped' });
  assert.equal(at.log.started, 0);

  const { office, log } = fakeOffice(noise(3 * SLICE_BYTES), { delay: 20 });
  const reading = new AbortController();
  const source = (onChunk, signal) => readBook({ office, limit: 1e9, signal, onChunk: async (bytes) => { await onChunk(bytes); reading.abort(); } });
  await fails(at, examine(at, source, { signal: reading.signal }), 'stopped');
  assert.deepEqual([log.asked, log.closed, log.open], [[0], 1, 0]);

  const working = new AbortController();
  setTimeout(() => working.abort(), 700);
  await fails(at, examine(at, blob('x'), { signal: working.signal }), 'stopped');
});

test('a Worker that falls while Excel reads stops the reading and closes the file', async () => {
  const { office, log } = fakeOffice(noise(3 * SLICE_BYTES), { delay: 300 });
  const at = client(answersBook, { source: 'self.onmessage = () => { throw new Error("no"); };self.postMessage({ type: "ready", stillThere: [] });' });
  await fails(at, examine(at, (onChunk, signal) => readBook({ office, limit: 1e9, onChunk, signal })), 'crashed');
  assert.ok(log.asked.length < 3);
  assert.equal(log.open, 0);
});

test('one request at a time in a pane, two panes side by side', async () => {
  const at = client(answersBook);
  const first = examine(at, blob(PANEL));
  await assert.rejects(examine(at, blob(PANEL)), /one request/);
  assert.deepEqual((await first).report, PANEL);
  const other = { ...PANEL, protectedSheets: ['Другая'] };
  const [a, b] = await Promise.all([examine(client(answersBook), blob(PANEL)), examine(client(answersBook), blob(other))]);
  assert.deepEqual([a.report, b.report], [PANEL, other]);
});

test('reports of a wrong shape', () => {
  const panel = (change) => { const copy = structuredClone(PANEL); change(copy); return () => checkPanelReport(copy); };
  const check = (change) => { const copy = structuredClone(CHECK); change(copy); return () => checkCheckReport(copy); };
  const first = (body) => (report) => body(report.treatments[0]);
  assert.doesNotThrow(panel((report) => { delete report.problems[0].places[0].sheet; report.problems[0].places[0].address = null; }), 'nil');
  assert.doesNotThrow(panel((report) => { delete report.treatments[0].tasks.names[0].sheet; }), 'a name of the workbook');
  const wrong = {
    'another schema': panel((report) => { report.schema = 2; }),
    'an unknown health': panel((report) => { report.health.kind = 'fine'; }),
    'healthy with something to remove': panel((report) => { report.health.kind = 'healthy'; }),
    'healthy but not read whole': panel((report) => { report.health.kind = 'healthy'; report.treatments = []; report.unchecked = ['x']; }),
    'refused with something to remove': panel((report) => { report.health.kind = 'refused'; }),
    'an unknown opening': panel((report) => { report.opening = true; }),
    'no list': panel((report) => { report.links = {}; }),
    'a missing field': panel((report) => { delete report.unchecked; }),
    'the same treatment twice': panel((report) => { report.treatments.push(report.treatments[0]); }),
    'an id that is none': panel(first((item) => { item.id = 'constructor'; })),
    'a count as a text': panel(first((item) => { item.removed = '1'; })),
    'a row zero': panel(first((item) => { item.tasks.rows[0].first = 0; })),
    'a row past the sheet': panel(first((item) => { item.tasks.rows[0].last = 1_048_577; })),
    'rows upside down': panel(first((item) => { item.tasks.rows[0].first = 10; })),
    'half a row': panel(first((item) => { item.tasks.rows[0].first = 5.5; })),
    'a nameless name': panel(first((item) => { item.tasks.names[0].name = ''; })),
    'a style that is an object': panel(first((item) => { item.tasks.styles[0] = { toString: 1 }; })),
    'too many styles': panel(first((item) => { item.tasks.styles = Array(65_001).fill('a'); })),
    'too many names': panel(first((item) => { item.tasks.names = Array(100_001).fill(tasks.names[0]); })),
    'a huge text': panel((report) => { report.extra = 'a'.repeat(40_000); }),
    'depth': panel((report) => { report.extra = JSON.parse(`${'['.repeat(40)}${']'.repeat(40)}`); }),
    '__proto__': () => checkPanelReport(JSON.parse(JSON.stringify(PANEL).replace('{', '{"__proto__":{"a":1},'))),
    'an unknown result': check((report) => { report.result = 'ok'; }),
    'as planned beside a difference': check((report) => { report.differences = [{ text: 'A1' }]; }),
    'as planned beside more differences': check((report) => { report.moreDifferences = 1; }),
    'a hundred and one differences': check((report) => { report.result = 'different'; report.differences = Array(101).fill({ text: 'A1' }); }),
    'no count of what went': check((report) => { delete report.removed.rows; }),
    'nothing said about what is left': check((report) => { delete report.notRemoved; }),
    'no word about the account': check((report) => { delete report.account; }),
    'exact, and the numbers differ': check((report) => { report.result = 'partlyDone'; report.notRemovedCounts.names = 2; }),
    'as planned, and something is left': check((report) => { report.account = 'numbers'; delete report.notRemoved; report.notRemovedCounts.styles = 1; }),
    'partly, and nothing is left': check((report) => { report.result = 'partlyDone'; }),
    'numbers without numbers': check((report) => { report.account = 'numbers'; delete report.removed; }),
    'as planned, and nothing is known': check((report) => { report.account = 'unknown'; }),
    'failed, and everything is known': check((report) => { report.result = 'failed'; }),
    'together of a strange need': panel((report) => { report.together = [{ needs: ['x'], tasks }]; }),
    'healthy with names that hold each other': panel((report) => { Object.assign(report, { treatments: [], together: [{ needs: ['NAME-001.broken'], tasks }] }).health.kind = 'healthy'; }),
  };
  for (const [name, body] of Object.entries(wrong)) {
    assert.throws(body, (error) => error instanceof CoreError && error.code === 'badAnswer' && !/битое|Лист/.test(error.message), name);
  }
  assert.doesNotThrow(check((report) => { report.result = 'different'; report.differences = [{ text: 'A1' }]; }));
  const without = (report) => { for (const key of ['removed', 'notRemoved', 'notRemovedCounts']) delete report[key]; report.account = 'unknown'; };
  for (const result of ['failed', 'different']) assert.doesNotThrow(check((report) => { without(report); report.result = result; }), 'no account is an answer');
  assert.doesNotThrow(check((report) => { report.account = 'numbers'; delete report.notRemoved; report.linksGone = 2; }));
});

test('the answers the core itself has written', () => {
  for (const language of ['ru', 'en']) {
    for (const name of Object.keys(PANELS)) assert.doesNotThrow(() => checkPanelReport(panelReport(name, language)), name);
    assert.doesNotThrow(() => checkCheckReport(checkReport(language)));
  }
});

test('loading: the module of this version and nothing else', async () => {
  const bytes = moduleBytes(['exit', 0]);
  const sum = createHash('sha256').update(bytes).digest('hex');
  const site = (module, status = 200) => async (url, options) => {
    assert.deepEqual([options.credentials, options.redirect], ['omit', 'error']);
    return url === 'core.wasm' ? new Response(module, { status }) : new Response('text');
  };
  const load = (fetch, moduleSHA256 = sum, signal) => loadCore({ moduleURL: 'core.wasm', moduleSHA256, workerURL: 'worker.js', fetch, signal });
  const core = await load(site(bytes), sum.toUpperCase());
  assert.ok(core.module instanceof WebAssembly.Module);
  assert.equal(core.workerSource, 'text');
  await assert.rejects(load(site(bytes), sum.replace(/^./, (digit) => (digit === '0' ? '1' : '0'))), { code: 'load' });
  await assert.rejects(load(site(bytes, 404)), { code: 'load' });
  await assert.rejects(load(async () => { throw new TypeError('offline'); }), { code: 'load' });
  const text = new TextEncoder().encode('<html>');
  await assert.rejects(load(site(text), createHash('sha256').update(text).digest('hex')), { code: 'load' });
  await assert.rejects(load(site(bytes), sum, AbortSignal.abort()), { code: 'stopped' });
});
