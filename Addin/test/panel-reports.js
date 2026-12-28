// Answers of the core as `PanelReport` writes them (design 9.1, section 3), for the workbook of the mock-up and for cases
// no file of `panel-fixtures.js` has. The browser loads this file too.

const names = (count, prefix) => Array.from({ length: count }, (_, i) => ({ name: `${prefix}_${i + 1}`, isHidden: false }));
const place = (sheet, address, visibility = 'visible') => ({ text: `${sheet}!${address}`, sheet, address, visibility });
const treatment = (id, tasks, more = {}) => {
  const all = { names: [], styles: [], rows: [], ...tasks };
  const removed = all.names.length + all.styles.length + all.rows.reduce((sum, row) => sum + row.last - row.first + 1, 0);
  return { id, title: id, warnings: [], isTickedByDefault: id === 'NAME-001.broken', before: removed + 31, removed, isUndoable: id !== 'STYLE-003', tasks: all, ...more };
};

export const treatments = () => [
  treatment('NAME-001.broken', { names: [...names(40, 'Old'), ...names(23, 'Rate')] }),
  treatment('NAME-001.ordinary', { names: [...names(1150, 'Total'), ...names(40, 'Hidden').map((task) => ({ ...task, isHidden: true }))] }),
  treatment('RANGE-001', { rows: [{ sheet: 'Итоги', first: 1601, last: 20000 }] }),
  treatment('STYLE-003', { styles: Array.from({ length: 5162 }, (_, i) => `Style ${i + 1}`) }),
];

/** A healthy workbook, with `more` put over it. */
export const report = (more = {}) => ({
  schema: 1, health: { kind: 'healthy', title: 'Книга здорова', text: '' }, totals: [], links: [], protectedSheets: [], onlyApp: [],
  problems: [], unchecked: [], treatments: [], opening: 'fine', ...more,
});

const WORDS = {
  ru: {
    lost: 'Формулы с потерянной ссылкой (#ССЫЛКА!)',
    why: 'Ячейку, лист или столбец, на которые ссылалась формула, удалили. Даже если ошибки не видно, результат может быть неверным.',
    advice: 'Прежнего адреса в файле нет: укажите ссылку заново или возьмите формулу из старой копии.',
    sheets: ['Итоги', 'Справочник', 'План'], books: ['Курсы 2019.xlsx', 'План продаж.xlsx'],
    app: ['Сжать файл плотнее', 'Объединить одинаковые стили ячеек', 'Сбросить настройки принтера'],
  },
  en: {
    lost: 'Formulas with a lost reference (#REF!)',
    why: 'The cell, sheet or column the formula referred to was deleted. Even when no error is shown, the result may be wrong.',
    advice: 'The old address is not in the file: enter the reference again, or take the formula from an older copy.',
    sheets: ['Totals', 'Lookup', 'Plan'], books: ['Rates 2019.xlsx', 'Sales plan.xlsx'],
    app: ['Pack the file more tightly', 'Merge identical cell styles', 'Reset printer settings'],
  },
};

/** The workbook of the mock-up. */
export const full = (language = 'ru', more = {}) => {
  const words = WORDS[language];
  const [a, b, c] = words.sheets;
  return report({
    health: { kind: 'canHeal', title: 'x', text: '' },
    totals: [{ kind: 'names', total: 1284, needed: 31 }, { kind: 'styles', total: 5210, needed: 48 }],
    problems: [{ title: words.lost, why: words.why, advice: words.advice, places: [place(a, 'B7'), place(b, 'D14:D16', 'hidden')], morePlaces: 0 }],
    links: [
      { book: words.books[0], formulas: 12, places: [place(c, 'C5:C16')], morePlaces: 0 },
      { book: words.books[1], formulas: 6, places: [place(c, 'F5:F10'), place(c, 'H5'), place(c, 'H7')], morePlaces: 2 },
    ],
    onlyApp: words.app,
    treatments: treatments(),
    ...more,
  });
};

/** Only what a person corrects. */
export const look = (language, more = {}) => full(language, { health: { kind: 'attention', title: 'x', text: '' }, treatments: [], totals: [], ...more });

const NONE = { names: [], styles: [], rows: [] };
const countOf = ({ names: some, styles, rows }) => ({ names: some.length, styles: styles.length, rows: rows.reduce((sum, row) => sum + row.last - row.first + 1, 0) });

/** `CheckReport` without a difference. */
export const compared = (more = {}) => ({
  schema: 1, result: 'asPlanned', account: 'exact', removed: { names: 1253, styles: 5162, rows: 18400 }, notRemoved: NONE,
  notRemovedCounts: countOf(more.notRemoved ?? NONE), recalculated: 0, differences: [], moreDifferences: 0, ...more,
});

/** `HealResult` of a clean-up of the workbook above; `check` null: nobody could compare. */
export const healed = (language = 'ru', { check = {}, ...more } = {}) => {
  const report = check === null ? null : compared(check);
  const kept = more.kept ?? report?.notRemoved ?? NONE;
  return {
    outcome: 'done', reason: null, detail: null, removed: report?.removed ?? { names: 1253, styles: 5162, rows: 18400 }, kept, keptCounts: kept && countOf(kept),
    unknown: NONE, canUndo: false, areStylesTouched: true, isEdited: false, check: report,
    report: report && look(language, { totals: [{ kind: 'names', total: 31, needed: 31 }, { kind: 'styles', total: 48, needed: 48 }] }),
    before: new Blob(['x']), size: { before: 3_100_000, after: report ? 2_200_000 : null },
    gate: { autoSave: false, isShared: false, isDirty: true, wasSaved: true }, error: null, ...more,
  };
};
export const difference = (language = 'ru') => ({ ...place(WORDS[language].sheets[2], 'D14'), text: language === 'ru' ? 'План, D14: другое значение' : 'Plan, D14: another value' });
