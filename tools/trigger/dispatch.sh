#!/usr/bin/env bash
# Usage: dispatch.sh <workflow file>, for example: dispatch.sh collect.yml
#
# Starts a workflow of this repository through the workflow_dispatch API. A
# cron job on an always-on machine calls it, because GitHub's own schedule
# runs hours late (README, "External trigger"). The token is read from a file
# written by set-token.sh, so it never appears on a command line. Every call
# adds one line to dispatch.log next to the token.
set -euo pipefail

repo=${AUCTION_LEDGER_REPO:-flisnes/wow-auction-ledger}
ref=${AUCTION_LEDGER_REF:-main}
dir=${XDG_CONFIG_HOME:-$HOME/.config}/auction-ledger
header=$dir/auth-header
log=$dir/dispatch.log
workflow=${1:?usage: dispatch.sh <workflow file>}

mkdir -p "$dir"
record() {
  echo "$(date -u +%FT%TZ) $workflow $1" >> "$log"
  # Keep about two months of lines.
  if [ "$(wc -l < "$log")" -gt 2400 ]; then
    tail -n 1600 "$log" > "$log.tmp" && mv "$log.tmp" "$log"
  fi
}

if [ ! -s "$header" ]; then
  record "failed: no token, run set-token.sh"
  echo "No token in $header. Run set-token.sh." >&2
  exit 1
fi

body=$(mktemp)
trap 'rm -f "$body"' EXIT
# A retry after a timeout can start a second run. That is harmless: runs of a
# workflow queue behind each other, and a scan with unchanged data is skipped.
status=$(curl -sS -o "$body" -w '%{http_code}' --max-time 30 --retry 3 --retry-delay 20 \
  -X POST \
  -H @"$header" \
  -H 'Accept: application/vnd.github+json' \
  -H 'X-GitHub-Api-Version: 2022-11-28' \
  "https://api.github.com/repos/$repo/actions/workflows/$workflow/dispatches" \
  -d "{\"ref\":\"$ref\"}") || status=000

case $status in
  2??)
    record "started (HTTP $status)"
    ;;
  *)
    record "failed: HTTP $status $(tr -d '\n' < "$body" | cut -c1-200)"
    echo "Dispatch of $workflow failed: HTTP $status" >&2
    cat "$body" >&2
    exit 1
    ;;
esac
