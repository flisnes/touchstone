import assert from 'node:assert/strict';
import { test } from 'node:test';
import { tooltipLines } from './tooltip.mjs';

const white = { r: 255, g: 255, b: 255, a: 1 };
const green = { r: 0, g: 255, b: 0, a: 1 };
const sell = (value) => ({ value });

test('weapon lines follow the in-game order', () => {
  const lines = tooltipLines({
    name: 'Arcanite Reaper',
    quality: { type: 'RARE' },
    binding: { name: 'Binds when equipped' },
    inventory_type: { type: 'TWOHWEAPON', name: 'Two-Hand' },
    item_subclass: { name: 'Axe' },
    weapon: {
      damage: { display_string: '153 - 256 Damage' },
      attack_speed: { display_string: 'Speed 3.80' },
      dps: { display_string: '(53.8 damage per second)' },
    },
    stats: [
      { display: { display_string: '+13 Stamina', color: white } },
      { display: { display_string: '+62 Attack Power', color: green } },
    ],
    durability: { display_string: 'Durability 100 / 100' },
    requirements: { level: { display_string: 'Requires Level 58' } },
    sell_price: sell(73036),
  });
  assert.deepEqual(lines, [
    ['Arcanite Reaper', 'q:RARE'],
    ['Binds when equipped'],
    ['Two-Hand', '', 'Axe'],
    ['153 - 256 Damage', '', 'Speed 3.80'],
    ['(53.8 damage per second)'],
    ['+13 Stamina'],
    ['+62 Attack Power', 'g'],
    ['Durability 100 / 100'],
    ['Requires Level 58'],
    [73036, '$'],
  ]);
});

test('hidden subclasses, spells and descriptions', () => {
  const lines = tooltipLines({
    name: 'Gnomish Death Ray',
    quality: { type: 'COMMON' },
    inventory_type: { type: 'TRINKET', name: 'Trinket' },
    item_subclass: { name: 'Miscellaneous' },
    is_subclass_hidden: true,
    unique_equipped: 'Unique-Equipped',
    spells: [{ description: 'Use: Deals damage.' }],
    description: 'Death or Serious Injury may result.',
  });
  assert.deepEqual(lines, [
    ['Gnomish Death Ray', 'q:COMMON'],
    ['Unique-Equipped'],
    ['Trinket'],
    ['Use: Deals damage.', 'g'],
    ['"Death or Serious Injury may result."', 'y'],
  ]);
});

test('a recipe item shows its crafted item and reagents', () => {
  const lines = tooltipLines({
    name: 'Pattern: Green Woolen Bag',
    quality: { type: 'UNCOMMON' },
    inventory_type: { type: 'NON_EQUIP', name: 'Non-equippable' },
    item_subclass: { name: 'Tailoring' },
    is_subclass_hidden: true,
    requirements: { skill: { display_string: 'Requires Tailoring (75)' } },
    description: 'Teaches you how to sew a Green Woolen Bag.',
    recipe: {
      item: {
        name: 'Green Woolen Bag',
        quality: { type: 'COMMON' },
        inventory_type: { type: 'BAG', name: 'Bag' },
        item_subclass: { name: 'Bag' },
        container_slots: { display_string: '10 Slot Bag' },
        sell_price: sell(450),
      },
      reagents_display_string: 'Bolt of Woolen Cloth (5), Green Dye',
    },
    sell_price: sell(200),
  });
  assert.deepEqual(lines, [
    ['Pattern: Green Woolen Bag', 'q:UNCOMMON'],
    ['Requires Tailoring (75)'],
    ['Use: Teaches you how to sew a Green Woolen Bag.', 'g'],
    [],
    ['Green Woolen Bag', 'q:COMMON'],
    ['10 Slot Bag'],
    [],
    ['Requires Bolt of Woolen Cloth (5), Green Dye'],
    [200, '$'],
  ]);
});

test('set bonuses and unusual colours', () => {
  const lines = tooltipLines({
    name: 'Halo',
    quality: { type: 'EPIC' },
    armor: { display: { display_string: '94 Armor', color: { r: 255, g: 32, b: 32 } } },
    set: {
      display_string: 'Vestments (0/8)',
      items: [{ item: { name: 'Belt' } }],
      effects: [{ display_string: '(3) Set: Regen.' }],
    },
  });
  assert.deepEqual(lines, [
    ['Halo', 'q:EPIC'],
    ['94 Armor', '#ff2020'],
    [],
    ['Vestments (0/8)', 'y'],
    ['  Belt', 'd'],
    [],
    ['(3) Set: Regen.', 'd'],
  ]);
});
