// The CurseForge upload against a local stand-in for CurseForge's server:
// what the request holds, which data packs a run uploads, and what it does
// when CurseForge refuses a file.
import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, before, beforeEach, test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import {
  FOREVER_VERSION_TYPE, fetchGameVersions, fileMetadata, relationsOf, releaseTypeOf, tocInterface, uploadFile,
  versionIds, versionNames,
} from './curseforge.mjs';

const here = fileURLToPath(new URL('.', import.meta.url));
const script = join(here, '..', 'curseforge-upload.mjs');
const run = promisify(execFile);

const TOKEN = 'test-token';
const REFUSED_PROJECT = '500';
const VERSIONS = [
  { id: 101, gameVersionTypeID: 517, name: '12.0.1', slug: '12-0-1' },
  { id: 201, gameVersionTypeID: FOREVER_VERSION_TYPE, name: '1.60.1', slug: '1-60-1' },
  { id: 202, gameVersionTypeID: FOREVER_VERSION_TYPE, name: '1.60.2', slug: '1-60-2' },
];

let server;
let base;
let uploads;
let requests;
let dir;

before(async () => {
  server = createServer(async (req, res) => {
    requests += 1;
    const chunks = [];
    for await (const chunk of req) chunks.push(chunk);
    const reply = (status, body) => {
      res.writeHead(status, { 'content-type': 'application/json' });
      res.end(JSON.stringify(body));
    };
    if (req.headers['x-api-token'] !== TOKEN) return reply(403, { errorMessage: 'Invalid token' });
    if (req.method === 'GET' && req.url === '/api/game/versions') return reply(200, VERSIONS);
    const projectId = /^\/api\/projects\/(\d+)\/upload-file$/.exec(req.url)?.[1];
    if (req.method !== 'POST' || !projectId) return reply(404, { errorMessage: 'Not found' });
    if (projectId === REFUSED_PROJECT) return reply(500, { errorMessage: 'Something broke' });
    const form = await new Response(Buffer.concat(chunks), { headers: { 'content-type': req.headers['content-type'] } }).formData();
    const file = form.get('file');
    uploads.push({
      projectId,
      metadata: JSON.parse(form.get('metadata')),
      name: file.name,
      content: Buffer.from(await file.arrayBuffer()).toString(),
    });
    return reply(200, { id: 9000 + uploads.length });
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  base = `http://127.0.0.1:${server.address().port}`;
  dir = mkdtempSync(join(tmpdir(), 'curseforge-'));
});

after(() => {
  server.close();
  rmSync(dir, { recursive: true, force: true });
});

beforeEach(() => {
  uploads = [];
  requests = 0;
});

// Runs the script; resolves with its output and exit code.
async function cli(args, { token = TOKEN } = {}) {
  const env = { ...process.env, CURSEFORGE_API: base, CURSEFORGE_TOKEN: token };
  try {
    const { stdout, stderr } = await run(process.execPath, [script, ...args], { env });
    return { code: 0, out: stdout + stderr };
  } catch (err) {
    return { code: err.code, out: err.stdout + err.stderr };
  }
}

// A dist folder with a stand-in pack for each region, and a state file path.
function packFolder(name, regions, date = '2026-12-16') {
  const dist = join(dir, name);
  mkdirSync(dist);
  for (const region of regions) writeFileSync(join(dist, `Touchstone_Data_${region}-${date}.zip`), `pack ${region}`);
  return { dist, state: join(dist, 'curseforge.json') };
}

test('an interface number gives the game version', () => {
  assert.deepEqual(versionNames('16001'), ['1.60.1']);
  assert.deepEqual(versionNames('16001, 16002'), ['1.60.1', '1.60.2']);
  assert.deepEqual(versionNames('120001'), ['12.0.1']);
  assert.throws(() => versionNames('1.60.1'), /Not an interface number/);
  assert.equal(tocInterface('## Title: X\r\n## Interface: 16001, 16002\r\n'), '16001, 16002');
  assert.throws(() => tocInterface('## Title: X\n'), /no Interface line/);
});

test('the addon\'s own TOC names game versions', () => {
  const toc = readFileSync(join(here, '..', '..', 'addon', 'Touchstone', 'Touchstone.toc'), 'utf8');
  const names = versionNames(tocInterface(toc));
  assert.ok(names.length > 0);
  for (const name of names) assert.match(name, /^1\.\d+\.\d+$/);
});

test('game version ids are those of the Forever client', () => {
  const twice = [...VERSIONS, { id: 301, gameVersionTypeID: 67408, name: '1.60.1', slug: '1-60-1' }];
  assert.deepEqual(versionIds(twice, ['1.60.1', '1.60.2']), { ids: [201, 202], missing: [] });
  // A patch CurseForge does not list yet is left out.
  assert.deepEqual(versionIds(VERSIONS, ['1.60.1', '1.60.3']), { ids: [201], missing: ['1.60.3'] });
  // A wrong type does not matter while the name is unique.
  assert.deepEqual(versionIds(VERSIONS, ['1.60.1'], 1), { ids: [201], missing: [] });
  assert.throws(() => versionIds(twice, ['1.60.1'], 1), /not unique: id 201 of type 88568, id 301 of type 67408/);
});

test('release type, relations and metadata', () => {
  assert.equal(releaseTypeOf('v0.2.0'), 'release');
  assert.equal(releaseTypeOf('v0.2.0-beta1'), 'beta');
  assert.equal(releaseTypeOf('v0.2.0-rc1'), 'beta');
  assert.equal(releaseTypeOf('v0.2.0-alpha'), 'alpha');

  assert.deepEqual(relationsOf('touchstone:1876785, other', 'requiredDependency'), [
    { slug: 'touchstone', projectID: '1876785', type: 'requiredDependency' },
    { slug: 'other', type: 'requiredDependency' },
  ]);
  assert.deepEqual(relationsOf(undefined, 'optionalDependency'), []);
  assert.throws(() => relationsOf('Touchstone Data', 'optionalDependency'), /Not a project slug/);
  assert.throws(() => relationsOf('touchstone', 'required'), /Unknown relation type/);

  assert.deepEqual(fileMetadata({ changelog: ' First file.\n', gameVersions: [201] }),
    { changelog: 'First file.', changelogType: 'text', gameVersions: [201], releaseType: 'release' });
  assert.throws(() => fileMetadata({ changelog: ' ', gameVersions: [201] }), /needs a changelog/);
  assert.throws(() => fileMetadata({ changelog: 'x', gameVersions: [] }), /needs at least one game version/);
});

test('an upload sends the token, the metadata and the file', async () => {
  const path = join(dir, 'Some-File.zip');
  writeFileSync(path, 'zip bytes');
  const metadata = fileMetadata({
    changelog: 'x', gameVersions: [201], relations: relationsOf('touchstone:1876785', 'requiredDependency'),
  });
  assert.deepEqual(await fetchGameVersions({ token: TOKEN, base }), VERSIONS);
  assert.equal(await uploadFile({ token: TOKEN, projectId: 1880374, path, metadata, base }), 9001);
  assert.deepEqual(uploads, [{ projectId: '1880374', metadata, name: 'Some-File.zip', content: 'zip bytes' }]);

  await assert.rejects(uploadFile({ token: 'wrong', projectId: 1880374, path, metadata, base }),
    (err) => /HTTP 403 .*Invalid token/.test(err.message) && !err.message.includes('wrong'));
  await assert.rejects(fetchGameVersions({ token: 'wrong', base }), /HTTP 403/);
  await assert.rejects(uploadFile({ token: TOKEN, projectId: REFUSED_PROJECT, path, metadata, base }),
    /refused Some-File.zip for project 500: HTTP 500/);
  assert.equal(uploads.length, 1);
});

test('the data packs are uploaded once a day each', async () => {
  const { dist, state } = packFolder('once', ['EU', 'US']);
  const args = ['packs', '--projects', '{"eu":1880374,"us":1880387,"kr":1}', '--date', '2026-12-16',
    '--dist', dist, '--state', state, '--requires', 'touchstone:1876785'];

  const first = await cli(args);
  assert.equal(first.code, 0, first.out);
  assert.match(first.out, /KR: no data pack built/);
  assert.deepEqual(uploads.map((u) => [u.projectId, u.name, u.content]), [
    ['1880374', 'Touchstone_Data_EU-2026-12-16.zip', 'pack EU'],
    ['1880387', 'Touchstone_Data_US-2026-12-16.zip', 'pack US'],
  ]);
  const toc = readFileSync(join(here, '..', '..', 'addon', 'Touchstone', 'Touchstone.toc'), 'utf8');
  const expected = versionIds(VERSIONS, versionNames(tocInterface(toc)));
  assert.deepEqual(uploads[0].metadata, {
    changelog: 'Daily auction house prices of the EU region for the 29 days before 2026-12-16.',
    changelogType: 'text',
    gameVersions: expected.ids,
    releaseType: 'release',
    relations: { projects: [{ slug: 'touchstone', projectID: '1876785', type: 'requiredDependency' }] },
  });
  assert.deepEqual(JSON.parse(readFileSync(state, 'utf8')), { date: '2026-12-16', files: { EU: 9001, US: 9002 } });

  // The later run of the same day finds both in the state file.
  uploads = [];
  requests = 0;
  const second = await cli(args);
  assert.equal(second.code, 0, second.out);
  assert.match(second.out, /EU: already uploaded as file 9001/);
  assert.equal(requests, 0);
});

test('a refused data pack fails the run and is tried again by the next', async () => {
  const { dist, state } = packFolder('refused', ['EU', 'US']);
  const args = (eu) => ['packs', '--projects', `{"eu":${eu},"us":1880387}`, '--date', '2026-12-16',
    '--dist', dist, '--state', state, '--requires', 'touchstone'];

  const first = await cli(args(REFUSED_PROJECT));
  assert.equal(first.code, 1);
  assert.match(first.out, /EU: CurseForge refused .* HTTP 500/);
  assert.match(first.out, /1 of 2 data packs were not uploaded/);
  assert.deepEqual(JSON.parse(readFileSync(state, 'utf8')).files, { US: 9001 });

  const second = await cli(args(1880374));
  assert.equal(second.code, 0, second.out);
  assert.deepEqual(uploads.map((u) => u.projectId), ['1880387', '1880374']);
  assert.deepEqual(JSON.parse(readFileSync(state, 'utf8')).files, { US: 9001, EU: 9002 });
});

test('the state file of another day does not count', async () => {
  const { dist, state } = packFolder('stale', ['EU']);
  writeFileSync(state, JSON.stringify({ date: '2026-12-15', files: { EU: 1 } }));
  const result = await cli(['packs', '--projects', '{"eu":1880374}', '--date', '2026-12-16',
    '--dist', dist, '--state', state, '--requires', 'touchstone']);
  assert.equal(result.code, 0, result.out);
  assert.deepEqual(JSON.parse(readFileSync(state, 'utf8')), { date: '2026-12-16', files: { EU: 9001 } });
});

test('the addon is uploaded with the tag as its version', async () => {
  const file = join(dir, 'Touchstone-v0.2.0-beta1.zip');
  writeFileSync(file, 'addon');
  const changelog = join(dir, 'changelog.md');
  writeFileSync(changelog, '- One change\n- Another\n');
  const result = await cli(['addon', '--project', '1876785', '--file', file, '--version', 'v0.2.0-beta1',
    '--changelog-file', changelog, '--optional', 'touchstone-data-eu:1880374,touchstone-data-us:1880387']);
  assert.equal(result.code, 0, result.out);
  assert.equal(uploads.length, 1);
  assert.equal(uploads[0].projectId, '1876785');
  assert.equal(uploads[0].metadata.changelog, '- One change\n- Another');
  assert.equal(uploads[0].metadata.changelogType, 'markdown');
  assert.equal(uploads[0].metadata.releaseType, 'beta');
  assert.deepEqual(uploads[0].metadata.relations.projects, [
    { slug: 'touchstone-data-eu', projectID: '1880374', type: 'optionalDependency' },
    { slug: 'touchstone-data-us', projectID: '1880387', type: 'optionalDependency' },
  ]);
});

test('nothing is uploaded without a token or on a dry run', async () => {
  const { dist, state } = packFolder('dry', ['EU']);
  const args = ['packs', '--projects', '{"eu":1880374}', '--date', '2026-12-16',
    '--dist', dist, '--state', state, '--requires', 'touchstone'];

  const noToken = await cli(args, { token: '' });
  assert.equal(noToken.code, 1);
  assert.match(noToken.out, /CURSEFORGE_TOKEN is not set/);

  const dry = await cli([...args, '--dry-run'], { token: '' });
  assert.equal(dry.code, 0, dry.out);
  assert.match(dry.out, /Would upload .*Touchstone_Data_EU-2026-12-16\.zip/);

  const dryWithToken = await cli([...args, '--dry-run']);
  assert.equal(dryWithToken.code, 0, dryWithToken.out);
  assert.match(dryWithToken.out, /Game versions: 1\.\d+\.\d+ \(ids 20\d\)/);

  assert.equal(uploads.length, 0);
  assert.throws(() => readFileSync(state), /ENOENT/);
});
