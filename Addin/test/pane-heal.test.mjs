// Steps 2 and 3 of the pane: the copy, the stages and the result, for every answer of `heal` that there can be.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { mount } from '../src/pane/screens/pane.js';
import { wording } from '../src/pane/strings.js';
import { Page } from './dom-stub.js';
import { compared, difference, full, healed, report } from './panel-reports.js';

const settle = () => new Promise((done) => { setTimeout(done, 0); });
const QUIET = { readOnly: false, autoSave: false, isShared: false, isDirty: false, wasSaved: true };
const NOTHING = { names: 0, styles: 0, rows: 0 };

/** The pane right after «Clean up», without Excel. `heal` is the service. */
async function healing({ system = 'mac', canUndo = true, language = 'ru', gate = {}, extension = 'xlsx', ticks = ['names', 'plain', 'rows', 'styles'], services = {}, heal, size = 20_000_000 } = {}) {
  const document = new Page();
  const root = document.getElementById('pane');
  const pane = mount({
    document, words: wording(language), root, live: document.getElementById('live'),
    services: { check: async () => ({ report: full(language), size, time: '14:32' }), gate: async () => ({ ...QUIET, ...gate }), heal, ...services },
  });
  pane.send({ type: 'opened', host: { system, canRead: true, canHeal: true, canUndo, canFocusGrid: canUndo }, book: { name: 'x', extension, isSaved: true } });
  for (const event of ['check', 'next', ...ticks.map((line) => ({ type: 'tick', line, on: true })), 'heal']) {
    pane.send(typeof event === 'string' ? { type: event } : event);
    await settle();
  }
  const buttons = () => root.all((node) => node.tag === 'button' && !node.hidden);
  return {
    ...pane, document, root, text: () => root.visibleText, title: () => root.all((node) => node.tag === 'h1')[0].textContent, buttons,
    button: (text) => buttons().find((node) => node.textContent === text),
    async press(text) {
      assert.ok(this.button(text), `no button «${text}» on «${this.title()}»`);
      this.button(text).click();
      await settle();
    },
  };
}

/** The screen for one `HealResult`. */
const ended = (result, options = {}) => healing({ ...options, heal: async () => ({ result, time: '14:40', hasCopy: result?.before instanceof Blob }) });
const KEYS = /⌘Z|Ctrl\+Z/;
const SAME = 'всё как было';
const CLOSE = 'Если после начала лечения вы не сохраняли книгу, вернуть всё можно';
const early = () => healed('ru', { outcome: 'different', detail: 'early', canUndo: true, areStylesTouched: false, check: { result: 'different', differences: [difference()] } });

test('every answer of the clean-up has a screen, and none promises too much', async () => {
  const REASONS = ['readOnly', 'old', 'editing', 'changed', 'cancelled', 'busy', 'failed', null, 'strange'];
  const DETAILS = {
    refused: [null, 'protected', 'list', 'reading', 'live', 'otherBook', 'readOnly', 'running', 'undone', 'InvalidOperationInCellEditMode', 'strange'],
    done: [null, 'strange'], partly: ['refused', 'changed', 'error', 'strange'],
    stopped: ['person', 'editing', 'live', 'protected', 'otherBook', 'readOnly', 'unsure', 'undone', 'editingLate', 'undoneLate', 'strange'],
    different: ['early', 'late', 'strange'], unchecked: [null], strange: [null, 'early'],
  };
  const NONE = { names: [], styles: [], rows: [] };
  const kept = { names: [{ name: 'a', isHidden: false }], styles: ['b', 'c'], rows: [] };
  const GATES = [{ autoSave: false, isShared: false, isDirty: true, wasSaved: true }, { autoSave: false, isShared: false, isDirty: true, wasSaved: false }, { autoSave: true, isShared: false, isDirty: false, wasSaved: true }, { autoSave: false, isShared: false, isDirty: true, wasSaved: true, isFileCleaned: true }, null];
  const cases = [];
  for (const [outcome, details] of Object.entries(DETAILS)) {
    for (const detail of details) for (const reason of outcome === 'refused' ? REASONS : [null]) for (const canUndo of outcome === 'refused' ? [false] : [true, false]) {
      for (const gate of GATES) for (const isWhole of [true, false]) for (const isEdited of outcome === 'different' ? [true, false] : [false]) {
        cases.push({ outcome, detail, reason, canUndo, gate, isWhole, isEdited });
      }
    }
  }
  assert.ok(cases.length > 1000);
  const titles = new Set();
  for (const one of cases) {
    const { outcome, detail, reason, canUndo, gate, isWhole, isEdited } = one;
    const isRefused = outcome === 'refused';
    const check = outcome === 'unchecked' || isRefused ? null : {
      ...(outcome === 'different' ? { result: 'different', differences: [difference()] } : { result: isWhole ? 'asPlanned' : 'partlyDone' }), notRemoved: isWhole ? NONE : kept,
    };
    const it = await ended(healed('ru', {
      check, outcome, reason, detail, gate, isEdited, canUndo, areStylesTouched: !canUndo && !isRefused,
      ...(isRefused ? { removed: NOTHING, before: null, report: reason === 'changed' ? report() : null } : {}),
    }));
    const name = JSON.stringify(one);
    const text = it.text();
    const { screen, job } = it.state();
    titles.add(it.title());
    assert.equal(job, null, name);
    assert.ok(it.buttons().length > 0, name);
    assert.ok(!/undefined|null|NaN|\{\w+\}/.test(text), name);
    assert.ok(it.buttons().filter((node) => /primary/.test(node.getAttribute('class'))).length <= 1, name);
    if (screen.name !== 'result') {
      assert.ok(isRefused, name);
      assert.match(text, /В книге мы ничего не меняли/, name);
      continue;
    }
    assert.ok(!isRefused, name);
    const { kind } = screen;
    const isLive = gate === null || gate.autoSave;
    const isClean = ['done', 'partly', 'stopped'].includes(outcome);
    assert.equal(/нажмите ⌘Z/.test(text), canUndo && kind !== 'late', name);
    assert.equal(text.includes('⌘Z уже не поможет'), !canUndo && kind !== 'late', name);
    assert.equal(text.includes(SAME), isClean, name);
    if (!isClean && !(outcome === 'different' && isEdited)) assert.notEqual(it.title(), 'Лечение закончено', name);
    if (!canUndo) assert.ok(!/стили мы не тронули/.test(text), name);
    assert.equal(text.includes(CLOSE), !isLive && gate.wasSaved && !gate.isFileCleaned && !['early', 'late'].includes(kind), name);
    if (isLive) assert.ok(!/Не сохраняйте эту книгу|ещё не сохранена|акройте её без сохранения/.test(text), name);
    if (gate?.wasSaved === false || gate?.isFileCleaned) assert.ok(!/акройте её без сохранения/.test(text), name);
    if (gate?.isFileCleaned) assert.ok(kind === 'early' || /прежнего файла на диске уже нет/.test(text), name);
    assert.ok(it.button('Сохранить прежнюю книгу…'), name);
    if (kind === 'early') {
      const isOnDisk = !isLive && gate.wasSaved && !gate.isFileCleaned;
      assert.match(text, isOnDisk ? /Если отменить нельзя, закройте книгу без сохранения: .*, если после начала лечения вы её не сохраняли/ : /Если отменить нельзя, вернуться можно только к копии/, name);
    }
    assert.equal(it.button('Проверить заново') === undefined, ['early', 'late'].includes(kind), name);
  }
  assert.deepEqual([...titles].sort(), [
    'Excel сейчас занят', 'Вернитесь к копии', 'Вылечена только часть', 'Вылечить не получилось', 'Для лечения нужен более новый Excel', 'Изменилось лишнее',
    'Книга изменилась после проверки', 'Книга открыта только для чтения', 'Книгу сейчас правят', 'Книгу уже лечат', 'Лечение закончено', 'Лечение остановлено',
    'Не сохраняйте эту книгу', 'Сверить не получилось', 'Что вылечить?',
  ]);
});

test('a workbook Excel may not open again: no end tells to put it in the place of the earlier file', async () => {
  const names = [{ name: 'a', isHidden: false }];
  const before = { canUndo: true, areStylesTouched: false };
  const ends = {
    all: {}, left: { outcome: 'partly', detail: 'refused', check: { result: 'partlyDone', notRemoved: { names, styles: [], rows: [] } } },
    half: { outcome: 'partly', detail: 'error', check: { result: 'partlyDone', notRemoved: { names, styles: [], rows: [] } } },
    stopped: { outcome: 'stopped', detail: 'person', ...before }, unsure: { outcome: 'stopped', detail: 'unsure', ...before },
    edited: { outcome: 'different', detail: 'late', isEdited: true, check: { result: 'different', differences: [difference()] } },
    early: { outcome: 'different', detail: 'early', ...before, check: { result: 'different', differences: [difference()] } },
    late: { outcome: 'different', detail: 'late', check: { result: 'different', differences: [difference()] } }, unchecked: { outcome: 'unchecked', check: null },
  };
  const quiet = { autoSave: false, isShared: false, isDirty: true, wasSaved: true };
  const gates = { saved: quiet, never: { ...quiet, wasSaved: false }, live: { ...quiet, autoSave: true } };
  for (const opening of ['otherReasons', 'namesToBlame', 'fine']) {
    for (const [end, more] of Object.entries(ends)) {
      for (const [file, gate] of Object.entries(gates)) {
        const result = healed('ru', { ...more, gate });
        if (result.report) result.report.opening = opening;
        const it = await ended(result, { services: { check: async () => ({ report: full('ru', { opening }), size: 1, time: '14:32' }) } });
        const text = it.text();
        const name = `${opening} ${end} ${file}`;
        const isRisk = opening !== 'fine';
        const isOver = ['early', 'late'].includes(end);
        assert.equal(/отметку о панели SheetSlim/.test(text), !isOver, name);
        if (isRisk && file === 'saved') assert.ok(!/⌘S|Сохраните книгу и/.test(text), name);
        assert.equal(/не заменяйте/i.test(text), isRisk && file === 'saved' && !isOver, name);
        assert.equal(/Не закрывайте книгу, пока не исправите/i.test(text), isRisk && !isOver && (file === 'live' || (file === 'never' && end !== 'unchecked')), name);
      }
    }
  }
  // the names to blame are gone, and the new report says so
  const cured = await ended(healed(), { services: { check: async () => ({ report: full('ru', { opening: 'namesToBlame' }), size: 1, time: '14:32' }) } });
  assert.match(cured.text(), /сохраните её: ⌘S/);
});

test('an answer that makes no sense is «we could not compare»', async () => {
  const good = healed();
  const withCheck = (more) => ({ ...good, check: { ...good.check, ...more } });
  const bad = [
    null, undefined, 'done', {}, { outcome: 'done' }, { ...good, check: null }, withCheck({ result: 'failed' }), withCheck({ result: 'new' }),
    withCheck({ result: 'different', differences: [difference()] }), withCheck({ moreDifferences: 1 }), withCheck({ differences: 'none' }),
    { ...good, removed: { names: -1, styles: 0, rows: 0 } }, { ...good, kept: null }, { ...good, keptCounts: { names: 5, styles: 0, rows: 0 } }, { ...good, keptCounts: undefined }, { ...good, unknown: { names: [], styles: ['x'], rows: [] } },
    { ...good, outcome: 'refused', reason: 'cancelled' },
  ];
  for (const [index, result] of bad.entries()) {
    const it = await ended(result);
    assert.equal(it.title(), 'Сверить не получилось', String(index));
    assert.ok(!it.text().includes(SAME));
    assert.ok(!/нажмите ⌘Z/.test(it.text()));
  }
});

test('before Excel 1.20 the result says nothing of the keys, and something else that is different is final at once', async () => {
  for (const system of ['mac', 'other']) {
    for (const more of [{}, { outcome: 'stopped', detail: 'person', areStylesTouched: false }, { check: null, outcome: 'unchecked' }]) {
      assert.ok(!KEYS.test((await ended(healed('ru', more), { system, canUndo: false })).text()));
    }
    const it = await ended(early(), { system, canUndo: false });
    assert.equal(it.title(), 'Не сохраняйте эту книгу');
    assert.ok(!KEYS.test(it.text()));
  }
});

test('what was, what is and what is gone', async () => {
  const it = await ended(healed());
  const lines = it.root.all((node) => node.getAttribute('class') === 'item').map((node) => node.children.map((child) => child.textContent));
  assert.deepEqual(lines, [
    ['Имена', '1\u00a0284 → 31 (−1\u00a0253)', 'Имена: было 1\u00a0284, стало 31, убрано 1\u00a0253'],
    ['Пустые строки с форматом', '18\u00a0400 → 0 (−18\u00a0400)', 'Пустые строки с форматом: было 18\u00a0400, стало 0, убрано 18\u00a0400'],
    ['Стили ячеек', '5\u00a0210 → 48 (−5\u00a0162)', 'Стили ячеек: было 5\u00a0210, стало 48, убрано 5\u00a0162'],
    ['Размер книги', '3,1\u00a0МБ → 2,2\u00a0МБ (−900\u00a0КБ)', 'Размер книги: было 3,1\u00a0МБ, стало 2,2\u00a0МБ, убрано 900\u00a0КБ'],
  ]);
  assert.equal(it.root.all((node) => node.getAttribute('class') === 'gone').length, 4);
  assert.match(it.text(), /Посмотрите на главные листы и сохраните её: ⌘S/);
  assert.match(it.text(), /Исправить можете только вы/);
  const grown = await ended(healed('ru', { size: { before: 10, after: 20 } }));
  assert.match(grown.text(), /10\u00a0Б → 20\u00a0Б/);
  assert.equal(grown.root.all((node) => node.getAttribute('class') === 'gone').length, 3);
});

test('the lines of a result: left, a link, macros, recalculated, edited, unknown, brought back', async () => {
  const names = [{ name: 'a', isHidden: false }];
  const left = await ended(healed('ru', { outcome: 'partly', detail: 'refused', check: { result: 'partlyDone', notRemoved: { names, styles: ['x', 'y'], rows: [] } } }), { extension: 'xlsm' });
  assert.equal(left.title(), 'Лечение закончено');
  assert.match(left.text(), /Excel не дал убрать: имена \(1\), стили ячеек \(2\)\. Это осталось в книге\./);
  assert.match(left.text(), /Запустите главные макросы/);
  const linkless = (linksGone, more = {}) => {
    const result = healed('ru', { check: { linksGone } });
    Object.assign(result.report, { links: result.report.links.slice(1), ...more });
    return ended(result);
  };
  assert.match((await linkless(1)).text(), /Ушла и связь с книгой «Курсы 2019\.xlsx»/);
  // which of them went is a guess: the link of a name was in no list, or the new list is not whole
  for (const it of [await linkless(2), await linkless(1, { moreLinks: 3 }), await ended(healed('ru', { check: { linksGone: 2 } }))]) {
    assert.match(it.text(), /Ушли и связи с другими книгами, которыми пользовались только убранные имена: \d\./);
    assert.ok(!/Ушла и связь/.test(it.text()));
  }
  assert.ok(!/Ушл[аи]/.test((await linkless(undefined)).text()));
  const numbers = healed('ru', { outcome: 'partly', detail: 'refused', check: { result: 'partlyDone', account: 'numbers', notRemovedCounts: { names: 300, styles: 0, rows: 0 } } });
  delete numbers.check.notRemoved;
  numbers.keptCounts = numbers.check.notRemovedCounts;
  assert.match((await ended(numbers)).text(), /Excel не дал убрать: имена \(300\)\./);
  const recalculated = await ended(healed('ru', { check: { result: 'recalculated', recalculated: 3 } }));
  assert.match(recalculated.text(), /Excel пересчитал формулы/);
  assert.ok(!recalculated.text().includes(SAME));
  const edited = await ended(healed('ru', {
    outcome: 'different', detail: 'early', isEdited: true, canUndo: true, areStylesTouched: false, kept: { names: [], styles: ['x'], rows: [] },
    check: { result: 'different', differences: [difference()], removed: { names: 5, styles: 0, rows: 0 } },
  }));
  assert.equal(edited.title(), 'Лечение закончено');
  assert.match(edited.text(), /Книгу правили во время лечения[\s\S]*План, D14: другое значение[\s\S]*Проверьте, что так и задумано/);
  assert.match(edited.text(), /Стили ячеек мы не тронули/);
  assert.ok(!/Excel не дал убрать/.test(edited.text()));
  const unknown = await ended(healed('ru', { check: null, outcome: 'unchecked', removed: { names: 500, styles: 0, rows: 0 }, unknown: { names, styles: [], rows: [] }, kept: { names: [], styles: ['x'], rows: [] }, areStylesTouched: false }));
  assert.match(unknown.text(), /Имена: убрано 500[\s\S]*Осталось в книге: стили ячеек \(1\)\.[\s\S]*Не знаем, убрано ли: имена \(1\)\./);
  assert.ok(!/убрано 0|\(−0\)/.test(unknown.text()));
  const none = await ended(healed('ru', { outcome: 'partly', detail: 'refused', check: { result: 'partlyDone', removed: NOTHING, notRemoved: { names, styles: [], rows: [] } }, areStylesTouched: false }));
  assert.equal(none.title(), 'Вылечить не получилось');
  assert.ok(!/Книга ещё не сохранена|Как вернуть/.test(none.text()));
  const undone = await ended(healed('ru', { outcome: 'stopped', detail: 'undone', check: { result: 'partlyDone', removed: NOTHING, notRemoved: { names, styles: ['x'], rows: [] } }, areStylesTouched: false }));
  assert.equal(undone.title(), 'Лечение остановлено');
  assert.match(undone.text(), /убранное вернули на место/);
  assert.ok(!/ещё не сохранена|Как вернуть/.test(undone.text()));
  const cut = await ended(healed('ru', { outcome: 'stopped', detail: 'editingLate', check: { result: 'partlyDone', notRemoved: { names: [], styles: ['x'], rows: [] } } }));
  assert.match(cut.text(), /часть стилей мы оставили/);
  for (const hasOtherEdits of [true, false]) {
    const it = await ended(healed('ru', { hasOtherEdits, areStylesTouched: false, check: { removed: { names: 5, styles: 0, rows: 0 } } }));
    assert.equal(/пропадут и эти правки/.test(it.text()), hasOtherEdits);
    assert.ok(!KEYS.test(it.text()));
  }
  const moved = await ended(healed('ru', { outcome: 'partly', detail: 'changed', check: { result: 'partlyDone', notRemoved: { names, styles: [], rows: [] } } }));
  assert.match(moved.text(), /Изменилось, пока шло лечение, поэтому мы это оставили: имена \(1\)\./);
  assert.ok(!/Excel не дал/.test(moved.text()));
});

test('the undo that is checked', async () => {
  const answers = [];
  const it = await healing({
    heal: async () => ({ result: early(), hasCopy: true }),
    services: { undone: async () => { const next = answers.shift(); if (next instanceof Error) throw next; return next; }, grid: async () => {} },
  });
  assert.equal(it.title(), 'Изменилось лишнее');
  await it.press('Перейти к таблице');
  assert.match(it.text(), /Теперь нажмите ⌘Z\./);
  for (const answer of [new Error('x'), { check: null }, { check: compared({ result: 'failed' }) }, {}]) {
    answers.push(answer);
    await it.press('Отменено, проверить');
    assert.equal(it.title(), 'Изменилось лишнее');
    assert.match(it.text(), /Сверить не получилось/);
  }
  answers.push({ check: compared({ result: 'different', differences: [{ ...difference(), text: 'План, E1: другая формула' }], moreDifferences: 7 }) });
  await it.press('Отменено, проверить');
  assert.equal(it.title(), 'Не сохраняйте эту книгу');
  assert.match(it.text(), /План, E1: другая формула[\s\S]*Ещё мест: 7/);
  assert.ok(!KEYS.test(it.text()));
  const other = await healing({ heal: async () => ({ result: early(), hasCopy: true }), services: { undone: async () => ({ check: compared({ removed: NOTHING }) }) } });
  const button = other.button('Отменено, проверить');
  button.click();
  assert.equal(button.getAttribute('aria-disabled'), 'true');
  assert.match(other.text(), /Проверяем ещё раз/);
  await settle();
  assert.equal(other.title(), 'Всё вернулось');
  await other.press('Проверить заново');
  assert.equal(other.title(), 'Есть что подлечить');
});

test('the stages: only what was ticked, the count, «Stop», and a long silence', async () => {
  let tools;
  const words = [];
  const hold = (_, given) => { tools = given; given.listen((word) => words.push(word)); return new Promise(() => {}); };
  const stage = (name, more = {}) => tools.send({ type: 'heal.stage', stage: name, done: 0, total: 0, canStop: true, ...more });
  const it = await healing({ heal: hold });
  const list = () => it.root.all((node) => node.tag === 'li').map((node) => node.textContent);
  assert.equal(list().length, 6);
  assert.match(it.text(), /Книга на 20\u00a0МБ может лечиться 40 секунд и дольше\./);
  stage('names', { done: 500, total: 1253 });
  assert.deepEqual(list().slice(0, 2), ['✓Запоминаем, какой книга была, готово', '●Убираем имена500 из 1\u00a0253']);
  assert.equal(it.document.getElementById('live').textContent, 'Убираем имена');
  tools.send({ type: 'heal.quiet' });
  assert.match(it.text(), /Этот шаг идёт дольше обычного/);
  stage('names', { done: 1000, total: 1253 });
  assert.ok(!/дольше обычного/.test(it.text()));
  const button = it.button('Остановить');
  button.focus();
  it.document.fire('keydown', { key: 'Escape' });
  assert.deepEqual(words, []);
  button.click();
  button.click();
  assert.deepEqual(words.map(({ kind }) => kind), ['stop']);
  assert.match(it.text(), /Останавливаем: заканчиваем начатый шаг…/);
  assert.equal(it.document.activeElement, button);
  stage('check');
  assert.match(it.text(), /Останавливаем/);
  stage('styles', { done: 1, total: 2, canStop: false });
  assert.equal(it.button('Остановить'), undefined);
  assert.equal(it.document.activeElement.tag, 'h1');
  stage('strange');
  stage('last', { canStop: false });
  assert.match(list().at(-1), /●Проверяем ещё раз/);
  const styles = await healing({ heal: hold, ticks: ['styles'], size: 1_000_000 });
  assert.deepEqual(styles.root.all((node) => node.tag === 'li').map((node) => node.textContent.slice(1)), ['Запоминаем, какой книга была', 'Убираем стили', 'Проверяем, что остальное не изменилось']);
  assert.ok(!/может лечиться/.test(styles.text()));
});
