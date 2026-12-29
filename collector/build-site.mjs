// Builds the GitHub Pages site: copies site/ and writes JSON data for every
// region with daily aggregates in the retention window (lib/window.mjs).
//
// <out>/data/regions.json            regions, icon URL base, retention days, bucket
//                                    count, repository (owner/name) for links,
//                                    whether tooltips and crafting.json exist
// <out>/data/tooltips/<n>.json       { itemId: lines } for item ids with id % BUCKETS == n,
//                                    lines as in lib/tooltip.mjs; wowhead: the ids among them
//                                    whose lines are Wowhead's in place of Classic Era's
// <out>/data/crafting.json           the professions and their recipes (craftingJson in
//                                    lib/crafting.mjs)
// <out>/data/<region>/meta.json      window days, scans per day and whether each day has sales
//                                    estimates (lib/market.mjs), houses (with their ruleset,
//                                    lib/houses.mjs, in RULESET_HOUSES order), item classes,
//                                    readings: the times of the scans of the last days, in
//                                    seconds since the epoch, oldest first
// <out>/data/<region>/items.json     [id, name, localName, quality, classId, subclass, icon] per item;
//                                    an item from Wowhead (lib/wowhead.mjs) has an icon name on
//                                    extraIconBase instead of a file id, and "wowhead" as an eighth field
//                                    listed in the region or referred to by a recipe
// <out>/data/<region>/houses/<key>.json
//                                    [id, latestMedian, latestLow, latestQty, latestDay, windowMedian, days,
//                                     soldPerDay, salePrice, priceChange, salesChange,
//                                     reading, readingLow, readingMedian, readingQty]
//                                    per item listed in that house; latestDay indexes meta.days, the
//                                    four after days are from lib/market.mjs, and the last four are
//                                    the item's newest reading: its index in meta.readings, the
//                                    lowest and the median unit price and the quantity listed
//                                    (left out without one)
// <out>/data/<region>/series/<n>.json
//                                    { itemId: { houseKey: [median[], low[], qty[], min[], sold[], sale[]] } },
//                                    without trailing series that hold no values
//                                    for item ids with id % BUCKETS == n
// <out>/data/<region>/readings/<n>.json
//                                    { itemId: { houseKey: [low, median, qty] } } for the same item
//                                    ids: one value per entry of meta.readings, as text
//                                    (encodeReadings in lib/hourly.mjs). Houses only; the site
//                                    combines them for a group
//
// The daily values are of the completed days of the window. The readings
// (lib/hourly.mjs) are of the last HOURLY_DAYS completed days, from
// <data>/hourly, and of the days that are not complete yet, from <live>
// (hourly-live.mjs), so the site can be built after every scan.
//
// The item catalog (fetch-catalog.mjs) is optional: without it, items are
// shown by id, with no tooltips or recipes. The site is always written, with no regions when there is no
// data, so a deploy also removes data that left the window.
import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { parseArgs } from 'node:util';
import { gunzipSync } from 'node:zlib';
import { HOURLY_DAYS, encodeReadings, hourlyDates, loadReadings, readingTokens } from './lib/hourly.mjs';
import { RETENTION_DAYS, windowDays } from './lib/retention.mjs';
import { marketStats, roundMarket } from './lib/market.mjs';
import { median } from './lib/stats.mjs';
import { craftingJson, recipeItemIds } from './lib/crafting.mjs';
import { RULESET_HOUSES, rulesetOf } from './lib/houses.mjs';
import { SERIES, loadWindow } from './lib/window.mjs';

const { values: args } = parseArgs({
  options: {
    data: { type: 'string', default: 'data' },
    live: { type: 'string', default: 'live' },
    catalog: { type: 'string', default: 'out/catalog.json.gz' },
    site: { type: 'string', default: 'site' },
    out: { type: 'string', default: '_site' },
  },
});

const BUCKETS = 256;
// Local item names shown next to the English name.
const LOCAL_NAME = { kr: 'ko_KR', tw: 'zh_TW' };
const REGION_ORDER = ['eu', 'us', 'kr', 'tw'];

const catalog = existsSync(args.catalog) ? JSON.parse(gunzipSync(readFileSync(args.catalog))) : null;
if (!catalog) console.log(`No catalog at ${args.catalog}: items are shown by id`);

rmSync(args.out, { recursive: true, force: true });
cpSync(args.site, args.out, { recursive: true });
mkdirSync(join(args.out, 'data'), { recursive: true });
cpSync(new URL('./lib/window-stats.mjs', import.meta.url), join(args.out, 'window-stats.mjs'));
cpSync(new URL('./lib/market.mjs', import.meta.url), join(args.out, 'market.mjs'));

const crafting = catalog?.crafting ?? null;
const recipeIds = crafting ? recipeItemIds(crafting.recipes) : new Set();
const tooltips = catalog?.tooltips ?? null;
if (tooltips) {
  mkdirSync(join(args.out, 'data', 'tooltips'), { recursive: true });
  const buckets = Array.from({ length: BUCKETS }, () => ({}));
  for (const [id, lines] of Object.entries(tooltips)) buckets[Number(id) % BUCKETS][id] = lines;
  // The tooltips that replace one of Classic Era (lib/wowhead.mjs), for the note under them.
  for (const id of Object.keys(catalog.wowhead?.tooltips ?? {})) {
    if (id in tooltips) (buckets[Number(id) % BUCKETS].wowhead ??= []).push(Number(id));
  }
  buckets.forEach((bucket, n) => writeJson(join(args.out, 'data', 'tooltips', `${n}.json`), bucket));
}
if (crafting) {
  writeJson(join(args.out, 'data', 'crafting.json'), craftingJson(crafting));
}

const dates = windowDays();
const readingDates = hourlyDates(HOURLY_DAYS, new Date(), { includeToday: true });
const dailyRoot = join(args.data, 'daily');
const available = existsSync(dailyRoot) ? readdirSync(dailyRoot) : [];
const regions = [];
const summary = [];

for (const region of available.sort((a, b) => rank(a) - rank(b))) {
  const { houses, daysFound, days } = loadWindow(join(dailyRoot, region), dates);
  if (daysFound === 0) continue;
  regions.push(region);
  const dir = join(args.out, 'data', region);
  mkdirSync(join(dir, 'houses'), { recursive: true });
  mkdirSync(join(dir, 'series'), { recursive: true });
  mkdirSync(join(dir, 'readings'), { recursive: true });

  // The readings of each house, and the newest of each item:
  // house id -> Map item id -> [index, low, median, qty].
  const readings = loadReadings([join(args.data, 'hourly', region), join(args.live, region)], readingDates);
  const times = readings.days.flatMap((day) => day.times);
  const newest = new Map();
  const readingBuckets = Array.from({ length: BUCKETS }, () => ({}));
  for (const [houseId, items] of readings.houses) {
    if (!houses.has(houseId)) continue;
    const latest = new Map();
    newest.set(houseId, latest);
    for (const [itemId, parts] of items) {
      const median = readingTokens(parts.median, readings.days);
      const low = readingTokens(parts.low, readings.days);
      const qty = readingTokens(parts.qty, readings.days);
      (readingBuckets[itemId % BUCKETS][itemId] ??= {})[houseId] = [low, median, qty].map(encodeReadings);
      const last = median.findLastIndex((v) => v !== '');
      if (last >= 0) latest.set(itemId, [last, numberOf(low[last]), Number(median[last]), numberOf(qty[last])]);
    }
  }
  readingBuckets.forEach((bucket, n) => writeJson(join(dir, 'readings', `${n}.json`), bucket));

  const houseList = [];
  const listed = new Set();
  const buckets = Array.from({ length: BUCKETS }, () => ({}));
  for (const house of houses.values()) {
    const key = house.id == null ? slug(house.name) : String(house.id);
    houseList.push({ key, id: house.id, name: house.name, ruleset: house.id == null ? null : rulesetOf(house.id), items: house.items.size });
    const members = house.id == null
      ? [...houses.values()].filter((h) => h.id != null && h.name === house.name).map((h) => newest.get(h.id)).filter(Boolean)
      : null;
    const rows = [];
    for (const [itemId, series] of [...house.items].sort((a, b) => a[0] - b[0])) {
      listed.add(itemId);
      (buckets[itemId % BUCKETS][itemId] ??= {})[key] = trimSeries(SERIES.map((s) => series[s]));
      const reading = members ? groupReading(members.map((m) => m.get(itemId))) : newest.get(house.id)?.get(itemId);
      rows.push(summaryRow(itemId, series, days, reading));
    }
    writeJson(join(dir, 'houses', `${key}.json`), rows);
  }
  buckets.forEach((bucket, n) => writeJson(join(dir, 'series', `${n}.json`), bucket));

  const known = new Set([...listed, ...recipeIds]);
  const items = [...known].sort((a, b) => a - b).map((id) => itemRow(id, LOCAL_NAME[region]));
  writeJson(join(dir, 'items.json'), items);
  writeJson(join(dir, 'meta.json'), {
    region,
    days: dates,
    scans: days.scans,
    sales: days.sales,
    readings: times,
    houses: houseList.sort(compareHouses),
    classes: catalog?.classes ?? {},
  });
  const named = items.filter((row) => listed.has(row[0]) && row[1] != null).length;
  const newestText = times.length > 0 ? `, ${times.length} readings to ${new Date(times.at(-1) * 1000).toISOString().slice(0, 16)}Z` : '';
  summary.push(`${region}: ${daysFound} days, ${houseList.length} houses, ${listed.size} items (${named} named)${newestText}`);
}

writeJson(join(args.out, 'data', 'regions.json'), {
  generated: new Date().toISOString(),
  retentionDays: RETENTION_DAYS,
  buckets: BUCKETS,
  iconBase: catalog?.iconBase ?? null,
  extraIconBase: catalog?.extraIconBase ?? null,
  repository: process.env.GITHUB_REPOSITORY ?? null,
  tooltips: tooltips != null,
  crafting: crafting != null,
  regions,
});
const text = `Site in ${args.out}, window ${dates[0]} to ${dates.at(-1)}. ${summary.join('; ') || 'No data.'}`;
console.log(text);
if (process.env.GITHUB_STEP_SUMMARY) writeFileSync(process.env.GITHUB_STEP_SUMMARY, `${text}\n`, { flag: 'a' });

// The newest reading of a group: of the houses that have the item in the
// newest scan any of them has it in, the median of each value.
function groupReading(list) {
  const found = list.filter(Boolean);
  if (found.length === 0) return undefined;
  const last = Math.max(...found.map((r) => r[0]));
  const at = found.filter((r) => r[0] === last);
  return [last, ...[1, 2, 3].map((k) => median(at.map((r) => r[k]).filter((v) => v != null)))];
}

function numberOf(token) {
  return token === '' ? null : Number(token);
}

function summaryRow(itemId, series, days, reading = []) {
  let latest = -1;
  for (let i = series.median.length - 1; i >= 0; i--) {
    if (series.median[i] != null) {
      latest = i;
      break;
    }
  }
  const values = series.median.filter((v) => v != null);
  if (latest < 0) return [itemId, null, null, null, null, null, 0, null, null, null, null, ...reading];
  const market = roundMarket(marketStats(series, days));
  return [itemId, series.median[latest], series.low[latest], series.qty[latest], latest, median(values), values.length,
    market.soldPerDay, market.salePrice, market.priceChange, market.salesChange, ...reading];
}

// Series with no values at the end are left out (sales on days without estimates).
function trimSeries(list) {
  while (list.length > 0 && list.at(-1).every((v) => v == null)) list.pop();
  return list;
}

function itemRow(id, localLocale) {
  const item = catalog?.items[id];
  if (!item) return [id, null, null, null, null, null, null];
  const local = localLocale ? item.name[localLocale] ?? null : null;
  const row = [id, item.name.en_US ?? null, local, item.quality, item.classId, item.subclass, item.icon];
  if (item.source) row.push(item.source);
  return row;
}

// Groups first, then houses by ruleset (RULESET_HOUSES order, unknown last)
// and id; groups and houses of a ruleset in Alliance, Horde, other order.
function compareHouses(a, b) {
  if ((a.id == null) !== (b.id == null)) return a.id == null ? -1 : 1;
  if (a.id == null) return factionRank(a.name) - factionRank(b.name) || a.name.localeCompare(b.name);
  return rulesetRank(a.ruleset) - rulesetRank(b.ruleset) || factionRank(a.name) - factionRank(b.name) || a.id - b.id;
}

function rulesetRank(ruleset) {
  const i = Object.keys(RULESET_HOUSES).indexOf(ruleset);
  return i < 0 ? Infinity : i;
}

function factionRank(name) {
  if (/^alliance/i.test(name)) return 0;
  if (/^horde/i.test(name)) return 1;
  return 2;
}

function rank(region) {
  const i = REGION_ORDER.indexOf(region);
  return i < 0 ? REGION_ORDER.length : i;
}

function slug(name) {
  return name.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '');
}

function writeJson(path, value) {
  writeFileSync(path, JSON.stringify(value));
}
