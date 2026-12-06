import assert from 'node:assert/strict';
import { test } from 'node:test';
import { encodeHouse } from './scan.mjs';
import { dataVersion, reduceScan, stampSeconds } from './snapshots.mjs';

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
