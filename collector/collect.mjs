// Fetches every Forever auction house in a region and writes one gzipped
// full scan (format in lib/scan.mjs) to <out>/scan-<region>-<stamp>.json.gz.
//
// With --stored-label, the label of the newest stored scan's release asset
// (lib/versions.mjs), no file is written when the API still has the data of
// that scan: the API replaces its data once an hour and the runs are twice an
// hour. On GitHub Actions the outputs "file" and "label" are set only when a
// file was written.
import { appendFileSync, mkdirSync, writeFileSync } from 'node:fs';
import { basename, join } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { parseArgs } from 'node:util';
import { gzipSync } from 'node:zlib';
import { createClient, getToken, loadCredentials } from './lib/bnet.mjs';
import { discoverHouses, fetchHouseAuctions } from './lib/houses.mjs';
import { FORMAT, encodeHouse } from './lib/scan.mjs';
import { housesBehind, sameAsStored, scanLabel } from './lib/versions.mjs';

const { values: args } = parseArgs({
  options: {
    region: { type: 'string', default: 'eu' },
    out: { type: 'string', default: 'out' },
    'stored-label': { type: 'string', default: '' },
  },
});

// A run in the minute in which the API replaces the region's data gets the
// new data for some houses and the data of the hour before for the others.
// Those are fetched again, so that a scan holds one version of every house.
const REFETCH_ROUNDS = 3;
const REFETCH_WAIT = 45_000;

const api = createClient({ region: args.region, token: await getToken(loadCredentials()) });
const houses = await discoverHouses(api);
const scan = { format: FORMAT, ts: new Date().toISOString(), region: args.region, houses: {} };

async function fetchHouse(house) {
  const raw = await fetchHouseAuctions(api, house);
  scan.houses[house.id] = encodeHouse({ name: house.name, ...raw });
  // With two runs an hour, new data is at most about 30 minutes old.
  const age = Math.round((Date.now() - Date.parse(raw.lastModified)) / 60000);
  console.log(`${house.id} ${house.name}: ${raw.items.length} item auctions, ${raw.commodities.length} commodity auctions, data ${Number.isNaN(age) ? '?' : age} min old`);
}

let failures = 0;
for (const house of houses) {
  try {
    await fetchHouse(house);
  } catch (err) {
    failures++;
    console.error(`${house.id} ${house.name}: ${err.message}`);
  }
}

for (let round = 1; round <= REFETCH_ROUNDS; round++) {
  const behind = housesBehind(scan.houses);
  if (behind.length === 0) break;
  console.log(`${behind.length} of ${Object.keys(scan.houses).length} houses have the data of the hour before. Fetching them again in ${REFETCH_WAIT / 1000} s (${round} of ${REFETCH_ROUNDS}).`);
  await sleep(REFETCH_WAIT);
  for (const house of houses.filter((h) => behind.includes(String(h.id)))) {
    try {
      await fetchHouse(house);
    } catch (err) {
      console.error(`${house.id} ${house.name}: ${err.message}; its earlier data is kept`);
    }
  }
}

const auctionTotal = Object.values(scan.houses).reduce((sum, h) => sum + h.items.length + h.commodities.length, 0);
if (auctionTotal === 0) {
  console.error(`No auction data collected (${failures} of ${houses.length} houses failed).`);
  process.exit(1);
}
if (failures > 0) {
  // The scan is still uploaded; the warning shows on the run summary page.
  const message = `${failures} of ${houses.length} houses failed; the scan has no data for them.`;
  console.log(process.env.GITHUB_ACTIONS ? `::warning title=Partial scan (${args.region})::${message}` : message);
}

if (sameAsStored(scan, args['stored-label'])) {
  console.log(`Not stored: the API still has the data of ${args['stored-label']}.`);
  process.exit(0);
}

// 2026-11-27T06:17:23.456Z -> 20261127T0617Z
const stamp = `${scan.ts.replace(/[-:]/g, '').slice(0, 13)}Z`;
const file = join(args.out, `scan-${args.region}-${stamp}.json.gz`);
mkdirSync(args.out, { recursive: true });
const gz = gzipSync(JSON.stringify(scan), { level: 9 });
writeFileSync(file, gz);
console.log(`Wrote ${file}: ${houses.length - failures} houses, ${auctionTotal} auctions, ${(gz.length / 1e6).toFixed(1)} MB`);

if (process.env.GITHUB_OUTPUT) {
  appendFileSync(process.env.GITHUB_OUTPUT, `file=${file}\nlabel=${scanLabel(basename(file), scan) ?? ''}\n`);
}
