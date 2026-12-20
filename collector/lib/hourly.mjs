// One reading per scan ("hourly prices") for the last days, next to the daily
// aggregates: <data>/hourly/<region>/<YYYY-MM-DD>.json.gz, written by
// aggregate.mjs for each completed day it reads the scans of, and loaded by
// build-lua.mjs for the data packs and by build-site.mjs for the website. The
// days that are not complete yet have a file of the same format that grows
// with each scan (hourly-live.mjs), for the website only.
//
// A file is { date, region, field, fields, stamps, versions, times, houses,
// low, qty }:
// - stamps: the day's scans, as in their file names ("20261204T0052Z"),
//   oldest first, without scans that repeat the API data of an earlier scan
//   of the day.
// - versions: per stamp, a short hash of the scan's data version
//   (dataVersion in lib/snapshots.mjs), or null. A day whose first scan has
//   the version of the last scan of the day before repeats that scan.
// - times: per stamp, when the API made the scan's data (dataTime in
//   lib/snapshots.mjs), in seconds since the epoch, or null. A scan is
//   fetched up to half an hour after that.
// - houses: { houseId: { itemId: "v,v,,v" } }, the median unit price of each
//   scan: one value per stamp, empty for a scan without the item. Empty values
//   at the end are left out, and so are items without any value. field
//   ("median") names what these values are.
// - low and qty: the same for the lowest unit price and the quantity listed.
//   fields lists what a file has; files written before 2026-12-20 have the
//   median only, and aggregate.mjs writes them again.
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
// The readings of a scan, the key of each in a file, and its place in a
// reduced scan's rows ([min, median, quantity], lib/stats.mjs).
export const HOURLY_FIELDS = ['median', 'low', 'qty'];
const KEY = { median: 'houses', low: 'low', qty: 'qty' };
const ROW = { median: 1, low: 0, qty: 2 };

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

// Whether a file's content has every reading (it is not from before 2026-12-20).
export function hasAllFields(day) {
  return HOURLY_FIELDS.every((field) => day.fields?.includes(field));
}

export function readHourly(file) {
  return JSON.parse(gunzipSync(readFileSync(file)));
}

// entries: scans, oldest first, as { stamp, version, time, houses }, with
// houses as from reduceScan: { houseId: { items: { itemId: [min, median, quantity] } } }.
// With before, a file's content, the scans are added after those it has.
export function hourlyOf(date, region, entries, before = null) {
  const offset = before ? before.stamps.length : 0;
  const count = offset + entries.length;
  const day = {
    date, region, field: HOURLY_FIELD, fields: HOURLY_FIELDS,
    stamps: [...(before?.stamps ?? []), ...entries.map((e) => e.stamp)],
    versions: [...(before?.versions ?? []), ...entries.map((e) => versionKey(e.version))],
    times: [...(before ? before.stamps.map((_, i) => before.times?.[i] ?? null) : []), ...entries.map((e) => e.time ?? null)],
  };
  for (const field of HOURLY_FIELDS) {
    const collected = {};
    for (const [houseId, items] of Object.entries(before?.[KEY[field]] ?? {})) {
      const dst = (collected[houseId] = {});
      for (const [itemId, raw] of Object.entries(items)) {
        const values = raw.split(',');
        while (values.length < count) values.push('');
        dst[itemId] = values;
      }
    }
    entries.forEach((entry, i) => {
      for (const [houseId, house] of Object.entries(entry.houses)) {
        const items = (collected[houseId] ??= {});
        for (const [itemId, row] of Object.entries(house.items)) {
          if (row[1] == null) continue;
          (items[itemId] ??= new Array(count).fill(''))[offset + i] = row[ROW[field]];
        }
      }
    });
    const houses = {};
    for (const [houseId, items] of Object.entries(collected)) {
      const out = {};
      for (const [itemId, values] of Object.entries(items)) {
        const text = trimEnd(values.join(','));
        if (text !== '') out[itemId] = text;
      }
      if (Object.keys(out).length > 0) houses[houseId] = out;
    }
    day[KEY[field]] = houses;
  }
  return day;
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

// The readings of the dates, for the website. dirs: the folders to look in
// for a date's file; the first that has it wins. Returns { days, houses }:
// days as from loadHourly, with the times of the scans' data where a file has
// them, and houses maps a house id to a Map of item id to
// { median, low, qty }, each an array with, per entry of days, the item's
// values of that day ("v,v,,v") or undefined. The values are kept as text:
// a region has about 75,000 items and houses with 200 scans each.
export function loadReadings(dirs, dates) {
  const days = [];
  const houses = new Map();
  let lastVersion = null;
  for (const date of dates) {
    const file = dirs.map((dir) => hourlyFile(dir, date)).find((f) => existsSync(f));
    if (!file) continue;
    const day = readHourly(file);
    const versions = day.versions ?? [];
    const skip = versions[0] != null && versions[0] === lastVersion ? 1 : 0;
    lastVersion = versions.at(-1) ?? null;
    const stamps = day.stamps.slice(skip);
    if (stamps.length === 0) continue;
    const d = days.length;
    days.push({ date, times: stamps.map((stamp, i) => day.times?.[i + skip] ?? stampSeconds(stamp)) });
    for (const field of HOURLY_FIELDS) {
      for (const [houseId, items] of Object.entries(day[KEY[field]] ?? {})) {
        let house = houses.get(Number(houseId));
        if (!house) houses.set(Number(houseId), (house = new Map()));
        for (const [itemId, raw] of Object.entries(items)) {
          const values = skip ? trimEnd(raw.split(',').slice(skip).join(',')) : raw;
          if (values === '') continue;
          let item = house.get(Number(itemId));
          if (!item) house.set(Number(itemId), (item = { median: [], low: [], qty: [] }));
          item[field][d] = values;
        }
      }
    }
  }
  return { days, houses };
}

// One value per scan of all the days, '' for none, from the per-day values
// of one reading of one item.
export function readingTokens(parts, days) {
  const tokens = [];
  days.forEach((day, d) => {
    const values = parts[d] ? parts[d].split(',') : [];
    for (let i = 0; i < day.times.length; i++) tokens.push(values[i] ?? '');
  });
  return tokens;
}

// The website's form of one reading over all scans, "v,,,v,-,v": a value
// where it changes, nothing while it stays as it is, and "-" where the item
// leaves the listings. It starts unlisted, and what follows the last entry
// stays as it is. Most prices are the same from one hour to the next, so this
// is about a third of the size (decoded by decodeReadings in site/app.js).
export function encodeReadings(tokens) {
  let prev = '';
  const out = tokens.map((token) => {
    if (token === prev) return '';
    prev = token;
    return token === '' ? '-' : token;
  });
  return trimEnd(out.join(','));
}

function trimEnd(values) {
  return values.replace(/,+$/, '');
}
