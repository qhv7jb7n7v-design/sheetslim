// The way of a real workbook: a fake Excel, the reader, the client, a Worker and the real core, with the memory it takes.
// The module is not in the repository: Tools/build-wasm.sh makes it.
//   SHEETSLIM_WASM=<xlcore.wasm> node --expose-gc --test Addin/test/pane-core.test.mjs
// SHEETSLIM_BOOK=<book.xlsx>: another workbook than the one of the fixtures.
import assert from 'node:assert/strict';
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { extname, join } from 'node:path';
import { test } from 'node:test';
import { setTimeout as pause } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { readBook } from '../src/pane/book-reader.js';
import { CoreClient } from '../src/pane/core-client.js';
import { fakeOffice } from './excel-file-fake.mjs';
import { spawner, workerSource } from './worker-harness.mjs';

const fixture = (name) => fileURLToPath(new URL(`../../Tests/Fixtures/${name}`, import.meta.url));
const { SHEETSLIM_WASM: modulePath, SHEETSLIM_BOOK: bookPath = fixture('heal/link-0.xlsx') } = process.env;
const skip = modulePath ? false : 'SHEETSLIM_WASM is not set';
const MB = 1e6;
const NOTHING = { names: [], styles: [], rows: [] };

const compiled = () => WebAssembly.compile(readFileSync(modulePath));

/** The same request over the disk and the WASI of Node. */
async function fromDisk(module, request, files) {
  const { WASI } = await import('node:wasi');
  const folder = mkdtempSync(join(tmpdir(), 'sheetslim-pane-'));
  try {
    for (const name of ['in', 'out']) mkdirSync(join(folder, name));
    writeFileSync(join(folder, 'in/request.json'), JSON.stringify(request));
    for (const [name, path] of Object.entries(files)) copyFileSync(path, join(folder, 'in', name));
    const wasi = new WASI({
      version: 'preview1', args: ['xlcore'], preopens: { '/in': join(folder, 'in'), '/out': join(folder, 'out') },
      stdout: 2, returnOnExit: true,
    });
    assert.equal(wasi.start(await WebAssembly.instantiate(module, wasi.getImportObject())), 0);
    return JSON.parse(readFileSync(join(folder, 'out/response.json'), 'utf8'));
  } finally { rmSync(folder, { recursive: true, force: true }); }
}

test('a real workbook through the pane, twice, and the memory of it', {
  skip,
}, async (t) => {
  const module = await compiled();
  const bytes = readFileSync(bookPath);
  const extension = extname(bookPath).slice(1);
  const expected = await fromDisk(module, { schema: 1, want: 'panel', extension, language: 'en' }, { book: bookPath });
  const { spawn, log: workers } = spawner();
  const done = [];
  const overhear = (source) => {
    const made = spawn(source);
    const hear = Object.getOwnPropertyDescriptor(made.worker, 'onmessage');
    assert.equal(hear, undefined);
    let page = null;
    Object.defineProperty(made.worker, 'onmessage', {
      get: () => (event) => { if (event.data.type === 'done') done.push(event.data); page?.(event); },
      set: (body) => { page = body; },
    });
    return made;
  };
  const client = new CoreClient({ module, workerSource: workerSource() }, { spawn: overhear });
  const memory = async () => {
    await pause(300);
    globalThis.gc?.();
    await pause(300);
    return process.memoryUsage();
  };
  let peak = 0;
  const sampling = setInterval(() => { peak = Math.max(peak, process.memoryUsage.rss()); }, 15);
  const start = await memory();
  const lines = [];
  for (let turn = 1; turn <= 3; turn += 1) {
    const { office, log } = fakeOffice(bytes);
    peak = 0;
    let afterReading = 0;
    let kept = null;
    const from = performance.now();
    const steps = [];
    const { report } = await client.examine({
      extension, language: 'en', onProgress: (step) => steps.push(step),
      book: async (onChunk, signal) => {
        const read = await readBook({ office, limit: 1e9, keep: true, onChunk, signal });
        log.slices.length = 0; // Excel lets go of its file
        afterReading = peak;
        kept = read.blob;
        return read;
      },
    });
    const answer = done.pop();
    assert.deepEqual(report, expected, 'the same report as from the disk');
    assert.ok(steps.length > 1 && steps.at(-1).done === steps.at(-1).total);
    assert.deepEqual([answer.code, answer.unsupported, log.open], [0, [], 0]);
    assert.equal(kept.size, bytes.length);
    const ms = performance.now() - from;
    const top = peak;
    kept = null;
    await Promise.all(workers.threads);
    const { rss } = await memory();
    const mb = (value) => Math.round((value - start.rss) / MB);
    lines.push({ turn, ms: Math.round(ms), readingPeakMB: mb(afterReading), peakMB: mb(top), afterMB: mb(rss), moduleMB: Math.round(answer.memoryBytes / MB) });
  }
  clearInterval(sampling);
  assert.equal(workers.alive, 0);
  t.diagnostic(JSON.stringify({ bookMB: Math.round(bytes.length / MB), baseMB: Math.round(start.rss / MB), lines }));
});

test('a clean-up is checked against the workbook before it', { skip }, async () => {
  const { spawn } = spawner();
  const client = new CoreClient({ module: await compiled(), workerSource: workerSource() }, { spawn });
  const [before, after] = ['heal/link-0.xlsx', 'heal/link-healed.xlsx'].map((name) => new Blob([readFileSync(fixture(name))]));
  const { report: { treatments } } = await client.examine({ book: before, extension: null, language: 'ru' });
  const tasks = Object.fromEntries(Object.keys(NOTHING).map((kind) => [kind, treatments.flatMap((one) => one.tasks[kind])]));
  const { report } = await client.compare({ before, book: after, tasks, language: 'ru' });
  assert.deepEqual(report, JSON.parse(readFileSync(fixture('Report/panel/check.link.ru.json'), 'utf8')));
  const same = await client.compare({ before, book: before, language: 'ru' });
  assert.equal(same.report.result, 'asPlanned');
  const unasked = await client.compare({ before, book: after, language: 'ru' });
  assert.equal(unasked.report.result, 'different');
});

test('what is no workbook is an answer, not a failure', { skip }, async () => {
  const { spawn } = spawner();
  const client = new CoreClient({ module: await compiled(), workerSource: workerSource() }, { spawn });
  const { report } = await client.examine({ book: new Blob(['no workbook']), extension: 'xlsx', language: 'en' });
  assert.equal(report.health.kind, 'refused');
});
