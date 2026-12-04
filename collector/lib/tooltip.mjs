// In-game style tooltip lines from the preview_item of the item endpoint
// (/data/wow/item/{id}), in the order the game shows them.
//
// Each line is an array:
//   [text]                   white
//   [text, style]            style: "g" green, "y" gold, "d" grey,
//                            "q:<QUALITY>" item name, "#rrggbb" other colour
//   [text, style, right]     with a right-aligned second column
//   [copper, "$"]            sell price
//   []                       spacing
//
// A recipe item shows its crafted item and the reagents below its own lines,
// as in the game. The crafted item's sell price is left out.

const COLORS = { ffffff: '', '00ff00': 'g', ffd100: 'y', '808080': 'd', '9d9d9d': 'd' };
const REQUIREMENTS = ['playable_classes', 'playable_races', 'level', 'skill', 'ability', 'reputation'];

export function tooltipLines(preview, { sellPrice = true } = {}) {
  const lines = [];
  const add = (text, style = '', right = null) => {
    if (text == null || text === '') return;
    if (right) lines.push([text, style, right]);
    else lines.push(style ? [text, style] : [text]);
  };

  add(preview.name, `q:${preview.quality?.type ?? 'COMMON'}`);
  add(preview.binding?.name);
  add(preview.unique_equipped);

  const slot = preview.inventory_type && preview.inventory_type.type !== 'NON_EQUIP' ? preview.inventory_type.name : null;
  const subclass = preview.is_subclass_hidden ? null : preview.item_subclass?.name ?? null;
  if (preview.container_slots) add(preview.container_slots.display_string);
  else if (slot) add(slot, '', subclass);
  else add(subclass);

  const weapon = preview.weapon;
  if (weapon?.damage) add(weapon.damage.display_string, '', weapon.attack_speed?.display_string);
  add(weapon?.dps?.display_string);
  add(preview.armor?.display?.display_string, colorOf(preview.armor?.display?.color));
  add(preview.shield_block?.display?.display_string, colorOf(preview.shield_block?.display?.color));
  for (const stat of preview.stats ?? []) add(stat.display?.display_string, colorOf(stat.display?.color));
  add(preview.durability?.display_string);
  for (const key of REQUIREMENTS) add(preview.requirements?.[key]?.display_string);

  for (const spell of preview.spells ?? []) add(spell.description, 'g');
  // Patterns and plans carry their "Teaches you how to ..." text as the
  // description instead of a spell. The game shows it as a Use: line.
  const teaches = preview.recipe && !preview.spells?.length && preview.description;
  if (teaches) add(`Use: ${preview.description}`, 'g');

  const set = preview.set;
  if (set) {
    lines.push([]);
    add(set.display_string, 'y');
    for (const { item } of set.items ?? []) add(`  ${item.name}`, 'd');
    lines.push([]);
    for (const effect of set.effects ?? []) add(effect.display_string, 'd');
  }
  if (preview.description && !teaches) add(`"${preview.description}"`, 'y');

  if (preview.recipe) {
    if (preview.recipe.item) {
      lines.push([]);
      lines.push(...tooltipLines(preview.recipe.item, { sellPrice: false }));
    }
    if (preview.recipe.reagents_display_string) {
      lines.push([]);
      add(`Requires ${preview.recipe.reagents_display_string}`);
    }
  }

  if (sellPrice && preview.sell_price?.value > 0) lines.push([preview.sell_price.value, '$']);
  return lines;
}

function colorOf(color) {
  if (!color) return '';
  const hex = [color.r, color.g, color.b].map((v) => Math.round(v).toString(16).padStart(2, '0')).join('');
  return COLORS[hex] ?? `#${hex}`;
}
