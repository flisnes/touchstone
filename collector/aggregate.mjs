// Combines the scans (lib/scan.mjs) of each completed UTC day into
// <data>/daily/<region>/<YYYY-MM-DD>.json.gz with, per house and item,
// [minUnit, medianOfMedians, meanQuantity, samples, medianOfMins, sold, salePrice].
// The file also has the number of scans and lastScan, the time of the day's
// last scan in seconds since the epoch, from which the addon tells the age of
// its prices.
// Each scan is first reduced to [minUnit, medianUnit, quantity] per item
// (lib/stats.mjs). medianOfMins is the typical lowest listing, comparable
// with the lowest buyout of a live scan. sold is the estimated number of
// units sold that day and salePrice the unit price at which half of them
// sold (lib/sales.mjs), from comparing each scan with the one before it,
// starting with the last scan of the day before. sold is null for a house
// with no such pair, and an item sold out before the day's first scan has
// null prices. A scan whose houses all have the
// same Last-Modified times as an earlier scan of the day repeats the same API
// data (for example a manual run shortly after a scheduled one) and is
// skipped. Days that already have a file are
// skipped unless --force is given. Today is skipped as incomplete, unless
// --include-today is given (development builds, tools/dev-sync.ps1).
// Daily files older than the retention window are deleted.
//
// For the last --hourly-days days (default HOURLY_DAYS) it also writes
// <data>/hourly/<region>/<YYYY-MM-DD>.json.gz with one price per scan
// (lib/hourly.mjs), from which the data packs get their hourly prices and the
// website its readings. A day of those that has its daily file but no hourly
// one, or one written before the lowest price and the quantity were added,
// gets the hourly file only. Hourly files of older days are deleted.
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { basename, join } from 'node:path';
import { parseArgs } from 'node:util';
import { gunzipSync, gzipSync } from 'node:zlib';
import { HOURLY_DAYS, hasAllFields, hourlyFile, hourlyOf, readHourly } from './lib/hourly.mjs';
import { addDays, oldestKeptDay, utcToday } from './lib/retention.mjs';
import { addSales, compareHouse, houseState, weightedMedian } from './lib/sales.mjs';
import { FORMAT } from './lib/scan.mjs';
import { dataTime, dataVersion, reduceScan, stampSeconds } from './lib/snapshots.mjs';
import { median } from './lib/stats.mjs';

const { values: args } = parseArgs({
  options: {
    region: { type: 'string', default: 'eu' },
    scans: { type: 'string', default: 'scans' },
    data: { type: 'string', default: 'data' },
    force: { type: 'boolean', default: false },
    'include-today': { type: 'boolean', default: false },
    'hourly-days': { type: 'string', default: String(HOURLY_DAYS) },
  },
});

const today = utcToday();
const oldest = oldestKeptDay();
const outDir = join(args.data, 'daily', args.region);
const hourlyDays = Number(args['hourly-days']);
if (!(hourlyDays >= 0)) throw new Error(`--hourly-days ${args['hourly-days']}: not a number of days`);
const hourlyDir = join(args.data, 'hourly', args.region);
const hourlyOldest = addDays(today, -hourlyDays);
const wantsHourly = (day) => hourlyDays > 0 && day >= hourlyOldest;
const scanName = new RegExp(String.raw`^scan-${args.region}-((\d{4})(\d{2})(\d{2})T\d{4}Z)\.json\.gz$`);
const files = existsSync(args.scans) ? readdirSync(args.scans, { recursive: true }) : [];

// Every scan up to the last complete day, oldest first: a day's sales start
// from the last scan of the day before.
const scans = [];
for (const f of files) {
  const match = scanName.exec(basename(f));
  if (!match) continue;
  const day = `${match[2]}-${match[3]}-${match[4]}`;
  if (day > today || (day === today && !args['include-today'])) continue;
  scans.push({ day, stamp: match[1], name: basename(f), path: join(args.scans, f) });
}
scans.sort((a, b) => a.name.localeCompare(b.name));
const needsDaily = (day) => args.force || !existsSync(join(outDir, `${day}.json.gz`));
const complete = new Map();
const hasHourly = (day) => {
  const file = hourlyFile(hourlyDir, day);
  if (!complete.has(day)) complete.set(day, existsSync(file) && hasAllFields(readHourly(file)));
  return complete.get(day);
};
const needsHourly = (day) => wantsHourly(day) && (args.force || !hasHourly(day));
const days = [...new Set(scans.map((s) => s.day))].filter((day) =>
  day >= oldest && (needsDaily(day) || needsHourly(day)));

mkdirSync(outDir, { recursive: true });
mkdirSync(hourlyDir, { recursive: true });

// One day at a time: a backfill covers about 700 scans, too many to hold reduced in memory.
for (const day of days) {
  const first = scans.findIndex((s) => s.day === day);
  const lead = scans[first - 1]?.day === previousDay(day) ? scans[first - 1] : null;
  const snaps = [];
  const entries = [];
  let lastStamp;
  const seen = new Set();
  // House id -> its latest state, and -> Map itemId -> { sold, sales }.
  const states = new Map();
  const sales = new Map();
  for (const entry of [lead, ...scans.filter((s) => s.day === day)]) {
    if (!entry) continue;
    const scan = JSON.parse(gunzipSync(readFileSync(entry.path)));
    if (scan.format !== FORMAT) throw new Error(`${entry.path}: unsupported scan format ${scan.format}`);
    // The lead scan only starts the sales count, so it is not compared.
    const key = entry === lead ? null : dataVersion(scan);
    if (key && seen.has(key)) {
      console.log(`${entry.name}: same API data as an earlier scan, skipped`);
      continue;
    }
    if (key) seen.add(key);
    for (const [houseId, house] of Object.entries(scan.houses)) {
      const state = houseState(house);
      const before = states.get(houseId);
      const comparison = before && compareHouse(before, state);
      if (comparison) {
        if (!sales.has(houseId)) sales.set(houseId, new Map());
        addSales(sales.get(houseId), comparison);
      }
      states.set(houseId, state);
    }
    if (entry !== lead) {
      const snap = reduceScan(scan);
      snaps.push(snap);
      entries.push({ stamp: entry.stamp, version: key, time: dataTime(scan), houses: snap.houses });
      lastStamp = entry.stamp;
    }
  }
  if (snaps.length === 0) continue;
  if (needsDaily(day)) {
    const file = join(outDir, `${day}.json.gz`);
    writeFileSync(file, gzipSync(JSON.stringify(aggregateDay(day, snaps, sales, stampSeconds(lastStamp)))));
    console.log(`${day}: ${snaps.length} scans${lead ? ` after ${lead.name}` : ''} -> ${file}`);
  }
  if (needsHourly(day)) {
    const file = hourlyFile(hourlyDir, day);
    writeFileSync(file, gzipSync(JSON.stringify(hourlyOf(day, args.region, entries))));
    console.log(`${day}: ${entries.length} scans -> ${file}`);
    complete.set(day, true);
  }
}

for (const f of readdirSync(outDir)) {
  if (f.endsWith('.json.gz') && f.slice(0, 10) < oldest) {
    rmSync(join(outDir, f));
    console.log(`${f.slice(0, 10)}: older than the retention window, deleted`);
  }
}
for (const f of readdirSync(hourlyDir)) {
  if (f.endsWith('.json.gz') && !wantsHourly(f.slice(0, 10))) {
    rmSync(join(hourlyDir, f));
    console.log(`${f.slice(0, 10)}: hourly prices older than ${hourlyDays} days, deleted`);
  }
}

function aggregateDay(day, snaps, sales, lastScan) {
  const collected = {};
  for (const snap of snaps) {
    for (const [houseId, house] of Object.entries(snap.houses)) {
      const dst = (collected[houseId] ??= { name: house.name, items: {} });
      for (const [itemId, entry] of Object.entries(house.items)) {
        (dst.items[itemId] ??= []).push(entry);
      }
    }
  }

  const houses = {};
  for (const [houseId, house] of Object.entries(collected)) {
    const sold = sales.get(houseId);
    const items = {};
    for (const [itemId, entries] of Object.entries(house.items)) {
      const mins = entries.map((e) => e[0]);
      const qty = entries.reduce((sum, e) => sum + e[2], 0) / entries.length;
      const s = sold?.get(Number(itemId));
      items[itemId] = [Math.min(...mins), median(entries.map((e) => e[1])), Math.round(qty), entries.length, median(mins),
        sold ? s?.sold ?? 0 : null, s ? weightedMedian(s.sales) : null];
    }
    for (const [itemId, s] of sold ?? []) {
      items[itemId] ??= [null, null, 0, 0, null, s.sold, weightedMedian(s.sales)];
    }
    houses[houseId] = { name: house.name, items };
  }
  return { date: day, region: args.region, scans: snaps.length, lastScan, houses };
}

function previousDay(day) {
  const d = new Date(`${day}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() - 1);
  return d.toISOString().slice(0, 10);
}
