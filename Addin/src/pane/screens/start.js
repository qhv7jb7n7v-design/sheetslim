// The beginning and the check that is running.
import { shown } from './dom.js';

export function start(ui, state) {
  const { t, p } = ui;
  const { screen, host } = state;
  const name = p('', 'book');
  const saved = p('');
  const safe = t('panel.start.safe');
  const warning = screen.interrupted ? p(t('panel.start.interrupted'), 'warn') : null;
  const enough = screen.interrupted ? ui.button(t('panel.start.interruptedEnough'), 'forget', { name: 'small' }) : null;
  return {
    title: t('panel.start.title'),
    body: [
      warning, enough,
      name,
      p(t('panel.start.text')),
      saved,
      // Excel 2021 for Windows: putting back the mark "not saved yet" costs the history of undo (`readBook`).
      host.system === 'other' && !host.canUndo ? p(t('panel.start.noUndo', { keys: t('panel.keys.undo.other') })) : null,
      ui.details(t('panel.start.more'), [p(t('panel.start.moreText')), p(t('panel.start.trace'))]),
    ],
    note: screen.stopped ? `${t('panel.stopped')} ${safe}` : safe,
    nav: [ui.button(t('panel.check'), 'check', { name: 'primary' })],
    update({ book, screen: now }, frame) {
      if (enough !== null && !now.interrupted && !enough.hidden) {
        const hadFocus = ui.hasFocus(enough);
        warning.hidden = true;
        enough.hidden = true;
        if (hadFocus) frame.title.focus();
      }
      name.textContent = shown(book.name ?? '');
      name.hidden = !book.name;
      saved.textContent = t(book.isSaved ? 'panel.start.edits' : 'panel.start.unsaved');
    },
  };
}

/** Reading takes about 0.7 of the whole time (design 9.1, section 8). */
const PART = { reading: [0, 70], looking: [70, 30] };

export function progress(ui, state) {
  const { t, el, p } = ui;
  const title = ({ screen }) => t(`panel.progress.${screen.phase}`);
  const bar = el('progress', { max: 100, 'aria-label': title(state) });
  return {
    title: title(state),
    // Only a pane that is open can put back the mark "not saved yet" (`readBook`).
    body: [bar, p(t('panel.progress.note')), state.host.system === 'other' ? p(t('panel.progress.keepOpen')) : null],
    note: t('panel.start.safe'),
    nav: [ui.button(t('ui.optimize.progress.cancel'), 'cancel')],
    /** One screen for both phases: the focus stays on «Cancel», and only the change of the phase is read out. */
    update(next, frame) {
      const { phase, done, total } = next.screen;
      const [from, length] = PART[phase];
      // Without a total the bar says «working» and not «nothing yet».
      if (total > 0 || from > 0) bar.setAttribute('value', String(Math.round(from + (total > 0 ? (done / total) * length : 0))));
      if (frame.title.textContent !== title(next)) {
        frame.title.textContent = title(next);
        bar.setAttribute('aria-label', title(next));
        frame.announce(title(next));
      }
    },
  };
}
