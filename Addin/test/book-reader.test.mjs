import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setTimeout as pause } from 'node:timers/promises';
import { BOOK_LIMITS, BookReadError, bookLimit, SLICE_BYTES, describeBook, readBook } from '../src/pane/book-reader.js';
import { failed, fakeOffice, noise, ok } from './excel-file-fake.mjs';

const BOOK = noise(2 * SLICE_BYTES + 777);
const quick = { silenceMs: 60, closeMs: 60 };

async function read(faults = {}, options = {}, bytes = BOOK) {
  const { office, log } = fakeOffice(bytes, faults);
  const chunks = [];
  const result = readBook({ office, limit: BOOK_LIMITS.other, onChunk: (chunk) => { chunks.push(chunk); }, ...quick, silenceMs: 5_000, ...options });
  return { result: await result.catch((error) => error), log, chunks };
}

function refused({ result, log }, code) {
  assert.ok(result instanceof BookReadError, String(result));
  assert.equal(result.code, code);
  assert.equal(log.open, 0, 'a file of Excel is still open');
}

for (const kind of ['array', 'bytes', 'buffer']) {
  test(`the workbook arrives whole, slices as ${kind}`, async () => {
    const original = BOOK.slice();
    const { result, log, chunks } = await read({ kind }, { keep: true });
    assert.deepEqual([result.size, result.isClosed, log.asked, log.open], [BOOK.length, true, [0, 1, 2], 0]);
    assert.ok(chunks.every((chunk) => chunk.byteOffset === 0 && chunk.buffer.byteLength === chunk.length), 'each owns its buffer');
    assert.ok(Buffer.concat(chunks).equals(original));
    assert.ok(Buffer.from(await result.blob.arrayBuffer()).equals(original));
    assert.ok(log.slices.every((slice) => slice.data === null), 'the slice lets go of its data');
    chunks[0].fill(0);
    assert.ok(Buffer.from(BOOK).equals(original), 'the bytes are not those of Excel');
  });
}

test('an array of numbers lives only until it is bytes: one at a time', async () => {
  let previous = null;
  const { result } = await read({
    slice: (index, slice, file) => {
      if (previous) assert.equal(previous.data, null, `slice ${index} is asked for while the array of the last one is alive`);
      previous = slice;
      assert.ok(Array.isArray(slice.data) && file);
    },
  });
  assert.equal(result.size, BOOK.length);
});

test('the bytes may be given away at once, the kept workbook stays whole', async () => {
  const { office } = fakeOffice(BOOK);
  const { blob } = await readBook({ office, limit: 1e9, keep: true, onChunk: (chunk) => { structuredClone(chunk, { transfer: [chunk.buffer] }); } });
  assert.ok(Buffer.from(await blob.arrayBuffer()).equals(BOOK));
});

test('without `keep` nothing is kept', async () => {
  assert.equal((await read()).result.blob, null);
});

test('a Mac takes larger workbooks, a platform without a name the smaller ones', () => {
  const PlatformType = { Mac: 'Mac', PC: 'PC' };
  const of = (platform, types = PlatformType) => bookLimit({ PlatformType: types, context: { platform } });
  assert.deepEqual([of('Mac'), of('PC'), of(undefined), of(undefined, {}), bookLimit(null)],
    [BOOK_LIMITS.mac, BOOK_LIMITS.other, BOOK_LIMITS.other, BOOK_LIMITS.other, BOOK_LIMITS.other]);
});

test('a workbook over the limit is not read, only its size is asked', async () => {
  const over = await read({}, { limit: BOOK.length - 1 });
  refused(over, 'tooLarge');
  assert.deepEqual([over.result.size, over.result.limit, over.log.asked, over.log.closed], [BOOK.length, BOOK.length - 1, [], 1]);
  assert.equal((await read({}, { limit: BOOK.length })).result.size, BOOK.length);
  await assert.rejects(readBook({ office: fakeOffice(BOOK).office }), TypeError, 'no limit, no reading');
});

test('Excel refuses at every step: the file is closed', async () => {
  refused(await read({ open: 'fail' }), 'excel');
  refused(await read({ open: 'throw' }), 'excel');
  for (const at of [0, 1, 2]) {
    const step = await read({ slice: (index) => (index === at ? failed('Internal', 5001) : undefined) });
    refused(step, 'excel');
    assert.deepEqual([step.result.excelCode, step.log.closed], [5001, 1]);
  }
});

test('what is not one whole file is refused', async () => {
  const change = (body) => ({ slice: (index, slice, file) => (index === 1 ? body(slice, file) : undefined) });
  const first = Array.from(BOOK.subarray(0, SLICE_BYTES));
  const cases = {
    'an empty slice': change((slice) => ok({ ...slice, data: [] })),
    'no data': change((slice) => ok({ ...slice, data: undefined })),
    'no slice': change(() => ok(undefined)),
    'an earlier slice again': change((slice) => ok({ ...slice, data: first })),
    'an earlier slice under its own number': change((slice) => ok({ ...slice, index: 0, data: first })),
    'a short slice': change((slice) => ok({ ...slice, data: slice.data.slice(1) })),
    'a long slice': change((slice) => ok({ ...slice, data: slice.data.concat(slice.data) })),
    'not bytes': change((slice) => { slice.data[5] = 256; }),
    'a fraction': change((slice) => { slice.data[5] = 1.5; }),
    'another size on the way': change((slice, file) => { file.size += 1; }),
    'another number of slices on the way': change((slice, file) => { file.sliceCount += 1; }),
  };
  for (const [name, faults] of Object.entries(cases)) {
    const { result, log } = await read(faults);
    assert.equal(result.code, 'excel', name);
    assert.equal(log.open, 0, name);
  }
  refused(await read({}, {}, new Uint8Array(0)), 'excel');
});

test('Excel is silent: the file is closed all the same, however late it opens', async () => {
  refused(await read({ slice: () => null }, quick), 'silent');
  const never = await read({ open: 'silent' }, quick);
  refused(never, 'silent');
  const within = await read({ open: 90 }, quick);
  refused(within, 'silent');
  assert.equal(within.log.closed, 1, 'it opened while the end was waiting');
  const late = await read({ open: 200 }, quick);
  assert.deepEqual([late.result.code, late.log.opened], ['silent', 0]);
  await pause(200);
  assert.deepEqual([late.log.opened, late.log.closed, late.log.open], [1, 1, 0]);
});

test('a file Excel does not close does not spoil the workbook', async () => {
  for (const close of ['fail', 'silent']) {
    const { result } = await read({ close }, { closeMs: 30 });
    assert.deepEqual([result.size, result.isClosed], [BOOK.length, false]);
  }
});

test('stopping: before, while opening, between slices, during a slice', async () => {
  refused(await read({}, { signal: AbortSignal.abort() }), 'stopped');

  const opening = new AbortController();
  setTimeout(() => opening.abort(), 10);
  const early = await read({ open: 40 }, { signal: opening.signal });
  refused(early, 'stopped');
  assert.deepEqual([early.log.closed, early.log.asked], [1, []]);

  const between = new AbortController();
  const middle = await read({}, { signal: between.signal, onChunk: () => between.abort() });
  refused(middle, 'stopped');
  assert.deepEqual(middle.log.asked, [0]);

  const during = new AbortController();
  setTimeout(() => during.abort(), 20);
  const slow = await read({ delay: 60 }, { signal: during.signal, closeMs: 500 });
  refused(slow, 'stopped');
  assert.deepEqual([slow.log.asked, slow.log.slices.length], [[0], 1], 'closed after the slice on its way, not under it');
});

test('an error of the one who takes the bytes closes the file and comes as it is', async () => {
  const mine = new Error('mine');
  const { result, log } = await read({}, { onChunk: () => { throw mine; } });
  assert.equal(result, mine);
  assert.equal(log.open, 0);
});

test('two workbooks at once do not mix, and ten readings in a row leave no file open', async () => {
  const other = noise(SLICE_BYTES + 5, 99);
  const [a, b] = await Promise.all([read({ delay: 3 }), read({ delay: 2 }, {}, other)]);
  assert.ok(Buffer.concat(a.chunks).equals(BOOK));
  assert.ok(Buffer.concat(b.chunks).equals(other));

  const { office, log } = fakeOffice(noise(5_000), { delay: 1 });
  const both = await Promise.all([1, 2].map(() => readBook({ office, limit: 1e6 })));
  assert.deepEqual(both.map(({ size }) => size), [5_000, 5_000], 'two files of one Excel');
  for (let turn = 0; turn < 10; turn += 1) await readBook({ office, limit: 1e6 });
  assert.deepEqual([log.opened, log.open], [12, 0]);
});

test('an Excel that cannot hand over a file', async () => {
  for (const office of [undefined, {}, { context: { document: {} } }]) {
    await assert.rejects(readBook({ office, limit: 1 }), { code: 'unavailable' });
  }
});

test('the name of the workbook, from Excel or from its address', async () => {
  const describe = (name, url) => describeBook({
    waitMs: 30,
    office: { context: { document: { url } } },
    excel: name instanceof Error ? { run: async () => { throw name; } } : name === null ? { run: () => new Promise(() => {}) }
      : name === undefined ? undefined : {
        run: async (body) => {
          const workbook = { load(what) { this.asked = what; } };
          return body({ workbook, sync: async () => { workbook[workbook.asked] = name; } });
        },
      },
  });
  const cases = [
    ['Budget.XLSX', '/x/Budget.XLSX', 'Budget.XLSX', 'xlsx', true],
    ['Книга1', '', 'Книга1', null, true],
    ['Report 1.25', '', 'Report 1.25', null, true],
    ['Budget', 'https://a.sharepoint.com/d/%D0%91%20b.xlsm?web=1#x', 'Budget', 'xlsm', true],
    [undefined, 'https://a.sharepoint.com/d/%D0%91%20b.xlsm?web=1', 'Б b.xlsm', 'xlsm', true],
    [new Error('editing'), '/Users/a/100% done #1.xlsx', '100% done #1.xlsx', 'xlsx', true],
    [null, 'C:\\Books\\old.xlsb', 'old.xlsb', 'xlsb', false],
    ['data.csv', undefined, 'data.csv', 'csv', false],
    ['t.xltx', undefined, 't.xltx', 'xltx', false],
    [undefined, null, null, null, true],
  ];
  for (const [name, url, ...expected] of cases) assert.deepEqual(Object.values(await describe(name, url)), expected, String(url));
});

/** An Excel with the mark "not saved yet" that its own export takes off, as on Windows. */
function marked(isDirty, { bytes = noise(5_000), faults = {}, drops = true, refuses = 0, whileOpening = () => {}, isDeaf = false } = {}) {
  const { office, log } = fakeOffice(bytes, faults);
  const book = { isDirty, writes: 0, whenOpen: [], left: refuses, handlers: new Set() };
  /** A person's edit; `isTold`: Excel says so. */
  book.edit = (isTold = true) => {
    book.isDirty = true;
    if (isTold) for (const handler of book.handlers) handler({ worksheetId: 'A', address: 'B2', triggerSource: 'Unknown' });
  };
  const event = (queue) => ({ add(handler) {
    if (isDeaf) throw new Error('no such event');
    queue.push(() => book.handlers.add(handler));
    return { remove: () => book.handlers.delete(handler) };
  } });
  const { document } = office.context;
  const open = document.getFileAsync;
  document.getFileAsync = (type, options, done) => open(type, options, (answer) => {
    whileOpening(book);
    if (drops && answer.status === 'succeeded') book.isDirty = false;
    done(answer);
  });
  const excel = {
    async run(...args) {
      const queue = [];
      const seen = {};
      const workbook = {
        worksheets: new Proxy({}, { get: () => event(queue) }),
        load(what) { assert.equal(what, 'isDirty'); queue.push(() => { seen.value = book.isDirty; }); },
        get isDirty() { return seen.value; },
        set isDirty(value) {
          assert.deepEqual([value, args[0]], [true, { delayForCellEdit: true }]);
          queue.push(() => {
            if (book.left > 0) { book.left -= 1; throw new Error('busy'); }
            book.isDirty = value; book.writes += 1; book.whenOpen.push(log.open);
          });
        },
      };
      return args.at(-1)({ workbook, sync: async () => { for (const step of queue.splice(0)) step(); } });
    },
  };
  return { office, excel, book, log };
}

test('unsaved work stays marked as unsaved, also when the reading ends badly', async () => {
  const cases = {
    'read to the end': [{}, {}, null],
    'over the limit': [{}, { limit: 10 }, 'tooLarge'],
    'a slice is refused': [{ faults: { slice: () => failed('Internal', 5001) } }, {}, 'excel'],
    'silent in the middle': [{ faults: { slice: () => null } }, { silenceMs: 40, closeMs: 40 }, 'silent'],
    'Excel is busy at first': [{ refuses: 2 }, {}, null],
  };
  for (const [name, [more, options, code]] of Object.entries(cases)) {
    const at = marked(true, more);
    const error = await readBook({ ...at, limit: 1e6, ...options }).then(() => null, (one) => one.code);
    assert.deepEqual([error, at.book.isDirty, at.book.writes, at.log.open], [code, true, 1, 0], name);
    assert.deepEqual(at.book.whenOpen, [1], `${name}: at once, before the slices`);
  }
});

test('a file that opens after "Stop" drops the mark too, and it is put back', async () => {
  const at = marked(true, { faults: { open: 60 } });
  const stop = new AbortController();
  const reading = readBook({ ...at, limit: 1e6, signal: stop.signal, closeMs: 10 });
  setTimeout(() => stop.abort(), 20);
  await assert.rejects(reading, { code: 'stopped' });
  await pause(100);
  assert.deepEqual([at.book.isDirty, at.log.open], [true, 0]);
});

test('an edit while Excel prepares the file of a saved workbook: the mark is there afterwards', async () => {
  const told = marked(false, { whileOpening: (book) => book.edit() });
  await readBook({ ...told, limit: 1e6, closeMs: 30 });
  assert.deepEqual([told.book.isDirty, told.book.writes, told.book.whenOpen], [true, 1, [1]], 'at once');
  const late = marked(false, { whileOpening: (book) => { book.edit(false); setTimeout(() => { for (const handler of book.handlers) handler({ worksheetId: 'A', address: 'B2' }); }, 30); } });
  await readBook({ ...late, limit: 1e6, closeMs: 60 });
  assert.equal(late.book.isDirty, false);
  await pause(100);
  assert.equal(late.book.isDirty, true, 'Excel told of it after the end');
  const deaf = marked(false, { isDeaf: true });
  await readBook({ ...deaf, limit: 1e6, closeMs: 30 });
  assert.equal(deaf.book.isDirty, true, 'nobody can tell: a needless question is better');
  const stopped = marked(false, { faults: { open: 60 } });
  const stop = new AbortController();
  setTimeout(() => stop.abort(), 20);
  await assert.rejects(readBook({ ...stopped, limit: 1e6, signal: stop.signal, closeMs: 10 }), { code: 'stopped' });
  await pause(100);
  assert.equal(stopped.book.isDirty, true);
  assert.deepEqual([told, late, deaf, stopped].map(({ book }) => book.handlers.size), [0, 0, 0, 0], 'nobody listens any more');
});

test('the mark is written only where it was and is gone: a write costs the history of undo', async () => {
  for (const [isDirty, drops] of [[false, true], [true, false]]) {
    const at = marked(isDirty, { drops });
    await readBook({ ...at, limit: 1e6 });
    assert.deepEqual([at.book.isDirty, at.book.writes], [isDirty, 0]);
  }
  const mute = marked(true);
  const { run } = mute.excel;
  let calls = 0;
  mute.excel.run = (...args) => ((calls += 1) === 1 ? Promise.reject(new Error('a cell is being edited')) : run(...args));
  await readBook({ ...mute, limit: 1e6 });
  assert.equal(mute.book.isDirty, true, 'not known counts as not saved');
});
