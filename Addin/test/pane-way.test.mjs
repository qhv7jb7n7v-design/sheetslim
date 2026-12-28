// The whole way of the pane, from «Check» to the result, with the real `heal.js`, `book-reader.js` and `backup.js` over a
// pretended Excel. Only the core is pretended: it reads the workbook out of the bytes Excel hands over.
import assert from 'node:assert/strict';
import { resolveObjectURL } from 'node:buffer';
import { test } from 'node:test';
import { checkCheckReport, checkPanelReport } from '../src/pane/core-client.js';
import { open } from '../src/pane/screens/main.js';
import { makeServices } from '../src/pane/screens/services.js';
import { Page } from './dom-stub.js';
import { compareModels, healExcel, listOfModel, newBook } from './heal-excel-fake.mjs';
import { officeStub } from './office-stub.js';
import { panelReport } from './panel-fixtures.js';
import { report } from './panel-reports.js';

const settle = (ms = 0) => new Promise((done) => { setTimeout(done, ms); });
/** Excel most likely always says `isDirty`; a workbook without it is the shorter way. */
const fresh = () => ({ ...newBook(), isDirty: false });
const NONE = { names: [], styles: [], rows: [] };

function panelOf(model) {
  const { names, styles, rows } = listOfModel(model);
  const make = (id, tasks, removed) => ({ id, title: id, warnings: [], isTickedByDefault: false, before: removed, removed, isUndoable: true, tasks: { ...NONE, ...tasks } });
  const treatments = [
    names.length > 0 && make('NAME-001.broken', { names }, names.length),
    rows.length > 0 && make('RANGE-001', { rows }, rows.reduce((sum, row) => sum + row.last - row.first + 1, 0)),
    styles.length > 0 && make('STYLE-003', { styles }, styles.length),
  ].filter(Boolean);
  const totals = [['names', model.names], ['styles', model.styles]].map(([kind, items]) => ({ kind, total: items.length, needed: items.filter((item) => !item.unused).length }));
  return checkPanelReport(report({ health: { kind: treatments.length ? 'canHeal' : 'healthy', title: 'x', text: '' }, treatments, totals }));
}

/** A workbook that has all a report of the core speaks of, and nothing else but what it says is needed. */
function bookOf(raw) {
  const all = [...raw.treatments, ...(raw.together ?? [])].map(({ tasks }) => tasks);
  const of = (kind) => all.flatMap((tasks) => tasks[kind]);
  const named = [...new Set([...of('rows'), ...of('names')].map(({ sheet }) => sheet).filter(Boolean))];
  const needed = (kind) => Array.from({ length: raw.totals.find((total) => total.kind === kind).needed }, (_, at) => `нужное ${at}`);
  return {
    ...fresh(),
    sheets: (named.length > 0 ? named : ['Лист']).map((name, at) => ({
      id: `S${at}`, name, isLocked: false, visibility: 'Visible', data: [1], cells: { A1: '1' },
      format: of('rows').filter(({ sheet }) => sheet === name).flatMap(({ first, last }) => Array.from({ length: last - first + 1 }, (_, row) => first + row)),
    })),
    names: [
      ...of('names').map(({ name, sheet = null, isHidden }) => ({ sheet, name, formula: '=#REF!', visible: !isHidden, unused: true })),
      ...needed('names').map((name) => ({ sheet: null, name, formula: '=1', visible: true, unused: false })),
    ],
    styles: [...of('styles').map((name) => ({ name, builtIn: false, unused: true })), ...needed('styles').map((name) => ({ name, builtIn: false, unused: false }))],
  };
}

/** The same report of the core while the workbook loses what it lists. */
function lessOf(raw, model) {
  const left = listOfModel(model);
  const has = { names: new Set(left.names.map(({ name, sheet }) => `${sheet ?? ''}!${name}`)), styles: new Set(left.styles) };
  const tasksOf = ({ names, styles, rows }) => ({
    names: names.filter(({ name, sheet }) => has.names.has(`${sheet ?? ''}!${name}`)), styles: styles.filter((name) => has.styles.has(name)),
    rows: rows.filter((row) => left.rows.some((other) => other.sheet === row.sheet && other.first <= row.last && other.last >= row.first)),
  });
  const isSome = ({ tasks }) => tasks.names.length + tasks.styles.length + tasks.rows.length > 0;
  const treatments = raw.treatments.map((item) => ({ ...item, tasks: tasksOf(item.tasks) })).filter(isSome);
  const together = raw.together?.map((item) => ({ ...item, tasks: tasksOf(item.tasks) })).filter(isSome);
  return checkPanelReport({
    ...raw, treatments, together, totals: raw.totals.map((total) => ({ ...total, total: model[total.kind].length })),
    health: treatments.length > 0 ? raw.health : { kind: 'attention', title: 'x', text: '' },
  });
}

async function whole(model = fresh(), { storage = new Map(), excel = {}, panel = panelOf, extra = {} } = {}) {
  const fake = healExcel(model, excel);
  const { Office } = officeStub({ url: '/Users/me/Бюджет.xlsx' });
  Office.context.document.getFileAsync = (...rest) => officeStub({ bytes: new TextEncoder().encode(JSON.stringify(model)) }).Office.context.document.getFileAsync(...rest);
  const take = async (source, signal = new AbortController().signal) => {
    if (source instanceof Blob) return { book: JSON.parse(await source.text()) };
    const parts = [];
    const read = await source((bytes) => { parts.push(bytes.slice()); }, signal);
    return { book: JSON.parse(await new Blob(parts).text()), read };
  };
  const asked = [];
  const client = {
    async examine({ book, extension, signal }) {
      asked.push(['panel', extension]);
      const got = await take(book, signal);
      return { report: panel(got.book), read: got.read };
    },
    async compare({ before, book, tasks = NONE, signal }) {
      asked.push(['check']);
      const [a, b] = [await take(before), await take(book, signal)];
      return { report: checkCheckReport({ ...compareModels(a.book, b.book, tasks), ...extra }), read: b.read };
    },
  };
  const document = new Page();
  const store = { getItem: (key) => storage.get(key) ?? null, setItem: (key, value) => { storage.set(key, value); }, removeItem: (key) => { storage.delete(key); } };
  const pane = open({ Office, Excel: fake.excel, document }, { client: async () => client, storage: store, locked: async () => {} });
  const root = document.getElementById('pane');
  await settle(2);
  return {
    ...pane, fake, model, document, storage, asked, text: () => root.visibleText, title: () => root.all((node) => node.tag === 'h1')[0].textContent,
    button: (text) => root.all((node) => node.tag === 'button' && !node.hidden && node.textContent === text)[0],
    async until(title) {
      for (let i = 0; i < 500 && this.title() !== title; i += 1) await settle(2);
      assert.equal(this.title(), title);
    },
    async press(text, title) {
      assert.ok(this.button(text), `no button «${text}» on «${this.title()}»`);
      this.button(text).click();
      if (title) await this.until(title);
    },
    async toChoice(...lines) {
      await this.press('Проверить книгу', 'Есть что подлечить');
      await this.press('Далее', 'Что вылечить?');
      for (const line of lines) root.all((node) => node.getAttribute('data-line') === line)[0].click();
    },
  };
}
const savedModel = async ({ url }) => JSON.parse(await resolveObjectURL(url).text());

test('from «Check» to the result: everything, with a file on the disk', async () => {
  const it = await whole();
  await it.toChoice('names', 'rows', 'styles');
  await it.press('Сохранить копию…');
  assert.deepEqual(it.document.saved.map(({ name }) => name), ['Бюджет (до лечения).xlsx']);
  assert.deepEqual(await savedModel(it.document.saved[0]), fresh());
  await settle();
  await it.press('Вылечить', 'Лечение закончено');
  assert.match(it.text(), /9 → 2[\s\S]*\(−7\)/);
  assert.match(it.text(), /⌘Z уже не поможет: стили убраны/);
  assert.match(it.text(), /всё как было/);
  assert.deepEqual([it.model.names.length, it.model.styles.length], [2, 2]);
  assert.equal(it.storage.size, 0);
  await it.press('Сохранить прежнюю книгу…');
  assert.deepEqual(await savedModel(it.document.saved[1]), fresh());
  assert.ok(it.asked.every(([want, extension]) => want === 'check' || extension === 'xlsx'));
  await settle();
  await it.press('Проверить заново', 'Книга здорова');
  assert.equal(resolveObjectURL(it.document.saved[1].url), undefined, 'the workbook before is let go');
  assert.deepEqual(it.fake.log.forbidden, []);
});

test('the whole way over the reports of the core: the numbers of step 2 are what is gone', async () => {
  const cases = [
    ['four', ['names', 'plain', 'rows', 'styles'], { names: 61, rows: 300, styles: 50 }, 1], ['four', ['plain', 'rows'], { names: 11, rows: 300, styles: 0 }],
    ['together', ['names'], { names: 1, rows: 0, styles: 0 }], ['together', ['plain'], { names: 2, rows: 0, styles: 0 }], ['together', ['names', 'plain'], { names: 6, rows: 0, styles: 0 }],
    ['macros', ['styles'], { names: 0, rows: 0, styles: 1 }], ['rows', ['rows'], { names: 0, rows: 4, styles: 0 }],
  ];
  for (const [name, lines, gone, linksGone] of cases) {
    const raw = panelReport(name);
    const model = bookOf(raw);
    const before = structuredClone(model);
    const it = await whole(model, { panel: (book) => lessOf(raw, book), extra: linksGone ? { linksGone } : {} });
    await it.toChoice(...lines);
    if (name === 'together') assert.match(it.text(), lines.length === 2 ? /Уйдут и имена, которые зависят друг от друга: 3\./ : /Ещё есть имена, которые зависят друг от друга: 3\. Они уйдут, только если/);
    if (name === 'macros') assert.equal(it.text().split('Прочитать макросы не удалось').length, 2, 'once');
    await it.press('Вылечить', 'Лечение закончено');
    const rows = (book) => book.sheets.reduce((sum, sheet) => sum + sheet.format.length, 0);
    assert.deepEqual({ names: before.names.length - model.names.length, rows: rows(before) - rows(model), styles: before.styles.length - model.styles.length }, gone, `${name} ${lines}`);
    for (const kind of ['names', 'rows', 'styles']) if (gone[kind] > 0) assert.ok(it.text().includes(`(−${gone[kind]})`), `${name} ${lines}: ${kind}`);
    assert.equal(/Ушли и связи с другими книгами, которыми пользовались только убранные имена: 1\./.test(it.text()), linksGone === 1);
    assert.deepEqual(it.fake.log.forbidden, []);
  }
});

test('names and rows, and back by one undo in Excel', async () => {
  const it = await whole();
  await it.toChoice('names', 'rows');
  await it.press('Вылечить', 'Лечение закончено');
  assert.match(it.text(), /Щёлкните по таблице и нажмите ⌘Z/);
  assert.equal(it.fake.undo(), true);
  assert.deepEqual(it.model, fresh());
});

test('the copy first: saved, the workbook changed after it, saved again', async () => {
  const it = await whole({ ...fresh(), isDirty: true });
  await it.toChoice('names');
  await it.press('Далее', 'Сначала сохраните копию');
  assert.equal(it.fake.log.changes.length, 0);
  assert.match(it.text(), /Если все ваши правки уже сохранены/);
  await it.press('Сохранить копию…', 'Копия на месте?');
  assert.equal(it.document.saved.length, 1);
  assert.match(it.text(), /Сохраните саму книгу: ⌘S/);
  it.model.sheets[0].cells.A1 = '2';
  await it.press('Да, вылечить', 'Книга изменилась после копии');
  await it.press('Сохранить ещё раз…', 'Копия на месте?');
  assert.equal((await savedModel(it.document.saved[1])).sheets[0].cells.A1, '2');
  await it.press('Да, вылечить', 'Лечение закончено');
  assert.equal(it.fake.log.changes.length, 7);
});

test('the save window opens within the click', async () => {
  const it = await whole({ ...fresh(), isDirty: true });
  await it.toChoice('names');
  await it.press('Далее', 'Сначала сохраните копию');
  it.button('Сохранить копию…').click();
  assert.equal(it.document.saved.length, 1);
  await it.until('Копия на месте?');
  await it.press('Назад', 'Что вылечить?');
});

test('AutoSave: back from the copy, then without it', async () => {
  const it = await whole({ ...fresh(), autoSave: true });
  await it.toChoice('names');
  await it.press('Далее', 'Сначала сохраните копию');
  assert.match(it.text(), /сразу запишется в файл/);
  await it.press('Назад', 'Что вылечить?');
  assert.match(it.text(), /В книге мы ничего не меняли\./);
  assert.equal(it.fake.log.changes.length, 0);
  await it.press('Далее', 'Сначала сохраните копию');
  await it.press('Лечить без копии', 'Лечение закончено');
  assert.match(it.text(), /Изменения сразу уходят в файл/);
  assert.ok(!/ещё не сохранена|закройте книгу без сохранения:/.test(it.text()));
});

test('Esc while the copy is being prepared', async () => {
  const it = await whole({ ...fresh(), wasSaved: false });
  await it.toChoice('rows');
  await it.press('Далее', 'Готовим копию книги…');
  it.document.fire('keydown', { key: 'Escape' });
  await it.until('Что вылечить?');
  assert.equal(it.fake.log.changes.length, 0);
});

test('the list is another one: the new one is shown', async () => {
  const it = await whole();
  await it.toChoice('names');
  it.model.names.push({ sheet: null, name: 'новое', formula: '=#REF!', visible: true, unused: true });
  await it.press('Вылечить', 'Книга изменилась после проверки');
  assert.equal(it.fake.log.changes.length, 0);
  await it.press('Посмотреть новый список', 'Есть что подлечить');
  assert.match(it.text(), /8/);
});

test('something else is different before the styles: they stay, and an undo that is not whole is seen', async () => {
  let isSpoilt = false;
  const onSync = (_, model) => {
    if (isSpoilt || model.names.length === 9) return;
    isSpoilt = true;
    model.sheets[0].cells.A1 = 'x';
  };
  const it = await whole(fresh(), { excel: { onSync } });
  await it.toChoice('names', 'styles');
  await it.press('Вылечить', 'Изменилось лишнее');
  assert.equal(it.model.styles.length, 7);
  await it.press('Отменено, проверить', 'Не сохраняйте эту книгу');
  await it.press('Сохранить прежнюю книгу…');
  assert.deepEqual(await savedModel(it.document.saved.at(-1)), fresh());
});

test('the undo brings all of it back', async () => {
  let isSpoilt = false;
  const it = await whole(fresh(), { excel: { onSync: (_, model) => { if (!isSpoilt && model.names.length < 9) { isSpoilt = true; model.sheets[0].cells.A1 = 'x'; } } } });
  await it.toChoice('names');
  await it.press('Вылечить', 'Изменилось лишнее');
  it.fake.undo();
  it.model.sheets[0].cells.A1 = '1';
  await it.press('Отменено, проверить', 'Всё вернулось');
});

test('the pane is closed during a clean-up: the next one says so, a check of any workbook does not hide it, and the person can', async () => {
  const storage = new Map();
  const it = await whole(fresh(), { storage, excel: { onSync: (_, model) => { if (model.names.length < 9) throw new Error('the page is gone'); } } });
  let mark = null;
  const { set } = storage;
  storage.set = function (key, value) { mark = [key, value]; return set.call(this, key, value); };
  storage.delete = () => {}; // nobody is there to take it off
  await it.toChoice('names');
  await it.press('Вылечить');
  for (let i = 0; i < 200 && mark === null; i += 1) await settle(2);
  assert.equal(mark[0], 'sheetslim.healing');
  assert.match(mark[1], /^\d+-\d+$/, 'nothing of the workbook');
  delete storage.delete;
  const next = await whole(fresh(), { storage });
  assert.match(next.text(), /В прошлый раз панель закрыли во время лечения/);
  await next.toChoice('names');
  await next.press('Вылечить', 'Лечение закончено');
  assert.equal(storage.get(mark[0]), mark[1], 'the end of another clean-up is not the end of that one');
  const last = await whole(fresh(), { storage });
  await last.press('Больше не напоминать');
  await settle();
  assert.equal(storage.size, 0);
});

test('how long a step may take grows with the workbook', async () => {
  const { Office, Excel } = officeStub();
  const after = async (size) => {
    let isOver = false;
    const client = { examine: async () => ({ report: {}, read: { blob: new Blob(['x']), size } }) };
    const services = makeServices({ Office, Excel, document: new Page(), language: 'ru', template: '{book}', client: () => (isOver ? new Promise(() => {}) : client), storage: null, quietMs: 5 });
    await services.check({ book: { name: 'x', extension: 'xlsx' } }, { signal: new AbortController().signal, send() {} });
    isOver = true;
    const events = [];
    services.heal({ tasks: [{ id: 'a', tasks: { ...NONE, styles: ['a'] } }], offered: [] }, { send: ({ type }) => events.push(type), listen() {} }).catch(() => {});
    await settle(60);
    return events.includes('heal.quiet');
  };
  assert.deepEqual([await after(1000), await after(20e6)], [true, false]);
});

test('a storage that is forbidden changes nothing', () => {
  const no = () => { throw new Error('forbidden'); };
  const { Office, Excel } = officeStub();
  const document = new Page();
  Object.defineProperty(document.defaultView, 'localStorage', { get: no });
  open({ Office, Excel, document });
  open({ Office, Excel, document }, { storage: { getItem: no, setItem: no, removeItem: no } });
  assert.match(document.getElementById('pane').visibleText, /Проверим здоровье книги/);
});

test('the grid gets the keys, and a long silence is told', async () => {
  const { Office, Excel, log } = officeStub();
  const client = { examine: () => new Promise(() => {}) };
  const services = makeServices({ Office, Excel, document: new Page(), language: 'ru', template: '{book}', client: async () => client, storage: null, quietMs: 5 });
  await services.grid();
  assert.equal(log.focused, 1);
  const events = [];
  services.check({ book: { name: 'x', extension: 'xlsx' } }, { signal: new AbortController().signal, send() {} });
  services.heal({ tasks: [], offered: [] }, { send: ({ type }) => events.push(type), listen() {} }).catch(() => {});
  const stuck = makeServices({ Office, Excel, document: new Page(), language: 'ru', template: '{book}', client: () => new Promise(() => {}), storage: null, quietMs: 5 });
  stuck.heal({ tasks: [], offered: [] }, { send: ({ type }) => events.push(type), listen() {} });
  await settle(30);
  assert.ok(events.includes('heal.quiet'));
});
