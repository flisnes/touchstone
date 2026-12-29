import assert from 'node:assert/strict';
import { test } from 'node:test';
import { fetchWowheadItems, fillFromWowhead, foreverTooltips, ICON_BASE, TOOLTIP_URL, wowheadItem, wowheadLines } from './wowhead.mjs';

const MOUNT = '<table><tr><td><!--nstart--><b class="q4">Mossmane Groverunner</b><!--nend--><!--ndstart--><!--ndend-->'
  + '<span class="q whtt-extra whtt-ilvl"><br>Item Level <!--ilvl-->60</span><!--bo--><br>Binds when picked up<!--ue-->'
  + '<br />Mount <span class="q0">(Account-wide)</span></td></tr></table><table><tr><td>Requires Level <!--rlvl-->60'
  + '<br>Requires <a href="/forever/spell=33391/journeyman-riding" class="q1">Journeyman Riding</a>'
  + '<br><span class="q2">Use: <a href="/forever/spell=1309381/x">Teaches you how to summon this mount.</a></span><br><br>'
  + '<span id="useText2" class="q2"><a href="/forever/spell=1309381/x" class="q2">Summons &amp; dismisses a rideable moose.</a></span><br>'
  + '<div class="whtt-extra whtt-droppedby">Dropped by: Valdrus Blackthorne</div>'
  + '<div class="whtt-extra whtt-dropchance">Drop Chance: 0.62%</div></td></tr></table>';

test('a tooltip becomes lines in the game\'s order, without what Wowhead adds', () => {
  assert.deepEqual(wowheadLines(MOUNT, 'Mossmane Groverunner', 'EPIC'), [
    ['Mossmane Groverunner', 'q:EPIC'],
    ['Binds when picked up'],
    ['Mount (Account-wide)'],
    ['Requires Level 60'],
    ['Requires Journeyman Riding'],
    ['Use: Teaches you how to summon this mount.', 'g'],
    [],
    ['Summons & dismisses a rideable moose.', 'g'],
  ]);
});

test('armour has its slot and type on one line, its set indented and its sell price', () => {
  const html = '<table><tr><td><b class="q4">Grovekeeper Kilt</b><br /><span style="color: #86F6F0">Crafted</span>'
    + '<span class="q"><br>Item Level 60</span><br>Binds when equipped'
    + '<table width="100%"><tr><td>Legs</td><th><!--scstart4:2--><span class="q1">Leather</span><!--scend--></th></tr></table>'
    + '<span><!--amr-->162 Armor</span><br><span>+18 Strength</span>'
    + '<div class="wowhead-tooltip-item-classes">Classes: <a href="/forever/class=11/druid" class="c11">Druid</a></div></td></tr></table>'
    + '<table><tr><td>Requires Level 60<br><!--rr--><br /><span class="q"><a href="/forever/item-set=2115/x" class="q">Grovekeeper Ferocity</a> (0/6)</span>'
    + '<div class="q0 indent"><span><a href="/forever/item=280992/x">Grovekeeper Antlers</a></span><br />'
    + '<span><a href="/forever/item=280995/x">Grovekeeper Kilt</a></span></div><br />'
    + '<span class="q0"><span>(2) Set : <a href="/forever/spell=1/x">Increases your attack speed by 1%.</a></span></span><br>'
    + '<div class="whtt-sellprice">Sell Price: <span class="moneygold">3</span> <span class="moneysilver">21</span> <span class="moneycopper">43</span></div>'
    + '</td></tr></table>';
  assert.deepEqual(wowheadLines(html, 'Grovekeeper Kilt', 'EPIC'), [
    ['Grovekeeper Kilt', 'q:EPIC'],
    ['Crafted', '#86f6f0'],
    ['Item Level 60', 'y'],
    ['Binds when equipped'],
    ['Legs', '', 'Leather'],
    ['162 Armor'],
    ['+18 Strength'],
    ['Classes: Druid'],
    ['Requires Level 60'],
    [],
    ['Grovekeeper Ferocity (0/6)', 'y'],
    ['  Grovekeeper Antlers', 'd'],
    ['  Grovekeeper Kilt', 'd'],
    [],
    ['(2) Set: Increases your attack speed by 1%.', 'd'],
    [32143, '$'],
  ]);
});

test('a recipe keeps its own sell price and not that of what it makes, at the end', () => {
  const html = '<table><tr><td><b class="q2">Schematic: Boots</b></td></tr></table><table><tr><td>Requires Engineering (130)'
    + '<div class="whtt-sellprice">Sell Price: <span class="moneysilver">3</span></div><br />'
    + '<span class="q2"><a href="/forever/item=7189/x">Boots</a></span><br>Binds when equipped'
    + '<div class="whtt-sellprice">Sell Price: <span class="moneysilver">47</span> <span class="moneycopper">12</span></div></td></tr></table>';
  assert.deepEqual(wowheadLines(html, 'Schematic: Boots', 'UNCOMMON'), [
    ['Schematic: Boots', 'q:UNCOMMON'],
    ['Requires Engineering (130)'],
    [],
    ['Boots', 'g'],
    ['Binds when equipped'],
    [300, '$'],
  ]);
});

test('an answer gives name, quality and icon, and nothing without a name', () => {
  assert.deepEqual(wowheadItem({ name: 'Moose', quality: 4, icon: '7949972', tooltip: '<b class="q4">Moose</b>' }),
    { name: 'Moose', quality: 'EPIC', icon: '7949972', lines: [['Moose', 'q:EPIC']] });
  assert.equal(wowheadItem({ name: 'Scroll', quality: 1, icon: 'INV_Scroll_03' }).icon, 'inv_scroll_03');
  // An icon is part of an address, so one that is not a plain name is left out.
  assert.equal(wowheadItem({ name: 'Odd', quality: 99, icon: '../x?y' }).icon, null);
  assert.equal(wowheadItem({ name: 'Odd', quality: 99, icon: 'a' }).quality, null);
  assert.equal(wowheadItem({ name: '', quality: 1 }), null);
  assert.equal(wowheadItem({ error: 'Entity not found' }), null);
});

function fakeFetch(answers, calls = []) {
  return async (url) => {
    calls.push(url);
    const answer = answers[url.slice(TOOLTIP_URL.length)] ?? 404;
    if (answer instanceof Error) throw answer;
    const status = typeof answer === 'number' ? answer : 200;
    return { ok: status === 200, status, json: async () => answer, body: null };
  };
}

test('items Wowhead does not know are left out, and failures are counted', async () => {
  const calls = [];
  const fetch = fakeFetch({ 1: { name: 'One', quality: 2, icon: 'a' }, 3: 403, 4: new Error('reset') }, calls);
  const { items, failed } = await fetchWowheadItems([1, 2, 3, 4], { fetch, wait: async () => {} });
  assert.deepEqual([...items.keys()], [1]);
  assert.equal(items.get(1).quality, 'UNCOMMON');
  assert.deepEqual(failed.sort(), [3, 4]);
  // 403 is not tried again; a dropped connection is, three times in all.
  assert.equal(calls.filter((u) => u.endsWith('/3')).length, 1);
  assert.equal(calls.filter((u) => u.endsWith('/4')).length, 3);
});

test('when nothing answers, the rest is not asked for', async () => {
  const calls = [];
  const ids = Array.from({ length: 50 }, (_, i) => i + 1);
  const { items, failed } = await fetchWowheadItems(ids, { fetch: fakeFetch(Object.fromEntries(ids.map((id) => [id, 403])), calls), concurrency: 1 });
  assert.equal(items.size, 0);
  assert.equal(failed.length, 50);
  assert.equal(calls.length, 10);
});

test('when Wowhead stops answering midway, the rest is not asked for', async () => {
  const calls = [];
  const ids = Array.from({ length: 60 }, (_, i) => i + 1);
  // The first five answer (two of them with "not known"), then every request is refused.
  const answers = Object.fromEntries(ids.map((id) => [id, id <= 3 ? { name: `Item ${id}`, quality: 1, icon: 'a' } : id <= 5 ? 404 : 429]));
  const waits = [];
  const { items, failed } = await fetchWowheadItems(ids, { fetch: fakeFetch(answers, calls), concurrency: 1, pause: 150, wait: async (ms) => waits.push(ms) });
  assert.deepEqual([...items.keys()], [1, 2, 3]);
  assert.equal(failed.length, 55);
  // Ten refused items, each tried three times, after the five that answered.
  assert.equal(calls.length, 5 + 10 * 3);
  // A pause after each answer, also after "not known".
  assert.equal(waits.filter((ms) => ms === 150).length, 5);
});

const answer = (name) => ({ name, quality: 'RARE', icon: 'inv_x', lines: [[name, 'q:RARE']] });
const entry = (name, fetched) => ({ name: { en_US: name }, quality: 'RARE', classId: null, subclass: null, icon: 'inv_x', source: 'wowhead', fetched });
const emptyCatalog = (items = {}) => ({ iconBase: 'https://render.example/', classes: {}, items });

// A stand-in for Wowhead: knows the ids of `known`, cannot be reached for `down`.
function asker(known, { down = [] } = {}) {
  const asked = [];
  const ask = async (ids) => {
    asked.push(...ids);
    const items = new Map(ids.filter((id) => id in known && !down.includes(id)).map((id) => [id, answer(known[id])]));
    return { items, failed: ids.filter((id) => down.includes(id)) };
  };
  return { ask, asked };
}

test('Wowhead items fill in what the catalog lacks and replace nothing', async () => {
  const catalog = emptyCatalog({ 1: { name: { en_US: 'Kept' }, icon: 5 } });
  const tooltips = { 1: [['Kept']] };
  const { ask, asked } = asker({ 1: 'Other', 2: 'New' });
  const counts = await fillFromWowhead(catalog, tooltips, [1, 2, 3], { today: '2026-12-27', ask });
  assert.deepEqual(asked, [2, 3]);
  assert.deepEqual(counts, { lacking: 2, asked: 2, answered: 1, kept: 0, failed: 0, full: true });
  assert.equal(catalog.items[1].name.en_US, 'Kept');
  assert.deepEqual(catalog.items[2], entry('New', '2026-12-27'));
  assert.deepEqual(tooltips, { 1: [['Kept']], 2: [['New', 'q:RARE']] });
  assert.equal(catalog.extraIconBase, ICON_BASE);
  assert.deepEqual(catalog.wowhead, { refreshed: '2026-12-27', unknown: [3] });
});

test('on the days between, only items that are new are asked for', async () => {
  const previous = {
    items: { 2: entry('Old name', '2026-12-27'), 9: { name: { en_US: 'From Blizzard' }, icon: 5 } },
    tooltips: { 2: [['Old name', 'q:RARE']] },
    wowhead: { refreshed: '2026-12-27', unknown: [3] },
  };
  const catalog = emptyCatalog();
  const tooltips = {};
  const { ask, asked } = asker({ 2: 'New name', 3: 'Known by now', 4: 'Fourth' });
  const counts = await fillFromWowhead(catalog, tooltips, [2, 3, 4, 5], { previous, today: '2027-01-02', ask });
  assert.deepEqual(asked, [4, 5]);
  assert.deepEqual(counts, { lacking: 4, asked: 2, answered: 1, kept: 1, failed: 0, full: false });
  assert.deepEqual(catalog.items[2], entry('Old name', '2026-12-27'));
  assert.deepEqual(tooltips[2], [['Old name', 'q:RARE']]);
  assert.deepEqual(catalog.items[4], entry('Fourth', '2027-01-02'));
  assert.deepEqual(Object.keys(catalog.items), ['2', '4']);
  assert.deepEqual(catalog.wowhead, { refreshed: '2026-12-27', unknown: [3, 5] });
});

test('after a week all are asked for again: names follow, and what Wowhead dropped goes', async () => {
  const previous = {
    items: { 2: entry('Old name', '2026-12-27'), 6: entry('Dropped', '2026-12-27') },
    tooltips: { 2: [['Old name', 'q:RARE']], 6: [['Dropped', 'q:RARE']] },
    wowhead: { refreshed: '2026-12-27', unknown: [3] },
  };
  const catalog = emptyCatalog();
  const tooltips = {};
  const { ask, asked } = asker({ 2: 'New name', 3: 'Known by now' });
  const counts = await fillFromWowhead(catalog, tooltips, [2, 3, 6], { previous, today: '2027-01-03', ask });
  assert.deepEqual(asked, [2, 3, 6]);
  assert.equal(counts.full, true);
  assert.deepEqual(catalog.items[2], entry('New name', '2027-01-03'));
  assert.deepEqual(tooltips[2], [['New name', 'q:RARE']]);
  assert.equal(catalog.items[3].name.en_US, 'Known by now');
  assert.equal(6 in catalog.items, false);
  assert.deepEqual(catalog.wowhead, { refreshed: '2027-01-03', unknown: [6] });
});

test('when Wowhead cannot be reached, earlier answers are kept for a month and asked for again', async () => {
  const previous = {
    items: { 2: entry('Kept', '2026-12-27'), 7: entry('Too old', '2026-12-01') },
    tooltips: { 2: [['Kept', 'q:RARE']] },
    wowhead: { refreshed: '2026-12-27', unknown: [] },
  };
  const catalog = emptyCatalog();
  const { ask, asked } = asker({}, { down: [2, 7, 8] });
  const counts = await fillFromWowhead(catalog, {}, [2, 7, 8], { previous, today: '2027-01-04', ask });
  assert.deepEqual(asked, [2, 7, 8]);
  assert.deepEqual(counts, { lacking: 3, asked: 3, answered: 0, kept: 1, failed: 3, full: true });
  assert.deepEqual(Object.keys(catalog.items), ['2']);
  // Not a day on which all were asked, so the next run tries again.
  assert.deepEqual(catalog.wowhead, { refreshed: '2026-12-27', unknown: [] });
});

test('nothing is asked for when nothing is lacking or new', async () => {
  const { ask, asked } = asker({});
  const catalog = emptyCatalog({ 1: { name: { en_US: 'Kept' } } });
  const counts = await fillFromWowhead(catalog, {}, [1], { today: '2026-12-27', ask });
  assert.deepEqual(asked, []);
  assert.equal(counts.asked, 0);
  assert.equal('extraIconBase' in catalog, false);
});

// Tooltips of items that Blizzard's data has from Classic Era.
const classicTooltips = (...ids) => Object.fromEntries(ids.map((id) => [id, [[`Classic ${id}`]]]));

test('Forever tooltips replace those of Classic Era, and only those', async () => {
  const catalog = emptyCatalog({ 873: { name: { en_US: 'Staff of Jordan' }, quality: 'EPIC', icon: 5 } });
  const tooltips = { ...classicTooltips(873, 874, 875), 9000: [['Forever item']] };
  const { ask, asked } = asker({ 873: 'Staff of Jordan', 875: 'Other', 9000: 'Not asked for', 9001: 'No tooltip here' });
  const counts = await foreverTooltips(catalog, tooltips, [873, 874, 875, 9001], { today: '2026-12-30', ask });
  assert.deepEqual(asked, [873, 874, 875]);
  assert.deepEqual(counts, { classic: 3, asked: 3, answered: 2, kept: 0, failed: 0 });
  assert.deepEqual(tooltips, { 873: [['Staff of Jordan', 'q:RARE']], 874: [['Classic 874']], 875: [['Other', 'q:RARE']], 9000: [['Forever item']] });
  // The item itself stays Blizzard's.
  assert.deepEqual(catalog.items[873], { name: { en_US: 'Staff of Jordan' }, quality: 'EPIC', icon: 5 });
  assert.deepEqual(catalog.wowhead, { tooltips: { 873: '2026-12-30', 875: '2026-12-30' }, noTooltip: { 874: '2026-12-30' } });
});

test('a Forever tooltip is carried over and asked for again after one to two weeks, by id', async () => {
  // 873 % 7 is 5 and 875 % 7 is 0: due after 12 and after 7 days.
  const previous = { tooltips: { 873: [['Old 873']], 875: [['Old 875']] },
    wowhead: { refreshed: '2026-12-27', unknown: [5], tooltips: { 873: '2026-12-30', 875: '2026-12-30' }, noTooltip: { 874: '2026-12-30' } } };
  const run = async (today, known = { 873: 'New 873', 874: 'New 874', 875: 'New 875', 876: 'New 876' }) => {
    const catalog = emptyCatalog();
    const tooltips = classicTooltips(873, 874, 875, 876);
    const { ask, asked } = asker(known);
    const counts = await foreverTooltips(catalog, tooltips, [873, 874, 875, 876], { previous, today, ask });
    return { catalog, tooltips, asked, counts };
  };

  // The day after: only the item that is new.
  let r = await run('2026-12-31');
  assert.deepEqual(r.asked, [876]);
  assert.deepEqual(r.counts, { classic: 4, asked: 1, answered: 1, kept: 2, failed: 0 });
  assert.deepEqual(r.tooltips, { 873: [['Old 873']], 874: [['Classic 874']], 875: [['Old 875']], 876: [['New 876', 'q:RARE']] });
  assert.deepEqual(r.catalog.wowhead, { tooltips: { 873: '2026-12-30', 875: '2026-12-30', 876: '2026-12-31' }, noTooltip: { 874: '2026-12-30' } });

  // A week later 875 is due, and 874 (874 % 7 is 6) not yet.
  r = await run('2027-01-06', { 875: 'New 875', 876: 'New 876' });
  assert.deepEqual(r.asked, [875, 876]);
  assert.deepEqual(r.tooltips[875], [['New 875', 'q:RARE']]);
  assert.deepEqual(r.tooltips[873], [['Old 873']]);
  assert.equal(r.catalog.wowhead.tooltips[875], '2027-01-06');

  // After 13 days all are: 874 has an answer now, and 873 has none any more.
  r = await run('2027-01-12', { 874: 'New 874', 875: 'New 875', 876: 'New 876' });
  assert.deepEqual(r.asked, [873, 874, 875, 876]);
  assert.deepEqual(r.tooltips[873], [['Classic 873']]);
  assert.deepEqual(r.tooltips[874], [['New 874', 'q:RARE']]);
  assert.deepEqual(r.catalog.wowhead.noTooltip, { 873: '2027-01-12' });
});

test('when Wowhead cannot be reached, a Forever tooltip is kept for a month', async () => {
  const previous = { tooltips: { 875: [['Old 875']] }, wowhead: { tooltips: { 875: '2026-12-30' }, noTooltip: {} } };
  const run = async (today) => {
    const catalog = emptyCatalog();
    const tooltips = classicTooltips(875, 876);
    const { ask } = asker({ 875: 'New 875' }, { down: [875, 876] });
    const counts = await foreverTooltips(catalog, tooltips, [875, 876], { previous, today, ask });
    return { catalog, tooltips, counts };
  };
  let r = await run('2027-01-20');
  assert.deepEqual(r.counts, { classic: 2, asked: 2, answered: 0, kept: 1, failed: 2 });
  assert.deepEqual(r.tooltips, { 875: [['Old 875']], 876: [['Classic 876']] });
  // Still marked with the day it was fetched, so it is asked for again the next day.
  assert.deepEqual(r.catalog.wowhead, { tooltips: { 875: '2026-12-30' }, noTooltip: {} });

  r = await run('2027-01-29');
  assert.deepEqual(r.tooltips, { 875: [['Classic 875']], 876: [['Classic 876']] });
  assert.deepEqual(r.catalog.wowhead, { tooltips: {}, noTooltip: {} });
});

test('the two kinds of Wowhead answers keep their state apart', async () => {
  const previous = { items: { 2: entry('New', '2026-12-30') }, tooltips: { 2: [['New', 'q:RARE']], 875: [['Old 875']] },
    wowhead: { refreshed: '2026-12-30', unknown: [3], tooltips: { 875: '2026-12-30' }, noTooltip: { 874: '2026-12-30' } } };
  const catalog = emptyCatalog();
  const tooltips = classicTooltips(874, 875);
  const { ask, asked } = asker({});
  await fillFromWowhead(catalog, tooltips, [2, 3], { previous, today: '2026-12-31', ask });
  await foreverTooltips(catalog, tooltips, [874, 875], { previous, today: '2026-12-31', ask });
  assert.deepEqual(asked, []);
  assert.deepEqual(catalog.wowhead, { refreshed: '2026-12-30', unknown: [3], tooltips: { 875: '2026-12-30' }, noTooltip: { 874: '2026-12-30' } });
  assert.deepEqual(tooltips, { 2: [['New', 'q:RARE']], 874: [['Classic 874']], 875: [['Old 875']] });
});
