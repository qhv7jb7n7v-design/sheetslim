// What the pane knows and what follows from it: pure functions, no Office.js, no DOM. `reduce(state, event)` gives the
// next state, `state.job` says what the page has to do now, and the screens only draw the state.
//
// A job is work outside of the state: reading the workbook, a question to Excel. Its answer carries the number of the
// job; an answer to a job that is no longer the current one changes nothing.

/** From this many unused styles on Excel saves the workbook noticeably faster without them (design 6.1). */
const FASTER = 1000;

const CHECKED = ['xlsx', 'xlsm'];

/** The screen (`panel.no.*`) for every code of `BookReadError` and `CoreError`; `stopped` is «Cancel». */
const NO = {
  book: { tooLarge: 'memory', unavailable: 'old', excel: 'busy', silent: 'busy' },
  core: { load: 'network', outOfMemory: 'memory', crashed: 'unread', silent: 'unread', badAnswer: 'unread' },
};
const STOPS = ['readOnly', 'old', 'changed', 'editing'];

/** The line of step 2 an operation of the core belongs to. An id that is not here is not offered. */
const LINE_OF = new Map([
  ['NAME-001.broken', 'names'],
  ['NAME-001.external', 'names'],
  ['NAME-001.ordinary', 'plain'],
  ['NAME-001.hidden', 'plain'],
  ['RANGE-001', 'rows'],
  ['RANGE-001.tail', 'rows'],
  ['STYLE-003', 'styles'],
]);

/** The lines of step 2, from what can be undone to what cannot. */
export const LINES = Object.freeze(['names', 'plain', 'rows', 'styles']);

/**
 * @typedef {{id: string, text: string, sheet: string | null, address: string | null, visibility: string | null}} Place
 * @typedef {{names: object[], styles: string[], rows: object[]}} Tasks
 * @typedef {{count: number, warnings: string[], tasks: Tasks}} Line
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

function read(raw) {
  object(raw, 'report');
  need(raw.schema === 1, 'schema');
  let places = 0;
  const place = (item) => {
    object(item, 'place');
    return {
      id: `place-${(places += 1)}`,
      text: string(item.text, 'place.text'),
      sheet: optional(item.sheet, 'place.sheet'),
      address: optional(item.address, 'place.address'),
      visibility: optional(item.visibility, 'place.visibility'),
    };
  };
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
      count: tasks.names.length + tasks.styles.length + tasks.rows.reduce((sum, row) => sum + row.last - row.first + 1, 0),
      tasks,
    };
  });
  const offered = [];
  for (const item of treatments) {
    const id = LINE_OF.get(item.id);
    if (id !== undefined && item.count > 0 && fits(id, item.tasks)) {
      offered.push(item);
      const line = (report.lines[id] ??= { count: 0, warnings: [], tasks: noTasks() });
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
  // What is true of every line (a signature, macros that could not be read) is said once, above them.
  report.warnings = unique(offered[0]?.warnings ?? []).filter((text) => offered.every((item) => item.warnings.includes(text)));
  for (const item of offered) {
    const line = report.lines[LINE_OF.get(item.id)];
    line.warnings = unique([...line.warnings, ...item.warnings]).filter((text) => !report.warnings.includes(text));
  }
  // Whatever the list says, nothing is offered in a workbook the core refuses.
  if (kind === 'refused') {
    need(report.title !== null && report.text !== null, 'refused without a reason');
    report.lines = {};
    report.warnings = [];
  }
  need(verdict(report) !== null, 'an answer without content');
  return deepFreeze(report);
}

const unique = (items) => [...new Set(items)];
const noTasks = () => ({ names: [], styles: [], rows: [] });

function add(to, from) {
  for (const kind of ['names', 'styles', 'rows']) for (const task of from[kind]) to[kind].push(task);
}

/** A line removes only what its words speak of. */
function fits(line, tasks) {
  const kind = line === 'plain' ? 'names' : line;
  return ['names', 'styles', 'rows'].every((other) => other === kind || tasks[other].length === 0);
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
// The state.

/**
 * @typedef {{system: 'mac' | 'other', canRead: boolean, canHeal: boolean, canUndo: boolean, canFocusGrid: boolean}} Host
 *   canHeal: ExcelApi 1.14; canUndo: 1.20; canFocusGrid: ExcelApiDesktop 1.1
 * @typedef {{name: string | null, extension: string | null, isSaved: boolean}} Book extension: lower case, without the dot
 * @typedef {{readOnly: boolean, autoSave: boolean | null, isShared: boolean | null, isDirty: boolean | null, wasSaved: boolean | null}} Gate
 *   the names of `backup.js`; null: Excel did not say, which counts as the worse answer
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
  job: null,
  jobs: 0,
});

const noTicks = initial.ticks;
const start = (more = {}) => ({ name: 'start', stopped: false, interrupted: false, ...more });
const begin = (state, job, more) => ({ ...state, ...more, jobs: state.jobs + 1, job: { id: state.jobs + 1, ...job } });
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
  for (const key of ['host', 'book', 'screen', 'gate', 'ticks', 'said', 'job']) if (state[key] !== null) Object.freeze(state[key]);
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
  ['heal.refused', ['heal']],
]);

const ON = {
  opened(state, { host, book, interrupted = false }) {
    const next = { ...state, host: { ...host }, book: { ...book } };
    return host.canRead ? { ...next, screen: start({ interrupted }) } : { ...next, screen: { name: 'no', kind: 'old' } };
  },

  /** «Check», «Check again», «Try again»: always a new reading, and the ticks go. */
  check(state) {
    const { name, kind } = state.screen;
    const possible = ['start', 'health', 'stop', 'no', 'choose'].includes(name) && !(name === 'no' && ['old', 'memory'].includes(kind));
    if (!possible || state.job?.kind === 'heal') return state;
    return begin(state, { kind: 'check' }, {
      screen: { name: 'progress', phase: 'reading', done: 0, total: 0 },
      report: null, size: null, time: null, gate: null, ticks: noTicks, said: null,
    });
  },
  /** The name came later than the pane: Excel is asked for it. */
  book(state, { book }) {
    return state.screen.name === 'start' ? { ...state, book: { ...book } } : state;
  },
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
    const facts = ['autoSave', 'isShared', 'isDirty', 'wasSaved'].map((key) => [key, typeof gate[key] === 'boolean' ? gate[key] : null]);
    const next = { ...state, job: null, gate: { readOnly: gate.readOnly, ...Object.fromEntries(facts) } };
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
    if (state.ticks[line] === (on === true)) return state;
    return { ...state, said: null, ticks: { ...state.ticks, [line]: on === true } };
  },
  /** The button of step 2. H5 goes on from here: `job.copyFirst` says whether the screen of the copy comes first. */
  heal(state) {
    if (state.screen.name !== 'choose' || state.job?.kind === 'heal' || !isTicked(state)) return state;
    return begin(state, { kind: 'heal', copyFirst: copyComesFirst(state), tasks: tickedTasks(state) }, { said: null });
  },
  /** Nothing was touched yet and nothing will be. `changed` brings the new report with it. */
  'heal.refused'(state, { reason, report: raw, size, time }) {
    if (!STOPS.includes(reason)) return { ...state, job: null };
    const next = { ...state, job: null, said: null, screen: { name: 'stop', kind: reason } };
    if (reason !== 'changed') return next;
    const report = readReport(raw);
    return report === null ? refuse(state, 'unread') : { ...next, report, size: isNumber(size) ? size : null, time, gate: null, ticks: noTicks };
  },
  /** «See the new list». */
  see(state) {
    return state.screen.name === 'stop' && state.screen.kind === 'changed' ? { ...state, screen: { name: 'health' } } : state;
  },
  /** «Try again» while the workbook was being edited: the ticks are still there. */
  retry(state) {
    return state.screen.name === 'stop' && state.screen.kind === 'editing' ? { ...state, screen: { name: 'choose' } } : state;
  },

  show(state, { place: id }) {
    if (state.report === null || ['gate', 'heal', 'check'].includes(state.job?.kind)) return state;
    const place = placeOf(state.report, id);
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

  /** «Save a copy…» in the line of step 2. Whether a file was written nobody can tell. */
  copy(state) {
    if (state.screen.name !== 'choose' || state.job !== null || !offersCopy(state)) return state;
    return begin(state, { kind: 'copy' }, { said: { at: 'copy', key: 'panel.choose.copySaid', values: {}, bad: false } });
  },
  'copy.done': (state) => ({ ...state, job: null }),
};

function refuse(state, kind, { size, limit } = {}) {
  const screen = { name: 'no', kind };
  // A smaller workbook the memory did not suffice for: «up to 20 MB, and this one is 15 MB» would make no sense.
  if (kind === 'memory') screen.over = isNumber(size) && isNumber(limit) && size > limit ? Object.freeze({ size, limit }) : null;
  if (kind === 'format') screen.extension = state.book.extension;
  return { ...state, job: null, report: null, gate: null, ticks: noTicks, said: null, screen };
}

// ---------------------------------------------------------------------------------------------------------------------
// What follows from the state.

/** The places of the report, whatever they belong to. */
export function placeOf(report, id) {
  for (const item of [...report.problems, ...report.links]) {
    const place = item.places.find((candidate) => candidate.id === id);
    if (place) return place;
  }
  return null;
}

export const canShow = (place) => Boolean(place.sheet) && Boolean(place.address);
export const isTicked = (state) => LINES.some((line) => state.ticks[line]);
/** The changes reach the file, and maybe other people, at once, or nobody can say that they do not. */
export const isLive = (state) => state.gate !== null && (state.gate.autoSave !== false || state.gate.isShared !== false);
/** The file on the disk is no copy to go back to, so a screen of its own offers one: `needsScreen` of `copyAdvice`. */
export const copyComesFirst = (state) => state.gate !== null && (isLive(state) || state.gate.wasSaved !== true || state.gate.isDirty !== false);
/** «Save a copy…» on step 2: something ticked can be brought back by a copy only, and no screen of the copy follows. */
export const offersCopy = (state) => !copyComesFirst(state) && (state.ticks.styles || (!state.host.canUndo && isTicked(state)));
export const isFaster = (line) => line.count >= FASTER;

/** `HealTasks` of all that is ticked, as the core wrote them. @returns {Tasks} */
export function tickedTasks(state) {
  const tasks = noTasks();
  for (const line of LINES) if (state.ticks[line]) add(tasks, state.report.lines[line].tasks);
  return tasks;
}

/** The sentence above «Clean up»: a key, and whether it speaks of the keys that undo. */
export function choiceNote(state) {
  if (!isTicked(state)) return { key: 'panel.choose.none', undo: false };
  if (!state.host.canUndo) return { key: 'panel.choose.onlyCopy', undo: false };
  if (!state.ticks.styles) return { key: 'panel.choose.canUndo', undo: true };
  return isLive(state) ? { key: 'panel.choose.onlyCopy', undo: false } : { key: 'panel.choose.cannotUndo', undo: true };
}
