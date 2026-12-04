// Estimated sales, from following auction ids from one scan to the next
// (docs/ideas.md, section 4). The API sends no sales, so units are counted
// as sold when they leave an auction before it can have expired:
//
// - An auction that is still there with a lower quantity sold the difference
//   (commodities are bought in part).
// - An auction that is gone sold, unless it may have expired: it was last
//   seen with less time left than the time between the two scans.
// - Buyers take the cheapest of identical goods: commodities are bought
//   cheapest first, and the browse list sorts identical items by price. A
//   loss priced above an identical auction that is in both scans was
//   cancelled, since that cheaper auction was available the whole time.
//
// Auctions posted and sold between two scans are never seen, and a cancel
// of the cheapest auction looks like a sale, so the counts are estimates,
// low for fast-selling goods.
import { decodeHouse } from './scan.mjs';

// Least time left, in seconds, for each time_left value.
const MIN_LEFT = { SHORT: 0, MEDIUM: 30 * 60, LONG: 2 * 3600, VERY_LONG: 12 * 3600 };
// The API's data times vary by a few minutes from hour to hour.
const SLACK = 10 * 60;

// The live auctions of one house for compareHouse. Bid-only auctions have no
// price and are left out.
export function houseState(house) {
  const { items, commodities } = decodeHouse(house);
  const auctions = new Map();
  for (const a of commodities) {
    auctions.set(a.id, { item: a.item.id, variant: a.item.id, unit: a.unit_price, qty: a.quantity, left: a.time_left });
  }
  for (const a of items) {
    if (!a.buyout) continue;
    const { id, context, ...rest } = a.item;
    // The drop context does not change the item; bonus lists and modifiers can.
    const variant = Object.keys(rest).length > 0 ? `${id}:${JSON.stringify(rest)}` : id;
    auctions.set(a.id, { item: id, variant, unit: a.buyout / a.quantity, qty: a.quantity, left: a.time_left });
  }
  return { time: Date.parse(house.lastModified) || null, auctions };
}

// Returns Map itemId -> { sold, sales: Map unitPrice -> quantity }
// between two states of one house, or null when the house's data did not
// change or the time between them is unknown.
export function compareHouse(before, after) {
  if (before.time == null || after.time == null || after.time <= before.time) return null;
  const gap = (after.time - before.time) / 1000;

  // Cheapest unit price per variant among auctions in both states.
  const cap = new Map();
  for (const [id, a] of before.auctions) {
    if (!after.auctions.has(id)) continue;
    if (!(cap.get(a.variant) <= a.unit)) cap.set(a.variant, a.unit);
  }

  const out = new Map();
  const entry = (item) => {
    if (!out.has(item)) out.set(item, { sold: 0, sales: new Map() });
    return out.get(item);
  };
  for (const [id, a] of before.auctions) {
    const now = after.auctions.get(id);
    let lost = 0;
    if (now) lost = Math.max(0, a.qty - now.qty);
    else if ((MIN_LEFT[a.left] ?? 0) + SLACK >= gap) lost = a.qty;
    if (lost === 0 || a.unit > (cap.get(a.variant) ?? Infinity)) continue;
    const e = entry(a.item);
    e.sold += lost;
    e.sales.set(a.unit, (e.sales.get(a.unit) ?? 0) + lost);
  }
  return out;
}

// Adds one comparison into a day's totals (Map itemId -> same shape).
export function addSales(day, comparison) {
  for (const [item, c] of comparison) {
    const e = day.get(item);
    if (!e) {
      day.set(item, c);
      continue;
    }
    e.sold += c.sold;
    for (const [unit, q] of c.sales) e.sales.set(unit, (e.sales.get(unit) ?? 0) + q);
  }
}

// Unit price at which half of the units sold, or null. sales maps unit
// prices to quantities.
export function weightedMedian(sales) {
  if (sales.size === 0) return null;
  const sorted = [...sales].sort((a, b) => a[0] - b[0]);
  const total = sorted.reduce((sum, [, q]) => sum + q, 0);
  let acc = 0;
  for (const [unit, q] of sorted) {
    acc += q;
    if (acc * 2 >= total) return Math.round(unit);
  }
  return Math.round(sorted.at(-1)[0]);
}
