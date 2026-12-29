// Writes the item catalog (lib/catalog.mjs), the recipes of every profession
// (lib/crafting.mjs) and tooltip lines (lib/tooltip.mjs) to a gzipped JSON
// file for build-site.mjs. The file is a build input only: it is not
// committed or published as is.
//
// Tooltips are fetched for items listed in any region within the window
// (--data), the items recipes refer to, and every recipe item, which is
// needed to tell which recipes a trainer teaches.
//
// Blizzard's API lacks the items of the newest patches. Those among the
// items above get their name, quality, icon and tooltip from Wowhead
// (lib/wowhead.mjs); without an answer from there they stay without a name.
// With --previous, the file an earlier run wrote, Wowhead is asked only for
// the items that are new since then, and for all of them once a week.
//
// Most original items are in the API only as they are in Classic Era. Their
// tooltips are replaced by Wowhead's, which are those of Forever; with
// --previous an item is asked for once and again every week or two.
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { parseArgs } from 'node:util';
import { gunzipSync, gzipSync } from 'node:zlib';
import { createClient, getToken, loadCredentials } from './lib/bnet.mjs';
import { fetchCatalog, fetchPreviews } from './lib/catalog.mjs';
import { fetchRecipes, linkRecipeItems, recipeItemIds } from './lib/crafting.mjs';
import { windowDays } from './lib/retention.mjs';
import { tooltipLines } from './lib/tooltip.mjs';
import { listedItemIds } from './lib/window.mjs';
import { fillFromWowhead, foreverTooltips } from './lib/wowhead.mjs';

const RECIPE_CLASS = 9;

const { values: args } = parseArgs({
  options: {
    region: { type: 'string', default: 'eu' },
    data: { type: 'string', default: 'data' },
    out: { type: 'string', default: 'out/catalog.json.gz' },
    previous: { type: 'string' },
  },
});

const api = createClient({ region: args.region, token: await getToken(loadCredentials()) });
const catalog = await fetchCatalog(api);
const count = Object.keys(catalog.items).length;
const withIcon = Object.values(catalog.items).filter((i) => i.icon != null).length;
if (count === 0) throw new Error('Item search returned no items');
console.log(`Catalog: ${count} items, ${withIcon} with icons, ${Object.keys(catalog.classes).length} classes`);

const crafting = await fetchRecipes(api);
console.log(`Recipes: ${crafting.recipes.length} in ${crafting.professions.length} professions`);

const ids = new Set(recipeItemIds(crafting.recipes));
const dailyRoot = join(args.data, 'daily');
const dates = windowDays();
for (const region of existsSync(dailyRoot) ? readdirSync(dailyRoot) : []) {
  for (const id of listedItemIds(join(dailyRoot, region), dates)) ids.add(id);
}
for (const [id, item] of Object.entries(catalog.items)) {
  if (item.classId === RECIPE_CLASS) ids.add(Number(id));
}
const started = Date.now();
const classic = new Set();
const previews = await fetchPreviews(api, ids, {
  fallback: classic,
  onProgress: (n) => console.log(`  ${n} of ${ids.size} after ${Math.round((Date.now() - started) / 1000)} s`),
});
console.log(`Tooltips: ${previews.size} of ${ids.size} items in ${Math.round((Date.now() - started) / 1000)} s`);

linkRecipeItems(crafting.recipes, previews);
const taught = crafting.recipes.filter((r) => r.taughtBy.length > 0).length;
console.log(`Recipe items: ${taught} recipes are taught by an item, ${crafting.recipes.length - taught} by a trainer or quest`);

const tooltips = {};
for (const [id, preview] of previews) tooltips[id] = tooltipLines(preview);

const previous = readPrevious(args.previous);
const today = new Date().toISOString().slice(0, 10);
const lacking = [...ids].filter((id) => !(id in catalog.items));
const wowhead = await fillFromWowhead(catalog, tooltips, lacking, { previous, today });
console.log(`Wowhead: ${wowhead.lacking} items that Blizzard's API lacks, ${wowhead.asked} asked for${wowhead.full ? ' (all, as every week)' : ''}, `
  + `${wowhead.answered} answered, ${wowhead.kept} kept from the run before`);
if (wowhead.failed > 0) console.log(`::warning title=Wowhead::${wowhead.failed} of ${wowhead.asked} items could not be asked for.`);

const forever = await foreverTooltips(catalog, tooltips, [...classic], { previous, today });
console.log(`Forever tooltips: ${forever.classic} items that Blizzard's API has from Classic Era, ${forever.asked} asked for at Wowhead, `
  + `${forever.answered} answered, ${forever.kept} kept from the run before`);
if (forever.failed > 0) console.log(`::warning title=Wowhead::${forever.failed} of ${forever.asked} tooltips could not be asked for.`);

mkdirSync(dirname(args.out), { recursive: true });
writeFileSync(args.out, gzipSync(JSON.stringify({ region: args.region, ...catalog, tooltips, crafting })));
console.log(`Wrote ${args.out}`);

// The file of an earlier run, or null: it only saves requests.
function readPrevious(path) {
  if (!path || !existsSync(path)) return null;
  try {
    return JSON.parse(gunzipSync(readFileSync(path)));
  } catch (err) {
    console.log(`The earlier catalog ${path} cannot be read (${err.message}): asking Wowhead for every item`);
    return null;
  }
}
