// What one scan reduces to: per house and item, [minUnit, medianUnit,
// quantity] (lib/stats.mjs), from which aggregate.mjs builds the daily
// aggregates and the hourly prices (lib/hourly.mjs).
import { decodeHouse } from './scan.mjs';
import { summarizeAuctions } from './stats.mjs';

// The houses' Last-Modified times, or null if any house lacks one. Two scans
// with the same version hold the same API data.
export function dataVersion(scan) {
  const entries = Object.entries(scan.houses).sort(([a], [b]) => a - b);
  if (entries.length === 0 || entries.some(([, h]) => !h.lastModified)) return null;
  return entries.map(([id, h]) => `${id}=${h.lastModified}`).join(';');
}

// { houses: { houseId: { name, items: { itemId: [minUnit, medianUnit, quantity] } } } }
export function reduceScan(scan) {
  const houses = {};
  for (const [houseId, house] of Object.entries(scan.houses)) {
    houses[houseId] = { name: house.name, items: summarizeAuctions(decodeHouse(house)) };
  }
  return { houses };
}

// Seconds since the epoch for a scan's stamp, the time in its file name:
// 20261129T1417Z.
export function stampSeconds(stamp) {
  const [, y, mo, d, h, mi] = /^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})Z$/.exec(stamp);
  return Date.UTC(y, mo - 1, d, h, mi) / 1000;
}
