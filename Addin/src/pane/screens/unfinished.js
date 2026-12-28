// Whether a clean-up was cut off because the pane was closed. The page keeps this between two openings, and it keeps a
// number made at random for every clean-up, nothing of the workbook. So nobody can tell whether the workbook that is
// checked next is that one: only the end of the same clean-up takes its number off, or the person who says "enough".

const MARK = 'sheetslim.healing';
const LONGEST = 20;

function read(storage) {
  try { return (storage?.getItem(MARK) ?? '').split(' ').filter(Boolean); } catch { return []; }
}

function write(storage, marks) {
  try {
    if (marks.length > 0) storage?.setItem(MARK, marks.slice(-LONGEST).join(' '));
    else storage?.removeItem(MARK);
  } catch { /* the next opening of the pane says nothing, that is all */ }
}

export const wasInterrupted = (storage) => read(storage).length > 0;

export const newMark = () => crypto.getRandomValues(new Uint32Array(2)).join('-');

/** Before the first change, so that a pane that is closed now finds it the next time. */
export function putMark(storage, mark) {
  const marks = read(storage);
  if (!marks.includes(mark)) write(storage, [...marks, mark]);
}

export const takeMark = (storage, mark) => write(storage, read(storage).filter((other) => other !== mark));

export const forgetMarks = (storage) => write(storage, []);
