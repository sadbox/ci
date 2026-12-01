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
# tried again unless its answer says that cannot help, and every failure
# names the host and the status.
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
#
# Between tries: three seconds, or what the last answer's Retry-After asks
# when that is more, in whole seconds up to a minute. A Retry-After that
# says anything else (longer, a date, something unreadable) is not waited
# for and not overridden: the request is not tried again. curl reads the
# header (%header{}, the last response's), not this script; one that is
# there and empty reads as none, and gets the three seconds.
get() {
  local url=$1 accept=$2 to=$3 said code rest host after try wait
  for try in 1 2 3 4 5; do
    if said=$(curl -sSL --fail --proto '=https' --max-time 120 \
      -H "Authorization: Bearer $GH_TOKEN" -H "Accept: $accept" \
      -o "$to" -w '%{http_code} %{url_effective} %header{retry-after}' "$url"); then
      return 0
    fi
    code=${said%% *}
    rest=${said#* }
    host=${rest%% *}
    after=${rest#"$host"}
    after=${after# }
    host=${host#https://}
    host=${host%%/*}
    echo "::warning::release-asset.sh: $repo $tag $name: HTTP $code from $host (try $try of 5)" >&2
    case $code in
    401 | 403 | 404 | 429) break ;;
    esac
    wait=3
    if [ -n "$after" ]; then
      # Leading zeroes are not part of the number; two digits are all
      # that can be a minute or less.
      if [[ ! $after =~ ^0*([0-9]{1,2})$ ]] || [ "${BASH_REMATCH[1]}" -gt 60 ]; then
        echo "::warning::release-asset.sh: $host sent a Retry-After this does not wait for" >&2
        break
      fi
      if [ "${BASH_REMATCH[1]}" -gt "$wait" ]; then wait=${BASH_REMATCH[1]}; fi
    fi
    if [ "$try" -lt 5 ]; then sleep "$wait"; fi
  done
  echo "::error::release-asset.sh: $repo $tag $name: HTTP $code from $host" >&2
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
