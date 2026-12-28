// What must hold before the pane touches the open workbook (design 9.1, section 7). Only reads.
//
// Excel lets a pane delete names and styles of a protected workbook and tells of few edits (probe A1). So protection is
// kept here, and "nothing has changed" means that two lists taken from Excel are equal, never that no event came.

const SILENCE_MS = 60_000;
/** Excel said nothing for so long, or does not take requests now: trying item by item would not help. */
const HOPELESS = new Set(['silent', 'InvalidOperationInCellEditMode', 'ActivityLimitReached', 'RequestAborted', 'SessionNotFound']);

/** Codes only: a message of Excel may quote the workbook. */
export class ExcelError extends Error {
  /** @param {string} code */
  constructor(code) {
    super(`Excel: ${code}`);
    this.name = 'ExcelError';
    this.code = code;
  }

  get isHopeless() { return HOPELESS.has(this.code); }

  static of(error) {
    if (error instanceof ExcelError) return error;
    const code = [error?.code, error?.name].find((word) => typeof word === 'string' && /^[A-Za-z]{1,60}$/.test(word));
    return new ExcelError(code ?? 'Unknown');
  }
}

/**
 * `Excel.run` that ends. When Excel is silent too long, this rejects and `sync` works no more, so that a body which
 * wakes up later cannot go on changing the workbook behind the result.
 * @template T
 * @param {object} excel
 * @param {{oneUndo?: boolean, silenceMs?: number}} how `oneUndo`: one step of undo for all of it, ExcelApi 1.20
 * @param {(context: object, sync: () => Promise<void>) => Promise<T>} body
 * @returns {Promise<T>} rejects with an `ExcelError`
 */
export function inExcel(excel, { oneUndo = false, silenceMs = SILENCE_MS }, body) {
  return new Promise((resolve, reject) => {
    let isOver = false;
    let timer;
    const end = (settle, value) => {
      if (isOver) return;
      isOver = true;
      clearTimeout(timer);
      settle(value);
    };
    const wait = () => {
      clearTimeout(timer);
      if (!isOver) timer = setTimeout(() => end(reject, new ExcelError('silent')), silenceMs);
    };
    const work = (context) => body(context, async () => {
      if (isOver) throw new ExcelError('silent');
      wait();
      try { await context.sync(); } catch (error) { throw ExcelError.of(error); } finally { wait(); }
      if (isOver) throw new ExcelError('silent');
    });
    wait();
    try {
      const running = oneUndo ? excel.run({ mergeUndoGroup: true }, work) : excel.run(work);
      running.then((value) => end(resolve, value), (error) => end(reject, ExcelError.of(error)));
    } catch (error) { end(reject, ExcelError.of(error)); }
  });
}

/** What this Excel can do. Nothing is asked of the workbook. */
export function healSupport(office) {
  const has = (version) => office.context.requirements.isSetSupported('ExcelApi', version);
  return { canHeal: has('1.14'), hasOneUndo: has('1.20') };
}

// MARK: the lists

const nameKey = (sheet, name) => JSON.stringify([sheet, name]);

/** The rows of a task as they are now. Whole rows are never read cell by cell: Excel says whether anything is there. */
export function askRows(context, { sheet, first, last }) {
  const range = context.workbook.worksheets.getItem(sheet).getRange(`${first}:${last}`);
  const constants = range.getSpecialCellsOrNullObject('Constants');
  const formulas = range.getSpecialCellsOrNullObject('Formulas');
  // what an array formula has spilled is neither a constant nor a formula to Excel (probe D1)
  const values = range.getUsedRangeOrNullObject(true);
  const { format } = range;
  values.load('address');
  range.load('rowHidden,style');
  format.load('rowHeight');
  format.fill.load('color');
  format.font.load('name,size,bold,italic,underline,color');
  format.borders.load('items/style');
  return {
    range,
    /** After `sync`. `look` is compared only with an earlier `look` of the same rows. Number formats are not in it. */
    read: () => ({
      isEmpty: constants.isNullObject === true && formulas.isNullObject === true && values.isNullObject === true,
      look: JSON.stringify([
        range.rowHidden, range.style, format.rowHeight, format.fill.color,
        ...['name', 'size', 'bold', 'italic', 'underline', 'color'].map((key) => format.font[key]), ...format.borders.items.map(({ style }) => style),
      ]),
    }),
  };
}

/**
 * The lists the clean-up rests on, asked in the same `Excel.run` that is going to change them.
 * @param {object} context
 * @param {() => Promise<void>} sync
 * @param {{sheet: string, first: number, last: number}[]} [rows] ticked rows: whether they are still empty
 */
export async function takeLists(context, sync, rows = []) {
  const { workbook } = context;
  const { names, styles, worksheets } = workbook;
  workbook.load('name,readOnly,autoSave,isDirty,previouslySaved');
  workbook.protection.load('protected');
  const session = workbook.getIsActiveCollabSession();
  worksheets.load('items/id,items/name,items/visibility');
  await sync();
  // all names at one moment: an undo between two requests would show only a half of what it has brought back
  names.load('items/name,items/formula,items/visible,items/scope');
  styles.load('items/name,items/builtIn');
  for (const sheet of worksheets.items) {
    sheet.names.load('items/name,items/formula,items/visible');
    sheet.protection.load('protected');
  }
  const titles = new Set(worksheets.items.map((sheet) => sheet.name));
  const asked = rows.map((task) => (titles.has(task.sheet) ? askRows(context, task) : null));
  await sync();

  const lists = {
    book: workbook.name,
    isReadOnly: workbook.readOnly !== false,
    isLocked: workbook.protection.protected !== false,
    gate: { autoSave: workbook.autoSave, isShared: session.value, isDirty: workbook.isDirty, wasSaved: workbook.previouslySaved },
    /** @type {Map<string, {id: string, isLocked: boolean, visibility: string}>} */ sheets: new Map(),
    /** @type {Map<string, string>} */ names: new Map(),
    /** @type {Map<string, boolean>} */ styles: new Map(styles.items.map((style) => [style.name, style.builtIn])),
    rows: asked.map((item) => item?.read() ?? { isEmpty: false, look: 'no sheet' }),
  };
  const add = (sheet, item) => lists.names.set(nameKey(sheet, item.name), nameLook(item));
  for (const item of names.items) if (item.scope !== 'Worksheet') add(null, item);
  for (const sheet of worksheets.items) {
    lists.sheets.set(sheet.name, { id: sheet.id, isLocked: sheet.protection.protected !== false, visibility: sheet.visibility });
    for (const item of sheet.names.items) add(sheet.name, item);
  }
  return lists;
}

/** The reading in between may have dropped the mark, and then the file on the disk is no copy of what is open. */
export const stillUnsaved = ({ gate }, now) => (gate.isDirty === false ? now : { ...now, gate: { ...now.gate, isDirty: gate.isDirty } });

/** Where a name leads and whether it is seen: both must be as they were when the list was made. */
export const nameLook = ({ formula, visible }) => JSON.stringify([formula, visible]);

/** What is known of a name of the list, undefined when Excel does not have it. */
export const knownName = (lists, { name, sheet }) => lists.names.get(nameKey(sheet ?? null, name));

/** Excel does not tell letter cases of names apart. */
export const wordOf = (name) => name.normalize('NFKC').toUpperCase();

/** Word of a name → titles of the sheets that have a name of their own with it. `gone`: names of sheets that are no more. */
export function sheetsOfNames(lists, gone = new Set()) {
  const left = new Set([...gone].map(({ sheet, name }) => nameKey(sheet, name)));
  const holders = new Map();
  for (const key of lists.names.keys()) {
    const [sheet, name] = JSON.parse(key);
    if (sheet === null || left.has(key)) continue;
    const word = wordOf(name);
    holders.set(word, [...holders.get(word) ?? [], sheet]);
  }
  return holders;
}

/** Changes go to the file, and maybe to other people, at once. What Excel does not say counts as "yes". */
export const isLive = ({ gate }) => gate.autoSave !== false || gate.isShared !== false;

const sameMaps = (a, b, look) => a.size === b.size && [...a].every(([key, value]) => b.has(key) && look(value) === look(b.get(key)));

/**
 * Why the lists `before` no longer describe the workbook, null when they do.
 * @returns {null | 'otherBook' | 'readOnly' | 'protected' | 'live' | 'changed'} `live`: AutoSave or work with others has
 *   begun since; its end is no reason to stop
 */
export function whatChanged(before, now) {
  if (before.book !== now.book) return 'otherBook';
  const ids = new Set([...before.sheets.values()].map((sheet) => sheet.id));
  if (![...now.sheets.values()].some((sheet) => ids.has(sheet.id))) return 'otherBook';
  if (now.isReadOnly && !before.isReadOnly) return 'readOnly';
  if (before.isLocked !== now.isLocked) return 'protected';
  const locks = (lists) => [...lists.sheets].filter(([, sheet]) => sheet.isLocked).map(([title]) => title).sort().join('\n');
  if (locks(before) !== locks(now)) return 'protected';
  if (isLive(now) && !isLive(before)) return 'live';
  const isSame = JSON.stringify([...before.sheets]) === JSON.stringify([...now.sheets]) && sameMaps(before.names, now.names, String)
    && sameMaps(before.styles, now.styles, String) && JSON.stringify(before.rows) === JSON.stringify(now.rows);
  return isSame ? null : 'changed';
}

// MARK: the lists of the core

export const noTasks = () => ({ names: [], styles: [], rows: [] });
export const isNothing = ({ names, styles, rows }) => names.length === 0 && styles.length === 0 && rows.length === 0;
export const countOf = ({ names, styles, rows }) => ({
  names: names.length, styles: styles.length, rows: rows.reduce((sum, { first, last }) => sum + last - first + 1, 0),
});

/** The treatments of a report as lines: for a screen that shows each on its own. What takes several ticks is a line too. */
export const linesOf = ({ treatments, together }) => [
  ...treatments.map(({ id, tasks }) => ({ id, tasks })), ...(together ?? []).map(({ needs, tasks }) => ({ id: needs.join('+'), tasks })),
];

/** All of it, whatever line it stands in. */
export function allOf(lines) {
  const all = noTasks();
  for (const { tasks } of lines) for (const kind of Object.keys(all)) for (const task of tasks[kind]) all[kind].push(task);
  return all;
}

const byLine = (lines) => new Map([...new Set(lines.map(({ id }) => id))].map((id) => [id, allOf(lines.filter((line) => line.id === id))]));
const nameTaskKey = ({ name, sheet, isHidden }) => JSON.stringify([sheet ?? null, name, isHidden]);

/** Both have the same things in the same lines, in any order. Another range of rows is another thing. */
export function sameLines(a, b) {
  const keys = (lines) => JSON.stringify([...byLine(lines)].filter(([, tasks]) => !isNothing(tasks)).map(([id, { names, styles, rows }]) => [
    id, names.map(nameTaskKey).sort(), [...styles].sort(), rows.map(({ sheet, first, last }) => JSON.stringify([sheet, first, last])).sort(),
  ]).sort(([one], [other]) => (one < other ? -1 : 1)));
  return keys(a) === keys(b);
}

/**
 * What is in the same line of both, all of it together: a name ticked as broken that leads somewhere now stands in
 * another line, and nobody ticked that one.
 */
export function inBoth(ticked, listed) {
  const result = noTasks();
  const seen = new Set();
  const once = (key) => !seen.has(key) && Boolean(seen.add(key));
  const now = byLine(listed);
  for (const [id, tasks] of byLine(ticked)) {
    const line = now.get(id) ?? noTasks();
    const names = new Set(line.names.map(nameTaskKey));
    const styles = new Set(line.styles);
    result.names.push(...tasks.names.filter((task) => names.has(nameTaskKey(task)) && once(`name ${nameTaskKey(task)}`)));
    result.styles.push(...tasks.styles.filter((name) => styles.has(name) && once(`style ${name}`)));
    result.rows.push(...tasks.rows.flatMap((task) => line.rows.filter(({ sheet }) => sheet === task.sheet)
      .map(({ first, last }) => ({ sheet: task.sheet, first: Math.max(first, task.first), last: Math.min(last, task.last) }))
      .filter(({ first, last }) => first <= last)).filter((task) => once(`rows ${JSON.stringify(task)}`)));
  }
  return result;
}

// MARK: edits Excel tells of

const LAST_COLUMN = 16_384;
const STOP_MS = 5_000;
const OWN_MS = 5_000;
/** Without these two nobody hears of an edit of cells. */
const OF_CELLS = [(sheets) => sheets.onChanged, (sheets) => sheets.onFormatChanged];
/** Written as properties, not as words: so Tools/check-addin.sh sees what is listened to. */
const EVENTS = [
  ...OF_CELLS, (sheets) => sheets.onAdded, (sheets) => sheets.onDeleted, (sheets) => sheets.onNameChanged, (sheets) => sheets.onVisibilityChanged,
];

/** `B5`, `C2:D9`, `5:9`, `C:D`, several with commas → rectangles; null: not understood. */
export function areasOf(address) {
  if (typeof address !== 'string') return null;
  const column = (letters) => [...letters.toUpperCase()].reduce((sum, letter) => sum * 26 + letter.charCodeAt(0) - 64, 0);
  const areas = [];
  for (const part of address.replaceAll('$', '').split(',')) {
    const match = /^(?:.*!)?\s*([A-Z]{0,3})(\d{0,7})(?::([A-Z]{0,3})(\d{0,7}))?\s*$/i.exec(part);
    if (match === null || !(match[1] || match[2])) return null;
    const [, left, top, right = left, bottom = top] = match;
    areas.push({
      left: left ? column(left) : 1, right: right ? column(right) : LAST_COLUMN,
      top: top ? Number(top) : 1, bottom: bottom ? Number(bottom) : 1_048_576,
    });
  }
  return areas;
}
const holds = (outer, inner) => outer.left <= inner.left && outer.right >= inner.right && outer.top <= inner.top && outer.bottom >= inner.bottom;

/** Listens to edits. An event only makes the pane read once more; that none came means nothing. */
export class Edits {
  #heard = [];
  #batches = new Map(); // context → its handlers
  #own = []; // rows the pane itself has cleared: Excel tells of their format without saying who did it
  #told = new Set(); // which of them it has told of
  #allTold = () => {};
  #isOver = false;
  #isDeaf = false;

  /**
   * @param {object} excel
   * @param {object} how as `inExcel` takes it
   * @param {AbortSignal} [signal] another way to say `stop`
   * @returns {Promise<() => boolean>} whether somebody has edited the workbook since, or may have and Excel cannot tell;
   *   rejects when Excel is silent
   */
  async start(excel, how, signal) {
    signal?.addEventListener('abort', () => { void this.#end(excel); });
    const listen = (events) => inExcel(excel, how, async (context, sync) => {
      // kept before `sync`: after an error they may be there all the same
      const handlers = events.map((of) => of(context.workbook.worksheets).add(async (event) => { this.#hear(event); }));
      this.#batches.set(context, handlers);
      await sync();
    });
    try { await listen(EVENTS); } catch (error) {
      if (error.isHopeless) throw error;
      for (const one of EVENTS) {
        try { await listen([one]); } catch (refusal) {
          if (refusal.isHopeless) throw refusal;
          this.#isDeaf ||= OF_CELLS.includes(one); // the others came later than Excel 2021
        }
      }
    }
    return () => this.#isDeaf || this.#heard.length > 0;
  }

  /** Nobody has to wait for it: from the call on nothing is heard. */
  stop(excel) { return this.#end(excel); }

  async #end(excel) {
    this.#isOver = true;
    for (const [context, handlers] of this.#batches) {
      try {
        await inExcel({ run: (body) => excel.run(context, body) }, { silenceMs: STOP_MS }, async (_, sync) => {
          for (const handler of handlers) handler.remove();
          await sync();
        });
      } catch (error) { if (error.isHopeless) return; /* they go with the pane */ }
    }
  }

  #hear({ worksheetId, address, triggerSource }) {
    if (this.#isOver || triggerSource === 'ThisLocalAddin') return;
    const areas = areasOf(address);
    const own = triggerSource === undefined && areas !== null
      && areas.every((area) => this.#own.some((rows) => rows.sheet === worksheetId && holds(rows, area)));
    if (own) {
      for (const rows of this.#own) if (rows.sheet === worksheetId && areas.some((area) => holds(rows, area))) this.#told.add(rows);
      if (this.#isAllTold) this.#allTold();
    }
    if (own && areas.every(({ left, right }) => left === 1 && right === LAST_COLUMN)) return;
    // a part of a row the pane has just cleared: maybe its own work in other words. The export still to come shows it
    this.#heard.push({ sheet: worksheetId, areas, isDoubtful: own });
  }

  /** The events of a clearing may come after it. */
  expectOwn(sheet, { first, last }) { this.#own.push({ sheet, left: 1, right: LAST_COLUMN, top: first, bottom: last }); }

  /**
   * Waits, not for long, until Excel has told of every clearing. In a large workbook it does so only when it has nothing
   * else to do, and an export asked for at once would come first: the pane would take its own work for somebody's.
   */
  async hearOwn(longestMs = OWN_MS) {
    if (this.#isAllTold) return;
    let timer;
    await new Promise((resolve) => { this.#allTold = resolve; timer = setTimeout(resolve, longestMs); });
    clearTimeout(timer);
    this.#allTold = () => {};
  }

  get #isAllTold() { return this.#own.every((rows) => this.#told.has(rows)); }

  /** Called before an export: what comes later is not in it, so it counts whoever did it. An undo clears rows too. */
  expectNothing() { this.#own = []; }

  /** A place in the row of events, for `since`. */
  get mark() { return this.#heard.length; }

  /** Whether someone else has edited the workbook since. `isStrict`: or may have. */
  since(mark, isStrict = false) { return this.#heard.slice(mark).some((event) => isStrict || !event.isDoubtful); }

  /**
   * Whether every one of these places lies in cells somebody edited while the pane worked.
   * @param {{sheet?: string | null, address?: string | null}[]} places
   * @param {Map<string, {id: string}>} sheets
   * @param {number} mark edits before it are in both workbooks and explain nothing
   */
  explain(places, sheets, mark) {
    const heard = this.#heard.slice(mark);
    return places.length > 0 && places.every(({ sheet, address }) => {
      const id = sheets.get(sheet)?.id;
      const areas = areasOf(address);
      return id !== undefined && areas !== null && areas.every((area) => heard.some((event) => event.sheet === id
        && event.areas !== null && event.areas.some((edited) => holds(edited, area))));
    });
  }
}
