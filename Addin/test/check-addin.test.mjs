import assert from 'node:assert/strict';
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { checkFolder, tokens } from '../tools/check-addin.mjs';

const ADDIN = fileURLToPath(new URL('..', import.meta.url));

/** A copy of the pane with one line put in. */
function withLine(file, line, work) {
  const folder = mkdtempSync(join(tmpdir(), 'addin-'));
  try {
    cpSync(join(ADDIN, 'src'), join(folder, 'src'), { recursive: true });
    cpSync(join(ADDIN, 'office-allowlist.json'), join(folder, 'office-allowlist.json'));
    const path = join(folder, 'src/pane', file);
    writeFileSync(path, typeof line === 'function' ? line(readFileSync(path, 'utf8')) : `${readFileSync(path, 'utf8')}\n${line}\n`);
    return work(folder);
  } finally { rmSync(folder, { recursive: true }); }
}

test('the pane as it is passes', () => {
  assert.deepEqual(checkFolder(ADDIN), []);
});

const CALLS = {
  'heal.js': [
    'context.workbook.save();', 'context.workbook.close();', 'context.application.calculate();', 'workbook.linkedWorkbooks.breakAllLinks();', 'link.breakLinks();',
    'range.values = [[1]];', 'range.formulas = [["=1"]];', 'range.numberFormat = [["0"]];', 'sheet.visibility = "Visible";', 'range.format.rowHeight += 1;', 'item.visible = true;',
    'range.format.fill.color ??= "red";', '({ workbook: range.values } = other);', '[range.values] = [1];', 'range["values"] = 1;', 'range[key] = 1;', 'delete range.values, range.values++;',
    'sheet.protection.unprotect();', 'sheet.delete();', 'item.delete();', "asked.range.clear('All');", "asked.range.clear();", 'names.add("x", range);',
    'sheet.getUsedRange();', 'range["clear"]();', 'range["cl\\u0065ar"]();', 'range.cl\\u0065ar();', 'range[what]();', 'range.clear.call(range);', 'item?.delete();', "style.load('font');", 'style.load(what);', 'style.load(`name`+x);',
    'Object.assign(range, { values });',
    'const { settings } = workbook;', 'const { delete: gone } = item;', 'const { workbook: { settings: s } } = context;', 'function f({ calculate }) { calculate(); }',
    'const { getUsedRange } = sheet;', 'const { [what]: g } = item;', 'const f = (a, { save }) => save();', 'for (const { protection } of sheets) f(protection);', 'let a; ({ save: a } = workbook);', 'Reflect.get(item, what)();', 'const g = item.delete; g();',
  ],
  'heal-guard.js': ['item.delete();', "range.clear('RemoveHyperlinks');", 'workbook.settings;', 'worksheets.add("x");', "range.load('values');", "range.load('rowHidden,values');"],
  'navigate.js': ["sheet.visibility = 'Visible';", 'sheet.delete();', 'range.clear();', 'context.workbook.save();'],
  'screens/host.js': ['context.workbook.save();', 'Office.context.document.settings.saveAsync();', 'Office.context.document.setSelectedDataAsync("x");'],
  'state.js': [
    'eval("1");', 'new Function("1")();', 'node.innerHTML = "x";', 'node.insertAdjacentHTML("beforeend", x);', 'fetch("/x");', "globalThis['fetch']('/x');", 'Excel.run(() => {});', 'Office.context;',
    'new WebSocket(x);', 'navigator.sendBeacon(x);', 'import("./x.js");', 'const a = "https://example.com/x";', 'const a = `//example.com/${x}`;', "const a = '\\u0068ttps://example.com';", 'document.write(x);',
  ],
  'core-client.js': ["fetch('https://example.com/');", "fetch('//example.com/');", 'fetch(`https://${host}/`);'],
};
for (const [file, lines] of Object.entries(CALLS)) {
  test(`one line too many in ${file}`, () => {
    for (const line of lines) {
      const wrong = withLine(file, line, checkFolder);
      assert.ok(wrong.length > 0 && wrong.every((text) => text.startsWith(`src/pane/${file}:`)), `${line} → ${wrong}`);
    }
  });
}

test('the page: another script, a line of code in it, a softer policy, a style from elsewhere', () => {
  const page = (from, to) => (text) => { assert.ok(text.includes(from)); return text.replace(from, to); };
  for (const [file, change] of [
    ['index.html', page('</head>', '<script src="https://example.com/x.js"></script></head>')], ['index.html', page('</body>', '<script>1</script></body>')],
    ['index.html', page("connect-src 'self'", "connect-src 'self' https://example.com")], ['index.html', page('<div id="pane">', '<div id="pane" onclick="x()">')],
    ['index.html', page('</body>', '<iframe src="x"></iframe></body>')], ['pane.css', (text) => `${text}\n@import "x.css";`], ['pane.css', (text) => `${text}\na { background: url(//example.com/x); }`],
  ]) assert.ok(withLine(file, change, checkFolder).length > 0, file);
});

test('a file with Excel in it that nobody has listed, a listed one that is gone', () => {
  const wrong = withLine('state.js', (text) => text, (folder) => {
    writeFileSync(join(folder, 'src/pane/new.js'), 'export const run = () => Excel.run(() => {});\n');
    rmSync(join(folder, 'src/pane/navigate.js'));
    return checkFolder(folder);
  });
  assert.equal(wrong.length, 2);
});

test('words in comments, texts and patterns are not calls', () => {
  const read = (source) => tokens(source).map(({ kind, text }) => `${kind} ${text}`);
  assert.deepEqual(read('a // b.save()\n/* c */ + /[/"]\\/x/g.test("d\'e")'), ['name a', 'sign +', 'pattern /[/"]\\/x/', 'sign .', 'name test', 'sign (', "text d'e", 'sign )']);
  assert.deepEqual(read('`a${b.c(`${d}`)}e`').filter((word) => word.startsWith('name')), ['name b', 'name c', 'name d']);
  assert.deepEqual(read('a / b / c').filter((word) => word.startsWith('pattern')), []);
  assert.throws(() => tokens('`x'));
});

test('the script itself falls and says where', { skip: process.platform === 'win32' }, () => {
  const script = fileURLToPath(new URL('../../Tools/check-addin.sh', import.meta.url));
  assert.equal(spawnSync(script).status, 0);
  const { status, stdout } = withLine('heal.js', 'context.workbook.save();', (folder) => spawnSync(script, [folder], { encoding: 'utf8' }));
  assert.equal(status, 1);
  assert.match(stdout, /src\/pane\/heal\.js:\d+: \.save is never used in the pane/);
});
