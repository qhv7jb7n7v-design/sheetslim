// A pretended Excel: a workbook with names, styles and sheets, an undo history, and an error where a test wants one. It
// behaves as the probe A1 saw it: protection stops nobody, and the deletion of a style wipes the history out.
//
// As in Office.js, nothing happens before `sync`, and a property is there only after `load` and `sync`.

const failure = (code) => Object.assign(new Error(code), { name: 'RichApi.Error', code });

/** Compares versions of API sets: '1.20' is above '1.14'. */
const isAtLeast = (have, want) => {
  const [a, b] = [have, want].map((version) => version.split('.').map(Number));
  return a[0] > b[0] || (a[0] === b[0] && a[1] >= b[1]);
};

/**
 * @param {object} [options]
 * @param {{ [set: string]: string }} [options.api]
 * @param {{name: string, sheet?: string, isHidden?: boolean}[]} [options.names]
 * @param {{name: string, builtIn?: boolean}[]} [options.styles]
 * @param {{name: string, visibility?: string, isProtected?: boolean, rows?: number[]}[]} [options.sheets] rows: numbers
 *   of the rows that have a format and nothing else
 * @param {boolean} [options.dropsMark] Excel for Windows: handing over the file counts as a save (trial D0)
 */
export function officeStub({
  api = { ExcelApi: '1.20', ExcelApiDesktop: '1.1', CompressedFile: '1.1' }, platform = 'Mac', language = 'ru-RU', theme,
  url = '/Users/me/Бюджет отдела.xlsx', facts = {}, dropsMark = false, names = [], styles = [], sheets = [{ name: 'Лист1' }], bytes = new Uint8Array(0),
} = {}) {
  const book = {
    facts: { name: url.split(/[\\/]/).pop() || 'Книга1', readOnly: false, autoSave: false, isDirty: false, previouslySaved: url !== '', isShared: false, ...facts },
    names: names.map((item) => ({ sheet: null, isHidden: false, ...item })),
    styles: styles.map((item) => ({ builtIn: false, ...item })),
    sheets: sheets.map((item) => ({ visibility: 'Visible', isProtected: false, rows: [], ...item })),
  };
  const history = [];
  const log = { opened: [], shown: [], focused: 0, openFiles: 0, syncs: 0 };
  /** `failAt.sync = 3`: the third `sync` from now on fails with `failAt.code`. */
  const failAt = { sync: 0, code: 'GeneralException' };
  const copyOf = () => structuredClone({ names: book.names, sheets: book.sheets });

  function contextOf() {
    let queue = [];
    const later = (work) => queue.push(work);

    /** An object whose properties can be read only after `load`. `find` gives the present data, or null. */
    const proxy = (find, more = {}) => {
      const loaded = new Map();
      const read = (paths) => later(() => {
        const data = find();
        if (data === null) throw failure('ItemNotFound');
        for (const path of paths) loaded.set(path, data[path]);
      });
      const target = { load: (paths) => read(Array.isArray(paths) ? paths : paths.split(',').map((path) => path.trim())), ...more };
      return new Proxy(target, {
        get(object, key) {
          if (typeof key === 'symbol' || key === 'then') return undefined;
          if (key in object) return object[key];
          if (loaded.has(key)) return loaded.get(key);
          throw failure(`PropertyNotLoaded: ${key}`);
        },
        set(_, key, value) {
          if (key !== 'isDirty') throw failure(`ReadOnly: ${key}`);
          later(() => { find()[key] = value; history.length = 0; }); // the trial D0 saw that too
          return true;
        },
      });
    };
    const orNull = (find, more) => {
      let isNull = null;
      later(() => { isNull = find() === null; });
      const inner = proxy(() => find() ?? {}, more);
      return new Proxy(inner, { get: (object, key) => (key === 'isNullObject' ? isNull : object[key]) });
    };
    const remove = (list, find) => () => later(() => {
      const at = list().indexOf(find());
      if (at < 0) throw failure('ItemNotFound');
      list().splice(at, 1);
    });

    const nameItem = (name, sheet) => {
      const find = () => book.names.find((item) => item.sheet === sheet && item.name.toLowerCase() === name.toLowerCase()) ?? null;
      return [find, { delete: remove(() => book.names, find) }];
    };
    const namesOf = (sheet) => ({
      getItem: (name) => proxy(...nameItem(name, sheet)),
      getItemOrNullObject: (name) => orNull(...nameItem(name, sheet)),
    });
    const sheetItem = (name) => {
      const find = () => book.sheets.find((item) => item.name.toLowerCase() === name.toLowerCase()) ?? null;
      const known = () => find() ?? (() => { throw failure('ItemNotFound'); })();
      return [find, {
        names: namesOf(name),
        protection: proxy(() => ({ protected: known().isProtected })),
        activate: () => later(() => {
          if (known().visibility !== 'Visible') throw failure('InvalidOperation');
          log.shown.push({ sheet: known().name, address: null });
        }),
        getRange: (address) => ({
          select: () => later(() => { log.shown.push({ sheet: known().name, address }); }),
          clear: (what) => later(() => {
            if (what !== 'RemoveHyperlinks') throw failure('InvalidArgument');
            const [first, last] = address.split(':').map(Number);
            known().rows = known().rows.filter((row) => row < first || row > last);
          }),
        }),
      }];
    };
    const styleItem = (name) => {
      const find = () => book.styles.find((item) => item.name === name) ?? null;
      return [find, { delete: () => { remove(() => book.styles, find)(); later(() => { history.length = 0; }); } }];
    };

    const workbook = proxy(() => book.facts, {
      names: namesOf(null),
      worksheets: { getItem: (name) => proxy(...sheetItem(name)), getItemOrNullObject: (name) => orNull(...sheetItem(name)) },
      styles: { getItem: (name) => proxy(...styleItem(name)), getItemOrNullObject: (name) => orNull(...styleItem(name)) },
      getIsActiveCollabSession: () => {
        const result = { value: undefined };
        later(() => { result.value = book.facts.isShared; });
        return result;
      },
      focus: () => later(() => { log.focused += 1; }),
    });
    return {
      workbook,
      async sync() {
        const work = queue;
        queue = [];
        log.syncs += 1;
        if (failAt.sync > 0 && (failAt.sync -= 1) === 0) throw failure(failAt.code);
        const before = copyOf();
        try {
          for (const step of work) step(); // what was done before an error stays done
        } finally {
          if (JSON.stringify(before) !== JSON.stringify(copyOf())) history.push(before);
        }
      },
    };
  }

  const Excel = {
    async run(...args) {
      const [options, work] = args.length === 2 ? args : [{}, args[0]];
      const depth = history.length;
      const context = contextOf();
      try {
        const result = await work(context);
        await context.sync();
        return result;
      } finally {
        // One step of undo for the whole of it.
        if (options.mergeUndoGroup && isAtLeast(api.ExcelApi, '1.20') && history.length > depth + 1) history.length = depth + 1;
      }
    },
  };

  const Office = {
    PlatformType: { Mac: 'Mac', PC: 'PC', OfficeOnline: 'OfficeOnline' },
    FileType: { Compressed: 'compressed' },
    onReady: (done) => Promise.resolve().then(() => done?.({ host: 'Excel', platform })),
    context: {
      platform, displayLanguage: language, officeTheme: theme,
      requirements: { isSetSupported: (set, version = '1.1') => Object.hasOwn(api, set) && isAtLeast(api[set], version) },
      ui: {
        openBrowserWindow(address) {
          if (log.browserFails) throw failure('no browser');
          log.opened.push(address);
        },
      },
      document: {
        url,
        getFileAsync(_, { sliceSize }, done) {
          if (log.openFiles === 2) return done({ status: 'failed', error: failure('TooManyFiles') });
          log.openFiles += 1;
          if (dropsMark) book.facts.isDirty = false;
          const slice = (index) => bytes.subarray(index * sliceSize, (index + 1) * sliceSize);
          return done({ status: 'succeeded', value: {
            size: bytes.length, sliceCount: Math.ceil(bytes.length / sliceSize),
            getSliceAsync: (index, got) => got({ status: 'succeeded', value: { index, size: slice(index).length, data: Array.from(slice(index)) } }),
            closeAsync(closed) { log.openFiles -= 1; closed({ status: 'succeeded' }); },
          } });
        },
      },
    },
  };

  return {
    Office, Excel, book, log, failAt,
    /** ⌘Z with the grid in focus. false: nothing to undo. */
    undo() {
      const last = history.pop();
      if (last === undefined) return false;
      book.names = last.names;
      book.sheets = last.sheets;
      return true;
    },
  };
}
