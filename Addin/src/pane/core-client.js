// The way from the pane to the core: a new Worker for every request, ended after it, so that the memory of the module
// goes back (design 9.1, sections 3 and 8). What the Worker says is data from a stranger: the workbook it read came
// from anyone. Its answer is measured, timed and checked before a screen or the clean-up sees it.

/** Silence, and the whole run however much the core talks. */
const LIMITS = Object.freeze({ silenceMs: 60_000, totalMs: 600_000, answerBytes: 32 << 20, messages: 20_000 });
const MODULE_BYTES = 64 << 20;
const PIECE_BYTES = 4 << 20;

/**
 * Why there is no answer. `code`:
 * - `load`: the module did not come, is not the one of this version, or the Worker did not start;
 * - `crashed`: the module stopped half way;
 * - `outOfMemory`: there was no memory for it, or it fell with more than a half of what it may have;
 * - `silent`: it said nothing in time or took too long;
 * - `badAnswer`: what it said is not an answer of the core;
 * - `stopped`: the signal was aborted.
 * An error of a source (`BookReadError`) comes as it is.
 */
export class CoreError extends Error {
  /** @param {string} code @param {string} detail for a log, not for the screen */
  constructor(code, detail) {
    super(detail);
    this.name = 'CoreError';
    this.code = code;
  }
}

// MARK: loading

/**
 * Loads and compiles the module and the text of the Worker, once for the life of the pane. The sum catches an old copy
 * of a cache, not a break-in: it comes from the same site.
 * @param {{moduleURL: string, moduleSHA256: string, workerURL: string, signal?: AbortSignal, fetch?: typeof fetch}} options
 * @returns {Promise<{module: WebAssembly.Module, workerSource: string}>}
 */
export async function loadCore({ moduleURL, moduleSHA256, workerURL, signal, fetch = (...rest) => globalThis.fetch(...rest) }) {
  const get = async (url) => {
    const answer = await fetch(url, { credentials: 'omit', redirect: 'error', signal });
    if (!answer.ok) throw new Error(`HTTP ${answer.status}`);
    return answer;
  };
  try {
    const [bytes, workerSource] = await Promise.all([
      get(moduleURL).then((answer) => answer.arrayBuffer()), get(workerURL).then((answer) => answer.text()),
    ]);
    if (bytes.byteLength > MODULE_BYTES) throw new Error('the module is too large');
    const sum = [...new Uint8Array(await crypto.subtle.digest('SHA-256', bytes))].map((byte) => byte.toString(16).padStart(2, '0')).join('');
    if (sum !== moduleSHA256.toLowerCase()) throw new Error('the module is not the one of this version');
    const module = await WebAssembly.compile(bytes);
    signal?.throwIfAborted();
    return { module, workerSource };
  } catch (error) {
    if (signal?.aborted) throw new CoreError('stopped', 'stopped');
    throw new CoreError('load', String(error?.message ?? error));
  }
}

/** From a `blob:` the Worker lives under the policy of the page (probe A1); from an address it would have its own. */
function spawnFromBlob(source) {
  const url = URL.createObjectURL(new Blob([source], { type: 'text/javascript' }));
  let worker;
  try { worker = new Worker(url); } catch (error) {
    URL.revokeObjectURL(url);
    throw error;
  }
  return { worker, release: () => URL.revokeObjectURL(url) };
}

// MARK: the Worker of one request

/** One Worker: what it says is waited for by one waiter at a time, its end ends every wait. */
class Session {
  #worker;
  #release;
  #waiter = null;
  #end = null; // the error that ended it
  #onEnd;
  #onProgress;
  #limits;
  #messages = 0;
  #total;

  constructor({ spawn, source, limits, onProgress, onEnd }) {
    this.#limits = limits;
    this.#onProgress = onProgress;
    this.#onEnd = onEnd;
    try {
      ({ worker: this.#worker, release: this.#release } = spawn(source));
    } catch (error) {
      throw new CoreError('load', `no Worker: ${error?.name ?? 'Error'}`);
    }
    this.#worker.onmessage = ({ data }) => this.#hear(data);
    this.#worker.onmessageerror = () => this.end(new CoreError('badAnswer', 'a message that cannot be read'));
    this.#worker.onerror = (event) => {
      event?.preventDefault?.();
      this.end(new CoreError('crashed', 'the Worker failed'));
    };
    this.#total = setTimeout(() => this.end(new CoreError('silent', 'the request took too long')), limits.totalMs);
  }

  /** What ended it, null while it lives. */
  get error() { return this.#end; }

  /** Waits for a message of this type. Progress is not one, but it proves that the core is alive. */
  expect(type) {
    if (this.#end) return Promise.reject(this.#end);
    return new Promise((resolve, reject) => {
      this.#waiter = { type, resolve, reject, timer: 0 };
      this.#listen();
    });
  }

  post(message, transfer = []) {
    if (this.#end) throw this.#end;
    this.#worker.postMessage(message, transfer);
  }

  /** The Worker is gone after this, with the module, its memory and its copy of the workbook. */
  end(error) {
    if (this.#end) return;
    this.#end = error;
    clearTimeout(this.#total);
    this.#worker.onmessage = null;
    this.#worker.terminate();
    this.#release?.();
    if (this.#waiter) {
      clearTimeout(this.#waiter.timer);
      this.#waiter.reject(error);
      this.#waiter = null;
    }
    this.#onEnd(error);
  }

  #listen() {
    clearTimeout(this.#waiter.timer);
    this.#waiter.timer = setTimeout(
      () => this.end(new CoreError('silent', `nothing from the core for ${this.#limits.silenceMs} ms`)), this.#limits.silenceMs);
  }

  #hear(data) {
    if (this.#end) return;
    this.#messages += 1;
    if (this.#messages > this.#limits.messages) return this.end(new CoreError('badAnswer', 'too many messages'));
    if (data?.type === 'progress') {
      const step = progressOf(data.line);
      if (step === null || !this.#waiter) return undefined;
      this.#listen();
      return this.#onProgress(step);
    }
    if (data?.type === 'failed') {
      const isMemory = ['RangeError', 'OutOfMemory'].includes(data.name); // the second: `hasRoom` of the Worker
      return this.end(new CoreError(isMemory ? 'outOfMemory' : 'crashed', `the core failed: ${String(data.name).slice(0, 40)}`));
    }
    if (!this.#waiter || data?.type !== this.#waiter.type) return this.end(new CoreError('badAnswer', 'a message out of turn'));
    const { resolve, timer } = this.#waiter;
    clearTimeout(timer);
    this.#waiter = null;
    return resolve(data);
  }
}

/** `{"phase":"module","done":3,"total":10}` or null. */
function progressOf(line) {
  if (typeof line !== 'string' || line.length > 1_000) return null;
  let step;
  try { step = JSON.parse(line); } catch { return null; }
  const isCount = (value) => Number.isSafeInteger(value) && value >= 0;
  if (step === null || typeof step !== 'object' || !/^[\w.-]{1,40}$/.test(step.phase)) return null;
  if (!isCount(step.done) || !isCount(step.total) || step.done > step.total) return null;
  return { phase: step.phase, done: step.done, total: step.total };
}

// MARK: requests

/**
 * A workbook for the core: a Blob the page keeps, which stays whole, or a function that gives the bytes away as they
 * come: `(give, signal) => readBook({ …, onChunk: give, signal })`.
 * @typedef {Blob | ((give: (bytes: Uint8Array) => void, signal: AbortSignal) => Promise<any>)} Source
 */

export class CoreClient {
  #core;
  #spawn;
  #limits;
  #isBusy = false;

  /**
   * @param {{module: WebAssembly.Module, workerSource: string}} core of `loadCore`
   * @param {{spawn?: (source: string) => {worker: Worker, release?: () => void}, limits?: Partial<typeof LIMITS>}} [options]
   */
  constructor(core, { spawn = spawnFromBlob, limits = {} } = {}) {
    this.#core = core;
    this.#spawn = spawn;
    this.#limits = { ...LIMITS, ...limits };
  }

  /**
   * The health of a workbook and what can be removed.
   * @param {{book: Source, extension: string | null, language: 'en' | 'ru', onProgress?: (step: {phase: string, done: number, total: number}) => void, signal?: AbortSignal}} options
   * @returns {Promise<{report: object, read: any}>} `read` is what the source `book` returned
   */
  async examine({ book, extension, language, onProgress, signal }) {
    const { report, read } = await this.#ask({ schema: 1, want: 'panel', extension, language }, { book }, checkPanelReport, { onProgress, signal });
    return { report, read: read.book };
  }

  /**
   * What became of the workbook after the clean-up. Empty tasks ask whether two exports are the same workbook: their
   * bytes always differ.
   * @param {{before: Source, book: Source, tasks?: {names: object[], styles: string[], rows: object[]}, language: 'en' | 'ru', onProgress?: Function, signal?: AbortSignal}} options
   * @returns {Promise<{report: object, read: any}>}
   */
  async compare({ before, book, tasks = { names: [], styles: [], rows: [] }, language, onProgress, signal }) {
    const { report, read } = await this.#ask({ schema: 1, want: 'check', language, tasks }, { before, book }, checkCheckReport, { onProgress, signal });
    return { report, read: read.book };
  }

  /**
   * The Worker starts while Excel still reads. However this ends, the Worker is gone and every source has finished, so
   * the file of Excel is closed.
   */
  async #ask(request, sources, check, { onProgress = () => {}, signal } = {}) {
    if (this.#isBusy) throw new Error('one request at a time');
    if (signal?.aborted) throw new CoreError('stopped', 'stopped');
    this.#isBusy = true;
    const reading = new AbortController();
    let session = null;
    const stop = () => session?.end(new CoreError('stopped', 'stopped'));
    signal?.addEventListener('abort', stop, { once: true });
    try {
      session = new Session({
        spawn: this.#spawn, source: this.#core.workerSource, limits: this.#limits, onProgress, onEnd: () => reading.abort(),
      });
      const read = await this.#send(session, request, sources, reading.signal);
      const waiting = session.expect('done');
      session.post({ type: 'run' });
      const answer = readAnswer(await waiting, this.#limits.answerBytes);
      session.end(new CoreError('stopped', 'done')); // before the text is taken apart: two large things less at once
      return { report: check(answer), read };
    } finally {
      signal?.removeEventListener('abort', stop);
      session?.end(new CoreError('stopped', 'done'));
      this.#isBusy = false;
    }
  }

  async #send(session, request, sources, signal) {
    const ready = session.expect('ready').then(({ stillThere }) => {
      if (!Array.isArray(stillThere) || stillThere.length > 0) throw new CoreError('load', 'the Worker still has the network');
      session.post({
        type: 'start', module: this.#core.module, request: JSON.stringify(request), inputs: Object.keys(sources),
        answerLimit: this.#limits.answerBytes,
      });
    }).catch((error) => session.end(error instanceof CoreError ? error : new CoreError('load', `the module was not taken: ${error?.name}`)));
    const read = {};
    for (const [file, source] of Object.entries(sources)) {
      const give = async (bytes) => {
        await ready; // not a byte before the Worker has lost the network
        session.post({ type: 'chunk', file, bytes }, [bytes.buffer]);
      };
      try {
        read[file] = source instanceof Blob ? await giveBlob(source, give, signal) : await source(give, signal);
      } catch (error) {
        throw session.error ?? error; // a Worker that failed stops the source: its own error says more
      }
    }
    await ready;
    if (session.error) throw session.error;
    return read;
  }
}

async function giveBlob(blob, give, signal) {
  for (let at = 0; at < blob.size; at += PIECE_BYTES) {
    if (signal.aborted) throw new CoreError('stopped', 'stopped');
    await give(new Uint8Array(await blob.slice(at, at + PIECE_BYTES).arrayBuffer()));
  }
}

// MARK: the answer

const bad = (what) => new CoreError('badAnswer', what);

function readAnswer({ code, size, parts }, limit) {
  if (!Number.isInteger(code)) throw bad('no exit code');
  if (code !== 0) throw new CoreError('crashed', `the core ended with ${code}`);
  if (!Number.isSafeInteger(size) || size <= 0) throw bad('no answer');
  if (size > limit) throw bad('the answer is too large');
  if (!Array.isArray(parts) || !parts.every((part) => part instanceof Uint8Array)) throw bad('not bytes');
  if (parts.reduce((sum, part) => sum + part.length, 0) !== size) throw bad('not the whole answer');
  try {
    const decoder = new TextDecoder('utf-8', { fatal: true });
    const text = parts.map((part) => decoder.decode(part, { stream: true })).join('') + decoder.decode();
    return JSON.parse(text);
  } catch { throw bad('not JSON'); } // the text of the error could quote the workbook
}

// The shapes of section 3. A check takes a value and the path to it, and throws. Fields this version does not know are
// left in: the core may add some. They too are plain data of a bounded size, see `checkPlain`.
const MAX_TEXT = 32_768;
const MAX_LIST = 100_000;
const MAX_DEPTH = 12;
const MAX_VALUES = 2_000_000;
const LAST_ROW = 1_048_576;

const refuse = (path, what) => { throw bad(`${path}: ${what}`); };
const text = (value, path) => { if (typeof value !== 'string') refuse(path, 'no text'); };
const filled = (value, path) => { if (typeof value !== 'string' || value === '') refuse(path, 'no text'); };
const flag = (value, path) => { if (typeof value !== 'boolean') refuse(path, 'no flag'); };
const count = (value, path) => { if (!Number.isSafeInteger(value) || value < 0) refuse(path, 'no count'); };
const row = (value, path) => { if (!Number.isSafeInteger(value) || value < 1 || value > LAST_ROW) refuse(path, 'no row'); };
const one = (...allowed) => (value, path) => { if (!allowed.includes(value)) refuse(path, 'an unknown value'); };
const maybe = (check) => (value, path) => { if (value !== undefined && value !== null) check(value, path); }; // Swift leaves nil out
const list = (check, limit = MAX_LIST) => (value, path) => {
  if (!Array.isArray(value)) refuse(path, 'no list');
  if (value.length > limit) refuse(path, 'too long');
  value.forEach((item) => check(item, `${path}[]`));
};
const shape = (fields) => (value, path) => {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) refuse(path, 'no object');
  for (const [name, check] of Object.entries(fields)) check(Object.hasOwn(value, name) ? value[name] : undefined, `${path}.${name}`);
};

const place = shape({ text, sheet: maybe(filled), address: maybe(filled), visibility: maybe(one('visible', 'hidden', 'veryHidden')) });
const rows = (value, path) => {
  shape({ sheet: filled, first: row, last: row })(value, path);
  if (value.first > value.last) refuse(path, 'the last row is before the first');
};
const tasks = shape({
  names: list(shape({ name: filled, sheet: maybe(filled), isHidden: flag }), 100_000),
  styles: list(filled, 65_000),
  rows: list(rows),
});

const treatmentId = (value, path) => { if (typeof value !== 'string' || !/^[A-Z]+-\d+(\.\w+)*$/.test(value)) refuse(path, 'no id'); };

const panelReport = shape({
  schema: one(1),
  health: shape({ kind: one('healthy', 'canHeal', 'attention', 'onlyApp', 'refused'), title: filled, text }),
  totals: list(shape({}), 100),
  links: list(shape({ places: list(place), morePlaces: count })),
  moreLinks: maybe(count),
  protectedSheets: list(filled),
  onlyApp: list(filled, 1_000),
  problems: list(shape({ title: filled, places: list(place), morePlaces: count })),
  unchecked: list(filled),
  treatments: list(shape({
    id: treatmentId, title: filled, warnings: list(text, 100), isTickedByDefault: flag, before: count, removed: count, isUndoable: flag, tasks,
  }), 100),
  together: maybe(list(shape({ needs: list(treatmentId, 10), tasks }), 100)),
  opening: one('fine', 'namesToBlame', 'otherReasons'),
});

const counts = shape({ names: count, styles: count, rows: count });
const checkReport = shape({
  schema: one(1),
  result: one('asPlanned', 'recalculated', 'partlyDone', 'different', 'failed'),
  account: one('exact', 'numbers', 'unknown'),
  removed: maybe(counts),
  notRemoved: maybe(tasks),
  notRemovedCounts: maybe(counts),
  recalculated: count,
  differences: list(place, 100),
  moreDifferences: count,
  linksGone: maybe(count),
});

/** Bounds of the whole answer, the unknown fields included. */
function checkPlain(root) {
  let left = MAX_VALUES;
  const visit = (value, depth) => {
    left -= 1;
    if (left < 0) throw bad('too many values');
    if (typeof value === 'string' && value.length > MAX_TEXT) throw bad('a text is too long');
    if (value === null || typeof value !== 'object') return;
    if (depth === MAX_DEPTH) throw bad('too deep');
    for (const key of Object.keys(value)) {
      if (key === '__proto__') throw bad('a strange field');
      visit(value[key], depth + 1);
    }
  };
  visit(root, 0);
}

/** @param {unknown} answer @returns {object} the same answer, if it is a `PanelReport` */
export function checkPanelReport(answer) {
  checkPlain(answer);
  panelReport(answer, 'report');
  const { treatments } = answer;
  if (new Set(treatments.map(({ id }) => id)).size !== treatments.length) refuse('report.treatments', 'the same id twice');
  if (answer.health.kind === 'healthy' && (answer.unchecked.length > 0 || treatments.length > 0 || answer.together?.length > 0)) refuse('report.health', 'healthy, but');
  if (answer.health.kind === 'refused' && (treatments.length > 0 || answer.together?.length > 0)) refuse('report.health', 'refused, but');
  return answer;
}

/**
 * `account` says what is known of the things asked for. `exact`: `removed` and every one that is left, by name. `numbers`:
 * only how many. `unknown`: neither, and that is an answer too, of a comparison that failed or found something else.
 * @param {unknown} answer
 * @returns {object} the same answer, if it is a `CheckReport` whose fields agree
 */
export function checkCheckReport(answer) {
  checkPlain(answer);
  checkReport(answer, 'report');
  // "All as planned" beside a difference: the word is not to be believed, so there is no answer
  const isClean = answer.differences.length === 0 && answer.moreDifferences === 0;
  const isGood = answer.result !== 'different' && answer.result !== 'failed';
  if (isGood && !isClean) refuse('report.result', 'there are differences');

  const { account, removed, notRemoved, notRemovedCounts: left } = answer;
  if (account === 'unknown') {
    if (isGood) refuse('report.result', 'nothing is known of what was asked for');
    return answer;
  }
  if (answer.result === 'failed') refuse('report.result', 'failed, but the numbers are known');
  if (!removed || !left) refuse('report.account', 'no numbers');
  const isAll = left.names + left.styles + left.rows === 0;
  if (isGood && isAll !== (answer.result !== 'partlyDone')) refuse('report.result', 'not what the numbers say');
  if (account === 'exact') {
    if (!notRemoved) refuse('report.account', 'no list');
    const rowCount = notRemoved.rows.reduce((sum, { first, last }) => sum + last - first + 1, 0);
    if (notRemoved.names.length !== left.names || notRemoved.styles.length !== left.styles || rowCount !== left.rows) refuse('report.notRemoved', 'another number');
  }
  return answer;
}
