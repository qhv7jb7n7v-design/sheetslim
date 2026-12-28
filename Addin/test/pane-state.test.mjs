import assert from 'node:assert/strict';
import { test } from 'node:test';
import { checkPanelReport } from '../src/pane/core-client.js';
import { choiceNote, copyComesFirst, goesTogether, initial, isTicked, LINES, offersCopy, readReport, reduce, tickedTasks, verdict } from '../src/pane/state.js';
import { PANELS, panelReport } from './panel-fixtures.js';
import { full, healed, look, report, treatments } from './panel-reports.js';

const HOST = { system: 'mac', canRead: true, canHeal: true, canUndo: true, canFocusGrid: true };
const BOOK = { name: 'Book.xlsx', extension: 'xlsx', isSaved: true };
const QUIET = { readOnly: false, autoSave: false, isShared: false, isDirty: false, wasSaved: true };

/** Answers go to the present job unless they name another one. */
const play = (state, ...events) => events.reduce((now, event) => {
  const full = typeof event === 'string' ? { type: event } : event;
  return reduce(now, { job: now.job?.id, ...full });
}, state);
const opened = (host = {}, more = {}) => play(initial, { type: 'opened', host: { ...HOST, ...host }, book: BOOK, ...more });
const checked = (raw = full(), host) => play(opened(host), 'check', { type: 'check.done', report: raw, size: 100, time: '14:32' });
const choosing = (gate = {}, raw, host) => play(checked(raw, host), 'next', { type: 'gate.done', gate: { ...QUIET, ...gate } });
const at = (state) => [state.screen.name, state.screen.kind].filter(Boolean).join('.');

test('the beginning', () => {
  assert.equal(initial.screen.name, 'blank');
  assert.deepEqual(opened().screen, { name: 'start', stopped: false, interrupted: false });
  assert.equal(opened({}, { interrupted: true }).screen.interrupted, true);
  assert.equal(at(opened({ canRead: false })), 'no.old');
  assert.equal(at(play(opened({ canRead: false }), 'check')), 'no.old');
  const named = play(opened(), { type: 'book', book: { ...BOOK, name: 'Other.xlsx' } });
  assert.equal(named.book.name, 'Other.xlsx');
  assert.equal(play(checked(), { type: 'book', book: { ...BOOK, name: 'Late.xlsx' } }).book.name, 'Book.xlsx');
});

test('a check goes from reading to health', () => {
  const reading = play(opened(), 'check');
  assert.equal(at(reading), 'progress');
  assert.equal(reading.screen.phase, 'reading');
  assert.deepEqual(reading.job, { id: 1, kind: 'check' });
  const looking = play(reading, { type: 'check.progress', phase: 'reading', done: 4, total: 8 }, { type: 'check.progress', phase: 'looking', done: 1, total: 10 });
  assert.deepEqual(looking.screen, { name: 'progress', phase: 'looking', done: 1, total: 10 });
  assert.equal(play(looking, { type: 'check.progress', phase: 'reading', done: 8, total: 8 }), looking, 'never back');
  const done = play(looking, { type: 'check.done', report: full(), size: 5, time: '14:32' });
  assert.deepEqual([at(done), done.job, done.size, done.time], ['health', null, 5, '14:32']);
});

test('strange progress changes nothing', () => {
  const reading = play(opened(), 'check');
  for (const [done, total] of [[-1, 5], [6, 5], [NaN, 5], ['1', 5], [1.5, 5], [1, Infinity]]) {
    assert.equal(play(reading, { type: 'check.progress', phase: 'reading', done, total }), reading);
  }
  assert.equal(play(reading, { type: 'check.progress', phase: 'other', done: 1, total: 5 }), reading);
});

test('«Cancel», and an answer that comes after it', () => {
  const reading = play(opened(), 'check');
  const stopped = play(reading, 'cancel');
  assert.deepEqual(stopped.screen, { name: 'start', stopped: true, interrupted: false });
  const late = { type: 'check.done', report: full(), job: reading.job.id };
  assert.equal(play(stopped, late), stopped);
  const again = play(stopped, 'check');
  assert.equal(play(again, late), again, 'an answer to the check before');
  for (const state of [opened(), checked(), choosing()]) assert.equal(play(state, 'cancel'), state);
});

test('a file of another kind is not read', () => {
  const state = (extension) => play(opened(), 'check', { type: 'check.book', book: { ...BOOK, extension } });
  for (const extension of ['xlsb', 'xls', 'csv', 'xltx']) {
    assert.deepEqual([at(state(extension)), state(extension).job, state(extension).screen.extension], ['no.format', null, extension]);
  }
  for (const extension of ['xlsx', 'xlsm', null]) assert.equal(at(state(extension)), 'progress');
  assert.equal(at(play(state('xlsb'), 'check')), 'progress');
});

test('every reason a check fails', () => {
  const failed = (more) => play(opened(), 'check', { type: 'check.failed', ...more });
  const screens = {
    book: { tooLarge: 'memory', unavailable: 'old', excel: 'busy', silent: 'busy' },
    core: { load: 'network', outOfMemory: 'memory', crashed: 'unread', silent: 'unread', badAnswer: 'unread' },
  };
  for (const [source, codes] of Object.entries(screens)) {
    for (const [code, kind] of Object.entries(codes)) {
      const state = failed({ source, code });
      assert.deepEqual([at(state), state.job, state.report], [`no.${kind}`, null, null]);
      assert.equal(at(play(state, 'check')), kind === 'old' ? 'no.old' : 'progress');
    }
    assert.deepEqual(failed({ source, code: 'stopped' }).screen, { name: 'start', stopped: true, interrupted: false });
    for (const code of ['constructor', undefined, 'new one']) assert.equal(at(failed({ source, code })), 'no.unread');
  }
  const large = { source: 'book', code: 'tooLarge' };
  const over = failed({ ...large, size: 34_600_000, limit: 20_000_000 });
  assert.deepEqual(over.screen.over, { size: 34_600_000, limit: 20_000_000 });
  assert.equal(play(over, 'check'), over, 'the same workbook will not fit the next time either');
  assert.equal(failed({ ...large, size: 15_000_000, limit: 20_000_000 }).screen.over, null);
  assert.equal(failed({ source: 'core', code: 'outOfMemory' }).screen.over, null);
});

test('the conclusion of step 1', () => {
  const kinds = {
    good: report(),
    canHeal: full(),
    look: look(),
    program: report({ health: { kind: 'onlyApp' }, onlyApp: ['Pack'] }),
    refused: full('ru', { health: { kind: 'refused', title: 'No', text: 'Because' } }),
    unsure: report({ health: { kind: 'attention' }, unchecked: ['стили'] }),
  };
  for (const [kind, raw] of Object.entries(kinds)) assert.equal(verdict(readReport(raw)), kind);
});

test('what was not read, not known or not understood is never health', () => {
  const place = { text: 'A!B1', sheet: 'A', address: 'B1' };
  const never = [
    { unchecked: ['имена'] }, { opening: 'otherReasons' }, { opening: 'namesToBlame' }, { opening: 'something new' },
    { onlyApp: ['Pack'] }, { links: [{ book: 'B', formulas: 1, places: [], morePlaces: 0 }] },
    { problems: [{ title: 'P', places: [place], morePlaces: 0 }] },
    { treatments: [{ ...treatments()[0], id: 'NEW-001', title: 'New' }] },
    { treatments: [{ ...treatments()[0], tasks: { names: [], styles: [], rows: [] } }] },
    { treatments: [{ ...treatments()[0], tasks: treatments()[3].tasks }] },
    { health: { kind: 'splendid' } }, { health: { kind: 'attention' } }, { health: { kind: 'canHeal' } }, { health: { kind: 'refused' } },
  ];
  for (const more of never) {
    const known = readReport(report(more));
    assert.ok(known === null || verdict(known) !== 'good', JSON.stringify(more).slice(0, 80));
    assert.ok(['health', 'no.unread'].includes(at(checked(report(more)))));
  }
});

test('a report with a field missing or of another type is no report', () => {
  assert.notEqual(readReport(report()), null);
  for (const key of Object.keys(report())) {
    for (const value of [undefined, null, 5, 'text', {}, [5], [null]]) {
      if (typeof value === typeof report()[key] && key === 'opening') continue; // an unknown word there is `otherReasons`
      if (key === 'protectedSheets' && Array.isArray(value) && value[0] === null) continue; // a sheet without a title
      assert.equal(readReport({ ...report(), [key]: value }), null, `${key}: ${JSON.stringify(value)}`);
    }
  }
  for (const raw of [null, undefined, 7, 'x', [], { schema: 2 }, { ...report(), schema: 2 }]) assert.equal(readReport(raw), null);
  for (const tasks of [null, {}, { names: [{ name: 'a' }], styles: [], rows: [] }, { names: [], styles: [1], rows: [] },
    { names: [], styles: [], rows: [{ sheet: 'A', first: 5, last: 4 }] }, { names: [], styles: [], rows: [{ sheet: 'A', first: 0, last: 4 }] },
    { names: [], styles: [], rows: [{ sheet: 'A', first: 1, last: 1e7 }] }]) {
    assert.equal(readReport(report({ treatments: [{ ...treatments()[0], tasks }] })), null);
  }
  assert.equal(at(checked({ schema: 1 })), 'no.unread');
});

test('fields nobody knows are left out', () => {
  const raw = full('ru', { extra: { deep: [1] }, health: { kind: 'canHeal', title: 'x', text: '', score: 97 } });
  const known = readReport(raw);
  assert.deepEqual(known, readReport(full()));
  assert.equal('extra' in known, false);
});

test('the lines of step 2', () => {
  const { lines, onlyApp } = readReport(full());
  assert.deepEqual(LINES.map((line) => lines[line].count), [63, 1190, 18400, 5162]);
  assert.equal(lines.names.tasks.names.length, 63);
  const unknown = readReport(full('ru', { treatments: [...treatments(), { ...treatments()[0], id: 'RANGE-009', title: 'Новая работа' }] }));
  assert.deepEqual(Object.keys(unknown.lines).sort(), [...LINES].sort());
  assert.deepEqual(unknown.onlyApp, [...onlyApp, 'Новая работа']);
});

test('every warning of the core is said once', () => {
  const some = treatments().map((item) => ({ ...item, warnings: item.id === 'STYLE-003' ? ['signed', 'styles'] : ['signed'] }));
  assert.deepEqual(readReport(full('ru', { treatments: some })).warnings, ['signed', 'styles']);
});

const byLines = (ticks) => LINES.map((line) => ({ type: 'tick', line, on: ticks.has(line) }));
const subsets = Array.from({ length: 16 }, (_, bits) => new Set(LINES.filter((_, at) => bits & (1 << at))));
const listed = (lines) => lines.flatMap(({ tasks }) => [...tasks.names.map(({ name, sheet }) => `${sheet ?? ''}!${name}`), ...tasks.styles, ...tasks.rows.map(({ sheet, first, last }) => `${sheet}!${first}:${last}`)]).sort();

test('all sixteen sets of ticks over the reports of the core: what goes is what the lines have, and what takes two only with both', () => {
  const ID = { names: 'NAME-001.broken', plain: 'NAME-001.ordinary', rows: 'RANGE-001', styles: 'STYLE-003' };
  for (const name of Object.keys(PANELS)) {
    for (const language of ['ru', 'en']) {
      const raw = checkPanelReport(panelReport(name, language));
      const known = readReport(raw);
      assert.deepEqual([known.doubt, known.onlyApp], [false, raw.onlyApp], name);
      if (raw.treatments.length === 0) { assert.equal(verdict(known), 'look'); continue; }
      for (const ticks of subsets) {
        const has = (id) => LINES.some((line) => ID[line] === id && ticks.has(line));
        const expected = [...raw.treatments.filter(({ id }) => has(id)), ...(raw.together ?? []).filter(({ needs }) => needs.every(has))];
        const state = play(choosing({}, raw), ...byLines(ticks));
        assert.deepEqual(listed(tickedTasks(state)), listed(expected), `${name}: ${[...ticks]}`);
        assert.equal(isTicked(state), expected.length > 0);
        if (expected.length === 0) continue;
        const { job } = play(state, 'heal');
        assert.deepEqual([job.tasks, listed(job.offered)], [tickedTasks(state), listed([...raw.treatments, ...(raw.together ?? [])])]);
        const beside = LINES.filter((line) => state.ticks[line]).reduce((sum, line) => sum + state.report.lines[line].count, 0) + (goesTogether(state) ? state.report.together.count : 0);
        const rows = expected.flatMap(({ tasks }) => tasks.rows);
        assert.equal(beside, listed(expected).length - rows.length + rows.reduce((sum, { first, last }) => sum + last - first + 1, 0), 'the numbers on the screen');
      }
    }
  }
});

test('names that take two ticks when one of the lines has nothing else', () => {
  const raw = panelReport('together');
  raw.treatments = raw.treatments.filter(({ id }) => id === 'NAME-001.ordinary');
  const state = choosing({}, raw);
  const tick = (line, on = true) => ({ type: 'tick', line, on });
  assert.deepEqual([state.report.lines.names.count, state.report.together.count], [0, 3]);
  assert.equal(play(state, tick('names')), state, 'it would remove nothing');
  const both = play(state, tick('plain'), tick('names'));
  assert.deepEqual(tickedTasks(both).map(({ id }) => id), ['plain', 'names+plain']);
  assert.deepEqual(play(both, tick('plain', false)).ticks, initial.ticks);
  for (const together of [[{ needs: ['NAME-001.broken'], tasks: raw.together[0].tasks }], [{ ...raw.together[0], needs: ['NAME-001.broken', 'NEW-001'] }],
    [{ ...raw.together[0], tasks: { names: [], styles: ['x'], rows: [] } }], [...raw.together, ...raw.together]]) {
    assert.equal(readReport({ ...raw, together }).doubt, true);
  }
  assert.equal(readReport({ ...raw, together: 5 }), null);
  assert.equal(readReport({ ...raw, treatments: [] }), null, 'no line to tick');
  assert.equal(checked({ ...raw, health: { kind: 'refused', title: 'a', text: 'b' } }).report.together, null);
});

test('a refused workbook offers nothing, whatever its list says', () => {
  const state = checked(full('ru', { health: { kind: 'refused', title: 'Нельзя', text: 'Причина' } }));
  assert.deepEqual([at(state), Object.keys(state.report.lines).length], ['health', 0]);
  assert.equal(play(state, 'next'), state);
});

test('«Next» asks Excel first', () => {
  const asked = play(checked(), 'next');
  assert.deepEqual([at(asked), asked.job.kind], ['health', 'gate']);
  assert.equal(play(asked, 'next'), asked);
  assert.equal(at(choosing()), 'choose');
  assert.equal(at(choosing({ readOnly: true })), 'stop.readOnly');
  assert.equal(at(play(checked(full(), { canHeal: false }), 'next')), 'stop.old');
  for (const answer of [{ type: 'gate.failed' }, { type: 'gate.done', gate: { ...QUIET, readOnly: undefined } }, { type: 'gate.done' }]) {
    const state = play(asked, answer);
    assert.deepEqual([at(state), state.job, state.said.at, state.said.key], ['health', null, 'next', 'panel.show.busy']);
  }
  for (const raw of [report(), look()]) assert.equal(play(checked(raw), 'next').job, null);
});

test('nothing is ticked beforehand; «Back» keeps the ticks, a new check does not', () => {
  const state = choosing();
  assert.deepEqual(Object.values(state.ticks), [false, false, false, false]);
  assert.equal(play(state, 'heal'), state);
  const ticked = play(state, { type: 'tick', line: 'names', on: true }, { type: 'tick', line: 'styles', on: true });
  const back = play(ticked, 'back');
  assert.deepEqual([at(back), back.ticks], ['health', ticked.ticks]);
  assert.deepEqual(play(back, 'next', { type: 'gate.done', gate: QUIET }).ticks, ticked.ticks);
  assert.deepEqual(play(back, 'check').ticks, initial.ticks);
  for (const line of ['constructor', 'other', undefined]) assert.equal(play(state, { type: 'tick', line, on: true }), state);
  const onlyNames = choosing({}, full('ru', { treatments: treatments().slice(0, 1) }));
  assert.equal(play(onlyNames, { type: 'tick', line: 'styles', on: true }), onlyNames, 'not offered');
});

test('«Clean up» takes exactly what is ticked', () => {
  const ticked = play(choosing(), { type: 'tick', line: 'names', on: true }, { type: 'tick', line: 'rows', on: true });
  const { job } = play(ticked, 'heal');
  assert.equal(job.kind, 'heal');
  assert.deepEqual(job.tasks.map(({ id }) => id), ['names', 'rows']);
  assert.deepEqual([job.tasks[0].tasks.names.length, job.tasks[1].tasks.rows], [63, [{ sheet: 'Итоги', first: 1601, last: 20000 }]]);
  assert.deepEqual(job.offered.map(({ id }) => id), LINES);
  assert.deepEqual(job.tasks, tickedTasks(ticked));
  const busy = play(ticked, 'heal');
  for (const event of ['heal', 'back', 'check', 'copy', 'page', { type: 'tick', line: 'styles', on: true }]) assert.equal(play(busy, event), busy);
});

test('when the screen of the copy comes first', () => {
  const tick = { type: 'tick', line: 'styles', on: true };
  for (const gate of [{ isDirty: true }, { wasSaved: false }, { autoSave: true }, { isShared: true }, { isDirty: null }, { wasSaved: undefined }, { autoSave: null }, { isShared: null }]) {
    const state = play(choosing(gate), tick);
    assert.deepEqual([copyComesFirst(state), offersCopy(state), at(play(state, 'heal'))], [true, false, 'preparing']);
    assert.equal(play(state, 'copy'), state);
  }
  const state = play(choosing(), tick);
  assert.deepEqual([copyComesFirst(state), offersCopy(state)], [false, true]);
  const saving = play(state, 'copy');
  assert.deepEqual([saving.job.kind, saving.said.key], ['copy', 'panel.choose.copySaid']);
  assert.equal(play(saving, 'copy.done').job, null);
  const names = play(choosing(), { type: 'tick', line: 'names', on: true });
  assert.equal(offersCopy(names), false);
  assert.equal(offersCopy(play(choosing({}, full(), { canUndo: false }), { type: 'tick', line: 'names', on: true })), true);
});

test('the sentence above the button', () => {
  const note = (ticks, gate, host) => {
    const { key, undo } = choiceNote(play(choosing(gate, full(), host), ...ticks.map((line) => ({ type: 'tick', line, on: true }))));
    return `${key.replace('panel.choose.', '')}${undo ? ' keys' : ''}`;
  };
  assert.equal(note([]), 'none');
  assert.equal(note(['names', 'plain', 'rows']), 'canUndo keys');
  assert.equal(note(['names', 'styles']), 'cannotUndo keys');
  assert.equal(note(['names'], { autoSave: true }), 'canUndo keys');
  assert.equal(note(['styles'], { isShared: true }), 'onlyCopy');
  for (const ticks of [['names'], ['styles']]) assert.equal(note(ticks, {}, { canUndo: false }), 'onlyCopy');
});

test('a clean-up that did not begin', () => {
  const healing = play(choosing(), { type: 'tick', line: 'names', on: true }, 'heal');
  const refused = ({ report: raw = null, size, time, ...more }) => play(healing, { type: 'heal.done', time, result: {
    ...healed('ru', { check: null, areStylesTouched: false, before: null }), removed: { names: 0, styles: 0, rows: 0 }, outcome: 'refused', report: raw, size: { before: size, after: null }, ...more,
  } });
  const editing = refused({ reason: 'editing' });
  assert.equal(at(editing), 'stop.editing');
  assert.deepEqual([at(play(editing, 'retry')), play(editing, 'retry').ticks.names], ['choose', true]);
  assert.equal(at(play(editing, 'back')), 'health');
  const readOnly = refused({ reason: 'readOnly' });
  assert.deepEqual([at(readOnly), at(play(readOnly, 'check')), at(play(readOnly, 'back'))], ['stop.readOnly', 'progress', 'health']);
  const changed = refused({ reason: 'changed', report: look(), size: 7, time: '15:00' });
  assert.deepEqual([at(changed), changed.ticks, changed.time, verdict(changed.report)], ['stop.changed', initial.ticks, '15:00', 'look']);
  assert.equal(play(changed, 'back'), changed);
  assert.equal(at(play(changed, 'see')), 'health');
  assert.equal(at(refused({ reason: 'changed', report: {} })), 'no.unread');
  const kinds = {
    busy: { reason: 'busy' }, running: { reason: 'busy', detail: 'running' }, old: { reason: 'old' }, failed: { reason: 'failed', error: { step: 'before', code: 'page' } },
    memory: { reason: 'failed', error: { step: 'before', code: 'outOfMemory' } }, network: { reason: 'failed', error: { step: 'before', code: 'load' } },
  };
  for (const [kind, more] of Object.entries(kinds)) {
    const state = refused(more);
    assert.deepEqual([at(state), state.ticks.names, at(play(state, 'back'))], [`stop.${kind}`, true, 'health']);
    assert.equal(at(play(state, 'retry')), ['old', 'failed'].includes(kind) ? `stop.${kind}` : 'choose');
  }
  assert.equal(at(refused({ reason: 'editing', detail: 'readOnly' })), 'stop.readOnly');
  assert.equal(at(refused({ reason: 'new' })), 'stop.failed');
  assert.equal(at(refused({ reason: 'failed', error: { step: 'before', code: 'tooLarge', size: 9, limit: 8 } })), 'no.memory');
  const cancelled = refused({ reason: 'cancelled' });
  assert.deepEqual([at(cancelled), cancelled.job, cancelled.ticks.names, cancelled.said.key], ['choose', null, true, 'panel.stop.same']);
  assert.equal(at(play(healing, { type: 'heal.failed', code: 'load' })), 'stop.network');
  assert.equal(at(play(healing, { type: 'heal.stage', stage: 'names', done: 0, total: 9, canStop: true }, { type: 'heal.failed', code: 'load' })), 'result.unchecked');
});

test('«Show in workbook»', () => {
  const state = checked();
  const [first] = state.report.problems[0].places;
  const asked = play(state, { type: 'show', place: first.id });
  assert.deepEqual([asked.job.kind, asked.job.place.sheet, asked.job.place.address], ['show', 'Итоги', 'B7']);
  const said = (outcome) => play(asked, { type: 'show.done', outcome }).said;
  assert.deepEqual(said('done'), { at: first.id, key: 'panel.show.done', values: { sheet: 'Итоги', cells: 'B7' }, bad: false });
  assert.deepEqual(said('hidden'), { at: first.id, key: 'panel.show.hidden', values: { sheet: 'Итоги' }, bad: true });
  assert.deepEqual(said('gone'), { at: first.id, key: 'panel.show.gone', values: { sheet: 'Итоги' }, bad: true });
  for (const outcome of ['busy', undefined, 'strange']) assert.equal(said(outcome).key, 'panel.show.busy');
  assert.equal(play(state, { type: 'show', place: 'place-999' }), state);
  const second = play(asked, { type: 'show', place: state.report.links[0].places[0].id });
  assert.equal(play(second, { type: 'show.done', job: asked.job.id, outcome: 'gone' }), second, 'the answer about the first place');
  const nowhere = checked(look('ru', { problems: [{ title: 'P', places: [{ text: 'somewhere' }], morePlaces: 0 }] }));
  assert.equal(play(nowhere, { type: 'show', place: nowhere.report.problems[0].places[0].id }), nowhere);
});

test('the page of the app', () => {
  const asked = play(checked(), 'page');
  assert.equal(asked.job.kind, 'page');
  assert.equal(play(asked, 'page.done').said, null);
  assert.equal(play(asked, 'page.failed').said.key, 'panel.page.failed');
  const gate = play(checked(), 'next');
  assert.equal(play(gate, 'page'), gate);
});

test('an unknown event is a mistake of the page, and states cannot be changed in place', () => {
  assert.throws(() => reduce(initial, { type: 'toString' }), RangeError);
  const state = choosing();
  assert.throws(() => { state.ticks.names = true; }, TypeError);
  assert.throws(() => { state.report.lines.names.count = 1; }, TypeError);
});
