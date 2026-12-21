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
// sold (lib/sales.mjs), from comparing each scan with the one before it.
// The scans of the day before are read first, as far as they are there, after
// the last scan of the day before that: they tell when the auctions that are
// still running were posted, which the sales estimate and the outcomes below
// need. sold is null for a house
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
//
// For a day of the last SELL_DAYS days that it reads anyway, it writes
// <data>/sell/<region>/<YYYY-MM-DD>.json.gz as well: how the auctions that
// ended that day did against the chance to sell they were given when posted
// (lib/sell.mjs), from which build-lua.mjs fits that chance per item. A day
// read without the scans of the day before gets none: only the auctions that
// were posted and ended on the same day would be in it, which are the ones
// that sold fast. Older ones are deleted.
//
// A day that has its daily file and a single scan among the scans is left as
// it is, also with --force: that scan is there for the days after it.
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { basename, join } from 'node:path';
import { parseArgs } from 'node:util';
import { gunzipSync, gzipSync } from 'node:zlib';
import { HOURLY_DAYS, hasAllFields, hourlyFile, hourlyOf, readHourly } from './lib/hourly.mjs';
import { addDays, oldestKeptDay, utcToday } from './lib/retention.mjs';
import { addSales, compareHouse, houseState, weightedMedian } from './lib/sales.mjs';
import { SELL_DAYS, SellDay, SellTracker, sellContext, sellFile } from './lib/sell.mjs';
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
const sellDir = join(args.data, 'sell', args.region);
const sellOldest = addDays(today, -SELL_DAYS);
// New auctions are scored from the day before: a day's outcomes are those of
// auctions posted up to 24 hours earlier, and without the unsold ones among
// them the day would look better than it was.
const scoredFrom = addDays(sellOldest, -1);
const scanName = new RegExp(String.raw`^scan-${args.region}-((\d{4})(\d{2})(\d{2})T\d{4}Z)\.json\.gz$`);
const files = existsSync(args.scans) ? readdirSync(args.scans, { recursive: true }) : [];

// Every scan up to the last complete day, oldest first.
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
// A day that has its file and a single scan here is not built again from that
// scan: download-scans.sh fetched it to lead in the days after it.
const scanCount = new Map();
for (const s of scans) scanCount.set(s.day, (scanCount.get(s.day) ?? 0) + 1);
const leadOnly = (day) => scanCount.get(day) === 1 && existsSync(join(outDir, `${day}.json.gz`));
const days = [...scanCount.keys()].filter((day) =>
  day >= oldest && !leadOnly(day) && (needsDaily(day) || needsHourly(day)));

mkdirSync(outDir, { recursive: true });
mkdirSync(hourlyDir, { recursive: true });
mkdirSync(sellDir, { recursive: true });

// House id -> its latest state, with what compareHouse noted on its auctions,
// and the auctions whose chance to sell was scored and that are still
// running. Both are kept from one day to the next; `followed` is the day
// whose scans they have seen to the end.
const states = new Map();
const tracker = new SellTracker();
let followed = null;
// What was known of each item on the morning of a day, for scoring the day's new auctions.
const contexts = new Map();
const contextOf = (day) => {
  if (!contexts.has(day)) {
    contexts.clear();
    contexts.set(day, sellContext(outDir, day));
  }
  return contexts.get(day);
};

// The scans to read before a day that follows no day read in this run: those
// of the day before, and ahead of them the last scan of the day before that,
// without which the auctions of the first of them all look old.
function leadScans(dayBefore) {
  const lead = scans.filter((s) => s.day === dayBefore);
  const earlier = scans.findLast((s) => s.day === previousDay(dayBefore));
  return lead.length > 0 && earlier ? [earlier, ...lead] : lead;
}

// One day at a time: a backfill covers about 700 scans, too many to hold reduced in memory.
for (const day of days) {
  const dayBefore = previousDay(day);
  if (followed !== dayBefore) {
    states.clear();
    tracker.clear();
  }
  const lead = followed === dayBefore ? [] : leadScans(dayBefore);
  // A single scan of the day before does not tell what was posted during it.
  const knowsBirths = followed === dayBefore || scanCount.get(dayBefore) > 1;
  const snaps = [];
  const entries = [];
  let lastStamp;
  const seen = new Set();
  // House id -> Map itemId -> { sold, sales }.
  const sales = new Map();
  const sellDay = day >= sellOldest && knowsBirths ? new SellDay() : null;
  for (const entry of [...lead, ...scans.filter((s) => s.day === day)]) {
    const isLead = entry.day !== day;
    const scan = JSON.parse(gunzipSync(readFileSync(entry.path)));
    if (scan.format !== FORMAT) throw new Error(`${entry.path}: unsupported scan format ${scan.format}`);
    // The lead scans only tell what was posted when and start the sales count.
    const key = isLead ? null : dataVersion(scan);
    if (key && seen.has(key)) {
      console.log(`${entry.name}: same API data as an earlier scan, skipped`);
      continue;
    }
    if (key) seen.add(key);
    // The scan from before the day before only tells what was there already.
    const context = entry.day >= scoredFrom && entry.day >= dayBefore ? contextOf(entry.day) : null;
    for (const [houseId, house] of Object.entries(scan.houses)) {
      const id = Number(houseId);
      const state = houseState(house);
      const before = states.get(houseId);
      if (!before) {
        states.set(houseId, state);
        continue;
      }
      const comparison = compareHouse(before, state,
        (auctionId, _, outcome) => tracker.ended(id, auctionId, outcome, state.time, isLead ? null : sellDay));
      // A house whose data did not change keeps its state, with its notes.
      if (!comparison) {
        if (before.time == null) states.set(houseId, state);
        continue;
      }
      if (!isLead) {
        if (!sales.has(houseId)) sales.set(houseId, new Map());
        addSales(sales.get(houseId), comparison);
      }
      if (context) tracker.born(id, state, context);
      states.set(houseId, state);
    }
    if (!isLead) {
      const snap = reduceScan(scan);
      snaps.push(snap);
      entries.push({ stamp: entry.stamp, version: key, time: dataTime(scan), houses: snap.houses });
      lastStamp = entry.stamp;
    }
  }
  followed = snaps.length > 0 ? day : null;
  if (snaps.length === 0) continue;
  if (needsDaily(day)) {
    const file = join(outDir, `${day}.json.gz`);
    writeFileSync(file, gzipSync(JSON.stringify(aggregateDay(day, snaps, sales, stampSeconds(lastStamp)))));
    console.log(`${day}: ${snaps.length} scans${lead.length > 0 ? ` after ${lead.length} of the day before` : ''} -> ${file}`);
  }
  if (sellDay && (args.force || !existsSync(sellFile(sellDir, day)))) {
    const file = sellFile(sellDir, day);
    writeFileSync(file, gzipSync(JSON.stringify(sellDay.toJSON(day, args.region))));
    console.log(`${day}: outcomes of ${sellDay.houses.size} houses -> ${file}`);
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
for (const f of readdirSync(sellDir)) {
  if (f.endsWith('.json.gz') && f.slice(0, 10) < sellOldest) {
    rmSync(join(sellDir, f));
    console.log(`${f.slice(0, 10)}: outcomes older than ${SELL_DAYS} days, deleted`);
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
