// CurseForge's Upload API for a World of Warcraft project
// (https://support.curseforge.com/en/support/solutions/articles/9000197321-curseforge-upload-api):
// the game versions a file is for, its metadata and the upload itself.
import { readFileSync } from 'node:fs';
import { basename } from 'node:path';

export const API_BASE = 'https://wow.curseforge.com';

// CurseForge lists the versions of every WoW client in one list, each with
// the type of its client. This is the type of World of Warcraft: Forever.
export const FOREVER_VERSION_TYPE = 88568;

const RELATION_TYPES = ['embeddedLibrary', 'incompatible', 'optionalDependency', 'requiredDependency', 'tool'];

// The value of a TOC's Interface line: "16001", or "16001, 16002" for an
// addon that says it works with both.
export function tocInterface(toc) {
  const value = /^## *Interface: *(.+?) *$/m.exec(toc)?.[1];
  if (!value) throw new Error('The TOC has no Interface line');
  return value;
}

// "16001, 16002" -> ["1.60.1", "1.60.2"]: an interface number is the game
// version with two digits each for its second and third part.
export function versionNames(iface) {
  return String(iface).split(',').map((part) => {
    const text = part.trim();
    if (!/^\d{5,6}$/.test(text)) throw new Error(`Not an interface number: "${text}"`);
    const n = Number(text);
    return `${Math.floor(n / 10000)}.${Math.floor(n / 100) % 100}.${n % 100}`;
  });
}

// The ids of the game versions with these names, from the list of
// GET /api/game/versions. A name that several clients have counts for the
// client of typeId; a name only one client has counts whatever its type, so
// a wrong typeId does not stop an upload. Names CurseForge does not know
// (a patch it has not added yet) are returned in `missing`.
export function versionIds(versions, names, typeId = FOREVER_VERSION_TYPE) {
  const ids = [];
  const missing = [];
  for (const name of names) {
    const named = versions.filter((v) => v.name === name);
    const typed = named.filter((v) => v.gameVersionTypeID === typeId);
    const found = typed.length > 0 ? typed : named;
    if (found.length === 0) {
      missing.push(name);
    } else if (found.length > 1) {
      throw new Error(`Game version ${name} is not unique: ` +
        found.map((v) => `id ${v.id} of type ${v.gameVersionTypeID}`).join(', '));
    } else {
      ids.push(found[0].id);
    }
  }
  return { ids, missing };
}

// "v0.2.0" -> "release", "v0.2.0-beta1" -> "beta", "v0.2.0-alpha" -> "alpha".
export function releaseTypeOf(version) {
  const suffix = /-(.+)$/.exec(version)?.[1].toLowerCase() ?? '';
  if (suffix.includes('alpha')) return 'alpha';
  if (suffix !== '') return 'beta';
  return 'release';
}

// "touchstone:1876785,other" with a type -> the relations of a file. The
// number after the colon is the related project's id, which is optional.
// CurseForge takes it as a number, although its documentation says string.
export function relationsOf(spec, type) {
  if (!RELATION_TYPES.includes(type)) throw new Error(`Unknown relation type: ${type}`);
  return String(spec ?? '').split(',').map((s) => s.trim()).filter(Boolean).map((entry) => {
    const [slug, projectID] = entry.split(':');
    if (!/^[a-z0-9-]+$/.test(slug)) throw new Error(`Not a project slug: "${slug}"`);
    if (projectID != null && !/^\d+$/.test(projectID)) throw new Error(`Not a project id: "${projectID}"`);
    return projectID == null ? { slug, type } : { slug, projectID: Number(projectID), type };
  });
}

// The metadata part of an upload.
export function fileMetadata({ changelog, changelogType = 'text', gameVersions, releaseType = 'release', relations = [] }) {
  if (!changelog?.trim()) throw new Error('A file needs a changelog');
  if (!gameVersions?.length) throw new Error('A file needs at least one game version');
  const metadata = { changelog: changelog.trim(), changelogType, gameVersions, releaseType };
  if (relations.length > 0) metadata.relations = { projects: relations };
  return metadata;
}

const headers = (token) => ({ 'X-Api-Token': token, 'User-Agent': 'github-actions-curseforge-upload' });

export async function fetchGameVersions({ token, base = API_BASE }) {
  const res = await fetch(`${base}/api/game/versions`, { headers: headers(token) });
  const text = await res.text();
  if (!res.ok) throw new Error(`CurseForge game versions: HTTP ${res.status} ${text.slice(0, 300)}`);
  return JSON.parse(text);
}

// Uploads one file and returns its file id. Not repeated on a failure: the
// file may have arrived all the same, and a second upload would add it twice.
export async function uploadFile({ token, projectId, path, metadata, base = API_BASE }) {
  const name = basename(path);
  const form = new FormData();
  form.set('metadata', JSON.stringify(metadata));
  form.set('file', new Blob([readFileSync(path)], { type: 'application/zip' }), name);
  const res = await fetch(`${base}/api/projects/${projectId}/upload-file`, {
    method: 'POST',
    headers: headers(token),
    body: form,
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`CurseForge refused ${name} for project ${projectId}: HTTP ${res.status} ${text.slice(0, 500)}`);
  let id;
  try {
    id = JSON.parse(text).id;
  } catch {
    // Not JSON: reported below.
  }
  if (!Number.isInteger(id)) throw new Error(`CurseForge took ${name} but returned no file id: ${text.slice(0, 300)}`);
  return id;
}
