// What must hold before the pane touches the open workbook (design 9.1, section 7). Only reads.
//
// Excel lets a pane delete names and styles of a protected workbook and tells of few edits (probe A1). So protection is
// kept here, and "nothing has changed" means that two lists taken from Excel are equal, never that no event came.

const SILENCE_MS = 120_000;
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
  range.load('rowHidden');
  range.format.load('rowHeight');
  range.format.fill.load('color');
  return {
    range,
    /** After `sync`. `look` is compared only with an earlier `look` of the same rows. */
    read: () => ({
      isEmpty: constants.isNullObject === true && formulas.isNullObject === true,
      look: JSON.stringify([range.rowHidden, range.format.rowHeight, range.format.fill.color]),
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
  names.load('items/name,items/formula,items/visible,items/scope');
  styles.load('items/name,items/builtIn');
  worksheets.load('items/id,items/name,items/visibility');
  await sync();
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

/** Where a name leads and whether it is seen: both must be as they were when the list was made. */
export const nameLook = ({ formula, visible }) => JSON.stringify([formula, visible]);

/** What is known of a name of the list, undefined when Excel does not have it. */
export const knownName = (lists, { name, sheet }) => lists.names.get(nameKey(sheet ?? null, name));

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
  const isSame = sameMaps(before.sheets, now.sheets, JSON.stringify) && sameMaps(before.names, now.names, String)
    && sameMaps(before.styles, now.styles, String) && JSON.stringify(before.rows) === JSON.stringify(now.rows);
  return isSame ? null : 'changed';
}

// MARK: the lists of the core

export const noTasks = () => ({ names: [], styles: [], rows: [] });
export const isNothing = ({ names, styles, rows }) => names.length === 0 && styles.length === 0 && rows.length === 0;
export const countOf = ({ names, styles, rows }) => ({
  names: names.length, styles: styles.length, rows: rows.reduce((sum, { first, last }) => sum + last - first + 1, 0),
});

/** The treatments of a report as lines: for a screen that shows each on its own. */
export const linesOf = (report) => report.treatments.map(({ id, tasks }) => ({ id, tasks }));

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

const EVENTS = ['onChanged', 'onFormatChanged', 'onAdded', 'onDeleted', 'onNameChanged', 'onVisibilityChanged'];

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
      left: left ? column(left) : 1, right: right ? column(right) : 16_384,
      top: top ? Number(top) : 1, bottom: bottom ? Number(bottom) : 1_048_576,
    });
  }
  return areas;
}
const holds = (outer, inner) => outer.left <= inner.left && outer.right >= inner.right && outer.top <= inner.top && outer.bottom >= inner.bottom;

/** Listens to edits. An event only makes the pane read once more; that none came means nothing. */
export class Edits {
  #heard = [];
  #handlers = [];
  #own = []; // rows the pane itself has cleared: Excel tells of them without saying who did it

  /** @param {object} excel @param {object} how as `inExcel` takes it */
  async start(excel, how) {
    for (const name of EVENTS) {
      try {
        await inExcel(excel, how, async (context, sync) => {
          const handler = context.workbook.worksheets[name].add(async (event) => { this.#hear(event); });
          this.#handlers.push(handler); // before `sync`: after an error it may be there all the same
          await sync();
        });
      } catch { /* this Excel does not tell of it */ }
    }
  }

  async stop(excel, how) {
    for (const handler of this.#handlers.splice(0)) {
      try {
        await inExcel({ run: (body) => excel.run(handler.context, body) }, how, async (context, sync) => {
          handler.remove();
          await sync();
        });
      } catch { /* it goes with the pane */ }
    }
  }

  #hear({ worksheetId, address, triggerSource }) {
    if (triggerSource === 'ThisLocalAddin') return;
    const areas = areasOf(address);
    const isOwn = areas !== null && areas.every((area) => this.#own.some((own) => own.sheet === worksheetId && holds(own, area)));
    if (!isOwn) this.#heard.push({ sheet: worksheetId, areas });
  }

  /** The events of a clearing may come long after it. */
  expectOwn(sheet, { first, last }) { this.#own.push({ sheet, left: 1, right: 16_384, top: first, bottom: last }); }

  /** A place in the row of events, for `since`. */
  get mark() { return this.#heard.length; }

  /** Whether someone else has edited the workbook since. */
  since(mark) { return this.#heard.length > mark; }

  /**
   * Whether every one of these places lies in cells somebody edited while the pane worked.
   * @param {{sheet?: string | null, address?: string | null}[]} places
   * @param {Map<string, {id: string}>} sheets
   */
  explain(places, sheets) {
    return places.length > 0 && places.every(({ sheet, address }) => {
      const id = sheets.get(sheet)?.id;
      const areas = areasOf(address);
      return id !== undefined && areas !== null && areas.every((area) => this.#heard.some((event) => event.sheet === id
        && event.areas !== null && event.areas.some((edited) => holds(edited, area))));
    });
  }
}
