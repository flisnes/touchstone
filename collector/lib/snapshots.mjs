// Per-scan summaries ("snapshots"), for development builds that carry one
// value per scan next to the daily series (reduce-scans.mjs, build-lua.mjs
// --scan-days, tools/dev-sync.ps1).
//
// <dir>/<stamp>.json.gz has the shape of a daily aggregate, so lib/window.mjs
// loads either: { ts, region, version, houses: { houseId: { name, items: {
// itemId: [minUnit, medianUnit, quantity] } } } }. <stamp> is the scan's time
// as in its file name, for example 20261129T1417Z.
//
// <dir>/index.json maps each stamp to its version (dataVersion), by which a
// scan that repeats the API data of an earlier one is left out of the series.
import { existsSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { decodeHouse } from './scan.mjs';
import { summarizeAuctions } from './stats.mjs';
import { loadWindow } from './window.mjs';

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

// 20261129T1417Z for a Date.
export function stampAt(date) {
  return `${date.toISOString().slice(0, 16).replace(/[-:]/g, '')}Z`;
}

// Seconds since the epoch for a stamp.
export function stampSeconds(stamp) {
  const [, y, mo, d, h, mi] = /^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})Z$/.exec(stamp);
  return Date.UTC(y, mo - 1, d, h, mi) / 1000;
}

export function snapshotFile(dir, stamp) {
  return join(dir, `${stamp}.json.gz`);
}

export function readIndex(dir) {
  const file = join(dir, 'index.json');
  return existsSync(file) ? JSON.parse(readFileSync(file, 'utf8')) : {};
}

export function writeIndex(dir, index) {
  const file = join(dir, 'index.json');
  writeFileSync(`${file}.tmp`, JSON.stringify(index, null, 1));
  renameSync(`${file}.tmp`, file);
}

// The stamps from `since` on, oldest first, without scans that repeat the
// data of an earlier one.
export function selectStamps(index, since) {
  const seen = new Set();
  return Object.keys(index).sort().filter((stamp) => {
    if (stamp < since) return false;
    const version = index[stamp];
    if (version && seen.has(version)) return false;
    if (version) seen.add(version);
    return true;
  });
}

// Returns { stamps, houses }: houses as from loadWindow, with one value per
// stamp instead of per day.
export function loadScanSeries(dir, since) {
  const index = readIndex(dir);
  const stamps = selectStamps(index, since).filter((stamp) => existsSync(snapshotFile(dir, stamp)));
  return { stamps, houses: loadWindow(dir, stamps).houses };
}
