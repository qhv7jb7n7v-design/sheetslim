import assert from 'node:assert/strict';
import { test } from 'node:test';
import { officeStub } from './office-stub.js';

const book = (more) => officeStub({
  names: [{ name: 'A' }, { name: 'B', sheet: 'S' }, { name: 'C', isHidden: true }], styles: [{ name: 'X' }, { name: 'Y' }],
  sheets: [{ name: 'S', rows: [8, 9, 10], isProtected: true }, { name: 'H', visibility: 'Hidden' }], ...more,
});
const removeAll = (excel, options) => excel.Excel.run(options, async (context) => {
  context.workbook.names.getItem('a').delete();
  await context.sync();
  context.workbook.worksheets.getItem('S').getRange('9:10').clear('RemoveHyperlinks');
  await context.sync();
});

test('names and rows go in one step of undo, or in two without 1.20', async () => {
  const excel = book();
  await removeAll(excel, { mergeUndoGroup: true });
  assert.deepEqual([excel.book.names.length, excel.book.sheets[0].rows], [2, [8]]);
  assert.equal(excel.undo(), true);
  assert.deepEqual([excel.book.names.length, excel.book.sheets[0].rows, excel.undo()], [3, [8, 9, 10], false]);
  const old = book({ api: { ExcelApi: '1.14' } });
  await removeAll(old, { mergeUndoGroup: true });
  assert.deepEqual([old.undo(), old.book.names.length, old.undo(), old.book.names.length], [true, 2, true, 3]);
});

test('a style takes the history with it', async () => {
  const excel = book();
  await removeAll(excel, {});
  await excel.Excel.run(async (context) => { context.workbook.styles.getItem('X').delete(); });
  assert.deepEqual([excel.book.styles.map(({ name }) => name), excel.undo(), excel.book.names.length], [['Y'], false, 2]);
});

test('an error half way rolls nothing back; a property has to be loaded', async () => {
  const excel = book();
  excel.failAt.sync = 2;
  await assert.rejects(removeAll(excel, {}), { code: 'GeneralException' });
  assert.deepEqual([excel.book.names.length, excel.book.sheets[0].rows.length], [2, 3]);
  await excel.Excel.run(async (context) => {
    const { workbook } = context;
    assert.throws(() => workbook.readOnly, /PropertyNotLoaded/);
    workbook.load('readOnly');
    const missing = workbook.worksheets.getItemOrNullObject('no such sheet');
    const { protection } = workbook.worksheets.getItem('S');
    protection.load('protected');
    await context.sync();
    assert.deepEqual([workbook.readOnly, missing.isNullObject, protection.protected], [false, true, true]);
    workbook.worksheets.getItem('H').activate();
    await assert.rejects(context.sync(), { code: 'InvalidOperation' });
  });
});

test('two files at a time, no more', () => {
  const { Office, log } = book({ bytes: new Uint8Array(10) });
  const files = [];
  const open = () => Office.context.document.getFileAsync('compressed', { sliceSize: 4 }, (answer) => files.push(answer));
  open(); open(); open();
  assert.deepEqual([files.map(({ status }) => status), files[0].value.sliceCount, log.openFiles], [['succeeded', 'succeeded', 'failed'], 3, 2]);
  files[0].value.getSliceAsync(2, ({ value }) => assert.deepEqual(value, { index: 2, size: 2, data: [0, 0] }));
  files[0].value.closeAsync(() => {});
  assert.equal(log.openFiles, 1);
});
