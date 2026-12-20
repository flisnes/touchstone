#!/usr/bin/env bash
# Usage: update-live-hourly.sh <region> <dir>
# Brings the readings of the days that are not complete yet up to date, for
# the website: <dir>/<region>/<YYYY-MM-DD>.json.gz (collector/hourly-live.mjs)
# for today, and for yesterday until the daily run has written that day's
# hourly prices to data/hourly. The number of readings added is written to
# <dir>/<region>/added.
#
# The files are kept between runs as the assets "hourly-<region>-<day>.json.gz"
# of the release "site" in the data repository, so a run downloads only the
# scans that are new. Without its asset a day is built from all its scans.
# Assets of other days are deleted.
#
# Needs GH_REPO (the data repository) and GH_TOKEN. DATA_DIR is the folder of
# the data branch (default data). With UPLOAD=false the release is left as it
# is (for a local run).
set -euo pipefail

region=$1
dir=$2/$1
tag=${SITE_TAG:-site}
data=${DATA_DIR:-data}
upload=${UPLOAD:-true}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$dir"
echo 0 > "$dir/added"

today=$(date -u +%F)
yesterday=$(date -u -d yesterday +%F)
days=("$today")
if [ ! -f "${data}/hourly/${region}/${yesterday}.json.gz" ]; then
  days=("$yesterday" "$today")
fi

if ! release_id=$(gh api "repos/${GH_REPO}/releases/tags/scans-${region}" --jq .id 2>/dev/null); then
  echo "${region}: no scans release"
  exit 0
fi

if ! gh release view "$tag" > /dev/null 2>&1 && [ "$upload" = true ]; then
  gh release create "$tag" --prerelease --latest=false --title "Website data" \
    --notes "What the website build keeps between its runs: the readings of the days that are not complete yet, and the item catalog of the last daily run. Source: Blizzard Entertainment."
fi
stored=$(gh release view "$tag" --json assets --jq '.assets[].name' 2>/dev/null || true)

for day in "${days[@]}"; do
  name="hourly-${region}-${day}.json.gz"
  if grep -qxF "$name" <<< "$stored"; then
    gh release download "$tag" --pattern "$name" --dir "$tmp"
    mv "$tmp/$name" "$dir/${day}.json.gz"
  fi
done

# scan-eu-20261220T1352Z.json.gz for the days 2026-12-19 and 2026-12-20:
# ^scan-eu-(20261219|20261220)T
stamps=$(IFS='|'; echo "${days[*]//-/}")
names=$(gh api --paginate "repos/${GH_REPO}/releases/${release_id}/assets?per_page=100" \
  --jq ".[].name | select(test(\"^scan-${region}-(${stamps})T\"))" | sort)
wanted=$(node collector/hourly-live.mjs wanted --region "$region" --dir "$dir" <<< "$names")

if [ -n "$wanted" ]; then
  patterns=()
  while read -r name; do
    patterns+=(--pattern "$name")
  done <<< "$wanted"
  gh release download "scans-${region}" --dir "$tmp/scans" "${patterns[@]}"
  node collector/hourly-live.mjs add --region "$region" --scans "$tmp/scans" --dir "$dir" | tee "$tmp/add.log"
  rm -rf "$tmp/scans"
  sed -n 's/^\([0-9][0-9]*\) readings added.*/\1/p' "$tmp/add.log" > "$dir/added"
  [ -s "$dir/added" ] || echo 0 > "$dir/added"
  if [ "$upload" = true ]; then
    for day in "${days[@]}"; do
      [ -f "$dir/${day}.json.gz" ] || continue
      cp "$dir/${day}.json.gz" "$tmp/hourly-${region}-${day}.json.gz"
      gh release upload "$tag" "$tmp/hourly-${region}-${day}.json.gz" --clobber
    done
  fi
fi

if [ "$upload" = true ]; then
  while read -r name; do
    [[ "$name" == "hourly-${region}-"* ]] || continue
    day=${name#"hourly-${region}-"}
    day=${day%.json.gz}
    if [[ ! " ${days[*]} " == *" ${day} "* ]]; then
      gh release delete-asset "$tag" "$name" --yes
      echo "Deleted ${name}"
    fi
  done <<< "$stored"
fi
echo "${region}: ${days[*]}: $(grep -c . <<< "$wanted" || true) scans read, $(cat "$dir/added") readings added"
