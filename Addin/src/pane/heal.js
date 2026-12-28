// The only file of the pane that changes the open workbook, by three calls: `NamedItem.delete`, `Style.delete` and
// `Range.clear('RemoveHyperlinks')` (design 9.1, sections 1 and 5 to 7; ADR-0016). It may also open another sheet for a
// moment, see `#removeNames`.
//
// The lists go by the lines of the screen. `tasks`, `offered` and the answer of `listOf` are arrays of `{id, tasks}`:
//   [{ id: 'names', tasks: { names: [{ name, sheet, isHidden }], styles: [], rows: [] } }, { id: 'plain', tasks: … }, …]
// `id` is any word of the caller, the same in all three; `tasks` has only the ticked lines, `offered` and `listOf` all of
// them. An item is touched only if it stands in the same line, a ticked one, of the list the core makes of the workbook as
// it is now. An item that has moved to another line, or any other difference between `offered` and `listOf` of the new
// report, ends in `refused` / `changed`. The result speaks of items without lines: `kept` and `unknown` are plain `Tasks`.
//
// Styles go last, after a clean comparison, because nothing brings them back. Excel keeps what was done before an error,
// so every item is accounted for: gone, left or not known.
import { copyAdvice, gateAfter, isFileCleaned } from './backup.js';
import { bookLimit, readBook } from './book-reader.js';
import {
  Edits, ExcelError, allOf, askRows, countOf, healSupport, inBoth, inExcel, isLive, isNothing, knownName, linesOf, nameLook, noTasks,
  sameLines, sheetsOfNames, stillUnsaved, takeLists, whatChanged, wordOf,
} from './heal-guard.js';

const BATCH = 500;
const ROW_BATCH = 50;
const REREADS = 2; // after a list or an event that did not fit, in a row
const REFUSALS = 20; // in a row: Excel refuses all of them

/** The workbooks being cleaned up now. Two clean-ups at once would work through the same lists twice. */
const working = new WeakSet();

const CELL_EDITING = 'InvalidOperationInCellEditMode';

/** One item of a list, whatever else is written in it. */
const keyOf = (task) => (typeof task === 'string' ? task : JSON.stringify([task.sheet ?? null, task.name, task.first, task.last]));

const overlap = (a, b) => a.sheet === b.sheet && a.first <= b.last && b.first <= a.last;

class CompareError extends Error { code = 'notCompared'; }

/** Ends the clean-up before anything was touched. */
class Refusal extends Error {
  constructor(reason, detail = null, more = {}) {
    super(reason);
    Object.assign(this, { reason, detail, more });
  }
}

/**
 * @typedef {{names: {name: string, sheet?: string | null, isHidden: boolean}[], styles: string[], rows: {sheet: string, first: number, last: number}[]}} Tasks
 * @typedef {{id: string, tasks: Tasks}[]} Lines
 * @typedef {object} CopyQuestion
 * @property {Blob} blob the workbook as it is now, for `Backup.setBook`
 * @property {ReturnType<typeof copyAdvice>} advice which screen; `reason` is never `none`
 * @property {boolean} hasChanged the workbook is another one than in the copy: "Save again?"
 */

/**
 * Cleans up the open workbook. It waits for the answer of `onCopy` as long as the person does, until "Stop": a screen
 * that is taken away without an answer keeps this workbook `busy`. An Excel that is silent for `silenceMs` is asked for
 * nothing more, and the result says what is known. Never throws because of Excel, the core or the workbook: the result says what happened.
 *
 * @param {object} options
 * @param {Lines} options.tasks what the person ticked
 * @param {Lines} options.offered everything the list on the screen had, ticked or not
 * @param {(report: object) => Lines} [options.listOf] what of a new report the screen would show; must be the way
 *   `offered` was made
 * @param {import('./core-client.js').CoreClient} options.client
 * @param {string | null} options.extension
 * @param {'en' | 'ru'} options.language
 * @param {(question: CopyQuestion) => Promise<'copied' | 'without' | 'cancel'>} options.onCopy the screen of the copy, only
 *   where the file on the disk is no way back. `copied`: the person says so. `without`: "without a copy" or "without a new copy"
 * @param {(step: {stage: 'before' | 'names' | 'rows' | 'check' | 'styles' | 'last', done: number, total: number, canStop: boolean}) => void} [options.onStage]
 * @param {AbortSignal} [options.signal] "Stop": the step already started is finished, the next one does not start
 * @param {object} [options.office]
 * @param {object} [options.excel]
 * @param {number} [options.silenceMs] how long Excel may be silent, once for the whole clean-up; a minute
 * @param {number} [options.ownMs] how long to wait for Excel's word of our own clearing
 * @param {typeof readBook} [options.read]
 * @returns {Promise<HealResult>}
 *
 * @typedef {object} HealResult
 * @property {'refused' | 'done' | 'partly' | 'stopped' | 'different' | 'unchecked'} outcome
 *   - `refused`: nothing was touched, see `reason`;
 *   - `done`: all that was ticked is gone, nothing else is different;
 *   - `partly`: nothing else is different, but some of it is left (`kept`). `detail`: `refused`, Excel did not give it
 *     away; `changed`, the pane left it alone because it is not what it was; `error`, Excel or the core broke off;
 *   - `stopped`: nothing else is different, the rest was not done. `detail`: `person`, `editing`, `live`, `protected`,
 *     `otherBook`, `readOnly`, `unsure`: the styles were not begun. `editingLate`: a part of the styles is gone. `undone`: something
 *     that went is back, most likely by an undo, and the styles were not begun; `undoneLate`: the same, styles are gone;
 *   - `different`: something else is different, nothing was touched after that was seen. `detail`: `early`, no style was
 *     touched; `late`, some are gone;
 *   - `unchecked`: something was touched and could not be compared; `removed` and `unknown` are the word of the pane alone
 * @property {'readOnly' | 'old' | 'editing' | 'changed' | 'cancelled' | 'busy' | 'failed' | null} reason of `refused`:
 *   `changed` comes with the new `report` and its workbook in `before`, `detail` is `list` or `protected`; `failed` with
 *   `error`; `busy`: Excel takes no request, or a clean-up is running (`detail` `running`)
 * @property {string | null} detail one of the words above; with other reasons a code for a log
 * @property {{names: number, styles: number, rows: number}} removed counted by the core, without its answer by the pane
 * @property {Tasks} kept ticked and still there. Where the core gives numbers only, the ledger of the pane
 * @property {{names: number, styles: number, rows: number}} keptCounts how many of them, by the core if it knows
 * @property {Tasks} unknown touched, and nobody can tell; empty where the core has counted
 * @property {boolean} canUndo one step of undo may be promised for all that is gone: Excel took the whole group without an
 *   error, and nobody was heard editing since
 * @property {boolean} hasOtherEdits somebody was heard editing after the first change: an undo takes that back too
 * @property {boolean} areStylesTouched
 * @property {boolean} isEdited every difference lies where someone edited cells meanwhile
 * @property {object | null} check the last `CheckReport`
 * @property {object | null} report the last `PanelReport`
 * @property {Blob | null} before the workbook before the first change
 * @property {{before: number | null, after: number | null}} size of the two exports
 * @property {object | null} gate what Excel last said of the workbook, as `copyAdvice` takes it; after a change of `gateAfter`,
 *   as `waysBack` does
 * @property {{step: string, code: string, size?: number, limit?: number} | null} error for a log: codes, nothing of the workbook
 */
export async function heal(options) {
  const { excel = globalThis.Excel } = options;
  if (working.has(excel)) return resultOf({ outcome: 'refused', reason: 'busy', detail: 'running' }, noTasks());
  working.add(excel);
  const healing = new Healing({ ...options, excel });
  try {
    return await healing.run();
  } finally {
    void healing.end(); // the result does not wait for it
    working.delete(excel);
  }
}

/**
 * After "I have undone it": is the workbook the one it was before?
 * @param {{before: Blob, client: object, language: string, office?: object, excel?: object, signal?: AbortSignal, read?: typeof readBook}} options
 * @returns {Promise<{isSame: boolean, check: object, size: number}>} rejects with the error of the reader or the core
 */
export async function checkUndone({ before, client, language, office = globalThis.Office, excel = globalThis.Excel, signal, read = readBook }) {
  const { report, read: book } = await client.compare({
    before, language, signal,
    book: (onChunk, stopped) => read({ office, excel, limit: bookLimit(office), onChunk, signal: stopped }),
  });
  return { isSame: isClean(report), check: report, size: book.size };
}

const isClean = ({ result }) => ['asPlanned', 'recalculated', 'partlyDone'].includes(result);

function resultOf(more, tasks) {
  return {
    outcome: 'refused', reason: null, detail: null, removed: { names: 0, styles: 0, rows: 0 }, kept: tasks, keptCounts: countOf(tasks), unknown: noTasks(),
    canUndo: false, hasOtherEdits: false, areStylesTouched: false, isEdited: false, check: null, report: null, before: null,
    size: { before: null, after: null }, gate: null, error: null, ...more,
  };
}

class Healing {
  #o;
  #lines; // what the person ticked, a copy of our own
  #tasks; // the same without the lines
  #support;
  #edits = new Edits();
  #how;
  #before = null; // the state the comparison starts from
  #now = null; // the last state
  #check = null;
  #ledger = { names: new Map(), styles: new Map(), rows: new Map() }; // task → 'gone' | 'left' | 'unknown'
  #areStylesTouched = false;
  #isUndoWhole = true;
  #isRefused = false; // Excel did not give away an item
  #isSilent = false;
  #isSaved = false; // by the person, after our first change: the file on the disk is a cleaned one
  #error = null;

  constructor(options) {
    this.#o = { office: globalThis.Office, read: readBook, listOf: linesOf, onStage: () => {}, ...options };
    this.#lines = structuredClone(options.tasks);
    this.#tasks = allOf(this.#lines);
    this.#how = { silenceMs: options.silenceMs ?? 60_000 };
  }

  get #isStopped() { return this.#o.signal?.aborted === true; }

  end() { return this.#edits.stop(this.#o.excel); }

  /** After one silence nothing more is asked: a result in a minute is worth more than a better one in half an hour. */
  async #inExcel(body, more = {}) {
    if (this.#isSilent) throw new ExcelError('silent');
    try { return await inExcel(this.#o.excel, { ...this.#how, ...more }, body); } catch (error) {
      this.#isSilent ||= error.code === 'silent';
      throw error;
    }
  }

  async run() {
    let stopped = null;
    try {
      this.#support = healSupport(this.#o.office);
      if (!this.#support.canHeal) throw new Refusal('old');
      if (isNothing(this.#tasks)) throw new Refusal('cancelled');
      await this.#edits.start(this.#o.excel, this.#how);
      stopped = await this.#begin();
    } catch (error) {
      return this.#refused(error);
    }
    if (this.#error) {
      await this.#settle();
      // Excel took nothing: a cell was being edited, or it refused every item
      const { code } = this.#error;
      if (this.#areAllLeft) return this.#refused(new Refusal([CELL_EDITING, 'silent'].includes(code) ? 'busy' : 'failed', code));
    }
    return this.#goOn(stopped);
  }

  // MARK: before the first change

  /** From the button to the end of the first step. Until the first change every error is a refusal. */
  async #begin() {
    const hasFirst = this.#tasks.names.length + this.#tasks.rows.length > 0;
    let copy = null; // the state that went into the copy the person speaks of
    let isAsked = false;
    let knowsLive = false;
    for (let misses = 0; ;) {
      const state = await this.#steady();
      this.#before = state;
      const listed = this.#o.listOf(state.report);
      if (state.lists.isLocked) throw new Refusal('changed', 'protected');
      if (!sameLines(this.#o.offered, listed)) throw new Refusal('changed', 'list');

      const isCompared = copy !== null && (await this.#isSameBook(copy, state));
      const hasChanged = copy !== null && !isCompared;
      const advice = copyAdvice(state.lists.gate);
      if (hasChanged || (advice.needsScreen && !isAsked) || (isLive(state.lists) && !knowsLive)) {
        // "Save again?" without another reason: the file on the disk was good enough and is not any more
        const question = { blob: state.blob, hasChanged, advice: advice.needsScreen ? advice : copyAdvice({ ...state.lists.gate, isDirty: true }) };
        const answer = await this.#ask(question);
        if (answer !== 'copied' && answer !== 'without') throw new Refusal('cancelled');
        isAsked = true;
        knowsLive ||= isLive(state.lists);
        copy = answer === 'copied' ? state : null;
        continue; // the person was away from the pane: always read again
      }

      // Styles go for good, and without one step of undo names and rows do too: that this workbook can be compared at all
      // is found out before, not after. Where undo works, the comparison after the names is in time for the styles.
      if ((!hasFirst || !this.#support.hasOneUndo) && !isCompared && !(await this.#isSameBook(state, state))) throw new CompareError();

      const tasks = inBoth(this.#lines, listed);
      const miss = hasFirst ? await this.#namesAndRows(state, tasks) : await this.#styles(state, tasks.styles);
      if (miss === 'person' && this.#areAllLeft) throw new Refusal('cancelled');
      if (miss === null || miss === 'person') return miss;
      misses += 1;
      if (misses > REREADS) throw new Refusal('editing', miss);
    }
  }

  /** "Stop" is an answer too, whether the screen gives one or not. */
  async #ask(question) {
    const { signal, onCopy } = this.#o;
    if (!signal) return onCopy(question);
    let stop;
    const stopped = new Promise((done) => { stop = () => done('cancel'); });
    signal.addEventListener('abort', stop);
    if (signal.aborted) stop();
    try { return await Promise.race([onCopy(question), stopped]); } finally { signal.removeEventListener('abort', stop); }
  }

  /** A comparison that cannot be made says nothing of the copy and would say nothing of the clean-up: a refusal. */
  async #isSameBook(copy, state) {
    this.#say('before'); // a new piece of work, for those who watch how long one takes
    const { report } = await this.#compare(copy, state, noTasks(), this.#o.signal);
    if (report.result === 'failed') throw new CompareError();
    return isClean(report);
  }

  /** An export with lists around it that agree. */
  async #steady() {
    let state;
    for (let turn = 0; turn <= REREADS; turn += 1) {
      state = await this.#take(this.#tasks.rows, this.#o.signal, 'before');
      if (state.isSteady) return state;
    }
    throw new Refusal('editing', 'reading');
  }

  #refused(error) {
    const more = { outcome: 'refused', gate: this.#now?.lists.gate ?? null, before: null };
    if (this.#isStopped) return resultOf({ ...more, reason: 'cancelled' }, this.#tasks);
    if (error instanceof Refusal) {
      const { reason, detail } = error;
      const now = reason === 'changed' ? { report: this.#now.report, before: this.#now.blob, size: { before: this.#now.size, after: null } } : {};
      return resultOf({ ...more, ...now, reason, detail, error: this.#error }, this.#tasks);
    }
    const isBusy = error instanceof ExcelError || (error?.name === 'BookReadError' && ['excel', 'silent'].includes(error.code));
    return resultOf({ ...more, reason: isBusy ? 'busy' : 'failed', error: this.#errorOf('before', error) }, this.#tasks);
  }

  // MARK: reading

  /** Lists, export and the opinion of the core, lists again. */
  async #take(rows, signal, stage) {
    const lists = () => this.#inExcel((context, sync) => takeLists(context, sync, rows));
    this.#say(stage);
    const mark = this.#edits.mark;
    const first = await lists();
    this.#noteSaving(first);
    if (first.isReadOnly && this.#areAllLeft) throw new Refusal('readOnly');
    await this.#edits.hearOwn(this.#o.ownMs);
    this.#edits.expectNothing();
    const { report, read } = await this.#o.client.examine({
      extension: this.#o.extension, language: this.#o.language, signal,
      book: (onChunk, stopped) => this.#o.read({
        office: this.#o.office, excel: this.#o.excel, limit: bookLimit(this.#o.office), keep: true, onChunk, signal: stopped, ...this.#how,
      }),
    });
    const second = stillUnsaved(first, await lists());
    const change = whatChanged(first, second);
    this.#now = { lists: second, report, blob: read.blob, size: read.size, mark, change, isSteady: change === null && !this.#edits.since(mark) };
    return this.#now;
  }

  /** `lists` were taken from Excel just now, before an export: that may drop "not saved yet" by itself. */
  #noteSaving(lists) {
    if (!this.#areAllLeft && isFileCleaned(this.#before.lists.gate, lists.gate)) this.#isSaved = true;
  }

  #compare(before, now, tasks, signal) {
    return this.#o.client.compare({ before: before.blob, book: now.blob, tasks, language: this.#o.language, signal });
  }

  // MARK: changing

  /**
   * Names and empty rows, one step of undo where Excel has it.
   * @returns {Promise<string | null>} why nothing was begun: read again; `person`: stopped after the names
   */
  async #namesAndRows(state, { names, rows }) {
    let miss = null;
    let hasBegun = false;
    try {
      await this.#inExcel(async (context, sync) => {
        const lists = await takeLists(context, sync, this.#tasks.rows);
        miss = this.#missOf(state, lists);
        if (miss !== null) return;
        hasBegun = true;
        const free = ({ sheet }) => sheet === undefined || sheet === null || lists.sheets.get(sheet)?.isLocked === false;
        // an error stays inside: the step of undo is closed as usual, and the ledger is whole
        if (names.length > 0) await this.#removeNames(context, sync, state.lists, names.filter(free));
        if (this.#error || rows.length === 0) return;
        if (this.#isStopped) miss = 'person';
        else await this.#clearRows(context, sync, lists, rows.filter(free), state.mark);
      }, { oneUndo: this.#support.hasOneUndo });
    } catch (error) {
      if (!hasBegun) throw error;
      this.#isUndoWhole = false;
      this.#error ??= this.#errorOf('names', error);
    }
    return miss ?? this.#missedStart();
  }

  /** @returns {Promise<string | null>} why none was deleted */
  async #styles(state, styles) {
    let miss = null;
    let hasBegun = false;
    try {
      await this.#inExcel(async (context, sync) => {
        // the rows too: an undo brings their format back, and Excel may not tell of it
        const lists = await takeLists(context, sync, this.#tasks.rows);
        this.#noteSaving(lists);
        miss = this.#missOf(state, lists);
        if (miss !== null) return;
        hasBegun = true;
        await this.#remove({
          step: 'styles', items: styles, sync, batch: BATCH, ledger: this.#ledger.styles,
          ask: (name) => {
            const style = context.workbook.styles.getItemOrNullObject(name);
            style.load('name,builtIn');
            return { change: () => style.delete(), read: () => (style.isNullObject ? 'gone' : style.name === name && style.builtIn === false) };
          },
          // a style that has just got a cell would take its look away for good
          mayGoOn: () => !this.#edits.since(state.mark),
          beforeChange: () => { this.#areStylesTouched = true; },
        });
      });
    } catch (error) {
      if (!hasBegun) throw error;
      this.#error ??= this.#errorOf('styles', error);
    }
    return miss ?? (this.#areStylesTouched ? null : this.#missedStart());
  }

  /** Edited between the lists and the first change of all: nothing of the step has gone yet, so it can begin anew. */
  #missedStart() {
    if (this.#error?.code !== 'edited' || (this.#error.step !== 'styles' && !this.#areAllLeft)) return null;
    this.#error = null;
    return 'changed';
  }

  /** The last look, in the same `Excel.run` as the change. */
  #missOf(state, lists) {
    if (this.#isStopped) return 'person';
    // `state` is never of a protected or read-only workbook, so either of them is a change
    return whatChanged(state.lists, lists) ?? (this.#edits.since(state.mark) ? 'changed' : null);
  }

  /**
   * Excel for Mac takes the wrong one of two names with the same word: `delete` of the workbook's name removes the name of
   * the sheet that is open now, although reading shows the right one (probe D1). So names of sheets go first, and a
   * workbook's name that still has a namesake goes while a sheet without one is open, all in one request.
   */
  async #removeNames(context, sync, known, names) {
    const { workbook } = context;
    const { worksheets } = workbook;
    const ledger = this.#ledger.names;
    const isOfBook = ({ sheet }) => sheet === undefined || sheet === null;
    const total = names.length;
    for (const task of names) ledger.set(task, 'left');
    const ask = (collection, scope) => (task) => {
      const item = collection(task).getItemOrNullObject(task.name);
      item.load('name,formula,visible,scope');
      const isSame = () => item.name === task.name && item.scope === scope && item.visible === !task.isHidden
        && nameLook(item) === knownName(known, task);
      return { change: () => item.delete(), read: () => (item.isNullObject ? 'gone' : isSame()) };
    };
    const own = names.filter((task) => !isOfBook(task));
    const work = { step: 'names', sync, batch: BATCH, ledger, total };
    if (own.length > 0) await this.#remove({ ...work, items: own, ask: ask((task) => worksheets.getItem(task.sheet).names, 'Worksheet') });
    if (this.#error) return;

    const gone = new Set(own.filter((task) => ledger.get(task) === 'gone'));
    const holders = sheetsOfNames(known, gone);
    const askBook = ask(() => workbook.names, 'Workbook');
    const [alone, paired] = [[], []];
    for (const task of names.filter(isOfBook)) (holders.has(wordOf(task.name)) ? paired : alone).push(task);
    if (alone.length > 0) await this.#remove({ ...work, items: alone, ask: askBook, already: own.length });
    if (this.#error || paired.length === 0) return;

    const free = new Map(paired.map((task) => [task, [...known.sheets]
      .find(([title, { visibility }]) => visibility === 'Visible' && !holders.get(wordOf(task.name)).includes(title))?.[0]]));
    const possible = paired.filter((task) => free.get(task) !== undefined);
    if (possible.length < paired.length) this.#isRefused = true; // every sheet that can be opened has a namesake
    if (possible.length === 0) return;
    const open = worksheets.getActiveWorksheet();
    open.load('name');
    try { await sync(); } catch (error) {
      if (error.isHopeless) this.#error = this.#errorOf('names', error);
      this.#isRefused = true; // a sheet we could not come back to: these names stay
      return;
    }
    await this.#remove({
      ...work, items: possible, already: own.length + alone.length,
      ask: (task) => {
        const asked = askBook(task);
        // asked again: hidden since, it would not open, and a namesake made since would go instead
        const away = worksheets.getItem(free.get(task));
        away.load('visibility');
        const namesake = away.names.getItemOrNullObject(task.name);
        namesake.load('name');
        return {
          read: () => {
            const answer = asked.read();
            return answer === true ? away.visibility === 'Visible' && namesake.isNullObject : answer;
          },
          change: () => {
            away.activate();
            asked.change();
            const back = worksheets.getItem(open.name);
            back.activate();
          },
        };
      },
    });
    if (possible.every((task) => ledger.get(task) === 'gone')) return;
    // an error in the middle leaves the other sheet open
    try {
      const back = worksheets.getItem(open.name);
      back.activate();
      await sync();
    } catch { /* the names are what matters */ }
  }

  #clearRows(context, sync, lists, rows, mark) {
    // the look is that of the whole ticked range; a part of it is judged by its emptiness
    const looks = new Map(this.#tasks.rows.map((task, index) => [keyOf(task), lists.rows[index].look]));
    return this.#remove({
      step: 'rows', items: rows, sync, batch: ROW_BATCH, ledger: this.#ledger.rows,
      // a row put in above moves all the numbers
      mayGoOn: () => !this.#edits.since(mark),
      ask: (task) => {
        const asked = askRows(context, task);
        return {
          change: () => {
            this.#edits.expectOwn(lists.sheets.get(task.sheet).id, task);
            asked.range.clear('RemoveHyperlinks');
          },
          read: () => {
            const { isEmpty, look } = asked.read();
            return isEmpty && look === (looks.get(keyOf(task)) ?? look);
          },
        };
      },
    });
  }

  /**
   * Changes the items in batches. Each is asked for right before its batch, in the request of the batch before it, and is
   * left alone if it is no longer what the list says. After an error Excel keeps an unknown part of the batch: what is
   * still there is tried one by one.
   * @param {{step: string, items: any[], sync: () => Promise<void>, batch: number, ledger: Map<any, string>,
   *   ask: (item: any) => {change: () => void, read: () => boolean | 'gone'}, mayGoOn?: () => boolean, beforeChange?: () => void,
   *   already?: number, total?: number}} work `already` of `total` were done by an earlier call of the same step
   */
  async #remove({ step, items, sync, batch, ledger, ask, mayGoOn = () => true, beforeChange = () => {}, already = 0, total = items.length }) {
    for (const item of items) ledger.set(item, 'left');
    const askAll = (list) => list.map((item) => [item, ask(item)]);
    const sorted = (asked) => asked.filter(([item, now]) => {
      const answer = now.read();
      if (answer === 'gone') ledger.set(item, 'gone');
      return answer === true;
    });
    const mark = (list, status) => { for (const [item] of list) ledger.set(item, status); };
    const isLeft = ([item]) => ledger.get(item) !== 'gone';
    let done = 0;
    let refusals = 0;
    this.#say(step, already, total);
    try {
      let asked = askAll(items.slice(0, batch));
      await sync();
      for (let at = 0; at < items.length; at += batch) {
        const ready = sorted(asked);
        if (!mayGoOn()) throw new ExcelError('edited');
        if (ready.length > 0) beforeChange();
        mark(ready, 'unknown');
        for (const [, { change }] of ready) change();
        const next = items.slice(at + batch, at + 2 * batch);
        asked = askAll(next);
        try {
          await sync();
          mark(ready, 'gone');
          refusals = 0;
        } catch (error) {
          this.#isUndoWhole = false; // what an undo takes back after an error in its group is not known
          if (error.isHopeless) throw error;
          const again = askAll(ready.map(([item]) => item));
          await sync();
          const rest = sorted(again);
          mark(again.filter(isLeft), 'left');
          for (const one of rest) {
            if (!mayGoOn()) throw new ExcelError('edited');
            mark([one], 'unknown');
            one[1].change();
            try {
              await sync();
              mark([one], 'gone');
              refusals = 0;
            } catch (refusal) {
              if (refusal.isHopeless) throw refusal;
              mark([one], 'left');
              this.#isRefused = true;
              refusals += 1;
              if (refusals > REFUSALS) throw refusal;
            }
          }
          asked = askAll(next);
          await sync();
        }
        done = Math.min(items.length, at + batch);
        this.#say(step, already + done, total);
      }
    } catch (error) {
      if (error.code !== 'edited') this.#isUndoWhole = false;
      this.#error ??= this.#errorOf(step, error);
    }
  }

  // MARK: after a change

  async #goOn(stopped) {
    if (this.#areStylesTouched) return this.#last();
    const first = { names: this.#tasks.names, rows: this.#tasks.rows, styles: [] };
    for (let misses = 0; ; misses += 1) {
      // from here on the comparison is worth more than a quick stop
      const state = await this.#look('check', first);
      if (state === null) return this.#result('unchecked');
      if (!isClean(this.#check)) return this.#different();
      if (this.#isBack) return this.#result('stopped', 'undone');
      if (this.#error) return this.#finished();
      const hasStyles = this.#tasks.styles.length > 0;
      if (stopped === 'person' || (hasStyles && this.#isStopped)) return this.#result('stopped', 'person');
      // an undo of a part cannot be told from its numbers, and what cannot be undone waits for a whole account
      if (hasStyles && this.#check.account !== 'exact') return this.#result('stopped', 'unsure');
      if (!hasStyles) {
        // undone while the export was read: the comparison speaks of a workbook that is no more
        if (state.change === 'changed' && misses < REREADS) continue;
        return this.#finished();
      }
      if (state.lists.isReadOnly) return this.#result('stopped', 'readOnly');
      if (state.lists.isLocked) return this.#result('stopped', 'protected');
      // the person agreed to something else: this workbook was their own when they did
      if (isLive(state.lists) && !isLive(this.#before.lists)) return this.#result('stopped', 'live');
      if (!state.isSteady) {
        if (misses === REREADS) return this.#result('stopped', 'editing');
        continue;
      }

      const styles = inBoth(this.#lines, this.#o.listOf(state.report)).styles;
      if (styles.length === 0) return this.#finished();
      let miss;
      try { miss = await this.#styles(state, styles); } catch (error) {
        this.#error ??= this.#errorOf('styles', error); // Excel took no request: none of them has gone
        return this.#result('partly', 'error');
      }
      if (miss === null) return this.#areStylesTouched ? this.#last() : this.#finished();
      if (miss === 'person') return this.#result('stopped', 'person');
      if (miss !== 'changed') return this.#result('stopped', miss);
      if (misses === REREADS) return this.#result('stopped', 'editing');
    }
  }

  /** The comparison after the styles, or after the only step there was. */
  async #last() {
    const state = await this.#look('last', this.#tasks);
    if (state === null) return this.#result('unchecked');
    if (!isClean(this.#check)) return this.#different();
    return this.#isBack ? this.#result('stopped', 'undoneLate') : this.#finished();
  }

  /** Reads the workbook and compares it with the one before. null: it could not be done. */
  async #look(stage, tasks) {
    await this.#settle();
    try {
      const state = await this.#take(this.#tasks.rows, undefined, stage);
      // the comparison would be with a stranger
      if (state.lists.book !== this.#before.lists.book) throw new ExcelError('otherBook');
      const { report } = await this.#compare(this.#before, state, tasks, undefined);
      if (report.result === 'failed') throw new CompareError(); // its counts mean nothing
      this.#check = report;
      // the bytes have been compared, and nobody needs them: the next export comes into the place of this one
      this.#now = { ...state, blob: null };
      return this.#now;
    } catch (error) {
      this.#check = null;
      this.#error ??= this.#errorOf(stage, error);
      return null;
    }
  }

  /** Names and styles nobody could account for: Excel is asked whether they are there. Rows only the core can tell. */
  async #settle() {
    const open = (kind) => [...this.#ledger[kind]].filter(([, status]) => status === 'unknown').map(([task]) => task);
    if (open('names').length + open('styles').length === 0) return;
    try {
      const lists = await this.#inExcel((context, sync) => takeLists(context, sync));
      if (lists.book !== this.#before.lists.book) return;
      for (const task of open('names')) this.#ledger.names.set(task, knownName(lists, task) === undefined ? 'gone' : 'left');
      for (const name of open('styles')) this.#ledger.styles.set(name, lists.styles.has(name) ? 'left' : 'gone');
    } catch { /* they stay unknown */ }
  }

  // MARK: the result

  get #areAllLeft() { return this.#count('gone') + this.#count('unknown') === 0; }

  #count(status) {
    return Object.values(this.#ledger).reduce((sum, items) => sum + [...items.values()].filter((is) => is === status).length, 0);
  }

  /**
   * The core does not confirm that everything the pane removed is gone. Excel took the request, so somebody has put it
   * back: the person has changed their mind, and nothing that cannot be undone may follow. An undo may also take back only
   * a part, or the core may know the numbers only (`account`): then they tell what they can.
   */
  get #isBack() {
    const { removed, notRemoved } = this.#check;
    const gone = (kind) => [...this.#ledger[kind]].filter(([, status]) => status === 'gone').map(([task]) => task);
    const [names, styles, rows] = ['names', 'styles', 'rows'].map(gone);
    const isThere = (kind) => (task) => notRemoved?.[kind].some((other) => keyOf(other) === keyOf(task));
    return names.length > removed.names || names.some(isThere('names')) || (rows.length > 0 && removed.rows === 0)
      || rows.some((task) => notRemoved?.rows.some((other) => overlap(task, other)))
      || (this.#areStylesTouched && (styles.length > removed.styles || styles.some(isThere('styles'))));
  }

  #finished() {
    const { names, styles, rows } = this.#keptCounts();
    if (this.#error?.code === 'edited') return this.#result('stopped', this.#areStylesTouched ? 'editingLate' : 'editing');
    if (this.#error) return this.#result('partly', 'error');
    return names + styles + rows > 0 ? this.#result('partly', this.#isRefused ? 'refused' : 'changed') : this.#result('done');
  }

  #different() {
    const { account, differences, moreDifferences } = this.#check;
    const isEdited = account !== 'unknown' && moreDifferences === 0 && this.#edits.explain(differences, this.#now.lists.sheets, this.#before.mark);
    return { ...this.#result('different', this.#areStylesTouched ? 'late' : 'early'), isEdited };
  }

  /** With an answer of the core: its word. Without: the ledger, and what was never begun is left. */
  #kept() {
    const touched = (kind) => new Set([...this.#ledger[kind]].filter(([, status]) => status !== 'left').map(([task]) => keyOf(task)));
    const left = (kind) => {
      const gone = touched(kind);
      return this.#tasks[kind].filter((task) => !gone.has(keyOf(task)));
    };
    if (!this.#check?.notRemoved) return { names: left('names'), styles: left('styles'), rows: left('rows') };
    return { ...this.#check.notRemoved, styles: this.#areStylesTouched ? this.#check.notRemoved.styles : left('styles') };
  }

  /** Before the styles the core was not asked about them. */
  #keptCounts() {
    const kept = countOf(this.#kept());
    const said = this.#check?.notRemovedCounts;
    return said ? { ...said, styles: this.#areStylesTouched ? said.styles : kept.styles } : kept;
  }

  #result(outcome, detail = null) {
    const of = (kind, status) => [...this.#ledger[kind]].filter(([, is]) => is === status).map(([task]) => task);
    const all = (status) => ({ names: of('names', status), styles: of('styles', status), rows: of('rows', status) });
    const known = this.#check?.removed;
    const removed = known ? { ...known } : countOf(all('gone'));
    const hasGone = of('names', 'gone').length + of('rows', 'gone').length > 0;
    const hasOtherEdits = this.#edits.since(this.#before.mark, true);
    return resultOf({
      outcome, detail, removed,
      keptCounts: this.#keptCounts(),
      unknown: known ? noTasks() : all('unknown'),
      canUndo: hasGone && detail !== 'undone' && this.#support.hasOneUndo && this.#isUndoWhole && !this.#areStylesTouched && !hasOtherEdits,
      hasOtherEdits,
      areStylesTouched: this.#areStylesTouched,
      check: this.#check, report: outcome === 'unchecked' ? null : this.#now.report,
      before: this.#before.blob, size: { before: this.#before.size, after: outcome === 'unchecked' ? null : this.#now.size },
      gate: gateAfter(this.#before.lists.gate, this.#now.lists.gate, this.#isSaved), error: this.#error,
    }, this.#kept());
  }

  #errorOf(step, error) {
    const code = typeof error?.code === 'string' && /^[A-Za-z]{1,60}$/.test(error.code) ? error.code : 'page';
    const more = code === 'tooLarge' ? { size: error.size, limit: error.limit } : {};
    return { step, code, ...more };
  }

  #say(stage, done = 0, total = 0) {
    this.#o.onStage({ stage, done, total, canStop: !this.#areStylesTouched && stage !== 'styles' && stage !== 'last' });
  }
}
