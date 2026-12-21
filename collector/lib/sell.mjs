// The chance that a new auction sells out within 2, 8 or 24 hours, the
// lengths an auction can have, for the addon's table in the sell view.
//
// What decides it, from following the auctions of the EU houses through
// hourly scans (CURVE and PRICE_SHIFT are fitted to those that ended from
// 2026-12-12 to 2026-12-20, about 48 million of 2 hours or more, 33 million
// of 8 or more and 7 million of 24; the days before had scans every two
// hours in the week behind their usual sales, which counts fewer of them):
//
// - The queue: the units that must sell before the auction is sold out (the
//   cheaper ones, half of those at the same price, and its own), over the
//   units the item usually sells in that time (market.soldPerDay of
//   lib/market.mjs). CURVE has the share that sold by that ratio, per bin of
//   it; between the middles of two bins the share is interpolated.
// - The price level: the lowest price of the other auctions over the item's
//   usual lowest price (the median of the window, "low.median" in the data
//   pack). Above the usual price more sellers come and undercut. PRICE_SHIFT
//   moves the log-odds by that ratio.
// - The item: how its auctions did against the two above, as one more shift
//   of the log-odds per house and item, fitted from the last SELL_DAYS days.
//
// CURVE and PRICE_SHIFT are constants; the shifts per house and item are
// fitted on every run. aggregate.mjs scores each new auction with the
// constants alone and writes per day, to <data>/sell/<region>/<day>.json.gz,
// how many were scored, how many sold out in time and how many the constants
// expected, per house and item, so the file of a day does not depend on an
// earlier fit. It also counts them per bin of the two ratios (bins), from
// which the constants can be fitted again. build-lua.mjs puts the constants
// and the shifts into the data pack, and the addon (Sell.lua) does the same
// sum with the auctions the auction house shows.
//
// An auction counts for a length only if it was posted for at least that
// long. One that left while it could still have sold (a cancel) counts for
// the lengths that had passed, and one that may have expired as unsold.
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { gunzipSync } from 'node:zlib';
import { marketStats } from './market.mjs';
import { WINDOW_DAYS, addDays } from './retention.mjs';
import { seriesStats } from './window-stats.mjs';
import { loadWindow } from './window.mjs';

// Raise this with every change of the constants below: the day files written
// with other constants are then left out of the shifts.
export const SELL_MODEL = 1;
// The lengths of an auction, in hours.
export const SELL_HOURS = [2, 8, 24];
// Days of outcomes behind the shifts per house and item.
export const SELL_DAYS = 14;
// Upper edges of the bins of queue over usual sales; one more bin above the last.
export const RATIO_EDGES = [0.05, 0.1, 0.2, 0.35, 0.5, 0.75, 1, 1.5, 2, 3, 5, 10, 30];
// Share sold per ratio bin, for each of SELL_HOURS.
export const CURVE = [
  [0.78, 0.696, 0.608, 0.51, 0.424, 0.338, 0.262, 0.192, 0.137, 0.103, 0.075, 0.055, 0.034, 0.02],
  [0.865, 0.761, 0.639, 0.479, 0.353, 0.27, 0.215, 0.178, 0.145, 0.119, 0.091, 0.072, 0.064, 0.048],
  [0.883, 0.742, 0.583, 0.419, 0.321, 0.249, 0.193, 0.158, 0.127, 0.105, 0.089, 0.089, 0.075, 0.059],
];
// Upper edges of the bins of lowest price over usual lowest price; one more above.
export const PRICE_EDGES = [0.7, 0.85, 0.95, 1.05, 1.2, 1.5, 2];
// Shift of the log-odds per price bin, for each of SELL_HOURS.
export const PRICE_SHIFT = [
  [0.28, 0.43, 0.39, 0.25, -0.16, -0.36, -0.52, -1.06],
  [0.45, 0.64, 0.56, 0.38, -0.26, -0.62, -0.87, -1.59],
  [0.36, 0.75, 0.7, 0.46, -0.25, -0.72, -1.04, -1.89],
];
// An item's shift is pulled toward its house's as if the house added this
// many auctions that did as the house's do.
export const ITEM_WEIGHT = 300;
// A new auction is scored only if the scan before is at most this many
// seconds older: then it was posted in that hour, and the queue it met is known.
const MAX_FIRST_GAP = 80 * 60;

const logit = (p) => Math.log(p / (1 - p));
const clamp = (p) => Math.min(0.99, Math.max(0.01, p));

// The ratio in the middle of each bin of RATIO_EDGES, on a logarithmic scale.
export const RATIO_MIDDLES = [RATIO_EDGES[0] / 2,
  ...RATIO_EDGES.slice(1).map((edge, i) => Math.sqrt(edge * RATIO_EDGES[i])), RATIO_EDGES.at(-1) * 2];
const LOG_MIDDLES = RATIO_MIDDLES.map(Math.log);

// The share of CURVE for a ratio of queue over usual sales: window is an
// index into SELL_HOURS.
export function curveAt(window, ratio) {
  const curve = CURVE[window];
  const x = Math.log(ratio);
  if (!(x > LOG_MIDDLES[0])) return curve[0];
  for (let i = 1; i < LOG_MIDDLES.length; i++) {
    if (x <= LOG_MIDDLES[i]) {
      const part = (x - LOG_MIDDLES[i - 1]) / (LOG_MIDDLES[i] - LOG_MIDDLES[i - 1]);
      return curve[i - 1] + part * (curve[i] - curve[i - 1]);
    }
  }
  return curve.at(-1);
}

export function binOf(edges, value) {
  let bin = 0;
  while (bin < edges.length && value > edges[bin]) bin++;
  return bin;
}

// The bin of a price ratio; the one after the last for an unknown ratio.
export function priceBin(ratio) {
  return ratio > 0 ? binOf(PRICE_EDGES, ratio) : PRICE_EDGES.length + 1;
}

// The chance by the constants, with the shift of a house or an item if given.
export function chance(window, ratio, priceBinIndex, shift = 0) {
  const x = logit(clamp(curveAt(window, ratio))) + (PRICE_SHIFT[window][priceBinIndex] ?? 0) + shift;
  return 1 / (1 + Math.exp(-x));
}

// What the data pack built on the morning of `day` tells of an item, from the
// daily files of the window before that day: returns a function of a house id
// and an item id that gives { perDay, usual }, the units sold a day and the
// usual lowest price, each null when unknown.
export function sellContext(dailyDir, day) {
  const dates = Array.from({ length: WINDOW_DAYS }, (_, i) => addDays(day, i - WINDOW_DAYS));
  const { houses, days } = loadWindow(dailyDir, dates);
  const known = new Map();
  return (houseId, itemId) => {
    const key = houseId * 1e7 + itemId;
    if (!known.has(key)) {
      const series = houses.get(houseId)?.items.get(itemId);
      known.set(key, series ? {
        perDay: marketStats(series, days).soldPerDay,
        usual: seriesStats(series.low)?.median ?? null,
      } : null);
    }
    return known.get(key);
  };
}

// The outcomes of one day: per house the counts per bin and per item.
export class SellDay {
  constructor() {
    this.houses = new Map();
  }

  // One auction (a record of SellTracker), for one length: whether it sold
  // out in time.
  add(houseId, record, window, sold) {
    let house = this.houses.get(houseId);
    if (!house) {
      house = {
        bins: SELL_HOURS.map(() => Array.from({ length: PRICE_EDGES.length + 2 },
          () => Array.from({ length: RATIO_EDGES.length + 1 }, () => [0, 0]))),
        items: new Map(),
      };
      this.houses.set(houseId, house);
    }
    const bin = house.bins[window][record.price][binOf(RATIO_EDGES, record.ratio[window])];
    bin[0]++;
    bin[1] += sold;
    let item = house.items.get(record.item);
    if (!item) house.items.set(record.item, item = new Array(3 * SELL_HOURS.length).fill(0));
    item[3 * window]++;
    item[3 * window + 1] += sold;
    item[3 * window + 2] += chance(window, record.ratio[window], record.price);
  }

  // The day's file: per house, bins[window][price bin][ratio bin] = [auctions,
  // sold], and items[item] = [auctions, sold, expected] for each of hours.
  toJSON(date, region) {
    const houses = {};
    for (const [id, house] of this.houses) {
      const items = {};
      for (const [item, counts] of house.items) items[item] = counts.map((v) => Math.round(v * 1000) / 1000);
      houses[id] = { bins: house.bins, items };
    }
    return { date, region, model: SELL_MODEL, hours: SELL_HOURS, ratioEdges: RATIO_EDGES, priceEdges: PRICE_EDGES, houses };
  }
}

// Follows the scored auctions of every house from the scan that first has
// them to the one that no longer does.
export class SellTracker {
  constructor() {
    this.open = new Map();    // house id -> Map auction id -> record
  }

  clear() {
    this.open.clear();
  }

  // Scores the new auctions of a house's state (lib/sales.mjs, after
  // compareHouse has noted them): those of items without variants whose
  // usual sales are known. context is sellContext() for the scan's day.
  // A record has the item, when the auction was posted (milliseconds), its
  // duration (seconds), the bin of the price level and, per length, the
  // queue over the usual sales (ratio).
  born(houseId, state, context) {
    const fresh = [];
    const lists = new Map();
    for (const id of state.fresh ?? []) {
      const a = state.auctions.get(id);
      if (!a.duration || a.variant !== a.item || state.time - a.after > MAX_FIRST_GAP * 1000) continue;
      const known = context(houseId, a.item);
      if (!(known?.perDay > 0)) continue;
      fresh.push([id, a, known]);
      lists.set(a.item, null);
    }
    if (fresh.length === 0) return;
    // Per item: its prices, cheapest first, and at each the units, the
    // auctions and the units that are cheaper.
    for (const a of state.auctions.values()) {
      if (a.variant !== a.item || !lists.has(a.item)) continue;
      let list = lists.get(a.item);
      if (!list) lists.set(a.item, list = new Map());
      const level = list.get(a.unit);
      if (level) {
        level.units += a.qty;
        level.auctions++;
      } else {
        list.set(a.unit, { unit: a.unit, units: a.qty, auctions: 1, below: 0 });
      }
    }
    for (const [item, list] of lists) {
      const levels = [...list.values()].sort((x, y) => x.unit - y.unit);
      let below = 0;
      for (const level of levels) {
        level.below = below;
        below += level.units;
      }
      lists.set(item, { byUnit: list, levels });
    }
    if (!this.open.has(houseId)) this.open.set(houseId, new Map());
    const open = this.open.get(houseId);
    for (const [id, a, known] of fresh) {
      const { byUnit, levels } = lists.get(a.item);
      const level = byUnit.get(a.unit);
      const ahead = level.below + (level.units - a.qty) / 2;
      // The lowest price of the other auctions.
      const low = levels[0] !== level || level.auctions > 1 ? levels[0].unit : levels[1]?.unit ?? null;
      open.set(id, {
        item: a.item,
        // Between the scan before and this one, so on average half-way.
        posted: (a.after + state.time) / 2,
        duration: a.duration,
        price: priceBin(known.usual > 0 ? (low ?? a.unit) / known.usual : null),
        ratio: SELL_HOURS.map((hours) => (ahead + a.qty) / (known.perDay * hours / 24)),
      });
    }
  }

  // An auction is gone at `time` (milliseconds) with the outcome compareHouse
  // gave. Counts it into day (a SellDay), or only forgets it without one.
  ended(houseId, id, outcome, time, day) {
    const open = this.open.get(houseId);
    const record = open?.get(id);
    if (!record) return;
    open.delete(id);
    if (!day) return;
    const age = (time - record.posted) / 3600e3;
    SELL_HOURS.forEach((hours, window) => {
      if (record.duration < hours * 3600) return;
      if (outcome === 'sold') day.add(houseId, record, window, age <= hours ? 1 : 0);
      else if (outcome === 'expired' || age >= hours) day.add(houseId, record, window, 0);
    });
  }
}

export function sellFile(dir, date) {
  return join(dir, `${date}.json.gz`);
}

// Sums the files of the dates that exist and were written with the constants
// of now. Returns Map house id -> { total, items: Map item id -> counts },
// counts as in a day's file, and the number of days found.
export function loadSell(dir, dates) {
  const houses = new Map();
  let daysFound = 0;
  for (const date of dates) {
    const file = sellFile(dir, date);
    if (!existsSync(file)) continue;
    const day = JSON.parse(gunzipSync(readFileSync(file)));
    if (day.model !== SELL_MODEL) continue;
    daysFound++;
    for (const [id, src] of Object.entries(day.houses)) {
      const houseId = Number(id);
      if (!houses.has(houseId)) houses.set(houseId, { total: new Array(3 * SELL_HOURS.length).fill(0), items: new Map() });
      const house = houses.get(houseId);
      for (const [item, counts] of Object.entries(src.items)) {
        const itemId = Number(item);
        if (!house.items.has(itemId)) house.items.set(itemId, new Array(counts.length).fill(0));
        const sum = house.items.get(itemId);
        counts.forEach((v, i) => {
          sum[i] += v;
          house.total[i] += v;
        });
      }
    }
  }
  return { houses, daysFound };
}

// The shift of the log-odds that brings what the constants expected to what
// happened, for each of SELL_HOURS; 0 without auctions.
function shiftsOf(counts) {
  return SELL_HOURS.map((_, window) => {
    const [n, sold, expected] = counts.slice(3 * window, 3 * window + 3);
    return n > 0 ? logit(clamp(sold / n)) - logit(clamp(expected / n)) : 0;
  });
}

// The shifts of a house from loadSell: { house: [per window], items: Map item
// id -> [per window] }. The house's shift is pulled toward 0 and an item's
// toward the house's, both by ITEM_WEIGHT; a window in which the item has no
// auction is null. An item is in items if any of its auctions was followed,
// which is what tells the addon that the chance applies to it.
export function sellShifts({ total, items }) {
  const house = shiftsOf(total).map((shift, window) => total[3 * window] * shift / (total[3 * window] + ITEM_WEIGHT));
  const out = new Map();
  for (const [item, counts] of items) {
    const raw = shiftsOf(counts);
    const shifts = raw.map((shift, window) => {
      const n = counts[3 * window];
      return n > 0 ? (n * shift + ITEM_WEIGHT * house[window]) / (n + ITEM_WEIGHT) : null;
    });
    if (shifts.some((v) => v != null)) out.set(item, shifts);
  }
  return { house, items: out };
}
