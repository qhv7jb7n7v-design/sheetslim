// The workbook as it was before the clean-up, for the person to keep (design 9.1, section 6; design 9.2, "Copy").
// Excel makes no copy at the word of a pane, so the pane gives away the export it has in memory. Whether a file was
// written is known only to the person: nothing here says so.

/**
 * What the panel offers before the clean-up. A question Excel did not answer (null) counts as the worse answer.
 * @param {{isDirty: boolean | null, wasSaved: boolean | null, autoSave: boolean | null, isShared: boolean | null}} state
 *   `Workbook.isDirty`, `previouslySaved`, `autoSave` and `getIsActiveCollabSession()`. `isDirty` true says nothing: Excel
 *   gave it in every answer of the probe A1, for a workbook just opened too. So the words of `unsure` must not claim
 *   there are changes, only that the panel cannot tell
 * @returns {{needsScreen: boolean, reason: 'none' | 'live' | 'new' | 'unsure', text: string | null, byHand: string | null}}
 *   `needsScreen`: "Save a Copy…" is the main button, on a screen of its own; otherwise the file on the disk is the copy.
 *   `text` and `byHand` are keys of strings.js
 */
export function copyAdvice({ isDirty, wasSaved, autoSave, isShared }) {
  const screen = (reason, text, byHand) => ({ needsScreen: true, reason, text, byHand });
  if (autoSave !== false || isShared !== false) return screen('live', 'panel.copy.textLive', 'panel.copy.byHandLive');
  if (wasSaved !== true) return screen('new', 'panel.copy.textNew', 'panel.copy.byHandText');
  if (isDirty !== false) return screen('unsure', 'panel.copy.text', 'panel.copy.byHandText');
  return { needsScreen: false, reason: 'none', text: null, byHand: null };
}

/**
 * Whether the workbook has been saved since the clean-up began to change it: `now` is what Excel says after a change of
 * the pane. Excel for Mac always answers "not saved yet", so there `false` proves nothing.
 */
export const isFileCleaned = (before, now) => now.isDirty === false || (before.wasSaved === false && now.wasSaved === true);

/** What the result knows of the workbook: as it is now, but the file on the disk is judged by the time before. */
export const gateAfter = (before, now, isCleaned) => ({ ...now, wasSaved: before.wasSaved, isFileCleaned: isCleaned });

/**
 * The ways back after the clean-up, for the texts of the result. `false` means "do not promise it".
 * @param {{autoSave: boolean | null, isShared: boolean | null, wasSaved: boolean | null, isFileCleaned?: boolean | null, hasOneUndo: boolean, areStylesTouched: boolean}} state
 *   `hasOneUndo`: ExcelApi 1.20, where the clean-up is one step of undo; `areStylesTouched`: at least one style may be gone; `wasSaved` and
 *   `isFileCleaned`: of `gateAfter`
 * @returns {{undo: boolean, closeWithoutSaving: boolean, isFileCleaned: boolean, versionHistory: boolean}} `closeWithoutSaving`
 *   only as long as the person has not saved the workbook, which the pane may not see: the words must say so.
 *   `isFileCleaned`: they have, and the file on the disk is no way back
 */
export function waysBack({ autoSave, isShared, wasSaved, isFileCleaned: isCleaned, hasOneUndo, areStylesTouched }) {
  const isLive = autoSave !== false || isShared !== false;
  return {
    undo: hasOneUndo === true && areStylesTouched === false, // styles take the whole history of undo with them
    closeWithoutSaving: !isLive && wasSaved === true && isCleaned !== true,
    isFileCleaned: !isLive && isCleaned === true,
    versionHistory: isLive,
  };
}

// MARK: the name of the file

const NAME_BYTES = 200; // file systems take 255, and Excel adds to a name of a file it opens
const RESERVED = /^(con|prn|aux|nul|com\d|lpt\d)(?=\.|$|\s)/i;

/** Without what macOS or Windows does not take in a name, and without the marks that turn the text around. */
function plainName(text) {
  return text
    .replace(/[\u0000-\u001f\u007f-\u009f\u061c\u200b-\u200f\u2028-\u202e\u2060-\u2069\ufeff]/g, '')
    .replace(/[\\/:*?"<>|]/g, '_').toWellFormed().trim();
}

function shortened(text, limit) {
  const size = (part) => new TextEncoder().encode(part).length;
  if (size(text) <= limit) return text;
  const signs = Array.from(new Intl.Segmenter().segment(text), ({ segment }) => segment);
  while (signs.length > 0 && size(signs.join('')) + 3 > limit) signs.pop();
  return `${signs.join('').trimEnd()}…`;
}

/**
 * "Budget.xlsx" → "Budget (before the clean-up).xlsx".
 * @param {{bookName: string | null, extension: string, template: string, fallback?: string}} options
 *   `template`: the string `panel.copy.fileName` with `{book}`; `fallback`: the name of a workbook without one
 */
export function copyFileName({ bookName, extension, template, fallback = 'SheetSlim' }) {
  const bare = (bookName ?? '').replace(/\.(xlsx|xlsm|xltx|xltm)$/i, '');
  const around = plainName(template.replace('{book}', ''));
  const room = NAME_BYTES - new TextEncoder().encode(around).length - extension.length - 2;
  let book = shortened(plainName(bare).replace(/^\.+/, ''), room) || fallback;
  if (RESERVED.test(book)) book = `_${book}`;
  // a function: in a text for `replace` a "$&" of the name of the workbook would mean something
  return `${plainName(template.replace('{book}', () => book))}.${extension}`;
}

/**
 * The extension Excel will open the export under. A workbook with macros named .xlsx is refused, and a workbook never
 * saved, or one that has got its first macro since, does not tell by its name.
 * @param {Blob} blob
 * @param {string | null} extension of the open workbook
 */
export async function copyExtension(blob, extension) {
  const known = ['xlsx', 'xlsm', 'xltx', 'xltm'].includes(extension) ? extension : 'xlsx';
  if (known === 'xlsm' || known === 'xltm' || !(await hasMacros(blob))) return known;
  return known === 'xltx' ? 'xltm' : 'xlsm';
}

/** Looks through the list of parts at the end of the package. A list that cannot be read has no macros to speak of. */
async function hasMacros(blob) {
  const read = async (from, to) => new DataView(await blob.slice(from, to).arrayBuffer());
  const from = Math.max(0, blob.size - 65_557); // the record itself and the longest comment
  const tail = await read(from, blob.size);
  for (let at = tail.byteLength - 22; at >= 0; at -= 1) {
    if (tail.getUint32(at, true) !== 0x06054b50) continue;
    const size = tail.getUint32(at + 12, true);
    const start = tail.getUint32(at + 16, true);
    if (start + size > from + at) continue;
    const list = await read(start, start + size);
    const names = new TextDecoder();
    for (let entry = 0; entry + 46 <= list.byteLength && list.getUint32(entry, true) === 0x02014b50;) {
      const length = list.getUint16(entry + 28, true);
      if (entry + 46 + length > list.byteLength) break;
      const name = names.decode(new Uint8Array(list.buffer, entry + 46, length));
      if (/^\/?xl\/(vbaProject\.bin$|macrosheets\/)/i.test(name)) return true;
      entry += 46 + length + list.getUint16(entry + 30, true) + list.getUint16(entry + 32, true);
    }
    return false;
  }
  return false;
}

// MARK: the copy itself

/**
 * The export "before" from the start of the clean-up until its result is closed. It is a Blob of the page: a Worker that
 * dies takes only its own copy.
 */
export class Backup {
  #page;
  #name;
  #current = null; // {blob, fileName}
  #offered = null; // the Blob that was last given to the save window
  #link = null; // {blob, url} of that window
  #turn = 0;

  /**
   * @param {{bookName: string | null, extension: string | null, template: string, fallback?: string}} name see `copyFileName`
   * @param {{document: Document, URL: typeof URL}} [page]
   */
  constructor(name, page = globalThis) {
    this.#name = name;
    this.#page = page;
  }

  /** The workbook "before", null after `dispose` or before the first reading. For the core: `{ before: backup.blob }`. */
  get blob() { return this.#current?.blob ?? null; }

  /** What the save window was given last. Whether it became a file, nobody here knows. */
  get offered() { return this.#offered; }

  /**
   * The workbook was read again since the offer: ask the core whether it is still the same one
   * (`compare({ before: backup.offered, book: backup.blob })`), then either `keepOffered` or a new offer.
   */
  get needsComparing() { return this.#offered !== null && this.#current !== null && this.#offered !== this.#current.blob; }

  /** A new reading becomes the workbook "before". Finish it before the button is shown: the click must not wait. */
  async setBook(blob) {
    const turn = (this.#turn += 1);
    const extension = await copyExtension(blob, this.#name.extension);
    if (turn !== this.#turn) return; // a newer reading, or nobody needs a copy any more
    this.#current = { blob, fileName: copyFileName({ ...this.#name, extension }) };
  }

  /** The core found no difference: the copy already offered is as good as the new reading, and the old bytes may go. */
  keepOffered() {
    if (this.#current !== null && this.#offered !== null) this.#offered = this.#current.blob;
    this.#forgetLink();
  }

  /**
   * Asks the browser for its save window. Call it from the click itself. No answer comes back: the person may have closed
   * the window, so the only thing to do next is to ask them.
   * @returns {string} the name the window suggests
   */
  offer() {
    if (this.#current === null) throw new Error('there is no workbook to offer');
    const { document, URL } = this.#page;
    const { blob, fileName } = this.#current;
    // the same address for a second click: the first window may still be reading from it
    if (this.#link?.blob !== blob) {
      this.#forgetLink();
      this.#link = { blob, url: URL.createObjectURL(blob) };
    }
    const link = document.createElement('a');
    link.href = this.#link.url;
    link.download = fileName;
    link.hidden = true;
    document.body.append(link);
    link.click();
    link.remove();
    this.#offered = blob;
    return fileName;
  }

  /** The result is closed or the check begins anew. Not earlier: a save window still open reads the bytes until then. */
  dispose() {
    this.#turn += 1;
    this.#forgetLink();
    this.#current = null;
    this.#offered = null;
  }

  #forgetLink() {
    if (this.#link !== null) this.#page.URL.revokeObjectURL(this.#link.url);
    this.#link = null;
  }
}
