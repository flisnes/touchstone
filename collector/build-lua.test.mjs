// Builds the addon's Data.lua and the website from the same daily aggregates
// and checks that both hold the same values, so that the addon and the
// website show the same numbers.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { gzipSync } from 'node:zlib';
import { craftingJson } from './lib/crafting.mjs';
import { hourlyFile, hourlyOf } from './lib/hourly.mjs';
import { SIGNALS } from './lib/market.mjs';
import { windowDays } from './lib/retention.mjs';
import { CURVE, RATIO_MIDDLES, SELL_HOURS, SELL_MODEL, sellFile, sellShifts } from './lib/sell.mjs';
import { stampSeconds } from './lib/snapshots.mjs';
import { SERIES } from './lib/window.mjs';
import { quantile } from './lib/window-stats.mjs';

const here = fileURLToPath(new URL('.', import.meta.url));
const HORDE = 114;
const LAST_SCAN = 1796342820;

// Days of the window with an aggregate: the last 14, the first 2 of them
// written before sales were estimated and one of them missing.
function writeFixture(dir, dates) {
  const days = dates.slice(-14);
  days.forEach((date, d) => {
    if (d === 5) return;
    const sales = d >= 2;
    // [minUnit, medianOfMedians, meanQuantity, samples, medianOfMins, sold, salePrice]
    const row = (price, qty, sold) => {
      const base = [price - 40, price, qty, 24, price - 25];
      return sales ? [...base, sold, sold > 0 ? price - 20 : null] : base;
    };
    const horde = {
      // Falls in price while more sells.
      14047: row(3400 - d * 45, 2300, 4000 + d * 150),
      // Steady.
      14048: row(31000 + (d % 3) * 100, 60, 40 + (d % 2)),
      // Listed on every day, sells on few.
      7909: row(9700, 4, d === 9 ? 1 : 0),
    };
    // Listed on two days only, and sold out on a day without a listing.
    if (d === 3 || d === 4) horde[12811] = row(74000, 1, 0);
    if (d === 8) horde[12811] = [null, null, 0, 0, null, 2, 73000];
    const day = {
      date, region: 'eu', scans: d === 7 ? 6 : 24,
      houses: {
        111: { name: 'Alliance Auction House', items: { 14047: row(2900 + d * 20, 2100, 3600) } },
        [HORDE]: { name: 'Horde Auction House', items: horde },
      },
    };
    if (d === days.length - 1) day.lastScan = LAST_SCAN;
    writeFileSync(join(dir, `${date}.json.gz`), gzipSync(JSON.stringify(day)));
  });
}

// Hourly files for the last two days of the window: three scans, then two,
// the first of which repeats the data of the scan before it.
function writeHourly(dir, dates) {
  const scan = (stamp, version, items) => ({ stamp, version, houses: { [HORDE]: { name: 'Horde Auction House', items } } });
  const stamp = (date, time) => `${date.replaceAll('-', '')}T${time}Z`;
  const [first, second] = dates.slice(-2);
  const days = [
    [first, [scan(stamp(first, '0052'), 'a', { 14047: [3000, 3100, 9] }),
      scan(stamp(first, '0152'), 'b', { 14047: [3000, 3150, 9], 7909: [9000, 9700, 4] }),
      scan(stamp(first, '2352'), 'c', { 7909: [9000, 9800, 4] })]],
    [second, [scan(stamp(second, '0052'), 'c', { 7909: [9000, 9800, 4] }),
      scan(stamp(second, '0152'), 'd', { 14047: [3000, 3200, 9] })]],
  ];
  for (const [date, entries] of days) {
    writeFileSync(hourlyFile(dir, date), gzipSync(JSON.stringify(hourlyOf(date, 'eu', entries))));
  }
  return [[stamp(first, '0052'), stamp(first, '0152'), stamp(first, '2352')], [stamp(second, '0152')]]
    .map((stamps) => stamps.map(stampSeconds));
}

// The parts of Data.lua that the addon reads, from its text.
function parseLua(text) {
  const list = (name) => {
    const body = new RegExp(`^  ${name} = \\{ (.*) \\},$`, 'm').exec(text)[1];
    return body.split(', ').map((v) => (v.startsWith('"') ? v.slice(1, -1) : v === 'true' ? true : v === 'false' ? false : Number(v)));
  };
  const data = {
    format: Number(/^  format = (\d+),$/m.exec(text)[1]),
    lastScan: Number(/^  lastScan = (\d+),$/m.exec(text)[1]),
    days: list('days'),
    daySales: list('daySales'),
    seriesFields: list('seriesFields'),
    statFields: list('statFields'),
    signals: {},
    houses: {},
  };
  const scanDays = /^  scanDays = \{ (.*) \},$/m.exec(text);
  if (scanDays) {
    data.scanDays = list('scanDays');
    data.scanField = /^  scanField = "(\w+)",$/m.exec(text)[1];
    data.scanTimes = [.../^  scanTimes = \{ (.*) \},$/m.exec(text)[1].matchAll(/\{ ([\d, ]*) \}/g)]
      .map((m) => m[1].split(', ').map(Number));
  }
  if (/^  sell = \{$/m.test(text)) {
    const numbers = (name) => /^    (\w+) = \{ (.*) \},$/m.exec(text.slice(text.search(new RegExp(`^    ${name} = `, 'm'))))[2]
      .replace(/[{}]/g, '').split(',').map(Number);
    data.sell = { days: Number(/^    days = (\d+),$/m.exec(text)[1]), hours: numbers('hours'), ratios: numbers('ratios'),
      curve: numbers('curve'), priceEdges: numbers('priceEdges'), priceShift: numbers('priceShift') };
  }
  for (const [, key, label] of text.matchAll(/^    \["([^"]+)"\] = \{ label = "([^"]*)", text = "[^"]*" \},$/gm)) {
    data.signals[key] = label;
  }
  let table = null;
  for (const line of text.split('\n')) {
    const open = /^do local function load\(\) H\[("?)(.+?)\1\](?: = \{ name = "(.*?)",(?: sell = "([^"]*)",)? items|\.(\w+)) = \{$/.exec(line);
    if (open) {
      const house = (data.houses[open[2]] ??= { name: open[3], sell: open[4] });
      table = house[open[5] ?? 'items'] = {};
      continue;
    }
    const extra = /^do local function load\(\) Touchstone_Data\.(\w+) = \{$/.exec(line);
    if (extra) {
      table = data[extra[1]] = {};
      continue;
    }
    const entry = /^\[(\d+)\]=(?:"(.*)"|(\d+)),$/.exec(line);
    if (entry && table) table[entry[1]] = entry[2] ?? Number(entry[3]);
  }
  return data;
}

// As the addon reads them: the named series of an item, one value per day.
function luaSeries(data, house, itemId, name) {
  const part = data.houses[house].items[itemId].split(';')[data.seriesFields.indexOf(name)] ?? '';
  const values = part === '' ? [] : part.split(',');
  return data.days.map((_, i) => (values[i] ? Number(values[i]) : null));
}

function luaStats(data, house, itemId) {
  const raw = data.houses[house].stats[itemId];
  if (raw == null) return null;
  const stats = {};
  raw.split(',').forEach((field, i) => {
    stats[data.statFields[i]] = field === '' ? null : Number.isNaN(Number(field)) ? field : Number(field);
  });
  return stats;
}

test('Data.lua holds the values the website shows', () => {
  const tmp = mkdtempSync(join(tmpdir(), 'build-lua-'));
  try {
    const dates = windowDays();
    const daily = join(tmp, 'data', 'daily', 'eu');
    mkdirSync(daily, { recursive: true });
    writeFixture(daily, dates);
    const hourly = join(tmp, 'data', 'hourly', 'eu');
    mkdirSync(hourly, { recursive: true });
    const scanTimes = writeHourly(hourly, dates);
    // How the new auctions of two days did: [auctions, sold, expected] for
    // 2, 8 and 24 hours. The second item had none of 24 hours.
    const sellDir = join(tmp, 'data', 'sell', 'eu');
    mkdirSync(sellDir, { recursive: true });
    const outcomes = { 14047: [100, 80, 60, 100, 50, 60, 10, 5, 5], 7909: [3, 3, 1, 3, 3, 1, 0, 0, 0] };
    for (const date of dates.slice(-2)) {
      writeFileSync(sellFile(sellDir, date), gzipSync(JSON.stringify({ date, model: SELL_MODEL, houses: { [HORDE]: { bins: [], items: outcomes } } })));
    }

    // As the website's items.json: [id, name, localName, quality, classId, subclass, icon].
    writeFileSync(join(tmp, 'items.json'), JSON.stringify([
      [7909, 'Aquamarine', null, 'UNCOMMON', 7, 'Other', 1],
      [12811, 'Righteous Orb', null, null, 7, 'Other', 2],
      [14047, 'Runecloth', null, 'COMMON', 7, 'Cloth', 3],
      [14048, 'Bolt of "Fine" Runecloth', null, 'POOR', 7, 'Cloth', 4],
      [18, 'Not Listed', null, 'EPIC', 2, 'Sword', 5],
      [19, null, null, null, null, null, null],
      [20, 'Only In A Recipe', null, 'RARE', 7, 'Other', 6],
    ]));
    // As the website's crafting.json. The second recipe makes no item.
    writeFileSync(join(tmp, 'crafting.json'), JSON.stringify(craftingJson({
      professions: [{ id: 197, name: 'Tailoring', icon: 136249 }, { id: 333, name: 'Enchanting', icon: null }],
      recipes: [
        { id: 502, name: 'Enchant Shield; "Lesser" Block', profession: 333, crafted: null, quantity: [1, 1],
          reagents: [[20, 2], [14047, 1]], taughtBy: [21, 22], skill: 195, description: 'Adds "block".\nPermanently.' },
        { id: 501, name: 'Bolt of Runecloth', profession: 197, crafted: 14048, quantity: [1, 2],
          reagents: [[14047, 5]], taughtBy: [], skill: null, description: null },
      ],
    })));

    const run = (script, ...args) => execFileSync(process.execPath, [join(here, script), ...args], { encoding: 'utf8' });
    run('build-lua.mjs', '--region', 'eu', '--data', join(tmp, 'data'), '--out', join(tmp, 'Data.lua'),
      '--names', join(tmp, 'items.json'), '--recipes', join(tmp, 'crafting.json'), '--version', '2026-12-05');
    run('build-site.mjs', '--data', join(tmp, 'data'), '--catalog', join(tmp, 'none.json.gz'),
      '--site', join(here, '..', 'site'), '--out', join(tmp, 'site'));

    const lua = parseLua(readFileSync(join(tmp, 'Data.lua'), 'utf8'));
    const site = (path) => JSON.parse(readFileSync(join(tmp, 'site', 'data', ...path), 'utf8'));
    const meta = site(['eu', 'meta.json']);
    const buckets = site(['regions.json']).buckets;
    const rows = new Map(site(['eu', 'houses', `${HORDE}.json`]).map((row) => [row[0], row]));

    // A load-on-demand data pack for the addon's client.
    assert.equal(lua.format, 1);
    const toc = readFileSync(join(tmp, 'Touchstone_Data_EU.toc'), 'utf8');
    const baseToc = readFileSync(join(here, '..', 'addon', 'Touchstone', 'Touchstone.toc'), 'utf8');
    assert.equal(/^## Interface: (.+)$/m.exec(toc)[1], /^## Interface: (\S+)/m.exec(baseToc)[1]);
    assert.match(toc, /^## Version: 2026-12-05$/m);
    assert.match(toc, /^## Dependencies: Touchstone$/m);
    assert.match(toc, /^## LoadOnDemand: 1$/m);
    assert.match(toc, /^Data\.lua$/m);

    assert.deepEqual(lua.days, meta.days);
    assert.deepEqual(lua.daySales, meta.sales);
    assert.equal(lua.lastScan, Math.max(LAST_SCAN, scanTimes.at(-1).at(-1)));
    assert.deepEqual(lua.signals, Object.fromEntries(Object.entries(SIGNALS).map(([key, s]) => [key, s.label])));
    assert.deepEqual(Object.keys(lua.houses).sort(),
      ['111', String(HORDE), 'group:Alliance Auction House', 'group:Horde Auction House'].sort());

    const signals = new Set();
    for (const itemId of [14047, 14048, 7909, 12811]) {
      const series = site(['eu', 'series', `${itemId % buckets}.json`])[itemId][HORDE];
      for (const name of lua.seriesFields) {
        const expected = series[SERIES.indexOf(name)] ?? dates.map(() => null);
        assert.deepEqual(luaSeries(lua, HORDE, itemId, name), expected, `${itemId} ${name}`);
      }
      // [id, latestMedian, latestLow, latestQty, latestDay, windowMedian, days, soldPerDay, salePrice, priceChange, salesChange]
      const row = rows.get(itemId);
      const stats = luaStats(lua, HORDE, itemId);
      assert.equal(stats.days, row[6], `${itemId} days`);
      assert.deepEqual(
        [stats['market.soldPerDay'], stats['market.salePrice'], stats['market.priceChange'], stats['market.salesChange']],
        row.slice(7, 11), `${itemId} market`);
      signals.add(stats['market.signal']);
      if (stats['market.signal'] != null) assert.ok(stats['market.signal'] in SIGNALS, `${itemId} signal`);
    }
    assert.deepEqual([...signals].sort(), ['steady', 'supply-up', 'thin']);

    // The names of the listed items and of those a recipe refers to, and
    // the qualities that are not Common. A quote is escaped for Lua.
    assert.deepEqual(lua.names, { 20: 'Only In A Recipe',
      7909: 'Aquamarine', 12811: 'Righteous Orb', 14047: 'Runecloth', 14048: 'Bolt of \\"Fine\\" Runecloth' });
    assert.deepEqual(lua.qualities, { 20: 3, 7909: 2, 14048: 0 });

    // The recipes: "profession;crafted;min;max;skill;reagents;recipe items;name".
    assert.deepEqual(lua.professions, { 197: '136249;Tailoring', 333: ';Enchanting' });
    assert.deepEqual(lua.recipes, {
      501: '197;14048;1;2;;14047,5;;Bolt of Runecloth',
      502: '333;;1;1;195;20,2,14047,1;21,22;Enchant Shield; \\"Lesser\\" Block',
    });
    assert.deepEqual(lua.recipeTexts, { 502: 'Adds \\"block\\".\\nPermanently.' });

    // One price per scan for the days with an hourly file: the days apart
    // with ";", and no group has them.
    assert.deepEqual(lua.scanDays, dates.slice(-2));
    assert.equal(lua.scanField, 'median');
    assert.deepEqual(lua.scanTimes, scanTimes);
    assert.deepEqual(lua.houses[HORDE].scans, { 7909: ',9700,9800;', 14047: '3100,3150;3200' });
    assert.equal(lua.houses['group:Horde Auction House'].scans, undefined);
    assert.equal(lua.houses[111].scans, undefined);

    // The chance to sell: the constants, the shift of the house with
    // outcomes, and the shifts of the item with enough of them.
    assert.deepEqual(lua.sell.hours, SELL_HOURS);
    assert.equal(lua.sell.days, 2);
    assert.equal(lua.sell.ratios.length, RATIO_MIDDLES.length);
    assert.deepEqual(lua.sell.curve, CURVE.flat());
    const twice = (counts) => counts.map((v) => 2 * v);
    const shifts = sellShifts({ total: twice(outcomes[14047].map((v, i) => v + outcomes[7909][i])),
      items: new Map(Object.entries(outcomes).map(([id, counts]) => [Number(id), twice(counts)])) });
    const rounded = (values) => values.map((v) => (v == null ? null : Math.round(v * 100) / 100));
    assert.deepEqual(lua.houses[HORDE].sell.split(',').map(Number), rounded(shifts.house));
    assert.equal(lua.houses[111].sell, undefined);
    const sold = luaStats(lua, HORDE, 14047);
    assert.deepEqual([sold['sell.2'], sold['sell.8'], sold['sell.24']], rounded(shifts.items.get(14047)));
    assert.ok(sold['sell.2'] > 0 && sold['sell.8'] < 0 && sold['sell.24'] != null);
    const few = luaStats(lua, HORDE, 7909);
    assert.deepEqual([few['sell.2'], few['sell.24']], [rounded(shifts.items.get(7909))[0], null]);
    assert.equal(luaStats(lua, HORDE, 12811)['sell.2'], undefined);

    // The band of the chart: quantiles of the typical lowest listing.
    const stats = luaStats(lua, HORDE, 14047);
    const low = luaSeries(lua, HORDE, 14047, 'low').filter((v) => v != null).sort((a, b) => a - b);
    assert.equal(stats['low.p25'], Math.round(quantile(low, 0.25)));
    assert.equal(stats['low.p75'], Math.round(quantile(low, 0.75)));
    assert.equal(stats['market.stockDays'], Math.round((2300 / stats['market.soldPerDay']) * 100) / 100);
    // Too few days for the price statistics, but it has market metrics.
    const rare = luaStats(lua, HORDE, 12811);
    assert.equal(rare.days, 2);
    assert.equal(rare['low.median'], null);
    assert.equal(rare['market.signal'], 'thin');
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test('the addon has an interface number for the data packs to take', () => {
  const iface = (path) => /^## Interface: *(\S+)/m.exec(readFileSync(join(here, '..', 'addon', path), 'utf8'))?.[1];
  assert.ok(iface('Touchstone/Touchstone.toc'));
});

test('an aggregate without lastScan gives the end of its day', () => {
  const tmp = mkdtempSync(join(tmpdir(), 'build-lua-'));
  try {
    const dates = windowDays();
    const daily = join(tmp, 'data', 'daily', 'eu');
    mkdirSync(daily, { recursive: true });
    const date = dates.at(-3);
    writeFileSync(join(daily, `${date}.json.gz`), gzipSync(JSON.stringify({
      date, region: 'eu', scans: 24, houses: { [HORDE]: { name: 'Horde Auction House', items: { 14047: [10, 20, 5, 24, 15, 3, 18] } } },
    })));
    execFileSync(process.execPath, [join(here, 'build-lua.mjs'), '--region', 'eu', '--data', join(tmp, 'data'),
      '--out', join(tmp, 'Data.lua')], { encoding: 'utf8' });
    const lua = parseLua(readFileSync(join(tmp, 'Data.lua'), 'utf8'));
    assert.equal(lua.names, undefined);
    assert.equal(lua.recipes, undefined);
    assert.equal(lua.scanDays, undefined);
    assert.equal(lua.sell, undefined);
    assert.equal(lua.lastScan, Date.parse(`${dates.at(-2)}T00:00:00Z`) / 1000);
    assert.deepEqual(luaSeries(lua, HORDE, 14047, 'sale').filter((v) => v != null), [18]);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});
