// Touchstone website. Reads the JSON written by collector/build-site.mjs.
// State lives in the URL hash: #<region>/<house key>/<item id>, or
// #<region>/<house key>/r<recipe id> for a recipe.
import { MIN_COMPARE_DAYS, RECENT_DAYS, SIGNALS, marketSignal, marketStats } from './market.mjs';
import { MIN_DAYS, seriesStats } from './window-stats.mjs';

const PAGE = 100;
const QUALITIES = ['POOR', 'COMMON', 'UNCOMMON', 'RARE', 'EPIC', 'LEGENDARY', 'ARTIFACT', 'HEIRLOOM'];
const REGION_NAMES = { eu: 'Europe', us: 'Americas', kr: 'Korea', tw: 'Taiwan' };
const MEDIAN = 0;
const LOW = 1;
const QTY = 2;
const MIN = 3;
const SOLD = 4;
const SALE = 5;
const SIGNAL_ORDER = Object.keys(SIGNALS);
const RECIPE_CLASS = 9;
const SVG_NS = 'http://www.w3.org/2000/svg';

const $ = (id) => document.getElementById(id);
const state = {
  config: null,
  region: null,
  meta: null,
  items: new Map(),
  visible: [],
  stale: false,
  // The times of the scans with readings, in seconds since the epoch, oldest
  // first, and for each whether it is inside the retention window.
  times: [],
  readingShown: [],
  house: null,
  rows: [],
  filtered: [],
  shown: PAGE,
  sort: { key: 'qty', dir: -1 },
  item: null,
  // Selected recipe id; item and recipe are not both set.
  recipe: null,
  // Rows for recipes that no listed item leads to (recipeRows).
  recipeRows: [],
  // Summary rows of the current house by item id, for material prices.
  prices: new Map(),
  // Recipe index (loadCrafting), or null without crafting.json.
  crafting: null,
};
let routeToken = 0;
let chartObserver = null;
// 'hours': one point per scan for the last days. 'days': one per day.
let chartView = 'hours';

// ---------- data ----------

// The site is replaced about every hour, and browsers keep its files for ten
// minutes. Data files carry the time of the build in their address, so that
// all of them are of one build; regions.json, which holds that time, is
// asked for anew on every visit.
const cache = new Map();
function getJson(path) {
  if (!cache.has(path)) {
    const url = state.config ? `${path}?v=${Date.parse(state.config.generated)}` : path;
    const request = fetch(url, state.config ? {} : { cache: 'no-cache' }).then((res) => {
      if (!res.ok) throw new Error(`${path}: HTTP ${res.status}`);
      return res.json();
    });
    request.catch(() => cache.delete(path));
    cache.set(path, request);
  }
  return cache.get(path);
}

// Days older than retentionDays by the viewer's clock are hidden, as in the
// addon, so a site that stopped updating does not show expired data.
function visibleDays(days, retentionDays) {
  const cutoff = new Date();
  cutoff.setUTCDate(cutoff.getUTCDate() - retentionDays);
  const oldest = cutoff.toISOString().slice(0, 10);
  return days.map((d) => d >= oldest);
}

async function loadRegion(region) {
  const base = `data/${region}`;
  const [meta, items] = await Promise.all([getJson(`${base}/meta.json`), getJson(`${base}/items.json`)]);
  const map = new Map();
  for (const [id, name, local, quality, classId, subclass, icon, source = null] of items) {
    map.set(id, { id, name, local, quality, classId, subclass, icon, source });
  }
  return { meta, items: map };
}

async function loadHouse(region, house) {
  return getJson(`data/${region}/houses/${encodeURIComponent(house)}.json`);
}

function itemSeries(region, itemId) {
  return getJson(`data/${region}/series/${itemId % state.config.buckets}.json`).then((bucket) => bucket[itemId] ?? {});
}

// Tooltip lines (collector/lib/tooltip.mjs), or null.
function itemTooltip(itemId) {
  if (!state.config.tooltips) return Promise.resolve(null);
  return getJson(`data/tooltips/${itemId % state.config.buckets}.json`)
    .then((bucket) => bucket[itemId] ?? null, () => null);
}

// Whether the tooltip is Wowhead's, in place of the one Blizzard's data has
// from Classic Era.
function tooltipFromWowhead(itemId) {
  if (!state.config.tooltips) return Promise.resolve(false);
  return getJson(`data/tooltips/${itemId % state.config.buckets}.json`)
    .then((bucket) => bucket.wowhead?.includes(itemId) ?? false, () => false);
}

// A recipe is the act of crafting, as listed in the profession window. It
// creates an item (none for enchantments) and is taught by recipe items
// (patterns, plans, formulas) or, with none, by a trainer.
async function loadCrafting() {
  if (!state.config.crafting) return null;
  const { professions, recipes } = await getJson('data/crafting.json');
  const index = {
    professions: new Map(professions.map(([id, name, iconId]) => [id, { id, name, icon: iconId }])),
    recipes: new Map(),
    craftedBy: new Map(),
    teaches: new Map(),
    usedIn: new Map(),
    // Item id to the professions that craft it or that its recipe item is for.
    professionsOf: new Map(),
  };
  const add = (map, key, value) => {
    if (!map.has(key)) map.set(key, []);
    map.get(key).push(value);
  };
  for (const [id, name, professionId, crafted, min, max, flat, taughtBy, skill, description] of recipes) {
    const reagents = [];
    for (let i = 0; i < flat.length; i += 2) reagents.push({ id: flat[i], qty: flat[i + 1] });
    const profession = index.professions.get(professionId);
    const recipe = { id, name, profession, crafted, min, max, reagents, taughtBy, skill, description };
    index.recipes.set(id, recipe);
    if (crafted != null) add(index.craftedBy, crafted, recipe);
    for (const r of reagents) add(index.usedIn, r.id, recipe);
    for (const t of taughtBy) add(index.teaches, t, recipe);
    for (const itemId of [crafted, ...taughtBy]) {
      if (itemId == null) continue;
      if (!index.professionsOf.has(itemId)) index.professionsOf.set(itemId, new Set());
      index.professionsOf.get(itemId).add(professionId);
    }
  }
  return index;
}

// The item's readings by house id: [low, median, qty], each as text
// (encodeReadings in collector/lib/hourly.mjs). {} on a site without readings.
function itemReadings(region, itemId) {
  if (state.times.length === 0) return Promise.resolve({});
  return getJson(`data/${region}/readings/${itemId % state.config.buckets}.json`)
    .then((bucket) => bucket[itemId] ?? {}, () => ({}));
}

// One value per entry of state.times: the text has a value where it changes,
// nothing while it stays as it is, and "-" where the item leaves the listings.
function decodeReadings(text = '') {
  const parts = text.split(',');
  let prev = null;
  return state.times.map((_, i) => {
    const token = parts[i] ?? '';
    if (token === '-') prev = null;
    else if (token !== '') prev = Number(token);
    return prev;
  });
}

// The readings of one house for an item: { low, median, qty }, each with one
// value per entry of state.times, or null without any. A group has the median
// of its houses' values, as its daily values have. Readings older than the
// retention window are left out.
function houseReadings(all, house) {
  const members = house.id == null
    ? state.meta.houses.filter((h) => h.id != null && h.name === house.name)
    : [house];
  const decoded = members.map((h) => all[h.key]).filter(Boolean).map((texts) => texts.map(decodeReadings));
  if (decoded.length === 0) return null;
  const pick = (k) => state.times.map((_, i) => {
    if (!state.readingShown[i]) return null;
    if (decoded.length === 1) return decoded[0][k][i];
    return medianOf(decoded.map((d) => d[k][i]).filter((v) => v != null));
  });
  const readings = { low: pick(0), median: pick(1), qty: pick(2) };
  return readings.median.some((v) => v != null) ? readings : null;
}

// The newest reading with the item: { i, time, low, median, qty }, or null
// without one that has a lowest price (readings from before 20 Dec 2026 have
// the median only).
function newestReading(readings) {
  if (!readings) return null;
  const i = lastIndex(readings.median);
  if (i < 0 || readings.low[i] == null) return null;
  return { i, time: state.times[i], low: readings.low[i], median: readings.median[i], qty: readings.qty[i] };
}

function medianOf(values) {
  if (values.length === 0) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const mid = sorted.length >> 1;
  return sorted.length % 2 ? sorted[mid] : Math.round((sorted[mid - 1] + sorted[mid]) / 2);
}

// ---------- routing ----------

function parseHash() {
  const [region, house, selected = ''] = location.hash.replace(/^#/, '').split('/').map(decodeURIComponent);
  const recipe = /^r\d+$/.test(selected) ? Number(selected.slice(1)) : null;
  return { region, house, item: recipe == null ? Number(selected) || null : null, recipe };
}

// selected: an item id, recipeKey(id) for a recipe, or null.
function hashFor(region, house, selected) {
  return `#${[region, house, selected].filter((p) => p != null).map(encodeURIComponent).join('/')}`;
}

function recipeKey(id) {
  return `r${id}`;
}

function selection() {
  return state.recipe != null ? recipeKey(state.recipe) : state.item;
}

// item: the selection, as for hashFor.
function go({ region = state.region, house = state.house, item = selection() }) {
  const hash = hashFor(region, house, item);
  if (location.hash === hash) route();
  else location.hash = hash;
}

async function route() {
  const token = ++routeToken;
  const want = parseHash();
  const prefs = loadPrefs();
  const { regions } = state.config;
  const region = [want.region, prefs.region].find((r) => regions.includes(r)) ?? regions[0];

  try {
    if (region !== state.region) {
      setStatus('Loading…');
      const loaded = await loadRegion(region);
      if (token !== routeToken) return;
      Object.assign(state, { region, meta: loaded.meta, items: loaded.items, house: null });
      state.visible = visibleDays(state.meta.days, state.config.retentionDays);
      state.stale = state.visible.some((v) => !v);
      state.times = state.meta.readings ?? [];
      const cutoff = Date.now() / 1000 - state.config.retentionDays * 86400;
      state.readingShown = state.times.map((t) => t >= cutoff);
      fillRulesets();
      fillFilters();
    }
    const keys = state.meta.houses.map((h) => h.key);
    const house = [want.house, prefs.house].find((k) => keys.includes(k)) ?? keys[0];
    if (house !== state.house) {
      const rows = await loadHouse(region, house);
      if (token !== routeToken) return;
      state.house = house;
      state.rows = rows.map(toRow);
      state.prices = new Map(state.rows.map((r) => [r.id, r]));
      state.recipeRows = recipeRows();
      state.shown = PAGE;
      applyFilters();
    }
    $('region').value = region;
    showHouse(house);
    savePrefs({ region, house });
    const hash = hashFor(region, house, want.recipe != null ? recipeKey(want.recipe) : want.item);
    if (location.hash !== hash) history.replaceState(null, '', hash);

    state.item = want.item;
    state.recipe = want.recipe;
    markCurrentRow();
    showLayout();
    await renderDetail(token);
  } catch (err) {
    if (token === routeToken) setStatus(`Could not load the price data (${err.message}).`);
  }
}

function loadPrefs() {
  try {
    return JSON.parse(localStorage.getItem('touchstone') ?? '{}');
  } catch {
    return {};
  }
}

function savePrefs(prefs) {
  try {
    localStorage.setItem('touchstone', JSON.stringify(prefs));
  } catch {
    // Storage blocked: the hash still carries the state.
  }
}

// ---------- controls ----------

// Houses are chosen in two steps: the ruleset (or all rulesets, for the
// faction groups and houses of no known ruleset), then the faction's house.
const ALL_RULESETS = '';

function rulesetKey(house) {
  return house?.ruleset ?? ALL_RULESETS;
}

function fillRulesets() {
  const select = $('ruleset');
  select.replaceChildren(new Option('All rulesets', ALL_RULESETS));
  const rulesets = [...new Set(state.meta.houses.map((h) => h.ruleset).filter(Boolean))];
  for (const r of rulesets) select.append(new Option(r, r));
  select.disabled = rulesets.length === 0;
  $('ruleset-label').hidden = rulesets.length === 0;
  select.dataset.filled = '';
}

// Lists the houses of the ruleset of `key` and selects it.
function showHouse(key) {
  const current = state.meta.houses.find((h) => h.key === key);
  const ruleset = rulesetKey(current);
  const rulesetSelect = $('ruleset');
  rulesetSelect.value = ruleset;
  const select = $('house');
  if (rulesetSelect.dataset.filled !== ruleset) {
    select.replaceChildren();
    for (const h of state.meta.houses.filter((h) => rulesetKey(h) === ruleset)) {
      const label = h.id == null ? `${faction(h.name)} (all)` : `${faction(h.name)} #${h.id}`;
      const option = new Option(label, h.key);
      option.title = `${h.items} items`;
      select.append(option);
    }
    rulesetSelect.dataset.filled = ruleset;
  }
  select.value = key;
  select.disabled = false;
}

// The house of the same faction in another ruleset, else its first house.
function houseInRuleset(ruleset) {
  const now = state.meta.houses.find((h) => h.key === state.house);
  const houses = state.meta.houses.filter((h) => rulesetKey(h) === ruleset);
  const same = houses.find((h) => faction(h.name) === faction(now?.name ?? ''));
  return (same ?? houses[0])?.key;
}

function faction(name) {
  return name.replace(/ Auction House$/, '');
}

function fillFilters() {
  const present = new Set();
  const classes = new Set();
  for (const item of state.items.values()) {
    if (item.quality) present.add(item.quality);
    if (item.classId != null) classes.add(item.classId);
  }
  const quality = $('quality');
  const keepQuality = quality.value;
  quality.replaceChildren(new Option('All qualities', ''));
  for (const q of QUALITIES) if (present.has(q)) quality.append(new Option(titleCase(q), q));
  quality.value = present.has(keepQuality) ? keepQuality : '';

  const cls = $('class');
  const keepClass = cls.value;
  cls.replaceChildren(new Option('All types', ''));
  const names = state.meta.classes;
  for (const id of [...classes].sort((a, b) => (names[a] ?? '').localeCompare(names[b] ?? ''))) {
    cls.append(new Option(names[id] ?? `Class ${id}`, String(id)));
  }
  cls.value = classes.has(Number(keepClass)) ? keepClass : '';
}

function fillSignals() {
  const select = $('signal');
  for (const [key, { label }] of Object.entries(SIGNALS)) select.append(new Option(label, key));
}

function fillProfessions() {
  const crafting = state.crafting;
  if (!crafting) return;
  const used = new Set();
  for (const set of crafting.professionsOf.values()) for (const id of set) used.add(id);
  const select = $('profession');
  const professions = [...crafting.professions.values()].filter((p) => used.has(p.id));
  for (const p of professions.sort((a, b) => a.name.localeCompare(b.name))) select.append(new Option(p.name, String(p.id)));
  select.hidden = false;
}

function wireControls() {
  $('region').addEventListener('change', (e) => go({ region: e.target.value, item: null }));
  $('ruleset').addEventListener('change', (e) => go({ house: houseInRuleset(e.target.value) }));
  $('house').addEventListener('change', (e) => go({ house: e.target.value }));
  let timer = null;
  $('search').addEventListener('input', () => {
    clearTimeout(timer);
    timer = setTimeout(() => {
      state.shown = PAGE;
      applyFilters();
    }, 120);
  });
  for (const id of ['quality', 'class', 'profession', 'signal']) {
    $(id).addEventListener('change', () => {
      state.shown = PAGE;
      applyFilters();
    });
  }
  for (const th of document.querySelectorAll('th[data-sort]')) {
    th.querySelector('button').addEventListener('click', () => {
      const key = th.dataset.sort;
      state.sort = state.sort.key === key ? { key, dir: -state.sort.dir } : { key, dir: key === 'name' ? 1 : -1 };
      applyFilters();
    });
  }
  $('more').addEventListener('click', () => {
    state.shown += PAGE;
    renderRows();
  });
  $('rows').addEventListener('click', (e) => {
    if (e.target.closest('a')) return;
    const tr = e.target.closest('tr[data-id], tr[data-recipe-id]');
    if (tr?.dataset.recipeId) go({ item: recipeKey(tr.dataset.recipeId) });
    else if (tr) go({ item: Number(tr.dataset.id) });
  });
}

// ---------- browse table ----------

// The prices and the quantity are those of the item's newest reading, or,
// without one, the daily values of its latest day.
function toRow([id, latest, low, qty, day, median, days, soldPerDay = null, salePrice = null, priceChange = null, salesChange = null,
  reading = null, readingLow = null, readingMedian = null, readingQty = null]) {
  const fresh = day != null && state.visible[day];
  const live = reading != null && readingLow != null && state.readingShown[reading];
  const item = state.items.get(id) ?? { id, name: null, local: null, quality: null, classId: null, icon: null };
  const row = {
    id,
    item,
    name: item.name ?? `Item ${id}`,
    latest: live ? readingMedian : fresh ? latest : null,
    low: live ? readingLow : fresh ? low : null,
    qty: live ? readingQty : fresh ? qty : null,
    day: fresh ? day : null,
    // Index and time of the reading shown, or null.
    reading: live ? reading : null,
    at: live ? state.times[reading] : null,
    // The window median and day count include every window day, so they are
    // left out once any day has expired.
    median: state.stale ? null : median,
    days: state.stale ? null : days,
    sold: soldPerDay,
    sale: salePrice,
  };
  row.change = row.latest != null && row.median ? row.latest / row.median - 1 : null;
  row.signal = state.stale ? (soldPerDay != null && soldPerDay < 1 ? 'thin' : null)
    : marketSignal({ soldPerDay, priceChange, salesChange });
  row.signalRank = row.signal == null ? null : SIGNAL_ORDER.indexOf(row.signal);
  row.search = `${row.name} ${item.local ?? ''}`.toLowerCase();
  return row;
}

function applyFilters() {
  const terms = $('search').value.trim().toLowerCase().split(/\s+/).filter(Boolean);
  const quality = $('quality').value;
  const cls = $('class').value;
  const profession = Number($('profession').value) || null;
  const signal = $('signal').value;
  const id = terms.length === 1 && /^\d+$/.test(terms[0]) ? Number(terms[0]) : null;
  state.filtered = [...state.rows, ...state.recipeRows].filter((r) => {
    if (r.recipe) {
      if (quality || signal || id != null) return false;
      if (cls && cls !== String(RECIPE_CLASS)) return false;
      if (profession && r.recipe.profession?.id !== profession) return false;
      return terms.every((t) => r.search.includes(t));
    }
    if (quality && r.item.quality !== quality) return false;
    if (signal && r.signal !== signal) return false;
    if (cls && String(r.item.classId) !== cls) return false;
    if (profession && !state.crafting.professionsOf.get(r.id)?.has(profession)) return false;
    if (id != null) return r.id === id || r.search.includes(terms[0]);
    return terms.every((t) => r.search.includes(t));
  });
  const { key, dir } = state.sort;
  state.filtered.sort((a, b) => {
    if (key === 'name') return dir * a.name.localeCompare(b.name);
    const field = key === 'signal' ? 'signalRank' : key;
    const va = a[field];
    const vb = b[field];
    if (va == null || vb == null) return (va == null) - (vb == null);
    return dir * (va - vb) || a.name.localeCompare(b.name);
  });
  for (const th of document.querySelectorAll('th[data-sort]')) {
    if (th.dataset.sort === key) th.setAttribute('aria-sort', dir > 0 ? 'ascending' : 'descending');
    else th.removeAttribute('aria-sort');
  }
  renderRows();
}

function renderRows() {
  const tbody = $('rows');
  const last = state.visible.lastIndexOf(true);
  const rows = state.filtered.slice(0, state.shown).map((r) => {
    if (r.recipe) return recipeTableRow(r.recipe);
    const tr = el('tr', { 'data-id': r.id });
    if (r.id === state.item) tr.setAttribute('aria-current', 'true');
    const nameCell = el('td', { class: 'name-cell' }, itemLink(r.item, hashFor(state.region, state.house, r.id)));
    const low = el('td', { class: 'num strong' }, money(r.low));
    if (r.at != null) {
      if (r.reading < state.times.length - 1) low.append(el('span', { class: 'ago' }, `${age(r.at)} ago`));
    } else if (r.day != null && r.day < last) low.append(el('span', { class: 'ago' }, `${last - r.day + 1}d ago`));
    tr.append(
      nameCell,
      low,
      el('td', { class: 'num opt-narrow' }, money(r.latest)),
      el('td', { class: 'num opt' }, percent(r.change)),
      el('td', { class: 'num' }, rate(r.sold)),
      el('td', { class: 'num opt' }, count(r.qty)),
      el('td', { class: 'opt-narrow' }, signalBadge(r.signal)),
    );
    return tr;
  });
  tbody.replaceChildren(...rows);
  const total = state.filtered.length;
  const recipes = state.filtered.filter((r) => r.recipe).length;
  const items = total - recipes;
  const of = items === state.rows.length ? '' : ` of ${state.rows.length.toLocaleString('en-US')}`;
  const extra = recipes > 0 ? `, and ${recipes.toLocaleString('en-US')} recipe${recipes > 1 ? 's' : ''} with no listed item` : '';
  const newest = state.readingShown.at(-1) ? state.times.at(-1) : null;
  const prices = newest == null ? '' : `. Prices of ${formatTime(newest)}, ${age(newest)} ago`;
  $('count').textContent = `${items.toLocaleString('en-US')}${of} items listed in the last 29 days${extra}${prices}`;
  const more = $('more');
  more.hidden = state.shown >= total;
  more.textContent = `Show ${Math.min(PAGE, total - state.shown)} more`;
}

function markCurrentRow() {
  for (const tr of $('rows').children) {
    const current = tr.dataset.recipeId
      ? Number(tr.dataset.recipeId) === state.recipe
      : Number(tr.dataset.id) === state.item;
    if (current) tr.setAttribute('aria-current', 'true');
    else tr.removeAttribute('aria-current');
  }
}

// A recipe gets a row of its own only when no listed item leads to it: its
// crafted item and its recipe items are not listed in the current house.
// Recipes reached through a listed item are shown on that item.
function recipeRows() {
  if (!state.crafting) return [];
  const rows = [];
  for (const recipe of state.crafting.recipes.values()) {
    const listed = (recipe.crafted != null && state.prices.has(recipe.crafted)) || recipe.taughtBy.some((t) => state.prices.has(t));
    if (listed) continue;
    rows.push({
      recipe,
      id: recipe.id,
      name: recipe.name,
      search: recipe.name.toLowerCase(),
      latest: null, low: null, qty: null, day: null, median: null, days: null, change: null,
      sold: null, sale: null, signal: null, signalRank: null,
    });
  }
  return rows;
}

function recipeTableRow(recipe) {
  const tr = el('tr', { 'data-recipe-id': recipe.id, class: 'recipe-row' });
  if (recipe.id === state.recipe) tr.setAttribute('aria-current', 'true');
  const { total, missing } = materialCost(recipe);
  const cost = el('td', { class: 'recipe-cell', colspan: 6 });
  if (recipe.reagents.length > 0 && missing < recipe.reagents.length) {
    cost.append('Cost to craft ', missing > 0 ? 'at least ' : '', money(total));
  }
  tr.append(el('td', { class: 'name-cell' }, recipeLink(recipe, 24, { kind: true })), cost);
  return tr;
}

// Links carry data-item, which shows the item's tooltip on hover.
function itemLink(item, href, size = 24) {
  const a = el('a', { class: 'item-link', href, 'data-item': item.id });
  a.append(icon(item, size));
  const name = el('span', { class: `item-name q-${item.quality ?? 'COMMON'}` }, item.name ?? `Item ${item.id}`);
  if (item.local) name.append(el('span', { class: 'local' }, item.local));
  a.append(name);
  return a;
}

function itemInfo(id) {
  return state.items.get(id) ?? { id, name: null, local: null, quality: null, classId: null, subclass: null, icon: null };
}

// Link to an item in the current region and house.
function itemRef(id, size = 20) {
  return itemLink(itemInfo(id), hashFor(state.region, state.house, id), size);
}

function icon(item, size) {
  const img = el('img', { width: size, height: size, alt: '', loading: 'lazy' });
  // A name instead of a file id: an icon of an item that Blizzard's data lacks.
  const base = typeof item.icon === 'string' ? state.config.extraIconBase : state.config.iconBase;
  if (item.icon != null && base) img.src = `${base}${item.icon}.jpg`;
  return img;
}

// ---------- tooltips ----------

// Renders lines from collector/lib/tooltip.mjs in the game's tooltip style.
function tooltipBox(lines, { floating = false } = {}) {
  const box = el('div', { class: floating ? 'wow-tip floating' : 'wow-tip' });
  for (const [text, style = '', right] of lines) {
    if (text === undefined) {
      box.append(el('div', { class: 'tt-gap' }));
      continue;
    }
    if (style === '$') {
      box.append(el('div', {}, 'Sell Price: ', money(text)));
      continue;
    }
    const line = el('div');
    if (style.startsWith('q:')) line.className = `tt-name q-${style.slice(2)}`;
    else if (style.startsWith('#')) line.style.color = style;
    else if (style) line.className = `tt-${style}`;
    if (right) {
      line.classList.add('tt-two');
      line.append(el('span', {}, text), el('span', {}, right));
    } else {
      line.textContent = text;
    }
    box.append(line);
  }
  return box;
}

// Without tooltip data the name is shown alone.
function fallbackLines(id) {
  const item = itemInfo(id);
  return [[item.name ?? `Item ${id}`, `q:${item.quality ?? 'COMMON'}`]];
}

// A recipe's tooltip, in the style of a profession window entry.
function recipeTooltipLines(recipe) {
  const lines = [[recipe.name, 'q:COMMON'], [`${recipe.profession?.name ?? 'Profession'} recipe`, 'd']];
  if (recipe.skill != null) lines.push([`Requires ${recipe.profession?.name ?? 'Skill'} (${recipe.skill})`]);
  if (recipe.crafted != null) {
    const made = recipe.min === recipe.max ? recipe.min : `${recipe.min}–${recipe.max}`;
    lines.push([`Creates ${itemInfo(recipe.crafted).name ?? `Item ${recipe.crafted}`}${made === 1 ? '' : ` × ${made}`}`]);
  }
  if (recipe.reagents.length > 0) {
    const names = recipe.reagents.map(({ id, qty }) => `${itemInfo(id).name ?? `Item ${id}`}${qty > 1 ? ` (${qty})` : ''}`);
    lines.push([`Reagents: ${names.join(', ')}`]);
  }
  if (recipe.description) lines.push([recipe.description, 'y']);
  return lines;
}

// One floating tooltip follows the mouse over any [data-item] or
// [data-recipe] element. Touch input opens the item or recipe instead.
const hover = { target: null, box: null, x: 0, y: 0 };

function wireTooltips() {
  document.addEventListener('pointerover', (e) => {
    if (e.pointerType !== 'mouse') return;
    const target = e.target.closest('[data-item], [data-recipe]');
    if (!target || target === hover.target) return;
    showTooltip(target, e);
  });
  document.addEventListener('pointerout', (e) => {
    if (!hover.target) return;
    if (e.relatedTarget && hover.target.contains(e.relatedTarget)) return;
    hideTooltip();
  });
  document.addEventListener('pointermove', (e) => {
    if (!hover.target) return;
    // The element was replaced (filtering, navigation) without a pointerout.
    if (!hover.target.isConnected) {
      hideTooltip();
      return;
    }
    hover.x = e.clientX;
    hover.y = e.clientY;
    placeTooltip();
  });
  document.addEventListener('click', hideTooltip, true);
  window.addEventListener('blur', hideTooltip);
}

function showTooltip(target, e) {
  hover.target = target;
  hover.x = e.clientX;
  hover.y = e.clientY;
  if (target.dataset.recipe) {
    const recipe = state.crafting?.recipes.get(Number(target.dataset.recipe));
    if (recipe) setTooltip(recipeTooltipLines(recipe));
    else hideTooltip();
    return;
  }
  const id = Number(target.dataset.item);
  setTooltip(fallbackLines(id));
  itemTooltip(id).then((lines) => {
    if (hover.target === target && lines) setTooltip(lines);
  });
}

function setTooltip(lines) {
  const box = tooltipBox(lines, { floating: true });
  if (hover.box) hover.box.replaceWith(box);
  else document.body.append(box);
  hover.box = box;
  placeTooltip();
}

// Below and right of the pointer, flipped to stay inside the viewport.
function placeTooltip() {
  const box = hover.box;
  if (!box) return;
  const gap = 16;
  const { innerWidth: vw, innerHeight: vh } = window;
  const w = box.offsetWidth;
  const h = box.offsetHeight;
  let left = hover.x + gap;
  let top = hover.y + gap;
  if (left + w > vw - 8) left = Math.max(8, hover.x - gap - w);
  if (top + h > vh - 8) top = Math.max(8, hover.y - gap - h);
  box.style.left = `${left}px`;
  box.style.top = `${top}px`;
}

function hideTooltip() {
  hover.target = null;
  hover.box?.remove();
  hover.box = null;
}

// ---------- detail ----------

async function renderDetail(token) {
  const panel = $('detail');
  chartObserver?.disconnect();
  if (state.recipe != null) {
    renderRecipeDetail(panel);
    return;
  }
  if (state.item == null) {
    panel.className = 'detail empty';
    panel.replaceChildren(el('p', {}, 'Select an item to see its tooltip, the lowest listing and the price it sells for, how many sell a day and how its market is moving, its prices by the hour and by the day, how it is crafted and what it costs to craft, and its prices and sales in the other auction houses.'));
    delete panel.dataset.selected;
    return;
  }
  const region = state.region;
  const house = state.house;
  const id = state.item;
  const [all, lines, allReadings, wowheadTooltip] = await Promise.all(
    [itemSeries(region, id), itemTooltip(id), itemReadings(region, id), tooltipFromWowhead(id)]);
  if (token !== routeToken) return;

  const item = itemInfo(id);
  const houseInfo = state.meta.houses.find((h) => h.key === house);
  const series = visibleSeries(all[house]);
  const readings = houseReadings(allReadings, houseInfo);

  const h2 = el('h2', { class: `q-${item.quality ?? 'COMMON'}` }, item.name ?? `Item ${id}`);
  if (item.local) h2.append(el('span', { class: 'local' }, item.local));
  const kind = [state.meta.classes[item.classId], item.subclass].filter(Boolean);
  if (kind[0] === kind[1]) kind.pop();
  const parts = [detailHead(icon(item, 40), h2, [...kind, `item ${id}`, houseLabel(houseInfo)])];
  // The header shows the name, so the tooltip starts at its second line.
  const body = lines?.slice(1) ?? [];
  if (body.length > 0) parts.push(tooltipBox(body));
  if (item.source === 'wowhead') {
    const link = el('a', { href: `https://www.wowhead.com/forever/item=${id}`, rel: 'noopener' }, 'Wowhead');
    parts.push(el('p', { class: 'note source-note' }, 'Name, icon and tooltip from ', link, ': Blizzard\'s data does not have this item yet.'));
  } else if (wowheadTooltip && body.length > 0) {
    const link = el('a', { href: `https://www.wowhead.com/forever/item=${id}`, rel: 'noopener' }, 'Wowhead');
    parts.push(el('p', { class: 'note source-note' }, 'Tooltip from ', link, ': Blizzard\'s data has this item only as it is in Classic Era.'));
  }

  const listed = series[MEDIAN].some((v) => v != null);
  if (!listed) {
    parts.push(el('p', {}, state.stale && all[house]
      ? 'All listings of this item in this house are older than 30 days and are hidden.'
      : 'Not listed in this auction house in the last 29 days.'));
  } else {
    parts.push(...summarySections(series, readings));
  }
  parts.push(...craftingSections(id));
  if (listed) {
    parts.push(...chartSection(series, readings));
    if (readings) parts.push(readingsTable(readings));
    parts.push(dailyTable(series));
  }
  parts.push(houseTable(all, id, allReadings));
  const usedIn = usedInSection(id);
  if (usedIn) parts.push(usedIn);
  showDetail(panel, parts);
}

function detailHead(iconEl, h2, meta) {
  const head = el('div', { class: 'detail-head' }, iconEl);
  const close = el('button', { class: 'close', type: 'button', 'aria-label': 'Close' }, '×');
  close.addEventListener('click', () => go({ item: null }));
  head.append(el('div', {}, h2, el('div', { class: 'meta' }, meta.join(' · '))), close);
  return head;
}

// A new selection starts at the top of the panel, which scrolls on its own
// on wide screens; a change of house keeps the position.
function showDetail(panel, parts) {
  panel.className = 'detail';
  panel.replaceChildren(...parts);
  const selected = String(selection());
  if (panel.dataset.selected !== selected) {
    panel.scrollTop = 0;
    if (window.matchMedia('(max-width: 1099px)').matches) panel.scrollIntoView({ block: 'start', behavior: 'smooth' });
  }
  panel.dataset.selected = selected;
}

function renderRecipeDetail(panel) {
  const recipe = state.crafting?.recipes.get(state.recipe);
  if (!recipe) {
    showDetail(panel, [el('p', {}, `Recipe ${state.recipe} is not known.`)]);
    return;
  }
  const house = state.meta.houses.find((h) => h.key === state.house);
  const kind = `${recipe.profession?.name ?? 'Profession'} recipe`;
  const parts = [detailHead(icon({ icon: recipeIcon(recipe) }, 40), el('h2', {}, recipe.name), [kind, `recipe ${recipe.id}`, houseLabel(house)])];
  parts.push(recipeCard(recipe, null, { head: false }), craftingNote());
  showDetail(panel, parts);
}

function houseLabel(house) {
  if (!house) return '';
  if (house.id == null) return `${faction(house.name)}, all rulesets`;
  return house.ruleset ? `${faction(house.name)}, ${house.ruleset}` : `${faction(house.name)} #${house.id}`;
}

// ---------- crafting ----------

const USED_IN_SHOWN = 8;

// What a unit costs in the current house: the 7-day sale price, else the
// latest daily median. Null when the item is not listed.
function priceOf(id) {
  const row = state.prices.get(id);
  return row?.sale ?? row?.latest ?? null;
}

// The open item is shown as text, not as a link to itself.
function itemMention(id, currentId, size = 20) {
  if (id !== currentId) return itemRef(id, size);
  const item = itemInfo(id);
  const span = el('span', { class: 'item-link current', 'data-item': id });
  span.append(icon(item, size), el('span', { class: `item-name q-${item.quality ?? 'COMMON'}` }, item.name ?? `Item ${id}`));
  return span;
}

function craftingSections(id) {
  const crafting = state.crafting;
  if (!crafting) return [];
  const crafted = crafting.craftedBy.get(id) ?? [];
  const taught = (crafting.teaches.get(id) ?? []).filter((r) => !crafted.includes(r));
  const sections = [];
  if (crafted.length > 0) {
    sections.push(el('section', { class: 'crafting' },
      el('h3', {}, crafted.length > 1 ? `Crafted by ${crafted.length} recipes` : 'Crafting'),
      ...crafted.map((r) => recipeCard(r, id))));
  }
  if (taught.length > 0) {
    sections.push(el('section', { class: 'crafting' },
      el('h3', {}, 'Teaches'),
      ...taught.map((r) => recipeCard(r, id))));
  }
  if (sections.length > 0) sections.push(craftingNote());
  return sections;
}

function craftingNote() {
  const house = state.meta.houses.find((h) => h.key === state.house);
  return el('p', { class: 'note' },
    `Prices are what units sold for in ${houseLabel(house)} over the last ${RECENT_DAYS} days, or the latest daily median for items with no sales seen. Materials sold by vendors can cost less there. ` +
    'A recipe that no recipe item teaches is learned from a trainer, or for a few recipes, from a quest.');
}

// The crafted item's icon, else the profession's.
function recipeIcon(recipe) {
  const crafted = recipe.crafted != null ? state.items.get(recipe.crafted)?.icon : null;
  return crafted ?? recipe.profession?.icon ?? null;
}

// Link to a recipe's own view. kind adds "<Profession> recipe" below the name.
function recipeLink(recipe, size = 20, { kind = false } = {}) {
  const a = el('a', { class: 'item-link recipe-link', href: hashFor(state.region, state.house, recipeKey(recipe.id)), 'data-recipe': recipe.id });
  const name = el('span', { class: 'item-name' }, recipe.name);
  if (kind) name.append(el('span', { class: 'local' }, `${recipe.profession?.name ?? 'Profession'} recipe`));
  a.append(icon({ icon: recipeIcon(recipe) }, size), name);
  return a;
}

// Sum of the materials' latest daily medians; missing counts the unpriced ones.
function materialCost(recipe) {
  let total = 0;
  let missing = 0;
  for (const { id, qty } of recipe.reagents) {
    const each = priceOf(id);
    if (each == null) missing++;
    else total += each * qty;
  }
  return { total, missing };
}

// head: false leaves out the name, for the recipe's own view.
function recipeCard(recipe, currentId, { head = true } = {}) {
  const card = el('article', { class: 'recipe' });
  const profession = recipe.profession;
  if (head) {
    const top = el('div', { class: 'recipe-head' });
    if (profession?.icon != null) top.append(icon({ icon: profession.icon }, 28));
    const name = el('a', { class: 'recipe-name', href: hashFor(state.region, state.house, recipeKey(recipe.id)), 'data-recipe': recipe.id }, recipe.name);
    top.append(el('div', {}, name, el('div', { class: 'recipe-kind' }, `${profession?.name ?? 'Profession'} recipe`)));
    card.append(top);
  }

  const facts = el('dl', { class: 'recipe-facts' });
  const fact = (label, ...value) => facts.append(el('dt', {}, label), el('dd', {}, ...value));
  const makes = recipe.min === recipe.max ? String(recipe.min) : `${recipe.min}–${recipe.max}`;
  if (recipe.crafted != null) {
    const dd = [itemMention(recipe.crafted, currentId)];
    if (makes !== '1') dd.push(el('span', { class: 'makes' }, `× ${makes}`));
    fact('Creates', ...dd);
  } else if (recipe.description) {
    fact('Effect', recipe.description);
  }
  if (recipe.taughtBy.length > 0) {
    fact('Learned from', el('span', { class: 'ref-list' }, ...recipe.taughtBy.map((t) => itemMention(t, currentId))));
  } else {
    fact('Learned from', 'A trainer');
  }
  if (recipe.skill != null) fact('Requires', `${profession?.name ?? 'Skill'} (${recipe.skill})`);
  card.append(facts);
  if (recipe.reagents.length > 0) card.append(materialsTable(recipe, currentId));
  return card;
}

function materialsTable(recipe, currentId) {
  const table = el('table', { class: 'mats' });
  table.append(el('thead', {}, el('tr', {},
    el('th', { class: 'qty' }, el('span', { class: 'visually-hidden' }, 'Quantity')),
    el('th', {}, 'Materials'),
    el('th', { class: 'num' }, 'Each'),
    el('th', { class: 'num' }, 'Total'))));
  const tbody = el('tbody');
  const { total, missing } = materialCost(recipe);
  for (const { id, qty } of recipe.reagents) {
    const each = priceOf(id);
    const sum = each == null ? null : each * qty;
    tbody.append(el('tr', {},
      el('td', { class: 'qty' }, `${qty}×`),
      el('td', { class: 'mat' }, itemMention(id, currentId)),
      el('td', { class: 'num' }, money(each)),
      el('td', { class: 'num' }, money(sum))));
  }
  table.append(tbody);

  const foot = el('tfoot');
  const row = (label, value, cls = '') => foot.append(el('tr', { class: cls },
    el('td', { colspan: 3 }, label), el('td', { class: 'num' }, value)));
  const priced = recipe.reagents.length - missing;
  if (priced === 0) {
    row('Cost to craft', money(null));
  } else if (missing > 0) {
    row(`Cost to craft, without ${missing} unpriced material${missing > 1 ? 's' : ''}`, el('span', {}, 'at least ', money(total)));
  } else {
    row('Cost to craft', money(total));
  }

  // Compared per crafted item, with the mean quantity for a range.
  const made = (recipe.min + recipe.max) / 2;
  if (recipe.crafted != null && missing === 0) {
    const unit = total / made;
    if (made !== 1) row(`Cost per item (makes ${recipe.min === recipe.max ? made : `${recipe.min}–${recipe.max}`})`, money(unit));
    const market = priceOf(recipe.crafted);
    if (market != null) {
      row(recipe.crafted === currentId ? 'Auction price per item' : 'Auction price of the crafted item', money(market));
      const diff = unit / market - 1;
      const pct = Math.round(Math.abs(diff) * 100);
      const text = pct === 0 ? 'Crafting costs about the same as buying'
        : diff < 0 ? `Crafting is ${pct}% cheaper than buying` : `Crafting costs ${pct}% more than buying`;
      foot.append(el('tr', { class: `verdict ${diff < 0 ? 'cheaper' : diff > 0 ? 'dearer' : ''}` }, el('td', { colspan: 4 }, text)));
    }
  }
  if (recipe.crafted != null) {
    const demand = demandLine(recipe.crafted);
    if (demand) foot.append(el('tr', { class: `demand${demand.thin ? ' thin' : ''}` }, el('td', { colspan: 4 }, demand.text)));
  }
  table.append(foot);
  return table;
}

// How well the crafted item sells, so a cheap craft that nobody buys is not
// mistaken for a profit.
function demandLine(id) {
  const row = state.prices.get(id);
  if (!row) return { thin: true, text: 'The crafted item was not listed here in the last 29 days, so there are no sales to go by.' };
  if (row.sold == null) return null;
  if (row.sold === 0) return { thin: true, text: `No sales of the crafted item seen in the last ${RECENT_DAYS} days.` };
  const text = `The crafted item sells about ${rate(row.sold)} a day here (last ${RECENT_DAYS} days, estimated).`;
  return row.signal === 'thin' ? { thin: true, text: `${text} A thin market: a listing can wait days for a buyer.` } : { thin: false, text };
}

function usedInSection(id) {
  const recipes = state.crafting?.usedIn.get(id);
  if (!recipes?.length) return null;
  const sorted = [...recipes].sort((a, b) =>
    (a.profession?.name ?? '').localeCompare(b.profession?.name ?? '') || a.name.localeCompare(b.name));
  const section = el('section', { class: 'crafting' },
    el('h3', {}, `Used in ${sorted.length} recipe${sorted.length > 1 ? 's' : ''}`));
  const list = el('ul', { class: 'used-in' });
  for (const recipe of sorted) {
    const qty = recipe.reagents.find((r) => r.id === id)?.qty ?? 1;
    // Recipes that create no item (enchantments) link to the recipe.
    const label = recipe.crafted != null ? itemRef(recipe.crafted) : recipeLink(recipe);
    list.append(el('li', {}, label, el('span', { class: 'muted' }, `${recipe.profession?.name ?? ''} · ${qty}×`)));
  }
  section.append(list);
  if (sorted.length > USED_IN_SHOWN) {
    list.classList.add('collapsed');
    const more = el('button', { class: 'more', type: 'button' }, `Show all ${sorted.length}`);
    more.addEventListener('click', () => {
      list.classList.remove('collapsed');
      more.remove();
    });
    section.append(more);
  }
  return section;
}

// The house's series for the item, with days older than the retention
// window set to null. Data built before sales estimates has four series.
function visibleSeries(raw = []) {
  return [MEDIAN, LOW, QTY, MIN, SOLD, SALE].map((k) =>
    state.meta.days.map((_, i) => (state.visible[i] ? raw[k]?.[i] ?? null : null)));
}

// Units sold on day i: 0 on a day with sales estimates where the item has
// none, null on a day without estimates.
function soldOn(series, i) {
  if (!state.meta.sales?.[i] || !state.visible[i]) return null;
  return series[SOLD][i] ?? 0;
}

function itemMarket(series) {
  const days = state.meta.days;
  return marketStats(
    { median: series[MEDIAN], low: series[LOW], qty: series[QTY], sold: series[SOLD], sale: series[SALE] },
    {
      scans: state.meta.scans ?? days.map(() => null),
      sales: days.map((_, i) => Boolean(state.meta.sales?.[i]) && state.visible[i]),
    });
}

function tileGrid() {
  const tiles = el('div', { class: 'tiles' });
  const tile = (label, value, hint, cls = '') => {
    const t = el('div', { class: `tile ${cls}`.trim() }, el('div', { class: 'label' }, label));
    t.append(el('div', { class: 'value' }, value));
    if (hint) t.append(el('div', { class: 'hint' }, hint));
    tiles.append(t);
  };
  return { tiles, tile };
}

// Prices first, led by the cheapest listing (what a buyer pays) and the sale
// price, then the market: sales, stock, trends and the signal.
function summarySections(series, readings) {
  const median = series[MEDIAN];
  const last = lastIndex(median);
  const latest = median[last];
  const stats = seriesStats(median);
  const market = itemMarket(series);
  const day = formatDate(state.meta.days[last]);
  const now = newestReading(readings);

  const prices = tileGrid();
  if (now) prices.tile('Lowest listing', money(now.low), `cheapest buyout, ${formatTime(now.time)}`, 'primary');
  else prices.tile('Lowest listing', money(series[LOW][last]), `typical cheapest buyout, ${day}`, 'primary');
  prices.tile('Sale price', money(market.salePrice), market.salePrice == null
    ? `no sales seen in the last ${RECENT_DAYS} days`
    : `half of the units sold in the last ${RECENT_DAYS} days sold for less`, 'primary');
  prices.tile('Daily median', money(latest), day);
  if (stats) {
    prices.tile('29-day median', money(Math.round(stats.median)), el('span', {}, 'middle half ', money(Math.round(stats.p25)), ' to ', money(Math.round(stats.p75))));
    const v = verdict(latest, median, stats);
    prices.tile('Verdict', v.label, v.hint);
  } else {
    prices.tile('Verdict', 'Too few days', `needs listings on ${MIN_DAYS} days`);
  }

  const section = el('section', { class: 'market' }, el('h3', {}, 'Market'));
  if (market.signal) {
    section.append(el('div', { class: 'signal-box' }, signalBadge(market.signal), el('p', {}, SIGNALS[market.signal].text)));
  }
  const m = tileGrid();
  let soldHint = `estimated, last ${RECENT_DAYS} days`;
  if (market.soldPerDay == null) soldHint = `needs ${MIN_COMPARE_DAYS} days of sales estimates`;
  else if (market.salesChange != null) soldHint = `${percent(market.salesChange)} against the days before`;
  m.tile('Sold per day', rate(market.soldPerDay), soldHint);
  if (now) {
    m.tile('Listed', count(now.qty), market.soldPerDay > 0 && now.qty != null
      ? `lasts ${duration(now.qty / market.soldPerDay)} at this rate`
      : formatTime(now.time));
  } else {
    m.tile('Listed', count(series[QTY][last]), market.stockDays == null ? `daily mean, ${day}` : `lasts ${duration(market.stockDays)} at this rate`);
  }
  m.tile('Price change', market.priceChange == null ? dash() : percent(market.priceChange), market.priceChange == null
    ? `needs listings on ${MIN_COMPARE_DAYS} days before the last ${RECENT_DAYS}`
    : `daily median, last ${RECENT_DAYS} days against the days before`);
  m.tile('Price swings', swings(market.volatility), market.volatility == null
    ? `needs listings on ${MIN_DAYS} days`
    : `the daily median varies by about ${Math.round(market.volatility * 100)}%`);
  section.append(m.tiles);
  return [prices.tiles, section];
}

function swings(volatility) {
  if (volatility == null) return dash();
  if (volatility < 0.1) return 'Low';
  if (volatility < 0.25) return 'Moderate';
  return 'High';
}

// A stock of days' worth of sales, in hours under two days.
function duration(days) {
  if (days < 2) {
    const hours = Math.max(1, Math.round(days * 24));
    return `about ${hours} hour${hours > 1 ? 's' : ''}`;
  }
  return days < 60 ? `about ${Math.round(days)} days` : 'over 2 months';
}

function signalBadge(signal) {
  if (!signal) return dash();
  return el('span', { class: `signal signal-${signal}` }, SIGNALS[signal].label);
}

// Units per day, with one decimal below 10.
function rate(v) {
  if (v == null) return dash();
  if (v > 0 && v < 10) return v.toFixed(1);
  return Math.round(v).toLocaleString('en-US');
}

// Robust z-score of the latest day against the window, as in docs/ideas.md.
// A MAD of 0 (stable prices) is floored at 1% of the median.
function verdict(latest, median, stats) {
  const spread = 1.4826 * Math.max(stats.mad, stats.median * 0.01, 1);
  const z = (latest - stats.median) / spread;
  const others = median.filter((v) => v != null);
  const above = others.filter((v) => v > latest).length;
  const share = Math.round((above / others.length) * 100);
  const change = stats.median ? latest / stats.median - 1 : 0;
  let label = 'Typical price';
  if (z <= -2) label = 'Unusually cheap';
  else if (z <= -1) label = 'Cheaper than usual';
  else if (z >= 2) label = 'Unusually expensive';
  else if (z >= 1) label = 'Pricier than usual';
  const rel = Math.abs(change) < 0.005 ? 'at the median' : `${Math.round(Math.abs(change) * 100)}% ${change < 0 ? 'below' : 'above'} median`;
  return { label, hint: `${rel}, cheaper than ${share}% of days` };
}

// hours: for the chart with one point per scan (drawReadings).
function legend(hours = false) {
  const box = el('div', { class: 'legend' });
  const key = (cls, color, label) => {
    const span = el('span');
    span.append(el('span', { class: `key ${cls}`, style: `background:${color}` }), label);
    box.append(span);
  };
  if (hours) {
    key('', 'var(--series-1)', 'Median listing');
    key('', 'var(--series-2)', 'Lowest listing');
    key('bar', 'var(--qty)', 'Quantity listed');
    key('bar', 'var(--sold)', 'Sold per day (estimated)');
    return box;
  }
  key('', 'var(--series-1)', 'Daily median');
  key('', 'var(--series-2)', 'Typical lowest listing');
  key('', 'var(--series-3)', 'Sale price');
  key('bar', 'var(--qty)', 'Quantity listed');
  key('bar', 'var(--sold)', 'Sold (estimated)');
  return box;
}

function dailyTable(series) {
  const details = el('details');
  details.append(el('summary', {}, 'Daily values'));
  const table = el('table', { class: 'small' });
  table.append(el('thead', {}, el('tr', {},
    el('th', {}, 'Day'), el('th', { class: 'num' }, 'Median'), el('th', { class: 'num' }, 'Typical lowest'),
    el('th', { class: 'num' }, 'Lowest'), el('th', { class: 'num' }, 'Sale price'), el('th', { class: 'num' }, 'Listed'),
    el('th', { class: 'num' }, 'Sold'))));
  const tbody = el('tbody');
  for (let i = state.meta.days.length - 1; i >= 0; i--) {
    if (!state.visible[i]) continue;
    tbody.append(el('tr', {},
      el('td', {}, formatDate(state.meta.days[i])),
      el('td', { class: 'num' }, money(series[MEDIAN][i])),
      el('td', { class: 'num' }, money(series[LOW][i])),
      el('td', { class: 'num' }, money(series[MIN][i])),
      el('td', { class: 'num' }, money(series[SALE][i])),
      el('td', { class: 'num' }, count(series[QTY][i])),
      el('td', { class: 'num' }, count(soldOn(series, i)))));
  }
  table.append(tbody);
  details.append(el('div', { class: 'table-wrap' }, table));
  return details;
}

function houseTable(all, id, allReadings) {
  const wrap = el('div');
  wrap.append(el('h3', {}, 'All auction houses'));
  const table = el('table', { class: 'small' });
  table.append(el('thead', {}, el('tr', {},
    el('th', {}, 'House'), el('th', { class: 'num' }, 'Lowest'), el('th', { class: 'num' }, 'Sale price'),
    el('th', { class: 'num' }, 'Sold/day'))));
  const tbody = el('tbody');
  for (const house of state.meta.houses) {
    if (!all[house.key]) continue;
    const s = visibleSeries(all[house.key]);
    const values = s[MEDIAN].filter((v) => v != null);
    if (values.length === 0) continue;
    const market = itemMarket(s);
    const tr = el('tr', {}, el('td', {}, el('a', { href: hashFor(state.region, house.key, id) }, houseLabel(house))));
    if (house.key === state.house) tr.setAttribute('aria-current', 'true');
    const now = newestReading(houseReadings(allReadings, house));
    tr.append(
      el('td', { class: 'num' }, money(now ? now.low : s[LOW][lastIndex(s[MEDIAN])])),
      el('td', { class: 'num' }, money(market.salePrice)),
      el('td', { class: 'num' }, rate(market.soldPerDay)));
    tbody.append(tr);
  }
  if (!tbody.children.length) return el('p', { class: 'note' }, 'Not listed in any auction house in the last 29 days.');
  table.append(tbody);
  wrap.append(el('div', { class: 'table-wrap' }, table));
  wrap.append(el('p', { class: 'note' }, `Lowest: the lowest listing in the newest scan with the item. Sale price and sold per day: last ${RECENT_DAYS} days. A row for all rulesets shows the median of that faction's houses.`));
  return wrap;
}

// ---------- chart ----------

// Price lines on top, then columns of the quantity listed and of the units
// sold, each panel with its own scale, sharing one x scale and one crosshair.
// Days without listings break the lines.
function drawChart(container, series) {
  const width = container.clientWidth;
  if (width === 0) return;
  const days = state.meta.days;
  const n = days.length;
  const m = { left: 58, right: 10, top: 8 };
  const priceH = 200;
  const gap = 34;
  const qtyH = 56;
  const sold = series[SOLD].map((_, i) => soldOn(series, i));
  const hasSold = sold.some((v) => v != null);
  const soldGap = hasSold ? 30 : 0;
  const soldH = hasSold ? 56 : 0;
  const axisH = 22;
  const height = m.top + priceH + gap + qtyH + soldGap + soldH + axisH;
  const plotW = width - m.left - m.right;
  const band = plotW / n;
  const x = (i) => m.left + band * (i + 0.5);

  const prices = [...series[MEDIAN], ...series[LOW], ...series[SALE]].filter((v) => v != null);
  const ticks = niceTicks(Math.min(...prices), Math.max(...prices), 4);
  const lo = ticks[0];
  const hi = ticks.at(-1);
  const y = (v) => m.top + priceH - ((v - lo) / (hi - lo)) * priceH;
  const qtyTop = m.top + priceH + gap;
  const qtyMax = Math.max(1, ...series[QTY].filter((v) => v != null));
  const qy = (v) => qtyTop + qtyH - (v / qtyMax) * qtyH;
  const soldTop = qtyTop + qtyH + soldGap;
  const soldMax = Math.max(1, ...sold.filter((v) => v != null));
  const sy = (v) => soldTop + soldH - (v / soldMax) * soldH;
  const bottom = hasSold ? soldTop + soldH : qtyTop + qtyH;

  const svg = svgEl('svg', { width, height, viewBox: `0 0 ${width} ${height}`, tabindex: 0, role: 'img',
    'aria-label': `Daily median, typical lowest listing and sale price over ${n} days, with the quantity listed and the units sold. Use the arrow keys to read each day.` });

  for (const t of ticks) {
    svg.append(svgEl('line', { x1: m.left, x2: width - m.right, y1: y(t), y2: y(t), stroke: 'var(--grid)', 'stroke-width': 1 }));
    svg.append(svgText(m.left - 6, y(t) + 4, moneyShort(t), 'end'));
  }
  svg.append(svgEl('line', { x1: m.left, x2: width - m.right, y1: qtyTop + qtyH, y2: qtyTop + qtyH, stroke: 'var(--axis)', 'stroke-width': 1 }));
  svg.append(svgText(m.left - 6, qtyTop + 8, compact(qtyMax), 'end'));
  svg.append(svgText(m.left - 6, qtyTop + qtyH, '0', 'end'));
  svg.append(svgText(m.left, qtyTop - 8, 'Quantity listed', 'start'));
  if (hasSold) {
    svg.append(svgEl('line', { x1: m.left, x2: width - m.right, y1: soldTop + soldH, y2: soldTop + soldH, stroke: 'var(--axis)', 'stroke-width': 1 }));
    svg.append(svgText(m.left - 6, soldTop + 8, compact(soldMax), 'end'));
    svg.append(svgText(m.left - 6, soldTop + soldH, '0', 'end'));
    svg.append(svgText(m.left, soldTop - 8, 'Sold (estimated)', 'start'));
  }

  const barW = Math.max(1, Math.min(24, band - 2));
  series[QTY].forEach((v, i) => {
    if (v == null || v <= 0) return;
    svg.append(svgEl('path', { d: topRoundedBar(x(i) - barW / 2, qy(v), barW, qtyTop + qtyH - qy(v), Math.min(4, barW / 2)), fill: 'var(--qty)' }));
  });
  sold.forEach((v, i) => {
    if (v == null || v <= 0) return;
    svg.append(svgEl('path', { d: topRoundedBar(x(i) - barW / 2, sy(v), barW, soldTop + soldH - sy(v), Math.min(4, barW / 2)), fill: 'var(--sold)' }));
  });

  const step = Math.max(1, Math.ceil(56 / band));
  for (let i = n - 1; i >= 0; i -= step) {
    svg.append(svgText(x(i), bottom + 16, formatDate(days[i], true), 'middle'));
  }

  for (const [s, color] of [[SALE, 'var(--series-3)'], [LOW, 'var(--series-2)'], [MEDIAN, 'var(--series-1)']]) {
    const values = series[s];
    svg.append(svgEl('path', { d: linePath(values, x, y), fill: 'none', stroke: color, 'stroke-width': 2, 'stroke-linejoin': 'round', 'stroke-linecap': 'round' }));
    values.forEach((v, i) => {
      const isolated = v != null && values[i - 1] == null && values[i + 1] == null;
      if (isolated || (v != null && i === lastIndex(values))) {
        svg.append(svgEl('circle', { cx: x(i), cy: y(v), r: 4, fill: color, stroke: 'var(--surface)', 'stroke-width': 2 }));
      }
    });
  }

  const cross = svgEl('line', { y1: m.top, y2: bottom, stroke: 'var(--axis)', 'stroke-width': 1, visibility: 'hidden' });
  const lines = [[MEDIAN, 'var(--series-1)'], [LOW, 'var(--series-2)'], [SALE, 'var(--series-3)']];
  const dots = lines.map(([, color]) => svgEl('circle', { r: 4, fill: color, stroke: 'var(--surface)', 'stroke-width': 2, visibility: 'hidden' }));
  svg.append(cross, ...dots);
  const hit = svgEl('rect', { x: m.left, y: m.top, width: plotW, height: bottom - m.top, fill: 'transparent' });
  svg.append(hit);

  const tooltip = el('div', { class: 'tooltip', hidden: '' });
  let current = null;
  const show = (i) => {
    current = Math.max(0, Math.min(n - 1, i));
    if (!state.visible[current]) {
      hide();
      return;
    }
    cross.setAttribute('x1', x(current));
    cross.setAttribute('x2', x(current));
    cross.setAttribute('visibility', 'visible');
    lines.forEach(([s], k) => {
      const v = series[s][current];
      dots[k].setAttribute('visibility', v == null ? 'hidden' : 'visible');
      if (v != null) {
        dots[k].setAttribute('cx', x(current));
        dots[k].setAttribute('cy', y(v));
      }
    });
    tooltip.replaceChildren(el('div', { class: 'date' }, formatDate(days[current])));
    const row = (keyCls, color, value, label) => {
      const r = el('div', { class: 'row' });
      r.append(keyCls == null ? el('span', { class: 'key' }) : el('span', { class: `key ${keyCls}`, style: `background:${color}` }));
      r.append(el('strong', {}, value), el('span', {}, label));
      tooltip.append(r);
    };
    if (series[MEDIAN][current] == null) tooltip.append(el('div', {}, 'No listings'));
    else {
      row('', 'var(--series-1)', money(series[MEDIAN][current]), 'median');
      row('', 'var(--series-2)', money(series[LOW][current]), 'typical lowest');
      row(null, null, money(series[MIN][current]), 'lowest');
      row('bar', 'var(--qty)', count(series[QTY][current]), 'listed');
    }
    if (sold[current] != null) {
      if (series[SALE][current] != null) row('', 'var(--series-3)', money(series[SALE][current]), 'sale price');
      row('bar', 'var(--sold)', count(sold[current]), 'sold');
    }
    tooltip.hidden = false;
    const left = x(current) + 12;
    const tw = tooltip.offsetWidth;
    tooltip.style.left = `${left + tw > width ? x(current) - 12 - tw : left}px`;
  };
  const hide = () => {
    current = null;
    tooltip.hidden = true;
    cross.setAttribute('visibility', 'hidden');
    for (const d of dots) d.setAttribute('visibility', 'hidden');
  };
  const fromPointer = (e) => {
    const rect = svg.getBoundingClientRect();
    show(Math.floor((e.clientX - rect.left - m.left) / band));
  };
  hit.addEventListener('pointermove', fromPointer);
  hit.addEventListener('pointerdown', fromPointer);
  hit.addEventListener('pointerleave', hide);
  svg.addEventListener('focus', () => show(lastIndex(series[MEDIAN])));
  svg.addEventListener('blur', hide);
  svg.addEventListener('keydown', (e) => {
    if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
      e.preventDefault();
      show((current ?? n - 1) + (e.key === 'ArrowLeft' ? -1 : 1));
    } else if (e.key === 'Escape') hide();
  });

  container.replaceChildren(svg, tooltip);
}

const DAYS_NOTE = 'Daily median: the median of the day\'s scan medians, weighted by quantity. Typical lowest listing: the median of the day\'s lowest buyouts. ' +
  'Sold: units that left an auction before it could expire, counted from one scan to the next. Units listed and sold between two scans are missed, and a cancelled cheapest auction counts as a sale, so this is an estimate. ' +
  'Sale price: the price at which half of the estimated units sold.';
const HOURS_NOTE = 'One reading per scan: the auction house data changes once an hour. Lowest listing: the cheapest buyout in the scan. Median listing: the price at which half of the listed units cost less. ' +
  'Sold is counted per day (UTC) and is an estimate: units that left an auction before it could expire. Times are in your time zone.';

// The chart with its legend and note, and, with readings, the choice between
// one point per scan for the last days and one per day for the window.
function chartSection(series, readings) {
  const chart = el('div', { class: 'chart' });
  const legendBox = el('div');
  const note = el('p', { class: 'note' });
  const parts = [];
  const draw = () => {
    const hours = readings != null && chartView === 'hours';
    legendBox.replaceChildren(legend(hours));
    note.textContent = hours ? HOURS_NOTE : DAYS_NOTE;
    if (hours) drawReadings(chart, readings, series);
    else drawChart(chart, series);
  };
  if (readings) {
    const first = state.readingShown.indexOf(true);
    const span = Math.max(1, Math.round((state.times.at(-1) - state.times[first]) / 86400));
    const views = el('div', { class: 'views', role: 'group', 'aria-label': 'Chart range' });
    for (const [view, label] of [['hours', `Hourly, last ${span} days`], ['days', `Daily, ${state.meta.days.length} days`]]) {
      const button = el('button', { type: 'button', 'aria-pressed': String(chartView === view) }, label);
      button.addEventListener('click', () => {
        chartView = view;
        for (const other of views.children) other.setAttribute('aria-pressed', String(other === button));
        draw();
      });
      views.append(button);
    }
    parts.push(views);
  }
  parts.push(legendBox, chart, note);
  requestAnimationFrame(() => {
    draw();
    chartObserver = new ResizeObserver(draw);
    chartObserver.observe(chart);
  });
  return parts;
}

function readingsTable(readings) {
  const details = el('details');
  details.append(el('summary', {}, 'Hourly values'));
  const table = el('table', { class: 'small' });
  table.append(el('thead', {}, el('tr', {},
    el('th', {}, 'Scan'), el('th', { class: 'num' }, 'Lowest'), el('th', { class: 'num' }, 'Median'),
    el('th', { class: 'num' }, 'Listed'))));
  const tbody = el('tbody');
  for (let i = state.times.length - 1; i >= 0; i--) {
    if (!state.readingShown[i]) continue;
    tbody.append(el('tr', {},
      el('td', {}, formatTime(state.times[i])),
      el('td', { class: 'num' }, money(readings.low[i])),
      el('td', { class: 'num' }, money(readings.median[i])),
      el('td', { class: 'num' }, count(readings.qty[i]))));
  }
  table.append(tbody);
  details.append(el('div', { class: 'table-wrap' }, table));
  return details;
}

// One point per scan on a time axis: the lowest and the median listing as
// lines, the quantity listed as an area, and the units sold as one column per
// UTC day, since sales are counted by day. Scans without the item break the
// lines.
function drawReadings(container, readings, series) {
  const width = container.clientWidth;
  if (width === 0) return;
  const times = state.times;
  const n = times.length;
  const first = state.readingShown.indexOf(true);
  const t0 = times[first];
  const t1 = Math.max(times[n - 1], t0 + 3600);
  const m = { left: 58, right: 10, top: 8 };
  const priceH = 200;
  const gap = 34;
  const qtyH = 56;
  // Sold per day, for the days the axis covers: [from, to, units].
  const sold = [];
  state.meta.days.forEach((day, d) => {
    const units = soldOn(series, d);
    const from = Date.parse(`${day}T00:00:00Z`) / 1000;
    if (units != null && from + 86400 > t0 && from < t1) sold.push([Math.max(from, t0), Math.min(from + 86400, t1), units, day]);
  });
  const hasSold = sold.length > 0;
  const soldGap = hasSold ? 30 : 0;
  const soldH = hasSold ? 56 : 0;
  const axisH = 22;
  const height = m.top + priceH + gap + qtyH + soldGap + soldH + axisH;
  const plotW = width - m.left - m.right;
  const xt = (t) => m.left + ((t - t0) / (t1 - t0)) * plotW;
  const x = (i) => xt(times[i]);

  const prices = [...readings.median, ...readings.low].filter((v) => v != null);
  const ticks = niceTicks(Math.min(...prices), Math.max(...prices), 4);
  const lo = ticks[0];
  const hi = ticks.at(-1);
  const y = (v) => m.top + priceH - ((v - lo) / (hi - lo)) * priceH;
  const qtyTop = m.top + priceH + gap;
  const qtyMax = Math.max(1, ...readings.qty.filter((v) => v != null));
  const qy = (v) => qtyTop + qtyH - (v / qtyMax) * qtyH;
  const soldTop = qtyTop + qtyH + soldGap;
  const soldMax = Math.max(1, ...sold.map((s) => s[2]));
  const sy = (v) => soldTop + soldH - (v / soldMax) * soldH;
  const bottom = hasSold ? soldTop + soldH : qtyTop + qtyH;

  const svg = svgEl('svg', { width, height, viewBox: `0 0 ${width} ${height}`, tabindex: 0, role: 'img',
    'aria-label': `Lowest and median listing in each of ${n - first} scans, with the quantity listed and the units sold per day. Use the arrow keys to read each scan.` });

  for (const t of ticks) {
    svg.append(svgEl('line', { x1: m.left, x2: width - m.right, y1: y(t), y2: y(t), stroke: 'var(--grid)', 'stroke-width': 1 }));
    svg.append(svgText(m.left - 6, y(t) + 4, moneyShort(t), 'end'));
  }
  // A line and a date at each midnight of the viewer's time zone.
  const midnight = new Date(t0 * 1000);
  midnight.setHours(24, 0, 0, 0);
  const dayW = (86400 / (t1 - t0)) * plotW;
  const step = Math.max(1, Math.ceil(56 / dayW));
  for (let k = 0; midnight.getTime() / 1000 <= t1; k++, midnight.setDate(midnight.getDate() + 1)) {
    const mx = xt(midnight.getTime() / 1000);
    svg.append(svgEl('line', { x1: mx, x2: mx, y1: m.top, y2: bottom, stroke: 'var(--grid)', 'stroke-width': 1 }));
    if (k % step === 0 && mx + 44 < width) {
      svg.append(svgText(mx + 4, bottom + 16, midnight.toLocaleDateString('en-GB', { day: 'numeric', month: 'short' }), 'start'));
    }
  }
  svg.append(svgEl('line', { x1: m.left, x2: width - m.right, y1: qtyTop + qtyH, y2: qtyTop + qtyH, stroke: 'var(--axis)', 'stroke-width': 1 }));
  svg.append(svgText(m.left - 6, qtyTop + 8, compact(qtyMax), 'end'));
  svg.append(svgText(m.left - 6, qtyTop + qtyH, '0', 'end'));
  svg.append(svgText(m.left, qtyTop - 8, 'Quantity listed', 'start'));
  if (hasSold) {
    svg.append(svgEl('line', { x1: m.left, x2: width - m.right, y1: soldTop + soldH, y2: soldTop + soldH, stroke: 'var(--axis)', 'stroke-width': 1 }));
    svg.append(svgText(m.left - 6, soldTop + 8, compact(soldMax), 'end'));
    svg.append(svgText(m.left - 6, soldTop + soldH, '0', 'end'));
    svg.append(svgText(m.left, soldTop - 8, 'Sold per day (estimated)', 'start'));
  }

  // Quantity: each reading holds until the next scan.
  const base = qtyTop + qtyH;
  let area = '';
  let open = false;
  readings.qty.forEach((v, i) => {
    if (i < first || v == null) {
      if (open) area += `V${base}Z`;
      open = false;
      return;
    }
    const to = i + 1 < n ? x(i + 1) : x(i);
    area += `${open ? '' : `M${x(i).toFixed(1)},${base}`}V${qy(v).toFixed(1)}H${to.toFixed(1)}`;
    open = true;
  });
  if (open) area += `V${base}Z`;
  svg.append(svgEl('path', { d: area, fill: 'var(--qty)' }));
  for (const [from, to, units] of sold) {
    if (units <= 0) continue;
    const w = Math.max(1, xt(to) - xt(from) - 2);
    svg.append(svgEl('path', { d: topRoundedBar(xt(from) + 1, sy(units), w, soldTop + soldH - sy(units), Math.min(4, w / 2)), fill: 'var(--sold)' }));
  }

  const lines = [['median', 'var(--series-1)'], ['low', 'var(--series-2)']];
  for (const [key, color] of [...lines].reverse()) {
    const values = readings[key];
    svg.append(svgEl('path', { d: linePath(values, x, y), fill: 'none', stroke: color, 'stroke-width': 2, 'stroke-linejoin': 'round', 'stroke-linecap': 'round' }));
    values.forEach((v, i) => {
      const isolated = v != null && values[i - 1] == null && values[i + 1] == null;
      if (isolated || (v != null && i === lastIndex(values))) {
        svg.append(svgEl('circle', { cx: x(i), cy: y(v), r: isolated && i !== lastIndex(values) ? 2 : 4, fill: color, stroke: 'var(--surface)', 'stroke-width': isolated && i !== lastIndex(values) ? 0 : 2 }));
      }
    });
  }

  const cross = svgEl('line', { y1: m.top, y2: bottom, stroke: 'var(--axis)', 'stroke-width': 1, visibility: 'hidden' });
  const dots = lines.map(([, color]) => svgEl('circle', { r: 4, fill: color, stroke: 'var(--surface)', 'stroke-width': 2, visibility: 'hidden' }));
  svg.append(cross, ...dots);
  const hit = svgEl('rect', { x: m.left, y: m.top, width: plotW, height: bottom - m.top, fill: 'transparent' });
  svg.append(hit);

  const tooltip = el('div', { class: 'tooltip', hidden: '' });
  let current = null;
  const show = (i) => {
    current = Math.max(first, Math.min(n - 1, i));
    cross.setAttribute('x1', x(current));
    cross.setAttribute('x2', x(current));
    cross.setAttribute('visibility', 'visible');
    lines.forEach(([key], k) => {
      const v = readings[key][current];
      dots[k].setAttribute('visibility', v == null ? 'hidden' : 'visible');
      if (v != null) {
        dots[k].setAttribute('cx', x(current));
        dots[k].setAttribute('cy', y(v));
      }
    });
    tooltip.replaceChildren(el('div', { class: 'date' }, formatTime(times[current])));
    const row = (keyCls, color, value, label) => {
      const r = el('div', { class: 'row' });
      r.append(el('span', { class: `key ${keyCls}`, style: `background:${color}` }));
      r.append(el('strong', {}, value), el('span', {}, label));
      tooltip.append(r);
    };
    if (readings.median[current] == null) tooltip.append(el('div', {}, 'No listings'));
    else {
      row('', 'var(--series-2)', money(readings.low[current]), 'lowest');
      row('', 'var(--series-1)', money(readings.median[current]), 'median');
      row('bar', 'var(--qty)', count(readings.qty[current]), 'listed');
    }
    const day = sold.find(([from, to]) => times[current] >= from && times[current] < to);
    if (day) row('bar', 'var(--sold)', count(day[2]), `sold on ${formatDate(day[3], true)} (UTC)`);
    tooltip.hidden = false;
    const left = x(current) + 12;
    const tw = tooltip.offsetWidth;
    tooltip.style.left = `${left + tw > width ? x(current) - 12 - tw : left}px`;
  };
  const hide = () => {
    current = null;
    tooltip.hidden = true;
    cross.setAttribute('visibility', 'hidden');
    for (const d of dots) d.setAttribute('visibility', 'hidden');
  };
  // The scan nearest to the pointer.
  const fromPointer = (e) => {
    const rect = svg.getBoundingClientRect();
    const t = t0 + ((e.clientX - rect.left - m.left) / plotW) * (t1 - t0);
    let best = first;
    for (let i = first; i < n; i++) if (Math.abs(times[i] - t) < Math.abs(times[best] - t)) best = i;
    show(best);
  };
  hit.addEventListener('pointermove', fromPointer);
  hit.addEventListener('pointerdown', fromPointer);
  hit.addEventListener('pointerleave', hide);
  svg.addEventListener('focus', () => show(Math.max(first, lastIndex(readings.median))));
  svg.addEventListener('blur', hide);
  svg.addEventListener('keydown', (e) => {
    if (e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
      e.preventDefault();
      show((current ?? n - 1) + (e.key === 'ArrowLeft' ? -1 : 1));
    } else if (e.key === 'Escape') hide();
  });

  container.replaceChildren(svg, tooltip);
}

function linePath(values, x, y) {
  let d = '';
  let open = false;
  values.forEach((v, i) => {
    if (v == null) {
      open = false;
      return;
    }
    d += `${open ? 'L' : 'M'}${x(i).toFixed(1)},${y(v).toFixed(1)}`;
    open = true;
  });
  return d;
}

function topRoundedBar(x0, y0, w, h, r) {
  const rr = Math.min(r, h);
  return `M${x0},${y0 + h}V${y0 + rr}Q${x0},${y0} ${x0 + rr},${y0}H${x0 + w - rr}Q${x0 + w},${y0} ${x0 + w},${y0 + rr}V${y0 + h}Z`;
}

function niceTicks(min, max, count) {
  if (min === max) {
    const pad = Math.max(1, Math.abs(min) * 0.1);
    min -= pad;
    max += pad;
  }
  min = Math.max(0, min);
  const raw = (max - min) / count;
  const mag = 10 ** Math.floor(Math.log10(raw));
  const step = [1, 2, 2.5, 5, 10].map((f) => f * mag).find((s) => s >= raw);
  const start = Math.floor(min / step) * step;
  const ticks = [];
  for (let t = start; t < max + step - 1e-9; t += step) ticks.push(Math.round(t));
  return ticks;
}

// ---------- formatting ----------

function money(copper) {
  if (copper == null) return dash();
  const span = el('span', { class: 'money' });
  const v = Math.round(copper);
  const g = Math.floor(v / 10000);
  const s = Math.floor((v % 10000) / 100);
  const c = v % 100;
  const parts = [];
  if (g > 0) parts.push([g.toLocaleString('en-US'), 'g']);
  if (s > 0 && g < 10000) parts.push([s, 's']);
  if ((c > 0 && g < 100) || parts.length === 0) parts.push([c, 'c']);
  parts.forEach(([n, unit], i) => {
    if (i > 0) span.append(' ');
    span.append(String(n), el('span', { class: unit }, unit));
  });
  return span;
}

function moneyShort(copper) {
  if (copper >= 10000) return `${trim(copper / 10000)}g`;
  if (copper >= 100) return `${trim(copper / 100)}s`;
  return `${copper}c`;
}

function trim(v) {
  return v >= 100 ? Math.round(v).toLocaleString('en-US') : String(Number(v.toPrecision(3)));
}

function compact(v) {
  return new Intl.NumberFormat('en-US', { notation: 'compact', maximumFractionDigits: 1 }).format(v);
}

function count(v) {
  return v == null ? dash() : Math.round(v).toLocaleString('en-US');
}

function percent(v) {
  if (v == null) return dash();
  const p = Math.round(v * 100);
  return p === 0 ? '0%' : `${p > 0 ? '+' : '−'}${Math.abs(p)}%`;
}

function dash() {
  return el('span', { class: 'muted' }, '–');
}

function formatDate(iso, short = false) {
  const d = new Date(`${iso}T00:00:00Z`);
  return d.toLocaleDateString('en-GB', short
    ? { day: 'numeric', month: 'short', timeZone: 'UTC' }
    : { weekday: 'short', day: 'numeric', month: 'short', timeZone: 'UTC' });
}

// A scan's time, in the viewer's time zone: "Sat 19 Dec, 15:02".
function formatTime(seconds) {
  return new Date(seconds * 1000).toLocaleString('en-GB',
    { weekday: 'short', day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });
}

// How long ago a time was: "35 min", "5 h", "3 d".
function age(seconds) {
  const minutes = Math.max(0, Math.round((Date.now() / 1000 - seconds) / 60));
  if (minutes < 90) return `${minutes} min`;
  if (minutes < 48 * 60) return `${Math.round(minutes / 60)} h`;
  return `${Math.round(minutes / 1440)} d`;
}

function titleCase(s) {
  return s.charAt(0) + s.slice(1).toLowerCase();
}

function lastIndex(values) {
  for (let i = values.length - 1; i >= 0; i--) if (values[i] != null) return i;
  return -1;
}

// ---------- DOM helpers ----------

function el(tag, attrs = {}, ...children) {
  const node = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) node.setAttribute(k, v);
  for (const child of children) node.append(child);
  return node;
}

function svgEl(tag, attrs = {}) {
  const node = document.createElementNS(SVG_NS, tag);
  for (const [k, v] of Object.entries(attrs)) node.setAttribute(k, v);
  return node;
}

function svgText(x, y, text, anchor) {
  const t = svgEl('text', { x, y, 'text-anchor': anchor });
  t.textContent = text;
  return t;
}

function setStatus(text) {
  const status = $('status');
  status.textContent = text;
  status.hidden = false;
}

function showLayout() {
  $('status').hidden = true;
  $('layout').hidden = false;
}

// ---------- start ----------

async function init() {
  wireControls();
  wireTooltips();
  setStatus('Loading…');
  try {
    state.config = await getJson('data/regions.json');
  } catch (err) {
    setStatus(`Could not load the price data (${err.message}).`);
    return;
  }
  const { generated, regions, repository } = state.config;
  $('updated').textContent = `Updated ${new Date(generated).toLocaleString('en-GB', { dateStyle: 'medium', timeStyle: 'short', timeZone: 'UTC' })} UTC.`;
  if (repository) {
    $('repo-link').href = `https://github.com/${repository}`;
    $('privacy-link').href = `https://github.com/${repository}/blob/main/PRIVACY.md`;
    $('links').hidden = false;
  }
  if (regions.length === 0) {
    setStatus('No price data yet. Prices appear after the first complete UTC day of collection.');
    return;
  }
  // The page works without recipes, so a failed load only hides them.
  state.crafting = await loadCrafting().catch(() => null);
  fillProfessions();
  fillSignals();
  const region = $('region');
  for (const r of regions) region.append(new Option(REGION_NAMES[r] ? `${REGION_NAMES[r]} (${r.toUpperCase()})` : r.toUpperCase(), r));
  region.disabled = false;
  window.addEventListener('hashchange', route);
  await route();
}

init();
