// An Excel that can be cleaned up, and a core that knows what should go. As the probe A1 saw Excel: it keeps no
// protection, is silent about most edits, keeps what was done before an error, and the deletion of a style ends the
// history of undo. `isDirty` is true from the first change on (there it always is). An error in a group: what an undo does then is not known, so the
// history here ends. Everything the pane may not call falls here, and so does every assignment.

export class Forbidden extends Error {}

const failure = (code) => Object.assign(new Error(`Excel says: ${SECRET}`), { name: 'RichApi.Error', code, debugInfo: { errorLocation: SECRET } });
/** Stands in every text of the workbook and of the errors: it must not come out in an error of the pane. */
export const SECRET = 'СЕКРЕТ';

export const newBook = () => ({
  book: 'Бюджет.xlsx', readOnly: false, autoSave: false, isDirty: true, wasSaved: true, isShared: false, isLocked: false, active: 'Данные',
  sheets: [
    { id: 'A', name: 'Данные', isLocked: false, visibility: 'Visible', data: [1, 2, 3], format: [10, 11, 12, 13, 14, 20, 21], cells: { A1: '1' } },
    { id: 'B', name: 'Свод', isLocked: false, visibility: 'Visible', data: [1], format: [5], cells: { A1: '=1' } },
  ],
  names: [
    ...Array.from({ length: 6 }, (_, at) => ({ sheet: null, name: `${SECRET}_${at}`, formula: '=#REF!', visible: at !== 1, unused: true })),
    { sheet: 'Свод', name: `${SECRET}_0`, formula: '=#REF!', visible: true, unused: true },
    { sheet: null, name: 'Ставка', formula: '=Данные!$A$1', visible: true, unused: false },
    { sheet: 'Свод', name: 'Print_Area', formula: '=Свод!$A$1', visible: true, unused: false },
  ],
  styles: [
    { name: 'Normal', builtIn: true, unused: true }, { name: 'Нужный', builtIn: false, unused: false },
    ...Array.from({ length: 5 }, (_, at) => ({ name: `${SECRET} стиль ${at}`, builtIn: false, unused: true })),
  ],
});

/**
 * @param {object} model of `newBook`
 * @param {{api?: number, onSync?: (number: number, model: object, tell: (name: string, event: object) => void) => void,
 *   fail?: (number: number, ops: number) => (null | {code?: string, after: number, silent?: boolean}), refuse?: (kind: string, name: string) => boolean,
 *   deafTo?: string[], lateMs?: number | null, onLate?: (tell: Function) => void}} [options] `lateMs`: when Excel tells of a clearing
 */
export function healExcel(model, { api = 20, onSync = () => {}, fail = () => null, refuse = () => false, deafTo = [], lateMs = null, onLate = () => {} } = {}) {
  const log = { calls: [], syncs: 0, runs: [], forbidden: [], handlers: new Map(), changes: [], opened: [] };
  const history = [];
  const untold = [];
  let isInGroup = false;
  const contexts = new WeakSet();
  const undoable = () => structuredClone({ names: model.names, sheets: model.sheets, isDirty: model.isDirty });
  const tell = (name, event) => { for (const handler of log.handlers.get(name) ?? []) handler(event); };

  /** Only these fields, readable only after they were loaded; nothing can be assigned. */
  const guard = (what, fields) => new Proxy({}, {
    get(_, key) {
      if (typeof key === 'symbol' || key === 'then') return undefined;
      if (Object.hasOwn(fields, key)) return typeof fields[key] === 'function' && fields[key].isValue ? fields[key]() : fields[key];
      log.forbidden.push(`${what}.${key}`);
      throw new Forbidden(`${what}.${key}`);
    },
    set(_, key) {
      log.forbidden.push(`${what}.${key} =`);
      throw new Forbidden(`${what}.${key} =`);
    },
  });
  const value = (body) => Object.assign(body, { isValue: true });

  function contextOf() {
    let queue = [];
    const later = (body) => { queue.push(body); };
    const call = (name) => log.calls.push(name);
    /** `find` gives the present data or null; `names` are the fields that may be loaded. */
    const object = (what, find, names, more = {}, isOptional = false) => {
      const loaded = new Map();
      let isNull;
      const fields = {
        ...more,
        load(paths) {
          call(`${what}.load(${paths})`);
          const asked = paths.split(',');
          for (const path of asked) if (!names.includes(path)) { log.forbidden.push(`${what}.load ${path}`); throw new Forbidden(`${what} ${path}`); }
          later(() => {
            const data = find();
            if (data === null) {
              if (!isOptional) throw failure('ItemNotFound');
              isNull = true;
              return;
            }
            isNull = false;
            for (const path of asked) loaded.set(path, structuredClone(data[path]));
          });
        },
      };
      for (const name of names) fields[name] ??= value(() => {
        if (!loaded.has(name)) throw failure('PropertyNotLoaded');
        return loaded.get(name);
      });
      if (isOptional) fields.isNullObject = value(() => isNull);
      return guard(what, fields);
    };
    const collection = (what, list, names, itemOf, more = {}) => {
      let items = null;
      return guard(what, {
        ...more,
        load(paths) {
          call(`${what}.load(${paths})`);
          const asked = paths.split(',').map((path) => {
            if (!path.startsWith('items/') || !names.includes(path.slice(6))) { log.forbidden.push(`${what}.load ${path}`); throw new Forbidden(path); }
            return path.slice(6);
          });
          later(() => { items = list().map((data) => itemOf(data, structuredClone(Object.fromEntries(asked.map((name) => [name, data[name]]))))); });
        },
        items: value(() => { if (items === null) throw failure('PropertyNotLoaded'); return items; }),
      });
    };
    const drop = (kind, find, all) => () => {
      call(`${kind}.delete`);
      later(() => {
        const item = find();
        if (item === null) throw failure('ItemNotFound');
        if (refuse(kind, item.name)) throw failure('AccessDenied');
        all().splice(all().indexOf(item), 1);
        model.isDirty = true;
        log.changes.push({ kind, item: structuredClone(item), sync: log.syncs });
        if (kind === 'Style') history.length = 0;
      });
    };

    const NAME = ['name', 'formula', 'visible', 'scope'];
    const namesOf = (sheet) => {
      const list = () => model.names.filter((item) => item.sheet === sheet);
      return collection('NamedItemCollection', () => list().map((item) => ({ ...item, scope: sheet === null ? 'Workbook' : 'Worksheet' })), NAME,
        (_, fields) => guard('NamedItem', fields), {
          getItemOrNullObject(name) {
            call('NamedItemCollection.getItemOrNullObject');
            const isIt = (item) => item.name.toUpperCase() === name.toUpperCase();
            const find = () => list().find(isIt) ?? null;
            // Excel for Mac 16.118: reading shows the name of the workbook, `delete` takes the namesake of the open sheet
            const taken = () => (sheet === null && find() !== null && model.names.find((item) => item.sheet === model.active && isIt(item))) || find();
            const shown = () => {
              const item = find();
              return item && { ...item, scope: item.sheet === null ? 'Workbook' : 'Worksheet' };
            };
            return object('NamedItem', shown, NAME, { delete: drop('NamedItem', taken, () => model.names) }, true);
          },
        });
    };
    const FONT = ['name', 'size', 'bold', 'italic', 'underline', 'color'];
    const rangeOf = (sheet, address) => {
      const [first, last] = address.split(':').map(Number);
      const isIn = (row) => row >= first && row <= last;
      const special = (which) => {
        let isNull;
        later(() => { isNull = !sheet().data.some((row) => isIn(row) && (row % 2 === 0) === (which === 'Constants')); });
        return guard('SpecialCells', { isNullObject: value(() => isNull) });
      };
      const isFormatted = () => sheet().format.some(isIn);
      return object('Range', () => ({ rowHidden: false, style: isFormatted() ? null : 'Normal' }), ['rowHidden', 'style'], {
        getUsedRangeOrNullObject(isOfValues) {
          call(`Range.getUsedRangeOrNullObject(${isOfValues})`);
          if (isOfValues !== true) throw new Forbidden('getUsedRange of formats');
          return object('Range', () => ([...sheet().data, ...sheet().spill ?? []].some(isIn) ? { address } : null), ['address'], {}, true);
        },
        getSpecialCellsOrNullObject(which) { call(`Range.getSpecialCellsOrNullObject(${which})`); return special(which); },
        format: object('RangeFormat', () => ({ rowHeight: 15 }), ['rowHeight'], {
          fill: object('RangeFill', () => ({ color: sheet().painted ? null : '#FFFFFF' }), ['color']),
          font: object('RangeFont', () => Object.fromEntries(FONT.map((key) => [key, sheet().font ?? 1])), FONT),
          borders: collection('RangeBorderCollection', () => [{ style: isFormatted() ? 'Continuous' : 'None' }], ['style'], (_, fields) => guard('RangeBorder', fields)),
        }),
        clear(what) {
          call(`Range.clear(${what})`);
          if (what !== 'RemoveHyperlinks') throw new Forbidden(`clear ${what}`);
          later(() => {
            if (refuse('Range', address)) throw failure('AccessDenied');
            sheet().format = sheet().format.filter((row) => !isIn(row));
            model.isDirty = true;
            log.changes.push({ kind: 'Range', item: { sheet: sheet().name, first, last }, hadData: sheet().data.some(isIn), sync: log.syncs });
            const event = { worksheetId: sheet().id, address, source: 'Local' };
            untold.push(['onChanged', { ...event, triggerSource: 'ThisLocalAddin' }], ['onFormatChanged', event]);
          });
        },
      });
    };
    const SHEET = ['id', 'name', 'visibility'];
    const sheetOf = (name, fields = {}) => {
      const find = () => model.sheets.find((sheet) => sheet.name === name) ?? (() => { throw failure('ItemNotFound'); })();
      const own = object('Worksheet', find, SHEET);
      return guard('Worksheet', {
        load: own.load, get visibility() { return own.visibility; }, ...fields, names: namesOf(name),
        activate() { call('Worksheet.activate'); later(() => { model.active = find().name; log.opened.push(model.active); }); },
        protection: object('WorksheetProtection', () => ({ protected: find().isLocked }), ['protected']),
        getRange(address) {
          call('Worksheet.getRange');
          if (!/^\d+:\d+$/.test(address)) throw new Forbidden(`getRange ${address}`);
          return rangeOf(find, address);
        },
      });
    };
    const events = {};
    for (const name of ['onChanged', 'onFormatChanged', 'onAdded', 'onDeleted', 'onNameChanged', 'onVisibilityChanged']) {
      events[name] = guard(name, {
        add(handler) {
          call(`WorksheetCollection.${name}.add`);
          later(() => {
            if (deafTo.includes(name)) throw failure('ApiNotFound');
            log.handlers.set(name, [...(log.handlers.get(name) ?? []), handler]);
          });
          const remove = () => later(() => log.handlers.set(name, (log.handlers.get(name) ?? []).filter((item) => item !== handler)));
          return guard('EventHandlerResult', { context: value(() => own), remove() { call('EventHandlerResult.remove'); remove(); } });
        },
      });
    }
    const STYLE = ['name', 'builtIn'];
    const workbook = object('Workbook', () => ({ name: model.book, readOnly: model.readOnly, autoSave: model.autoSave, isDirty: model.isDirty, previouslySaved: model.wasSaved }),
      ['name', 'readOnly', 'autoSave', 'isDirty', 'previouslySaved'], {
        names: namesOf(null),
        protection: object('WorkbookProtection', () => ({ protected: model.isLocked }), ['protected']),
        getIsActiveCollabSession() {
          call('Workbook.getIsActiveCollabSession');
          let answer;
          later(() => { answer = model.isShared; });
          return guard('ClientResult', { value: value(() => answer) });
        },
        styles: collection('StyleCollection', () => model.styles, STYLE, (_, fields) => guard('Style', fields), {
          getItemOrNullObject(name) {
            call('StyleCollection.getItemOrNullObject');
            const find = () => model.styles.find((item) => item.name === name) ?? null;
            return object('Style', find, STYLE, { delete: drop('Style', find, () => model.styles) }, true);
          },
        }),
        worksheets: collection('WorksheetCollection', () => model.sheets, SHEET, (data, fields) => sheetOf(data.name, fields), {
          ...events, getItem(name) { call('WorksheetCollection.getItem'); return sheetOf(name); },
          getActiveWorksheet() { call('WorksheetCollection.getActiveWorksheet'); return object('Worksheet', () => ({ name: model.active }), ['name']); },
        }),
      });
    const own = guard('RequestContext', {
      workbook,
      async sync() {
        call('RequestContext.sync');
        const ops = queue;
        queue = [];
        log.syncs += 1;
        const told = untold.splice(0);
        if (lateMs === null) for (const [name, event] of told) tell(name, event); // a moment after the clearing
        else if (told.length > 0) setTimeout(() => { onLate(tell); for (const [name, event] of told) tell(name, event); }, lateMs).unref();
        onSync(log.syncs, model, tell);
        await null;
        const fault = fail(log.syncs, ops.length);
        const before = undoable();
        const changes = log.changes.length;
        try {
          for (const op of fault ? ops.slice(0, fault.after) : ops) op();
        } finally {
          if (fault && isInGroup) history.length = 0;
          else if (log.changes.slice(changes).some(({ kind }) => kind !== 'Style')) history.push(before);
        }
        if (fault?.silent) await new Promise(() => {});
        if (fault) throw failure(fault.code ?? 'GeneralException');
      },
    });
    contexts.add(own);
    return own;
  }

  const excel = guard('Excel', {
    async run(...args) {
      const options = args.length === 2 && !contexts.has(args[0]) ? args[0] : {};
      const body = args.at(-1);
      if (options.mergeUndoGroup !== undefined && api < 20) throw new Forbidden('mergeUndoGroup');
      log.runs.push(options);
      const depth = history.length;
      isInGroup = options.mergeUndoGroup === true;
      // a handler is taken off in the context it was put on in
      const context = contexts.has(args[0]) ? args[0] : contextOf();
      const result = await body(context);
      if (options.mergeUndoGroup && history.length > depth + 1) history.length = depth + 1;
      return result;
    },
  });
  const office = guard('Office', {
    PlatformType: { Mac: 'Mac', PC: 'PC' },
    context: guard('Office.context', { platform: 'Mac', requirements: guard('requirements', {
      isSetSupported: (set, version) => set === 'ExcelApi' && Number(version.split('.')[1]) <= api,
    }) }),
  });
  return {
    excel, office, log, model, tell,
    undo() {
      const last = history.pop();
      if (last) Object.assign(model, last);
      return Boolean(last);
    },
  };
}

// MARK: the core

const rowsOf = ({ sheets }) => sheets.filter((sheet) => !sheet.isLocked).flatMap((sheet) => {
  const parts = [];
  for (const row of sheet.format.filter((at) => at > Math.max(0, ...sheet.data)).sort((a, b) => a - b)) {
    if (parts.at(-1)?.last === row - 1) parts.at(-1).last = row;
    else parts.push({ sheet: sheet.name, first: row, last: row });
  }
  return parts;
});

/** What a workbook would lose, as the core names it. */
export function listOfModel(model) {
  if (model.isLocked) return { names: [], styles: [], rows: [] };
  const locked = new Set(model.sheets.filter((sheet) => sheet.isLocked).map((sheet) => sheet.name));
  return {
    names: model.names.filter((item) => item.unused && !locked.has(item.sheet))
      .map(({ name, sheet, visible }) => (sheet === null ? { name, isHidden: !visible } : { name, sheet, isHidden: !visible })),
    styles: model.styles.filter((item) => item.unused && !item.builtIn).map(({ name }) => name),
    rows: rowsOf(model),
  };
}

/** The same by the lines of the screen: a name that leads nowhere is not the same offer as one that does. */
export function treatmentsOf(model) {
  const { names, styles, rows } = listOfModel(model);
  const isBroken = (task) => model.names.some((item) => item.name === task.name && item.sheet === (task.sheet ?? null) && item.formula.includes('#REF!'));
  const none = { names: [], styles: [], rows: [] };
  return [
    { id: 'names', tasks: { ...none, names: names.filter(isBroken) } }, { id: 'plain', tasks: { ...none, names: names.filter((task) => !isBroken(task)) } },
    { id: 'rows', tasks: { ...none, rows } }, { id: 'styles', tasks: { ...none, styles } },
  ].filter(({ tasks }) => tasks.names.length + tasks.styles.length + tasks.rows.length > 0);
}

const nameOf = ({ sheet, name }) => JSON.stringify([sheet ?? null, name]);

export function compareModels(a, b, tasks) {
  const differences = [];
  const removed = { names: 0, styles: 0, rows: 0 };
  const other = (sheet, address) => differences.push({ text: `${SECRET} ${sheet} ${address}`, sheet, address });
  const asked = { names: new Set(tasks.names.map(nameOf)), styles: new Set(tasks.styles) };
  for (const [kind, key, look] of [['names', nameOf, (item) => item.formula + item.visible], ['styles', ({ name }) => name, () => '']]) {
    const now = new Map(b[kind].map((item) => [key(item), look(item)]));
    for (const item of a[kind]) {
      if (now.has(key(item))) { if (now.get(key(item)) !== look(item)) other(null, 'name'); } else if (asked[kind].has(key(item))) removed[kind] += 1;
      else other(null, kind);
      now.delete(key(item));
    }
    if (now.size > 0) other(null, `new ${kind}`);
  }
  const notRemoved = {
    names: tasks.names.filter((task) => b.names.some((item) => nameOf(item) === nameOf(task))),
    styles: tasks.styles.filter((name) => b.styles.some((item) => item.name === name)), rows: [],
  };
  for (const sheet of a.sheets) {
    const now = b.sheets.find((item) => item.id === sheet.id);
    if (!now) { other(sheet.name, null); continue; }
    if (JSON.stringify([sheet.cells, sheet.data]) !== JSON.stringify([now.cells, now.data])) other(sheet.name, now.edited ?? 'A1');
    const isAsked = (row) => tasks.rows.some((task) => task.sheet === sheet.name && row >= task.first && row <= task.last);
    for (const row of sheet.format) if (!now.format.includes(row)) { if (isAsked(row)) removed.rows += 1; else other(sheet.name, `${row}:${row}`); }
    for (const task of tasks.rows) {
      if (task.sheet === sheet.name && now.format.some((row) => row >= task.first && row <= task.last)) notRemoved.rows.push(task);
    }
  }
  const notRemovedCounts = {
    names: notRemoved.names.length, styles: notRemoved.styles.length, rows: notRemoved.rows.reduce((sum, { first, last }) => sum + last - first + 1, 0),
  };
  const isPartly = notRemoved.names.length + notRemoved.styles.length + notRemoved.rows.length > 0;
  return { schema: 1, result: differences.length ? 'different' : isPartly ? 'partlyDone' : 'asPlanned', account: 'exact', removed, notRemoved, notRemovedCounts, recalculated: 0, differences: differences.slice(0, 100), moreDifferences: Math.max(0, differences.length - 100) };
}

/**
 * @param {ReturnType<typeof healExcel>} at
 * @param {{onRead?: (number: number, model: object, tell: Function) => void, core?: (number: number, want: string) => (object | null | Error)}} [options]
 */
export function healCore(at, { onRead = () => {}, core = () => null } = {}) {
  const log = { reads: 0, asked: [], isBusy: false };
  const read = async ({ signal, keep, limit }) => {
    if (!(limit > 0)) throw new Error('no limit');
    log.reads += 1;
    if (signal?.aborted) throw Object.assign(new Error(SECRET), { name: 'BookReadError', code: 'stopped' });
    const blob = new Blob([JSON.stringify(at.model)]);
    onRead(log.reads, at.model, at.tell);
    await null;
    return { size: blob.size, blob: keep ? blob : null, whole: blob, isClosed: true };
  };
  const parse = async (blob) => JSON.parse(await blob.text());
  const take = async (source, signal) => {
    if (source instanceof Blob) return { book: await parse(source), read: null };
    const result = await source(() => {}, signal ?? new AbortController().signal);
    return { book: await parse(result.whole), read: result };
  };
  const ask = async (want, body) => {
    if (log.isBusy) throw new Error('one request at a time');
    log.isBusy = true;
    try {
      log.asked.push(want);
      const answer = core(log.asked.length, want);
      if (answer instanceof Error) throw answer;
      const { report, read: result } = await body();
      return { report: answer ?? report, read: result };
    } finally { log.isBusy = false; }
  };
  const client = {
    examine: ({ book, signal }) => ask('panel', async () => {
      const { book: model, read: result } = await take(book, signal);
      if (signal?.aborted) throw Object.assign(new Error('stopped'), { code: 'stopped' });
      return { report: { treatments: treatmentsOf(model) }, read: result };
    }),
    compare: ({ before, book, tasks = { names: [], styles: [], rows: [] }, signal }) => ask('check', async () => {
      const { book: a } = await take(before);
      const { book: b, read: result } = await take(book, signal);
      return { report: compareModels(a, b, tasks), read: result };
    }),
  };
  return { client, read, log };
}
