// What collect.mjs needs to tell whether a scan holds new API data. The API
// replaces a region's data once an hour, at a minute that moves by days, and
// the collection runs twice an hour, so about every second run finds the data
// of the run before it. Such a scan is not stored.
//
// The version of a stored scan is kept in the label of its release asset
// (collect.yml), so the next run reads it without downloading the scan.
import { versionKey } from './hourly.mjs';
import { dataVersion } from './snapshots.mjs';

const LABEL = / data=([0-9a-f]+)$/;
// A region's houses are replaced within about a minute of each other, and
// their data times are otherwise an hour apart.
const BEHIND_MS = 30 * 60 * 1000;

// The label of a scan's release asset: the file name, which GitHub shows in
// its place, and the short hash of the scan's data version. Null when the
// scan has no version (a house without a Last-Modified time).
export function scanLabel(fileName, scan) {
  const key = versionKey(dataVersion(scan));
  return key ? `${fileName} data=${key}` : null;
}

// The hash in a label, or null: an asset without a label, or with another one.
export function labelVersion(label) {
  return LABEL.exec(label ?? '')?.[1] ?? null;
}

// Whether the scan holds the same API data as the stored scan with this label.
export function sameAsStored(scan, storedLabel) {
  const key = versionKey(dataVersion(scan));
  return key != null && key === labelVersion(storedLabel);
}

// Ids of the houses whose data is from the hour before that of the newest
// house: the run came while the API was replacing the region's data. Houses
// without a Last-Modified time are left out.
export function housesBehind(houses) {
  const times = Object.entries(houses)
    .map(([id, house]) => [id, Date.parse(house.lastModified)])
    .filter(([, time]) => !Number.isNaN(time));
  const newest = Math.max(...times.map(([, time]) => time));
  return times.filter(([, time]) => newest - time > BEHIND_MS).map(([id]) => id);
}
