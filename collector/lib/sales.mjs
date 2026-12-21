// Estimated sales, from following auction ids from one scan to the next
// (docs/ideas.md, section 4). The API sends no sales, so units are counted
// as sold when they leave an auction before it can have expired:
//
// - An auction that is still there with a lower quantity sold the difference
//   (commodities are bought in part).
// - An auction that is gone sold, unless it may have expired. Two things tell
//   the earliest time an auction can expire: the time left when it was last
//   seen, and when it was posted. An auction that is new in a scan was posted
//   after the scan before, and the time left of a new auction tells which of
//   Forever's three durations it has, so it cannot expire before that scan's
//   time plus its duration. The second bound is what counts a 2-hour auction
//   at all with a scan an hour, and a sale in any auction's last two hours.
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
// Forever's auctions last 2, 8 or 24 hours. The shortest of them, in seconds,
// that an auction with this time left can have: one of 8 hours is LONG for
// its first 6 hours, one of 24 hours VERY_LONG for its first 12.
const DURATION = { SHORT: 2 * 3600, MEDIUM: 2 * 3600, LONG: 8 * 3600, VERY_LONG: 24 * 3600 };
// With the scan before less than this many seconds back, that shortest
// duration is the duration of a new auction: a longer one would still show
// more time left.
const MAX_BIRTH_GAP = 6 * 3600;

// The live auctions of one house for compareHouse. Bid-only auctions have no
// price and are left out. expires, after and duration are compareHouse's
// notes, 0 until it has made them.
export function houseState(house) {
  const { items, commodities } = decodeHouse(house);
  const auctions = new Map();
  for (const a of commodities) {
    auctions.set(a.id, { item: a.item.id, variant: a.item.id, unit: a.unit_price, qty: a.quantity, left: a.time_left,
      expires: 0, after: 0, duration: 0 });
  }
  for (const a of items) {
    if (!a.buyout) continue;
    const { id, context, ...rest } = a.item;
    // The drop context does not change the item; bonus lists and modifiers can.
    const variant = Object.keys(rest).length > 0 ? `${id}:${JSON.stringify(rest)}` : id;
    auctions.set(a.id, { item: id, variant, unit: a.buyout / a.quantity, qty: a.quantity, left: a.time_left,
      expires: 0, after: 0, duration: 0 });
  }
  return { time: Date.parse(house.lastModified) || null, auctions };
}

// Returns Map itemId -> { sold, sales: Map unitPrice -> quantity }
// between two states of one house, or null when the house's data did not
// change or the time between them is unknown.
//
// It also notes on the auctions of `after` what the next comparison needs:
// expires, the earliest time in milliseconds at which the auction can expire,
// and for an auction that was new in a scan, after, the time of the scan
// before that in milliseconds, and duration, its duration in seconds; both
// are 0 when the duration is not known. after.fresh lists the ids of the
// auctions that are new.
// onEnd(id, auction, outcome) is called for every auction of `before` that is
// gone, with outcome "sold", "expired" (it may have expired) or "cancelled".
export function compareHouse(before, after, onEnd = null) {
  if (before.time == null || after.time == null || after.time <= before.time) return null;
  const gap = (after.time - before.time) / 1000;

  // Cheapest unit price per variant among auctions in both states.
  const cap = new Map();
  for (const [id, a] of before.auctions) {
    if (!after.auctions.has(id)) continue;
    if (!(cap.get(a.variant) <= a.unit)) cap.set(a.variant, a.unit);
  }

  const out = new Map();
  const count = (a, units) => {
    if (!out.has(a.item)) out.set(a.item, { sold: 0, sales: new Map() });
    const e = out.get(a.item);
    e.sold += units;
    e.sales.set(a.unit, (e.sales.get(a.unit) ?? 0) + units);
  };
  for (const [id, a] of before.auctions) {
    const now = after.auctions.get(id);
    const cancelled = a.unit > (cap.get(a.variant) ?? Infinity);
    // The first state of a run has no notes: the time left when seen then.
    const expires = a.expires || before.time + (MIN_LEFT[a.left] ?? 0) * 1000;
    if (now) {
      now.expires = Math.max(expires, after.time + (MIN_LEFT[now.left] ?? 0) * 1000);
      now.after = a.after;
      now.duration = a.duration;
      const lost = Math.max(0, a.qty - now.qty);
      if (lost > 0 && !cancelled) count(a, lost);
      continue;
    }
    const outcome = after.time > expires + SLACK * 1000 ? 'expired' : cancelled ? 'cancelled' : 'sold';
    if (outcome === 'sold') count(a, a.qty);
    if (onEnd) onEnd(id, a, outcome);
  }
  // The auctions without a note are new.
  after.fresh = [];
  for (const [id, a] of after.auctions) {
    if (a.expires !== 0) continue;
    const duration = DURATION[a.left] ?? 0;
    a.expires = Math.max(after.time + (MIN_LEFT[a.left] ?? 0) * 1000, before.time + duration * 1000);
    if (duration && gap < MAX_BIRTH_GAP) {
      a.after = before.time;
      a.duration = duration;
    }
    after.fresh.push(id);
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
