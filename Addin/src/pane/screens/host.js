// What Excel says about itself and about the open workbook. Reading only.

/** @returns {import('../state.js').Host} */
export function readHost(Office) {
  const has = (set, version) => Office.context.requirements.isSetSupported(set, version);
  return {
    system: Office.context.platform === Office.PlatformType.Mac ? 'mac' : 'other',
    // `CompressedFile` is `getFileAsync` with the workbook itself; without it there is nothing to check.
    // 1.9 has the mark "not saved yet": a reading may drop it, and without it nobody could put it back.
    canRead: has('CompressedFile', '1.1') && has('ExcelApi', '1.9'),
    canHeal: has('ExcelApi', '1.14'),
    canUndo: has('ExcelApi', '1.20'),
    canFocusGrid: has('ExcelApiDesktop', '1.1'),
  };
}

/** Excel knows no address of a workbook that was never saved. */
export const isSaved = (Office) => Boolean(Office.context.document.url);

/** May the workbook be changed, and where do the changes go. @returns {Promise<import('../state.js').Gate>} */
export function readGate(Excel) {
  return Excel.run(async (context) => {
    const { workbook } = context;
    workbook.load('readOnly,autoSave,isDirty,previouslySaved');
    const shared = workbook.getIsActiveCollabSession();
    await context.sync();
    return {
      readOnly: workbook.readOnly, autoSave: workbook.autoSave, isShared: shared.value,
      isDirty: workbook.isDirty, wasSaved: workbook.previouslySaved,
    };
  });
}

/** 'dark', 'light', or null: Excel does not say, so the system decides. */
export function readTheme(Office) {
  const theme = Office.context.officeTheme;
  if (typeof theme?.isDarkTheme === 'boolean') return theme.isDarkTheme ? 'dark' : 'light';
  const colour = /^#?([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})/i.exec(theme?.bodyBackgroundColor ?? '');
  if (colour === null) return null;
  const [red, green, blue] = colour.slice(1).map((part) => parseInt(part, 16));
  return 0.299 * red + 0.587 * green + 0.114 * blue < 128 ? 'dark' : 'light';
}

export function openPage(Office, address) {
  Office.context.ui.openBrowserWindow(address);
}
