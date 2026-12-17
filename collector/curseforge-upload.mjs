// Uploads the addon or the day's data packs to CurseForge (lib/curseforge.mjs).
// The API token comes from the environment variable CURSEFORGE_TOKEN.
//
// The addon, from release.yml when a v* tag is pushed:
//
//   node collector/curseforge-upload.mjs addon --project 1876785 \
//     --file dist/Touchstone-v0.2.0.zip --version v0.2.0 --changelog-file out/changelog.md \
//     --optional touchstone-data-eu:1880374,touchstone-data-us:1880387
//
// The changelog is Markdown and comes from a file, since one that starts
// with a list ("- ...") cannot be given as an option's value. A version with
// a suffix is uploaded as a beta, or as an alpha if the suffix says so.
//
// The data packs, from publish.yml every day:
//
//   node collector/curseforge-upload.mjs packs --projects '{"eu":1880374,"us":1880387}' \
//     --date 2026-12-16 --dist dist --state out/curseforge.json --requires touchstone:1876785
//
// --projects maps a region to the CurseForge project of its data pack. The
// file of a region is <dist>/Touchstone_Data_<REGION>-<date>.zip; a region
// without one is skipped. --state names a JSON file that lists the regions
// uploaded for the date with their file ids: a region in it is not uploaded
// again, and each upload is added to it. publish.yml keeps the file in the
// day's GitHub release, so that a second run on the same day uploads only
// what the first one could not.
//
// A file is marked for the game versions of the Interface line of --toc
// (default addon/Touchstone/Touchstone.toc), which the data packs share.
// --requires and --optional name related projects as slug or slug:id,
// separated by commas. --dry-run prints what would be uploaded and uploads
// nothing; without a token it does not look the game versions up either.
import { existsSync, mkdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { parseArgs } from 'node:util';
import { fileURLToPath } from 'node:url';
import {
  API_BASE, FOREVER_VERSION_TYPE, fetchGameVersions, fileMetadata, relationsOf, releaseTypeOf, tocInterface,
  uploadFile, versionIds, versionNames,
} from './lib/curseforge.mjs';

const here = fileURLToPath(new URL('.', import.meta.url));

const { values: args, positionals } = parseArgs({
  allowPositionals: true,
  options: {
    project: { type: 'string' },
    file: { type: 'string' },
    version: { type: 'string' },
    'changelog-file': { type: 'string' },
    projects: { type: 'string' },
    date: { type: 'string' },
    dist: { type: 'string', default: 'dist' },
    state: { type: 'string' },
    requires: { type: 'string' },
    optional: { type: 'string' },
    toc: { type: 'string', default: join(here, '..', 'addon', 'Touchstone', 'Touchstone.toc') },
    'version-type': { type: 'string', default: String(FOREVER_VERSION_TYPE) },
    base: { type: 'string', default: process.env.CURSEFORGE_API ?? API_BASE },
    'dry-run': { type: 'boolean', default: false },
  },
});

const mode = positionals[0];
const dryRun = args['dry-run'];
const token = process.env.CURSEFORGE_TOKEN ?? '';

function need(name) {
  if (!args[name]) throw new Error(`${mode}: --${name} is required`);
  return args[name];
}

async function gameVersionIds() {
  const names = versionNames(tocInterface(readFileSync(args.toc, 'utf8')));
  if (dryRun && !token) {
    console.log(`Game versions: ${names.join(', ')} (ids not looked up: no token)`);
    return [0];
  }
  const versions = await fetchGameVersions({ token, base: args.base });
  const { ids, missing } = versionIds(versions, names, Number(args['version-type']));
  if (missing.length > 0) console.log(`CurseForge has no game version ${missing.join(', ')}`);
  if (ids.length === 0) throw new Error(`CurseForge has none of the game versions ${names.join(', ')}`);
  console.log(`Game versions: ${names.filter((n) => !missing.includes(n)).join(', ')} (ids ${ids.join(', ')})`);
  return ids;
}

async function upload(projectId, path, metadata) {
  const size = (statSync(path).size / 1e6).toFixed(1);
  if (dryRun) {
    console.log(`Would upload ${path} (${size} MB) to project ${projectId}:\n${JSON.stringify(metadata, null, 2)}`);
    return null;
  }
  const id = await uploadFile({ token, projectId, path, metadata, base: args.base });
  console.log(`Uploaded ${path} (${size} MB) to project ${projectId} as file ${id}`);
  return id;
}

async function addon() {
  const file = need('file');
  const version = need('version');
  const metadata = fileMetadata({
    changelog: readFileSync(need('changelog-file'), 'utf8'),
    changelogType: 'markdown',
    gameVersions: await gameVersionIds(),
    releaseType: releaseTypeOf(version),
    relations: [
      ...relationsOf(args.requires, 'requiredDependency'),
      ...relationsOf(args.optional, 'optionalDependency'),
    ],
  });
  await upload(need('project'), file, metadata);
}

async function packs() {
  const projects = JSON.parse(need('projects'));
  const date = need('date');
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) throw new Error(`Not a date: ${date}`);
  const relations = relationsOf(need('requires'), 'requiredDependency');

  // A state file of another day says nothing about this one.
  let state = { date, files: {} };
  if (args.state && existsSync(args.state)) {
    const saved = JSON.parse(readFileSync(args.state, 'utf8'));
    if (saved.date === date && saved.files) state = saved;
  }

  const todo = [];
  for (const [key, projectId] of Object.entries(projects)) {
    const region = key.toUpperCase();
    const path = join(args.dist, `Touchstone_Data_${region}-${date}.zip`);
    if (state.files[region] != null) {
      console.log(`${region}: already uploaded as file ${state.files[region]}`);
    } else if (!existsSync(path)) {
      console.log(`${region}: no data pack built`);
    } else {
      todo.push({ region, projectId, path });
    }
  }
  if (todo.length === 0) return;

  const gameVersions = await gameVersionIds();
  let failed = 0;
  for (const { region, projectId, path } of todo) {
    const metadata = fileMetadata({
      changelog: `Daily auction house prices of the ${region} region for the 29 days before ${date}.`,
      gameVersions,
      relations,
    });
    try {
      const id = await upload(projectId, path, metadata);
      if (id == null) continue;
      state.files[region] = id;
      if (args.state) {
        mkdirSync(dirname(args.state), { recursive: true });
        writeFileSync(args.state, `${JSON.stringify(state)}\n`);
      }
    } catch (err) {
      failed += 1;
      console.error(`${region}: ${err.message}`);
    }
  }
  if (failed > 0) throw new Error(`${failed} of ${todo.length} data packs were not uploaded`);
}

// The exit code is set, not thrown, so that open connections are closed
// before the process ends.
try {
  if (mode !== 'addon' && mode !== 'packs') throw new Error('Usage: curseforge-upload.mjs addon|packs [options]');
  if (!token && !dryRun) throw new Error('CURSEFORGE_TOKEN is not set');
  await (mode === 'addon' ? addon() : packs());
} catch (err) {
  console.error(err.message);
  process.exitCode = 1;
}
