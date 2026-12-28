// Step 3: what became of the workbook. The person saves it, the pane never does; and it promises no way back that Excel
// does not have.
import { waysBack } from '../backup.js';
import { say, shown } from './dom.js';
import { app, pageFailed, partial, places, problems, sayPlaces } from './health.js';

const TITLES = {
  done: 'panel.result.title', edited: 'panel.result.title', half: 'panel.half.title', stopped: 'panel.stopped.title',
  nothing: 'panel.stop.failed.title', unchecked: 'panel.unchecked.title', early: 'panel.early.title',
};

export function result(ui, state) {
  const { t, p } = ui;
  const { result: got, host } = state;
  const { kind } = got;
  const keys = t(`panel.keys.undo.${host.system}`);
  const answers = new Map();
  const said = { copy: ui.answer(), grid: ui.answer(), undone: ui.answer() };
  const ways = waysBack({
    autoSave: null, isShared: null, wasSaved: null, ...state.gate, hasOneUndo: got.canUndo, areStylesTouched: got.areStylesTouched,
  });
  const it = { ui, state, got, keys, answers, said, ways };
  const check = kind === 'early' ? ui.button(t('panel.early.done'), 'undone', { name: 'primary' }) : null;
  return {
    step: 'result',
    title: kind === 'late' ? t(ways.versionHistory ? 'panel.differs.titleLive' : 'panel.differs.title') : t(TITLES[kind]),
    body: kind === 'early' ? early(it) : kind === 'late' ? late(it) : ended(it),
    note: '',
    nav: [check ?? (kind === 'late' ? ui.button(t('panel.page'), 'page') : ui.button(t('panel.again'), 'check'))],
    update({ said: word, job }, frame) {
      sayPlaces(t, answers, word);
      say(said.copy, word?.at === 'copy' ? t(word.key) : '');
      say(said.grid, word?.at === 'grid' ? t(word.key, word.bad ? {} : { keys }) : '', word?.bad);
      say(said.undone, word?.at === 'undone' ? t(word.key) : '', true);
      check?.setAttribute('aria-disabled', String(job?.kind === 'undone'));
      frame.note(job?.kind === 'undone' ? t('panel.stage.last') : word?.at === 'page' ? pageFailed(t, word) : '');
    },
  };
}

/** After the undo the workbook is the one it was. */
export function undone(ui) {
  const { t, p } = ui;
  return { title: t('panel.undone.title'), body: [p(t('panel.undone.text'))], note: '', nav: [ui.button(t('panel.again'), 'check')] };
}

// ---------------------------------------------------------------------------------------------------------------------

/** Nothing else is different, somebody else did it, or nobody could compare. */
function ended(it) {
  const { ui, state, got, answers, ways } = it;
  const { t, p } = ui;
  const { kind, kept, unknown } = got;
  const isUnchecked = kind === 'unchecked';
  if (kind === 'nothing') return [p(t('panel.result.nothing')), p(t(got.isRecalculated ? 'panel.result.recalc' : 'panel.result.same'))];
  const isWhole = kind === 'done' || kind === 'edited';
  // Brought back meanwhile: there is nothing to save and nothing to undo.
  const isGone = got.things.length > 0 || isUnchecked;
  const areStylesLeft = kind === 'edited' && !got.areStylesTouched && kept.styles > 0;
  const left = areStylesLeft ? { ...kept, styles: 0 } : kept;
  return [
    got.text ? p(t(got.text), isUnchecked ? 'warn' : undefined) : null,
    ...got.things.map((item) => counted(ui, item)),
    // Only of what Excel refused can it be said that Excel refused it.
    kind === 'half' || kind === 'stopped' ? null : about(ui, isUnchecked ? 'panel.result.kept' : got.hasMoved ? 'panel.result.leftChanged' : 'panel.result.left', left),
    about(ui, 'panel.result.unknown', unknown),
    areStylesLeft ? p(t('panel.result.stylesLeft')) : null,
    ...got.links.map((book) => p(t('panel.result.link', { book: shown(book) }))),
    got.linksGone > 0 && got.links.length === 0 ? p(t('panel.result.links', { count: got.linksGone })) : null,
    ...(got.size ? size(ui, state, got.size) : []),
    ...(kind === 'edited' ? [p(t('panel.result.edited')), differences(it), p(t('panel.result.editedDo'))] : []),
    kind === 'edited' || isUnchecked ? null : p(t(got.isRecalculated ? 'panel.result.recalc' : 'panel.result.same')),
    isGone ? saving(it, isUnchecked) : null,
    isGone ? p(t('panel.result.trace'), 'dim') : null,
    state.book.extension === 'xlsm' ? p(t('panel.result.macros')) : null,
    !isGone ? null : ui.el('section', { class: 'back' }, ui.el('h2', {}, t('panel.result.back')), ...keysBack(it, 'panel.result.backUndo'), ...copyBack(it, 'panel.result.backClose')),
    ...(isWhole && state.report ? [partial(ui, state.report), problems(ui, state.report, answers), app(ui, state, answers)] : []),
  ];
}

/** What to do with the file. One that Excel may not open again must not take the place of the one it has opened. */
function saving({ ui, state, got, ways }, isUnchecked) {
  const { t, p } = ui;
  const keys = t(`panel.keys.save.${state.host.system}`);
  if (ways.versionHistory) return p(t(got.mayNotOpen ? 'panel.result.savedRisk' : 'panel.result.saved'), 'warn');
  // Nobody compared it, so nobody advises to save it.
  if (isUnchecked) return got.mayNotOpen ? p(t(ways.closeWithoutSaving ? 'panel.result.uncheckedRisk' : 'panel.opening.title'), 'warn') : null;
  if (ways.isFileCleaned) return p(t(got.mayNotOpen ? 'panel.result.saveAgainRisk' : 'panel.result.saveAgain', { keys }), 'warn');
  if (!got.mayNotOpen) return p(t('panel.result.save', { keys }), 'warn');
  return p(ways.closeWithoutSaving ? t('panel.result.saveOther') : t('panel.result.saveNew', { keys }), 'warn');
}

/** Something else is different, and undo can still bring it back. */
function early(it) {
  const { ui, said, ways } = it;
  const { t, p } = ui;
  return [
    p(t('panel.early.text'), 'warn'), differences(it), ...keysBack(it, 'panel.early.do'),
    // With pictures of the Camera, Excel for Mac forgets its history of undo some seconds after the clean-up.
    p(t(ways.closeWithoutSaving ? 'panel.early.close' : 'panel.early.copy')), ...savedBefore(it),
    said.undone,
  ];
}

/** Something else is different, and only the file or a copy brings it back. */
function late(it) {
  const { ui, ways } = it;
  const { t, p } = ui;
  return [
    p(t('panel.differs.text'), 'warn'), differences(it),
    ways.versionHistory ? p(t('panel.differs.doLive')) : null,
    ...copyBack(it, 'panel.differs.do'),
    p(t('panel.differs.report')),
  ];
}

// ---------------------------------------------------------------------------------------------------------------------

/** «Names: 1,284 → 31 (−1,253)», and in words for a screen reader. */
function counted(ui, { kind, removed, before, after }) {
  const { t, words } = ui;
  const name = t(`ui.simple.cleaned.${kind}`);
  if (before === null) return ui.p(t('panel.result.onlyRemoved', { name, removed: words.number(removed) }));
  return change(ui, name, [before, after, removed].map(words.number));
}

function change({ t, el }, name, [before, after, removed]) {
  return el('div', { class: 'item' }, el('b', { 'aria-hidden': removed ? 'true' : null }, name),
    el('p', { 'aria-hidden': removed ? 'true' : null }, t('panel.result.change', { before, after }), ' ',
      removed ? el('span', { class: 'gone' }, t('panel.result.removed', { removed })) : null),
    removed ? el('p', { class: 'sr' }, t('ui.simple.cleaned.spoken', { name, before, after, removed })) : null);
}

/** Both sizes come from Excel. The workbook may also have grown: then there is no bracket. */
function size(ui, state, { before, after }) {
  const { t, words } = ui;
  return [
    change(ui, t('panel.result.size'), [words.size(before), words.size(after), before > after ? words.size(before - after) : null]),
    ui.details(t(state.host.system === 'mac' ? 'panel.found.whySize' : 'panel.found.whySizeOther'), [ui.p(t('panel.result.whySizeText'))]),
  ];
}

/** One sentence about several kinds: «Excel did not let us remove: names (3), cell styles (12)». */
function about({ t, p }, key, counts) {
  const what = ['names', 'rows', 'styles'].filter((kind) => counts[kind] > 0).map((kind) => t(`panel.left.${kind}`, { count: counts[kind] }));
  return what.length === 0 ? null : p(t(key, { what: what.join(', ') }));
}

/** What is different, in the words of the core, with «Show in workbook». */
function differences({ ui, got, answers }) {
  return ui.el('div', { class: 'list' }, ...places(ui, got.places, got.morePlaces, answers, (item) => shown(item.text)));
}

/** The keys that undo, where they do. Before ExcelApi 1.20 nothing is said about them. */
function keysBack({ ui, state, got, keys, said }, key) {
  const { t, p } = ui;
  const areStylesGone = got.things.some(({ kind }) => kind === 'styles');
  if (!got.canUndo) return areStylesGone && state.host.canUndo ? [p(t('panel.result.backNoUndo', { keys }))] : [];
  return [
    p(t(key, { keys })),
    state.host.canFocusGrid ? ui.button(t('panel.result.toGrid'), 'grid', { name: 'small' }) : null,
    said.grid,
  ];
}

/** «Save the Earlier Workbook…», if the pane still has it. */
function savedBefore({ ui, got, said }) {
  const { t, p, el } = ui;
  return got.hasCopy ? [el('div', { class: 'copy' }, ui.button(t('panel.result.before'), 'copy', { name: 'small' }), said.copy, p(t('panel.result.beforeNote'), 'dim'))] : [];
}

/** The file on the disk, the copy and the history of versions. */
function copyBack(it, close) {
  const { ui, got, ways } = it;
  const { t, p } = ui;
  return [
    got.hasOtherEdits ? p(t('panel.result.otherEdits')) : null,
    p(t(ways.versionHistory ? 'panel.result.backLive' : ways.isFileCleaned ? 'panel.result.backSaved' : ways.closeWithoutSaving ? close : 'panel.result.backNew')),
    ...savedBefore(it),
    ways.versionHistory ? p(t('panel.result.versions')) : null,
  ];
}
