#!/usr/bin/env bash
# Usage: download-scans.sh <region> <dir>
# Downloads the region's scans from the "scans-<region>" release into <dir>,
# skipping today and days that already have a daily aggregate in data/daily,
# unless BACKFILL is "true", plus the scans of the day before each day
# downloaded and the last scan of the day before that: aggregate.mjs reads
# them first, to know when the auctions that are still running were posted.
# A day of the last HOURLY_DAYS days (default 7, as in collector/lib/hourly.mjs)
# is also downloaded if it has no hourly prices in data/hourly, or hourly
# prices from before the lowest price and the quantity were added (a file
# without "fields"), which aggregate.mjs then writes.
# Needs GH_REPO and GH_TOKEN.
set -euo pipefail

region=$1
dir=$2
mkdir -p "$dir"

# Whether an hourly file has every reading: "fields" is among its first keys.
# In a subshell without pipefail, since head ends the pipe early.
has_fields() {
  (set +o pipefail; gzip -dc "$1" 2>/dev/null | head -c 300 | grep -q '"fields"')
}

if ! release_id=$(gh api "repos/${GH_REPO}/releases/tags/scans-${region}" --jq .id 2>/dev/null); then
  echo "${region}: no scans release"
  exit 0
fi

today=$(date -u +%Y%m%d)
hourly_days=${HOURLY_DAYS:-7}
hourly_oldest=$(date -u -d "${hourly_days} days ago" +%Y%m%d)
mapfile -t names < <(gh api --paginate "repos/${GH_REPO}/releases/${release_id}/assets?per_page=100" \
  --jq ".[].name | select(startswith(\"scan-${region}-\"))" | sort)

# The days to aggregate and the day before each of them (wanted), and the day
# before that, of which the last scan is enough (tail).
declare -A wanted=()
declare -A tail=()
declare -A last=()
for name in "${names[@]}"; do
  stamp=${name#scan-"${region}"-}
  day=${stamp:0:8}
  last[$day]=$name
  [ "$day" = "$today" ] && continue
  [ -n "${wanted[$day]:-}" ] && continue
  daily="data/daily/${region}/${day:0:4}-${day:4:2}-${day:6:2}.json.gz"
  hourly="data/hourly/${region}/${day:0:4}-${day:4:2}-${day:6:2}.json.gz"
  if [ "${BACKFILL:-}" != true ] && [ -f "$daily" ]; then
    if [ "$hourly_days" -le 0 ] || [[ "$day" < "$hourly_oldest" ]] || { [ -f "$hourly" ] && has_fields "$hourly"; }; then
      continue
    fi
  fi
  wanted[$day]=1
  wanted[$(date -u -d "${day} -1 day" +%Y%m%d)]=1
  tail[$(date -u -d "${day} -2 days" +%Y%m%d)]=1
done

patterns=()
for name in "${names[@]}"; do
  stamp=${name#scan-"${region}"-}
  day=${stamp:0:8}
  if [ -n "${wanted[$day]:-}" ] || { [ -n "${tail[$day]:-}" ] && [ "${last[$day]}" = "$name" ]; }; then
    patterns+=(--pattern "$name")
  fi
done

if [ ${#patterns[@]} -gt 0 ]; then
  gh release download "scans-${region}" --dir "$dir" "${patterns[@]}"
fi
echo "${region}: $(( ${#patterns[@]} / 2 )) scans downloaded"
