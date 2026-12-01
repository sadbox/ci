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
# under the token's rate limit and not an address's), every request tried
# again, and a request that still fails names the host and the status.
set -euo pipefail

repo=$1 tag=$2 name=$3 out=$4
if [ -z "${GH_TOKEN:-}" ]; then
  echo "::error::release-asset.sh: GH_TOKEN is empty" >&2
  exit 1
fi
api=https://api.github.com/repos/$repo

# get URL ACCEPT OUT: one GET with the token. curl leaves an Authorization
# header off a redirect to another host, which is where an asset's bytes
# are. On failure: curl's own message, then the status and the host that
# gave it (not the whole URL: a redirect's carries a signature).
get() {
  local url=$1 accept=$2 to=$3 said host
  if said=$(curl -sSL --fail --proto '=https' --retry 4 --retry-all-errors --retry-delay 2 --max-time 120 \
    -H "Authorization: Bearer $GH_TOKEN" -H "Accept: $accept" \
    -o "$to" -w '%{http_code} %{url_effective}' "$url"); then
    return 0
  fi
  host=${said#* }
  host=${host#https://}
  echo "::error::release-asset.sh: $repo $tag $name: HTTP ${said%% *} from ${host%%/*}" >&2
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
