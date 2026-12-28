// The locks of the page, before a byte of the workbook is read (design 9.1, section 9; the threats are in 9.3). The first
// lock is the policy in index.html: the engine keeps it, not this code. So the page asks the engine whether it does,
// and without a clear yes the core is not loaded and the workbook is not read.
import { CoreError } from './core-client.js';

/** No such host can exist (RFC 2606): without a policy the request ends at the name, and it carries nothing. */
const NOWHERE = 'https://sheetslim.invalid/';
const WAIT_MS = 5_000;
/** Ways out that a policy may leave open. Neither the pane nor Office.js needs them. */
const UNCOVERED = ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel', 'WebTransport'];

/** @param {typeof globalThis} page @returns {string[]} what could not be taken away */
function takeAway(page) {
  for (const name of UNCOVERED) {
    try { Object.defineProperty(page, name, { value: undefined, writable: false, configurable: false }); } catch { /* seen below */ }
  }
  return UNCOVERED.filter((name) => page[name] !== undefined);
}

/**
 * A policy stops requests, not a page that leaves for another address with something in it. Where the engine asks before
 * leaving (the Navigation API), the answer to another site is no. What stays open: a new window, another frame, an engine
 * without this API. So this holds back a mistake, not somebody else's code (9.3).
 */
function stayHere({ navigation, location }) {
  navigation?.addEventListener('navigate', (event) => {
    const { protocol, origin } = new URL(event.destination.url);
    if (/^https?:$/.test(protocol) && origin !== location.origin) event.preventDefault();
  });
}

/** Resolves when the engine itself says that the policy has stopped a request to a foreign address. */
async function provePolicy({ document, fetch }, waitMs) {
  let listener;
  let timer;
  const isStopped = new Promise((done) => {
    listener = ({ effectiveDirective, blockedURI }) => {
      if (effectiveDirective === 'connect-src' && String(blockedURI).startsWith(NOWHERE.slice(0, -1))) done(true);
    };
    timer = setTimeout(done, waitMs, false);
  });
  document.addEventListener('securitypolicyviolation', listener);
  try {
    // An error of the network looks the same as a refusal: only the word of the engine counts, not the end of the request.
    fetch.call(undefined, NOWHERE, { mode: 'no-cors', credentials: 'omit', cache: 'no-store', referrerPolicy: 'no-referrer' }).catch(() => {});
    if (!(await isStopped)) throw new CoreError('load', 'the page has no policy');
  } finally {
    clearTimeout(timer);
    document.removeEventListener('securitypolicyviolation', listener);
  }
}

/**
 * Call it before anything else. The function it gives must end well before the core is loaded or the workbook is read.
 * @param {typeof globalThis} [page]
 * @param {{waitMs?: number}} [options]
 * @returns {() => Promise<void>} rejects with `CoreError('load')`; a yes is remembered, a no is asked again
 */
export function lockPage(page = globalThis, { waitMs = WAIT_MS } = {}) {
  const left = takeAway(page);
  stayHere(page);
  let proof = null;
  return () => {
    if (left.length > 0) return Promise.reject(new CoreError('load', `the page still has ${left.join(', ')}`));
    proof ??= provePolicy(page, waitMs).catch((error) => {
      proof = null;
      throw error instanceof CoreError ? error : new CoreError('load', 'the policy could not be asked');
    });
    return proof;
  };
}
