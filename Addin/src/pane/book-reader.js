// The open workbook as Excel exports it (design 9.1, sections 1 and 8). Nothing here changes the workbook but one mark,
// "not saved yet", and that one is only put back.
// There is no state between two calls, so two panes or two readings never mix.
import { Edits } from './heal-guard.js';

/** What is asked of Excel at a time. The last slice is shorter. */
export const SLICE_BYTES = 4 << 20;

/**
 * The largest export the pane takes, in bytes: what Excel hands over, not the file on the disk. The only place these
 * numbers live. Each is what was measured in Excel itself: on a Mac a workbook of 59.5 MB was checked and healed with
 * at most 1.3 GB in the pane (card A8, 1.5 GB is the line), on Windows one of 20 MB, which came as 24 149 882 bytes.
 */
export const BOOK_LIMITS = Object.freeze({ mac: 60_000_000, other: 25_000_000 });

/** @param {object} [office] Office.js; a platform it does not name gets the smaller limit */
export function bookLimit(office = globalThis.Office) {
  const mac = office?.PlatformType?.Mac;
  return mac !== undefined && office.context?.platform === mac ? BOOK_LIMITS.mac : BOOK_LIMITS.other;
}

const SILENCE_MS = 60_000;
const CLOSE_MS = 5_000;
const NAME_MS = 10_000;

/**
 * Why there is no workbook. `code`:
 * - `tooLarge`: more than the limit, nothing was read; `size` and `limit` are in bytes;
 * - `unavailable`: this Excel cannot hand over a file;
 * - `excel`: Excel refused, or what it handed over is not one whole file;
 * - `silent`: Excel did not answer in time;
 * - `stopped`: the signal was aborted.
 */
export class BookReadError extends Error {
  /** @param {string} code @param {string} detail for a log, not for the screen @param {object} [more] */
  constructor(code, detail, more = {}) {
    super(detail);
    this.name = 'BookReadError';
    this.code = code;
    Object.assign(this, more);
  }
}

/** Waits for `promise`, however it ends, but not longer than `limit`. */
function settled(promise, limit) {
  let timer;
  const late = new Promise((done) => { timer = setTimeout(done, limit); });
  return Promise.race([promise.then(() => {}, () => {}), late]).finally(() => clearTimeout(timer));
}

/** One call in the style of Office.js as a promise of its value. A second answer to the same call is not heard. */
function officeCall(start) {
  return new Promise((resolve, reject) => {
    const refuse = (name = 'an error', code = undefined) => {
      reject(new BookReadError('excel', `Excel answered ${name} (${code ?? 'no code'})`, { excelCode: code }));
    };
    try {
      start((answer) => {
        if (answer?.status === 'succeeded') resolve(answer.value);
        else refuse(answer?.error?.name, answer?.error?.code);
      });
    } catch (error) { refuse(error?.name, error?.code); }
  });
}

/** The same promise, unless the time is up or the person stops first. The call itself goes on: nothing can recall it. */
function whileWaiting(promise, limit, signal) {
  return new Promise((resolve, reject) => {
    const end = (settle, value) => {
      clearTimeout(timer);
      signal?.removeEventListener('abort', stop);
      settle(value);
    };
    const stop = () => end(reject, new BookReadError('stopped', 'stopped'));
    const timer = setTimeout(() => end(reject, new BookReadError('silent', `Excel was silent for ${limit} ms`)), limit);
    promise.then((value) => end(resolve, value), (error) => end(reject, error));
    if (signal?.aborted) stop();
    else signal?.addEventListener('abort', stop, { once: true });
  });
}

/**
 * The bytes of a slice in a buffer of our own. Excel for Mac hands over an array of numbers, several times the size of
 * the bytes (probe A1), so the slice lets go of it here, whatever else still holds the slice.
 */
function takeBytes(slice) {
  const data = slice?.data;
  let bytes;
  if (data instanceof ArrayBuffer || ArrayBuffer.isView(data)) {
    const from = data instanceof ArrayBuffer ? new Uint8Array(data) : new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
    bytes = from.slice();
  } else if (Array.isArray(data)) {
    bytes = new Uint8Array(data.length);
    for (let at = 0; at < data.length; at += 1) {
      const value = data[at];
      // anything else would be wrapped to a byte without a word
      if (!Number.isInteger(value) || value < 0 || value > 255) throw new BookReadError('excel', 'a slice is not bytes');
      bytes[at] = value;
    }
  } else throw new BookReadError('excel', 'a slice without data');
  try { slice.data = null; } catch { /* a frozen slice: it goes with the callback */ }
  return bytes;
}

async function digest(bytes) {
  return new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)).join();
}

// MARK: the mark "not saved yet"
//
// Excel for Windows takes its own export for a save and drops the mark (trial D0, Excel 2021). It would then close the
// workbook without a question, and every edit since the last save would be gone. So the mark is put back. A workbook that
// had none may have been edited while Excel was preparing the file, and that mark is dropped too: there Excel is listened
// to, and any doubt counts as an edit. Excel tells of cells, formats and sheets, not of charts, shapes or widths.

/** null: Excel does not say. */
async function isUnsaved(excel, waitMs) {
  try {
    const answer = await whileWaiting(excel.run(async (context) => {
      const { workbook } = context;
      workbook.load('isDirty');
      await context.sync();
      return workbook.isDirty;
    }), waitMs);
    return typeof answer === 'boolean' ? answer : null;
  } catch { return null; }
}

/**
 * Only if it is gone: a write costs the person their history of undo in Excel 2021. While a cell is being edited Excel
 * keeps the request and does it afterwards.
 */
function putBackUnsaved(excel) {
  return excel.run({ delayForCellEdit: true }, async (context) => {
    const { workbook } = context;
    workbook.load('isDirty');
    await context.sync();
    if (workbook.isDirty !== false) return;
    workbook.isDirty = true;
    await context.sync();
  });
}

/**
 * Reads the workbook once, slice by slice, each handed on before the next is asked for. The file of Excel is closed
 * before this settles, also after an error and a stop; if Excel is silent, not later than some seconds after, and a file
 * that opens later still is closed when it does.
 *
 * @param {object} options
 * @param {number} options.limit in bytes, from `bookLimit`; checked before the first slice
 * @param {(bytes: Uint8Array) => (void | Promise<void>)} [options.onChunk] owns the bytes and may give them away
 * @param {boolean} [options.keep] true: the result has the whole export as a Blob, the workbook "before"
 * @param {AbortSignal} [options.signal]
 * @param {object} [options.office] Office.js
 * @param {object} [options.excel] for the mark "not saved yet": it is after the reading what it was before
 * @param {number} [options.silenceMs] how long one answer of Excel may take
 * @param {number} [options.closeMs] how long the end waits for an unfinished call, and then for the closing
 * @returns {Promise<{size: number, blob: Blob | null, isClosed: boolean}>} `isClosed` false: Excel did not confirm it,
 *   the bytes are whole all the same, but it may refuse the next reading
 */
export async function readBook({
  limit, onChunk = () => {}, keep = false, signal, office = globalThis.Office, excel = globalThis.Excel, silenceMs = SILENCE_MS, closeMs = CLOSE_MS,
}) {
  if (!(limit > 0)) throw new TypeError('a limit is needed');
  if (signal?.aborted) throw new BookReadError('stopped', 'stopped');
  const source = office?.context?.document;
  if (typeof source?.getFileAsync !== 'function') throw new BookReadError('unavailable', 'no getFileAsync');

  // what Excel does not say counts as "not saved": a needless question on closing is better than lost work
  let mustAsk = Boolean(excel) && (await isUnsaved(excel, closeMs)) !== false;
  let isEdited = () => false;
  const listening = new AbortController();
  if (excel && !mustAsk) {
    try { isEdited = await new Edits().start(excel, { silenceMs: closeMs }, listening.signal); } catch { mustAsk = true; }
    // an edit between the first answer and the first event
    mustAsk ||= (await isUnsaved(excel, closeMs)) !== false;
  }
  const keepMark = async () => {
    if (!mustAsk && !isEdited()) return;
    for (let turn = 0; turn < 3; turn += 1) {
      try { return await putBackUnsaved(excel); } catch { /* once more */ }
    }
  };
  if (signal?.aborted) {
    listening.abort();
    throw new BookReadError('stopped', 'stopped');
  }

  let file = null;
  let pending = null; // the last call to Excel
  let wanted = true;
  let isClosed = false;
  const ask = (start) => {
    pending = officeCall(start);
    return whileWaiting(pending, silenceMs, signal);
  };
  const close = async (opened) => {
    const closing = officeCall((done) => opened.closeAsync(done)).then(() => { isClosed = true; });
    await settled(closing, closeMs);
  };

  const parts = [];
  let size = 0;
  try {
    file = await ask((done) => source.getFileAsync(office.FileType?.Compressed ?? 'compressed', { sliceSize: SLICE_BYTES }, (answer) => {
      // nobody waits any more: an open file would hold memory and one of the two places Excel has
      if (!wanted && answer?.status === 'succeeded') {
        mustAsk = Boolean(excel); // and nobody listens any more either
        close(answer.value).then(keepMark);
      }
      done(answer);
    }));
    // at once too: the pane may be closed while the slices come
    await settled(keepMark(), closeMs);
    size = await readSlices(file, { limit, onChunk, parts: keep ? parts : null, ask, signal });
  } finally {
    if (file === null && pending !== null) {
      // stopped or silent while the file was opening: a moment for it to come, so that it is closed before the end
      await settled(pending.then((opened) => { file = opened; }), closeMs);
    } else if (pending !== null) await settled(pending, closeMs); // a slice may still be on its way
    wanted = false;
    if (file !== null) await close(file);
    await settled(keepMark(), closeMs);
    // in a large workbook Excel tells of an edit only when it has nothing else to do; the result does not wait for that
    if (!mustAsk) setTimeout(() => keepMark().finally(() => listening.abort()), closeMs);
    else listening.abort();
  }
  return { size, blob: keep ? new Blob(parts) : null, isClosed };
}

async function readSlices(file, { limit, onChunk, parts, ask, signal }) {
  const { size, sliceCount } = file;
  if (!Number.isSafeInteger(size) || size <= 0) throw new BookReadError('excel', 'a file without a size');
  if (size > limit) throw new BookReadError('tooLarge', `${size} bytes, the limit is ${limit}`, { size, limit });
  if (!Number.isSafeInteger(sliceCount) || sliceCount < 1 || sliceCount > size) throw new BookReadError('excel', 'a wrong number of slices');

  const seen = new Set();
  let got = 0;
  for (let index = 0; index < sliceCount; index += 1) {
    const bytes = takeBytes(await ask((done) => file.getSliceAsync(index, (answer) => {
      const given = answer?.value?.index;
      if (given !== undefined && given !== index) done({ error: { name: 'another slice' } });
      else done(answer);
    })));
    if (bytes.length === 0) throw new BookReadError('excel', `slice ${index} is empty`);
    got += bytes.length;
    if (got > size) throw new BookReadError('excel', 'more bytes than the file has');
    if (file.size !== size || file.sliceCount !== sliceCount) throw new BookReadError('excel', 'the file changed its size');
    if (bytes.length === SLICE_BYTES) {
      // the same slice twice keeps the length right; a packed file never repeats 4 MB
      const print = await digest(bytes);
      if (seen.has(print)) throw new BookReadError('excel', `slice ${index} repeats an earlier one`);
      seen.add(print);
    }
    parts?.push(new Blob([bytes])); // a copy outside the heap of the page: `bytes` is about to be given away
    await onChunk(bytes);
    if (signal?.aborted) throw new BookReadError('stopped', 'stopped');
  }
  if (got !== size) throw new BookReadError('excel', `${got} bytes of ${size}`);
  return size;
}

// Only what Excel opens or saves: "Report 1.25" has no extension.
const EXTENSIONS = /\.(xlsx|xlsm|xlsb|xls|xltx|xltm|xlt|xlam|xla|csv|tsv|txt|prn|ods|xml|html?|mht(?:ml)?|dif|slk)$/i;

const extensionOf = (name) => EXTENSIONS.exec(name)?.[1].toLowerCase() ?? null;

/** The last part of a path or an address. */
function nameFromURL(url) {
  if (typeof url !== 'string' || url === '') return null;
  const isWeb = /^[a-z][a-z0-9+.-]+:\/\//i.test(url);
  const last = (isWeb ? url.replace(/[?#].*$/s, '') : url).split(/[\\/]/).pop();
  if (!isWeb) return last || null;
  try { return decodeURIComponent(last) || null; } catch { return last || null; }
}

/**
 * What the open workbook is called. Never fails: what Excel does not tell is null.
 * @param {{office?: object, excel?: object, waitMs?: number}} [options]
 * @returns {Promise<{name: string | null, extension: string | null, canCheck: boolean}>} `extension` in lower case and
 *   without the dot, null for a workbook never saved; `canCheck` false: do not read it, the pane takes .xlsx and .xlsm
 */
export async function describeBook({ office = globalThis.Office, excel = globalThis.Excel, waitMs = NAME_MS } = {}) {
  const fromURL = nameFromURL(office?.context?.document?.url);
  let name = null;
  try {
    name = await whileWaiting(excel.run(async (context) => {
      context.workbook.load('name');
      await context.sync();
      return context.workbook.name;
    }), waitMs);
  } catch { /* an old Excel, or a cell is being edited: the address will do */ }
  if (typeof name !== 'string' || name === '') name = fromURL;
  const extension = extensionOf(name ?? '') ?? extensionOf(fromURL ?? '');
  return { name, extension, canCheck: extension === null || extension === 'xlsx' || extension === 'xlsm' };
}
