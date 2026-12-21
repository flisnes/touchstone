// Generates a data pack of the addon from the daily aggregates of one region
// inside the retention window (see lib/retention.mjs): the folder
// Touchstone_Data_<REGION> with Data.lua and a TOC that makes it a
// load-on-demand addon depending on Touchstone. The addon loads the pack
// of the player's region at login (loadDataPack in Touchstone.lua). The
// TOC takes its Interface line from addon/Touchstone/Touchstone.toc and
// its version from --version. --out names Data.lua; the TOC is written next
// to it.
//
// Touchstone_Data.format is DATA_FORMAT: raise it when a change to the
// layout below means an older addon cannot read the data, and set
// DATA_FORMAT_MIN and DATA_FORMAT_MAX in Touchstone.lua to match.
//
// Each item of a house is one string with the daily series named in
// Touchstone_Data.seriesFields, separated by ";": the daily median, the
// typical lowest listing, the estimated units sold and the sale price
// (lib/window.mjs). A series is comma-separated, in copper or units, with an
// empty field for a day without a value; a series without any value is empty,
// and empty series at the end are left out. daySales tells which days have
// sales estimates: on those, an item without a sold value sold nothing.
//
// Each house also has a stats table with one comma-separated string per item,
// field names in Touchstone_Data.statFields: the days with listings, the
// median daily quantity, lib/window-stats.mjs statistics for the daily median
// ("median.*") and the daily typical lowest listing ("low.*"), which are
// empty for items with fewer than MIN_DAYS days, and the market metrics of
// lib/market.mjs ("market.*"), rounded as on the website. "market.signal" is
// a key of Touchstone_Data.signals, which has the label and the text of
// each signal. Items without statistics and metrics have no stats entry. The
// addon looks every field up by name, so it does no statistics of its own.
//
// Touchstone_Data.sell has what the addon needs to tell the chance that a new
// auction sells out in time (lib/sell.mjs): hours, the lengths of an auction;
// ratios, the queue over the usual sales at which curve has a value; curve,
// the share that sold, per length; priceEdges and priceShift, the shift of
// the log-odds by the lowest price over the usual lowest price ("low.median"),
// per length; and days, the days of outcomes behind the shifts. A house's
// sell is its shift per length, "0.12,-0.05,0", and the stat fields "sell.2",
// "sell.8" and "sell.24" are the item's own, empty for a length without an
// auction of the item. Only an item whose auctions were followed has them,
// which tells the addon that the chance applies to it. The usual sales are
// "market.soldPerDay". Without outcomes there is no sell.
//
// lastScan is the time of the newest scan in the data, in seconds since the
// epoch.
//
// With --names (the file fetch-catalog.mjs writes, or the website's
// items.json) the data has the English name of every listed item in
// Touchstone_Data.names, for the addon's search: the game client only
// knows the names of items it has loaded. Touchstone_Data.qualities has
// the quality of the items that are not Common (0 Poor, 2 Uncommon, 3 Rare
// and so on). Without the file, or for an item it lacks, there is no name.
//
// With --recipes (the file fetch-catalog.mjs writes, or the website's
// crafting.json) the data has the recipes of every profession
// (lib/crafting.mjs), for the addon's crafting costs:
// Touchstone_Data.professions has "icon;name" per profession id, the icon
// as a file id, and Touchstone_Data.recipes one string per recipe id,
//   "profession;crafted item;min;max;skill;reagents;recipe items;name"
// with the quantity made as min and max, the reagents as "id,quantity,id,
// quantity", the items that teach the recipe as "id,id", and empty fields
// for a recipe that makes no item (an enchantment), needs no skill level or
// is taught by a trainer. The name is last, so it may hold any character.
// Touchstone_Data.recipeTexts has the description of the recipes that make
// no item. The items recipes refer to get a name like the listed ones.
//
// Houses are labelled with their id, since names are not unique, and groups
// (lib/window.mjs) with "(all)".
//
// The data also has one price per scan ("hourly prices") for the last
// --hourly-days days (default HOURLY_DAYS; 0 for none), from the hourly files
// written by aggregate.mjs (lib/hourly.mjs): Touchstone_Data.scanDays
// lists the days that have them, scanTimes has per such day the times of its
// scans in seconds since the epoch, scanField says what a value is ("median":
// the median unit price of the scan), and each house has a scans table with
// one string per item: the values of each day separated by ",", the days by
// ";", with one part per day of scanDays ("120,,130;;125,125"). Empty values
// at the end of a day are left out. Groups have no scans, and --scan-houses
// (development builds) limits them to the listed house ids. The addon can
// keep the days that leave the pack (Touchstone_Cache).
import { appendFileSync, existsSync, mkdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { readItemNames } from './lib/catalog.mjs';
import { readRecipes, recipeItemIds } from './lib/crafting.mjs';
import { HOURLY_DAYS, HOURLY_FIELD, hourlyDates, loadHourly } from './lib/hourly.mjs';
import { RETENTION_DAYS, windowDays } from './lib/retention.mjs';
import { SIGNALS, marketStats, roundMarket } from './lib/market.mjs';
import {
  CURVE, PRICE_EDGES, PRICE_SHIFT, RATIO_MIDDLES, SELL_DAYS, SELL_HOURS, loadSell, sellShifts,
} from './lib/sell.mjs';
import { median } from './lib/stats.mjs';
import { loadWindow } from './lib/window.mjs';
import { MIN_DAYS, SERIES_FIELDS, formatStats, seriesStats } from './lib/window-stats.mjs';

const { values: args } = parseArgs({
  options: {
    region: { type: 'string', default: 'eu' },
    data: { type: 'string', default: 'data' },
    // Default: addon/Touchstone_Data_<REGION>/Data.lua.
    out: { type: 'string', default: '' },
    // The data pack's version, for its TOC.
    version: { type: 'string', default: 'dev' },
    // Item names for the search: fetch-catalog.mjs output or the website's items.json.
    names: { type: 'string', default: '' },
    // Recipes for the crafting costs: fetch-catalog.mjs output or the website's crafting.json.
    recipes: { type: 'string', default: '' },
    // Development builds: append the incomplete current day to the window.
    'include-today': { type: 'boolean', default: false },
    // Days with one price per scan, and for development builds the houses
    // that get them (default: every house).
    'hourly-days': { type: 'string', default: String(HOURLY_DAYS) },
    'scan-houses': { type: 'string', default: '' },
  },
});

const DATA_FORMAT = 1;
const here = dirname(fileURLToPath(import.meta.url));
const packName = `Touchstone_Data_${args.region.toUpperCase()}`;
const out = args.out || join('addon', packName, 'Data.lua');

// The daily series of an item, in the order of its string.
const DAILY_SERIES = ['median', 'low', 'sold', 'sale'];
const MARKET_FIELDS = ['soldPerDay', 'salePrice', 'priceChange', 'salesChange', 'stockDays', 'signal'];
const STAT_FIELDS = ['days', 'quantity',
  ...SERIES_FIELDS.map((f) => `median.${f}`), ...SERIES_FIELDS.map((f) => `low.${f}`),
  ...MARKET_FIELDS.map((f) => `market.${f}`), ...SELL_HOURS.map((hours) => `sell.${hours}`)];

const dir = join(args.data, 'daily', args.region);
const dates = windowDays(new Date(), { includeToday: args['include-today'] });
const { houses, daysFound, days, lastScan: lastDailyScan } = loadWindow(dir, dates);

if (daysFound === 0) {
  console.log(`No daily aggregates in ${dir} between ${dates[0]} and ${dates.at(-1)}. Nothing to build.`);
  process.exit(0);
}

// How the auctions of the last days did against the chance they were given.
const sell = loadSell(join(args.data, 'sell', args.region), dates.slice(-SELL_DAYS));
const luaList = (values) => `{ ${values.join(', ')} }`;
const shiftText = (shift) => (shift == null ? '' : String(Math.round(shift * 100) / 100));

const hourlyDays = Number(args['hourly-days']);
if (!(hourlyDays >= 0)) throw new Error(`--hourly-days ${args['hourly-days']}: not a number of days`);
const scanHouses = args['scan-houses'].split(',').filter(Boolean).map(Number);
const unknown = scanHouses.filter((id) => !houses.has(id));
if (unknown.length > 0) {
  const ids = [...houses.keys()].filter((key) => typeof key === 'number').sort((a, b) => a - b);
  throw new Error(`--scan-houses: no house ${unknown.join(', ')}. The houses are ${ids.join(', ')}.`);
}
const hourly = loadHourly(join(args.data, 'hourly', args.region),
  hourlyDates(hourlyDays, new Date(), { includeToday: args['include-today'] }));
const scanCount = hourly.days.reduce((sum, day) => sum + day.times.length, 0);

// An aggregate written before it recorded its last scan: the end of its day,
// which with hourly scans is at most an hour after that scan.
const newestDay = dates[days.scans.findLastIndex((n) => n != null)];
const lastScan = Math.max(lastDailyScan ?? Date.parse(`${newestDay}T24:00:00Z`) / 1000,
  ...hourly.days.slice(-1).map((day) => day.times.at(-1)));

const lines = [
  '-- Generated by collector/build-lua.mjs. Do not edit.',
  '-- Source: Blizzard Entertainment (Battle.net Game Data API).',
  'Touchstone_Data = {',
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
  ...(hourly.days.length > 0 ? [
    `  scanField = ${luaString(HOURLY_FIELD)},`,
    `  scanDays = { ${hourly.days.map((day) => luaString(day.date)).join(', ')} },`,
    `  scanTimes = { ${hourly.days.map((day) => `{ ${day.times.join(', ')} }`).join(', ')} },`,
  ] : []),
  ...(sell.daysFound > 0 ? [
    '  sell = {',
    `    days = ${sell.daysFound},`,
    `    hours = ${luaList(SELL_HOURS)},`,
    `    ratios = ${luaList(RATIO_MIDDLES.map((v) => Number(v.toPrecision(4))))},`,
    `    curve = ${luaList(CURVE.map(luaList))},`,
    `    priceEdges = ${luaList(PRICE_EDGES)},`,
    `    priceShift = ${luaList(PRICE_SHIFT.map(luaList))},`,
    '  },',
  ] : []),
  '  houses = {},',
  '}',
  'local H = Touchstone_Data.houses',
];
// One function per table keeps each function's constant table small.
let itemCount = 0;
let statCount = 0;
let scanHouseCount = 0;
let sellCount = 0;
const listedIds = new Set();
for (const [key, house] of houses) {
  const luaKey = typeof key === 'number' ? key : luaString(key);
  const items = [...house.items].sort((a, b) => a[0] - b[0]);
  const label = house.id == null ? `${house.name} (all)` : `${house.name} #${house.id}`;
  const shifts = sell.houses.has(key) ? sellShifts(sell.houses.get(key)) : null;
  const houseSell = shifts ? `sell = ${luaString(shifts.house.map(shiftText).join(','))}, ` : '';
  lines.push(`do local function load() H[${luaKey}] = { name = ${luaString(label)}, ${houseSell}items = {`);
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
    // The item's own shifts are last, and left out when it has none.
    const own = shifts?.items.get(itemId);
    if (own && market.soldPerDay > 0) {
      values.push(...own.map(shiftText));
      sellCount++;
    }
    lines.push(`[${itemId}]="${values.join(',')}",`);
    statCount++;
  }
  lines.push('} end load() end');
  itemCount += items.length;

  const wanted = typeof key === 'number' && (scanHouses.length === 0 || scanHouses.includes(key));
  const scanHouse = wanted && hourly.houses.get(key);
  if (scanHouse) {
    scanHouseCount++;
    lines.push(`do local function load() H[${luaKey}].scans = {`);
    for (const [itemId, parts] of [...scanHouse].sort((a, b) => a[0] - b[0])) {
      lines.push(`[${itemId}]="${hourly.days.map((_, d) => parts[d] ?? '').join(';')}",`);
    }
    lines.push('} end load() end');
  }
}

// Without names the addon finds items by link, by id and by the names the
// client happens to know, so a missing file does not stop the build.
const catalog = args.names && existsSync(args.names) ? readItemNames(args.names) : new Map();
if (args.names && catalog.size === 0) console.log(`No item names in ${args.names}: the addon's search has no names`);

// Recipes are an extra as well: without them the addon shows no crafting.
const crafting = args.recipes && existsSync(args.recipes) ? readRecipes(args.recipes) : null;
if (args.recipes && !crafting) console.log(`No recipes in ${args.recipes}: the addon shows no crafting costs`);
const recipeIds = crafting ? recipeItemIds(crafting.recipes) : new Set();
if (crafting) {
  lines.push('do local function load() Touchstone_Data.professions = {');
  for (const p of crafting.professions) lines.push(`[${p.id}]=${luaString(`${p.icon ?? ''};${p.name}`)},`);
  lines.push('} end load() end');
  const recipes = [...crafting.recipes].sort((a, b) => a.id - b.id);
  lines.push('do local function load() Touchstone_Data.recipes = {');
  for (const r of recipes) {
    const fields = [r.profession, r.crafted ?? '', r.quantity[0], r.quantity[1], r.skill ?? '',
      r.reagents.flat().join(','), (r.taughtBy ?? []).join(','), r.name];
    lines.push(`[${r.id}]=${luaString(fields.join(';'))},`);
  }
  lines.push('} end load() end');
  lines.push('do local function load() Touchstone_Data.recipeTexts = {');
  for (const r of recipes) {
    if (r.crafted == null && r.description) lines.push(`[${r.id}]=${luaString(r.description)},`);
  }
  lines.push('} end load() end');
}

const named = [...new Set([...listedIds, ...recipeIds])].filter((id) => catalog.has(id)).sort((a, b) => a - b);
if (named.length > 0) {
  lines.push('do local function load() Touchstone_Data.names = {');
  for (const id of named) lines.push(`[${id}]=${luaString(catalog.get(id).name)},`);
  lines.push('} end load() end');
  lines.push('do local function load() Touchstone_Data.qualities = {');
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
  `${itemCount} items, ${statCount} with stats, ` +
  (sell.daysFound > 0 ? `${sellCount} with a sell chance of their own from ${sell.daysFound} days, ` : '') + `${named.filter((id) => listedIds.has(id)).length} of ${listedIds.size} named, ` +
  (crafting ? `${crafting.recipes.length} recipes, ` : '') + `last scan ${new Date(lastScan * 1000).toISOString().slice(0, 16)}Z, ` +
  (scanCount > 0 ? `${scanCount} scans on ${hourly.days.length} days from ${hourly.days[0].date} for ${scanHouseCount} houses, ` : '') +
  `${sizeMb} MB`;
console.log(`Wrote ${out}: ${summary}`);

if (process.env.GITHUB_OUTPUT) appendFileSync(process.env.GITHUB_OUTPUT, 'built=true\n');
if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, `${packName}: ${summary}\n`);

// The data pack's TOC. Its Interface line is the addon's, so a client that
// loads the addon also loads the pack.
function packToc() {
  const baseToc = readFileSync(join(here, '..', 'addon', 'Touchstone', 'Touchstone.toc'), 'utf8');
  const iface = /^## Interface: *(\S+)/m.exec(baseToc)?.[1];
  if (!iface) throw new Error('No Interface line in addon/Touchstone/Touchstone.toc');
  const region = args.region.toUpperCase();
  return [
    `## Interface: ${iface}`,
    `## Title: Touchstone Data (${region})`,
    `## Notes: Auction house prices of the ${region} region for Touchstone, ${dates[0]} to ${dates.at(-1)}. ` +
      'Data source: Blizzard Entertainment. Not affiliated with or endorsed by Blizzard.',
    `## Version: ${args.version}`,
    '## Dependencies: Touchstone',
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
