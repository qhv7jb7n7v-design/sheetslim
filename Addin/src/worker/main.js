// The Worker of the pane: one run of the core over one request, then the page ends it (design 9.1, sections 3, 8, 9).
// It is started from a `blob:`, where there are no modules: the build joins memfs.js, wasi.js and this file into one
// script and takes the import and export words away. So every import here stays on a line of its own.
import { MemFs } from './memfs.js';
import { createWasi } from './wasi.js';

const NETWORK = [
  'fetch', 'XMLHttpRequest', 'WebSocket', 'WebSocketStream', 'EventSource', 'WebTransport', 'importScripts',
  'RTCPeerConnection', 'BroadcastChannel', 'Worker', 'SharedWorker', 'indexedDB', 'caches', 'cookieStore', 'FontFace', 'Notification',
];
const MAX_EVENTS = 10_000;
const MAX_LINE = 1_000;
const HALF_BYTES = 512 << 20; // of what the module may have: `--max-memory` of Tools/build-wasm.sh
const SOME_PAGES = (16 << 20) / 65_536;

/**
 * Takes away what could carry the workbook out of the pane, from the global object and all it inherits from. The policy
 * of the page forbids the same; this is the second lock. `import()` is syntax and stays: only the policy stops it.
 * @returns {string[]} what is still there; not empty: the page gives this Worker no workbook
 */
function lockdown() {
  for (let holder = self; holder && holder !== Object.prototype; holder = Object.getPrototypeOf(holder)) {
    for (const name of NETWORK) {
      if (!Object.prototype.hasOwnProperty.call(holder, name)) continue;
      try { delete holder[name]; } catch { /* seen below */ }
      if (!(name in holder)) continue;
      try {
        Object.defineProperty(holder, name, { value: undefined, writable: false, configurable: false });
      } catch { /* seen below */ }
    }
  }
  return NETWORK.filter((name) => self[name] !== undefined);
}

// First of all, before any message: neither the module nor a byte of the workbook has come yet.
const stillThere = lockdown();

/** Splits the output into lines and hands on those that may be progress. The page decides what they are worth. */
function progressLines() {
  const decoder = new TextDecoder();
  let rest = '';
  let sent = 0;
  let isTooLong = false;
  return (piece) => {
    const lines = (rest + decoder.decode(piece, { stream: true })).split('\n');
    rest = lines.pop();
    for (const line of lines) {
      if (!isTooLong && line !== '' && line.length <= MAX_LINE && sent < MAX_EVENTS) {
        sent += 1;
        self.postMessage({ type: 'progress', line });
      }
      isTooLong = false;
    }
    if (rest.length > MAX_LINE) { // the rest of this line is not kept
      rest = '';
      isTooLong = true;
    }
  };
}

/** @type {{fs: MemFs, files: Map<string, import('./memfs.js').InputFile>, module: WebAssembly.Module, answerLimit: number} | null} */
let work = null;

function start({ module, request, inputs, answerLimit }) {
  if (work !== null) throw new Error('one Worker serves one request');
  const fs = new MemFs();
  fs.addInput('request.json', [new TextEncoder().encode(request)]);
  work = { fs, files: new Map(inputs.map((name) => [name, fs.addInput(name)])), module, answerLimit };
}

/**
 * The core that gets no memory falls like the core with any other fault: `RuntimeError: unreachable`, and how much it
 * asked for last nobody can see. A list that grows asks for twice its size, so it is refused long before the limit: a
 * real fall came at 780 MB. An ordinary workbook takes less than 100 MB. So more than a half taken counts as "no memory",
 * and so does a system that gives not even a little more. The Worker is over either way.
 */
function hasRoom({ exports: { memory } }) {
  if (memory.buffer.byteLength > HALF_BYTES) return false;
  try { memory.grow(SOME_PAGES); } catch { return false; }
  return true;
}

async function run() {
  const { fs, module, answerLimit } = work;
  const wasi = createWasi({ fs, args: ['xlcore'], stdout: progressLines() });
  const instance = await WebAssembly.instantiate(module, wasi.imports);
  let code;
  try { code = wasi.start(instance); } catch (error) {
    if (error instanceof WebAssembly.RuntimeError && !hasRoom(instance)) return fail({ name: 'OutOfMemory' });
    throw error;
  }
  const chunks = code === 0 ? fs.outputChunks('response.json') ?? [] : [];
  const size = chunks.reduce((sum, chunk) => sum + chunk.length, 0);
  const parts = size > answerLimit ? [] : chunks.map((chunk) => chunk.slice());
  self.postMessage({
    type: 'done', code, size, parts,
    memoryBytes: instance.exports.memory.buffer.byteLength,
    unsupported: [...wasi.unsupported.keys()],
  }, parts.map((part) => part.buffer));
}

// The name only: a message of the module could hold a piece of the workbook.
const fail = (error) => self.postMessage({ type: 'failed', name: String(error?.name ?? 'Error') });

self.onmessage = async ({ data }) => {
  try {
    if (data.type === 'start') start(data);
    else if (data.type === 'chunk') work.files.get(data.file).append(data.bytes);
    else if (data.type === 'run') await run();
  } catch (error) {
    fail(error);
  }
};

self.postMessage({ type: 'ready', stillThere });
