// The page in Excel: Office.js, the words and the pane put together. `client` (the core) comes from the build
// (D1); without it, «Check» says that the check could not be loaded.
import { describeBook } from '../book-reader.js';
import { lockPage } from '../lockdown.js';
import { showPlace } from '../navigate.js';
import { languageOf, STRINGS, wording } from '../strings.js';
import { PAGE } from './health.js';
import { isSaved, openPage, readGate, readHost, readTheme } from './host.js';
import { mount } from './pane.js';
import { makeServices } from './services.js';
import { wasInterrupted } from './unfinished.js';

/**
 * @param {object} page
 * @param {object} [more]
 * @param {() => Promise<import('../core-client.js').CoreClient>} [more.client] the core, loaded when it is first needed
 * @param {() => Promise<void>} [more.locked] ends well when the page is known to be shut; before that the core is not
 *   loaded, and so the workbook is not read
 * @param {Partial<import('./pane.js').Services>} [more.services] instead of those made here
 * @param {() => Promise<{name: string | null, extension: string | null}>} [more.describe] what the workbook is called;
 *   never fails
 * @param {Storage | null} [more.storage] where the mark of an unfinished clean-up is kept
 * @param {boolean} [more.interrupted] the pane was closed during a clean-up the last time
 */
export function open({ Office, Excel, document }, {
  client = null, services = {}, describe = () => describeBook({ office: Office, excel: Excel }), storage = storageOf(document),
  interrupted = wasInterrupted(storage), locked = lockPage(document.defaultView),
} = {}) {
  const words = wording(languageOf(Office.context.displayLanguage ?? ''));
  document.documentElement.setAttribute('lang', words.language);
  const paint = () => {
    const theme = readTheme(Office);
    if (theme === null) document.documentElement.removeAttribute('data-theme');
    else document.documentElement.setAttribute('data-theme', theme);
  };
  paint();
  // The theme may be changed while the pane is open; a person comes back to it from the settings.
  document.defaultView?.addEventListener('focus', paint);

  const readBook = async () => {
    const { name, extension } = await describe();
    return { name, extension, isSaved: isSaved(Office) };
  };
  const jobs = { gate: () => readGate(Excel), page: async () => openPage(Office, PAGE), show: (job) => showPlace(job.place, { excel: Excel }), ...services };
  if (client) {
    const own = makeServices({ Office, Excel, document, language: words.language, template: STRINGS[words.language]['panel.copy.fileName'], client: async () => { await locked(); return client(); }, storage });
    for (const [name, service] of Object.entries(own)) jobs[name] ??= service;
  }
  if (jobs.check) {
    const check = jobs.check;
    jobs.check = async (job, tools) => {
      const book = await readBook();
      tools.send({ type: 'check.book', book });
      // Another kind of file, or «Cancel» meanwhile: the workbook is not read.
      return tools.signal.aborted ? {} : check({ ...job, book }, tools);
    };
  }
  const pane = mount({
    document, words, services: jobs, root: document.getElementById('pane'), live: document.getElementById('live'),
  });
  pane.send({ type: 'opened', host: readHost(Office), book: { name: null, extension: null, isSaved: isSaved(Office) }, interrupted });
  // Excel answers later, or never while a cell is being edited; the first screen does not wait for it.
  readBook().then((book) => pane.send({ type: 'book', book }), () => {});
  return pane;
}

/** A browser may forbid it by throwing. */
function storageOf(document) {
  try { return document.defaultView?.localStorage ?? null; } catch { return null; }
}

if (globalThis.Office?.onReady) {
  Office.onReady(() => open({ Office, Excel: globalThis.Excel, document }));
}
