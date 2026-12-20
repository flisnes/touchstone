import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { gzipSync } from 'node:zlib';
import { encodeReadings, hasAllFields, hourlyDates, hourlyFile, hourlyOf, loadHourly, loadReadings, readingTokens, versionKey } from './hourly.mjs';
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

test('a file has the lowest price and the quantity next to the median, and the data times', () => {
  const day = hourlyOf('2026-12-04', 'eu', [
    { ...entry('20261204T0052Z', 'a', { 2589: [10, 12, 400], 100: [500, 500, 1] }), time: 1000 },
    entry('20261204T0152Z', 'b', { 2589: [11, 13, 380] }),
  ]);
  assert.deepEqual(day.fields, ['median', 'low', 'qty']);
  assert.deepEqual(day.times, [1000, null]);
  assert.deepEqual(day.low, { 114: { 2589: '10,11', 100: '500' } });
  assert.deepEqual(day.qty, { 114: { 2589: '400,380', 100: '1' } });
  assert.equal(hasAllFields(day), true);
  assert.equal(hasAllFields({ field: 'median', stamps: [], houses: {} }), false);
});

test('scans added to a file give the file of all the scans', () => {
  const scans = [
    { ...entry('20261204T0052Z', 'a', { 2589: [10, 12, 400], 100: [500, 500, 1] }), time: 1000 },
    { ...entry('20261204T0152Z', 'b', { 2589: [11, 13, 380] }, { 2589: [9, 9, 5] }), time: 4600 },
    { ...entry('20261204T0252Z', 'c', { 7909: [900, 950, 2], 100: [480, 500, 2] }), time: 8200 },
  ];
  const whole = hourlyOf('2026-12-04', 'eu', scans);
  let grown = null;
  for (const scan of scans) grown = hourlyOf('2026-12-04', 'eu', [scan], grown);
  assert.deepEqual(grown, whole);
  assert.deepEqual(whole.houses[114], { 2589: '12,13', 100: '500,,500', 7909: ',,950' });
});

test('readings for the website, from the folder that has the day', () => {
  const a = mkdtempSync(join(tmpdir(), 'hourly-a-'));
  const b = mkdtempSync(join(tmpdir(), 'hourly-b-'));
  try {
    const write = (dir, date, entries) =>
      writeFileSync(hourlyFile(dir, date), gzipSync(JSON.stringify(hourlyOf(date, 'eu', entries))));
    write(a, '2026-12-03', [
      { ...entry('20261203T2222Z', 'a', { 2589: [10, 12, 400] }), time: 100 },
      { ...entry('20261203T2322Z', 'b', { 2589: [10, 12, 410], 100: [500, 500, 1] }), time: 200 },
    ]);
    // Written before the lowest price and the quantity were added.
    writeFileSync(hourlyFile(a, '2026-12-02'), gzipSync(JSON.stringify({
      date: '2026-12-02', region: 'eu', field: 'median', stamps: ['20261202T2252Z'], versions: ['x'], houses: { 114: { 2589: '11' } },
    })));
    // The day that is not complete: its first scan repeats the last of 3 Dec.
    write(b, '2026-12-04', [
      { ...entry('20261204T0022Z', 'b', { 2589: [10, 12, 410], 100: [500, 500, 1] }), time: 200 },
      { ...entry('20261204T0122Z', 'c', { 2589: [9, 12, 300] }), time: 300 },
    ]);
    write(b, '2026-12-03', [entry('20261203T2222Z', 'z', { 2589: [1, 1, 1] })]);
    const { days, houses } = loadReadings([a, b], ['2026-12-02', '2026-12-03', '2026-12-04']);
    assert.deepEqual(days, [
      { date: '2026-12-02', times: [stampSeconds('20261202T2252Z')] },
      { date: '2026-12-03', times: [100, 200] },
      { date: '2026-12-04', times: [300] },
    ]);
    const linen = houses.get(114).get(2589);
    assert.deepEqual(readingTokens(linen.median, days), ['11', '12', '12', '12']);
    assert.deepEqual(readingTokens(linen.low, days), ['', '10', '10', '9']);
    assert.deepEqual(readingTokens(linen.qty, days), ['', '400', '410', '300']);
    assert.deepEqual(readingTokens(houses.get(114).get(100).median, days), ['', '', '500', '']);
  } finally {
    rmSync(a, { recursive: true, force: true });
    rmSync(b, { recursive: true, force: true });
  }
});

test('the text of a reading over all scans', () => {
  assert.equal(encodeReadings(['', '', '12', '12', '12', '13', '', '', '13', '13']), ',,12,,,13,-,,13');
  assert.equal(encodeReadings(['5', '5', '5']), '5');
  assert.equal(encodeReadings(['', '', '']), '');
  assert.equal(encodeReadings(['5', '']), '5,-');
});
