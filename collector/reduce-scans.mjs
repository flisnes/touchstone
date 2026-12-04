// Reduces each scan (lib/scan.mjs) in <scans> to a snapshot in
// <out>/<region> (lib/snapshots.mjs): per house and item, [minUnit,
// medianUnit, quantity] of that one scan. A scan that already has a snapshot
// is skipped, so the scan file can be deleted once it is reduced. Snapshots
// older than the retention window are deleted.
//
// For development builds with one value per scan (tools/dev-sync.ps1). The
// published data is built from the daily aggregates only (aggregate.mjs).
import { existsSync, mkdirSync, readFileSync, readdirSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { basename, join } from 'node:path';
import { parseArgs } from 'node:util';
import { gunzipSync, gzipSync } from 'node:zlib';
import { oldestKeptDay } from './lib/retention.mjs';
import { FORMAT } from './lib/scan.mjs';
import { dataVersion, readIndex, reduceScan, snapshotFile, writeIndex } from './lib/snapshots.mjs';

const { values: args } = parseArgs({
  options: {
    region: { type: 'string', default: 'eu' },
    scans: { type: 'string', default: 'scans' },
    out: { type: 'string', default: 'snapshots' },
  },
});

const dir = join(args.out, args.region);
const oldest = oldestKeptDay().replaceAll('-', '');
const scanName = new RegExp(String.raw`^scan-${args.region}-(\d{8}T\d{4}Z)\.json\.gz$`);
const files = existsSync(args.scans) ? readdirSync(args.scans, { recursive: true }) : [];

mkdirSync(dir, { recursive: true });
const index = readIndex(dir);

let reduced = 0;
for (const f of files.sort()) {
  const stamp = scanName.exec(basename(f))?.[1];
  if (!stamp || stamp.slice(0, 8) < oldest) continue;
  const file = snapshotFile(dir, stamp);
  if (stamp in index && existsSync(file)) continue;

  const path = join(args.scans, f);
  const scan = JSON.parse(gunzipSync(readFileSync(path)));
  if (scan.format !== FORMAT) throw new Error(`${path}: unsupported scan format ${scan.format}`);
  const version = dataVersion(scan);
  const snapshot = { ts: scan.ts, region: args.region, version, ...reduceScan(scan) };
  // Renamed into place, so an interrupted run leaves no partial snapshot.
  writeFileSync(`${file}.tmp`, gzipSync(JSON.stringify(snapshot)));
  renameSync(`${file}.tmp`, file);
  index[stamp] = version;
  writeIndex(dir, index);
  reduced++;
}

let deleted = 0;
for (const f of readdirSync(dir)) {
  const stamp = /^(\d{8}T\d{4}Z)\.json\.gz$/.exec(f)?.[1];
  if (stamp && stamp.slice(0, 8) < oldest) {
    rmSync(join(dir, f));
    deleted++;
  }
}
for (const stamp of Object.keys(index)) {
  if (!existsSync(snapshotFile(dir, stamp))) delete index[stamp];
}
writeIndex(dir, index);

console.log(`Snapshots in ${dir}: ${Object.keys(index).length}, ${reduced} new, ${deleted} deleted as older than the retention window`);
