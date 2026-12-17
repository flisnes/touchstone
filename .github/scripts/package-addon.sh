#!/usr/bin/env bash
# Writes dist/Touchstone-<version>.zip: the addon's folder with the version in
# its TOC and the LICENSE. Changes addon/Touchstone in the checkout, so it is
# for a workflow run, not for a working copy.
#
#   bash .github/scripts/package-addon.sh v0.2.0
set -euo pipefail

version=${1:?Usage: package-addon.sh <version>}

sed -i "s/@version@/${version}/" addon/Touchstone/Touchstone.toc
cp LICENSE addon/Touchstone/LICENSE
mkdir -p dist
(cd addon && zip -q -r "../dist/Touchstone-${version}.zip" Touchstone)
echo "Wrote dist/Touchstone-${version}.zip"
