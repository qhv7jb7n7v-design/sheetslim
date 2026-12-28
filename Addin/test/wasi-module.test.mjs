// The real core over the files in memory against the same core over the disk (`node:wasi`): one book, one report,
// however the bytes were cut. The module is not in the repository, Tools/build-wasm.sh makes it:
//   SHEETSLIM_WASM=<xlcore.wasm> node --test Addin/test/wasi-module.test.mjs
// SHEETSLIM_BOOKS names other folders of books (separated by `:`).
import assert from 'node:assert/strict';
import { copyFileSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { extname, join } from 'node:path';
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

const request = (book) => JSON.stringify({ schema: 1, want: 'report', extension: extname(book).slice(1), key: KEY });

async function fromDisk(module, book, folder) {
  const { WASI } = await import('node:wasi');
  for (const name of ['in', 'out']) {
    rmSync(join(folder, name), { recursive: true, force: true });
    mkdirSync(join(folder, name));
  }
  writeFileSync(join(folder, 'in/request.json'), request(book));
  copyFileSync(book, join(folder, 'in/book'));
  const wasi = new WASI({
    version: 'preview1', args: ['xlcore'], preopens: { '/in': join(folder, 'in'), '/out': join(folder, 'out') },
    stdout: 2, returnOnExit: true,
  });
  const code = wasi.start(await WebAssembly.instantiate(module, wasi.getImportObject()));
  return { code, report: readFileSync(join(folder, 'out/response.json')) };
}

async function fromChunks(module, book, size) {
  const fs = new MemFs();
  fs.addInput('request.json', [new TextEncoder().encode(request(book))]);
  const bytes = readFileSync(book);
  const input = fs.addInput('book');
  for (let at = 0; at < bytes.length; at += size) input.append(Uint8Array.from(bytes.subarray(at, at + size)));
  const wasi = createWasi({ fs });
  const code = wasi.start(await WebAssembly.instantiate(module, wasi.imports));
  return { code, report: Buffer.concat(fs.outputChunks('response.json') ?? []), unsupported: [...wasi.unsupported] };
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
