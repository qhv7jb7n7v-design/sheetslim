// Step 2: what to clean up. The tick, with its consequence in the same row, is the consent; nothing is ticked beforehand.
import { choiceNote, copyComesFirst, isFaster, isLive, isTicked, LINES, offersCopy } from '../state.js';
import { say, shown } from './dom.js';

export function choose(ui, state) {
  const { t, p } = ui;
  const { report, host } = state;
  const keys = t(`panel.keys.undo.${host.system}`);
  const answers = new Map();
  const rows = LINES.filter((line) => report.lines[line]).map((line) => row(ui, state, line, keys, answers));
  const go = ui.button(t(copyComesFirst(state) ? 'ui.simple.next' : 'panel.heal'), 'heal', { name: 'primary' });
  const back = ui.button(t('ui.simple.back'), 'back');
  return {
    step: 'choose',
    title: t('panel.choose.title'),
    body: [...warnings(ui, state).map((text) => p(text, 'warn')), p(t('panel.choose.hint')), ...rows.map(({ node }) => node)],
    note: noteOf(t, state, keys),
    nav: [back, go],
    update(next, frame) {
      const isBusy = next.job?.kind === 'heal';
      frame.note(noteOf(t, next, keys));
      go.disabled = !isTicked(next);
      for (const button of [go, back]) button.setAttribute('aria-disabled', String(isBusy));
      for (const { line, box, copy, answer } of rows) {
        box.checked = next.ticks[line];
        box.disabled = isBusy;
        // One button, in the last row that needs it: the styles, or on an old Excel whatever is ticked.
        copy.hidden = !(offersCopy(next) && line === LINES.findLast((item) => next.ticks[item]));
        say(answer, next.said?.at === 'copy' && !copy.hidden ? t(next.said.key) : '');
      }
    },
  };
}

function noteOf(t, state, keys) {
  const { key, undo } = choiceNote(state);
  return undo ? t(key, { keys }) : t(key);
}

/** Above the ticks, each in a paragraph of its own. */
function warnings({ t }, state) {
  const { report, gate } = state;
  const texts = [];
  if (gate.isShared) texts.push(t('panel.choose.shared'));
  if (gate.autoSave) texts.push(t('panel.choose.autosave'));
  if (texts.length > 0) texts.push(`${texts.pop()} ${t('panel.choose.quiet')}`);
  if (hasMacros(state)) texts.push(t('panel.choose.macros'));
  texts.push(...report.warnings.map((text) => shown(text, 1000)));
  const sheets = report.protectedSheets;
  if (sheets.length === 1 && sheets[0]) texts.push(t('panel.choose.sheet', { sheet: shown(sheets[0]) }));
  else if (sheets.length > 0) texts.push(t('panel.choose.sheets', { count: sheets.length }));
  return texts;
}

/** The report has no such field; Excel does not save macros into an .xlsx. */
const hasMacros = (state) => state.book.extension === 'xlsm';

function row(ui, state, line, keys, answers) {
  const { t, el, p } = ui;
  const { host, report } = state;
  const item = report.lines[line];
  const fixes = line === 'names' && report.opening === 'namesToBlame';
  const short = {
    names: () => t(fixes ? 'ui.simple.q.names.fixes' : 'panel.choose.namesShort'),
    plain: () => t('panel.choose.plainShort'),
    rows: () => t('panel.choose.rowsShort'),
    styles: () => (isFaster(item) ? t('ui.simple.q.faster') : ''),
  }[line]();
  const undo = host.canUndo ? t('panel.choose.undo', { keys }) : null;
  const more = {
    names: () => [t('panel.choose.namesMore'), t('panel.choose.namesLeave'), undo],
    plain: () => [t('ui.simple.q.plainNames.text'), undo],
    rows: () => [t('panel.choose.rowsMore'), undo],
    styles: () => [
      host.canUndo ? t('panel.choose.stylesMore', { keys }) : t('panel.choose.stylesMoreOld'),
      isLive(state) ? null : t('panel.choose.stylesFile'),
    ],
  }[line]().filter(Boolean);
  more.push(...item.warnings.map((text) => shown(text, 1000)));
  if (hasMacros(state) && line === 'styles') more.push(t('ui.simple.q.macros.styles'));
  // The core has its own words about names in macros.
  if (hasMacros(state) && ['names', 'plain'].includes(line) && item.warnings.length === 0) more.push(t('ui.simple.q.names.macros'));

  const title = t(`panel.choose.${line}`, { count: item.count });
  const box = el('input', { type: 'checkbox', 'data-line': line });
  box.addEventListener('change', () => ui.send({ type: 'tick', line, on: box.checked }));
  const answer = ui.answer();
  const copy = el('div', { class: 'copy', hidden: true }, ui.button(t('panel.choose.copy'), 'copy', { name: 'small' }), answer);
  const never = line === 'styles' ? el('span', { class: 'never' }, t('panel.choose.never')) : null;
  const node = el('div', { class: 'q' },
    el('label', {}, box, el('span', {}, el('b', {}, title), never, never && short ? ' ' : null, short || null)),
    ui.details(t('ui.simple.more'), more.map((text) => p(text)), { unseen: title }),
    copy);
  return { line, node, box, copy, answer };
}
