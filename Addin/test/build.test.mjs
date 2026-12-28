// The build of the panel (Addin/build.mjs) on a module of a few bytes, and the workflow of the site.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { joinWorker } from '../build.mjs';
import { CoreClient } from '../src/pane/core-client.js';
import { moduleBytes, moduleOf, spawner } from './worker-harness.mjs';

const BUILD = fileURLToPath(new URL('../build.mjs', import.meta.url));
const scratch = mkdtempSync(join(tmpdir(), 'sheetslim-build-'));
after(() => rmSync(scratch, { recursive: true, force: true }));
const small = join(scratch, 'small.wasm');
writeFileSync(small, moduleBytes(['copy', 'book', 'answer'], ['exit', 0]));

const build = (out, ...more) => spawnSync('node', [BUILD, '--module', small, '--out', out, ...more], { encoding: 'utf8' });
const files = (folder) => readdirSync(folder, { recursive: true }).filter((name) => statSync(join(folder, name)).isFile()).sort();
const sum = (path) => createHash('sha256').update(readFileSync(path)).digest('hex');

test('two builds are the same, the list is true, nothing else is there', () => {
  const [one, two] = ['one', 'two'].map((name) => join(scratch, name));
  const first = build(one);
  assert.equal(first.status, 0, first.stderr);
  assert.equal(build(two).stdout, first.stdout);
  const listed = first.stdout.trimEnd().split('\n').map((line) => line.split('  '));
  assert.deepEqual(listed.map(([, path]) => path).sort(), files(one));
  for (const [digest, path] of listed) assert.deepEqual([sum(join(one, path)), sum(join(two, path))], [digest, digest], path);

  const version = /^(\d+\.\d+\.\d+)\/core\.js$/m.exec(files(one).join('\n'))[1];
  for (const path of files(one)) {
    assert.match(path, /^(index\.html|manifest\.xml|icons\/icon-\d+\.png|\d+\.\d+\.\d+\/((screens\/)?[a-z-]+\.js|pane\.css|xlcore\.(wasm|json)))$/);
    assert.doesNotMatch(path, /test|stub|fake/);
  }
  const known = JSON.parse(readFileSync(join(one, version, 'xlcore.json'), 'utf8'));
  assert.deepEqual(known, { version, sha256: sum(small), bytes: statSync(small).size });
  assert.ok(readFileSync(join(one, version, 'core.js'), 'utf8').includes(`'${known.sha256}'`));
  const manifest = readFileSync(join(one, 'manifest.xml'), 'utf8');
  assert.ok(manifest.includes(`<Version>${version}.0</Version>`));
  assert.equal(manifest, readFileSync(new URL('../manifest.dev.xml', import.meta.url), 'utf8'));

  // Every file the page and the modules name is there.
  const page = readFileSync(join(one, 'index.html'), 'utf8');
  for (const [, path] of page.matchAll(/(?:href|src)="(?!https:)([^"]+)"/g)) assert.ok(existsSync(join(one, path)), path);
  for (const path of files(one).filter((name) => name.endsWith('.js'))) {
    for (const [, from] of readFileSync(join(one, path), 'utf8').matchAll(/^(?:import .*|\} )from '(\.[^']+)';$/gm)) {
      assert.ok(existsSync(join(one, path, '..', from)), `${path}: ${from}`);
    }
  }
});

test('a site gets the working manifest', () => {
  const out = join(scratch, 'site');
  assert.equal(build(out, '--site', 'https://example.org/panel').status, 0);
  const manifest = readFileSync(join(out, 'manifest.xml'), 'utf8');
  assert.match(manifest, /<Id>6027a991-/);
  assert.match(manifest, /<SourceLocation DefaultValue="https:\/\/example\.org\/panel\/index\.html"\/>/);
  assert.doesNotMatch(manifest, /localhost/);
  assert.notEqual(build(join(scratch, 'bad'), '--site', 'http://example.org').status, 0);
});

test('the joined Worker works from its text alone', async () => {
  const out = join(scratch, 'worker');
  assert.equal(build(out).status, 0);
  const [version] = readdirSync(out).filter((name) => /^\d/.test(name));
  const { spawn } = spawner();
  const client = new CoreClient({ module: moduleOf(['copy', 'book', 'answer'], ['exit', 0]), workerSource: readFileSync(join(out, version, 'worker.js'), 'utf8') }, { spawn });
  // The module gives the workbook back, and that is no report: the way there and back is whole.
  await assert.rejects(client.examine({ book: new Blob(['{"schema":2}']), extension: 'xlsx', language: 'en' }), { code: 'badAnswer', message: /^report\.schema/ });
});

test('what the build cannot join, it refuses', () => {
  const join2 = (sources) => joinWorker((path) => sources[path], 'main.js');
  const good = join2({ 'main.js': "import { b } from './b.js';\nb();", 'b.js': "import { c } from './c.js';\nexport function b() { c(); }", 'c.js': 'export const c = () => {};' });
  assert.ok(good.indexOf('const c') < good.indexOf('function b') && good.indexOf('function b') < good.lastIndexOf('b();'));
  assert.throws(() => join2({ 'main.js': 'export { a };' }), /cannot join/);
  assert.throws(() => join2({ 'main.js': "import {\n  b,\n} from './b.js';" }), /cannot join/);
  assert.throws(() => join2({ 'main.js': "import { b } from './b.js';\nconst same = 1;", 'b.js': 'const same = 2;\nexport const b = 1;' }), SyntaxError);
});

test('a folder that is not a panel, and a file that is not a module', () => {
  const other = join(scratch, 'other');
  mkdirSync(other);
  writeFileSync(join(other, 'mine.txt'), 'mine');
  assert.match(build(other).stderr, /not a folder of the panel/);
  assert.deepEqual(readdirSync(other), ['mine.txt']);
  const out = join(scratch, 'again');
  assert.equal(build(out).status, 0);
  writeFileSync(join(out, 'old.js'), 'old');
  assert.equal(build(out).status, 0);
  assert.equal(existsSync(join(out, 'old.js')), false);
  const neighbour = `${out}.new`;
  mkdirSync(neighbour);
  writeFileSync(join(neighbour, 'mine.txt'), 'mine');
  assert.equal(build(out).status, 0);
  assert.deepEqual(readdirSync(neighbour), ['mine.txt'], 'a folder beside is not ours');
  assert.deepEqual(readdirSync(scratch).filter((name) => name.startsWith('again')).sort(), ['again', 'again.new'], 'nothing is left behind');
  writeFileSync(join(scratch, 'text.wasm'), 'text');
  assert.match(build(out, '--module', join(scratch, 'text.wasm')).stderr, /not a WebAssembly module/);
});

test('the workflow of the site publishes nothing', () => {
  const text = readFileSync(new URL('../../.github/workflows/addin-site.yml', import.meta.url), 'utf8').replace(/^\s*#.*$/gm, '');
  assert.match(text, /\non:\n {2}workflow_dispatch:\n {4}inputs:/);
  assert.doesNotMatch(text, /\n {2}(push|pull_request|schedule|release|workflow_run|workflow_call|repository_dispatch):/);
  assert.deepEqual(text.match(/permissions:\n(?: +.*\n)+/g), ['permissions:\n  contents: read\n']);
  assert.doesNotMatch(text, /write|id-token|deploy-pages|upload-pages|configure-pages|gh-pages|git push|secrets\.|environment:/);
  for (const [, action] of text.matchAll(/uses: (\S+)/g)) assert.match(action, /^actions\/(checkout|upload-artifact|download-artifact)@[0-9a-f]{40}$/);
  const publish = /\n {2}publish:\n((?: {4}.*\n|\n)+)/.exec(text)[1];
  assert.match(publish, /\n {4}if: \$\{\{ vars\.ADDIN_SITE_PUBLISH == 'yes' \}\}\n/);
  assert.match(publish, /exit 1\n/);
  // The same compiler and SDK as in the CI.
  const ci = readFileSync(new URL('../../.github/workflows/ci.yml', import.meta.url), 'utf8');
  for (const mark of [/container: \S+@sha256:\S+/, /SDK_URL: \S+/, /SDK_SHA256: \S+/]) assert.ok(ci.includes(mark.exec(text)[0]), String(mark));
});
