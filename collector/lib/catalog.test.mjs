import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { gzipSync } from 'node:zlib';
import { buildCatalog, fetchPreviews, readItemNames, searchAll } from './catalog.mjs';

const item = (id, en, extra = {}) => ({
  id,
  name: { en_US: en, ko_KR: `${en} (ko)`, de_DE: `${en} (de)` },
  quality: { type: 'COMMON' },
  item_class: { id: 7, name: { en_US: 'Trade Goods' } },
  item_subclass: { id: 5, name: { en_US: 'Cloth' } },
  media: { id },
  ...extra,
});
const media = (id, file) => ({
  id,
  assets: [{ key: 'icon', file_data_id: file, value: `https://render.example/forever-eu/icons/56/${file}.jpg` }],
});

test('the first source wins and later sources fill missing ids', () => {
  const catalog = buildCatalog([
    { items: [item(2589, 'Linen Cloth')], media: [media(2589, 132889)] },
    { items: [item(2589, 'Old Linen'), item(647, 'Destiny', { quality: { type: 'EPIC' } })], media: [media(647, 135317)] },
  ]);
  assert.deepEqual(catalog.items[2589], {
    name: { en_US: 'Linen Cloth', ko_KR: 'Linen Cloth (ko)' },
    quality: 'COMMON',
    classId: 7,
    subclass: 'Cloth',
    icon: 132889,
  });
  assert.equal(catalog.items[647].name.en_US, 'Destiny');
  assert.equal(catalog.items[647].quality, 'EPIC');
  assert.equal(catalog.items[647].icon, 135317);
  assert.equal(catalog.iconBase, 'https://render.example/forever-eu/icons/56/');
  assert.deepEqual(catalog.classes, { 7: 'Trade Goods' });
});

test('an item without media has no icon', () => {
  const catalog = buildCatalog([{ items: [item(25, 'Worn Shortsword')], media: [] }]);
  assert.equal(catalog.items[25].icon, null);
  assert.equal(catalog.iconBase, null);
});

test('search pages by id range until a short page', async () => {
  const ids = Array.from({ length: 2500 }, (_, i) => i * 2 + 1);
  const queries = [];
  const api = {
    async get(path, kind) {
      queries.push([path, kind]);
      const [, from, to] = /id=\[(\d+),(\d+)\]/.exec(path).map(Number);
      const results = ids.filter((id) => id >= from && id <= to).slice(0, 1000).map((id) => ({ data: { id } }));
      return { body: { results } };
    },
  };
  const results = await searchAll(api, 'item', { kind: 'static-classic1x' });
  assert.deepEqual(results.map((r) => r.id), ids);
  assert.equal(queries.length, 3);
  assert.match(queries[1][0], /id=\[2000,/);
  assert.equal(queries[0][1], 'static-classic1x');
});

test('tooltips come from the first namespace that has the item, and the ones from a later one are told', async () => {
  const has = { static: [1, 2], 'static-classic1x': [2, 3] };
  const api = {
    async get(path, kind) {
      const id = Number(path.split('/').at(-1));
      return has[kind].includes(id) ? { body: { preview_item: { name: `${kind} ${id}` } } } : null;
    },
  };
  const fallback = new Set();
  const previews = await fetchPreviews(api, [1, 2, 3, 4], { fallback });
  assert.deepEqual(Object.fromEntries(previews), { 1: { name: 'static 1' }, 2: { name: 'static 2' }, 3: { name: 'static-classic1x 3' } });
  assert.deepEqual([...fallback], [3]);
  assert.equal((await fetchPreviews(api, [3])).size, 1);
});

test('item names are read from the catalog file and from the website\'s item list', () => {
  const tmp = mkdtempSync(join(tmpdir(), 'catalog-'));
  try {
    const catalog = buildCatalog([{
      items: [item(2589, 'Linen Cloth'), item(647, 'Destiny', { quality: { type: 'EPIC' } }), item(5, null, { name: {} })],
      media: [],
    }]);
    writeFileSync(join(tmp, 'catalog.json.gz'), gzipSync(JSON.stringify({ region: 'eu', ...catalog })));
    // [id, name, localName, quality, classId, subclass, icon], as build-site.mjs writes it.
    writeFileSync(join(tmp, 'items.json'), JSON.stringify([
      [647, 'Destiny', null, 'EPIC', 2, 'Sword', 135317],
      [2589, 'Linen Cloth', null, 'COMMON', 7, 'Cloth', 132889],
      [5, null, null, null, null, null, null],
    ]));
    const expected = [[647, { name: 'Destiny', quality: 4 }], [2589, { name: 'Linen Cloth', quality: 1 }]];
    for (const file of ['catalog.json.gz', 'items.json']) {
      assert.deepEqual([...readItemNames(join(tmp, file))].sort((a, b) => a[0] - b[0]), expected, file);
    }
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});
