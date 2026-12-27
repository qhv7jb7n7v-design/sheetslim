// The clean-up that is running, and the reading before it when a copy comes first.
import { say } from './dom.js';

/** A workbook of 20 MB takes about 40 seconds (design 9.1, section 8: an estimate until the card A8). */
const SECONDS_PER_BYTE = 40 / 20e6;

/** Nothing has been touched, and the screen of the copy is about to come. */
export function preparing(ui, state) {
  const { t, el, p } = ui;
  const title = t('panel.copy.preparing');
  const cancel = ui.button(t('ui.optimize.progress.cancel'), 'cancel');
  const quiet = ui.answer();
  return {
    step: 'choose',
    title,
    body: [el('progress', { max: 100, 'aria-label': title }), p(t('panel.progress.note')), quiet],
    note: t('panel.stop.same'),
    nav: [cancel],
    update({ screen }) {
      cancel.setAttribute('aria-disabled', String(screen.isStopping));
      say(quiet, screen.isQuiet ? t('panel.healing.quiet') : '');
    },
  };
}

export function healing(ui, state) {
  const { t, el, p } = ui;
  const { stages } = state.screen;
  // Styles alone: there was no first comparison, so this one is not «once more».
  const nameOf = (stage) => t(`panel.stage.${stage === 'last' && !stages.includes('check') ? 'check' : stage}`);
  const rows = stages.map((stage) => {
    const mark = el('i', { 'aria-hidden': 'true' });
    const done = el('span', { class: 'sr' });
    const number = el('span', { class: 'n' });
    return { mark, done, number, node: el('li', {}, mark, el('span', {}, nameOf(stage), done), number) };
  });
  const bar = el('progress', { max: 100 });
  const button = ui.button(t('panel.healing.stop'), 'stop');
  const seconds = Math.round(((state.size ?? 0) * SECONDS_PER_BYTE) / 10) * 10;
  const quiet = ui.answer();
  let spoken = null;
  return {
    title: t('panel.healing.title'),
    body: [
      el('ol', { class: 'stages' }, rows.map(({ node }) => node)), bar, quiet,
      seconds > 10 ? p(t('panel.healing.time', { size: ui.words.size(state.size), seconds })) : null,
      p(t('panel.healing.closed'), 'dim'),
    ],
    note: t('panel.healing.note'),
    nav: [button],
    update({ screen }, frame) {
      const { stage, done, total, canStop, isStopping, isQuiet } = screen;
      say(quiet, isQuiet ? t('panel.healing.quiet') : '');
      const at = stages.indexOf(stage);
      rows.forEach((row, i) => {
        row.node.setAttribute('class', i < at ? 'done' : i === at ? 'now' : 'later');
        if (i === at) row.node.setAttribute('aria-current', 'step');
        else row.node.removeAttribute('aria-current');
        row.mark.textContent = i < at ? '✓' : i === at ? '●' : '○';
        row.done.textContent = i < at ? `, ${t('panel.stage.done')}` : '';
        row.number.textContent = i === at && total > 0 ? t('panel.stage.count', { done, total }) : '';
      });
      bar.setAttribute('value', String(Math.round((100 * (at + (total > 0 ? done / total : 0.5))) / stages.length)));
      bar.setAttribute('aria-label', nameOf(stage));
      if (spoken !== stage) frame.announce(nameOf(stage));
      spoken = stage;
      // `aria-disabled` keeps the focus on the button; when it goes away, the focus goes to the title.
      button.setAttribute('aria-disabled', String(isStopping));
      const hadFocus = ui.hasFocus(button);
      button.hidden = !canStop;
      if (!canStop && hadFocus) frame.title.focus();
      frame.note(isStopping ? `${t('panel.healing.stopping')} ${t('panel.healing.note')}` : t('panel.healing.note'));
    },
  };
}
