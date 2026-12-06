import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { gzipSync } from 'node:zlib';
import { hourlyDates, hourlyFile, hourlyOf, loadHourly, versionKey } from './hourly.mjs';
import { stampSeconds } from './snapshots.mjs';

// A reduced scan: { houseId: { items: { itemId: [min, median, quantity] } } }.
const entry = (stamp, version, items114, items111 = {}) => ({
  stamp, version,
  houses: { 114: { name: 'Horde Auction House', items: items114 }, 111: { name: 'Alliance Auction House', items: items111 } },
});

test('the days with hourly prices', () => {
  const now = new Date(Date.UTC(2026, 11, 5, 14));
  assert.deepEqual(hourlyDates(3, now), ['2026-12-02', '2026-12-03', '2026-12-04']);
  assert.deepEqual(hourlyDates(2, now, { includeToday: true }), ['2026-12-03', '2026-12-04', '2026-12-05']);
  assert.deepEqual(hourlyDates(0, now, { includeToday: true }), []);
});

test('a day of scans', () => {
  const day = hourlyOf('2026-12-04', 'eu', [
    entry('20261204T0052Z', 'a', { 2589: [10, 12, 400], 100: [500, 500, 1] }),
    entry('20261204T0152Z', 'b', { 2589: [11, 13, 380] }, { 2589: [9, 9, 5] }),
    entry('20261204T0252Z', null, { 2589: [11, 12.5, 300], 7909: [900, 950, 2] }),
  ]);
  assert.deepEqual(day.stamps, ['20261204T0052Z', '20261204T0152Z', '20261204T0252Z']);
  assert.deepEqual(day.versions, [versionKey('a'), versionKey('b'), null]);
  assert.equal(day.field, 'median');
  // One value per scan; nothing after the last value.
  assert.deepEqual(day.houses, {
    114: { 2589: '12,13,12.5', 100: '500', 7909: ',,950' },
    111: { 2589: ',9' },
  });
});

test('days are loaded in order, without files that are missing and scans that repeat', () => {
  const dir = mkdtempSync(join(tmpdir(), 'hourly-'));
  try {
    const write = (date, entries) =>
      writeFileSync(hourlyFile(dir, date), gzipSync(JSON.stringify(hourlyOf(date, 'eu', entries))));
    write('2026-12-02', [
      entry('20261202T2052Z', 'a', { 2589: [10, 12, 400] }),
      entry('20261202T2252Z', 'b', { 2589: [10, 13, 400], 100: [500, 500, 1] }),
    ]);
    // 3 Dec has no file. The first scan of 4 Dec has the data of the last of 2 Dec.
    write('2026-12-04', [
      entry('20261204T0052Z', 'b', { 2589: [10, 13, 400], 100: [500, 500, 1] }),
      entry('20261204T0152Z', 'c', { 2589: [10, 14, 400] }),
      entry('20261204T0252Z', 'd', { 2589: [10, 15, 400], 7909: [900, 950, 2] }),
    ]);
    const { days, houses } = loadHourly(dir, ['2026-12-02', '2026-12-03', '2026-12-04']);
    assert.deepEqual(days, [
      { date: '2026-12-02', times: [stampSeconds('20261202T2052Z'), stampSeconds('20261202T2252Z')] },
      { date: '2026-12-04', times: [stampSeconds('20261204T0152Z'), stampSeconds('20261204T0252Z')] },
    ]);
    const horde = houses.get(114);
    assert.deepEqual(horde.get(2589), ['12,13', '14,15']);
    // Listed only in the scan that was left out.
    assert.deepEqual(horde.get(100), [',500']);
    assert.deepEqual(Array.from(horde.get(7909)), [undefined, ',950']);
    assert.equal(houses.has(111), false);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
