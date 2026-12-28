// Step 1: the health of the workbook. Also the conclusions after which there is nothing to do here.
import { canShow, verdict } from '../state.js';
import { say, shown } from './dom.js';

/** Where the app is downloaded. The pane has no site of its own yet. */
export const PAGE = 'https://github.com/qhv7jb7n7v-design/sheetslim/releases';

const PLACES = 3;
const MOST_PLACES = 100;
const MOST_ROWS = 300;

export function health(ui, state) {
  const { t, p } = ui;
  const { report } = state;
  const kind = verdict(report);
  const answers = new Map();
  const again = ui.button(t('panel.again'), 'check');
  const next = kind === 'canHeal' ? ui.button(t('ui.simple.next'), 'next', { name: 'primary' }) : null;
  const time = state.time ? t('panel.found.time', { time: state.time }) : '';
  return {
    step: kind === 'canHeal' ? 'health' : null,
    title: titleOf(t, report, kind),
    body: [
      ...lead(ui, report, kind),
      kind === 'canHeal' ? p(t('panel.health.text'), 'dim') : null,
      kind === 'canHeal' ? here(ui, report) : null,
      problems(ui, report, answers),
      app(ui, state, answers, kind === 'program'),
    ],
    note: time,
    nav: [again, next],
    update({ said, job }, frame) {
      sayPlaces(t, answers, said);
      frame.note(said?.at === 'next' ? t(said.key) : said?.at === 'page' ? pageFailed(t, said) : time);
      next?.setAttribute('aria-disabled', String(job?.kind === 'gate'));
    },
  };
}

/** What the pane answered to «Show in workbook». */
export function sayPlaces(t, answers, said) {
  for (const [at, node] of answers) {
    if (said?.at === at) say(node, spoken(t, said), said.bad);
    else say(node, '');
  }
}

/** The address stands there without what a person need not read. */
export const pageFailed = (t, said) => t(said.key, { address: PAGE.replace('https://', '') });

/** Names of sheets are cut here and not in the state: Excel is asked for the sheet by its full name. */
function spoken(t, { key, values }) {
  return t(key, Object.fromEntries(Object.entries(values).map(([name, value]) => [name, shown(value)])));
}

function titleOf(t, report, kind) {
  if (kind === 'refused') return shown(report.title);
  if (report.opening !== 'fine') return t('panel.opening.title');
  return t({ canHeal: 'panel.health.title', good: 'panel.health.good', look: 'panel.health.look', unsure: 'panel.health.unsure' }[kind] ?? 'panel.health.program');
}

/** The paragraphs under the title. */
function lead(ui, report, kind) {
  const { t, p } = ui;
  const blamed = report.opening === 'namesToBlame' && report.lines.names;
  const opening = report.opening === 'fine' ? null : p(t(blamed ? 'panel.opening.names' : 'panel.opening.other'), 'warn');
  if (kind === 'refused') {
    return [p(shown(report.text, 1000)), opening && p(t('panel.opening.title'), 'warn'), opening, partial(ui, report)];
  }
  return [
    kind === 'good' ? p(t('panel.health.goodText')) : null,
    kind === 'look' && report.opening === 'fine' ? p(t('panel.health.lookText')) : null,
    kind === 'program' ? p(t('panel.health.programText')) : null,
    kind === 'unsure' && report.opening === 'fine' ? p(t('panel.health.unsureText')) : null,
    opening, partial(ui, report),
  ];
}

/** What nobody knows anything about. */
export function partial({ t, p }, report) {
  if (report.unchecked.length === 0) return null;
  return p(t('panel.found.partial', { what: shown(report.unchecked.map((what) => shown(what, 80)).join(', '), 600) }), 'warn');
}

/** «We can clean up here». The two kinds of names are one line here and two on step 2. */
function here(ui, { lines, together, totals }) {
  const { t } = ui;
  const row = (title, number, text) => ui.details(title, text === null ? [] : [ui.p(text)], { name: 'find', number });
  const total = (kind) => (totals[kind] ? t(`panel.health.${kind}Text`, totals[kind]) : null);
  const names = (lines.names?.count ?? 0) + (lines.plain?.count ?? 0) + (together?.count ?? 0);
  return ui.group(t('panel.health.here'),
    names > 0 ? row(t('panel.health.names'), names, total('names')) : null,
    lines.styles ? row(t('panel.health.styles'), lines.styles.count, total('styles')) : null,
    lines.rows ? row(t('panel.health.rows'), lines.rows.count, t('panel.health.rowsText')) : null);
}

/** «Only you can correct this»: the problems the core found, then the links. */
export function problems(ui, report, answers) {
  const { t, p, el } = ui;
  if (report.problems.length + report.links.length === 0) return null;
  const rows = report.problems.slice(0, MOST_ROWS).map((item) => ui.details(shown(item.title), [
    item.why && p(shown(item.why, 1000)),
    item.advice && p(shown(item.advice, 1000)),
    ...places(ui, item.places, item.morePlaces, answers),
  ], { name: 'find', number: item.places.length + item.morePlaces || null }));
  if (report.problems.length > MOST_ROWS) rows.push(p('…'));
  if (report.links.length > 0) {
    const books = report.links.slice(0, MOST_ROWS).map((link) => el('li', {}, t('panel.health.linkCount', { book: shown(link.book), formulas: link.formulas })));
    const unseen = report.links.length - Math.min(report.links.length, MOST_ROWS) + report.moreLinks;
    if (unseen > 0) books.push(el('li', {}, t('panel.health.moreLinks', { count: unseen })));
    rows.push(ui.details(t('panel.health.links'), [
      p(t('panel.health.linksText')),
      el('ul', {}, books),
      ...places(ui, report.links.flatMap((link) => link.places), report.links.reduce((sum, link) => sum + link.morePlaces, 0), answers),
    ], { name: 'find', number: report.links.length + report.moreLinks }));
  }
  return ui.group(t('panel.health.you'), ...rows);
}

/** The first few at once, the others on a click, and how many of them the report does not name. `nameOf`: other words than the address. */
export function places(ui, all, unnamed, answers, nameOf = null) {
  const rest = all.slice(PLACES, MOST_PLACES);
  const more = all.length - Math.min(all.length, PLACES) + unnamed;
  const title = more > 0 ? ui.t('panel.problems.more', { count: more }) : null;
  return [
    ...all.slice(0, PLACES).map((item) => place(ui, item, answers, nameOf)),
    title === null ? null : rest.length === 0 ? ui.p(title) : ui.details(title, rest.map((item) => place(ui, item, answers, nameOf))),
  ];
}

function place(ui, item, answers, nameOf) {
  const { t, el } = ui;
  if (!canShow(item)) return el('div', { class: 'place' }, el('span', {}, shown(item.text)));
  const values = { sheet: shown(item.sheet), cells: shown(item.address) };
  const answer = ui.answer();
  answers.set(item.id, answer);
  return el('div', {},
    el('div', { class: 'place' }, el('span', {}, nameOf?.(item) ?? t('panel.problems.place', values)),
      ui.button(t('panel.problems.show'), { type: 'show', place: item.id }, { name: 'small', spoken: t('panel.problems.showSpoken', values), 'data-place': item.id })),
    answer);
}

/** «The SheetSlim app does this»: one line, whatever there is. */
export function app(ui, state, answers, open = false) {
  const { t, p, el } = ui;
  const items = [...new Set(state.report.onlyApp)];
  if (items.length === 0) return null;
  return el('section', { class: 'group' }, ui.details(t('panel.health.app'), [
    el('ul', {}, items.slice(0, MOST_ROWS).map((title) => el('li', {}, shown(title)))),
    p(t('panel.health.appText')),
    p(t(state.host.system !== 'mac' ? 'panel.health.appOther' : state.report.opening === 'fine' ? 'panel.health.appMac' : 'panel.health.appMacOther')),
    ui.button(t('panel.page'), 'page', { name: 'small' }),
  ], { name: 'find', open }));
}
