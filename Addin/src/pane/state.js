// What the pane knows and what follows from it: pure functions, no Office.js, no DOM. `reduce(state, event)` gives the
// next state, `state.job` says what the page has to do now, and the screens only draw the state.
//
// A job is work outside of the state: reading the workbook, a question to Excel. Its answer carries the number of the
// job; an answer to a job that is no longer the current one changes nothing. A clean-up is one job of several screens:
// what a person answers on them goes to it as `state.word`.
import { copyAdvice } from './backup.js';

/** From this many unused styles on Excel saves the workbook noticeably faster without them (design 6.1). */
const FASTER = 1000;

const CHECKED = ['xlsx', 'xlsm'];

/** The screen (`panel.no.*`) for every code of `BookReadError` and `CoreError`; `stopped` is «Cancel». */
const NO = {
  book: { tooLarge: 'memory', unavailable: 'old', excel: 'busy', silent: 'busy' },
  core: { load: 'network', outOfMemory: 'memory', crashed: 'unread', silent: 'unread', badAnswer: 'unread' },
};

/** The screens of a clean-up that did not begin (`panel.stop.*`), and what a person can do on them. */
const RETRY = ['editing', 'busy', 'running', 'memory', 'network'];
const CHECK = ['readOnly', 'failed', 'notCompared'];
/** The screen for the code of an error before the first change. One that is not here is `failed`. */
const FAILED = { tooLarge: 'memory', outOfMemory: 'memory', load: 'network', excel: 'busy', unavailable: 'old', notCompared: 'notCompared' };

/** The words for every reason to stop before the styles. */
const STOPPED = {
  person: 'panel.stopped.text', editing: 'panel.stopped.textEditing', live: 'panel.stopped.textLive', protected: 'panel.stopped.textProtected',
  readOnly: 'panel.stopped.textReadOnly', unsure: 'panel.stopped.textUnsure', otherBook: 'panel.stopped.textOther', undone: 'panel.stopped.textUndone',
};
/** The same after some of the styles. */
const STOPPED_LATE = { editingLate: 'panel.stopped.textStyles', undoneLate: 'panel.stopped.textUndoneLate' };

/** The line of step 2 an operation of the core belongs to. An id that is not here is not offered. */
const LINE_OF = new Map([['NAME-001.broken', 'names'], ['NAME-001.ordinary', 'plain'], ['RANGE-001', 'rows'], ['STYLE-003', 'styles']]);

/** What is counted in the result, in this order. */
const KINDS = ['names', 'rows', 'styles'];

/** The lines of step 2, from what can be undone to what cannot. */
export const LINES = Object.freeze(['names', 'plain', 'rows', 'styles']);

/**
 * @typedef {{id: string, text: string, sheet: string | null, address: string | null, visibility: string | null}} Place
 * @typedef {{names: object[], styles: string[], rows: object[]}} Tasks
 * @typedef {{count: number, tasks: Tasks}} Line `count` 0: the line has nothing of its own, only its part in `Together`
 * @typedef {{needs: string[], count: number, tasks: Tasks}} Together names that hold each other over two lines: they go
 *   when both are ticked, and stay otherwise
 * @typedef {object} Report what is left of `PanelReport` after `readReport`
 */

// ---------------------------------------------------------------------------------------------------------------------
// The report of the core. It is made from a workbook nobody vouches for, so nothing in it is taken on trust.

class BadReport extends Error {}

const need = (condition, what) => {
  if (!condition) throw new BadReport(what);
};
const string = (value, what) => (need(typeof value === 'string', what), value);
const optional = (value, what) => (value === undefined || value === null ? null : string(value, what));
const count = (value, what) => (need(Number.isSafeInteger(value) && value >= 0, what), value);
const object = (value, what) => (need(value !== null && typeof value === 'object' && !Array.isArray(value), what), value);
const list = (value, what, read) => (need(Array.isArray(value), what), value.map((item) => read(item)));

/**
 * `PanelReport` (design 9.1, section 3) as the screens use it, or null when it is not one. Fields nobody asked for are
 * left out. A field that is missing or of another type spoils all of it: a part of the answer must not look like the
 * whole. What is well-formed but unknown sets `doubt`, and a workbook in doubt is never called healthy.
 * @returns {Report | null}
 */
export function readReport(raw) {
  try {
    return read(raw);
  } catch (error) {
    if (error instanceof BadReport) return null;
    throw error;
  }
}

function placeReader(prefix) {
  let places = 0;
  return (item) => {
    object(item, 'place');
    return {
      id: `${prefix}-${(places += 1)}`,
      text: string(item.text, 'place.text'),
      sheet: optional(item.sheet, 'place.sheet'),
      address: optional(item.address, 'place.address'),
      visibility: optional(item.visibility, 'place.visibility'),
    };
  };
}

function read(raw) {
  object(raw, 'report');
  need(raw.schema === 1, 'schema');
  const place = placeReader('place');
  const spots = (item) => ({
    places: list(item.places, 'places', place),
    morePlaces: count(item.morePlaces, 'morePlaces'),
  });

  const health = object(raw.health, 'health');
  const kind = string(health.kind, 'health.kind');
  const report = {
    kind,
    title: optional(health.title, 'health.title'),
    text: optional(health.text, 'health.text'),
    totals: {},
    links: list(raw.links, 'links', (item) => ({
      book: string(object(item, 'link').book, 'link.book'),
      formulas: count(item.formulas, 'link.formulas'),
      ...spots(item),
    })),
    moreLinks: raw.moreLinks === undefined || raw.moreLinks === null ? 0 : count(raw.moreLinks, 'moreLinks'),
    protectedSheets: list(raw.protectedSheets, 'protectedSheets', (item) => optional(item, 'protectedSheets')),
    onlyApp: list(raw.onlyApp, 'onlyApp', (item) => string(item, 'onlyApp')),
    problems: list(raw.problems, 'problems', (item) => ({
      title: string(object(item, 'problem').title, 'problem.title'),
      why: optional(item.why, 'problem.why'),
      advice: optional(item.advice, 'problem.advice'),
      ...spots(item),
    })),
    unchecked: [...new Set(list(raw.unchecked, 'unchecked', (item) => string(item, 'unchecked')))],
    opening: string(raw.opening, 'opening'),
    warnings: [],
    lines: {},
    together: null,
    doubt: !['healthy', 'canHeal', 'attention', 'onlyApp', 'refused'].includes(kind),
  };
  if (!['fine', 'namesToBlame', 'otherReasons'].includes(report.opening)) report.opening = 'otherReasons';

  for (const item of list(raw.totals, 'totals', (total) => object(total, 'total'))) {
    const total = { total: count(item.total, 'total.total'), needed: count(item.needed, 'total.needed') };
    if (string(item.kind, 'total.kind') === 'names' || item.kind === 'styles') report.totals[item.kind] = total;
  }

  const treatments = list(raw.treatments, 'treatments', (item) => {
    object(item, 'treatment');
    const tasks = readTasks(item.tasks);
    return {
      id: string(item.id, 'treatment.id'),
      title: string(item.title, 'treatment.title'),
      warnings: list(item.warnings, 'treatment.warnings', (text) => string(text, 'treatment.warnings')),
      removed: count(item.removed, 'treatment.removed'),
      count: sumOf(countOf(tasks)),
      tasks,
    };
  });
  for (const item of treatments) {
    const id = LINE_OF.get(item.id);
    if (id !== undefined && item.count > 0 && fits(id, item.tasks)) {
      const line = (report.lines[id] ??= { count: 0, tasks: noTasks() });
      report.warnings.push(...item.warnings);
      line.count += item.count;
      add(line.tasks, item.tasks);
    } else if (id === undefined) {
      // An operation this page has no words for is not something to tick. The app has the same modules.
      report.onlyApp.push(item.title);
      report.doubt = true;
    } else {
      report.doubt = true;
    }
  }
  // The core repeats a warning in every line it is true of, and each of them can be understood without its line.
  report.warnings = unique(report.warnings);
  for (const item of raw.together === undefined || raw.together === null ? [] : list(raw.together, 'together', readTogether)) {
    // One pair of lines there is. Another one, or a pair of which neither line is offered, this page has no words for.
    if (item === null || report.together !== null || !item.needs.some((id) => report.lines[id])) report.doubt = true;
    else if (item.count > 0) {
      report.together = item;
      for (const id of item.needs) report.lines[id] ??= { count: 0, tasks: noTasks() };
    }
  }
  // Whatever the list says, nothing is offered in a workbook the core refuses.
  if (kind === 'refused') {
    need(report.title !== null && report.text !== null, 'refused without a reason');
    report.lines = {};
    report.together = null;
    report.warnings = [];
  }
  need(verdict(report) !== null, 'an answer without content');
  return deepFreeze(report);
}

const unique = (items) => [...new Set(items)];
const noTasks = () => ({ names: [], styles: [], rows: [] });
const countOf = ({ names, styles, rows }) => ({
  names: names.length, rows: rows.reduce((sum, row) => sum + row.last - row.first + 1, 0), styles: styles.length,
});
const sumOf = (counts) => KINDS.reduce((sum, kind) => sum + counts[kind], 0);

function add(to, from) {
  for (const kind of ['names', 'styles', 'rows']) for (const task of from[kind]) to[kind].push(task);
}

/** A line removes only what its words speak of. */
function fits(line, tasks) {
  const kind = line === 'plain' ? 'names' : line;
  return ['names', 'styles', 'rows'].every((other) => other === kind || tasks[other].length === 0);
}

/** null: not a pair of lines about names. */
function readTogether(raw) {
  const needs = unique(list(object(raw, 'together').needs, 'together.needs', (id) => LINE_OF.get(string(id, 'together.needs'))));
  const tasks = readTasks(raw.tasks);
  if (needs.length !== 2 || !needs.every((id) => id === 'names' || id === 'plain') || !fits('names', tasks)) return null;
  return { needs: LINES.filter((id) => needs.includes(id)), count: tasks.names.length, tasks };
}

function readTasks(raw) {
  object(raw, 'tasks');
  return {
    names: list(raw.names, 'tasks.names', (item) => {
      need(typeof object(item, 'name').isHidden === 'boolean', 'name.isHidden');
      return { name: string(item.name, 'name.name'), sheet: optional(item.sheet, 'name.sheet'), isHidden: item.isHidden };
    }),
    styles: list(raw.styles, 'tasks.styles', (item) => string(item, 'style')),
    rows: list(raw.rows, 'tasks.rows', (item) => {
      const first = count(object(item, 'rows').first, 'rows.first');
      const last = count(item.last, 'rows.last');
      need(first >= 1 && first <= last && last <= 1_048_576, 'rows');
      return { sheet: string(item.sheet, 'rows.sheet'), first, last };
    }),
  };
}

function deepFreeze(value) {
  if (value !== null && typeof value === 'object' && !Object.isFrozen(value)) {
    Object.freeze(value);
    for (const item of Object.values(value)) deepFreeze(item);
  }
  return value;
}

/**
 * The conclusion of step 1. The page draws it from what is in the report and believes the word of the core only when it
 * is the more careful one. null: neither good news nor anything to show.
 * @returns {'refused' | 'canHeal' | 'good' | 'look' | 'program' | 'unsure' | null}
 */
export function verdict(report) {
  if (report.kind === 'refused') return 'refused';
  if (Object.keys(report.lines).length > 0) return 'canHeal';
  if (report.problems.length > 0 || report.links.length > 0) return 'look';
  if (report.unchecked.length > 0 || report.opening !== 'fine') return 'unsure';
  if (report.onlyApp.length > 0) return 'program';
  return report.kind === 'healthy' && !report.doubt ? 'good' : null;
}

// ---------------------------------------------------------------------------------------------------------------------
// The end of a clean-up.

/**
 * What step 3 shows.
 * @typedef {object} Result
 * @property {'done' | 'edited' | 'half' | 'stopped' | 'nothing' | 'unchecked' | 'early' | 'late'} kind
 *   `edited`: what is different lies where somebody edited; `early`: something else is different and undo helps; `late`: it
 *   does not; `unchecked`: there is no comparison, or the answer makes no sense
 * @property {string | null} text a key for the paragraph under the title
 * @property {{kind: string, removed: number, before: number | null, after: number | null}[]} things
 * @property {{names: number, rows: number, styles: number}} kept
 * @property {{names: number, rows: number, styles: number}} unknown touched, and nobody can tell
 * @property {{before: number, after: number} | null} size
 * @property {string[]} links workbooks that are not linked to any more, if both reports prove which
 * @property {number} linksGone how many the core has counted
 * @property {Place[]} places what is different, and `morePlaces`
 * @property {boolean} hasMoved what is left was left alone by the pane, because it is not what it was
 * @property {boolean} hasOtherEdits somebody edited after the first change: every way back takes that along
 * @property {boolean} isRecalculated
 * @property {boolean} canUndo
 * @property {boolean} areStylesTouched
 * @property {boolean} mayNotOpen Excel may refuse the file next time: the earlier one must not be replaced
 * @property {boolean} hasCopy the workbook before the clean-up can be saved
 */

const NOTHING = { names: 0, rows: 0, styles: 0 };
/** The worst honest answer: something was touched, and that is all we know. */
const UNKNOWN = {
  kind: 'unchecked', text: 'panel.result.textPart', things: [], kept: NOTHING, unknown: NOTHING, size: null, links: [], linksGone: 0, places: [], morePlaces: 0,
  hasMoved: false, hasOtherEdits: false, isRecalculated: false, canUndo: false, areStylesTouched: true, mayNotOpen: false, hasCopy: false,
};

const differencesOf = (check) => ({
  places: list(object(check, 'check').differences, 'differences', placeReader('difference')),
  morePlaces: count(check.moreDifferences, 'moreDifferences'),
});

/** @returns {Result} never better than what `HealResult` proves */
function readResult(raw, { hasCopy }, state, report) {
  try {
    return deepFreeze(result(raw, hasCopy === true, state, report));
  } catch (error) {
    if (error instanceof BadReport) return deepFreeze({ ...UNKNOWN, hasCopy: hasCopy === true });
    throw error;
  }
}

function result(raw, hasCopy, state, report) {
  const removed = object(raw.removed, 'removed');
  for (const kind of KINDS) count(removed[kind], `removed.${kind}`);
  const listed = countOf(readTasks(raw.kept));
  // The core may know how many are left and not which: then the list is the word of the pane, and the numbers are not.
  const kept = Object.fromEntries(KINDS.map((kind) => [kind, count(object(raw.keptCounts, 'keptCounts')[kind], `keptCounts.${kind}`)]));
  need(raw.check?.account === 'numbers' || KINDS.every((kind) => kept[kind] === listed[kind]), 'kept');
  const unknown = countOf(readTasks(raw.unknown));
  const areStylesTouched = raw.areStylesTouched !== false;
  const common = {
    ...UNKNOWN, kept, unknown, hasCopy, areStylesTouched, hasOtherEdits: raw.hasOtherEdits === true, canUndo: raw.canUndo === true && !areStylesTouched && state.host.canUndo,
    things: KINDS.filter((kind) => removed[kind] > 0).map((kind) => ({
      kind, removed: removed[kind], ...(unknown[kind] > 0 ? { before: null, after: null } : beforeAfter(kind, removed[kind], state.report, report)),
    })),
  };
  const isWhole = sumOf(kept) + sumOf(unknown) === 0;
  const unchecked = { ...common, text: isWhole && common.things.length > 0 ? 'panel.unchecked.text' : 'panel.result.textPart' };
  if (!['done', 'partly', 'stopped', 'different'].includes(raw.outcome) || !raw.check) return unchecked;

  const { places, morePlaces } = differencesOf(raw.check);
  const size = raw.size && isNumber(raw.size.before) && isNumber(raw.size.after) ? { before: raw.size.before, after: raw.size.after } : null;
  if (raw.outcome === 'different') {
    const different = { ...common, places, morePlaces, text: null };
    if (raw.isEdited === true && places.length > 0 && morePlaces === 0) return { ...different, kind: 'edited', size };
    return { ...different, kind: common.canUndo && raw.detail === 'early' ? 'early' : 'late' };
  }
  // «All as before» only at the word of the core.
  if (!['asPlanned', 'recalculated', 'partlyDone'].includes(raw.check.result) || places.length + morePlaces + sumOf(unknown) > 0) return unchecked;
  const checked = {
    ...common, text: null, isRecalculated: raw.check.result === 'recalculated' || raw.check.recalculated > 0,
    ...goneLinks(raw.check, state.report, report),
  };
  if (common.things.length === 0 && !(raw.outcome === 'stopped' && ['undone', 'undoneLate'].includes(raw.detail))) return { ...checked, kind: 'nothing', canUndo: false };
  if (raw.outcome === 'stopped') {
    // The other words say that the styles were not touched.
    const words = areStylesTouched ? STOPPED_LATE : STOPPED;
    const text = Object.hasOwn(words, raw.detail) ? words[raw.detail] : STOPPED.person;
    return { ...checked, kind: 'stopped', text };
  }
  if (raw.outcome === 'partly' && !['refused', 'changed'].includes(raw.detail) && !isWhole) return { ...checked, kind: 'half', text: 'panel.half.text' };
  return { ...checked, kind: 'done', size, hasMoved: raw.detail === 'changed' };
}

/**
 * The core counts the workbooks nothing leads to any more. Which they are is known only if the two reports show exactly as
 * many missing: the first one lists the links of the formulas and not those of the names.
 */
function goneLinks({ linksGone }, old, now) {
  const all = linksGone === undefined || linksGone === null ? 0 : count(linksGone, 'linksGone');
  if (all === 0 || now === null || now.kind === 'refused' || now.moreLinks > 0) return { links: [], linksGone: all };
  const links = unique(old.links.map(({ book }) => book)).filter((book) => !now.links.some((link) => link.book === book));
  return { links: links.length === all ? links : [], linksGone: all };
}

/** Both numbers from one report, the later one if there is any, so that the line adds up. */
function beforeAfter(kind, removed, old, now) {
  const all = (report) => (kind !== 'rows' ? report.totals[kind]?.total : report.kind === 'refused' ? undefined : report.lines.rows?.count ?? 0);
  if (now !== null && all(now) !== undefined) return { before: all(now) + removed, after: all(now) };
  const before = all(old);
  return before !== undefined && before >= removed ? { before, after: before - removed } : { before: null, after: null };
}

// ---------------------------------------------------------------------------------------------------------------------
// The state.

/**
 * @typedef {{system: 'mac' | 'other', canRead: boolean, canHeal: boolean, canUndo: boolean, canFocusGrid: boolean}} Host
 *   canHeal: ExcelApi 1.14; canUndo: 1.20; canFocusGrid: ExcelApiDesktop 1.1
 * @typedef {{name: string | null, extension: string | null, isSaved: boolean}} Book extension: lower case, without the dot
 * @typedef {{readOnly: boolean, autoSave: boolean | null, isShared: boolean | null, isDirty: boolean | null, wasSaved: boolean | null, isFileCleaned: boolean | null}} Gate
 *   the names of `backup.js`; null: Excel did not say, which counts as the worse answer. After a clean-up `wasSaved` speaks
 *   of the time before it, and `isFileCleaned` says that the file on the disk is a cleaned one
 */

/** Before the first event `opened`. */
export const initial = deepFreeze({
  host: null,
  book: null,
  screen: { name: 'blank' },
  report: null,
  size: null,
  time: null,
  gate: null,
  ticks: { names: false, plain: false, rows: false, styles: false },
  said: null,
  result: null,
  job: null,
  word: null,
  jobs: 0,
});

const noTicks = initial.ticks;
const start = (more = {}) => ({ name: 'start', stopped: false, interrupted: false, ...more });
const begin = (state, job, more) => ({ ...state, word: null, ...more, jobs: state.jobs + 1, job: { id: state.jobs + 1, ...job } });
/** What a person says to the clean-up that is running: `offer` (the save window), `answer` or `stop`. */
const tell = (state, word, screen) => ({ ...state, screen, jobs: state.jobs + 1, word: { id: state.jobs + 1, ...word } });
/** Only the stages of what was ticked; `check` is there when the names and the rows come before the styles. */
const stagesOf = (lines) => {
  const has = (kind) => lines.some(({ tasks }) => tasks[kind].length > 0);
  return ['before', has('names') && 'names', has('rows') && 'rows', (has('names') || has('rows')) && 'check', has('styles') && 'styles', has('styles') && 'last'].filter(Boolean);
};
const healing = (lines) => ({ name: 'healing', stages: Object.freeze(stagesOf(lines)), stage: 'before', done: 0, total: 0, canStop: true, isStopping: false, isQuiet: false });
const isNumber = (value) => Number.isSafeInteger(value) && value >= 0;

/** Every event has a `type`; an event that has no meaning on the present screen changes nothing. */
export function reduce(state, event) {
  const handler = Object.hasOwn(ON, event.type) ? ON[event.type] : null;
  if (handler === null) throw new RangeError(`no such event: ${event.type}`);
  if (ANSWERS.has(event.type) && (state.job === null || event.job !== state.job.id || !ANSWERS.get(event.type).includes(state.job.kind))) {
    return state;
  }
  const next = handler(state, event);
  return next === state ? state : deepFreezeTop(next);
}

/** The report inside is frozen already: a tick must not walk through a hundred thousand names. */
function deepFreezeTop(state) {
  for (const key of ['host', 'book', 'screen', 'gate', 'ticks', 'said', 'job', 'word']) if (state[key] !== null) Object.freeze(state[key]);
  return Object.freeze(state);
}

/** Which jobs an answer belongs to. */
const ANSWERS = new Map([
  ['check.book', ['check']],
  ['check.progress', ['check']],
  ['check.done', ['check']],
  ['check.failed', ['check']],
  ['gate.done', ['gate']],
  ['gate.failed', ['gate']],
  ['show.done', ['show']],
  ['page.done', ['page']],
  ['page.failed', ['page']],
  ['copy.done', ['copy']],
  ['forget.done', ['forget']],
  ['heal.copy', ['heal']],
  ['heal.stage', ['heal']],
  ['heal.quiet', ['heal']],
  ['heal.done', ['heal']],
  ['heal.failed', ['heal']],
  ['grid.done', ['grid']],
  ['grid.failed', ['grid']],
  ['undone.done', ['undone']],
  ['undone.failed', ['undone']],
]);

const ON = {
  opened(state, { host, book, interrupted = false }) {
    const next = { ...state, host: { ...host }, book: { ...book } };
    return host.canRead ? { ...next, screen: start({ interrupted }) } : { ...next, screen: { name: 'no', kind: 'old' } };
  },

  /** «Check», «Check again», «Try again»: always a new reading, and the ticks go. */
  check(state) {
    if (!canCheck(state.screen) || state.job?.kind === 'heal') return state;
    return begin(state, { kind: 'check' }, {
      screen: { name: 'progress', phase: 'reading', done: 0, total: 0 },
      report: null, size: null, time: null, gate: null, ticks: noTicks, said: null, result: null,
    });
  },
  /** The name came later than the pane: Excel is asked for it. */
  book(state, { book }) {
    return state.screen.name === 'start' ? { ...state, book: { ...book } } : state;
  },
  /** «Do not remind me»: a check does not take the warning off, nobody knows whether it is the same workbook. */
  forget(state) {
    return state.screen.name === 'start' && state.screen.interrupted ? begin(state, { kind: 'forget' }, { screen: { ...state.screen, interrupted: false } }) : state;
  },
  'forget.done': (state) => ({ ...state, job: null }),
  /** Before the first byte: what is open now. It may have been saved as another file since the pane was opened. */
  'check.book'(state, { book }) {
    const next = { ...state, book: { ...book } };
    if (book.extension === null || CHECKED.includes(book.extension)) return next;
    return { ...next, job: null, screen: { name: 'no', kind: 'format', extension: book.extension } };
  },
  /** While `reading`, `done` and `total` are bytes; `total` 0: not known. */
  'check.progress'(state, { phase, done, total }) {
    if (!['reading', 'looking'].includes(phase) || !isNumber(done) || !isNumber(total) || done > total) return state;
    if (phase === 'reading' && state.screen.phase === 'looking') return state;
    return { ...state, screen: { name: 'progress', phase, done, total } };
  },
  'check.done'(state, { report: raw, size, time }) {
    const report = readReport(raw);
    if (report === null) return refuse(state, 'unread');
    return { ...state, job: null, screen: { name: 'health' }, report, size: isNumber(size) ? size : null, time };
  },
  /** `source`: 'book' for `BookReadError`, 'core' for the rest; `size` and `limit`, in bytes, come with `tooLarge`. */
  'check.failed'(state, { source, code, size, limit }) {
    if (code === 'stopped') return { ...state, job: null, screen: start({ stopped: true }) };
    const screens = source === 'book' ? NO.book : NO.core;
    return refuse(state, Object.hasOwn(screens, code) ? screens[code] : 'unread', { size, limit });
  },
  cancel(state) {
    if (state.screen.name === 'preparing') return ON.stop(state);
    return state.job?.kind === 'check' ? { ...state, job: null, screen: start({ stopped: true }) } : state;
  },

  /** From step 1: may this workbook be changed at all? Asked before a person ticks anything. */
  next(state) {
    if (state.screen.name !== 'health' || state.job?.kind === 'gate' || verdict(state.report) !== 'canHeal') return state;
    if (!state.host.canHeal) return { ...state, job: null, said: null, screen: { name: 'stop', kind: 'old' } };
    return begin(state, { kind: 'gate' }, { said: null });
  },
  'gate.done'(state, { gate }) {
    if (typeof gate?.readOnly !== 'boolean') return ON['gate.failed'](state);
    const next = { ...state, job: null, gate: readGate(gate) };
    return { ...next, screen: gate.readOnly ? { name: 'stop', kind: 'readOnly' } : { name: 'choose' } };
  },
  'gate.failed'(state) {
    return { ...state, job: null, said: { at: 'next', key: 'panel.show.busy', values: {}, bad: true } };
  },
  back(state) {
    const { name, kind } = state.screen;
    if (state.report === null || state.job?.kind === 'heal' || !(name === 'choose' || (name === 'stop' && kind !== 'changed'))) return state;
    return { ...state, job: null, said: null, screen: { name: 'health' } };
  },

  tick(state, { line, on }) {
    if (state.screen.name !== 'choose' || state.job?.kind === 'heal' || !Object.hasOwn(state.report.lines, line)) return state;
    if (state.ticks[line] === (on === true) || (on === true && !canTick(state, line))) return state;
    const ticks = { ...state.ticks, [line]: on === true };
    // A line that has nothing without the other one does not stay ticked without it.
    for (const id of LINES) if (ticks[id] && !canTick({ ...state, ticks }, id)) ticks[id] = false;
    return { ...state, said: null, ticks };
  },
  /** The button of step 2. The workbook is read first; until then nobody knows whether the screen of the copy comes. */
  heal(state) {
    if (state.screen.name !== 'choose' || state.job?.kind === 'heal' || !isTicked(state)) return state;
    const tasks = tickedTasks(state);
    const screen = copyComesFirst(state) ? { name: 'preparing', isStopping: false, isQuiet: false } : healing(tasks);
    return begin(state, { kind: 'heal', tasks, offered: offeredTasks(state.report) }, { said: null, screen });
  },
  /** The question of the copy: `advice` of `copyAdvice`, and whether the workbook is another one than in the copy. */
  'heal.copy'(state, { advice, hasChanged }) {
    const { text, byHand } = advice;
    return { ...state, screen: { name: 'copy', kind: hasChanged ? 'changed' : 'first', text, byHand } };
  },
  /** «Save a copy…»: whether a file was written nobody can tell, so the next screen asks. */
  offer(state) {
    return state.screen.name === 'copy' ? tell(state, { kind: 'offer' }, { ...state.screen, kind: 'asked' }) : state;
  },
  /** `copied`, `without` or `cancel`. */
  answer(state, { value }) {
    const { name, kind } = state.screen;
    if (name !== 'copy' || !(value === 'cancel' || value === (kind === 'asked' ? 'copied' : 'without'))) return state;
    return tell(state, { kind: 'answer', value }, value === 'cancel' ? state.screen : healing(state.job.tasks));
  },
  'heal.stage'(state, { stage, done, total, canStop }) {
    const { name, isStopping } = state.screen;
    if (name === 'preparing' && stage === 'before') return state;
    const screen = healing(state.job.tasks);
    if (!screen.stages.includes(stage)) return state;
    const isKnown = isNumber(done) && isNumber(total) && done <= total;
    return { ...state, screen: { ...screen, stage, done: isKnown ? done : 0, total: isKnown ? total : 0, canStop: canStop === true, isStopping: isStopping === true } };
  },
  /** Nothing was heard for long. Excel may be silent for a minute before the clean-up gives up on it. */
  'heal.quiet'(state) {
    return ['healing', 'preparing'].includes(state.screen.name) ? { ...state, screen: { ...state.screen, isQuiet: true } } : state;
  },
  /** «Stop»: the step already started is finished, so the screen stays. */
  stop(state) {
    const { name, canStop, isStopping } = state.screen;
    if (!(name === 'preparing' || (name === 'healing' && canStop)) || isStopping) return state;
    return tell(state, { kind: 'stop' }, { ...state.screen, isStopping: true });
  },
  /** `result` is a `HealResult`; `hasCopy`: the workbook before the clean-up can be saved. */
  'heal.done'(state, { result: raw, time, hasCopy }) {
    const isObject = raw !== null && typeof raw === 'object';
    if (isObject && raw.outcome === 'refused' && raw.areStylesTouched === false && KINDS.every((kind) => raw.removed?.[kind] === 0)) {
      return refused(state, raw, time);
    }
    const report = isObject && raw.report ? readReport(raw.report) : null;
    const read = isObject ? readResult(raw, { hasCopy }, state, report) : UNKNOWN;
    // Names to blame may be gone now; without a new report nobody can tell.
    const result = deepFreeze({ ...read, mayNotOpen: (report ?? state.report).opening !== 'fine' });
    return {
      ...state, job: null, said: null, result, report, time: time ?? null, ticks: noTicks, gate: isObject ? readGate(raw.gate) : null,
      screen: { name: 'result', kind: result.kind },
    };
  },
  /** An error of the page itself: `heal` never throws. */
  'heal.failed'(state, { code }) {
    const { name, stage } = state.screen;
    if (name === 'healing' && stage !== 'before') return ON['heal.done'](state, { result: null });
    return refused(state, { reason: 'failed', error: { code } });
  },
  /** «See the new list». */
  see(state) {
    return state.screen.name === 'stop' && state.screen.kind === 'changed' ? { ...state, screen: { name: 'health' } } : state;
  },
  /** «Try again» after something that passes: the ticks are still there. */
  retry(state) {
    return state.screen.name === 'stop' && RETRY.includes(state.screen.kind) ? { ...state, screen: { name: 'choose' } } : state;
  },

  show(state, { place: id }) {
    if (['gate', 'heal', 'check', 'undone'].includes(state.job?.kind)) return state;
    const place = placeOf(state, id);
    return place === null || !canShow(place) ? state : begin(state, { kind: 'show', place }, { said: null });
  },
  'show.done'(state, { outcome }) {
    const { id, sheet, address } = state.job.place;
    const said = outcome === 'done' ? { key: 'panel.show.done', values: { sheet, cells: address } }
      : outcome === 'hidden' ? { key: 'panel.show.hidden', values: { sheet } }
        : outcome === 'gone' ? { key: 'panel.show.gone', values: { sheet } } : { key: 'panel.show.busy', values: {} };
    return { ...state, job: null, said: { at: id, ...said, bad: outcome !== 'done' } };
  },

  page(state) {
    return state.job === null || ['show', 'page'].includes(state.job.kind) ? begin(state, { kind: 'page' }, { said: null }) : state;
  },
  'page.done': (state) => ({ ...state, job: null }),
  'page.failed': (state) => ({ ...state, job: null, said: { at: 'page', key: 'panel.page.failed', values: {}, bad: true } }),

  /** «Save a copy…» in the line of step 2 and «Save the earlier workbook…» of step 3. */
  copy(state) {
    const { name, kind } = state.screen;
    const isOffered = name === 'choose' ? offersCopy(state) : name === 'result' && kind !== 'early' && state.result.hasCopy;
    if (state.job !== null || !isOffered) return state;
    return begin(state, { kind: 'copy' }, { said: { at: 'copy', key: 'panel.choose.copySaid', values: {}, bad: false } });
  },
  'copy.done': (state) => ({ ...state, job: null }),

  /** «Go to the Grid»: the keys that undo work only there. */
  grid(state) {
    return state.screen.name === 'result' && state.result.canUndo && state.job === null ? begin(state, { kind: 'grid' }, { said: null }) : state;
  },
  'grid.done': (state) => ({ ...state, job: null, said: { at: 'grid', key: 'panel.result.toGridSaid', values: {}, bad: false } }),
  'grid.failed': (state) => ({ ...state, job: null, said: { at: 'grid', key: 'panel.show.busy', values: {}, bad: true } }),

  /** «Undone, Check»: the workbook is compared with the one before the clean-up. */
  undone(state) {
    const { name, kind } = state.screen;
    return name === 'result' && kind === 'early' && [undefined, 'show'].includes(state.job?.kind) ? begin(state, { kind: 'undone' }, { said: null }) : state;
  },
  /** `check` is a `CheckReport`. */
  'undone.done'(state, { check }) {
    let found;
    try { found = differencesOf(check); } catch { return ON['undone.failed'](state); }
    const hasNone = found.places.length + found.morePlaces === 0;
    if (hasNone && ['asPlanned', 'recalculated'].includes(check.result)) return { ...state, job: null, said: null, screen: { name: 'undone' } };
    if (check.result !== 'different') return ON['undone.failed'](state);
    return { ...state, job: null, said: null, result: deepFreeze({ ...state.result, ...found, kind: 'late', canUndo: false }), screen: { name: 'result', kind: 'late' } };
  },
  'undone.failed': (state) => ({ ...state, job: null, said: { at: 'undone', key: 'panel.unchecked.title', values: {}, bad: true } }),
};

/** The clean-up ended before the first change. */
function refused(before, { reason, detail, error, report: raw, size, gate }, time) {
  const state = { ...before, gate: readGate(gate) ?? before.gate };
  if (reason === 'cancelled') return { ...state, job: null, said: { at: 'heal', key: 'panel.stop.same', values: {}, bad: false }, screen: { name: 'choose' } };
  if (reason === 'changed') {
    const report = readReport(raw);
    if (report === null) return refuse(state, 'unread');
    const bytes = size?.before;
    return { ...state, job: null, said: null, report, size: isNumber(bytes) ? bytes : null, time: time ?? null, gate: null, ticks: noTicks, screen: { name: 'stop', kind: 'changed' } };
  }
  const code = error?.code;
  if (code === 'tooLarge' && error.size > error.limit) return refuse(state, 'memory', error);
  const kind = reason === 'readOnly' || detail === 'readOnly' ? 'readOnly'
    : reason === 'old' || reason === 'editing' ? reason
      : reason === 'busy' ? (detail === 'running' ? 'running' : 'busy')
        : reason === 'failed' && Object.hasOwn(FAILED, code) ? FAILED[code] : 'failed';
  return { ...state, job: null, said: null, screen: { name: 'stop', kind } };
}

/** Checking again is offered wherever nothing on the screen would be lost by it. */
function canCheck({ name, kind, over }) {
  if (name === 'no') return kind !== 'old' && !over;
  if (name === 'stop') return CHECK.includes(kind);
  return ['start', 'health', 'undone'].includes(name) || (name === 'result' && !['early', 'late'].includes(kind));
}

/** What Excel says of the workbook. What it did not say is null. */
function readGate(raw) {
  if (typeof raw !== 'object' || raw === null) return null;
  const facts = ['autoSave', 'isShared', 'isDirty', 'wasSaved', 'isFileCleaned'].map((key) => [key, typeof raw[key] === 'boolean' ? raw[key] : null]);
  return { readOnly: raw.readOnly === true, ...Object.fromEntries(facts) };
}

function refuse(state, kind, { size, limit } = {}) {
  const screen = { name: 'no', kind };
  // A smaller workbook the memory did not suffice for: «up to 20 MB, and this one is 15 MB» would make no sense.
  if (kind === 'memory') screen.over = isNumber(size) && isNumber(limit) && size > limit ? Object.freeze({ size, limit }) : null;
  if (kind === 'format') screen.extension = state.book.extension;
  return { ...state, job: null, report: null, gate: null, ticks: noTicks, said: null, result: null, screen };
}

// ---------------------------------------------------------------------------------------------------------------------
// What follows from the state.

/** The places on the screen, whatever they belong to. */
export function placeOf({ report, result }, id) {
  for (const item of [...(result ? [result] : []), ...(report ? [...report.problems, ...report.links] : [])]) {
    const place = item.places.find((candidate) => candidate.id === id);
    if (place) return place;
  }
  return null;
}

export const canShow = (place) => Boolean(place.sheet) && Boolean(place.address);
export const isTicked = (state) => LINES.some((line) => state.ticks[line]);
/** The changes reach the file, and maybe other people, at once, or nobody can say that they do not. */
export const isLive = ({ gate }) => gate?.autoSave !== false || gate.isShared !== false;
/** The file on the disk is no copy to go back to, so a screen of its own offers one. */
export const copyComesFirst = (state) => copyAdvice(state.gate).needsScreen;
/** «Save a copy…» on step 2: something ticked can be brought back by a copy only, and no screen of the copy follows. */
export const offersCopy = (state) => !copyComesFirst(state) && (state.ticks.styles || (!state.host.canUndo && isTicked(state)));
export const isFaster = (line) => line.count >= FASTER;

/** @typedef {{id: string, tasks: Tasks}[]} Lines what `heal` takes: a line of step 2 is consented to as a whole */

/** All that step 2 offers in a report, ticked or not; what takes two ticks is a line of its own. @returns {Lines} */
export function offeredTasks(report) {
  const lines = LINES.filter((id) => report?.lines[id]?.count > 0).map((id) => ({ id, tasks: report.lines[id].tasks }));
  return report?.together ? [...lines, { id: report.together.needs.join('+'), tasks: report.together.tasks }] : lines;
}

/** The lines that are ticked, as the core wrote them. @returns {Lines} */
export const tickedTasks = (state) => offeredTasks(state.report).filter(({ id }) => id.split('+').every((line) => state.ticks[line]));

/** A line without anything of its own can be ticked only after the one it goes with. */
export function canTick({ report, ticks }, line) {
  const { lines, together } = report;
  return lines[line].count > 0 || together.needs.every((id) => id === line || ticks[id]);
}
/** Whether what takes both lines goes too. */
export const goesTogether = ({ report, ticks }) => report.together !== null && report.together.needs.every((id) => ticks[id]);

/** The sentence above «Clean up»: a key, and whether it speaks of the keys that undo. */
export function choiceNote(state) {
  if (!isTicked(state)) return { key: 'panel.choose.none', undo: false };
  if (!state.host.canUndo) return { key: 'panel.choose.onlyCopy', undo: false };
  if (!state.ticks.styles) return { key: 'panel.choose.canUndo', undo: true };
  return isLive(state) ? { key: 'panel.choose.onlyCopy', undo: false } : { key: 'panel.choose.cannotUndo', undo: true };
}
