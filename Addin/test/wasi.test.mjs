import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { Errno, MemFs } from '../src/worker/memfs.js';
import { createWasi } from '../src/worker/wasi.js';

const PAGE = 65536;
const READ = 2n;
const WRITE = 64n;

/** Runs `body` in place of the module: it calls the table with numbers, as the code of a module does. */
function run(body, { fs = new MemFs(), pages = 2, ...options } = {}) {
  const memory = new WebAssembly.Memory({ initial: pages });
  const wasi = createWasi({ fs, ...options });
  const call = wasi.imports.wasi_snapshot_preview1;
  const module = {
    call,
    memory,
    get view() { return new DataView(memory.buffer); },
    get bytes() { return new Uint8Array(memory.buffer); },
    /** Puts the text at 512 and gives the two arguments of a path. */
    path(text, at = 512) {
      const bytes = new TextEncoder().encode(text);
      this.bytes.set(bytes, at);
      return [at, bytes.length];
    },
    /** One buffer at 256. */
    vector(pointer, length, at = 256) {
      this.view.setUint32(at, pointer, true);
      this.view.setUint32(at + 4, length, true);
      return [at, 1];
    },
    open(folder, name, { flags = 0, rights = READ, fdflags = 0 } = {}) {
      const errno = call.path_open(folder, 0, ...this.path(name), flags, rights, 0n, fdflags, 128);
      return errno === 0 ? this.view.getUint32(128, true) : -errno;
    },
  };
  const code = wasi.start({ exports: { memory, _start: () => body(module) } });
  return { code, wasi, memory };
}

const book = (...chunks) => {
  const fs = new MemFs();
  fs.addInput('book', chunks.map((chunk) => Uint8Array.from(chunk)));
  return fs;
};

test('the module finds the two folders, its arguments and no environment', () => {
  run((m) => {
    assert.equal(m.call.fd_prestat_get(3, 0), 0);
    assert.deepEqual([m.view.getUint8(0), m.view.getUint32(4, true)], [0, 3]);
    assert.equal(m.call.fd_prestat_dir_name(3, 16, 3), 0);
    assert.equal(new TextDecoder().decode(m.bytes.slice(16, 19)), '/in');
    assert.equal(m.call.fd_prestat_dir_name(4, 16, 3), Errno.nametoolong);
    assert.equal(m.call.fd_prestat_get(5, 0), Errno.badf, 'the end of the list');
    assert.equal(m.call.fd_prestat_get(0, 0), Errno.badf);

    assert.equal(m.call.args_sizes_get(0, 4), 0);
    assert.deepEqual([m.view.getUint32(0, true), m.view.getUint32(4, true)], [2, 6]);
    assert.equal(m.call.args_get(0, 32), 0);
    assert.equal(new TextDecoder().decode(m.bytes.slice(32, 38)), 'a\0кz\0');
    assert.equal(m.view.getUint32(4, true), 34);
    assert.equal(m.call.environ_sizes_get(0, 4), 0);
    assert.deepEqual([m.view.getUint32(0, true), m.view.getUint32(4, true)], [0, 0]);
  }, { args: ['a', 'кz'] });
});

test('pread takes 64-bit offsets, crosses chunks and stops at the end', () => {
  run((m) => {
    const fd = m.open(3, 'book');
    assert.equal(fd, 5);
    m.bytes.fill(170, 1000, 1100);
    m.view.setUint32(256, 1000, true);
    m.view.setUint32(260, 3, true);
    m.view.setUint32(264, 1010, true);
    m.view.setUint32(268, 9, true);
    assert.equal(m.call.fd_pread(fd, 256, 2, 1n, 64), 0);
    assert.equal(m.view.getUint32(64, true), 5);
    assert.deepEqual([...m.bytes.slice(1000, 1004)], [2, 3, 4, 170]);
    assert.deepEqual([...m.bytes.slice(1010, 1013)], [5, 6, 170]);
    for (const offset of [6n, 1n << 32n, (1n << 63n) - 1n]) {
      assert.equal(m.call.fd_pread(fd, 256, 2, offset, 64), 0);
      assert.equal(m.view.getUint32(64, true), 0);
    }
    assert.equal(m.call.fd_pread(fd, 256, 2, -1n, 64), Errno.inval, '2^64 - 1 as the module passes it');
  }, { fs: book([1, 2], [3], [4, 5, 6]) });
});

test('read, seek and tell keep a position; pread does not move it', () => {
  run((m) => {
    const fd = m.open(3, 'book');
    const place = () => (assert.equal(m.call.fd_tell(fd, 72), 0), m.view.getBigUint64(72, true));
    assert.equal(m.call.fd_read(fd, ...m.vector(1000, 2), 64), 0);
    assert.equal(place(), 2n);
    m.call.fd_pread(fd, ...m.vector(1000, 1), 0n, 64);
    assert.equal(place(), 2n);
    assert.equal(m.call.fd_seek(fd, -1n, 2, 72), 0);
    assert.equal(m.call.fd_read(fd, ...m.vector(1000, 9), 64), 0);
    assert.deepEqual([m.view.getUint32(64, true), m.bytes[1000]], [1, 4]);
    assert.equal(m.call.fd_seek(fd, -5n, 1, 72), Errno.inval);
    assert.equal(m.call.fd_seek(fd, (1n << 63n) - 1n, 1, 72), Errno.overflow);
    assert.equal(m.call.fd_seek(fd, 0n, 3, 72), Errno.inval);
    assert.equal(place(), 4n, 'a refused seek does not move');
    assert.equal(m.call.fd_seek(1, 0n, 0, 72), Errno.spipe);
  }, { fs: book([1, 2, 3, 4]) });
});

test('a pointer or a length outside the memory is EFAULT, and nothing is done', () => {
  const end = 2 * PAGE;
  const fs = book([1, 2, 3]);
  const written = [];
  run((m) => {
    const { call } = m;
    const fd = m.open(3, 'book');
    const out = m.open(4, 'copy', { flags: 1, rights: READ | WRITE });
    const good = m.vector(1000, 1);
    const before = m.bytes.slice();
    const fault = Errno.fault;
    for (const bad of [end - 3, end, end + 8, 0x7fffffff, -1, -8, -2147483648]) {
      assert.equal(call.fd_read(fd, ...good, bad), fault);
      assert.equal(call.fd_read(fd, bad, 1, 64), fault);
      assert.equal(call.fd_pread(fd, ...good, 0n, bad), fault);
      assert.equal(call.fd_write(out, ...good, bad), fault);
      assert.equal(call.fd_write(1, ...good, bad), fault);
      assert.equal(call.fd_pwrite(out, ...good, 0n, bad), fault);
      assert.equal(call.fd_seek(fd, 1n, 0, bad), fault);
      assert.equal(call.fd_fdstat_get(fd, bad), fault);
      assert.equal(call.fd_filestat_get(fd, bad), fault);
      assert.equal(call.fd_prestat_get(3, bad), fault);
      assert.equal(call.fd_prestat_dir_name(3, bad, 4), fault);
      assert.equal(call.path_filestat_get(3, 0, bad, 4, 64), fault);
      assert.equal(call.path_filestat_get(3, 0, ...m.path('book'), bad), fault);
      assert.equal(call.path_open(4, 0, ...m.path('new'), 1, WRITE, 0n, 0, bad), fault);
      assert.equal(call.path_rename(4, bad, 4, 4, 512, 3), fault);
      assert.equal(call.path_unlink_file(4, bad, 4), fault);
      assert.equal(call.args_sizes_get(64, bad), fault);
      assert.equal(call.args_get(bad, 64), fault);
      assert.equal(call.args_get(64, bad), fault);
      assert.equal(call.clock_time_get(0, 0n, bad), fault);
      assert.equal(call.clock_res_get(0, bad), fault);
      assert.equal(call.random_get(bad, 8), fault);
    }
    assert.equal(call.random_get(0, -1), fault);
    // the second of two buffers is wrong: the first must not be filled either
    m.vector(1000, 1);
    m.vector(end - 1, 2, 264);
    assert.equal(call.fd_read(fd, 256, 2, 64), fault);
    assert.equal(call.fd_write(1, 256, 2, 64), fault);
    assert.equal(call.fd_write(out, 256, 2, 64), fault);
    assert.equal(m.bytes[1000], before[1000]);
    assert.equal(call.fd_tell(fd, 64), 0);
    assert.equal(m.view.getBigUint64(64, true), 0n);
    assert.equal(fs.outputChunks('new'), null, 'no file was made');
    // the very end of the memory is still inside
    assert.equal(call.fd_read(fd, ...m.vector(end - 3, 3), 64), 0);
    assert.deepEqual([...m.bytes.slice(end - 3)], [1, 2, 3]);
  }, { fs, stdout: (bytes) => written.push(bytes) });
  assert.deepEqual(written, []);
  assert.deepEqual(fs.outputChunks('copy'), []);
});

test('lists of buffers too long for the module itself are refused', () => {
  run((m) => {
    const fd = m.open(3, 'book');
    assert.equal(m.call.fd_read(fd, 0, 1025, 64), Errno.inval);
    assert.equal(m.call.fd_read(fd, 0, -1, 64), Errno.inval);
    // one buffer named a thousand times adds up to more than an i32
    m.bytes.fill(0);
    for (let index = 0; index < 1024; index += 1) m.vector(0, 40 * PAGE, 8 * index);
    assert.equal(m.call.fd_write(1, 0, 1024, 64), Errno.inval);
  }, { fs: book([1]), pages: 40 });
});

test('the memory is looked up again after it grows', () => {
  run((m) => {
    const fd = m.open(3, 'book');
    m.memory.grow(1);
    assert.equal(m.call.fd_pread(fd, ...m.vector(2 * PAGE + 5, 3), 0n, 64), 0);
    assert.deepEqual([...m.bytes.slice(2 * PAGE + 5, 2 * PAGE + 8)], [7, 8, 9]);
  }, { fs: book([7, 8, 9]) });
});

test('the copy: written, corrected, cut, renamed over, read back', () => {
  const fs = new MemFs();
  run((m) => {
    const { call } = m;
    const fd = m.open(4, 'temporary', { flags: 1 | 4, rights: READ | WRITE });
    m.bytes.set([1, 2, 3, 4], 1000);
    assert.equal(call.fd_write(fd, ...m.vector(1000, 4), 64), 0);
    assert.equal(call.fd_write(fd, ...m.vector(1000, 2), 64), 0);
    assert.equal(call.fd_pwrite(fd, ...m.vector(1003, 1), 0n, 64), 0);
    assert.equal(call.fd_filestat_set_size(fd, 5n), 0);
    assert.equal(call.fd_filestat_set_size(fd, 1n << 50n), Errno.nospc);
    assert.equal(call.fd_filestat_set_size(fd, -1n), Errno.inval);
    assert.equal(call.fd_sync(fd), 0);
    assert.equal(call.path_rename(4, ...m.path('temporary'), 4, ...m.path('copy', 700)), 0);
    assert.equal(call.fd_filestat_get(fd, 800), 0);
    assert.equal(m.view.getUint8(816), 4);
    assert.equal(m.view.getBigUint64(824, true), 1n);
    assert.equal(m.view.getBigUint64(832, true), 5n);
    assert.equal(call.path_unlink_file(4, ...m.path('temporary')), Errno.noent);
    assert.equal(call.fd_close(fd), 0);
    assert.equal(call.fd_close(fd), Errno.badf);

    const more = m.open(4, 'copy', { rights: WRITE, fdflags: 1 });
    assert.equal(more, fd, 'the lowest free number');
    assert.equal(call.fd_write(more, ...m.vector(1001, 1), 64), 0);
    assert.equal(call.fd_read(more, ...m.vector(1001, 1), 64), Errno.badf);
    assert.equal(m.open(4, 'copy', { flags: 1 | 4, rights: WRITE }), -Errno.exist);
  }, { fs });
  assert.deepEqual(fs.outputChunks('copy').map((chunk) => [...chunk]), [[4, 2, 3, 4, 1, 2]]);
});

test('the workbook is only for reading through the table too', () => {
  const fs = book([1, 2, 3]);
  run((m) => {
    const { call } = m;
    for (const rights of [WRITE, READ | WRITE, 1n << 22n, 1n << 8n]) {
      assert.equal(m.open(3, 'book', { rights }), -Errno.rofs);
    }
    const fd = m.open(3, 'book');
    assert.equal(call.fd_write(fd, ...m.vector(1000, 1), 64), Errno.badf);
    assert.equal(call.fd_pwrite(fd, ...m.vector(1000, 1), 0n, 64), Errno.badf);
    assert.equal(call.fd_filestat_set_size(fd, 0n), Errno.badf);
    assert.equal(call.path_unlink_file(3, ...m.path('book')), Errno.rofs);
    assert.equal(call.path_rename(3, ...m.path('book'), 4, ...m.path('x', 700)), Errno.rofs);
    assert.equal(call.fd_fdstat_get(fd, 800), 0);
    assert.equal(m.view.getUint8(800), 4);
    assert.equal(m.view.getBigUint64(808, true) & WRITE, 0n);
  }, { fs });
  assert.equal(fs.input.files.get('book').size, 3n);
});

test('wrong descriptors, wrong kinds and too many open files', () => {
  run((m) => {
    const { call } = m;
    const fd = m.open(3, 'book');
    for (const bad of [99, -1]) {
      assert.equal(call.fd_read(bad, ...m.vector(1000, 1), 64), Errno.badf);
      assert.equal(call.fd_close(bad), Errno.badf);
      assert.equal(call.fd_fdstat_get(bad, 64), Errno.badf);
    }
    assert.equal(call.path_filestat_get(fd, 0, ...m.path('book'), 64), Errno.notdir);
    assert.equal(call.path_filestat_get(1, 0, ...m.path('book'), 64), Errno.notdir);
    assert.equal(call.fd_read(3, ...m.vector(1000, 1), 64), Errno.isdir);
    assert.equal(call.fd_write(3, ...m.vector(1000, 1), 64), Errno.badf);
    assert.equal(call.fd_write(0, ...m.vector(1000, 1), 64), Errno.badf);
    assert.equal(call.fd_read(1, ...m.vector(1000, 1), 64), Errno.badf);
    assert.equal(call.fd_read(0, ...m.vector(1000, 1), 64), 0);
    assert.equal(m.view.getUint32(64, true), 0);
    m.bytes.set([0xff, 0xfe], 512);
    assert.equal(call.path_filestat_get(3, 0, 512, 2, 64), Errno.ilseq);
    assert.equal(call.path_filestat_get(3, 0, 512, 5000, 64), Errno.nametoolong);
    let last = fd;
    for (let count = 0; count < 300 && last >= 0; count += 1) last = m.open(3, 'book');
    assert.equal(last, -Errno.mfile);
  }, { fs: book([1]) });
});

test('the streams get copies of what is written, in pieces', () => {
  const pieces = [];
  run((m) => {
    m.bytes.set([1, 2, 3], 1000);
    assert.equal(m.call.fd_write(1, ...m.vector(1000, 3), 64), 0);
    m.bytes.fill(0, 1000, 1003);
    assert.equal(m.call.fd_write(1, ...m.vector(0, 20 * PAGE), 64), 0);
    assert.equal(m.view.getUint32(64, true), 1 << 20, 'a short write: the module goes on from there');
  }, { pages: 20, stdout: (bytes) => pieces.push(bytes) });
  assert.deepEqual([...pieces[0]], [1, 2, 3]);
  assert.equal(pieces[1].length, 1 << 20);
});

test('clocks and random numbers', () => {
  run((m) => {
    assert.equal(m.call.clock_time_get(0, 0n, 64), 0);
    const seconds = Number(m.view.getBigUint64(64, true) / 1_000_000_000n);
    assert.ok(Math.abs(seconds - Date.now() / 1000) < 5);
    m.call.clock_time_get(1, 0n, 64);
    const first = m.view.getBigUint64(64, true);
    m.call.clock_time_get(1, 0n, 64);
    assert.ok(m.view.getBigUint64(64, true) >= first);
    assert.equal(m.call.clock_time_get(7, 0n, 64), Errno.inval);
    // more than `getRandomValues` gives at once
    assert.equal(m.call.random_get(PAGE - 1, 2 * PAGE + 1), 0);
    const tail = m.bytes.slice(-64);
    assert.ok(tail.some((byte) => byte !== 0));
    assert.equal(m.bytes[PAGE - 2], 0);
  }, { pages: 3 });
});

test('a call that is not supported is ENOSYS and is written down', () => {
  const { wasi } = run((m) => {
    assert.equal(m.call.path_symlink(0, 0, 0, 0, 0), Errno.nosys);
    assert.equal(m.call.path_symlink(0, 0, 0, 0, 0), Errno.nosys);
    assert.equal(m.call.poll_oneoff(0, 0, 0, 0), Errno.nosys);
  });
  assert.deepEqual([...wasi.unsupported], [['path_symlink', 2], ['poll_oneoff', 1]]);
});

test('proc_exit ends the run with its code; a trap and a failed sink are not hidden', () => {
  let after = false;
  const { code, wasi } = run((m) => { m.call.proc_exit(3); after = true; });
  assert.deepEqual([code, after], [3, false]);
  assert.equal(run(() => {}).code, 0);
  assert.throws(() => run(() => { throw new WebAssembly.RuntimeError('unreachable'); }), WebAssembly.RuntimeError);
  assert.throws(() => run((m) => m.call.fd_write(1, ...m.vector(0, 1), 64), {
    stdout: () => { throw new Error('sink'); },
  }), /sink/);
  const memory = new WebAssembly.Memory({ initial: 1 });
  assert.throws(() => wasi.start({ exports: { memory, _start() {} } }), /one run/);
  assert.throws(() => createWasi({ fs: new MemFs() }).start({ exports: { memory } }), TypeError);
  assert.throws(() => createWasi({ fs: new MemFs(), args: ['a\0b'] }), TypeError);
});

test('the files of the worker name no network, storage, page or Node', () => {
  for (const name of ['memfs.js', 'wasi.js']) {
    const source = readFileSync(new URL(`../src/worker/${name}`, import.meta.url), 'utf8');
    const code = source.replace(/\/\*[\s\S]*?\*\/|\/\/.*$/gm, '');
    const found = code.match(
      /\b(fetch|XMLHttpRequest|WebSocket|EventSource|WebTransport|importScripts|indexedDB|caches|localStorage|sessionStorage|navigator|document|window|Office|postMessage|eval|Function|process|require|Buffer)\b|\bimport\s*\(/g);
    assert.equal(found, null, name);
    for (const [, from] of code.matchAll(/\bfrom '([^']+)'/g)) assert.equal(from, './memfs.js');
  }
});
