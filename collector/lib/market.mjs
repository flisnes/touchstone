// Market metrics over one item's daily series in one house: estimated sales,
// sale price, price and sales trends, and a signal that names the pattern.
// build-site.mjs computes them for the browse table, and the website (which
// gets a copy of this file) for the item view, so both show the same values.
//
// Trends compare the last RECENT_DAYS days of the window with the days
// before. Sales counts depend on how often the scans ran (lib/sales.mjs), so
// the sales trend only compares days with the same scan rate.

export const RECENT_DAYS = 7;
// Days needed on each side of a comparison, and in the recent days for a sales rate.
export const MIN_COMPARE_DAYS = 3;
// Fewer units sold a day than this is a thin market.
export const THIN_PER_DAY = 1;
// Changes smaller than these count as flat.
export const PRICE_FLAT = 0.1;
export const SALES_FLAT = 0.2;
// A day with at least this many scans had hourly scans; fewer, two-hourly.
const HOURLY_SCANS = 18;
// A day with fewer scans was only partly collected and undercounts sales.
const MIN_DAY_SCANS = 8;

// series: { median, low, qty, sold, sale }, arrays with one value per window
// day (null where unknown). days: { scans, sales }, per window day the number
// of scans (null for a missing day) and whether the day has sales estimates.
// A day with sales estimates where the item has no value sold nothing.
export function marketStats(series, days) {
  const n = series.median.length;
  const recentStart = Math.max(0, n - RECENT_DAYS);
  const salesDays = [];
  for (let i = 0; i < n; i++) if (days.sales[i] && (days.scans[i] ?? 0) >= MIN_DAY_SCANS) salesDays.push(i);
  const soldOn = (i) => series.sold[i] ?? 0;

  const recentSales = salesDays.filter((i) => i >= recentStart);
  const soldPerDay = recentSales.length >= MIN_COMPARE_DAYS ? mean(recentSales.map(soldOn)) : null;
  const salePrice = weightedMedian(recentSales.filter((i) => series.sale[i] != null).map((i) => [series.sale[i], series.sold[i]]));

  let salesChange = null;
  if (soldPerDay != null && soldPerDay >= THIN_PER_DAY) {
    const hourly = (i) => (days.scans[i] ?? 0) >= HOURLY_SCANS;
    const cadence = hourly(recentSales.at(-1));
    const recent = recentSales.filter((i) => hourly(i) === cadence);
    const earlier = salesDays.filter((i) => i < recentStart && hourly(i) === cadence);
    if (recent.length >= MIN_COMPARE_DAYS && earlier.length >= MIN_COMPARE_DAYS) {
      salesChange = change(mean(recent.map(soldOn)), mean(earlier.map(soldOn)));
    }
  }

  const priceChange = change(
    medianOf(series.median.slice(recentStart).filter((v) => v != null), MIN_COMPARE_DAYS),
    medianOf(series.median.slice(0, recentStart).filter((v) => v != null), MIN_COMPARE_DAYS));

  const prices = series.median.filter((v) => v != null);
  const mid = medianOf(prices, MIN_COMPARE_DAYS);
  // Robust coefficient of variation: scaled MAD over the median.
  const volatility = mid ? (1.4826 * medianOf(prices.map((v) => Math.abs(v - mid)), 1)) / mid : null;

  const qty = lastValue(series.qty);
  const stockDays = soldPerDay > 0 && qty != null ? qty / soldPerDay : null;

  const stats = { soldPerDay, salePrice, priceChange, salesChange, volatility, stockDays };
  stats.signal = marketSignal(stats);
  return stats;
}

// The pattern of the price and sales trends: price and sales moving the same
// way is a change in demand, opposite ways a change in supply. Returns a key
// of SIGNALS, or null without enough sales data.
export function marketSignal({ soldPerDay, priceChange, salesChange }) {
  if (soldPerDay == null) return null;
  if (soldPerDay < THIN_PER_DAY) return 'thin';
  if (priceChange == null) return null;
  const p = direction(priceChange, PRICE_FLAT);
  const s = salesChange == null ? 0 : direction(salesChange, SALES_FLAT);
  if (p > 0) return s > 0 ? 'demand-up' : s < 0 ? 'supply-down' : 'price-up';
  if (p < 0) return s > 0 ? 'supply-up' : s < 0 ? 'demand-down' : 'price-down';
  return s > 0 ? 'sales-up' : s < 0 ? 'sales-down' : 'steady';
}

// label: short text for the table; text: what the pattern means.
export const SIGNALS = {
  'thin': {
    label: 'Thin market',
    text: 'Fewer than one sold a day in the last 7 days. A listing can wait days for a buyer, and a single sale or listing moves the price.',
  },
  'demand-up': {
    label: 'Demand rising',
    text: 'Price and sales are both up: more buyers want it, and they pay more.',
  },
  'demand-down': {
    label: 'Demand falling',
    text: 'Price and sales are both down: fewer buyers want it, even at lower prices.',
  },
  'supply-up': {
    label: 'Cheaper, selling more',
    text: 'The price is down and more units sell: more sellers compete, and buyers take the lower price. Margins shrink.',
  },
  'supply-down': {
    label: 'Pricier, selling less',
    text: 'The price is up and fewer units sell: fewer units are offered, and the buyers left pay more.',
  },
  'price-up': {
    label: 'Price rising',
    text: 'The price is up while sales hold: buyers accept the higher price.',
  },
  'price-down': {
    label: 'Price falling',
    text: 'The price is down without more sales: sellers undercut each other.',
  },
  'sales-up': {
    label: 'Selling more',
    text: 'More units sell at about the same price: a growing market.',
  },
  'sales-down': {
    label: 'Selling less',
    text: 'Fewer units sell at about the same price: a shrinking market.',
  },
  'steady': {
    label: 'Steady',
    text: 'Price and sales are about the same as before.',
  },
};

// The values as the generated data holds them (the website's tables and the
// addon's Data.lua), so that both show the same numbers. stockDays keeps two
// decimals because stock often lasts hours, not days.
export function roundMarket(stats) {
  return {
    ...stats,
    soldPerDay: round(stats.soldPerDay, 1),
    priceChange: round(stats.priceChange, 3),
    salesChange: round(stats.salesChange, 3),
    volatility: round(stats.volatility, 3),
    stockDays: round(stats.stockDays, 2),
  };
}

// Unit price at which half of the units sold; pairs of [price, units].
export function weightedMedian(pairs) {
  const sorted = pairs.filter(([, q]) => q > 0).sort((a, b) => a[0] - b[0]);
  const total = sorted.reduce((sum, [, q]) => sum + q, 0);
  let acc = 0;
  for (const [price, q] of sorted) {
    acc += q;
    if (acc * 2 >= total) return price;
  }
  return null;
}

function round(value, decimals) {
  return value == null ? null : Math.round(value * 10 ** decimals) / 10 ** decimals;
}

function direction(value, flat) {
  return Math.abs(value) < flat ? 0 : Math.sign(value);
}

function change(now, before) {
  return now != null && before ? now / before - 1 : null;
}

function mean(values) {
  return values.reduce((sum, v) => sum + v, 0) / values.length;
}

// Median, or null with fewer than min values.
function medianOf(values, min) {
  if (values.length < min || values.length === 0) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const mid = sorted.length >> 1;
  return sorted.length % 2 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
}

function lastValue(values) {
  for (let i = values.length - 1; i >= 0; i--) if (values[i] != null) return values[i];
  return null;
}
