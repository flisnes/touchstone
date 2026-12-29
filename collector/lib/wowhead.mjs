// Names, quality, icons and tooltip lines from Wowhead, for the items that
// Blizzard's item API does not have: those of the newest Forever patches,
// which the client itself gets from the server on demand. And tooltip lines
// alone for the items the API only has as they are in Classic Era, many of
// which Forever changed (Staff of Jordan, 873, has other stats).
//
// The source is the data behind Wowhead's tooltips, one request per item:
//   { name, quality: 4, icon: "7949972" | "inv_scroll_03", tooltip: "<table>..." }
// It is not a documented API, so everything here fails softly: an item that
// cannot be read stays as it was: without a name, or with its tooltip of
// Classic Era. And it is asked sparingly: see fillFromWowhead and
// foreverTooltips.
//
// The icon is a name on Wowhead's image host (ICON_BASE), kept as a string
// to tell it from the file ids of Blizzard's icons, which are numbers.
import { mapLimit } from './bnet.mjs';
import { QUALITIES } from './catalog.mjs';

export const TOOLTIP_URL = 'https://nether.wowhead.com/forever/tooltip/item/';
export const ICON_BASE = 'https://wow.zamimg.com/images/wow/icons/large/';
// The marker of these items in the catalog and in the website's item list.
export const SOURCE = 'wowhead';

const MAX_ATTEMPTS = 3;
// Requests that failed in a row, after which the rest is skipped.
const GIVE_UP_AFTER = 10;
// Days after which every item is asked for again.
export const REFRESH_DAYS = 7;
// Days an answer is carried over at most without being renewed.
export const MAX_AGE_DAYS = 29;

// Returns { items: Map of id to { name, quality, icon, lines }, failed }: failed
// has the ids that could not be asked for. Ids Wowhead does not know are in
// neither. pause is a time in ms that each of the `concurrency` workers waits
// after an answer, for a long list.
export async function fetchWowheadItems(ids, { fetch = globalThis.fetch, concurrency = 4, wait = sleep, pause = 0 } = {}) {
  const items = new Map();
  const failed = [];
  let streak = 0;   // failures since the last answer
  await mapLimit([...ids], concurrency, async (id) => {
    if (streak >= GIVE_UP_AFTER) {
      failed.push(id);
      return;
    }
    try {
      const body = await getJson(fetch, `${TOOLTIP_URL}${id}`, wait);
      streak = 0;
      const item = body && wowheadItem(body);
      if (item) items.set(id, item);
      if (pause > 0) await wait(pause);
    } catch {
      streak++;
      failed.push(id);
    }
  });
  return { items, failed };
}

async function getJson(fetch, url, wait) {
  for (let attempt = 1; ; attempt++) {
    let res;
    try {
      res = await fetch(url, { headers: { Accept: 'application/json' }, signal: AbortSignal.timeout(20000) });
      if (res.ok) return await res.json();
      await res.body?.cancel();
    } catch (err) {
      if (attempt >= MAX_ATTEMPTS) throw err;
      await wait(2000 * attempt);
      continue;
    }
    if (res.status === 404) return null;
    const retryable = res.status === 429 || res.status >= 500;
    if (!retryable || attempt >= MAX_ATTEMPTS) throw new Error(`GET ${url}: HTTP ${res.status}`);
    await wait(2000 * attempt);
  }
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

// The item of one answer, or null if it has no name.
export function wowheadItem(body) {
  const name = typeof body?.name === 'string' ? body.name.trim() : '';
  if (!name) return null;
  const quality = Number.isInteger(body.quality) ? QUALITIES[body.quality] ?? null : null;
  const icon = /^[a-z0-9_.-]+$/i.test(String(body.icon ?? '')) ? String(body.icon).toLowerCase() : null;
  return { name, quality, icon, lines: wowheadLines(body.tooltip, name, quality) };
}

const STYLES = { q: 'y', q0: 'd', q1: '', q2: 'g', q3: '#0070dd', q4: '#a335ee', q5: '#ff8000' };
const MONEY = { moneygold: 10000, moneysilver: 100, moneycopper: 1 };
const ENTITIES = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ' };
const VOID = new Set(['br', 'img', 'hr']);

// The tooltip's HTML as lines in the format of lib/tooltip.mjs, starting with
// the name. What Wowhead adds to the game's tooltip (drop chances and such,
// marked "whtt-extra") is left out.
export function wowheadLines(html, name, quality) {
  const lines = [];
  const stack = [];       // open elements: { tag, style, skip, indent, money }
  let line = null;        // { left: [], right: [], style }
  let inRight = false;
  let copper = null;      // the sell price being read

  const flush = () => {
    if (!line) return;
    const left = line.left.join('').replace(/\s+/g, ' ').trim().replace(/^(\(\d+\) Set) :/, '$1:');
    const right = line.right.join('').replace(/\s+/g, ' ').trim();
    const text = (left ? line.indent : '') + left;
    if (text && right) lines.push([text, line.style ?? '', right]);
    else if (text || right) lines.push(line.style ? [text || right, line.style] : [text || right]);
    line = null;
  };
  const gap = () => {
    if (lines.length > 0 && lines.at(-1).length > 0) lines.push([]);
  };
  const top = (key) => stack.findLast((e) => e[key] != null)?.[key];

  for (const [token, closing, tag, attrs] of String(html ?? '').matchAll(/<!--[\s\S]*?-->|<(\/?)([a-zA-Z0-9]+)([^>]*)>|[^<]+/g)) {
    if (token.startsWith('<!--')) continue;
    const skipping = stack.some((e) => e.skip);
    if (tag === undefined) {
      if (skipping) continue;
      const text = decode(token);
      const money = top('money');
      if (money != null) {
        if (money > 0 && /^\s*\d+\s*$/.test(text)) copper += money * Number(text);
        continue;
      }
      if (!text.trim() && !line) continue;
      line ??= { left: [], right: [], style: null, indent: top('indent') ?? '' };
      if (line.style == null && text.trim()) line.style = top('style') ?? '';
      (inRight ? line.right : line.left).push(text);
      continue;
    }

    const kind = tag.toLowerCase();
    if (closing) {
      const at = stack.findLastIndex((e) => e.tag === kind);
      if (at < 0) continue;
      const [open] = stack.splice(at);
      if (skipping) continue;
      if (open.money === 0) {
        // Only the item's own: a recipe's tooltip also has the price of what it makes.
        if (copper > 0 && !lines.some((l) => l[1] === '$')) lines.push([copper, '$']);
        copper = null;
      }
      if (kind === 'th') inRight = false;
      if (kind === 'div' || kind === 'tr' || kind === 'table') flush();
      continue;
    }
    if (skipping) {
      if (!VOID.has(kind)) stack.push({ tag: kind });
      continue;
    }
    if (kind === 'br') {
      if (line) flush();
      else gap();
      continue;
    }
    if (VOID.has(kind)) continue;

    const classes = (/class\s*=\s*"([^"]*)"/i.exec(attrs)?.[1] ?? '').split(/\s+/).filter(Boolean);
    const open = { tag: kind };
    if (classes.includes('whtt-extra')) open.skip = true;
    const color = /style\s*=\s*"[^"]*color:\s*(#[0-9a-f]{6})/i.exec(attrs)?.[1];
    const styled = classes.find((c) => c in STYLES);
    if (color) open.style = color.toLowerCase();
    else if (styled) open.style = STYLES[styled];
    if (classes.includes('indent')) open.indent = '  ';
    if (classes.includes('whtt-sellprice')) {
      flush();
      open.money = 0;
      copper = 0;
    }
    const coin = classes.find((c) => c in MONEY);
    if (coin) open.money = MONEY[coin];
    stack.push(open);
    if (open.skip) continue;
    if (kind === 'th') inRight = true;
    else if (kind === 'div' || kind === 'table' || kind === 'tr' || kind === 'td') flush();
  }
  flush();

  // The game has the sell price last; a recipe's tooltip has it before the item it makes.
  const price = lines.findIndex((l) => l[1] === '$');
  if (price >= 0) lines.push(...lines.splice(price, 1));
  for (let i = lines.length - 1; i > 0; i--) {
    if (lines[i].length === 0 && lines[i - 1].length === 0) lines.splice(i, 1);
  }
  while (lines.length > 1 && lines.at(-2).length === 0 && lines.at(-1)[1] === '$') lines.splice(-2, 1);
  while (lines.length > 0 && lines.at(-1).length === 0) lines.pop();
  if (lines[0]?.[0] === name) lines.shift();
  while (lines.length > 0 && lines[0].length === 0) lines.shift();
  return [[name, `q:${quality ?? 'COMMON'}`], ...lines];
}

function decode(text) {
  return text.replace(/&(#x[0-9a-f]+|#\d+|[a-z]+);/gi, (whole, code) => {
    if (code[0] !== '#') return ENTITIES[code.toLowerCase()] ?? whole;
    const point = code[1].toLowerCase() === 'x' ? parseInt(code.slice(2), 16) : Number(code.slice(1));
    return point > 0 && point <= 0x10ffff ? String.fromCodePoint(point) : whole;
  });
}

// Gives the items of `lacking` (ids the catalog does not have) their catalog
// entry and tooltip from Wowhead, asking for as little as possible:
//
// - An item is asked for when it is first lacking. After that its answer is
//   carried over from `previous`, the catalog file of the run before.
// - Every REFRESH_DAYS days all of them are asked for again, which follows
//   renames and drops what Wowhead no longer has.
// - An answer that could not be renewed is carried for MAX_AGE_DAYS at most.
//
// What a run needs from the one before is in the catalog itself: `fetched`
// (the day) on each of these items, and catalog.wowhead = { refreshed: the
// day all were last asked for, unknown: ids Wowhead did not know since }.
// today is a day as YYYY-MM-DD. Returns counts for the log.
export async function fillFromWowhead(catalog, tooltips, lacking, { previous = null, today, ask = fetchWowheadItems } = {}) {
  const state = previous?.wowhead ?? null;
  const old = new Map();
  for (const [id, item] of Object.entries(previous?.items ?? {})) {
    if (item?.source !== SOURCE || !item.fetched || daysBetween(item.fetched, today) > MAX_AGE_DAYS) continue;
    old.set(Number(id), { item, lines: previous.tooltips?.[id] ?? null });
  }
  const full = !state?.refreshed || daysBetween(state.refreshed, today) >= REFRESH_DAYS;
  const unknownBefore = new Set(full ? [] : state.unknown ?? []);
  lacking = lacking.filter((id) => !(id in catalog.items));
  const wanted = new Set(lacking.filter((id) => full || (!old.has(id) && !unknownBefore.has(id))));
  const { items, failed } = wanted.size > 0 ? await ask([...wanted]) : { items: new Map(), failed: [] };
  const failedIds = new Set(failed);

  const counts = { lacking: lacking.length, asked: wanted.size, answered: 0, kept: 0, failed: failed.length, full };
  const unknown = [];
  for (const id of lacking) {
    const fresh = items.get(id);
    const before = old.get(id);
    if (fresh) {
      catalog.items[id] = { name: { en_US: fresh.name }, quality: fresh.quality, classId: null, subclass: null, icon: fresh.icon, source: SOURCE, fetched: today };
      tooltips[id] ??= fresh.lines;
      counts.answered++;
    } else if (before && (!wanted.has(id) || failedIds.has(id))) {
      catalog.items[id] = before.item;
      if (before.lines) tooltips[id] ??= before.lines;
      counts.kept++;
    } else if (!failedIds.has(id)) {
      unknown.push(id);
    }
  }
  // A day on which nothing answered does not count as the day all were asked.
  const refreshed = full && (items.size > 0 || failed.length === 0) ? today : state?.refreshed ?? null;
  catalog.wowhead = { ...catalog.wowhead, refreshed, unknown };
  if (counts.answered + counts.kept > 0) catalog.extraIconBase = ICON_BASE;
  return counts;
}

// Time each worker waits between the tooltips of foreverTooltips, in ms: a
// first run asks for about ten thousand.
const TOOLTIP_PAUSE = 150;

// Replaces the tooltips of `ids` (the items Blizzard's API only has as they
// are in Classic Era) by Wowhead's, which are those of Forever. An item
// Wowhead does not answer for keeps the tooltip it has. Asking as little as
// possible:
//
// - An item is asked for when it is first seen. After that its lines are
//   carried over from `previous`, the catalog file of the run before.
// - It is asked for again after REFRESH_DAYS to 2 * REFRESH_DAYS - 1 days,
//   by its id, so that the items of a first run do not all come due on one
//   day again.
// - Lines that could not be renewed are carried for MAX_AGE_DAYS at most.
//
// The state is catalog.wowhead.tooltips = { id: the day its lines were
// fetched } and catalog.wowhead.noTooltip = { id: the day Wowhead did not
// know it }. Returns counts for the log.
export async function foreverTooltips(catalog, tooltips, ids, { previous = null, today, ask = askForTooltips } = {}) {
  const fetchedBefore = previous?.wowhead?.tooltips ?? {};
  const unknownBefore = previous?.wowhead?.noTooltip ?? {};
  const due = (id, day) => daysBetween(day, today) >= REFRESH_DAYS + (id % REFRESH_DAYS);
  ids = ids.filter((id) => id in tooltips);
  const old = new Map();
  for (const id of ids) {
    const day = fetchedBefore[id];
    const lines = previous?.tooltips?.[id];
    if (day && lines && daysBetween(day, today) <= MAX_AGE_DAYS) old.set(id, { day, lines });
  }
  const wanted = ids.filter((id) => {
    const day = old.get(id)?.day ?? unknownBefore[id];
    return !day || due(id, day);
  });
  const { items, failed } = wanted.length > 0 ? await ask(wanted) : { items: new Map(), failed: [] };
  const asked = new Set(wanted);
  const failedIds = new Set(failed);

  const counts = { classic: ids.length, asked: wanted.length, answered: 0, kept: 0, failed: failed.length };
  const fetched = {};
  const noTooltip = {};
  for (const id of ids) {
    const fresh = items.get(id);
    const before = old.get(id);
    if (fresh) {
      tooltips[id] = fresh.lines;
      fetched[id] = today;
      counts.answered++;
    } else if (before && (!asked.has(id) || failedIds.has(id))) {
      tooltips[id] = before.lines;
      fetched[id] = before.day;
      counts.kept++;
    } else if (!failedIds.has(id)) {
      // Wowhead does not know it: today's answer, or one not due yet.
      noTooltip[id] = asked.has(id) ? today : unknownBefore[id];
    }
  }
  catalog.wowhead = { ...catalog.wowhead, tooltips: fetched, noTooltip };
  return counts;
}

function askForTooltips(ids) {
  return fetchWowheadItems(ids, { pause: TOOLTIP_PAUSE });
}

function daysBetween(from, to) {
  return Math.round((Date.parse(`${to}T00:00:00Z`) - Date.parse(`${from}T00:00:00Z`)) / 86400000);
}
