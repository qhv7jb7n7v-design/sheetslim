// The part of Office.js that hands over a workbook, with the faults it may have. It holds what Office holds: at most two
// open files, and slices as arrays of numbers, as Excel for Mac gives them.

const ok = (value) => ({ status: 'succeeded', value });
const failed = (name, code) => ({ status: 'failed', error: { name, code, message: name } });

/**
 * @param {Uint8Array} bytes
 * @param {object} [faults]
 * @param {(index: number, slice: object, file: object) => (object | null | undefined)} [faults.slice] changes the
 *   answer to a slice; null: no answer ever; undefined: as it was
 * @param {'fail' | 'silent' | 'throw' | number} [faults.open] number: after so many ms
 * @param {'fail' | 'silent'} [faults.close]
 * @param {number} [faults.delay] ms before a slice
 * @param {'array' | 'bytes' | 'buffer'} [faults.kind]
 */
export function fakeOffice(bytes, faults = {}) {
  const log = { opened: 0, closed: 0, asked: [], slices: [], open: 0 };
  const later = (delay, body) => (delay ? setTimeout(body, delay) : queueMicrotask(body));
  const office = {
    FileType: { Compressed: 'compressed' },
    context: {
      document: {
        url: faults.url ?? '/Users/one/Book.xlsx',
        getFileAsync(type, { sliceSize }, done) {
          if (type !== 'compressed') throw new Error('not that type');
          if (faults.open === 'throw') throw new Error('no such call');
          if (faults.open === 'silent') return;
          later(typeof faults.open === 'number' ? faults.open : 0, () => {
            if (faults.open === 'fail') return done(failed('Busy', 5001));
            if (log.open === 2) return done(failed('TooManyFiles', 5000));
            log.opened += 1;
            log.open += 1;
            let isOpen = true;
            const file = {
              size: bytes.length, sliceCount: Math.ceil(bytes.length / sliceSize),
              getSliceAsync(index, answer) {
                log.asked.push(index);
                later(faults.delay, () => {
                  if (!isOpen) return answer(failed('Closed', 5002));
                  const part = bytes.subarray(index * sliceSize, (index + 1) * sliceSize);
                  const data = { array: () => Array.from(part), bytes: () => part, buffer: () => part.slice().buffer }[faults.kind ?? 'array']();
                  const slice = { index, size: part.length, data };
                  log.slices.push(slice);
                  const changed = faults.slice?.(index, slice, file);
                  if (changed !== null) answer(changed ?? ok(slice));
                });
              },
              closeAsync(answer) {
                if (faults.close === 'silent') return;
                if (faults.close === 'fail') return answer(failed('Close', 5003));
                if (isOpen) { log.closed += 1; log.open -= 1; }
                isOpen = false;
                answer(ok());
              },
            };
            return done(ok(file));
          });
        },
      },
    },
  };
  return { office, log };
}

export { ok, failed };

/** Bytes that never repeat a slice. */
export function noise(length, seed = 1) {
  const words = new Uint32Array(Math.ceil(length / 4));
  let state = seed;
  for (let at = 0; at < words.length; at += 1) {
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    words[at] = state ^ (at >>> 3);
  }
  return new Uint8Array(words.buffer, 0, length);
}
