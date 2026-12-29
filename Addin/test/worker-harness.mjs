// A Worker of the browser over a thread of Node, and small modules in place of the core.
import { readFileSync } from 'node:fs';
import { Worker } from 'node:worker_threads';

const text = (name) => readFileSync(new URL(`../src/worker/${name}`, import.meta.url), 'utf8');
const plain = (source) => source.replace(/^import .*$/gm, '').replace(/^export /gm, '');

/** The three files as one script, as the build joins them. `between` stands before main.js. */
export function workerSource(between = '') {
  return `"use strict";(()=>{\n${plain(text('memfs.js'))}\n${plain(text('wasi.js'))}\n${between}\n${plain(text('main.js'))}\n})();`;
}

/** What a Worker of a browser has and a thread of Node has not. */
const PRELUDE = `
  const { parentPort } = require('node:worker_threads');
  globalThis.self = globalThis;
  self.postMessage = (message, transfer) => parentPort.postMessage(message, transfer);
  Object.getPrototypeOf(globalThis).importScripts = () => {}; // inherited, as in a browser
  parentPort.on('message', (data) => self.onmessage({ data }));
`;

/** Counts the Workers that live. */
export function spawner({ prelude = '' } = {}) {
  const log = { started: 0, alive: 0, released: 0, threads: [] };
  const spawn = (source) => {
    const thread = new Worker(`${PRELUDE}\n${prelude}\n${source}`, { eval: true });
    log.started += 1;
    log.alive += 1;
    log.threads.push(new Promise((done) => { thread.on('exit', () => { log.alive -= 1; done(); }); }));
    const worker = {
      postMessage: (message, transfer) => thread.postMessage(message, transfer),
      terminate: () => { thread.terminate(); },
    };
    thread.on('message', (data) => worker.onmessage?.({ data }));
    thread.on('messageerror', () => worker.onmessageerror?.({}));
    thread.on('error', (error) => worker.onerror?.(error));
    return { worker, release: () => { log.released += 1; } };
  };
  return { spawn, log };
}

// MARK: a module of a few steps. It has no logic of its own: its answer is the file it was told to copy.

const unsigned = (value) => {
  const bytes = [];
  do {
    const low = value & 0x7f;
    value >>>= 7;
    bytes.push(value ? low | 0x80 : low);
  } while (value);
  return bytes;
};
const signed = (value) => {
  const bytes = [];
  for (;;) {
    const low = value & 0x7f;
    value >>= 7;
    if ((value === 0 && !(low & 0x40)) || (value === -1 && low & 0x40)) return [...bytes, low];
    bytes.push(low | 0x80);
  }
};
const vector = (items) => [...unsigned(items.length), ...items.flat()];
const name = (value) => vector([...new TextEncoder().encode(value)].map((byte) => [byte]));
const section = (id, body) => [id, ...unsigned(body.length), ...body];
const [I32, I64] = [0x7f, 0x7e];
const num = (value) => [0x41, ...signed(value)];
const long = (value) => [0x42, ...signed(value)];
const call = (index) => [0x10, ...unsigned(index)];
const load = (at) => [...num(at), 0x28, 2, 0];
const store = (at, value) => [...num(at), ...value, 0x36, 2, 0];
const DROP = 0x1a;

const NAMES = { book: 0, before: 16, 'request.json': 32, 'response.json': 64 };
const [OPEN, READ, WRITE, EXIT] = [0, 1, 2, 3];
const [VECTOR, GOT, FILE, OUT, BUFFER, ROOM] = [128, 140, 144, 148, 1024, 60_000];
const open = (folder, file, flags, rights, at) => [
  ...num(folder), ...num(0), ...num(NAMES[file]), ...num(file.length), ...num(flags), ...long(rights), ...long(0), ...num(0), ...num(at),
  ...call(OPEN), DROP,
];

const STEPS = {
  /** Copies a file of `/in` to stdout or to the answer. */
  copy: (file, to) => [
    ...(to === 'stdout' ? store(OUT, num(1)) : open(4, 'response.json', 1, 64, OUT)),
    ...open(3, file, 0, 2, FILE),
    0x02, 0x40, 0x03, 0x40, // block, loop
    ...store(VECTOR, num(BUFFER)), ...store(VECTOR + 4, num(ROOM)),
    ...load(FILE), ...num(VECTOR), ...num(1), ...num(GOT), ...call(READ), DROP,
    ...load(GOT), 0x45, 0x0d, 1, // nothing more: out of the block
    ...store(VECTOR + 4, load(GOT)),
    ...load(OUT), ...num(VECTOR), ...num(1), ...num(GOT), ...call(WRITE), DROP,
    0x0c, 0, 0x0b, 0x0b,
  ],
  exit: (code) => [...num(code), ...call(EXIT)],
  trap: () => [0x00],
  grow: (pages) => [...num(pages), 0x40, 0, DROP],
  hang: () => [0x03, 0x40, 0x0c, 0, 0x0b],
  /** Says the first line of the file "before" for ever. */
  chatter: (length) => [
    ...open(3, 'before', 0, 2, FILE), ...store(VECTOR, num(BUFFER)), ...store(VECTOR + 4, num(length)),
    ...load(FILE), ...num(VECTOR), ...num(1), ...num(GOT), ...call(READ), DROP,
    0x03, 0x40, ...num(1), ...num(VECTOR), ...num(1), ...num(GOT), ...call(WRITE), DROP, 0x0c, 0, 0x0b,
  ],
};

/** @param {...[string, ...any]} steps for example `['copy', 'book', 'answer'], ['exit', 0]` */
export function moduleBytes(...steps) {
  const body = [0, ...steps.flatMap(([step, ...rest]) => STEPS[step](...rest)), 0x0b];
  const imported = (called, type) => [...name('wasi_snapshot_preview1'), ...name(called), 0, type];
  return Uint8Array.from([
    0, 0x61, 0x73, 0x6d, 1, 0, 0, 0,
    ...section(1, vector([
      [0x60, ...vector([[I32], [I32], [I32], [I32], [I32], [I64], [I64], [I32], [I32]]), ...vector([[I32]])],
      [0x60, ...vector([[I32], [I32], [I32], [I32]]), ...vector([[I32]])],
      [0x60, ...vector([[I32]]), 0],
      [0x60, 0, 0],
    ])),
    ...section(2, vector([imported('path_open', 0), imported('fd_read', 1), imported('fd_write', 1), imported('proc_exit', 2)])),
    ...section(3, vector([[3]])),
    ...section(5, vector([[1, 2, ...unsigned((1 << 30) / 65_536)]])),
    ...section(7, vector([[...name('memory'), 2, 0], [...name('_start'), 0, 4]])),
    ...section(10, vector([[...unsigned(body.length), ...body]])),
    ...section(11, vector(Object.entries(NAMES).map(([file, at]) => [0, ...num(at), 0x0b, ...name(file)]))),
  ]);
}

export const moduleOf = (...steps) => new WebAssembly.Module(moduleBytes(...steps));
