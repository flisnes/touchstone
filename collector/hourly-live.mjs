// Readings of the days that are not complete yet, for the website:
// <dir>/<YYYY-MM-DD>.json.gz in the format of lib/hourly.mjs, one file per
// day, which grows with each scan. Completed days get their file from
// aggregate.mjs; these files exist until then and are kept between runs as
// release assets (.github/scripts/update-live-hourly.sh).
//
//   node collector/hourly-live.mjs wanted --region eu --dir live/eu < names
//     Reads names of scan files and prints those that are in no file of
//     <dir> yet. A day's file that lacks a scan older than its last one is
//     deleted, and every scan of that day is printed, so it is built again.
//
//   node collector/hourly-live.mjs add --region eu --scans scans --dir live/eu
//     Adds the scans in <scans> to the files of their days. A scan with the
//     API data of an earlier scan of its day is noted in the file's
//     "skipped" and adds no reading.
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { basename, join } from 'node:path';
import { parseArgs } from 'node:util';
import { gunzipSync, gzipSync } from 'node:zlib';
import { hourlyFile, hourlyOf, readHourly, versionKey } from './lib/hourly.mjs';
import { FORMAT } from './lib/scan.mjs';
import { dataTime, dataVersion, reduceScan } from './lib/snapshots.mjs';

const { values: args, positionals } = parseArgs({
  allowPositionals: true,
  options: {
    region: { type: 'string', default: 'eu' },
    scans: { type: 'string', default: 'scans' },
    dir: { type: 'string' },
  },
});
const [command] = positionals;
if (!args.dir || !['wanted', 'add'].includes(command)) {
  throw new Error('Usage: hourly-live.mjs wanted|add --region <region> --dir <dir> [--scans <dir>]');
}

const scanName = new RegExp(String.raw`^scan-${args.region}-((\d{4})(\d{2})(\d{2})T\d{4}Z)\.json\.gz$`);
// Scans by day, oldest first: { date: [{ stamp, name, path }] }.
function byDay(names) {
  const days = {};
  for (const path of [...names].sort((a, b) => basename(a).localeCompare(basename(b)))) {
    const match = scanName.exec(basename(path));
    if (!match) continue;
    (days[`${match[2]}-${match[3]}-${match[4]}`] ??= []).push({ stamp: match[1], name: basename(path), path });
  }
  return days;
}
const load = (date) => (existsSync(hourlyFile(args.dir, date)) ? readHourly(hourlyFile(args.dir, date)) : null);
const known = (day) => new Set([...(day?.stamps ?? []), ...(day?.skipped ?? [])]);

if (command === 'wanted') {
  const names = readFileSync(0, 'utf8').split(/\r?\n/).filter(Boolean);
  for (const [date, scans] of Object.entries(byDay(names))) {
    const day = load(date);
    const have = known(day);
    let missing = scans.filter((s) => !have.has(s.stamp));
    if (day && missing.some((s) => s.stamp < day.stamps.at(-1))) {
      rmSync(hourlyFile(args.dir, date));
      console.error(`${date}: a scan older than the last reading is missing, so the day is built again`);
      missing = scans;
    }
    for (const s of missing) console.log(s.name);
  }
} else {
  mkdirSync(args.dir, { recursive: true });
  const files = existsSync(args.scans) ? readdirSync(args.scans).map((f) => join(args.scans, f)) : [];
  let added = 0;
  for (const [date, scans] of Object.entries(byDay(files))) {
    const before = load(date);
    const have = known(before);
    const versions = new Set(before?.versions ?? []);
    const skipped = [...(before?.skipped ?? [])];
    const entries = [];
    for (const s of scans) {
      if (have.has(s.stamp)) continue;
      const scan = JSON.parse(gunzipSync(readFileSync(s.path)));
      if (scan.format !== FORMAT) throw new Error(`${s.path}: unsupported scan format ${scan.format}`);
      const version = dataVersion(scan);
      const key = versionKey(version);
      if (key && versions.has(key)) {
        skipped.push(s.stamp);
        console.log(`${s.name}: same API data as an earlier scan, skipped`);
        continue;
      }
      if (key) versions.add(key);
      entries.push({ stamp: s.stamp, version, time: dataTime(scan), houses: reduceScan(scan).houses });
    }
    if (entries.length === 0 && skipped.length === (before?.skipped ?? []).length) continue;
    const day = hourlyOf(date, args.region, entries, before);
    day.skipped = skipped;
    writeFileSync(hourlyFile(args.dir, date), gzipSync(JSON.stringify(day)));
    added += entries.length;
    console.log(`${date}: ${entries.length} scans added, ${day.stamps.length} in ${hourlyFile(args.dir, date)}`);
  }
  console.log(`${added} readings added for ${args.region}`);
}
