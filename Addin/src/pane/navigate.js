// "Show in the workbook": the sheet comes to the front and the cells are selected, as by a click of the person. Nothing in
// the workbook changes: a hidden sheet stays hidden, and the pane says so in words.
import { inExcel } from './heal-guard.js';

const WAIT_MS = 10_000;
/** `B5`, `C2:D9`, `5:9`, `C:D`, with or without `$`. */
const AREA = /^\$?[A-Z]{1,3}\$?\d{1,7}(:\$?[A-Z]{1,3}\$?\d{1,7})?$|^\$?\d{1,7}:\$?\d{1,7}$|^\$?[A-Z]{1,3}:\$?[A-Z]{1,3}$/i;

/**
 * @param {{sheet: string, address: string}} place the title of the sheet as the workbook has it, never a part of a formula;
 *   of several areas the first one is selected
 * @param {{excel?: object, waitMs?: number}} [options]
 * @returns {Promise<'done' | 'hidden' | 'gone' | 'busy'>} `gone`: no sheet has this title now; `busy`: Excel did not do it,
 *   most often because a cell is being edited. An address nobody understands leaves the sheet in front, without a selection
 */
export async function showPlace({ sheet: title, address }, { excel = globalThis.Excel, waitMs = WAIT_MS } = {}) {
  try {
    return await inExcel(excel, { silenceMs: waitMs }, async (context, sync) => {
      const sheet = context.workbook.worksheets.getItemOrNullObject(title);
      sheet.load('visibility');
      await sync();
      if (sheet.isNullObject) return 'gone';
      if (sheet.visibility !== 'Visible') return 'hidden';
      const [area] = address.split(',');
      sheet.activate();
      if (AREA.test(area)) sheet.getRange(area).select();
      await sync();
      return 'done';
    });
  } catch { return 'busy'; }
}
