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
import { crc32, deflateRawSync } from 'node:zlib';
import { MemFs } from '../src/worker/memfs.js';
import { CoreClient } from '../src/pane/core-client.js';
import { createWasi } from '../src/worker/wasi.js';
import { spawner, workerSource } from './worker-harness.mjs';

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

// MARK: the bounds of the module

const skip = modulePath ? false : 'SHEETSLIM_WASM is not set';
const STACK = 8 << 20;
const NOTHING = { names: [], styles: [], rows: [] };

function zip(parts) {
  const [body, central] = [[], []];
  let offset = 0;
  for (const [name, text] of Object.entries(parts)) {
    const [title, data] = [Buffer.from(name), Buffer.from(text)];
    const packed = deflateRawSync(data);
    const fields = Buffer.alloc(26);
    [[20, 0, 2], [8, 4, 2], [crc32(data), 10, 4], [packed.length, 14, 4], [data.length, 18, 4], [title.length, 22, 2]]
      .forEach(([value, at, size]) => fields.writeUIntLE(value, at, size));
    const rest = Buffer.alloc(14);
    rest.writeUInt32LE(offset, 10);
    body.push(Buffer.from('PK\x03\x04'), fields, title, packed);
    central.push(Buffer.from('PK\x01\x02\x14\x00'), fields, rest, title);
    offset += 30 + title.length + packed.length;
  }
  const directory = Buffer.concat(central);
  const end = Buffer.alloc(22);
  end.write('PK\x05\x06', 'latin1');
  [[central.length / 4, 8, 2], [central.length / 4, 10, 2], [directory.length, 12, 4], [offset, 16, 4]]
    .forEach(([value, at, size]) => end.writeUIntLE(value, at, size));
  return new Uint8Array(Buffer.concat([...body, directory, end]));
}

/** @param {{sheets?: number, rows?: number, styles?: string}} options every sheet has a broken name of its own */
function workbook({ sheets = 1, rows = 1, styles = '' }) {
  const main = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
  const links = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
  const type = (kind) => `application/vnd.openxmlformats-officedocument.spreadsheetml.${kind}+xml`;
  const each = (make) => Array.from({ length: sheets }, (_, index) => make(index + 1)).join('');
  const lines = Array.from({ length: rows }, (_, row) => `<row r="${row + 1}"><c r="A${row + 1}"><v>${row}</v></c><c r="B${row + 1}"><f>A${row + 1}*2</f><v>${row * 2}</v></c></row>`).join('');
  const parts = {
    '[Content_Types].xml': `<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Override PartName="/xl/workbook.xml" ContentType="${type('sheet.main')}"/><Override PartName="/xl/styles.xml" ContentType="${type('styles')}"/>${each((n) => `<Override PartName="/xl/worksheets/sheet${n}.xml" ContentType="${type('worksheet')}"/>`)}</Types>`,
    '_rels/.rels': `<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="${links}/officeDocument" Target="xl/workbook.xml"/></Relationships>`,
    'xl/workbook.xml': `<workbook xmlns="${main}" xmlns:r="${links}"><sheets>${each((n) => `<sheet name="S${n}" sheetId="${n}" r:id="rId${n}"/>`)}</sheets><definedNames>${each((n) => `<definedName name="n" localSheetId="${n - 1}">#REF!</definedName>`)}</definedNames></workbook>`,
    'xl/_rels/workbook.xml.rels': `<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">${each((n) => `<Relationship Id="rId${n}" Type="${links}/worksheet" Target="worksheets/sheet${n}.xml"/>`)}<Relationship Id="s" Type="${links}/styles" Target="styles.xml"/></Relationships>`,
    'xl/styles.xml': `<styleSheet xmlns="${main}"><fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts><fills count="1"><fill><patternFill patternType="none"/></fill></fills><borders count="1"><border/></borders><cellStyleXfs count="1"><xf/></cellStyleXfs><cellXfs count="1"><xf/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>${styles}</styleSheet>`,
  };
  for (let n = 1; n <= sheets; n += 1) parts[`xl/worksheets/sheet${n}.xml`] = `<worksheet xmlns="${main}"><sheetData>${lines}</sheetData></worksheet>`;
  return zip(parts);
}

/** @param {number} [top] of the stack @param {bigint} [hurry] nanoseconds that pass with every look at the clock */
async function ask(module, request, files, { top = STACK, hurry = 0n } = {}) {
  const fs = new MemFs();
  fs.addInput('request.json', [new TextEncoder().encode(JSON.stringify({ schema: 1, language: 'en', ...request }))]);
  for (const [name, bytes] of Object.entries(files)) fs.addInput(name, [bytes.slice()]);
  const said = [];
  const wasi = createWasi({ fs, stdout: (piece) => said.push(piece.slice()) });
  const calls = wasi.imports.wasi_snapshot_preview1;
  let time = 0n;
  const clock = hurry === 0n ? calls : { ...calls, clock_time_get: (_, __, at) => {
    time += hurry;
    new DataView(instance.exports.memory.buffer).setBigUint64(at, time, true);
    return 0;
  } };
  const instance = await WebAssembly.instantiate(module, { ...wasi.imports, wasi_snapshot_preview1: clock });
  new Uint8Array(instance.exports.memory.buffer).fill(0xA5, 0, top);
  const code = wasi.start(instance);
  assert.equal(code, 0);
  const memory = new Uint8Array(instance.exports.memory.buffer);
  let low = 0;
  while (low < top && memory[low] === 0xA5) low += 1;
  return {
    report: JSON.parse(Buffer.concat(fs.outputChunks('response.json'))), stackBytes: top - low,
    steps: Buffer.concat(said).toString().trimEnd().split('\n').map((line) => JSON.parse(line)),
  };
}

/** The bytes of the module with another top of the stack: the first global. */
function withStackTop(bytes, top) {
  const number = (at) => {
    let [value, shift] = [0, 0];
    for (;; at += 1, shift += 7) {
      value += (bytes[at] & 127) * 2 ** shift;
      if (bytes[at] < 128) return [value, at + 1];
    }
  };
  for (let at = 8; at < bytes.length;) {
    const [size, start] = number(at + 1);
    if (bytes[at] === 6) {
      const [, first] = number(start);
      const [old, end] = number(first + 3);
      assert.deepEqual([...bytes.subarray(first, first + 3)], [0x7F, 1, 0x41], 'a number that changes, and what it is');
      assert.equal(old, STACK);
      const copy = Uint8Array.from(bytes);
      for (let place = first + 3, rest = top; place < end; place += 1, rest >>>= 7) copy[place] = (rest & 127) | (place + 1 < end ? 128 : 0);
      return copy;
    }
    at = start + size;
  }
  return assert.fail('no globals');
}

test('a workbook of hundreds of sheets does not fill the stack', { skip, timeout: 300_000 }, async (t) => {
  const module = await WebAssembly.compile(readFileSync(modulePath));
  const taken = {};
  for (const sheets of [600, 2_000]) {
    const book = workbook({ sheets });
    const panel = await ask(module, { want: 'panel', extension: 'xlsx' }, { book });
    const names = panel.report.treatments.flatMap(({ tasks }) => tasks.names);
    assert.equal(names.length, sheets);
    const check = await ask(module, { want: 'check', tasks: NOTHING }, { before: book, book });
    assert.equal(check.report.result, 'asPlanned');
    taken[sheets] = [panel.stackBytes, check.stackBytes];
    assert.ok(Math.max(...taken[sheets]) < 1 << 20, `${taken[sheets]} bytes of stack`);
  }
  const depth = 240;
  const deep = workbook({ styles: `<extLst><ext uri="x">${'<x>'.repeat(depth)}${'</x>'.repeat(depth)}</ext></extLst>` });
  const check = await ask(module, { want: 'check', tasks: NOTHING }, { before: deep, book: deep });
  assert.equal(check.report.result, 'asPlanned');
  t.diagnostic(JSON.stringify({ ...taken, deep: check.stackBytes }));
});

test('a stack that is too small is an error, not another answer', { skip }, async () => {
  const bytes = readFileSync(modulePath);
  const book = workbook({ sheets: 3 });
  for (const top of [2_048, 8_192]) {
    const module = await WebAssembly.compile(withStackTop(bytes, top));
    await assert.rejects(ask(module, { want: 'panel', extension: 'xlsx' }, { book }, { top }), WebAssembly.RuntimeError);
  }
});

test('the memory of the module has a limit', { skip }, async () => {
  const wasi = createWasi({ fs: new MemFs() });
  const { exports } = await WebAssembly.instantiate(await WebAssembly.compile(readFileSync(modulePath)), wasi.imports);
  assert.throws(() => exports.memory.grow((1 << 30) / 65_536), RangeError);
});

test('the check shows that it lives while it reads one sheet', { skip }, async () => {
  const module = await WebAssembly.compile(readFileSync(modulePath));
  const book = workbook({ sheets: 2, rows: 60_000 });
  const files = { before: book, book };
  const quiet = await ask(module, { want: 'check', tasks: NOTHING }, files, { hurry: 1n });
  assert.deepEqual(quiet.steps.map(({ phase, done, total }) => [phase, done, total]), [['open', 1, 3], ['open', 2, 3], ['compare', 3, 3]]);
  const { steps, report } = await ask(module, { want: 'check', tasks: NOTHING }, files, { hurry: 2_000_000_000n });
  assert.deepEqual(report, quiet.report);
  const sheets = steps.filter(({ phase }) => phase === 'sheet');
  assert.deepEqual(steps.filter(({ phase }) => phase !== 'sheet'), quiet.steps);
  assert.ok(sheets.filter(({ done }) => done === 0).length > 10 && sheets.filter(({ done }) => done === 1).length > 10, 'many times in one sheet');
  assert.ok(sheets.every(({ done, total }, index) => done <= total && done >= (sheets[index - 1]?.done ?? 0)));
});

test('the client hears signs of life in the analysis and in the check', { skip }, async () => {
  const module = await WebAssembly.compile(readFileSync(modulePath));
  const book = new Blob([workbook({ sheets: 2, rows: 30_000 })]);
  // every look at the clock is two seconds later than the one before, or never later
  const hurry = 'let ahead = 0; performance.now = () => { ahead += 2_000; return ahead; };';
  const still = 'performance.now = () => 1;';
  const run = async (between) => {
    const { spawn, log } = spawner();
    const client = new CoreClient({ module, workerSource: workerSource(between) }, { spawn });
    const steps = { panel: [], check: [] };
    const common = { language: 'en' };
    const panel = await client.examine({ ...common, book, extension: 'xlsx', onProgress: (step) => steps.panel.push(step) });
    const check = await client.compare({ ...common, before: book, book, onProgress: (step) => steps.check.push(step) });
    await Promise.all(log.threads);
    return { steps, reports: [panel.report, check.report] };
  };
  const [quiet, loud] = [await run(still), await run(hurry)];
  assert.deepEqual(loud.reports, quiet.reports);
  for (const want of ['panel', 'check']) {
    const isSheet = ({ phase }) => phase === 'sheet';
    assert.equal(quiet.steps[want].some(isSheet), false);
    assert.deepEqual(loud.steps[want].filter((step) => !isSheet(step)), quiet.steps[want], 'the other lines are as they were');
    assert.ok(loud.steps[want].filter(isSheet).length > 20, want);
  }
  // the bar of the pane never goes back
  const { panel } = loud.steps;
  assert.ok(panel.every(({ done, total }, index) => total === panel[0].total && done >= (panel[index - 1]?.done ?? 0)));
});
