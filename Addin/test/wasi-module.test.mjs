// The real core over the files in memory against the same core over the disk (`node:wasi`): one book, one report,
// however the bytes were cut. The module is not in the repository, so its path is given:
//   SHEETSLIM_WASM=<probe.wasm> node --test Addin/test/wasi-module.test.mjs
// Its command line is that of the spike: `<program> <book> <key: 64 hex>`, the report on stdout.
// SHEETSLIM_BOOKS names other folders of books (separated by `:`).
import assert from 'node:assert/strict';
import { closeSync, mkdtempSync, openSync, readdirSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { MemFs } from '../src/worker/memfs.js';
import { createWasi } from '../src/worker/wasi.js';

const modulePath = process.env.SHEETSLIM_WASM;
const KEY = '00112233445566778899aabbccddeeff102132435465768798a9bacbdcedfe0f';
const CHUNKS = [1, 65536, 4 << 20];
const ONE_BYTE_LIMIT = 256 << 10; // a chunk of one byte is an object of its own: small books only

function books() {
  const named = process.env.SHEETSLIM_BOOKS?.split(':');
  const folders = named ?? [fileURLToPath(new URL('../../Tests/Corpus/public', import.meta.url))];
  return folders.flatMap((folder) => readdirSync(folder, { recursive: true, withFileTypes: true })
    .filter((entry) => entry.isFile() && /\.xl(s|t|a)[xmb]?$/i.test(entry.name))
    .map((entry) => join(entry.parentPath, entry.name)));
}

async function fromDisk(module, book, folder) {
  const { WASI } = await import('node:wasi');
  const path = join(folder, 'stdout');
  const [stdout, stderr] = [openSync(path, 'w'), openSync(join(folder, 'stderr'), 'w')];
  const wasi = new WASI({
    version: 'preview1', args: ['core', `/in/${basename(book)}`, KEY], env: {},
    preopens: { '/in': dirname(book) }, stdout, stderr, returnOnExit: true,
  });
  const code = wasi.start(await WebAssembly.instantiate(module, wasi.getImportObject()));
  closeSync(stdout);
  closeSync(stderr);
  return { code, report: readFileSync(path) };
}

async function fromChunks(module, book, size) {
  const fs = new MemFs();
  const bytes = readFileSync(book);
  const input = fs.addInput(basename(book));
  for (let at = 0; at < bytes.length; at += size) input.append(Uint8Array.from(bytes.subarray(at, at + size)));
  const parts = [];
  const wasi = createWasi({
    fs, args: ['core', `/in/${basename(book)}`, KEY], stdout: (piece) => parts.push(piece),
  });
  const code = wasi.start(await WebAssembly.instantiate(module, wasi.imports));
  return { code, report: Buffer.concat(parts), unsupported: [...wasi.unsupported] };
}

test('the core gives the same report from chunks of any size as from the disk', {
  skip: modulePath ? false : 'SHEETSLIM_WASM is not set',
}, async (t) => {
  const module = await WebAssembly.compile(readFileSync(modulePath));
  const list = books();
  assert.ok(list.length > 0, 'no books');
  const folder = mkdtempSync(join(tmpdir(), 'sheetslim-wasi-'));
  const count = { books: list.length, compared: 0, oneByte: 0, codes: {} };
  try {
    for (const book of list) {
      const disk = await fromDisk(module, book, folder);
      assert.ok(disk.report.length > 0, book);
      count.codes[disk.code] = (count.codes[disk.code] ?? 0) + 1;
      for (const size of CHUNKS) {
        if (size === 1 && readFileSync(book).length > ONE_BYTE_LIMIT) continue;
        const { code, report, unsupported } = await fromChunks(module, book, size);
        assert.equal(code, disk.code, `${book}, chunks of ${size}`);
        assert.ok(report.equals(disk.report), `${book}, chunks of ${size}: another report`);
        assert.deepEqual(unsupported, [], book);
        count.compared += 1;
        if (size === 1) count.oneByte += 1;
      }
    }
  } finally {
    rmSync(folder, { recursive: true, force: true });
  }
  t.diagnostic(JSON.stringify(count));
});
