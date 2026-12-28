// Design 9.1, section 9; docs/design/9.3-addin-threats.md. What the engine of the page has to keep is in
// security-browser.test.mjs; what a Worker, a report and the list of calls are held to is also in core-client.test.mjs
// and check-addin.test.mjs.
import assert from 'node:assert/strict';
import { readdirSync, readFileSync } from 'node:fs';
import { test } from 'node:test';
import { copyFileName } from '../src/pane/backup.js';
import { checkCheckReport, checkPanelReport, CoreError } from '../src/pane/core-client.js';
import { lockPage } from '../src/pane/lockdown.js';
import { open } from '../src/pane/screens/main.js';
import { Page } from './dom-stub.js';
import { officeStub } from './office-stub.js';
import { PANELS, checkReport, panelReport } from './panel-fixtures.js';
import { full, healed } from './panel-reports.js';

const PANE = new URL('../src/pane/', import.meta.url);
const settle = () => new Promise((done) => { setTimeout(done, 0); });

test('the policy: nothing is allowed that is not needed, and it stands before everything it is for', () => {
  const html = readFileSync(new URL('index.html', PANE), 'utf8').replace(/<!--[\s\S]*?-->/g, '');
  const [tag, policy] = /<meta http-equiv="Content-Security-Policy" content="([^"]*)">/.exec(html);
  assert.equal(html.match(/Content-Security-Policy/g).length, 1);
  const before = html.slice(html.indexOf('<head>') + 6, html.indexOf(tag)).trim();
  assert.equal(before, '<meta charset="utf-8">');
  assert.deepEqual(Object.fromEntries(policy.split(';').map((one) => one.trim().split(/ (.*)/s).slice(0, 2))), {
    'default-src': "'none'", 'script-src': "'self' 'wasm-unsafe-eval' https://officeapis.public.onecdn.static.microsoft", 'style-src': "'self'",
    'img-src': "'self'", 'connect-src': "'self'", 'worker-src': 'blob:', 'base-uri': "'none'", 'form-action': "'none'",
  });
});

// MARK: the proof of the policy

/** A page whose engine says `said` when a request is made. */
function engine(said, { answer = () => Promise.reject(new TypeError('Load failed')) } = {}) {
  const handlers = new Set();
  const page = {
    asked: [], handlers,
    document: { addEventListener: (_, one) => handlers.add(one), removeEventListener: (_, one) => handlers.delete(one) },
    fetch(url, options) {
      page.asked.push([url, options]);
      if (said) setTimeout(() => { for (const one of handlers) one(said); }, 1);
      return answer();
    },
    RTCPeerConnection: class {},
  };
  return page;
}
const REFUSED = { effectiveDirective: 'connect-src', blockedURI: 'https://sheetslim.invalid/' };

test('the page is shut only when the engine says so', async () => {
  const shut = engine(REFUSED);
  const locked = lockPage(shut);
  assert.equal(shut.RTCPeerConnection, undefined);
  await Promise.all([locked(), locked()]);
  await locked();
  assert.equal(shut.asked.length, 1, 'a yes is remembered');
  assert.equal(shut.handlers.size, 0);
  const [[url, options]] = shut.asked;
  assert.equal(url, 'https://sheetslim.invalid/');
  assert.deepEqual([options.credentials, options.referrerPolicy, options.body, options.method], ['omit', 'no-referrer', undefined, undefined]);

  const open = {
    'silence, as without a network': engine(null),
    'an answer': engine(null, { answer: () => Promise.resolve({}) }),
    'a request that never ends': engine(null, { answer: () => new Promise(() => {}) }),
    'a breach of something else': engine({ effectiveDirective: 'img-src', blockedURI: REFUSED.blockedURI }),
    'a breach to another address': engine({ effectiveDirective: 'connect-src', blockedURI: 'https://example.com/' }),
    'no fetch': { ...engine(REFUSED), fetch: undefined },
  };
  for (const [name, page] of Object.entries(open)) {
    await assert.rejects(lockPage(page, { waitMs: 20 })(), (error) => error instanceof CoreError && error.code === 'load', name);
    assert.equal(page.handlers.size, 0, name);
  }
  const stubborn = Object.defineProperty(engine(REFUSED), 'WebTransport', { value: class {}, configurable: false });
  await assert.rejects(lockPage(stubborn)(), { code: 'load' });
  assert.equal(stubborn.asked.length, 0);
});

test('another site is no place to go; the own address, a copy and a mail program are not touched', () => {
  const handlers = [];
  const page = { ...engine(REFUSED), location: { origin: 'https://localhost:3000' }, navigation: { addEventListener: (name, one) => handlers.push([name, one]) } };
  lockPage(page);
  const [[name, answer]] = handlers;
  assert.deepEqual([handlers.length, name], [1, 'navigate']);
  const isStopped = (url) => {
    let stopped = false;
    answer({ destination: { url }, preventDefault: () => { stopped = true; } });
    return stopped;
  };
  for (const url of ['https://example.com/x', 'http://localhost:3000/', 'https://localhost:3001/', 'https://localhost.example.com:3000/']) assert.equal(isStopped(url), true, url);
  for (const url of ['https://localhost:3000/index.html?x', 'https://localhost:3000/#x', 'blob:https://localhost:3000/1', 'about:blank', 'ms-excel:x']) assert.equal(isStopped(url), false, url);
});

test('an open page: the core is not loaded and the workbook is not read, a second try asks again', async () => {
  const document = new Page();
  const stub = officeStub({ bytes: new Uint8Array(10) });
  let reads = 0;
  const { getFileAsync } = stub.Office.context.document;
  stub.Office.context.document.getFileAsync = (...rest) => { reads += 1; return getFileAsync(...rest); };
  let loads = 0;
  let asked = 0;
  const pane = open({ ...stub, document }, {
    storage: null, client: async () => { loads += 1; throw new Error('not here'); }, locked: async () => { asked += 1; throw new CoreError('load', 'x'); },
  });
  for (let i = 1; i <= 2; i += 1) {
    pane.send({ type: 'check' });
    for (let j = 0; j < 5; j += 1) await settle();
    assert.deepEqual([asked, loads, reads], [i, 0, 0]);
    assert.match(document.getElementById('pane').visibleText, /Не удалось загрузить/);
  }
});

// MARK: what comes from the workbook

/** Every string of `value` that `isFree` lets through becomes hostile. */
const TEXTS = new Set(['title', 'text', 'why', 'advice', 'book', 'name', 'sheet', 'address', 'warnings', 'protectedSheets', 'onlyApp', 'unchecked', 'styles']);
const HOSTILE = '<img src=x onerror="globalThis.hit=1">"\'><script>hit()</script>{sheet}$&${1}\u202eslx.exe\u2066\u0000\u001b[31m\u061c\u2028\r\n=1+1</p>';
const poison = (value, key = '') => {
  if (typeof value === 'string') return TEXTS.has(key) ? `${value}${HOSTILE}` : value;
  if (Array.isArray(value)) return value.map((item) => poison(item, key));
  if (value === null || typeof value !== 'object' || value instanceof Blob) return value;
  return Object.fromEntries(Object.entries(value).map(([name, item]) => [name, poison(item, name)]));
};
const UNSEEN = /[\u0000-\u0008\u000b-\u001f\u007f-\u009f\u061c\u200e\u200f\u2028-\u202e\u2066-\u206f\ufeff]/;
const TAGS = new Set(['b', 'button', 'details', 'div', 'footer', 'h1', 'h2', 'header', 'input', 'label', 'li', 'main', 'nav', 'ol', 'p', 'progress', 'section', 'span', 'summary', 'ul']);

/** The pretended page throws on markup from a string, a style or a handler; here the rest is looked at. */
function clean(document, where) {
  const root = document.getElementById('pane');
  for (const node of root.all(() => true)) {
    assert.ok(TAGS.has(node.tag), `${where}: <${node.tag}>`);
    for (const name of ['aria-label', 'class', 'data-line', 'data-place', 'type']) assert.ok(!UNSEEN.test(node.getAttribute(name) ?? ''), `${where}: ${name}`);
    assert.ok(!/[<>"]/.test(`${node.getAttribute('class')}${node.getAttribute('data-place')}`), where);
  }
  for (const text of [root.textContent, document.getElementById('live').textContent]) assert.ok(!UNSEEN.test(text), `${where}: ${JSON.stringify(UNSEEN.exec(text))}`);
  return root;
}

async function shownPane(report, result) {
  const document = new Page();
  const stub = officeStub({ url: `/Users/me/${HOSTILE.replaceAll('/', '')}.xlsx` });
  const asked = [];
  const kept = new Map();
  const storage = { getItem: (key) => kept.get(key) ?? null, setItem: (key, value) => { kept.set(key, value); }, removeItem: (key) => { kept.delete(key); } };
  const pane = open({ ...stub, document }, {
    storage, describe: async () => ({ name: `Бюджет${HOSTILE}.xlsx`, extension: 'xlsx' }),
    services: {
      check: async () => ({ report, size: 1, time: '14:32' }), show: async ({ place }) => { asked.push(place); return 'gone'; },
      ...(result ? { heal: async () => ({ result, time: '14:40', hasCopy: true }) } : {}),
    },
  });
  await settle();
  return { document, pane, asked, kept, stub };
}

test('markup, control and turning characters in every text the core gives are text on every screen', async () => {
  for (const [name, raw] of [...Object.keys(PANELS).map((key) => [key, panelReport(key)]), ['mock-up', full()], ['refused', { ...full(), health: { kind: 'refused', title: 'a', text: 'b' }, treatments: [] }]]) {
    const report = checkPanelReport(poison(raw));
    const check = poison(checkReport());
    const result = { ...healed('ru', { check: { result: 'different', differences: poison(full()).problems[0].places } }), outcome: 'different', detail: 'late', report };
    for (const ended of [result, { ...healed(), check, report, outcome: 'partly', detail: 'refused' }]) {
      const { document, pane, asked } = await shownPane(report, ended);
      clean(document, `${name}: start`);
      pane.send({ type: 'check' });
      await settle();
      const root = clean(document, `${name}: health`);
      assert.ok(!['look', 'mock-up', 'refused'].includes(name) || root.textContent.includes('<script>hit()</script>'), name);
      for (const button of root.all((node) => node.getAttribute('data-place') !== null)) button.click();
      await settle();
      clean(document, `${name}: shown`);
      for (const { sheet } of asked) assert.ok(sheet.endsWith(HOSTILE), 'Excel is asked by the name as it is');
      const next = root.all((node) => node.tag === 'button' && node.textContent === 'Далее')[0];
      if (!next) continue;
      next.click();
      await settle();
      clean(document, `${name}: step 2`);
      for (const box of root.all((node) => node.tag === 'input')) box.click();
      root.all((node) => /primary/.test(node.getAttribute('class') ?? ''))[0].click();
      await settle();
      clean(document, `${name}: result`);
      assert.equal(pane.state().screen.name, 'result', name);
    }
  }
});

test('the name of the copy: one file of a kind Excel opens, whatever the workbook is called', () => {
  for (const book of [HOSTILE, '../../x', '..', '/etc/x', 'C:\\x', 'con', 'a\u202exslx', '$&{book}', 'x.exe', '\ud800', '']) {
    const name = copyFileName({ bookName: `${book}.xlsx`, extension: 'xlsx', template: '{book} (до очистки)' });
    assert.match(name, /^[^\\/:*?"<>|.][^\\/:*?"<>|]*\(до очистки\)\.xlsx$/, book);
    assert.ok(!UNSEEN.test(name) && name.isWellFormed() && !/^con\b/i.test(name), book);
  }
});

// MARK: an answer that is not the one of the core

/** Every place of `value` as a function that puts something else there. */
function* placesOf(value, set = null) {
  if (set) yield set;
  if (value === null || typeof value !== 'object') return;
  for (const key of Object.keys(value).slice(0, Array.isArray(value) ? 2 : undefined)) yield* placesOf(value[key], (other) => { if (other === undefined) delete value[key]; else value[key] = other; });
}

test('one wrong value anywhere: the whole answer is refused, or it is still an answer the screens can bear', async () => {
  const strange = [undefined, null, true, -1, 1.5, 1e300, '', '1', [], {}, [[]], [null], { length: 5 }, 'x'.repeat(40_000)];
  const count = { refused: 0, taken: 0 };
  for (const [raw, check] of [[panelReport('four'), checkPanelReport], [full(), checkPanelReport], [checkReport(), checkCheckReport]]) {
    const number = [...placesOf(structuredClone(raw))].length;
    for (let at = 0; at < number; at += 1) {
      for (const value of strange) {
        const copy = structuredClone(raw);
        [...placesOf(copy)][at](value);
        let answer;
        try { answer = check(copy); } catch (error) {
          assert.ok(error instanceof CoreError && error.code === 'badAnswer', String(error));
          count.refused += 1;
          continue;
        }
        count.taken += 1;
        const isPanel = check === checkPanelReport;
        const { document, pane } = await shownPane(isPanel ? answer : full(), isPanel ? null : { ...healed(), check: answer, outcome: 'partly', detail: 'refused' });
        pane.send({ type: 'check' });
        await settle();
        if (!isPanel && pane.state().screen.name === 'health') {
          pane.send({ type: 'next' });
          pane.send({ type: 'tick', line: 'names' });
          pane.send({ type: 'heal' });
          await settle();
        }
        const root = clean(document, `${at}, ${JSON.stringify(value)?.slice(0, 40)}`);
        assert.ok(root.visibleText.length > 0 && !/\[object|undefined|NaN/.test(root.visibleText), root.visibleText);
      }
    }
  }
  assert.ok(count.refused > 500 && count.taken > 50, JSON.stringify(count));
});

// MARK: what stays on the computer

test('the page remembers one mark and nothing of the workbook', () => {
  const files = readdirSync(PANE, { recursive: true }).filter((name) => name.endsWith('.js'));
  const uses = files.flatMap((file) => readFileSync(new URL(file, PANE), 'utf8').split('\n')
    .filter((line) => !/^\s*(\/\/|\*|\/\*)/.test(line) && /localStorage|sessionStorage|indexedDB|\bcaches\b|\bcookie|setItem|history\.|\blocation\b|\bname = window/.test(line))
    .map((line) => `${file}: ${line.trim()}`));
  assert.deepEqual(uses, [
    'lockdown.js: function stayHere({ navigation, location }) {',
    'lockdown.js: if (/^https?:$/.test(protocol) && origin !== location.origin) event.preventDefault();',
    'screens/main.js: try { return document.defaultView?.localStorage ?? null; } catch { return null; }',
    "screens/unfinished.js: if (marks.length > 0) storage?.setItem(MARK, marks.slice(-LONGEST).join(' '));",
  ]);
  assert.match(readFileSync(new URL('screens/unfinished.js', PANE), 'utf8'), /const MARK = 'sheetslim\.healing';[\s\S]*newMark = \(\) => crypto\.getRandomValues\(/);
});
