#!/usr/bin/env bash
# release-asset.sh REPO TAG NAME OUT: download the asset NAME of a public
# repository's release TAG to the file OUT, through GitHub's REST API with
# the job's token (GH_TOKEN). It only fetches: the caller checks what
# arrived against a pinned sha256.
#
# Not the release's download URL on github.com. On 2026-12-01 that URL
# answered runners "HTTP 618" six times in one day, each in under 100 ms,
# twice in a row for one job, and nothing here tried again or said which
# host had answered. The cause is not known. So: the API (another host,
# under the token's rate limit and not an address's), a request that fails
# tried again unless its status says that cannot help, and every failure
# names the host and the status. RELEASE_ASSET_WAIT is the seconds between
# tries (3; the self-test sets 0).
set -euo pipefail

repo=$1 tag=$2 name=$3 out=$4
if [ -z "${GH_TOKEN:-}" ]; then
  echo "::error::release-asset.sh: GH_TOKEN is empty" >&2
  exit 1
fi
api=https://api.github.com/repos/$repo

# get URL ACCEPT OUT: a GET with the token, tried up to five times. curl
# leaves an Authorization header off a redirect to another host, which is
# where an asset's bytes are. A failure names the status and the host that
# gave it (not the whole URL: a redirect's carries a signature).
#
# Not tried again: 401, 403, 404 and 429. Those are the token, the rate
# limit (GitHub asks a client to stop until it resets) or a release that is
# not there, and asking again changes none of them. Anything else is: a
# server's error, no answer at all, and a status nobody documents.
get() {
  local url=$1 accept=$2 to=$3 said code host try
  for try in 1 2 3 4 5; do
    if said=$(curl -sSL --fail --proto '=https' --max-time 120 \
      -H "Authorization: Bearer $GH_TOKEN" -H "Accept: $accept" \
      -o "$to" -w '%{http_code} %{url_effective}' "$url"); then
      return 0
    fi
    code=${said%% *}
    host=${said#* }
    host=${host#https://}
    echo "::warning::release-asset.sh: $repo $tag $name: HTTP $code from ${host%%/*} (try $try of 5)" >&2
    case $code in
    401 | 403 | 404 | 429) break ;;
    esac
    if [ "$try" -lt 5 ]; then sleep "${RELEASE_ASSET_WAIT:-3}"; fi
  done
  echo "::error::release-asset.sh: $repo $tag $name: HTTP $code from ${host%%/*}" >&2
  return 1
}

# The asset's ID from the release, then the asset itself.
get "$api/releases/tags/$tag" application/vnd.github+json "$out.release"
id=$(jq -r --arg name "$name" '[.assets[]? | select(.name == $name) | .id] | if length == 1 then .[0] else empty end' "$out.release")
rm -f "$out.release"
if [[ ! $id =~ ^[0-9]+$ ]]; then
  echo "::error::release-asset.sh: $repo $tag has no single asset named $name" >&2
  exit 1
fi
get "$api/releases/assets/$id" application/octet-stream "$out"
