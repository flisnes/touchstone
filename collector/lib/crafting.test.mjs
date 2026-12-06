import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { gzipSync } from 'node:zlib';
import { craftingJson, linkRecipeItems, parseRecipe, readRecipes, recipeItemIds } from './crafting.mjs';

const TAILORING = 197;
const ENCHANTING = 333;

const recipe = (id, name, profession, crafted, reagents) => ({
  id, name, profession, category: null, crafted, quantity: [1, 1], reagents, description: null,
});
const recipeItem = (name, profession, level, extra = {}) => ({
  name,
  item_class: { id: 9 },
  requirements: { skill: { profession: { id: profession }, level } },
  ...extra,
});

test('parseRecipe keeps the crafted item, quantity and reagents', () => {
  assert.deepEqual(parseRecipe({
    id: 2359,
    name: 'Bolt of Linen Cloth',
    crafted_item: { id: 2996 },
    crafted_quantity: { value: 1 },
    reagents: [{ reagent: { id: 2589 }, quantity: 2 }],
  }, { profession: TAILORING, category: 'Reagents' }), {
    id: 2359,
    name: 'Bolt of Linen Cloth',
    profession: TAILORING,
    category: 'Reagents',
    crafted: 2996,
    quantity: [1, 1],
    reagents: [[2589, 2]],
    description: null,
  });
});

test('parseRecipe keeps the description of recipes without an item', () => {
  const r = parseRecipe({
    id: 7660,
    name: 'Enchant Shield - Stamina',
    description: 'Permanently enchant a shield to grant +7 Stamina.',
    crafted_quantity: { minimum: 1, maximum: 1 },
    reagents: [],
  }, { profession: ENCHANTING });
  assert.equal(r.crafted, null);
  assert.equal(r.description, 'Permanently enchant a shield to grant +7 Stamina.');
});

test('recipe items are linked by crafted item, then by name', () => {
  const bag = recipe(10, 'Green Woolen Bag', TAILORING, 4241, [[2997, 5]]);
  const bolt = recipe(11, 'Bolt of Linen Cloth', TAILORING, 2996, [[2589, 2]]);
  const enchant = recipe(12, 'Enchant Shield - Stamina', ENCHANTING, null, [[11176, 1]]);
  const previews = new Map([
    [4292, recipeItem('Pattern: Green Woolen Bag', TAILORING, 75, {
      recipe: { item: { item: { id: 4241 } }, reagents: [{ reagent: { id: 2997 }, quantity: 5 }] },
    })],
    [11202, recipeItem('Formula: Enchant Shield - Stamina', ENCHANTING, 210, {
      spells: [{ spell: { name: 'Enchant Shield - Stamina', id: 13817 } }],
    })],
    // Same crafted item, other profession: not linked.
    [9999, recipeItem('Plans: Green Woolen Bag', 164, 100, { recipe: { item: { item: { id: 4241 } }, reagents: [] } })],
    [2589, { name: 'Linen Cloth', item_class: { id: 7 } }],
  ]);
  linkRecipeItems([bag, bolt, enchant], previews);
  assert.deepEqual([bag.taughtBy, bag.skill], [[4292], 75]);
  assert.deepEqual([bolt.taughtBy, bolt.skill], [[], null]);
  assert.deepEqual([enchant.taughtBy, enchant.skill], [[11202], 210]);
});

test('reagents decide between recipes that craft the same item', () => {
  const a = recipe(1, 'Elixir', 171, 500, [[1, 1]]);
  const b = recipe(2, 'Elixir', 171, 500, [[2, 1]]);
  linkRecipeItems([a, b], new Map([
    [600, recipeItem('Recipe: Elixir', 171, 50, { recipe: { item: { item: { id: 500 } }, reagents: [{ reagent: { id: 2 }, quantity: 1 }] } })],
  ]));
  assert.deepEqual([a.taughtBy, b.taughtBy], [[], [600]]);
});

test('recipeItemIds collects crafted items, reagents and recipe items', () => {
  const r = { ...recipe(1, 'X', 1, 5, [[6, 2], [7, 1]]), taughtBy: [8] };
  assert.deepEqual([...recipeItemIds([r])].sort(), [5, 6, 7, 8]);
});

test('readRecipes reads the catalog file and crafting.json of the website alike', () => {
  const crafting = {
    professions: [{ id: TAILORING, name: 'Tailoring', icon: 136249 }, { id: ENCHANTING, name: 'Enchanting', icon: null }],
    recipes: linkRecipeItems([
      { ...recipe(2359, 'Bolt of Linen Cloth', TAILORING, 2996, [[2589, 2]]), quantity: [1, 3] },
      { ...recipe(7660, 'Enchant Shield - Stamina', ENCHANTING, null, [[11083, 1], [10940, 4]]), description: 'More Stamina.' },
    ], new Map([[11224, recipeItem('Formula: Enchant Shield - Stamina', ENCHANTING, 210)]])),
  };
  const expected = {
    professions: crafting.professions,
    recipes: [
      { id: 2359, name: 'Bolt of Linen Cloth', profession: TAILORING, crafted: 2996, quantity: [1, 3],
        reagents: [[2589, 2]], taughtBy: [], skill: null, description: null },
      { id: 7660, name: 'Enchant Shield - Stamina', profession: ENCHANTING, crafted: null, quantity: [1, 1],
        reagents: [[11083, 1], [10940, 4]], taughtBy: [11224], skill: 210, description: 'More Stamina.' },
    ],
  };
  const tmp = mkdtempSync(join(tmpdir(), 'crafting-'));
  try {
    writeFileSync(join(tmp, 'crafting.json'), JSON.stringify(craftingJson(crafting)));
    assert.deepEqual(readRecipes(join(tmp, 'crafting.json')), expected);

    writeFileSync(join(tmp, 'catalog.json.gz'), gzipSync(JSON.stringify({ region: 'eu', items: {}, crafting })));
    const fromCatalog = readRecipes(join(tmp, 'catalog.json.gz'));
    assert.deepEqual(fromCatalog.recipes.map(({ category, ...r }) => r), expected.recipes);
    assert.deepEqual(fromCatalog.professions, expected.professions);

    // A catalog written without recipes, and the website's item list.
    writeFileSync(join(tmp, 'items.json'), JSON.stringify([[2589, 'Linen Cloth']]));
    assert.equal(readRecipes(join(tmp, 'items.json')), null);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});
