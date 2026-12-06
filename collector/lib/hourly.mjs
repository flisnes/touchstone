// One price per scan ("hourly prices") for the last days, next to the daily
// aggregates: <data>/hourly/<region>/<YYYY-MM-DD>.json.gz, written by
// aggregate.mjs for each day it reads the scans of and loaded by
// build-lua.mjs for the data packs.
//
// A file is { date, region, field, stamps, versions, houses }:
// - stamps: the day's scans, as in their file names ("20261204T0052Z"),
//   oldest first, without scans that repeat the API data of an earlier scan
//   of the day.
// - versions: per stamp, a short hash of the scan's data version
//   (dataVersion in lib/snapshots.mjs), or null. A day whose first scan has
//   the version of the last scan of the day before repeats that scan.
// - field: what a value is. "median" is the median unit price of the scan.
// - houses: { houseId: { itemId: "v,v,,v" } }, one value per stamp, empty for
//   a scan without the item. Empty values at the end are left out, and so are
//   items without any value.
import { createHash } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { gunzipSync } from 'node:zlib';
import { addDays, utcToday } from './retention.mjs';
import { stampSeconds } from './snapshots.mjs';

// Days with hourly prices in a data pack. A day of one region is about 1 MB
// in the pack's zip and 8 MB in the game's memory.
export const HOURLY_DAYS = 7;
export const HOURLY_FIELD = 'median';

export function hourlyFile(dir, date) {
  return join(dir, `${date}.json.gz`);
}

// The `count` complete days before today, oldest first. With includeToday
// the incomplete current day is appended (development builds).
export function hourlyDates(count, now = new Date(), { includeToday = false } = {}) {
  const today = utcToday(now);
  const dates = Array.from({ length: Math.max(count, 0) }, (_, i) => addDays(today, i - count));
  if (includeToday && count > 0) dates.push(today);
  return dates;
}

export function versionKey(version) {
  return version ? createHash('sha1').update(version).digest('hex').slice(0, 12) : null;
}

// entries: the day's scans, oldest first, as { stamp, version, houses }, with
// houses as from reduceScan: { houseId: { items: { itemId: [min, median, quantity] } } }.
export function hourlyOf(date, region, entries) {
  const collected = {};
  entries.forEach((entry, i) => {
    for (const [houseId, house] of Object.entries(entry.houses)) {
      const items = (collected[houseId] ??= {});
      for (const [itemId, row] of Object.entries(house.items)) {
        if (row[1] == null) continue;
        (items[itemId] ??= new Array(entries.length).fill(''))[i] = row[1];
      }
    }
  });
  const houses = {};
  for (const [houseId, items] of Object.entries(collected)) {
    const out = {};
    for (const [itemId, values] of Object.entries(items)) out[itemId] = trimEnd(values.join(','));
    if (Object.keys(out).length > 0) houses[houseId] = out;
  }
  return {
    date, region, field: HOURLY_FIELD,
    stamps: entries.map((e) => e.stamp),
    versions: entries.map((e) => versionKey(e.version)),
    houses,
  };
}

// Loads the hourly files of the dates that have one. Returns { days, houses }:
// days is [{ date, times }] with the scans' times in seconds since the epoch,
// and houses maps a house id to a Map of item id to an array with, per entry
// of days, the item's values of that day ("v,v,,v") or undefined.
export function loadHourly(dir, dates) {
  const days = [];
  const houses = new Map();
  let lastVersion = null;
  for (const date of dates) {
    const file = hourlyFile(dir, date);
    if (!existsSync(file)) continue;
    const day = JSON.parse(gunzipSync(readFileSync(file)));
    if (day.field !== HOURLY_FIELD) throw new Error(`${file}: field ${day.field}, expected ${HOURLY_FIELD}`);
    const versions = day.versions ?? [];
    // The first scan repeats the last one of the day before.
    const skip = versions[0] != null && versions[0] === lastVersion ? 1 : 0;
    lastVersion = versions.at(-1) ?? null;
    const stamps = day.stamps.slice(skip);
    if (stamps.length === 0) continue;
    const d = days.length;
    days.push({ date, times: stamps.map(stampSeconds) });
    for (const [houseId, items] of Object.entries(day.houses)) {
      let house = houses.get(Number(houseId));
      if (!house) houses.set(Number(houseId), (house = new Map()));
      for (const [itemId, raw] of Object.entries(items)) {
        const values = skip ? trimEnd(raw.split(',').slice(skip).join(',')) : raw;
        if (values === '') continue;
        let parts = house.get(Number(itemId));
        if (!parts) house.set(Number(itemId), (parts = []));
        parts[d] = values;
      }
    }
  }
  return { days, houses };
}

function trimEnd(values) {
  return values.replace(/,+$/, '');
}
