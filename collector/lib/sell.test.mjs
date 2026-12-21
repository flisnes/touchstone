import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { gzipSync } from 'node:zlib';
import { compareHouse, houseState } from './sales.mjs';
import { encodeHouse } from './scan.mjs';
import {
  CURVE, ITEM_WEIGHT, PRICE_EDGES, SELL_MODEL, PRICE_SHIFT, RATIO_EDGES, RATIO_MIDDLES, SELL_HOURS,
  SellDay, SellTracker, binOf, chance, curveAt, loadSell, priceBin, sellFile, sellShifts,
} from './sell.mjs';

const HOUR = 3600 * 1000;
const T0 = Date.UTC(2026, 11, 4, 10);

// commodities: [id, itemId, unitPrice, quantity, timeLeft]
function state(time, commodities = []) {
  return houseState(encodeHouse({
    name: 'Test',
    lastModified: new Date(time).toUTCString(),
    commodities: commodities.map(([id, item, unit, quantity, left]) => ({ id, item: { id: item }, unit_price: unit, quantity, time_left: left })),
    items: [],
  }));
}

// Runs the states of house 1 through a tracker, with 24 units sold a day and
// a usual price of 100 for item 10. Returns the tracker and the day.
function run(states, context = (_, item) => (item === 10 ? { perDay: 24, usual: 100 } : null)) {
  const tracker = new SellTracker();
  const day = new SellDay();
  for (let i = 1; i < states.length; i++) {
    compareHouse(states[i - 1], states[i], (id, _, outcome) => tracker.ended(1, id, outcome, states[i].time, day));
    tracker.born(1, states[i], context);
  }
  return { tracker, day };
}

test('the constants have a value per bin', () => {
  assert.equal(RATIO_MIDDLES.length, RATIO_EDGES.length + 1);
  for (const curve of CURVE) assert.equal(curve.length, RATIO_EDGES.length + 1);
  for (const shifts of PRICE_SHIFT) assert.equal(shifts.length, PRICE_EDGES.length + 1);
  assert.equal(CURVE.length, SELL_HOURS.length);
});

test('bins take their upper edge', () => {
  assert.equal(binOf(RATIO_EDGES, 0.01), 0);
  assert.equal(binOf(RATIO_EDGES, 0.05), 0);
  assert.equal(binOf(RATIO_EDGES, 0.06), 1);
  assert.equal(binOf(RATIO_EDGES, 1000), RATIO_EDGES.length);
  assert.equal(priceBin(1), 3);
  assert.equal(priceBin(null), PRICE_EDGES.length + 1);
});

test('the chance falls as the queue grows and with a price above the usual', () => {
  SELL_HOURS.forEach((_, window) => {
    let last = 1;
    for (let ratio = 0.01; ratio < 200; ratio *= 1.3) {
      const p = curveAt(window, ratio);
      assert.ok(p <= last + 1e-9, `window ${window}, ratio ${ratio}`);
      last = p;
    }
    assert.equal(curveAt(window, RATIO_MIDDLES[4]), CURVE[window][4]);
    assert.ok(chance(window, 0.5, priceBin(2.5)) < chance(window, 0.5, priceBin(1)));
    assert.ok(chance(window, 0.5, priceBin(1), 0.5) > chance(window, 0.5, priceBin(1)));
  });
});

test('a new auction is scored by the queue it met and counted when it ends', () => {
  const others = [[1, 10, 90, 4, 'VERY_LONG'], [2, 10, 100, 6, 'VERY_LONG'], [3, 10, 120, 50, 'VERY_LONG']];
  const { tracker, day } = run([
    state(T0, others),
    // An auction of 8 hours with 2 units at 100: 4 cheaper, half of 6 at its price.
    state(T0 + HOUR, [...others, [4, 10, 100, 2, 'LONG']]),
    // The cheaper auction sold as well; one that stayed would make it a cancel.
    state(T0 + 2 * HOUR, others.slice(1)),
  ]);
  assert.equal(tracker.open.get(1).size, 0);
  const house = day.houses.get(1);
  // Lowest price of the others 90 against a usual 100; queue of 9 against 2, 8 and 24 sold in the time.
  const price = priceBin(0.9);
  assert.deepEqual(house.bins[0][price][binOf(RATIO_EDGES, 4.5)], [1, 1]);
  assert.deepEqual(house.bins[1][price][binOf(RATIO_EDGES, 1.125)], [1, 1]);
  // It was posted for 8 hours, so it says nothing of 24.
  assert.deepEqual(house.bins[2].flat(2).reduce((a, b) => a + b, 0), 0);
  const counts = house.items.get(10);
  assert.deepEqual(counts.slice(0, 2), [1, 1]);
  assert.ok(Math.abs(counts[2] - chance(0, 4.5, price)) < 1e-9);
  assert.ok(Math.abs(counts[5] - chance(1, 1.125, price)) < 1e-9);
  assert.deepEqual(counts.slice(6), [0, 0, 0]);
});

test('an auction that sold late or expired did not sell in time', () => {
  const kept = (left) => [[4, 10, 100, 2, left]];
  const { day } = run([
    state(T0, []),
    state(T0 + HOUR, kept('LONG')),
    state(T0 + 2 * HOUR, kept('LONG')),
    state(T0 + 3 * HOUR, kept('LONG')),
    // Sold between 3 and 4 hours after it was first seen: not within 2 hours, within 8.
    state(T0 + 4 * HOUR, []),
  ]);
  const counts = day.houses.get(1).items.get(10);
  assert.deepEqual([counts[0], counts[1], counts[3], counts[4]], [1, 0, 1, 1]);

  const expired = run([
    state(T0, []),
    state(T0 + HOUR, [[4, 10, 100, 2, 'MEDIUM']]),
    state(T0 + 2 * HOUR, [[4, 10, 100, 2, 'SHORT']]),
    state(T0 + 3 * HOUR, []),
  ]).day.houses.get(1).items.get(10);
  assert.deepEqual(expired.slice(0, 2), [1, 0]);
  assert.equal(expired[3], 0);
});

test('a cancelled auction counts only for the time it stayed', () => {
  const cheap = [1, 10, 90, 400, 'VERY_LONG'];
  const mine = [4, 10, 100, 2, 'VERY_LONG'];
  const { day } = run([
    state(T0, [cheap]),
    state(T0 + HOUR, [cheap, mine]),
    state(T0 + 2 * HOUR, [cheap, mine]),
    state(T0 + 3 * HOUR, [cheap, mine]),
    // Gone above a cheaper auction that stayed: cancelled, about 3 hours old.
    state(T0 + 4 * HOUR, [cheap]),
  ]);
  const counts = day.houses.get(1).items.get(10);
  assert.deepEqual([counts[0], counts[1], counts[3], counts[6]], [1, 0, 0, 0]);
});

test('auctions of unknown items and after a long gap are not scored', () => {
  const { tracker } = run([
    state(T0, []),
    state(T0 + HOUR, [[1, 11, 100, 2, 'LONG']]),
    state(T0 + 4 * HOUR, [[1, 11, 100, 2, 'LONG'], [2, 10, 100, 2, 'LONG']]),
  ]);
  assert.equal(tracker.open.get(1), undefined);
});

test('shifts bring the expected share to the share that sold', () => {
  const dir = mkdtempSync(join(tmpdir(), 'sell-'));
  try {
    // Item 10 sold 60 of 100 where 50 were expected; item 11 has few auctions.
    const items = (n, sold, expected) => [n, sold, expected, n, sold, expected, 0, 0, 0];
    const day = (date, houseItems) => writeFileSync(sellFile(dir, date),
      gzipSync(JSON.stringify({ date, model: SELL_MODEL, houses: { 1: { bins: [], items: houseItems } } })));
    day('2026-12-01', { 10: items(40, 24, 20), 11: items(5, 5, 1) });
    day('2026-12-02', { 10: items(60, 36, 30), 20: items(900, 300, 450) });
    // A day written with other constants is left out.
    writeFileSync(sellFile(dir, '2026-12-03'), gzipSync(JSON.stringify({ date: '2026-12-03', model: SELL_MODEL - 1,
      houses: { 1: { bins: [], items: { 10: items(1000, 0, 500) } } } })));
    const { houses, daysFound } = loadSell(dir, ['2026-11-30', '2026-12-01', '2026-12-02', '2026-12-03']);
    assert.equal(daysFound, 2);
    const house = houses.get(1);
    assert.deepEqual(house.items.get(10).slice(0, 3), [100, 60, 50]);
    assert.deepEqual(house.total.slice(0, 3), [1005, 365, 501]);

    const logit = (p) => Math.log(p / (1 - p));
    const shifts = sellShifts(house);
    const houseShift = (logit(365 / 1005) - logit(501 / 1005)) * 1005 / (1005 + ITEM_WEIGHT);
    assert.ok(Math.abs(shifts.house[0] - houseShift) < 1e-9);
    assert.equal(shifts.house[2], 0);
    // Five auctions hardly move an item from its house.
    assert.ok(Math.abs(shifts.items.get(11)[0] - houseShift) < 0.15);
    const own = logit(0.6) - logit(0.5);
    assert.ok(Math.abs(shifts.items.get(10)[0] - (100 * own + ITEM_WEIGHT * houseShift) / (100 + ITEM_WEIGHT)) < 1e-9);
    assert.equal(shifts.items.get(10)[2], null);
  } finally {
    rmSync(dir, { recursive: true });
  }
});
