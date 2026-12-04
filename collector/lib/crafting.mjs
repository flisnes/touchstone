// Recipes of every profession, and the recipe items (patterns, plans,
// formulas, schematics) that teach them.
//
// A recipe is what a character learns and uses to craft: the entry in the
// profession window. Its API id is not a spell id. A recipe item teaches one
// recipe, but the API does not link the two, so they are matched by
// profession and crafted item, then by name ("Formula: Enchant Shield -
// Stamina" teaches "Enchant Shield - Stamina"). A recipe that no item
// teaches is learned from a trainer, or for a few recipes, from a quest.
import { mapLimit } from './bnet.mjs';

const RECIPE_CLASS = 9;
// The Forever namespace also lists Season of Discovery recipes, in a category
// of their own. Their items are not in Forever's auction houses: on
// 2026-12-04, 1 of 287 led to an item listed in the EU Horde houses.
const EXCLUDED_CATEGORIES = /^season of discovery$/i;

export async function fetchRecipes(api, { concurrency = 8 } = {}) {
  const { body: index } = await api.get('/data/wow/profession/index', 'static');
  const professions = [];
  const refs = new Map();
  for (const { id } of index.professions ?? []) {
    const { body: profession } = await api.get(`/data/wow/profession/${id}`, 'static');
    // "Test Profession [DNT]": DNT marks internal entries ("do not translate").
    if (/\[DNT\]/.test(profession.name)) continue;
    const media = await api.get(`/data/wow/media/profession/${id}`, 'static', { allow404: true });
    const icon = media?.body.assets?.find((a) => a.key === 'icon')?.file_data_id ?? null;
    professions.push({ id, name: profession.name, icon });
    for (const tier of profession.skill_tiers ?? []) {
      const { body } = await api.get(`/data/wow/profession/${id}/skill-tier/${tier.id}`, 'static');
      for (const category of body.categories ?? []) {
        if (EXCLUDED_CATEGORIES.test(category.name ?? '')) continue;
        for (const recipe of category.recipes ?? []) {
          if (!refs.has(recipe.id)) refs.set(recipe.id, { profession: id, category: category.name });
        }
      }
    }
  }
  const recipes = await mapLimit([...refs], concurrency, async ([id, ref]) => {
    const res = await api.get(`/data/wow/recipe/${id}`, 'static', { allow404: true });
    return res ? parseRecipe(res.body, ref) : null;
  });
  return { professions, recipes: recipes.filter(Boolean) };
}

export function parseRecipe(body, { profession, category }) {
  const crafted = body.crafted_item ?? body.alliance_crafted_item ?? body.horde_crafted_item ?? null;
  const quantity = body.crafted_quantity ?? {};
  const min = quantity.value ?? quantity.minimum ?? 1;
  const max = quantity.value ?? quantity.maximum ?? min;
  return {
    id: body.id,
    name: body.name,
    profession,
    category: category ?? null,
    crafted: crafted?.id ?? null,
    quantity: [min, max],
    reagents: (body.reagents ?? []).map((r) => [r.reagent.id, r.quantity]),
    // Recipes without an item (enchantments) are described by their effect.
    description: crafted ? null : body.description ?? null,
  };
}

// Sets taughtBy (recipe item ids) and skill (the skill level the recipe item
// requires, or null) on each recipe. previews maps item ids to preview_item.
export function linkRecipeItems(recipes, previews) {
  const byCrafted = new Map();
  const byName = new Map();
  for (const recipe of recipes) {
    recipe.taughtBy = [];
    recipe.skill = null;
    if (recipe.crafted != null) push(byCrafted, `${recipe.profession}:${recipe.crafted}`, recipe);
    push(byName, `${recipe.profession}:${normalize(recipe.name)}`, recipe);
  }
  for (const [itemId, preview] of [...previews].sort((a, b) => a[0] - b[0])) {
    if (preview.item_class?.id !== RECIPE_CLASS) continue;
    const skill = preview.requirements?.skill;
    const profession = skill?.profession?.id;
    if (profession == null) continue;

    let matches = [];
    const crafted = preview.recipe?.item?.item?.id;
    if (crafted != null) {
      matches = byCrafted.get(`${profession}:${crafted}`) ?? [];
      if (matches.length > 1) {
        const want = reagentKey(preview.recipe.reagents.map((r) => [r.reagent.id, r.quantity]));
        const exact = matches.filter((r) => reagentKey(r.reagents) === want);
        if (exact.length > 0) matches = exact;
      }
    }
    if (matches.length === 0) {
      const names = [...(preview.spells ?? []).map((s) => s.spell?.name), preview.name?.replace(/^[^:]*:\s*/, '')];
      for (const name of names) {
        matches = name ? byName.get(`${profession}:${normalize(name)}`) ?? [] : [];
        if (matches.length > 0) break;
      }
    }
    for (const recipe of matches) {
      recipe.taughtBy.push(itemId);
      recipe.skill ??= skill.level ?? null;
    }
  }
  return recipes;
}

// Item ids a recipe refers to: crafted item, reagents and recipe items.
export function recipeItemIds(recipes) {
  const ids = new Set();
  for (const recipe of recipes) {
    if (recipe.crafted != null) ids.add(recipe.crafted);
    for (const [id] of recipe.reagents) ids.add(id);
    for (const id of recipe.taughtBy ?? []) ids.add(id);
  }
  return ids;
}

function push(map, key, value) {
  if (!map.has(key)) map.set(key, []);
  map.get(key).push(value);
}

function normalize(name) {
  return name.toLowerCase().replace(/\s+/g, ' ').trim();
}

function reagentKey(reagents) {
  return reagents.map(([id, qty]) => `${id}x${qty}`).sort().join(',');
}
