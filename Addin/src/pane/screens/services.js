// The jobs of the pane over the real modules: the reader, the core, the clean-up and the copy. One pane has one of these.
import { Backup } from '../backup.js';
import { BOOK_LIMITS, readBook } from '../book-reader.js';
import { checkUndone, heal } from '../heal.js';
import { offeredTasks, readReport } from '../state.js';
import { forgetMarks, newMark, putMark, takeMark } from './unfinished.js';

const CHANGING = ['names', 'rows', 'styles'];
/**
 * How long a step may take before the pane says that it is slow. Excel for Windows needs about 30 seconds for a step of a
 * workbook of 20 MB (trial D3), so the time grows with the size: 50 seconds there. It stays under the minute after which
 * the clean-up gives up on a silent Excel.
 */
const QUIET_MS = 20_000;
const QUIET_MS_PER_BYTE = 30_000 / 20e6;

const clock = () => {
  const now = new Date();
  return [now.getHours(), now.getMinutes()].map((part) => String(part).padStart(2, '0')).join(':');
};

/**
 * @param {object} page
 * @param {string} page.template `panel.copy.fileName` with `{book}`
 * @param {() => Promise<import('../core-client.js').CoreClient>} page.client
 * @param {{document: Document, URL: typeof URL}} [page.window] for the save window
 * @param {typeof readBook} [page.read]
 * @returns {Partial<import('./pane.js').Services>}
 */
export function makeServices({ Office, Excel, document, language, template, client, storage, window = { document, URL: globalThis.URL }, read = readBook, silenceMs, quietMs = QUIET_MS }) {
  let book = null;
  let backup = null; // the workbook as it was read last, until the next check
  let size = 0; // of its export

  /** The bytes for the copy are ready before its button is on the screen. */
  const keep = async (blob) => {
    try {
      await backup.setBook(blob);
      return true;
    } catch { return false; }
  };

  return {
    async check(job, { signal, send }) {
      backup?.dispose();
      book = job.book;
      backup = new Backup({ bookName: book.name, extension: book.extension, template }, window);
      const core = await client();
      const { report, read: got } = await core.examine({
        extension: book.extension, language, signal,
        onProgress: (step) => send({ type: 'check.progress', phase: 'looking', done: step.done, total: step.total }),
        book: (onChunk, stopped) => read({ office: Office, excel: Excel, limit: BOOK_LIMITS.check, keep: true, onChunk, signal: stopped }),
      });
      await keep(got.blob);
      size = got.size;
      return { report, size: got.size, time: clock() };
    },

    copy: async () => { backup.offer(); },

    async heal(job, { send, listen }) {
      const stop = new AbortController();
      const mark = newMark();
      let answer = null;
      listen(({ kind, value }) => {
        if (kind === 'offer') backup.offer();
        else if (kind === 'answer') answer?.(value);
        else if (kind === 'stop') stop.abort();
      });
      let quiet;
      const hush = () => clearTimeout(quiet);
      const wait = () => {
        hush();
        quiet = setTimeout(() => send({ type: 'heal.quiet' }), quietMs + size * QUIET_MS_PER_BYTE);
      };
      wait();
      const core = await client().catch((error) => { hush(); throw error; });
      const result = await heal({
        tasks: job.tasks, offered: job.offered, client: core, extension: book.extension, language, signal: stop.signal, office: Office, excel: Excel, read,
        ...(silenceMs ? { silenceMs } : {}),
        // What a new report would offer on the screen: the same way `job.offered` was made.
        listOf: (report) => offeredTasks(readReport(report)),
        onStage: (step) => {
          if (CHANGING.includes(step.stage)) putMark(storage, mark);
          send({ type: 'heal.stage', ...step });
          wait();
        },
        onCopy: async ({ blob, advice, hasChanged }) => {
          await backup.setBook(blob);
          hush();
          const said = new Promise((done) => { answer = done; });
          send({ type: 'heal.copy', advice, hasChanged });
          const value = await said;
          wait();
          return value;
        },
      }).finally(hush);
      takeMark(storage, mark);
      const hasCopy = result.before !== null && await keep(result.before);
      return { result, time: clock(), hasCopy };
    },

    forget: async () => forgetMarks(storage),

    grid: () => Excel.run(async (context) => {
      context.workbook.focus();
      await context.sync();
    }),

    async undone(_, { signal }) {
      const { check } = await checkUndone({ before: backup.blob, client: await client(), language, office: Office, excel: Excel, signal, read });
      return { check };
    },
  };
}
