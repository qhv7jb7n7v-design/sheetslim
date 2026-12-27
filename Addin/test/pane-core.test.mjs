// The way of a real workbook: a fake Excel, the reader, the client, a Worker and the real core, with the memory it takes.
// The module is not in the repository:
//   SHEETSLIM_WASM=<probe.wasm> SHEETSLIM_BOOK=<book.xlsx> node --expose-gc --test Addin/test/pane-core.test.mjs
// The module of the spike knows no requests: its command line is `core <book> <key>`, its answer the JSON report on
// stdout. So a few lines between wasi.js and main.js turn one into the other, and the shape of the answer is not checked.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { closeSync, mkdtempSync, openSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { test } from 'node:test';
import { setTimeout as pause } from 'node:timers/promises';
import { readBook } from '../src/pane/book-reader.js';
import { CoreClient } from '../src/pane/core-client.js';
import { fakeOffice } from './excel-file-fake.mjs';
import { spawner, workerSource } from './worker-harness.mjs';

const { SHEETSLIM_WASM: modulePath, SHEETSLIM_BOOK: bookPath } = process.env;
const KEY = '00112233445566778899aabbccddeeff102132435465768798a9bacbdcedfe0f';
const MB = 1e6;

const BRIDGE = `
  const createCoreWasi = createWasi;
  createWasi = ({ fs, ...options }) => {
    fs.input.files.set('book.xlsx', fs.input.files.get('book'));
    const answer = fs.open(fs.output, 'response.json', { write: true, create: true });
    return createCoreWasi({ ...options, fs, args: ['core', '/in/book.xlsx', '${KEY}'], stdout: (bytes) => answer.write(answer.size, [bytes]) });
  };
`;

/** The same module over the disk. */
async function fromDisk(module) {
  const { WASI } = await import('node:wasi');
  const folder = mkdtempSync(join(tmpdir(), 'sheetslim-pane-'));
  try {
    execFileSync('cp', [bookPath, join(folder, 'book.xlsx')]);
    const out = openSync(join(folder, 'stdout'), 'w');
    const wasi = new WASI({ version: 'preview1', args: ['core', '/in/book.xlsx', KEY], preopens: { '/in': dirname(join(folder, 'x')) }, stdout: out });
    wasi.start(await WebAssembly.instantiate(module, wasi.getImportObject()));
    closeSync(out);
    return readFileSync(join(folder, 'stdout'));
  } finally { rmSync(folder, { recursive: true, force: true }); }
}

test('a real workbook through the pane, twice, and the memory of it', {
  skip: modulePath && bookPath ? false : 'SHEETSLIM_WASM or SHEETSLIM_BOOK is not set',
}, async (t) => {
  const module = await WebAssembly.compile(readFileSync(modulePath));
  const bytes = readFileSync(bookPath);
  const expected = await fromDisk(module);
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
  const client = new CoreClient({ module, workerSource: workerSource(BRIDGE) }, { spawn: overhear });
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
    await client.examine({
      extension: 'xlsx', language: 'en',
      book: async (onChunk, signal) => {
        const read = await readBook({ office, limit: 1e9, keep: true, onChunk, signal });
        log.slices.length = 0; // Excel lets go of its file
        afterReading = peak;
        kept = read.blob;
        return read;
      },
    }).then(() => assert.fail('the report of the spike is not a panel report'), (error) => assert.equal(error.code, 'badAnswer', String(error)));
    const answer = done.pop();
    assert.ok(Buffer.concat(answer.parts).equals(expected), 'the same report as from the disk');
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
