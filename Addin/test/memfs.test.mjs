import assert from 'node:assert/strict';
import { test } from 'node:test';
import { Errno, InputFile, MemFs } from '../src/worker/memfs.js';

const MB4 = 4 << 20;
const refuses = (name, body) => assert.throws(body, (error) => error.name === 'FsError' && error.errno === Errno[name]);

/** Repeatable numbers, so a failure can be run again. */
function randomNumbers(seed) {
  let state = seed;
  return (below) => {
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    return Math.floor((state / 2 ** 32) * below);
  };
}

function split(bytes, size) {
  const chunks = [];
  for (let at = 0; at < bytes.length; at += size) chunks.push(bytes.slice(at, at + size));
  return chunks;
}

function join(chunks) { return Uint8Array.from(Buffer.concat(chunks)); }

test('a workbook in chunks of any size reads as the whole does', () => {
  const next = randomNumbers(5);
  const whole = Uint8Array.from({ length: 5000 }, () => next(256));
  const uneven = [];
  for (let at = 0; at < whole.length;) {
    const size = next(700); // an empty chunk too
    uneven.push(whole.slice(at, at + size));
    at += size;
  }
  for (const chunks of [split(whole, 1), split(whole, 7), split(whole, 4096), split(whole, 9999), uneven]) {
    const file = new MemFs().addInput('book', chunks);
    assert.equal(file.size, 5000n);
    for (let round = 0; round < 500; round += 1) {
      const offset = next(5200);
      const target = new Uint8Array(next(900)).fill(170);
      const count = file.read(BigInt(offset), target);
      const expected = whole.subarray(offset, offset + target.length);
      assert.equal(count, expected.length);
      assert.deepEqual(target.subarray(0, count), expected);
      assert.ok(target.subarray(count).every((byte) => byte === 170), 'nothing past the count is touched');
    }
  }
});

test('reading at and past the end gives nothing, whatever the offset', () => {
  const file = new MemFs().addInput('book', [new Uint8Array(10)]);
  const target = new Uint8Array(4);
  assert.equal(file.read(8n, target), 2);
  for (const offset of [10n, 11n, 1n << 32n, 1n << 53n, (1n << 63n) - 1n]) assert.equal(file.read(offset, target), 0);
  assert.equal(new InputFile().read(0n, target), 0);
  refuses('inval', () => file.read(-1n, target));
});

test('a chunk may be a buffer or plain numbers, but only of whole bytes', () => {
  const file = new MemFs().addInput('book', [[1, 2, 255], Uint8Array.of(4).buffer]);
  const target = new Uint8Array(4);
  assert.equal(file.read(0n, target), 4);
  assert.deepEqual([...target], [1, 2, 255, 4]);
  for (const chunk of [[256], [-1], [1.5], ['1'], [undefined], 'text', null, 7]) {
    assert.throws(() => file.append(chunk), TypeError);
  }
  assert.equal(file.size, 4n);
});

test('chunks are kept as they came: no copy and no joining', () => {
  const chunk = Uint8Array.of(1, 2, 3);
  const file = new MemFs().addInput('book', [chunk]);
  chunk[1] = 9;
  const target = new Uint8Array(3);
  file.read(0n, target);
  assert.deepEqual([...target], [1, 9, 3]);
});

test('a chunk whose buffer was given away is an error, not zeros', () => {
  const chunk = Uint8Array.of(1, 2, 3);
  const file = new MemFs().addInput('book', [Uint8Array.of(0), chunk]);
  structuredClone(chunk.buffer, { transfer: [chunk.buffer] });
  refuses('io', () => file.read(0n, new Uint8Array(4)));
});

test('the workbook cannot be written, replaced, renamed or removed', () => {
  const fs = new MemFs();
  fs.addInput('book', [Uint8Array.of(1)]);
  const { input, output } = fs;
  refuses('rofs', () => fs.open(input, 'book', { write: true }));
  refuses('rofs', () => fs.open(input, 'book', { truncate: true }));
  refuses('rofs', () => fs.open(input, 'other', { write: true, create: true }));
  refuses('exist', () => fs.open(input, 'book', { create: true, exclusive: true }));
  refuses('rofs', () => fs.unlink(input, 'book'));
  refuses('rofs', () => fs.rename(input, 'book', output, 'copy'));
  fs.open(output, 'copy', { write: true, create: true });
  refuses('rofs', () => fs.rename(output, 'copy', input, 'book'));
  const file = fs.open(input, 'book', {});
  assert.equal(file.size, 1n);
  assert.throws(() => file.append([2]), /already being read/);
  assert.throws(() => fs.addInput('book'), /already/);
  assert.throws(() => fs.addInput('a/b'));
});

test('a written file: gaps are zeros, writes cross the chunks, a cut tail does not come back', () => {
  const fs = new MemFs();
  const file = fs.open(fs.output, 'copy', { write: true, create: true });
  const edge = BigInt(MB4);
  assert.equal(file.write(edge - 2n, [Uint8Array.of(1, 2, 3), Uint8Array.of(), Uint8Array.of(4)]), 4);
  assert.equal(file.size, edge + 2n);
  const target = new Uint8Array(6).fill(9);
  assert.equal(file.read(edge - 3n, target), 5);
  assert.deepEqual([...target], [0, 1, 2, 3, 4, 9]);
  file.write(edge - 1n, [Uint8Array.of(7)]);
  assert.equal(file.size, edge + 2n, 'writing inside does not grow the file');

  file.truncate(edge - 1n);
  file.truncate(edge + 1n);
  assert.equal(file.read(edge - 2n, target), 3);
  assert.deepEqual([...target.subarray(0, 3)], [1, 0, 0]);
  assert.deepEqual(fs.outputChunks('copy').map((chunk) => chunk.length), [MB4, 1]);

  file.write(1n << 40n, []);
  assert.equal(file.size, edge + 1n, 'an empty write does not grow the file');
});

test('random writes and cuts give what an ordinary file gives', () => {
  const next = randomNumbers(11);
  const fs = new MemFs();
  const file = fs.open(fs.output, 'copy', { write: true, create: true });
  let model = Buffer.alloc(0);
  const resized = (size) => Buffer.concat([model.subarray(0, size), Buffer.alloc(Math.max(0, size - model.length))]);
  for (let round = 0; round < 120; round += 1) {
    if (next(4) === 0) {
      const size = next(3 * MB4);
      file.truncate(BigInt(size));
      model = resized(size);
    } else {
      const offset = next(2 * MB4);
      const bytes = new Uint8Array(1 + next(next(2) ? 100 : MB4)).fill(1 + next(255));
      file.write(BigInt(offset), [bytes]);
      model = resized(Math.max(model.length, offset + bytes.length));
      model.set(bytes, offset);
    }
    assert.equal(file.size, BigInt(model.length));
  }
  assert.ok(model.equals(Buffer.from(join(fs.outputChunks('copy')))));
});

test('written files have a limit; a refused write changes nothing; the room of a removed file comes back', () => {
  const fs = new MemFs({ outputLimit: 2 * MB4 });
  const file = fs.open(fs.output, 'copy', { write: true, create: true });
  file.write(0n, [Uint8Array.of(1)]);
  refuses('nospc', () => file.write(BigInt(2 * MB4), [Uint8Array.of(2)]));
  refuses('nospc', () => file.truncate(1n << 40n));
  refuses('fbig', () => file.write((1n << 63n) - 1n, [Uint8Array.of(2)]));
  assert.equal(file.size, 1n);
  file.write(BigInt(MB4), [Uint8Array.of(2)]);
  const other = fs.open(fs.output, 'other', { write: true, create: true });
  refuses('nospc', () => other.write(0n, [Uint8Array.of(3)]));
  fs.unlink(fs.output, 'copy');
  assert.equal(other.write(0n, [Uint8Array.of(3)]), 1);
  assert.throws(() => {
    for (let index = 0; index < 1000; index += 1) fs.open(fs.output, `f${index}`, { create: true });
  }, { name: 'FsError', message: 'nospc' });
});

test('rename replaces the target in one step; an open file outlives its name', () => {
  const fs = new MemFs();
  const { output } = fs;
  const old = fs.open(output, 'copy', { write: true, create: true });
  old.retain();
  old.write(0n, [Uint8Array.of(1)]);
  fs.open(output, 'temporary', { write: true, create: true }).write(0n, [Uint8Array.of(2)]);
  fs.rename(output, 'temporary', output, './copy');
  assert.deepEqual(fs.outputChunks('copy').map((chunk) => [...chunk]), [[2]]);
  assert.equal(fs.outputChunks('temporary'), null);
  assert.equal(old.links, 0n);
  assert.equal(old.size, 1n);
  old.release();
  assert.equal(old.size, 0n);
  fs.rename(output, 'copy', output, 'copy');
  assert.equal(fs.outputChunks('copy').length, 1);
  refuses('noent', () => fs.rename(output, 'gone', output, 'copy'));
  refuses('noent', () => fs.unlink(output, 'gone'));
  refuses('isdir', () => fs.unlink(output, '.'));
});

test('no path leads out of a folder or into one that is not there', () => {
  const fs = new MemFs();
  fs.addInput('book', [Uint8Array.of(1)]);
  for (const path of ['book', './book', './/book', './././book']) assert.equal(fs.input.find(path).size, 1n);
  assert.equal(fs.input.find('.'), fs.input);
  for (const [path, name] of [
    ['', 'noent'], ['/in/book', 'notcapable'], ['..', 'notcapable'], ['./../in/book', 'notcapable'],
    ['Book', 'noent'], ['book/', 'notdir'], ['book/.', 'notdir'], ['book/x', 'notdir'], ['a/../book', 'noent'],
    ['book\0', 'inval'], ['x'.repeat(256), 'nametoolong'], ['__proto__', 'noent'], ['constructor', 'noent'],
  ]) refuses(name, () => fs.input.find(path));
  refuses('notdir', () => fs.open(fs.input, 'book', { directory: true }));
  refuses('isdir', () => fs.open(fs.output, '.', { write: true }));
});
