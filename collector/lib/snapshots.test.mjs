import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { gzipSync } from 'node:zlib';
import { encodeHouse } from './scan.mjs';
import {
  dataVersion, loadScanSeries, reduceScan, selectStamps, snapshotFile, stampAt, stampSeconds, writeIndex,
} from './snapshots.mjs';

function scanOf(lastModified, unitPrice) {
  const house = (name) => encodeHouse({
    name,
    lastModified,
    items: [{ id: 7, item: { id: 100 }, buyout: 500, quantity: 1, time_left: 'LONG' }],
    commodities: [{ id: 8, item: { id: 2589 }, unit_price: unitPrice, quantity: 20, time_left: 'SHORT' }],
  });
  return { format: 1, houses: { 111: house('Alliance Auction House'), 114: house('Horde Auction House') } };
}

test('stamps', () => {
  const date = new Date(Date.UTC(2026, 10, 29, 14, 17, 31));
  assert.equal(stampAt(date), '20261129T1417Z');
  assert.equal(stampSeconds('20261129T1417Z'), Date.UTC(2026, 10, 29, 14, 17) / 1000);
});

test('version and reduction of a scan', () => {
  const scan = scanOf('Sun, 29 Nov 2026 13:20:00 GMT', 30);
  assert.equal(dataVersion(scan), '111=Sun, 29 Nov 2026 13:20:00 GMT;114=Sun, 29 Nov 2026 13:20:00 GMT');
  assert.equal(dataVersion(scanOf(undefined, 30)), null);
  assert.deepEqual(reduceScan(scan).houses[114], {
    name: 'Horde Auction House', items: { 100: [500, 500, 1], 2589: [30, 30, 20] },
  });
});

test('selection leaves out earlier scans and repeated data', () => {
  const index = {
    '20261128T2217Z': 'a',
    '20261129T0017Z': 'b',
    '20261129T0102Z': 'b',
    '20261129T0217Z': null,
    '20261129T0417Z': null,
  };
  assert.deepEqual(selectStamps(index, '20261129T0000Z'), ['20261129T0017Z', '20261129T0217Z', '20261129T0417Z']);
});

test('series with one value per scan', () => {
  const dir = mkdtempSync(join(tmpdir(), 'snapshots-'));
  try {
    const index = {};
    const write = (stamp, lastModified, unitPrice) => {
      const scan = scanOf(lastModified, unitPrice);
      index[stamp] = dataVersion(scan);
      writeFileSync(snapshotFile(dir, stamp), gzipSync(JSON.stringify({ version: index[stamp], ...reduceScan(scan) })));
    };
    write('20261129T0017Z', 'a', 30);
    write('20261129T0102Z', 'a', 30);
    write('20261129T0217Z', 'b', 34);
    // In the index without a file: left out.
    index['20261129T0417Z'] = 'c';
    writeIndex(dir, index);

    const { stamps, houses } = loadScanSeries(dir, '20261129T0000Z');
    assert.deepEqual(stamps, ['20261129T0017Z', '20261129T0217Z']);
    assert.deepEqual(houses.get(114).items.get(2589).median, [30, 34]);
    assert.deepEqual(houses.get('group:Horde Auction House').items.get(100).median, [500, 500]);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
