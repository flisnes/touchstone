import assert from 'node:assert/strict';
import { test } from 'node:test';
import { addSales, compareHouse, houseState, weightedMedian } from './sales.mjs';
import { encodeHouse } from './scan.mjs';

const HOUR = 3600 * 1000;
const T0 = Date.UTC(2026, 11, 4, 10);

// commodities: [id, itemId, unitPrice, quantity, timeLeft]; items: [id, itemId, buyout, timeLeft, extra?]
function state(time, { commodities = [], items = [] }) {
  return houseState(encodeHouse({
    name: 'Test',
    lastModified: new Date(time).toUTCString(),
    commodities: commodities.map(([id, item, unit, quantity, left]) => ({ id, item: { id: item }, unit_price: unit, quantity, time_left: left })),
    items: items.map(([id, item, buyout, left, extra = {}]) => ({ id, item: { id: item, ...extra }, buyout, quantity: 1, time_left: left })),
  }));
}

test('a partly bought commodity auction sold the difference', () => {
  const before = state(T0, { commodities: [[1, 2589, 30, 20, 'VERY_LONG']] });
  const after = state(T0 + HOUR, { commodities: [[1, 2589, 30, 12, 'VERY_LONG']] });
  const c = compareHouse(before, after).get(2589);
  assert.equal(c.sold, 8);
  assert.deepEqual([...c.sales], [[30, 8]]);
});

test('a gone auction counts only if it cannot have expired', () => {
  const before = state(T0, { commodities: [[1, 10, 5, 1, 'LONG'], [2, 11, 5, 1, 'MEDIUM'], [3, 12, 5, 1, 'LONG']] });
  const hourLater = compareHouse(before, state(T0 + HOUR, {}));
  assert.equal(hourLater.get(10).sold, 1);
  assert.equal(hourLater.has(11), false);
  // LONG means at least 2 hours left, so after 4 hours it may have expired.
  assert.equal(compareHouse(before, state(T0 + 4 * HOUR, {})).has(12), false);
});

test('a loss above a cheaper auction that stayed was a cancel', () => {
  const before = state(T0, { commodities: [[1, 2589, 25, 10, 'VERY_LONG'], [2, 2589, 40, 5, 'VERY_LONG'], [3, 2589, 20, 10, 'VERY_LONG']] });
  const after = state(T0 + HOUR, { commodities: [[1, 2589, 25, 4, 'VERY_LONG']] });
  const c = compareHouse(before, after).get(2589);
  // 3 (20) and 6 units of 1 (25) were bought; 2 (40) was cancelled.
  assert.equal(c.sold, 16);
  assert.deepEqual([...c.sales].sort(), [[20, 10], [25, 6]]);
});

test('items differ by bonus lists but not by drop context', () => {
  const before = state(T0, { items: [
    [1, 4251, 1000, 'VERY_LONG', { bonus_lists: [1] }],
    [2, 4251, 900, 'VERY_LONG', { bonus_lists: [2] }],
    [3, 4251, 1200, 'VERY_LONG', { context: 1, bonus_lists: [1] }],
  ] });
  const after = state(T0 + HOUR, { items: [[2, 4251, 900, 'VERY_LONG', { bonus_lists: [2] }]] });
  // 1 was the cheapest of its variant; 3 is the same variant and pricier than
  // 1, which also left, so both count.
  assert.equal(compareHouse(before, after).get(4251).sold, 2);
  const kept = state(T0 + HOUR, { items: [[1, 4251, 1000, 'VERY_LONG', { bonus_lists: [1] }]] });
  // 3 left while the cheaper 1 of the same variant stayed; 2 is another variant.
  assert.deepEqual([...compareHouse(before, kept).get(4251).sales], [[900, 1]]);
});

test('unchanged data gives no comparison', () => {
  const s = state(T0, { commodities: [[1, 10, 5, 1, 'LONG']] });
  assert.equal(compareHouse(s, state(T0, {})), null);
});

test('day totals add up and the weighted median follows the units', () => {
  const day = new Map();
  addSales(day, new Map([[10, { sold: 3, sales: new Map([[5, 3]]) }]]));
  addSales(day, new Map([[10, { sold: 2, sales: new Map([[5, 1], [9, 1]]) }]]));
  assert.equal(day.get(10).sold, 5);
  assert.equal(weightedMedian(day.get(10).sales), 5);
  assert.equal(weightedMedian(new Map([[1, 1], [100, 3]])), 100);
  assert.equal(weightedMedian(new Map()), null);
});
