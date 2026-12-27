// Step 2: what to clean up. The tick, with its consequence in the same row, is the consent; nothing is ticked beforehand.
import { canTick, choiceNote, copyComesFirst, goesTogether, isFaster, isLive, isTicked, LINES, offersCopy } from '../state.js';
import { say, shown } from './dom.js';

export function choose(ui, state) {
  const { t, p } = ui;
  const { report, host } = state;
  const keys = t(`panel.keys.undo.${host.system}`);
  const rows = LINES.filter((line) => report.lines[line]).map((line) => row(ui, state, line));
  // What takes both ticks has none of its own: the numbers beside the ticks and this one are all that goes.
  const { together } = report;
  const bond = together?.needs.every((line) => report.lines[line].count > 0) ? ui.answer() : null;
  const at = rows.findLastIndex(({ line }) => together?.needs.includes(line)) + 1;
  const nodes = rows.map(({ node }) => node);
  const go = ui.button(t(copyComesFirst(state) ? 'ui.simple.next' : 'panel.heal'), 'heal', { name: 'primary' });
  const back = ui.button(t('ui.simple.back'), 'back');
  return {
    step: 'choose',
    title: t('panel.choose.title'),
    body: [...warnings(ui, state).map((text) => p(text, 'warn')), p(t('panel.choose.hint')), ...nodes.slice(0, at), bond, ...nodes.slice(at)],
    note: noteOf(t, state, keys),
    nav: [back, go],
    update(next, frame) {
      frame.note(noteOf(t, next, keys));
      go.disabled = !isTicked(next);
      if (bond) say(bond, t(goesTogether(next) ? 'panel.choose.togetherToo' : 'panel.choose.together', { count: together.count }));
      for (const { line, box, copy, answer } of rows) {
        box.checked = next.ticks[line];
        box.disabled = !canTick(next, line);
        // One button, in the last row that needs it: the styles, or on an old Excel whatever is ticked.
        copy.hidden = !(offersCopy(next) && line === LINES.findLast((item) => next.ticks[item]));
        say(answer, next.said?.at === 'copy' && !copy.hidden ? t(next.said.key) : '');
      }
    },
  };
}

function noteOf(t, state, keys) {
  const { key, undo } = choiceNote(state);
  const note = undo ? t(key, { keys }) : t(key);
  // Back from a clean-up that was stopped before it had touched anything.
  return state.said?.at === 'heal' ? `${t(state.said.key)} ${note}` : note;
}

/** Above the ticks, each in a paragraph of its own and each thought once: of macros, queries and a signature the core speaks. */
function warnings({ t }, state) {
  const { report, gate } = state;
  const texts = [];
  if (gate.isShared) texts.push(t('panel.choose.shared'));
  if (gate.autoSave) texts.push(t('panel.choose.autosave'));
  if (texts.length > 0) texts.push(`${texts.pop()} ${t('panel.choose.quiet')}`);
  texts.push(...report.warnings.map((text) => shown(text, 1000)));
  // Its words are about names. Excel does not save macros into an .xlsx.
  if (state.book.extension === 'xlsm' && report.lines.styles) texts.push(t('ui.simple.q.macros.styles'));
  const sheets = report.protectedSheets;
  if (sheets.length === 1 && sheets[0]) texts.push(t('panel.choose.sheet', { sheet: shown(sheets[0]) }));
  else if (sheets.length > 0) texts.push(t('panel.choose.sheets', { count: sheets.length }));
  return texts;
}

function row(ui, state, line) {
  const { t, el, p } = ui;
  const { host, report } = state;
  const item = report.lines[line];
  const isLinked = item.count === 0;
  const fixes = line === 'names' && report.opening === 'namesToBlame';
  const short = isLinked ? t('panel.choose.linkedShort') : {
    names: () => t(fixes ? 'ui.simple.q.names.fixes' : 'panel.choose.namesShort'),
    plain: () => t('panel.choose.plainShort'),
    rows: () => t('panel.choose.rowsShort'),
    styles: () => (isFaster(item) ? t('ui.simple.q.faster') : ''),
  }[line]();
  const more = isLinked ? [t('panel.choose.linkedText')] : {
    names: () => [t('panel.choose.namesMore'), t('panel.choose.namesLeave')],
    plain: () => [t('ui.simple.q.plainNames.text')],
    rows: () => [t('panel.choose.rowsMore')],
    styles: () => [
      host.canUndo ? t('panel.choose.stylesMore') : t('panel.choose.stylesMoreOld'),
      isLive(state) ? null : t('panel.choose.stylesFile'),
    ],
  }[line]().filter(Boolean);

  const title = isLinked ? t('panel.choose.linked', { count: report.together.count }) : t(`panel.choose.${line}`, { count: item.count });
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
