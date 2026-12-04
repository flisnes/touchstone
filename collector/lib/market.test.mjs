import assert from 'node:assert/strict';
import { test } from 'node:test';
import { THIN_PER_DAY, marketSignal, marketStats, weightedMedian } from './market.mjs';

const N = 29;
const fill = (v) => new Array(N).fill(v);
const days = (scans = 13) => ({ scans: fill(scans), sales: fill(true) });
// Recent: the last 7 days of the window.
const split = (earlier, recent) => Array.from({ length: N }, (_, i) => (i >= N - 7 ? recent : earlier));

function series({ median = fill(100), sold = fill(10), sale = fill(95), qty = fill(50) } = {}) {
  return { median, low: fill(90), qty, sold, sale };
}

test('steady prices and sales', () => {
  const m = marketStats(series(), days());
  assert.equal(m.soldPerDay, 10);
  assert.equal(m.salePrice, 95);
  assert.equal(m.priceChange, 0);
  assert.equal(m.salesChange, 0);
  assert.equal(m.stockDays, 5);
  assert.equal(m.volatility, 0);
  assert.equal(m.signal, 'steady');
});

test('price and sales moving together is demand, apart is supply', () => {
  assert.equal(marketStats(series({ median: split(100, 130), sold: split(10, 15) }), days()).signal, 'demand-up');
  assert.equal(marketStats(series({ median: split(100, 70), sold: split(10, 5) }), days()).signal, 'demand-down');
  assert.equal(marketStats(series({ median: split(100, 70), sold: split(10, 15) }), days()).signal, 'supply-up');
  assert.equal(marketStats(series({ median: split(100, 130), sold: split(10, 5) }), days()).signal, 'supply-down');
  assert.equal(marketStats(series({ median: split(100, 130) }), days()).signal, 'price-up');
  assert.equal(marketStats(series({ sold: split(10, 15) }), days()).signal, 'sales-up');
});

test('fewer than one sale a day is a thin market', () => {
  const sold = fill(null);
  sold[N - 2] = 3;
  const m = marketStats(series({ sold }), days());
  assert.ok(m.soldPerDay < THIN_PER_DAY);
  assert.equal(m.signal, 'thin');
});

test('sales are compared only between days with the same scan rate', () => {
  const scans = split(13, 24);
  // Hourly scans see more sales; with no earlier hourly days there is no sales trend.
  const m = marketStats(series({ sold: split(10, 13) }), { scans, sales: fill(true) });
  assert.equal(m.salesChange, null);
  assert.equal(m.signal, 'steady');
});

test('days without estimates give no sales figures', () => {
  const m = marketStats(series({ sold: fill(null), sale: fill(null) }), { scans: fill(13), sales: fill(false) });
  assert.equal(m.soldPerDay, null);
  assert.equal(m.signal, null);
  assert.equal(marketSignal({ soldPerDay: 5, priceChange: null, salesChange: null }), null);
});

test('a partly collected day does not count for sales', () => {
  const scans = fill(13);
  scans[N - 1] = 3;
  const sold = fill(10);
  sold[N - 1] = 1;
  assert.equal(marketStats(series({ sold }), { scans, sales: fill(true) }).soldPerDay, 10);
});

test('the sale price is weighted by units sold', () => {
  assert.equal(weightedMedian([[10, 1], [20, 5], [30, 1]]), 20);
  assert.equal(weightedMedian([[10, 0]]), null);
});
