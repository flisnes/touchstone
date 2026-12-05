// Generates a data pack of the addon from the daily aggregates of one region
// inside the retention window (see lib/retention.mjs): the folder
// AuctionLedger_Data_<REGION> with Data.lua and a TOC that makes it a
// load-on-demand addon depending on AuctionLedger. The addon loads the pack
// of the player's region at login (loadDataPack in AuctionLedger.lua). The
// TOC takes its Interface line from addon/AuctionLedger/AuctionLedger.toc and
// its version from --version. --out names Data.lua; the TOC is written next
// to it.
//
// AuctionLedger_Data.format is DATA_FORMAT: raise it when a change to the
// layout below means an older addon cannot read the data, and set
// DATA_FORMAT_MIN and DATA_FORMAT_MAX in AuctionLedger.lua to match.
//
// Each item of a house is one string with the daily series named in
// AuctionLedger_Data.seriesFields, separated by ";": the daily median, the
// typical lowest listing, the estimated units sold and the sale price
// (lib/window.mjs). A series is comma-separated, in copper or units, with an
// empty field for a day without a value; a series without any value is empty,
// and empty series at the end are left out. daySales tells which days have
// sales estimates: on those, an item without a sold value sold nothing.
//
// Each house also has a stats table with one comma-separated string per item,
// field names in AuctionLedger_Data.statFields: the days with listings, the
// median daily quantity, lib/window-stats.mjs statistics for the daily median
// ("median.*") and the daily typical lowest listing ("low.*"), which are
// empty for items with fewer than MIN_DAYS days, and the market metrics of
// lib/market.mjs ("market.*"), rounded as on the website. "market.signal" is
// a key of AuctionLedger_Data.signals, which has the label and the text of
// each signal. Items without statistics and metrics have no stats entry. The
// addon looks every field up by name, so it does no statistics of its own.
//
// lastScan is the time of the newest scan in the data, in seconds since the
// epoch.
//
// With --names (the file fetch-catalog.mjs writes, or the website's
// items.json) the data has the English name of every listed item in
// AuctionLedger_Data.names, for the addon's search: the game client only
// knows the names of items it has loaded. AuctionLedger_Data.qualities has
// the quality of the items that are not Common (0 Poor, 2 Uncommon, 3 Rare
// and so on). Without the file, or for an item it lacks, there is no name.
//
// Houses are labelled with their id, since names are not unique, and groups
// (lib/window.mjs) with "(all)".
//
// With --scan-days N (development builds, tools/dev-sync.ps1) the data also
// has one value per scan for the last N days, from the snapshots written by
// reduce-scans.mjs: AuctionLedger_Data.scanTimes lists the scans' times in
// seconds since the epoch, and each house has a scans table with one string
// of scan medians per item. Groups have none, and --scan-houses limits them
// to the listed house ids: the scans are most of the file's size.
import { appendFileSync, existsSync, mkdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { readItemNames } from './lib/catalog.mjs';
import { RETENTION_DAYS, windowDays } from './lib/retention.mjs';
import { loadScanSeries, stampAt, stampSeconds } from './lib/snapshots.mjs';
import { SIGNALS, marketStats, roundMarket } from './lib/market.mjs';
import { median } from './lib/stats.mjs';
import { loadWindow } from './lib/window.mjs';
import { MIN_DAYS, SERIES_FIELDS, formatStats, seriesStats } from './lib/window-stats.mjs';

const { values: args } = parseArgs({
  options: {
    region: { type: 'string', default: 'eu' },
    data: { type: 'string', default: 'data' },
    // Default: addon/AuctionLedger_Data_<REGION>/Data.lua.
    out: { type: 'string', default: '' },
    // The data pack's version, for its TOC.
    version: { type: 'string', default: 'dev' },
    // Item names for the search: fetch-catalog.mjs output or the website's items.json.
    names: { type: 'string', default: '' },
    // Development builds: append the incomplete current day to the window.
    'include-today': { type: 'boolean', default: false },
    // Development builds: one value per scan for this many days.
    'scan-days': { type: 'string', default: '0' },
    'scan-houses': { type: 'string', default: '' },
    snapshots: { type: 'string', default: 'snapshots' },
  },
});

const DATA_FORMAT = 1;
const here = dirname(fileURLToPath(import.meta.url));
const packName = `AuctionLedger_Data_${args.region.toUpperCase()}`;
const out = args.out || join('addon', packName, 'Data.lua');

// The daily series of an item, in the order of its string.
const DAILY_SERIES = ['median', 'low', 'sold', 'sale'];
const MARKET_FIELDS = ['soldPerDay', 'salePrice', 'priceChange', 'salesChange', 'stockDays', 'signal'];
const STAT_FIELDS = ['days', 'quantity',
  ...SERIES_FIELDS.map((f) => `median.${f}`), ...SERIES_FIELDS.map((f) => `low.${f}`),
  ...MARKET_FIELDS.map((f) => `market.${f}`)];

const dir = join(args.data, 'daily', args.region);
const dates = windowDays(new Date(), { includeToday: args['include-today'] });
const { houses, daysFound, days, lastScan: lastDailyScan } = loadWindow(dir, dates);

if (daysFound === 0) {
  console.log(`No daily aggregates in ${dir} between ${dates[0]} and ${dates.at(-1)}. Nothing to build.`);
  process.exit(0);
}

const scanDays = Number(args['scan-days']);
if (!(scanDays >= 0)) throw new Error(`--scan-days ${args['scan-days']}: not a number of days`);
const scanHouses = args['scan-houses'].split(',').filter(Boolean).map(Number);
const unknown = scanHouses.filter((id) => !houses.has(id));
if (unknown.length > 0) {
  const ids = [...houses.keys()].filter((key) => typeof key === 'number').sort((a, b) => a - b);
  throw new Error(`--scan-houses: no house ${unknown.join(', ')}. The houses are ${ids.join(', ')}.`);
}
const scans = scanDays > 0
  ? loadScanSeries(join(args.snapshots, args.region), stampAt(new Date(Date.now() - scanDays * 86400e3)))
  : { stamps: [], houses: new Map() };

// An aggregate written before it recorded its last scan: the end of its day,
// which with hourly scans is at most an hour after that scan.
const newestDay = dates[days.scans.findLastIndex((n) => n != null)];
const lastScan = Math.max(lastDailyScan ?? Date.parse(`${newestDay}T24:00:00Z`) / 1000,
  ...scans.stamps.slice(-1).map(stampSeconds));

const lines = [
  '-- Generated by collector/build-lua.mjs. Do not edit.',
  '-- Source: Blizzard Entertainment (Battle.net Game Data API).',
  'AuctionLedger_Data = {',
  `  format = ${DATA_FORMAT},`,
  `  region = ${luaString(args.region)},`,
  `  generated = ${Math.floor(Date.now() / 1000)},`,
  `  lastScan = ${lastScan},`,
  `  maxAgeDays = ${RETENTION_DAYS},`,
  `  days = { ${dates.map(luaString).join(', ')} },`,
  `  daySales = { ${days.sales.join(', ')} },`,
  `  seriesFields = { ${DAILY_SERIES.map(luaString).join(', ')} },`,
  `  statFields = { ${STAT_FIELDS.map(luaString).join(', ')} },`,
  '  signals = {',
  ...Object.entries(SIGNALS).map(([key, s]) => `    [${luaString(key)}] = { label = ${luaString(s.label)}, text = ${luaString(s.text)} },`),
  '  },',
  ...(scans.stamps.length > 0 ? [`  scanTimes = { ${scans.stamps.map(stampSeconds).join(', ')} },`] : []),
  '  houses = {},',
  '}',
  'local H = AuctionLedger_Data.houses',
];
// One function per table keeps each function's constant table small.
let itemCount = 0;
let statCount = 0;
let scanHouseCount = 0;
const listedIds = new Set();
for (const [key, house] of houses) {
  const luaKey = typeof key === 'number' ? key : luaString(key);
  const items = [...house.items].sort((a, b) => a[0] - b[0]);
  const label = house.id == null ? `${house.name} (all)` : `${house.name} #${house.id}`;
  lines.push(`do local function load() H[${luaKey}] = { name = ${luaString(label)}, items = {`);
  for (const [itemId, series] of items) {
    listedIds.add(itemId);
    lines.push(`[${itemId}]="${seriesString(series)}",`);
  }
  lines.push('} } end load() end');

  lines.push(`do local function load() H[${luaKey}].stats = {`);
  for (const [itemId, series] of items) {
    const listed = series.median.filter((v) => v != null).length;
    const market = roundMarket(marketStats(series, days));
    const marketValues = MARKET_FIELDS.map((f) => market[f] ?? '');
    if (listed < MIN_DAYS && marketValues.every((v) => v === '')) continue;
    const quantity = Math.round(median(series.qty.filter((v) => v != null)));
    const values = [listed, quantity, ...formatStats(seriesStats(series.median)), ...formatStats(seriesStats(series.low)),
      ...marketValues];
    lines.push(`[${itemId}]="${values.join(',')}",`);
    statCount++;
  }
  lines.push('} end load() end');
  itemCount += items.length;

  const wanted = typeof key === 'number' && (scanHouses.length === 0 || scanHouses.includes(key));
  const scanHouse = wanted && scans.stamps.length > 0 && scans.houses.get(key);
  if (scanHouse) {
    scanHouseCount++;
    lines.push(`do local function load() H[${luaKey}].scans = {`);
    for (const [itemId, series] of [...scanHouse.items].sort((a, b) => a[0] - b[0])) {
      lines.push(`[${itemId}]="${series.median.map((v) => v ?? '').join(',')}",`);
    }
    lines.push('} end load() end');
  }
}

// Without names the addon finds items by link, by id and by the names the
// client happens to know, so a missing file does not stop the build.
const catalog = args.names && existsSync(args.names) ? readItemNames(args.names) : new Map();
if (args.names && catalog.size === 0) console.log(`No item names in ${args.names}: the addon's search has no names`);
const named = [...listedIds].filter((id) => catalog.has(id)).sort((a, b) => a - b);
if (named.length > 0) {
  lines.push('do local function load() AuctionLedger_Data.names = {');
  for (const id of named) lines.push(`[${id}]=${luaString(catalog.get(id).name)},`);
  lines.push('} end load() end');
  lines.push('do local function load() AuctionLedger_Data.qualities = {');
  for (const id of named) {
    const { quality } = catalog.get(id);
    if (quality != null && quality !== 1) lines.push(`[${id}]=${quality},`);
  }
  lines.push('} end load() end');
}
mkdirSync(dirname(out), { recursive: true });
writeFileSync(out, `${lines.join('\n')}\n`);
writeFileSync(join(dirname(out), `${packName}.toc`), packToc());

const sizeMb = (statSync(out).size / 1e6).toFixed(1);
const summary = `${houses.size} houses, ${daysFound} days between ${dates[0]} and ${dates.at(-1)}, ` +
  `${itemCount} items, ${statCount} with stats, ${named.length} of ${listedIds.size} named, last scan ${new Date(lastScan * 1000).toISOString().slice(0, 16)}Z, ` +
  (scans.stamps.length > 0 ? `${scans.stamps.length} scans since ${scans.stamps[0]} for ${scanHouseCount} houses, ` : '') +
  `${sizeMb} MB`;
console.log(`Wrote ${out}: ${summary}`);

if (process.env.GITHUB_OUTPUT) appendFileSync(process.env.GITHUB_OUTPUT, 'built=true\n');
if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, `${packName}: ${summary}\n`);

// The data pack's TOC. Its Interface line is the addon's, so a client that
// loads the addon also loads the pack.
function packToc() {
  const baseToc = readFileSync(join(here, '..', 'addon', 'AuctionLedger', 'AuctionLedger.toc'), 'utf8');
  const iface = /^## Interface: *(\S+)/m.exec(baseToc)?.[1];
  if (!iface) throw new Error('No Interface line in addon/AuctionLedger/AuctionLedger.toc');
  const region = args.region.toUpperCase();
  return [
    `## Interface: ${iface}`,
    `## Title: Auction Ledger Data (${region})`,
    `## Notes: Auction house prices of the ${region} region for Auction Ledger, ${dates[0]} to ${dates.at(-1)}. ` +
      'Data source: Blizzard Entertainment. Not affiliated with or endorsed by Blizzard.',
    `## Version: ${args.version}`,
    '## Dependencies: AuctionLedger',
    '## LoadOnDemand: 1',
    '',
    'Data.lua',
    '',
  ].join('\n');
}

// "median;low;sold;sale", each a comma-separated daily series.
function seriesString(series) {
  const parts = DAILY_SERIES.map((name) =>
    (series[name].every((v) => v == null) ? '' : series[name].map((v) => v ?? '').join(',')));
  while (parts.length > 1 && parts.at(-1) === '') parts.pop();
  return parts.join(';');
}

function luaString(s) {
  return `"${String(s).replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/\r?\n/g, '\\n')}"`;
}
