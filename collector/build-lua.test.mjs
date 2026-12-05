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
import { SIGNALS } from './lib/market.mjs';
import { windowDays } from './lib/retention.mjs';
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
  for (const [, key, label] of text.matchAll(/^    \["([^"]+)"\] = \{ label = "([^"]*)", text = "[^"]*" \},$/gm)) {
    data.signals[key] = label;
  }
  let table = null;
  for (const line of text.split('\n')) {
    const open = /^do local function load\(\) H\[("?)(.+?)\1\](?: = \{ name = "(.*)", items|\.(\w+)) = \{$/.exec(line);
    if (open) {
      const house = (data.houses[open[2]] ??= { name: open[3] });
      table = house[open[4] ?? 'items'] = {};
      continue;
    }
    const extra = /^do local function load\(\) AuctionLedger_Data\.(\w+) = \{$/.exec(line);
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

    // As the website's items.json: [id, name, localName, quality, classId, subclass, icon].
    writeFileSync(join(tmp, 'items.json'), JSON.stringify([
      [7909, 'Aquamarine', null, 'UNCOMMON', 7, 'Other', 1],
      [12811, 'Righteous Orb', null, null, 7, 'Other', 2],
      [14047, 'Runecloth', null, 'COMMON', 7, 'Cloth', 3],
      [14048, 'Bolt of "Fine" Runecloth', null, 'POOR', 7, 'Cloth', 4],
      [18, 'Not Listed', null, 'EPIC', 2, 'Sword', 5],
      [19, null, null, null, null, null, null],
    ]));

    const run = (script, ...args) => execFileSync(process.execPath, [join(here, script), ...args], { encoding: 'utf8' });
    run('build-lua.mjs', '--region', 'eu', '--data', join(tmp, 'data'), '--out', join(tmp, 'Data.lua'),
      '--names', join(tmp, 'items.json'), '--version', '2026-12-05');
    run('build-site.mjs', '--data', join(tmp, 'data'), '--catalog', join(tmp, 'none.json.gz'),
      '--site', join(here, '..', 'site'), '--out', join(tmp, 'site'));

    const lua = parseLua(readFileSync(join(tmp, 'Data.lua'), 'utf8'));
    const site = (path) => JSON.parse(readFileSync(join(tmp, 'site', 'data', ...path), 'utf8'));
    const meta = site(['eu', 'meta.json']);
    const buckets = site(['regions.json']).buckets;
    const rows = new Map(site(['eu', 'houses', `${HORDE}.json`]).map((row) => [row[0], row]));

    // A load-on-demand data pack for the addon's client.
    assert.equal(lua.format, 1);
    const toc = readFileSync(join(tmp, 'AuctionLedger_Data_EU.toc'), 'utf8');
    const baseToc = readFileSync(join(here, '..', 'addon', 'AuctionLedger', 'AuctionLedger.toc'), 'utf8');
    assert.equal(/^## Interface: (.+)$/m.exec(toc)[1], /^## Interface: (\S+)/m.exec(baseToc)[1]);
    assert.match(toc, /^## Version: 2026-12-05$/m);
    assert.match(toc, /^## Dependencies: AuctionLedger$/m);
    assert.match(toc, /^## LoadOnDemand: 1$/m);
    assert.match(toc, /^Data\.lua$/m);

    assert.deepEqual(lua.days, meta.days);
    assert.deepEqual(lua.daySales, meta.sales);
    assert.equal(lua.lastScan, LAST_SCAN);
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

    // The names of the listed items, and the qualities that are not Common.
    // A quote is escaped for Lua.
    assert.deepEqual(lua.names,
      { 7909: 'Aquamarine', 12811: 'Righteous Orb', 14047: 'Runecloth', 14048: 'Bolt of \\"Fine\\" Runecloth' });
    assert.deepEqual(lua.qualities, { 7909: 2, 14048: 0 });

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
    assert.equal(lua.lastScan, Date.parse(`${dates.at(-2)}T00:00:00Z`) / 1000);
    assert.deepEqual(luaSeries(lua, HORDE, 14047, 'sale').filter((v) => v != null), [18]);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});
