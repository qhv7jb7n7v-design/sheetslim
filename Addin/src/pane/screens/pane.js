// Draws the state and carries out its jobs. A new screen is built once; while it stays, only what differs is changed, so
// the focus, the opened lines and what a screen reader is reading survive.
import { initial, reduce } from '../state.js';
import { choose } from './choose.js';
import { copy } from './copy.js';
import { kit } from './dom.js';
import { healing, preparing } from './healing.js';
import { health } from './health.js';
import { no, stop } from './refusals.js';
import { result, undone } from './result.js';
import { progress, start } from './start.js';

/** By `state.screen.name`. */
const SCREENS = { start, progress, health, choose, no, stop, preparing, copy, healing, result, undone };
const STEPS = ['health', 'choose', 'result'];

/**
 * @typedef {object} Services what the page does outside of the state; a job without its service fails as if Excel did
 * @property {(job, tools: {signal: AbortSignal, send: (event) => void}) => Promise<object | void>} check
 *   Sends `check.book` and `check.progress` itself, gives back `{report, size, time}`.
 *   Throws a `BookReadError` or a `CoreError`; any other error is one of the page and reads as `crashed`.
 * @property gate gives back a `Gate` of `state.js`
 * @property show gives back 'done', 'hidden', 'gone' or 'busy'
 * @property page opens the page of SheetSlim in the browser
 * @property copy opens the save window with the workbook as it was read last; called from the click itself
 * @property {(job, tools: {send: (event) => void, listen: (hear: (word) => void) => void}) => Promise<object>} heal
 *   Sends `heal.copy` and `heal.stage`, hears `state.word`, gives back `{result, time, hasCopy}` of `heal.done`
 * @property forget lets go of the marks of the clean-ups that were cut off
 * @property grid gives the keys to the grid of Excel
 * @property undone gives back `{check}`: the workbook now against the one before the clean-up
 */

/** What a job sends when it is over, and what when it broke down. */
const ENDS = {
  check: [(result) => ({ type: 'check.done', ...result }), (error) => ({
    type: 'check.failed', source: error?.name === 'BookReadError' ? 'book' : 'core', code: error?.code, size: error?.size, limit: error?.limit,
  })],
  gate: [(gate) => ({ type: 'gate.done', gate }), () => ({ type: 'gate.failed' })],
  show: [(outcome) => ({ type: 'show.done', outcome }), () => ({ type: 'show.done', outcome: 'busy' })],
  page: [() => ({ type: 'page.done' }), () => ({ type: 'page.failed' })],
  forget: [() => ({ type: 'forget.done' }), () => ({ type: 'forget.done' })],
  copy: [() => ({ type: 'copy.done' }), () => ({ type: 'copy.done' })],
  heal: [(result) => ({ type: 'heal.done', ...result }), (error) => ({ type: 'heal.failed', code: error?.code })],
  grid: [() => ({ type: 'grid.done' }), () => ({ type: 'grid.failed' })],
  undone: [(result) => ({ type: 'undone.done', ...result }), () => ({ type: 'undone.failed' })],
};

/** @returns {{send: (event) => void, state: () => object}} */
export function mount({ document, root, live, words, services }) {
  let state = initial;
  let current = null;
  let stopJob = null;
  let hear = null;

  function send(event) {
    const before = state;
    state = reduce(state, event);
    if (state === before) return;
    draw(before);
    if (state.job !== before.job) {
      stopJob?.abort();
      stopJob = null;
      hear = null;
      if (state.job !== null) run(state.job);
    }
    // At once: the save window opens only from the click itself.
    if (state.word !== before.word && state.word !== null) hear?.(state.word);
  }

  async function run(job) {
    const controller = new AbortController();
    stopJob = controller;
    const answer = (event) => send({ ...event, job: job.id });
    const [done, failed] = ENDS[job.kind];
    try {
      if (!services[job.kind]) throw Object.assign(new Error(`no service: ${job.kind}`), { code: 'load' });
      const result = await services[job.kind](job, {
        signal: controller.signal, send: answer, listen: (body) => { if (state.job?.id === job.id) hear = body; },
      });
      answer(done(result));
    } catch (error) {
      answer(failed(error));
    }
  }

  const ui = kit({ document, words, send });

  function draw(before) {
    const isNew = current === null || state.screen.name !== before.screen.name || state.screen.kind !== before.screen.kind || state.report !== before.report;
    if (isNew) build();
    current.update?.(state, current);
    if (isNew) current.title.focus();
  }

  function build() {
    const { el, t, p } = ui;
    const screen = SCREENS[state.screen.name](ui, state);
    const title = el('h1', { tabindex: '-1' }, screen.title);
    const note = el('p', { class: 'dim', role: 'status' }, screen.note);
    note.hidden = screen.note === '';
    const nav = screen.nav.filter(Boolean);
    root.replaceChildren(
      el('div', { class: 'head' }, 'SheetSlim'),
      ...(screen.step ? [steps(el, p, t, STEPS.indexOf(screen.step))] : []),
      el('main', { class: 'main' }, title, ...screen.body),
      ...(nav.length > 0 || screen.note !== '' ? [el('footer', { class: 'foot' }, note, nav.length > 0 ? el('div', { class: 'nav' }, nav) : null)] : []),
    );
    live.textContent = '';
    current = {
      update: screen.update,
      title,
      note(text) {
        if (note.textContent !== text) note.textContent = text;
        note.hidden = text === '';
      },
      announce(text) { live.textContent = text; },
    };
    document.defaultView?.scrollTo(0, 0);
  }

  // Esc is «Cancel» while the workbook is only being read, and nothing anywhere else: a clean-up is not left by a slip.
  document.addEventListener('keydown', (event) => {
    if (event.key === 'Escape') send({ type: 'cancel' });
  });
  return { send, state: () => state };
}

function steps(el, p, t, at) {
  return el('div', { class: 'steps' },
    el('div', { class: 'bars', 'aria-hidden': 'true' }, STEPS.map((_, i) => el('span', { class: i < at ? 'done' : i === at ? 'now' : null }))),
    p(t('ui.simple.step.spoken', { step: at + 1, total: STEPS.length, name: t(`panel.step.${STEPS[at]}`) })));
}
