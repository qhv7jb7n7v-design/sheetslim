// The answers of the core itself: the files its own tests write and compare (Tests/XLReportTests/Panel). For node only.
import { readFileSync } from 'node:fs';

const FOLDER = new URL('../../Tests/Fixtures/Report/panel/', import.meta.url);

/** Every `PanelReport` there is. */
export const PANELS = Object.freeze({
  /** All four lines, and a link to another workbook. */
  four: 'link-0.xlsx',
  /** Names of both lines that hold each other. */
  together: 'pos_groups_left_holds.xlsx',
  /** Macros that could not be read. */
  macros: 'pos_macro_unreadable.xlsm',
  rows: 'pos_tail_rows.xlsx',
  /** Nothing to remove, and formulas only a person can correct. */
  look: 'pos_two_modules.xlsx',
});

const read = (name, language) => JSON.parse(readFileSync(new URL(`${name}.${language}.json`, FOLDER), 'utf8'));
/** @param {keyof typeof PANELS} name */
export const panelReport = (name, language = 'ru') => read(PANELS[name], language);
/** The `CheckReport` after the names and rows of `four`: one name is left, the styles were asked for and are there. */
export const checkReport = (language = 'ru') => read('check.link', language);
