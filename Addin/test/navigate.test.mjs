import assert from 'node:assert/strict';
import { test } from 'node:test';
import { showPlace } from '../src/pane/navigate.js';

/** Sheets by title → visibility. Any other call falls: `showPlace` answers `busy` then. */
function fakeExcel(sheets, { failAt = 0, silentAt = 0 } = {}) {
  const log = [];
  let syncs = 0;
  const only = (fields) => new Proxy(fields, {
    get(object, key) {
      if (key === 'then' || key in object) return object[key];
      log.push(`forbidden ${String(key)}`);
      throw new Error(String(key));
    },
    set(_, key) { log.push(`written ${String(key)}`); throw new Error(String(key)); },
  });
  const excel = {
    async run(body) {
      const queue = [];
      return body(only({
        workbook: only({ worksheets: only({ getItemOrNullObject: (title) => {
          log.push(`sheet ${title}`);
          const found = Object.hasOwn(sheets, title);
          return only({
            get isNullObject() { return !found; }, get visibility() { return sheets[title]; }, load: (what) => log.push(`load ${what}`),
            activate: () => queue.push('activate'),
            getRange: (address) => only({ select: () => queue.push(`select ${address}`) }),
          });
        } }) }),
        async sync() {
          syncs += 1;
          if (syncs === silentAt) await new Promise(() => {});
          if (syncs === failAt) throw Object.assign(new Error('x'), { code: 'InvalidOperationInCellEditMode' });
          log.push(...queue.splice(0));
        },
      }));
    },
  };
  return { excel, log };
}

test('the sheet comes to the front, its title is taken as it is', async () => {
  for (const title of ['Итоги', "O'Нил", 'Sheet!A1', ' пробел ', "'в кавычках'", '50 %']) {
    const { excel, log } = fakeExcel({ [title]: 'Visible' });
    assert.equal(await showPlace({ sheet: title, address: 'B7' }, { excel }), 'done');
    assert.deepEqual(log, [`sheet ${title}`, 'load visibility', 'activate', 'select B7']);
  }
});

test('a sheet that is hidden stays so, a sheet that is gone is not looked for elsewhere', async () => {
  for (const [sheets, outcome] of [[{ Лист: 'Hidden' }, 'hidden'], [{ Лист: 'VeryHidden' }, 'hidden'], [{}, 'gone'], [{ Другой: 'Visible' }, 'gone']]) {
    const { excel, log } = fakeExcel(sheets);
    assert.equal(await showPlace({ sheet: 'Лист', address: 'B7' }, { excel }), outcome);
    assert.deepEqual(log, ['sheet Лист', 'load visibility']);
  }
});

test('addresses: whole rows and columns, the first of several areas, and what is no address', async () => {
  const cases = [['5:9', '5:9'], ['$C:$D', '$C:$D'], ['C2:D9', 'C2:D9'], ['A1,C3:D4', 'A1'], ['Лист!A1', null], ['=1', null], ['', null], ['Имя', null]];
  for (const [address, selected] of cases) {
    const { excel, log } = fakeExcel({ Лист: 'Visible' });
    assert.equal(await showPlace({ sheet: 'Лист', address }, { excel }), 'done');
    assert.deepEqual(log.slice(2), selected === null ? ['activate'] : ['activate', `select ${selected}`], address);
  }
});

test('Excel is busy, silent or absent: an answer, not an error', async () => {
  const place = { sheet: 'Лист', address: 'A1' };
  for (const fault of [{ failAt: 1 }, { failAt: 2 }, { silentAt: 1 }, { silentAt: 2 }]) {
    const { excel, log } = fakeExcel({ Лист: 'Visible' }, fault);
    assert.equal(await showPlace(place, { excel, waitMs: 30 }), 'busy');
    assert.ok(!log.includes('activate'));
  }
  assert.equal(await showPlace(place, { excel: undefined, waitMs: 30 }), 'busy');
});
