#!/usr/bin/env node
// The module of the pane against the same core built for this machine (design 9.1, sections 3 and 10). Needs node only.
//
//   node Tools/wasm-compare.mjs --module xlcore.wasm --native .build/release/xlcore \
//       [--text wasmtext.wasm] [--xlopt .build/release/xlopt] [--every 10] [--measure book.xlsx …]
//
// --native   every workbook of Tests: `report` and `panel` byte for byte; the pairs of Tests/Fixtures/heal and what is
//            made of them here (one thing spoilt, numbers past 32 bits, a zip bomb): `check` too; then the goldens.
// --xlopt    `report` is byte for byte what `xlopt analyze --format json` writes with the same key.
// --text     the texts of the module against the table of Foundation.
// --every N  only every N-th workbook. --measure: time and memory of the module, nothing is compared.
//
// The module runs over the files of the pane (Addin/src/worker). Any call that is not supported there is an error.
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { copyFileSync, mkdirSync, mkdtempSync, openSync, closeSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, extname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { crc32, deflateRawSync, inflateRawSync } from 'node:zlib';
import { MemFs } from '../Addin/src/worker/memfs.js';
import { createWasi } from '../Addin/src/worker/wasi.js';

const { values: options, positionals } = parseArgs({
  allowPositionals: true,
  options: {
    module: { type: 'string' }, native: { type: 'string' }, xlopt: { type: 'string' }, text: { type: 'string' },
    every: { type: 'string', default: '1' }, measure: { type: 'boolean', default: false },
  },
});
const root = fileURLToPath(new URL('..', import.meta.url));
const fixtures = join(root, 'Tests/Fixtures');
const KEY = '00112233445566778899aabbccddeeff102132435465768798a9bacbdcedfe0f';
const NOTHING = { names: [], styles: [], rows: [] };
const every = Number(options.every);
assert.ok(options.module && Number.isInteger(every) && every > 0, 'see the first lines of this file');
const module = await WebAssembly.compile(readFileSync(options.module));

// MARK: both sides

/** @returns what the module has answered; `code` is the name of the error if it broke off */
async function inModule(request, files) {
  const fs = new MemFs();
  fs.addInput('request.json', [new TextEncoder().encode(JSON.stringify(request))]);
  for (const [name, bytes] of Object.entries(files)) {
    const file = fs.addInput(name);
    for (let at = 0; at < bytes.length; at += 4 << 20) file.append(bytes.subarray(at, at + (4 << 20)));
  }
  const said = { stdout: [], stderr: [] };
  const wasi = createWasi({ fs, stdout: (bytes) => said.stdout.push(bytes), stderr: (bytes) => said.stderr.push(bytes) });
  const instance = await WebAssembly.instantiate(module, wasi.imports);
  let code;
  try { code = wasi.start(instance); } catch (error) { code = `${error.name}: ${error.message}`; }
  return {
    code, answer: code === 0 ? Buffer.concat(fs.outputChunks('response.json') ?? []) : null,
    progress: Buffer.concat(said.stdout).toString(), log: Buffer.concat(said.stderr).toString(),
    memory: instance.exports.memory.buffer.byteLength, unsupported: [...wasi.unsupported.keys()],
  };
}

const folder = mkdtempSync(join(tmpdir(), 'wasm-compare-'));
process.on('exit', () => rmSync(folder, { recursive: true, force: true }));

function native(request, files) {
  rmSync(join(folder, 'in'), { recursive: true, force: true });
  rmSync(join(folder, 'out'), { recursive: true, force: true });
  mkdirSync(join(folder, 'in'));
  mkdirSync(join(folder, 'out'));
  writeFileSync(join(folder, 'in/request.json'), JSON.stringify(request));
  for (const [name, bytes] of Object.entries(files)) writeFileSync(join(folder, 'in', name), bytes);
  const { status, signal } = spawnSync(options.native, [], { env: { XLCORE_ROOT: folder }, stdio: 'ignore' });
  return { code: signal ?? status, answer: status === 0 ? readFileSync(join(folder, 'out/response.json')) : null };
}

const failures = [];
const fail = (words) => { failures.push(words); console.log(`differs: ${words}`); };
const counted = {};

/** The answer of the module, held against the native one. */
async function ask(request, files, title) {
  counted[request.want] = (counted[request.want] ?? 0) + 1;
  const ours = await inModule(request, files);
  if (ours.unsupported.length > 0) fail(`${title}: the pane does not support ${ours.unsupported}`);
  if (ours.code !== 0) {
    fail(`${title}: ${request.want} ended with ${ours.code}`);
    return null;
  }
  for (const line of ours.progress.trimEnd().split('\n')) {
    const { done, total } = JSON.parse(line);
    if (!(done >= 0 && done <= total)) fail(`${title}: progress ${line}`);
  }
  if (options.native) {
    const theirs = native(request, files);
    if (theirs.code !== 0 || !ours.answer.equals(theirs.answer)) fail(`${title}: ${request.want}, native ended with ${theirs.code}`);
  }
  return ours;
}

const parsed = (answer) => (answer ? JSON.parse(answer.answer.toString()) : null);

// MARK: a workbook with something else in it

function unpack(bytes) {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.length);
  let end = bytes.length - 22;
  while (view.getUint32(end, true) !== 0x06054b50) end -= 1;
  const parts = new Map();
  let at = view.getUint32(end + 16, true);
  for (let left = view.getUint16(end + 10, true); left > 0; left -= 1) {
    const [method, packed] = [view.getUint16(at + 10, true), view.getUint32(at + 20, true)];
    const [name, extra, comment] = [28, 30, 32].map((place) => view.getUint16(at + place, true));
    const local = view.getUint32(at + 42, true);
    const start = local + 30 + view.getUint16(local + 26, true) + view.getUint16(local + 28, true);
    const data = bytes.subarray(start, start + packed);
    parts.set(bytes.toString('utf8', at + 46, at + 46 + name), method === 0 ? Buffer.from(data) : inflateRawSync(data));
    at += 46 + name + extra + comment;
  }
  return parts;
}

function pack(parts) {
  const [body, central] = [[], []];
  let offset = 0;
  for (const [name, data] of parts) {
    const title = Buffer.from(name);
    const packed = deflateRawSync(data);
    const fields = Buffer.alloc(26);
    fields.writeUInt16LE(20, 0);
    fields.writeUInt16LE(8, 4);
    fields.writeUInt32LE(crc32(data), 10);
    fields.writeUInt32LE(packed.length, 14);
    fields.writeUInt32LE(data.length, 18);
    fields.writeUInt16LE(title.length, 22);
    body.push(Buffer.from('PK\x03\x04'), fields, title, packed);
    const rest = Buffer.alloc(14);
    rest.writeUInt32LE(offset, 10);
    central.push(Buffer.from('PK\x01\x02\x14\x00', 'latin1'), fields, rest, title);
    offset += 30 + title.length + packed.length;
  }
  const directory = Buffer.concat(central);
  const end = Buffer.alloc(22);
  end.write('PK\x05\x06', 'latin1');
  end.writeUInt16LE(parts.size, 8);
  end.writeUInt16LE(parts.size, 10);
  end.writeUInt32LE(directory.length, 12);
  end.writeUInt32LE(offset, 16);
  return Buffer.concat([...body, directory, end]);
}

/** @param {[string, RegExp, string | Function]} edit the first place in the part; there must be one */
function edited(bytes, ...edits) {
  const parts = unpack(bytes);
  for (const [name, pattern, text] of edits) {
    const old = parts.get(name)?.toString() ?? assert.fail(`no ${name}`);
    const next = old.replace(pattern, text);
    assert.ok(next !== old, `nothing like ${pattern} in ${name}`);
    parts.set(name, Buffer.from(next));
  }
  return pack(parts);
}

const heal = (name) => readFileSync(join(fixtures, 'heal', name));
const SHEET = 'xl/worksheets/sheet1.xml';
const STYLES = 'xl/styles.xml';

// MARK: the steps

async function books() {
  const all = ['Tests/Fixtures', 'Tests/Corpus/public'].flatMap((place) => readdirSync(join(root, place), { recursive: true })
    .filter((name) => /\.(xls|xlt|xla)[xmb]?$/i.test(name)).sort().map((name) => join(place, name)));
  assert.ok(all.length > 800, `only ${all.length} workbooks`);
  const key = join(folder, 'key');
  writeFileSync(key, Buffer.from(KEY, 'hex'), { mode: 0o600 });
  for (const [index, name] of all.entries()) {
    if (index % every !== 0) continue;
    const files = { book: readFileSync(join(root, name)) };
    const extension = extname(name).slice(1);
    const report = await ask({ schema: 1, want: 'report', extension, key: KEY }, files, name);
    if (options.native) await ask({ schema: 1, want: 'panel', extension, language: index % 2 ? 'en' : 'ru' }, files, name);
    if (options.xlopt && report) {
      const copy = join(folder, `book.${extension}`);
      copyFileSync(join(root, name), copy);
      const { stdout } = spawnSync(options.xlopt, ['analyze', copy, '--format', 'json', '--corpus', '--key-file', key], { maxBuffer: 1 << 28 });
      if (!report.answer.equals(stdout)) fail(`${name}: not what xlopt analyze writes`);
    }
  }
}

/** Written by the tests of XLReport. */
async function goldens() {
  const folderOfGoldens = join(fixtures, 'Report/panel');
  const places = new Map(readdirSync(fixtures, { recursive: true }).map((name) => [basename(name), join(fixtures, name)]));
  for (const name of readdirSync(folderOfGoldens)) {
    const golden = JSON.parse(readFileSync(join(folderOfGoldens, name)));
    const [, title, language] = /^(.*)\.(en|ru)\.json$/.exec(name);
    let answer;
    if (title === 'check.link') {
      const book = heal('link-0.xlsx');
      const { treatments } = parsed(await ask({ schema: 1, want: 'panel', extension: 'xlsx', language }, { book }, name));
      answer = await ask({ schema: 1, want: 'check', language, tasks: joined(treatments) }, { before: book, book: heal('link-healed.xlsx') }, name);
    } else {
      answer = await ask({ schema: 1, want: 'panel', extension: extname(title).slice(1), language }, { book: readFileSync(places.get(title)) }, name);
    }
    try { assert.deepEqual(parsed(answer), golden); } catch { fail(`${name}: not the golden`); }
  }
}

const joined = (treatments) => Object.fromEntries(
  Object.keys(NOTHING).map((kind) => [kind, treatments.flatMap(({ tasks }) => tasks[kind])]));

/** A clean-up is found to be one, and one thing spoilt on top of it is found every time. */
async function pairs() {
  const check = async (before, book, tasks, title, result) => {
    const found = parsed(await ask({ schema: 1, want: 'check', language: 'en', tasks }, { before, book }, title));
    if (result && found?.result !== result) fail(`${title}: ${found?.result} instead of ${result}`);
  };
  for (const name of ['colors', 'link', 'small', 'macros', 'macros-styles']) {
    const extension = name.startsWith('macros') ? 'xlsm' : 'xlsx';
    const [before, after] = [heal(`${name}-0.${extension}`), heal(`${name}-healed.${extension}`)];
    const { treatments } = parsed(await ask({ schema: 1, want: 'panel', extension: null, language: 'en' }, { book: before }, name));
    await check(before, before, NOTHING, `${name}: nothing was done`, 'asPlanned');
    await check(before, after, joined(treatments), `${name}: healed`);
    await check(before, after, NOTHING, `${name}: healed, but not asked for`, 'different');
    await check(after, before, joined(treatments), `${name}: the wrong way round`);
  }
  const before = heal('small-0.xlsx');
  const spoilt = {
    value: [SHEET, /(<c r="A2" s="2">)<v>14</, '$1<v>987654<'],
    formula: [SHEET, /<f>[^<]*<\/f>/, '<f>1+1</f>'],
    colour: [STYLES, /<fgColor rgb="[^"]*"/, '<fgColor rgb="FF123456"'],
    height: [SHEET, / ht="15"/, ' ht="77" customHeight="1"'],
    name: ['xl/workbook.xml', /<definedNames>|(?=<calcPr)/, (found) => (found ? `${found}<definedName name="zzOther">1</definedName>` : '<definedNames><definedName name="zzOther">1</definedName></definedNames>')],
    style: [STYLES, /<cellStyle name="[^"]*"/, '<cellStyle name="zzOther"'],
  };
  for (const [what, edit] of Object.entries(spoilt)) await check(before, edited(before, edit), NOTHING, `spoilt ${what}`, 'different');
}

/** Numbers `Int` does not hold where it has 32 bits. Any answer will do, if it is the native one. */
async function largeNumbers() {
  const [small, macros] = [heal('small-0.xlsx'), heal('macros-0.xlsm')];
  const large = ['2147483647', '2147483648', '4294967295', '4294967296', '9223372036854775807', '9223372036854775808', '-2147483649'];
  const made = [];
  for (const number of large) {
    made.push(['style of a cell', small, edited(small, [SHEET, /(<c [^>]*?)( s="\d+")?(?=[ >\/])/, `$1 s="${number}"`])]);
    made.push(['row', small, edited(small, [SHEET, /<row r="\d+"/, `<row r="${number}"`])]);
    made.push(['text', small, edited(small, [SHEET, / t="s"([^>]*)><v>\d+</, ` t="s"$1><v>${number}<`])]);
    made.push(['format', small, edited(small, [STYLES, /numFmtId="\d+"/, `numFmtId="${number}"`])]);
    made.push(['id of a sheet', small, edited(small, ['xl/workbook.xml', /sheetId="\d+"/, `sheetId="${number}"`])]);
    made.push(['count', small, edited(small, [STYLES, /(<cellXfs count=)"\d+"/, `$1"${number}"`])]);
    made.push(['font', small, edited(small, [STYLES, /(<cellXfs[^]*?fontId=)"\d+"/, `$1"${number}"`])]);
  }
  // a compound file: where the folder starts, how long the chain is, the first sectors of the table
  for (const place of [44, 48, 60, 64, 68, 72, 76, 80]) {
    for (const number of [0x7fffffff, 0x80000000, 0x7ffffff0, 0xfffffffa, 0x00800000]) {
      for (const shift of [9, 12]) {
        const parts = unpack(macros);
        const project = Buffer.from(parts.get('xl/vbaProject.bin'));
        project.writeUInt16LE(shift, 30);
        if (shift === 12) project.writeUInt16LE(4, 26);
        project.writeUInt32LE(number, place);
        parts.set('xl/vbaProject.bin', project);
        made.push([`macros, byte ${place}, sectors of ${1 << shift}`, macros, pack(parts)]);
      }
    }
  }
  for (const [title, before, book] of made) {
    const extension = before === macros ? 'xlsm' : 'xlsx';
    await ask({ schema: 1, want: 'panel', extension, language: 'en' }, { book }, title);
    await ask({ schema: 1, want: 'check', language: 'en', tasks: NOTHING }, { before, book }, title);
    await ask({ schema: 1, want: 'check', language: 'en', tasks: NOTHING }, { before: book, book }, title);
  }
}

async function bomb() {
  const parts = unpack(heal('small-0.xlsx'));
  const sheet = parts.get(SHEET).toString();
  parts.set(SHEET, Buffer.from(sheet.replace('<sheetData>', `<sheetData>${' '.repeat(300 << 20)}`)));
  const book = pack(parts);
  const found = await ask({ schema: 1, want: 'panel', extension: 'xlsx', language: 'en' }, { book }, 'a zip bomb');
  if (parsed(found)?.unchecked.length === 0) fail('a zip bomb: read to the end');
  if (found && found.memory > 256 << 20) fail(`a zip bomb: ${found.memory >> 20} MB`);
}

async function badRequests() {
  const book = heal('small-0.xlsx');
  for (const request of [{}, { schema: 2, want: 'panel', extension: null, language: 'en' }, { schema: 1, want: 'panel', extension: '../x', language: 'en' },
    { schema: 1, want: 'panel', extension: null, language: 'xx' }, { schema: 1, want: 'check', language: 'en' }, { schema: 1, want: 'report', key: 'zz'.repeat(32) }]) {
    const { code, unsupported } = await inModule(request, { book });
    if (code !== 64 || unsupported.length > 0) fail(`a wrong request: ${JSON.stringify(request)} ended with ${code}`);
  }
}

async function texts() {
  const { WASI } = await import('node:wasi');
  const input = openSync(join(fixtures, 'Unicode/foundation.txt'), 'r');
  const wasi = new WASI({ version: 'preview1', args: ['wasmtext'], stdin: input, returnOnExit: true });
  const code = wasi.start(await WebAssembly.instantiate(await WebAssembly.compile(readFileSync(options.text)), wasi.getImportObject()));
  closeSync(input);
  if (code !== 0) fail('the texts are not those of Foundation');
}

/** One run in a process of its own each, so that the peak is of this run. */
function measure() {
  const [path, want] = positionals;
  if (want === 'panel' || want === 'check') return measureOne(path, want);
  for (const book of positionals) {
    for (const kind of ['panel', 'check']) {
      process.stdout.write(execFileSync(process.execPath, [fileURLToPath(import.meta.url), '--module', options.module, '--measure', '--', book, kind]));
    }
  }
}

async function measureOne(path, want) {
  const book = readFileSync(path);
  const request = want === 'panel' ? { schema: 1, want, extension: extname(path).slice(1), language: 'en' } : { schema: 1, want, language: 'en', tasks: NOTHING };
  const start = performance.now();
  const { code, answer, memory, progress } = await inModule(request, want === 'panel' ? { book } : { book, before: book });
  const seconds = ((performance.now() - start) / 1_000).toFixed(1);
  const steps = progress.trimEnd().split('\n').length;
  console.log(JSON.stringify({ bookMB: +(book.length / 1e6).toFixed(1), want, code, seconds: +seconds, moduleMB: Math.round(memory / 1e6), rssMB: Math.round(process.resourceUsage().maxRSS / 1e3), answerKB: Math.round((answer?.length ?? 0) / 1e3), steps }));
}

if (options.measure) {
  await measure();
} else {
  if (options.text) await texts();
  if (options.native || options.xlopt) await books();
  if (options.native) for (const step of [goldens, pairs, largeNumbers, bomb, badRequests]) await step();
  console.log(`asked: ${JSON.stringify(counted)}, ${failures.length} differences`);
  process.exitCode = failures.length > 0 ? 1 : 0;
}
