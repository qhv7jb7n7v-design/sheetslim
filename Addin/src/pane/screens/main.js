// The page in Excel: Office.js, the words and the pane put together. `describe`, `check`, `show`, `copy` and `heal` come
// from other cards (B4, C2, H6, H5); until D1 connects them, «Check» says that the check could not be loaded.
import { languageOf, wording } from '../strings.js';
import { PAGE } from './health.js';
import { isSaved, openPage, readGate, readHost, readTheme } from './host.js';
import { mount } from './pane.js';

/**
 * @param {object} page
 * @param {object} [more]
 * @param {Partial<import('./pane.js').Services>} [more.services]
 * @param {() => Promise<{name: string | null, extension: string | null}>} [more.describe] what the workbook is called;
 *   never fails
 * @param {boolean} [more.interrupted] the pane was closed during a clean-up the last time
 */
export function open({ Office, Excel, document }, {
  services = {}, describe = async () => ({ name: null, extension: null }), interrupted = false,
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
  const jobs = { gate: () => readGate(Excel), page: async () => openPage(Office, PAGE), ...services };
  if (services.check) {
    jobs.check = async (job, tools) => {
      tools.send({ type: 'check.book', book: await readBook() });
      // Another kind of file, or «Cancel» meanwhile: the workbook is not read.
      return tools.signal.aborted ? {} : services.check(job, tools);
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

if (globalThis.Office?.onReady) {
  Office.onReady(() => open({ Office, Excel: globalThis.Excel, document }));
}
