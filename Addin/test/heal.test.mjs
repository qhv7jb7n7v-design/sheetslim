import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setTimeout as pause } from 'node:timers/promises';
import { checkCheckReport } from '../src/pane/core-client.js';
import { checkUndone, heal } from '../src/pane/heal.js';
import { waysBack } from '../src/pane/backup.js';
import { areasOf, inBoth, inExcel, sameLines } from '../src/pane/heal-guard.js';
import { SECRET, healCore, healExcel, newBook, treatmentsOf } from './heal-excel-fake.mjs';

const EMPTY = { names: [], styles: [], rows: [] };
const NAMES = ['names', 'rows'];
/** Where the readings are counted: without the screen of the copy there is one less. The real Excel was never seen so. */
const saved = () => ({ ...newBook(), isDirty: false });

/** One clean-up. `ticks`: which kinds; `book`, `excel`, `core`: the faults; the rest goes to `heal`. */
async function run({ model = newBook(), ticks = ['names', 'styles', 'rows'], excel = {}, core = {}, onCopy, ...more } = {}) {
  const at = healExcel(model, excel);
  const brain = healCore(at, core);
  const start = structuredClone(model);
  const offered = more.offered ?? treatmentsOf(model);
  const lines = more.tasks ?? offered.filter(({ id }) => ticks.includes(id));
  const tasks = Object.fromEntries(Object.keys(EMPTY).map((kind) => [kind, lines.flatMap((line) => line.tasks[kind])]));
  const asked = [];
  const stages = [];
  const begun = performance.now();
  const result = await heal({
    client: brain.client, read: brain.read, excel: at.excel, office: at.office, extension: 'xlsx', language: 'ru', silenceMs: 400, ownMs: 5, offered, tasks: lines,
    onCopy: async (question) => { asked.push(question); return onCopy ? onCopy(asked.length, model, question) : 'without'; },
    ...more, onStage: (step) => { stages.push(step); more.onStage?.(step, model, at); },
  });
  const ms = performance.now() - begun;
  sane({ result, at, tasks });
  await pause(0); // the handlers go in the background
  if (!excel.fail) assert.equal([...at.log.handlers.values()].flat().length, 0, 'still listening');
  return { result, at, model, start, tasks, asked, stages, brain, ms };
}

const nameKey = ({ sheet, name }) => JSON.stringify([sheet ?? null, name]);

/** What must hold however it ended. */
function sane({ result, at, tasks }) {
  const { log, model } = at;
  assert.deepEqual(log.forbidden, [], 'a call the pane may not make');
  for (const change of log.changes) {
    if (change.kind === 'NamedItem') assert.ok(tasks.names.some((task) => nameKey(task) === nameKey(change.item)), 'a name nobody ticked');
    else if (change.kind === 'Style') assert.ok(tasks.styles.includes(change.item.name) && !change.item.builtIn, 'a style nobody ticked');
    else {
      const { sheet, first, last } = change.item;
      assert.ok(tasks.rows.some((task) => task.sheet === sheet && task.first <= first && task.last >= last), 'rows nobody ticked');
    }
  }
  const kinds = log.changes.map(({ kind }) => kind);
  assert.ok(!kinds.includes('Style') || kinds.indexOf('Style') > Math.max(kinds.lastIndexOf('NamedItem'), kinds.lastIndexOf('Range')), 'styles go last');
  if (kinds.includes('Style')) assert.deepEqual([result.areStylesTouched, result.canUndo], [true, false]);
  if (result.outcome === 'refused') assert.deepEqual([kinds, result.removed], [[], { names: 0, styles: 0, rows: 0 }]);
  else assert.ok(result.before instanceof Blob, 'the workbook before is there to be saved');
  if (result.outcome === 'done') {
    assert.deepEqual([result.kept, result.unknown], [EMPTY, EMPTY]);
    for (const task of tasks.names) assert.ok(!model.names.some((item) => nameKey(item) === nameKey(task)));
  }
  assert.ok(!JSON.stringify([result.error, result.reason, result.detail, result.outcome]).includes(SECRET), 'the workbook in an error');
  if (result.outcome === 'refused') return;
  // an exact account: what is said to be there is there, what is not named is gone
  const names = new Set(model.names.map(nameKey));
  const unknown = new Set(result.unknown.names.map(nameKey));
  const kept = new Set(result.kept.names.map(nameKey));
  for (const task of tasks.names) {
    const key = nameKey(task);
    if (unknown.has(key)) continue;
    assert.equal(kept.has(key), names.has(key), `${result.outcome}: a wrong word about a name`);
  }
  for (const name of tasks.styles) {
    if (!result.unknown.styles.includes(name)) assert.equal(result.kept.styles.includes(name), model.styles.some((item) => item.name === name), `${result.outcome}: ${name}`);
  }
}

test('the whole way: what was ticked is gone, the rest is as it was', async () => {
  const { result, model, start, at, stages, asked } = await run();
  assert.deepEqual([result.outcome, result.removed], ['done', { names: 7, styles: 5, rows: 8 }]);
  assert.deepEqual([result.canUndo, result.areStylesTouched, result.error, asked.length], [false, true, null, 1]);
  assert.deepEqual(model.names, start.names.filter((item) => !item.unused));
  assert.deepEqual(model.styles.map(({ name }) => name), ['Normal', 'Нужный']);
  assert.deepEqual(model.sheets.map(({ cells, data }) => [cells, data]), start.sheets.map(({ cells, data }) => [cells, data]));
  assert.deepEqual(at.log.runs.filter((options) => options.mergeUndoGroup).length, 1, 'names and rows are one step of undo');
  assert.deepEqual([...new Set(stages.map(({ stage }) => stage))], ['before', 'names', 'rows', 'check', 'styles', 'last']);
  assert.ok(stages.every(({ stage, canStop }) => canStop === !['styles', 'last'].includes(stage)));
  assert.ok(result.size.before > result.size.after);
});

test('every kind alone, and what undo may be promised for', async () => {
  for (const ticks of [['names'], ['rows'], NAMES]) {
    const { result, at, model, start, brain } = await run({ model: saved(), ticks });
    assert.deepEqual([result.outcome, result.canUndo, model.styles.length], ['done', true, start.styles.length]);
    assert.equal(at.undo(), true);
    assert.deepEqual(model, start, 'one step brings everything back');
    assert.equal((await checkUndone({ before: result.before, client: brain.client, read: brain.read, office: at.office, language: 'ru' })).isSame, true);
  }
  const styles = await run({ model: saved(), ticks: ['styles'] });
  assert.deepEqual([styles.result.outcome, styles.result.canUndo, styles.at.undo()], ['done', false, false]);
  assert.deepEqual([styles.brain.log.reads, styles.brain.log.asked], [2, ['panel', 'check', 'panel', 'check']], 'what cannot be undone waits for a comparison, here with itself');
  const none = await run({ model: saved(), ticks: [] });
  assert.equal(none.result.outcome, 'refused');
});

test('after "I have undone it" an incomplete undo is seen', async () => {
  const { result, at, brain } = await run({ ticks: NAMES });
  const { isSame } = await checkUndone({ before: result.before, client: brain.client, read: brain.read, office: at.office, language: 'ru' });
  assert.equal(isSame, false);
});

test('an Excel without 1.20: no promise of undo; without 1.14: nothing at all', async () => {
  const old = await run({ ticks: NAMES, excel: { api: 14 } });
  assert.deepEqual([old.result.outcome, old.result.canUndo], ['done', false]);
  assert.deepEqual(old.brain.log.asked.filter((want) => want === 'check').length, 2, 'nothing brings it back: a comparison first');
  const asIs = await run({ ticks: NAMES });
  assert.equal(asIs.brain.log.asked.filter((want) => want === 'check').length, 1, 'undo brings it back');
  for (const ticks of [['names'], ['rows'], ['names', 'rows', 'styles']]) {
    const { result, at } = await run({ ticks, excel: { api: 14 }, core: { core: (_, want) => (want === 'check' ? { result: 'failed' } : null) } });
    assert.deepEqual([result.outcome, result.error.code, at.log.changes], ['refused', 'notCompared', []]);
  }
  const older = await run({ excel: { api: 13 } });
  assert.deepEqual([older.result.reason, older.at.log.calls, older.brain.log.reads], ['old', [], 0]);
});

test('only what is in both lists, and in the same line of them', () => {
  const listed = { names: [{ name: 'a', isHidden: false }, { name: 'a', sheet: 'S', isHidden: false }], styles: ['x'], rows: [{ sheet: 'S', first: 10, last: 20 }, { sheet: 'S', first: 30, last: 40 }] };
  const ticked = {
    names: [{ name: 'a', sheet: null, isHidden: false }, { name: 'A', isHidden: false }, { name: 'a', sheet: 'T', isHidden: false }, { name: 'a', sheet: 'S', isHidden: true }],
    styles: ['X', 'x', 'x'], rows: [{ sheet: 'S', first: 15, last: 35 }, { sheet: 'T', first: 10, last: 20 }],
  };
  const at = (id, tasks) => [{ id, tasks }];
  assert.deepEqual(inBoth(at('a', ticked), at('a', listed)), {
    names: [{ name: 'a', sheet: null, isHidden: false }], styles: ['x'], rows: [{ sheet: 'S', first: 15, last: 20 }, { sheet: 'S', first: 30, last: 35 }],
  });
  assert.deepEqual(inBoth(at('a', ticked), at('b', listed)), EMPTY);
  assert.ok(sameLines(at('a', listed), [{ id: 'empty', tasks: EMPTY }, ...at('a', { ...listed, names: [...listed.names].reverse() })]));
  assert.ok(!sameLines(at('a', listed), at('b', listed)));
  assert.ok(!sameLines(at('a', listed), at('a', { ...listed, rows: [{ sheet: 'S', first: 10, last: 40 }] })));
});

test('the list is another one than on the screen: nothing is touched, the new report comes back', async () => {
  const model = newBook();
  const offered = treatmentsOf(model);
  model.names.push({ sheet: null, name: 'новое', formula: '=#REF!', visible: true, unused: true });
  const { result } = await run({ model, offered, tasks: offered });
  assert.deepEqual([result.reason, result.detail, result.report.treatments[0].tasks.names.length], ['changed', 'list', 8]);
  const locked = newBook();
  const before = treatmentsOf(locked);
  locked.isLocked = true;
  const refused = await run({ model: locked, offered: before, tasks: before });
  assert.deepEqual([refused.result.reason, refused.result.detail], ['changed', 'protected']);
  assert.equal((await run({ model: { ...newBook(), readOnly: true } })).result.reason, 'readOnly');
});

test('a protected sheet keeps its rows and names even if the list has them', async () => {
  const model = newBook();
  const offered = treatmentsOf(model);
  model.sheets[1].isLocked = true;
  const { result } = await run({ model, offered, tasks: offered, listOf: () => offered });
  assert.deepEqual([result.outcome, result.detail, result.kept.names.length, result.kept.rows.length], ['partly', 'changed', 1, 1]);
  assert.ok(model.names.some((item) => item.sheet === 'Свод' && item.unused));
});

// MARK: the copy

test('the copy is offered where the file on the disk is no way back', async () => {
  const reasons = [[{ isDirty: false }, []], [{}, ['unsure']], [{ wasSaved: false }, ['new']], [{ autoSave: true }, ['live']], [{ isShared: true }, ['live']]];
  for (const [facts, expected] of reasons) {
    const { result, asked, brain } = await run({ model: { ...newBook(), ...facts }, onCopy: () => 'copied' });
    assert.equal(result.outcome, 'done');
    assert.deepEqual(asked.map(({ advice }) => advice.reason), expected);
    assert.ok(asked.every(({ hasChanged, blob }) => !hasChanged && blob instanceof Blob));
    assert.equal(brain.log.reads, 3 + asked.length, 'after the screen of the copy always a new reading');
  }
  const { result, at } = await run({ model: { ...newBook(), isDirty: true }, onCopy: () => 'cancel' });
  assert.deepEqual([result.reason, at.log.changes], ['cancelled', []]);
});

test('the workbook was edited while the copy was being saved', async () => {
  const edit = (turn, model) => {
    if (turn === 1) model.sheets[0].cells.A1 = '2';
    return 'copied';
  };
  const { result, asked } = await run({ model: { ...newBook(), isDirty: true }, onCopy: edit });
  assert.deepEqual([result.outcome, asked.map(({ hasChanged }) => hasChanged)], ['done', [false, true]]);
  assert.equal(JSON.parse(await asked[1].blob.text()).sheets[0].cells.A1, '2', 'the new workbook is offered');
  assert.equal(JSON.parse(await result.before.text()).sheets[0].cells.A1, '2', 'and compared with');

  const without = await run({ model: { ...newBook(), isDirty: true }, onCopy: (turn, model) => { edit(turn, model); return 'without'; } });
  assert.deepEqual([without.result.outcome, without.asked.length], ['done', 1], 'there is no copy to go stale');
  const list = await run({ model: { ...newBook(), isDirty: true }, onCopy: (_, model) => { model.styles.pop(); return 'copied'; } });
  assert.deepEqual([list.result.reason, list.result.detail], ['changed', 'list']);
});

test('others join while the copy is saved: the person is asked again with the other words', async () => {
  const { result, asked } = await run({ model: { ...newBook(), isDirty: true }, onCopy: (_, model) => { model.isShared = true; return 'without'; } });
  assert.deepEqual([result.outcome, asked.map(({ advice }) => advice.reason)], ['done', ['unsure', 'live']]);
});

test('a workbook that cannot be compared: styles alone are not touched, and nobody is asked again and again', async () => {
  const deaf = (_, want) => (want === 'check' ? { result: 'failed' } : null);
  for (const [answer, code] of [[deaf, 'notCompared'], [(_, want) => (want === 'check' ? Object.assign(new Error(SECRET), { code: 'outOfMemory' }) : null), 'outOfMemory'], [(_, want) => (want === 'check' ? { result: 'different' } : null), 'notCompared']]) {
    const { result, at, model, start } = await run({ model: saved(), ticks: ['styles'], core: { core: answer } });
    assert.deepEqual([result.outcome, result.reason, result.error.code, at.log.changes], ['refused', 'failed', code, []]);
    assert.deepEqual(model, start);
  }
  const { result, asked, at } = await run({ onCopy: () => 'copied', core: { core: deaf } });
  assert.deepEqual([result.reason, result.error.code, asked.length, at.log.changes.length], ['failed', 'notCompared', 1, 0]);
  const copied = await run({ ticks: ['styles'], onCopy: () => 'copied' });
  assert.deepEqual([copied.result.outcome, copied.brain.log.asked], ['done', ['panel', 'panel', 'check', 'panel', 'check']], 'compared with the copy: enough');
});

test('the workbook was saved during the clean-up: the file on the disk is no way back any more', async () => {
  const ways = ({ gate, canUndo, areStylesTouched }) => {
    const { closeWithoutSaving, isFileCleaned } = waysBack({ ...gate, hasOneUndo: canUndo, areStylesTouched });
    return [closeWithoutSaving, isFileCleaned];
  };
  for (const ticks of [NAMES, ['names', 'styles', 'rows']]) {
    for (const wasSaved of [true, false]) {
      const save = (step, model) => { if (step.stage === 'check') Object.assign(model, { isDirty: false, wasSaved: true }); };
      const { result } = await run({ model: { ...newBook(), wasSaved }, ticks, onStage: save });
      assert.deepEqual([result.outcome, ways(result)], ['done', [false, true]], `${ticks} ${wasSaved}`);
      const quiet = await run({ model: { ...newBook(), wasSaved }, ticks });
      assert.deepEqual(ways(quiet.result), [wasSaved, false]);
    }
  }
  // Excel for Mac never says that all is saved, but it does say that there is a file now
  const { result } = await run({ model: { ...newBook(), wasSaved: false }, ticks: NAMES, onStage: ({ stage }, model) => { if (stage === 'check') model.wasSaved = true; } });
  assert.deepEqual([ways(result), result.gate.wasSaved], [[false, true], false]);
});

// MARK: errors at every step

const syncsOf = async (options) => (await run(options)).at.log.syncs;

test('an error in every request, before, amid and after its work', async (t) => {
  const outcomes = {};
  for (const ticks of [['names', 'styles', 'rows'], NAMES, ['styles']]) {
    const count = await syncsOf({ ticks });
    for (let at = 1; at <= count; at += 1) {
      for (const [code, part] of [['GeneralException', 0], ['GeneralException', 0.5], ['GeneralException', 1], ['InvalidOperationInCellEditMode', 0], ['silent', 0.5]]) {
        const { result, model, start, at: excelOf } = await run({
          ticks, silenceMs: 30,
          excel: { fail: (number, ops) => (number === at ? { code, after: Math.ceil(ops * part), silent: code === 'silent' } : null) },
        });
        outcomes[result.outcome] = (outcomes[result.outcome] ?? 0) + 1;
        assert.deepEqual(model.sheets.map(({ cells, data }) => [cells, data]), start.sheets.map(({ cells, data }) => [cells, data]));
        assert.notEqual(result.outcome, 'different', 'an error is not a difference');
        if (result.canUndo) {
          excelOf.undo();
          assert.deepEqual([model.names, model.sheets], [start.names, start.sheets], 'undo was promised');
        }
      }
    }
  }
  assert.deepEqual(Object.keys(outcomes).sort(), ['done', 'partly', 'refused', 'stopped', 'unchecked'].filter((name) => outcomes[name]), JSON.stringify(outcomes));
  t.diagnostic(JSON.stringify(outcomes));
  assert.ok(outcomes.done && outcomes.partly && outcomes.refused && outcomes.unchecked, JSON.stringify(outcomes));
});

test('Excel refuses from some request on, for good', async () => {
  const count = await syncsOf({});
  for (let at = 1; at <= count; at += 1) {
    for (const code of ['GeneralException', 'InvalidOperationInCellEditMode']) {
      const { result } = await run({ excel: { fail: (number) => (number >= at ? { code, after: 1 } : null) } });
      assert.ok(['refused', 'unchecked', 'done', 'partly'].includes(result.outcome), `${at} ${result.outcome}`);
    }
  }
});

test('one item Excel does not give away: the rest goes on, it is named', async () => {
  const name = `${SECRET}_2`;
  const { result } = await run({ excel: { refuse: (_, item) => item === name } });
  assert.deepEqual([result.outcome, result.detail, result.kept], ['partly', 'refused', { ...EMPTY, names: [{ name, isHidden: false }] }]);
  assert.deepEqual(result.removed, { names: 6, styles: 5, rows: 8 });
  const style = await run({ excel: { refuse: (kind, item) => kind === 'Style' && item.endsWith('3') } });
  assert.deepEqual([style.result.outcome, style.result.kept.styles], ['partly', [`${SECRET} стиль 3`]]);
  const rows = await run({ excel: { refuse: (kind, item) => kind === 'Range' && item === '20:21' } });
  assert.deepEqual([rows.result.outcome, rows.result.kept.rows], ['partly', [{ sheet: 'Данные', first: 20, last: 21 }]]);
});

test('Excel refuses everything: a stop after some, and nothing further', async () => {
  const model = newBook();
  for (let at = 0; at < 60; at += 1) model.names.push({ sheet: null, name: `еще_${at}`, formula: '=#REF!', visible: true, unused: true });
  const { result, at } = await run({ model, excel: { refuse: (kind) => kind === 'NamedItem' } });
  assert.deepEqual([result.outcome, result.reason, at.log.changes], ['refused', 'failed', []]);
  assert.ok(at.log.calls.filter((call) => call === 'NamedItem.delete').length < 67 + 25);
});

test('batches of many: each is asked for before it is changed', async () => {
  const model = newBook();
  for (let at = 0; at < 1_234; at += 1) {
    model.names.push({ sheet: null, name: `еще_${at}`, formula: '=#REF!', visible: true, unused: true });
    model.styles.push({ name: `старый ${at}`, builtIn: false, unused: true });
  }
  const { result, stages } = await run({ model });
  assert.deepEqual([result.outcome, result.removed.names, result.removed.styles], ['done', 1_241, 1_239]);
  assert.deepEqual(stages.filter(({ stage }) => stage === 'names').map(({ done }) => done), [0, 1, 1, 501, 1_001, 1_241]);
});

test('the core or the reading fails, or answers "failed"', async () => {
  const fault = (number) => ({ core: (at) => (at === number ? Object.assign(new Error(SECRET), { code: 'crashed' }) : null) });
  assert.deepEqual((({ outcome, reason, error }) => [outcome, reason, error.code])((await run({ model: saved(), core: fault(1) })).result), ['refused', 'failed', 'crashed']);
  for (const number of [2, 3]) {
    const { result, at } = await run({ model: saved(), core: fault(number) });
    assert.deepEqual([result.outcome, result.error.code, result.areStylesTouched, result.canUndo], ['unchecked', 'crashed', false, true]);
    assert.ok(!at.log.changes.some(({ kind }) => kind === 'Style'), 'no styles without a clean comparison');
  }
  const last = (await run({ model: saved(), core: fault(5) })).result;
  assert.deepEqual([last.outcome, last.areStylesTouched, last.canUndo, last.kept], ['unchecked', true, false, EMPTY]);
  const failed = { schema: 1, result: 'failed', account: 'unknown', recalculated: 0, differences: [], moreDifferences: 0 };
  const word = await run({ model: saved(), core: { core: (_, want) => (want === 'check' ? failed : null) } });
  assert.equal(word.result.outcome, 'unchecked');
  assert.ok(!word.at.log.changes.some(({ kind }) => kind === 'Style'));
});

test('an extra difference stops all that follows', async () => {
  const early = await run({ excel: { onSync: (_, model, tell) => { if (!model.names.some((item) => item.name === `${SECRET}_0`)) { model.sheets[0].cells.A1 = '9'; void tell; } } } });
  assert.deepEqual([early.result.outcome, early.result.detail, early.result.isEdited, early.result.canUndo], ['different', 'early', false, true]);
  assert.ok(!early.at.log.changes.some(({ kind }) => kind === 'Style'));
  const late = await run({ excel: { onSync: (_, model) => { if (model.styles.length < 4) model.sheets[0].cells.A1 = '9'; } } });
  assert.deepEqual([late.result.outcome, late.result.detail, late.result.canUndo], ['different', 'late', false]);
});

test('a difference where somebody edited is told from one nobody explains', async () => {
  let isDone = false;
  const edited = (address) => ({ onSync: (_, model, tell) => {
    if (isDone || model.names.some((item) => item.name === `${SECRET}_0`)) return;
    isDone = true;
    Object.assign(model.sheets[0], { cells: { A1: '9' }, edited: 'A1' });
    tell('onChanged', { worksheetId: 'A', address, source: 'Remote' });
  } });
  assert.deepEqual((({ outcome, isEdited }) => [outcome, isEdited])((await run({ excel: edited('A1:B2') })).result), ['different', true]);
  isDone = false;
  assert.equal((await run({ excel: edited('C1') })).result.isEdited, false);
});

// MARK: edits by others, at every moment

const EDITS = {
  'data in ticked rows': (model) => { if (!model.sheets[0].data.includes(12)) model.sheets[0].data.push(12); },
  'a name leads elsewhere': (model) => { for (const item of model.names) if (item.name === `${SECRET}_3`) Object.assign(item, { formula: '=Данные!$B$2', unused: false, edited: true }); },
  'a style is in use': (model, tell) => { for (const item of model.styles) if (item.name.endsWith('4')) { item.unused = false; item.edited = true; } tell('onFormatChanged', { worksheetId: 'A', address: 'C3', source: 'Remote' }); },
  'a new name': (model) => { if (!model.names.some(({ name }) => name === 'чужое')) model.names.push({ sheet: null, name: 'чужое', formula: '=1', visible: true, unused: false }); },
  'a new style': (model) => { if (!model.styles.some(({ name }) => name === 'чужой')) model.styles.push({ name: 'чужой', builtIn: false, unused: false }); },
  'the structure is locked': (model) => { model.isLocked = true; },
  'a sheet is locked': (model) => { model.sheets[1].isLocked = true; },
  'others join': (model) => { model.isShared = true; },
  'read only': (model) => { model.readOnly = true; },
  'another workbook': (model) => { model.book = 'Другая.xlsx'; model.sheets[0].id = 'Z'; model.sheets[1].id = 'Y'; },
};

for (const [what, edit] of Object.entries(EDITS)) {
  test(`edited at every moment: ${what}`, async () => {
    const outcomes = new Set();
    const check = ({ result, at }, editedAt) => {
      outcomes.add(result.outcome);
      const after = at.log.changes.filter(({ sync }) => sync > editedAt);
      if (what === 'data in ticked rows') assert.ok(!after.some(({ hadData }) => hadData), 'rows with data were cleared');
      if (what === 'a name leads elsewhere') assert.ok(!after.some(({ item }) => item.edited), 'a name that leads elsewhere was deleted');
      if (what === 'a style is in use') assert.ok(!after.some(({ kind, item }) => kind === 'Style' && item.edited), 'a style in use was deleted');
      // the lists are taken at the beginning of a step; one request later nothing is begun any more
      const step = { 'the structure is locked': 'Style', 'read only': 'Style', 'others join': 'Style', 'another workbook': 'Style', 'a sheet is locked': null }[what];
      if (step && at.log.changes.some(({ kind }) => kind !== 'Style') && at.log.changes[0].sync < editedAt) {
        assert.ok(after.filter(({ kind }) => kind === step).every(({ sync }) => sync <= editedAt + 3), 'the irreversible step was begun after it');
      }
    };
    const count = await syncsOf({});
    for (let when = 1; when <= count; when += 1) {
      check(await run({ onCopy: () => 'without', excel: { onSync: (number, model, tell) => { if (number === when) edit(model, tell); } } }), when);
    }
    for (let when = 1; when <= 3; when += 1) {
      let editedAt = Infinity;
      const core = { onRead: (number, model, tell) => { if (number === when) { edit(model, tell); editedAt = -1; } } };
      const done = await run({ onCopy: () => 'without', core });
      if (editedAt === -1 && what !== 'a style is in use') outcomes.add(done.result.outcome);
      if (what === 'a style is in use') assert.ok(!done.at.log.changes.some(({ kind, item }) => kind === 'Style' && item.edited));
    }
    assert.ok(outcomes.size > 0);
  });
}

test('a lock, a stranger or company between the steps: the styles stay', async () => {
  for (const [what, detail] of [['the structure is locked', 'protected'], ['read only', 'readOnly'], ['others join', 'live']]) {
    let isFirst = true;
    const { result, at } = await run({ excel: { onSync: (_, model) => {
      if (isFirst && model.sheets[0].format.length < 7) { isFirst = false; EDITS[what](model); }
    } } });
    assert.deepEqual([result.outcome, result.detail, result.areStylesTouched, result.canUndo], ['stopped', detail, false, true], what);
    assert.ok(!at.log.changes.some(({ kind }) => kind === 'Style'), what);
  }
  const { result } = await run({ excel: { onSync: (_, model) => { if (model.sheets[0].format.length < 7) EDITS['another workbook'](model); } } });
  assert.deepEqual([result.outcome, result.error.code, result.areStylesTouched], ['unchecked', 'otherBook', false]);
});

test('edited all the time: a limited number of readings', async () => {
  let turn = 0;
  const always = (_, model, tell) => { turn += 1; model.sheets[0].cells.B1 = String(turn); tell('onChanged', { worksheetId: 'A', address: 'B1', source: 'Remote' }); };
  const { result, brain, at } = await run({ model: saved(), core: { onRead: always } });
  assert.deepEqual([result.reason, brain.log.reads, at.log.changes], ['editing', 3, []]);
  // quiet at first, busy from the comparison on: elsewhere than in the cells that are compared
  const later = await run({ model: saved(), core: { onRead: (number, model, tell) => { if (number > 1) tell('onChanged', { worksheetId: 'A', address: 'B1', source: 'Remote' }); } } });
  assert.deepEqual([later.result.outcome, later.result.detail, later.brain.log.reads, later.result.canUndo, later.result.hasOtherEdits], ['stopped', 'editing', 4, false, true]);
});

test('without events the lists and the export are enough', async () => {
  const deafTo = ['onChanged', 'onFormatChanged', 'onAdded', 'onDeleted', 'onNameChanged', 'onVisibilityChanged'];
  const { result } = await run({ model: saved(), excel: { deafTo } });
  assert.equal(result.outcome, 'done');
  const edited = await run({ model: saved(), excel: { deafTo }, core: { onRead: (number, model) => { if (number === 1) model.names.pop(); } } });
  assert.deepEqual([edited.result.outcome, edited.brain.log.reads], ['done', 4]);
});

test('the events of our own clearing do not count as an edit', async () => {
  // they come a moment after the clearing, while the workbook is read again
  const own = ({ stage }, _, { tell }) => {
    if (stage !== 'check') return;
    tell('onChanged', { worksheetId: 'A', address: '10:14', source: 'Local', triggerSource: 'ThisLocalAddin' });
    tell('onChanged', { worksheetId: 'A', address: 'not an address', source: 'Local', triggerSource: 'ThisLocalAddin' });
    tell('onFormatChanged', { worksheetId: 'A', address: '10:14', source: 'Local' });
    tell('onFormatChanged', { worksheetId: 'A', address: 'A20:XFD21', source: 'Local' });
  };
  const { result, brain } = await run({ model: saved(), onStage: own });
  assert.deepEqual([result.outcome, brain.log.reads], ['done', 3]);
  const late = await run({ model: saved(), core: { onRead: (number, _, tell) => { if (number === 2) own({ stage: 'check' }, _, { tell }); } } });
  assert.deepEqual([late.result.outcome, late.brain.log.reads], ['done', 4], 'after the bytes nothing is ours: one reading more');
  const other = await run({ model: saved(), core: { onRead: (number, _, tell) => { if (number === 2) tell('onFormatChanged', { worksheetId: 'B', address: '10:14', source: 'Local' }); } } });
  assert.deepEqual([other.result.outcome, other.brain.log.reads], ['done', 4], 'the same rows of another sheet are not ours');
});

test('Excel tells of our own clearing late, as it does in a large workbook: not an edit, and undo is promised', async () => {
  const { result, brain } = await run({ model: saved(), ticks: ['rows'], excel: { lateMs: 30 }, ownMs: 1_000 });
  assert.deepEqual([result.outcome, result.canUndo, result.hasOtherEdits, brain.log.reads], ['done', true, false, 2]);
  // it never tells: no more than one short wait, and nothing else changes
  const silent = await run({ model: saved(), ticks: ['rows'], excel: { lateMs: 60_000 } });
  assert.deepEqual([silent.result.outcome, silent.result.canUndo], ['done', true]);
  // somebody's edit during the wait is an edit
  const both = await run({ model: saved(), ticks: ['rows'], excel: { lateMs: 30, onLate: (tell) => tell('onChanged', { worksheetId: 'B', address: 'C3', source: 'Local', triggerSource: 'Unknown' }) }, ownMs: 1_000 });
  assert.deepEqual([both.result.canUndo, both.result.hasOtherEdits], [false, true]);
});

test('an edit Excel tells of right before the change: read again, so that it does not look like ours', async () => {
  let reads = 0;
  let left = 3; // two requests are of the reading, the third is the last look before the change
  const { result, brain } = await run({ model: saved(), ticks: NAMES, excel: { onSync: (_, model, tell) => {
    if (reads !== 1 || (left -= 1) !== 0) return;
    model.sheets[0].cells.B1 = 'of the person';
    tell('onChanged', { worksheetId: 'A', address: 'B1', source: 'Local' });
  } }, core: { onRead: () => { reads += 1; } } });
  assert.deepEqual([result.outcome, brain.log.reads], ['done', 3]);
});
test('a built-in style stays, whatever the lists say', async () => {
  const model = newBook();
  const tasks = [{ id: 'styles', tasks: { ...EMPTY, styles: ['Normal', `${SECRET} стиль 1`] } }];
  const { result } = await run({ model, offered: tasks, tasks, listOf: () => tasks });
  assert.deepEqual([result.outcome, result.kept.styles, model.styles.some(({ builtIn }) => builtIn)], ['partly', ['Normal'], true]);
});

test('a cell is being edited when the rows are due: the names are gone, the styles are not begun', async () => {
  let isBusy = false;
  const { result, at } = await run({
    onStage: ({ stage }) => { isBusy = stage === 'rows'; },
    excel: { fail: () => (isBusy ? { code: 'InvalidOperationInCellEditMode', after: 0 } : null) },
  });
  assert.deepEqual([result.outcome, result.detail, result.error, result.removed, result.canUndo],
    ['partly', 'error', { step: 'rows', code: 'InvalidOperationInCellEditMode' }, { names: 7, styles: 0, rows: 0 }, false]);
  assert.ok(!at.log.changes.some(({ kind }) => kind === 'Style'));
});

// MARK: stopping

test('"Stop" at every stage: the step is finished, the next does not start', async () => {
  const at = async (stage, isEnd = false) => {
    const controller = new AbortController();
    return run({ signal: controller.signal, onStage: (step) => { if (step.stage === stage && (!isEnd || step.done === step.total)) controller.abort(); } });
  };
  const early = await at('before');
  assert.deepEqual([early.result.reason, early.at.log.changes], ['cancelled', []]);
  const names = await at('names');
  assert.deepEqual([names.result.outcome, names.result.detail, names.result.removed, names.result.canUndo], ['stopped', 'person', { names: 7, styles: 0, rows: 0 }, true]);
  assert.deepEqual([names.result.kept.rows.length, names.result.kept.styles.length], [3, 5]);
  for (const stage of ['rows', 'check']) {
    const { result } = await at(stage);
    assert.deepEqual([result.outcome, result.detail, result.removed, result.kept.styles.length], ['stopped', 'person', { names: 7, styles: 0, rows: 8 }, 5], stage);
  }
  for (const stage of ['styles', 'last']) assert.equal((await at(stage)).result.outcome, 'done', stage);
});

test('a second start while the first one runs does nothing', async () => {
  const model = saved();
  const at = healExcel(model);
  const brain = healCore(at);
  const tasks = treatmentsOf(model);
  const options = { client: brain.client, read: brain.read, excel: at.excel, office: at.office, extension: null, language: 'en', tasks, offered: tasks, onCopy: async () => 'cancel' };
  const [first, second] = await Promise.all([heal(options), heal(options)]);
  assert.deepEqual([first.outcome, second.outcome, second.reason, second.detail], ['done', 'refused', 'busy', 'running']);
  assert.equal(at.log.changes.length, 7 + 5 + 3);
  const again = await heal(options);
  assert.deepEqual([again.reason, at.log.changes.length], ['changed', 15], 'the old list is not worked through again');
});

test('a pane closed in the middle: a new one starts from a new list', async () => {
  const model = saved();
  const first = healExcel(model, { fail: (number, ops) => (number === 14 ? { after: Math.ceil(ops / 2), silent: true } : null) });
  const brain = healCore(first);
  const offered = treatmentsOf(model);
  void heal({ client: brain.client, read: brain.read, excel: first.excel, office: first.office, extension: null, language: 'en', silenceMs: 200, tasks: offered, offered, onCopy: async () => 'cancel' });
  await pause(50);
  assert.ok(first.log.changes.length > 0 && first.log.changes.length < 15, 'it was cut off half way');
  const old = await run({ model, offered, tasks: offered });
  assert.deepEqual([old.result.reason, old.result.detail], ['changed', 'list']);
  const fresh = await run({ model });
  assert.equal(fresh.result.outcome, 'done');
});

test('a request that wakes up after the result changes nothing more', async () => {
  let wake;
  let changes = 0;
  const excel = { run: async (body) => body({ sync: () => new Promise((done) => { wake = done; }) }) };
  await assert.rejects(inExcel(excel, { silenceMs: 20 }, async (_, sync) => { await sync(); changes += 1; await sync(); }), { code: 'silent' });
  wake();
  await pause(10);
  assert.equal(changes, 0);
});

test('the calls to Excel are these', async () => {
  const calls = new Set();
  for (const facts of [{}, { isDirty: true }]) {
    for (const call of (await run({ model: { ...newBook(), ...facts } })).at.log.calls) calls.add(call);
  }
  assert.deepEqual([...calls].sort(), [
    'EventHandlerResult.remove', 'NamedItem.delete', 'NamedItem.load(name,formula,visible,scope)', 'NamedItemCollection.getItemOrNullObject',
    'NamedItemCollection.load(items/name,items/formula,items/visible)', 'NamedItemCollection.load(items/name,items/formula,items/visible,items/scope)',
    'Range.clear(RemoveHyperlinks)', 'Range.getSpecialCellsOrNullObject(Constants)', 'Range.getSpecialCellsOrNullObject(Formulas)', 'Range.getUsedRangeOrNullObject(true)', 'Range.load(address)', 'Range.load(rowHidden,style)',
    'RangeBorderCollection.load(items/style)', 'RangeFill.load(color)', 'RangeFont.load(name,size,bold,italic,underline,color)', 'RangeFormat.load(rowHeight)', 'RequestContext.sync', 'Style.delete', 'Style.load(name,builtIn)',
    'StyleCollection.getItemOrNullObject', 'StyleCollection.load(items/name,items/builtIn)', 'Workbook.getIsActiveCollabSession',
    'Workbook.load(name,readOnly,autoSave,isDirty,previouslySaved)', 'WorkbookProtection.load(protected)', 'Worksheet.getRange',
    'WorksheetCollection.getItem', 'WorksheetCollection.load(items/id,items/name,items/visibility)', 'WorksheetCollection.onAdded.add',
    'WorksheetCollection.onChanged.add', 'WorksheetCollection.onDeleted.add', 'WorksheetCollection.onFormatChanged.add',
    'WorksheetCollection.onNameChanged.add', 'WorksheetCollection.onVisibilityChanged.add', 'WorksheetProtection.load(protected)',
  ]);
});

test('addresses of edits', () => {
  assert.deepEqual(areasOf('$B$2'), [{ left: 2, right: 2, top: 2, bottom: 2 }]);
  assert.deepEqual(areasOf('5:9'), [{ left: 1, right: 16_384, top: 5, bottom: 9 }]);
  assert.deepEqual(areasOf('C:D')[0], { left: 3, right: 4, top: 1, bottom: 1_048_576 });
  assert.equal(areasOf('A1,XFD3:XFD4').length, 2);
  for (const odd of ['', undefined, 'Таблица[#All]', ':']) assert.equal(areasOf(odd), null);
});

// MARK: the review of 28.12.2026

/** The core as it is, with something said or done after an answer. */
const wrapped = (options, onAnswer) => {
  const model = options.model ?? newBook();
  const at = healExcel(model, options.excel);
  const brain = healCore(at);
  let compared = 0;
  const client = {
    examine: brain.client.examine,
    compare: async (question) => {
      const answer = await brain.client.compare(question);
      return onAnswer({ answer, question, number: (compared += 1), at }) ?? answer;
    },
  };
  return { model, at, brain, client };
};
/** `run` with a client of `wrapped`: Excel and the core are its own. */
async function runWrapped(options, onAnswer) {
  const { model, at, brain, client } = wrapped(options, onAnswer);
  const offered = treatmentsOf(model);
  const lines = offered.filter(({ id }) => (options.ticks ?? ['names', 'styles', 'rows']).includes(id));
  const tasks = Object.fromEntries(Object.keys(EMPTY).map((kind) => [kind, lines.flatMap((line) => line.tasks[kind])]));
  const result = await heal({
    client, read: brain.read, excel: at.excel, office: at.office, extension: 'xlsx', language: 'ru', silenceMs: 400, ownMs: 5, offered, tasks: lines, onCopy: async () => 'without',
  });
  sane({ result, at, tasks });
  return { result, at, model, brain };
}
const stylesGone = ({ log }) => log.changes.filter(({ kind }) => kind === 'Style').length;

test('a name mended before the button or on the screen of the copy moves to another line: it is not touched', async () => {
  const mend = (model) => { Object.assign(model.names.find(({ name }) => name === `${SECRET}_2`), { formula: '=Данные!$B$2' }); };
  const early = newBook();
  const offered = treatmentsOf(early);
  mend(early);
  const before = await run({ model: early, offered, ticks: ['names'] });
  assert.deepEqual([before.result.reason, before.result.detail, before.asked.length], ['changed', 'list', 0]);
  const during = await run({ ticks: ['names'], onCopy: (_, model) => { mend(model); return 'copied'; } });
  assert.deepEqual([during.result.reason, during.result.detail], ['changed', 'list']);
  // even a caller whose lists agree does not get it deleted
  const same = await run({ model: early, offered, ticks: ['names'], listOf: () => offered.filter(({ id }) => id !== 'names') });
  assert.equal(same.result.outcome, 'refused');
});

test('undo at every moment of the clean-up: the styles are not touched after it', async (t) => {
  const outcomes = {};
  for (const api of [20, 14]) {
    for (const ticks of [['names', 'styles', 'rows'], ['rows', 'styles'], ['names', 'styles'], NAMES]) {
      // the last request takes the handlers off, after the result
      const count = await syncsOf({ ticks, excel: { api } });
      for (let when = 1; when < count; when += 1) {
        let undoneAt = null;
        let excel = null;
        const { result, at } = await run({
          ticks, onStage: (_, model, fake) => { excel = fake; },
          excel: { api, onSync: (number) => { if (number === when && excel?.undo()) undoneAt = number; } },
        });
        if (undoneAt === null) continue;
        outcomes[`${result.outcome} ${result.detail}`] = (outcomes[`${result.outcome} ${result.detail}`] ?? 0) + 1;
        // the lists, then the question about the first styles, then the deletion: two requests nobody can close
        assert.ok(at.log.changes.every(({ kind, sync }) => kind !== 'Style' || sync <= undoneAt + 1), `${ticks} ${when}: styles after an undo`);
        assert.ok(['stopped', 'refused', 'partly', 'different'].includes(result.outcome), `${ticks} ${when}: ${result.outcome}`);
        if (result.outcome === 'stopped' && result.detail.startsWith('undone')) assert.equal(result.detail === 'undoneLate', stylesGone(at) > 0);
        assert.equal(result.canUndo && result.detail === 'undone', false);
      }
    }
  }
  t.diagnostic(JSON.stringify(outcomes));
  assert.ok(outcomes['stopped undoneLate'] > 0, 'the gap of one request is told');
  assert.ok(outcomes['stopped undone'] > 10, JSON.stringify(outcomes));
});

test('undo right after the names, during the export, and between the comparison and the styles', async () => {
  const after = await run({ onStage: ({ stage }, _, at) => { if (stage === 'check') at.undo(); } });
  assert.deepEqual([after.result.outcome, after.result.detail, stylesGone(after.at), after.result.removed.names], ['stopped', 'undone', 0, 0]);
  assert.deepEqual([after.result.kept.names.length, after.result.kept.rows.length, after.result.canUndo], [7, 3, false]);
  for (const ticks of [['names', 'styles', 'rows'], ['rows', 'styles']]) {
    for (const event of [null, { worksheetId: 'A', address: '10:14', source: 'Local' }]) {
      const { result, at } = await runWrapped({ ticks }, ({ number, at: fake }) => {
        if (number !== 1) return;
        fake.undo();
        if (event) fake.tell('onFormatChanged', event);
      });
      assert.deepEqual([result.outcome, result.detail, stylesGone(at)], ['stopped', 'undone', 0], `${ticks} ${event}`);
    }
  }
});

test('the core does not confirm what the ledger says, in its list or in its counts alone', async () => {
  const none = { names: 0, styles: 0, rows: 0 };
  for (const more of [(tasks) => ({ removed: none, notRemoved: tasks, result: 'partlyDone' }), () => ({ removed: none }), () => ({ removed: { ...none, names: 6, rows: 8 } }),
    () => ({ removed: { ...none, names: 6, rows: 8 }, account: 'numbers', notRemoved: null }),
    () => ({ removed: { ...none, names: 7 } }),
    ({ rows }) => ({ removed: { ...none, names: 7, rows: 7 }, notRemoved: { ...EMPTY, rows: [{ ...rows[0], last: rows[0].first }] }, result: 'partlyDone' })]) {
    const model = newBook();
    const at = healExcel(model);
    const brain = healCore(at);
    const client = {
      examine: brain.client.examine,
      compare: async (question) => {
        const { report, read } = await brain.client.compare(question);
        return { report: { ...report, ...more(question.tasks) }, read };
      },
    };
    const lines = treatmentsOf(model);
    const result = await heal({ client, read: brain.read, excel: at.excel, office: at.office, extension: null, language: 'en', tasks: lines, offered: lines, onCopy: async () => 'without' });
    assert.deepEqual([result.outcome, result.detail, stylesGone(at)], ['stopped', 'undone', 0]);
  }
});

test('the core answers "failed": the word of the pane, not zeros', async () => {
  const failed = { schema: 1, result: 'failed', account: 'unknown', recalculated: 0, differences: [], moreDifferences: 0 };
  const first = await run({ core: { core: (_, want) => (want === 'check' ? failed : null) } });
  assert.deepEqual([first.result.outcome, first.result.removed, first.result.canUndo, first.result.error], ['unchecked', { names: 7, styles: 0, rows: 8 }, true, { step: 'check', code: 'notCompared' }]);
  let number = 0;
  const last = await run({ core: { core: (_, want) => (want === 'check' && (number += 1) === 2 ? failed : null) } });
  assert.deepEqual([last.result.outcome, last.result.removed, last.result.canUndo], ['unchecked', { names: 7, styles: 5, rows: 8 }, false]);
});

test('no whole account: the styles are not begun, and the numbers are of whoever knows them', async () => {
  const answer = async (more, model = newBook(), kinds = ['names', 'plain', 'rows', 'styles']) => {
    const at = healExcel(model);
    const brain = healCore(at);
    const client = {
      examine: brain.client.examine,
      compare: async (question) => {
        const { report, read } = await brain.client.compare(question);
        return { report: checkCheckReport({ ...report, ...more(report) }), read };
      },
    };
    const lines = treatmentsOf(model);
    const tasks = lines.filter(({ id }) => kinds.includes(id));
    return { at, result: await heal({ client, read: brain.read, excel: at.excel, office: at.office, extension: null, language: 'en', tasks, offered: lines, onCopy: async () => 'without' }) };
  };
  const numbers = () => ({ account: 'numbers', notRemoved: undefined });
  const cautious = await answer(numbers);
  assert.deepEqual([cautious.result.outcome, cautious.result.detail, stylesGone(cautious.at), cautious.result.canUndo], ['stopped', 'unsure', 0, true]);
  assert.deepEqual([cautious.result.removed, cautious.result.keptCounts], [{ names: 7, styles: 0, rows: 8 }, { names: 0, styles: 5, rows: 0 }]);
  const plain = await answer(numbers, newBook(), ['names', 'rows']);
  assert.deepEqual([plain.result.outcome, plain.result.keptCounts], ['done', { names: 0, styles: 0, rows: 0 }]);
  const less = await answer(() => ({ ...numbers(), result: 'partlyDone', notRemovedCounts: { names: 0, styles: 0, rows: 4 } }), newBook(), ['rows']);
  assert.deepEqual([less.result.outcome, less.result.keptCounts], ['partly', { names: 0, styles: 0, rows: 4 }]);
  const unknown = await answer(() => ({
    account: 'unknown', result: 'different', removed: undefined, notRemoved: undefined, notRemovedCounts: undefined, differences: [{ text: 'x', sheet: 'Данные', address: 'A1' }],
  }));
  assert.deepEqual([unknown.result.outcome, unknown.result.detail, unknown.result.isEdited, stylesGone(unknown.at)], ['different', 'early', false, 0]);
  assert.deepEqual([unknown.result.removed, unknown.result.keptCounts.styles], [{ names: 7, styles: 0, rows: 8 }, 5], 'the word of the pane');
});

test('a style given to a cell of the rows just cleared is kept, as in any other row', async () => {
  for (const address of ['B12', 'B40', '12:12']) {
    const { result, at, model } = await runWrapped({}, ({ number, at: fake }) => {
      if (number !== 1) return;
      Object.assign(fake.model.styles.find(({ name }) => name.endsWith('4')), { unused: false, edited: true });
      fake.tell('onFormatChanged', { worksheetId: 'A', address, source: 'Local' });
    });
    assert.ok(!at.log.changes.some(({ item }) => item.edited) && model.styles.some(({ edited }) => edited), address);
    assert.deepEqual([result.outcome, result.detail], ['partly', 'changed'], 'the pane itself left it alone');
  }
});

test('an edit made before the export "before" explains nothing', async () => {
  let isDone = false;
  const { result } = await run({
    onStage: (_, model, at) => { if (!isDone) at.isReady = true; },
    onCopy: (_, model) => { model.sheets[0].edited = 'A1'; return 'without'; },
    excel: { onSync: (_, model, tell) => {
      if (model.sheets[0].edited && !model.told) { model.told = true; tell('onChanged', { worksheetId: 'A', address: 'A1:Z100', source: 'Local' }); }
      if (!isDone && !model.names.some(({ name }) => name === `${SECRET}_0`)) { isDone = true; model.sheets[0].cells.A1 = 'damaged'; }
    } },
  });
  assert.deepEqual([result.outcome, result.isEdited], ['different', false]);
});

test('edited between two batches of styles: the result does not say they were not touched', async () => {
  const model = newBook();
  for (let at = 0; at < 1_200; at += 1) model.styles.push({ name: `старый ${at}`, builtIn: false, unused: true });
  let isTold = false;
  const { result } = await run({ model, excel: { onSync: (_, now, tell) => {
    if (!isTold && now.styles.length < 900) { isTold = true; tell('onChanged', { worksheetId: 'A', address: 'B40', source: 'Local' }); }
  } } });
  assert.deepEqual([result.outcome, result.detail, result.areStylesTouched, result.removed.styles], ['stopped', 'editingLate', true, 1_000]);
});

test('Excel falls silent for good at any request: one wait for all of it', async () => {
  const count = await syncsOf({});
  await Promise.all(Array.from({ length: count }, async (_, at) => {
    const { result, stages, ms } = await run({ silenceMs: 1_500, excel: { fail: (number) => (number > at ? { after: 0, silent: true } : null) } });
    assert.ok(ms < 2_800, `from ${at + 1}: ${ms} ms`);
    assert.ok(result.outcome === 'done' || result.error.code === 'silent');
    assert.ok(['refused', 'unchecked', 'partly', 'done'].includes(result.outcome));
    if (result.outcome === 'refused') assert.equal(result.reason, 'busy');
    if (result.outcome === 'unchecked') assert.ok(stages.length > 0);
  }));
});

test('an event right before the rows, or between them, stops them', async () => {
  let isTold = false;
  const tell = ({ stage }, _, at) => {
    if (stage !== 'rows' || isTold) return;
    isTold = true;
    at.tell('onChanged', { worksheetId: 'A', address: '3:3', changeType: 'RowInserted', source: 'Local', triggerSource: 'Unknown' });
  };
  const { result, at } = await run({ ticks: NAMES, onStage: tell });
  assert.deepEqual([result.outcome, result.detail, result.removed, result.canUndo, result.hasOtherEdits], ['stopped', 'editing', { names: 7, styles: 0, rows: 0 }, false, true]);
  assert.ok(!at.log.changes.some(({ kind }) => kind === 'Range'));
  isTold = false;
  const alone = await run({ model: saved(), ticks: ['rows'], onStage: tell });
  assert.deepEqual([alone.result.outcome, alone.brain.log.reads], ['done', 3], 'nothing had gone: read again');
});

test('edited after the rows were cleared: one step of undo is not promised', async () => {
  // a format has no word of who gave it: a cell of the cleared rows may be ours, so the export decides, not the event
  for (const [name, more] of [['onChanged', { triggerSource: 'Unknown' }], ['onFormatChanged', {}]]) {
    let isDone = false;
    const { result } = await run({ ticks: NAMES, onStage: ({ stage }, _, at) => {
      if (stage !== 'check' || isDone) return;
      isDone = true;
      at.tell(name, { worksheetId: 'A', address: 'B12', source: 'Local', ...more });
    } });
    assert.deepEqual([result.outcome, result.canUndo, result.hasOtherEdits], ['done', false, true]);
    assert.equal(waysBack({ autoSave: false, isShared: false, wasSaved: true, hasOneUndo: result.canUndo, areStylesTouched: false }).undo, false);
  }
});

/** A name of the workbook goes, its namesake on a sheet stays: nobody ticked it. */
const withNamesake = (sheets) => {
  const model = newBook();
  for (const sheet of sheets) model.names.push({ sheet, name: `${SECRET}_2`, formula: '=Данные!$A$1', visible: true, unused: false });
  return model;
};

test('Excel deletes the namesake of the open sheet: the name of the workbook goes while another sheet is open', async () => {
  for (const active of ['Данные', 'Свод']) {
    const { result, at } = await run({ model: { ...withNamesake(['Свод']), active }, ticks: ['names'] });
    assert.deepEqual([result.outcome, result.removed.names, at.model.active], ['done', 7, active]);
    assert.deepEqual(at.model.names.filter(({ name }) => name === `${SECRET}_2`).map(({ sheet }) => sheet), ['Свод']);
    assert.deepEqual(at.log.opened, ['Данные', active], 'and the same sheet is open again');
  }
});

test('letter cases of names are one word, and a hidden sheet cannot be opened', async () => {
  const model = { ...withNamesake(['Свод']), active: 'Свод' };
  model.names.at(-1).name = `${SECRET.toLowerCase()}_2`;
  assert.deepEqual((await run({ model, ticks: ['names'] })).result.outcome, 'done');
  const hidden = { ...withNamesake(['Свод']), active: 'Свод' };
  hidden.sheets[0].visibility = 'Hidden';
  const { result, at } = await run({ model: hidden, ticks: ['names'] });
  assert.deepEqual([result.outcome, result.detail, result.kept.names.length, at.log.opened], ['partly', 'refused', 1, []]);
});

test('two small letters of one capital are one word', async () => {
  const model = { ...newBook(), active: 'Свод' };
  model.names.push({ sheet: null, name: 'ΟΔΟΣ', formula: '=#REF!', visible: true, unused: true }, { sheet: 'Свод', name: 'οδοσ', formula: '=Данные!$A$1', visible: true, unused: false });
  const { result, at } = await run({ model, ticks: ['names'] });
  assert.deepEqual([result.outcome, at.model.names.filter(({ name }) => name.toUpperCase() === 'ΟΔΟΣ').map(({ sheet }) => sheet)], ['done', ['Свод']]);
});

test('Excel refuses a name while another sheet is open: the sheet of the person is open again', async () => {
  const { result, at } = await run({ model: { ...withNamesake(['Свод']), active: 'Свод' }, ticks: ['names'], excel: { refuse: (kind, name) => kind === 'NamedItem' && name === `${SECRET}_2` } });
  assert.deepEqual([result.outcome, result.kept.names.length, at.model.active], ['partly', 1, 'Свод']);
});

test('the sheet to open is hidden, or gets a namesake, right before: the name stays', async () => {
  for (const spoil of [
    (model) => { model.sheets[0].visibility = 'Hidden'; },
    (model) => { model.names.push({ sheet: 'Данные', name: `${SECRET}_2`, formula: '=1', visible: true, unused: false }); },
  ]) {
    let isDone = false;
    const { at } = await run({ model: { ...withNamesake(['Свод']), active: 'Свод' }, ticks: ['names'], excel: {
      onSync: (_, model) => { if (!isDone && !model.names.some(({ name, unused }) => unused && name !== `${SECRET}_2`)) { isDone = true; spoil(model); } },
    } });
    assert.ok(isDone);
    assert.ok(at.model.names.some(({ sheet, name }) => sheet === null && name === `${SECRET}_2`));
    assert.equal(at.model.active, 'Свод');
  }
});

test('every sheet has a namesake: the name of the workbook is left, the others go', async () => {
  const { result, at } = await run({ model: { ...withNamesake(['Свод', 'Данные']), active: 'Свод' }, ticks: ['names'] });
  assert.deepEqual([result.outcome, result.detail, result.kept.names.map(({ name }) => name), result.removed.names], ['partly', 'refused', [`${SECRET}_2`], 6]);
  assert.equal(at.model.names.filter(({ name }) => name === `${SECRET}_2`).length, 3);
});

test('a namesake that goes by its own task is no hindrance', async () => {
  const { result, at } = await run({ model: { ...newBook(), active: 'Свод' }, ticks: ['names'] });
  assert.deepEqual([result.outcome, at.log.opened], ['done', []]);
  assert.equal(at.log.changes.filter(({ item }) => item.sheet === 'Свод').length, 1);
});

test('rows filled by an array formula since the list are not empty', async () => {
  const model = saved();
  const { result, at } = await run({ model, ticks: ['rows'], core: { onRead: (number, now) => { if (number === 1) now.sheets[0].spill = [12]; } } });
  assert.ok(!at.log.changes.some(({ kind, item }) => kind === 'Range' && item.first <= 12 && item.last >= 12), result.outcome);
});

test('"Stop" while the screen of the copy waits, and a screen that never answers', async () => {
  const controller = new AbortController();
  const { result } = await run({ signal: controller.signal, onCopy: () => { setTimeout(() => controller.abort(), 5); return new Promise(() => {}); } });
  assert.deepEqual([result.outcome, result.reason], ['refused', 'cancelled']);
});

test('an edit before the last look of all counts once: sheets put in another order', async () => {
  let isDone = false;
  const { result, brain } = await run({ model: saved(), core: { onRead: (number, model) => { if (number === 1 && !isDone) { isDone = true; model.sheets.reverse(); } } } });
  assert.deepEqual([result.outcome, brain.log.reads], ['done', 4]);
});
