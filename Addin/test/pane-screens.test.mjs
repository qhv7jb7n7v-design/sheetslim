import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { test } from 'node:test';
import { shown } from '../src/pane/screens/dom.js';
import { readTheme } from '../src/pane/screens/host.js';
import { open } from '../src/pane/screens/main.js';
import { Page } from './dom-stub.js';
import { officeStub } from './office-stub.js';
import { full, look, report, treatments } from './panel-reports.js';

const settle = () => new Promise((done) => { setTimeout(done, 0); });

/** The pane over the pretended Excel; `answer` is the report the core gives. */
async function pane({ answer = full(), check, services = {}, name = 'Бюджет отдела.xlsx', extension = 'xlsx', interrupted, ...excel } = {}) {
  const document = new Page();
  const stub = officeStub(excel);
  const { state, send } = open({ ...stub, document }, {
    interrupted, describe: async () => ({ name, extension }),
    services: { check: check ?? (async () => ({ report: answer, size: 1, time: '14:32' })), ...services },
  });
  await settle();
  const root = document.getElementById('pane');
  const buttons = () => root.all((node) => node.tag === 'button');
  return {
    ...stub, document, root, state, send, buttons,
    text: () => root.visibleText,
    title: () => root.all((node) => node.tag === 'h1')[0].textContent,
    button: (text) => buttons().find((node) => node.textContent === text),
    async press(text) {
      const button = this.button(text);
      assert.ok(button, `no button «${text}» on «${this.title()}»`);
      button.click();
      await settle();
    },
    box: (line) => root.all((node) => node.getAttribute('data-line') === line)[0],
    async step2() {
      await this.press('Проверить книгу');
      await this.press('Далее');
    },
  };
}

test('from the beginning to step 2 and back', async () => {
  const it = await pane();
  assert.match(it.text(), /Бюджет отдела\.xlsx/);
  assert.equal(it.document.documentElement.getAttribute('lang'), 'ru');
  await it.press('Проверить книгу');
  assert.equal(it.title(), 'Есть что подлечить');
  assert.match(it.text(), /Шаг 1 из 3: Здоровье/);
  assert.match(it.text(), /Всего имён 1\u00a0284, нужно 31/);
  assert.match(it.text(), /Проверено в 14:32/);
  await it.press('Далее');
  assert.equal(it.title(), 'Что вылечить?');
  assert.equal(it.button('Вылечить').disabled, true);
  it.box('names').click();
  assert.equal(it.button('Вылечить').disabled, false);
  assert.match(it.text(), /Всё отмеченное можно будет вернуть: ⌘Z\./);
  assert.equal(it.button('Сохранить копию…').parent.hidden, true);
  it.box('styles').click();
  assert.match(it.text(), /⌘Z после этого не вернёт ничего/);
  await it.press('Назад');
  await it.press('Далее');
  assert.equal(it.box('names').checked, true);
  assert.equal(it.box('plain').checked, false);
});

test('the focus goes to the title of every new screen and stays put on the same one', async () => {
  const it = await pane();
  assert.equal(it.document.activeElement.tag, 'h1');
  await it.step2();
  assert.equal(it.document.activeElement.textContent, 'Что вылечить?');
  it.box('names').focus();
  it.box('names').click();
  assert.equal(it.document.activeElement, it.box('names'));
});

test('the phases of a check are one screen and are read out once', async () => {
  let tools;
  let finish;
  const it = await pane({ check: (_, given) => { tools = given; return new Promise((done) => { finish = done; }); } });
  await it.press('Проверить книгу');
  const cancel = it.button('Отменить');
  cancel.focus();
  tools.send({ type: 'check.progress', phase: 'reading', done: 5, total: 10 });
  const bar = it.root.all((node) => node.tag === 'progress')[0];
  assert.equal(bar.getAttribute('value'), '35');
  tools.send({ type: 'check.progress', phase: 'looking', done: 0, total: 10 });
  assert.equal(it.title(), 'Смотрим, что в ней лишнего…');
  assert.equal(it.document.getElementById('live').textContent, 'Смотрим, что в ней лишнего…');
  assert.equal(it.document.activeElement, cancel);
  it.document.fire('keydown', { key: 'Escape' });
  assert.equal(tools.signal.aborted, true);
  assert.match(it.text(), /Проверка остановлена\./);
  finish({ report: full() });
  await settle();
  assert.equal(it.title(), 'Проверим здоровье книги');
});

test('another kind of file is not read, and only the Mac hears of the app', async () => {
  for (const [platform, has] of [['Mac', true], ['PC', false]]) {
    let reads = 0;
    const it = await pane({ platform, extension: 'xlsb', check: async () => { reads += 1; } });
    await it.press('Проверить книгу');
    assert.equal(it.title(), 'Такую книгу панель не проверяет');
    assert.equal(it.text().includes('SheetSlim: она читает .xlsb'), has);
    assert.equal(reads, 0);
  }
});

test('errors of the reader and of the core have screens', async () => {
  const cases = [
    [{ name: 'BookReadError', code: 'tooLarge', size: 34_600_000, limit: 20_000_000 }, 'Книга слишком большая для панели', /до 20\u00a0МБ, а Excel передал 34,6\u00a0МБ/],
    [{ name: 'BookReadError', code: 'silent' }, 'Excel не передал книгу'], [{ name: 'BookReadError', code: 'excel' }, 'Excel не передал книгу'],
    [{ name: 'BookReadError', code: 'unavailable' }, 'Эта версия Excel не подходит'],
    [{ name: 'CoreError', code: 'load' }, 'Не удалось загрузить проверку'], [{ name: 'CoreError', code: 'outOfMemory' }, 'Книга слишком большая для панели'],
    ...['silent', 'crashed', 'badAnswer'].map((code) => [{ name: 'CoreError', code }, 'Не удалось проверить книгу']),
    [{ name: 'BookReadError', code: 'stopped' }, 'Проверим здоровье книги'], [new TypeError('x'), 'Не удалось проверить книгу'], [undefined, 'Не удалось проверить книгу'],
  ];
  for (const [error, title, words = /./] of cases) {
    const it = await pane({ check: () => Promise.reject(error) });
    await it.press('Проверить книгу');
    assert.equal(it.title(), title);
    assert.match(it.text(), words);
  }
});

test('what the workbook says is text, cut to a bearable length, but Excel is asked by the full name', async () => {
  const sheet = `<img src=x onerror=alert(1)>\u202e${'я'.repeat(5000)}`;
  const shownPlaces = [];
  const it = await pane({
    answer: look('ru', { problems: [{ title: '<b>x</b>'.repeat(9000), why: 'w'.repeat(1e6), places: [{ text: 't', sheet, address: 'A1' }], morePlaces: 7 }] }),
    services: { show: async ({ place }) => { shownPlaces.push(place.sheet); return 'gone'; } },
  });
  await it.press('Проверить книгу');
  assert.ok(it.text().includes('<img src=x onerror=alert(1)>�я'));
  assert.ok(!it.text().includes('\u202e'));
  assert.ok(it.text().length < 6000);
  assert.match(it.text(), /Ещё мест: 7/);
  await it.press('Показать в книге');
  assert.deepEqual(shownPlaces, [sheet]);
  assert.match(it.text(), /в книге уже нет/);
  assert.equal(shown('a\nb\u0000c'), 'a b\ufffdc');
  for (const sign of ['\u200b', '\u200c', '\u200d', '\u2060', '\u00ad', '\u034f', '\u115f', '\u180e', '\u3164', '\ufe0f', '\u{e0041}', '\u202e', '\ufeff', '\u2028']) {
    assert.equal(shown(`Ставка${sign}1`), 'Ставка\ufffd1', sign.codePointAt(0).toString(16));
  }
  for (const text of ['👩‍💻', '👍🏽‍🎓', '🏳️‍🌈', '☎️', '1️⃣', 'می‌خواهم', 'क्‍ष']) assert.equal(shown(text), text, 'a part of the writing');
  assert.equal(shown('😀'.repeat(400), 3), '😀😀😀…');
});

test('the conclusions without step 2 have no steps and no «Next»', async () => {
  const cases = [
    [report(), 'Книга здорова'], [look(), 'Лечить нечего, но есть что посмотреть'],
    [report({ health: { kind: 'onlyApp' }, onlyApp: ['Сжать'] }), 'Здесь лечить нечего'],
    [report({ health: { kind: 'attention' }, unchecked: ['имена', 'макросы'] }), 'Проверено не всё'],
    [full('ru', { health: { kind: 'refused', title: 'Книга защищена', text: 'Её закрыли.' } }), 'Книга защищена'],
    [report({ health: { kind: 'attention' }, opening: 'otherReasons' }), 'В следующий раз Excel может не открыть эту книгу'],
  ];
  for (const [answer, title] of cases) {
    const it = await pane({ answer });
    await it.press('Проверить книгу');
    assert.equal(it.title(), title);
    assert.deepEqual([it.button('Далее'), /Шаг \d/.test(it.text())], [undefined, false]);
    assert.ok(it.button('Проверить заново'));
    assert.equal(/здорова/.test(it.text()), title === 'Книга здорова');
    assert.equal(it.text().includes('Не удалось проверить: имена, макросы.'), answer.unchecked.length > 0);
  }
});

test('warnings above the ticks, each on its own', async () => {
  const signed = 'Книга подписана.';
  const styles = 'Макрос остановится.';
  const it = await pane({
    extension: 'xlsm', facts: { autoSave: true, isShared: true },
    answer: full('ru', { protectedSheets: ['Итоги'], treatments: treatments().map((item) => ({ ...item, warnings: item.id === 'STYLE-003' ? [signed, styles] : [signed] })) }),
  });
  await it.step2();
  const warnings = it.root.all((node) => node.getAttribute('class') === 'warn').map((node) => node.textContent);
  assert.equal(warnings.length, 5);
  assert.match(warnings[0], /^Книгу сейчас правит кто-то ещё/);
  assert.match(warnings[1], /^Включено автосохранение.*Лучше лечить, когда с книгой никто не работает\.$/);
  assert.equal(warnings[2], signed);
  assert.equal(warnings[3], styles, 'the page adds nothing of macros');
  assert.match(warnings[4], /^Лист «Итоги» закрыт/);
  assert.equal(it.button('Вылечить'), undefined, 'the copy comes first');
  assert.ok(!it.text().includes('Файл на диске останется прежним'));
  const two = await pane({ answer: full('ru', { protectedSheets: ['А', 'Б'] }) });
  await two.step2();
  assert.match(two.text(), /Листов, закрытых от изменений: 2\./);
});

test('before Excel 1.20 no screen promises undo', async () => {
  for (const platform of ['Mac', 'PC']) {
    const it = await pane({ platform, api: { ExcelApi: '1.14', CompressedFile: '1.1' } });
    const seen = [];
    await it.press('Проверить книгу');
    seen.push(it.text());
    await it.press('Далее');
    for (const line of ['names', 'plain', 'rows', 'styles']) {
      it.box(line).click();
      seen.push(it.text());
      assert.equal(it.buttons().filter((node) => node.textContent === 'Сохранить копию…' && !node.parent.hidden).length, 1);
    }
    assert.ok(!/⌘Z|Ctrl\+Z/.test(seen.join()));
    assert.match(seen.at(-1), /Вернуть можно будет только копией/);
  }
  const old = await pane({ api: { ExcelApi: '1.13', CompressedFile: '1.1' } });
  await old.step2();
  assert.equal(old.title(), 'Для лечения нужен более новый Excel');
  const ancient = await pane({ api: {} });
  assert.equal(ancient.title(), 'Эта версия Excel не подходит');
});

test('an old Excel for Windows says before the check what it costs', async () => {
  const says = async (platform, version) => (await pane({ platform, api: { ExcelApi: version, CompressedFile: '1.1' } })).text().includes('после проверки Ctrl+Z их уже не отменит');
  assert.deepEqual([await says('PC', '1.14'), await says('PC', '1.20'), await says('Mac', '1.14')], [true, false, false]);
  assert.equal((await pane({ api: { ExcelApi: '1.8', CompressedFile: '1.1' } })).title(), 'Эта версия Excel не подходит', 'no mark "not saved yet" there');
});

test('Windows has its own keys and is told that the app is for the Mac', async () => {
  const it = await pane({ platform: 'PC', language: 'en-US', answer: full('en') });
  await it.press('Check the Workbook');
  assert.match(it.text(), /so far it exists only for Mac/);
  await it.press('Next');
  it.box('rows').click();
  assert.match(it.text(), /can be undone: Ctrl\+Z\./);
  assert.ok(!/⌘|[А-Яа-яЁё]/.test(it.text()));
});

test('the gate: read-only, and Excel that does not answer', async () => {
  const it = await pane({ facts: { readOnly: true } });
  await it.step2();
  assert.equal(it.title(), 'Книга открыта только для чтения');
  assert.ok(it.button('Проверить заново'));
  await it.press('Назад');
  it.book.facts.readOnly = false;
  it.failAt.sync = 1;
  await it.press('Далее');
  assert.match(it.text(), /Excel занят\. Закончите ввод в ячейке/);
  await it.press('Далее');
  assert.equal(it.title(), 'Что вылечить?');
});

test('the page of the app opens, or its address is shown', async () => {
  const it = await pane({ answer: report({ health: { kind: 'onlyApp' }, onlyApp: ['Сжать'] }) });
  await it.press('Проверить книгу');
  await it.press('Страница SheetSlim');
  assert.deepEqual(it.log.opened, ['https://github.com/qhv7jb7n7v-design/sheetslim/releases']);
  it.log.browserFails = true;
  await it.press('Страница SheetSlim');
  assert.match(it.text(), /Браузер не открылся\. Адрес страницы: github\.com/);
});

test('the beginning: never saved, interrupted, without services', async () => {
  const it = await pane({ url: '', name: 'Книга1', extension: null, interrupted: true });
  assert.match(it.text(), /Книга1/);
  assert.match(it.text(), /Книга ещё не сохранена/);
  assert.match(it.text(), /В прошлый раз панель закрыли/);
  await it.press('Больше не напоминать');
  assert.ok(!/В прошлый раз панель закрыли/.test(it.text()) && it.button('Больше не напоминать').hidden);
  const document = new Page();
  const bare = open({ ...officeStub(), document });
  await settle();
  bare.send({ type: 'check' });
  await settle();
  assert.equal(document.getElementById('pane').all((node) => node.tag === 'h1')[0].textContent, 'Не удалось загрузить проверку');
});

test('the theme of Office, or that of the system', () => {
  const theme = (officeTheme) => readTheme({ context: { officeTheme } });
  assert.deepEqual([theme({ isDarkTheme: true }), theme({ isDarkTheme: false }), theme({ bodyBackgroundColor: '#1e1e21' }), theme({ bodyBackgroundColor: '#FFFFFF' })],
    ['dark', 'light', 'dark', 'light']);
  assert.deepEqual([theme(undefined), theme({}), theme({ bodyBackgroundColor: 'red' })], [null, null, null]);
});

test('the page has nothing its policy refuses', () => {
  const folder = new URL('../src/pane/', import.meta.url);
  const html = readFileSync(new URL('index.html', folder), 'utf8');
  assert.ok(!/<style|\sstyle=|\son\w+=|javascript:/i.test(html));
  assert.ok([...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/g)].every(([, attributes, body]) => /src=/.test(attributes) && body === ''));
  assert.match(html, /default-src 'none'/);
  assert.ok(!/unsafe-inline|'unsafe-eval'/.test(html));
  for (const file of ['state.js', ...readdirSync(new URL('screens/', folder)).map((name) => `screens/${name}`)]) {
    const source = readFileSync(new URL(file, folder), 'utf8');
    assert.ok(!/innerHTML|outerHTML|insertAdjacentHTML|document\.write|\.style\b|\beval\(|new Function/.test(source), file);
  }
});
