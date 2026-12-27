import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { Backup, copyAdvice, copyExtension, copyFileName, waysBack } from '../src/pane/backup.js';
import { SLICE_BYTES, readBook } from '../src/pane/book-reader.js';
import { STRINGS } from '../src/pane/strings.js';
import { fakeOffice, noise } from './excel-file-fake.mjs';

const RU = STRINGS.ru['panel.copy.fileName'];
const EN = STRINGS.en['panel.copy.fileName'];

/** A page that keeps what a save window would get. */
function fakePage() {
  const log = { windows: [], revoked: [], inPage: 0 };
  let last = 0;
  return {
    log,
    URL: {
      createObjectURL: (blob) => { last += 1; log.windows.push({ url: `blob:${last}`, blob }); return `blob:${last}`; },
      revokeObjectURL: (url) => log.revoked.push(url),
    },
    document: {
      body: { append: () => { log.inPage += 1; } },
      createElement: (tag) => {
        assert.equal(tag, 'a');
        return {
          remove: () => { log.inPage -= 1; },
          click() {
            assert.equal(log.inPage, 1);
            assert.ok(!log.revoked.includes(this.href), 'an address already taken back');
            log.clicked = { url: this.href, name: this.download };
          },
        };
      },
    },
  };
}

/** A package of empty parts with these names. */
function zip(names, comment = '') {
  const parts = [];
  let size = 0;
  for (const name of names) {
    const bytes = new TextEncoder().encode(name);
    const head = new DataView(new ArrayBuffer(46));
    head.setUint32(0, 0x02014b50, true);
    head.setUint16(28, bytes.length, true);
    parts.push(head.buffer, bytes);
    size += 46 + bytes.length;
  }
  const end = new DataView(new ArrayBuffer(22));
  end.setUint32(0, 0x06054b50, true);
  end.setUint16(10, names.length, true);
  end.setUint32(12, size, true);
  end.setUint32(16, 5, true);
  end.setUint16(20, comment.length, true);
  return new Blob(['start', ...parts, end.buffer, comment]);
}
const PLAIN = zip(['[Content_Types].xml', 'xl/workbook.xml']);
const MACROS = zip(['[Content_Types].xml', 'xl/workbook.xml', 'xl/vbaProject.bin']);

test('the copy is the export byte for byte, under the name of the workbook', async () => {
  const bytes = noise(SLICE_BYTES + 321);
  const { blob } = await readBook({ office: fakeOffice(bytes).office, limit: 1e9, keep: true });
  const page = fakePage();
  const backup = new Backup({ bookName: 'Бюджет отдела.xlsx', extension: 'xlsx', template: RU }, page);
  assert.equal(backup.blob, null);
  assert.throws(() => backup.offer());
  await backup.setBook(blob);
  assert.equal(backup.offer(), 'Бюджет отдела (до лечения).xlsx');
  const { log } = page;
  assert.deepEqual([log.clicked.name, log.clicked.url, log.inPage], ['Бюджет отдела (до лечения).xlsx', 'blob:1', 0]);
  assert.ok(Buffer.from(await log.windows[0].blob.arrayBuffer()).equals(bytes));
  assert.deepEqual(log.revoked, [], 'the window may still be reading');
  backup.dispose();
  assert.deepEqual([log.revoked, backup.blob, backup.offered], [['blob:1'], null, null]);
});

test('the workbook read again after the copy', async () => {
  const page = fakePage();
  const backup = new Backup({ bookName: 'A.xlsx', extension: 'xlsx', template: EN }, page);
  await backup.setBook(PLAIN);
  assert.equal(backup.needsComparing, false, 'nothing was offered');
  backup.offer();
  backup.offer();
  assert.deepEqual([page.log.windows.length, page.log.revoked], [1, []], 'a second click keeps the first window alive');
  assert.equal(backup.needsComparing, false);

  const second = zip(['xl/workbook.xml']);
  await backup.setBook(second);
  assert.equal(backup.needsComparing, true);
  assert.deepEqual([backup.offered, backup.blob], [PLAIN, second], 'both sides for the core');
  backup.keepOffered();
  assert.deepEqual([backup.needsComparing, backup.offered, page.log.revoked], [false, second, ['blob:1']], 'the old bytes go');

  const third = zip(['xl/styles.xml']);
  await backup.setBook(third);
  assert.equal(backup.needsComparing, true);
  backup.offer();
  assert.deepEqual([backup.needsComparing, page.log.windows.at(-1).blob], [false, third]);
  backup.dispose();
  assert.deepEqual(page.log.revoked, ['blob:1', 'blob:2']);
});

test('after the clean-up the copy is still the workbook before it', async () => {
  const page = fakePage();
  const backup = new Backup({ bookName: 'A.xlsx', extension: 'xlsx', template: EN }, page);
  await backup.setBook(PLAIN);
  backup.keepOffered();
  assert.equal(backup.offered, null, 'nothing was offered, nothing is kept as such');
  backup.offer();
  assert.equal(page.log.windows[0].blob, PLAIN);
});

test('every row of the table of section 6', () => {
  const saved = { isDirty: false, wasSaved: true, autoSave: false, isShared: false };
  const reason = (change) => copyAdvice({ ...saved, ...change }).reason;
  assert.deepEqual(copyAdvice(saved), { needsScreen: false, reason: 'none', text: null, byHand: null });
  assert.equal(reason({ isDirty: true }), 'unsure');
  assert.equal(reason({ wasSaved: false }), 'new');
  assert.equal(reason({ wasSaved: false, isDirty: true }), 'new');
  for (const isDirty of [true, false]) {
    for (const wasSaved of [true, false]) {
      assert.equal(reason({ isDirty, wasSaved, autoSave: true }), 'live', 'in any state of the workbook');
      assert.equal(reason({ isDirty, wasSaved, isShared: true }), 'live');
    }
  }
  assert.deepEqual([reason({ isDirty: null }), reason({ wasSaved: null }), reason({ autoSave: null }), reason({ isShared: null })],
    ['unsure', 'new', 'live', 'live'], 'no answer of Excel is the worse answer');
  for (const change of [{ isDirty: true }, { wasSaved: false }, { autoSave: true }]) {
    const { text, byHand } = copyAdvice({ ...saved, ...change });
    for (const words of [STRINGS.ru, STRINGS.en]) assert.ok(words[text] && words[byHand]);
  }
});

test('the ways back: nothing is promised that may not work', () => {
  const disk = { autoSave: false, isShared: false, wasSaved: true, hasOneUndo: true, areStylesTouched: false };
  const ways = (change) => Object.entries(waysBack({ ...disk, ...change })).filter(([, is]) => is).map(([name]) => name);
  assert.deepEqual(ways({}), ['undo', 'closeWithoutSaving']);
  assert.deepEqual(ways({ areStylesTouched: true }), ['closeWithoutSaving']);
  assert.deepEqual(ways({ hasOneUndo: false }), ['closeWithoutSaving'], 'Excel before 1.20');
  assert.deepEqual(ways({ wasSaved: false }), ['undo']);
  assert.deepEqual(ways({ autoSave: true }), ['undo', 'versionHistory']);
  assert.deepEqual(ways({ isShared: true, areStylesTouched: true }), ['versionHistory']);
  assert.deepEqual(ways({ autoSave: null }), ['undo', 'versionHistory'], 'not known: closing is not advised');
});

test('names of files', () => {
  const name = (bookName, extension = 'xlsx', template = EN) => copyFileName({ bookName, extension, template });
  assert.equal(name('Budget.xlsx'), 'Budget (before the clean-up).xlsx');
  assert.equal(name('Книга1', 'xlsx', RU), 'Книга1 (до лечения).xlsx');
  assert.equal(name('Report 1.25.XLSM', 'xlsm'), 'Report 1.25 (before the clean-up).xlsm');
  assert.equal(name(null), 'SheetSlim (before the clean-up).xlsx');
  assert.equal(name('a/b\\c:d*e?f"g<h>i|j\n.xlsx'), 'a_b_c_d_e_f_g_h_i_j (before the clean-up).xlsx');
  assert.equal(name('$& $1.xlsx'), '$& $1 (before the clean-up).xlsx');
  assert.equal(name('con.a.xlsx'), '_con.a (before the clean-up).xlsx');
  assert.equal(name('..hidden.xlsx'), 'hidden (before the clean-up).xlsx');
  assert.equal(name('photo\u202Exslx.exe.xlsx'), 'photoxslx.exe (before the clean-up).xlsx', 'no text turned around');
  assert.equal(name('\ud800a.xlsx'), '\ufffda (before the clean-up).xlsx');
  for (const [book, template] of [['я'.repeat(300), RU], ['👨‍👩‍👧'.repeat(60), EN], ['a'.repeat(255), EN]]) {
    const long = name(`${book}.xlsx`, 'xlsx', template);
    assert.ok(Buffer.byteLength(long) <= 200, `${Buffer.byteLength(long)}`);
    assert.ok(long.endsWith(`… ${template.replace('{book} ', '')}.xlsx`) && !long.includes('\ufffd'), long);
  }
});

test('the extension Excel will open', async () => {
  const cases = [
    [PLAIN, 'xlsx', 'xlsx'], [PLAIN, 'xlsm', 'xlsm'], [PLAIN, null, 'xlsx'], [MACROS, null, 'xlsm'], [MACROS, 'xlsx', 'xlsm'], [MACROS, 'xltx', 'xltm'],
    [zip(['xl/macrosheets/sheet1.xml']), null, 'xlsm'], [zip(['xl/vbaProject.bin'], 'a comment'), null, 'xlsm'],
    [zip(['docs/xl/vbaProject.bin.txt']), null, 'xlsx'], [new Blob([]), null, 'xlsx'], [new Blob([noise(100_000)]), 'xlsx', 'xlsx'],
  ];
  for (const [blob, known, expected] of cases) assert.equal(await copyExtension(blob, known), expected);
  const broken = new Uint8Array(await MACROS.arrayBuffer());
  for (let at = 0; at < broken.length; at += 1) {
    const changed = broken.slice();
    changed[at] ^= 0xff;
    assert.ok(['xlsx', 'xlsm'].includes(await copyExtension(new Blob([changed]), null)), 'never an error');
  }
});

test('the module never says that a file was written', () => {
  const source = readFileSync(new URL('../src/pane/backup.js', import.meta.url), 'utf8');
  assert.doesNotMatch(source, /isSaved|copySaved|wasWritten|isWritten/);
  assert.doesNotMatch(source, /\.save\(|\.close\(/);
});

test('two readings at once: the newer one stays, and none after the end', async () => {
  const slow = (blob) => Object.assign(blob, { slice: (...range) => {
    const part = Blob.prototype.slice.apply(blob, range);
    return { arrayBuffer: async () => { await new Promise((done) => { setTimeout(done, 20); }); return part.arrayBuffer(); } };
  } });
  const old = slow(new Blob(['old'.repeat(20)]));
  const fresh = new Blob(['new'.repeat(20)]);
  const backup = new Backup({ bookName: 'A.xlsx', extension: 'xlsx', template: EN }, fakePage());
  await Promise.all([backup.setBook(old), backup.setBook(fresh)]);
  assert.equal(backup.blob, fresh);
  const reading = backup.setBook(old);
  backup.dispose();
  await reading;
  assert.equal(backup.blob, null);
});
