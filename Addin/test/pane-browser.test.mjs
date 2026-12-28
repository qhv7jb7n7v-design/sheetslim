// The pane in a real browser engine at 320 points, under its own policy. Runs only when a Chromium is at hand:
//   SHEETSLIM_CHROMIUM=/path/to/chrome-headless-shell [SHEETSLIM_SHOTS=folder] node --test Addin/test/pane-browser.test.mjs
// SHEETSLIM_PANE=<folder made by Addin/build.mjs>: the built panel instead of the sources, and its core on a real workbook.
// Nothing leaves the machine: the page comes from 127.0.0.1, and `office.js` is replaced by the stub.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { extname, join, normalize, resolve } from 'node:path';
import { after, before, test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { PANELS, checkReport, panelReport } from './panel-fixtures.js';

const chromium = process.env.SHEETSLIM_CHROMIUM;
const shots = process.env.SHEETSLIM_SHOTS;
const options = { skip: chromium ? false : 'SHEETSLIM_CHROMIUM is not set', timeout: 180_000 };
const built = process.env.SHEETSLIM_PANE;
const PANE = built ? resolve(built) : fileURLToPath(new URL('../src/pane/', import.meta.url));
const MAIN = `/${/src="([^"]*screens\/main\.js)"/.exec(readFileSync(join(PANE, 'index.html'), 'utf8'))[1]}`;
const HERE = fileURLToPath(new URL('./', import.meta.url));
const TYPES = { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript' };
const OFFICE = `globalThis.stubs = (() => { ${readFileSync(join(HERE, 'office-stub.js'), 'utf8').replace('export function', 'function')}; return { officeStub }; })();`;

let office = OFFICE;
let server;
let browser;
let profile;
let origin;
let send;
const problems = [];

async function connect(url) {
  const socket = new WebSocket(url);
  await new Promise((done, failed) => { socket.onopen = done; socket.onerror = failed; });
  const waiting = new Map();
  const heard = new Map();
  let last = 0;
  socket.onmessage = ({ data }) => {
    const message = JSON.parse(data);
    if (message.id) {
      const { done, failed } = waiting.get(message.id);
      waiting.delete(message.id);
      if (message.error) failed(new Error(message.error.message));
      else done(message.result);
    } else heard.get(message.method)?.(message.params);
  };
  return {
    heard,
    call: (method, params = {}) => new Promise((done, failed) => {
      last += 1;
      waiting.set(last, { done, failed });
      socket.send(JSON.stringify({ id: last, method, params }));
    }),
  };
}

before(async () => {
  if (!chromium) return;
  server = createServer((request, response) => {
    const path = normalize(new URL(request.url, 'http://x').pathname);
    const file = path.startsWith('/test/') ? join(HERE, path.slice(6)) : join(PANE, path);
    try {
      response.writeHead(200, { 'Content-Type': `${TYPES[extname(file)] ?? 'text/plain'}; charset=utf-8` }).end(readFileSync(file));
    } catch { response.writeHead(404).end(); }
  });
  await new Promise((done) => { server.listen(0, '127.0.0.1', done); });
  origin = `http://127.0.0.1:${server.address().port}`;
  profile = mkdtempSync(join(tmpdir(), 'sheetslim-pane-'));
  browser = spawn(chromium, ['--remote-debugging-port=0', `--user-data-dir=${profile}`, '--hide-scrollbars', '--disable-gpu', '--no-first-run', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
  const port = await new Promise((done, failed) => {
    let text = '';
    browser.stderr.on('data', (data) => {
      text += data;
      const found = /ws:\/\/127\.0\.0\.1:(\d+)/.exec(text);
      if (found) done(found[1]);
    });
    browser.on('exit', () => failed(new Error(text)));
  });
  const [target] = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).filter(({ type }) => type === 'page');
  const { call, heard } = await connect(target.webSocketDebuggerUrl);
  send = call;
  heard.set('Fetch.requestPaused', ({ requestId }) => call('Fetch.fulfillRequest', {
    requestId, responseCode: 200, responseHeaders: [{ name: 'Content-Type', value: 'text/javascript' }], body: Buffer.from(office).toString('base64'),
  }));
  heard.set('Log.entryAdded', ({ entry }) => { if (!/favicon/.test(entry.url ?? '')) problems.push(entry.text); });
  heard.set('Runtime.exceptionThrown', ({ exceptionDetails }) => problems.push(exceptionDetails.exception?.description ?? exceptionDetails.text));
  for (const domain of ['Page', 'Runtime', 'Log']) await call(`${domain}.enable`);
  await call('Fetch.enable', { patterns: [{ urlPattern: '*/office.js' }] });
});

after(async () => {
  if (!chromium) return;
  const gone = new Promise((done) => { browser.on('exit', done); });
  browser.kill();
  await gone;
  server.close();
  server.closeAllConnections();
  rmSync(profile, { recursive: true, force: true, maxRetries: 5 });
});

async function run(expression) {
  const { result, exceptionDetails } = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
  if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
  return result.value;
}

/** Opens the page with a workbook. `setup` is the body of a function that has `reports` and gives what `open` takes. */
async function load({ stub = {}, setup, scheme = 'light', width = 320, height = 640 }) {
  await send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 2, mobile: false });
  await send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: scheme }] });
  await send('Page.navigate', { url: 'about:blank' });
  await send('Page.navigate', { url: `${origin}/index.html` });
  for (let i = 0; i < 100 && !(await run('Boolean(globalThis.stubs && document.readyState === "complete" && document.getElementById("pane"))')); i += 1) {
    await new Promise((done) => { setTimeout(done, 20); });
  }
  await run(`(async () => {
    const [{ open }, reports] = await Promise.all([import('${MAIN}'), import('/test/panel-reports.js')]);
    globalThis.excel = stubs.officeStub(${JSON.stringify(stub)});
    const more = await (async () => { ${setup} })();
    globalThis.pane = open({ ...excel, document }, more);
    await new Promise((done) => setTimeout(done, 20));
  })()`);
}

const press = (text) => run(`(async () => {
  const button = [...document.querySelectorAll('button')].find((node) => node.textContent === ${JSON.stringify(text)});
  if (!button) throw new Error('no button: ' + ${JSON.stringify(text)} + ' on ' + document.querySelector('h1').textContent);
  button.click();
  await new Promise((done) => setTimeout(done, 20));
})()`);

/** What is wrong with the screen: too wide, too small, too pale, not a word. All lines are opened first. */
const inspect = () => run(`(() => {
  document.querySelectorAll('details').forEach((node) => { node.open = true; });
  const found = [];
  const page = document.documentElement;
  if (page.scrollWidth > innerWidth) found.push('the page scrolls: ' + page.scrollWidth);
  const light = (colour) => {
    const [r, g, b] = colour.match(/[\\d.]+/g).slice(0, 3).map((part) => { const x = part / 255; return x <= 0.03928 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4; });
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
  };
  const behind = (node) => { for (let at = node; at; at = at.parentElement) { const c = getComputedStyle(at).backgroundColor; if (c !== 'rgba(0, 0, 0, 0)') return c; } return 'rgb(255, 255, 255)'; };
  for (const node of document.querySelectorAll('#pane *')) {
    const box = node.getBoundingClientRect();
    if (box.width === 0 || node.closest('.sr')) continue;
    if (box.right > innerWidth + 0.5 || box.left < -0.5) found.push('outside: ' + node.tagName + ' ' + node.textContent.slice(0, 30));
    if (![...node.childNodes].some((child) => child.nodeType === 3 && child.data.trim())) continue;
    const style = getComputedStyle(node);
    if (parseFloat(style.fontSize) < 13) found.push('small: ' + node.textContent.slice(0, 30));
    const [a, b] = [light(style.color), light(behind(node))];
    const contrast = (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
    if (contrast < 4.5) found.push('pale ' + contrast.toFixed(2) + ': ' + node.textContent.slice(0, 30));
  }
  if (document.querySelectorAll('.btn.primary').length > 1) found.push('two main buttons');
  if (document.querySelectorAll('h1').length !== 1) found.push('not one title');
  if (document.activeElement.tagName !== 'H1') found.push('the focus is on ' + document.activeElement.tagName);
  if (/undefined|null|NaN|\\{\\w+\\}/.test(document.body.innerText)) found.push('a hole in a text');
  return found;
})()`);

async function shoot(name) {
  if (!shots) return;
  mkdirSync(shots, { recursive: true });
  const height = await run('document.documentElement.scrollHeight');
  await send('Emulation.setDeviceMetricsOverride', { width: 320, height: Math.max(560, height), deviceScaleFactor: 2, mobile: false });
  const { data } = await send('Page.captureScreenshot', { format: 'png' });
  writeFileSync(join(shots, `${name}.png`), Buffer.from(data, 'base64'));
}

const WORDS = {
  ru: { check: 'Проверить книгу', next: 'Далее', book: 'Бюджет отдела.xlsx' },
  en: { check: 'Check the Workbook', next: 'Next', book: 'Team budget.xlsx' },
};
const checkedAs = (report, more = '') => `return { describe: async () => ({ name: BOOK, extension: 'xlsx' }), services: { check: async () => ({ report: ${report}, size: 1, time: '14:32' }) } ${more} };`;
const failedAs = (error, extension = 'xlsx') => `return { describe: async () => ({ name: BOOK, extension: '${extension}' }), services: { check: async () => { throw ${error}; } } };`;
/** What the core itself has written, in both languages. */
const CORE = JSON.stringify(Object.fromEntries(['ru', 'en'].map((language) => [language, {
  ...Object.fromEntries(Object.keys(PANELS).map((name) => [name, panelReport(name, language)])), check: checkReport(language),
}])));
const TICKED = "document.querySelectorAll('input').forEach((box) => box.click()); document.querySelector('h1').focus()";
const LONG = "reports.look(LANG, { problems: [{ title: 'Я'.repeat(400), why: 'https://example.com/' + 'x'.repeat(900), places: [{ text: 't', sheet: 'Очень_длинное_имя_листа_без_пробелов'.repeat(9), address: 'XFD1048576:XFD1048576' }], morePlaces: 0 }] })";

/** The clean-up of everything; `heal` is the body of the service, `BACK` the ways Excel leaves open. */
const healAs = (heal) => `return { describe: async () => ({ name: BOOK, extension: 'xlsx' }), services: { check: async () => ({ report: reports.full(LANG), size: 20000000, time: '14:32' }), copy: async () => {}, grid: async () => {}, heal: (job, { send, listen }) => { ${heal} } } };`;
const endedAs = (more = '{}') => healAs(`return Promise.resolve({ result: reports.healed(LANG, ${more}), time: '14:40', hasCopy: true });`);
const askedAs = (kind, reason, byHand) => healAs(`listen(() => {}); send({ type: 'heal.copy', hasChanged: ${kind === 'changed'}, advice: { text: 'panel.copy.${reason}', byHand: 'panel.copy.${byHand}' } }); return new Promise(() => {});`);
const stageAs = (steps) => healAs(`listen(() => {}); ${steps.map((step) => `send({ type: 'heal.stage', done: 0, total: 0, canStop: true, ...${step} });`).join(' ')} return new Promise(() => {});`);
const HEAL = "(async () => { document.querySelectorAll('input').forEach((box) => box.click()); document.querySelector('.primary').click(); await new Promise((done) => setTimeout(done, 20)); })()";
const HEAL_THEN = (selector) => `(async () => { await ${HEAL}; document.querySelector('${selector}').click(); await new Promise((done) => setTimeout(done, 20)); document.querySelector('h1').focus(); })()`;
const DIFFERENT = "check: { result: 'different', differences: [reports.difference(LANG)] }";
const LIVE = 'gate: { autoSave: true, isShared: true, isDirty: false, wasSaved: true }';
const KEPT = "{ names: [{ name: 'a', isHidden: false }], styles: ['b', 'c'], rows: [] }";
const BEFORE_STYLES = `canUndo: true, areStylesTouched: false, check: { result: 'partlyDone', removed: { names: 1253, styles: 0, rows: 18400 }, notRemoved: { names: [], styles: ['b', 'c'], rows: [] } }`;
const OLD = { api: { ExcelApi: '1.14', CompressedFile: '1.1' } };

/** name: [setup, how far to go, the stub, a script at the end] */
const SCREENS = {
  start: [checkedAs('null'), 0],
  unsaved: ["return { describe: async () => ({ name: LANG === 'ru' ? 'Книга1' : 'Book1', extension: null }), interrupted: true };", 0, { url: '' }],
  progress: ["return { describe: async () => ({ name: BOOK, extension: 'xlsx' }), services: { check: (job, { send }) => { send({ type: 'check.progress', phase: 'looking', done: 3, total: 10 }); return new Promise(() => {}); } } };", 1],
  health: [checkedAs('reports.full(LANG)'), 1],
  good: [checkedAs('reports.report()'), 1],
  look: [checkedAs('reports.look(LANG)'), 1],
  program: [checkedAs("reports.report({ health: { kind: 'onlyApp' }, onlyApp: reports.full(LANG).onlyApp })"), 1],
  refused: [checkedAs("reports.look(LANG, { health: { kind: 'refused', title: LANG === 'ru' ? 'Книга защищена' : 'The workbook is protected', text: LANG === 'ru' ? 'Её закрыли от изменений.' : 'It is closed to changes.' } })"), 1],
  opening: [checkedAs("reports.full(LANG, { opening: 'namesToBlame', treatments: reports.treatments().slice(0, 1), links: [] })"), 1],
  partial: [checkedAs("reports.full(LANG, { unchecked: [LANG === 'ru' ? 'стили ячеек' : 'cell styles'] })"), 1],
  long: [checkedAs(LONG), 1],
  choose: [checkedAs('reports.full(LANG)'), 2],
  chooseTicked: [checkedAs("reports.full(LANG, { protectedSheets: [LANG === 'ru' ? 'Итоги' : 'Totals'] })"), 2, {}, TICKED],
  chooseAutosave: [checkedAs('reports.full(LANG)'), 2, { facts: { autoSave: true } }],
  chooseOld: [checkedAs('reports.full(LANG)'), 2, { api: { ExcelApi: '1.14', CompressedFile: '1.1' } }, TICKED],
  readOnly: [checkedAs('reports.full(LANG)'), 2, { facts: { readOnly: true } }],
  oldHeal: [checkedAs('reports.full(LANG)'), 2, { api: { ExcelApi: '1.13', CompressedFile: '1.1' } }],
  coreHealth: [checkedAs('CORE.four'), 1],
  coreLook: [checkedAs('{ ...CORE.look, links: CORE.four.links, moreLinks: 12 }'), 1],
  coreChoose: [checkedAs('CORE.four'), 2, {}, TICKED],
  coreTogether: [checkedAs('CORE.together'), 2],
  coreTogetherTicked: [checkedAs('CORE.together'), 2, {}, TICKED],
  coreLinked: [checkedAs("{ ...CORE.together, treatments: CORE.together.treatments.slice(0, 1) }"), 2],
  coreMacros: [checkedAs('CORE.macros').replace("extension: 'xlsx'", "extension: 'xlsm'"), 2],
  copyFirst: [askedAs('first', 'text', 'byHandText'), 2, {}, HEAL],
  copyLive: [askedAs('first', 'textLive', 'byHandLive'), 2, {}, HEAL],
  copyAsked: [askedAs('first', 'text', 'byHandText'), 2, {}, HEAL_THEN('.primary')],
  copyChanged: [askedAs('changed', 'text', 'byHandText'), 2, {}, HEAL],
  preparing: [stageAs([]), 2, { facts: { isDirty: true } }, HEAL],
  healing: [stageAs(["{ stage: 'names', done: 500, total: 1253 }"]), 2, {}, HEAL],
  healingStopping: [stageAs(["{ stage: 'rows', done: 1, total: 4 }"]), 2, {}, HEAL_THEN('.btn')],
  healingQuiet: [`${stageAs(["{ stage: 'styles', done: 2600, total: 5162, canStop: false }"]).replace('return new Promise', "send({ type: 'heal.quiet' }); return new Promise")}`, 2, {}, HEAL],
  resultAll: [endedAs(), 2, {}, HEAL],
  resultUndo: [endedAs("{ canUndo: true, areStylesTouched: false, check: { removed: { names: 1253, styles: 0, rows: 18400 } } }"), 2, {}, HEAL],
  resultLive: [endedAs(`{ ${LIVE} }`), 2, {}, HEAL],
  resultOld: [endedAs(), 2, OLD, HEAL],
  resultNew: [endedAs('{ gate: { autoSave: false, isShared: false, isDirty: true, wasSaved: false } }'), 2, {}, HEAL],
  resultSaved: [endedAs('{ gate: { autoSave: false, isShared: false, isDirty: false, wasSaved: true, isFileCleaned: true } }'), 2, {}, HEAL],
  resultLeft: [endedAs(`{ outcome: 'partly', detail: 'refused', check: { result: 'partlyDone', notRemoved: ${KEPT} } }`), 2, {}, HEAL],
  resultEdited: [endedAs(`{ outcome: 'different', detail: 'late', isEdited: true, ${DIFFERENT} }`), 2, {}, HEAL],
  resultHalf: [endedAs(`{ outcome: 'partly', detail: 'error', check: { result: 'partlyDone', notRemoved: ${KEPT} } }`), 2, {}, HEAL],
  opened: [checkedAs("reports.look(LANG, { opening: 'otherReasons' })"), 1],
  risk: [endedAs(`{ report: { ...reports.look(LANG), opening: 'otherReasons' } }`), 2, {}, HEAL],
  riskStopped: [endedAs(`{ outcome: 'stopped', detail: 'person', ${BEFORE_STYLES}, report: { ...reports.look(LANG), opening: 'otherReasons' } }`), 2, {}, HEAL],
  riskLive: [endedAs(`{ ${LIVE}, report: { ...reports.look(LANG), opening: 'otherReasons' } }`), 2, {}, HEAL],
  riskNew: [endedAs(`{ gate: { autoSave: false, isShared: false, isDirty: true, wasSaved: false }, report: { ...reports.look(LANG), opening: 'otherReasons' } }`), 2, {}, HEAL],
  riskUnchecked: [endedAs("{ outcome: 'unchecked', check: null }").replaceAll('reports.full(LANG)', "reports.full(LANG, { opening: 'otherReasons' })"), 2, {}, HEAL],
  resultLinks: [endedAs('{ check: { linksGone: 1 } }'), 2, {}, HEAL],
  resultUnsure: [endedAs(`{ outcome: 'stopped', detail: 'unsure', ${BEFORE_STYLES} }`), 2, {}, HEAL],
  resultCore: [endedAs(`{ outcome: 'partly', detail: 'refused', canUndo: true, areStylesTouched: false, check: CORE.check, report: { ...CORE.four, treatments: CORE.four.treatments.slice(3) } }`).replaceAll('reports.full(LANG)', 'CORE.four'), 2, {}, HEAL],
  resultStopped: [endedAs(`{ outcome: 'stopped', detail: 'person', ${BEFORE_STYLES} }`), 2, {}, HEAL],
  resultTurnedLive: [endedAs(`{ outcome: 'stopped', detail: 'live', ${LIVE}, ${BEFORE_STYLES} }`), 2, {}, HEAL],
  resultNothing: [endedAs(`{ outcome: 'partly', detail: 'refused', areStylesTouched: false, check: { result: 'partlyDone', removed: { names: 0, styles: 0, rows: 0 }, notRemoved: ${KEPT} } }`), 2, {}, HEAL],
  resultUnchecked: [endedAs(`{ outcome: 'unchecked', check: null, kept: ${KEPT}, unknown: { names: [], styles: [], rows: [{ sheet: 'A', first: 1, last: 9 }] } }`), 2, {}, HEAL],
  resultEarly: [endedAs(`{ outcome: 'different', detail: 'early', canUndo: true, areStylesTouched: false, ${DIFFERENT} }`), 2, {}, HEAL],
  resultLate: [endedAs(`{ outcome: 'different', detail: 'late', ${DIFFERENT} }`), 2, {}, HEAL],
  resultLateEdits: [endedAs(`{ outcome: 'different', detail: 'early', hasOtherEdits: true, areStylesTouched: false, ${DIFFERENT} }`), 2, {}, HEAL],
  resultLateLive: [endedAs(`{ outcome: 'different', detail: 'late', ${LIVE}, ${DIFFERENT} }`), 2, {}, HEAL],
  undone: [endedAs(`{ outcome: 'different', detail: 'early', canUndo: true, areStylesTouched: false, ${DIFFERENT} }`).replace('grid:', 'undone: async () => ({ check: reports.compared() }), grid:'), 2, {}, HEAL_THEN('.primary')],
  stopBusy: [endedAs("{ outcome: 'refused', reason: 'busy', check: null, areStylesTouched: false, removed: { names: 0, styles: 0, rows: 0 } }"), 2, {}, HEAL],
  stopMemory: [endedAs("{ outcome: 'refused', reason: 'failed', error: { code: 'outOfMemory' }, check: null, areStylesTouched: false, removed: { names: 0, styles: 0, rows: 0 } }"), 2, {}, HEAL],
  stopFailed: [endedAs("{ outcome: 'refused', reason: 'failed', check: null, areStylesTouched: false, removed: { names: 0, styles: 0, rows: 0 } }"), 2, {}, HEAL],
  unsure: [checkedAs("reports.report({ health: { kind: 'attention' }, unchecked: [LANG === 'ru' ? 'стили ячеек' : 'cell styles'] })"), 1],
  noMemoryShort: [failedAs("{ name: 'CoreError', code: 'outOfMemory' }"), 1],
  noFormat: [failedAs('0', 'xlsb'), 1],
  noNetwork: [failedAs("{ name: 'CoreError', code: 'load' }"), 1],
  noBusy: [failedAs("{ name: 'BookReadError', code: 'excel' }"), 1],
  noMemory: [failedAs("{ name: 'BookReadError', code: 'tooLarge', size: 34600000, limit: 20000000 }"), 1],
  noUnread: [failedAs("{ name: 'CoreError', code: 'badAnswer' }"), 1],
  noOld: [checkedAs('null'), 0, { api: {} }],
};

for (const language of ['ru', 'en']) {
  for (const theme of ['light', 'dark']) {
    for (const platform of ['Mac', 'PC']) {
      test(`every screen: ${language}, ${theme}, ${platform}`, options, async () => {
        const words = WORDS[language];
        for (const [name, [setup, steps, stub = {}, script]] of Object.entries(SCREENS)) {
          problems.length = 0;
          await load({
            stub: { platform, language: language === 'ru' ? 'ru-RU' : 'en-US', theme: { isDarkTheme: theme === 'dark' }, ...stub },
            // The system says the opposite: Office decides.
            scheme: theme === 'dark' ? 'light' : 'dark',
            setup: `const LANG = '${language}', BOOK = '${words.book}', CORE = ${JSON.stringify(JSON.parse(CORE)[language])}; ${setup}`,
          });
          if (steps > 0) await press(words.check);
          if (steps > 1) await press(words.next);
          if (script) await run(script);
          if (name !== 'unsaved') await shoot(`${name}-${language}-${theme}-${platform}`);
          assert.deepEqual([...(await inspect()), ...problems], [], name);
          await shoot(`${name}-${language}-${theme}-${platform}${name === 'unsaved' ? '' : '-open'}`);
        }
      });
    }
  }
}

test('without a theme of Office the system decides', options, async () => {
  for (const [scheme, colour] of [['dark', 'rgb(30, 30, 33)'], ['light', 'rgb(255, 255, 255)']]) {
    await load({ scheme, setup: 'return {};' });
    assert.equal(await run('getComputedStyle(document.body).backgroundColor'), colour);
  }
});

test('the policy is on, and a breach of it is seen here', options, async () => {
  await load({ setup: 'return {};' });
  problems.length = 0;
  assert.equal(await run(`(async () => {
    document.body.setAttribute('style', 'color: red');
    const script = document.createElement('script');
    script.textContent = 'globalThis.slipped = true';
    document.body.append(script);
    const answer = await fetch('http://127.0.0.1:9/').then(() => 'sent', () => 'refused');
    return [answer, String(globalThis.slipped), getComputedStyle(document.body).color].join();
  })()`), 'refused,undefined,rgb(29, 29, 31)');
  assert.equal(problems.filter((text) => /Content Security Policy/.test(text)).length >= 3, true, problems.join('\n'));
  problems.length = 0;
});

test('the whole way with the keyboard', options, async () => {
  await load({ setup: `const LANG = 'ru', BOOK = 'x.xlsx'; ${checkedAs('reports.full(LANG)')}` });
  const key = async (name, code, text) => {
    await send('Input.dispatchKeyEvent', { type: 'keyDown', key: name, code: name === ' ' ? 'Space' : name, windowsVirtualKeyCode: code, text });
    await send('Input.dispatchKeyEvent', { type: 'keyUp', key: name, code: name === ' ' ? 'Space' : name, windowsVirtualKeyCode: code });
    await new Promise((done) => { setTimeout(done, 30); });
  };
  const tab = () => key('Tab', 9);
  const space = () => key(' ', 32, ' ');
  const focus = () => run('document.activeElement.textContent || document.activeElement.dataset.line');
  /** Tab until the focus is there; a trap or a control nobody can reach ends the test. */
  const reach = async (text) => {
    for (let i = 0; i < 40; i += 1) {
      await tab();
      if ((await focus()).startsWith(text)) return;
    }
    throw new Error(`the keyboard does not reach «${text}»`);
  };
  await reach('Проверить книгу');
  await space();
  assert.equal(await focus(), 'Есть что подлечить');
  await reach('1\u00a0253Имена');
  await space();
  assert.equal(await run("document.activeElement.parentElement.open"), true);
  await reach('Далее');
  await space();
  assert.equal(await focus(), 'Что вылечить?');
  await reach('names');
  await key('Enter', 13, '\r');
  assert.equal(await run('pane.state().ticks.names'), false, 'Enter ticks nothing');
  await space();
  assert.equal(await run('pane.state().ticks.names'), true);
  assert.equal(await run('pane.state().job'), null);
  assert.equal(await focus(), 'names');
  await reach('Вылечить');
});

test('the clean-up and its result with the keyboard', options, async () => {
  await load({ setup: `const LANG = 'ru', BOOK = 'x.xlsx'; ${healAs(`
    globalThis.heard = [];
    send({ type: 'heal.copy', hasChanged: false, advice: { text: 'panel.copy.text', byHand: 'panel.copy.byHandText' } });
    return new Promise((done) => listen((word) => {
      heard.push(word.value ?? word.kind);
      if (word.kind === 'answer') send({ type: 'heal.stage', stage: 'names', done: 1, total: 9, canStop: true });
      if (word.kind === 'stop') setTimeout(() => done({ result: reports.healed(LANG, { outcome: 'stopped', detail: 'person', ${BEFORE_STYLES} }), hasCopy: true }), 100);
    }));`)}` });
  const key = async (name, code, text) => {
    for (const type of ['keyDown', 'keyUp']) {
      await send('Input.dispatchKeyEvent', { type, key: name, code: name === ' ' ? 'Space' : name, windowsVirtualKeyCode: code, ...(type === 'keyDown' ? { text } : {}) });
    }
    await new Promise((done) => { setTimeout(done, 30); });
  };
  const focus = () => run('document.activeElement.textContent || document.activeElement.dataset.line');
  const take = async (text) => {
    for (let i = 0; i < 40 && !(await focus()).startsWith(text); i += 1) await key('Tab', 9);
    assert.ok((await focus()).startsWith(text), `the keyboard does not reach «${text}»`);
    await key(' ', 32, ' ');
  };
  for (const text of ['Проверить книгу', 'Далее', 'names', 'styles', 'Вылечить']) await take(text);
  assert.equal(await focus(), 'Сначала сохраните копию');
  await take('Сохранить копию…');
  assert.equal(await focus(), 'Копия на месте?');
  await take('Да, вылечить');
  assert.equal(await focus(), 'Лечим книгу…');
  await key('Escape', 27);
  await take('Остановить');
  assert.equal(await focus(), 'Остановить', 'the focus is not lost');
  await new Promise((done) => { setTimeout(done, 150); });
  assert.equal(await focus(), 'Лечение остановлено');
  assert.deepEqual(await run('heard'), ['offer', 'copied', 'stop']);
  await take('Перейти к таблице');
  assert.match(await run('document.body.innerText'), /Теперь нажмите ⌘Z\./);
  await take('Сохранить прежнюю книгу…');
  await take('Проверить заново');
  assert.equal(await focus(), 'Есть что подлечить');
});

test('the built panel checks a real workbook by itself', { ...options, skip: options.skip || (built ? false : 'SHEETSLIM_PANE is not set') }, async () => {
  const book = readFileSync(new URL('../../Tests/Fixtures/heal/link-0.xlsx', import.meta.url)).toString('base64');
  problems.length = 0;
  office = `${OFFICE} Object.assign(globalThis, stubs.officeStub({ bytes: Uint8Array.from(atob('${book}'), (one) => one.charCodeAt(0)) }));`;
  try {
    await send('Page.navigate', { url: 'about:blank' });
    await send('Page.navigate', { url: `${origin}/index.html?_host_Info=Excel$Mac$16.01$ru-RU` });
    const until = async (expression) => {
      for (let i = 0; i < 600; i += 1) {
        if (await run(`Boolean(globalThis.document && ${expression})`)) return;
        await new Promise((done) => { setTimeout(done, 50); });
      }
      throw new Error(`never: ${expression}; on the screen: ${await run('document.body.innerText')}`);
    };
    await until("document.querySelector('.btn.primary')");
    await press('Проверить книгу');
    await until("/Есть что подлечить/.test(document.querySelector('h1').textContent)");
    // the browser tells of the request `lockdown.js` makes to see the policy stop it, and of nothing else
    const isProof = (text) => text.includes('https://sheetslim.invalid/');
    assert.ok(problems.some(isProof));
    assert.deepEqual(problems.filter((text) => !isProof(text)), []);
  } finally { office = OFFICE; }
});

test('large text and a wide pane', options, async () => {
  await load({ setup: `const LANG = 'ru', BOOK = 'x.xlsx'; ${checkedAs('reports.full(LANG)')}` });
  await run("document.styleSheets[0].insertRule('html { font-size: 200%; }')");
  await press('Проверить книгу');
  assert.deepEqual(await inspect(), []);
  await press('Далее');
  assert.deepEqual(await inspect(), []);
  for (const [setup, , , script] of [SCREENS.copyAsked, SCREENS.healing, SCREENS.resultLeft, SCREENS.resultEarly, SCREENS.resultLateLive]) {
    await load({ setup: `const LANG = 'ru', BOOK = 'x.xlsx'; ${setup}` });
    await run("document.styleSheets[0].insertRule('html { font-size: 200%; }')");
    await press('Проверить книгу');
    await press('Далее');
    await run(script);
    assert.deepEqual(await inspect(), []);
  }
});
