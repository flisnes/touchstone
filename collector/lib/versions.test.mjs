import assert from 'node:assert/strict';
import { test } from 'node:test';
import { housesBehind, labelVersion, sameAsStored, scanLabel } from './versions.mjs';

const scanOf = (times) => ({
  format: 1,
  houses: Object.fromEntries(Object.entries(times).map(([id, lastModified]) => [id, { name: `House ${id}`, lastModified }])),
});

const NAME = 'scan-eu-20261220T1252Z.json.gz';
const AT_1202 = { 111: 'Sun, 20 Dec 2026 12:02:31 GMT', 114: 'Sun, 20 Dec 2026 12:02:40 GMT' };
const AT_1302 = { 111: 'Sun, 20 Dec 2026 13:02:28 GMT', 114: 'Sun, 20 Dec 2026 13:02:45 GMT' };

test('a label holds the file name and the data version', () => {
  const label = scanLabel(NAME, scanOf(AT_1202));
  assert.match(label, /^scan-eu-20261220T1252Z\.json\.gz data=[0-9a-f]{12}$/);
  assert.equal(labelVersion(label), label.slice(-12));
});

test('a scan without a data version has no label', () => {
  assert.equal(scanLabel(NAME, scanOf({ 111: AT_1202[111], 114: null })), null);
});

test('assets without a version in their label', () => {
  assert.equal(labelVersion(''), null);
  assert.equal(labelVersion(null), null);
  assert.equal(labelVersion(undefined), null);
  assert.equal(labelVersion('Scan of Sunday'), null);
});

test('a scan with the data of the stored scan', () => {
  const stored = scanLabel(NAME, scanOf(AT_1202));
  assert.equal(sameAsStored(scanOf(AT_1202), stored), true);
  assert.equal(sameAsStored(scanOf(AT_1302), stored), false);
  // One house replaced, the other not yet.
  assert.equal(sameAsStored(scanOf({ 111: AT_1302[111], 114: AT_1202[114] }), stored), false);
  // A house failed and is not in the scan.
  assert.equal(sameAsStored(scanOf({ 111: AT_1202[111] }), stored), false);
});

test('a scan is stored when nothing is known about the stored one', () => {
  assert.equal(sameAsStored(scanOf(AT_1202), ''), false);
  assert.equal(sameAsStored(scanOf(AT_1202), undefined), false);
  assert.equal(sameAsStored(scanOf({ 111: null }), ''), false);
});

test('houses behind while the API replaces the data', () => {
  assert.deepEqual(housesBehind(scanOf(AT_1202).houses), []);
  assert.deepEqual(housesBehind(scanOf({ 111: AT_1302[111], 114: AT_1202[114], 117: AT_1202[111] }).houses), ['114', '117']);
  // An hour the API skipped for every house.
  assert.deepEqual(housesBehind(scanOf({ 111: AT_1202[111], 114: AT_1202[114] }).houses), []);
  assert.deepEqual(housesBehind(scanOf({ 111: AT_1302[111], 114: null }).houses), []);
  assert.deepEqual(housesBehind({}), []);
});
