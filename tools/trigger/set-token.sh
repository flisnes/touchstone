#!/usr/bin/env bash
# Stores the token that dispatch.sh uses, then tests it by starting one
# collect run. Run it in an interactive terminal; the input is hidden.
#
# The token: a fine-grained personal access token limited to this repository,
# with the repository permission "Actions: Read and write" and nothing else.
set -euo pipefail

dir=${XDG_CONFIG_HOME:-$HOME/.config}/auction-ledger
header=$dir/auth-header
here=$(cd "$(dirname "$0")" && pwd)

umask 077
mkdir -p "$dir"
chmod 700 "$dir"

read -rsp 'Paste the token (input is hidden): ' token
echo
if [ -z "$token" ]; then
  echo 'No token entered, nothing changed.' >&2
  exit 1
fi
printf 'Authorization: Bearer %s\n' "$token" > "$header"
unset token

echo 'Token saved. Starting a collect run to test it...'
if "$here/dispatch.sh" collect.yml; then
  echo 'It works: GitHub accepted the request. The run is on the Actions tab of the repository.'
else
  echo 'The test failed (see above). HTTP 401: the token is wrong or expired. HTTP 403 or 404: it lacks "Actions: Read and write" on this repository.' >&2
  exit 1
fi
